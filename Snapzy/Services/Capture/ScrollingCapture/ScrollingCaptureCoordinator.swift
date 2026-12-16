//
//  ScrollingCaptureCoordinator.swift
//  Snapzy
//
//  Phase-01 coordinator for guided scrolling capture sessions.
//

import AppKit
import ApplicationServices
import Combine
import Foundation
import ImageIO
import ScreenCaptureKit
import UniformTypeIdentifiers

@MainActor
final class ScrollingCaptureCoordinator {
  static let shared = ScrollingCaptureCoordinator()

  private static let syntheticScrollEventTag: Int64 = 0x534E_505A_5343_524C
  private static let autoScrollResumeMomentumWaitSeconds: TimeInterval = 0.6

  private let captureManager = ScreenCaptureManager.shared
  private let maxOutputHeight = ScrollingCaptureConfiguration.maxOutputHeight
  private let liveRefreshIntervalNanoseconds: UInt64 = 50_000_000
  private let defaultMinimumRefreshSpacing: TimeInterval = 0.09
  private let fastMinimumRefreshSpacing: TimeInterval = 0.06
  private let defaultScrollSettleDelay: TimeInterval = 0.05
  private let fastScrollSettleDelay: TimeInterval = 0.03
  private let scrollIdleTimeout: TimeInterval = 0.28
  private let defaultMinimumPendingScrollPoints: CGFloat = 10
  private let fastMinimumPendingScrollPoints: CGFloat = 8
  private let defaultForcedRefreshScrollPoints: CGFloat = 42
  private let fastForcedRefreshScrollPoints: CGFloat = 28
  private let previewTruthLagToleranceMs = 90
  private let previewTruthSettleHysteresisSeconds: TimeInterval = 0.25
  private let prolongedSyncLagThresholdMs = 900
  private let liveFrameDebugSampleInterval = 30
  private let scrollHitSlop: CGFloat = 32
  private let previewRenderScale: CGFloat = 2
  private let processingQueue = DispatchQueue(
    label: "com.snapzy.scrolling-capture.processing",
    qos: .userInitiated
  )
  private lazy var stitcherStore = ScrollingCaptureStitcherStore(queue: processingQueue)
  private lazy var previewPipeline = ScrollingCapturePreviewPipeline { [weak self] result in
    DispatchQueue.main.async {
      self?.handleRenderedPreviewResult(result)
    }
  }

  private var sessionModel: ScrollingCaptureSessionModel?
  private var hudWindow: ScrollingCaptureHUDWindow?
  private var previewWindow: ScrollingCapturePreviewWindow?
  private var regionOverlayWindows: [RecordingRegionOverlayWindow] = []
  private var sessionModelObservation: AnyCancellable?
  private var committedOutputRevision = 0
  private var truthSettleTask: Task<Void, Never>?
  private var unalignedFrameDumpCount = 0
  private var useTimelineFrameSelection = true
  private var useConditionalVision = true
  private let manualScrollEngine = ScrollingCaptureManualScrollEngine()
  private var liveFrameSource: ScrollingCaptureFrameSource?
  private let liveFrameRing = ScrollingCaptureFrameRing(capacity: 12)
  private var commitScheduler: ScrollingCaptureCommitScheduler?
  private var sessionMetrics = ScrollingCaptureSessionMetrics()
  private var didFlushSessionMetrics = false
  private var selectedRect: CGRect?
  private var saveDirectory: URL?
  private var format: ImageFormat = .png
  private var prefetchedContentTask: ShareableContentPrefetchTask?
  private var scrollMonitor: Any?
  private var localSessionKeyMonitor: Any?
  private var globalSessionKeyMonitor: Any?
  private var pendingRefreshTask: Task<Void, Never>?
  private var manualDeadlineTask: Task<Void, Never>?
  private var manualDeadlineToken = 0
  private var anchorLockTask: Task<Void, Never>?
  private var streamStartTask: Task<Void, Never>?
  private var autoScrollTask: Task<Void, Never>?
  private var autoScrollTaskID: UUID?
  private let autoScrollController = ScrollingCaptureAutoScrollController()
  private var settledAutoScrollFrame: ScrollingCaptureFrame?
  private var settledAutoScrollStill: CGImage?
  private var settledFinalEvidence: ScrollingCaptureSettledFrameEvidence?
  private var observedSyntheticScrollDistancePoints: CGFloat = 0
  /// Manual travel, in signed pixels, that happened after the last accepted
  /// frame and could not be locked before Auto Scroll took over. Until a step
  /// appends, the stitcher is comparing against a stale frame, so this distance
  /// is added to the step's expectation and only an offset that fits it may be
  /// committed.
  private var unlockedManualTravelPixels = 0
  private var prepareCaptureContextTask: Task<Void, Never>?
  private var preparedCaptureContext: ScreenCaptureManager.PreparedAreaCaptureContext?
  private var captureScaleFactor: CGFloat = 2
  private var pendingScrollDistancePoints: CGFloat = 0
  private var pendingScrollDirection: Int?
  private var pendingMixedDirections = false
  private var lockedScrollDirection: Int?
  private var lastScrollEventTime: TimeInterval?
  private var lastRefreshTime: TimeInterval?
  private var lastAcceptedDeltaPixels: Int?
  private var isRefreshingPreview = false
  private var sessionGeneration = 0
  private var livePreviewFrameSequence = 0
  private var lastScheduledCommitSequenceNumber = 0
  private var lastScheduledCommitUpdate: ScrollingCaptureStitchUpdate?
  private var lastLivePreviewPublishedAt: TimeInterval?
  private var lastCommittedObservationAt: TimeInterval?
  private var onSessionEnded: (@MainActor () -> Void)?
  /// `.automation` when an automation started this session; its run gets the stitched image.
  private var routing: PostCaptureRouting = .standard
  private var isFinishRequested = false

  var isActive: Bool {
    sessionModel != nil
  }

  func beginSession(
    rect: CGRect,
    saveDirectory: URL,
    format: ImageFormat,
    prefetchedContentTask: ShareableContentPrefetchTask?,
    routing: PostCaptureRouting = .standard,
    onSessionEnded: (@MainActor () -> Void)? = nil
  ) {
    cancel()
    sessionGeneration += 1
    useTimelineFrameSelection = ScrollingCaptureConfiguration.useTimelineFrameSelection
    useConditionalVision = ScrollingCaptureConfiguration.useConditionalVision
    unalignedFrameDumpCount = 0
    committedOutputRevision = 0
    manualScrollEngine.reset()
    stitcherStore.reset(generation: sessionGeneration, useConditionalVision: useConditionalVision)
    previewPipeline.invalidate(newGeneration: sessionGeneration)

    self.onSessionEnded = onSessionEnded
    self.routing = routing
    let model = ScrollingCaptureSessionModel(selectedRect: rect, sessionID: sessionGeneration)
    self.sessionModel = model
    self.selectedRect = rect
    self.saveDirectory = saveDirectory
    self.format = format
    self.prefetchedContentTask = prefetchedContentTask
    self.captureScaleFactor = scaleFactor(for: rect)
    self.sessionModelObservation?.cancel()
    self.sessionModelObservation = nil
    self.pendingScrollDistancePoints = 0
    self.pendingScrollDirection = nil
    self.pendingMixedDirections = false
    self.lockedScrollDirection = nil
    self.lastScrollEventTime = nil
    self.lastRefreshTime = nil
    self.lastAcceptedDeltaPixels = nil
    self.isRefreshingPreview = false
    self.preparedCaptureContext = nil
    self.prepareCaptureContextTask = nil
    self.liveFrameSource = nil
    self.liveFrameRing.reset()
    self.commitScheduler = makeCommitScheduler()
    self.autoScrollController.start(generation: sessionGeneration)
    self.livePreviewFrameSequence = 0
    self.lastScheduledCommitSequenceNumber = 0
    self.lastScheduledCommitUpdate = nil
    self.lastLivePreviewPublishedAt = nil
    self.lastCommittedObservationAt = nil
    self.sessionMetrics = ScrollingCaptureSessionMetrics()
    self.didFlushSessionMetrics = false
    self.isFinishRequested = false

    showRegionOverlay(for: rect)
    bindRegionOverlayGuidance(to: model)
    hudWindow = ScrollingCaptureHUDWindow(
      anchorRect: rect,
      model: model,
      onStart: { [weak self] in self?.startCapture() },
      onDone: { [weak self] in self?.finish() },
      onCancel: { [weak self] in self?.cancel() },
      onToggleAutoScroll: { [weak self] in self?.toggleAutoScrolling() }
    )
    previewWindow = ScrollingCapturePreviewWindow(anchorRect: rect, model: model)

    hudWindow?.orderFrontRegardless()
    previewWindow?.orderFrontRegardless()
    installSessionKeyMonitorsIfNeeded()
    prewarmCaptureContext(for: rect)
    updatePreviewTruthState()

    if ScrollingCaptureConfiguration.showHints {
      AppToastManager.shared.show(
        message: L10n.ScrollingCaptureStatus.readyHintToast,
        style: .info,
        position: .topCenter
      )
    }

    DiagnosticLogger.shared.log(
      .info,
      .capture,
      "Scrolling capture session ready",
      context: ["rect": "\(Int(rect.width))x\(Int(rect.height))"]
    )
  }

  func cancel() {
    if let sessionModel, !isFinishRequested {
      ScrollingCaptureSignpost.event(
        "Cancel",
        session: sessionGeneration,
        revision: sessionModel.acceptedFrameCount
      )
    }
    stopAutoScrolling(reason: .cancelRequested)
    if let stats = liveFrameSource?.statsSnapshot() {
      sessionMetrics.recordStreamStats(stats)
    }
    flushSessionMetricsIfNeeded(reason: "cancelled")
    sessionGeneration += 1
    committedOutputRevision = 0
    truthSettleTask?.cancel()
    truthSettleTask = nil
    anchorLockTask?.cancel()
    anchorLockTask = nil
    streamStartTask?.cancel()
    streamStartTask = nil
    cancelManualDeadline()
    manualScrollEngine.reset()
    settledFinalEvidence = nil
    observedSyntheticScrollDistancePoints = 0
    stitcherStore.reset(generation: sessionGeneration, useConditionalVision: useConditionalVision)
    previewPipeline.invalidate(newGeneration: sessionGeneration)
    autoScrollController.invalidate(generation: sessionGeneration)
    pendingRefreshTask?.cancel()
    pendingRefreshTask = nil
    prepareCaptureContextTask?.cancel()
    prepareCaptureContextTask = nil
    commitScheduler?.cancel()
    commitScheduler = nil
    stopLivePreviewIfNeeded()
    removeSessionKeyMonitors()
    sessionModelObservation?.cancel()
    sessionModelObservation = nil

    if let scrollMonitor {
      NSEvent.removeMonitor(scrollMonitor)
      self.scrollMonitor = nil
    }

    for overlay in regionOverlayWindows {
      overlay.close()
    }
    regionOverlayWindows.removeAll()
    hudWindow?.orderOut(nil)
    previewWindow?.orderOut(nil)
    hudWindow = nil
    previewWindow = nil
    sessionModel = nil
    liveFrameRing.reset()
    settledAutoScrollFrame = nil
    settledAutoScrollStill = nil
    selectedRect = nil
    saveDirectory = nil
    prefetchedContentTask = nil
    preparedCaptureContext = nil
    pendingScrollDistancePoints = 0
    observedSyntheticScrollDistancePoints = 0
    pendingScrollDirection = nil
    pendingMixedDirections = false
    lockedScrollDirection = nil
    lastScrollEventTime = nil
    lastRefreshTime = nil
    lastAcceptedDeltaPixels = nil
    isRefreshingPreview = false
    commitScheduler = nil
    livePreviewFrameSequence = 0
    lastScheduledCommitSequenceNumber = 0
    lastScheduledCommitUpdate = nil
    lastLivePreviewPublishedAt = nil
    lastCommittedObservationAt = nil
    sessionMetrics = ScrollingCaptureSessionMetrics()
    didFlushSessionMetrics = false
    isFinishRequested = false

    // Cancelled before the stitched image was saved (a saved run already took it).
    AutomationRunner.shared.abandon(routing: routing)
    routing = .standard

    let sessionEndHandler = onSessionEnded
    onSessionEnded = nil
    sessionEndHandler?()
  }

  private func startCapture() {
    guard let sessionModel else { return }
    guard sessionModel.phase == .ready else { return }

    let generation = sessionGeneration
    ScrollingCaptureSignpost.event("Start", session: generation)
    setRegionOverlayInteractionEnabled(false)
    sessionModel.setPhase(.capturing)
    sessionModel.runtimeState = .streaming
    sessionModel.setStatus(
      L10n.ScrollingCaptureStatus.capturingFirstFrame,
      guidance: .holdSteady
    )
    updatePreviewTruthState()
    installScrollMonitorIfNeeded()

    if useTimelineFrameSelection {
      // Lock the initial anchor frame immediately using the prewarmed context
      // in parallel with SCStream startup so immediate post-Start flicks never
      // wait behind stream initialization or race to initialize the stitcher.
      streamStartTask?.cancel()
      streamStartTask = Task { @MainActor [weak self] in
        guard let self, !Task.isCancelled, self.sessionGeneration == generation else { return }
        await self.startLivePreviewIfPossible(generation: generation)
      }

      anchorLockTask?.cancel()
      anchorLockTask = Task { @MainActor [weak self] in
        guard let self, !Task.isCancelled, self.sessionGeneration == generation else { return }
        defer {
          if self.sessionGeneration == generation {
            self.anchorLockTask = nil
          }
        }
        await self.lockInitialAnchorFrame(generation: generation)
      }
    } else {
      anchorLockTask?.cancel()
      anchorLockTask = Task { @MainActor [weak self] in
        guard let self, !Task.isCancelled, self.sessionGeneration == generation else { return }
        defer {
          if self.sessionGeneration == generation {
            self.anchorLockTask = nil
          }
        }
        await self.startLivePreviewIfPossible(generation: generation)
        guard !Task.isCancelled, self.sessionGeneration == generation else { return }
        _ = await self.refreshPreview(reason: "Initial frame captured")
      }
    }
  }

