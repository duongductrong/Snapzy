//
//  ScrollingCapturePhase2SchedulingTests.swift
//  SnapzyTests
//
//  Unit and integration tests for Phase 2 manual scroll timeline scheduling,
//  Start/first-flick anchor locking, manual priority over Auto Scroll, bounded
//  frame ring memory, bridge-frame selection, and decoupled Done settled-frame
//  verification (including 12/80 px repeated-band tail commits).
//

import CoreGraphics
import Foundation
import XCTest
@testable import Snapzy

final class ScrollingCapturePhase2SchedulingTests: XCTestCase {

  // MARK: - Start & Immediate First Flick (0 / 16 / 50 / 100 ms)

  func testStartFirstFlick_at0msFlagsPreAnchorScrollWhile16_50_100msKeepPostAnchorEvents() {
    // Flick at 0 ms before prewarmed anchor captures at 12 ms -> must warn!
    let earlyEngine = ScrollingCaptureManualScrollEngine()
    _ = earlyEngine.recordScrollEvent(
      .init(timestamp: 0.000, deltaPoints: -24, hasPreciseDeltas: true, phase: .active, isSynthetic: false)
    )
    // Before anchor locks, scheduler must block scroll commits from racing ahead.
    XCTAssertEqual(
      earlyEngine.nextAction(
        now: 0.005,
        ringFrames: [.init(sequenceNumber: 1, capturedAt: 0.004)],
        scaleFactor: 2,
        fallbackViewportHeightPixels: 400,
        hasLiveStream: true
      ),
      .idle
    )
    earlyEngine.lockAnchor(capturedAt: 0.012, sequenceNumber: nil, usableViewportHeightPixels: 400)
    XCTAssertTrue(earlyEngine.sawScrollBeforeAnchorLock, "Scroll before anchor capture must be flagged")
    XCTAssertEqual(earlyEngine.minimumEligibleStreamTimestamp, 0.012, accuracy: 1e-6)

    // Flicks at 16, 50, 100 ms after anchor captures at 12 ms (even when stream starts late at 120 ms)
    for flickMs in [16.0, 50.0, 100.0] {
      let engine = ScrollingCaptureManualScrollEngine()
      let flickTime = flickMs / 1_000.0
      // Simulate event arriving while anchor rasterization is still finishing,
      // but captured AFTER the still anchor's capture timestamp (12 ms).
      _ = engine.recordScrollEvent(
        .init(timestamp: flickTime, deltaPoints: -30, hasPreciseDeltas: true, phase: .active, isSynthetic: false)
      )
      engine.lockAnchor(capturedAt: 0.012, sequenceNumber: nil, usableViewportHeightPixels: 400)
      XCTAssertFalse(
        engine.sawScrollBeforeAnchorLock,
        "Post-anchor flick at \(flickMs) ms must not flag missed top"
      )
      XCTAssertEqual(engine.estimatedSignedDeltaPixels(through: nil, scaleFactor: 2), -60)

      // Delayed stream frame at 120 ms immediately triggers commit with exact -60 px travel.
      let action = engine.nextAction(
        now: 0.125,
        ringFrames: [.init(sequenceNumber: 1, capturedAt: 0.120)],
        scaleFactor: 2,
        fallbackViewportHeightPixels: 400,
        hasLiveStream: true
      )
      guard case .commit(let plan) = action else {
        return XCTFail("Expected commit after delayed stream frame for \(flickMs) ms flick, got \(action)")
      }
      XCTAssertEqual(plan.preferredFrameSequence, 1)
      XCTAssertEqual(plan.expectedSignedDeltaPixels, -60)
    }
  }

  // MARK: - Manual Priority Over Auto Scroll (Zero Double Counting)

