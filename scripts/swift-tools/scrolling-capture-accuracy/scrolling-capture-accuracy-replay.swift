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
    return ringPassed && manualPassed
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
