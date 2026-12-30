//
//  AllInOneCaptureController.swift
//  Snapzy
//
//  Orchestrates the All-in-One Capture Mode lifecycle:
//    idle -> selecting (crosshair / window / repeat-area) -> framing (editable overlay +
//    Liquid Glass Action Dock + Top Precision Pill) -> executing (handoff to Snapzy engines).
//

import AppKit
import Carbon.HIToolbox
import Foundation

@MainActor
final class AllInOneCaptureController: NSObject {
  static let shared = AllInOneCaptureController()

  /// Executed when the user picks an action on the framed target.
  /// Ownership of `onFinish` (e.g. restoring hidden Snapzy windows) transfers to the executor.
  typealias ActionExecutionHandler = (
    _ action: AllInOneActionKind,
    _ target: AllInOneSelectionTarget,
    _ configuration: AllInOneConfiguration,
    _ onSessionEnded: @escaping @MainActor () -> Void
  ) -> Void

  private enum Phase {
    case idle
    case selecting
    case framing
  }

  private var phase: Phase = .idle
  private var sessionState: AllInOneSessionState?
  private var regionOverlayWindows: [RecordingRegionOverlayWindow] = []
  private var areaBackdrops: [CGDirectDisplayID: AreaSelectionBackdrop] = [:]
  private var actionBarWindow: AllInOneActionBarWindow?

  private var localKeyMonitor: Any?
  private var globalKeyMonitor: Any?
  private let shortcutKeyTap: RecordingShortcutKeyTap
  /// Runs work a key tap decided on, outside the tap callback (matches `RecordingCoordinator`).
  var framingTapActionScheduler: (@escaping @MainActor () -> Void) -> Void = { work in
    DispatchQueue.main.async { work() }
  }
  private var isTransientUIOpen = false

  private var screenChangeObserver: NSObjectProtocol?
  private var spaceChangeObserver: NSObjectProtocol?

  private var onExecuteAction: ActionExecutionHandler?
  private var onSessionCleanup: (@MainActor () -> Void)?

  private let configurationStore: AllInOneConfigurationStore
  /// Prevents macOS App Nap / background QoS throttling while the non-activating overlay is live.
  private var framingActivity: NSObjectProtocol?
  private var isLiveDragging = false
  private var isLiveResizing = false
  /// Caps live drag geometry at one apply per display frame (#900).
  private lazy var liveUpdateCoalescer = AllInOneLiveRegionUpdateCoalescer { [weak self] rect in
    self?.applyLiveRegionUpdate(rect)
  }

  /// Explicit nonisolated deinit avoids back-deployed main-actor executor abort on macOS 13–15 (#668).
  nonisolated deinit {}

  init(
    configurationStore: AllInOneConfigurationStore = .shared,
    shortcutKeyTap: RecordingShortcutKeyTap? = nil
  ) {
    self.configurationStore = configurationStore
    self.shortcutKeyTap = shortcutKeyTap ?? RecordingShortcutKeyTap()
    super.init()
  }

  var isActive: Bool {
    phase != .idle
  }

  // MARK: - Public Lifecycle

  /// Starts All-in-One mode, or cancels if an All-in-One session is already active.
  func toggle(
    prefetchedContentTask: ShareableContentPrefetchTask? = nil,
    excludeOwnApplication: Bool = true,
    onExecuteAction: @escaping ActionExecutionHandler,
    onSessionCleanup: @escaping @MainActor () -> Void
  ) {
    if isActive {
      cancel()
      return
    }
    start(
      prefetchedContentTask: prefetchedContentTask,
      excludeOwnApplication: excludeOwnApplication,
      onExecuteAction: onExecuteAction,
      onSessionCleanup: onSessionCleanup
    )
  }