  private func lockInitialAnchorFrame(generation: Int) async {
    guard generation == sessionGeneration, sessionModel?.phase == .capturing else { return }
    guard !manualScrollEngine.hasLockedAnchor else { return }

    let update = await refreshPreview(reason: "Initial frame captured", isAnchorLock: true)
    guard generation == sessionGeneration, let sessionModel else { return }

    if update == nil {
      sessionModel.runtimeState = .paused
      sessionModel.setStatus(
        L10n.ScrollingCaptureStatus.unableToCaptureArea,
        guidance: .previewNeedsRecovery
      )
      updatePreviewTruthState()
      return
    }

    if manualScrollEngine.sawScrollBeforeAnchorLock {
      // Scrolling occurred before a reliable initial frame could be locked:
      // warn clearly and surface recovery state instead of claiming a clean capture.
      sessionModel.runtimeState = .paused
      sessionModel.setStatus(
        L10n.ScrollingCaptureStatus.couldntAlignFrame,
        guidance: .previewNeedsRecovery
      )
      AppToastManager.shared.show(
        message: L10n.ScrollingCaptureStatus.capturingFirstFrame,
        style: .warning
      )
      updatePreviewTruthState()
    }

    evaluateManualScheduling(at: ProcessInfo.processInfo.systemUptime)
  }

  private func toggleAutoScrolling() {
    ScrollingCaptureSignpost.event("Toggle Auto Scroll", session: sessionGeneration)
    if sessionModel?.isAutoScrolling == true {
      stopAutoScrolling(reason: .userToggle)
    } else {
      startAutoScrolling()
    }
  }

  private func startAutoScrolling() {
    guard requestAccessibilityPermissionForAutoScrollIfNeeded() else { return }
    guard let sessionModel, sessionModel.phase == .capturing else { return }
    guard sessionModel.canToggleAutoScroll else { return }
    guard autoScrollTask == nil else { return }

    sessionModel.setAutoScrolling(true)
    pendingRefreshTask?.cancel()
    pendingRefreshTask = nil
    commitScheduler?.discardPendingRequest()
    autoScrollController.start(generation: sessionGeneration)
    let taskID = UUID()
    autoScrollTaskID = taskID
    autoScrollTask = Task { @MainActor [weak self] in
      guard let self else { return }
      defer {
        if self.autoScrollTaskID == taskID {
          self.sessionModel?.setAutoScrolling(false)
          self.sessionModel?.setAutoScrollStopping(false)
          self.autoScrollTask = nil
          self.autoScrollTaskID = nil
          self.settledAutoScrollFrame = nil
          self.settledAutoScrollStill = nil
          self.unlockedManualTravelPixels = 0
        }
      }

      await self.anchorLockTask?.value
      guard self.autoScrollTaskID == taskID, !Task.isCancelled else { return }

      if self.useTimelineFrameSelection {
        let momentumDeadline = ProcessInfo.processInfo.systemUptime + Self.autoScrollResumeMomentumWaitSeconds
        while self.manualScrollEngine.isMomentumActive,
              ProcessInfo.processInfo.systemUptime < momentumDeadline,
              self.autoScrollTaskID == taskID,
              !Task.isCancelled {
          try? await Task.sleep(nanoseconds: 25_000_000)
        }
        guard self.autoScrollTaskID == taskID, !Task.isCancelled else { return }
        self.cancelManualDeadline()
      }

      await self.waitForPendingPreviewRefresh()
      guard self.autoScrollTaskID == taskID, !Task.isCancelled else { return }
      self.unlockedManualTravelPixels = 0
      let remainingManualPixels = self.useTimelineFrameSelection
        ? self.manualScrollEngine.estimatedSignedDeltaPixels(through: nil, scaleFactor: self.captureScaleFactor)
        : Int(round(self.pendingScrollDistancePoints * self.captureScaleFactor))
      let hasManualCarryover = self.useTimelineFrameSelection
        ? self.manualScrollEngine.hasUnconsumedMotion
        : abs(self.pendingScrollDistancePoints) > 2
      if hasManualCarryover {
        // Switching from manual scrolling must lock its last viewport before a
        // synthetic burst resets the distance and starts moving the page again.
        // A viewport that will not lock is no reason to refuse to scroll,
        // though: the steps that follow have their own frames to align, and
        // giving up here is what ended a session the moment it resumed. The
        // first step then has to explain the manual travel as well as its own.
        let update = await self.scheduleCommitRefreshAndWait(
          reason: "Manual viewport before Auto Scroll",
          expectedSignedDeltaPixelsOverride: abs(remainingManualPixels) > 2 ? remainingManualPixels : nil
        )
        guard self.autoScrollTaskID == taskID, !Task.isCancelled else { return }
        switch update?.outcome {
        case .ignoredAlignmentFailed, nil:
          self.unlockedManualTravelPixels = remainingManualPixels
        default:
          break
        }
      }
      var isRetry = false

      while self.autoScrollTaskID == taskID && !Task.isCancelled {
        guard
          let sessionModel = self.sessionModel,
          sessionModel.phase == .capturing
        else {
          break
        }
        guard let rect = self.selectedRect else { break }

        if self.autoScrollController.stopReason != .none {
          if self.autoScrollController.isWaitingForCommitResult {
            await self.waitForPendingPreviewRefresh()
          }
          break
        }

        let mouseLocation = NSEvent.mouseLocation
        guard let scrollTargetPoint = ScrollingCaptureAutoScrollPolicy.scrollTargetPoint(
          mouseLocation: mouseLocation,
          selectedRect: rect
        ) else {
          _ = self.autoScrollController.abortActiveStepWithoutCommit(generation: self.sessionGeneration)
          sessionModel.setStatus(
            L10n.ScrollingCaptureStatus.autoScrollPausedMoveMouseInside,
            guidance: .placeMouseInsideSelection
          )
          try? await Task.sleep(
            nanoseconds: ScrollingCaptureAutoScrollPolicy.pausedIntervalNanoseconds
          )
          continue
        }

        if sessionModel.guidanceKind == .placeMouseInsideSelection {
          sessionModel.setStatus(
            L10n.ScrollingCaptureStatus.sessionActive(
              sessionModel.acceptedFrameCount,
              sessionModel.stitchedPixelHeight
            ),
            guidance: .scrollDownSteadily
          )
        }

        await self.waitForPendingPreviewRefresh()
        self.pendingRefreshTask?.cancel()
        self.pendingRefreshTask = nil
        guard
          self.autoScrollTaskID == taskID,
          self.autoScrollController.stopReason == .none,
          self.sessionModel?.isAutoScrolling == true
        else {
          break
        }

        guard let step = self.autoScrollController.beginStep(
          generation: self.sessionGeneration,
          regionHeight: rect.height,
          isRetry: isRetry
        ) else {
          break
        }

        let stepTrace = ScrollingCaptureSignpost.begin(
          "Auto step", session: step.generation, step: self.autoScrollController.stepCount
        )
        defer { ScrollingCaptureSignpost.end(stepTrace) }
        let didPostScroll = await self.postAutoScrollBurst(
          step: step,
          at: scrollTargetPoint,
          taskID: taskID
        )
        guard self.autoScrollTaskID == taskID else { break }

        if !didPostScroll {
          _ = self.autoScrollController.abortActiveStepWithoutCommit(generation: self.sessionGeneration)
          try? await Task.sleep(
            nanoseconds: ScrollingCaptureAutoScrollPolicy.pausedIntervalNanoseconds
          )
          continue
        }

        guard self.autoScrollController.finishEmitting(generation: self.sessionGeneration) else {
          continue
        }

        // Keep the prior fixed across capture/alignment retries: the page must not
        // move again until this viewport has been accepted.
        var expectedSignedDeltaPixels = self.autoScrollController.expectedSignedDeltaPixels(
          observedDistancePoints: self.pendingScrollDistancePoints,
          scaleFactor: self.captureScaleFactor
        )
        if
          let stepPixels = expectedSignedDeltaPixels,
          self.unlockedManualTravelPixels != 0,
          (stepPixels < 0) == (self.unlockedManualTravelPixels < 0)
        {
          expectedSignedDeltaPixels = stepPixels + self.unlockedManualTravelPixels
        }
        var update: ScrollingCaptureStitchUpdate?
        var action: ScrollingCaptureAutoScrollStitchAction
        repeat {
          let waitTrace = ScrollingCaptureSignpost.begin(
            "Auto settle delay", session: step.generation, step: self.autoScrollController.stepCount
          )
          try? await Task.sleep(nanoseconds: step.plan.settleNanoseconds)
          ScrollingCaptureSignpost.end(waitTrace)
          guard self.autoScrollTaskID == taskID, !Task.isCancelled else { return }

          guard await self.waitForSettledAutoScrollFrame(generation: self.sessionGeneration) else {
            // An animating or unavailable viewport is not evidence of a boundary.
            self.stopAutoScrolling(reason: .userToggle)
            _ = self.autoScrollController.abortActiveStepWithoutCommit(generation: self.sessionGeneration)
            self.sessionModel?.setStatus(L10n.ScrollingCaptureStatus.couldntAlignFrame, guidance: .keepSteadierPace)
            return
          }
          guard
            self.autoScrollTaskID == taskID,
            self.autoScrollController.markReadyToCommit(generation: self.sessionGeneration),
            self.autoScrollController.noteCommitRequested(
              generation: self.sessionGeneration,
              stepID: step.id
            )
          else { return }

          self.sessionMetrics.recordAutoScrollSettledCommit()
          update = await self.scheduleCommitRefreshAndWait(
            reason: "Auto-scroll step",
            expectedSignedDeltaPixelsOverride: expectedSignedDeltaPixels
          )
          if Self.advancedCapture(update) {
            self.unlockedManualTravelPixels = 0
          }
          guard
            self.autoScrollTaskID == taskID,
            self.sessionModel?.phase == .capturing,
            let nextAction = self.autoScrollController.handleCommitResult(
              generation: self.sessionGeneration,
              stepID: step.id,
              update: update
            )
          else { return }
          action = nextAction
        } while action == .retryCommit && self.autoScrollController.stopReason == .none

        isRetry = action == .retryStep
        if
          case .appended(let deltaY) = update?.outcome,
          ScrollingCaptureAutoScrollPolicy.shouldTakeSmallerFollowUpStep(
            acceptedDeltaPixels: deltaY,
            expectedSignedDeltaPixels: expectedSignedDeltaPixels
          )
        {
          isRetry = true
        }
        switch action {
        case .keepScrolling, .retryStep, .retryCommit:
          if self.autoScrollController.stopReason != .none {
            return
          }
          continue
        case .stopScrolling:
          self.stopAutoScrolling(reason: .userToggle)
          return
        case .finishCapture:
          self.finish(calledFromAutoScrollLoop: true)
          return
        }
      }
    }
  }

  private func stopAutoScrolling(reason: ScrollingCaptureAutoScrollStopReason = .userToggle) {
    autoScrollController.requestStop(reason)
    let isStopping = autoScrollTask != nil && reason != .cancelRequested
    sessionModel?.setAutoScrollStopping(isStopping)
    if !isStopping {
      sessionModel?.setAutoScrolling(false)
    }
    if reason == .cancelRequested {
      autoScrollTaskID = nil
      autoScrollTask?.cancel()
      autoScrollTask = nil
    }
  }

  private func waitForAutoScrollIdle() async {
    // Stop/Done seals any posted portion of the active step. A slow stitch must
    // not race a timeout and a second finalizing commit.
    await autoScrollTask?.value
    await waitForPendingPreviewRefresh()
  }

  private func postAutoScrollBurst(
    step: ScrollingCaptureAutoScrollStep,
    at point: CGPoint,
    taskID: UUID
  ) async -> Bool {
    pendingScrollDistancePoints = 0
    observedSyntheticScrollDistancePoints = 0
    pendingScrollDirection = nil
    pendingMixedDirections = false

    var didPostScroll = false
    var scrollTargetPoint = point

    for _ in 0..<step.plan.tickCount {
      guard autoScrollTaskID == taskID, autoScrollController.stopReason == .none else {
        break
      }
      guard let selectedRect else { break }

      let mouseLocation = NSEvent.mouseLocation
      guard let currentTarget = ScrollingCaptureAutoScrollPolicy.scrollTargetPoint(
        mouseLocation: mouseLocation,
        selectedRect: selectedRect
      ) else {
        break
      }

      scrollTargetPoint = currentTarget
      guard postScrollEvent(
        deltaY: ScrollingCaptureAutoScrollPolicy.wheelDeltaY,
        at: scrollTargetPoint
      ) else { break }
      autoScrollController.noteSyntheticEvent(
        at: ProcessInfo.processInfo.systemUptime,
        generation: sessionGeneration
      )
      sessionMetrics.recordAutoScrollTick()
      didPostScroll = true
      ScrollingCaptureSignpost.event("Synthetic tick", session: step.generation, step: autoScrollController.stepCount)
      try? await Task.sleep(nanoseconds: step.plan.tickIntervalNanoseconds)
    }

    return didPostScroll
  }

  private func waitForSettledAutoScrollFrame(generation: Int) async -> Bool {
    let interval = ScrollingCaptureSignpost.begin(
      "Wait for stable frame", session: generation, step: autoScrollController.stepCount
    )
    defer { ScrollingCaptureSignpost.end(interval) }
    settledAutoScrollFrame = nil
    settledAutoScrollStill = nil
    let timeout = Double(ScrollingCaptureAutoScrollPolicy.freshFrameTimeoutNanoseconds) / 1_000_000_000
    let deadline = ProcessInfo.processInfo.systemUptime + (liveFrameSource == nil ? 0 : timeout)
    var stability = ScrollingCaptureFrameStability()
    var lastCountedSequence: Int?
    while ProcessInfo.processInfo.systemUptime < deadline, !Task.isCancelled {
      guard autoScrollController.matchesGeneration(generation) else { return false }
      if let frame = liveFrameRing.latest,
         autoScrollController.isFrameEligible(capturedAt: frame.capturedAt, generation: generation) {
        if lastCountedSequence != frame.sequenceNumber {
          autoScrollController.notePostEventFrame(capturedAt: frame.capturedAt, generation: generation)
          lastCountedSequence = frame.sequenceNumber
        }
        if stability.observe(frame.image, at: ProcessInfo.processInfo.systemUptime) {
          settledAutoScrollFrame = frame
          return true
        }
      }
      try? await Task.sleep(nanoseconds: 16_000_000)
    }
    // A static desktop may produce no post-event stream frames at all. Verify
    // fresh stills too, rather than equating a stream timeout with a settled page.
    stability = ScrollingCaptureFrameStability()
    for _ in 0..<4 {
      guard !Task.isCancelled, autoScrollController.matchesGeneration(generation),
            let image = try? await capturePreparedAreaForSession() else { return false }
      guard !Task.isCancelled, autoScrollController.matchesGeneration(generation) else { return false }
      if stability.observe(image, at: ProcessInfo.processInfo.systemUptime) {
        settledAutoScrollStill = image
        return true
      }
      try? await Task.sleep(nanoseconds: 120_000_000)
    }
    return false
  }

