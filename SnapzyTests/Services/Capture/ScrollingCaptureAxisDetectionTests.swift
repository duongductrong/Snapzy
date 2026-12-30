//
//  ScrollingCaptureAxisDetectionTests.swift
//  SnapzyTests
//

import CoreGraphics
import XCTest
@testable import Snapzy

final class ScrollingCaptureAxisDetectionTests: XCTestCase {
  typealias Axis = ScrollingCaptureAxis
  typealias Signature = ScrollingCaptureAutoScrollFrameSignature

  func testWheelDirectionRejectsJitterAndAccountsForShiftWheel() {
    XCTAssertNil(Axis.gesture(x: 0.2, y: 0.1, shift: false))
    XCTAssertNil(Axis.gesture(x: -13, y: -12, shift: false))
    XCTAssertEqual(Axis.gesture(x: 0, y: -55, shift: true), .horizontal)
    XCTAssertEqual(Axis.gesture(x: -77, y: -3, shift: false), .horizontal)
    XCTAssertEqual(Axis.gesture(x: -3, y: -77, shift: false), .vertical)
  }

  func testScrollbarOnEitherEdgeAndAtCornersCanHintButContentDragCannot() {
    let region = CGRect(x: -700, y: 50, width: 560, height: 320)
    var drag = ScrollingCaptureScrollbarDrag()
    for (start, end, expected) in [
      (CGPoint(x: -320, y: 47), CGPoint(x: -275, y: 48), Axis.horizontal),
      (CGPoint(x: -141, y: 243), CGPoint(x: -140, y: 177), .vertical),
      (CGPoint(x: -146, y: 55), CGPoint(x: -255, y: 56), .horizontal)
    ] {
      drag.begin(at: start, in: region, axis: nil, outsideMargin: 30)
      XCTAssertNil(drag.axis)
      XCTAssertTrue(drag.moved(to: end))
      XCTAssertEqual(drag.axis, expected)
      XCTAssertTrue(drag.end())
      XCTAssertNil(drag.axis)
    }
    drag.begin(at: CGPoint(x: -300, y: 200), in: region, axis: nil, outsideMargin: 30)
    XCTAssertFalse(drag.moved(to: CGPoint(x: -215, y: 200)))
    XCTAssertFalse(drag.end())
  }

  func testMotionIgnoresSmallLocalChangesAndHandlesStationaryStrips() throws {
    func signature(x: Int = 0, y: Int = 0, blink: Bool = false) throws -> Signature {
      var pixels = [UInt8]()
      for row in 0..<64 {
        for column in 0..<64 {
          let stationary = row < 9 || column < 7 || column >= 58 || row > 58
          let a = column + (stationary ? 0 : x)
          let b = row + (stationary ? 0 : y)
          let value = a * 317 + b * 211 + (a * b * 17)
          pixels.append(blink && column == 22 && (8...18).contains(row) ? 255 : UInt8(truncatingIfNeeded: value))
        }
      }
      return try XCTUnwrap(Signature(grayscale64x64: pixels))
    }
    let base = try signature()
    XCTAssertNil(Axis.motion(from: base, to: base))
    XCTAssertNil(Axis.motion(from: base, to: try signature(blink: true)))
    XCTAssertNil(Axis.motion(from: base, to: try signature(x: 8, y: 9)))
    for distance in [1, 7, 19, 34] {
      XCTAssertEqual(Axis.motion(from: base, to: try signature(x: distance)), .horizontal)
      XCTAssertEqual(Axis.motion(from: base, to: try signature(y: distance)), .vertical)
    }
  }

