//
//  scrolling-capture-accuracy-support.swift
//  Snapzy
//
//  Synthetic corpus and pixel metrics for Scroll Capture accuracy benchmark.
//

import AppKit
import Foundation

enum ScrollAccuracyFrameExpectation {
  case append
  case ignore
}

enum ScrollAccuracyPattern {
  case uniqueRows
  case repeatedBands
}

struct ScrollAccuracyBenchmarkCase {
  let name: String
  let width: Int
  let viewportHeight: Int
  let contentHeight: Int
  let headerHeight: Int
  let footerHeight: Int
  let offsets: [Int]
  let minimumOverallAccuracy: Double
  var pattern: ScrollAccuracyPattern = .uniqueRows
  var repeatPeriod: Int = 48
  var frameExpectations: [ScrollAccuracyFrameExpectation]? = nil
  /// A missing array supplies true travel. A nil entry explicitly omits the prior.
  var expectedDeltas: [Int?]? = nil
  var verifyEncodedRows: Bool = false
  var allowIgnoredFrames: Bool = false
  var allowsSettledPartialStep: Bool = false

  var movingViewportHeight: Int {
    viewportHeight - headerHeight - footerHeight
  }
}

struct ScrollAccuracyMetrics {
  let exactAccuracy: Double
  let overallAccuracy: Double
  let meanAbsoluteError: Double
  let maxSeamError: Double
}

struct ScrollAccuracyBenchmarkResult {
  let name: String
  let frameCount: Int
  let appendedCount: Int
  let failedCount: Int
  let outputHeight: Int
  let expectedHeight: Int
  let metrics: ScrollAccuracyMetrics
  let averageConfidence: Double
  let seamCount: Int
  let wrongAppendCount: Int
  let passed: Bool
}

struct ScrollAccuracyRGBA {
  let width: Int
  let height: Int
  let bytesPerRow: Int
  let pixels: [UInt8]

  init?(cgImage: CGImage) {
    let imageWidth = cgImage.width
    let imageHeight = cgImage.height
    let imageBytesPerRow = imageWidth * 4
    var buffer = [UInt8](repeating: 0, count: imageHeight * imageBytesPerRow)
    let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
    let drew = buffer.withUnsafeMutableBytes { rawBuffer -> Bool in
      guard let baseAddress = rawBuffer.baseAddress else { return false }
      guard let context = CGContext(
        data: baseAddress,
        width: imageWidth,
        height: imageHeight,
        bitsPerComponent: 8,
        bytesPerRow: imageBytesPerRow,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: bitmapInfo
      ) else { return false }
      context.interpolationQuality = .none
      context.draw(cgImage, in: CGRect(x: 0, y: 0, width: imageWidth, height: imageHeight))
      return true
    }
    guard drew else { return nil }
    width = imageWidth
    height = imageHeight
    bytesPerRow = imageBytesPerRow
    pixels = buffer
  }
}

enum ScrollAccuracyFixture {
  static func frame(for benchmark: ScrollAccuracyBenchmarkCase, offset: Int) -> CGImage? {
    makeImage(width: benchmark.width, height: benchmark.viewportHeight) { x, y in
      if y < benchmark.headerHeight {
        return staticPixel(x: x, y: y, salt: 17)
      }

      if y >= benchmark.viewportHeight - benchmark.footerHeight {
        return footerPixel(x: x, viewportRow: y, offset: offset)
      }

      return contentPixel(x: x, logicalY: offset + y - benchmark.headerHeight, pattern: benchmark)
    }
  }

  /// Build from the known page and the intended final viewport. Never use the
  /// stitcher's accepted offset, detected chrome, or tail position as the oracle.
  static func expectedImage(for benchmark: ScrollAccuracyBenchmarkCase, finalOffset: Int? = nil) -> CGImage? {
    let offset = finalOffset ?? benchmark.offsets.last ?? 0
    guard benchmark.movingViewportHeight + offset <= benchmark.contentHeight else { return nil }
    let height = benchmark.viewportHeight + offset
    return makeImage(width: benchmark.width, height: height) { x, y in
      if y < benchmark.headerHeight {
        return staticPixel(x: x, y: y, salt: 17)
      }
      if y >= height - benchmark.footerHeight {
        return footerPixel(x: x, viewportRow: y - offset, offset: offset)
      }
      return contentPixel(x: x, logicalY: y - benchmark.headerHeight, pattern: benchmark)
    }
  }

