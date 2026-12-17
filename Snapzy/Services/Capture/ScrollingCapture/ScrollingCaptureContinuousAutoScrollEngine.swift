//
//  ScrollingCaptureContinuousAutoScrollEngine.swift
//  Snapzy
//
//  Deterministic, clock-injected Phase 4 Step B bounded continuous Auto Scroll
//  controller. Emits evenly spaced monotonic ticks while verifying frames in
//  motion whenever `D + v * T95 + tickPx <= 0.35 * H`, with early slowdown,
//  anti-oscillation hysteresis, bridge-frame recovery, height-limit gating,
//  and complete mode/pause/uniformity telemetry.
//

import CoreGraphics
import Foundation

nonisolated enum ScrollingCaptureAutoScrollMode: String, Equatable, Sendable {
  case stepA = "step-a"
  case continuousB = "continuous-b"
  case recovering = "recovering"
}

nonisolated enum ScrollingCaptureContinuousAction: Equatable, Sendable {
  /// Emit one synthetic scroll tick (`wheelDeltaY`), then wait `nextWakeDelay`.
  case emitTick(nextWakeDelay: TimeInterval)
  /// Request one in-motion verification commit for the newest eligible ring frame (or bridge).
  case commitFrame(preferredSequence: Int?, expectedSignedDeltaPixels: Int, isBridge: Bool)
  /// Stay in bounded continuous mode and wait for either a new frame, commit completion, or next tick.
  case wait(delay: TimeInterval)
  /// Hand control back to Step A closed-loop stepping (reason recorded in telemetry).
  case useStepA(reason: String)
  /// Stop emitting immediately, try bridge frame or settle and retry the same viewport.
  case recover(bridgeSequence: Int?, expectedSignedDeltaPixels: Int?)
  /// Stop Auto Scroll immediately (height limit reached or unrecoverable failure).
  case finish(reason: String)
}

/// Per-session continuous vs Step A telemetry for comparing smoothness, mode
/// switches, pauses, fallback reasons, and end-of-page finish latency.
nonisolated struct ScrollingCaptureContinuousAutoScrollTelemetry: Equatable, Sendable {
  struct MotionSample: Equatable, Sendable {
    let timestamp: TimeInterval
    let verifiedHeightPixels: Int
  }

  var continuousDistancePixels = 0
  var continuousDurationSeconds: TimeInterval = 0
  var stepADistancePixels = 0
  var stepADurationSeconds: TimeInterval = 0
  var recoveryDurationSeconds: TimeInterval = 0
  var modeTransitionCount = 0
  var fallbackToStepACount = 0
  var fallbackReasons: [String: Int] = [:]
  var pauseCount = 0
  var longestPauseSeconds: TimeInterval = 0
  var endOfPageToAutoFinishSeconds: TimeInterval?
  var ticksEmittedInContinuous = 0
  var verifiedCommitsInContinuous = 0
  var bridgeRecoveryAttempts = 0
  var motionSamples: [MotionSample] = []

  /// Measures content-motion uniformity on steady continuous segments:
  /// fraction of 100 ms windows whose verified displacement falls within ±25%
  /// of `targetVelocityPxPerSec * 0.1`.
  func steadyWindowUniformity(
    targetVelocityPxPerSec: Double,
    windowSeconds: TimeInterval = 0.10
  ) -> Double {
    guard motionSamples.count >= 2, targetVelocityPxPerSec > 0, windowSeconds > 0 else { return 0 }
    guard let start = motionSamples.first?.timestamp, let end = motionSamples.last?.timestamp,
          end - start >= windowSeconds else { return 0 }

    let expectedPerWindow = targetVelocityPxPerSec * windowSeconds
    let low = expectedPerWindow * 0.75
    let high = expectedPerWindow * 1.25
    var windows = 0
    var withinBand = 0

    func interpolatedHeight(at time: TimeInterval) -> Double {
      if time <= motionSamples[0].timestamp {
        return Double(motionSamples[0].verifiedHeightPixels)
      }
      if time >= motionSamples[motionSamples.count - 1].timestamp {
        return Double(motionSamples[motionSamples.count - 1].verifiedHeightPixels)
      }
      for idx in 1..<motionSamples.count {
        let prev = motionSamples[idx - 1]
        let next = motionSamples[idx]
        if time <= next.timestamp {
          let span = max(1e-9, next.timestamp - prev.timestamp)
          let ratio = (time - prev.timestamp) / span
          return Double(prev.verifiedHeightPixels)
            + Double(next.verifiedHeightPixels - prev.verifiedHeightPixels) * ratio
        }
      }
      return Double(motionSamples[motionSamples.count - 1].verifiedHeightPixels)
    }

    var t = start
    while t + windowSeconds <= end + 1e-6 {
      let delta = interpolatedHeight(at: t + windowSeconds) - interpolatedHeight(at: t)
      windows += 1
      if delta >= low && delta <= high {
        withinBand += 1
      }
      t += windowSeconds
    }
    return windows > 0 ? Double(withinBand) / Double(windows) : 0
  }

  /// 95th percentile gap (in milliseconds) between consecutive verified moving commits.
  func p95VerifiedMotionGapMs() -> Double {
    guard motionSamples.count >= 2 else { return 0 }
    var gaps: [Double] = []
    gaps.reserveCapacity(motionSamples.count - 1)
    for idx in 1..<motionSamples.count {
      if motionSamples[idx].verifiedHeightPixels > motionSamples[idx - 1].verifiedHeightPixels {
        gaps.append((motionSamples[idx].timestamp - motionSamples[idx - 1].timestamp) * 1_000)
      }
    }
    guard !gaps.isEmpty else { return 0 }
    let sorted = gaps.sorted()
    let p95Idx = max(0, min(sorted.count - 1, Int(ceil(0.95 * Double(sorted.count))) - 1))
    return sorted[p95Idx]
  }
}