  func testManualTakeoverFromAutoScroll_reconcilesUnobservedTicksWithoutDoubleCounting() {
    let engine = ScrollingCaptureManualScrollEngine()
    engine.lockAnchor(capturedAt: 0.0, sequenceNumber: 0, usableViewportHeightPixels: 500)

    // Auto Scroll posted -96 pt (12 ticks x -8 pt), and global monitor already saw -40 pt.
    // Reconciling should only absorb the remaining -56 pt (-112 px at 2x), not all -96 pt!
    engine.absorbUnobservedAutoScrollTravel(
      postedDistancePoints: -96,
      observedSyntheticDistancePoints: -40,
      at: 0.200,
      scaleFactor: 2
    )
    // User then physically flicks -20 pt (-40 px at 2x).
    _ = engine.recordScrollEvent(
      .init(timestamp: 0.210, deltaPoints: -20, hasPreciseDeltas: true, phase: .active, isSynthetic: false)
    )

    XCTAssertEqual(
      engine.estimatedSignedDeltaPixels(through: nil, scaleFactor: 2),
      -152,
      "Expected -112 px unobserved synthetic + -40 px physical with zero double-counting"
    )
    XCTAssertTrue(engine.hasLockedAnchor, "Handing off to manual must keep the same verified anchor")
  }

  // MARK: - Tried vs Verified, In-Flight Events, Still Floor, Stationary Closure

  func testCommitConsumption_preservesInFlightEventsAndStillFloorRejectsOlderStreamFrames() {
    let engine = ScrollingCaptureManualScrollEngine()
    engine.lockAnchor(capturedAt: 0.0, sequenceNumber: 0, usableViewportHeightPixels: 400)

    // Event 1 before frame 1 (captured at 0.033s)
    _ = engine.recordScrollEvent(
      .init(timestamp: 0.020, deltaPoints: -30, hasPreciseDeltas: true, phase: .active, isSynthetic: false)
    )
    engine.markCommitStarted()
    // Event 2 arrives WHILE frame 1 is stitching (at 0.055s > 0.033s)
    _ = engine.recordScrollEvent(
      .init(timestamp: 0.055, deltaPoints: -25, hasPreciseDeltas: true, phase: .active, isSynthetic: false)
    )

    // Commit 1 succeeds with 60 px appended for frame 1 (captured at 0.033s).
    engine.handleCommitCompleted(
      outcome: .appended(deltaY: 60),
      mergeDirection: .appendFromBottom,
      usableContentHeight: 400,
      frameSequence: 1,
      frameCapturedAt: 0.033,
      isStillFallback: false,
      isIdleFlush: false,
      isBridgeAttempt: false,
      scaleFactor: 2,
      now: 0.080
    )

    // Event 1 consumed, Event 2 (-25 pt = -50 px) preserved!
    XCTAssertEqual(engine.verifiedSequenceNumber, 1)
    XCTAssertEqual(engine.estimatedSignedDeltaPixels(through: nil, scaleFactor: 2), -50)

    // Suppose a still fallback executes at 0.120s and appends 50 px.
    engine.markCommitStarted()
    engine.handleCommitCompleted(
      outcome: .appended(deltaY: 50),
      mergeDirection: .appendFromBottom,
      usableContentHeight: 400,
      frameSequence: nil,
      frameCapturedAt: 0.120,
      isStillFallback: true,
      isIdleFlush: false,
      isBridgeAttempt: false,
      scaleFactor: 2,
      now: 0.140
    )

    // Stream frame 2 captured at 0.100s (< 0.120s still) must be rejected; frame 3 at 0.133s is eligible.
    let selected = engine.selectCandidate(
      from: [
        .init(sequenceNumber: 2, capturedAt: 0.100),
        .init(sequenceNumber: 3, capturedAt: 0.133)
      ],
      scaleFactor: 2,
      fallbackViewportHeightPixels: 400
    )
    XCTAssertEqual(selected?.frame.sequenceNumber, 3)
  }