  func start(
    prefetchedContentTask: ShareableContentPrefetchTask? = nil,
    excludeOwnApplication: Bool = true,
    backdrops: [CGDirectDisplayID: AreaSelectionBackdrop] = [:],
    onExecuteAction: @escaping ActionExecutionHandler,
    onSessionCleanup: @escaping @MainActor () -> Void
  ) {
    guard !isActive else {
      onSessionCleanup()
      return
    }

    // Guard against conflicting exclusive overlay/capture sessions
    if RecordingCoordinator.shared.isActive
        || ScreenRecordingManager.shared.isActive
        || ScrollingCaptureCoordinator.shared.isActive
        || ScreenRulerController.shared.isActive
        || ColorPickerController.shared.isActive {
      DiagnosticLogger.shared.log(.debug, .capture, "All-in-One blocked: another capture/recording session is active")
      onSessionCleanup()
      return
    }

    areaBackdrops = backdrops
    self.onExecuteAction = onExecuteAction
    self.onSessionCleanup = onSessionCleanup

    let config = configurationStore.configuration
    DiagnosticLogger.shared.log(.info, .capture, "All-in-One capture started", context: [
      "entryMode": config.entryMode.rawValue,
    ])

    // Optional power-user mode: reopen last saved selection immediately (like macOS ⇧⌘5)
    if config.entryMode == .restoreLastSelection,
       let lastRect = ScreenshotLastAreaStore.load(),
       lastRect.width >= AllInOneRectMath.defaultMinimumSize,
       lastRect.height >= AllInOneRectMath.defaultMinimumSize {
      enterFraming(target: .rect(lastRect))
      return
    }

    // Default: launch AreaSelectionController crosshair (<150ms pooled window)
    beginInitialSelection(
      initialInteractionMode: .manualRegion,
      prefetchedContentTask: prefetchedContentTask,
      excludeOwnApplication: excludeOwnApplication,
      restoreTargetOnCancel: nil
    )
  }

  func cancel() {
    guard isActive else { return }
    DiagnosticLogger.shared.log(.info, .capture, "All-in-One capture cancelled")

    let cleanup = onSessionCleanup
    tearDownSession(cancelSelectionOverlay: phase == .selecting)
    cleanup?()
  }

  // MARK: - Selection Phase

  private func beginInitialSelection(
    initialInteractionMode: AreaSelectionInteractionMode,
    prefetchedContentTask: ShareableContentPrefetchTask?,
    excludeOwnApplication: Bool,
    restoreTargetOnCancel: AllInOneSelectionTarget?
  ) {
    phase = .selecting
    hideFramingChrome()

    let appConfig = AreaSelectionApplicationConfiguration(
      prefetchedContentTask: prefetchedContentTask ?? ScreenCaptureManager.shared.prefetchShareableContent(),
      excludeOwnApplication: excludeOwnApplication
    )

    // Without a recapture handler, the overlay swaps its backdrop for an invisible live one after
    // any app or Space switch. Framing and the crop keep the first snapshot, so keep it here too.
    var keepFirstSnapshot: AreaSelectionTransitionRecaptureHandler?
    if !areaBackdrops.isEmpty { keepFirstSnapshot = {} }

    // The window re-pick keeps the backdrops too: `A` can switch it back to area mode, and an
    // area is always framed and cropped from the frozen pixels.
    AreaSelectionController.shared.startSelection(
      mode: .screenshot,
      backdrops: areaBackdrops,
      applicationConfiguration: appConfig,
      initialInteractionMode: initialInteractionMode,
      dismissesAfterSelection: true,
      onTransitionRecapture: keepFirstSnapshot,
      allowsRepeatAreaCompletion: true
    ) { [weak self] result in
      guard let self else { return }
      guard self.phase == .selecting else { return }

      guard let result else {
        if let restoreTargetOnCancel {
          // User cancelled a mid-session Window re-pick → return cleanly to prior framing
          self.enterFraming(target: restoreTargetOnCancel)
        } else {
          let cleanup = self.onSessionCleanup
          self.tearDownSession(cancelSelectionOverlay: false)
          cleanup?()
        }
        return
      }

      let mappedTarget: AllInOneSelectionTarget
      switch result.target {
      case .rect(let rect):
        mappedTarget = .rect(rect)
        if self.configurationStore.configuration.rememberLastArea {
          ScreenshotLastAreaStore.save(rect)
        }
      case .window(let windowTarget):
        mappedTarget = .window(windowTarget)
      case .display(let displayID, let frame):
        mappedTarget = .display(displayID, frame: frame)
      }

      self.enterFraming(target: mappedTarget)
    }
  }

  // MARK: - Framing Phase

