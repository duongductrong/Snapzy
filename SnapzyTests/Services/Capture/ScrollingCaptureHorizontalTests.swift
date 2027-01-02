//
//  ScrollingCaptureHorizontalTests.swift
//  SnapzyTests
//

import CoreGraphics
import XCTest
@testable import Snapzy

final class ScrollingCaptureHorizontalTests: XCTestCase {
  func testWideImageKeepsEveryPixelAndPreviewFacesTheSameWay() throws {
    try checkWideImage(isScrollbarDrag: false)
  }

  func testWideImageKeepsEveryPixelWhenDraggingWithoutWheelDeltas() throws {
    try checkWideImage(isScrollbarDrag: true)
  }

  private func checkWideImage(isScrollbarDrag: Bool) throws {
    let viewport = 484
    let height = 272
    let offsets = [0, 53, 151, 198, 263, 388, 447, 535]
    let width = viewport + (offsets.last ?? 0)
    let document = try XCTUnwrap(
      TestImageFactory.texturedScrollingFrame(width: width, height: height, logicalYOffset: 0)
    )
    let stitcher = ScrollingCaptureStitcher(axis: .horizontal)
    var previous = 0
    for offset in offsets {
      let crop = CGRect(x: offset, y: 0, width: viewport, height: height)
      let frame = try XCTUnwrap(document.cropping(to: crop))
      if offset == 0 {
        XCTAssertNotNil(stitcher.start(with: frame))
      } else {
        let update = try XCTUnwrap(stitcher.append(
          frame, maxOutputHeight: 32_768, isScrollbarDrag: isScrollbarDrag,
          expectedSignedDeltaPixels: isScrollbarDrag ? nil : previous - offset, renderMergedImage: false
        ))
        guard case .appended(let distance) = update.outcome else {
          return XCTFail("Failed to align at \(offset) with outcome \(update.outcome)")
        }
        XCTAssertEqual(distance, offset - previous)
      }
      previous = offset
    }
    let output = try XCTUnwrap(stitcher.mergedImage())
    XCTAssertEqual(output.width, width)
    XCTAssertEqual(output.height, height)
    let expected = TestImageFactory.rgbaRows(of: document, rowCount: height)
    XCTAssertTrue(TestImageFactory.rgbaRows(of: output, rowCount: height) == expected)
    let latest = try XCTUnwrap(stitcher.lastAcceptedImage())
    XCTAssertEqual(latest.width, viewport)
    XCTAssertEqual(latest.height, height)
    let lastCrop = try XCTUnwrap(document.cropping(to: CGRect(x: previous, y: 0, width: viewport, height: height)))
    XCTAssertTrue(
      TestImageFactory.rgbaRows(of: latest, rowCount: height)
        == TestImageFactory.rgbaRows(of: lastCrop, rowCount: height)
    )
    let preview = try XCTUnwrap(stitcher.previewImage(maxPixelWidth: width, maxPixelHeight: height))
    XCTAssertEqual(preview.width, width)
    XCTAssertEqual(preview.height, height)
    XCTAssertTrue(TestImageFactory.rgbaRows(of: preview, rowCount: height) == expected)
    let small = try XCTUnwrap(stitcher.previewImage(maxPixelWidth: 380, maxPixelHeight: 150))
    XCTAssertEqual(small.width, 380)
    XCTAssertEqual(small.height, Int((380.0 * Double(height) / Double(width)).rounded()))
  }