  func testFailedAlignment_preservesMotionAndSelectsEarlierBridgeFrame() {
    let engine = ScrollingCaptureManualScrollEngine()
    engine.lockAnchor(capturedAt: 0.0, sequenceNumber: 0, usableViewportHeightPixels: 400)
    _ = engine.recordScrollEvent(
      .init(timestamp: 0.020, deltaPoints: -60, hasPreciseDeltas: true, phase: .active, isSynthetic: false)
    )

    // Simulate newest frame 4 failing alignment against anchor 0.
    engine.markCommitStarted()
    engine.handleCommitCompleted(
      outcome: .ignoredAlignmentFailed,
      mergeDirection: nil,
      usableContentHeight: 400,
      frameSequence: 4,
      frameCapturedAt: 0.133,
      isStillFallback: false,
      isIdleFlush: false,
      isBridgeAttempt: false,
      scaleFactor: 2,
      now: 0.160
    )

    // Motion must NOT be erased, verified stays at 0, tried advanced to 4.
    XCTAssertTrue(engine.hasUnconsumedMotion)
    XCTAssertEqual(engine.verifiedSequenceNumber, 0)
    XCTAssertEqual(engine.lastTriedSequenceNumber, 4)

    // Selecting next candidate must pick an earlier bridge frame (< 4) from the ring!
    let ring: [ScrollingCaptureFrameCandidateMetadata] = [
      .init(sequenceNumber: 1, capturedAt: 0.033),
      .init(sequenceNumber: 2, capturedAt: 0.067),
      .init(sequenceNumber: 3, capturedAt: 0.100),
      .init(sequenceNumber: 4, capturedAt: 0.133)
    ]
    let next = engine.selectCandidate(from: ring, scaleFactor: 2, fallbackViewportHeightPixels: 400)
    XCTAssertEqual(next?.isBridge, true)
    XCTAssertNotNil(next)
    if let seq = next?.frame.sequenceNumber {
      XCTAssertLessThan(seq, 4)
    }
  }

  func testStationaryAfterIdleDeadline_closesResidualToAvoidInfiniteRetries() {
    let engine = ScrollingCaptureManualScrollEngine()
    engine.lockAnchor(capturedAt: 0.0, sequenceNumber: 0, usableViewportHeightPixels: 400)
    _ = engine.recordScrollEvent(
      .init(timestamp: 0.020, deltaPoints: -30, hasPreciseDeltas: true, phase: .active, isSynthetic: false)
    )

    // After idle timeout, idle flush runs and reports ignoredNoMovement on a post-input frame.
    engine.markCommitStarted()
    engine.handleCommitCompleted(
      outcome: .ignoredNoMovement,
      mergeDirection: .appendFromBottom,
      usableContentHeight: 400,
      frameSequence: 5,
      frameCapturedAt: 0.350,
      isStillFallback: false,
      isIdleFlush: true,
      isBridgeAttempt: false,
      scaleFactor: 2,
      now: 0.380
    )

    XCTAssertFalse(engine.hasUnconsumedMotion, "Verified stationary flush must close residual travel")
    XCTAssertEqual(
      engine.nextAction(
        now: 0.380,
        ringFrames: [.init(sequenceNumber: 5, capturedAt: 0.350)],
        scaleFactor: 2,
        fallbackViewportHeightPixels: 400,
        hasLiveStream: true
      ),
      .idle
    )
  }

  func testUsableViewportHeight_scalesOverlapBudgetBelowChromeAndFade() {
    let engine = ScrollingCaptureManualScrollEngine()
    // Full viewport 1000 px, but header + footer + fade leaves only 500 px usable.
    engine.lockAnchor(capturedAt: 0.0, sequenceNumber: 0, usableViewportHeightPixels: 500)
    // ≥65% overlap -> max fast step is 35% of 500 = 175 px (NOT 35% of 1000 = 350 px).
    XCTAssertEqual(engine.fastOverlapBudgetPixels(fallbackViewportHeightPixels: 1_000), 175)
  }

