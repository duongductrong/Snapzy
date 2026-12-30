//
//  ScrollingCaptureManualScrollEngine.swift
//  Snapzy
//
//  Event-driven manual scroll timeline, overlap-aware bridge-frame selection,
//  and decoupled settled-frame verification for scrolling capture.
//

import CoreGraphics
import Foundation

nonisolated enum ScrollingCaptureScrollPhase: Equatable, Sendable {
  case active
  case momentum
  case ended
}

nonisolated struct ScrollingCaptureScrollInputEvent: Equatable, Sendable {
  let timestamp: TimeInterval
  let deltaPoints: CGFloat
  let hasPreciseDeltas: Bool
  let phase: ScrollingCaptureScrollPhase
  let isSynthetic: Bool
}

nonisolated struct ScrollingCaptureFrameCandidateMetadata: Equatable, Sendable {
  let sequenceNumber: Int
  let capturedAt: TimeInterval
}

nonisolated struct ScrollingCaptureCommitPlan: Equatable, Sendable {
  let reason: String
  let expectedSignedDeltaPixels: Int?
  let preferredFrameSequence: Int?
  let isBridgeAttempt: Bool
  let isIdleFlush: Bool
}

nonisolated enum ScrollingCaptureManualWakeAction: Equatable, Sendable {
  case idle
  case commit(ScrollingCaptureCommitPlan)
  case scheduleDeadline(after: TimeInterval)
}

nonisolated struct ScrollingCaptureSettledFrameEvidence: Sendable {
  let image: CGImage
  let capturedAt: TimeInterval
  let isVerifiedSettled: Bool
  let residualExpectedDeltaPixels: Int?
}

