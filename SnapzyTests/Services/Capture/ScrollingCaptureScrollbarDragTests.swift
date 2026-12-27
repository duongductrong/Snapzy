//
//  ScrollingCaptureScrollbarDragTests.swift
//  SnapzyTests
//

import CoreGraphics
import XCTest
@testable import Snapzy

final class ScrollingCaptureScrollbarDragTests: XCTestCase {
  // Include negative coordinates for a display to the left of the primary display.
  private let area = CGRect(x: -670, y: 200, width: 520, height: 310)

  func testVerticalDragPreservesShortFinalStepWithoutWheelDeltas() throws {
    let viewport = 480
    let offsets = [0, 68, 151, 214, 325, 328]
    let document = try XCTUnwrap(TestImageFactory.texturedScrollingFrame(
      width: 320, height: viewport + (offsets.last ?? 0), logicalYOffset: 0
    ))
    let stitcher = ScrollingCaptureStitcher()
    for offset in offsets {
      let frame = try XCTUnwrap(document.cropping(to: CGRect(x: 0, y: offset, width: document.width, height: viewport)))
      let update = try XCTUnwrap(stitcher.append(
        frame, maxOutputHeight: 32_768, isScrollbarDrag: true, renderMergedImage: false
      ))
      XCTAssertEqual(update.outputHeight, viewport + offset)
    }
    let result = try XCTUnwrap(stitcher.mergedImage())
    XCTAssertEqual(result.height, document.height)
    XCTAssertTrue(
      TestImageFactory.rgbaRows(of: result, rowCount: result.height)
        == TestImageFactory.rgbaRows(of: document, rowCount: document.height)
    )
  }

  func testDragMayStartOnOverlayOrJustOutsideCropAndLeaveIt() {
    var drag = ScrollingCaptureScrollbarDrag()
    for y in [181.0, 207.0, 517.0] {
      drag.begin(at: CGPoint(x: -507, y: y), in: area, axis: .horizontal, outsideMargin: 32)
      XCTAssertTrue(drag.moved(to: CGPoint(x: -506, y: y)))
      XCTAssertTrue(drag.moved(to: CGPoint(x: -405, y: y - 50)))
      XCTAssertFalse(drag.moved(to: CGPoint(x: -405, y: y - 55)))
      XCTAssertTrue(drag.end())
      XCTAssertFalse(drag.end())
      XCTAssertFalse(drag.moved(to: CGPoint(x: -302, y: y)))
    }
    for x in [-677.0, -656.0, -156.0, -121.0] {
      drag.begin(at: CGPoint(x: x, y: 477), in: area, axis: .vertical, outsideMargin: 32)
      XCTAssertTrue(drag.moved(to: CGPoint(x: x, y: 455)))
      XCTAssertTrue(drag.end())
    }
  }

  func testClickContentSelectionOffAxisDragAndDistantMouseDownDoNotScroll() {
    var drag = ScrollingCaptureScrollbarDrag()
    let start = CGPoint(x: area.midX, y: area.minY - 10)
    drag.begin(at: start, in: area, axis: .horizontal, outsideMargin: 32)
    XCTAssertFalse(drag.end())
    for point in [CGPoint(x: area.midX, y: area.midY), CGPoint(x: area.midX, y: 155),
                  CGPoint(x: area.minX - 1, y: area.minY - 4)] {
      drag.begin(at: point, in: area, axis: .horizontal, outsideMargin: 32)
      XCTAssertFalse(drag.moved(to: CGPoint(x: point.x + 60, y: point.y)))
      XCTAssertFalse(drag.end())
    }
    drag.begin(at: start, in: area, axis: .horizontal, outsideMargin: 32)
    XCTAssertFalse(drag.moved(to: CGPoint(x: start.x, y: start.y + 20)))
    XCTAssertFalse(drag.moved(to: CGPoint(x: start.x + 30, y: start.y)))
    XCTAssertFalse(drag.end())
  }

