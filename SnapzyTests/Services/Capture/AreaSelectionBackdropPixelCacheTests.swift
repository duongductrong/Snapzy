//
//  AreaSelectionBackdropPixelCacheTests.swift
//  SnapzyTests
//
//  The parallel cache must hold the same pixels as a single draw.
//

@testable import Snapzy
import XCTest

final class AreaSelectionBackdropPixelCacheTests: XCTestCase {
  func testBandedBuild_matchesSingleDrawExactly() throws {
    // Odd sizes make the band edges fall between source rows.
    let image = try makePatternImage(width: 1801, height: 1171)
    let single = try XCTUnwrap(AreaSelectionBackdropPixelCache.build(from: image, maxLongEdge: 512, bandCount: 1))

    for bandCount in [2, 3, 8, 10_000] {
      let banded = try XCTUnwrap(
        AreaSelectionBackdropPixelCache.build(from: image, maxLongEdge: 512, bandCount: bandCount)
      )
      XCTAssertEqual(banded.width, single.width)
      XCTAssertEqual(banded.height, single.height)
      XCTAssertTrue(banded.pixels == single.pixels, "\(bandCount) bands changed the pixels")
    }
  }

  /// The pixel layout and wide color profile real display snapshots use.
  func testBandedBuild_matchesSingleDraw_forDisplayP3BGRASnapshot() throws {
    let image = try makePatternImage(
      width: 1801,
      height: 1171,
      space: XCTUnwrap(CGColorSpace(name: CGColorSpace.displayP3)),
      bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
    )
    let single = try XCTUnwrap(AreaSelectionBackdropPixelCache.build(from: image, maxLongEdge: 512, bandCount: 1))
    let banded = try XCTUnwrap(AreaSelectionBackdropPixelCache.build(from: image, maxLongEdge: 512, bandCount: 8))
    XCTAssertTrue(banded.pixels == single.pixels)
  }

  func testBuild_keepsTopRowFirst() throws {
    let image = try makeImage(width: 1600, height: 1000) { context in
      context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
      context.fill(CGRect(x: 0, y: 500, width: 1600, height: 500)) // top half
    }
    let cache = try XCTUnwrap(AreaSelectionBackdropPixelCache.build(from: image))

    XCTAssertEqual(cache.pixels.count, cache.width * cache.height * 4)
    XCTAssertEqual(cache.pixels[0], 255)
    XCTAssertEqual(cache.pixels[(cache.height - 1) * cache.width * 4], 0)
  }

  func testBuild_neverUpscales() throws {
    let cache = try XCTUnwrap(AreaSelectionBackdropPixelCache.build(from: makePatternImage(width: 40, height: 3)))
    XCTAssertEqual(cache.width, 40)
    XCTAssertEqual(cache.height, 3)
  }

  func testFrozenSessionBackdrops_carryThePrebuiltCache() throws {
    let image = try makePatternImage(width: 200, height: 100)
    let snapshot = FrozenDisplaySnapshot(
      displayID: 7,
      screenFrame: CGRect(x: 0, y: 0, width: 200, height: 100),
      scaleFactor: 1,
      colorSpaceName: nil,
      image: image,
      pixelCache: AreaSelectionBackdropPixelCache.build(from: image)
    )
    let session = FrozenAreaCaptureSession.fromSnapshot(snapshot)

    XCTAssertEqual(session.backdrops[7]?.pixelCache?.pixels, snapshot.pixelCache?.pixels)
    XCTAssertEqual(session.backdrop(for: 7)?.pixelCache?.pixels, snapshot.pixelCache?.pixels)
  }

  private func makePatternImage(
    width: Int,
    height: Int,
    space: CGColorSpace = CGColorSpaceCreateDeviceRGB(),
    bitmapInfo: UInt32 = CGImageAlphaInfo.premultipliedLast.rawValue
  ) throws -> CGImage {
    try makeImage(width: width, height: height, space: space, bitmapInfo: bitmapInfo) { context in
      for index in 0 ..< 400 {
        context.setFillColor(CGColor(
          red: CGFloat(index % 7) / 6,
          green: CGFloat(index % 11) / 10,
          blue: CGFloat(index % 13) / 12,
          alpha: 1
        ))
        context.fill(CGRect(
          x: CGFloat((index * 97) % width),
          y: CGFloat((index * 61) % height),
          width: 53.5,
          height: 31.25
        ))
      }
    }
  }

  private func makeImage(
    width: Int,
    height: Int,
    space: CGColorSpace = CGColorSpaceCreateDeviceRGB(),
    bitmapInfo: UInt32 = CGImageAlphaInfo.premultipliedLast.rawValue,
    draw: (CGContext) -> Void
  ) throws -> CGImage {
    let context = try XCTUnwrap(CGContext(
      data: nil,
      width: width,
      height: height,
      bitsPerComponent: 8,
      bytesPerRow: 0,
      space: space,
      bitmapInfo: bitmapInfo
    ))
    context.setFillColor(CGColor(red: 0, green: 0, blue: 0, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    draw(context)
    return try XCTUnwrap(context.makeImage())
  }
}