  @MainActor
  func testAutoScrollAfterHorizontalHintUsesOriginalAnchor() async throws {
    let store = ScrollingCaptureStitcherStore(queue: DispatchQueue(label: "test.auto.handoff"))
    let document = try XCTUnwrap(TestImageFactory.texturedScrollingFrame(width: 640, height: 320, logicalYOffset: 0))
    store.reset(generation: 1)
    // A horizontal gesture has been observed, but no new content was committed
    // before Auto Scroll took over. Its step already has a direction.
    for offset in [0, 128] {
      let frame = try XCTUnwrap(document.cropping(to: CGRect(x: offset, y: 0, width: 512, height: 320)))
      let result = await store.processFrame(
        generation: 1, image: frame, maxOutputHeight: 32768,
        axis: offset == 0 ? .vertical : .horizontal, detectAxis: offset == 0,
        isScrollbarDrag: false, expectedSignedDeltaPixels: offset == 0 ? nil : -128,
        allowsSettledPartialStep: false, requiresExpectedTravel: true, traceContext: .none
      )
      if offset > 0 {
        XCTAssertEqual(result.previewSnapshot?.axis, .horizontal)
        XCTAssertEqual(result.update?.outputHeight, 640)
      }
    }
  }

  @MainActor
  func testAutomaticAxisKeepsFirstFrameUntilMotionThenLocksAndResets() async throws {
    let store = ScrollingCaptureStitcherStore(queue: DispatchQueue(label: "test.detect.axis"))
    let viewport = CGRect(x: 0, y: 0, width: 512, height: 320)
    for (generation, actual) in [Axis.horizontal, .vertical].enumerated() {
      let model = ScrollingCaptureSessionModel(selectedRect: viewport)
      XCTAssertTrue(model.isDetectingAxis)
      model.selectAxis(.horizontal)
      XCTAssertFalse(model.isDetectingAxis)
      model.selectAxis(nil)
      model.setPhase(.capturing)
      model.setStatus("", guidance: .scrollDownSteadily)
      XCTAssertEqual(model.selectionGuidance.title, L10n.ScrollDirection.instruction)
      let advance = actual == .horizontal ? CGPoint(x: 80, y: 0) : CGPoint(x: 0, y: 65)
      let width = Int(viewport.width + 2 * advance.x)
      let height = Int(viewport.height + 2 * advance.y)
      let document = try XCTUnwrap(TestImageFactory.texturedScrollingFrame(
        width: width, height: height, logicalYOffset: 0
      ))
      store.reset(generation: generation + 1)
      for (index, offset) in [0, 0, 1, 2].enumerated() {
        let rect = viewport.offsetBy(dx: advance.x * CGFloat(offset), dy: advance.y * CGFloat(offset))
        let frame = try XCTUnwrap(document.cropping(to: rect))
        if index == 1 { model.suggestAxis(actual == .horizontal ? .vertical : .horizontal) }
        // The horizontal document consumes a vertical gesture, as in
        // an app that redirects its mouse wheel to a sideways gallery.
        if index == 2, actual == .vertical { model.suggestAxis(actual) }
        if index == 3 {
          model.suggestAxis(actual == .horizontal ? .vertical : .horizontal)
          XCTAssertEqual(model.axis, actual)
        }
        let result = await store.processFrame(
          generation: generation + 1, image: frame, maxOutputHeight: 32_768, axis: model.axis,
          detectAxis: model.isDetectingAxis, isScrollbarDrag: true, expectedSignedDeltaPixels: nil,
          allowsSettledPartialStep: false, requiresExpectedTravel: false, traceContext: .none
        )
        let update = try XCTUnwrap(result.update)
        if let snapshot = result.previewSnapshot { model.acceptAxis(of: snapshot) }
        XCTAssertEqual(update.acceptedFrameCount, offset + 1)
        XCTAssertEqual(model.isDetectingAxis, index < 2)
        if offset > 0 { XCTAssertEqual(model.axis, actual) }
      }
      let rendered = await store.renderFinalMergedImage(
        generation: generation + 1, expectedRevision: 3, traceContext: .none
      )
      let image = try XCTUnwrap(rendered?.image)
      XCTAssertEqual(image.width, width)
      XCTAssertEqual(image.height, height)
      XCTAssertTrue(TestImageFactory.rgbaRows(of: image, rowCount: height) ==
                    TestImageFactory.rgbaRows(of: document, rowCount: height))
    }
  }
}
