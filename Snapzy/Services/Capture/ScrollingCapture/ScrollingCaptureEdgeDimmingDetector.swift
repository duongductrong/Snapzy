//
//  ScrollingCaptureEdgeDimmingDetector.swift
//  Snapzy
//
//  Measures how deep a page fades or dims content near the bottom edge of a
//  scrolling viewport, so stitched strips can be cut from above that band.
//

import Accelerate
import CoreGraphics
import Foundation

/// 8-bit luma copy of a frame for cheap row comparisons.
/// Row 0 is the top row of the image.
nonisolated struct ScrollingCaptureLumaPlane {
  let width: Int
  let height: Int
  private let pixels: [UInt8]

  init(width: Int, height: Int, pixels: [UInt8]) {
    self.width = width
    self.height = height
    self.pixels = pixels
  }

  /// Builds the plane from a premultiplied RGBA buffer whose first row is the
  /// top row of the image.
  init(rgbaPixels: [UInt8], width: Int, height: Int, bytesPerRow: Int) {
    guard width > 0, height > 0 else {
      self.init(width: max(0, width), height: max(0, height), pixels: [])
      return
    }
    var luma = [UInt8](repeating: 0, count: width * height)
    // Hardware-accelerated integer matrix multiply matches
    // (R * 299 + G * 587 + B * 114) / 1000 bit-for-bit while running ~85x
    // faster than a pure-Swift per-pixel loop in Debug (-Onone) builds.
    let matrix: [Int16] = [299, 587, 114, 0]
    let acceleratedSucceeded: Bool = rgbaPixels.withUnsafeBufferPointer { src in
      luma.withUnsafeMutableBufferPointer { dst in
        guard
          let srcBase = src.baseAddress,
          let dstBase = dst.baseAddress,
          src.count >= (height - 1) * bytesPerRow + width * 4
        else { return false }
        var srcBuffer = vImage_Buffer(
          data: UnsafeMutableRawPointer(mutating: srcBase),
          height: vImagePixelCount(height),
          width: vImagePixelCount(width),
          rowBytes: bytesPerRow
        )
        var dstBuffer = vImage_Buffer(
          data: dstBase,
          height: vImagePixelCount(height),
          width: vImagePixelCount(width),
          rowBytes: width
        )
        let err = vImageMatrixMultiply_ARGB8888ToPlanar8(
          &srcBuffer,
          &dstBuffer,
          matrix,
          1000,
          nil,
          0,
          vImage_Flags(kvImageNoFlags)
        )
        return err == kvImageNoError
      }
    }
    if !acceleratedSucceeded {
      rgbaPixels.withUnsafeBufferPointer { src in
        luma.withUnsafeMutableBufferPointer { dst in
          guard let srcBase = src.baseAddress, let dstBase = dst.baseAddress else { return }
          var y = 0
          while y < height {
            let sourceRow = y * bytesPerRow
            let destinationRow = y * width
            var x = 0
            while x < width {
              let index = sourceRow + x * 4
              let value =
                Int(srcBase[index]) * 299 +
                Int(srcBase[index + 1]) * 587 +
                Int(srcBase[index + 2]) * 114
              dstBase[destinationRow + x] = UInt8(value / 1000)
              x += 1
            }
            y += 1
          }
        }
      }
    }
    self.init(width: width, height: height, pixels: luma)
  }

  init?(cgImage: CGImage) {
    let width = cgImage.width
    let height = cgImage.height
    guard width > 0, height > 0 else { return nil }

    var buffer = [UInt8](repeating: 0, count: width * height)
    let drew = buffer.withUnsafeMutableBytes { rawBuffer -> Bool in
      guard
        let context = CGContext(
          data: rawBuffer.baseAddress,
          width: width,
          height: height,
          bitsPerComponent: 8,
          bytesPerRow: width,
          space: CGColorSpaceCreateDeviceGray(),
          bitmapInfo: CGImageAlphaInfo.none.rawValue
        )
      else {
        return false
      }
      // The bitmap buffer starts at the image's top-left pixel even though the
      // context draws with a bottom-left origin, so no flip is needed.
      context.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))
      return true
    }
    guard drew else { return nil }
    self.init(width: width, height: height, pixels: buffer)
  }

  func value(x: Int, y: Int) -> Int {
    guard x >= 0, y >= 0, x < width, y < height else { return 0 }
    return Int(pixels[y * width + x])
  }

  func withUnsafePixels<R>(_ body: (UnsafeBufferPointer<UInt8>) -> R) -> R {
    pixels.withUnsafeBufferPointer(body)
  }
}

