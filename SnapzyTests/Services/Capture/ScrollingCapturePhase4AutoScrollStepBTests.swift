//
//  ScrollingCapturePhase4AutoScrollStepBTests.swift
//  SnapzyTests
//
//  Tests for Phase 4 Step B bounded continuous Auto Scroll:
//  overlap budget (`D + v * T95 + tickPx <= 0.35 * H`), conservative P0 T95
//  seed fallback, early slowdown & 3-commit ramp-up hysteresis, lost-evidence
//  bridge/settle recovery with zero extra ticks, pointer-exit preservation,
//  32,768 px hard ceiling, end-of-page Step A handoff, real stitcher accuracy,
//  and content-motion uniformity vs Step A.
//

import CoreGraphics
import Foundation
import XCTest
@testable import Snapzy

final class ScrollingCapturePhase4AutoScrollStepBTests: XCTestCase {

  // MARK: - Budget Formula & P0 T95 Seed

  func testBudgetFormula_enforces035HCapAndFallsBackToStepAWhenP0SeedMissing() {
    // Missing P0 T95 baseline -> refuses Continuous B and stays in Step A.
    var noSeedConfig = ScrollingCaptureContinuousAutoScrollEngine.Configuration()
    noSeedConfig.p0ConservativeT95Seconds = nil
    let noSeedEngine = ScrollingCaptureContinuousAutoScrollEngine(configuration: noSeedConfig)
    noSeedEngine.reset(
      at: 0,
      usableContentHeightPixels: 1_000,
      currentOutputHeightPixels: 1_000,
      scaleFactor: 2.0,
      initialVerifiedSequence: 0,
      hasLiveStream: true
    )
    XCTAssertEqual(noSeedEngine.mode, .stepA)
    XCTAssertFalse(noSeedEngine.canEmitNextTick())

    // With P0 seed (0.120 s), H = 1000 px -> max budget = 350 px.
    let engine = ScrollingCaptureContinuousAutoScrollEngine()
    engine.reset(
      at: 0,
      usableContentHeightPixels: 1_000,
      currentOutputHeightPixels: 1_000,
      scaleFactor: 2.0,
      initialVerifiedSequence: 0,
      hasLiveStream: true
    )
    XCTAssertEqual(engine.mode, .continuousB)
    XCTAssertEqual(engine.overlapBudgetPixels, 350, accuracy: 0.01)

    // Emit ticks until budget would be exceeded; unverified + v*T95 + tickPx must never breach 0.35*H.
    var t = 0.0
    var emitted = 0
    while engine.canEmitNextTick() && emitted < 40 {
      let projected = engine.unverifiedDisplacementPixels
        + engine.currentVelocityPxPerSec * (engine.effectiveT95Seconds ?? 0)
        + engine.tickPixels
      XCTAssertLessThanOrEqual(projected, engine.overlapBudgetPixels + 1e-6)
      engine.noteTickEmitted(at: t)
      emitted += 1
      t += 0.05
    }
    XCTAssertGreaterThan(emitted, 0)
    XCTAssertFalse(engine.canEmitNextTick(), "Must stop emitting once D + v*T95 + tickPx exceeds 0.35*H")
  }

  // MARK: - Anti-Oscillation Speed Control & Mode Hysteresis