  private func enterFraming(target: AllInOneSelectionTarget) {
    phase = .framing
    beginFramingActivityIfNeeded()

    let state = AllInOneSessionState(target: target)
    state.hasLastAreaToRecall = hasDistinctLastArea(comparingWith: target)
    self.sessionState = state

    showRegionOverlays(for: target)
    showHUDWindows(for: state)
    installKeyMonitors()
    installEnvironmentObservers()

    DiagnosticLogger.shared.log(.info, .capture, "All-in-One entered framing", context: [
      "scope": target.scope.rawValue,
      "rect": "\(Int(target.rect.width))x\(Int(target.rect.height))",
    ])
  }

  private func showRegionOverlays(for target: AllInOneSelectionTarget) {
    closeRegionOverlays()

    let editable = target.scope == .area
    for screen in NSScreen.screens {
      let overlay = RecordingRegionOverlayWindow(
        screen: screen,
        highlightRect: target.rect,
        chromeRole: .captureOverlay
      )
      if editable, let id = screen.displayID {
        overlay.setFrozenBackdrop(areaBackdrops[id])
      }
      overlay.setMinimumSelectionSize(AllInOneRectMath.defaultMinimumSize)
      overlay.setAllowsShiftAspectLock(true)
      overlay.setLockedAspectRatio(sessionState?.lockedAspectRatio)
      overlay.setMoveAndResizeHandlesVisible(editable)
      overlay.interactionDelegate = self
      overlay.setInteractionEnabled(true)
      overlay.orderFrontRegardless()
      regionOverlayWindows.append(overlay)
    }
  }

  private func closeRegionOverlays() {
    // The display link belongs to an overlay view; drop it (and any pending rect) with them.
    liveUpdateCoalescer.invalidate()
    for overlay in regionOverlayWindows {
      overlay.interactionDelegate = nil
      overlay.close()
    }
    regionOverlayWindows.removeAll()
  }

  private func showHUDWindows(for state: AllInOneSessionState) {
    closeHUDWindows()

    let dock = AllInOneActionBarWindow(
      anchorRect: state.rect,
      state: state,
      store: configurationStore,
      onSelectScope: { [weak self] scope in
        self?.switchScope(to: scope)
      },
      onExecuteAction: { [weak self] action in
        self?.executeAction(action)
      },
      onApplySize: { [weak self] width, height in
        self?.applyExactDimensions(width: width, height: height)
      },
      onSelectAspectPreset: { [weak self] preset in
        self?.applyAspectPreset(preset)
      },
      onToggleAspectLock: { [weak self] in
        self?.toggleAspectRatioLock()
      },
      onCenterOnDisplay: { [weak self] in
        self?.centerSelectionOnCurrentDisplay()
      },
      onRecallLastArea: { [weak self] in
        self?.recallLastArea()
      },
      onInteractiveFocusChanged: { [weak self] isOpen in
        self?.handleInteractiveFocusChanged(isOpen)
      },
      onOpenCustomize: { [weak self] in
        self?.openCustomizePreferences()
      }
    )
    self.actionBarWindow = dock
    dock.presentSmoothly()
  }

  private func hideFramingChrome() {
    endFramingActivity()
    isLiveDragging = false
    isLiveResizing = false
    removeKeyMonitors()
    closeHUDWindows()
    closeRegionOverlays()
  }

  private func beginFramingActivityIfNeeded() {
    guard framingActivity == nil else { return }
    framingActivity = ProcessInfo.processInfo.beginActivity(
      options: [.userInitiatedAllowingIdleSystemSleep, .latencyCritical],
      reason: "All-in-One capture area framing"
    )
  }

  private func endFramingActivity() {
    guard let framingActivity else { return }
    ProcessInfo.processInfo.endActivity(framingActivity)
    self.framingActivity = nil
  }

  private func closeHUDWindows() {
    isTransientUIOpen = false
    sessionState?.dismissTransientUI()

    actionBarWindow?.close()
    actionBarWindow = nil
  }

  // MARK: - Scope & Geometry Mutations

  private func switchScope(to scope: AllInOneTargetScope) {
    guard phase == .framing, let state = sessionState else { return }
    guard scope != state.scope else { return }

    switch scope {
    case .area:
      // Convert current window/display frame into an editable area rectangle
      let editableRect = insetSlightlyIfFullDisplay(state.rect, currentScope: state.scope)
      updateFramedTarget(.rect(editableRect), persistLastArea: false)

    case .window:
      let previousTarget = state.target
      let excludeOwn = !(UserDefaults.standard.object(forKey: PreferencesKeys.screenshotIncludeOwnApp) as? Bool ?? false)
      beginInitialSelection(
        initialInteractionMode: .applicationWindow,
        prefetchedContentTask: nil,
        excludeOwnApplication: excludeOwn,
        restoreTargetOnCancel: previousTarget
      )

    case .fullscreen:
      let screen = containingScreen(for: state.rect)
      let displayID = screen.displayID ?? CGMainDisplayID()
      updateFramedTarget(.display(displayID, frame: screen.frame), persistLastArea: false)
    }
  }