  private func requestAccessibilityPermissionForAutoScrollIfNeeded() -> Bool {
    if AXIsProcessTrusted() {
      return true
    }

    let options = [
      kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true
    ] as CFDictionary
    _ = AXIsProcessTrustedWithOptions(options)

    sessionModel?.setStatus(
      L10n.ScrollingCaptureStatus.autoScrollNeedsAccessibility,
      guidance: .continueManually
    )
    AppToastManager.shared.show(
      message: L10n.ScrollingCaptureStatus.autoScrollNeedsAccessibility,
      style: .warning
    )
    DiagnosticLogger.shared.log(
      .warning,
      .capture,
      "Auto-scroll blocked by missing Accessibility permission"
    )
    return false
  }

  private func postScrollEvent(deltaY: Int32, at point: CGPoint) -> Bool {
    guard let source = CGEventSource(stateID: .combinedSessionState) else { return false }
    guard
      let scrollEvent = CGEvent(
        scrollWheelEvent2Source: source,
        units: .pixel,
        wheelCount: 1,
        wheel1: deltaY,
        wheel2: 0,
        wheel3: 0
      )
    else {
      return false
    }

    source.localEventsSuppressionInterval = 0
    scrollEvent.setIntegerValueField(.eventSourceUserData, value: Self.syntheticScrollEventTag)
    scrollEvent.location = quartzGlobalPoint(fromAppKitGlobalPoint: point)
    scrollEvent.post(tap: .cgSessionEventTap)
    return true
  }

  private func quartzGlobalPoint(fromAppKitGlobalPoint point: CGPoint) -> CGPoint {
    let mainScreenHeight = NSScreen.screens.first(where: { $0.displayID == CGMainDisplayID() })?.frame.height
      ?? CGDisplayBounds(CGMainDisplayID()).height
    return CGPoint(x: point.x, y: mainScreenHeight - point.y)
  }

  private func finish(calledFromAutoScrollLoop: Bool = false) {
    guard let sessionModel else { return }
    guard sessionModel.phase == .capturing else {
      if sessionModel.isInteractionLocked {
        sessionMetrics.recordFinalizingBlockedInput()
      }
      return
    }
    guard !isFinishRequested else {
      sessionMetrics.recordFinalizingBlockedInput()
      return
    }

    isFinishRequested = true
    let generation = sessionGeneration
    let initialRevision = sessionModel.acceptedFrameCount
    ScrollingCaptureSignpost.event(
      calledFromAutoScrollLoop ? "Auto reached end" : "Done",
      session: generation,
      revision: initialRevision
    )
    stopAutoScrolling(reason: .finishRequested)

    Task { @MainActor in
      let finishTrace = ScrollingCaptureSignpost.begin(
        "Finish capture",
        session: generation,
        revision: initialRevision
      )
      defer { ScrollingCaptureSignpost.end(finishTrace) }
      if !calledFromAutoScrollLoop {
        await waitForAutoScrollIdle()
      } else {
        await waitForPendingPreviewRefresh()
      }
      await anchorLockTask?.value

      guard generation == sessionGeneration,
            let sessionModel = self.sessionModel, sessionModel.phase == .capturing else { return }
      beginFinalizing()

      // Verify final viewport stability independently of Auto Scroll so short
      // settled tail steps (e.g. 12/80 px) commit at Done while mid-motion frames do not.
      let residualDelta = useTimelineFrameSelection
        ? manualScrollEngine.finalizationResidualSignedDeltaPixels(scaleFactor: captureScaleFactor)
        : (abs(pendingScrollDistancePoints) > 2
          ? Int(round(pendingScrollDistancePoints * captureScaleFactor))
          : nil)
      let finalEvidence = await captureSettledFinalEvidence(
        generation: generation,
        residualExpectedDeltaPixels: residualDelta
      )
      guard generation == sessionGeneration else { return }

      settledFinalEvidence = finalEvidence
      defer {
        if self.sessionGeneration == generation {
          self.settledFinalEvidence = nil
        }
      }

      // Always seal the current viewport. Auto Scroll zeros pending distance at
      // the start of each burst, so a pending-only check drops the last slice.
      _ = await refreshPreview(
        reason: "Final visible frame captured before save",
        expectedSignedDeltaPixelsOverride: finalEvidence?.residualExpectedDeltaPixels ?? residualDelta
      )
      guard generation == sessionGeneration else { return }

      if committedOutputRevision == 0 {
        settledFinalEvidence = nil
        _ = await refreshPreview(reason: "Current frame captured before save")
      }
      guard generation == sessionGeneration else { return }

      if let stats = liveFrameSource?.statsSnapshot() {
        sessionMetrics.recordStreamStats(stats)
      }
      stopLivePreviewIfNeeded()

      let expectedRevision = committedOutputRevision
      let mergeContext = ScrollingCaptureSignpost.Context(
        session: generation,
        revision: expectedRevision
      )
      let finalResult = await stitcherStore.renderFinalMergedImage(
        generation: generation,
        expectedRevision: expectedRevision,
        traceContext: mergeContext
      )
      guard generation == sessionGeneration, let sessionModel = self.sessionModel else { return }

      guard
        let finalResult,
        finalResult.outputRevision == expectedRevision,
        let saveDirectory
      else {
        sessionMetrics.recordFinalizingCompleted(at: ProcessInfo.processInfo.systemUptime)
        isFinishRequested = false
        sessionModel.setPhase(.capturing)
        sessionModel.runtimeState = .paused
        if expectedRevision > 0 {
          sessionModel.setStatus(
            L10n.ScrollingCaptureStatus.saveFailedResultStillReady,
            guidance: .tryDoneAgain
          )
          sessionModel.setPreviewCaption(L10n.ScrollingCapture.captionSaveFailedResultStillReady)
        } else {
          sessionModel.setStatus(
            L10n.ScrollingCaptureStatus.noSavableResultReady,
            guidance: .keepCapturing
          )
          sessionModel.setPreviewCaption(L10n.ScrollingCapture.captionNoSavableResultReady)
        }
        updatePreviewTruthState()
        AppToastManager.shared.show(message: L10n.ScrollingCapture.toastNoStitchedFrameReady, style: .warning)
        return
      }

      sessionMetrics.recordFinalizingCompleted(at: ProcessInfo.processInfo.systemUptime)
      sessionModel.setPhase(.saving)
      sessionModel.runtimeState = .saving
      sessionModel.setStatus(
        L10n.ScrollingCaptureStatus.savingStitchedImage,
        guidance: .savingLongScreenshot
      )
      sessionModel.setPreviewCaption(L10n.ScrollingCapture.captionSavingStitchedResult)
      updatePreviewTruthState()

      let routing = self.routing
      let saveTrace = ScrollingCaptureSignpost.begin(
        "Save image", session: generation, revision: finalResult.outputRevision
      )
      let result = await captureManager.saveProcessedImage(
        finalResult.image,
        to: saveDirectory,
        format: format,
        scaleFactor: captureScaleFactor,
        context: CaptureContext.empty.withRouting(routing)
      )

      ScrollingCaptureSignpost.end(saveTrace)
      guard generation == sessionGeneration, let sessionModel = self.sessionModel else { return }
      switch result {
      case .success:
        ScrollingCaptureSignpost.event("Image saved", session: generation, revision: finalResult.outputRevision)
        // The completion event carries the routing; the run now owns the file.
        if self.routing == routing { self.routing = .standard }
        flushSessionMetricsIfNeeded(reason: "saved")
        SoundManager.playScreenshotCapture()
        AppToastManager.shared.show(
          message: L10n.ScrollingCapture.toastSavedStitchedImage,
          style: .info
        )
        cancel()
      case .failure(let error):
        isFinishRequested = false
        sessionModel.setPhase(.capturing)
        sessionModel.runtimeState = .paused
        sessionModel.setStatus(
          L10n.ScrollingCaptureStatus.saveFailedResultStillReady,
          guidance: .tryDoneAgain
        )
        sessionModel.setPreviewCaption(L10n.ScrollingCapture.captionSaveFailedResultStillReady)
        updatePreviewTruthState()
        AppToastManager.shared.show(message: error.localizedDescription, style: .error)
      }
    }
  }