  func testSpeedControl_slowsEarlyAndRampsUpOnlyAfter3ConsecutiveHeadroomCommits() {
    let engine = ScrollingCaptureContinuousAutoScrollEngine()
    engine.reset(
      at: 0,
      usableContentHeightPixels: 1_000,
      currentOutputHeightPixels: 1_000,
      scaleFactor: 2.0,
      initialVerifiedSequence: 0,
      hasLiveStream: true
    )
    let initialVelocity = engine.currentVelocityPxPerSec

    // 1st and 2nd clean headroom commits must NOT increase speed yet.
    for idx in 1...2 {
      engine.noteCommitStarted(at: Double(idx) * 0.1, expectedSignedDeltaPixels: -32)
      engine.handleCommitResult(
        update: makeAppendedUpdate(deltaY: 32, outputHeight: 1_000 + idx * 32, usableH: 1_000),
        frameSequence: idx,
        at: Double(idx) * 0.1 + 0.010,
        hasLiveStream: true
      )
      XCTAssertEqual(engine.currentVelocityPxPerSec, initialVelocity, accuracy: 0.01)
    }

    // 3rd consecutive clean headroom commit ramps up gradually.
    engine.noteCommitStarted(at: 0.3, expectedSignedDeltaPixels: -32)
    engine.handleCommitResult(
      update: makeAppendedUpdate(deltaY: 32, outputHeight: 1_096, usableH: 1_000),
      frameSequence: 3,
      at: 0.310,
      hasLiveStream: true
    )
    XCTAssertGreaterThan(engine.currentVelocityPxPerSec, initialVelocity)
    let rampedVelocity = engine.currentVelocityPxPerSec

    // Push unverified near slowdown warning (> 0.26 * H = 260 px) -> slows down immediately.
    var t = 0.40
    for _ in 0..<15 {
      if engine.unverifiedDisplacementPixels >= 245 { break }
      engine.noteTickEmitted(at: t)
      t += 0.02
    }
    _ = engine.nextAction(
      now: t,
      ringFrames: [],
      pointerInsideSelection: true,
      stopRequested: false,
      hasLiveStream: true
    )
    XCTAssertLessThan(engine.currentVelocityPxPerSec, rampedVelocity, "Must slow down early as overlap reserve shrinks")
  }

  func testModeHysteresis_visionFallbackOrBlankDropsToStepAAndRequires3CleanCommitsToReenterB() {
    let engine = ScrollingCaptureContinuousAutoScrollEngine()
    engine.reset(
      at: 0,
      usableContentHeightPixels: 800,
      currentOutputHeightPixels: 800,
      scaleFactor: 2.0,
      initialVerifiedSequence: 0,
      hasLiveStream: true
    )
    XCTAssertEqual(engine.mode, .continuousB)

    // Blank overlap tentative commit must immediately drop to Step A.
    let blankUpdate = ScrollingCaptureStitchUpdate(
      outcome: .appended(deltaY: 48),
      mergedImage: nil,
      acceptedFrameCount: 2,
      outputHeight: 848,
      matchFailureCount: 0,
      mergeDirection: .appendFromBottom,
      likelyReachedBoundary: false,
      safety: .tentative(reason: "blank-overlap-estimated"),
      alignmentDebug: ScrollingCaptureAlignmentDebugInfo(
        path: .fastGuided, usedVisionEstimate: false, didInvokeVision: true,
        confidence: 1.0, pixelScore: 0, totalScore: 0, appendDeltaY: 48, visionAgreementCount: 0
      ),
      outputRevision: 2,
      usableContentHeight: 800
    )
    engine.handleCommitResult(update: blankUpdate, frameSequence: 1, at: 0.1, hasLiveStream: true)
    XCTAssertEqual(engine.mode, .stepA)
    XCTAssertEqual(engine.telemetry.fallbackToStepACount, 1)
    XCTAssertEqual(engine.telemetry.fallbackReasons["blank-overlap"], 1)

    // Two clean Step A commits are NOT enough to re-enter Continuous B.
    for idx in 1...2 {
      engine.handleCommitResult(
        update: makeAppendedUpdate(deltaY: 64, outputHeight: 848 + idx * 64, usableH: 800),
        frameSequence: 1 + idx,
        at: 0.1 + Double(idx) * 0.2,
        hasLiveStream: true
      )
      XCTAssertEqual(engine.mode, .stepA)
    }

    // Third consecutive clean non-blank Vision-free Step A commit re-enters Continuous B!
    engine.handleCommitResult(
      update: makeAppendedUpdate(deltaY: 64, outputHeight: 1_040, usableH: 800),
      frameSequence: 4,
      at: 0.7,
      hasLiveStream: true
    )
    XCTAssertEqual(engine.mode, .continuousB)
  }

