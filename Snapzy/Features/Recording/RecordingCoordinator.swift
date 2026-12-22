//
//  RecordingCoordinator.swift
//  Snapzy
//
//  Coordinates the recording flow between UI components and recording manager
//

import AppKit
import Combine
import SwiftUI

@MainActor
final class RecordingCoordinator: ObservableObject {
  static let shared = RecordingCoordinator()

  @Published private(set) var isActive = false

  private(set) var toolbarWindow: RecordingToolbarWindow?
  private var regionOverlayWindows: [RecordingRegionOverlayWindow] = []
  private var selectedRect: CGRect?
  private var selectedWindowTarget: WindowCaptureTarget?
  private let captureManager = ScreenCaptureManager.shared
  private let recorder = ScreenRecordingManager.shared
  private var isStartingRecording = false
  // Invalidated before Stop/Cancel/Restart suspends, even while the toolbar survives.
  private var recordingGeneration = UUID()
  private var localEscapeMonitor: Any?
  private var globalEscapeMonitor: Any?
  /// Consumes pre-record shortcut keys before the frontmost app sees them.
  private let shortcutKeyTap: RecordingShortcutKeyTap
  /// Runs work a key tap decided on, outside the tap callback. The tap sits at the head of
  /// the session event stream, so anything slow or re-entrant (window creation, another
  /// tap, tearing down this tap) must not execute inside it. Tests replace this to observe
  /// the deferral without running the action.
  var preRecordActionScheduler: (@escaping @MainActor () -> Void) -> Void = { work in
    DispatchQueue.main.async { work() }
  }
  private var onSessionEnded: (@MainActor () -> Void)?
  /// `.automation` when an automation started this session; its run gets the file.
  private var routing: PostCaptureRouting = .standard

  // Annotation overlay
  private var annotationToolbarWindow: RecordingAnnotationToolbarWindow?
  private var annotationOverlayWindow: RecordingAnnotationOverlayWindow?

  // Click highlight overlay
  private var clickHighlightWindow: MouseClickHighlightWindow?
  private var clickHighlightService: MouseClickHighlightService?

  // Keystroke overlay
  private var keystrokeOverlayWindow: KeystrokeOverlayWindow?
  private var keystrokeMonitorService: KeystrokeMonitorService?

  private var cameraOverlayWindow: RecordingCameraOverlayWindow?
  private var studioCameraWriter: RecordingCameraWriter?
  /// Prevents macOS App Nap / background QoS throttling while the pre-record overlay is interactive.
  private var preRecordActivity: NSObjectProtocol?
  private var isLiveDragging = false
  private var isLiveResizing = false
  /// Caps live drag geometry at one apply per display frame (reused from All-in-One).
  private lazy var liveUpdateCoalescer = AllInOneLiveRegionUpdateCoalescer { [weak self] rect in
    self?.applyLiveOverlayUpdate(rect)
  }

  private struct ToolbarConfiguration {
    let format: VideoFormat
    let quality: VideoQuality
    let maxResolution: RecordingMaxResolution
    let captureAudio: Bool
    let captureMicrophone: Bool
    let microphoneDeviceID: String
    let captureCamera: Bool
    let cameraDeviceID: String
    let outputMode: RecordingOutputMode
    let showCursor: Bool
    let highlightClicks: Bool
    let showKeystrokes: Bool
    let dimNonSelectedArea: Bool
  }

  init(shortcutKeyTap: RecordingShortcutKeyTap? = nil) {
    self.shortcutKeyTap = shortcutKeyTap ?? RecordingShortcutKeyTap()
    // Live-apply the dim preference while recording so toggling it in Settings (or the
    // toolbar options) takes effect immediately, mirroring the hover-bar live toggle.
    NotificationCenter.default.addObserver(
      self,
      selector: #selector(dimPreferenceDidChange),
      name: UserDefaults.didChangeNotification,
      object: nil
    )
    recorder.onStreamStoppedUnexpectedly = { [weak self] in
      self?.stopFromStatusItem()
    }
  }

  private let tempCaptureManager = TempCaptureManager.shared

  private var includeOwnAppInScreenshots: Bool {
    UserDefaults.standard.bool(forKey: PreferencesKeys.screenshotIncludeOwnApp)
  }

  private var showsCursorInScreenshots: Bool {
    UserDefaults.standard.object(forKey: PreferencesKeys.screenshotShowCursor) as? Bool ?? false
  }

  private var includeOwnAppInRecordings: Bool {
    UserDefaults.standard.bool(forKey: PreferencesKeys.recordingIncludeOwnApp)
  }

  private func recordingCaptureExclusionConfiguration()
    -> (excludeOwnApplication: Bool, excludedWindowIDs: [CGWindowID]) {
    let excludeOwnApplication = !includeOwnAppInRecordings
    if excludeOwnApplication {
      return (true, [])
    }

    // Toolbar and region overlays register as `.recordingControls`.
    let windowIDs = CaptureChromeWindowRegistry.shared.windowIDs(roles: [.recordingControls])
    return (false, windowIDs.sorted())
  }

  // MARK: - Recording Area Persistence

  /// Save recording area rect to UserDefaults
  private func saveLastAreaRect(_ rect: CGRect) {
    let rectDict: [String: CGFloat] = [
      "x": rect.origin.x,
      "y": rect.origin.y,
      "width": rect.width,
      "height": rect.height,
    ]
    UserDefaults.standard.set(rectDict, forKey: PreferencesKeys.recordingLastAreaRect)
  }

  /// Load last recording area rect from UserDefaults
  func loadLastAreaRect() -> CGRect? {
    guard let rectDict = UserDefaults.standard.dictionary(forKey: PreferencesKeys.recordingLastAreaRect),
          let x = rectDict["x"] as? CGFloat,
          let y = rectDict["y"] as? CGFloat,
          let width = rectDict["width"] as? CGFloat,
          let height = rectDict["height"] as? CGFloat else {
      return nil
    }

    let rect = CGRect(x: x, y: y, width: width, height: height)

    // Validate rect is still visible on current screens
    guard isRectVisibleOnScreen(rect) else {
      return nil
    }

    return rect
  }

  /// Check if rect is visible on any connected screen
  private func isRectVisibleOnScreen(_ rect: CGRect) -> Bool {
    for screen in NSScreen.screens {
      if screen.frame.intersects(rect) {
        return true
      }
    }
    return false
  }

  /// Whether the floating recording controls bar should be shown during recording.
  /// Shared source of truth with `AppStatusBarController` via `RecordingToolbarPreferences`.
  private var isHoverBarVisiblePreference: Bool {
    RecordingToolbarPreferences.hoverBarVisible()
  }

  // MARK: - Public API

  func stopFromStatusItem() {
    DiagnosticLogger.shared.log(.debug, .recording, "Stop requested from status item", context: [
      "recorderState": "\(recorder.state)",
    ])
    // A `snapzy record` recording has no toolbar; it keeps its file for the CLI.
    if HeadlessRecordingService.shared.isActive {
      HeadlessRecordingService.shared.stopFromUser()
      return
    }
    switch recorder.state {
    case .recording, .paused:
      stopRecording()
    case .preparing:
      cancel()
    case .idle, .stopping:
      break
    }
  }

  /// Toggle pen/annotations overlay from global shortcut.
  func togglePenFromShortcut() {
    guard isActive, let toolbarWindow else { return }
    toolbarWindow.annotationState.isAnnotationEnabled.toggle()
  }

  /// Restart/Re-record from global shortcut.
  func restartFromShortcut() {
    guard isActive else { return }
    requestRestartRecording()
  }

  /// Cancel/Delete current recording from global shortcut.
  func deleteFromShortcut() {
    guard isActive else { return }
    requestDeleteRecording()
  }

  /// Start recording flow after area selection
  func showToolbar(
    for rect: CGRect,
    captureMode: RecordingCaptureMode = .area,
    windowTarget: WindowCaptureTarget? = nil,
    initialOutputMode: RecordingOutputMode? = nil,
    autoStartRecording: Bool = false,
    routing: PostCaptureRouting = .standard,
    onSessionEnded: (@MainActor () -> Void)? = nil
  ) {
    guard !isActive else {
      DiagnosticLogger.shared.log(.debug, .recording, "Recording toolbar request ignored: coordinator active")
      AutomationRunner.shared.abandon(routing: routing)
      onSessionEnded?()
      return
    }
    isActive = true
    self.onSessionEnded = onSessionEnded
    self.routing = routing
    presentToolbar(
      for: rect,
      captureMode: captureMode,
      windowTarget: windowTarget,
      configuration: nil
    )
    if let initialOutputMode {
      toolbarWindow?.outputMode = initialOutputMode
    }
    // An automation decides whether it receives a video or a GIF.
    if let spec = AutomationRunner.shared.pendingAutomation(for: routing)?.captureSpec {
      toolbarWindow?.outputMode = spec.recordingOutput == .gif ? .gif : .video
    }
    if autoStartRecording {
      startRecording()
    }
  }

  private static let escapeKeyCode: UInt16 = 53

  private func setupEscapeMonitors() {
    removeEscapeMonitors()

    localEscapeMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
      if self?.handlePreRecordKeyEvent(event) == true {
        return nil
      }
      return event
    }

    globalEscapeMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] event in
      guard let self, self.isPreRecordKeyEvent(event) else { return }
      let generation = self.recordingGeneration
      DispatchQueue.main.async { [weak self] in
        guard let self, self.recordingGeneration == generation else { return }
        _ = self.handlePreRecordKeyEvent(event)
      }
    }

    // The toolbar never becomes key while another app is frontmost, so local
    // monitors are not called and the global monitor above cannot suppress the
    // keystroke (and can silently stop delivering events after sleep/wake or long
    // uptime). Let the tap consume the toggle key and passively observe Escape
    // without swallowing it so Escape still cancels if the global monitor dies.
    shortcutKeyTap.shouldConsume = { [weak self] event in
      self?.consumePreRecordKeyFromTap(event) ?? false
    }
    shortcutKeyTap.start()
  }

  /// A capture-area selection overlay (⇧⌘4) can be presented ON TOP of the pre-record toolbar.
  /// It is the topmost overlay, so it must win Escape (LIFO dismissal). Our app-level `NSEvent`
  /// monitor fires before the overlay's key-window `keyDown`, so we must explicitly yield Escape
  /// to it while it is presenting instead of consuming the event ourselves.
  private var isCaptureAreaOverlayPresenting: Bool {
    AreaSelectionController.shared.isPresenting
  }

  private func isPreRecordKeyEvent(_ event: NSEvent) -> Bool {
    if event.keyCode == Self.escapeKeyCode { // Escape key — yield to a topmost capture-area overlay
      return !isCaptureAreaOverlayPresenting
    }
    return isApplicationToggleEvent(event)
  }

  /// Whether the pre-record session handles this key-down — the consume decision the
  /// key tap applies. Side-effect free so it can be evaluated before acting on the key.
  private func shouldConsumePreRecordKeyEvent(_ event: NSEvent) -> Bool {
    if event.keyCode == Self.escapeKeyCode { // Escape key
      // LIFO: let a topmost capture-area overlay handle Escape first. Do not consume it here.
      return !isCaptureAreaOverlayPresenting
    }

    guard isApplicationToggleEvent(event) else { return false }
    // LIFO: a topmost capture overlay we do not own (e.g. a ⇧⌘4 screenshot selection
    // presenting over the pre-record toolbar) keeps its session — replacing it here would
    // strand the screenshot flow. Mirrors the Escape yield above.
    if isCaptureAreaOverlayPresenting,
       AreaSelectionController.shared.selectionMode != .recording {
      return false
    }
    return true
  }

  @discardableResult
  private func handlePreRecordKeyEvent(_ event: NSEvent) -> Bool {
    guard shouldConsumePreRecordKeyEvent(event) else { return false }
    if event.keyCode == Self.escapeKeyCode {
      handleEscapeKey()
    } else {
      toggleApplicationCaptureMode()
    }
    return true
  }

  /// Tap path: decide synchronously (cheap, side-effect free) and defer the action. The
  /// tap callback blocks every keystroke system-wide until it returns, and the toggle
  /// action restarts selection and calls `removeEscapeMonitors()`, which stops the very
  /// tap that is delivering this event.
  ///
  /// The tap consumes only the application toggle. Escape is observed passively and left
  /// unconsumed (`false`): it types nothing into the app beneath, and swallowing it would
  /// break Esc in the frontmost app (leave fullscreen, close a sheet), while observing it
  /// here ensures Escape still cancels even when AppKit's global monitor stops firing after
  /// sleep/wake or extended uptime.
  private func consumePreRecordKeyFromTap(_ event: NSEvent) -> Bool {
    guard shouldConsumePreRecordKeyEvent(event) else {
      return false
    }
    let isRepeat = event.isARepeat
    if event.keyCode == Self.escapeKeyCode {
      if !isRepeat {
        let generation = recordingGeneration
        preRecordActionScheduler { [weak self] in
          self?.performPreRecordEscape(generation: generation)
        }
      }
      return false
    }
    preRecordActionScheduler { [weak self] in
      self?.performPreRecordToggle(isRepeat: isRepeat)
    }
    return true
  }

  /// Deferred Escape counterpart of `consumePreRecordKeyFromTap`. Guarded by
  /// `recordingGeneration` so a duplicate delivery from the local/global monitor (or a
  /// session that already cancelled/started) is a no-op.
  private func performPreRecordEscape(generation: UUID) {
    guard isActive, recordingGeneration == generation else { return }
    guard toolbarWindow != nil, !isCaptureAreaOverlayPresenting else { return }
    handleEscapeKey()
  }

  /// Deferred counterpart of `consumePreRecordKeyFromTap`. State may have moved on since
  /// the key was consumed, so the guards are re-checked. Auto-repeats are swallowed by the
  /// tap (no stray characters) but must not re-toggle the mode.
  private func performPreRecordToggle(isRepeat: Bool) {
    guard !isRepeat, isActive else { return }
    guard recorder.state == .idle, !isStartingRecording, toolbarWindow != nil else { return }
    toggleApplicationCaptureMode()
  }

  #if DEBUG
    /// Test-only: the consume decision the pre-record key tap applies to a key-down.
    func testShouldConsumePreRecordKeyEvent(_ event: NSEvent) -> Bool {
      shouldConsumePreRecordKeyEvent(event)
    }
  #endif

  private func isApplicationToggleEvent(_ event: NSEvent) -> Bool {
    guard recorder.state == .idle, !isStartingRecording else { return false }
    guard toolbarWindow != nil else { return false }
    return CaptureOverlayShortcutSettings.matchesRecordingApplicationCaptureShortcut(event)
  }

  private func toggleApplicationCaptureMode() {
    guard let toolbarWindow else { return }
    let nextMode: RecordingCaptureMode = toolbarWindow.captureMode == .application ? .area : .application
    toolbarWindow.captureMode = nextMode
    handleCaptureModeChange(nextMode)
  }

  /// Handle ESC key before recording starts.
  private func handleEscapeKey() {
    cancel()
  }

  private func removeEscapeMonitors() {
    if let monitor = localEscapeMonitor {
      NSEvent.removeMonitor(monitor)
      localEscapeMonitor = nil
    }
    if let monitor = globalEscapeMonitor {
      NSEvent.removeMonitor(monitor)
      globalEscapeMonitor = nil
    }
    shortcutKeyTap.shouldConsume = nil
    shortcutKeyTap.stop()
  }

  func cancel() {
    recordingGeneration = UUID()
    DiagnosticLogger.shared.log(.info, .recording, "Recording coordinator cancel requested", context: [
      "isActive": "\(isActive)",
      "recorderState": "\(recorder.state)",
    ])
    Task {
      await recorder.cancelRecording()
      cleanup()
    }
  }

  private func presentToolbar(
    for rect: CGRect,
    captureMode: RecordingCaptureMode,
    windowTarget: WindowCaptureTarget?,
    configuration: ToolbarConfiguration?
  ) {
    DiagnosticLogger.shared.log(.info, .recording, "Recording toolbar shown", context: [
      "mode": captureMode.rawValue,
      "rect": "\(Int(rect.width))x\(Int(rect.height))",
      "origin": "\(Int(rect.origin.x)),\(Int(rect.origin.y))",
      "windowTarget": windowTarget == nil ? "false" : "true",
    ])

    updateSelectedTarget(
      rect: rect,
      captureMode: captureMode,
      windowTarget: windowTarget,
      syncToolbarMode: false
    )

    let toolbar = RecordingToolbarWindow(anchorRect: rect)
    configureToolbarCallbacks(toolbar)
    applyToolbarConfiguration(configuration, to: toolbar)
    toolbar.captureMode = captureMode
    toolbarWindow = toolbar

    showRegionOverlay(for: rect, interactionEnabled: captureMode != .application)
    beginPreRecordActivityIfNeeded()
    setupEscapeMonitors()
  }

  private func beginPreRecordActivityIfNeeded() {
    guard preRecordActivity == nil else { return }
    preRecordActivity = ProcessInfo.processInfo.beginActivity(
      options: [.userInitiatedAllowingIdleSystemSleep, .latencyCritical],
      reason: "Recording area interactive framing"
    )
  }

  private func endPreRecordActivity() {
    guard let preRecordActivity else { return }
    ProcessInfo.processInfo.endActivity(preRecordActivity)
    self.preRecordActivity = nil
  }

  private func configureToolbarCallbacks(_ toolbar: RecordingToolbarWindow) {
    toolbar.onRecord = { [weak self] in
      self?.startRecording()
    }
    toolbar.onCapture = { [weak self] in
      self?.captureScreenshot()
    }
    toolbar.onCancel = { [weak self] in
      self?.cancel()
    }
    toolbar.onDelete = { [weak self] in
      self?.requestDeleteRecording()
    }
    toolbar.onRestart = { [weak self] in
      self?.requestRestartRecording()
    }
    toolbar.onStop = { [weak self] in
      self?.stopRecording()
    }
    toolbar.onCaptureModeChanged = { [weak self] mode in
      self?.handleCaptureModeChange(mode)
    }
  }

  private func currentToolbarConfiguration() -> ToolbarConfiguration? {
    guard let toolbarWindow else { return nil }
    return ToolbarConfiguration(
      format: toolbarWindow.selectedFormat,
      quality: toolbarWindow.selectedQuality,
      maxResolution: toolbarWindow.selectedMaxResolution,
      captureAudio: toolbarWindow.captureAudio,
      captureMicrophone: toolbarWindow.captureMicrophone,
      microphoneDeviceID: toolbarWindow.microphoneDeviceID,
      captureCamera: toolbarWindow.captureCamera,
      cameraDeviceID: toolbarWindow.cameraDeviceID,
      outputMode: toolbarWindow.outputMode,
      showCursor: toolbarWindow.state.showCursor,
      highlightClicks: toolbarWindow.state.highlightClicks,
      showKeystrokes: toolbarWindow.state.showKeystrokes,
      dimNonSelectedArea: toolbarWindow.state.dimNonSelectedArea
    )
  }

  private func applyToolbarConfiguration(
    _ configuration: ToolbarConfiguration?,
    to toolbar: RecordingToolbarWindow
  ) {
    if let configuration {
      toolbar.selectedFormat = configuration.format
      toolbar.selectedQuality = configuration.quality
      toolbar.selectedMaxResolution = configuration.maxResolution
      toolbar.captureAudio = configuration.captureAudio
      toolbar.captureMicrophone = configuration.captureMicrophone
      toolbar.microphoneDeviceID = configuration.microphoneDeviceID
      toolbar.captureCamera = configuration.captureCamera
      toolbar.cameraDeviceID = configuration.cameraDeviceID
      toolbar.outputMode = configuration.outputMode
      toolbar.state.showCursor = configuration.showCursor
      toolbar.state.highlightClicks = configuration.highlightClicks
      toolbar.state.showKeystrokes = configuration.showKeystrokes
      toolbar.state.dimNonSelectedArea = configuration.dimNonSelectedArea
      return
    }

    if let formatString = UserDefaults.standard.string(forKey: PreferencesKeys.recordingFormat),
       let format = VideoFormat(rawValue: formatString) {
      toolbar.selectedFormat = format
    }
  }

  private func updateSelectedTarget(
    rect: CGRect,
    captureMode: RecordingCaptureMode,
    windowTarget: WindowCaptureTarget?,
    syncToolbarMode: Bool = true
  ) {
    liveUpdateCoalescer.discardPending()
    isLiveDragging = false
    isLiveResizing = false
    selectedRect = rect
    selectedWindowTarget = windowTarget
    if RecordingDisplaySelectionLogic.shouldSaveLastArea(for: captureMode) {
      saveLastAreaRect(rect)
    }

    let interactionEnabled = captureMode != .application
    for overlay in regionOverlayWindows {
      overlay.updateLiveSizeLabel(nil)
      overlay.updateHighlightRect(rect)
      overlay.setInteractionEnabledIfNeeded(interactionEnabled)
    }

    if syncToolbarMode {
      if toolbarWindow?.captureMode != captureMode {
        toolbarWindow?.captureMode = captureMode
      }
      toolbarWindow?.updateAnchorRect(rect)
      toolbarWindow?.endLiveDrag()
    }
  }

  private func beginLiveDragIfNeeded(isResize: Bool) {
    if isResize {
      isLiveResizing = true
    }
    guard !isLiveDragging else { return }
    isLiveDragging = true
    toolbarWindow?.beginLiveDrag(
      hideToolbar: RecordingToolbarPreferences.hideAreaToolbarWhileDragging()
    )
  }

  /// Coalesced per-frame path for drag/resize events — updates overlay layers and moves the
  /// toolbar via GPU `layer.transform` (or skips while hidden when the hide-on-drag option is on).
  private func applyLiveOverlayUpdate(_ rect: CGRect) {
    AllInOnePerfProbe.record("live.apply")
    selectedRect = rect
    let sizeText = isLiveResizing ? "\(Int(rect.width.rounded())) × \(Int(rect.height.rounded()))" : nil
    for overlay in regionOverlayWindows {
      overlay.updateHighlightRect(rect, liveSizeLabel: sizeText)
    }
    toolbarWindow?.updateAnchorRect(rect)
  }

  /// Finalize a drag/resize: flush pending coalesced rect, persist, and commit/restore toolbar.
  private func finalizeDragOrResize() {
    liveUpdateCoalescer.flush()
    let wasDragging = isLiveDragging
    isLiveDragging = false
    isLiveResizing = false
    for overlay in regionOverlayWindows {
      overlay.updateLiveSizeLabel(nil)
    }
    guard let rect = selectedRect else { return }
    if RecordingDisplaySelectionLogic.shouldSaveLastArea(for: toolbarWindow?.captureMode ?? .area) {
      saveLastAreaRect(rect)
    }
    toolbarWindow?.updateAnchorRect(rect)
    if wasDragging {
      toolbarWindow?.endLiveDrag()
    }
  }

  private func handleSelectionResult(
    _ selection: AreaSelectionResult?,
    configuration: ToolbarConfiguration?,
    cancellationLog: String
  ) {
    guard let selection else {
      DiagnosticLogger.shared.log(.info, .recording, cancellationLog)
      cleanup()
      return
    }

    let captureMode: RecordingCaptureMode
    let windowTarget: WindowCaptureTarget?
    switch selection.target {
    case .rect:
      captureMode = .area
      windowTarget = nil
    case .display:
      captureMode = .fullscreen
      windowTarget = nil
    case .window(let target):
      captureMode = .application
      windowTarget = target
    }

    presentToolbar(
      for: selection.rect,
      captureMode: captureMode,
      windowTarget: windowTarget,
      configuration: configuration
    )
  }

  private func restartSelection(for mode: RecordingCaptureMode) {
    let configuration = currentToolbarConfiguration()
    DiagnosticLogger.shared.log(.info, .recording, "Recording selection restart requested", context: [
      "mode": mode.rawValue,
      "hasToolbar": "\(toolbarWindow != nil)",
    ])

    removeEscapeMonitors()
    closePreRecordUI()

    let applicationConfiguration = AreaSelectionApplicationConfiguration(
      prefetchedContentTask: captureManager.prefetchShareableContent(),
      excludeOwnApplication: !includeOwnAppInRecordings
    )

    if mode == .fullscreen {
      // Stay on the display the user already picked (a display click, or an area mostly on
      // it); fall back to the active screen only when nothing is selected yet.
      let fullscreenRect = RecordingDisplaySelectionLogic.displayFrame(
        bestMatching: selectedRect,
        screenFrames: NSScreen.screens.map(\.frame)
      ) ?? ScreenUtility.activeScreen().frame
      presentToolbar(
        for: fullscreenRect,
        captureMode: .fullscreen,
        windowTarget: nil,
        configuration: configuration
      )
      return
    }

    AreaSelectionController.shared.startSelection(
      mode: .recording,
      backdrops: [:],
      applicationConfiguration: applicationConfiguration,
      initialInteractionMode: mode == .application ? .applicationWindow : .manualRegion
    ) { [weak self] selection in
      guard let self else { return }
      handleSelectionResult(
        selection,
        configuration: configuration,
        cancellationLog: "Recording reselection cancelled"
      )
    }
  }

  private func closePreRecordUI() {
    endPreRecordActivity()
    liveUpdateCoalescer.invalidate()
    isLiveDragging = false
    isLiveResizing = false
    for overlay in regionOverlayWindows {
      overlay.close()
    }
    regionOverlayWindows.removeAll()

    toolbarWindow?.onRecord = nil
    toolbarWindow?.onCapture = nil
    toolbarWindow?.onCancel = nil
    toolbarWindow?.onDelete = nil
    toolbarWindow?.onRestart = nil
    toolbarWindow?.onStop = nil
    toolbarWindow?.onCaptureModeChanged = nil
    toolbarWindow?.onAnnotateButtonOffsetChanged = nil
    toolbarWindow?.close()
    toolbarWindow = nil
  }

  /// Handle capture mode toggle between area and fullscreen
  private func handleCaptureModeChange(_ mode: RecordingCaptureMode) {
    DiagnosticLogger.shared.log(.info, .recording, "Recording capture mode changed", context: [
      "mode": "\(mode)",
    ])

    switch mode {
    case .fullscreen:
      restartSelection(for: .fullscreen)
    case .area:
      restartSelection(for: .area)
    case .application:
      restartSelection(for: .application)
    }
  }

  // MARK: - Discard Confirmation

  private enum DiscardAction: String {
    case restart
    case delete
  }

  /// Recordings shorter than this are discarded without asking, so a quick retake stays one click.
  private static let discardConfirmationMinimumSeconds = 3

  /// Guards against stacking alerts when the button or shortcut is triggered again while one is open.
  private var isConfirmingDiscard = false

  private func requestRestartRecording() {
    guard confirmDiscardIfNeeded(.restart) else { return }
    restartRecording()
  }

  private func requestDeleteRecording() {
    guard confirmDiscardIfNeeded(.delete) else { return }
    deleteRecording()
  }

  /// Asks the user before throwing away a recording in progress.
  /// The recording is paused while the alert is up so the wait doesn't end up in the video.
  /// Returns `true` when the caller may go ahead and discard.
  private func confirmDiscardIfNeeded(_ action: DiscardAction) -> Bool {
    guard !isConfirmingDiscard else { return false }
    guard recorder.state == .recording || recorder.state == .paused,
          recorder.elapsedSeconds >= Self.discardConfirmationMinimumSeconds else {
      return true
    }

    isConfirmingDiscard = true
    defer { isConfirmingDiscard = false }

    let pausedForAlert = recorder.state == .recording
    if pausedForAlert {
      recorder.pauseRecording()
    }

    let alert = NSAlert()
    alert.alertStyle = .warning
    switch action {
    case .restart:
      alert.messageText = L10n.Recording.restartConfirmTitle
      alert.informativeText = L10n.Recording.restartConfirmMessage
    case .delete:
      alert.messageText = L10n.Recording.deleteConfirmTitle
      alert.informativeText = L10n.Recording.deleteConfirmMessage
    }
    // Safe choice first so Return keeps the recording; Escape also maps to it.
    let keepButton = alert.addButton(withTitle: L10n.Recording.keepRecordingButton)
    keepButton.keyEquivalent = "\r"
    let discardButton = alert.addButton(
      withTitle: action == .restart ? L10n.Recording.restartConfirmButton : L10n.Recording.deleteConfirmButton
    )
    discardButton.keyEquivalent = ""
    discardButton.hasDestructiveAction = true
    // The toolbar floats at pop-up-menu level; keep the alert above it.
    alert.window.level = NSWindow.Level(rawValue: NSWindow.Level.popUpMenu.rawValue + 1)
    NSApp.activate(ignoringOtherApps: true)

    let confirmed = alert.runModal() == .alertSecondButtonReturn
    DiagnosticLogger.shared.log(.info, .recording, "Recording discard confirmation answered", context: [
      "action": action.rawValue,
      "confirmed": "\(confirmed)",
      "elapsedSeconds": "\(recorder.elapsedSeconds)",
    ])

    if !confirmed, pausedForAlert, isActive, recorder.state == .paused {
      recorder.resumeRecording()
    }
    return confirmed && isActive
  }

  /// Delete current recording and close
  private func deleteRecording() {
    recordingGeneration = UUID()
    DiagnosticLogger.shared.log(.info, .recording, "Recording delete requested", context: [
      "recorderState": "\(recorder.state)",
    ])
    Task {
      await recorder.cancelRecording()
      SoundManager.play("Funk")
      cleanup()
    }
  }

  /// Restart recording from scratch (cancel current and start new)
  private func restartRecording() {
    guard let rect = selectedRect, let window = toolbarWindow else {
      DiagnosticLogger.shared.log(.warning, .recording, "Recording restart ignored: missing selection or toolbar")
      return
    }

    recordingGeneration = UUID()
    let generation = recordingGeneration
    let savedFormat = window.selectedFormat
    let savedQuality = window.selectedQuality
    let maxResolution = window.selectedMaxResolution
    let savedCaptureAudio = window.state.isSystemAudioCaptureActive
    let savedCaptureMicrophone = window.state.isMicrophoneCaptureActive
    let savedMicrophoneDeviceID = window.microphoneDeviceID
    let savedCaptureCamera = window.captureCamera
    let savedCameraDeviceID = window.cameraDeviceID
    let savedShowCursor = window.state.showCursor
    DiagnosticLogger.shared.log(.info, .recording, "Recording restart requested", context: [
      "format": savedFormat.rawValue,
      "quality": savedQuality.rawValue,
      "systemAudio": "\(savedCaptureAudio)",
      "microphone": "\(savedCaptureMicrophone)",
      "microphoneDevice": savedMicrophoneDeviceID,
      "camera": "\(savedCaptureCamera)",
      "cameraDevice": savedCameraDeviceID,
      "showCursor": "\(savedShowCursor)",
      "rect": "\(Int(rect.width))x\(Int(rect.height))",
    ])

    Task {
      guard isCurrentRecordingStart(generation, window: window) else { return }
      // Cancel current recording
      await recorder.cancelRecording()
      guard isCurrentRecordingStart(generation, window: window) else { return }

      // Small delay to ensure cleanup completes
      try? await Task.sleep(nanoseconds: 100_000_000) // 0.1s
      guard isCurrentRecordingStart(generation, window: window) else { return }

      // Re-prepare and start recording with same settings
      do {
        var fps = UserDefaults.standard.integer(forKey: PreferencesKeys.recordingFPS)
        if fps == 0 { fps = 30 }

        guard let saveDirectory = self.resolveSaveDirectoryForOperation() else {
          DiagnosticLogger.shared.log(.warning, .recording, "Recording restart blocked: no save directory access")
          self.showSaveLocationPermissionAlert()
          return
        }

        let exclusionConfig = self.recordingCaptureExclusionConfiguration()

        let savePlan = try self.tempCaptureManager.makeRecordingSavePlan(
          exportDirectory: saveDirectory,
          saveOverride: AutomationRunner.shared.saveToExportOverride(for: self.routing)
        )

        try await recorder.prepareRecording(
          rect: rect,
          windowTarget: self.selectedWindowTarget,
          format: savedFormat,
          quality: savedQuality,
          fps: fps,
          maxResolution: maxResolution,
          captureSystemAudio: savedCaptureAudio,
          captureMicrophone: savedCaptureMicrophone,
          microphoneDeviceID: savedMicrophoneDeviceID,
          showCursor: savedShowCursor,
          studioRecording: self.isStudioRecordingActive(for: window),
          saveDirectory: savePlan.finalDirectory,
          processingDirectory: savePlan.processingDirectory,
          excludeDesktopIcons: DesktopIconManager.shared.isIconHidingEnabled,
          excludeDesktopWidgets: DesktopIconManager.shared.isWidgetHidingEnabled,
          excludeOwnApplication: exclusionConfig.excludeOwnApplication,
          excludedWindowIDs: exclusionConfig.excludedWindowIDs,
          context: self.selectedWindowTarget
            .map { CaptureContext.fromPID($0.ownerPID, windowTitle: $0.title) } ?? CaptureContext.fromFrontmostApp()
        )

        guard isCurrentRecordingStart(generation, window: window) else { return }
        try await self.setupCameraOverlay(
          for: rect,
          enabled: savedCaptureCamera,
          deviceID: savedCameraDeviceID
        )
        guard isCurrentRecordingStart(generation, window: window) else { return }
        try await recorder.startRecording()
        guard isCurrentRecordingStart(generation, window: window) else { return }
        removeEscapeMonitors()
        guard await completeRecordingStart(for: rect) else { return }
        DiagnosticLogger.shared.log(.info, .recording, "Recording restart completed")

        // Play sound to indicate restart
        SoundManager.play("Purr")

      } catch let error as RecordingError {
        guard isCurrentRecordingStart(generation, window: window) else { return }
        DiagnosticLogger.shared.logError(.recording, error, "Recording restart failed")
        if !showErrorAlert(error) {
          cancel()
        }
      } catch {
        guard isCurrentRecordingStart(generation, window: window) else { return }
        DiagnosticLogger.shared.logError(.recording, error, "Recording restart failed (generic)")
        if !showErrorAlert(.setupFailed(error.localizedDescription)) {
          cancel()
        }
      }
    }
  }

  // MARK: - Private

  private func showRegionOverlay(for rect: CGRect, interactionEnabled: Bool) {
    for screen in NSScreen.screens {
      let overlay = RecordingRegionOverlayWindow(screen: screen, highlightRect: rect)
      overlay.interactionDelegate = self
      overlay.setInteractionEnabled(interactionEnabled)
      overlay.orderFrontRegardless()
      regionOverlayWindows.append(overlay)
    }
  }

  /// Re-applies the dim and area-border preferences to the live region overlays when
  /// they change. Only acts while actively recording — the pre-record selection always
  /// keeps its dim and handles for selection feedback, regardless of the preferences.
  @objc private func dimPreferenceDidChange() {
    guard recorder.state.isPauseResumeEligible, !regionOverlayWindows.isEmpty else { return }
    let dimNonSelectedArea = RecordingToolbarPreferences.dimNonSelectedArea()
    let showAreaBorder = RecordingToolbarPreferences.showAreaBorder()
    for overlay in regionOverlayWindows {
      overlay.setDimEnabled(dimNonSelectedArea)
      overlay.setRecordingFrameEnabled(showAreaBorder)
    }
  }

  /// Switches the region overlays from selection chrome to the recording look.
  private func applyRecordingOverlayAppearance() {
    endPreRecordActivity()
    liveUpdateCoalescer.invalidate()
    isLiveDragging = false
    isLiveResizing = false
    let dimNonSelectedArea = RecordingToolbarPreferences.dimNonSelectedArea()
    let showAreaBorder = RecordingToolbarPreferences.showAreaBorder()
    for overlay in regionOverlayWindows {
      overlay.updateLiveSizeLabel(nil)
      overlay.hideBorder()
      overlay.setInteractionEnabled(false)
      overlay.setDimEnabled(dimNonSelectedArea)
      overlay.setRecordingFrameEnabled(showAreaBorder)
    }
  }

  private func startRecording() {
    guard let rect = selectedRect, let window = toolbarWindow else {
      DiagnosticLogger.shared.log(.warning, .recording, "Start recording ignored: missing selection or toolbar")
      return
    }
    guard beginRecordingStartAttempt(source: "toolbar") else { return }
    let generation = recordingGeneration

    let format = window.selectedFormat
    DiagnosticLogger.shared.log(.info, .recording, "Start recording", context: [
      "format": format.rawValue,
      "rect": "\(Int(rect.width))x\(Int(rect.height))",
    ])

    // Get FPS from preferences (default 30)
    var fps = UserDefaults.standard.integer(forKey: PreferencesKeys.recordingFPS)
    if fps == 0 { fps = 30 }

    // Get quality from preferences (default high)
    let qualityString = UserDefaults.standard.string(forKey: PreferencesKeys.recordingQuality) ?? "high"
    let quality = VideoQuality(rawValue: qualityString) ?? .high
    let maxResolution = window.selectedMaxResolution

    let captureSystemAudio = window.state.isSystemAudioCaptureActive
    let showCursor = window.state.showCursor

    // Get microphone setting from toolbar (disabled for GIF output which has no audio)
    let captureMicrophone = window.state.isMicrophoneCaptureActive
    let microphoneDeviceID = window.microphoneDeviceID
    let captureCamera = window.captureCamera
    let cameraDeviceID = window.cameraDeviceID
    DiagnosticLogger.shared.log(.debug, .recording, "Recording options resolved", context: [
      "quality": quality.rawValue,
      "fps": "\(fps)",
      "systemAudio": "\(captureSystemAudio)",
      "microphone": "\(captureMicrophone)",
      "microphoneDevice": microphoneDeviceID,
      "camera": "\(captureCamera)",
      "cameraDevice": cameraDeviceID,
      "showCursor": "\(showCursor)",
    ])

    guard let saveDirectory = resolveSaveDirectoryForOperation() else {
      DiagnosticLogger.shared.log(.warning, .recording, "Recording start blocked: no save directory access")
      finishRecordingStartAttempt()
      showSaveLocationPermissionAlert()
      return
    }

    // Save selected format to preferences
    UserDefaults.standard.set(format.rawValue, forKey: PreferencesKeys.recordingFormat)

    Task {
      guard isCurrentRecordingStart(generation, window: window) else { return }
      do {
        let exclusionConfig = self.recordingCaptureExclusionConfiguration()
        DiagnosticLogger.shared.log(.debug, .recording, "Recording capture exclusion resolved", context: [
          "excludeOwnApp": "\(exclusionConfig.excludeOwnApplication)",
          "excludedWindows": "\(exclusionConfig.excludedWindowIDs.count)",
        ])

        let savePlan = try self.tempCaptureManager.makeRecordingSavePlan(
          exportDirectory: saveDirectory,
          saveOverride: AutomationRunner.shared.saveToExportOverride(for: self.routing)
        )

        try await recorder.prepareRecording(
          rect: rect,
          windowTarget: self.selectedWindowTarget,
          format: format,
          quality: quality,
          fps: fps,
          maxResolution: maxResolution,
          captureSystemAudio: captureSystemAudio,
          captureMicrophone: captureMicrophone,
          microphoneDeviceID: microphoneDeviceID,
          showCursor: showCursor,
          studioRecording: self.isStudioRecordingActive(for: window),
          saveDirectory: savePlan.finalDirectory,
          processingDirectory: savePlan.processingDirectory,
          excludeDesktopIcons: DesktopIconManager.shared.isIconHidingEnabled,
          excludeDesktopWidgets: DesktopIconManager.shared.isWidgetHidingEnabled,
          excludeOwnApplication: exclusionConfig.excludeOwnApplication,
          excludedWindowIDs: exclusionConfig.excludedWindowIDs,
          context: self.selectedWindowTarget
            .map { CaptureContext.fromPID($0.ownerPID, windowTitle: $0.title) } ?? CaptureContext.fromFrontmostApp()
        )

        guard isCurrentRecordingStart(generation, window: window) else { return }
        try await self.setupCameraOverlay(
          for: rect,
          enabled: captureCamera,
          deviceID: cameraDeviceID
        )
        guard isCurrentRecordingStart(generation, window: window) else { return }
        try await recorder.startRecording()
        guard isCurrentRecordingStart(generation, window: window) else { return }
        removeEscapeMonitors()

        // Swap the selection chrome for the recording look: no handles, no interaction,
        // dim and area border per preference.
        applyRecordingOverlayAppearance()

        guard await completeRecordingStart(for: rect) else { return }

      } catch let error as RecordingError {
        guard isCurrentRecordingStart(generation, window: window) else { return }
        DiagnosticLogger.shared.logError(.recording, error, "Recording setup failed")
        finishRecordingStartAttempt()
        if case .alreadyActive = error { return }
        if !showErrorAlert(error) {
          cancel()
        }
      } catch {
        guard isCurrentRecordingStart(generation, window: window) else { return }
        DiagnosticLogger.shared.logError(.recording, error, "Recording setup failed (generic)")
        finishRecordingStartAttempt()
        if !showErrorAlert(.setupFailed(error.localizedDescription)) {
          cancel()
        }
      }
    }
  }

  @discardableResult
  private func showErrorAlert(_ error: RecordingError) -> Bool {
    DiagnosticLogger.shared.log(.error, .recording, "Error alert shown", context: ["error": error.localizedDescription])
    let alert = NSAlert()
    alert.messageText = L10n.Recording.failedTitle
    alert.informativeText = error.localizedDescription
    alert.alertStyle = .warning

    if case .cameraPermissionDenied = error {
      alert.messageText = L10n.Camera.accessRequiredTitle
      alert.informativeText = L10n.Camera.recordingMessage
      alert.addButton(withTitle: L10n.Common.openSystemSettings)
      alert.addButton(withTitle: L10n.Common.cancel)

      if alert.runModal() == .alertFirstButtonReturn,
         let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Camera") {
        NSWorkspace.shared.open(url)
      }
      return false
    } else if case .microphonePermissionDenied = error {
      alert.messageText = L10n.Microphone.accessRequiredTitle
      alert.informativeText = L10n.Microphone.recordingMessage
      alert.addButton(withTitle: L10n.Common.openSystemSettings)
      alert.addButton(withTitle: L10n.Microphone.continueWithoutMic)
      alert.addButton(withTitle: L10n.Common.cancel)

      let response = alert.runModal()
      switch response {
      case .alertFirstButtonReturn:
        // Open System Settings > Privacy & Security > Microphone
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone") {
          NSWorkspace.shared.open(url)
        }
        return false
      case .alertSecondButtonReturn:
        // Continue recording without microphone
        startRecordingWithoutMicrophone()
        return true
      default:
        return false
      }
    } else {
      alert.addButton(withTitle: L10n.Common.ok)
      alert.runModal()
      return false
    }
  }

  private func startRecordingWithoutMicrophone() {
    guard let rect = selectedRect, let window = toolbarWindow else {
      DiagnosticLogger.shared.log(.warning, .recording, "Microphone retry ignored: missing selection or toolbar")
      return
    }
    guard beginRecordingStartAttempt(source: "microphone-retry") else { return }
    let generation = recordingGeneration

    // Disable microphone and retry
    window.captureMicrophone = false
    DiagnosticLogger.shared.log(.info, .recording, "Retrying recording without microphone")

    let format = window.selectedFormat
    var fps = UserDefaults.standard.integer(forKey: PreferencesKeys.recordingFPS)
    if fps == 0 { fps = 30 }
    let qualityString = UserDefaults.standard.string(forKey: PreferencesKeys.recordingQuality) ?? "high"
    let quality = VideoQuality(rawValue: qualityString) ?? .high
    let maxResolution = window.selectedMaxResolution
    let captureSystemAudio = window.state.isSystemAudioCaptureActive
    let showCursor = window.state.showCursor
    let captureCamera = window.captureCamera
    let cameraDeviceID = window.cameraDeviceID

    guard let saveDirectory = resolveSaveDirectoryForOperation() else {
      DiagnosticLogger.shared.log(.warning, .recording, "Microphone retry blocked: no save directory access")
      finishRecordingStartAttempt()
      showSaveLocationPermissionAlert()
      return
    }

    Task {
      guard isCurrentRecordingStart(generation, window: window) else { return }
      do {
        let exclusionConfig = self.recordingCaptureExclusionConfiguration()

        let savePlan = try self.tempCaptureManager.makeRecordingSavePlan(
          exportDirectory: saveDirectory,
          saveOverride: AutomationRunner.shared.saveToExportOverride(for: self.routing)
        )

        try await recorder.prepareRecording(
          rect: rect,
          windowTarget: self.selectedWindowTarget,
          format: format,
          quality: quality,
          fps: fps,
          maxResolution: maxResolution,
          captureSystemAudio: captureSystemAudio,
          captureMicrophone: false,
          showCursor: showCursor,
          studioRecording: self.isStudioRecordingActive(for: window),
          saveDirectory: savePlan.finalDirectory,
          processingDirectory: savePlan.processingDirectory,
          excludeDesktopIcons: DesktopIconManager.shared.isIconHidingEnabled,
          excludeDesktopWidgets: DesktopIconManager.shared.isWidgetHidingEnabled,
          excludeOwnApplication: exclusionConfig.excludeOwnApplication,
          excludedWindowIDs: exclusionConfig.excludedWindowIDs,
          context: self.selectedWindowTarget
            .map { CaptureContext.fromPID($0.ownerPID, windowTitle: $0.title) } ?? CaptureContext.fromFrontmostApp()
        )
        try await self.setupCameraOverlay(
          for: rect,
          enabled: captureCamera,
          deviceID: cameraDeviceID
        )
        guard isCurrentRecordingStart(generation, window: window) else { return }
        try await recorder.startRecording()
        guard isCurrentRecordingStart(generation, window: window) else { return }
        removeEscapeMonitors()

        applyRecordingOverlayAppearance()
        guard await completeRecordingStart(for: rect) else { return }
        DiagnosticLogger.shared.log(.info, .recording, "Microphone retry recording started")
      } catch let error as RecordingError {
        guard isCurrentRecordingStart(generation, window: window) else { return }
        DiagnosticLogger.shared.logError(.recording, error, "Microphone retry recording failed")
        finishRecordingStartAttempt()
        if case .alreadyActive = error { return }
        if !showErrorAlert(error) {
          cancel()
        }
      } catch {
        guard isCurrentRecordingStart(generation, window: window) else { return }
        DiagnosticLogger.shared.logError(.recording, error, "Microphone retry recording failed (generic)")
        finishRecordingStartAttempt()
        if !showErrorAlert(.setupFailed(error.localizedDescription)) {
          cancel()
        }
      }
    }
  }

  private func stopRecording() {
    recordingGeneration = UUID()
    // Capture output mode before cleanup closes the toolbar
    let outputMode = toolbarWindow?.state.outputMode ?? .video
    // Taken before cleanup, which abandons a routing still attached to the session.
    let routing = self.routing
    self.routing = .standard

    if let window = cameraOverlayWindow {
      recorder.updateStudioCameraLayout(window.studioLayout)
    }

    Task {
      let url = await recorder.stopRecording()
      DiagnosticLogger.shared.log(.info, .recording, "Recording stopped", context: [
        "hasOutput": "\(url != nil)",
        "outputMode": "\(outputMode)",
      ])
      if url == nil {
        DiagnosticLogger.shared.log(.warning, .recording, "Recording stop completed without output URL")
      }

      // Dismiss recording UI immediately (status bar, area overlay, etc.)
      cleanup()

      guard let url else {
        AutomationRunner.shared.abandon(routing: routing)
        return
      }
      // Before GIF conversion / Studio flatten (seconds): a folder watch on the
      // export folder must never pick up the half-finished file or its GIF.
      AutomationFileOriginTracker.shared.markWritten([url, url.deletingPathExtension().appendingPathExtension("gif")])
      do {
        // Play sound
        SoundManager.play("Glass")

        if case .automation = routing {
          await completeAutomationRecording(videoURL: url, outputMode: outputMode, routing: routing)
        } else if outputMode == .gif {
          // GIF mode: add to QuickAccess immediately with processing state
          await handleGIFConversion(videoURL: url)
        } else if RecordingStudioFlattenJob.needsFlatten(RecordingMetadataStore.load(for: url)) {
          await handleStudioFlatten(videoURL: url)
        } else {
          // Video mode: normal post-capture flow
          await PostCaptureActionHandler.shared.handleVideoCapture(url: url)
        }
      }
    }
  }

  /// Automation recordings skip Quick Access and the after-capture actions: the
  /// automation's steps decide. GIF output and studio flatten still run first.
  private func completeAutomationRecording(
    videoURL: URL,
    outputMode: RecordingOutputMode,
    routing: PostCaptureRouting
  ) async {
    guard case .automation(let runID) = routing else { return }
    var output = videoURL
    if outputMode == .gif {
      do {
        output = try await GIFConverter.convert(videoURL: videoURL, onProgress: { _ in })
        SandboxFileAccessManager.shared.withScopedAccess(to: videoURL.deletingLastPathComponent()) {
          try? FileManager.default.removeItem(at: videoURL)
          try? RecordingMetadataStore.delete(for: videoURL)
        }
      } catch {
        // Keep the video: the run still gets a file (steps for GIFs skip it).
        DiagnosticLogger.shared.logError(.recording, error, "Automation GIF conversion failed; delivering video")
      }
    } else if RecordingStudioFlattenJob.needsFlatten(RecordingMetadataStore.load(for: videoURL)) {
      var fps = UserDefaults.standard.integer(forKey: PreferencesKeys.recordingFPS)
      if fps == 0 { fps = 30 }
      _ = await RecordingStudioFlattenJob.run(url: videoURL, frameRate: fps) { _ in }
    }
    await AutomationRunner.shared.complete(runID: runID, capturedURLs: [output])
  }

  /// Studio recording: show the card as processing while the cursor is burned back
  /// into the shared file, then run the usual post-capture actions on it.
  private func handleStudioFlatten(videoURL: URL) async {
    let quickAccess = QuickAccessManager.shared
    let itemId = await quickAccess.addVideo(url: videoURL)?.id
    if let itemId {
      quickAccess.updateProcessingState(id: itemId, state: .processing(progress: 0))
    }
    var fps = UserDefaults.standard.integer(forKey: PreferencesKeys.recordingFPS)
    if fps == 0 { fps = 30 }

    let outcome = await RecordingStudioFlattenJob.run(url: videoURL, frameRate: fps) { progress in
      guard let itemId else { return }
      quickAccess.updateProcessingState(id: itemId, state: .processing(progress: progress))
    }

    if let itemId {
      switch outcome {
      case .flattened:
        let thumbnail = await ThumbnailGenerator.generate(from: videoURL).thumbnail
        quickAccess.updateItemURL(id: itemId, newURL: videoURL, newThumbnail: thumbnail)
      case .keptOriginal:
        quickAccess.updateProcessingState(id: itemId, state: .failed)
      }
    }
    // Deliver the file either way; a failed flatten keeps the cursor-less recording.
    // Keep the card non-idle until post-capture routing (including any Ask Where to
    // Save panel) finishes so auto-dismiss cannot delete the temp file mid-prompt.
    await PostCaptureActionHandler.shared.handleVideoCapture(url: videoURL, skipQuickAccess: true)
    if let itemId {
      switch outcome {
      case .flattened:
        quickAccess.updateProcessingState(id: itemId, state: .idle)
      case .keptOriginal:
        Task {
          try? await Task.sleep(nanoseconds: 2_000_000_000)
          quickAccess.updateProcessingState(id: itemId, state: .idle)
        }
      }
    }
  }

  /// Studio recording applies to video output with a visible cursor only.
  private func isStudioRecordingActive(for window: RecordingToolbarWindow) -> Bool {
    window.state.isStudioRecordingActive
  }

  /// Handle GIF conversion: add to QuickAccess with progress, convert, and update
  private func handleGIFConversion(videoURL: URL) async {
    DiagnosticLogger.shared.log(
      .info,
      .recording,
      "GIF conversion started",
      context: ["file": videoURL.lastPathComponent]
    )
    let quickAccess = QuickAccessManager.shared
    let sourceAccess = SandboxFileAccessManager.shared.beginAccessingURL(videoURL)
    let outputDirectoryAccess = SandboxFileAccessManager.shared.beginAccessingURL(
      videoURL.deletingLastPathComponent()
    )
    defer {
      sourceAccess.stop()
      outputDirectoryAccess.stop()
    }

    // Add video to QuickAccess immediately with processing state. Nil when
    // Quick Access is disabled; the conversion still runs without a card.
    let itemId = await quickAccess.addVideo(url: videoURL)?.id

    if let itemId {
      quickAccess.updateProcessingState(id: itemId, state: .processing(progress: 0))
    }

    // Run GIF conversion
    do {
      let gifURL = try await GIFConverter.convert(
        videoURL: videoURL,
        onProgress: { progress in
          guard let itemId else { return }
          quickAccess.updateProcessingState(id: itemId, state: .processing(progress: progress))
        }
      )

      if let itemId {
        // Generate thumbnail from GIF
        let thumbnail = SandboxFileAccessManager.shared.withScopedAccess(to: gifURL) {
          NSImage(contentsOf: gifURL)
        }

        // Update the QuickAccess item with GIF URL
        quickAccess.updateItemURL(id: itemId, newURL: gifURL, newThumbnail: thumbnail)
      }

      // Run remaining post-capture actions (Ask Where to Save, clipboard copy, etc.) on the final GIF.
      // Keep the card processing until routing returns so auto-dismiss cannot delete the temp GIF mid-prompt.
      // skipQuickAccess: item is already in QuickAccess from addVideo() above
      await PostCaptureActionHandler.shared.handleVideoCapture(url: gifURL, skipQuickAccess: true)

      if let itemId {
        quickAccess.updateProcessingState(id: itemId, state: .idle)
      }

      // Delete the original video file
      SandboxFileAccessManager.shared.withScopedAccess(to: videoURL.deletingLastPathComponent()) {
        do {
          try FileManager.default.removeItem(at: videoURL)
          DiagnosticLogger.shared.log(.debug, .recording, "GIF source video deleted", context: [
            "file": videoURL.lastPathComponent,
          ])
        } catch {
          DiagnosticLogger.shared.logError(.recording, error, "Failed to delete GIF source video", context: [
            "file": videoURL.lastPathComponent,
          ])
        }
        try? RecordingMetadataStore.delete(for: videoURL)
      }

    } catch {
      DiagnosticLogger.shared.logError(.recording, error, "GIF conversion failed")
      // On failure, keep the video as-is and clear processing state
      guard let itemId else { return }
      quickAccess.updateProcessingState(id: itemId, state: .failed)

      // Auto-clear failure state after 2 seconds
      Task {
        try? await Task.sleep(nanoseconds: 2_000_000_000)
        quickAccess.updateProcessingState(id: itemId, state: .idle)
      }
    }
  }

  /// Capture a screenshot of the selected area and close the toolbar
  private func captureScreenshot() {
    guard let rect = selectedRect else { return }
    DiagnosticLogger.shared.log(.info, .recording, "Screenshot during recording", context: [
      "rect": "\(Int(rect.width))x\(Int(rect.height))",
    ])

    guard let saveDirectory = resolveSaveDirectoryForOperation() else {
      DiagnosticLogger.shared.log(.warning, .recording, "Screenshot during recording blocked: no save directory access")
      showSaveLocationPermissionAlert()
      return
    }

    // Hide overlay windows and toolbar so they don't appear in the screenshot
    for overlay in regionOverlayWindows {
      overlay.orderOut(nil)
    }
    toolbarWindow?.orderOut(nil)

    let captureManager = ScreenCaptureManager.shared
    let excludeDesktopIcons = DesktopIconManager.shared.isIconHidingEnabled
    let excludeDesktopWidgets = DesktopIconManager.shared.isWidgetHidingEnabled
    let prefetchedContentTask = captureManager.prefetchShareableContent(
      includeDesktopWindows: excludeDesktopIcons || excludeDesktopWidgets
    )

    // Resolve save directory based on auto-save toggle
    let actualSaveDirectory = tempCaptureManager.resolveSaveDirectory(
      for: .screenshot,
      exportDirectory: saveDirectory
    )

    Task {
      await Task.yield()

      let result: CaptureResult = if let selectedWindowTarget {
        await captureManager.captureWindow(
          target: selectedWindowTarget,
          saveDirectory: actualSaveDirectory,
          showCursor: showsCursorInScreenshots,
          excludeDesktopIcons: excludeDesktopIcons,
          excludeDesktopWidgets: excludeDesktopWidgets,
          excludeOwnApplication: !includeOwnAppInScreenshots,
          prefetchedContentTask: prefetchedContentTask
        )
      } else {
        await captureManager.captureArea(
          rect: rect,
          saveDirectory: actualSaveDirectory,
          showCursor: showsCursorInScreenshots,
          excludeDesktopIcons: excludeDesktopIcons,
          excludeDesktopWidgets: excludeDesktopWidgets,
          excludeOwnApplication: !includeOwnAppInScreenshots,
          prefetchedContentTask: prefetchedContentTask
        )
      }

      switch result {
      case .success:
        DiagnosticLogger.shared.log(.info, .recording, "Screenshot during recording captured")
        SoundManager.playScreenshotCapture()
      // PostCaptureActionHandler is triggered automatically via
      // ScreenCaptureManager.captureCompletedPublisher → ScreenCaptureViewModel
      case .failure(let error):
        DiagnosticLogger.shared.logError(.recording, error, "Screenshot during recording failed")
        let alert = NSAlert()
        alert.messageText = L10n.Recording.screenshotFailedTitle
        alert.informativeText = error.localizedDescription
        alert.alertStyle = .warning
        alert.addButton(withTitle: L10n.Common.ok)
        alert.runModal()
      }

      cleanup()
    }
  }

  private func cleanup() {
    recordingGeneration = UUID()
    DiagnosticLogger.shared.log(.debug, .recording, "Recording cleanup", context: [
      "regionOverlays": "\(regionOverlayWindows.count)",
      "hasToolbar": "\(toolbarWindow != nil)",
      "hasAnnotationOverlay": "\(annotationOverlayWindow != nil)",
      "hasClickHighlight": "\(clickHighlightWindow != nil)",
      "hasKeystrokeOverlay": "\(keystrokeOverlayWindow != nil)",
      "hasCameraOverlay": "\(cameraOverlayWindow != nil)",
    ])
    finishRecordingStartAttempt()
    // Remove escape monitors
    removeEscapeMonitors()

    // Close click highlight overlay
    cleanupClickHighlightOverlay()

    // Close keystroke overlay
    cleanupKeystrokeOverlay()

    // Close annotation windows
    cleanupAnnotationOverlay()

    cleanupCameraOverlay()

    // Close region overlay windows
    closePreRecordUI()
    selectedRect = nil
    selectedWindowTarget = nil
    isActive = false
    // Deleted or cancelled before a file was saved.
    AutomationRunner.shared.abandon(routing: routing)
    routing = .standard
    let sessionEndHandler = onSessionEnded
    onSessionEnded = nil
    sessionEndHandler?()
  }

  private func setupCameraOverlay(
    for rect: CGRect,
    enabled: Bool,
    deviceID: String
  ) async throws {
    guard enabled else {
      cleanupCameraOverlay()
      return
    }

    guard await RecordingCameraDeviceProvider.requestAccessIfNeeded() else {
      throw RecordingError.cameraPermissionDenied
    }

    if let cameraOverlayWindow {
      await registerCameraOverlay(cameraOverlayWindow)
      return
    }

    do {
      let shape = toolbarWindow?.cameraShape ?? RecordingCameraSettingsProvider.storedShape()
      let sizePreset = toolbarWindow?.cameraSize ?? RecordingCameraSettingsProvider.storedSize()
      let isMirrored = toolbarWindow?.cameraMirrored ?? RecordingCameraSettingsProvider.storedMirrored()

      let window = try RecordingCameraOverlayWindow(
        recordingRect: rect,
        deviceID: deviceID,
        shape: shape,
        sizePreset: sizePreset,
        isMirrored: isMirrored
      )
      window.onConfigurationChanged = { [weak self, weak window] newShape, newSize, newMirrored in
        self?.toolbarWindow?.cameraShape = newShape
        self?.toolbarWindow?.cameraSize = newSize
        self?.toolbarWindow?.cameraMirrored = newMirrored
        if let window { self?.recorder.updateStudioCameraLayout(window.studioLayout) }
      }
      window.onCloseRequested = { [weak self] in
        self?.toolbarWindow?.state.captureCamera = false
        UserDefaults.standard.set(false, forKey: PreferencesKeys.recordingCaptureCamera)
        self?.cleanupCameraOverlay()
      }

      cameraOverlayWindow = window
      window.startPreview()
      await registerCameraOverlay(window)
    } catch {
      DiagnosticLogger.shared.logError(.recording, error, "Camera overlay setup failed")
      throw RecordingError.setupFailed(L10n.Camera.unavailable)
    }
  }

  /// Normal recordings capture the overlay as part of the screen. Studio recordings keep
  /// it out of the stream and write the camera to its own sidecar instead.
  private func registerCameraOverlay(_ window: RecordingCameraOverlayWindow) async {
    if let previous = studioCameraWriter {
      // Restart: the previous writer was cancelled with its recording.
      window.detachRecordingOutput(previous.output)
      studioCameraWriter = nil
    }
    if let toolbarWindow, isStudioRecordingActive(for: toolbarWindow),
       let writer = recorder.makeStudioCameraWriter(layout: window.studioLayout) {
      await recorder.addRuntimeExcludedWindow(windowID: window.overlayWindowID)
      window.attachRecordingOutput(writer.output)
      studioCameraWriter = writer
      DiagnosticLogger.shared.log(.info, .recording, "Studio camera sidecar attached")
    } else {
      await recorder.addExceptedWindow(windowID: window.overlayWindowID)
    }
  }

  private func cleanupCameraOverlay() {
    if let window = cameraOverlayWindow, let writer = studioCameraWriter {
      recorder.updateStudioCameraLayout(window.studioLayout)
      window.detachRecordingOutput(writer.output)
    }
    studioCameraWriter = nil
    cameraOverlayWindow?.close()
    cameraOverlayWindow = nil
  }

  private func beginRecordingStartAttempt(source: String) -> Bool {
    guard !isStartingRecording, recorder.state == .idle else {
      DiagnosticLogger.shared.log(.debug, .recording, "Recording start blocked: recorder busy", context: [
        "source": source,
        "state": "\(recorder.state)",
      ])
      return false
    }

    recordingGeneration = UUID()
    isStartingRecording = true
    toolbarWindow?.state.isPreparingToRecord = true
    return true
  }

  private func finishRecordingStartAttempt() {
    isStartingRecording = false
    toolbarWindow?.state.isPreparingToRecord = false
  }

  private func resolveSaveDirectoryForOperation() -> URL? {
    SandboxFileAccessManager.shared.ensureExportDirectoryForOperation(
      promptMessage: L10n.Recording.chooseSaveLocationMessage
    )
  }

  private func showSaveLocationPermissionAlert() {
    let alert = NSAlert()
    alert.messageText = L10n.Recording.saveLocationAccessRequiredTitle
    alert.informativeText = L10n.Recording.saveLocationAccessRequiredMessage
    alert.alertStyle = .warning
    alert.addButton(withTitle: L10n.Common.ok)
    alert.runModal()
  }

  // MARK: - Recording Overlays

  private func isCurrentRecordingStart(_ generation: UUID, window: RecordingToolbarWindow) -> Bool {
    isActive && recordingGeneration == generation && toolbarWindow === window
  }

  func completeRecordingStart(
    for rect: CGRect,
    registerWindow: (CGWindowID) async -> Void = {
      await ScreenRecordingManager.shared.addExceptedWindow(windowID: $0)
    }
  ) async -> Bool {
    guard isActive, let window = toolbarWindow else { return false }
    let generation = recordingGeneration
    if clickHighlightWindow == nil {
      setupClickHighlightOverlay(for: rect)
    }
    if keystrokeOverlayWindow == nil {
      setupKeystrokeOverlay(for: rect)
    }

    // Switch to status bar
    window.showRecordingStatusBar(recorder: recorder, visible: isHoverBarVisiblePreference)
    window.contentView?.layoutSubtreeIfNeeded()

    // Set up annotation after the status bar has a live hosting view. The anchor reporter can
    // then synchronously seed the current offset, while its later layout updates remain live.
    if annotationOverlayWindow == nil {
      setupAnnotationOverlay(for: rect)
    }

    // Each new recording stream resets its exceptions, even when the overlay
    // windows survive a restart. Register both new and retained overlays.
    for windowID in [
      annotationOverlayWindow?.overlayWindowID,
      clickHighlightWindow?.overlayWindowID,
      keystrokeOverlayWindow?.overlayWindowID,
    ].compactMap({ $0 }) {
      await registerWindow(windowID)
      guard isCurrentRecordingStart(generation, window: window) else { return false }
    }
    finishRecordingStartAttempt()
    return true
  }

  // MARK: - Annotation Overlay

  private func setupAnnotationOverlay(for rect: CGRect) {
    guard let window = toolbarWindow else {
      DiagnosticLogger.shared.log(.warning, .recording, "Annotation overlay setup skipped: toolbar missing")
      return
    }
    let annotationState = window.annotationState

    // Create overlay window covering recording rect
    let overlayWindow = RecordingAnnotationOverlayWindow(
      recordingRect: rect,
      annotationState: annotationState
    )
    overlayWindow.orderFrontRegardless()
    annotationOverlayWindow = overlayWindow
    DiagnosticLogger.shared.log(.info, .recording, "Annotation overlay created", context: [
      "windowID": "\(overlayWindow.overlayWindowID)",
      "rect": "\(Int(rect.width))x\(Int(rect.height))",
    ])

    // Create popover-style annotation toolbar anchored to the status bar
    let toolbarWin = RecordingAnnotationToolbarWindow(annotationState: annotationState)
    toolbarWin.anchorWindow = window
    toolbarWin.anchorButtonCenterXOffset = window.annotateButtonCenterXOffset
    annotationToolbarWindow = toolbarWin

    // Update popover anchor offset when the status-bar anchor reporter reports button position.
    window.onAnnotateButtonOffsetChanged = { [weak toolbarWin] offset in
      toolbarWin?.anchorButtonCenterXOffset = offset
      if annotationState.isAnnotationEnabled {
        if toolbarWin?.isVisible == true {
          toolbarWin?.positionRelativeToAnchor()
        } else {
          toolbarWin?.showPopover()
        }
      }
    }

    // Cover the narrow startup window where annotation was enabled before the popover received
    // its anchor callback (for example, a global shortcut arriving during recording startup).
    if annotationState.isAnnotationEnabled {
      toolbarWin.showPopover()
    }

    // Start auto-clear timer
    annotationState.startCleanupTimer()

  }

  private func cleanupAnnotationOverlay() {
    if annotationOverlayWindow != nil || annotationToolbarWindow != nil {
      DiagnosticLogger.shared.log(.debug, .recording, "Annotation overlay cleanup")
    }
    toolbarWindow?.annotationState.stopCleanupTimer()
    toolbarWindow?.annotationState.isAnnotationEnabled = false

    annotationToolbarWindow?.close()
    annotationToolbarWindow = nil

    annotationOverlayWindow?.close()
    annotationOverlayWindow = nil
  }

  // MARK: - Click Highlight Overlay

  private func setupClickHighlightOverlay(for rect: CGRect) {
    let isEnabled = UserDefaults.standard.object(forKey: PreferencesKeys.recordingHighlightClicks) as? Bool ?? false
    // Studio recordings draw click effects from captured clicks instead (flatten/editor).
    if isEnabled, let window = toolbarWindow, isStudioRecordingActive(for: window) {
      DiagnosticLogger.shared.log(.debug, .recording, "Click highlight overlay skipped for Studio recording")
      return
    }
    guard isEnabled else {
      DiagnosticLogger.shared.log(.debug, .recording, "Click highlight overlay disabled")
      return
    }

    let config = MouseHighlightConfiguration()
    let highlightWindow = MouseClickHighlightWindow(recordingRect: rect, configuration: config)
    highlightWindow.orderFrontRegardless()
    clickHighlightWindow = highlightWindow

    let service = MouseClickHighlightService()
    service.onMouseDown = { [weak highlightWindow] point in
      highlightWindow?.showClickEffect(at: point)
    }
    service.onMouseUp = { [weak highlightWindow] in
      highlightWindow?.dismissClickEffect()
    }
    service.onMouseDragged = { [weak highlightWindow] point in
      highlightWindow?.moveClickEffect(to: point)
    }
    service.start(recordingRect: rect)
    clickHighlightService = service
    DiagnosticLogger.shared.log(.info, .recording, "Click highlight overlay started", context: [
      "windowID": "\(highlightWindow.overlayWindowID)",
    ])

  }

  private func cleanupClickHighlightOverlay() {
    if clickHighlightWindow != nil || clickHighlightService != nil {
      DiagnosticLogger.shared.log(.debug, .recording, "Click highlight overlay cleanup")
    }
    clickHighlightService?.stop()
    clickHighlightService = nil
    clickHighlightWindow?.close()
    clickHighlightWindow = nil
  }

  // MARK: - Keystroke Overlay

  private func setupKeystrokeOverlay(for rect: CGRect) {
    let isEnabled = UserDefaults.standard.object(forKey: PreferencesKeys.recordingShowKeystrokes) as? Bool ?? false
    guard isEnabled else {
      DiagnosticLogger.shared.log(.debug, .recording, "Keystroke overlay disabled")
      return
    }

    let config = KeystrokeOverlayConfiguration()
    let overlayWindow = KeystrokeOverlayWindow(recordingRect: rect, configuration: config)
    overlayWindow.orderFrontRegardless()
    keystrokeOverlayWindow = overlayWindow

    let service = KeystrokeMonitorService()
    service.onKeystroke = { [weak overlayWindow] text in
      overlayWindow?.showKeystroke(text)
    }
    service.start()
    keystrokeMonitorService = service
    DiagnosticLogger.shared.log(.info, .recording, "Keystroke overlay started", context: [
      "windowID": "\(overlayWindow.overlayWindowID)",
    ])

  }

  private func cleanupKeystrokeOverlay() {
    if keystrokeOverlayWindow != nil || keystrokeMonitorService != nil {
      DiagnosticLogger.shared.log(.debug, .recording, "Keystroke overlay cleanup")
    }
    keystrokeMonitorService?.stop()
    keystrokeMonitorService = nil
    keystrokeOverlayWindow?.close()
    keystrokeOverlayWindow = nil
  }

  /// Full update: selected rect + overlays + toolbar + persistence.
  /// Used for non-drag events (reselection, mode changes).
  private func updateSelectedRect(_ rect: CGRect) {
    let captureMode = toolbarWindow?.captureMode == .application ? RecordingCaptureMode
      .area : (toolbarWindow?.captureMode ?? .area)
    updateSelectedTarget(rect: rect, captureMode: captureMode, windowTarget: nil)
  }
}