  private func installScrollMonitorIfNeeded() {
    guard scrollMonitor == nil else { return }

    scrollMonitor = NSEvent.addGlobalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
      DispatchQueue.main.async {
        self?.handleScrollEvent(event)
      }
    }
  }

  private func handleScrollEvent(_ event: NSEvent) {
    guard let selectedRect, let sessionModel else { return }
    guard sessionModel.phase == .capturing else { return }

    let isSynthetic = event.cgEvent?.getIntegerValueField(.eventSourceUserData) == Self.syntheticScrollEventTag
    let scrollPhase = resolvedScrollPhase(from: event)
    let isZeroDeltaEndSignal = !isSynthetic && scrollPhase == .ended
    if !isZeroDeltaEndSignal {
      guard abs(event.scrollingDeltaY) >= abs(event.scrollingDeltaX) else { return }
    }
    guard selectedRect.insetBy(dx: -scrollHitSlop, dy: -scrollHitSlop).contains(NSEvent.mouseLocation) else {
      return
    }

    let multiplier: CGFloat = event.hasPreciseScrollingDeltas ? 1 : 18
    let deltaY = CGFloat(event.scrollingDeltaY) * multiplier
    guard abs(deltaY) > 0.5 || isZeroDeltaEndSignal else { return }

    let eventTimestamp = event.timestamp > 0 ? event.timestamp : ProcessInfo.processInfo.systemUptime
    if abs(deltaY) > 0.5 {
      ScrollingCaptureSignpost.event(
        "Wheel observed", session: sessionGeneration, sourceTime: eventTimestamp
      )
      sessionMetrics.recordScrollEvent(deltaY: deltaY)
    }

    // Synthetic ticks emitted by Snapzy Auto Scroll feed only the active Auto Scroll
    // step expectation and never trigger manual scrolling or interrupt Auto Scroll.
    if isSynthetic {
      observedSyntheticScrollDistancePoints += deltaY
      pendingScrollDistancePoints += deltaY
      lastScrollEventTime = eventTimestamp
      updatePreviewTruthState()
      return
    }

    // Physical user scrolling always has priority over Auto Scroll: stop emitting
    // synthetic ticks, reconcile any posted distance without double-counting, and
    // continue manual stitching on the exact same verified anchor.
    if sessionModel.isAutoScrolling || autoScrollController.suppressesManualCommitLoop {
      handOffAutoScrollToManual(at: eventTimestamp)
    }

    if useTimelineFrameSelection {
      let inputEvent = ScrollingCaptureScrollInputEvent(
        timestamp: eventTimestamp,
        deltaPoints: deltaY,
        hasPreciseDeltas: event.hasPreciseScrollingDeltas,
        phase: scrollPhase,
        isSynthetic: false
      )
      let acceptedDirection = manualScrollEngine.recordScrollEvent(inputEvent)
      if !acceptedDirection {
        sessionModel.setStatus(
          L10n.ScrollingCaptureStatus.directionChanged,
          guidance: .keepOneDirection
        )
        cancelManualDeadline()
        commitScheduler?.discardPendingRequest()
        pendingScrollDistancePoints = 0
        pendingScrollDirection = nil
        pendingMixedDirections = false
        updatePreviewTruthState()
        return
      }

      if abs(deltaY) > 0.5 {
        lastScrollEventTime = eventTimestamp
        sessionModel.setStatus(
          L10n.ScrollingCaptureStatus.aligningLatestContent,
          guidance: .scrollDownSteadily
        )
      }
      evaluateManualScheduling(at: ProcessInfo.processInfo.systemUptime)
      updatePreviewTruthState()
      return
    }

    // Legacy fallback path (enabled via -perf.scrollingCaptureLegacyFrameSelection YES).
    guard abs(deltaY) > 0.5 else { return }
    let direction = deltaY > 0 ? 1 : -1
    if let lockedScrollDirection, direction != lockedScrollDirection {
      sessionModel.setStatus(
        L10n.ScrollingCaptureStatus.directionChanged,
        guidance: .keepOneDirection
      )
      pendingRefreshTask?.cancel()
      pendingRefreshTask = nil
      commitScheduler?.discardPendingRequest()
      pendingScrollDistancePoints = 0
      pendingScrollDirection = nil
      pendingMixedDirections = false
      updatePreviewTruthState()
      return
    }

    if let pendingScrollDirection, pendingScrollDirection != direction {
      pendingMixedDirections = true
    } else {
      pendingScrollDirection = direction
    }

    pendingScrollDistancePoints += deltaY
    lastScrollEventTime = ProcessInfo.processInfo.systemUptime

    sessionModel.setStatus(
      L10n.ScrollingCaptureStatus.aligningLatestContent,
      guidance: .scrollDownSteadily
    )
    startLiveRefreshLoopIfNeeded()
    updatePreviewTruthState()
  }

  private func resolvedScrollPhase(from event: NSEvent) -> ScrollingCaptureScrollPhase {
    if event.momentumPhase == .began || event.momentumPhase == .changed {
      return .momentum
    }
    if
      event.momentumPhase == .ended || event.momentumPhase == .cancelled
        || event.phase == .ended || event.phase == .cancelled
    {
      return .ended
    }
    return .active
  }

  private func handOffAutoScrollToManual(at timestamp: TimeInterval) {
    let postedDistancePoints: CGFloat
    if let step = autoScrollController.activeStep, step.hasPostedEvents {
      let sign: CGFloat = ScrollingCaptureAutoScrollPolicy.wheelDeltaY < 0 ? -1 : 1
      postedDistancePoints = CGFloat(step.postedTickCount)
        * CGFloat(abs(ScrollingCaptureAutoScrollPolicy.wheelDeltaY))
        * sign
    } else {
      postedDistancePoints = 0
    }

    stopAutoScrolling(reason: .userToggle)
    let abortedBeforeCommit = autoScrollController.abortActiveStepWithoutCommit(generation: sessionGeneration)
    if abortedBeforeCommit {
      autoScrollTaskID = nil
      autoScrollTask?.cancel()
      autoScrollTask = nil
      sessionModel?.setAutoScrolling(false)
      sessionModel?.setAutoScrollStopping(false)
    }

    if useTimelineFrameSelection, abortedBeforeCommit, abs(postedDistancePoints) > 0.5 {
      manualScrollEngine.absorbUnobservedAutoScrollTravel(
        postedDistancePoints: postedDistancePoints,
        observedSyntheticDistancePoints: observedSyntheticScrollDistancePoints,
        at: timestamp,
        scaleFactor: captureScaleFactor
      )
    }
    observedSyntheticScrollDistancePoints = 0
    pendingScrollDistancePoints = 0
    pendingScrollDirection = nil
    pendingMixedDirections = false
  }

  private func refreshPreview(
    reason: String,
    expectedSignedDeltaPixelsOverride: Int? = nil,
    commitPlan: ScrollingCaptureCommitPlan? = nil,
    isAnchorLock: Bool = false
  ) async -> ScrollingCaptureStitchUpdate? {
    let generation = sessionGeneration
    guard let sessionModel else { return nil }
    guard sessionModel.phase == .capturing || sessionModel.phase == .finalizing else { return nil }
    guard !isRefreshingPreview else { return nil }
    let isFinalizingRefresh = sessionModel.phase == .finalizing
    let isManualTimelineCommit = useTimelineFrameSelection
      && !isFinalizingRefresh
      && autoScrollController.activeStep == nil

    sessionModel.runtimeState = isFinalizingRefresh ? .finalizing : .committing
    updatePreviewTruthState()
    let step = autoScrollController.activeStep == nil ? 0 : autoScrollController.stepCount
    let refreshTrace = ScrollingCaptureSignpost.begin("Refresh", session: generation, step: step)
    let refreshStartedAt = ProcessInfo.processInfo.systemUptime
    isRefreshingPreview = true
    if useTimelineFrameSelection {
      manualScrollEngine.markCommitStarted()
    }
    var didNotifyManualEngineCompletion = false
    defer {
      ScrollingCaptureSignpost.end(refreshTrace)
      isRefreshingPreview = false
      if generation == sessionGeneration {
        if useTimelineFrameSelection && !didNotifyManualEngineCompletion {
          manualScrollEngine.handleCommitCompleted(
            outcome: nil,
            mergeDirection: nil,
            usableContentHeight: 0,
            frameSequence: nil,
            frameCapturedAt: ProcessInfo.processInfo.systemUptime,
            isStillFallback: false,
            isIdleFlush: commitPlan?.isIdleFlush ?? false,
            isBridgeAttempt: commitPlan?.isBridgeAttempt ?? false,
            scaleFactor: captureScaleFactor,
            now: ProcessInfo.processInfo.systemUptime
          )
        }
        lastRefreshTime = ProcessInfo.processInfo.systemUptime
        updatePreviewTruthState()
        if useTimelineFrameSelection && !isFinalizingRefresh {
          DispatchQueue.main.async { [weak self] in
            guard let self, self.sessionGeneration == generation else { return }
            self.evaluateManualScheduling(at: ProcessInfo.processInfo.systemUptime)
          }
        }
      }
    }

    do {
      let expectedSignedDeltaPixels: Int?
      let batchScrollDirection: Int?
      let hadMixedDirections: Bool
      if isManualTimelineCommit {
        hadMixedDirections = manualScrollEngine.hasMixedDirections
        batchScrollDirection = nil
        expectedSignedDeltaPixels = expectedSignedDeltaPixelsOverride ?? commitPlan?.expectedSignedDeltaPixels
      } else {
        batchScrollDirection = pendingScrollDirection
        hadMixedDirections = pendingMixedDirections
        if let expectedSignedDeltaPixelsOverride {
          expectedSignedDeltaPixels = expectedSignedDeltaPixelsOverride
        } else if abs(pendingScrollDistancePoints) > 2 {
          expectedSignedDeltaPixels = normalizedExpectedDeltaPixels(
            from: Int(round(pendingScrollDistancePoints * captureScaleFactor))
          )
        } else {
          expectedSignedDeltaPixels = nil
        }
        pendingScrollDistancePoints = 0
        pendingScrollDirection = nil
        pendingMixedDirections = false
      }

      if hadMixedDirections {
        sessionModel.runtimeState = isFinalizingRefresh ? .finalizing : .paused
        sessionModel.setStatus(
          isFinalizingRefresh
            ? L10n.ScrollingCaptureStatus.mixedDirectionsFinalizing
            : L10n.ScrollingCaptureStatus.mixedDirectionsDetected,
          guidance: isFinalizingRefresh ? .lockingCurrentCapture : .keepOneDirection
        )
        let totalDurationMs = Self.elapsedMilliseconds(since: refreshStartedAt)
        sessionMetrics.recordRefreshFailure(
          reason: reason,
          captureDurationMs: 0,
          stitchDurationMs: 0,
          totalDurationMs: totalDurationMs
        )
        logScrollingCaptureRefreshFailure(
          reason: reason,
          stage: "mixed-directions",
          captureDurationMs: 0,
          stitchDurationMs: 0,
          totalDurationMs: totalDurationMs
        )
        updatePreviewTruthState()
        return nil
      }

      let captureStartedAt = ProcessInfo.processInfo.systemUptime
      guard let commitFrame = try await captureFrameForCommit(
        commitPlan: commitPlan,
        isAnchorLock: isAnchorLock
      ) else {
        sessionModel.runtimeState = isFinalizingRefresh ? .finalizing : .paused
        sessionModel.setStatus(
          isFinalizingRefresh
            ? L10n.ScrollingCaptureStatus.couldntCaptureLastFrame
            : L10n.ScrollingCaptureStatus.unableToCaptureArea,
          guidance: isFinalizingRefresh ? .lockingCurrentCapture : .previewNeedsRecovery
        )
        let totalDurationMs = Self.elapsedMilliseconds(since: refreshStartedAt)
        let captureDurationMs = Self.elapsedMilliseconds(since: captureStartedAt)
        sessionMetrics.recordRefreshFailure(
          reason: reason,
          captureDurationMs: captureDurationMs,
          stitchDurationMs: 0,
          totalDurationMs: totalDurationMs
        )
        logScrollingCaptureRefreshFailure(
          reason: reason,
          stage: "capture-frame-missing",
          captureDurationMs: captureDurationMs,
          stitchDurationMs: 0,
          totalDurationMs: totalDurationMs
        )
        updatePreviewTruthState()
        return nil
      }
      let capturedImage = commitFrame.image
      let captureDurationMs = Self.elapsedMilliseconds(since: captureStartedAt)
      guard generation == sessionGeneration, self.sessionModel != nil else { return nil }

      let resolvedExpectedDeltaPixels: Int?
      if isAnchorLock {
        resolvedExpectedDeltaPixels = nil
      } else if isManualTimelineCommit {
        let timelineEstimate = manualScrollEngine.estimatedSignedDeltaPixels(
          through: commitFrame.capturedAt,
          scaleFactor: captureScaleFactor
        )
        resolvedExpectedDeltaPixels = expectedSignedDeltaPixels
          ?? (abs(timelineEstimate) > 2 ? timelineEstimate : nil)
      } else {
        resolvedExpectedDeltaPixels = expectedSignedDeltaPixels
      }

      let allowsSettledPartialStep: Bool
      if isFinalizingRefresh {
        allowsSettledPartialStep = settledFinalEvidence?.isVerifiedSettled ?? false
      } else {
        allowsSettledPartialStep = autoScrollController.activeStep != nil
          && (settledAutoScrollFrame != nil || settledAutoScrollStill != nil)
      }

      let stitchContext = ScrollingCaptureSignpost.Context(
        session: generation,
        step: step,
        frame: commitFrame.sequenceNumber ?? 0,
        revision: committedOutputRevision
      )
      let stitchTrace = ScrollingCaptureSignpost.begin("Stitch frame", context: stitchContext)
      let stitchStartedAt = ProcessInfo.processInfo.systemUptime
      let shouldRenderMergedImage = false
      let stitchOutcome = await stitchCapturedImage(
        generation: generation,
        capturedImage,
        expectedSignedDeltaPixels: resolvedExpectedDeltaPixels,
        allowsSettledPartialStep: allowsSettledPartialStep,
        traceContext: stitchContext
      )
      ScrollingCaptureSignpost.end(stitchTrace)
      let stitchDurationMs = Self.elapsedMilliseconds(since: stitchStartedAt)
      guard generation == sessionGeneration, let sessionModel = self.sessionModel else { return nil }

      guard let update = stitchOutcome.update else {
        if useTimelineFrameSelection {
          manualScrollEngine.handleCommitCompleted(
            outcome: nil,
            mergeDirection: nil,
            usableContentHeight: 0,
            frameSequence: commitFrame.sequenceNumber,
            frameCapturedAt: commitFrame.capturedAt,
            isStillFallback: commitFrame.source == .stillFallback,
            isIdleFlush: commitPlan?.isIdleFlush ?? false,
            isBridgeAttempt: commitPlan?.isBridgeAttempt ?? false,
            scaleFactor: captureScaleFactor,
            now: ProcessInfo.processInfo.systemUptime
          )
          didNotifyManualEngineCompletion = true
        }
        sessionModel.runtimeState = isFinalizingRefresh ? .finalizing : .paused
        sessionModel.setStatus(
          isFinalizingRefresh
            ? L10n.ScrollingCaptureStatus.couldntRefreshLastFrame
            : L10n.ScrollingCaptureStatus.unableToRenderPreview,
          guidance: isFinalizingRefresh ? .lockingCurrentCapture : .previewNeedsRecovery
        )
        let totalDurationMs = Self.elapsedMilliseconds(since: refreshStartedAt)
        sessionMetrics.recordRefreshFailure(
          reason: reason,
          captureDurationMs: captureDurationMs,
          stitchDurationMs: stitchDurationMs,
          totalDurationMs: totalDurationMs
        )
        logScrollingCaptureRefreshFailure(
          reason: reason,
          stage: "stitch-update-missing",
          captureDurationMs: captureDurationMs,
          stitchDurationMs: stitchDurationMs,
          totalDurationMs: totalDurationMs,
          commitFrame: commitFrame
        )
        updatePreviewTruthState()
        return nil
      }

      if Self.advancedCapture(update) || !useTimelineFrameSelection {
        liveFrameRing.markCommitted(sequenceNumber: commitFrame.sequenceNumber)
      }
      if useTimelineFrameSelection {
        manualScrollEngine.handleCommitCompleted(
          outcome: update.outcome,
          mergeDirection: update.mergeDirection,
          usableContentHeight: update.usableContentHeight,
          frameSequence: commitFrame.sequenceNumber,
          frameCapturedAt: commitFrame.capturedAt,
          isStillFallback: commitFrame.source == .stillFallback,
          isIdleFlush: commitPlan?.isIdleFlush ?? false,
          isBridgeAttempt: commitPlan?.isBridgeAttempt ?? false,
          scaleFactor: captureScaleFactor,
          now: ProcessInfo.processInfo.systemUptime
        )
        didNotifyManualEngineCompletion = true
        if commitPlan?.isBridgeAttempt == true, case .appended = update.outcome {
          sessionMetrics.recordBridgeCommit()
        }
        if lockedScrollDirection == nil, let engineDir = manualScrollEngine.lockedDirection {
          lockedScrollDirection = engineDir
        }
      }

      let previewPublishStartedAt = ProcessInfo.processInfo.systemUptime
      if update.outputRevision > committedOutputRevision {
        committedOutputRevision = update.outputRevision
        sessionModel.committedOutputRevision = committedOutputRevision
      }
      if let snapshot = stitchOutcome.previewSnapshot {
        submitPreviewSnapshot(
          snapshot,
          generation: generation,
          step: step,
          frameSequence: commitFrame.sequenceNumber ?? 0
        )
      }
      if
        case .appended = update.outcome,
        lockedScrollDirection == nil,
        update.mergeDirection != .unresolved,
        let batchScrollDirection
      {
        lockedScrollDirection = batchScrollDirection
      }
      recordCommittedObservation(for: update.outcome)
      sessionModel.setAcceptedFrameCount(update.acceptedFrameCount)
      sessionModel.stitchedPixelHeight = update.outputHeight
      let previewPublishDurationMs = Self.elapsedMilliseconds(since: previewPublishStartedAt)
      let totalDurationMs = Self.elapsedMilliseconds(since: refreshStartedAt)
      sessionMetrics.recordRefreshSuccess(
        reason: reason,
        captureDurationMs: captureDurationMs,
        stitchDurationMs: stitchDurationMs,
        previewPublishDurationMs: previewPublishDurationMs,
        totalDurationMs: totalDurationMs,
        outcome: update.outcome,
        alignmentDebug: update.alignmentDebug,
        safety: update.safety
      )
      logScrollingCaptureStitchUpdate(
        reason: reason,
        expectedSignedDeltaPixels: resolvedExpectedDeltaPixels,
        shouldRenderMergedImage: shouldRenderMergedImage,
        commitFrame: commitFrame,
        update: update,
        captureDurationMs: captureDurationMs,
        stitchDurationMs: stitchDurationMs,
        previewPublishDurationMs: previewPublishDurationMs,
        totalDurationMs: totalDurationMs
      )

      if isFinalizingRefresh {
        sessionModel.runtimeState = .finalizing
        sessionModel.setPreviewCaption(finalizingPreviewCaption(for: update))
        sessionModel.setStatus(
          finalizingStatusText(for: update),
          guidance: finalizingGuidanceKind(for: update)
        )
        updatePreviewTruthState()
        return update
      }

      switch update.outcome {
      case .initialized:
        lastAcceptedDeltaPixels = nil
        sessionModel.runtimeState = previewRuntimeState()
        sessionModel.setPreviewCaption(L10n.ScrollingCapture.captionFirstFrameLocked)
        sessionModel.setStatus(
          L10n.ScrollingCaptureStatus.firstFrameLocked,
          guidance: .holdSteady
        )
      case .appended(let deltaY):
        lastAcceptedDeltaPixels = deltaY
        sessionModel.runtimeState = previewRuntimeState()
        sessionModel.setPreviewCaption(L10n.ScrollingCapture.framesStitchedDelta(update.acceptedFrameCount, deltaY))
        sessionModel.setStatus(
          L10n.ScrollingCaptureStatus.sessionActive(update.acceptedFrameCount, update.outputHeight),
          guidance: .scrollDownSteadily
        )
      case .ignoredNoMovement:
        sessionModel.runtimeState = previewRuntimeState()
        if update.likelyReachedBoundary {
          sessionModel.setPreviewCaption(L10n.ScrollingCapture.framesStitchedNoNewContent(update.acceptedFrameCount))
          sessionModel.setStatus(
            L10n.ScrollingCaptureStatus.endReachedNoNewContent,
            guidance: .pressDoneNoNewContent
          )
        } else {
          sessionModel.setStatus(
            L10n.ScrollingCaptureStatus.waitingForNewContent,
            guidance: .keepScrollingDown
          )
        }
      case .ignoredAlignmentFailed:
        // Telling someone to slow down makes no sense while Auto Scroll is
        // driving the page: nobody is scrolling, and the paused state it puts
        // the session into stops Auto Scroll the next time it starts a step.
        let isAutoScrollDriving = sessionModel.isAutoScrolling
        sessionModel.runtimeState = update.matchFailureCount >= 2 && !isAutoScrollDriving
          ? .paused
          : previewRuntimeState()
        if update.matchFailureCount >= 2, !isAutoScrollDriving {
          sessionModel.setStatus(
            L10n.ScrollingCaptureStatus.alignmentPaused,
            guidance: .slowDown
          )
        } else {
          sessionModel.setStatus(
            L10n.ScrollingCaptureStatus.couldntAlignFrame,
            guidance: .keepSteadierPace
          )
        }
      case .reachedHeightLimit:
        sessionModel.runtimeState = .paused
        sessionModel.setPreviewCaption(L10n.ScrollingCapture.framesStitchedHeightLimitReached(update.acceptedFrameCount))
        sessionModel.setStatus(
          L10n.ScrollingCaptureStatus.heightLimitReached(maxOutputHeight),
          guidance: .heightLimitReached
        )
      }
      updatePreviewTruthState()
      return update
    } catch {
      let totalDurationMs = Self.elapsedMilliseconds(since: refreshStartedAt)
      sessionMetrics.recordRefreshFailure(
        reason: reason,
        captureDurationMs: 0,
        stitchDurationMs: 0,
        totalDurationMs: totalDurationMs
      )
      logScrollingCaptureRefreshFailure(
        reason: reason,
        stage: "thrown-error",
        captureDurationMs: 0,
        stitchDurationMs: 0,
        totalDurationMs: totalDurationMs,
        errorDescription: error.localizedDescription
      )
      sessionModel.runtimeState = isFinalizingRefresh ? .finalizing : .paused
      DiagnosticLogger.shared.log(
        .error,
        .capture,
        "Scrolling capture preview refresh failed",
        context: ["error": error.localizedDescription]
      )
      // Keep the capture error visible: scrolling cannot recover a permission
      // or app-identity failure, and the generic guidance hides its actual cause.
      sessionModel.setPreviewCaption(error.localizedDescription)
      sessionModel.setStatus(
        isFinalizingRefresh
          ? L10n.ScrollingCaptureStatus.finalizingCurrentCapture
          : L10n.ScrollingCaptureStatus.previewRefreshFailed,
        guidance: isFinalizingRefresh ? .lockingCurrentCapture : .previewNeedsRecovery
      )
      updatePreviewTruthState()
      return nil
    }
  }

  private func showRegionOverlay(for rect: CGRect) {
    for overlay in regionOverlayWindows {
      overlay.close()
    }
    regionOverlayWindows.removeAll()

    for screen in NSScreen.screens {
      let overlay = RecordingRegionOverlayWindow(
        screen: screen,
        highlightRect: rect,
        chromeRole: .captureOverlay
      )
      overlay.interactionDelegate = self
      overlay.setInteractionEnabled(true)
      overlay.updateGuidance(currentRegionOverlayGuidance())
      overlay.orderFrontRegardless()
      regionOverlayWindows.append(overlay)
    }
  }

  private func bindRegionOverlayGuidance(to model: ScrollingCaptureSessionModel) {
    sessionModelObservation?.cancel()
    sessionModelObservation = model.$guidanceKind
      .removeDuplicates()
      .sink { [weak self] _ in
        DispatchQueue.main.async {
          self?.syncRegionOverlayGuidance()
        }
      }
    syncRegionOverlayGuidance()
  }

  private func syncRegionOverlayGuidance() {
    let guidance = currentRegionOverlayGuidance()
    for overlay in regionOverlayWindows {
      overlay.updateGuidance(guidance)
    }
  }

  private func currentRegionOverlayGuidance() -> RecordingRegionOverlayGuidance? {
    guard let guidance = sessionModel?.selectionGuidance else { return nil }
    let tone: RecordingRegionOverlayGuidanceTone

    switch guidance.tone {
    case .neutral:
      tone = .neutral
    case .active:
      tone = .active
    case .warning:
      tone = .warning
    case .progress:
      tone = .progress
    }

    return RecordingRegionOverlayGuidance(
      title: guidance.title,
      detail: guidance.detail,
      tone: tone
    )
  }

  private func setRegionOverlayInteractionEnabled(_ enabled: Bool) {
    for overlay in regionOverlayWindows {
      overlay.setInteractionEnabled(enabled)
    }
  }

  private func updateSelectedRect(_ rect: CGRect, reprepareSession: Bool) {
    let normalizedRect = rect.standardized
    selectedRect = normalizedRect
    sessionModel?.selectedRect = normalizedRect
    captureScaleFactor = scaleFactor(for: normalizedRect)

    for overlay in regionOverlayWindows {
      overlay.updateHighlightRect(normalizedRect)
    }
    hudWindow?.updateAnchorRect(normalizedRect)
    previewWindow?.updateAnchorRect(normalizedRect)

    if reprepareSession {
      refreshSelectionPreparation()
    }
  }

  private func refreshSelectionPreparation() {
    guard let selectedRect, let sessionModel, sessionModel.phase == .ready else { return }

    preparedCaptureContext = nil
    prepareCaptureContextTask?.cancel()
    prepareCaptureContextTask = nil
    committedOutputRevision = 0
    truthSettleTask?.cancel()
    truthSettleTask = nil
    anchorLockTask?.cancel()
    anchorLockTask = nil
    streamStartTask?.cancel()
    streamStartTask = nil
    cancelManualDeadline()
    manualScrollEngine.reset()
    settledFinalEvidence = nil
    observedSyntheticScrollDistancePoints = 0
    stitcherStore.reset(generation: sessionGeneration, useConditionalVision: useConditionalVision)
    previewPipeline.invalidate(newGeneration: sessionGeneration)
    liveFrameRing.reset()
    lastAcceptedDeltaPixels = nil
    livePreviewFrameSequence = 0
    lastScheduledCommitSequenceNumber = 0
    lastScheduledCommitUpdate = nil
    lastLivePreviewPublishedAt = nil
    lastCommittedObservationAt = nil
    sessionModel.previewImage = nil
    sessionModel.previewRevision = 0
    sessionModel.committedOutputRevision = 0
    sessionModel.livePreviewImage = nil
    sessionModel.isUsingLivePreview = false
    sessionModel.setLiveActivityActive(false)
    sessionModel.setPreviewCaption(L10n.ScrollingCapture.captionStartCaptureToLockFirstFrame)
    sessionModel.setAcceptedFrameCount(0)
    sessionModel.stitchedPixelHeight = 0
    sessionModel.runtimeState = .ready
    sessionModel.setStatus(
      L10n.ScrollingCaptureStatus.adjustRegion,
      guidance: .frameOnlyScrollingContent
    )

    prewarmCaptureContext(for: selectedRect)
    updatePreviewTruthState()
  }

  private func prewarmCaptureContext(for rect: CGRect) {
    prepareCaptureContextTask?.cancel()
    prepareCaptureContextTask = Task { @MainActor [weak self] in
      guard let self else { return }

      do {
        let context = try await self.captureManager.prepareAreaCapture(
          rect: rect,
          excludeDesktopIcons: DesktopIconManager.shared.isIconHidingEnabled,
          excludeDesktopWidgets: DesktopIconManager.shared.isWidgetHidingEnabled,
          excludeOwnApplication: true,
          prefetchedContentTask: self.prefetchedContentTask
        )

        guard !Task.isCancelled else { return }
        self.preparedCaptureContext = context
        self.captureScaleFactor = max(context.scaleFactor, context.minimumOutputScaleFactor)
      } catch {
        if error is CancellationError { return }
        DiagnosticLogger.shared.log(
          .warning,
          .capture,
          "Scrolling capture prewarm failed",
          context: ["error": error.localizedDescription]
        )
      }
    }
  }

  private func ensurePreparedCaptureContext() async throws -> ScreenCaptureManager.PreparedAreaCaptureContext {
    if let preparedCaptureContext {
      return preparedCaptureContext
    }

    if let prepareCaptureContextTask {
      await prepareCaptureContextTask.value
      self.prepareCaptureContextTask = nil
      if let preparedCaptureContext {
        return preparedCaptureContext
      }
    }

    guard let selectedRect else {
      throw CaptureError.cancelled
    }

    let context = try await captureManager.prepareAreaCapture(
      rect: selectedRect,
      excludeDesktopIcons: DesktopIconManager.shared.isIconHidingEnabled,
      excludeDesktopWidgets: DesktopIconManager.shared.isWidgetHidingEnabled,
      excludeOwnApplication: true,
      prefetchedContentTask: prefetchedContentTask
    )
    preparedCaptureContext = context
    captureScaleFactor = max(context.scaleFactor, context.minimumOutputScaleFactor)
    return context
  }

  private func capturePreparedAreaForSession() async throws -> CGImage? {
    let step = autoScrollController.activeStep == nil ? 0 : autoScrollController.stepCount
    let interval = ScrollingCaptureSignpost.begin(
      "Still fallback",
      session: sessionGeneration,
      step: step,
      revision: sessionModel?.acceptedFrameCount ?? 0
    )
    defer { ScrollingCaptureSignpost.end(interval) }
    do {
      let context = try await ensurePreparedCaptureContext()
      return try await captureManager.capturePreparedArea(context)?.image
    } catch {
      preparedCaptureContext = nil
      prepareCaptureContextTask?.cancel()
      prepareCaptureContextTask = nil
      throw error
    }
  }

  private struct CommitFrame {
    let image: CGImage
    let sequenceNumber: Int?
    let source: ScrollingCaptureCommitFrameSource
    let capturedAt: TimeInterval
    let frameAgeMs: Int?
    let isDuplicateFrame: Bool
  }

  private func captureFrameForCommit(
    commitPlan: ScrollingCaptureCommitPlan? = nil,
    isAnchorLock: Bool = false
  ) async throws -> CommitFrame? {
    let context = try await ensurePreparedCaptureContext()
    let isFinalizing = sessionModel?.phase == .finalizing

    // Finalization with verified settled-frame evidence uses that exact frame.
    if isFinalizing, let evidence = settledFinalEvidence {
      guard let normalizedImage = normalizeCommitFrame(evidence.image, context: context) else {
        return nil
      }
      sessionMetrics.recordCommitFrameSelected(
        source: .stillFallback,
        frameAgeMs: nil,
        isDuplicateFrame: false
      )
      let commitFrame = CommitFrame(
        image: normalizedImage,
        sequenceNumber: nil,
        source: .stillFallback,
        capturedAt: evidence.capturedAt,
        frameAgeMs: nil,
        isDuplicateFrame: false
      )
      logScrollingCaptureCommitFrameSelected(commitFrame)
      return commitFrame
    }

    // For initial anchor lock, take the earliest valid stream frame if one already
    // arrived for this locked region; otherwise fall straight through to a prewarmed still.
    let streamFrame: ScrollingCaptureFrame?
    if isFinalizing {
      streamFrame = nil
    } else if isAnchorLock {
      streamFrame = liveFrameRing.frames.first
    } else {
      streamFrame = selectCommitStreamFrame(commitPlan: commitPlan)
    }

    if let streamFrame,
       let normalizedImage = normalizeCommitFrame(streamFrame.image, context: context) {
      let now = ProcessInfo.processInfo.systemUptime
      let isDuplicate = liveFrameRing.lastCommittedSequenceNumber
        .map { streamFrame.sequenceNumber <= $0 } ?? false
      let frameAgeMs = max(0, Int(((now - streamFrame.capturedAt) * 1_000).rounded()))
      sessionMetrics.recordCommitFrameSelected(
        source: .stream,
        frameAgeMs: frameAgeMs,
        isDuplicateFrame: isDuplicate
      )
      let commitFrame = CommitFrame(
        image: normalizedImage,
        sequenceNumber: streamFrame.sequenceNumber,
        source: .stream,
        capturedAt: streamFrame.capturedAt,
        frameAgeMs: frameAgeMs,
        isDuplicateFrame: isDuplicate
      )
      logScrollingCaptureCommitFrameSelected(commitFrame)
      return commitFrame
    }

    if let streamFrame {
      logScrollingCaptureDebug(
        "commit-frame-normalization-failed",
        context: [
          "source": "stream",
          "inputSize": "\(streamFrame.image.width)x\(streamFrame.image.height)",
          "logicalSize": "\(Int(context.logicalCropSize.width))x\(Int(context.logicalCropSize.height))",
          "sourceScale": Self.formattedDebugDouble(Double(context.scaleFactor)),
          "outputScale": Self.formattedDebugDouble(Double(captureScaleFactor))
        ]
      )
    }

    let stillImage: CGImage?
    let stillCapturedAt: TimeInterval
    if autoScrollController.activeStep != nil, let settledAutoScrollStill, !isFinalizing {
      stillImage = settledAutoScrollStill
      stillCapturedAt = ProcessInfo.processInfo.systemUptime
    } else {
      stillCapturedAt = ProcessInfo.processInfo.systemUptime
      stillImage = try await capturePreparedAreaForSession()
    }
    guard let capturedImage = stillImage else {
      logScrollingCaptureDebug(
        "commit-frame-missing",
        context: [
          "reason": "prepared-capture-returned-nil",
          "ringFrames": "\(liveFrameRing.frames.count)",
          "lastCommittedSequence": optionalString(liveFrameRing.lastCommittedSequenceNumber)
        ]
      )
      return nil
    }
    guard let normalizedImage = normalizeCommitFrame(capturedImage, context: context) else {
      logScrollingCaptureDebug(
        "commit-frame-normalization-failed",
        context: [
          "source": "still-fallback",
          "inputSize": "\(capturedImage.width)x\(capturedImage.height)",
          "logicalSize": "\(Int(context.logicalCropSize.width))x\(Int(context.logicalCropSize.height))",
          "sourceScale": Self.formattedDebugDouble(Double(context.scaleFactor)),
          "outputScale": Self.formattedDebugDouble(Double(captureScaleFactor))
        ]
      )
      return nil
    }
    sessionMetrics.recordCommitFrameSelected(
      source: .stillFallback,
      frameAgeMs: nil,
      isDuplicateFrame: false
    )
    let commitFrame = CommitFrame(
      image: normalizedImage,
      sequenceNumber: nil,
      source: .stillFallback,
      capturedAt: stillCapturedAt,
      frameAgeMs: nil,
      isDuplicateFrame: false
    )
    logScrollingCaptureCommitFrameSelected(commitFrame)
    return commitFrame
  }

  private func selectCommitStreamFrame(commitPlan: ScrollingCaptureCommitPlan? = nil) -> ScrollingCaptureFrame? {
    let lastCommittedSequenceNumber = liveFrameRing.lastCommittedSequenceNumber
    let candidate: ScrollingCaptureFrame?
    if autoScrollController.activeStep != nil {
      candidate = settledAutoScrollFrame
      if candidate == nil {
        autoScrollController.noteRejectedStaleFrame()
        sessionMetrics.recordAutoScrollRejectedStaleFrame()
      }
    } else if useTimelineFrameSelection {
      if
        let preferredSeq = commitPlan?.preferredFrameSequence,
        let plannedFrame = liveFrameRing.frame(sequenceNumber: preferredSeq),
        plannedFrame.capturedAt > manualScrollEngine.minimumEligibleStreamTimestamp
      {
        candidate = plannedFrame
      } else if commitPlan?.isIdleFlush == true, commitPlan?.preferredFrameSequence == nil {
        // Explicit idle flush with no post-input stream candidate: capture a fresh still frame.
        candidate = nil
      } else if
        let selected = manualScrollEngine.selectCandidate(
          from: liveFrameRing.candidateMetadata(),
          scaleFactor: captureScaleFactor,
          fallbackViewportHeightPixels: fallbackViewportHeightPixels()
        )
      {
        candidate = liveFrameRing.frame(sequenceNumber: selected.frame.sequenceNumber)
      } else {
        candidate = nil
      }
    } else if let lastCommittedSequenceNumber {
      candidate = liveFrameRing.latestFrame(after: lastCommittedSequenceNumber)
    } else {
      candidate = liveFrameRing.latest
    }

    if let candidate, !autoScrollController.isFrameEligible(
      capturedAt: candidate.capturedAt,
      generation: sessionGeneration
    ), autoScrollController.activeStep != nil {
      autoScrollController.noteRejectedStaleFrame()
      sessionMetrics.recordAutoScrollRejectedStaleFrame()
      return nil
    }

    return candidate
  }

  private func fallbackViewportHeightPixels() -> Int {
    let points = selectedRect?.height ?? 600
    return max(1, Int((points * max(captureScaleFactor, 1)).rounded()))
  }

  private func evaluateManualScheduling(at now: TimeInterval) {
    guard useTimelineFrameSelection else { return }
    guard let sessionModel, sessionModel.phase == .capturing else { return }
    guard !sessionModel.isAutoScrolling, !autoScrollController.suppressesManualCommitLoop else { return }
    guard manualScrollEngine.hasLockedAnchor else { return }
    guard !isRefreshingPreview else { return }

    if manualScrollEngine.hasMixedDirections {
      cancelManualDeadline()
      sessionModel.runtimeState = .paused
      sessionModel.setStatus(
        L10n.ScrollingCaptureStatus.mixedDirectionsDetected,
        guidance: .keepOneDirection
      )
      updatePreviewTruthState()
      return
    }

    let action = manualScrollEngine.nextAction(
      now: now,
      ringFrames: liveFrameRing.candidateMetadata(),
      scaleFactor: captureScaleFactor,
      fallbackViewportHeightPixels: fallbackViewportHeightPixels(),
      hasLiveStream: liveFrameSource != nil && sessionModel.isUsingLivePreview
    )

    switch action {
    case .idle:
      cancelManualDeadline()
    case .scheduleDeadline(let delay):
      scheduleManualDeadline(after: delay)
    case .commit(let plan):
      cancelManualDeadline()
      scheduleCommitRefresh(
        reason: plan.reason,
        expectedSignedDeltaPixelsOverride: plan.expectedSignedDeltaPixels,
        commitPlan: plan
      )
    }
  }

  private func scheduleManualDeadline(after delaySeconds: TimeInterval) {
    let generation = sessionGeneration
    manualDeadlineToken += 1
    let token = manualDeadlineToken
    manualDeadlineTask?.cancel()
    let clampedDelay = max(0.01, min(delaySeconds, 1.0))
    let delayNs = UInt64((clampedDelay * 1_000_000_000).rounded())
    manualDeadlineTask = Task { @MainActor [weak self] in
      try? await Task.sleep(nanoseconds: delayNs)
      guard !Task.isCancelled, let self else { return }
      guard self.sessionGeneration == generation, self.manualDeadlineToken == token else { return }
      self.manualDeadlineTask = nil
      let now = ProcessInfo.processInfo.systemUptime
      self.manualScrollEngine.markDeadlineFired(at: now)
      self.evaluateManualScheduling(at: now)
    }
  }

  private func cancelManualDeadline() {
    manualDeadlineToken += 1
    manualDeadlineTask?.cancel()
    manualDeadlineTask = nil
  }

  private func captureSettledFinalEvidence(
    generation: Int,
    residualExpectedDeltaPixels: Int?
  ) async -> ScrollingCaptureSettledFrameEvidence? {
    let lastInputAt = [manualScrollEngine.lastPhysicalScrollAt, lastScrollEventTime].compactMap { $0 }.max()
    return await ScrollingCaptureFinalFrameVerifier.verifySettled(
      maxAttempts: 4,
      quietInterval: ScrollingCaptureFrameStability.quietInterval,
      sample: { [weak self] attempt in
        guard let self, !Task.isCancelled, self.sessionGeneration == generation else { return nil }
        // On attempt 0, if a fresh stream frame already arrived after the last input, use it;
        // subsequent attempts compare against a newly delivered stream frame or a fresh still.
        if attempt == 0,
           let streamFrame = self.liveFrameRing.latest,
           lastInputAt.map({ streamFrame.capturedAt > $0 }) ?? true {
          return ScrollingCaptureFinalFrameVerifier.Observation(
            image: streamFrame.image,
            capturedAt: streamFrame.capturedAt
          )
        }
        let sampledAt = ProcessInfo.processInfo.systemUptime
        guard let still = try? await self.capturePreparedAreaForSession() else { return nil }
        guard !Task.isCancelled, self.sessionGeneration == generation else { return nil }
        return ScrollingCaptureFinalFrameVerifier.Observation(
          image: still,
          capturedAt: sampledAt
        )
      },
      sleep: { seconds in
        let ns = UInt64((max(0.01, seconds) * 1_000_000_000).rounded())
        try? await Task.sleep(nanoseconds: ns)
      },
      residualExpectedDeltaPixels: residualExpectedDeltaPixels
    )
  }

  private func normalizeCommitFrame(
    _ image: CGImage,
    context: ScreenCaptureManager.PreparedAreaCaptureContext
  ) -> CGImage? {
    ScrollingCaptureCommitFrameNormalizer.normalize(
      image,
      logicalSize: context.logicalCropSize,
      sourceScaleFactor: context.scaleFactor,
      minimumOutputScaleFactor: context.minimumOutputScaleFactor,
      colorSpaceName: context.configuration.colorSpaceName
    )
  }

  private func startLiveRefreshLoopIfNeeded() {
    guard pendingRefreshTask == nil else { return }

    pendingRefreshTask = Task { @MainActor [weak self] in
      guard let self else { return }
      defer { self.pendingRefreshTask = nil }

      while !Task.isCancelled {
        try? await Task.sleep(nanoseconds: self.liveRefreshIntervalNanoseconds)
        if Task.isCancelled { return }
        guard let sessionModel = self.sessionModel, sessionModel.phase == .capturing else { return }

        let now = ProcessInfo.processInfo.systemUptime
        let idleDuration = self.lastScrollEventTime.map { now - $0 } ?? .greatestFiniteMagnitude
        let pendingDistance = abs(self.pendingScrollDistancePoints)
        let hasPendingMotion = pendingDistance > 2
        let hasEnoughSettledMotion = pendingDistance >= self.minimumPendingScrollPoints()
          && idleDuration >= self.scrollSettleDelay()
        let shouldRefresh = hasPendingMotion
          && (hasEnoughSettledMotion || pendingDistance >= self.forcedRefreshScrollPoints())
          && self.canStartRefresh(at: now)

        if shouldRefresh {
          self.scheduleCommitRefresh(reason: "Live stitched preview")
          return
        }

        if idleDuration >= self.scrollIdleTimeout {
          if hasPendingMotion && self.canStartRefresh(at: now) {
            self.scheduleCommitRefresh(reason: "Latest visible frame")
          }
          return
        }
      }
    }
  }

  private func canStartRefresh(at now: TimeInterval) -> Bool {
    guard !isRefreshingPreview else { return false }
    guard let lastRefreshTime else { return true }
    return now - lastRefreshTime >= minimumRefreshSpacing()
  }

  private func waitForPendingPreviewRefresh() async {
    await commitScheduler?.waitForIdle()
    while isRefreshingPreview {
      try? await Task.sleep(nanoseconds: 20_000_000)
    }
  }

  private func startLivePreviewIfPossible(generation: Int) async {
    guard generation == sessionGeneration, let sessionModel else { return }
    guard sessionModel.phase == .capturing else { return }

    let frameSource = liveFrameSource ?? ScrollingCaptureFrameSource()
    do {
      let context = try await ensurePreparedCaptureContext()
      guard generation == sessionGeneration, !Task.isCancelled, self.sessionModel?.phase == .capturing else {
        frameSource.stop()
        return
      }
      liveFrameSource = frameSource

      try await frameSource.start(
        with: context,
        session: generation,
        frameHandler: { [weak self] frame in
          guard let self, self.sessionGeneration == generation else { return }
          self.publishLivePreviewFrame(frame)
        },
        failureHandler: { [weak self] errorDescription in
          guard let self, self.sessionGeneration == generation else { return }
          self.handleLivePreviewFailure(errorDescription)
        }
      )
      guard generation == sessionGeneration, !Task.isCancelled, let sessionModel = self.sessionModel else {
        frameSource.stop()
        if liveFrameSource === frameSource {
          liveFrameSource = nil
        }
        return
      }
      sessionMetrics.recordLivePreviewStart(success: true)
      if sessionModel.previewImage == nil {
        sessionModel.livePreviewImage = nil
      }
      sessionModel.isUsingLivePreview = true
      sessionModel.runtimeState = .streaming
      if sessionModel.previewImage == nil {
        sessionModel.setPreviewCaption(L10n.ScrollingCapture.captionLivePreviewRunning)
      }
      updatePreviewTruthState()
      logScrollingCaptureDebug(
        "live-stream-started",
        context: [
          "sourceRect": "\(Int(context.sourceRect.width))x\(Int(context.sourceRect.height))",
          "outputSize": "\(context.outputWidth)x\(context.outputHeight)",
          "streamScale": Self.formattedDebugDouble(Double(context.scaleFactor)),
          "commitScale": Self.formattedDebugDouble(Double(captureScaleFactor)),
          "ringFrames": "\(liveFrameRing.frames.count)"
        ]
      )
    } catch {
      // Release stream resources immediately and switch straight to still fallback.
      frameSource.stop()
      if liveFrameSource === frameSource {
        liveFrameSource = nil
      }
      guard generation == sessionGeneration, let sessionModel = self.sessionModel else { return }
      sessionMetrics.recordLivePreviewStart(success: false)
      sessionMetrics.recordLivePreviewFallbackActivation()
      sessionModel.isUsingLivePreview = false
      updatePreviewTruthState()
      evaluateManualScheduling(at: ProcessInfo.processInfo.systemUptime)
      logScrollingCaptureDebug(
        "live-stream-fallback",
        context: ["error": error.localizedDescription]
      )
      DiagnosticLogger.shared.log(
        .warning,
        .capture,
        "Scrolling capture live preview fallback to stitched preview",
        context: ["error": error.localizedDescription]
      )
    }
  }

  private func stopLivePreviewIfNeeded(clearImage: Bool = true) {
    liveFrameSource?.stop()
    liveFrameSource = nil
    liveFrameRing.reset()
    lastLivePreviewPublishedAt = nil
    if clearImage {
      sessionModel?.livePreviewImage = nil
    }
    sessionModel?.isUsingLivePreview = false
    updatePreviewTruthState()
  }

  private func publishLivePreviewFrame(_ frame: ScrollingCaptureFrame) {
    guard let sessionModel, sessionModel.phase == .capturing else { return }

    let publishStartedAt = ProcessInfo.processInfo.systemUptime
    ScrollingCaptureSignpost.event(
      "Frame delivered to coordinator", session: sessionGeneration,
      frame: frame.sequenceNumber, sourceTime: frame.capturedAt
    )
    let observedFrame = liveFrameRing.append(frame)
    livePreviewFrameSequence = observedFrame.sequenceNumber
    // Show raw live viewport only before the first stitched frame locks; once a
    // committed preview exists, keep it steady and surface stream motion via the
    // lightweight activity indicator so raw/stitched frames never flicker.
    sessionModel.applyInitialLiveViewport(observedFrame.image)
    sessionModel.isUsingLivePreview = true
    if !(commitScheduler?.isRunning ?? false), sessionModel.runtimeState != .paused {
      sessionModel.runtimeState = .previewing
    }
    lastLivePreviewPublishedAt = observedFrame.capturedAt
    let publishDurationMs = Self.elapsedMilliseconds(since: publishStartedAt)
    sessionMetrics.recordLivePreviewFramePublished(
      at: observedFrame.capturedAt,
      publishDurationMs: publishDurationMs
    )
    updatePreviewTruthState()
    evaluateManualScheduling(at: ProcessInfo.processInfo.systemUptime)
    if shouldLogLiveFrameSample(observedFrame) {
      logScrollingCaptureDebug(
        "live-frame-sample",
        context: [
          "sequence": "\(observedFrame.sequenceNumber)",
          "imageSize": imageSizeString(observedFrame.image),
          "ringFrames": "\(liveFrameRing.frames.count)",
          "lastCommittedSequence": optionalString(liveFrameRing.lastCommittedSequenceNumber),
          "publishMs": "\(publishDurationMs)",
          "previewTruth": previewTruthStateName(sessionModel.previewTruthState),
          "activePreview": sessionModel.previewImage == nil ? "live" : "stitched"
        ]
      )
    }
  }

  private func handleLivePreviewFailure(_ errorDescription: String) {
    if let stats = liveFrameSource?.statsSnapshot() {
      sessionMetrics.recordStreamStats(stats)
    }
    sessionMetrics.recordLivePreviewFailure()
    DiagnosticLogger.shared.log(
      .warning,
      .capture,
      "Scrolling capture live preview stream stopped",
      context: ["error": errorDescription]
    )
    stopLivePreviewIfNeeded(clearImage: false)
    sessionModel?.runtimeState = .paused
    updatePreviewTruthState()
    evaluateManualScheduling(at: ProcessInfo.processInfo.systemUptime)
  }

  private func normalizedExpectedDeltaPixels(from rawValue: Int) -> Int {
    guard rawValue != 0 else { return 0 }

    let sign = rawValue > 0 ? 1 : -1
    let magnitude = abs(rawValue)
    guard let lastAcceptedDeltaPixels, lastAcceptedDeltaPixels > 0 else {
      return sign * min(max(16, magnitude), 1_600)
    }

    let blendedMagnitude = Int(round(Double(magnitude + lastAcceptedDeltaPixels) / 2.0))
    let lowerBound = max(16, Int(Double(lastAcceptedDeltaPixels) * 0.55))
    let upperBound = max(lowerBound + 28, Int(Double(lastAcceptedDeltaPixels) * 1.85))
    let clampedMagnitude = min(max(lowerBound, blendedMagnitude), upperBound)
    return sign * clampedMagnitude
  }

  private func stitchCapturedImage(
    generation: Int,
    _ capturedImage: CGImage,
    expectedSignedDeltaPixels: Int?,
    allowsSettledPartialStep: Bool,
    traceContext: ScrollingCaptureSignpost.Context
  ) async -> ScrollingCaptureStitcherStore.ProcessOutcome {
    let maxOutputHeight = maxOutputHeight
    let requiresExpectedTravel = autoScrollController.activeStep != nil && unlockedManualTravelPixels != 0

    return await stitcherStore.processFrame(
      generation: generation,
      image: capturedImage,
      maxOutputHeight: maxOutputHeight,
      expectedSignedDeltaPixels: expectedSignedDeltaPixels,
      allowsSettledPartialStep: allowsSettledPartialStep,
      requiresExpectedTravel: requiresExpectedTravel,
      traceContext: traceContext
    )
  }

  private func submitPreviewSnapshot(
    _ snapshot: ScrollingCapturePreviewSnapshot,
    generation: Int,
    step: Int,
    frameSequence: Int
  ) {
    let request = ScrollingCapturePreviewRequest(
      sessionGeneration: generation,
      outputRevision: snapshot.outputRevision,
      step: step,
      frameSequence: frameSequence,
      maxPixelWidth: Int((ScrollingCapturePreviewLayout.previewWidth * previewRenderScale).rounded()),
      maxPixelHeight: Int((ScrollingCapturePreviewLayout.maxPreviewHeight * previewRenderScale).rounded()),
      snapshot: snapshot
    )
    previewPipeline.submit(request)
  }

  private func handleRenderedPreviewResult(_ result: ScrollingCapturePreviewResult) {
    guard result.sessionGeneration == sessionGeneration, let sessionModel else { return }
    guard sessionModel.applyPreviewImage(result.image, revision: result.outputRevision) else { return }
    ScrollingCaptureSignpost.event(
      "Preview model updated",
      session: result.sessionGeneration,
      step: result.step,
      frame: result.frameSequence,
      revision: result.outputRevision
    )
    updatePreviewTruthState()
  }

  private func minimumRefreshSpacing() -> TimeInterval {
    lastAcceptedDeltaPixels == nil ? defaultMinimumRefreshSpacing : fastMinimumRefreshSpacing
  }

  private func scrollSettleDelay() -> TimeInterval {
    lastAcceptedDeltaPixels == nil ? defaultScrollSettleDelay : fastScrollSettleDelay
  }

  private func minimumPendingScrollPoints() -> CGFloat {
    lastAcceptedDeltaPixels == nil ? defaultMinimumPendingScrollPoints : fastMinimumPendingScrollPoints
  }

  private func forcedRefreshScrollPoints() -> CGFloat {
    guard let lastAcceptedDeltaPixels, lastAcceptedDeltaPixels > 0 else {
      return defaultForcedRefreshScrollPoints
    }

    let estimatedPoints = CGFloat(lastAcceptedDeltaPixels) / max(captureScaleFactor, 1)
    let adaptivePoints = estimatedPoints * 0.42
    return min(defaultForcedRefreshScrollPoints, max(fastForcedRefreshScrollPoints, adaptivePoints))
  }

  private func scaleFactor(for rect: CGRect) -> CGFloat {
    let screen = NSScreen.screens.first(where: { $0.frame.intersects(rect) }) ?? NSScreen.main
    return max(screen?.backingScaleFactor ?? 1, 1)
  }

  private func previewRuntimeState() -> ScrollingCaptureRuntimeState {
    guard let sessionModel, sessionModel.phase == .capturing else { return .ready }
    if sessionModel.isUsingLivePreview, sessionModel.livePreviewImage != nil {
      return .previewing
    }
    return .streaming
  }

  private func performScheduledCommit(_ request: ScrollingCaptureCommitScheduler.Request) async {
    guard sessionModel?.phase == .capturing else { return }
    let update = await refreshPreview(
      reason: request.reason,
      expectedSignedDeltaPixelsOverride: request.expectedSignedDeltaPixels,
      commitPlan: request.commitPlan
    )
    lastScheduledCommitSequenceNumber = request.sequenceNumber
    lastScheduledCommitUpdate = update
    updatePreviewTruthState()
  }

  private func makeCommitScheduler() -> ScrollingCaptureCommitScheduler {
    ScrollingCaptureCommitScheduler(
      onRequestCoalesced: { [weak self] in
        self?.sessionMetrics.recordCommitCoalesced()
      },
      operation: { [weak self] request in
        guard let self else { return }
        await self.performScheduledCommit(request)
      }
    )
  }

  @discardableResult
  private func scheduleCommitRefresh(
    reason: String,
    expectedSignedDeltaPixelsOverride: Int? = nil,
    commitPlan: ScrollingCaptureCommitPlan? = nil
  ) -> ScrollingCaptureCommitScheduler.Request? {
    guard let sessionModel, sessionModel.phase == .capturing else { return nil }
    sessionMetrics.recordCommitScheduled()
    let request = commitScheduler?.schedule(
      reason: reason,
      expectedSignedDeltaPixels: expectedSignedDeltaPixelsOverride,
      commitPlan: commitPlan
    )
    updatePreviewTruthState()
    return request
  }

  private func scheduleCommitRefreshAndWait(
    reason: String,
    expectedSignedDeltaPixelsOverride: Int? = nil
  ) async -> ScrollingCaptureStitchUpdate? {
    guard let commitScheduler else {
      return await refreshPreview(
        reason: reason,
        expectedSignedDeltaPixelsOverride: expectedSignedDeltaPixelsOverride
      )
    }

    guard let request = scheduleCommitRefresh(
      reason: reason,
      expectedSignedDeltaPixelsOverride: expectedSignedDeltaPixelsOverride
    ) else {
      return nil
    }

    await commitScheduler.waitForIdle()
    guard lastScheduledCommitSequenceNumber >= request.sequenceNumber else { return nil }
    return lastScheduledCommitUpdate
  }

  private func beginFinalizing() {
    guard let sessionModel else { return }

    pendingRefreshTask?.cancel()
    pendingRefreshTask = nil
    truthSettleTask?.cancel()
    truthSettleTask = nil
    sessionModel.setPhase(.finalizing)
    sessionModel.runtimeState = .finalizing
    sessionModel.setStatus(
      L10n.ScrollingCaptureStatus.finalizingCurrentCapture,
      guidance: .lockingCurrentCapture
    )
    sessionModel.setPreviewCaption(L10n.ScrollingCapture.captionFinalizingStitchedResult)
    sessionMetrics.recordFinalizingStarted(at: ProcessInfo.processInfo.systemUptime)
    updatePreviewTruthState()
  }

  private func installSessionKeyMonitorsIfNeeded() {
    guard localSessionKeyMonitor == nil else { return }

    localSessionKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
      guard event.keyCode == 53 else { return event }
      guard let self else { return event }
      return self.handleSessionEscapeKey() ? nil : event
    }

    globalSessionKeyMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] event in
      guard event.keyCode == 53 else { return }
      DispatchQueue.main.async {
        _ = self?.handleSessionEscapeKey()
      }
    }
  }

  private func removeSessionKeyMonitors() {
    if let localSessionKeyMonitor {
      NSEvent.removeMonitor(localSessionKeyMonitor)
      self.localSessionKeyMonitor = nil
    }

    if let globalSessionKeyMonitor {
      NSEvent.removeMonitor(globalSessionKeyMonitor)
      self.globalSessionKeyMonitor = nil
    }
  }

  @discardableResult
  private func handleSessionEscapeKey() -> Bool {
    guard let sessionModel else { return false }

    switch sessionModel.phase {
    case .ready:
      sessionMetrics.recordPreStartEscapeCancel()
      cancel()
      return true
    case .finalizing, .saving:
      sessionMetrics.recordFinalizingBlockedInput()
      return true
    case .capturing:
      return false
    }
  }

  private func recordCommittedObservation(for outcome: ScrollingCaptureStitchOutcome) {
    switch outcome {
    case .initialized, .appended, .ignoredNoMovement:
      lastCommittedObservationAt = ProcessInfo.processInfo.systemUptime
    case .ignoredAlignmentFailed, .reachedHeightLimit:
      break
    }
  }

  private func finalizingPreviewCaption(for update: ScrollingCaptureStitchUpdate) -> String {
    switch update.outcome {
    case .initialized:
      return L10n.ScrollingCapture.finalizingFramesLocked(update.acceptedFrameCount)
    case .ignoredNoMovement:
      return update.likelyReachedBoundary
        ? L10n.ScrollingCapture.captionFinalizingCurrentResultNoNewContent
        : L10n.ScrollingCapture.finalizingFramesLocked(update.acceptedFrameCount)
    case .appended(let deltaY):
      return L10n.ScrollingCapture.finalFrameLocked(update.acceptedFrameCount, deltaY)
    case .ignoredAlignmentFailed:
      return L10n.ScrollingCapture.captionFinalizingCurrentResultLastFrameSkipped
    case .reachedHeightLimit:
      return L10n.ScrollingCapture.framesStitchedHeightLimitReached(update.acceptedFrameCount)
    }
  }

  private func finalizingStatusText(for update: ScrollingCaptureStitchUpdate) -> String {
    switch update.outcome {
    case .initialized, .appended:
      return L10n.ScrollingCaptureStatus.finalizingFrames(update.acceptedFrameCount)
    case .ignoredNoMovement:
      return update.likelyReachedBoundary
        ? L10n.ScrollingCaptureStatus.finalizingNoNewContent
        : L10n.ScrollingCaptureStatus.finalizingFrames(update.acceptedFrameCount)
    case .ignoredAlignmentFailed:
      return L10n.ScrollingCaptureStatus.finalizingCouldntAlignLastFrame
    case .reachedHeightLimit:
      return L10n.ScrollingCaptureStatus.finalizingHeightLimitReached
    }
  }

  private func finalizingGuidanceKind(for update: ScrollingCaptureStitchUpdate) -> ScrollingCaptureSelectionGuidanceKind {
    switch update.outcome {
    case .reachedHeightLimit:
      return .savingCurrentResult
    case .initialized, .appended, .ignoredNoMovement, .ignoredAlignmentFailed:
      return .lockingCurrentCapture
    }
  }

  private func updatePreviewTruthState() {
    guard let sessionModel else { return }

    let now = ProcessInfo.processInfo.systemUptime
    let schedulerPendingCount = commitScheduler?.activeRequestCount ?? 0
    let pendingCommitCount = max(schedulerPendingCount, isRefreshingPreview ? 1 : 0)
    sessionModel.pendingCommitCount = pendingCommitCount

    let previewLagMs: Int
    if let lastLivePreviewPublishedAt {
      if let lastCommittedObservationAt {
        previewLagMs = max(
          0,
          Int(((lastLivePreviewPublishedAt - lastCommittedObservationAt) * 1_000).rounded())
        )
      } else if sessionModel.isUsingLivePreview {
        previewLagMs = previewTruthLagToleranceMs + 1
      } else {
        previewLagMs = 0
      }
    } else {
      previewLagMs = 0
    }
    sessionModel.previewCommitLagMs = previewLagMs

    let isPreviewBehind = committedOutputRevision > sessionModel.previewRevision
    let hasUncommittedScroll = (useTimelineFrameSelection
      ? manualScrollEngine.hasUnconsumedMotion
      : abs(pendingScrollDistancePoints) > 2)
      || pendingCommitCount > 0
      || isPreviewBehind
    let hasRecentScrollActivity = lastScrollEventTime.map { now - $0 < previewTruthSettleHysteresisSeconds } ?? false
    let hasLiveMotionActivity = sessionModel.phase == .capturing
      && sessionModel.isUsingLivePreview
      && (hasUncommittedScroll || hasRecentScrollActivity)

    let previewTruthState: ScrollingCapturePreviewTruthState
    switch sessionModel.phase {
    case .ready:
      previewTruthState = .ready
    case .capturing:
      if sessionModel.runtimeState == .paused {
        if sessionModel.guidanceKind == .previewNeedsRecovery
          || sessionModel.livePreviewImage != nil
          || sessionModel.isUsingLivePreview
        {
          previewTruthState = .pausedRecovery
        } else if sessionModel.previewImage != nil || sessionModel.acceptedFrameCount > 0 {
          previewTruthState = .committedOnly
        } else {
          previewTruthState = .pausedRecovery
        }
      } else if sessionModel.previewImage != nil || committedOutputRevision > 0 {
        let shouldShowSyncing = hasUncommittedScroll || hasRecentScrollActivity
        previewTruthState = shouldShowSyncing ? .liveAhead : .committedOnly
        if shouldShowSyncing && !hasUncommittedScroll && hasRecentScrollActivity {
          scheduleTruthSettleRecheck(for: sessionGeneration)
        }
      } else if sessionModel.isUsingLivePreview, sessionModel.livePreviewImage != nil {
        let hasCommittedTruth = lastCommittedObservationAt != nil || sessionModel.acceptedFrameCount > 0
        let isLiveAhead = !hasCommittedTruth || previewLagMs > previewTruthLagToleranceMs
        previewTruthState = isLiveAhead ? .liveAhead : .liveSynced
      } else {
        previewTruthState = .ready
      }
    case .finalizing:
      previewTruthState = .finalizing
    case .saving:
      previewTruthState = .saving
    }

    sessionModel.setLiveActivityActive(hasLiveMotionActivity)
    sessionModel.setPreviewTruthState(previewTruthState)

    // Surface recovery guidance during prolonged sync lag without clearing preview or shifting controls.
    if
      sessionModel.phase == .capturing,
      !sessionModel.isAutoScrolling,
      previewTruthState == .liveAhead,
      hasUncommittedScroll,
      previewLagMs >= prolongedSyncLagThresholdMs,
      sessionModel.guidanceKind != .slowDown,
      sessionModel.guidanceKind != .previewNeedsRecovery
    {
      sessionModel.setStatus(
        L10n.ScrollingCaptureStatus.couldntAlignFrame,
        guidance: .keepSteadierPace
      )
    }

    if previewTruthState == .liveAhead {
      sessionMetrics.recordPreviewTruthLiveAhead(lagMs: previewLagMs)
    }
  }

  private func scheduleTruthSettleRecheck(for generation: Int) {
    truthSettleTask?.cancel()
    let delayNs = UInt64((previewTruthSettleHysteresisSeconds + 0.02) * 1_000_000_000)
    truthSettleTask = Task { @MainActor [weak self] in
      try? await Task.sleep(nanoseconds: delayNs)
      guard !Task.isCancelled, let self, self.sessionGeneration == generation else { return }
      self.truthSettleTask = nil
      self.updatePreviewTruthState()
    }
  }

  private func logScrollingCaptureCommitFrameSelected(_ commitFrame: CommitFrame) {
    ScrollingCaptureSignpost.event(
      commitFrame.source == .stream ? "Stream frame selected" : "Still selected",
      session: sessionGeneration, step: autoScrollController.activeStep == nil ? 0 : autoScrollController.stepCount,
      frame: commitFrame.sequenceNumber ?? 0, revision: sessionModel?.acceptedFrameCount ?? 0
    )
    logScrollingCaptureDebug(
      "commit-frame-selected",
      context: [
        "source": commitFrameSourceName(commitFrame.source),
        "sequence": optionalString(commitFrame.sequenceNumber),
        "lastCommittedSequence": optionalString(liveFrameRing.lastCommittedSequenceNumber),
        "ringFrames": "\(liveFrameRing.frames.count)",
        "frameAgeMs": optionalString(commitFrame.frameAgeMs),
        "duplicate": String(commitFrame.isDuplicateFrame),
        "inputSize": imageSizeString(commitFrame.image)
      ]
    )
  }

  /// Whether a commit moved the stitcher on to a new last frame.
  private static func advancedCapture(_ update: ScrollingCaptureStitchUpdate?) -> Bool {
    switch update?.outcome {
    case .appended, .reachedHeightLimit, .initialized:
      return true
    case .ignoredNoMovement, .ignoredAlignmentFailed, nil:
      return false
    }
  }

  /// Writes the two frames that would not align, so a capture that stalls on a
  /// real page can be worked on afterwards. The frames are raw screen content,
  /// so this needs a hidden developer switch on top of diagnostics, and it is
  /// bounded so a long session cannot fill the log folder.
  private func dumpUnalignedFrames(
    commitFrame: CommitFrame,
    update: ScrollingCaptureStitchUpdate
  ) -> String? {
    guard
      DiagnosticLogger.shared.isEnabled,
      UserDefaults.standard.bool(forKey: PreferencesKeys.diagnosticsDumpUnalignedScrollingFrames),
      unalignedFrameDumpCount < 3,
      committedOutputRevision > 0
    else { return nil }

    let generation = sessionGeneration
    let directory = DiagnosticLogger.shared.unalignedScrollingFramesDirectoryURL
    let stamp = Self.unalignedFrameStampFormatter.string(from: Date())
    let base = "\(stamp)-g\(generation)-f\(update.acceptedFrameCount)"
    let current = commitFrame.image
    unalignedFrameDumpCount += 1

    // The stitcher is confined to the processing queue, and encoding two
    // full-resolution PNGs is slow enough to stall the session UI, so neither
    // happens here.
    stitcherStore.lastAcceptedImage(generation: generation) { previous in
      guard let previous else { return }
      DispatchQueue.global(qos: .utility).async {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        Self.write(image: previous, to: directory.appendingPathComponent("\(base)-previous.png"))
        Self.write(image: current, to: directory.appendingPathComponent("\(base)-current.png"))
      }
    }
    return base
  }

  @discardableResult
  private nonisolated static func write(image: CGImage, to url: URL) -> Bool {
    guard
      let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)
    else {
      return false
    }
    CGImageDestinationAddImage(destination, image, nil)
    return CGImageDestinationFinalize(destination)
  }

  private static let unalignedFrameStampFormatter: DateFormatter = {
    let formatter = DateFormatter()
    formatter.dateFormat = "HHmmss"
    return formatter
  }()

  private func logScrollingCaptureStitchUpdate(
    reason: String,
    expectedSignedDeltaPixels: Int?,
    shouldRenderMergedImage: Bool,
    commitFrame: CommitFrame,
    update: ScrollingCaptureStitchUpdate,
    captureDurationMs: Int,
    stitchDurationMs: Int,
    previewPublishDurationMs: Int,
    totalDurationMs: Int
  ) {
    var context: [String: String] = [
      "reason": reason,
      "source": commitFrameSourceName(commitFrame.source),
      "sequence": optionalString(commitFrame.sequenceNumber),
      "frameAgeMs": optionalString(commitFrame.frameAgeMs),
      "duplicate": String(commitFrame.isDuplicateFrame),
      "inputSize": imageSizeString(commitFrame.image),
      "expectedDeltaPx": optionalString(expectedSignedDeltaPixels),
      "outcome": stitchOutcomeName(update.outcome),
      "safety": stitchSafetyName(update.safety),
      "acceptedFrames": "\(update.acceptedFrameCount)",
      "outputHeightPx": "\(update.outputHeight)",
      "matchFailures": "\(update.matchFailureCount)",
      "mergeDirection": mergeDirectionName(update.mergeDirection),
      "likelyBoundary": String(update.likelyReachedBoundary),
      "captureMs": "\(captureDurationMs)",
      "stitchMs": "\(stitchDurationMs)",
      "previewPublishMs": "\(previewPublishDurationMs)",
      "totalMs": "\(totalDurationMs)",
      "renderMergedFullImage": String(shouldRenderMergedImage),
      "ringFrames": "\(liveFrameRing.frames.count)",
      "lastCommittedSequence": optionalString(liveFrameRing.lastCommittedSequenceNumber)
    ]

    addOutcomeDetails(update.outcome, to: &context)

    if
      case .ignoredAlignmentFailed = update.outcome,
      update.matchFailureCount >= 2,
      let dumped = dumpUnalignedFrames(commitFrame: commitFrame, update: update)
    {
      context["framesDumped"] = dumped
    }

    if sessionModel?.isAutoScrolling == true {
      context["autoScrollPhase"] = autoScrollPhaseName(autoScrollController.phase)
      context["autoScrollStep"] = autoScrollController.activeStep?.id.uuidString ?? "none"
      if let lastSyntheticEventAt = autoScrollController.activeStep?.lastSyntheticEventAt {
        context["lastSyntheticEventAgeMs"] = "\(max(0, Int(((ProcessInfo.processInfo.systemUptime - lastSyntheticEventAt) * 1_000).rounded())))"
      } else {
        context["lastSyntheticEventAgeMs"] = "none"
      }
      context["postEventFrames"] = "\(autoScrollController.activeStep?.postEventFrameCount ?? 0)"
    }

    if let alignmentDebug = update.alignmentDebug {
      context["alignmentPath"] = alignmentDebug.path.rawValue
      context["confidence"] = Self.formattedDebugDouble(alignmentDebug.confidence)
      context["pixelScore"] = optionalString(alignmentDebug.pixelScore)
      context["totalScore"] = optionalString(alignmentDebug.totalScore)
      context["appendDeltaY"] = optionalString(alignmentDebug.appendDeltaY)
      context["usedVisionEstimate"] = String(alignmentDebug.usedVisionEstimate)
      context["visionAgreementCount"] = "\(alignmentDebug.visionAgreementCount)"

      if let expectedSignedDeltaPixels, let appendDeltaY = alignmentDebug.appendDeltaY {
        context["deltaMagnitudeErrorPx"] = "\(abs(abs(expectedSignedDeltaPixels) - appendDeltaY))"
      }
    } else {
      context["alignmentPath"] = "none"
    }

    logScrollingCaptureDebug("stitch-update", context: context)
  }

  private func logScrollingCaptureRefreshFailure(
    reason: String,
    stage: String,
    captureDurationMs: Int,
    stitchDurationMs: Int,
    totalDurationMs: Int,
    commitFrame: CommitFrame? = nil,
    errorDescription: String? = nil
  ) {
    var context: [String: String] = [
      "reason": reason,
      "stage": stage,
      "captureMs": "\(captureDurationMs)",
      "stitchMs": "\(stitchDurationMs)",
      "totalMs": "\(totalDurationMs)",
      "ringFrames": "\(liveFrameRing.frames.count)",
      "lastCommittedSequence": optionalString(liveFrameRing.lastCommittedSequenceNumber)
    ]

    if let commitFrame {
      context["source"] = commitFrameSourceName(commitFrame.source)
      context["sequence"] = optionalString(commitFrame.sequenceNumber)
      context["frameAgeMs"] = optionalString(commitFrame.frameAgeMs)
      context["inputSize"] = imageSizeString(commitFrame.image)
    }

    if let errorDescription {
      context["error"] = errorDescription
    }

    logScrollingCaptureDebug("refresh-failure", context: context)
  }

  private func logScrollingCaptureDebug(_ event: String, context: [String: String]) {
    var context = context
    context["generation"] = "\(sessionGeneration)"
    DiagnosticLogger.shared.log(
      .debug,
      .capture,
      "ScrollingCaptureDebug \(event)",
      context: context
    )
  }

  private func shouldLogLiveFrameSample(_ frame: ScrollingCaptureFrame) -> Bool {
    frame.sequenceNumber == 1 || frame.sequenceNumber % liveFrameDebugSampleInterval == 0
  }

  private func flushSessionMetricsIfNeeded(reason: String) {
    guard !didFlushSessionMetrics else { return }
    guard sessionMetrics.hadActivity else { return }

    didFlushSessionMetrics = true
    logScrollingCaptureDebug(
      "session-summary",
      context: sessionMetrics.summaryContext(reason: reason)
    )
    DiagnosticLogger.shared.log(
      .info,
      .capture,
      "Scrolling capture session metrics",
      context: sessionMetrics.summaryContext(reason: reason)
    )
  }

  private static func elapsedMilliseconds(since startedAt: TimeInterval) -> Int {
    Int(((ProcessInfo.processInfo.systemUptime - startedAt) * 1_000).rounded())
  }

  private func commitFrameSourceName(_ source: ScrollingCaptureCommitFrameSource) -> String {
    switch source {
    case .stream:
      return "stream"
    case .stillFallback:
      return "still-fallback"
    }
  }

  private func stitchOutcomeName(_ outcome: ScrollingCaptureStitchOutcome) -> String {
    switch outcome {
    case .initialized:
      return "initialized"
    case .appended:
      return "appended"
    case .ignoredNoMovement:
      return "ignored-no-movement"
    case .ignoredAlignmentFailed:
      return "ignored-alignment-failed"
    case .reachedHeightLimit:
      return "reached-height-limit"
    }
  }

  private func addOutcomeDetails(
    _ outcome: ScrollingCaptureStitchOutcome,
    to context: inout [String: String]
  ) {
    if case .appended(let deltaY) = outcome {
      context["outcomeDeltaY"] = "\(deltaY)"
    }
  }

  private func stitchSafetyName(_ safety: ScrollingCaptureStitchSafety) -> String {
    switch safety {
    case .confirmed:
      return "confirmed"
    case .tentative(let reason):
      return "tentative:\(reason)"
    case .unsafe(let reason):
      return "unsafe:\(reason)"
    }
  }

  private func mergeDirectionName(_ direction: ScrollingCaptureMergeDirection) -> String {
    switch direction {
    case .unresolved:
      return "unresolved"
    case .appendFromBottom:
      return "append-from-bottom"
    case .appendFromTop:
      return "append-from-top"
    }
  }

  private func autoScrollPhaseName(_ phase: ScrollingCaptureAutoScrollPhase) -> String {
    switch phase {
    case .idle:
      return "idle"
    case .emittingBoundedStep:
      return "emitting-bounded-step"
    case .waitingForSettle:
      return "waiting-for-settle"
    case .requestingCommit:
      return "requesting-commit"
    case .waitingForCommitResult:
      return "waiting-for-commit-result"
    case .decidingNextAction:
      return "deciding-next-action"
    }
  }

  private func previewTruthStateName(_ state: ScrollingCapturePreviewTruthState) -> String {
    switch state {
    case .ready:
      return "ready"
    case .committedOnly:
      return "committed-only"
    case .liveSynced:
      return "live-synced"
    case .liveAhead:
      return "live-ahead"
    case .pausedRecovery:
      return "paused-recovery"
    case .finalizing:
      return "finalizing"
    case .saving:
      return "saving"
    }
  }

  private func imageSizeString(_ image: CGImage) -> String {
    "\(image.width)x\(image.height)"
  }

  private func optionalString(_ value: Int?) -> String {
    value.map(String.init) ?? "none"
  }

  private func optionalString(_ value: Double?) -> String {
    guard let value else { return "none" }
    return Self.formattedDebugDouble(value)
  }

  private static func formattedDebugDouble(_ value: Double) -> String {
    String(format: "%.3f", value)
  }
}

