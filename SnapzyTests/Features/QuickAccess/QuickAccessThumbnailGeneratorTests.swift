//
//  QuickAccessThumbnailGeneratorTests.swift
//  SnapzyTests
//
//  Size rules and decode output of the ImageIO-based Quick Access thumbnail path (#832).
//

import AppKit
import ImageIO
@testable import Snapzy
import UniformTypeIdentifiers
import XCTest

final class QuickAccessThumbnailGeneratorTests: XCTestCase {
  func testDisplaySize_retinaCaptureWithoutDPI_usesScreenScaleThenFits() {
    let size = ThumbnailGenerator.thumbnailDisplaySize(
      pixelSize: CGSize(width: 2940, height: 1912), dpi: nil, maxSize: 200, screenScale: 2
    )
    XCTAssertEqual(size.width, 200, accuracy: 0.01)
    XCTAssertEqual(size.height, 1912.0 / 2940.0 * 200, accuracy: 0.01)
  }

  func testDisplaySize_144DPICapture_usesDPIForLogicalSize() {
    let size = ThumbnailGenerator.thumbnailDisplaySize(
      pixelSize: CGSize(width: 300, height: 100), dpi: 144, maxSize: 200, screenScale: 1
    )
    XCTAssertEqual(size, CGSize(width: 150, height: 50), "logical 150x50 pt fits, so it is not scaled")
  }

  func testDisplaySize_smallCapture_isNeverUpscaled() {
    let size = ThumbnailGenerator.thumbnailDisplaySize(
      pixelSize: CGSize(width: 120, height: 80), dpi: 72, maxSize: 200, screenScale: 2
    )
    XCTAssertEqual(size, CGSize(width: 60, height: 40))
  }

  func testDisplaySize_portraitCapture_fitsLongestSide() {
    let size = ThumbnailGenerator.thumbnailDisplaySize(
      pixelSize: CGSize(width: 1000, height: 4000), dpi: nil, maxSize: 200, screenScale: 1
    )
    XCTAssertEqual(size.width, 50, accuracy: 0.01)
    XCTAssertEqual(size.height, 200, accuracy: 0.01)
  }

  func testGenerate_largePNG_returnsDownsampledRetinaThumbnail() async throws {
    let url = FileManager.default.temporaryDirectory
      .appendingPathComponent("thumbnail-\(UUID().uuidString).png")
    defer { try? FileManager.default.removeItem(at: url) }
    try writePNG(to: url, width: 2400, height: 1200)

    let result = await ThumbnailGenerator.generate(from: url)
    let thumbnail = try XCTUnwrap(result.thumbnail)
    XCTAssertNil(result.duration)
    XCTAssertEqual(thumbnail.size.width, 200, accuracy: 0.5)
    XCTAssertEqual(thumbnail.size.height, 100, accuracy: 0.5)

    let scale = max(1, NSScreen.main?.backingScaleFactor ?? 1)
    let rep = try XCTUnwrap(thumbnail.representations.first)
    XCTAssertEqual(CGFloat(rep.pixelsWide), 200 * scale, accuracy: 1, "decoded at display pixels, not full size")
  }

  func testGenerate_missingFile_returnsNil() async {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("missing-\(UUID().uuidString).png")
    let result = await ThumbnailGenerator.generate(from: url)
    XCTAssertNil(result.thumbnail)
  }

  private func writePNG(to url: URL, width: Int, height: Int) throws {
    let context = try XCTUnwrap(CGContext(
      data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ))
    context.setFillColor(NSColor.systemTeal.cgColor)
    context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    let image = try XCTUnwrap(context.makeImage())
    let destination = try XCTUnwrap(
      CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)
    )
    CGImageDestinationAddImage(destination, image, nil)
    XCTAssertTrue(CGImageDestinationFinalize(destination))
  }
}