  func testStreamLoss_fallsBackToStillCommitOnSettleOrOverlapBudget() {
    let engine = ScrollingCaptureManualScrollEngine()
    engine.lockAnchor(capturedAt: 0.0, sequenceNumber: nil, usableViewportHeightPixels: 400)
    _ = engine.recordScrollEvent(
      .init(timestamp: 0.100, deltaPoints: -30, hasPreciseDeltas: true, phase: .active, isSynthetic: false)
    )

    // Before settle delay with no stream: schedules single-shot deadline instead of busy looping.
    let waiting = engine.nextAction(
      now: 0.110,
      ringFrames: [],
      scaleFactor: 2,
      fallbackViewportHeightPixels: 400,
      hasLiveStream: false
    )
    if case .scheduleDeadline(let delay) = waiting {
      XCTAssertGreaterThan(delay, 0)
    } else {
      XCTFail("Expected .scheduleDeadline before settle delay, got \(waiting)")
    }

    // After settle delay with no stream: commits via still fallback (preferredFrameSequence == nil).
    let ready = engine.nextAction(
      now: 0.160,
      ringFrames: [],
      scaleFactor: 2,
      fallbackViewportHeightPixels: 400,
      hasLiveStream: false
    )
    guard case .commit(let plan) = ready else {
      return XCTFail("Expected still fallback .commit after settle delay, got \(ready)")
    }
    XCTAssertNil(plan.preferredFrameSequence)
    XCTAssertEqual(plan.expectedSignedDeltaPixels, -60)
  }

  // MARK: - Bounded Frame Ring (Frame Count & Byte Cap)

  func testFrameRing_enforcesByteCapWhileKeepingAtLeastTwoNewestFrames() throws {
    // Each 200x200 RGBA image is 160,000 bytes. Cap at 400,000 bytes -> holds at most 2 frames.
    let ring = ScrollingCaptureFrameRing(capacity: 12, maxBytes: 400_000)
    for seq in 1...6 {
      let image = try XCTUnwrap(TestImageFactory.solidColor(width: 200, height: 200, red: UInt8(seq * 30), green: 100, blue: 100))
      ring.append(ScrollingCaptureFrame(sequenceNumber: seq, image: image, capturedAt: Double(seq) * 0.033, motionScore: nil))
    }

    XCTAssertEqual(ring.frames.map(\.sequenceNumber), [5, 6])
    XCTAssertLessThanOrEqual(ring.estimatedBytes, 400_000)
  }

  // MARK: - Decoupled Done Settled-Frame Verification (12 / 80 px Repeated Bands)

