//
// Deterministic callback traces for the production frame ring and stitcher.
// The single-worker driver models coalescing. It does not run the app coordinator.
//

import Foundation

enum ScrollAccuracyReplay {
  private struct Trace {
    let name: String
    // Index zero is the locked viewport. Travel is a synthetic cumulative wheel
    // estimate, independent of the exact offsets used to render and verify pixels.
    let offsets: [Int]
    let travel: [Int]
    let deliveryLagMs: [Int?] // nil drops a frame, while wheel input still accumulates
    let workMs: Int
    let expectedCommits: [Int]
    let expectedEndMs: Int
  }

  private struct Clock {
    private(set) var nowMs = 0

    mutating func advance(to instant: Int) {
      precondition(instant >= nowMs)
      nowMs = instant
    }
  }

  static func run() -> Bool {
    let traces = [
      Trace(
        name: "jitter-33-34ms", offsets: [0, 40, 80, 120, 160, 200, 240],
        travel: [0, 42, 85, 123, 165, 200, 242], deliveryLagMs: [0, 1, 6, 1, 3, 4, 2],
        workMs: 20, expectedCommits: [1, 2, 3, 4, 5, 6], expectedEndMs: 222
      ),
      Trace(
        name: "dropped-and-late", offsets: [0, 32, 64, 96, 128, 160, 192],
        travel: [0, 34, 68, 100, 133, 164, 198], deliveryLagMs: [0, 1, nil, 3, 44, 2, 1],
        workMs: 20, expectedCommits: [1, 3, 5, 6], expectedEndMs: 221
      ),
      Trace(
        name: "slow-fast-slow", offsets: [0, 24, 56, 152, 280, 320, 344],
        travel: [0, 29, 61, 148, 266, 310, 338], deliveryLagMs: [0, 2, 1, 2, 1, 2, 1],
        workMs: 20, expectedCommits: [1, 2, 3, 4, 5, 6], expectedEndMs: 221
      ),
      // Ten arrivals while busy evict frame 1 from the ring. Its commit must
      // still finish and flush the last viewport after >280 ms of input silence.
      Trace(
        name: "burst-in-flight", offsets: [0, 32, 40, 48, 56, 64, 72, 80, 88, 96, 104, 112],
        travel: [0, 34, 43, 52, 61, 69, 77, 85, 93, 101, 109, 117],
        deliveryLagMs: [0, 1, 2, 3, 4, 5, 4, 3, 2, 1, 2, 3],
        workMs: 700, expectedCommits: [1, 11], expectedEndMs: 1_434
      ),
    ]
    print("Frame replay (synthetic clock, one worker)")
    let ringPassed = traces.map(replay).allSatisfy { $0 }
    let manualPassed = replayManualEngineScenarios()
    let autoStepAPassed = replayAutoScrollStepAScenarios()
    let autoStepBPassed = replayAutoScrollStepBScenarios()
    return ringPassed && manualPassed && autoStepAPassed && autoStepBPassed
  }

  /// Exercises Phase 4 Step B `ScrollingCaptureContinuousAutoScrollEngine` under a synthetic
  /// 30 fps clock: budget enforcement, 10,000 px smoothness & speed vs Step A, 200 ms slow-stitch
  /// recovery without burst catch-up, lost-evidence bridge + 3-commit hysteresis, and 32,768 px cap.
  private static func replayAutoScrollStepBScenarios() -> Bool {
    print("Auto Scroll Step B replay (synthetic clock)")
    let results: [(String, Bool)] = [
      ("step-b-10000px-smoother-and-faster-than-a", replayStepB10000pxSmoothness()),
      ("step-b-200ms-stall-slows-without-catchup-burst", replayStepB200msStall()),
      ("step-b-lost-evidence-bridge-and-3step-reentry", replayStepBLostEvidenceRecovery()),
      ("step-b-height-limit-32768-and-pointer-exit", replayStepBHeightLimitAndPointerExit())
    ]
    for (name, ok) in results {
      print("  \(name) \(ok ? "pass" : "fail")")
    }
    return results.allSatisfy(\.1)
  }