/// Bounded continuous Auto Scroll state machine (Phase 4 Step B).
nonisolated final class ScrollingCaptureContinuousAutoScrollEngine {
  struct Configuration: Sendable {
    /// Maximum unverified + in-flight displacement fraction of usable height `H` (0.35 -> ≥65% overlap).
    var maxOverlapBudgetFraction: Double = 0.35
    /// Fraction of `H` above which velocity slows down early before hitting the budget ceiling.
    var slowdownWarningFraction: Double = 0.26
    /// Fraction of `H` below which a clean verification counts as having headroom to ramp up.
    var rampUpHeadroomFraction: Double = 0.22
    /// Consecutive headroom verifications required before increasing speed (anti-oscillation).
    var consecutiveHeadroomToRampUp: Int = 3
    /// Consecutive clean Step A verifications required before re-entering Continuous B.
    var consecutiveStepAToReenterB: Int = 3
    /// Minimum displacement (in physical pixels, above `minimumConfirmedDelta = 18`) before triggering an in-motion commit.
    var minCommitDisplacementPixels: Double = 24
    /// Conservative P0 baseline `T95` (seconds) used before 3 live samples exist.
    /// If `nil`, continuous mode refuses to activate and falls back to Step A.
    var p0ConservativeT95Seconds: TimeInterval? = 0.120
    /// Minimum usable viewport height `H` (pixels) required to run continuous mode safely.
    var minimumUsableHeightPixels: Int = 180
    /// Speed bounds (points per second; scaled by `scaleFactor`).
    var initialVelocityPointsPerSec: Double = 200
    var minVelocityPointsPerSec: Double = 96
    var maxVelocityPointsPerSec: Double = 480
    var rampUpFactor: Double = 1.15
    var slowdownFactor: Double = 0.78
    /// Maximum output height ceiling (`ScrollingCaptureConfiguration.maxOutputHeight = 32_768`).
    var maxOutputHeightPixels: Int = 32_768
    /// Single synthetic scroll tick magnitude in points (matches `ScrollingCaptureAutoScrollPolicy.wheelDeltaY`).
    var wheelTickPoints: Double = 8
    /// Consecutive boundary observations needed to auto-finish (matches `ScrollingCaptureAutoScrollPolicy.noMovementFinishThreshold`).
    var boundaryFinishThreshold: Int = 10
    /// Rolling window size for empirical `T95` emit-to-verify latency.
    var latencyWindowSize: Int = 16
  }

  let configuration: Configuration

  private(set) var mode: ScrollingCaptureAutoScrollMode = .stepA
  private(set) var usableContentHeightPixels: Int = 0
  private(set) var currentOutputHeightPixels: Int = 0
  private(set) var scaleFactor: Double = 2.0
  private(set) var currentVelocityPxPerSec: Double = 280.0
  private(set) var unverifiedDisplacementPixels: Double = 0
  private(set) var verifiedSequenceNumber: Int?
  private(set) var isCommitInFlight = false
  private(set) var consecutiveHeadroomVerifications = 0
  private(set) var consecutiveCleanStepAVerifications = 0
  private(set) var consecutiveBoundaryObservations = 0
  private(set) var consecutiveFailures = 0
  private(set) var telemetry = ScrollingCaptureContinuousAutoScrollTelemetry()

  private var modeEnteredAt: TimeInterval?
  private var nextScheduledTickAt: TimeInterval?
  private var lastMotionTickAt: TimeInterval?
  private var lastVerifiedMotionAt: TimeInterval?
  private var commitRequestedAt: TimeInterval?
  private var firstBoundaryStreakAt: TimeInterval?
  private var recentVerifyLatenciesSeconds: [TimeInterval] = []
  private var failedSequencesSinceVerified: Set<Int> = []
  private var inFlightCommitExpectedPixels: Double = 0

  init(configuration: Configuration = Configuration()) {
    self.configuration = configuration
  }

  func reset(
    at now: TimeInterval,
    usableContentHeightPixels: Int,
    currentOutputHeightPixels: Int,
    scaleFactor: CGFloat,
    initialVerifiedSequence: Int?,
    hasLiveStream: Bool
  ) {
    self.usableContentHeightPixels = max(0, usableContentHeightPixels)
    self.currentOutputHeightPixels = max(0, currentOutputHeightPixels)
    self.scaleFactor = max(1.0, Double(scaleFactor))
    self.verifiedSequenceNumber = initialVerifiedSequence
    self.unverifiedDisplacementPixels = 0
    self.isCommitInFlight = false
    self.consecutiveHeadroomVerifications = 0
    self.consecutiveCleanStepAVerifications = 0
    self.consecutiveBoundaryObservations = 0
    self.consecutiveFailures = 0
    self.nextScheduledTickAt = now
    self.lastMotionTickAt = nil
    self.lastVerifiedMotionAt = now
    self.commitRequestedAt = nil
    self.firstBoundaryStreakAt = nil
    self.recentVerifyLatenciesSeconds.removeAll()
    self.failedSequencesSinceVerified.removeAll()
    self.inFlightCommitExpectedPixels = 0
    self.telemetry = ScrollingCaptureContinuousAutoScrollTelemetry()
    self.telemetry.motionSamples.append(
      .init(timestamp: now, verifiedHeightPixels: self.currentOutputHeightPixels)
    )

    self.currentVelocityPxPerSec = configuration.initialVelocityPointsPerSec * self.scaleFactor
    self.modeEnteredAt = now

    if canEnterContinuousMode(hasLiveStream: hasLiveStream) {
      self.mode = .continuousB
    } else {
      self.mode = .stepA
      if configuration.p0ConservativeT95Seconds == nil {
        telemetry.fallbackReasons["missing-p0-t95", default: 0] += 1
      } else if !hasLiveStream {
        telemetry.fallbackReasons["no-live-stream", default: 0] += 1
      } else {
        telemetry.fallbackReasons["usable-height-too-small", default: 0] += 1
      }
    }
  }

  /// Empirical `T95` (seconds) once >= 3 verified samples exist, else P0 conservative seed.
  var effectiveT95Seconds: TimeInterval? {
    if recentVerifyLatenciesSeconds.count >= 3 {
      let sorted = recentVerifyLatenciesSeconds.sorted()
      let index = max(0, min(sorted.count - 1, Int(ceil(0.95 * Double(sorted.count))) - 1))
      return sorted[index]
    }
    return configuration.p0ConservativeT95Seconds
  }

  var tickPixels: Double {
    configuration.wheelTickPoints * scaleFactor
  }

  var minVelocityPxPerSec: Double {
    configuration.minVelocityPointsPerSec * scaleFactor
  }

  var maxVelocityPxPerSec: Double {
    configuration.maxVelocityPointsPerSec * scaleFactor
  }

  var overlapBudgetPixels: Double {
    configuration.maxOverlapBudgetFraction * Double(max(0, usableContentHeightPixels))
  }

  func canEnterContinuousMode(hasLiveStream: Bool) -> Bool {
    guard hasLiveStream else { return false }
    guard effectiveT95Seconds != nil else { return false }
    guard usableContentHeightPixels >= configuration.minimumUsableHeightPixels else { return false }
    guard currentOutputHeightPixels < configuration.maxOutputHeightPixels else { return false }
    return true
  }

  /// Exact budget check from P4 Step B: `D + v * T95 + tickPx <= 0.35 * H`.
  func canEmitNextTick(tickPxOverride: Double? = nil) -> Bool {
    guard mode == .continuousB else { return false }
    guard let t95 = effectiveT95Seconds else { return false }
    guard usableContentHeightPixels >= configuration.minimumUsableHeightPixels else { return false }

    let stepTick = tickPxOverride ?? tickPixels
    // Hard height ceiling: touching or exceeding 32,768 px prevents the next tick.
    if Double(currentOutputHeightPixels) + unverifiedDisplacementPixels + stepTick
      >= Double(configuration.maxOutputHeightPixels)
    {
      return false
    }

    let projected = unverifiedDisplacementPixels + currentVelocityPxPerSec * t95 + stepTick
    return projected <= overlapBudgetPixels
  }

  /// Preserves unverified travel when the pointer leaves the selection region,
  /// stopping tick emission immediately without dropping posted distance.
  func notePointerExited(at now: TimeInterval) {
    accumulateModeDuration(until: now)
    nextScheduledTickAt = nil
    telemetry.pauseCount += 1
  }

  /// Re-syncs tick cadence when pointer returns without firing catch-up bursts.
  func notePointerReturned(at now: TimeInterval) {
    accumulateModeDuration(until: now)
    nextScheduledTickAt = now
  }

  /// Updates conservative unverified displacement when observed wheel distance exceeds posted estimate.
  func observeSyntheticScrollDeltaPixels(_ signedDeltaPixels: Double) {
    let magnitude = abs(signedDeltaPixels)
    if magnitude > unverifiedDisplacementPixels {
      unverifiedDisplacementPixels = magnitude
    }
  }

  /// Evaluates the next deterministic action for the Continuous B loop at monotonic time `now`.
  func nextAction(
    now: TimeInterval,
    ringFrames: [ScrollingCaptureFrameCandidateMetadata],
    pointerInsideSelection: Bool,
    stopRequested: Bool,
    hasLiveStream: Bool
  ) -> ScrollingCaptureContinuousAction {
    accumulateModeDuration(until: now)

    if stopRequested {
      return .finish(reason: "stop-requested")
    }

    if currentOutputHeightPixels >= configuration.maxOutputHeightPixels {
      return .finish(reason: "height-limit")
    }

    if !hasLiveStream {
      transition(to: .stepA, at: now, reason: "stream-lost")
      return .useStepA(reason: "stream-lost")
    }

    guard pointerInsideSelection else {
      return .wait(delay: 0.05)
    }

    if mode == .stepA {
      return .useStepA(reason: "step-a-active")
    }

    if mode == .recovering {
      guard !isCommitInFlight else { return .wait(delay: 0.02) }
      // Never emit ticks in `.recovering`: try untried chronological bridge frame first.
      let bridge = selectBridgeFrame(from: ringFrames)
      let expected = unverifiedDisplacementPixels >= 12 ? -Int(unverifiedDisplacementPixels.rounded()) : nil
      if bridge != nil {
        telemetry.bridgeRecoveryAttempts += 1
      }
      return .recover(bridgeSequence: bridge?.sequenceNumber, expectedSignedDeltaPixels: expected)
    }

    // Mode == .continuousB:
    // 1. If a commit is not in flight and we have an eligible fresh frame with enough
    //    unverified travel (or approaching overlap warning threshold), verify it in motion!
    let minCommitPx = configuration.minCommitDisplacementPixels
    let eligibleNewest = newestEligibleFrame(from: ringFrames)
    if !isCommitInFlight,
       let frame = eligibleNewest,
       unverifiedDisplacementPixels >= minCommitPx
    {
      let expected = -Int(max(tickPixels, unverifiedDisplacementPixels).rounded())
      return .commitFrame(
        preferredSequence: frame.sequenceNumber,
        expectedSignedDeltaPixels: expected,
        isBridge: false
      )
    }

    // 2. Check height ceiling: if emitting one more tick would touch/exceed 32,768 px,
    //    stop emitting and verify remaining movement before finishing.
    if Double(currentOutputHeightPixels) + unverifiedDisplacementPixels + tickPixels
      >= Double(configuration.maxOutputHeightPixels)
    {
      if !isCommitInFlight, let frame = eligibleNewest, unverifiedDisplacementPixels > 2 {
        return .commitFrame(
          preferredSequence: frame.sequenceNumber,
          expectedSignedDeltaPixels: -Int(unverifiedDisplacementPixels.rounded()),
          isBridge: false
        )
      }
      if !isCommitInFlight && unverifiedDisplacementPixels <= 2 {
        return .finish(reason: "height-limit")
      }
      return .wait(delay: 0.02)
    }

    // 3. Budget check: D + v * T95 + tickPx <= 0.35 * H
    guard let t95 = effectiveT95Seconds else {
      transition(to: .stepA, at: now, reason: "missing-t95")
      return .useStepA(reason: "missing-t95")
    }

    let projected = unverifiedDisplacementPixels + currentVelocityPxPerSec * t95 + tickPixels
    if projected > overlapBudgetPixels {
      // Try slowing down early before giving up continuous mode.
      if currentVelocityPxPerSec > minVelocityPxPerSec + 1 {
        slowDownVelocity()
        let reducedProjected = unverifiedDisplacementPixels + currentVelocityPxPerSec * t95 + tickPixels
        if reducedProjected <= overlapBudgetPixels {
          return scheduleOrEmitTick(at: now)
        }
      }
      // Wait for the in-flight verification to land (bounded overlap reserve exhausted).
      if isCommitInFlight {
        return .wait(delay: 0.016)
      }
      // If unverified travel is piling up with no usable stream frame to verify it,
      // drop cleanly to Step A instead of stalling or losing overlap.
      if eligibleNewest == nil && unverifiedDisplacementPixels >= overlapBudgetPixels * 0.75 {
        transition(to: .stepA, at: now, reason: "overlap-budget-exhausted")
        return .useStepA(reason: "overlap-budget-exhausted")
      }
      return .wait(delay: 0.016)
    }

    // Reduce velocity early when approaching slowdown warning fraction (0.26 * H).
    if projected > configuration.slowdownWarningFraction * Double(usableContentHeightPixels) {
      slowDownVelocity()
    }

    return scheduleOrEmitTick(at: now)
  }

  /// Must be called right after the coordinator actually posts one synthetic tick.
  func noteTickEmitted(at now: TimeInterval) {
    accumulateModeDuration(until: now)
    unverifiedDisplacementPixels += tickPixels
    telemetry.ticksEmittedInContinuous += 1
    lastMotionTickAt = now
    // Monotonic spacing without catch-up burst: always advance from `now`.
    let interval = max(0.012, tickPixels / max(1, currentVelocityPxPerSec))
    nextScheduledTickAt = now + interval
  }

  /// Must be called when an in-motion or recovery verification commit starts.
  func noteCommitStarted(at now: TimeInterval, expectedSignedDeltaPixels: Int?) {
    isCommitInFlight = true
    commitRequestedAt = now
    inFlightCommitExpectedPixels = Double(abs(expectedSignedDeltaPixels ?? Int(unverifiedDisplacementPixels.rounded())))
  }

  /// Updates verified progress, latency `T95`, speed control, mode hysteresis, and telemetry
  /// after either a Continuous B, Recovery, or Step A commit finishes.
  func handleCommitResult(
    update: ScrollingCaptureStitchUpdate?,
    frameSequence: Int?,
    at now: TimeInterval,
    hasLiveStream: Bool
  ) {
    accumulateModeDuration(until: now)
    isCommitInFlight = false

    if let update, update.usableContentHeight > 0 {
      usableContentHeightPixels = update.usableContentHeight
    }
    if let update {
      currentOutputHeightPixels = update.outputHeight
    }

    if let commitRequestedAt {
      let latency = max(0.001, now - commitRequestedAt)
      self.commitRequestedAt = nil
      if let update, case .appended = update.outcome {
        recentVerifyLatenciesSeconds.append(latency)
        if recentVerifyLatenciesSeconds.count > configuration.latencyWindowSize {
          recentVerifyLatenciesSeconds.removeFirst()
        }
      }
    }

    guard let update else {
      consecutiveFailures += 1
      consecutiveHeadroomVerifications = 0
      consecutiveCleanStepAVerifications = 0
      if let frameSequence { failedSequencesSinceVerified.insert(frameSequence) }
      if mode == .continuousB {
        transition(to: .recovering, at: now, reason: "missing-update")
      }
      return
    }

    let isBlank = update.safety == .tentative(reason: "blank-overlap-estimated")
      || update.safety == .tentative(reason: "blank-overlap-limit")
    let didInvokeVision = update.alignmentDebug?.didInvokeVision ?? false

    switch update.outcome {
    case .initialized:
      verifiedSequenceNumber = frameSequence
      failedSequencesSinceVerified.removeAll()

    case .appended(let deltaY):
      consecutiveFailures = 0
      consecutiveBoundaryObservations = 0
      firstBoundaryStreakAt = nil
      failedSequencesSinceVerified.removeAll()
      if let frameSequence {
        verifiedSequenceNumber = max(verifiedSequenceNumber ?? frameSequence, frameSequence)
      }

      if let lastVerifiedMotionAt {
        let gap = now - lastVerifiedMotionAt
        if gap > 0.150 {
          telemetry.pauseCount += 1
        }
        telemetry.longestPauseSeconds = max(telemetry.longestPauseSeconds, gap)
      }
      lastVerifiedMotionAt = now
      telemetry.motionSamples.append(.init(timestamp: now, verifiedHeightPixels: update.outputHeight))

      unverifiedDisplacementPixels = max(0, unverifiedDisplacementPixels - Double(deltaY))

      switch mode {
      case .continuousB:
        telemetry.continuousDistancePixels += deltaY
        telemetry.verifiedCommitsInContinuous += 1
        if isBlank {
          // Blank overlap is uncertain -> drop safely to Step A until real content verifies.
          transition(to: .stepA, at: now, reason: "blank-overlap")
        } else if didInvokeVision {
          // Vision fallback means content is ambiguous/faded/repeating -> slow down or fall back to A.
          slowDownVelocity()
          transition(to: .stepA, at: now, reason: "vision-fallback")
        } else if let t95 = effectiveT95Seconds {
          let projected = unverifiedDisplacementPixels + currentVelocityPxPerSec * t95 + tickPixels
          let headroomCeiling = configuration.rampUpHeadroomFraction * Double(usableContentHeightPixels)
          if projected <= headroomCeiling {
            consecutiveHeadroomVerifications += 1
            if consecutiveHeadroomVerifications >= configuration.consecutiveHeadroomToRampUp {
              currentVelocityPxPerSec = min(
                maxVelocityPxPerSec,
                currentVelocityPxPerSec * configuration.rampUpFactor
              )
              consecutiveHeadroomVerifications = 0
            }
          } else {
            consecutiveHeadroomVerifications = 0
            if projected > configuration.slowdownWarningFraction * Double(usableContentHeightPixels) {
              slowDownVelocity()
            }
          }
        }

      case .recovering:
        telemetry.stepADistancePixels += deltaY
        // Reconnected after lost evidence -> enter Step A (must earn 3 clean commits to re-enter B).
        consecutiveCleanStepAVerifications = 0
        transition(to: .stepA, at: now, reason: "recovered-to-step-a")

      case .stepA:
        telemetry.stepADistancePixels += deltaY
        if !isBlank && !didInvokeVision && canEnterContinuousMode(hasLiveStream: hasLiveStream) {
          consecutiveCleanStepAVerifications += 1
          if consecutiveCleanStepAVerifications >= configuration.consecutiveStepAToReenterB {
            consecutiveCleanStepAVerifications = 0
            consecutiveHeadroomVerifications = 0
            currentVelocityPxPerSec = configuration.initialVelocityPointsPerSec * scaleFactor
            nextScheduledTickAt = now
            transition(to: .continuousB, at: now, reason: "step-a-stable-reentry")
          }
        } else {
          consecutiveCleanStepAVerifications = 0
        }
      }

    case .reachedHeightLimit:
      unverifiedDisplacementPixels = 0
      consecutiveFailures = 0
      if let frameSequence {
        verifiedSequenceNumber = max(verifiedSequenceNumber ?? frameSequence, frameSequence)
      }
      telemetry.motionSamples.append(.init(timestamp: now, verifiedHeightPixels: update.outputHeight))

    case .ignoredNoMovement:
      consecutiveFailures = 0
      consecutiveHeadroomVerifications = 0
      consecutiveCleanStepAVerifications = 0
      if update.likelyReachedBoundary {
        if firstBoundaryStreakAt == nil {
          firstBoundaryStreakAt = now
        }
        consecutiveBoundaryObservations += 1
        if mode == .continuousB {
          // Stop continuous ticking immediately and let Step A confirm end-of-page over 10 observations.
          unverifiedDisplacementPixels = 0
          transition(to: .stepA, at: now, reason: "boundary-suspected")
        }
        if consecutiveBoundaryObservations >= configuration.boundaryFinishThreshold,
           let firstBoundaryStreakAt
        {
          telemetry.endOfPageToAutoFinishSeconds = max(0, now - firstBoundaryStreakAt)
        }
      }

    case .ignoredAlignmentFailed:
      consecutiveFailures += 1
      consecutiveHeadroomVerifications = 0
      consecutiveCleanStepAVerifications = 0
      if let frameSequence {
        failedSequencesSinceVerified.insert(frameSequence)
      }
      if mode == .continuousB {
        // Evidence lost: stop emitting ticks immediately and try bridge frames / settled retry.
        transition(to: .recovering, at: now, reason: "alignment-failed")
      }
    }
  }

  /// Called when Auto Scroll auto-finishes after reaching the boundary threshold.
  func noteAutoFinishAtBoundary(at now: TimeInterval) {
    accumulateModeDuration(until: now)
    if let firstBoundaryStreakAt, telemetry.endOfPageToAutoFinishSeconds == nil {
      telemetry.endOfPageToAutoFinishSeconds = max(0, now - firstBoundaryStreakAt)
    }
  }

  /// Forces transition into Step A (e.g. if bridge/settle recovery fails or external fallback requested).
  func forceFallbackToStepA(at now: TimeInterval, reason: String) {
    accumulateModeDuration(until: now)
    consecutiveHeadroomVerifications = 0
    consecutiveCleanStepAVerifications = 0
    transition(to: .stepA, at: now, reason: reason)
  }

  // MARK: - Private Helpers

  private func scheduleOrEmitTick(at now: TimeInterval) -> ScrollingCaptureContinuousAction {
    let targetTime = nextScheduledTickAt ?? now
    if now + 1e-6 >= targetTime {
      let nextInterval = max(0.012, tickPixels / max(1, currentVelocityPxPerSec))
      return .emitTick(nextWakeDelay: nextInterval)
    }
    return .wait(delay: max(0.005, targetTime - now))
  }

  private func slowDownVelocity() {
    currentVelocityPxPerSec = max(
      minVelocityPxPerSec,
      currentVelocityPxPerSec * configuration.slowdownFactor
    )
    consecutiveHeadroomVerifications = 0
  }

  private func newestEligibleFrame(
    from ringFrames: [ScrollingCaptureFrameCandidateMetadata]
  ) -> ScrollingCaptureFrameCandidateMetadata? {
    ringFrames.last { frame in
      if let verifiedSequenceNumber, frame.sequenceNumber <= verifiedSequenceNumber {
        return false
      }
      if failedSequencesSinceVerified.contains(frame.sequenceNumber) {
        return false
      }
      if let lastMotionTickAt, frame.capturedAt <= lastMotionTickAt - 0.15 {
        return false
      }
      return true
    }
  }

  private func selectBridgeFrame(
    from ringFrames: [ScrollingCaptureFrameCandidateMetadata]
  ) -> ScrollingCaptureFrameCandidateMetadata? {
    let eligible = ringFrames.filter { frame in
      if let verifiedSequenceNumber, frame.sequenceNumber <= verifiedSequenceNumber {
        return false
      }
      if failedSequencesSinceVerified.contains(frame.sequenceNumber) {
        return false
      }
      return true
    }
    guard !eligible.isEmpty else { return nil }
    if let earliestFailed = failedSequencesSinceVerified.min(),
       let bridge = eligible.first(where: { $0.sequenceNumber < earliestFailed })
    {
      return bridge
    }
    return eligible.first
  }

  private func transition(
    to newMode: ScrollingCaptureAutoScrollMode,
    at now: TimeInterval,
    reason: String
  ) {
    guard newMode != mode else { return }
    let previous = mode
    mode = newMode
    modeEnteredAt = now
    telemetry.modeTransitionCount += 1
    if previous == .continuousB && (newMode == .stepA || newMode == .recovering) {
      telemetry.fallbackToStepACount += 1
      telemetry.fallbackReasons[reason, default: 0] += 1
    } else if previous == .recovering && newMode == .stepA {
      telemetry.fallbackReasons[reason, default: 0] += 1
    }
  }

  private func accumulateModeDuration(until now: TimeInterval) {
    guard let entered = modeEnteredAt else {
      modeEnteredAt = now
      return
    }
    let delta = max(0, now - entered)
    modeEnteredAt = now
    switch mode {
    case .continuousB:
      telemetry.continuousDurationSeconds += delta
    case .stepA:
      telemetry.stepADurationSeconds += delta
    case .recovering:
      telemetry.recoveryDurationSeconds += delta
    }
  }
}
