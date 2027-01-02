//
//  ScrollingCaptureTypes.swift
//  Snapzy
//
//  Shared state and configuration for scrolling capture.
//

import AppKit
import Combine
import Foundation

enum ScrollingCapturePhase {
  case ready
  case capturing
  case finalizing
  case saving
}

enum ScrollingCaptureRuntimeState {
  case ready
  case streaming
  case previewing
  case committing
  case paused
  case finalizing
  case saving

  var label: String {
    switch self {
    case .ready:
      return L10n.ScrollingCapture.runtimeReady
    case .streaming:
      return L10n.ScrollingCapture.runtimeCapturing
    case .previewing:
      return L10n.ScrollingCapture.runtimeLive
    case .committing:
      return L10n.ScrollingCapture.runtimeProcessing
    case .paused:
      return L10n.ScrollingCapture.runtimePaused
    case .finalizing:
      return L10n.ScrollingCapture.runtimeFinishing
    case .saving:
      return L10n.ScrollingCapture.runtimeSaving
    }
  }
}

enum ScrollingCapturePreviewTruthState: Equatable {
  case ready
  case committedOnly
  case liveSynced
  case liveAhead
  case pausedRecovery
  case finalizing
  case saving

  var badgeLabel: String? {
    switch self {
    case .ready:
      return nil
    case .committedOnly:
      return L10n.ScrollingCapture.badgeCaptured
    case .liveSynced:
      return L10n.ScrollingCapture.badgeLive
    case .liveAhead:
      return L10n.ScrollingCapture.badgeSyncing
    case .pausedRecovery:
      return L10n.ScrollingCapture.badgePaused
    case .finalizing:
      return L10n.ScrollingCapture.badgeFinishing
    case .saving:
      return L10n.ScrollingCapture.badgeSaving
    }
  }

  var prefersLiveViewport: Bool {
    switch self {
    case .liveSynced, .liveAhead:
      return true
    default:
      return false
    }
  }
}

enum ScrollingCaptureSelectionGuidanceTone {
  case neutral
  case active
  case warning
  case progress
}

struct ScrollingCaptureSelectionGuidance {
  let title: String
  let detail: String?
  let tone: ScrollingCaptureSelectionGuidanceTone
}

enum ScrollingCaptureSelectionGuidanceKind {
  case frameOnlyScrollingContent
  case releaseToLockArea
  case areaUpdated
  case keepOneDirection
  case keepCapturing
  case tryDoneAgain
  case placeMouseInsideSelection
  case heightLimitReached
  case pressDoneNoNewContent
  case pressDoneCurrentResultReady
  case continueManually
  case holdSteady
  case slowDown
  case keepSteadierPace
  case previewNeedsRecovery
  case keepScrollingDown
  case scrollDownSteadily
  case savingCurrentResult
  case lockingCurrentCapture
  case savingLongScreenshot