  func testDragUsesFirstOverlappingFrameWithoutTreatingThumbTravelAsScrollDistance() throws {
    let engine = anchoredEngine()
    engine.recordScrollbarDrag(at: 1.1, ended: false)
    engine.recordScrollbarDrag(at: 1.2, ended: false)
    let frames: [ScrollingCaptureFrameCandidateMetadata] = [
      .init(sequenceNumber: 2, capturedAt: 1.05),
      .init(sequenceNumber: 3, capturedAt: 1.12),
      .init(sequenceNumber: 4, capturedAt: 1.16),
      .init(sequenceNumber: 5, capturedAt: 1.23),
    ]
    let first = try XCTUnwrap(plan(engine, at: 1.24, frames: frames))
    XCTAssertEqual(first.preferredFrameSequence, 3)
    XCTAssertNil(first.expectedSignedDeltaPixels)
    XCTAssertFalse(first.isIdleFlush)
    engine.markCommitStarted()
    engine.recordScrollbarDrag(at: 1.25, ended: true)
    complete(engine, outcome: .ignoredNoMovement, sequence: 3, at: 1.12)
    XCTAssertEqual(plan(engine, at: 1.26, frames: frames)?.preferredFrameSequence, 4)
    complete(engine, outcome: .appended(deltaY: 192), sequence: 4, at: 1.16)
    XCTAssertTrue(engine.hasUnconsumedMotion)
    XCTAssertEqual(plan(engine, at: 1.27, frames: frames)?.preferredFrameSequence, 5)
    complete(engine, outcome: .appended(deltaY: 120), sequence: 5, at: 1.23)
    XCTAssertNil(plan(engine, at: 1.28, frames: frames))
    let release = try XCTUnwrap(plan(engine, at: 1.31, frames: frames))
    XCTAssertTrue(release.isIdleFlush)
    XCTAssertNil(release.preferredFrameSequence)
    XCTAssertNil(release.expectedSignedDeltaPixels)
    complete(engine, outcome: .appended(deltaY: 29), sequence: nil, at: 1.32, flush: true)
    XCTAssertFalse(engine.hasUnconsumedMotion)
    XCTAssertNil(engine.finalizationResidualSignedDeltaPixels(scaleFactor: 2))
    XCTAssertEqual(engine.lockedDirection, -1)
  }

  func testFirstFrameAfterReleaseCanStillBeOneStepBehind() throws {
    for liveTail in [true, false] {
      let engine = anchoredEngine()
      engine.recordScrollbarDrag(at: 1.10, ended: false)
      engine.recordScrollbarDrag(at: 1.20, ended: true)
      var frames = [ScrollingCaptureFrameCandidateMetadata(sequenceNumber: 2, capturedAt: 1.21)]
      let early = try XCTUnwrap(plan(engine, at: 1.22, frames: frames))
      XCTAssertEqual(early.preferredFrameSequence, 2)
      XCTAssertFalse(early.isIdleFlush)
      complete(engine, outcome: .appended(deltaY: 134), sequence: 2, at: 1.21)
      XCTAssertTrue(engine.hasUnconsumedMotion)
      XCTAssertNil(plan(engine, at: 1.23, frames: frames))

      if liveTail { frames.append(.init(sequenceNumber: 3, capturedAt: 1.25)) }
      let tail = try XCTUnwrap(plan(engine, at: 1.26, frames: frames))
      XCTAssertTrue(tail.isIdleFlush)
      XCTAssertEqual(tail.preferredFrameSequence, liveTail ? 3 : nil)
      XCTAssertNil(tail.expectedSignedDeltaPixels)
      complete(engine, outcome: .appended(deltaY: 2), sequence: tail.preferredFrameSequence, at: 1.27, flush: true)
      XCTAssertFalse(engine.hasUnconsumedMotion)
      XCTAssertNil(plan(engine, at: 1.50, frames: frames))
    }
  }

  func testNoStreamStationaryStillAndLostMouseUpCannotSpin() throws {
    for outcome: ScrollingCaptureStitchOutcome? in [.ignoredNoMovement, .ignoredAlignmentFailed, nil] {
      let engine = anchoredEngine()
      engine.recordScrollbarDrag(at: 1.1, ended: false)
      XCTAssertNil(plan(engine, at: 1.11, live: false))
      let still = try XCTUnwrap(plan(engine, at: 1.15, live: false))
      XCTAssertTrue(still.isIdleFlush)
      XCTAssertNil(still.preferredFrameSequence)
      complete(engine, outcome: outcome, sequence: nil, at: 1.16, flush: true)
      XCTAssertFalse(engine.hasUnconsumedMotion)
      XCTAssertNil(plan(engine, at: 1.5, live: false))

      engine.recordScrollbarDrag(at: 1.7, ended: false)
      XCTAssertNil(plan(engine, at: 1.85))
      XCTAssertTrue(try XCTUnwrap(plan(engine, at: 2.0)).isIdleFlush)
      complete(engine, outcome: outcome, sequence: nil, at: 2.01, flush: true)
      XCTAssertFalse(engine.hasUnconsumedMotion)
    }
  }