  private static func replayStepB10000pxSmoothness() -> Bool {
    let engine = ScrollingCaptureContinuousAutoScrollEngine()
    let usableH = 1_000
    let scale: CGFloat = 2.0
    var now = 0.0
    engine.reset(
      at: now,
      usableContentHeightPixels: usableH,
      currentOutputHeightPixels: usableH,
      scaleFactor: scale,
      initialVerifiedSequence: 0,
      hasLiveStream: true
    )
    guard engine.mode == .continuousB else { return false }

    var pageOffsetPx = 0
    var verifiedOffsetPx = 0
    var frameSeq = 0
    var ring: [(meta: ScrollingCaptureFrameCandidateMetadata, pageOffset: Int)] = []
    var inFlightCommit: (dueAt: TimeInterval, seq: Int, pageOffsetAtCapture: Int)?
    let targetDistancePx = 10_000
    let stitchWorkSeconds = 0.009 // P3 conditional Vision warm stitch time
    let framePeriod = 1.0 / 30.0
    var nextFrameAt = framePeriod

    var maxUnverifiedSeen = 0.0
    let maxBudget = 0.35 * Double(usableH)

    while verifiedOffsetPx < targetDistancePx && now < 45.0 {
      if let job = inFlightCommit, now + 1e-6 >= job.dueAt {
        let delta = job.pageOffsetAtCapture - verifiedOffsetPx
        verifiedOffsetPx = job.pageOffsetAtCapture
        let update = ScrollingCaptureStitchUpdate(
          outcome: delta > 0 ? .appended(deltaY: delta) : .ignoredNoMovement,
          mergedImage: nil,
          acceptedFrameCount: frameSeq + 1,
          outputHeight: usableH + verifiedOffsetPx,
          matchFailureCount: 0,
          mergeDirection: .appendFromBottom,
          likelyReachedBoundary: false,
          safety: .confirmed,
          alignmentDebug: ScrollingCaptureAlignmentDebugInfo(
            path: .fastGuided, usedVisionEstimate: false, didInvokeVision: false,
            confidence: 0.99, pixelScore: 0.5, totalScore: 0.5, appendDeltaY: delta, visionAgreementCount: 0
          ),
          outputRevision: frameSeq + 1,
          usableContentHeight: usableH
        )
        engine.handleCommitResult(update: update, frameSequence: job.seq, at: now, hasLiveStream: true)
        inFlightCommit = nil
      }

      if now + 1e-6 >= nextFrameAt {
        frameSeq += 1
        ring.append((.init(sequenceNumber: frameSeq, capturedAt: now), pageOffsetPx))
        if ring.count > 12 { ring.removeFirst() }
        nextFrameAt += framePeriod
      }

      let action = engine.nextAction(
        now: now, ringFrames: ring.map(\.meta), pointerInsideSelection: true, stopRequested: false, hasLiveStream: true
      )
      switch action {
      case .emitTick(let nextDelay):
        guard engine.canEmitNextTick() else { return false }
        engine.noteTickEmitted(at: now)
        pageOffsetPx += Int(engine.tickPixels.rounded())
        maxUnverifiedSeen = max(maxUnverifiedSeen, engine.unverifiedDisplacementPixels)
        now = min(nextFrameAt, min(inFlightCommit?.dueAt ?? .greatestFiniteMagnitude, now + nextDelay))
      case .commitFrame(let seq, let expected, _):
        guard let seq, let captured = ring.first(where: { $0.meta.sequenceNumber == seq }) else { return false }
        engine.noteCommitStarted(at: now, expectedSignedDeltaPixels: expected)
        inFlightCommit = (now + stitchWorkSeconds, seq, captured.pageOffset)
        now = min(nextFrameAt, now + stitchWorkSeconds)
      case .wait(let delay):
        now = min(nextFrameAt, min(inFlightCommit?.dueAt ?? .greatestFiniteMagnitude, now + delay))
      default:
        return false
      }
    }

    // Compare against Step A total time for 10,000 px (~17.3 s) and verify P4 targets
    // (p95 verified motion gap <= 67 ms at 30 fps, longest pause <= 150 ms, 0 fallbacks).
    let stepAEstimatedSeconds = 17.3
    let p95GapMs = engine.telemetry.p95VerifiedMotionGapMs()
    let longestPauseMs = engine.telemetry.longestPauseSeconds * 1_000
    let fallbackCount = engine.telemetry.fallbackToStepACount
    print(String(
      format: "    [10k px] time=%.2fs (vs StepA %.1fs) p95Gap=%.1fms maxPause=%.1fms maxUnverified=%.0f/%.0fpx fallbacks=%d",
      now, stepAEstimatedSeconds, p95GapMs, longestPauseMs, maxUnverifiedSeen, maxBudget, fallbackCount
    ))
    return verifiedOffsetPx >= targetDistancePx
      && maxUnverifiedSeen <= maxBudget
      && now < stepAEstimatedSeconds
      && p95GapMs <= 67.0
      && longestPauseMs <= 150.0
      && fallbackCount == 0
  }

