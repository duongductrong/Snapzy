//
//  ScrollingCaptureStickyEdgesTests.swift
//  SnapzyTests
//
//  Unit tests for fixed header/footer detection in scrolling capture.
//

import CoreGraphics
import XCTest
@testable import Snapzy

final class ScrollingCaptureStickyEdgesTests: XCTestCase {

  private let width = 240
  private let height = 400

  // MARK: - Detector

  func testAccumulator_findsFullWidthHeaderAndFooter() throws {
    var votes = ScrollingCaptureStickyEdgeAccumulator()
    for index in 0..<4 {
      votes.add(
        ScrollingCaptureStickyEdgeDetector.chromeRows(
          previous: try lumaPlane(offset: index * 40, header: 50, footer: 30),
          current: try lumaPlane(offset: (index + 1) * 40, header: 50, footer: 30)
        )
      )
    }

    let edges = votes.edges(frameHeight: height)

    XCTAssertGreaterThanOrEqual(edges.top, 50)
    XCTAssertLessThanOrEqual(edges.top, 50 + ScrollingCaptureStickyEdgeAccumulator.bandMargin)
    XCTAssertGreaterThanOrEqual(edges.bottom, 30)
    XCTAssertLessThanOrEqual(edges.bottom, 30 + ScrollingCaptureStickyEdgeAccumulator.bandMargin)
  }

  func testAccumulator_findsPartialWidthFooterChrome() throws {
    var votes = ScrollingCaptureStickyEdgeAccumulator()
    for index in 0..<4 {
      votes.add(
        ScrollingCaptureStickyEdgeDetector.chromeRows(
          previous: try lumaPlane(offset: index * 40, header: 0, footer: 40, footerChromeWidth: width / 2),
          current: try lumaPlane(offset: (index + 1) * 40, header: 0, footer: 40, footerChromeWidth: width / 2)
        )
      )
    }

    let edges = votes.edges(frameHeight: height)

    XCTAssertEqual(edges.top, 0)
    XCTAssertGreaterThanOrEqual(edges.bottom, 40)
  }

  func testAccumulator_needsRepeatedVotes() throws {
    var votes = ScrollingCaptureStickyEdgeAccumulator()
    votes.add(
      ScrollingCaptureStickyEdgeDetector.chromeRows(
        previous: try lumaPlane(offset: 0, header: 50, footer: 30),
        current: try lumaPlane(offset: 40, header: 50, footer: 30)
      )
    )

    XCTAssertEqual(votes.edges(frameHeight: height), .none)
  }

  func testDetect_scrollingContentHasNoChrome() throws {
    let edges = ScrollingCaptureStickyEdgeDetector.detect(
      previous: try lumaPlane(offset: 0, header: 0, footer: 0),
      current: try lumaPlane(offset: 40, header: 0, footer: 0)
    )

    XCTAssertEqual(edges, .none)
  }

  // MARK: - Stitcher

  func testStitch_keepsPaddedFormFooterOnlyAtTheEnd() throws {
    // A thin divider and a button surrounded by blank padding (#820). The
    // button is too narrow to be reliable evidence for the chrome detector.
    func frame(offset: Int, height: Int) throws -> CGImage {
      let content = try XCTUnwrap(TestImageFactory.texturedScrollingFrame(
        width: width, height: height, logicalYOffset: offset
      ))
      let context = try XCTUnwrap(CGContext(
        data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
        space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
      ))
      context.draw(content, in: CGRect(x: 0, y: 0, width: width, height: height))
      context.setFillColor(gray: 0.15, alpha: 1)
      context.fill(CGRect(x: 0, y: 0, width: width, height: 120))
      context.setFillColor(gray: 0.8, alpha: 1)
      context.fill(CGRect(x: 0, y: 118, width: width, height: 2))
      context.fill(CGRect(x: width - 72, y: 32, width: 60, height: 54))
      return try XCTUnwrap(context.makeImage())
    }

    let stitcher = ScrollingCaptureStitcher()
    let viewport = 600
    let step = 96
    _ = stitcher.start(with: try frame(offset: 0, height: viewport))
    for index in 1...9 {
      let update = try XCTUnwrap(stitcher.append(
        try frame(offset: index * step, height: viewport),
        maxOutputHeight: 10_000, expectedSignedDeltaPixels: step, renderMergedImage: false
      ))
      XCTAssertEqual(update.outputHeight, viewport + index * step)
    }
    let result = try XCTUnwrap(stitcher.mergedImage())
    let reference = try frame(offset: 0, height: viewport + 9 * step)
    XCTAssertTrue(TestImageFactory.rgbaRows(of: result, rowCount: result.height)
      == TestImageFactory.rgbaRows(of: reference, rowCount: reference.height))
  }