  private func insetSlightlyIfFullDisplay(_ rect: CGRect, currentScope: AllInOneTargetScope) -> CGRect {
    guard currentScope == .fullscreen else { return rect }
    let insetX = min(80, rect.width * 0.1)
    let insetY = min(60, rect.height * 0.1)
    let candidate = rect.insetBy(dx: insetX, dy: insetY)
    return candidate.width >= AllInOneRectMath.defaultMinimumSize && candidate.height >= AllInOneRectMath.defaultMinimumSize
      ? candidate
      : rect
  }

  private func updateFramedTarget(_ newTarget: AllInOneSelectionTarget, persistLastArea: Bool) {
    guard let state = sessionState else { return }
    // A late display-link tick must not overwrite this direct change with a stale drag rect.
    liveUpdateCoalescer.discardPending()
    isLiveDragging = false
    isLiveResizing = false
    let changedScope = state.scope != newTarget.scope
    state.updateTarget(newTarget)
    state.hasLastAreaToRecall = hasDistinctLastArea(comparingWith: newTarget)

    let editable = newTarget.scope == .area
    if !editable {
      state.lockedAspectRatio = nil
    }

    for overlay in regionOverlayWindows {
      if changedScope, !areaBackdrops.isEmpty {
        let backdrop = overlay.screen?.displayID.flatMap { areaBackdrops[$0] }
        overlay.setFrozenBackdrop(editable ? backdrop : nil)
      }
      overlay.setMoveAndResizeHandlesVisible(editable)
      overlay.setLockedAspectRatio(state.lockedAspectRatio)
      overlay.updateLiveSizeLabel(nil)
      overlay.updateHighlightRect(newTarget.rect)
    }
    actionBarWindow?.updateAnchorRect(newTarget.rect)
    actionBarWindow?.endLiveDrag()

    if persistLastArea, case .rect(let rect) = newTarget, configurationStore.configuration.rememberLastArea {
      ScreenshotLastAreaStore.save(rect)
    }
  }

  private func applyExactDimensions(width: CGFloat, height: CGFloat) {
    guard let state = sessionState, state.isEditableArea else { return }
    let desktop = unifiedDesktopFrame()
    let updated = AllInOneRectMath.applyExactSize(
      width: width,
      height: height,
      to: state.rect,
      desktopFrame: desktop,
      minSize: AllInOneRectMath.defaultMinimumSize
    )
    if state.lockedAspectRatio != nil, updated.height > 0 {
      state.lockedAspectRatio = updated.width / updated.height
    }
    updateFramedTarget(.rect(updated), persistLastArea: true)
  }

  private func applyAspectPreset(_ preset: AllInOneAspectRatioPreset) {
    guard let state = sessionState, state.isEditableArea else { return }
    guard let ratio = preset.ratio else {
      state.lockedAspectRatio = nil
      regionOverlayWindows.forEach { $0.setLockedAspectRatio(nil) }
      return
    }
    state.lockedAspectRatio = ratio
    let desktop = unifiedDesktopFrame()
    let updated = AllInOneRectMath.applyAspectRatio(
      ratio,
      to: state.rect,
      desktopFrame: desktop,
      minSize: AllInOneRectMath.defaultMinimumSize
    )
    updateFramedTarget(.rect(updated), persistLastArea: true)
  }

  private func toggleAspectRatioLock() {
    guard let state = sessionState, state.isEditableArea else { return }
    if state.lockedAspectRatio != nil {
      state.lockedAspectRatio = nil
    } else if state.rect.height > 0 {
      state.lockedAspectRatio = state.rect.width / state.rect.height
    }
    regionOverlayWindows.forEach { $0.setLockedAspectRatio(state.lockedAspectRatio) }
  }