  private static func replayStepB200msStall() -> Bool {
    let engine = ScrollingCaptureContinuousAutoScrollEngine()
    engine.reset(
      at: 0, usableContentHeightPixels: 1_000, currentOutputHeightPixels: 1_000,
      scaleFactor: 2.0, initialVerifiedSequence: 0, hasLiveStream: true
    )
    let initialVelocity = engine.currentVelocityPxPerSec
    // Emit a few ticks, then simulate a 200 ms slow stitch commit.
    var now = 0.0
    for _ in 0..<4 {
      if case .emitTick = engine.nextAction(now: now, ringFrames: [], pointerInsideSelection: true, stopRequested: false, hasLiveStream: true) {
        engine.noteTickEmitted(at: now)
      }
      now += 0.06
    }
    engine.noteCommitStarted(at: now, expectedSignedDeltaPixels: -64)
    // While busy for 200 ms, budget cap must keep unverified <= 0.35 * H (350 px).
    for _ in 0..<10 {
      now += 0.02
      let action = engine.nextAction(
        now: now, ringFrames: [.init(sequenceNumber: 1, capturedAt: now)],
        pointerInsideSelection: true, stopRequested: false, hasLiveStream: true
      )
      if case .emitTick = action {
        engine.noteTickEmitted(at: now)
      }
      if engine.unverifiedDisplacementPixels > engine.overlapBudgetPixels { return false }
    }
    let stallUpdate = ScrollingCaptureStitchUpdate(
      outcome: .appended(deltaY: 64), mergedImage: nil, acceptedFrameCount: 2, outputHeight: 1_064,
      matchFailureCount: 0, mergeDirection: .appendFromBottom, likelyReachedBoundary: false,
      safety: .confirmed,
      alignmentDebug: ScrollingCaptureAlignmentDebugInfo(
        path: .fastGuided, usedVisionEstimate: false, didInvokeVision: false,
        confidence: 0.99, pixelScore: 0.5, totalScore: 0.5, appendDeltaY: 64, visionAgreementCount: 0
      ),
      outputRevision: 2, usableContentHeight: 1_000
    )
    engine.handleCommitResult(update: stallUpdate, frameSequence: 1, at: now, hasLiveStream: true)
    return engine.currentVelocityPxPerSec <= initialVelocity && engine.unverifiedDisplacementPixels <= engine.overlapBudgetPixels
  }

  private static func replayStepBLostEvidenceRecovery() -> Bool {
    let engine = ScrollingCaptureContinuousAutoScrollEngine()
    engine.reset(
      at: 0, usableContentHeightPixels: 800, currentOutputHeightPixels: 800,
      scaleFactor: 2.0, initialVerifiedSequence: 0, hasLiveStream: true
    )
    engine.noteTickEmitted(at: 0.01)
    engine.noteTickEmitted(at: 0.05)
    engine.noteCommitStarted(at: 0.06, expectedSignedDeltaPixels: -32)
    let failedUpdate = ScrollingCaptureStitchUpdate(
      outcome: .ignoredAlignmentFailed, mergedImage: nil, acceptedFrameCount: 1, outputHeight: 800,
      matchFailureCount: 1, mergeDirection: .appendFromBottom, likelyReachedBoundary: false,
      safety: .unsafe(reason: "alignment-failed"), alignmentDebug: nil, outputRevision: 1, usableContentHeight: 800
    )
    engine.handleCommitResult(update: failedUpdate, frameSequence: 3, at: 0.09, hasLiveStream: true)
    guard engine.mode == .recovering, !engine.canEmitNextTick() else { return false }

    // Recovery must pick earlier chronological bridge frame (seq 1 < failed seq 3) with zero ticks emitted.
    let ring: [ScrollingCaptureFrameCandidateMetadata] = [
      .init(sequenceNumber: 1, capturedAt: 0.03),
      .init(sequenceNumber: 2, capturedAt: 0.06),
      .init(sequenceNumber: 3, capturedAt: 0.09)
    ]
    guard case .recover(let bridgeSeq, _) = engine.nextAction(
      now: 0.10, ringFrames: ring, pointerInsideSelection: true, stopRequested: false, hasLiveStream: true
    ), bridgeSeq == 1 else { return false }

    // Bridge succeeds -> drops cleanly into Step A (must earn 3 clean Step A commits to re-enter B).
    let okUpdate = ScrollingCaptureStitchUpdate(
      outcome: .appended(deltaY: 32), mergedImage: nil, acceptedFrameCount: 2, outputHeight: 832,
      matchFailureCount: 0, mergeDirection: .appendFromBottom, likelyReachedBoundary: false,
      safety: .confirmed,
      alignmentDebug: ScrollingCaptureAlignmentDebugInfo(
        path: .fastGuided, usedVisionEstimate: false, didInvokeVision: false,
        confidence: 0.99, pixelScore: 0.4, totalScore: 0.4, appendDeltaY: 32, visionAgreementCount: 0
      ),
      outputRevision: 2, usableContentHeight: 800
    )
    engine.handleCommitResult(update: okUpdate, frameSequence: 1, at: 0.12, hasLiveStream: true)
    guard engine.mode == .stepA else { return false }

    for step in 1...2 {
      engine.handleCommitResult(update: okUpdate, frameSequence: 3 + step, at: 0.12 + Double(step) * 0.2, hasLiveStream: true)
      guard engine.mode == .stepA else { return false }
    }
    engine.handleCommitResult(update: okUpdate, frameSequence: 6, at: 0.72, hasLiveStream: true)
    return engine.mode == .continuousB
  }