  var guidance: ScrollingCaptureSelectionGuidance {
    switch self {
    case .frameOnlyScrollingContent:
      return ScrollingCaptureSelectionGuidance(
        title: L10n.ScrollingCapture.guidanceFrameOnlyScrollingContent,
        detail: L10n.ScrollingCapture.guidanceThenPressStartCapture,
        tone: .neutral
      )
    case .releaseToLockArea:
      return ScrollingCaptureSelectionGuidance(
        title: L10n.ScrollingCapture.guidanceReleaseToLockArea,
        detail: L10n.ScrollingCapture.guidanceKeepOnlyScrollingContent,
        tone: .active
      )
    case .areaUpdated:
      return ScrollingCaptureSelectionGuidance(
        title: L10n.ScrollingCapture.guidanceAreaUpdated,
        detail: L10n.ScrollingCapture.guidanceKeepOnlyScrollingContent,
        tone: .active
      )
    case .keepOneDirection:
      return ScrollingCaptureSelectionGuidance(
        title: L10n.ScrollingCapture.guidanceKeepOneDirection,
        detail: L10n.ScrollingCapture.guidanceReverseScrollingCanBreakStitch,
        tone: .warning
      )
    case .keepCapturing:
      return ScrollingCaptureSelectionGuidance(
        title: L10n.ScrollingCapture.guidanceKeepCapturing,
        detail: L10n.ScrollingCapture.guidanceThenTryDoneAgain,
        tone: .warning
      )
    case .tryDoneAgain:
      return ScrollingCaptureSelectionGuidance(
        title: L10n.ScrollingCapture.guidanceTryDoneAgain,
        detail: L10n.ScrollingCapture.guidanceCurrentResultStillReady,
        tone: .warning
      )
    case .placeMouseInsideSelection:
      return ScrollingCaptureSelectionGuidance(
        title: L10n.ScrollingCapture.guidancePlaceMouseInsideSelection,
        detail: L10n.ScrollingCapture.guidanceReturnMouseInsideSelection,
        tone: .warning
      )
    case .heightLimitReached:
      return ScrollingCaptureSelectionGuidance(
        title: L10n.ScrollingCapture.guidanceHeightLimitReached,
        detail: L10n.ScrollingCapture.guidancePressDoneToSave,
        tone: .warning
      )
    case .pressDoneNoNewContent:
      return ScrollingCaptureSelectionGuidance(
        title: L10n.ScrollingCapture.guidancePressDoneToSave,
        detail: L10n.ScrollingCapture.guidanceNoNewContentDetected,
        tone: .active
      )
    case .pressDoneCurrentResultReady:
      return ScrollingCaptureSelectionGuidance(
        title: L10n.ScrollingCapture.guidancePressDoneToSave,
        detail: L10n.ScrollingCapture.guidanceCurrentStitchedResultReady,
        tone: .active
      )
    case .continueManually:
      return ScrollingCaptureSelectionGuidance(
        title: L10n.ScrollingCapture.guidanceContinueManually,
        detail: L10n.ScrollingCapture.guidancePressDoneWhenReady,
        tone: .active
      )
    case .holdSteady:
      return ScrollingCaptureSelectionGuidance(
        title: L10n.ScrollingCapture.guidanceHoldSteady,
        detail: L10n.ScrollingCapture.guidanceSnapzyLockingFirstFrame,
        tone: .progress
      )
    case .slowDown:
      return ScrollingCaptureSelectionGuidance(
        title: L10n.ScrollingCapture.guidanceSlowDown,
        detail: L10n.ScrollingCapture.guidanceKeepOneDirectionSoSnapzyCanRealign,
        tone: .warning
      )
    case .keepSteadierPace:
      return ScrollingCaptureSelectionGuidance(
        title: L10n.ScrollingCapture.guidanceKeepSteadierPace,
        detail: L10n.ScrollingCapture.guidanceStayOnOneDirection,
        tone: .warning
      )
    case .previewNeedsRecovery:
      return ScrollingCaptureSelectionGuidance(
        title: L10n.ScrollingCapture.guidancePreviewNeedsRecovery,
        detail: L10n.ScrollingCapture.guidanceKeepOneDirectionOrRestart,
        tone: .warning
      )
    case .keepScrollingDown:
      return ScrollingCaptureSelectionGuidance(
        title: L10n.ScrollingCapture.guidanceKeepScrollingDown,
        detail: L10n.ScrollingCapture.guidanceOneDirectionSteadyPace,
        tone: .progress
      )
    case .scrollDownSteadily:
      return ScrollingCaptureSelectionGuidance(
        title: L10n.ScrollingCapture.guidanceScrollDownSteadily,
        detail: L10n.ScrollingCapture.guidanceKeepOneDirectionForCleanStitch,
        tone: .progress
      )
    case .savingCurrentResult:
      return ScrollingCaptureSelectionGuidance(
        title: L10n.ScrollingCapture.guidanceSavingCurrentResult,
        detail: L10n.ScrollingCapture.guidanceHeightLimitReached,
        tone: .active
      )
    case .lockingCurrentCapture:
      return ScrollingCaptureSelectionGuidance(
        title: L10n.ScrollingCapture.guidanceLockingCurrentCapture,
        detail: L10n.ScrollingCapture.guidanceSnapzySealingStitchedResult,
        tone: .progress
      )
    case .savingLongScreenshot:
      return ScrollingCaptureSelectionGuidance(
        title: L10n.ScrollingCapture.guidanceSavingLongScreenshot,
        detail: L10n.ScrollingCapture.guidancePleaseWait,
        tone: .progress
      )
    }
  }
}

enum ScrollingCaptureConfiguration {
  static var showHints: Bool {
    UserDefaults.standard.object(forKey: PreferencesKeys.scrollingCaptureShowHints) as? Bool ?? true
  }

