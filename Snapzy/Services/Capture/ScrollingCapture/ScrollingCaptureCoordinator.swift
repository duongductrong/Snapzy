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
  /// Explicit nonisolated deinit avoids back-deployed main-actor executor abort on macOS 13–15 (#668).
  nonisolated deinit {}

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
  private var axis: ScrollingCaptureAxis { sessionModel?.axis ?? .vertical }
  private var hudWindow: ScrollingCaptureHUDWindow?
  private var previewWindow: ScrollingCapturePreviewWindow?
  private var regionOverlayWindows: [RecordingRegionOverlayWindow] = []
  private var sessionModelObservation: AnyCancellable?
  private var committedOutputRevision = 0
  private var truthSettleTask: Task<Void, Never>?
  private var unalignedFrameDumpCount = 0
  private var useTimelineFrameSelection = true
  private var useConditionalVision = true
  private var useLegacyAutoScrollSettleDelay = false
  private var useContinuousAutoScroll = false
  private let manualScrollEngine = ScrollingCaptureManualScrollEngine()
  private let autoScrollSettleRunner = ScrollingCaptureAutoScrollSettleRunner()
  private let continuousAutoScrollEngine = ScrollingCaptureContinuousAutoScrollEngine()
  private var continuousInFlightCommitTask: Task<Void, Never>?
  private var lastUsableContentHeightPixels = 0
  private var autoScrollWakeupContinuation: CheckedContinuation<Void, Never>?
  private var autoScrollWakeupTimerTask: Task<Void, Never>?
  private var stopAutoScrollRequestedAt: TimeInterval?
  private var finalizationAutoScrollCarryoverPixels = 0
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
  private var localScrollMonitor: Any?
  private var scrollbarDrag = ScrollingCaptureScrollbarDrag()
  private let keyHandler = ScrollingCaptureKeyHandler()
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
  private var onImageReady: (@MainActor (CGImage, CGFloat) -> Void)?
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
    onImageReady: (@MainActor (CGImage, CGFloat) -> Void)? = nil,
    onSessionEnded: (@MainActor () -> Void)? = nil
  ) {
    cancel()
    sessionGeneration += 1
    useTimelineFrameSelection = ScrollingCaptureConfiguration.useTimelineFrameSelection
    useConditionalVision = ScrollingCaptureConfiguration.useConditionalVision
    useLegacyAutoScrollSettleDelay = ScrollingCaptureConfiguration.useLegacyAutoScrollSettleDelay
    useContinuousAutoScroll = ScrollingCaptureConfiguration.useContinuousAutoScroll
    unalignedFrameDumpCount = 0
    committedOutputRevision = 0
    lastUsableContentHeightPixels = 0
    continuousInFlightCommitTask?.cancel()
    continuousInFlightCommitTask = nil
    stopAutoScrollRequestedAt = nil
    finalizationAutoScrollCarryoverPixels = 0
    manualScrollEngine.reset()
    autoScrollSettleRunner.reset(generation: sessionGeneration)
    signalAutoScrollSettleWakeup()
    stitcherStore.reset(generation: sessionGeneration, useConditionalVision: useConditionalVision)
    previewPipeline.invalidate(newGeneration: sessionGeneration)

    self.onSessionEnded = onSessionEnded
    self.onImageReady = onImageReady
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
      onCancel: { [weak self] in self?.requestCancel() },
      onToggleAutoScroll: { [weak self] in self?.toggleAutoScrolling() },
      onKeepCapturing: { [weak self] in self?.sessionModel?.setConfirmingDiscard(false) },
      onDiscard: { [weak self] in self?.discardCapture() }
    )
    previewWindow = ScrollingCapturePreviewWindow(anchorRect: rect, model: model)

    hudWindow?.orderFrontRegardless()
    previewWindow?.orderFrontRegardless()
    keyHandler.start(
      ownership: { [weak self] key in self?.ownership(of: key) ?? .none },
      onKey: { [weak self] key in self?.handleSessionKey(key) }
    )
    prewarmCaptureContext(for: rect)
    updatePreviewTruthState()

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
    signalAutoScrollSettleWakeup()
    continuousInFlightCommitTask?.cancel()
    continuousInFlightCommitTask = nil
    lastUsableContentHeightPixels = 0
    manualScrollEngine.reset()
    autoScrollSettleRunner.reset(generation: sessionGeneration)
    stopAutoScrollRequestedAt = nil
    finalizationAutoScrollCarryoverPixels = 0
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
    keyHandler.stop()
    sessionModelObservation?.cancel()
    sessionModelObservation = nil

    if let scrollMonitor {
      NSEvent.removeMonitor(scrollMonitor)
      self.scrollMonitor = nil
    }
    if let localScrollMonitor {
      NSEvent.removeMonitor(localScrollMonitor)
      self.localScrollMonitor = nil
    }
    scrollbarDrag = ScrollingCaptureScrollbarDrag()

    for overlay in regionOverlayWindows {
      overlay.close()
    }
    regionOverlayWindows.removeAll()
    // `close`, not `orderOut`: closing releases the panels' content and the stitched preview.
    hudWindow?.close()
    previewWindow?.close()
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
    onImageReady = nil
    sessionEndHandler?()
  }

  private func startCapture() {
    guard let sessionModel, sessionModel.canStartCapture else { return }

    let generation = sessionGeneration
    ScrollingCaptureSignpost.event("Start", session: generation)
    setRegionOverlayInteractionEnabled(false)
    sessionModel.setPhase(.capturing)
    sessionModel.runtimeState = .streaming
    sessionModel.setStatus(
      firstFrameInstruction,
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
        message: firstFrameInstruction,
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
          self.signalAutoScrollSettleWakeup()
          _ = self.autoScrollController.abortActiveStepWithoutCommit(generation: self.sessionGeneration)
          self.continuousInFlightCommitTask = nil
          if self.useContinuousAutoScroll {
            self.sessionMetrics.recordContinuousAutoScrollTelemetry(self.continuousAutoScrollEngine.telemetry)
          }
          self.sessionModel?.setAutoScrolling(false)
          self.sessionModel?.setAutoScrollStopping(false)
          self.autoScrollTask = nil
          self.autoScrollTaskID = nil
          self.settledAutoScrollFrame = nil
          self.settledAutoScrollStill = nil
          self.unlockedManualTravelPixels = 0
          if let stopRequestedAt = self.stopAutoScrollRequestedAt {
            self.stopAutoScrollRequestedAt = nil
            self.sessionMetrics.recordStopAutoScrollToManual(
              durationMs: Self.elapsedMilliseconds(since: stopRequestedAt)
            )
          }
          if self.useTimelineFrameSelection,
             self.sessionModel?.phase == .capturing,
             self.manualScrollEngine.hasUnconsumedMotion {
            self.evaluateManualScheduling(at: ProcessInfo.processInfo.systemUptime)
          }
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
      if self.useContinuousAutoScroll, let model = self.sessionModel {
        let usableH = self.lastUsableContentHeightPixels > 0
          ? self.lastUsableContentHeightPixels
          : self.fallbackViewportHeightPixels()
        self.continuousAutoScrollEngine.reset(
          at: ProcessInfo.processInfo.systemUptime,
          usableContentHeightPixels: usableH,
          currentOutputHeightPixels: model.stitchedPixelHeight,
          scaleFactor: self.captureScaleFactor,
          initialVerifiedSequence: self.liveFrameRing.lastCommittedSequenceNumber,
          hasLiveStream: self.liveFrameSource != nil && model.isUsingLivePreview
        )
      }
      var continuousPointerWasOutside = false

      while self.autoScrollTaskID == taskID && !Task.isCancelled {
        guard
          let sessionModel = self.sessionModel,
          sessionModel.phase == .capturing
        else {
          break
        }
        guard let rect = self.selectedRect else { break }

        if self.autoScrollController.stopReason != .none {
          await self.continuousInFlightCommitTask?.value
          if self.autoScrollController.isWaitingForCommitResult {
            await self.waitForPendingPreviewRefresh()
          }
          break
        }

        if self.useContinuousAutoScroll,
           self.continuousAutoScrollEngine.mode == .continuousB
             || self.continuousAutoScrollEngine.mode == .recovering
        {
          let shouldContinue = await self.runContinuousAutoScrollIteration(
            taskID: taskID,
            rect: rect,
            sessionModel: sessionModel,
            pointerWasOutside: &continuousPointerWasOutside
          )
          if !shouldContinue {
            return
          }
          continue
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
          regionHeight: self.axis.length(of: rect.size),
          isRetry: isRetry
        ) else {
          break
        }

        let stepTrace = ScrollingCaptureSignpost.begin(
          "Auto step", session: step.generation, step: self.autoScrollController.stepCount
        )
        defer { ScrollingCaptureSignpost.end(stepTrace) }

        // Capture pre-step baseline signature once off MainActor before posting ticks so
        // Step A can distinguish "moved then settled" from "has not started scrolling yet".
        let baselineSignature: ScrollingCaptureAutoScrollFrameSignature?
        if let baselineFrame = self.liveFrameRing.latest {
          baselineSignature = await self.autoScrollSettleRunner.signature(
            for: baselineFrame.image,
            sequenceNumber: baselineFrame.sequenceNumber,
            generation: step.generation,
            axis: self.axis
          )
        } else {
          baselineSignature = nil
        }
        guard self.autoScrollTaskID == taskID, self.autoScrollController.stopReason == .none else {
          _ = self.autoScrollController.abortActiveStepWithoutCommit(generation: self.sessionGeneration)
          break
        }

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
        var action: ScrollingCaptureAutoScrollStitchAction = .keepScrolling
        var isRetryCommitAttempt = false
        repeat {
          if self.handleAutoScrollStopBeforeCommitIfNeeded(
            generation: self.sessionGeneration,
            expectedSignedDeltaPixels: expectedSignedDeltaPixels
          ) {
            return
          }

          let hasLiveStream = self.liveFrameSource != nil && self.sessionModel?.isUsingLivePreview == true
          let useFastStepASettle = !self.useLegacyAutoScrollSettleDelay
            && !isRetryCommitAttempt
            && hasLiveStream

          if !useFastStepASettle {
            let waitTrace = ScrollingCaptureSignpost.begin(
              "Auto settle delay", session: step.generation, step: self.autoScrollController.stepCount
            )
            let delaySeconds = Double(step.plan.settleNanoseconds) / 1_000_000_000
            await self.waitForAutoScrollWakeup(timeoutSeconds: delaySeconds, generation: self.sessionGeneration)
            ScrollingCaptureSignpost.end(waitTrace)
            guard self.autoScrollTaskID == taskID, !Task.isCancelled else { return }
            if self.handleAutoScrollStopBeforeCommitIfNeeded(
              generation: self.sessionGeneration,
              expectedSignedDeltaPixels: expectedSignedDeltaPixels
            ) {
              return
            }
          }

          let settleOutcome = await self.waitForSettledAutoScrollFrame(
            generation: self.sessionGeneration,
            baselineSignature: baselineSignature,
            isRetry: isRetry || isRetryCommitAttempt
          )
          switch settleOutcome {
          case .settled:
            break
          case .interrupted:
            _ = self.handleAutoScrollStopBeforeCommitIfNeeded(
              generation: self.sessionGeneration,
              expectedSignedDeltaPixels: expectedSignedDeltaPixels
            )
            return
          case .failed:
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
            let nextAction = self.autoScrollController.handleCommitResult(
              generation: self.sessionGeneration,
              stepID: step.id,
              update: update
            )
          else { return }
          if self.useContinuousAutoScroll {
            let hasStream = self.liveFrameSource != nil && self.sessionModel?.isUsingLivePreview == true
            self.continuousAutoScrollEngine.handleCommitResult(
              update: update,
              frameSequence: self.settledAutoScrollFrame?.sequenceNumber,
              at: ProcessInfo.processInfo.systemUptime,
              hasLiveStream: hasStream
            )
          }
          guard self.sessionModel?.phase == .capturing else { return }
          action = nextAction
          isRetryCommitAttempt = action == .retryCommit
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
          if self.useContinuousAutoScroll {
            self.continuousAutoScrollEngine.noteAutoFinishAtBoundary(at: ProcessInfo.processInfo.systemUptime)
          }
          self.finish(calledFromAutoScrollLoop: true)
          return
        }
      }
    }
  }

  /// Runs one iteration of Phase 4 Step B bounded continuous Auto Scroll (or lost-evidence recovery).
  /// Returns `false` when the Auto Scroll task should terminate (finish/stop/cancel).
  private func runContinuousAutoScrollIteration(
    taskID: UUID,
    rect: CGRect,
    sessionModel: ScrollingCaptureSessionModel,
    pointerWasOutside: inout Bool
  ) async -> Bool {
    let generation = sessionGeneration
    let now = ProcessInfo.processInfo.systemUptime
    let mouseLocation = NSEvent.mouseLocation
    let targetPoint = ScrollingCaptureAutoScrollPolicy.scrollTargetPoint(
      mouseLocation: mouseLocation,
      selectedRect: rect
    )
    let pointerInside = targetPoint != nil

    if !pointerInside {
      if !pointerWasOutside {
        pointerWasOutside = true
        continuousAutoScrollEngine.notePointerExited(at: now)
      }
      sessionModel.setStatus(
        L10n.ScrollingCaptureStatus.autoScrollPausedMoveMouseInside,
        guidance: .placeMouseInsideSelection
      )
      await waitForAutoScrollWakeup(timeoutSeconds: 0.05, generation: generation)
      return autoScrollTaskID == taskID && !Task.isCancelled
    }

    if pointerWasOutside {
      pointerWasOutside = false
      continuousAutoScrollEngine.notePointerReturned(at: now)
      if sessionModel.guidanceKind == .placeMouseInsideSelection {
        sessionModel.setStatus(
          L10n.ScrollingCaptureStatus.sessionActive(
            sessionModel.acceptedFrameCount,
            sessionModel.stitchedPixelHeight
          ),
          guidance: .scrollDownSteadily
        )
      }
    }

    let hasLiveStream = liveFrameSource != nil && sessionModel.isUsingLivePreview
    let action = continuousAutoScrollEngine.nextAction(
      now: now,
      ringFrames: liveFrameRing.candidateMetadata(),
      pointerInsideSelection: pointerInside,
      stopRequested: autoScrollController.stopReason != .none,
      hasLiveStream: hasLiveStream
    )

    switch action {
    case .emitTick(let nextWakeDelay):
      guard
        autoScrollTaskID == taskID,
        autoScrollController.stopReason == .none,
        sessionModel.phase == .capturing,
        sessionModel.stitchedPixelHeight < maxOutputHeight,
        let target = ScrollingCaptureAutoScrollPolicy.scrollTargetPoint(
          mouseLocation: NSEvent.mouseLocation,
          selectedRect: rect
        )
      else {
        return true
      }

      if postScrollEvent(delta: ScrollingCaptureAutoScrollPolicy.wheelDeltaY, at: target) {
        let tickTime = ProcessInfo.processInfo.systemUptime
        continuousAutoScrollEngine.noteTickEmitted(at: tickTime)
        sessionMetrics.recordAutoScrollTick()
        ScrollingCaptureSignpost.event("Synthetic tick", session: generation, step: autoScrollController.stepCount)
      }
      await waitForAutoScrollWakeup(timeoutSeconds: nextWakeDelay, generation: generation)
      return autoScrollTaskID == taskID && !Task.isCancelled

    case .commitFrame(let preferredSequence, let expectedSignedDelta, let isBridge):
      let commitPlan = ScrollingCaptureCommitPlan(
        reason: isBridge ? "Continuous Auto Scroll bridge" : "Continuous Auto Scroll frame",
        expectedSignedDeltaPixels: expectedSignedDelta,
        preferredFrameSequence: preferredSequence,
        isBridgeAttempt: isBridge,
        isIdleFlush: false
      )
      continuousAutoScrollEngine.noteCommitStarted(
        at: ProcessInfo.processInfo.systemUptime,
        expectedSignedDeltaPixels: expectedSignedDelta
      )
      let scheduledRequest = scheduleCommitRefresh(
        reason: commitPlan.reason,
        expectedSignedDeltaPixelsOverride: expectedSignedDelta,
        commitPlan: commitPlan
      )
      if let scheduledRequest {
        continuousInFlightCommitTask = Task { @MainActor [weak self] in
          guard let self else { return }
          await self.commitScheduler?.waitForIdle()
          guard self.sessionGeneration == generation else { return }
          let update = self.lastScheduledCommitSequenceNumber >= scheduledRequest.sequenceNumber
            ? self.lastScheduledCommitUpdate
            : nil
          let hasStream = self.liveFrameSource != nil && self.sessionModel?.isUsingLivePreview == true
          self.continuousAutoScrollEngine.handleCommitResult(
            update: update,
            frameSequence: preferredSequence,
            at: ProcessInfo.processInfo.systemUptime,
            hasLiveStream: hasStream
          )
          self.signalAutoScrollSettleWakeup()
        }
      } else {
        continuousAutoScrollEngine.handleCommitResult(
          update: nil,
          frameSequence: preferredSequence,
          at: ProcessInfo.processInfo.systemUptime,
          hasLiveStream: hasLiveStream
        )
      }
      return autoScrollTaskID == taskID && !Task.isCancelled

    case .wait(let delay):
      await waitForAutoScrollWakeup(timeoutSeconds: delay, generation: generation)
      return autoScrollTaskID == taskID && !Task.isCancelled

    case .useStepA:
      await continuousInFlightCommitTask?.value
      continuousInFlightCommitTask = nil
      return autoScrollTaskID == taskID && !Task.isCancelled

    case .recover(let bridgeSequence, let expectedSignedDelta):
      // Never emit ticks during recovery: try bridge frame first, else wait for settle and retry same viewport.
      await continuousInFlightCommitTask?.value
      continuousInFlightCommitTask = nil
      guard autoScrollTaskID == taskID, !Task.isCancelled, autoScrollController.stopReason == .none else {
        return false
      }

      if let bridgeSequence {
        let plan = ScrollingCaptureCommitPlan(
          reason: "Continuous Auto Scroll bridge recovery",
          expectedSignedDeltaPixels: expectedSignedDelta,
          preferredFrameSequence: bridgeSequence,
          isBridgeAttempt: true,
          isIdleFlush: false
        )
        continuousAutoScrollEngine.noteCommitStarted(
          at: ProcessInfo.processInfo.systemUptime,
          expectedSignedDeltaPixels: expectedSignedDelta
        )
        let update = await scheduleCommitRefreshAndWait(
          reason: plan.reason,
          expectedSignedDeltaPixelsOverride: expectedSignedDelta,
          commitPlan: plan
        )
        guard autoScrollTaskID == taskID, !Task.isCancelled else { return false }
        let hasStream = liveFrameSource != nil && self.sessionModel?.isUsingLivePreview == true
        continuousAutoScrollEngine.handleCommitResult(
          update: update,
          frameSequence: bridgeSequence,
          at: ProcessInfo.processInfo.systemUptime,
          hasLiveStream: hasStream
        )
      } else {
        let settleOutcome = await waitForSettledAutoScrollFrame(
          generation: generation,
          baselineSignature: nil,
          isRetry: true
        )
        guard autoScrollTaskID == taskID, !Task.isCancelled else { return false }
        guard settleOutcome == .settled else {
          stopAutoScrolling(reason: .userToggle)
          sessionModel.setStatus(L10n.ScrollingCaptureStatus.couldntAlignFrame, guidance: .keepSteadierPace)
          return false
        }
        continuousAutoScrollEngine.noteCommitStarted(
          at: ProcessInfo.processInfo.systemUptime,
          expectedSignedDeltaPixels: expectedSignedDelta
        )
        let plan = ScrollingCaptureCommitPlan(
          reason: "Continuous Auto Scroll settled recovery",
          expectedSignedDeltaPixels: expectedSignedDelta,
          preferredFrameSequence: settledAutoScrollFrame?.sequenceNumber,
          isBridgeAttempt: false,
          isIdleFlush: true
        )
        let update = await scheduleCommitRefreshAndWait(
          reason: plan.reason,
          expectedSignedDeltaPixelsOverride: expectedSignedDelta,
          commitPlan: plan
        )
        guard autoScrollTaskID == taskID, !Task.isCancelled else { return false }
        let hasStream = liveFrameSource != nil && self.sessionModel?.isUsingLivePreview == true
        continuousAutoScrollEngine.handleCommitResult(
          update: update,
          frameSequence: settledAutoScrollFrame?.sequenceNumber,
          at: ProcessInfo.processInfo.systemUptime,
          hasLiveStream: hasStream
        )
      }

      if continuousAutoScrollEngine.consecutiveFailures >= ScrollingCaptureAutoScrollPolicy.alignmentFailureStopThreshold {
        stopAutoScrolling(reason: .userToggle)
        sessionModel.setStatus(L10n.ScrollingCaptureStatus.couldntAlignFrame, guidance: .keepSteadierPace)
        return false
      }
      return true

    case .finish(let reason):
      await continuousInFlightCommitTask?.value
      continuousInFlightCommitTask = nil
      if reason == "height-limit" {
        finish(calledFromAutoScrollLoop: true)
        return false
      }
      let unverified = continuousAutoScrollEngine.unverifiedDisplacementPixels
      if autoScrollController.stopReason == .finishRequested, unverified > 2 {
        finalizationAutoScrollCarryoverPixels = -Int(unverified.rounded())
      } else if autoScrollController.stopReason == .userToggle, useTimelineFrameSelection, unverified > 2 {
        let points = CGFloat(unverified) / max(captureScaleFactor, 1)
        manualScrollEngine.absorbUnobservedAutoScrollTravel(
          postedDistancePoints: -points,
          observedSyntheticDistancePoints: 0,
          at: ProcessInfo.processInfo.systemUptime,
          scaleFactor: captureScaleFactor
        )
      }
      return false
    }
  }

  private func stopAutoScrolling(reason: ScrollingCaptureAutoScrollStopReason = .userToggle) {
    if reason == .userToggle, autoScrollTask != nil, stopAutoScrollRequestedAt == nil {
      stopAutoScrollRequestedAt = ProcessInfo.processInfo.systemUptime
      ScrollingCaptureSignpost.event(
        "Stop auto scroll",
        session: sessionGeneration,
        step: autoScrollController.stepCount
      )
    } else if reason != .userToggle {
      stopAutoScrollRequestedAt = nil
    }
    autoScrollController.requestStop(reason)
    signalAutoScrollSettleWakeup()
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

  /// Interrupts an uncommitted Auto Scroll settle wait immediately when Stop or Done is requested,
  /// so end-of-page confirmation or settle sleeps never block the user's button press.
  private func handleAutoScrollStopBeforeCommitIfNeeded(
    generation: Int,
    expectedSignedDeltaPixels: Int?
  ) -> Bool {
    let reason = autoScrollController.stopReason
    guard reason != .none else { return false }

    let aborted = autoScrollController.abortActiveStepWithoutCommit(generation: generation)
    guard aborted else { return true }

    switch reason {
    case .finishRequested:
      // Skip boundary-retry carryover; for normal posted steps hand travel to finish()'s single final check.
      if autoScrollController.consecutiveNoMovementCount == 0,
         let expectedSignedDeltaPixels,
         abs(expectedSignedDeltaPixels) > 2 {
        finalizationAutoScrollCarryoverPixels = expectedSignedDeltaPixels
      }
    case .userToggle:
      if useTimelineFrameSelection,
         let expectedSignedDeltaPixels,
         abs(expectedSignedDeltaPixels) > 2 {
        let postedPoints = CGFloat(expectedSignedDeltaPixels) / max(captureScaleFactor, 1)
        manualScrollEngine.absorbUnobservedAutoScrollTravel(
          postedDistancePoints: postedPoints,
          observedSyntheticDistancePoints: 0,
          at: ProcessInfo.processInfo.systemUptime,
          scaleFactor: captureScaleFactor
        )
      }
    case .cancelRequested, .none:
      break
    }
    observedSyntheticScrollDistancePoints = 0
    pendingScrollDistancePoints = 0
    pendingScrollDirection = nil
    pendingMixedDirections = false
    return true
  }

  private func waitForAutoScrollWakeup(timeoutSeconds: TimeInterval, generation: Int) async {
    guard generation == sessionGeneration, !Task.isCancelled else { return }
    let clamped = max(0.005, timeoutSeconds)
    let delayNs = UInt64((clamped * 1_000_000_000).rounded())
    await withTaskCancellationHandler {
      await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
        self.signalAutoScrollSettleWakeup()
        guard generation == self.sessionGeneration, !Task.isCancelled else {
          continuation.resume()
          return
        }
        self.autoScrollWakeupContinuation = continuation
        self.autoScrollWakeupTimerTask = Task { @MainActor [weak self] in
          try? await Task.sleep(nanoseconds: delayNs)
          self?.signalAutoScrollSettleWakeup()
        }
      }
    } onCancel: {
      Task { @MainActor [weak self] in
        self?.signalAutoScrollSettleWakeup()
      }
    }
  }

  private func signalAutoScrollSettleWakeup() {
    autoScrollWakeupTimerTask?.cancel()
    autoScrollWakeupTimerTask = nil
    if let continuation = autoScrollWakeupContinuation {
      autoScrollWakeupContinuation = nil
      continuation.resume()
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
        delta: ScrollingCaptureAutoScrollPolicy.wheelDeltaY,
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

  private enum AutoScrollSettleWaitOutcome {
    case settled
    case interrupted
    case failed
  }

  private func waitForSettledAutoScrollFrame(
    generation: Int,
    baselineSignature: ScrollingCaptureAutoScrollFrameSignature?,
    isRetry: Bool
  ) async -> AutoScrollSettleWaitOutcome {
    let interval = ScrollingCaptureSignpost.begin(
      "Wait for stable frame", session: generation, step: autoScrollController.stepCount
    )
    defer { ScrollingCaptureSignpost.end(interval) }
    let settleStartedAt = ProcessInfo.processInfo.systemUptime
    settledAutoScrollFrame = nil
    settledAutoScrollStill = nil

    let stepAnchorAt = autoScrollController.activeStep?.lastSyntheticEventAt ?? settleStartedAt
    let timeout = Double(ScrollingCaptureAutoScrollPolicy.freshFrameTimeoutNanoseconds) / 1_000_000_000
    var tracker = ScrollingCaptureAutoScrollSettleTracker(
      stepStartedAt: stepAnchorAt,
      isRetry: isRetry,
      baselineSignature: baselineSignature,
      configuration: ScrollingCaptureAutoScrollSettleTracker.Configuration(
        quietInterval: ScrollingCaptureFrameStability.quietInterval,
        noMotionMinimumWait: 0.24,
        retryNoMotionMinimumWait: 0.30,
        streamTimeout: timeout
      )
    )
    var lastCountedSequence: Int?
    var latestEligibleFrame: ScrollingCaptureFrame?

    while liveFrameSource != nil, sessionModel?.isUsingLivePreview == true, !Task.isCancelled {
      guard autoScrollController.matchesGeneration(generation) else { return .interrupted }
      if autoScrollController.stopReason != .none { return .interrupted }

      var newSignature: ScrollingCaptureAutoScrollFrameSignature?
      var newSequence: Int?

      if let frame = liveFrameRing.latest,
         autoScrollController.isFrameEligible(capturedAt: frame.capturedAt, generation: generation) {
        latestEligibleFrame = frame
        if lastCountedSequence != frame.sequenceNumber {
          autoScrollController.notePostEventFrame(capturedAt: frame.capturedAt, generation: generation)
          lastCountedSequence = frame.sequenceNumber
          newSequence = frame.sequenceNumber
          newSignature = await autoScrollSettleRunner.signature(
            for: frame.image,
            sequenceNumber: frame.sequenceNumber,
            generation: generation,
            axis: axis
          )
          guard !Task.isCancelled, autoScrollController.matchesGeneration(generation) else {
            return .interrupted
          }
          if autoScrollController.stopReason != .none { return .interrupted }
        }
      }

      let now = ProcessInfo.processInfo.systemUptime
      let decision = tracker.observe(signature: newSignature, sequenceNumber: newSequence, at: now)
      switch decision {
      case .settled:
        if let latestEligibleFrame {
          settledAutoScrollFrame = latestEligibleFrame
          sessionMetrics.recordAutoScrollSettle(
            durationMs: Self.elapsedMilliseconds(since: settleStartedAt),
            usedStillFallback: false
          )
          return .settled
        }
        // Defensive: fall through to fresh still verification if ring was cleared concurrently.
      case .wait(let nextCheckDelay):
        await waitForAutoScrollWakeup(timeoutSeconds: nextCheckDelay, generation: generation)
        continue
      case .fallbackToStills:
        break
      }
      break
    }

    // Weak/delayed/lost stream or silent static desktop: compare fresh stills off MainActor
    // across a finite retry window so blinking carets do not stall and end-of-page stays reliable.
    var previousStillSignature: ScrollingCaptureAutoScrollFrameSignature?
    var lastStillChangedAt: TimeInterval?
    for attempt in 0..<4 {
      guard !Task.isCancelled, autoScrollController.matchesGeneration(generation) else {
        return .interrupted
      }
      if autoScrollController.stopReason != .none { return .interrupted }
      guard let image = try? await capturePreparedAreaForSession() else { return .failed }
      guard !Task.isCancelled, autoScrollController.matchesGeneration(generation) else {
        return .interrupted
      }
      if autoScrollController.stopReason != .none { return .interrupted }

      let observedAt = ProcessInfo.processInfo.systemUptime
      guard let signature = await autoScrollSettleRunner.signature(
        for: image,
        sequenceNumber: nil,
        generation: generation,
        axis: axis
      ) else {
        return .failed
      }
      if let previousStillSignature {
        if signature.hasVerticalContentMotion(comparedTo: previousStillSignature) {
          lastStillChangedAt = observedAt
        }
      } else {
        lastStillChangedAt = observedAt
      }
      previousStillSignature = signature
      if observedAt - (lastStillChangedAt ?? observedAt) >= ScrollingCaptureFrameStability.quietInterval {
        settledAutoScrollStill = image
        sessionMetrics.recordAutoScrollSettle(
          durationMs: Self.elapsedMilliseconds(since: settleStartedAt),
          usedStillFallback: true
        )
        return .settled
      }
      if attempt + 1 < 4 {
        await waitForAutoScrollWakeup(timeoutSeconds: 0.12, generation: generation)
      }
    }
    return .failed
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

  private func postScrollEvent(delta: Int32, at point: CGPoint) -> Bool {
    guard let source = CGEventSource(stateID: .combinedSessionState) else { return false }
    guard let scrollEvent = axis.makeScrollEvent(source: source, delta: delta) else { return false }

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
    let finishRequestedAt = ProcessInfo.processInfo.systemUptime
    finalizationAutoScrollCarryoverPixels = 0
    let generation = sessionGeneration
    let initialRevision = sessionModel.acceptedFrameCount
    ScrollingCaptureSignpost.event(
      calledFromAutoScrollLoop ? "Auto reached end" : "Done",
      session: generation,
      revision: initialRevision
    )
    // Reflect finalizing state on the HUD immediately on press, lock repeated clicks,
    // and start measuring from the button timestamp while keeping the live stream active
    // until final-frame verification finishes.
    beginFinalizing(
      requestedAt: finishRequestedAt,
      triggeredByAutoEnd: calledFromAutoScrollLoop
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
            let sessionModel = self.sessionModel, sessionModel.phase == .finalizing else { return }

      // Verify final viewport stability independently of Auto Scroll so short
      // settled tail steps (e.g. 12/80 px) commit at Done while mid-motion frames do not.
      let manualResidual = useTimelineFrameSelection
        ? manualScrollEngine.finalizationResidualSignedDeltaPixels(scaleFactor: captureScaleFactor)
        : (abs(pendingScrollDistancePoints) > 2
          ? Int(round(pendingScrollDistancePoints * captureScaleFactor))
          : nil)
      let carryover = finalizationAutoScrollCarryoverPixels
      finalizationAutoScrollCarryoverPixels = 0
      let residualDelta: Int?
      if carryover != 0 {
        residualDelta = carryover + (manualResidual ?? 0)
      } else {
        residualDelta = manualResidual
      }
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
        expectedSignedDeltaPixelsOverride: finalEvidence?.residualExpectedDeltaPixels ?? residualDelta,
        isFinalCommit: true
      )
      guard generation == sessionGeneration else { return }

      if committedOutputRevision == 0 {
        settledFinalEvidence = nil
        _ = await refreshPreview(
          reason: "Current frame captured before save",
          isFinalCommit: true
        )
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

      if let onImageReady = self.onImageReady {
        let image = finalResult.image
        let scale = captureScaleFactor
        self.onImageReady = nil
        flushSessionMetricsIfNeeded(reason: "handed-off")
        cancel()
        onImageReady(image, scale)
        return
      }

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
        let usableReadyAt = ProcessInfo.processInfo.systemUptime
        sessionMetrics.recordUsableImageReady(at: usableReadyAt)
        ScrollingCaptureSignpost.event("Image saved", session: generation, revision: finalResult.outputRevision)
        // The completion event carries the routing; the run now owns the file.
        if self.routing == routing { self.routing = .standard }
        flushSessionMetricsIfNeeded(reason: "saved")
        SoundManager.playScreenshotCapture()
        AppToastManager.shared.show(
          message: L10n.ScrollingCapture.toastSavedStitchedImage,
          style: .success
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
    let events: NSEvent.EventTypeMask = useTimelineFrameSelection
      ? [.scrollWheel, .leftMouseDown, .leftMouseDragged, .leftMouseUp]
      : .scrollWheel
    let generation = sessionGeneration
    if scrollMonitor == nil {
      scrollMonitor = NSEvent.addGlobalMonitorForEvents(matching: events) { [weak self] event in
        DispatchQueue.main.async {
          guard let self, self.sessionGeneration == generation else { return }
          self.handleScrollEvent(event)
        }
      }
      if scrollMonitor == nil {
        DiagnosticLogger.shared.log(
          .warning,
          .capture,
          "Scrolling capture global scroll monitor could not be installed"
        )
      }
    }
    if localScrollMonitor == nil {
      localScrollMonitor = NSEvent.addLocalMonitorForEvents(matching: events) { [weak self] event in
        self?.handleScrollEvent(event)
        return event
      }
    }
  }

  private func handleScrollEvent(_ event: NSEvent) {
    guard let selectedRect, let sessionModel else { return }
    guard sessionModel.phase == .capturing else { return }

    if event.type != .scrollWheel {
      handleScrollbarEvent(event, in: selectedRect, model: sessionModel)
      return
    }

    let isSynthetic = event.cgEvent?.getIntegerValueField(.eventSourceUserData) == Self.syntheticScrollEventTag
    let scrollPhase = resolvedScrollPhase(from: event)
    let isZeroDeltaEndSignal = !isSynthetic && scrollPhase == .ended
    guard selectedRect.insetBy(dx: -scrollHitSlop, dy: -scrollHitSlop).contains(NSEvent.mouseLocation) else {
      return
    }

    let multiplier: CGFloat = event.hasPreciseScrollingDeltas ? 1 : 18
    if sessionModel.isDetectingAxis, !isSynthetic, !isZeroDeltaEndSignal,
       let hint = ScrollingCaptureAxis.gesture(
         x: event.scrollingDeltaX * multiplier, y: event.scrollingDeltaY * multiplier,
         shift: event.modifierFlags.contains(.shift)
       ) {
      considerAxis(hint, model: sessionModel)
    }
    let deltaY = axis.scrollDelta(
      x: event.scrollingDeltaX, y: event.scrollingDeltaY, shift: event.modifierFlags.contains(.shift)
    ) * multiplier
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
      if useContinuousAutoScroll, continuousAutoScrollEngine.mode == .continuousB {
        continuousAutoScrollEngine.observeSyntheticScrollDeltaPixels(Double(deltaY * captureScaleFactor))
      }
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
      let wasIdle = !manualScrollEngine.hasUnconsumedMotion && !manualScrollEngine.isCommitInFlight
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

      if wasIdle, abs(deltaY) > 0.5 {
        // Pre-scroll idle frames do not need to occupy bridge slots once active scrolling starts.
        liveFrameRing.advanceEvictionFloor(capturedAt: max(0, eventTimestamp - 0.05))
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

  private func considerAxis(_ hint: ScrollingCaptureAxis, model: ScrollingCaptureSessionModel) {
    guard model.isDetectingAxis, hint != model.axis else { return }
    model.suggestAxis(hint)
    let extent = fallbackViewportHeightPixels()
    manualScrollEngine.changeUnverifiedAxis(viewport: extent)
    lastUsableContentHeightPixels = extent
    pendingScrollDistancePoints = 0
    pendingScrollDirection = nil
    pendingMixedDirections = false
  }

  private func handleScrollbarEvent(_ event: NSEvent, in rect: CGRect, model: ScrollingCaptureSessionModel) {
    switch event.type {
    case .leftMouseDown:
      scrollbarDrag.begin(
        at: AreaSelectionPointerEndpoint.screenPoint(from: event), in: rect,
        axis: model.isDetectingAxis ? nil : axis, outsideMargin: scrollHitSlop
      )
      return
    case .leftMouseDragged:
      guard scrollbarDrag.moved(to: AreaSelectionPointerEndpoint.screenPoint(from: event)) else { return }
      if let hint = scrollbarDrag.axis {
        guard model.isDetectingAxis || hint == axis else { return }
        considerAxis(hint, model: model)
      }
    case .leftMouseUp:
      guard scrollbarDrag.end() else { return }
    default:
      return
    }

    let now = ProcessInfo.processInfo.systemUptime
    let timestamp = event.timestamp > 0 ? event.timestamp : now
    if model.isAutoScrolling || autoScrollController.suppressesManualCommitLoop {
      handOffAutoScrollToManual(at: timestamp)
    }
    manualScrollEngine.recordScrollbarDrag(at: timestamp, ended: event.type == .leftMouseUp)
    lastScrollEventTime = timestamp
    evaluateManualScheduling(at: now)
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
    } else if useContinuousAutoScroll, continuousAutoScrollEngine.unverifiedDisplacementPixels > 2 {
      let sign: CGFloat = ScrollingCaptureAutoScrollPolicy.wheelDeltaY < 0 ? -1 : 1
      postedDistancePoints = (CGFloat(continuousAutoScrollEngine.unverifiedDisplacementPixels) / max(captureScaleFactor, 1)) * sign
    } else {
      postedDistancePoints = 0
    }

    stopAutoScrolling(reason: .userToggle)
    let abortedBeforeCommit = autoScrollController.abortActiveStepWithoutCommit(generation: sessionGeneration)
      || (useContinuousAutoScroll && continuousAutoScrollEngine.mode == .continuousB)
    if useContinuousAutoScroll {
      continuousAutoScrollEngine.forceFallbackToStepA(at: timestamp, reason: "manual-handoff")
    }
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
    isAnchorLock: Bool = false,
    isFinalCommit: Bool = false
  ) async -> ScrollingCaptureStitchUpdate? {
    let generation = sessionGeneration
    guard let sessionModel else { return nil }
    guard sessionModel.phase == .capturing || sessionModel.phase == .finalizing else { return nil }
    guard !isRefreshingPreview else { return nil }
    let isFinalizingRefresh = isFinalCommit
    let isManualTimelineCommit = useTimelineFrameSelection
      && !isFinalizingRefresh
      && autoScrollController.activeStep == nil
      && !sessionModel.isAutoScrolling

    sessionModel.runtimeState = (isFinalizingRefresh || sessionModel.phase == .finalizing) ? .finalizing : .committing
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
        isAnchorLock: isAnchorLock,
        isFinalCommit: isFinalizingRefresh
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

      if let snapshot = stitchOutcome.previewSnapshot, case .appended = update.outcome {
        sessionModel.acceptAxis(of: snapshot)
      }
      if update.usableContentHeight > 0 {
        lastUsableContentHeightPixels = update.usableContentHeight
      }
      if Self.advancedCapture(update) || !useTimelineFrameSelection {
        if case .initialized = update.outcome {
          liveFrameRing.markAnchor(
            capturedAt: commitFrame.capturedAt,
            sequenceNumber: commitFrame.sequenceNumber
          )
        } else {
          liveFrameRing.markCommitted(sequenceNumber: commitFrame.sequenceNumber)
        }
      } else if case .ignoredNoMovement = update.outcome {
        // Frame was confirmed identical to the anchor; earlier frames can be evicted first.
        liveFrameRing.advanceEvictionFloor(
          capturedAt: commitFrame.capturedAt,
          sequenceNumber: commitFrame.sequenceNumber
        )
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
          axis == .horizontal ? L10n.ScrollingCapture.scrollRight : L10n.ScrollingCaptureStatus.firstFrameLocked,
          guidance: .scrollDownSteadily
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
        sessionModel.setPreviewCaption(limitCaption(for: update))
        sessionModel.setStatus(
          axis == .horizontal ? L10n.ScrollingCapture.widthLimit :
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
    sessionModelObservation = Publishers.CombineLatest3(
      model.$guidanceKind.removeDuplicates(), model.$isDetectingAxis.removeDuplicates(), model.$isAutoScrolling.removeDuplicates()
    )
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
    signalAutoScrollSettleWakeup()
    continuousInFlightCommitTask?.cancel()
    continuousInFlightCommitTask = nil
    lastUsableContentHeightPixels = 0
    manualScrollEngine.reset()
    autoScrollSettleRunner.reset(generation: sessionGeneration)
    stopAutoScrollRequestedAt = nil
    finalizationAutoScrollCarryoverPixels = 0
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
    isAnchorLock: Bool = false,
    isFinalCommit: Bool = false
  ) async throws -> CommitFrame? {
    let context = try await ensurePreparedCaptureContext()
    let isFinalizing = isFinalCommit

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
    } else if let preferredSeq = commitPlan?.preferredFrameSequence,
              let plannedFrame = liveFrameRing.frame(sequenceNumber: preferredSeq),
              (!useTimelineFrameSelection || plannedFrame.capturedAt > manualScrollEngine.minimumEligibleStreamTimestamp) {
      candidate = plannedFrame
    } else if useTimelineFrameSelection {
      if commitPlan?.isIdleFlush == true, commitPlan?.preferredFrameSequence == nil {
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
    let points = selectedRect.map { axis.length(of: $0.size) } ?? 600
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
    guard let sessionModel, sessionModel.phase == .capturing || sessionModel.phase == .finalizing else { return }

    let publishStartedAt = ProcessInfo.processInfo.systemUptime
    ScrollingCaptureSignpost.event(
      "Frame delivered to coordinator", session: sessionGeneration,
      frame: frame.sequenceNumber, sourceTime: frame.capturedAt
    )
    let observedFrame = liveFrameRing.append(frame)
    livePreviewFrameSequence = observedFrame.sequenceNumber
    signalAutoScrollSettleWakeup()
    // Keep ring fresh during finalizing for settled-frame verification, without
    // overriding finalizing UI state or scheduling new manual commits.
    if sessionModel.phase == .finalizing {
      lastLivePreviewPublishedAt = observedFrame.capturedAt
      return
    }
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
    signalAutoScrollSettleWakeup()
    if sessionModel?.phase == .capturing {
      sessionModel?.runtimeState = .paused
    }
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
      axis: axis,
      detectAxis: sessionModel?.isDetectingAxis == true && autoScrollController.activeStep == nil,
      isScrollbarDrag: manualScrollEngine.lastInputWasScrollbarDrag && autoScrollController.activeStep == nil,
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
    let size = ScrollingCapturePreviewLayout.maximumSize(for: snapshot.axis)
    let request = ScrollingCapturePreviewRequest(
      sessionGeneration: generation,
      outputRevision: snapshot.outputRevision,
      step: step,
      frameSequence: frameSequence,
      maxPixelWidth: Int((size.width * previewRenderScale).rounded()),
      maxPixelHeight: Int((size.height * previewRenderScale).rounded()),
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
    guard let phase = sessionModel?.phase, phase == .capturing || phase == .finalizing else { return }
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
    expectedSignedDeltaPixelsOverride: Int? = nil,
    commitPlan: ScrollingCaptureCommitPlan? = nil
  ) async -> ScrollingCaptureStitchUpdate? {
    guard let commitScheduler else {
      return await refreshPreview(
        reason: reason,
        expectedSignedDeltaPixelsOverride: expectedSignedDeltaPixelsOverride,
        commitPlan: commitPlan
      )
    }

    guard let request = scheduleCommitRefresh(
      reason: reason,
      expectedSignedDeltaPixelsOverride: expectedSignedDeltaPixelsOverride,
      commitPlan: commitPlan
    ) else {
      return nil
    }

    await commitScheduler.waitForIdle()
    guard lastScheduledCommitSequenceNumber >= request.sequenceNumber else { return nil }
    return lastScheduledCommitUpdate
  }

  private func beginFinalizing(
    requestedAt: TimeInterval = ProcessInfo.processInfo.systemUptime,
    triggeredByAutoEnd: Bool = false
  ) {
    guard let sessionModel else { return }

    pendingRefreshTask?.cancel()
    pendingRefreshTask = nil
    truthSettleTask?.cancel()
    truthSettleTask = nil
    cancelManualDeadline()
    sessionModel.setConfirmingDiscard(false)
    sessionModel.setPhase(.finalizing)
    sessionModel.runtimeState = .finalizing
    sessionModel.setStatus(
      L10n.ScrollingCaptureStatus.finalizingCurrentCapture,
      guidance: .lockingCurrentCapture
    )
    sessionModel.setPreviewCaption(L10n.ScrollingCapture.captionFinalizingStitchedResult)
    sessionMetrics.recordFinalizingStarted(
      at: requestedAt,
      triggeredByAutoEnd: triggeredByAutoEnd
    )
    updatePreviewTruthState()
  }

  // MARK: - Session Keys

  /// Session panels never become key and Snapzy's other windows are hidden when a session starts,
  /// so a key Snapzy window is one the user opened since, and it keeps its own keys.
  private static var areKeysClaimedByOverlay: Bool {
    if AreaSelectionController.shared.isPresenting { return true }
    // Non-key overlays opened on top of this session that handle keys themselves.
    if ShortcutOverlayManager.shared.isVisible { return true }
    if RecordingCoordinator.shared.isActive, !ScreenRecordingManager.shared.isActive { return true }
    guard let keyWindow = NSApp.keyWindow, keyWindow.isVisible else { return false }
    return !(keyWindow is AreaSelectionWindow)
  }

  /// Escape is taken from the frontmost app only while capturing, where it could leave full
  /// screen or close a dialog in the page being stitched. Otherwise the app keeps its key.
  /// Return is taken only while Start is enabled, so it never also submits a form underneath.
  private func ownership(of key: ScrollingCaptureSessionKey) -> ScrollingCaptureKeyOwnership {
    guard let sessionModel, !Self.areKeysClaimedByOverlay else { return .none }
    switch key {
    case .escape:
      return sessionModel.phase == .capturing ? .consume : .observe
    case .start:
      return sessionModel.canStartCapture ? .consume : .none
    }
  }

  private func handleSessionKey(_ key: ScrollingCaptureSessionKey) {
    switch key {
    case .escape:
      handleSessionEscapeKey()
    case .start:
      // Unlike a click on Start, Return can arrive while the region is being dragged, before the
      // capture context has been prepared for where it ends up.
      guard NSEvent.pressedMouseButtons & 1 == 0 else { return }
      startCapture()
    }
  }

  private func handleSessionEscapeKey() {
    guard let sessionModel else { return }
    switch sessionModel.phase {
    case .ready:
      sessionMetrics.recordPreStartEscapeCancel()
    case .finalizing, .saving:
      sessionMetrics.recordFinalizingBlockedInput()
    case .capturing:
      break
    }
    requestCancel()
  }

  // MARK: - Cancel Requests

  /// Entry point for Escape and the HUD's Cancel button. `cancel()` itself never asks.
  private func requestCancel() {
    guard let sessionModel else { return }
    switch ScrollingCaptureCancelAction.resolve(
      phase: sessionModel.phase,
      acceptedFrameCount: sessionModel.acceptedFrameCount,
      isAutoScrolling: sessionModel.isAutoScrolling,
      isConfirmingDiscard: sessionModel.isConfirmingDiscard
    ) {
    case .cancel:
      cancel()
    case .confirm:
      // Otherwise Auto Scroll could reach the end and save while the question is still open.
      if sessionModel.isAutoScrolling, !sessionModel.isAutoScrollStopping {
        stopAutoScrolling(reason: .userToggle)
      }
      sessionModel.setConfirmingDiscard(true)
    case .keepCapturing:
      sessionModel.setConfirmingDiscard(false)
    case .ignore:
      break
    }
  }

  private func discardCapture() {
    guard let sessionModel, sessionModel.phase == .capturing, sessionModel.isConfirmingDiscard else { return }
    cancel()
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
      return limitCaption(for: update)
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
      return axis == .horizontal
        ? L10n.ScrollingCapture.widthLimit
        : L10n.ScrollingCaptureStatus.finalizingHeightLimitReached
    }
  }

  private var firstFrameInstruction: String {
    axis == .horizontal
      ? L10n.ScrollingCapture.guidanceSnapzyLockingFirstFrame
      : L10n.ScrollingCaptureStatus.capturingFirstFrame
  }

  private func limitCaption(for update: ScrollingCaptureStitchUpdate) -> String {
    axis == .horizontal
      ? L10n.ScrollingCapture.widthLimit
      : L10n.ScrollingCapture.framesStitchedHeightLimitReached(update.acceptedFrameCount)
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