nonisolated enum ScrollingCaptureEdgeDimmingDetector {
  /// Mean luma difference above which a row counts as drawn differently.
  static let differenceThreshold = 5.0
  /// Contrast a sample needs along its row before it says anything; flat
  /// background reads the same whether it is dimmed or not.
  static let contrastFloor = 12
  /// Contrasty samples a row needs before it is judged at all.
  static let minimumContrastySamples = 6
  /// Undimmed rows tolerated inside the band before it is called finished, so
  /// a paragraph gap inside a faded region does not end the measurement.
  static let maximumGapRows = 60

  /// Content near the bottom of `previous` sits `offset` rows higher in
  /// `current`. Where the two copies disagree, the page drew that content
  /// differently while it was near the edge.
  ///
  /// - Returns: rows above the bottom of the content area that the page draws
  ///   differently, or nil when the frames cannot answer.
  static func dimmedDepth(
    previous: ScrollingCaptureLumaPlane,
    current: ScrollingCaptureLumaPlane,
    offset: Int,
    headerHeight: Int = 0,
    footerHeight: Int = 0,
    xStart: Int = 0,
    xEnd: Int? = nil,
    maximumFraction: Double = 0.4
  ) -> Int? {
    guard offset > 0, previous.width == current.width, previous.height == current.height else {
      return nil
    }

    let columnStart = max(0, xStart)
    let columnEnd = min(previous.width, xEnd ?? previous.width)
    let columnSpan = columnEnd - columnStart
    guard columnSpan > 1 else { return nil }

    let bottom = previous.height - footerHeight
    let limit = min(
      Int(Double(previous.height) * maximumFraction),
      bottom - headerHeight - offset
    )
    guard limit > 0 else { return nil }
    let columnStep = max(1, columnSpan / 80)

    let width = previous.width
    return previous.withUnsafePixels { prevPixels in
      current.withUnsafePixels { currPixels in
        guard let prevBase = prevPixels.baseAddress, let currBase = currPixels.baseAddress else {
          return 0
        }

        /// nil when the row carries too little contrast to judge.
        func wasDrawnDifferently(rowInPrevious row: Int) -> Bool? {
          let matchingRow = row - offset
          guard matchingRow >= headerHeight else { return nil }

          let prevRowOffset = row * width
          let currRowOffset = matchingRow * width
          var contrasty = 0
          var total = 0
          var column = columnStart
          while column < columnEnd {
            let value = Int(prevBase[prevRowOffset + column])
            let nextCol = column + columnStep < columnEnd ? column + columnStep : columnEnd - 1
            let neighbour = Int(prevBase[prevRowOffset + nextCol])
            let contrast = value >= neighbour ? value - neighbour : neighbour - value
            if contrast >= contrastFloor {
              contrasty += 1
              let currVal = Int(currBase[currRowOffset + column])
              total += value >= currVal ? value - currVal : currVal - value
            }
            column += columnStep
          }
          guard contrasty >= minimumContrastySamples else { return nil }
          return Double(total) / Double(contrasty) > differenceThreshold
        }

        var depth = 0
        var gap = 0
        var rowsUp = 0
        while rowsUp < limit {
          switch wasDrawnDifferently(rowInPrevious: bottom - 1 - rowsUp) {
          case .some(true):
            depth = rowsUp + 1
            gap = 0
          case .some(false):
            gap += 1
            if gap > maximumGapRows { return depth }
          case .none:
            break
          }
          rowsUp += 1
        }
        return depth
      }
    }
  }
}
