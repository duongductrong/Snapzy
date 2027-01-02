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
  var axis: ScrollingCaptureAxis = .vertical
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

  private nonisolated final class Tile {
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
  private var floatRowScratch: [Float] = []
  private var floatRowScratchB: [Float] = []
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
    floatRowScratch.removeAll(keepingCapacity: false)
    floatRowScratchB.removeAll(keepingCapacity: false)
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

    let horizontal = snapshot.axis == .horizontal
    let safeMaxWidth = max(1, horizontal ? maxPixelHeight : maxPixelWidth)
    let safeMaxHeight = max(1, horizontal ? maxPixelWidth : maxPixelHeight)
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
    floatRowScratch = [Float](repeating: 0, count: self.cacheWidth * 4)
    floatRowScratchB = [Float](repeating: 0, count: self.cacheWidth * 4)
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
    let vCount = vDSP_Length(channelCount)
    var low: Float = 0
    var high: Float = 255
    var half: Float = 0.5

    var rowIndex = 0
    while rowIndex < scaledRowCount {
      let rowBase = rowIndex * scaledBytesPerRow
      var remaining = verticalScale

      horizontalScratch.withUnsafeBufferPointer { src in
        floatRowScratch.withUnsafeMutableBufferPointer { scratch in
          guard let srcBase = src.baseAddress, let scratchBase = scratch.baseAddress else { return }
          vDSP_vfltu8(srcBase.advanced(by: rowBase), 1, scratchBase, 1, vCount)
        }
      }

      while remaining > 1e-9 {
        let spaceInPartial = 1.0 - partialRowWeight
        let contribution = min(remaining, spaceInPartial)
        var weightFloat = Float(contribution)

        floatRowScratch.withUnsafeBufferPointer { src in
          partialRowRGBA.withUnsafeMutableBufferPointer { dst in
            guard let srcBase = src.baseAddress, let dstBase = dst.baseAddress else { return }
            vDSP_vsma(srcBase, 1, &weightFloat, dstBase, 1, dstBase, 1, vCount)
          }
        }

        partialRowWeight += contribution
        remaining -= contribution

        if partialRowWeight >= 1.0 - 1e-6 {
          var invWeight = Float(1.0 / partialRowWeight)
          partialRowRGBA.withUnsafeMutableBufferPointer { src in
            floatRowScratchB.withUnsafeMutableBufferPointer { temp in
              rowScratch.withUnsafeMutableBufferPointer { dst in
                guard
                  let srcBase = src.baseAddress,
                  let tempBase = temp.baseAddress,
                  let dstBase = dst.baseAddress
                else { return }
                vDSP_vsmul(srcBase, 1, &invWeight, tempBase, 1, vCount)
                vDSP_vclip(tempBase, 1, &low, &high, tempBase, 1, vCount)
                vDSP_vsadd(tempBase, 1, &half, tempBase, 1, vCount)
                vDSP_vclip(tempBase, 1, &low, &high, tempBase, 1, vCount)
                vDSP_vfixu8(tempBase, 1, dstBase, 1, vCount)
                vDSP_vclr(srcBase, 1, vCount)
              }
            }
          }
          partialRowWeight = 0
          if appendCompletedCacheRow(rowScratch) {
            remaining *= 0.5
          }
        }
      }
      rowIndex += 1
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
    let vCount = vDSP_Length(cacheWidth * 4)
    var half: Float = 0.5
    var low: Float = 0
    var high: Float = 255
    rowPixels.withUnsafeBufferPointer { src in
      floatRowScratchB.withUnsafeMutableBufferPointer { temp in
        partialRowRGBA.withUnsafeMutableBufferPointer { dst in
          guard let srcBase = src.baseAddress, let tempBase = temp.baseAddress, let dstBase = dst.baseAddress else {
            return
          }
          vDSP_vfltu8(srcBase, 1, tempBase, 1, vCount)
          vDSP_vsma(tempBase, 1, &half, dstBase, 1, dstBase, 1, vCount)
        }
      }
    }
    partialRowWeight += 0.5

    if partialRowWeight >= 1.0 - 1e-6 {
      var invWeight = Float(1.0 / partialRowWeight)
      partialRowRGBA.withUnsafeMutableBufferPointer { src in
        floatRowScratchB.withUnsafeMutableBufferPointer { temp in
          rowScratch.withUnsafeMutableBufferPointer { dst in
            guard let srcBase = src.baseAddress, let tempBase = temp.baseAddress, let dstBase = dst.baseAddress else {
              return
            }
            vDSP_vsmul(srcBase, 1, &invWeight, tempBase, 1, vCount)
            vDSP_vclip(tempBase, 1, &low, &high, tempBase, 1, vCount)
            vDSP_vsadd(tempBase, 1, &half, tempBase, 1, vCount)
            vDSP_vclip(tempBase, 1, &low, &high, tempBase, 1, vCount)
            vDSP_vfixu8(tempBase, 1, dstBase, 1, vCount)
            vDSP_vclr(srcBase, 1, vCount)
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
    let vCount = vDSP_Length(rowBytes)
    let newCompletedRows = totalCompletedCacheRows / 2
    let leftoverRow = totalCompletedCacheRows % 2
    var newTiles: [Tile] = []
    var averagedRow = [UInt8](repeating: 0, count: rowBytes)
    var compactFloatA = [Float](repeating: 0, count: rowBytes)
    var compactFloatB = [Float](repeating: 0, count: rowBytes)
    var half: Float = 0.5
    var one: Float = 1.0

    var pairIndex = 0
    while pairIndex < newCompletedRows {
      let r0 = pairIndex * 2
      let r1 = r0 + 1
      let t0 = tiles[r0 / tileHeight]
      let o0 = (r0 % tileHeight) * rowBytes
      let t1 = tiles[r1 / tileHeight]
      let o1 = (r1 % tileHeight) * rowBytes

      t0.pixels.withUnsafeBufferPointer { p0 in
        t1.pixels.withUnsafeBufferPointer { p1 in
          compactFloatA.withUnsafeMutableBufferPointer { f0 in
            compactFloatB.withUnsafeMutableBufferPointer { f1 in
              averagedRow.withUnsafeMutableBufferPointer { dst in
                guard
                  let p0Base = p0.baseAddress,
                  let p1Base = p1.baseAddress,
                  let f0Base = f0.baseAddress,
                  let f1Base = f1.baseAddress,
                  let dstBase = dst.baseAddress
                else { return }
                vDSP_vfltu8(p0Base.advanced(by: o0), 1, f0Base, 1, vCount)
                vDSP_vfltu8(p1Base.advanced(by: o1), 1, f1Base, 1, vCount)
                vDSP_vadd(f0Base, 1, f1Base, 1, f0Base, 1, vCount)
                vDSP_vsadd(f0Base, 1, &one, f0Base, 1, vCount)
                vDSP_vsmul(f0Base, 1, &half, f0Base, 1, vCount)
                vDSP_vfixu8(f0Base, 1, dstBase, 1, vCount)
              }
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
      pairIndex += 1
    }

    // Scale existing partial row weight by 0.5 and fold any odd trailing completed row into it.
    partialRowRGBA.withUnsafeMutableBufferPointer { dst in
      guard let dstBase = dst.baseAddress else { return }
      vDSP_vsmul(dstBase, 1, &half, dstBase, 1, vCount)
    }
    partialRowWeight *= 0.5

    if leftoverRow == 1 {
      let lastRowIndex = totalCompletedCacheRows - 1
      let sourceTile = tiles[lastRowIndex / tileHeight]
      let sourceOffset = (lastRowIndex % tileHeight) * rowBytes
      sourceTile.pixels.withUnsafeBufferPointer { src in
        floatRowScratchB.withUnsafeMutableBufferPointer { temp in
          partialRowRGBA.withUnsafeMutableBufferPointer { dst in
            guard let srcBase = src.baseAddress, let tempBase = temp.baseAddress, let dstBase = dst.baseAddress else {
              return
            }
            vDSP_vfltu8(srcBase.advanced(by: sourceOffset), 1, tempBase, 1, vCount)
            vDSP_vsma(tempBase, 1, &half, dstBase, 1, dstBase, 1, vCount)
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
    let horizontal = snapshot.axis == .horizontal
    let width = horizontal ? targetHeight : targetWidth
    let height = horizontal ? targetWidth : targetHeight
    let bytesPerRow = width * 4
    let colorSpace = CGColorSpaceCreateDeviceRGB()
    let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue

    guard
      let context = CGContext(
        data: nil,
        width: width,
        height: height,
        bitsPerComponent: 8,
        bytesPerRow: bytesPerRow,
        space: colorSpace,
        bitmapInfo: bitmapInfo
      )
    else {
      return nil
    }

    if horizontal {
      // Undo the clockwise turn while compositing the tiles, not on the main thread.
      context.concatenate(CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: CGFloat(width), ty: 0))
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