  private static func replayStepBHeightLimitAndPointerExit() -> Bool {
    let engine = ScrollingCaptureContinuousAutoScrollEngine()
    engine.reset(
      at: 0, usableContentHeightPixels: 800, currentOutputHeightPixels: 32_760,
      scaleFactor: 2.0, initialVerifiedSequence: 0, hasLiveStream: true
    )
    // Next 16 px tick would reach 32,776 >= 32,768 -> MUST block next tick!
    guard !engine.canEmitNextTick() else { return false }

    // Pointer exit preserves unverified displacement and pauses cleanly.
    let engine2 = ScrollingCaptureContinuousAutoScrollEngine()
    engine2.reset(
      at: 0, usableContentHeightPixels: 800, currentOutputHeightPixels: 800,
      scaleFactor: 2.0, initialVerifiedSequence: 0, hasLiveStream: true
    )
    engine2.noteTickEmitted(at: 0.0)
    let beforeExit = engine2.unverifiedDisplacementPixels
    engine2.notePointerExited(at: 0.05)
    guard case .wait = engine2.nextAction(
      now: 0.06, ringFrames: [], pointerInsideSelection: false, stopRequested: false, hasLiveStream: true
    ) else { return false }
    engine2.notePointerReturned(at: 0.50)
    return engine2.unverifiedDisplacementPixels == beforeExit && engine2.telemetry.pauseCount == 1
  }

  /// Exercises `ScrollingCaptureAutoScrollSettleTracker` + `ScrollingCaptureAutoScrollFrameSignature`
  /// under a synthetic clock for P4 Step A: skips 300 ms blind sleep on active scrolling,
  /// ignores blinking carets, and refuses premature end-of-page before a slow page starts scrolling.
  private static func replayAutoScrollStepAScenarios() -> Bool {
    print("Auto Scroll Step A replay (synthetic clock)")
    let results: [(String, Bool)] = [
      ("step-a-moving-settles-without-300ms-sleep", replayStepAMovingSettle()),
      ("step-a-blinking-caret-does-not-reset-quiet", replayStepABlinkingCaret()),
      ("step-a-delayed-start-waits-before-boundary", replayStepADelayedStart())
    ]
    for (name, ok) in results {
      print("  \(name) \(ok ? "pass" : "fail")")
    }
    return results.allSatisfy(\.1)
  }

  private static func replayStepAMovingSettle() -> Bool {
    let page = ScrollAccuracyBenchmarkCase(
      name: "step-a-move", width: 320, viewportHeight: 400, contentHeight: 1_200,
      headerHeight: 0, footerHeight: 0, offsets: [0, 80], minimumOverallAccuracy: 1
    )
    guard let f0 = ScrollAccuracyFixture.frame(for: page, offset: 0),
          let f1 = ScrollAccuracyFixture.frame(for: page, offset: 80),
          let sig0 = ScrollingCaptureAutoScrollFrameSignature(cgImage: f0, sequenceNumber: 0),
          let sig1 = ScrollingCaptureAutoScrollFrameSignature(cgImage: f1, sequenceNumber: 1) else {
      return false
    }
    var tracker = ScrollingCaptureAutoScrollSettleTracker(
      stepStartedAt: 1.000, isRetry: false, baselineSignature: sig0
    )
    // Frame 1 arrives 33 ms after ticks end, moving cleanly from baseline.
    guard case .wait(let delay1) = tracker.observe(signature: sig1, sequenceNumber: 1, at: 1.033),
          tracker.hasObservedMotionFromBaseline,
          delay1 <= 0.105 else { return false }
    // Recheck timer fires 100 ms later (t = 1.133s, total settle = 133 ms vs 400+ ms legacy!).
    return tracker.observe(signature: nil, sequenceNumber: nil, at: 1.133) == .settled
  }