// MARK: - RecordingRegionOverlayDelegate

extension RecordingCoordinator: RecordingRegionOverlayDelegate {
  func overlayDidRequestReselection(_: RecordingRegionOverlayWindow) {
    restartSelection(for: .area)
  }

  func overlay(_ overlay: RecordingRegionOverlayWindow, didMoveRegionTo rect: CGRect) {
    beginLiveDragIfNeeded(isResize: false)
    liveUpdateCoalescer.submit(rect, from: overlay.contentView)
  }

  func overlayDidFinishMoving(_: RecordingRegionOverlayWindow) {
    // Persist rect and reposition toolbar now that drag is complete
    finalizeDragOrResize()
  }

  func overlay(_: RecordingRegionOverlayWindow, didReselectWithRect rect: CGRect) {
    liveUpdateCoalescer.flush()
    // Full update for reselection — not a continuous drag, so full sync is fine
    updateSelectedRect(rect)
  }

  func overlay(_ overlay: RecordingRegionOverlayWindow, didResizeRegionTo rect: CGRect) {
    beginLiveDragIfNeeded(isResize: true)
    liveUpdateCoalescer.submit(rect, from: overlay.contentView)
  }

  func overlayDidFinishResizing(_: RecordingRegionOverlayWindow) {
    // Persist rect and reposition toolbar now that resize is complete
    finalizeDragOrResize()
  }
}

#if DEBUG || SNAPZY_DRAG_PERF_BENCH
extension RecordingCoordinator {
  /// Opens the pre-record toolbar and region overlays directly for drag benchmarks.
  func perfHarnessEnterPreRecord(rect: CGRect) {
    guard !isActive else { return }
    showToolbar(for: rect, captureMode: .area)
    for overlay in regionOverlayWindows {
      overlay.setInteractionEnabled(false)
    }
  }

  var perfHarnessPrimaryOverlay: RecordingRegionOverlayWindow? { regionOverlayWindows.first }
}
#endif