extension ScrollingCaptureCoordinator: RecordingRegionOverlayDelegate {
  func overlayDidRequestReselection(_ overlay: RecordingRegionOverlayWindow) {}

  func overlay(_ overlay: RecordingRegionOverlayWindow, didMoveRegionTo rect: CGRect) {
    guard let sessionModel, sessionModel.phase == .ready else { return }
    updateSelectedRect(rect, reprepareSession: false)
    sessionModel.setStatus(
      L10n.ScrollingCaptureStatus.releaseToLockUpdatedRegion,
      guidance: .releaseToLockArea
    )
  }

  func overlayDidFinishMoving(_ overlay: RecordingRegionOverlayWindow) {
    guard let sessionModel, sessionModel.phase == .ready else { return }
    refreshSelectionPreparation()
    sessionModel.setStatus(
      L10n.ScrollingCaptureStatus.regionUpdated,
      guidance: .areaUpdated
    )
  }

  func overlay(_ overlay: RecordingRegionOverlayWindow, didReselectWithRect rect: CGRect) {
    guard let sessionModel, sessionModel.phase == .ready else { return }
    updateSelectedRect(rect, reprepareSession: true)
    sessionModel.setStatus(
      L10n.ScrollingCaptureStatus.regionUpdated,
      guidance: .areaUpdated
    )
  }

  func overlay(_ overlay: RecordingRegionOverlayWindow, didResizeRegionTo rect: CGRect) {
    guard let sessionModel, sessionModel.phase == .ready else { return }
    updateSelectedRect(rect, reprepareSession: false)
    sessionModel.setStatus(
      L10n.ScrollingCaptureStatus.releaseToLockUpdatedRegion,
      guidance: .releaseToLockArea
    )
  }

  func overlayDidFinishResizing(_ overlay: RecordingRegionOverlayWindow) {
    guard let sessionModel, sessionModel.phase == .ready else { return }
    refreshSelectionPreparation()
    sessionModel.setStatus(
      L10n.ScrollingCaptureStatus.regionUpdated,
      guidance: .areaUpdated
    )
  }
}
