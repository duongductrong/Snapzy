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

  @MainActor
  func testGenerate_largePNG_returnsDownsampledRetinaThumbnail() async throws {
    let url = FileManager.default.temporaryDirectory
      .appendingPathComponent("thumbnail-\(UUID().uuidString).png")
    defer { try? FileManager.default.removeItem(at: url) }
    try writePNG(to: url, width: 2400, height: 1200)

    // The async API chooses its screen after it starts. With mixed-scale
    // displays, main can change across that suspension; either attached scale
    // is valid. Exact scale math is covered by the pure sizing tests above.
    let scales = Set(NSScreen.screens.map { max(1, $0.backingScaleFactor) } + [1])
    let result = await ThumbnailGenerator.generate(from: url)
    let thumbnail = try XCTUnwrap(result.thumbnail)
    XCTAssertNil(result.duration)
    XCTAssertEqual(thumbnail.size.width, 200, accuracy: 0.5)
    XCTAssertEqual(thumbnail.size.height, 100, accuracy: 0.5)

    let rep = try XCTUnwrap(thumbnail.representations.first)
    XCTAssertTrue(
      scales.contains { abs(CGFloat(rep.pixelsWide) - 200 * $0) <= 1 },
      "Decoded width \(rep.pixelsWide) must match an attached display scale \(scales), not the full source"
    )
    XCTAssertEqual(CGFloat(rep.pixelsHigh), CGFloat(rep.pixelsWide) / 2, accuracy: 1)
  }

  @MainActor
  func testGenerate_preparedPixelsKeepPNGSizeAndInvalidDataFallsBackToFile() async throws {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("preview-\(UUID().uuidString).png")
    defer { try? FileManager.default.removeItem(at: url) }
    try writePNG(to: url, width: 600, height: 300)
    // Distinct colors make it observable which source was decoded.
    let red = try XCTUnwrap(TestImageFactory.solidColor(width: 600, height: 300, red: 255, green: 0, blue: 0))
    let tiff = try XCTUnwrap(NSBitmapImageRep(cgImage: red).tiffRepresentation)

    let cached = await ThumbnailGenerator.generate(from: url, previewTIFF: tiff)
    let fallback = await ThumbnailGenerator.generate(from: url, previewTIFF: Data([0, 1, 2]))
    let expected = await ThumbnailGenerator.generate(from: url)

    func centerColor(_ result: ThumbnailResult) throws -> NSColor {
      let data = try XCTUnwrap(result.thumbnail?.tiffRepresentation)
      let rep = try XCTUnwrap(NSBitmapImageRep(data: data))
      return try XCTUnwrap(rep.colorAt(x: rep.pixelsWide / 2, y: rep.pixelsHigh / 2)?.usingColorSpace(.sRGB))
    }
    XCTAssertEqual(cached.thumbnail?.size, CGSize(width: 200, height: 100))
    XCTAssertEqual(cached.thumbnail?.size, expected.thumbnail?.size)
    XCTAssertGreaterThan(try centerColor(cached).redComponent, 0.9)
    XCTAssertEqual(try centerColor(fallback), try centerColor(expected))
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