  /// Starts capturing and Auto Scroll as soon as an area is selected; Escape then saves.
  static func autoScrollsAfterSelection(defaults: UserDefaults = .standard) -> Bool {
    defaults.bool(forKey: PreferencesKeys.scrollingCaptureAutoScrollAfterSelection)
  }

  static let maxOutputHeight = 32_768

  /// Internal per-session rollout/rollback toggle for P2 timeline & overlap frame selection.
  /// Defaults to enabled (`true`); pass `-perf.scrollingCaptureLegacyFrameSelection YES` to compare/rollback.
  nonisolated static var useTimelineFrameSelection: Bool {
    !UserDefaults.standard.bool(forKey: "perf.scrollingCaptureLegacyFrameSelection")
  }

  /// Internal stream rate toggle (defaults to 30 fps; set `perf.scrollingCaptureStreamFPS` to 60 for A/B tests).
  nonisolated static var streamMaxFPS: Int {
    let configured = UserDefaults.standard.integer(forKey: "perf.scrollingCaptureStreamFPS")
    return configured == 60 ? 60 : 30
  }

  /// Internal A/B toggle for the legacy callback wall-clock throttle.
  /// Defaults to `false` so `SCStream.minimumFrameInterval` is the primary rate limiter.
  nonisolated static var useLegacyStreamCallbackThrottle: Bool {
    UserDefaults.standard.bool(forKey: "perf.scrollingCaptureLegacyCallbackThrottle")
  }

  /// Internal per-session rollout/rollback toggle for P3 conditional Vision fast path.
  /// Defaults to enabled (`true`); pass `-perf.scrollingCaptureAlwaysUseVision YES` to compare/rollback.
  nonisolated static var useConditionalVision: Bool {
    !UserDefaults.standard.bool(forKey: "perf.scrollingCaptureAlwaysUseVision")
  }

  /// Internal per-session rollback toggle for P4 Step A event-driven Auto Scroll settle.
  /// Defaults to `false` (skip blind 300 ms sleep when stream is active); pass
  /// `-perf.scrollingCaptureLegacyAutoScrollSettle YES` to compare/rollback.
  nonisolated static var useLegacyAutoScrollSettleDelay: Bool {
    UserDefaults.standard.bool(forKey: "perf.scrollingCaptureLegacyAutoScrollSettle")
  }

  /// Internal per-session toggle for P4 Step B bounded continuous Auto Scroll.
  /// Defaults to `false` (uses verified Step A until live Release A/B confirms smoothness
  /// on target apps); pass `-perf.scrollingCaptureContinuousAutoScroll YES` to enable per session.
  nonisolated static var useContinuousAutoScroll: Bool {
    UserDefaults.standard.bool(forKey: "perf.scrollingCaptureContinuousAutoScroll")
  }
}

enum ScrollingCaptureAutoScrollStitchAction: Equatable {
  case keepScrolling
  case retryStep
  case retryCommit
  case stopScrolling
  case finishCapture
}

enum ScrollingCaptureAutoScrollPhase: Equatable {
  case idle
  case emittingBoundedStep
  case waitingForSettle
  case requestingCommit
  case waitingForCommitResult
  case decidingNextAction
}

enum ScrollingCaptureAutoScrollStopReason: Equatable {
  case none
  case userToggle
  case finishRequested
  case cancelRequested
}

enum ScrollingCaptureAutoScrollPolicy {
  struct StepPlan: Equatable {
    let tickCount: Int
    let postedDistancePoints: CGFloat
    let tickIntervalNanoseconds: UInt64
    let settleNanoseconds: UInt64
  }