/// Deterministic, clock-injected manual scroll scheduler and frame selector.
/// Separates tried frames, verified stitch progress, and unconsumed scroll input
/// so commits consume only the verified travel up to the accepted frame's capture time.
nonisolated final class ScrollingCaptureManualScrollEngine {
  struct Configuration: Equatable, Sendable {
    var minimumPendingScrollPoints: CGFloat = 8
    var initialMinimumPendingScrollPoints: CGFloat = 10
    var settleDelaySeconds: TimeInterval = 0.04
    var idleTimeoutSeconds: TimeInterval = 0.28
    var minimumOverlapFraction: Double = 0.65
    var maximumResidualCarryoverFactor: Double = 1.5
    var stationaryClosureAttempts: Int = 2
  }

  let configuration: Configuration

  // Anchor & session timeline state.
  private(set) var hasLockedAnchor = false
  private(set) var anchorCapturedAt: TimeInterval?
  private(set) var sawScrollBeforeAnchorLock = false
  private(set) var minimumEligibleStreamTimestamp: TimeInterval = 0

  // Separated progress markers: verified vs tried.
  private(set) var verifiedSequenceNumber: Int?
  private(set) var verifiedCapturedAt: TimeInterval?
  private(set) var lastTriedSequenceNumber: Int?
  private(set) var failedSequenceNumbers: Set<Int> = []
  private(set) var noMovementSequenceNumbers: Set<Int> = []

  // Scroll event timeline (never cleared before stitch verification).
  private(set) var unconsumedEvents: [ScrollingCaptureScrollInputEvent] = []
  private(set) var residualSignedDeltaPixels: Double = 0
  private(set) var lockedDirection: Int?
  private(set) var hasMixedDirections = false
  private(set) var isMomentumActive = false
  private(set) var lastPhysicalScrollAt: TimeInterval?
  private(set) var lastInputEndedAt: TimeInterval?
  private(set) var lastInputWasScrollbarDrag = false
  // Thumb travel has no fixed relationship to content travel. Only a frame match
  // can tell us how many rows to add, so keep a time range instead of a distance.
  private var pendingDrag: ClosedRange<TimeInterval>?

  // Usable scrolling height (viewport minus header, footer, and bottom fade).
  private(set) var usableViewportHeightPixels: Int = 0
  private(set) var lastAcceptedDeltaPixels: Int?

  // Busy & deadline state (no periodic polling).
  private(set) var isCommitInFlight = false
  private(set) var deadlineExpiredWhileBusy = false
  private(set) var consecutiveStationaryAfterDeadline = 0
  private(set) var bridgeCommitCount = 0

  init(configuration: Configuration = Configuration()) {
    self.configuration = configuration
  }

  func reset() {
    hasLockedAnchor = false
    anchorCapturedAt = nil
    sawScrollBeforeAnchorLock = false
    minimumEligibleStreamTimestamp = 0
    verifiedSequenceNumber = nil
    verifiedCapturedAt = nil
    lastTriedSequenceNumber = nil
    failedSequenceNumbers.removeAll()
    noMovementSequenceNumbers.removeAll()
    unconsumedEvents.removeAll()
    residualSignedDeltaPixels = 0
    lockedDirection = nil
    hasMixedDirections = false
    isMomentumActive = false
    lastPhysicalScrollAt = nil
    lastInputEndedAt = nil
    lastInputWasScrollbarDrag = false
    pendingDrag = nil
    usableViewportHeightPixels = 0
    lastAcceptedDeltaPixels = nil
    isCommitInFlight = false
    deadlineExpiredWhileBusy = false
    consecutiveStationaryAfterDeadline = 0
    bridgeCommitCount = 0
  }

  /// Records the initial anchor frame once the stitcher is initialized.
  /// Keeps only events captured strictly after `capturedAt`, flagging if real
  /// scrolling occurred before a reliable anchor could be captured.
  func lockAnchor(
    capturedAt: TimeInterval,
    sequenceNumber: Int?,
    usableViewportHeightPixels: Int
  ) {
    guard !hasLockedAnchor else { return }
    hasLockedAnchor = true
    anchorCapturedAt = capturedAt
    verifiedSequenceNumber = sequenceNumber
    verifiedCapturedAt = capturedAt
    if sequenceNumber == nil {
      // Still anchor: ignore any stream frames captured at or before the still.
      minimumEligibleStreamTimestamp = max(minimumEligibleStreamTimestamp, capturedAt)
    }
    if usableViewportHeightPixels > 0 {
      self.usableViewportHeightPixels = usableViewportHeightPixels
    }

    let preAnchorMotion = unconsumedEvents.contains {
      !$0.isSynthetic && abs($0.deltaPoints) > 0.5 && $0.timestamp <= capturedAt
    }
    sawScrollBeforeAnchorLock = preAnchorMotion || (pendingDrag?.lowerBound ?? .infinity) <= capturedAt
    consumeDrag(through: capturedAt)
    // Drop only events at or before the anchor; keep post-anchor events intact.
    unconsumedEvents.removeAll { $0.timestamp <= capturedAt }
    recomputeMixedDirections()
  }

  func updateUsableViewportHeight(_ heightPixels: Int) {
    guard heightPixels > 0 else { return }
    usableViewportHeightPixels = heightPixels
  }

  /// Drop only the travel along the abandoned axis. Keep the captured
  /// anchor, frame sequence and any in-flight commit intact.
  func changeUnverifiedAxis(viewport: Int) {
    guard lockedDirection == nil else { return }
    unconsumedEvents.removeAll(keepingCapacity: true)
    pendingDrag = nil
    residualSignedDeltaPixels = 0
    hasMixedDirections = false
    isMomentumActive = false
    lastInputWasScrollbarDrag = false
    updateUsableViewportHeight(viewport)
  }

  func recordScrollbarDrag(at time: TimeInterval, ended: Bool) {
    lastInputWasScrollbarDrag = true
    // The first frame delivered after mouse-up can still show the penultimate
    // position. Keep the release pending through one settle interval.
    let through = ended ? time + configuration.settleDelaySeconds : time
    pendingDrag = min(pendingDrag?.lowerBound ?? time, time)...max(pendingDrag?.upperBound ?? through, through)
    lastPhysicalScrollAt = time
    lastInputEndedAt = ended ? time : nil
    isMomentumActive = false
    consecutiveStationaryAfterDeadline = 0
  }

  private func consumeDrag(through time: TimeInterval) {
    guard let drag = pendingDrag, time >= drag.lowerBound else { return }
    pendingDrag = time >= drag.upperBound ? nil : time.nextUp...drag.upperBound
  }

  /// Records an incoming scroll or momentum-end signal.
  /// Returns `false` if the event reversed against `lockedDirection`.
  @discardableResult
  func recordScrollEvent(_ event: ScrollingCaptureScrollInputEvent) -> Bool {
    if !event.isSynthetic {
      switch event.phase {
      case .momentum:
        isMomentumActive = true
      case .ended:
        isMomentumActive = false
        lastInputEndedAt = event.timestamp
      case .active:
        isMomentumActive = false
      }
    }

    guard abs(event.deltaPoints) > 0.5 else {
      // Zero-delta .ended signal still updates momentum/end timing so a flush triggers.
      return true
    }

    if !event.isSynthetic { lastInputWasScrollbarDrag = false }
    let direction = event.deltaPoints > 0 ? 1 : -1
    if let lockedDirection, direction != lockedDirection {
      if !event.isSynthetic {
        // Direction reversal: discard queued opposite travel but keep verified stitch state.
        unconsumedEvents.removeAll()
        pendingDrag = nil
        residualSignedDeltaPixels = 0
        hasMixedDirections = false
        consecutiveStationaryAfterDeadline = 0
      }
      return false
    }

    unconsumedEvents.append(event)
    if unconsumedEvents.count > 256 {
      // Coalesce oldest entries while preserving total travel and newest timestamps.
      let overflow = unconsumedEvents.count - 256
      let mergedDelta = unconsumedEvents.prefix(overflow).reduce(CGFloat(0)) { $0 + $1.deltaPoints }
      let lastDropped = unconsumedEvents[overflow - 1]
      unconsumedEvents.removeFirst(overflow)
      unconsumedEvents.insert(
        ScrollingCaptureScrollInputEvent(
          timestamp: lastDropped.timestamp,
          deltaPoints: mergedDelta,
          hasPreciseDeltas: lastDropped.hasPreciseDeltas,
          phase: lastDropped.phase,
          isSynthetic: lastDropped.isSynthetic
        ),
        at: 0
      )
    }

    if !event.isSynthetic {
      lastPhysicalScrollAt = event.timestamp
    }
    consecutiveStationaryAfterDeadline = 0
    recomputeMixedDirections()
    return true
  }

  /// Reconciles synthetic travel posted by Auto Scroll when manual input takes over,
  /// without double-counting synthetic events already observed via the scroll monitor.
  func absorbUnobservedAutoScrollTravel(
    postedDistancePoints: CGFloat,
    observedSyntheticDistancePoints: CGFloat,
    at timestamp: TimeInterval,
    scaleFactor: CGFloat
  ) {
    let remainingPoints = max(0, abs(postedDistancePoints) - abs(observedSyntheticDistancePoints))
    guard remainingPoints > 2 else { return }
    let sign: Double = postedDistancePoints < 0 ? -1 : 1
    residualSignedDeltaPixels += Double(remainingPoints * max(scaleFactor, 1)) * sign
    lastPhysicalScrollAt = max(lastPhysicalScrollAt ?? timestamp, timestamp)
  }

  /// Total unconsumed travel points (excluding already-accounted residual pixels).
  var unconsumedDistancePoints: CGFloat {
    unconsumedEvents.reduce(0) { $0 + $1.deltaPoints }
  }

  /// Estimated total unconsumed signed travel in pixels up to `timestamp` (or all events if nil).
  func estimatedSignedDeltaPixels(through timestamp: TimeInterval? = nil, scaleFactor: CGFloat) -> Int {
    if let pendingDrag, pendingDrag.lowerBound <= (timestamp ?? .infinity) { return 0 }
    let scale = max(scaleFactor, 1)
    let eventPoints = unconsumedEvents.reduce(CGFloat(0)) { sum, event in
      if let timestamp, event.timestamp > timestamp {
        return sum
      }
      return sum + event.deltaPoints
    }
    let total = Double(eventPoints * scale) + residualSignedDeltaPixels
    return Int(total.rounded())
  }

  var hasUnconsumedMotion: Bool {
    pendingDrag != nil || abs(unconsumedDistancePoints) > 2 || abs(residualSignedDeltaPixels) > 4
  }

  /// Maximum single-step pixel travel targeting `minimumOverlapFraction` (default ≥65% overlap).
  func fastOverlapBudgetPixels(fallbackViewportHeightPixels: Int) -> Int {
    let usable = usableViewportHeightPixels > 0 ? usableViewportHeightPixels : max(1, fallbackViewportHeightPixels)
    let maxStepFraction = max(0.10, min(0.50, 1.0 - configuration.minimumOverlapFraction))
    return max(24, Int((Double(usable) * maxStepFraction).rounded(.down)))
  }

  func markCommitStarted() {
    isCommitInFlight = true
  }

  func markDeadlineFired(at now: TimeInterval) {
    if isCommitInFlight {
      deadlineExpiredWhileBusy = true
    }
    if isMomentumActive, let lastPhysicalScrollAt, now - lastPhysicalScrollAt >= configuration.idleTimeoutSeconds {
      isMomentumActive = false
    }
  }

  /// Selects the next frame candidate from `ringFrames` (ordered oldest -> newest).
  /// Prefers the newest frame keeping ≥65% usable overlap; falls back to an earlier
  /// bridge frame when a fast flick jumped past the overlap budget or failed alignment.
  func selectCandidate(
    from ringFrames: [ScrollingCaptureFrameCandidateMetadata],
    scaleFactor: CGFloat,
    fallbackViewportHeightPixels: Int
  ) -> (frame: ScrollingCaptureFrameCandidateMetadata, isBridge: Bool)? {
    let eligible = ringFrames.filter { frame in
      if let verifiedSeq = verifiedSequenceNumber, frame.sequenceNumber <= verifiedSeq {
        return false
      }
      if frame.capturedAt <= minimumEligibleStreamTimestamp {
        return false
      }
      if failedSequenceNumbers.contains(frame.sequenceNumber)
        || noMovementSequenceNumbers.contains(frame.sequenceNumber) {
        return false
      }
      return true
    }
    guard !eligible.isEmpty else { return nil }

    if let pendingDrag {
      // Walk the frames in order to retain overlap even on very long documents.
      guard let next = eligible.first(where: { $0.capturedAt >= pendingDrag.lowerBound }) else { return nil }
      return (next, false)
    }

    let budget = fastOverlapBudgetPixels(fallbackViewportHeightPixels: fallbackViewportHeightPixels)

    // If a newer frame already failed alignment against the current verified anchor,
    // prefer an earlier bridge frame before it to step across the fast flick in order.
    if let earliestFailedSeq = failedSequenceNumbers.min() {
      let bridgeCandidates = eligible.filter { $0.sequenceNumber < earliestFailedSeq }
      if !bridgeCandidates.isEmpty {
        // Pick the furthest bridge frame inside the overlap budget, else the earliest bridge.
        if let withinBudget = bridgeCandidates.last(where: {
          abs(estimatedSignedDeltaPixels(through: $0.capturedAt, scaleFactor: scaleFactor)) <= budget
        }) {
          return (withinBudget, true)
        }
        return (bridgeCandidates[0], true)
      }
    }

    // Prefer the newest frame that stays within the ≥65% usable overlap budget.
    if let newest = eligible.last {
      let newestTravel = abs(estimatedSignedDeltaPixels(through: newest.capturedAt, scaleFactor: scaleFactor))
      if newestTravel <= budget || eligible.count == 1 {
        return (newest, false)
      }

      // Fast scroll: pick the furthest intermediate bridge frame inside the overlap budget,
      // or the earliest eligible frame after the verified anchor to step chronologically.
      if let bridge = eligible.last(where: {
        abs(estimatedSignedDeltaPixels(through: $0.capturedAt, scaleFactor: scaleFactor)) <= budget
      }) {
        return (bridge, true)
      }
      return (eligible[0], true)
    }

    return nil
  }

  /// Event-driven scheduler decision called on scroll event, new frame, commit completion, or deadline.
  func nextAction(
    now: TimeInterval,
    ringFrames: [ScrollingCaptureFrameCandidateMetadata],
    scaleFactor: CGFloat,
    fallbackViewportHeightPixels: Int,
    hasLiveStream: Bool
  ) -> ScrollingCaptureManualWakeAction {
    guard hasLockedAnchor else { return .idle }
    guard !isCommitInFlight else { return .idle }
    guard !hasMixedDirections else { return .idle }

    let hasMotion = hasUnconsumedMotion
    let hadDeferredDeadline = deadlineExpiredWhileBusy
    let newestEligibleCandidate = selectCandidate(
      from: ringFrames,
      scaleFactor: scaleFactor,
      fallbackViewportHeightPixels: fallbackViewportHeightPixels
    )

    if let drag = pendingDrag {
      deadlineExpiredWhileBusy = false
      let ended = lastInputWasScrollbarDrag && lastInputEndedAt != nil
      let deadline = ended ? drag.upperBound : drag.upperBound + configuration.idleTimeoutSeconds
      let frame = newestEligibleCandidate?.frame
      let flush = now >= deadline && (frame?.capturedAt ?? now) >= drag.upperBound
      // Without a stream, batch the drag events represented by a still capture.
      // A stationary still must not immediately request another still.
      let stillDue = frame == nil && !hasLiveStream && now >= drag.lowerBound + configuration.settleDelaySeconds
      if frame != nil || flush || stillDue {
        return .commit(ScrollingCaptureCommitPlan(
          reason: "Scrollbar drag",
          expectedSignedDeltaPixels: nil,
          preferredFrameSequence: frame?.sequenceNumber,
          isBridgeAttempt: false,
          isIdleFlush: flush || stillDue
        ))
      }
      let next = hasLiveStream ? deadline : min(deadline, drag.lowerBound + configuration.settleDelaySeconds)
      return .scheduleDeadline(after: max(0.01, next - now))
    }

    // If we have an untried bridge candidate after an alignment failure, commit immediately.
    if let candidate = newestEligibleCandidate, candidate.isBridge {
      deadlineExpiredWhileBusy = false
      let estimate = estimatedSignedDeltaPixels(through: candidate.frame.capturedAt, scaleFactor: scaleFactor)
      return .commit(
        ScrollingCaptureCommitPlan(
          reason: "Bridge frame catch-up",
          expectedSignedDeltaPixels: abs(estimate) > 2 ? estimate : nil,
          preferredFrameSequence: candidate.frame.sequenceNumber,
          isBridgeAttempt: true,
          isIdleFlush: false
        )
      )
    }

    let idleElapsed = lastPhysicalScrollAt.map { max(0, now - $0) } ?? .greatestFiniteMagnitude
    let endedRecently = lastInputEndedAt.map { $0 >= (lastPhysicalScrollAt ?? 0) } ?? false

    // If no motion and no deferred deadline, stay completely idle (no polling).
    guard hasMotion || hadDeferredDeadline else {
      return .idle
    }

    let totalEstimatedPixels = abs(estimatedSignedDeltaPixels(through: nil, scaleFactor: scaleFactor))
    let minPoints = lastAcceptedDeltaPixels == nil
      ? configuration.initialMinimumPendingScrollPoints
      : configuration.minimumPendingScrollPoints
    let minPixels = Int((minPoints * max(scaleFactor, 1)).rounded())
    let overlapBudget = fastOverlapBudgetPixels(fallbackViewportHeightPixels: fallbackViewportHeightPixels)

    // 1. If a deadline expired while busy, or idle timeout / gesture-end settle reached -> flush now.
    let reachedIdleDeadline = hadDeferredDeadline
      || idleElapsed >= configuration.idleTimeoutSeconds
      || (endedRecently && idleElapsed >= configuration.settleDelaySeconds)

    if reachedIdleDeadline {
      deadlineExpiredWhileBusy = false
      // Only reuse a stream candidate on idle flush if it was captured at/after the last scroll input;
      // otherwise request a fresh still capture so pre-input stream frames cannot falsely close motion.
      let postInputCandidate: (frame: ScrollingCaptureFrameCandidateMetadata, isBridge: Bool)?
      if let candidate = newestEligibleCandidate,
         lastPhysicalScrollAt.map({ candidate.frame.capturedAt >= $0 }) ?? true {
        postInputCandidate = candidate
      } else {
        postInputCandidate = nil
      }
      let estimate = estimatedSignedDeltaPixels(
        through: postInputCandidate?.frame.capturedAt,
        scaleFactor: scaleFactor
      )
      return .commit(
        ScrollingCaptureCommitPlan(
          reason: "Latest visible frame",
          expectedSignedDeltaPixels: abs(estimate) > 2 ? estimate : nil,
          preferredFrameSequence: postInputCandidate?.frame.sequenceNumber,
          isBridgeAttempt: postInputCandidate?.isBridge ?? false,
          isIdleFlush: true
        )
      )
    }

    // 2. If a fresh stream frame is ready and we have enough travel (or approaching overlap budget), commit now.
    if let candidate = newestEligibleCandidate {
      let candidateTravel = abs(estimatedSignedDeltaPixels(through: candidate.frame.capturedAt, scaleFactor: scaleFactor))
      let shouldCommitFrame = candidateTravel >= minPixels
        || totalEstimatedPixels >= overlapBudget
        || (idleElapsed >= configuration.settleDelaySeconds && totalEstimatedPixels >= minPixels)
      if shouldCommitFrame {
        let estimate = estimatedSignedDeltaPixels(through: candidate.frame.capturedAt, scaleFactor: scaleFactor)
        return .commit(
          ScrollingCaptureCommitPlan(
            reason: "Live stitched preview",
            expectedSignedDeltaPixels: abs(estimate) > 2 ? estimate : nil,
            preferredFrameSequence: candidate.frame.sequenceNumber,
            isBridgeAttempt: candidate.isBridge,
            isIdleFlush: false
          )
        )
      }
    } else if !hasLiveStream, totalEstimatedPixels >= overlapBudget || (idleElapsed >= configuration.settleDelaySeconds && totalEstimatedPixels >= minPixels) {
      // Still-fallback mode (no stream): commit once settle delay or overlap budget is reached.
      let estimate = estimatedSignedDeltaPixels(through: nil, scaleFactor: scaleFactor)
      return .commit(
        ScrollingCaptureCommitPlan(
          reason: "Still fallback preview",
          expectedSignedDeltaPixels: abs(estimate) > 2 ? estimate : nil,
          preferredFrameSequence: nil,
          isBridgeAttempt: false,
          isIdleFlush: false
        )
      )
    }

    // 3. Otherwise arm a single-shot deadline for the next settle/idle milestone.
    let nextWait: TimeInterval
    if (endedRecently || totalEstimatedPixels >= minPixels) && idleElapsed < configuration.settleDelaySeconds {
      nextWait = max(0.01, configuration.settleDelaySeconds - idleElapsed)
    } else {
      nextWait = max(0.01, configuration.idleTimeoutSeconds - idleElapsed)
    }
    return .scheduleDeadline(after: nextWait)
  }

  /// Updates tried/verified state and consumes ONLY verified scroll events after a commit finishes.
  func handleCommitCompleted(
    outcome: ScrollingCaptureStitchOutcome?,
    mergeDirection: ScrollingCaptureMergeDirection?,
    usableContentHeight: Int,
    frameSequence: Int?,
    frameCapturedAt: TimeInterval,
    isStillFallback: Bool,
    isIdleFlush: Bool,
    isBridgeAttempt: Bool,
    scaleFactor: CGFloat,
    now: TimeInterval
  ) {
    isCommitInFlight = false
    // The release flush is bounded even if a drag selected text or jumped beyond
    // overlap. Leave any newer input that arrived during this commit queued.
    defer {
      if isIdleFlush { consumeDrag(through: frameCapturedAt) }
    }
    if usableContentHeight > 0 {
      usableViewportHeightPixels = usableContentHeight
    }

    if let frameSequence {
      lastTriedSequenceNumber = max(lastTriedSequenceNumber ?? frameSequence, frameSequence)
    }

    if isStillFallback {
      // After a still capture, reject any stream frame older than the still timestamp.
      minimumEligibleStreamTimestamp = max(minimumEligibleStreamTimestamp, frameCapturedAt)
    }

    guard let outcome else {
      // Capture/stitch error: do NOT erase unconsumed scroll events.
      if let frameSequence {
        failedSequenceNumbers.insert(frameSequence)
      }
      return
    }

    switch outcome {
    case .initialized:
      lockAnchor(
        capturedAt: frameCapturedAt,
        sequenceNumber: frameSequence,
        usableViewportHeightPixels: usableContentHeight
      )
      failedSequenceNumbers.removeAll()
      noMovementSequenceNumbers.removeAll()
      consecutiveStationaryAfterDeadline = 0

    case .appended(let deltaY):
      let estimatedThroughFrame = estimatedSignedDeltaPixels(
        through: frameCapturedAt,
        scaleFactor: scaleFactor
      )
      consumeDrag(through: frameCapturedAt)
      // Consume ONLY events up to the accepted frame's capture time; keep events
      // that arrived while stitching was running!
      unconsumedEvents.removeAll { $0.timestamp <= frameCapturedAt }

      let directionSign = resolvedDirectionSign(from: estimatedThroughFrame)
      let verifiedSigned = Double(deltaY) * Double(directionSign)
      let leftover = Double(estimatedThroughFrame) - verifiedSigned
      // Keep bounded positive residual if the target app rendered less than events requested.
      let maxCarryover = Double(max(deltaY, 80)) * configuration.maximumResidualCarryoverFactor
      if (leftover > 0) == (Double(directionSign) > 0), abs(leftover) > 6 {
        residualSignedDeltaPixels = min(abs(leftover), maxCarryover) * Double(directionSign)
      } else {
        residualSignedDeltaPixels = 0
      }

      if lockedDirection == nil, let mergeDirection, mergeDirection != .unresolved {
        lockedDirection = directionSign
      }
      if let frameSequence {
        verifiedSequenceNumber = max(verifiedSequenceNumber ?? frameSequence, frameSequence)
      }
      verifiedCapturedAt = frameCapturedAt
      failedSequenceNumbers.removeAll()
      noMovementSequenceNumbers.removeAll()
      lastAcceptedDeltaPixels = deltaY
      consecutiveStationaryAfterDeadline = 0
      if isBridgeAttempt {
        bridgeCommitCount += 1
      }
      recomputeMixedDirections()

    case .reachedHeightLimit:
      pendingDrag = nil
      unconsumedEvents.removeAll()
      residualSignedDeltaPixels = 0
      if let frameSequence {
        verifiedSequenceNumber = max(verifiedSequenceNumber ?? frameSequence, frameSequence)
      }
      verifiedCapturedAt = frameCapturedAt
      failedSequenceNumbers.removeAll()
      noMovementSequenceNumbers.removeAll()
      consecutiveStationaryAfterDeadline = 0
      recomputeMixedDirections()

    case .ignoredNoMovement:
      if let frameSequence {
        noMovementSequenceNumbers.insert(frameSequence)
      }
      let idleElapsed = lastPhysicalScrollAt.map { max(0, now - $0) } ?? .greatestFiniteMagnitude
      let frameIsPostInput = lastPhysicalScrollAt.map { frameCapturedAt >= $0 } ?? true
      if isIdleFlush || (idleElapsed >= configuration.idleTimeoutSeconds && !isMomentumActive && frameIsPostInput) {
        consecutiveStationaryAfterDeadline += 1
        // Verified stationary after idle deadline: close leftover residual to prevent infinite retries.
        unconsumedEvents.removeAll { $0.timestamp <= frameCapturedAt }
        if consecutiveStationaryAfterDeadline >= configuration.stationaryClosureAttempts || frameIsPostInput {
          residualSignedDeltaPixels = 0
          deadlineExpiredWhileBusy = false
        }
        recomputeMixedDirections()
      }
      // If scrolling is still active or the frame predated recent input, preserve events for the next frame.

    case .ignoredAlignmentFailed:
      // Failed alignment must NOT erase unconsumed motion; mark only this frame as failed
      // so earlier bridge frames in the ring can be tried next.
      if let frameSequence {
        failedSequenceNumbers.insert(frameSequence)
      }
    }
  }

  /// Residual signed delta for a `Done` finalization pass.
  func finalizationResidualSignedDeltaPixels(scaleFactor: CGFloat) -> Int? {
    let estimate = estimatedSignedDeltaPixels(through: nil, scaleFactor: scaleFactor)
    return abs(estimate) > 2 ? estimate : nil
  }

  private func resolvedDirectionSign(from estimatedSignedDelta: Int) -> Int {
    if let lockedDirection {
      return lockedDirection
    }
    if estimatedSignedDelta != 0 {
      return estimatedSignedDelta > 0 ? 1 : -1
    }
    return -1
  }

  private func recomputeMixedDirections() {
    var seenDirection: Int?
    for event in unconsumedEvents where abs(event.deltaPoints) > 0.5 {
      let dir = event.deltaPoints > 0 ? 1 : -1
      if let seenDirection, seenDirection != dir {
        hasMixedDirections = true
        return
      }
      seenDirection = dir
    }
    hasMixedDirections = false
  }
}