  func testStitch_keepsHeaderOnceAtTopAndFooterOnceAtEnd() throws {
    let merged = try stitch(header: 50, footer: 30, footerChromeWidth: nil, step: 40, steps: 8)
    let reference = try XCTUnwrap(
      TestImageFactory.chromeScrollingFrame(
        width: width,
        height: height + 40 * 8,
        logicalYOffset: 0,
        headerHeight: 50,
        footerHeight: 30
      )
    )

    XCTAssertEqual(merged.height, reference.height)
    XCTAssertEqual(
      TestImageFactory.rgbaRows(of: merged, rowCount: merged.height),
      TestImageFactory.rgbaRows(of: reference, rowCount: reference.height)
    )
  }

  func testStitch_floatingBannerIsNotRepeated() throws {
    let merged = try stitch(header: 0, footer: 40, footerChromeWidth: width / 2, step: 40, steps: 8)
    let reference = try XCTUnwrap(
      TestImageFactory.chromeScrollingFrame(
        width: width,
        height: height + 40 * 8,
        logicalYOffset: 0,
        headerHeight: 0,
        footerHeight: 40,
        footerChromeWidth: width / 2
      )
    )

    XCTAssertEqual(merged.height, reference.height)
    XCTAssertEqual(
      TestImageFactory.rgbaRows(of: merged, rowCount: merged.height),
      TestImageFactory.rgbaRows(of: reference, rowCount: reference.height)
    )
  }

  // MARK: - Helpers

  private struct StitchFailure: Error {}

  private func stitch(
    header: Int,
    footer: Int,
    footerChromeWidth: Int?,
    step: Int,
    steps: Int
  ) throws -> CGImage {
    let stitcher = ScrollingCaptureStitcher()
    _ = stitcher.start(
      with: try frame(offset: 0, header: header, footer: footer, footerChromeWidth: footerChromeWidth)
    )

    for index in 1...steps {
      let update = try XCTUnwrap(
        stitcher.append(
          try frame(offset: index * step, header: header, footer: footer, footerChromeWidth: footerChromeWidth),
          maxOutputHeight: 10_000,
          expectedSignedDeltaPixels: step
        )
      )
      guard case .appended(let deltaY) = update.outcome else {
        XCTFail("Step \(index) did not append: \(update.outcome)")
        throw StitchFailure()
      }
      XCTAssertEqual(deltaY, step)
    }

    return try XCTUnwrap(stitcher.mergedImage())
  }

  private func frame(offset: Int, header: Int, footer: Int, footerChromeWidth: Int? = nil) throws -> CGImage {
    try XCTUnwrap(
      TestImageFactory.chromeScrollingFrame(
        width: width,
        height: height,
        logicalYOffset: offset,
        headerHeight: header,
        footerHeight: footer,
        footerChromeWidth: footerChromeWidth
      )
    )
  }

  private func lumaPlane(
    offset: Int,
    header: Int,
    footer: Int,
    footerChromeWidth: Int? = nil
  ) throws -> ScrollingCaptureLumaPlane {
    try XCTUnwrap(
      ScrollingCaptureLumaPlane(
        cgImage: try frame(offset: offset, header: header, footer: footer, footerChromeWidth: footerChromeWidth)
      )
    )
  }
}