  static let hoverPadding: CGFloat = 16
  static let alignmentFailureStopThreshold = 3
  /// Scroll steps that must all come back with nothing new before the page is
  /// called finished.
  ///
  /// A page stops short of its end for reasons that pass: it is loading the
  /// next stretch, an animation is still running, or it swallowed the step
  /// while a sticky element settled. One quiet step says nothing, so the end is
  /// only believed after ten of them, each one a real scroll, and any step
  /// that appends resets the count.
  static let noMovementFinishThreshold = 10
  // Keep display-paced input while advancing enough per commit to avoid crawling
  // on tall selections, retaining the existing viewport overlap bound.
  static let wheelDeltaY: Int32 = -8
  static let tickIntervalNanoseconds: UInt64 = 16_000_000
  // A short step followed by a real pause: the page is given time to finish
  // scrolling, settle its animations and redraw whatever it fades near the
  // bottom edge, and each step leaves most of the viewport overlapping the last
  // one, which is what alignment has to work with. Long steps on a page with
  // large flat areas leave too little in common to match.
  static let settleNanoseconds: UInt64 = 300_000_000
  static let retrySettleNanoseconds: UInt64 = 450_000_000
  static let pausedIntervalNanoseconds: UInt64 = 150_000_000
  static let freshFrameTimeoutNanoseconds: UInt64 = 600_000_000
  static let targetViewportFraction: CGFloat = 0.12
  static let maxSafeViewportFraction: CGFloat = 0.15
  /// Two wheel ticks. A single tick is 8 px on a 1x display, which never
  /// aligned; two ticks aligned on every region height tried.
  static let minStepPoints: CGFloat = 16
  static let maxStepPoints: CGFloat = 120
  /// Hard ceiling for small selections, where the minimum step outweighs the
  /// viewport fractions above. Still leaves most of the viewport overlapping.
  static let maxSmallRegionFraction: CGFloat = 0.35

  static func canToggle(
    phase: ScrollingCapturePhase,
    acceptedFrameCount: Int,
    isAutoScrolling: Bool
  ) -> Bool {
    switch phase {
    case .capturing:
      return isAutoScrolling || acceptedFrameCount > 0
    case .ready, .finalizing, .saving:
      return false
    }
  }

  /// Whether the pointer is still about where it was when the area was selected.
  static func isPointerResting(at restingLocation: CGPoint, mouseLocation: CGPoint) -> Bool {
    hypot(mouseLocation.x - restingLocation.x, mouseLocation.y - restingLocation.y) <= hoverPadding
  }

  /// Fingers that only rest on a trackpad end a gesture without moving, which is not scrolling.
  static func isUserScroll(deltaY: CGFloat) -> Bool {
    abs(deltaY) > 0.5
  }

  static func scrollTargetPoint(mouseLocation: CGPoint, selectedRect: CGRect) -> CGPoint? {
    let hoverRect = selectedRect.insetBy(dx: -hoverPadding, dy: -hoverPadding)
    guard hoverRect.contains(mouseLocation) else { return nil }
    // Padding keeps the pause forgiving without sending input to a neighboring pane.
    return CGPoint(
      x: min(max(mouseLocation.x, selectedRect.minX + 1), selectedRect.maxX - 1),
      y: min(max(mouseLocation.y, selectedRect.minY + 1), selectedRect.maxY - 1)
    )
  }

  static func stepDistancePoints(regionHeight: CGFloat) -> CGFloat {
    let height = max(1, regionHeight)
    let preferred = min(height * targetViewportFraction, height * maxSafeViewportFraction)
    // The minimum wins over the viewport fractions: on a small selection they
    // would ask for a single wheel tick, a move the stitcher could not align,
    // and every other step failed until Auto Scroll stopped.
    let step = min(maxStepPoints, max(minStepPoints, preferred))
    return min(step, max(1, height * maxSmallRegionFraction))
  }

  static func tickCount(forStepDistancePoints step: CGFloat) -> Int {
    let tickMagnitude = CGFloat(abs(wheelDeltaY))
    guard tickMagnitude > 0 else { return 1 }
    return max(1, Int((step / tickMagnitude).rounded(.down)))
  }

  static func stepPlan(regionHeight: CGFloat, isRetry: Bool) -> StepPlan {
    let fullStep = stepDistancePoints(regionHeight: regionHeight)
    let step = isRetry ? min(fullStep, max(minStepPoints, fullStep * 0.55)) : fullStep
    let ticks = tickCount(forStepDistancePoints: step)
    return StepPlan(
      tickCount: ticks,
      postedDistancePoints: CGFloat(ticks) * CGFloat(abs(wheelDeltaY)),
      tickIntervalNanoseconds: tickIntervalNanoseconds,
      settleNanoseconds: isRetry ? retrySettleNanoseconds : settleNanoseconds
    )
  }

  static func expectedSignedDeltaPixels(
    postedDistancePoints: CGFloat,
    observedDistancePoints: CGFloat,
    scaleFactor: CGFloat
  ) -> Int {
    let scale = max(scaleFactor, 1)
    let observedPixels = Int(round(observedDistancePoints * scale))
    if abs(observedPixels) > 2 {
      return observedPixels
    }

    let sign: CGFloat = wheelDeltaY < 0 ? -1 : 1
    return Int(round(abs(postedDistancePoints) * scale * sign))
  }

