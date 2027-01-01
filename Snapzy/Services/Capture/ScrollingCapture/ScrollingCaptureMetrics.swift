//
//  ScrollingCaptureMetrics.swift
//  Snapzy
//
//  Lightweight per-session metrics for scrolling capture preview and stitch diagnostics.
//

import Foundation

nonisolated struct ScrollingCaptureSessionMetrics {
  private(set) var sessionStartedAt = ProcessInfo.processInfo.systemUptime
  private(set) var scrollEventCount = 0
  private(set) var totalScrollDistancePoints: CGFloat = 0

  private(set) var livePreviewStartAttempts = 0
  private(set) var livePreviewStartFailures = 0
  private(set) var livePreviewFallbackActivations = 0
  private(set) var livePreviewFailureCount = 0
  private(set) var livePreviewFrameCount = 0
  private(set) var livePreviewPublishDurationTotalMs = 0
  private(set) var livePreviewGapTotalMs = 0
  private(set) var livePreviewGapMaxMs = 0
  private(set) var previewTruthLiveAheadCount = 0
  private(set) var previewTruthLiveAheadMaxLagMs = 0

  private(set) var commitScheduleCount = 0
  private(set) var commitCoalescedCount = 0
  private(set) var streamCommitFrameCount = 0
  private(set) var stillFallbackCommitFrameCount = 0
  private(set) var duplicateCommitFrameCount = 0
  private(set) var commitFrameAgeTotalMs = 0
  private(set) var commitFrameAgeMaxMs = 0

  private(set) var refreshAttemptCount = 0
  private(set) var refreshSuccessCount = 0
  private(set) var refreshFailureCount = 0
  private(set) var refreshCaptureDurationTotalMs = 0
  private(set) var refreshStitchDurationTotalMs = 0
  private(set) var refreshPreviewPublishDurationTotalMs = 0
  private(set) var refreshDurationTotalMs = 0
  private(set) var refreshReasonCounts: [String: Int] = [:]

  private(set) var initializedCount = 0
  private(set) var appendedCount = 0
  private(set) var ignoredNoMovementCount = 0
  private(set) var likelyBoundaryNoMovementCount = 0
  private(set) var ignoredAlignmentFailedCount = 0
  private(set) var reachedHeightLimitCount = 0
  private(set) var alignmentFailureStreakMax = 0
  private(set) var fastGuidedMatchCount = 0
  private(set) var guidedVisionMatchCount = 0
  private(set) var recoveryVisionMatchCount = 0
  private(set) var visionEstimateCount = 0
  private(set) var visionInvokedCount = 0
  private(set) var fastPathSkippedVisionCount = 0
  private(set) var recoveryStitchDurationMaxMs = 0
  private var recoveryStitchDurationsMs: [Int] = []
  private(set) var unsafeStitchCount = 0
  private(set) var tentativeStitchCount = 0
  private(set) var matcherConfidenceTotal = 0.0
  private(set) var matcherConfidenceCount = 0
  private(set) var appendedDeltaTotalPixels = 0
  private(set) var appendedDeltaMaxPixels = 0

  private(set) var finalizingStartCount = 0
  private(set) var finalizingDurationTotalMs = 0
  private(set) var finalizingBlockedInputCount = 0
  private(set) var preStartEscapeCancelCount = 0
  private(set) var autoScrollTickCount = 0
  private(set) var autoScrollSettledCommitCount = 0
  private(set) var autoScrollRejectedStaleFrameCount = 0
  private(set) var autoScrollSettleCount = 0
  private(set) var autoScrollSettleDurationTotalMs = 0
  private(set) var autoScrollSettleDurationMaxMs = 0
  private(set) var autoScrollSettleStillFallbackCount = 0
  private(set) var autoScrollContinuousDistancePx = 0
  private(set) var autoScrollContinuousDurationMs = 0
  private(set) var autoScrollStepADistancePx = 0
  private(set) var autoScrollStepADurationMs = 0
  private(set) var autoScrollModeTransitions = 0
  private(set) var autoScrollFallbacksToStepA = 0
  private(set) var autoScrollLongestPauseMs = 0
  private(set) var autoScrollEndToAutoFinishMs: Int?
  private(set) var autoScrollFallbackReasons: [String: Int] = [:]
  private(set) var stopAutoScrollToManualCount = 0
  private(set) var stopAutoScrollToManualTotalMs = 0
  private(set) var stopAutoScrollToManualMaxMs = 0
  private(set) var doneToUsableImageMs: Int?
  private(set) var autoEndToUsableImageMs: Int?
  private(set) var bridgeCommitCount = 0
  private(set) var streamCallbackCount = 0
  private(set) var streamCompleteFrameCount = 0
  private(set) var streamDroppedFrameCount = 0
  private(set) var streamFrameAgeAvgMs = 0.0
  private(set) var streamSurfaceHoldAvgMs = 0.0
  private(set) var streamSurfaceHoldMaxMs = 0.0

  private var lastLivePreviewFrameAt: TimeInterval?
  private var currentAlignmentFailureStreak = 0
  private var finalizingStartedAt: TimeInterval?
  private var finishRequestedAt: TimeInterval?
  private var finishTriggeredByAutoEnd = false

  var hadActivity: Bool {
    scrollEventCount > 0
      || livePreviewStartAttempts > 0
      || livePreviewFrameCount > 0
      || previewTruthLiveAheadCount > 0
      || refreshAttemptCount > 0
      || finalizingStartCount > 0
      || preStartEscapeCancelCount > 0
  }

  mutating func recordScrollEvent(deltaY: CGFloat) {
    scrollEventCount += 1
    totalScrollDistancePoints += deltaY
  }

  mutating func recordLivePreviewStart(success: Bool) {
    livePreviewStartAttempts += 1
    if !success {
      livePreviewStartFailures += 1
    }
  }

  mutating func recordLivePreviewFallbackActivation() {
    livePreviewFallbackActivations += 1
  }

  mutating func recordLivePreviewFailure() {
    livePreviewFailureCount += 1
    livePreviewFallbackActivations += 1
  }

  mutating func recordLivePreviewFramePublished(
    at timestamp: TimeInterval,
    publishDurationMs: Int
  ) {
    livePreviewFrameCount += 1
    livePreviewPublishDurationTotalMs += publishDurationMs

    if let lastLivePreviewFrameAt {
      let gapMs = Int(((timestamp - lastLivePreviewFrameAt) * 1_000).rounded())
      livePreviewGapTotalMs += gapMs
      livePreviewGapMaxMs = max(livePreviewGapMaxMs, gapMs)
    }

    lastLivePreviewFrameAt = timestamp
  }

  mutating func recordPreviewTruthLiveAhead(lagMs: Int) {
    previewTruthLiveAheadCount += 1
    previewTruthLiveAheadMaxLagMs = max(previewTruthLiveAheadMaxLagMs, lagMs)
  }

  mutating func recordCommitScheduled() {
    commitScheduleCount += 1
  }

  mutating func recordCommitCoalesced() {
    commitCoalescedCount += 1
  }

  mutating func recordCommitFrameSelected(
    source: ScrollingCaptureCommitFrameSource,
    frameAgeMs: Int?,
    isDuplicateFrame: Bool
  ) {
    switch source {
    case .stream:
      streamCommitFrameCount += 1
    case .stillFallback:
      stillFallbackCommitFrameCount += 1
    }

    if isDuplicateFrame {
      duplicateCommitFrameCount += 1
    }

    if let frameAgeMs {
      commitFrameAgeTotalMs += frameAgeMs
      commitFrameAgeMaxMs = max(commitFrameAgeMaxMs, frameAgeMs)
    }
  }

  mutating func recordRefreshSuccess(
    reason: String,
    captureDurationMs: Int,
    stitchDurationMs: Int,
    previewPublishDurationMs: Int,
    totalDurationMs: Int,
    outcome: ScrollingCaptureStitchOutcome,
    alignmentDebug: ScrollingCaptureAlignmentDebugInfo?,
    safety: ScrollingCaptureStitchSafety = .confirmed
  ) {
    refreshAttemptCount += 1
    refreshSuccessCount += 1
    refreshReasonCounts[reason, default: 0] += 1
    refreshCaptureDurationTotalMs += captureDurationMs
    refreshStitchDurationTotalMs += stitchDurationMs
    refreshPreviewPublishDurationTotalMs += previewPublishDurationMs
    refreshDurationTotalMs += totalDurationMs

    switch outcome {
    case .initialized:
      initializedCount += 1
      currentAlignmentFailureStreak = 0
    case .appended:
      appendedCount += 1
      currentAlignmentFailureStreak = 0
      if let appendDeltaY = alignmentDebug?.appendDeltaY {
        appendedDeltaTotalPixels += appendDeltaY
        appendedDeltaMaxPixels = max(appendedDeltaMaxPixels, appendDeltaY)
      }
    case .ignoredNoMovement:
      ignoredNoMovementCount += 1
    case .ignoredAlignmentFailed:
      ignoredAlignmentFailedCount += 1
      currentAlignmentFailureStreak += 1
      alignmentFailureStreakMax = max(alignmentFailureStreakMax, currentAlignmentFailureStreak)
    case .reachedHeightLimit:
      reachedHeightLimitCount += 1
      currentAlignmentFailureStreak = 0
    }

    switch safety {
    case .confirmed:
      break
    case .tentative:
      tentativeStitchCount += 1
    case .unsafe:
      unsafeStitchCount += 1
    }

    if let alignmentDebug {
      if alignmentDebug.path == .duplicateBoundary {
        likelyBoundaryNoMovementCount += 1
      }

      if alignmentDebug.usedVisionEstimate {
        visionEstimateCount += 1
      }

      if alignmentDebug.path != .initialFrame {
        if alignmentDebug.didInvokeVision {
          visionInvokedCount += 1
          recoveryStitchDurationsMs.append(stitchDurationMs)
          recoveryStitchDurationMaxMs = max(recoveryStitchDurationMaxMs, stitchDurationMs)
        } else {
          fastPathSkippedVisionCount += 1
        }
      }

      switch alignmentDebug.path {
      case .fastGuided:
        fastGuidedMatchCount += 1
      case .guidedVision:
        guidedVisionMatchCount += 1
      case .recoveryVision:
        recoveryVisionMatchCount += 1
      default:
        break
      }

      matcherConfidenceTotal += alignmentDebug.confidence
      matcherConfidenceCount += 1
    }
  }

  mutating func recordRefreshFailure(
    reason: String,
    captureDurationMs: Int,
    stitchDurationMs: Int,
    totalDurationMs: Int
  ) {
    refreshAttemptCount += 1
    refreshFailureCount += 1
    refreshReasonCounts[reason, default: 0] += 1
    refreshCaptureDurationTotalMs += captureDurationMs
    refreshStitchDurationTotalMs += stitchDurationMs
    refreshDurationTotalMs += totalDurationMs
  }

  mutating func recordFinalizingStarted(
    at timestamp: TimeInterval,
    triggeredByAutoEnd: Bool = false
  ) {
    finalizingStartCount += 1
    finalizingStartedAt = timestamp
    finishRequestedAt = timestamp
    finishTriggeredByAutoEnd = triggeredByAutoEnd
  }

  mutating func recordFinalizingCompleted(at timestamp: TimeInterval) {
    guard let finalizingStartedAt else { return }
    finalizingDurationTotalMs += Int(((timestamp - finalizingStartedAt) * 1_000).rounded())
    self.finalizingStartedAt = nil
  }

  mutating func recordUsableImageReady(at timestamp: TimeInterval) {
    guard let finishRequestedAt else { return }
    let elapsedMs = max(0, Int(((timestamp - finishRequestedAt) * 1_000).rounded()))
    if finishTriggeredByAutoEnd {
      autoEndToUsableImageMs = elapsedMs
    } else {
      doneToUsableImageMs = elapsedMs
    }
    self.finishRequestedAt = nil
  }

  mutating func recordStopAutoScrollToManual(durationMs: Int) {
    let clamped = max(0, durationMs)
    stopAutoScrollToManualCount += 1
    stopAutoScrollToManualTotalMs += clamped
    stopAutoScrollToManualMaxMs = max(stopAutoScrollToManualMaxMs, clamped)
  }

  mutating func recordAutoScrollSettle(durationMs: Int, usedStillFallback: Bool) {
    let clamped = max(0, durationMs)
    autoScrollSettleCount += 1
    autoScrollSettleDurationTotalMs += clamped
    autoScrollSettleDurationMaxMs = max(autoScrollSettleDurationMaxMs, clamped)
    if usedStillFallback {
      autoScrollSettleStillFallbackCount += 1
    }
  }

  mutating func recordContinuousAutoScrollTelemetry(
    _ telemetry: ScrollingCaptureContinuousAutoScrollTelemetry
  ) {
    autoScrollContinuousDistancePx += telemetry.continuousDistancePixels
    autoScrollContinuousDurationMs += Int((telemetry.continuousDurationSeconds * 1_000).rounded())
    autoScrollStepADistancePx += telemetry.stepADistancePixels
    autoScrollStepADurationMs += Int((telemetry.stepADurationSeconds * 1_000).rounded())
    autoScrollModeTransitions += telemetry.modeTransitionCount
    autoScrollFallbacksToStepA += telemetry.fallbackToStepACount
    let pauseMs = Int((telemetry.longestPauseSeconds * 1_000).rounded())
    autoScrollLongestPauseMs = max(autoScrollLongestPauseMs, pauseMs)
    if let endMs = telemetry.endOfPageToAutoFinishSeconds.map({ Int(($0 * 1_000).rounded()) }) {
      autoScrollEndToAutoFinishMs = endMs
    }
    for (reason, count) in telemetry.fallbackReasons {
      autoScrollFallbackReasons[reason, default: 0] += count
    }
  }

  mutating func recordFinalizingBlockedInput() {
    finalizingBlockedInputCount += 1
  }

  mutating func recordPreStartEscapeCancel() {
    preStartEscapeCancelCount += 1
  }

  mutating func recordAutoScrollTick() {
    autoScrollTickCount += 1
  }

  mutating func recordAutoScrollSettledCommit() {
    autoScrollSettledCommitCount += 1
  }

  mutating func recordAutoScrollRejectedStaleFrame() {
    autoScrollRejectedStaleFrameCount += 1
  }

  mutating func recordBridgeCommit() {
    bridgeCommitCount += 1
  }

  mutating func recordStreamStats(_ stats: ScrollingCaptureFrameSource.StreamStats) {
    streamCallbackCount = stats.callbackCount
    streamCompleteFrameCount = stats.completeFrameCount
    streamDroppedFrameCount = stats.droppedIncompleteCount
      + stats.droppedInvalidTimestampCount
      + stats.droppedThrottledCount
      + stats.conversionFailureCount
    streamFrameAgeAvgMs = stats.deliveredFrameCount > 0
      ? stats.frameAgeTotalMs / Double(stats.deliveredFrameCount)
      : 0
    let holdSamples = stats.deliveredFrameCount + stats.conversionFailureCount
    streamSurfaceHoldAvgMs = holdSamples > 0
      ? stats.surfaceHoldTotalMs / Double(holdSamples)
      : 0
    streamSurfaceHoldMaxMs = stats.surfaceHoldMaxMs
  }

  func summaryContext(reason: String) -> [String: String] {
    let sessionDurationSeconds = max(0, ProcessInfo.processInfo.systemUptime - sessionStartedAt)
    let livePreviewGapCount = max(0, livePreviewFrameCount - 1)

    return [
      "reason": reason,
      "durationSeconds": Self.formatted(sessionDurationSeconds),
      "scrollEvents": "\(scrollEventCount)",
      "scrollDistancePoints": Self.formatted(totalScrollDistancePoints),
      "refreshAttempts": "\(refreshAttemptCount)",
      "refreshSuccesses": "\(refreshSuccessCount)",
      "refreshFailures": "\(refreshFailureCount)",
      "refreshAvgMs": Self.averageString(total: refreshDurationTotalMs, count: refreshAttemptCount),
      "captureAvgMs": Self.averageString(
        total: refreshCaptureDurationTotalMs,
        count: refreshAttemptCount
      ),
      "stitchAvgMs": Self.averageString(
        total: refreshStitchDurationTotalMs,
        count: refreshAttemptCount
      ),
      "previewPublishAvgMs": Self.averageString(
        total: refreshPreviewPublishDurationTotalMs,
        count: refreshSuccessCount
      ),
      "refreshReasons": Self.compactDescription(refreshReasonCounts),
      "initialized": "\(initializedCount)",
      "appended": "\(appendedCount)",
      "ignoredNoMovement": "\(ignoredNoMovementCount)",
      "likelyBoundaryNoMovement": "\(likelyBoundaryNoMovementCount)",
      "ignoredAlignmentFailed": "\(ignoredAlignmentFailedCount)",
      "alignmentFailureStreakMax": "\(alignmentFailureStreakMax)",
      "heightLimitHits": "\(reachedHeightLimitCount)",
      "fastGuidedMatches": "\(fastGuidedMatchCount)",
      "guidedVisionMatches": "\(guidedVisionMatchCount)",
      "recoveryVisionMatches": "\(recoveryVisionMatchCount)",
      "visionEstimates": "\(visionEstimateCount)",
      "visionInvoked": "\(visionInvokedCount)",
      "fastPathSkippedVision": "\(fastPathSkippedVisionCount)",
      "recoveryStitchP95Ms": "\(Self.percentile95(recoveryStitchDurationsMs))",
      "recoveryStitchMaxMs": "\(recoveryStitchDurationMaxMs)",
      "matcherConfidenceAvg": Self.averageString(total: matcherConfidenceTotal, count: matcherConfidenceCount),
      "appendDeltaAvgPx": Self.averageString(total: appendedDeltaTotalPixels, count: appendedCount),
      "appendDeltaMaxPx": "\(appendedDeltaMaxPixels)",
      "livePreviewStarts": "\(livePreviewStartAttempts)",
      "livePreviewStartFailures": "\(livePreviewStartFailures)",
      "livePreviewFallbacks": "\(livePreviewFallbackActivations)",
      "livePreviewFailures": "\(livePreviewFailureCount)",
      "livePreviewFrames": "\(livePreviewFrameCount)",
      "commitSchedules": "\(commitScheduleCount)",
      "commitCoalesced": "\(commitCoalescedCount)",
      "streamCommitFrames": "\(streamCommitFrameCount)",
      "stillFallbackCommitFrames": "\(stillFallbackCommitFrameCount)",
      "duplicateCommitFrames": "\(duplicateCommitFrameCount)",
      "commitFrameAgeAvgMs": Self.averageString(total: commitFrameAgeTotalMs, count: streamCommitFrameCount),
      "commitFrameAgeMaxMs": "\(commitFrameAgeMaxMs)",
      "livePreviewPublishAvgMs": Self.averageString(
        total: livePreviewPublishDurationTotalMs,
        count: livePreviewFrameCount
      ),
      "livePreviewGapAvgMs": Self.averageString(total: livePreviewGapTotalMs, count: livePreviewGapCount),
      "livePreviewGapMaxMs": "\(livePreviewGapMaxMs)",
      "previewTruthLiveAhead": "\(previewTruthLiveAheadCount)",
      "previewTruthLiveAheadMaxLagMs": "\(previewTruthLiveAheadMaxLagMs)",
      "tentativeStitches": "\(tentativeStitchCount)",
      "unsafeStitches": "\(unsafeStitchCount)",
      "finalizingStarts": "\(finalizingStartCount)",
      "finalizingAvgMs": Self.averageString(total: finalizingDurationTotalMs, count: finalizingStartCount),
      "finalizingBlockedInput": "\(finalizingBlockedInputCount)",
      "preStartEscapeCancels": "\(preStartEscapeCancelCount)",
      "autoScrollTicks": "\(autoScrollTickCount)",
      "autoScrollSettledCommits": "\(autoScrollSettledCommitCount)",
      "autoScrollRejectedStaleFrames": "\(autoScrollRejectedStaleFrameCount)",
      "autoScrollSettleAvgMs": Self.averageString(
        total: autoScrollSettleDurationTotalMs,
        count: autoScrollSettleCount
      ),
      "autoScrollSettleMaxMs": "\(autoScrollSettleDurationMaxMs)",
      "autoScrollSettleStillFallbacks": "\(autoScrollSettleStillFallbackCount)",
      "autoScrollContinuousPx": "\(autoScrollContinuousDistancePx)",
      "autoScrollContinuousMs": "\(autoScrollContinuousDurationMs)",
      "autoScrollStepAPx": "\(autoScrollStepADistancePx)",
      "autoScrollStepAMs": "\(autoScrollStepADurationMs)",
      "autoScrollModeTransitions": "\(autoScrollModeTransitions)",
      "autoScrollFallbacksToStepA": "\(autoScrollFallbacksToStepA)",
      "autoScrollFallbackReasons": Self.compactDescription(autoScrollFallbackReasons),
      "autoScrollLongestPauseMs": "\(autoScrollLongestPauseMs)",
      "autoScrollEndToAutoFinishMs": autoScrollEndToAutoFinishMs.map(String.init) ?? "none",
      "stopAutoScrollToManualAvgMs": Self.averageString(
        total: stopAutoScrollToManualTotalMs,
        count: stopAutoScrollToManualCount
      ),
      "stopAutoScrollToManualMaxMs": "\(stopAutoScrollToManualMaxMs)",
      "doneToUsableImageMs": doneToUsableImageMs.map(String.init) ?? "none",
      "autoEndToUsableImageMs": autoEndToUsableImageMs.map(String.init) ?? "none",
      "bridgeCommits": "\(bridgeCommitCount)",
      "streamCallbacks": "\(streamCallbackCount)",
      "streamCompleteFrames": "\(streamCompleteFrameCount)",
      "streamDroppedFrames": "\(streamDroppedFrameCount)",
      "streamFrameAgeAvgMs": Self.formatted(streamFrameAgeAvgMs),
      "streamSurfaceHoldAvgMs": Self.formatted(streamSurfaceHoldAvgMs),
      "streamSurfaceHoldMaxMs": Self.formatted(streamSurfaceHoldMaxMs)
    ]
  }

  private static func averageString(total: Int, count: Int) -> String {
    guard count > 0 else { return "0" }
    return "\(Int(round(Double(total) / Double(count))))"
  }

  private static func averageString(total: Double, count: Int) -> String {
    guard count > 0 else { return "0.00" }
    return String(format: "%.2f", total / Double(count))
  }

  private static func compactDescription(_ counts: [String: Int]) -> String {
    guard !counts.isEmpty else { return "none" }
    return counts
      .sorted { $0.key < $1.key }
      .map { "\($0.key)=\($0.value)" }
      .joined(separator: ",")
  }

  private static func formatted(_ value: CGFloat) -> String {
    String(format: "%.1f", Double(value))
  }

  private static func formatted(_ value: TimeInterval) -> String {
    String(format: "%.2f", value)
  }

  private static func percentile95(_ values: [Int]) -> Int {
    guard !values.isEmpty else { return 0 }
    let sorted = values.sorted()
    let index = max(0, min(sorted.count - 1, Int(ceil(0.95 * Double(sorted.count))) - 1))
    return sorted[index]
  }
}
