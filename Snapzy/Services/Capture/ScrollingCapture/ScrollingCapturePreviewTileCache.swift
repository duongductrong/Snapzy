//
//  ScrollingCapturePreviewTileCache.swift
//  Snapzy
//
//  Incremental, bounded-memory tiled thumbnail cache for scrolling capture previews.
//  Committed strips are downscaled once into canonical-width tiles using exact
//  fractional row accumulation; mutable tail and footer bands are composited on top
//  at final thumbnail scale without touching previously committed full-res strips.
//

import Accelerate
import CoreGraphics
import Foundation

nonisolated final class ScrollingCaptureRasterBuffer: @unchecked Sendable {
  let width: Int
  let height: Int
  let bytesPerRow: Int
  let pixels: [UInt8]

  init(width: Int, height: Int, bytesPerRow: Int, pixels: [UInt8]) {
    self.width = width
    self.height = height
    self.bytesPerRow = bytesPerRow
    self.pixels = pixels
  }
}

nonisolated struct ScrollingCapturePreviewSlice: Sendable {
  let id: UInt64
  let buffer: ScrollingCaptureRasterBuffer
  let startRow: Int
  let rowCount: Int
}

nonisolated struct ScrollingCapturePreviewSnapshot: Sendable {
  let outputRevision: Int
  let width: Int
  let outputHeight: Int
  let committedSlices: [ScrollingCapturePreviewSlice]
  let tailSlice: ScrollingCapturePreviewSlice?
  let footerSlice: ScrollingCapturePreviewSlice?
}