  static func isCommitFrameEligible(
    capturedAt: TimeInterval,
    lastSyntheticEventAt: TimeInterval?
  ) -> Bool {
    guard let lastSyntheticEventAt else { return true }
    return capturedAt > lastSyntheticEventAt
  }

  static func stitchAction(
    for update: ScrollingCaptureStitchUpdate,
    consecutiveNoMovementCount: Int = 0
  ) -> ScrollingCaptureAutoScrollStitchAction {
    switch update.outcome {
    case .reachedHeightLimit:
      return .finishCapture
    case .ignoredAlignmentFailed where update.matchFailureCount >= alignmentFailureStopThreshold:
      return .stopScrolling
    case .ignoredAlignmentFailed:
      return .retryCommit
    case .ignoredNoMovement:
      if update.likelyReachedBoundary, consecutiveNoMovementCount >= noMovementFinishThreshold {
        return .finishCapture
      }
      return .retryStep
    case .initialized, .appended:
      return .keepScrolling
    }
  }

  static func actionForMissingStitchUpdate(
    consecutiveFailureCount: Int
  ) -> ScrollingCaptureAutoScrollStitchAction {
    consecutiveFailureCount >= alignmentFailureStopThreshold ? .stopScrolling : .retryCommit
  }

  static func shouldTakeSmallerFollowUpStep(
    acceptedDeltaPixels: Int,
    expectedSignedDeltaPixels: Int?
  ) -> Bool {
    guard let expected = expectedSignedDeltaPixels.map(abs), expected > 24 else { return false }
    return acceptedDeltaPixels < max(18, expected / 2)
  }
}

@MainActor
final class ScrollingCaptureSessionModel: ObservableObject {
  /// Explicit nonisolated deinit avoids back-deployed main-actor executor abort on macOS 13–15 (#668).
  nonisolated deinit {}

  let sessionID: Int
  var selectedRect: CGRect
  @Published var phase: ScrollingCapturePhase = .ready
  var runtimeState: ScrollingCaptureRuntimeState = .ready
  var statusText = L10n.ScrollingCaptureStatus.adjustRegion
  @Published var guidanceKind: ScrollingCaptureSelectionGuidanceKind = .frameOnlyScrollingContent
  @Published var previewCaption = L10n.ScrollingCapture.captionStartCaptureToLockFirstFrame
  @Published var previewImage: CGImage?
  @Published var previewRevision = 0
  @Published var livePreviewImage: CGImage?
  var isUsingLivePreview = false
  @Published var isLiveActivityActive = false
  @Published var previewTruthState: ScrollingCapturePreviewTruthState = .ready
  var previewCommitLagMs = 0
  var pendingCommitCount = 0
  var committedOutputRevision = 0
  @Published var acceptedFrameCount = 0
  var stitchedPixelHeight = 0
  @Published var isAutoScrolling = false
  @Published var isAutoScrollStopping = false
  /// The HUD is asking whether to throw the stitched capture away.
  @Published private(set) var isConfirmingDiscard = false
  /// The session started scrolling by itself, so Escape saves instead of asking. Fixed per session,
  /// so changing the setting midway cannot change what Escape does.
  let autoScrollsAfterSelection: Bool

  init(selectedRect: CGRect, sessionID: Int = 0, autoScrollsAfterSelection: Bool = false) {
    self.sessionID = sessionID
    self.autoScrollsAfterSelection = autoScrollsAfterSelection
    self.selectedRect = selectedRect
  }

  func setPhase(_ newValue: ScrollingCapturePhase) {
    guard phase != newValue else { return }
    phase = newValue
  }

  func setStatus(_ text: String, guidance: ScrollingCaptureSelectionGuidanceKind) {
    statusText = text
    if guidanceKind != guidance {
      guidanceKind = guidance
    }
  }

  func setPreviewCaption(_ newValue: String) {
    guard previewCaption != newValue else { return }
    previewCaption = newValue
  }

  func setPreviewTruthState(_ newValue: ScrollingCapturePreviewTruthState) {
    guard previewTruthState != newValue else { return }
    previewTruthState = newValue
  }