/// Decoupled settled-frame verifier usable at `Done` for manual scrolling or after Auto Scroll stops.
nonisolated enum ScrollingCaptureFinalFrameVerifier {
  struct Observation: Sendable {
    let image: CGImage
    let capturedAt: TimeInterval
  }

  /// Verifies whether the viewport has stayed visually stationary across `quietInterval`
  /// across bounded observations. Mid-motion frames return `isVerifiedSettled = false`.
  static func verifySettled(
    maxAttempts: Int = 4,
    quietInterval: TimeInterval = ScrollingCaptureFrameStability.quietInterval,
    sample: (_ attempt: Int) async -> Observation?,
    sleep: (_ seconds: TimeInterval) async -> Void,
    residualExpectedDeltaPixels: Int?
  ) async -> ScrollingCaptureSettledFrameEvidence? {
    let attempts = max(1, maxAttempts)
    var stability = ScrollingCaptureFrameStability()
    var latest: Observation?

    for attempt in 0..<attempts {
      guard let observation = await sample(attempt) else { break }
      latest = observation
      if stability.observe(observation.image, at: observation.capturedAt) {
        return ScrollingCaptureSettledFrameEvidence(
          image: observation.image,
          capturedAt: observation.capturedAt,
          isVerifiedSettled: true,
          residualExpectedDeltaPixels: residualExpectedDeltaPixels
        )
      }
      if attempt + 1 < attempts {
        await sleep(quietInterval)
      }
    }

    guard let latest else { return nil }
    return ScrollingCaptureSettledFrameEvidence(
      image: latest.image,
      capturedAt: latest.capturedAt,
      isVerifiedSettled: false,
      residualExpectedDeltaPixels: residualExpectedDeltaPixels
    )
  }
}