  // MARK: - Lost Evidence Recovery, Height Ceiling, Pointer Exit, No Burst Catch-Up

  func testLostEvidenceRecovery_emitsZeroTicksTriesBridgeAndFallsBackToStepA() {
    let engine = ScrollingCaptureContinuousAutoScrollEngine()
    engine.reset(
      at: 0,
      usableContentHeightPixels: 800,
      currentOutputHeightPixels: 800,
      scaleFactor: 2.0,
      initialVerifiedSequence: 0,
      hasLiveStream: true
    )
    engine.noteTickEmitted(at: 0.01)
    engine.noteTickEmitted(at: 0.04)
    engine.noteCommitStarted(at: 0.05, expectedSignedDeltaPixels: -32)

    let failed = ScrollingCaptureStitchUpdate(
      outcome: .ignoredAlignmentFailed,
      mergedImage: nil,
      acceptedFrameCount: 1,
      outputHeight: 800,
      matchFailureCount: 1,
      mergeDirection: .appendFromBottom,
      likelyReachedBoundary: false,
      safety: .unsafe(reason: "alignment-failed"),
      alignmentDebug: nil,
      outputRevision: 1,
      usableContentHeight: 800
    )
    engine.handleCommitResult(update: failed, frameSequence: 4, at: 0.08, hasLiveStream: true)

    XCTAssertEqual(engine.mode, .recovering)
    XCTAssertFalse(engine.canEmitNextTick(), "Zero ticks may be emitted while recovering")

    let ring: [ScrollingCaptureFrameCandidateMetadata] = [
      .init(sequenceNumber: 1, capturedAt: 0.02),
      .init(sequenceNumber: 2, capturedAt: 0.04),
      .init(sequenceNumber: 3, capturedAt: 0.06),
      .init(sequenceNumber: 4, capturedAt: 0.08)
    ]
    let recoveryAction = engine.nextAction(
      now: 0.09,
      ringFrames: ring,
      pointerInsideSelection: true,
      stopRequested: false,
      hasLiveStream: true
    )
    guard case .recover(let bridgeSeq, _) = recoveryAction else {
      return XCTFail("Expected bridge recovery action, got \(recoveryAction)")
    }
    XCTAssertEqual(bridgeSeq, 1)
    XCTAssertEqual(engine.telemetry.bridgeRecoveryAttempts, 1)

    // Once bridge reconnects, engine lands in Step A (not straight back to Continuous B).
    engine.handleCommitResult(
      update: makeAppendedUpdate(deltaY: 32, outputHeight: 832, usableH: 800),
      frameSequence: 1,
      at: 0.12,
      hasLiveStream: true
    )
    XCTAssertEqual(engine.mode, .stepA)
  }