  private func centerSelectionOnCurrentDisplay() {
    guard let state = sessionState, state.isEditableArea else { return }
    let screen = containingScreen(for: state.rect)
    let visible = screen.visibleFrame
    let centered = CGRect(
      x: round(visible.midX - state.rect.width / 2),
      y: round(visible.midY - state.rect.height / 2),
      width: state.rect.width,
      height: state.rect.height
    )
    let clamped = AllInOneRectMath.clampMovedRect(centered, to: visible)
    updateFramedTarget(.rect(clamped), persistLastArea: true)
  }

  private func recallLastArea() {
    guard let lastRect = ScreenshotLastAreaStore.load() else { return }
    updateFramedTarget(.rect(lastRect), persistLastArea: false)
  }

  private func openCustomizePreferences() {
    cancel()
    AppStatusBarController.shared.openCaptureAllInOnePreferences()
  }

  // MARK: - Action Execution

  private func executeAction(_ action: AllInOneActionKind) {
    guard phase == .framing, let state = sessionState else { return }
    guard action.isSupported(
      for: state.scope,
      spansMultipleDisplays: state.spansMultipleDisplays
    ) else {
      QuickAccessSound.failed.play()
      return
    }

    let target = state.target
    let config = configurationStore.configuration
    if config.rememberLastArea, case .rect(let rect) = target {
      ScreenshotLastAreaStore.save(rect)
    }

    let executor = onExecuteAction
    let cleanup = onSessionCleanup ?? {}

    DiagnosticLogger.shared.log(.info, .capture, "All-in-One executing action", context: [
      "action": action.rawValue,
      "scope": target.scope.rawValue,
      "rect": "\(Int(target.rect.width))x\(Int(target.rect.height))",
    ])

    // Dismiss HUD + region overlay immediately before handoff; executor owns `cleanup`
    tearDownSession(cancelSelectionOverlay: false)

    if let executor {
      executor(action, target, config, cleanup)
    } else {
      cleanup()
    }
  }

  // MARK: - Keyboard Handling (CGEventTap + Fallback Monitors)

  private func handleInteractiveFocusChanged(_ isOpen: Bool) {
    isTransientUIOpen = isOpen
    if isOpen {
      // Pause single-key tap while typing numeric dimensions or interacting with a dropdown popover
      shortcutKeyTap.stop()
    } else if phase == .framing {
      shortcutKeyTap.start()
    }
  }

  private func installKeyMonitors() {
    removeKeyMonitors()

    localKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
      guard let self else { return event }
      if self.handleFramingKeyEvent(event) {
        return nil
      }
      return event
    }

    globalKeyMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] event in
      guard let self, self.shouldHandleFramingKeyEvent(event) else { return }
      let activeState = self.sessionState
      DispatchQueue.main.async { [weak self, weak activeState] in
        guard let self, let activeState, self.sessionState === activeState else { return }
        _ = self.handleFramingKeyEvent(event)
      }
    }

    shortcutKeyTap.shouldConsume = { [weak self] event in
      self?.handleFramingKeyFromTap(event) ?? false
    }
    shortcutKeyTap.start()
  }

  private func removeKeyMonitors() {
    shortcutKeyTap.shouldConsume = nil
    shortcutKeyTap.stop()

    if let localKeyMonitor {
      NSEvent.removeMonitor(localKeyMonitor)
      self.localKeyMonitor = nil
    }
    if let globalKeyMonitor {
      NSEvent.removeMonitor(globalKeyMonitor)
      self.globalKeyMonitor = nil
    }
  }

  /// Tap path: decide synchronously and defer the action outside the tap callback.
  ///
  /// Escape is observed passively (`false`) so it is not swallowed from the frontmost app,
  /// while still cancelling the session even if AppKit's process-wide global key monitor
  /// stops delivering events after sleep/wake or extended uptime.
  private func handleFramingKeyFromTap(_ event: NSEvent) -> Bool {
    guard phase == .framing, !isTransientUIOpen else { return false }
    if event.keyCode == UInt16(kVK_Escape) {
      if !event.isARepeat {
        let activeState = sessionState
        framingTapActionScheduler { [weak self, weak activeState] in
          guard let self, self.phase == .framing, !self.isTransientUIOpen,
                let activeState, self.sessionState === activeState else { return }
          self.cancel()
        }
      }
      return false
    }
    guard shouldConsumeFromTap(event) else { return false }
    let activeState = sessionState
    framingTapActionScheduler { [weak self, weak activeState] in
      guard let self, let activeState, self.sessionState === activeState else { return }
      _ = self.handleFramingKeyEvent(event)
    }
    return true
  }

  private func shouldConsumeFromTap(_ event: NSEvent) -> Bool {
    guard phase == .framing, !isTransientUIOpen else { return false }
    // Escape is observed passively in handleFramingKeyFromTap (unconsumed); pass ⌘ chords through
    if event.keyCode == UInt16(kVK_Escape) { return false }
    if event.modifierFlags.contains(.command) || event.modifierFlags.contains(.control) {
      return false
    }
    return shouldHandleFramingKeyEvent(event)
  }

  private func shouldHandleFramingKeyEvent(_ event: NSEvent) -> Bool {
    guard phase == .framing else { return false }
    if isTransientUIOpen {
      return event.keyCode == UInt16(kVK_Escape)
    }

    // Escape
    if event.keyCode == UInt16(kVK_Escape) { return true }

    // Ignore Command/Control chords
    let modifiers = event.modifierFlags.intersection([.command, .control, .option, .shift])
    if modifiers.contains(.command) || modifiers.contains(.control) {
      return false
    }

    // Return / Keypad Enter -> primary action
    if (event.keyCode == UInt16(kVK_Return) || event.keyCode == UInt16(kVK_ANSI_KeypadEnter)),
       modifiers.isEmpty {
      return true
    }

    // Arrow keys -> move/resize in Area scope
    if isArrowKey(event.keyCode), sessionState?.isEditableArea == true {
      return true
    }

    // Single-character accelerators (bare key, no ⌘/⌃/⌥)
    if modifiers.intersection([.option, .command, .control]).isEmpty,
       let char = event.charactersIgnoringModifiers?.uppercased(),
       char.count == 1 {
      let config = configurationStore.configuration
      if config.showsTargetScopeSwitcher && (char == "A" || char == "F") {
        return true
      }
      if config.action(forAcceleratorKey: char) != nil {
        return true
      }
    }

    return false
  }

  @discardableResult
  private func handleFramingKeyEvent(_ event: NSEvent) -> Bool {
    guard phase == .framing else { return false }

    if event.keyCode == UInt16(kVK_Escape) {
      if isTransientUIOpen {
        sessionState?.dismissTransientUI()
        return true
      }
      cancel()
      return true
    }

    guard !isTransientUIOpen else { return false }

    let modifiers = event.modifierFlags.intersection([.command, .control, .option, .shift])
    if modifiers.contains(.command) || modifiers.contains(.control) {
      return false
    }

    if (event.keyCode == UInt16(kVK_Return) || event.keyCode == UInt16(kVK_ANSI_KeypadEnter)),
       modifiers.isEmpty {
      let action = configurationStore.configuration.resolvedReturnAction
      executeAction(action)
      return true
    }

    if isArrowKey(event.keyCode), let state = sessionState, state.isEditableArea {
      let step: CGFloat = modifiers.contains(.shift) ? 10 : 1
      let isResize = modifiers.contains(.option)
      var dx: CGFloat = 0
      var dy: CGFloat = 0
      switch Int(event.keyCode) {
      case kVK_LeftArrow: dx = -step
      case kVK_RightArrow: dx = step
      case kVK_UpArrow: dy = step
      case kVK_DownArrow: dy = -step
      default: break
      }
      let updated = AllInOneRectMath.nudgedRect(
        state.rect,
        dx: dx,
        dy: dy,
        isResize: isResize,
        aspectRatio: isResize ? state.lockedAspectRatio : nil,
        desktopFrame: unifiedDesktopFrame(),
        minSize: AllInOneRectMath.defaultMinimumSize
      )
      updateFramedTarget(.rect(updated), persistLastArea: true)
      return true
    }

    if modifiers.intersection([.option, .command, .control]).isEmpty,
       let char = event.charactersIgnoringModifiers?.uppercased(),
       char.count == 1 {
      let config = configurationStore.configuration
      if config.showsTargetScopeSwitcher {
        if char == "A" {
          switchScope(to: .window)
          return true
        }
        if char == "F" {
          switchScope(to: stateScopeToggleFullscreen())
          return true
        }
      }
      if let action = config.action(forAcceleratorKey: char) {
        executeAction(action)
        return true
      }
    }

    return false
  }

  private func stateScopeToggleFullscreen() -> AllInOneTargetScope {
    sessionState?.scope == .fullscreen ? .area : .fullscreen
  }

  private func isArrowKey(_ keyCode: UInt16) -> Bool {
    switch Int(keyCode) {
    case kVK_LeftArrow, kVK_RightArrow, kVK_UpArrow, kVK_DownArrow:
      true
    default:
      false
    }
  }

  // MARK: - Environment Observers & Teardown

  private func installEnvironmentObservers() {
    removeEnvironmentObservers()

    screenChangeObserver = NotificationCenter.default.addObserver(
      forName: NSApplication.didChangeScreenParametersNotification,
      object: nil,
      queue: .main
    ) { [weak self] _ in
      Task { @MainActor in
        guard let self, self.phase == .framing else { return }
        self.cancel()
      }
    }

    spaceChangeObserver = NSWorkspace.shared.notificationCenter.addObserver(
      forName: NSWorkspace.activeSpaceDidChangeNotification,
      object: nil,
      queue: .main
    ) { [weak self] _ in
      Task { @MainActor in
        guard let self, self.phase == .framing else { return }
        self.actionBarWindow?.orderFrontRegardless()
      }
    }
  }

  private func removeEnvironmentObservers() {
    if let screenChangeObserver {
      NotificationCenter.default.removeObserver(screenChangeObserver)
      self.screenChangeObserver = nil
    }
    if let spaceChangeObserver {
      NSWorkspace.shared.notificationCenter.removeObserver(spaceChangeObserver)
      self.spaceChangeObserver = nil
    }
  }

  private func tearDownSession(cancelSelectionOverlay: Bool) {
    phase = .idle
    endFramingActivity()
    isLiveDragging = false
    isLiveResizing = false
    removeKeyMonitors()
    removeEnvironmentObservers()
    closeHUDWindows()
    closeRegionOverlays()
    sessionState = nil
    areaBackdrops.removeAll()
    onExecuteAction = nil
    onSessionCleanup = nil
    NSCursor.arrow.set()

    if cancelSelectionOverlay {
      AreaSelectionController.shared.cancelSelection()
    }
  }

  // MARK: - Geometry Helpers

  private func hasDistinctLastArea(comparingWith target: AllInOneSelectionTarget) -> Bool {
    guard let last = ScreenshotLastAreaStore.load() else { return false }
    if case .rect(let current) = target {
      let sameOrigin = abs(current.origin.x - last.origin.x) < 2 && abs(current.origin.y - last.origin.y) < 2
      let sameSize = abs(current.width - last.width) < 2 && abs(current.height - last.height) < 2
      return !(sameOrigin && sameSize)
    }
    return true
  }

  private func unifiedDesktopFrame() -> CGRect {
    NSScreen.screens.reduce(CGRect.null) { $0.union($1.frame) }
  }

  private func containingScreen(for rect: CGRect) -> NSScreen {
    let intersecting = NSScreen.screens.filter { !$0.frame.intersection(rect).isNull && !$0.frame.intersection(rect).isEmpty }
    if let best = intersecting.max(by: { a, b in
      let areaA = a.frame.intersection(rect).width * a.frame.intersection(rect).height
      let areaB = b.frame.intersection(rect).width * b.frame.intersection(rect).height
      return areaA < areaB
    }) {
      return best
    }
    return ScreenUtility.activeScreen()
  }
}