  private static func replayStepABlinkingCaret() -> Bool {
    var basePixels = [UInt8](repeating: 245, count: 64 * 64)
    for y in stride(from: 6, to: 60, by: 6) {
      for x in 8..<56 { basePixels[y * 64 + x] = 40 }
    }
    var shiftedPixels = [UInt8](repeating: 245, count: 64 * 64)
    for y in stride(from: 4, to: 58, by: 6) {
      for x in 8..<56 { shiftedPixels[y * 64 + x] = 40 }
    }
    var caretOnPixels = shiftedPixels
    // Blinking caret: 1x3 px dark cursor inside one cell.
    caretOnPixels[20 * 64 + 30] = 0
    caretOnPixels[21 * 64 + 30] = 0
    caretOnPixels[22 * 64 + 30] = 0

    guard let sig0 = ScrollingCaptureAutoScrollFrameSignature(grayscale64x64: basePixels, sequenceNumber: 0),
          let sig1 = ScrollingCaptureAutoScrollFrameSignature(grayscale64x64: shiftedPixels, sequenceNumber: 1),
          let sig2 = ScrollingCaptureAutoScrollFrameSignature(grayscale64x64: caretOnPixels, sequenceNumber: 2) else {
      return false
    }
    var tracker = ScrollingCaptureAutoScrollSettleTracker(
      stepStartedAt: 1.000, isRetry: false, baselineSignature: sig0
    )
    _ = tracker.observe(signature: sig1, sequenceNumber: 1, at: 1.033)
    // Caret blinks at t = 1.090s (57 ms later) -> must NOT reset quiet timer!
    guard case .wait = tracker.observe(signature: sig2, sequenceNumber: 2, at: 1.090) else { return false }
    // Caret blinks off at t = 1.135s (>= 100 ms after t=1.033s) -> settles cleanly!
    return tracker.observe(signature: sig1, sequenceNumber: 3, at: 1.135) == .settled
  }

  private static func replayStepADelayedStart() -> Bool {
    let page = ScrollAccuracyBenchmarkCase(
      name: "step-a-delay", width: 320, viewportHeight: 400, contentHeight: 1_200,
      headerHeight: 0, footerHeight: 0, offsets: [0, 80], minimumOverallAccuracy: 1
    )
    guard let f0 = ScrollAccuracyFixture.frame(for: page, offset: 0),
          let f1 = ScrollAccuracyFixture.frame(for: page, offset: 80),
          let sig0 = ScrollingCaptureAutoScrollFrameSignature(cgImage: f0, sequenceNumber: 0),
          let sig1 = ScrollingCaptureAutoScrollFrameSignature(cgImage: f1, sequenceNumber: 1) else {
      return false
    }
    var tracker = ScrollingCaptureAutoScrollSettleTracker(
      stepStartedAt: 1.000, isRetry: false, baselineSignature: sig0
    )
    // Unchanged frame arrives at 1.020s; at 1.125s (105 ms quiet, still identical to baseline)
    // MUST NOT conclude end-of-page yet!
    _ = tracker.observe(signature: sig0, sequenceNumber: 1, at: 1.020)
    guard case .wait = tracker.observe(signature: nil, sequenceNumber: nil, at: 1.125),
          !tracker.hasObservedMotionFromBaseline else { return false }
    // Page finally scrolls at 1.160s -> now tracks motion and settles at 1.260s!
    guard case .wait = tracker.observe(signature: sig1, sequenceNumber: 2, at: 1.160),
          tracker.hasObservedMotionFromBaseline else { return false }
    return tracker.observe(signature: nil, sequenceNumber: nil, at: 1.260) == .settled
  }

  /// Exercises the production `ScrollingCaptureManualScrollEngine` + `ScrollingCaptureFrameRing`
  /// + `ScrollingCaptureStitcher` under a synthetic clock for P2 scenarios:
  /// busy >280 ms tail flush, momentum zero-delta end, bridge-frame recovery, and direction reversal.
  private static func replayManualEngineScenarios() -> Bool {
    print("Manual scroll engine replay (synthetic clock)")
    let results: [(String, Bool)] = [
      ("busy-over-280ms-flushes-tail", replayBusyOver280msTail()),
      ("momentum-zero-delta-end", replayMomentumZeroDeltaEnd()),
      ("fast-flick-bridge-frames", replayFastFlickBridgeFrames()),
      ("direction-reversal-keeps-verified", replayDirectionReversal())
    ]
    for (name, ok) in results {
      print("  \(name) \(ok ? "pass" : "fail")")
    }
    return results.allSatisfy(\.1)
  }