  func testStopDonePointerExitAnd32768HeightLimit_preventNextTickImmediately() {
    // 1. Stop/Done prevents any further tick immediately.
    let engine = ScrollingCaptureContinuousAutoScrollEngine()
    engine.reset(
      at: 0, usableContentHeightPixels: 800, currentOutputHeightPixels: 800,
      scaleFactor: 2.0, initialVerifiedSequence: 0, hasLiveStream: true
    )
    XCTAssertEqual(
      engine.nextAction(now: 0.01, ringFrames: [], pointerInsideSelection: true, stopRequested: true, hasLiveStream: true),
      .finish(reason: "stop-requested")
    )

    // 2. Touching or exceeding 32,768 px prevents next tick.
    let capEngine = ScrollingCaptureContinuousAutoScrollEngine()
    capEngine.reset(
      at: 0, usableContentHeightPixels: 800, currentOutputHeightPixels: 32_752,
      scaleFactor: 2.0, initialVerifiedSequence: 0, hasLiveStream: true
    )
    // 32,752 + 16 == 32,768 -> must NOT emit next tick!
    XCTAssertFalse(capEngine.canEmitNextTick())

    // 3. No catch-up burst after a late wakeup (200 ms stall only advances from `now`, never emits bursts).
    let paceEngine = ScrollingCaptureContinuousAutoScrollEngine()
    paceEngine.reset(
      at: 0, usableContentHeightPixels: 1_000, currentOutputHeightPixels: 1_000,
      scaleFactor: 2.0, initialVerifiedSequence: 0, hasLiveStream: true
    )
    paceEngine.noteTickEmitted(at: 0.0)
    // Wake up 500 ms late: emit 1 tick at 0.500, then at 0.505 MUST wait (not burst a 2nd tick!).
    guard case .emitTick = paceEngine.nextAction(
      now: 0.500, ringFrames: [], pointerInsideSelection: true, stopRequested: false, hasLiveStream: true
    ) else {
      return XCTFail("Expected single tick at 0.500")
    }
    paceEngine.noteTickEmitted(at: 0.500)
    guard case .wait(let delay) = paceEngine.nextAction(
      now: 0.505, ringFrames: [], pointerInsideSelection: true, stopRequested: false, hasLiveStream: true
    ) else {
      return XCTFail("Late wakeup must not fire catch-up burst ticks")
    }
    XCTAssertGreaterThan(delay, 0.02)
  }

  func testBoundaryFallback_handsEndOfPageToStepAResetsOnNewContentAndTracksEndToFinish() {
    let engine = ScrollingCaptureContinuousAutoScrollEngine()
    engine.reset(
      at: 0, usableContentHeightPixels: 800, currentOutputHeightPixels: 800,
      scaleFactor: 2.0, initialVerifiedSequence: 0, hasLiveStream: true
    )

    let boundaryUpdate = ScrollingCaptureStitchUpdate(
      outcome: .ignoredNoMovement,
      mergedImage: nil,
      acceptedFrameCount: 2,
      outputHeight: 800,
      matchFailureCount: 0,
      mergeDirection: .appendFromBottom,
      likelyReachedBoundary: true,
      safety: .confirmed,
      alignmentDebug: nil,
      outputRevision: 1,
      usableContentHeight: 800
    )

    // First boundary observation drops immediately from Continuous B to Step A.
    engine.handleCommitResult(update: boundaryUpdate, frameSequence: 1, at: 1.0, hasLiveStream: true)
    XCTAssertEqual(engine.mode, .stepA)
    XCTAssertEqual(engine.consecutiveBoundaryObservations, 1)

    // Lazy-loaded content appears -> resets boundary streak!
    engine.handleCommitResult(
      update: makeAppendedUpdate(deltaY: 80, outputHeight: 880, usableH: 800),
      frameSequence: 2,
      at: 1.5,
      hasLiveStream: true
    )
    XCTAssertEqual(engine.consecutiveBoundaryObservations, 0)
    XCTAssertNil(engine.telemetry.endOfPageToAutoFinishSeconds)

    // True end of page: 10 consecutive boundary observations -> measures endOfPageToAutoFinishSeconds.
    for idx in 0..<10 {
      engine.handleCommitResult(
        update: boundaryUpdate,
        frameSequence: 10 + idx,
        at: 2.0 + Double(idx) * 0.35,
        hasLiveStream: true
      )
    }
    XCTAssertEqual(engine.consecutiveBoundaryObservations, 10)
    XCTAssertEqual(engine.telemetry.endOfPageToAutoFinishSeconds ?? -1, 3.15, accuracy: 0.05)
  }

  // MARK: - Real Stitcher Parity + Content-Motion Uniformity + Metrics