  // A changing corner identifies the final footer without moving the chrome.
  private static func footerPixel(x: Int, viewportRow: Int, offset: Int) -> (UInt8, UInt8, UInt8) {
    x < 8 ? encodedRowPixel(logicalY: offset) : staticPixel(x: x, y: viewportRow, salt: 91)
  }

  static func rowMarkerFixture(_ rows: [Int]) -> ScrollAccuracyRGBA? {
    guard let image = makeImage(width: 100, height: rows.count, pixel: { _, row in
      encodedRowPixel(logicalY: rows[row])
    }) else { return nil }
    return ScrollAccuracyRGBA(cgImage: image)
  }

  private static func makeImage(
    width: Int,
    height: Int,
    pixel: (_ x: Int, _ y: Int) -> (UInt8, UInt8, UInt8)
  ) -> CGImage? {
    let bytesPerRow = width * 4
    var pixels = [UInt8](repeating: 0, count: height * bytesPerRow)

    for y in 0..<height {
      for x in 0..<width {
        let color = pixel(x, y)
        let index = y * bytesPerRow + x * 4
        pixels[index] = color.0
        pixels[index + 1] = color.1
        pixels[index + 2] = color.2
        pixels[index + 3] = 255
      }
    }

    let data = Data(pixels) as CFData
    guard let provider = CGDataProvider(data: data) else { return nil }
    let bitmapInfo = CGBitmapInfo(rawValue:
      CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
    )
    return CGImage(
      width: width,
      height: height,
      bitsPerComponent: 8,
      bitsPerPixel: 32,
      bytesPerRow: bytesPerRow,
      space: CGColorSpaceCreateDeviceRGB(),
      bitmapInfo: bitmapInfo,
      provider: provider,
      decode: nil,
      shouldInterpolate: false,
      intent: .defaultIntent
    )
  }

  private static func contentPixel(
    x: Int,
    logicalY: Int,
    pattern: ScrollAccuracyBenchmarkCase
  ) -> (UInt8, UInt8, UInt8) {
    switch pattern.pattern {
    case .uniqueRows:
      return uniquePixel(x: x, logicalY: logicalY)
    case .repeatedBands:
      let period = max(8, pattern.repeatPeriod)
      let phase = logicalY % period
      if x >= 40 && x < 96 {
        return encodedRowPixel(logicalY: logicalY)
      }
      return (
        UInt8((phase * 17) % 200 + 20),
        UInt8((phase * 43) % 200 + 20),
        UInt8((phase * 89) % 200 + 20)
      )
    }
  }

  private static func uniquePixel(x: Int, logicalY: Int) -> (UInt8, UInt8, UInt8) {
    let value = UInt64(logicalY) &* 1_103_515_245
      &+ UInt64(x) &* 2_654_435_761
      &+ 0x9E37_79B9_7F4A_7C15
    let mixed = value ^ (value >> 29) ^ (value >> 47)
    return (
      UInt8(truncatingIfNeeded: mixed),
      UInt8(truncatingIfNeeded: mixed >> 11),
      UInt8(truncatingIfNeeded: mixed >> 23)
    )
  }

  private static func encodedRowPixel(logicalY: Int) -> (UInt8, UInt8, UInt8) {
    (
      UInt8((logicalY >> 8) & 0xFF),
      UInt8(logicalY & 0xFF),
      90
    )
  }

  static func encodedLogicalY(from raster: ScrollAccuracyRGBA, row: Int) -> Int? {
    guard row >= 0, row < raster.height, raster.width > 96 else { return nil }
    let markerX = 48
    let index = row * raster.bytesPerRow + markerX * 4
    let r = Int(raster.pixels[index])
    let g = Int(raster.pixels[index + 1])
    let b = raster.pixels[index + 2]
    guard b == 90 else { return nil }
    return (r << 8) | g
  }

  private static func staticPixel(x: Int, y: Int, salt: Int) -> (UInt8, UInt8, UInt8) {
    let value = UInt64(x + salt) &* 97 &+ UInt64(y + salt) &* 53
    return (
      UInt8(truncatingIfNeeded: 36 + value % 120),
      UInt8(truncatingIfNeeded: 42 + (value >> 2) % 110),
      UInt8(truncatingIfNeeded: 48 + (value >> 4) % 100)
    )
  }
}