  private static func replayBusyOver280msTail() -> Bool {
    let page = ScrollAccuracyBenchmarkCase(
      name: "busy-tail", width: 280, viewportHeight: 360, contentHeight: 960,
      headerHeight: 0, footerHeight: 0, offsets: [0, 80, 160], minimumOverallAccuracy: 1
    )
    let engine = ScrollingCaptureManualScrollEngine()
    let ring = ScrollingCaptureFrameRing(capacity: 12)
    let stitcher = ScrollingCaptureStitcher()
    guard let f0 = ScrollAccuracyFixture.frame(for: page, offset: 0),
          let f1 = ScrollAccuracyFixture.frame(for: page, offset: 80),
          let f2 = ScrollAccuracyFixture.frame(for: page, offset: 160),
          let initUpdate = stitcher.start(with: f0) else { return false }

    engine.lockAnchor(capturedAt: 0.0, sequenceNumber: 0, usableViewportHeightPixels: initUpdate.usableContentHeight)

    // First flick at t=0.02s -> frame 1 at t=0.033s starts a 350 ms stitch (>280 ms idle timeout).
    _ = engine.recordScrollEvent(.init(timestamp: 0.020, deltaPoints: -40, hasPreciseDeltas: true, phase: .active, isSynthetic: false))
    ring.append(ScrollingCaptureFrame(sequenceNumber: 1, image: f1, capturedAt: 0.033, motionScore: nil))
    guard case .commit(let plan1) = engine.nextAction(now: 0.034, ringFrames: ring.candidateMetadata(), scaleFactor: 2, fallbackViewportHeightPixels: 360, hasLiveStream: true),
          plan1.preferredFrameSequence == 1 else { return false }

    engine.markCommitStarted()
    // Second flick + stop happens while commit 1 is busy, and deadline fires at 0.340s (still busy!).
    _ = engine.recordScrollEvent(.init(timestamp: 0.050, deltaPoints: -40, hasPreciseDeltas: true, phase: .active, isSynthetic: false))
    _ = engine.recordScrollEvent(.init(timestamp: 0.060, deltaPoints: 0, hasPreciseDeltas: true, phase: .ended, isSynthetic: false))
    ring.append(ScrollingCaptureFrame(sequenceNumber: 2, image: f2, capturedAt: 0.067, motionScore: nil))
    engine.markDeadlineFired(at: 0.340)

    // Commit 1 finishes at t=0.384s (>280ms after input ended!).
    guard let u1 = stitcher.append(f1, maxOutputHeight: 32_768, expectedSignedDeltaPixels: plan1.expectedSignedDeltaPixels, renderMergedImage: false) else { return false }
    engine.handleCommitCompleted(
      outcome: u1.outcome, mergeDirection: u1.mergeDirection, usableContentHeight: u1.usableContentHeight,
      frameSequence: 1, frameCapturedAt: 0.033, isStillFallback: false, isIdleFlush: plan1.isIdleFlush,
      isBridgeAttempt: plan1.isBridgeAttempt, scaleFactor: 2, now: 0.384
    )

    // Engine must immediately schedule commit 2 for the remaining tail (zero lost tail!).
    guard case .commit(let plan2) = engine.nextAction(now: 0.384, ringFrames: ring.candidateMetadata(), scaleFactor: 2, fallbackViewportHeightPixels: 360, hasLiveStream: true),
          plan2.preferredFrameSequence == 2 else { return false }
    guard let u2 = stitcher.append(f2, maxOutputHeight: 32_768, expectedSignedDeltaPixels: plan2.expectedSignedDeltaPixels, renderMergedImage: false) else { return false }
    engine.handleCommitCompleted(
      outcome: u2.outcome, mergeDirection: u2.mergeDirection, usableContentHeight: u2.usableContentHeight,
      frameSequence: 2, frameCapturedAt: 0.067, isStillFallback: false, isIdleFlush: plan2.isIdleFlush,
      isBridgeAttempt: plan2.isBridgeAttempt, scaleFactor: 2, now: 0.410
    )

    guard let merged = stitcher.mergedImage(), let actual = ScrollAccuracyRGBA(cgImage: merged),
          let ref = ScrollAccuracyFixture.expectedImage(for: page), let expected = ScrollAccuracyRGBA(cgImage: ref)
    else { return false }
    return actual.pixels == expected.pixels && !engine.hasUnconsumedMotion
  }