  func testFrozenColumnsWiderThanNormalTailAreKeptExactlyOnce() throws {
    let viewport = 720
    let height = 264
    let offsets = [0, 89, 194, 306, 391, 528, 647, 743, 811, 926]
    let document = try XCTUnwrap(TestImageFactory.texturedScrollingFrame(
      width: viewport + (offsets.last ?? 0), height: height, logicalYOffset: 0
    ))
    let leading = 64
    let trailing = 132
    let stitcher = ScrollingCaptureStitcher(axis: .horizontal)
    for offset in offsets {
      let context = try XCTUnwrap(CGContext(
        data: nil, width: viewport, height: height, bitsPerComponent: 8, bytesPerRow: viewport * 4,
        space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
      ))
      // Emulate a frozen first column and a wide total pinned to the right.
      for (start, source, count) in [
        (0, 0, leading),
        (leading, offset + leading, viewport - leading - trailing),
        (viewport - trailing, document.width - trailing, trailing),
      ] {
        let block = try XCTUnwrap(document.cropping(to: CGRect(x: source, y: 0, width: count, height: height)))
        context.draw(block, in: CGRect(x: start, y: 0, width: count, height: height))
      }
      let next = try XCTUnwrap(context.makeImage())
      let update = try XCTUnwrap(stitcher.append(
        next, maxOutputHeight: 32_768, isScrollbarDrag: true, renderMergedImage: false
      ))
      XCTAssertEqual(update.outputHeight, viewport + offset)
    }
    let result = try XCTUnwrap(stitcher.mergedImage())
    XCTAssertEqual(result.width, document.width)
    XCTAssertTrue(
      TestImageFactory.rgbaRows(of: result, rowCount: height)
        == TestImageFactory.rgbaRows(of: document, rowCount: height)
    )
  }

  func testSlowDragKeepsShortFirstAndLastStepsWithoutWheelDeltas() throws {
    let offsets = [0, 7, 28, 45, 59, 75, 99, 129, 295, 304]
    let page = try XCTUnwrap(TestImageFactory.sparseTextScrollingFrame(
      width: 1_024, height: 316, logicalYOffset: 0, lineSpacing: 31, lineHeight: 7
    ))
    let stitcher = ScrollingCaptureStitcher(axis: .horizontal)
    for x in offsets {
      let frame = try XCTUnwrap(page.cropping(to: CGRect(x: x, y: 0, width: 720, height: 316)))
      let update = try XCTUnwrap(stitcher.append(
        frame, maxOutputHeight: 32_768, isScrollbarDrag: true, renderMergedImage: false
      ))
      XCTAssertEqual(update.outputHeight, 720 + x)
    }
    let image = try XCTUnwrap(stitcher.mergedImage())
    XCTAssertTrue(
      TestImageFactory.rgbaRows(of: image, rowCount: page.height)
        == TestImageFactory.rgbaRows(of: page, rowCount: page.height)
    )
  }

  func testARepeatingPatternCannotProvideAUniqueScrollbarOffset() throws {
    func plane(_ offset: Int) -> ScrollingCaptureLumaPlane {
      var pixels = [UInt8]()
      for row in 0..<480 {
        let phase = (row + offset) % 48
        for column in 0..<128 {
          pixels.append(UInt8((phase * 37 + column * 23) % 256))
        }
      }
      return ScrollingCaptureLumaPlane(width: 128, height: 480, pixels: pixels)
    }
    let plan = try XCTUnwrap(ScrollingCaptureOffsetVerifier.plan(previous: plane(0), current: plane(7)))
    XCTAssertEqual(plan.verdict(offset: 7), .verified)
    XCTAssertEqual(plan.verdict(offset: 55), .verified)
    XCTAssertNil(plan.uniqueTranslation())
    let still = try XCTUnwrap(ScrollingCaptureOffsetVerifier.plan(previous: plane(0), current: plane(0)))
    XCTAssertNil(still.uniqueTranslation())
  }

  func testWidthLimitClipsLastStripWithoutChangingImageHeight() throws {
    let page = try XCTUnwrap(TestImageFactory.texturedScrollingFrame(width: 800, height: 192, logicalYOffset: 0))
    let stitcher = ScrollingCaptureStitcher(axis: .horizontal)
    let start = try XCTUnwrap(page.cropping(to: CGRect(x: 0, y: 0, width: 560, height: 192)))
    let end = try XCTUnwrap(page.cropping(to: CGRect(x: 185, y: 0, width: 560, height: 192)))
    _ = stitcher.start(with: start)
    let update = try XCTUnwrap(stitcher.append(end, maxOutputHeight: 672, expectedSignedDeltaPixels: -185))
    guard case .reachedHeightLimit = update.outcome else { return XCTFail("Expected width limit") }
    let image = try XCTUnwrap(update.mergedImage)
    XCTAssertEqual(image.width, 672)
    XCTAssertEqual(image.height, 192)
    let expected = try XCTUnwrap(page.cropping(to: CGRect(x: 0, y: 0, width: 672, height: 192)))
    XCTAssertTrue(
      TestImageFactory.rgbaRows(of: image, rowCount: 192)
        == TestImageFactory.rgbaRows(of: expected, rowCount: 192)
    )
  }