  func testDoneFinalFrameVerifier_acceptsSettled12Of80PxAndRejectsMidMotionFrame() async throws {
    let width = 280
    let height = 360
    let offsets = [0, 80, 160, 172]

    let frame0 = try XCTUnwrap(makeRepeatedBandFrame(width: width, height: height, offset: offsets[0]))
    let frame1 = try XCTUnwrap(makeRepeatedBandFrame(width: width, height: height, offset: offsets[1]))
    let frame2 = try XCTUnwrap(makeRepeatedBandFrame(width: width, height: height, offset: offsets[2]))
    let frame3 = try XCTUnwrap(makeRepeatedBandFrame(width: width, height: height, offset: offsets[3]))
    let movingFrameA = try XCTUnwrap(makeRepeatedBandFrame(width: width, height: height, offset: 164))
    let movingFrameB = try XCTUnwrap(makeRepeatedBandFrame(width: width, height: height, offset: 168))

    // 1. Mid-motion Done: samples keep changing -> verifier returns isVerifiedSettled == false,
    // and stitcher REJECTS the 12/80 px step!
    let movingObservations: [ScrollingCaptureFinalFrameVerifier.Observation] = [
      .init(image: movingFrameA, capturedAt: 1.00),
      .init(image: movingFrameB, capturedAt: 1.11),
      .init(image: frame3, capturedAt: 1.22)
    ]
    let unsettledResult = await ScrollingCaptureFinalFrameVerifier.verifySettled(
      maxAttempts: 3,
      sample: { attempt in movingObservations[attempt] },
      sleep: { _ in },
      residualExpectedDeltaPixels: 80
    )
    let unsettledEvidence = try XCTUnwrap(unsettledResult)
    XCTAssertFalse(unsettledEvidence.isVerifiedSettled)

    let stitcherUnsettled = ScrollingCaptureStitcher()
    _ = stitcherUnsettled.start(with: frame0)
    _ = stitcherUnsettled.append(frame1, maxOutputHeight: 10_000, expectedSignedDeltaPixels: 80, renderMergedImage: false)
    _ = stitcherUnsettled.append(frame2, maxOutputHeight: 10_000, expectedSignedDeltaPixels: 80, renderMergedImage: false)
    let rejectedUpdate = try XCTUnwrap(
      stitcherUnsettled.append(
        unsettledEvidence.image,
        maxOutputHeight: 10_000,
        expectedSignedDeltaPixels: unsettledEvidence.residualExpectedDeltaPixels,
        renderMergedImage: false,
        allowsSettledPartialStep: unsettledEvidence.isVerifiedSettled
      )
    )
    if case .appended = rejectedUpdate.outcome {
      XCTFail("Mid-motion 12/80 px frame must be rejected when not verified settled")
    }
    XCTAssertEqual(stitcherUnsettled.outputHeight, 520)

    // 2. Settled Done (NO Auto Scroll activeStep): two stable samples 110 ms apart ->
    // verifier returns isVerifiedSettled == true, and stitcher ACCEPTS the exact 12 px tail!
    let settledObservations: [ScrollingCaptureFinalFrameVerifier.Observation] = [
      .init(image: frame3, capturedAt: 2.00),
      .init(image: frame3, capturedAt: 2.11)
    ]
    let settledResult = await ScrollingCaptureFinalFrameVerifier.verifySettled(
      maxAttempts: 4,
      sample: { attempt in settledObservations[min(attempt, settledObservations.count - 1)] },
      sleep: { _ in },
      residualExpectedDeltaPixels: 80
    )
    let settledEvidence = try XCTUnwrap(settledResult)
    XCTAssertTrue(settledEvidence.isVerifiedSettled)

    let stitcherSettled = ScrollingCaptureStitcher()
    _ = stitcherSettled.start(with: frame0)
    _ = stitcherSettled.append(frame1, maxOutputHeight: 10_000, expectedSignedDeltaPixels: 80, renderMergedImage: false)
    _ = stitcherSettled.append(frame2, maxOutputHeight: 10_000, expectedSignedDeltaPixels: 80, renderMergedImage: false)
    let acceptedUpdate = try XCTUnwrap(
      stitcherSettled.append(
        settledEvidence.image,
        maxOutputHeight: 10_000,
        expectedSignedDeltaPixels: settledEvidence.residualExpectedDeltaPixels,
        renderMergedImage: false,
        allowsSettledPartialStep: settledEvidence.isVerifiedSettled
      )
    )
    guard case .appended(let deltaY) = acceptedUpdate.outcome else {
      return XCTFail("Expected settled 12/80 px tail to append, got \(acceptedUpdate.outcome)")
    }
    XCTAssertEqual(deltaY, 12)
    XCTAssertEqual(stitcherSettled.outputHeight, 532)
  }