  private static func replayMomentumZeroDeltaEnd() -> Bool {
    let engine = ScrollingCaptureManualScrollEngine()
    engine.lockAnchor(capturedAt: 0.0, sequenceNumber: 0, usableViewportHeightPixels: 400)
    _ = engine.recordScrollEvent(.init(timestamp: 0.020, deltaPoints: -25, hasPreciseDeltas: true, phase: .momentum, isSynthetic: false))
    guard engine.isMomentumActive else { return false }
    _ = engine.recordScrollEvent(.init(timestamp: 0.060, deltaPoints: 0, hasPreciseDeltas: true, phase: .ended, isSynthetic: false))
    guard !engine.isMomentumActive else { return false }
    let ring = [ScrollingCaptureFrameCandidateMetadata(sequenceNumber: 1, capturedAt: 0.066)]
    if case .commit(let plan) = engine.nextAction(now: 0.110, ringFrames: ring, scaleFactor: 2, fallbackViewportHeightPixels: 400, hasLiveStream: true) {
      return plan.isIdleFlush && plan.preferredFrameSequence == 1 && plan.expectedSignedDeltaPixels == -50
    }
    return false
  }

  private static func replayFastFlickBridgeFrames() -> Bool {
    let page = ScrollAccuracyBenchmarkCase(
      name: "bridge-flick", width: 280, viewportHeight: 360, contentHeight: 960,
      headerHeight: 0, footerHeight: 0, offsets: [0, 100, 200, 300], minimumOverallAccuracy: 1
    )
    let engine = ScrollingCaptureManualScrollEngine()
    let ring = ScrollingCaptureFrameRing(capacity: 12)
    let stitcher = ScrollingCaptureStitcher()
    guard let f0 = ScrollAccuracyFixture.frame(for: page, offset: 0),
          let f1 = ScrollAccuracyFixture.frame(for: page, offset: 100),
          let f2 = ScrollAccuracyFixture.frame(for: page, offset: 200),
          let f3 = ScrollAccuracyFixture.frame(for: page, offset: 300),
          let initUpdate = stitcher.start(with: f0) else { return false }

    // Usable height 360 -> 35% fast overlap budget = 126 px.
    engine.lockAnchor(capturedAt: 0.0, sequenceNumber: 0, usableViewportHeightPixels: initUpdate.usableContentHeight)
    _ = engine.recordScrollEvent(.init(timestamp: 0.030, deltaPoints: -50, hasPreciseDeltas: true, phase: .active, isSynthetic: false))
    ring.append(ScrollingCaptureFrame(sequenceNumber: 1, image: f1, capturedAt: 0.033, motionScore: nil))
    _ = engine.recordScrollEvent(.init(timestamp: 0.060, deltaPoints: -50, hasPreciseDeltas: true, phase: .active, isSynthetic: false))
    ring.append(ScrollingCaptureFrame(sequenceNumber: 2, image: f2, capturedAt: 0.067, motionScore: nil))
    _ = engine.recordScrollEvent(.init(timestamp: 0.090, deltaPoints: -50, hasPreciseDeltas: true, phase: .active, isSynthetic: false))
    ring.append(ScrollingCaptureFrame(sequenceNumber: 3, image: f3, capturedAt: 0.100, motionScore: nil))

    // Total travel is 300 px (> 126 px budget): engine must step through bridge frames 1 -> 2 -> 3 in order.
    var committedSeqs: [Int] = []
    var now = 0.105
    for _ in 0..<4 {
      guard case .commit(let plan) = engine.nextAction(
        now: now, ringFrames: ring.candidateMetadata(), scaleFactor: 2, fallbackViewportHeightPixels: 360, hasLiveStream: true
      ), let seq = plan.preferredFrameSequence, let frame = ring.frame(sequenceNumber: seq) else { break }
      engine.markCommitStarted()
      guard let update = stitcher.append(
        frame.image, maxOutputHeight: 32_768,
        expectedSignedDeltaPixels: engine.estimatedSignedDeltaPixels(through: frame.capturedAt, scaleFactor: 2),
        renderMergedImage: false
      ) else { return false }
      now += 0.020
      engine.handleCommitCompleted(
        outcome: update.outcome, mergeDirection: update.mergeDirection, usableContentHeight: update.usableContentHeight,
        frameSequence: seq, frameCapturedAt: frame.capturedAt, isStillFallback: false,
        isIdleFlush: plan.isIdleFlush, isBridgeAttempt: plan.isBridgeAttempt, scaleFactor: 2, now: now
      )
      committedSeqs.append(seq)
    }

    guard committedSeqs == [1, 2, 3],
          let merged = stitcher.mergedImage(), let actual = ScrollAccuracyRGBA(cgImage: merged),
          let ref = ScrollAccuracyFixture.expectedImage(for: page), let expected = ScrollAccuracyRGBA(cgImage: ref)
    else { return false }
    return actual.pixels == expected.pixels
  }