// MARK: - RecordingRegionOverlayDelegate

extension AllInOneCaptureController: RecordingRegionOverlayDelegate {
  func overlayDidRequestReselection(_ overlay: RecordingRegionOverlayWindow) {
    // Clicking outside starts an immediate new drag handled by didReselectWithRect
  }

  func overlay(_ overlay: RecordingRegionOverlayWindow, didMoveRegionTo rect: CGRect) {
    beginLiveDragIfNeeded(isResize: false)
    liveUpdateCoalescer.submit(rect, from: overlay.contentView)
  }

  func overlayDidFinishMoving(_ overlay: RecordingRegionOverlayWindow) {
    // Apply the last rect of the gesture before committing, or the commit sees a stale frame.
    liveUpdateCoalescer.flush()
    endLiveDrag()
    commitLiveRegionUpdate()
  }

  func overlay(_ overlay: RecordingRegionOverlayWindow, didResizeRegionTo rect: CGRect) {
    beginLiveDragIfNeeded(isResize: true)
    liveUpdateCoalescer.submit(rect, from: overlay.contentView)
  }

  func overlayDidFinishResizing(_ overlay: RecordingRegionOverlayWindow) {
    liveUpdateCoalescer.flush()
    endLiveDrag()
    commitLiveRegionUpdate()
  }