  func testUnchangedStreamFrame_doesNotSpinAndPreservesScrollUntilNewFrameArrives() {
    let engine = ScrollingCaptureManualScrollEngine()
    engine.lockAnchor(capturedAt: 0.0, sequenceNumber: 0, usableViewportHeightPixels: 400)
    _ = engine.recordScrollEvent(
      .init(timestamp: 0.020, deltaPoints: -30, hasPreciseDeltas: true, phase: .active, isSynthetic: false)
    )

    // Frame 1 arrives before the target app finishes rendering -> stitcher reports ignoredNoMovement.
    engine.markCommitStarted()
    engine.handleCommitCompleted(
      outcome: .ignoredNoMovement,
      mergeDirection: .appendFromBottom,
      usableContentHeight: 400,
      frameSequence: 1,
      frameCapturedAt: 0.033,
      isStillFallback: false,
      isIdleFlush: false,
      isBridgeAttempt: false,
      scaleFactor: 2,
      now: 0.045
    )

    // Motion is preserved, AND with only frame 1 in the ring the engine schedules a deadline
    // instead of spinning repeatedly on frame 1 or falsely triggering bridge search.
    XCTAssertTrue(engine.hasUnconsumedMotion)
    let actionWhileWaiting = engine.nextAction(
      now: 0.045,
      ringFrames: [.init(sequenceNumber: 1, capturedAt: 0.033)],
      scaleFactor: 2,
      fallbackViewportHeightPixels: 400,
      hasLiveStream: true
    )
    if case .scheduleDeadline = actionWhileWaiting {
      // expected
    } else {
      XCTFail("Expected scheduleDeadline instead of spinning on unchanged frame 1, got \(actionWhileWaiting)")
    }

    // Once frame 2 arrives, engine commits frame 2 immediately (not as a bridge).
    let actionOnFrame2 = engine.nextAction(
      now: 0.067,
      ringFrames: [
        .init(sequenceNumber: 1, capturedAt: 0.033),
        .init(sequenceNumber: 2, capturedAt: 0.067)
      ],
      scaleFactor: 2,
      fallbackViewportHeightPixels: 400,
      hasLiveStream: true
    )
    guard case .commit(let plan) = actionOnFrame2 else {
      return XCTFail("Expected immediate commit on frame 2, got \(actionOnFrame2)")
    }
    XCTAssertEqual(plan.preferredFrameSequence, 2)
    XCTAssertFalse(plan.isBridgeAttempt)
  }

  func testIdleFlush_ignoresPreInputStaleStreamFrameAndRequestsFreshStill() {
    let engine = ScrollingCaptureManualScrollEngine()
    engine.lockAnchor(capturedAt: 0.0, sequenceNumber: 0, usableViewportHeightPixels: 400)
    // User performs a short flick and releases trackpad; only a pre-input stream frame exists.
    _ = engine.recordScrollEvent(
      .init(timestamp: 0.100, deltaPoints: -8, hasPreciseDeltas: true, phase: .active, isSynthetic: false)
    )
    _ = engine.recordScrollEvent(
      .init(timestamp: 0.110, deltaPoints: 0, hasPreciseDeltas: true, phase: .ended, isSynthetic: false)
    )

    let stalePreInputRing: [ScrollingCaptureFrameCandidateMetadata] = [
      .init(sequenceNumber: 1, capturedAt: 0.080)
    ]

    // Before settle delay (85 ms), tiny ended flick schedules a short settle deadline (<= 0.085 s).
    let beforeSettle = engine.nextAction(
      now: 0.120,
      ringFrames: stalePreInputRing,
      scaleFactor: 2,
      fallbackViewportHeightPixels: 400,
      hasLiveStream: true
    )
    if case .scheduleDeadline(let delay) = beforeSettle {
      XCTAssertLessThanOrEqual(delay, 0.070)
    } else {
      XCTFail("Expected short settle deadline for ended gesture, got \(beforeSettle)")
    }

    // Once settle delay elapses, idle flush must NOT pick pre-input frame 1 (0.080 < 0.100);
    // preferredFrameSequence must be nil so coordinator takes a fresh post-input still.
    let atSettle = engine.nextAction(
      now: 0.195,
      ringFrames: stalePreInputRing,
      scaleFactor: 2,
      fallbackViewportHeightPixels: 400,
      hasLiveStream: true
    )
    guard case .commit(let plan) = atSettle else {
      return XCTFail("Expected idle flush commit, got \(atSettle)")
    }
    XCTAssertTrue(plan.isIdleFlush)
    XCTAssertNil(plan.preferredFrameSequence)
  }