  private static func replayDirectionReversal() -> Bool {
    let engine = ScrollingCaptureManualScrollEngine()
    engine.lockAnchor(capturedAt: 0.0, sequenceNumber: 0, usableViewportHeightPixels: 400)
    _ = engine.recordScrollEvent(.init(timestamp: 0.020, deltaPoints: -40, hasPreciseDeltas: true, phase: .active, isSynthetic: false))
    engine.markCommitStarted()
    engine.handleCommitCompleted(
      outcome: .appended(deltaY: 80), mergeDirection: .appendFromBottom, usableContentHeight: 400,
      frameSequence: 1, frameCapturedAt: 0.033, isStillFallback: false, isIdleFlush: false,
      isBridgeAttempt: false, scaleFactor: 2, now: 0.050
    )
    // Reverse scroll must be rejected while preserving verified progress.
    let accepted = engine.recordScrollEvent(.init(timestamp: 0.080, deltaPoints: 30, hasPreciseDeltas: true, phase: .active, isSynthetic: false))
    return !accepted && engine.verifiedSequenceNumber == 1 && !engine.hasUnconsumedMotion
  }

  private static func replay(_ trace: Trace) -> Bool {
    let page = ScrollAccuracyBenchmarkCase(
      name: trace.name, width: 280, viewportHeight: 360, contentHeight: 960,
      headerHeight: 0, footerHeight: 0, offsets: trace.offsets, minimumOverallAccuracy: 1
    )
    var clock = Clock()
    let ring = ScrollingCaptureFrameRing(capacity: 8)
    let stitcher = ScrollingCaptureStitcher()
    var commits = [Int]()
    var inFlight: (frame: ScrollingCaptureFrame, dueMs: Int)?

    func startIfIdle() {
      if inFlight == nil, let frame = ring.latestFrame(after: ring.lastCommittedSequenceNumber) {
        inFlight = (frame, clock.nowMs + trace.workMs)
      }
    }

    func finishWork(through deadline: Int) -> Bool {
      while let job = inFlight, job.dueMs <= deadline {
        clock.advance(to: job.dueMs)
        let previous = commits.last ?? 0
        let index = job.frame.sequenceNumber
        guard index > previous, let update = stitcher.append(
          job.frame.image, maxOutputHeight: 32_768,
          expectedSignedDeltaPixels: trace.travel[index] - trace.travel[previous],
          renderMergedImage: false
        ), case .appended(let delta) = update.outcome,
           delta == trace.offsets[index] - trace.offsets[previous] else { return false }
        commits.append(index)
        ring.markCommitted(sequenceNumber: index)
        inFlight = nil
        startIfIdle()
      }
      return true
    }

    func consumeTrace() -> Bool {
      guard let first = ScrollAccuracyFixture.frame(for: page, offset: 0),
            stitcher.start(with: first) != nil else { return false }
      let arrivals = trace.offsets.indices.dropFirst().compactMap { i in
        trace.deliveryLagMs[i].map { (index: i, dueMs: i * 100 / 3 + $0) }
      }.sorted { $0.dueMs < $1.dueMs }

      for arrival in arrivals {
        guard finishWork(through: arrival.dueMs) else { return false }
        clock.advance(to: arrival.dueMs)
        let index = arrival.index
        let capturedAt = Double(index * 100 / 3) / 1_000
        if let latest = ring.latest, capturedAt <= latest.capturedAt { continue }
        guard let image = ScrollAccuracyFixture.frame(for: page, offset: trace.offsets[index]) else { return false }
        ring.append(ScrollingCaptureFrame(
          sequenceNumber: index, image: image, capturedAt: capturedAt, motionScore: nil
        ))
        guard ring.frames.count <= 8 else { return false }
        startIfIdle()
      }
      guard finishWork(through: .max), commits == trace.expectedCommits, clock.nowMs == trace.expectedEndMs,
            let image = stitcher.mergedImage(), let actual = ScrollAccuracyRGBA(cgImage: image),
            let reference = ScrollAccuracyFixture.expectedImage(for: page),
            let expected = ScrollAccuracyRGBA(cgImage: reference) else { return false }
      return actual.height == expected.height && actual.pixels == expected.pixels
    }

    let passed = consumeTrace()
    print("  \(trace.name) commits=\(commits) end=\(clock.nowMs)ms \(passed ? "pass" : "fail")")
    return passed
  }
}