  func testEarlyInputAndNewDragDuringReleaseArePreservedAcrossCommits() {
    let engine = ScrollingCaptureManualScrollEngine()
    engine.recordScrollbarDrag(at: 0.99, ended: false)
    engine.recordScrollbarDrag(at: 1.03, ended: true)
    XCTAssertNil(plan(engine, at: 1.04))
    engine.lockAnchor(capturedAt: 1, sequenceNumber: 1, usableViewportHeightPixels: 600)
    XCTAssertTrue(engine.sawScrollBeforeAnchorLock)
    XCTAssertTrue(engine.hasUnconsumedMotion)
    engine.markCommitStarted()
    engine.recordScrollbarDrag(at: 1.12, ended: false)
    complete(engine, outcome: .ignoredAlignmentFailed, sequence: nil, at: 1.08, flush: true)
    XCTAssertTrue(engine.hasUnconsumedMotion)
    engine.reset()
    XCTAssertFalse(engine.lastInputWasScrollbarDrag)
    XCTAssertFalse(engine.hasUnconsumedMotion)
    XCTAssertNil(plan(engine, at: 2.0))
  }

  func testWheelToDragToWheelDoesNotCarryAnInventedPixelEstimate() {
    let engine = anchoredEngine()
    let wheel = ScrollingCaptureScrollInputEvent(
      timestamp: 1.1, deltaPoints: -28, hasPreciseDeltas: true, phase: .active, isSynthetic: false
    )
    engine.recordScrollEvent(wheel)
    engine.recordScrollbarDrag(at: 1.2, ended: true)
    XCTAssertTrue(engine.lastInputWasScrollbarDrag)
    XCTAssertEqual(engine.estimatedSignedDeltaPixels(through: 1.15, scaleFactor: 2), -56)
    XCTAssertNil(engine.finalizationResidualSignedDeltaPixels(scaleFactor: 2))
    complete(engine, outcome: .appended(deltaY: 233), sequence: 2, at: 1.26, flush: true)
    XCTAssertTrue(engine.recordScrollEvent(.init(
      timestamp: 1.3, deltaPoints: -31, hasPreciseDeltas: true, phase: .active, isSynthetic: false
    )))
    XCTAssertEqual(engine.estimatedSignedDeltaPixels(scaleFactor: 2), -62)
    XCTAssertFalse(engine.lastInputWasScrollbarDrag)
  }

  private func anchoredEngine() -> ScrollingCaptureManualScrollEngine {
    let engine = ScrollingCaptureManualScrollEngine()
    engine.lockAnchor(capturedAt: 1, sequenceNumber: 1, usableViewportHeightPixels: 600)
    return engine
  }

  private func plan(
    _ engine: ScrollingCaptureManualScrollEngine, at now: TimeInterval,
    frames: [ScrollingCaptureFrameCandidateMetadata] = [], live: Bool = true
  ) -> ScrollingCaptureCommitPlan? {
    let action = engine.nextAction(
      now: now, ringFrames: frames, scaleFactor: 2, fallbackViewportHeightPixels: 600, hasLiveStream: live
    )
    guard case .commit(let plan) = action else { return nil }
    return plan
  }

  private func complete(
    _ engine: ScrollingCaptureManualScrollEngine, outcome: ScrollingCaptureStitchOutcome?,
    sequence: Int?, at timestamp: TimeInterval, flush: Bool = false
  ) {
    engine.handleCommitCompleted(
      outcome: outcome, mergeDirection: .appendFromBottom, usableContentHeight: 600, frameSequence: sequence,
      frameCapturedAt: timestamp, isStillFallback: sequence == nil, isIdleFlush: flush, isBridgeAttempt: false,
      scaleFactor: 2, now: timestamp + 0.01
    )
  }
}