  func testFrameRing_temporalBridgeThinningPreservesEarlyBridgeFramesAcrossLongStitch() throws {
    // Each 200x200 RGBA image is 160,000 bytes. Cap at 800,000 bytes -> holds at most 5 frames.
    let ring = ScrollingCaptureFrameRing(capacity: 12, maxBytes: 800_000)
    let baseImg = try XCTUnwrap(TestImageFactory.solidColor(width: 200, height: 200, red: 20, green: 40, blue: 60))

    // Anchor locks at t = 1.00 (still-fallback with sequenceNumber == nil).
    ring.markAnchor(capturedAt: 1.00, sequenceNumber: nil)

    // Pre-scroll idle frames at t = 1.10..1.50 before user starts scrolling.
    for seq in 1...5 {
      ring.append(ScrollingCaptureFrame(sequenceNumber: seq, image: baseImg, capturedAt: 1.00 + Double(seq) * 0.10, motionScore: nil))
    }

    // Active scroll starts at t = 2.00 -> advance eviction floor so idle frames evict first.
    ring.advanceEvictionFloor(capturedAt: 1.95)

    // 30 frames arrive over 1.0 second (t = 2.00 .. 2.97) while a stitch is running.
    for offset in 0..<30 {
      let seq = 10 + offset
      let ts = 2.00 + Double(offset) * (1.0 / 30.0)
      ring.append(ScrollingCaptureFrame(sequenceNumber: seq, image: baseImg, capturedAt: ts, motionScore: nil))
    }

    let keptSeqs = ring.frames.map(\.sequenceNumber)
    XCTAssertEqual(keptSeqs.count, 5)
    XCTAssertLessThanOrEqual(ring.estimatedBytes, 800_000)
    // Earliest post-floor bridge frame (seq 10) AND newest frame (seq 39) are preserved,
    // with interior frames spread across the 1s burst instead of only the last ~133ms.
    XCTAssertEqual(keptSeqs.first, 10, "Earliest active-scroll bridge frame must survive thinning")
    XCTAssertEqual(keptSeqs.last, 39, "Newest frame must always be preserved")
    let maxGap = zip(ring.frames, ring.frames.dropFirst()).map { $1.capturedAt - $0.capturedAt }.max() ?? 0
    XCTAssertLessThan(maxGap, 0.45, "Thinned bridge frames should evenly span the 1s scroll burst")

    // Once bridge frame 20 commits, frames <= 20 evict FIFO first on subsequent appends.
    ring.markCommitted(sequenceNumber: 20)
    ring.append(ScrollingCaptureFrame(sequenceNumber: 40, image: baseImg, capturedAt: 3.00, motionScore: nil))
    XCTAssertTrue(ring.frames.allSatisfy { $0.sequenceNumber > 10 }, "Committed/old frames must evict first")
  }

  // MARK: - Helpers

  private func makeRepeatedBandFrame(width: Int, height: Int, offset: Int) -> CGImage? {
    let bytesPerRow = width * 4
    var pixels = [UInt8](repeating: 0, count: height * bytesPerRow)
    let period = 48
    for y in 0..<height {
      let logicalY = offset + y
      let phase = logicalY % period
      for x in 0..<width {
        let index = y * bytesPerRow + x * 4
        if x >= 40 && x < 96 {
          pixels[index] = UInt8((logicalY >> 8) & 0xFF)
          pixels[index + 1] = UInt8(logicalY & 0xFF)
          pixels[index + 2] = 90
        } else {
          pixels[index] = UInt8((phase * 17) % 200 + 20)
          pixels[index + 1] = UInt8((phase * 43) % 200 + 20)
          pixels[index + 2] = UInt8((phase * 89) % 200 + 20)
        }
        pixels[index + 3] = 255
      }
    }
    let data = Data(pixels) as CFData
    guard let provider = CGDataProvider(data: data) else { return nil }
    let bitmapInfo = CGBitmapInfo(
      rawValue: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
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
}