nonisolated final class ScrollingCapturePreviewTileCache {
  struct Stats: Equatable {
    var totalCommittedSlicesIngested = 0
    var compactionCount = 0
    var cacheResetCount = 0
    var tileCount = 0
    var cacheBytes = 0
    var lastRenderedRevision = 0
  }

  private final class Tile {
    let width: Int
    let capacityRows: Int
    let bytesPerRow: Int
    var pixels: [UInt8]
    var filledRows = 0
    var cachedImage: CGImage?
    var cachedImageRowCount = 0

    init(width: Int, capacityRows: Int) {
      self.width = width
      self.capacityRows = capacityRows
      self.bytesPerRow = width * 4
      self.pixels = [UInt8](repeating: 0, count: capacityRows * width * 4)
    }

    var byteCount: Int {
      pixels.count
    }

    func writeRow(_ rowPixels: [UInt8], at localRow: Int) {
      let offset = localRow * bytesPerRow
      pixels.replaceSubrange(offset..<(offset + bytesPerRow), with: rowPixels)
      if localRow + 1 > filledRows {
        filledRows = localRow + 1
      }
      cachedImage = nil
      cachedImageRowCount = 0
    }

    func imageForFilledRows() -> CGImage? {
      guard filledRows > 0 else { return nil }
      if let cachedImage, cachedImageRowCount == filledRows {
        return cachedImage
      }

      let byteLength = filledRows * bytesPerRow
      let data: CFData? = pixels.withUnsafeBytes { rawBuffer in
        guard let baseAddress = rawBuffer.baseAddress else { return nil }
        return Data(bytes: baseAddress, count: byteLength) as CFData
      }
      guard let data, let provider = CGDataProvider(data: data) else { return nil }
      let bitmapInfo = CGBitmapInfo(
        rawValue: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
      )
      guard
        let image = CGImage(
          width: width,
          height: filledRows,
          bitsPerComponent: 8,
          bitsPerPixel: 32,
          bytesPerRow: bytesPerRow,
          space: CGColorSpaceCreateDeviceRGB(),
          bitmapInfo: bitmapInfo,
          provider: provider,
          decode: nil,
          shouldInterpolate: true,
          intent: .defaultIntent
        )
      else {
        return nil
      }

      cachedImage = image
      cachedImageRowCount = filledRows
      return image
    }
  }

  let tileHeight: Int
  let maxCacheBytes: Int
  private(set) var stats = Stats()

  private var sourceWidth = 0
  private var cacheWidth = 0
  private var verticalScale = 1.0
  private var ingestedSliceIDs: [UInt64] = []
  private var ingestedSourceRows = 0
  private var tiles: [Tile] = []
  private var totalCompletedCacheRows = 0

  // Exact fractional accumulator for the single in-progress boundary cache row.
  private var partialRowRGBA: [Float] = []
  private var partialRowWeight: Double = 0
  private var rowScratch: [UInt8] = []
  private var horizontalScratch: [UInt8] = []

  // Cache of the most recently rendered preview so identical revisions skip recomposition.
  private var lastOutputRevision = 0
  private var lastTargetWidth = 0
  private var lastTargetHeight = 0
  private var lastPreviewImage: CGImage?

  init(tileHeight: Int = 512, maxCacheBytes: Int = 16 * 1024 * 1024) {
    self.tileHeight = max(32, tileHeight)
    self.maxCacheBytes = max(256 * 1024, maxCacheBytes)
  }

  func reset() {
    sourceWidth = 0
    cacheWidth = 0
    verticalScale = 1.0
    ingestedSliceIDs.removeAll(keepingCapacity: false)
    ingestedSourceRows = 0
    tiles.removeAll(keepingCapacity: false)
    totalCompletedCacheRows = 0
    partialRowRGBA.removeAll(keepingCapacity: false)
    partialRowWeight = 0
    rowScratch.removeAll(keepingCapacity: false)
    horizontalScratch.removeAll(keepingCapacity: false)
    lastOutputRevision = 0
    lastTargetWidth = 0
    lastTargetHeight = 0
    lastPreviewImage = nil
    stats.tileCount = 0
    stats.cacheBytes = 0
  }

  func render(
    snapshot: ScrollingCapturePreviewSnapshot,
    maxPixelWidth: Int,
    maxPixelHeight: Int
  ) -> CGImage? {
    guard snapshot.width > 0, snapshot.outputHeight > 0 else { return nil }

    let safeMaxWidth = max(1, maxPixelWidth)
    let safeMaxHeight = max(1, maxPixelHeight)
    let targetScale = min(
      1.0,
      Double(safeMaxWidth) / Double(snapshot.width),
      Double(safeMaxHeight) / Double(snapshot.outputHeight)
    )
    let targetWidth = max(1, Int((Double(snapshot.width) * targetScale).rounded()))
    let targetHeight = max(1, Int((Double(snapshot.outputHeight) * targetScale).rounded()))

    if
      snapshot.outputRevision > 0,
      snapshot.outputRevision == lastOutputRevision,
      targetWidth == lastTargetWidth,
      targetHeight == lastTargetHeight,
      let lastPreviewImage
    {
      return lastPreviewImage
    }

    let desiredCacheWidth = min(snapshot.width, safeMaxWidth)
    syncCommittedSlices(
      snapshot.committedSlices,
      sourceWidth: snapshot.width,
      desiredCacheWidth: desiredCacheWidth
    )

    let image = compositePreview(
      snapshot: snapshot,
      targetWidth: targetWidth,
      targetHeight: targetHeight
    )

    if let image {
      lastOutputRevision = snapshot.outputRevision
      lastTargetWidth = targetWidth
      lastTargetHeight = targetHeight
      lastPreviewImage = image
      stats.lastRenderedRevision = snapshot.outputRevision
    }
    stats.tileCount = tiles.count
    stats.cacheBytes = tiles.reduce(0) { $0 + $1.byteCount }
    return image
  }

  // MARK: - Committed Slice Ingestion

  private func syncCommittedSlices(
    _ slices: [ScrollingCapturePreviewSlice],
    sourceWidth: Int,
    desiredCacheWidth: Int
  ) {
    let prefixMatches = self.sourceWidth == sourceWidth
      && self.cacheWidth == desiredCacheWidth
      && slices.count >= ingestedSliceIDs.count
      && zip(ingestedSliceIDs, slices).allSatisfy { $0 == $1.id }

    if !prefixMatches {
      resetGeometry(sourceWidth: sourceWidth, cacheWidth: desiredCacheWidth)
      stats.cacheResetCount += 1
    }

    guard ingestedSliceIDs.count < slices.count else { return }

    for index in ingestedSliceIDs.count..<slices.count {
      let slice = slices[index]
      if slice.rowCount > 0 {
        ingestCommittedSlice(slice)
        ingestedSourceRows += slice.rowCount
        stats.totalCommittedSlicesIngested += 1
      }
      ingestedSliceIDs.append(slice.id)
    }
  }

  private func resetGeometry(sourceWidth: Int, cacheWidth: Int) {
    self.sourceWidth = sourceWidth
    self.cacheWidth = max(1, cacheWidth)
    self.verticalScale = min(1.0, Double(self.cacheWidth) / Double(max(1, sourceWidth)))
    ingestedSliceIDs.removeAll(keepingCapacity: true)
    ingestedSourceRows = 0
    tiles.removeAll(keepingCapacity: true)
    totalCompletedCacheRows = 0
    partialRowRGBA = [Float](repeating: 0, count: self.cacheWidth * 4)
    partialRowWeight = 0
    rowScratch = [UInt8](repeating: 0, count: self.cacheWidth * 4)
    lastOutputRevision = 0
    lastPreviewImage = nil
  }

  private func ingestCommittedSlice(_ slice: ScrollingCapturePreviewSlice) {
    guard slice.rowCount > 0 else { return }
    let scaledRowCount = slice.rowCount
    let scaledBytesPerRow = cacheWidth * 4
    let requiredBytes = scaledRowCount * scaledBytesPerRow
    if horizontalScratch.count < requiredBytes {
      horizontalScratch = [UInt8](repeating: 0, count: requiredBytes)
    }

    guard scaleHorizontally(slice: slice, into: &horizontalScratch, targetWidth: cacheWidth) else {
      return
    }

    let channelCount = cacheWidth * 4
    for rowIndex in 0..<scaledRowCount {
      let rowBase = rowIndex * scaledBytesPerRow
      var remaining = verticalScale

      while remaining > 1e-9 {
        let spaceInPartial = 1.0 - partialRowWeight
        let contribution = min(remaining, spaceInPartial)
        let weightFloat = Float(contribution)

        horizontalScratch.withUnsafeBufferPointer { src in
          partialRowRGBA.withUnsafeMutableBufferPointer { dst in
            var idx = 0
            while idx < channelCount {
              dst[idx] += Float(src[rowBase + idx]) * weightFloat
              dst[idx + 1] += Float(src[rowBase + idx + 1]) * weightFloat
              dst[idx + 2] += Float(src[rowBase + idx + 2]) * weightFloat
              dst[idx + 3] += Float(src[rowBase + idx + 3]) * weightFloat
              idx += 4
            }
          }
        }

        partialRowWeight += contribution
        remaining -= contribution

        if partialRowWeight >= 1.0 - 1e-6 {
          let invWeight = Float(1.0 / partialRowWeight)
          partialRowRGBA.withUnsafeMutableBufferPointer { src in
            rowScratch.withUnsafeMutableBufferPointer { dst in
              var idx = 0
              while idx < channelCount {
                dst[idx] = Self.clampByte(src[idx] * invWeight)
                dst[idx + 1] = Self.clampByte(src[idx + 1] * invWeight)
                dst[idx + 2] = Self.clampByte(src[idx + 2] * invWeight)
                dst[idx + 3] = Self.clampByte(src[idx + 3] * invWeight)
                src[idx] = 0
                src[idx + 1] = 0
                src[idx + 2] = 0
                src[idx + 3] = 0
                idx += 4
              }
            }
          }
          partialRowWeight = 0
          if appendCompletedCacheRow(rowScratch) {
            remaining *= 0.5
          }
        }
      }
    }
  }

  /// Appends a completed row at the current `verticalScale`.
  /// Returns `true` if tile compaction ran and halved `verticalScale`.
  @discardableResult
  private func appendCompletedCacheRow(_ rowPixels: [UInt8]) -> Bool {
    let tileIndex = totalCompletedCacheRows / tileHeight
    let localRow = totalCompletedCacheRows % tileHeight

    if tileIndex >= tiles.count {
      let tileBytes = tileHeight * cacheWidth * 4
      if (tiles.count + 1) * tileBytes > maxCacheBytes, tiles.count >= 2 {
        compactTilesVertically()
        foldCompactedHalfRow(rowPixels)
        return true
      }
      tiles.append(Tile(width: cacheWidth, capacityRows: tileHeight))
    }

    tiles[tileIndex].writeRow(rowPixels, at: localRow)
    totalCompletedCacheRows += 1
    return false
  }

  /// Folds one pre-compaction completed row (now worth 0.5 post-compaction rows)
  /// into the boundary accumulator, flushing if it completes a compacted row.
  private func foldCompactedHalfRow(_ rowPixels: [UInt8]) {
    let channelCount = cacheWidth * 4
    rowPixels.withUnsafeBufferPointer { src in
      partialRowRGBA.withUnsafeMutableBufferPointer { dst in
        for idx in 0..<channelCount {
          dst[idx] += Float(src[idx]) * 0.5
        }
      }
    }
    partialRowWeight += 0.5

    if partialRowWeight >= 1.0 - 1e-6 {
      let invWeight = Float(1.0 / partialRowWeight)
      partialRowRGBA.withUnsafeMutableBufferPointer { src in
        rowScratch.withUnsafeMutableBufferPointer { dst in
          for idx in 0..<channelCount {
            dst[idx] = Self.clampByte(src[idx] * invWeight)
            src[idx] = 0
          }
        }
      }
      partialRowWeight = 0
      let tileIndex = totalCompletedCacheRows / tileHeight
      let localRow = totalCompletedCacheRows % tileHeight
      if tileIndex >= tiles.count {
        tiles.append(Tile(width: cacheWidth, capacityRows: tileHeight))
      }
      tiles[tileIndex].writeRow(rowScratch, at: localRow)
      totalCompletedCacheRows += 1
    }
  }

  /// Halves vertical resolution of existing cached tiles directly from cached pixels
  /// so memory remains bounded without ever re-reading full-resolution strips.
  private func compactTilesVertically() {
    guard totalCompletedCacheRows >= 2 else { return }

    let rowBytes = cacheWidth * 4
    let newCompletedRows = totalCompletedCacheRows / 2
    let leftoverRow = totalCompletedCacheRows % 2
    var newTiles: [Tile] = []
    var averagedRow = [UInt8](repeating: 0, count: rowBytes)

    for pairIndex in 0..<newCompletedRows {
      let r0 = pairIndex * 2
      let r1 = r0 + 1
      let t0 = tiles[r0 / tileHeight]
      let o0 = (r0 % tileHeight) * rowBytes
      let t1 = tiles[r1 / tileHeight]
      let o1 = (r1 % tileHeight) * rowBytes

      t0.pixels.withUnsafeBufferPointer { p0 in
        t1.pixels.withUnsafeBufferPointer { p1 in
          averagedRow.withUnsafeMutableBufferPointer { dst in
            var idx = 0
            while idx < rowBytes {
              dst[idx] = UInt8((Int(p0[o0 + idx]) + Int(p1[o1 + idx]) + 1) >> 1)
              dst[idx + 1] = UInt8((Int(p0[o0 + idx + 1]) + Int(p1[o1 + idx + 1]) + 1) >> 1)
              dst[idx + 2] = UInt8((Int(p0[o0 + idx + 2]) + Int(p1[o1 + idx + 2]) + 1) >> 1)
              dst[idx + 3] = UInt8((Int(p0[o0 + idx + 3]) + Int(p1[o1 + idx + 3]) + 1) >> 1)
              idx += 4
            }
          }
        }
      }

      let targetTileIndex = pairIndex / tileHeight
      let targetLocalRow = pairIndex % tileHeight
      if targetTileIndex >= newTiles.count {
        newTiles.append(Tile(width: cacheWidth, capacityRows: tileHeight))
      }
      newTiles[targetTileIndex].writeRow(averagedRow, at: targetLocalRow)
    }

    // Scale existing partial row weight by 0.5 and fold any odd trailing completed row into it.
    for idx in 0..<partialRowRGBA.count {
      partialRowRGBA[idx] *= 0.5
    }
    partialRowWeight *= 0.5

    if leftoverRow == 1 {
      let lastRowIndex = totalCompletedCacheRows - 1
      let sourceTile = tiles[lastRowIndex / tileHeight]
      let sourceOffset = (lastRowIndex % tileHeight) * rowBytes
      sourceTile.pixels.withUnsafeBufferPointer { src in
        partialRowRGBA.withUnsafeMutableBufferPointer { dst in
          for idx in 0..<rowBytes {
            dst[idx] += Float(src[sourceOffset + idx]) * 0.5
          }
        }
      }
      partialRowWeight += 0.5
    }

    tiles = newTiles
    totalCompletedCacheRows = newCompletedRows
    verticalScale *= 0.5
    stats.compactionCount += 1
  }

  private func scaleHorizontally(
    slice: ScrollingCapturePreviewSlice,
    into destination: inout [UInt8],
    targetWidth: Int
  ) -> Bool {
    let buffer = slice.buffer
    let safeStartRow = max(0, slice.startRow)
    let safeRowCount = min(slice.rowCount, buffer.height - safeStartRow)
    guard safeRowCount > 0, buffer.width > 0, targetWidth > 0 else { return false }

    let destBytesPerRow = targetWidth * 4
    if buffer.width == targetWidth {
      let sourceStart = safeStartRow * buffer.bytesPerRow
      let byteCount = safeRowCount * destBytesPerRow
      buffer.pixels.withUnsafeBytes { src in
        destination.withUnsafeMutableBytes { dst in
          guard let srcBase = src.baseAddress, let dstBase = dst.baseAddress else { return }
          memcpy(dstBase, srcBase.advanced(by: sourceStart), byteCount)
        }
      }
      return true
    }

    return buffer.pixels.withUnsafeBytes { srcRaw -> Bool in
      guard let srcBase = srcRaw.baseAddress else { return false }
      let srcStart = UnsafeMutableRawPointer(mutating: srcBase.advanced(by: safeStartRow * buffer.bytesPerRow))
      var srcBuffer = vImage_Buffer(
        data: srcStart,
        height: vImagePixelCount(safeRowCount),
        width: vImagePixelCount(buffer.width),
        rowBytes: buffer.bytesPerRow
      )
      return destination.withUnsafeMutableBytes { dstRaw -> Bool in
        guard let dstBase = dstRaw.baseAddress else { return false }
        var dstBuffer = vImage_Buffer(
          data: dstBase,
          height: vImagePixelCount(safeRowCount),
          width: vImagePixelCount(targetWidth),
          rowBytes: destBytesPerRow
        )
        let err = vImageScale_ARGB8888(
          &srcBuffer,
          &dstBuffer,
          nil,
          vImage_Flags(kvImageNoFlags)
        )
        return err == kvImageNoError
      }
    }
  }

  // MARK: - Final Preview Composition

  private func compositePreview(
    snapshot: ScrollingCapturePreviewSnapshot,
    targetWidth: Int,
    targetHeight: Int
  ) -> CGImage? {
    let bytesPerRow = targetWidth * 4
    let colorSpace = CGColorSpaceCreateDeviceRGB()
    let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue

    guard
      let context = CGContext(
        data: nil,
        width: targetWidth,
        height: targetHeight,
        bitsPerComponent: 8,
        bytesPerRow: bytesPerRow,
        space: colorSpace,
        bitmapInfo: bitmapInfo
      )
    else {
      return nil
    }

    context.interpolationQuality = .medium
    let totalHeight = Double(max(1, snapshot.outputHeight))
    let targetHeightDouble = Double(targetHeight)
    let targetWidthCG = CGFloat(targetWidth)

    // 1. Draw cached committed tiles mapped proportionally against total outputHeight.
    var cacheRowCursor = 0
    for tile in tiles where tile.filledRows > 0 {
      guard let tileImage = tile.imageForFilledRows() else {
        cacheRowCursor += tile.filledRows
        continue
      }

      let sourceTop = Double(cacheRowCursor) / verticalScale
      let sourceBottom = min(Double(ingestedSourceRows), Double(cacheRowCursor + tile.filledRows) / verticalScale)
      let destRect = Self.destinationRect(
        sourceTop: sourceTop,
        sourceBottom: sourceBottom,
        totalHeight: totalHeight,
        targetWidth: targetWidthCG,
        targetHeight: targetHeightDouble
      )
      if destRect.height > 0 {
        context.draw(tileImage, in: destRect)
      }
      cacheRowCursor += tile.filledRows
    }

    // 2. Draw the single fractional boundary cache row if non-empty.
    if partialRowWeight > 1e-4, let partialImage = makePartialRowImage() {
      let sourceTop = Double(cacheRowCursor) / verticalScale
      let sourceBottom = Double(ingestedSourceRows)
      let destRect = Self.destinationRect(
        sourceTop: sourceTop,
        sourceBottom: sourceBottom,
        totalHeight: totalHeight,
        targetWidth: targetWidthCG,
        targetHeight: targetHeightDouble
      )
      if destRect.height > 0 {
        context.draw(partialImage, in: destRect)
      }
    }

    // 3. Draw mutable tail and footer directly from the latest frame slices.
    var dynamicSourceCursor = Double(ingestedSourceRows)
    for slice in [snapshot.tailSlice, snapshot.footerSlice].compactMap({ $0 }) where slice.rowCount > 0 {
      let nextCursor = dynamicSourceCursor + Double(slice.rowCount)
      if let sliceImage = Self.makeSliceCGImage(slice) {
        let destRect = Self.destinationRect(
          sourceTop: dynamicSourceCursor,
          sourceBottom: nextCursor,
          totalHeight: totalHeight,
          targetWidth: targetWidthCG,
          targetHeight: targetHeightDouble
        )
        if destRect.height > 0 {
          context.draw(sliceImage, in: destRect)
        }
      }
      dynamicSourceCursor = nextCursor
    }

    return context.makeImage()
  }

  private func makePartialRowImage() -> CGImage? {
    guard partialRowWeight > 1e-4, cacheWidth > 0 else { return nil }
    let invWeight = Float(1.0 / partialRowWeight)
    let channelCount = cacheWidth * 4
    var row = [UInt8](repeating: 0, count: channelCount)
    partialRowRGBA.withUnsafeBufferPointer { src in
      row.withUnsafeMutableBufferPointer { dst in
        for idx in 0..<channelCount {
          dst[idx] = Self.clampByte(src[idx] * invWeight)
        }
      }
    }
    let data = Data(row) as CFData
    guard let provider = CGDataProvider(data: data) else { return nil }
    let bitmapInfo = CGBitmapInfo(
      rawValue: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
    )
    return CGImage(
      width: cacheWidth,
      height: 1,
      bitsPerComponent: 8,
      bitsPerPixel: 32,
      bytesPerRow: channelCount,
      space: CGColorSpaceCreateDeviceRGB(),
      bitmapInfo: bitmapInfo,
      provider: provider,
      decode: nil,
      shouldInterpolate: true,
      intent: .defaultIntent
    )
  }

  private static func makeSliceCGImage(_ slice: ScrollingCapturePreviewSlice) -> CGImage? {
    let buffer = slice.buffer
    let safeStartRow = max(0, slice.startRow)
    let safeRowCount = min(slice.rowCount, buffer.height - safeStartRow)
    guard safeRowCount > 0, buffer.width > 0 else { return nil }

    let startByte = safeStartRow * buffer.bytesPerRow
    let byteCount = safeRowCount * buffer.bytesPerRow
    let data: CFData? = buffer.pixels.withUnsafeBytes { rawBuffer in
      guard let baseAddress = rawBuffer.baseAddress else { return nil }
      return Data(bytes: baseAddress.advanced(by: startByte), count: byteCount) as CFData
    }
    guard let data, let provider = CGDataProvider(data: data) else { return nil }
    let bitmapInfo = CGBitmapInfo(
      rawValue: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
    )
    return CGImage(
      width: buffer.width,
      height: safeRowCount,
      bitsPerComponent: 8,
      bitsPerPixel: 32,
      bytesPerRow: buffer.bytesPerRow,
      space: CGColorSpaceCreateDeviceRGB(),
      bitmapInfo: bitmapInfo,
      provider: provider,
      decode: nil,
      shouldInterpolate: true,
      intent: .defaultIntent
    )
  }

  private static func destinationRect(
    sourceTop: Double,
    sourceBottom: Double,
    totalHeight: Double,
    targetWidth: CGFloat,
    targetHeight: Double
  ) -> CGRect {
    let clampedTop = min(max(0, sourceTop), totalHeight)
    let clampedBottom = min(max(clampedTop, sourceBottom), totalHeight)
    let destTop = targetHeight * (1.0 - clampedTop / totalHeight)
    let destBottom = targetHeight * (1.0 - clampedBottom / totalHeight)
    return CGRect(
      x: 0,
      y: CGFloat(destBottom),
      width: targetWidth,
      height: CGFloat(max(0, destTop - destBottom))
    )
  }

  private static func clampByte(_ value: Float) -> UInt8 {
    if value <= 0 { return 0 }
    if value >= 255 { return 255 }
    return UInt8(value.rounded())
  }
}