  func setLiveActivityActive(_ newValue: Bool) {
    guard isLiveActivityActive != newValue else { return }
    isLiveActivityActive = newValue
  }

  func setAcceptedFrameCount(_ newValue: Int) {
    guard acceptedFrameCount != newValue else { return }
    acceptedFrameCount = newValue
  }

  func setAutoScrolling(_ newValue: Bool) {
    guard isAutoScrolling != newValue else { return }
    isAutoScrolling = newValue
  }

  func setConfirmingDiscard(_ newValue: Bool) {
    guard isConfirmingDiscard != newValue else { return }
    isConfirmingDiscard = newValue
  }

  func setAutoScrollStopping(_ newValue: Bool) {
    guard isAutoScrollStopping != newValue else { return }
    isAutoScrollStopping = newValue
  }

  /// Applies a rendered stitched preview only if its revision advances strictly forward.
  /// Clears any initial live viewport frame so the UI never oscillates back to raw frames.
  @discardableResult
  func applyPreviewImage(_ image: CGImage, revision: Int) -> Bool {
    guard revision > previewRevision else { return false }
    if livePreviewImage != nil {
      livePreviewImage = nil
    }
    previewRevision = revision
    previewImage = image
    return true
  }

  /// Applies a raw live viewport frame ONLY before the first stitched preview has locked.
  func applyInitialLiveViewport(_ image: CGImage) {
    guard previewImage == nil, previewRevision == 0 else { return }
    livePreviewImage = image
  }

  var isPreviewCaughtUp: Bool {
    committedOutputRevision > 0 && previewRevision >= committedOutputRevision
  }

  var selectionSummary: String {
    "\(Int(selectedRect.width)) x \(Int(selectedRect.height))"
  }

  var isInteractionLocked: Bool {
    phase == .finalizing || phase == .saving
  }

  var canStartCapture: Bool {
    phase == .ready && !isInteractionLocked
  }

  var canCancelSession: Bool {
    !isInteractionLocked
  }

  var canFinishCapture: Bool {
    phase == .capturing && !isInteractionLocked
  }

  var canToggleAutoScroll: Bool {
    !isAutoScrollStopping && ScrollingCaptureAutoScrollPolicy.canToggle(
      phase: phase,
      acceptedFrameCount: acceptedFrameCount,
      isAutoScrolling: isAutoScrolling
    )
  }

  var isShowingLiveViewport: Bool {
    phase == .capturing
      && previewImage == nil
      && previewTruthState.prefersLiveViewport
      && livePreviewImage != nil
  }

  var activePreviewImage: CGImage? {
    previewImage ?? livePreviewImage
  }

  var previewTruthDescription: String {
    switch previewTruthState {
    case .ready:
      return L10n.ScrollingCapture.previewPressStartToBegin
    case .committedOnly:
      return L10n.ScrollingCapture.previewShowingLatestStitchedCapture
    case .liveSynced:
      return L10n.ScrollingCapture.previewMatchesStitchedCapture
    case .liveAhead:
      return L10n.ScrollingCapture.previewShowingLatestWhileLockingNewerContent
    case .pausedRecovery:
      return L10n.ScrollingCapture.previewPausedScrollSlowly
    case .finalizing:
      return L10n.ScrollingCapture.previewFinishingSavingCapture
    case .saving:
      return L10n.ScrollingCapture.previewSavingCapture
    }
  }

  var selectionGuidance: ScrollingCaptureSelectionGuidance {
    // Nobody has to scroll here, and the HUD has no button that mentions Escape.
    // With one frame Escape still cancels, so it must not be offered as a way to save.
    guard autoScrollsAfterSelection, isAutoScrolling, acceptedFrameCount > 1 else {
      return guidanceKind.guidance
    }
    switch guidanceKind {
    case .scrollDownSteadily, .keepScrollingDown:
      return ScrollingCaptureSelectionGuidance(
        title: L10n.ScrollingCapture.guidanceScrollingAutomatically,
        detail: L10n.ScrollingCapture.guidancePressEscToSave,
        tone: .progress
      )
    case .pressDoneNoNewContent:
      return ScrollingCaptureSelectionGuidance(
        title: L10n.ScrollingCapture.guidancePressEscToSave,
        detail: L10n.ScrollingCapture.guidanceNoNewContentDetected,
        tone: .active
      )
    default:
      return guidanceKind.guidance
    }
  }
}
