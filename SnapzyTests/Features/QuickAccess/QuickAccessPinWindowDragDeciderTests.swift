//
//  QuickAccessPinWindowDragDeciderTests.swift
//  SnapzyTests
//
//  Regression coverage for immediate, single-owner pin-window dragging.
//

import AppKit
@testable import Snapzy
import XCTest

final class QuickAccessPinWindowDragDeciderTests: XCTestCase {
  private let threshold = PinWindowDragDecider.movementThreshold

  func testIdleDeciderNeverMoves() {
    var decider = PinWindowDragDecider()

    XCTAssertEqual(drag(&decider, to: NSPoint(x: 500, y: 500)), .forward)
    XCTAssertFalse(decider.ownsGesture)
    XCTAssertFalse(decider.isWindowDriven)
  }

  func testTrackingOwnsGestureBeforeMovementThreshold() {
    var decider = makeTrackingDecider()

    XCTAssertEqual(drag(&decider, to: NSPoint(x: 450 + threshold - 1, y: 450)), .forward)
    XCTAssertTrue(decider.ownsGesture, "A background press must not leak into the content click path")
    XCTAssertTrue(decider.isWindowDriven)
    XCTAssertFalse(decider.isManual)
  }

  func testFirstEventAtThresholdMovesImmediatelyWithoutFallbackDelay() {
    var decider = makeTrackingDecider()

    XCTAssertEqual(
      drag(&decider, to: NSPoint(x: 450 + threshold, y: 450), timestamp: 0.001),
      .move(to: NSPoint(x: 400 + threshold, y: 400))
    )
    XCTAssertTrue(decider.isManual)
    XCTAssertTrue(decider.ownsGesture)
  }

  func testFirstCoalescedEventMovesWholeDistanceImmediately() {
    var decider = makeTrackingDecider()

    XCTAssertEqual(
      drag(&decider, to: NSPoint(x: 650, y: 370), timestamp: 0.001),
      .move(to: NSPoint(x: 600, y: 320))
    )
  }

  func testMovementThresholdUsesBothAxes() {
    var decider = makeTrackingDecider()

    XCTAssertEqual(drag(&decider, to: NSPoint(x: 453, y: 453)), .move(to: NSPoint(x: 403, y: 403)))
  }

  func testFrameAdjustmentBeforeThresholdDoesNotHandGestureAway() {
    var decider = makeTrackingDecider()

    XCTAssertEqual(
      drag(&decider, to: NSPoint(x: 470, y: 450), currentFrameOrigin: NSPoint(x: 500, y: 400)),
      .move(to: NSPoint(x: 420, y: 400))
    )
    XCTAssertTrue(decider.ownsGesture)
  }

  func testManualKeepsOwnershipWhenSystemRepositionsFrame() {
    var decider = makeTrackingDecider()
    _ = drag(&decider, to: NSPoint(x: 460, y: 450))

    XCTAssertEqual(
      drag(&decider, to: NSPoint(x: -20, y: 100), currentFrameOrigin: NSPoint(x: 0, y: 50)),
      .move(to: NSPoint(x: -70, y: 50))
    )
    XCTAssertTrue(decider.isManual)
  }

  func testRepeatedMovesAndDirectionChangesDoNotAccumulateDrift() {
    var decider = makeTrackingDecider()
    var frame = NSPoint(x: 400, y: 400)

    for point in [
      NSPoint(x: 460.5, y: 450.25),
      NSPoint(x: -120.25, y: 130.5),
      NSPoint(x: -240.75, y: -80.25),
      NSPoint(x: 451, y: 449),
      NSPoint(x: 450, y: 450),
    ] {
      let target = NSPoint(x: point.x - 50, y: point.y - 50)
      XCTAssertEqual(drag(&decider, to: point, currentFrameOrigin: frame), .move(to: target))
      frame = target
    }
  }

  func testEndReleasesOwnershipAndFurtherMovesDoNothing() {
    var decider = makeTrackingDecider()
    _ = drag(&decider, to: NSPoint(x: 460, y: 450))

    decider.end()

    XCTAssertFalse(decider.ownsGesture)
    XCTAssertFalse(decider.isWindowDriven)
    XCTAssertEqual(drag(&decider, to: NSPoint(x: 500, y: 500)), .forward)
  }

  func testFreshBeginAfterMissedMouseUpUsesNewGrabPoint() {
    var decider = makeTrackingDecider()
    _ = drag(&decider, to: NSPoint(x: 460, y: 450))
    decider.begin(
      startScreenPoint: NSPoint(x: 560, y: 540),
      grabOffset: NSPoint(x: 60, y: 40),
      initialFrameOrigin: NSPoint(x: 500, y: 500)
    )

    XCTAssertEqual(
      drag(&decider, to: NSPoint(x: 590, y: 540), currentFrameOrigin: NSPoint(x: 500, y: 500)),
      .move(to: NSPoint(x: 530, y: 500))
    )
  }

  private func makeTrackingDecider() -> PinWindowDragDecider {
    var decider = PinWindowDragDecider()
    decider.begin(
      startScreenPoint: NSPoint(x: 450, y: 450),
      grabOffset: NSPoint(x: 50, y: 50),
      initialFrameOrigin: NSPoint(x: 400, y: 400)
    )
    return decider
  }

  private func drag(
    _ decider: inout PinWindowDragDecider,
    to point: NSPoint,
    currentFrameOrigin: NSPoint = NSPoint(x: 400, y: 400),
    timestamp: TimeInterval = 0
  ) -> PinWindowDragDecider.Action {
    decider.dragged(screenPoint: point, currentFrameOrigin: currentFrameOrigin, timestamp: timestamp)
  }
}