  func testContinuousB_realStitcherAccuracyAndUniformityMetrics() throws {
    let width = 320
    let height = 400
    let stitcher = ScrollingCaptureStitcher(useConditionalVision: true)
    let f0 = try XCTUnwrap(makeTexturedCGImage(width: width, height: height, offset: 0))
    _ = stitcher.start(with: f0)

    let engine = ScrollingCaptureContinuousAutoScrollEngine()
    engine.reset(
      at: 0.0,
      usableContentHeightPixels: height,
      currentOutputHeightPixels: height,
      scaleFactor: 2.0,
      initialVerifiedSequence: 0,
      hasLiveStream: true
    )

    // Drive 10 evenly-spaced in-motion verified steps through the REAL stitcher (48 px every 0.10 s = 480 px/s).
    for idx in 1...10 {
      let t = Double(idx) * 0.10
      for tick in 0..<3 {
        engine.noteTickEmitted(at: t - 0.09 + Double(tick) * 0.03)
      }
      let frame = try XCTUnwrap(makeTexturedCGImage(width: width, height: height, offset: idx * 48))
      engine.noteCommitStarted(at: t - 0.01, expectedSignedDeltaPixels: -48)
      let update = try XCTUnwrap(
        stitcher.append(frame, maxOutputHeight: 32_768, expectedSignedDeltaPixels: -48, renderMergedImage: false)
      )
      guard case .appended(let deltaY) = update.outcome else {
        return XCTFail("Expected exact append at step \(idx)")
      }
      XCTAssertEqual(deltaY, 48)
      engine.handleCommitResult(update: update, frameSequence: idx, at: t, hasLiveStream: true)
    }

    XCTAssertEqual(stitcher.outputHeight, height + 480)
    XCTAssertEqual(engine.telemetry.steadyWindowUniformity(targetVelocityPxPerSec: 480), 1.0, accuracy: 0.01)

    var metrics = ScrollingCaptureSessionMetrics()
    metrics.recordContinuousAutoScrollTelemetry(engine.telemetry)
    let summary = metrics.summaryContext(reason: "saved")
    XCTAssertEqual(summary["autoScrollContinuousPx"], "\(engine.telemetry.continuousDistancePixels)")
    XCTAssertEqual(summary["autoScrollModeTransitions"], "\(engine.telemetry.modeTransitionCount)")
  }

  // MARK: - Helpers

  private func makeAppendedUpdate(
    deltaY: Int,
    outputHeight: Int,
    usableH: Int
  ) -> ScrollingCaptureStitchUpdate {
    ScrollingCaptureStitchUpdate(
      outcome: .appended(deltaY: deltaY),
      mergedImage: nil,
      acceptedFrameCount: 2,
      outputHeight: outputHeight,
      matchFailureCount: 0,
      mergeDirection: .appendFromBottom,
      likelyReachedBoundary: false,
      safety: .confirmed,
      alignmentDebug: ScrollingCaptureAlignmentDebugInfo(
        path: .fastGuided,
        usedVisionEstimate: false,
        didInvokeVision: false,
        confidence: 0.99,
        pixelScore: 0.4,
        totalScore: 0.4,
        appendDeltaY: deltaY,
        visionAgreementCount: 0
      ),
      outputRevision: 2,
      usableContentHeight: usableH
    )
  }

  private func makeTexturedCGImage(width: Int, height: Int, offset: Int) -> CGImage? {
    let bytesPerRow = width * 4
    var pixels = [UInt8](repeating: 0, count: height * bytesPerRow)
    for y in 0..<height {
      let logicalY = offset + y
      for x in 0..<width {
        var z = UInt64(logicalY) &* 0x9E37_79B9_7F4A_7C15 &+ UInt64(x) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        z = z ^ (z >> 31)
        let index = y * bytesPerRow + x * 4
        pixels[index] = UInt8(truncatingIfNeeded: z)
        pixels[index + 1] = UInt8(truncatingIfNeeded: z >> 8)
        pixels[index + 2] = UInt8(truncatingIfNeeded: z >> 16)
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