  func testChosenAxisFiltersDiagonalEventsAndRoutesAutoScroll() throws {
    let axis = ScrollingCaptureAxis.horizontal
    XCTAssertEqual(axis.scrollDelta(x: -57, y: 2, shift: false), -57)
    XCTAssertEqual(axis.scrollDelta(x: 2, y: -57, shift: false), 0)
    XCTAssertEqual(axis.scrollDelta(x: 0, y: -37, shift: true), -37)
    XCTAssertEqual(axis.scrollDelta(x: -48, y: 0, shift: true), -48)
    XCTAssertEqual(axis.length(of: CGSize(width: 970, height: 408)), 970)
    for direction in ScrollingCaptureAxis.allCases {
      let event = try XCTUnwrap(direction.makeScrollEvent(source: nil, delta: -8))
      let first = event.getIntegerValueField(.scrollWheelEventPointDeltaAxis1)
      let second = event.getIntegerValueField(.scrollWheelEventPointDeltaAxis2)
      XCTAssertEqual(first, direction == .vertical ? -8 : 0)
      XCTAssertEqual(second, direction == .horizontal ? -8 : 0)
    }
  }

  @MainActor
  func testHorizontalPreviewClearsScrollbarAndControlsWhenSpaceAllows() throws {
    let size = ScrollingCapturePreviewLayout.panelSize(for: nil, axis: .horizontal)
    XCTAssertGreaterThan(size.width, ScrollingCapturePreviewLayout.panelSize(for: nil).width)
    let bounds = CGRect(x: -1280, y: 40, width: 1280, height: 900)
    let top = CGRect(x: -1260, y: 492, width: 1240, height: 367)
    let below = try XCTUnwrap(ScrollingCapturePreviewWindow.horizontalFrame(near: top, size: size, visible: bounds))
    XCTAssertTrue(bounds.contains(below))
    XCTAssertLessThan(below.maxY, top.minY - 32)
    let bottom = CGRect(x: -270, y: 60, width: 250, height: 350)
    let above = try XCTUnwrap(ScrollingCapturePreviewWindow.horizontalFrame(near: bottom, size: size, visible: bounds))
    XCTAssertTrue(bounds.contains(above))
    XCTAssertGreaterThan(above.minY, bottom.maxY + 64)
    XCTAssertNil(ScrollingCapturePreviewWindow.horizontalFrame(near: bounds, size: size, visible: bounds))
  }

  @MainActor
  func testDirectionLocksAtStartAndDefaultsToVerticalForEachSelection() {
    let model = ScrollingCaptureSessionModel(selectedRect: CGRect(x: 0, y: 0, width: 720, height: 300))
    XCTAssertEqual(model.axis, .vertical)
    model.selectAxis(.horizontal)
    XCTAssertEqual(model.axis, .horizontal)
    model.setPhase(.capturing)
    model.selectAxis(.vertical)
    XCTAssertEqual(model.axis, .horizontal)
    model.setStatus("Ready", guidance: .scrollDownSteadily)
    XCTAssertEqual(model.selectionGuidance.title, L10n.ScrollingCapture.scrollRight)
    XCTAssertEqual(model.selectionGuidance.detail, L10n.ScrollingCapture.dragScrollbar)
    model.setStatus("Limit", guidance: .heightLimitReached)
    XCTAssertEqual(model.selectionGuidance.title, L10n.ScrollingCapture.widthLimit)
  }
}