  func overlay(_ overlay: RecordingRegionOverlayWindow, didReselectWithRect rect: CGRect) {
    // Reselect drags stream through `didResizeRegionTo`; land their last rect first so a
    // too-small reselect keeps the same live result as before coalescing.
    liveUpdateCoalescer.flush()
    endLiveDrag()
    guard rect.width >= AllInOneRectMath.defaultMinimumSize,
          rect.height >= AllInOneRectMath.defaultMinimumSize else {
      return
    }
    sessionState?.lockedAspectRatio = nil
    updateFramedTarget(.rect(rect), persistLastArea: true)
  }

  func overlayDidDoubleClickInsideSelection(_ overlay: RecordingRegionOverlayWindow) {
    guard let action = configurationStore.configuration.doubleClickAction.resolvedActionKind else {
      return
    }
    executeAction(action)
  }

  private func beginLiveDragIfNeeded(isResize: Bool) {
    if isResize {
      isLiveResizing = true
    }
    guard !isLiveDragging else { return }
    isLiveDragging = true
    if let state = sessionState, state.isEditingDimensions || state.hasOpenPopover {
      state.dismissTransientUI()
    }
    actionBarWindow?.beginLiveDrag(
      hideToolbar: RecordingToolbarPreferences.hideAreaToolbarWhileDragging()
    )
  }

  private func endLiveDrag() {
    let wasDragging = isLiveDragging
    isLiveDragging = false
    isLiveResizing = false
    for overlay in regionOverlayWindows {
      overlay.updateLiveSizeLabel(nil)
    }
    if let state = sessionState {
      state.syncLiveDimensionsIfNeeded()
      actionBarWindow?.updateAnchorRect(state.rect)
    }
    if wasDragging {
      actionBarWindow?.endLiveDrag()
    }
  }

  private func liveResizeBadgeText(for rect: CGRect, state: AllInOneSessionState) -> String {
    let unit = configurationStore.configuration.dimensionUnit
    let multiplier: CGFloat = unit == .pixels ? state.resolvedDisplayScaleFactor(for: rect) : 1.0
    let w = max(1, Int((rect.width * multiplier).rounded()))
    let h = max(1, Int((rect.height * multiplier).rounded()))
    return "\(w) × \(h) \(unit.suffix)"
  }

  private func applyLiveRegionUpdate(_ rect: CGRect) {
    guard let state = sessionState else { return }
    AllInOnePerfProbe.record("live.apply")
    state.updateTarget(.rect(rect), publishLiveDimensions: !isLiveDragging)
    let sizeText = isLiveResizing ? liveResizeBadgeText(for: rect, state: state) : nil
    for overlay in regionOverlayWindows {
      overlay.updateHighlightRect(rect, liveSizeLabel: sizeText)
    }
    actionBarWindow?.updateAnchorRect(rect)
  }

  private func commitLiveRegionUpdate() {
    guard let state = sessionState else { return }
    state.hasLastAreaToRecall = hasDistinctLastArea(comparingWith: state.target)
    if case .rect(let rect) = state.target, configurationStore.configuration.rememberLastArea {
      ScreenshotLastAreaStore.save(rect)
    }
  }
}

#if DEBUG || SNAPZY_DRAG_PERF_BENCH
// MARK: - Perf Harness Hooks

extension AllInOneCaptureController {
  /// Frames `rect` directly, skipping the crosshair, for `AllInOneDragPerfHarness`.
  func perfHarnessEnterFraming(rect: CGRect, persistLastArea: Bool = false) {
    guard !isActive else { return }
    if persistLastArea, configurationStore.configuration.rememberLastArea {
      ScreenshotLastAreaStore.save(rect)
    }
    enterFraming(target: .rect(rect))
    // Real pointer input would mix into the scripted drags, so the overlays ignore the mouse.
    for overlay in regionOverlayWindows {
      overlay.setInteractionEnabled(false)
    }
  }

  var perfHarnessSessionState: AllInOneSessionState? { sessionState }
  var perfHarnessPrimaryOverlay: RecordingRegionOverlayWindow? { regionOverlayWindows.first }
}
#endif
