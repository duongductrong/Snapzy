//
//  InlineAreaAnnotateSession.swift
//  Snapzy
//
//  Coordinates direct area screenshot annotation before post-capture routing.
//

import AppKit
import SwiftUI
import Combine
import CoreGraphics
import Foundation

struct InlineAreaAnnotateDisplay: Identifiable {
  let displayID: CGDirectDisplayID
  let screenFrame: CGRect
  let localFrame: CGRect
  let controlInsets: InlineAreaControlInsets
  let backdropImage: NSImage
  /// Same content as `backdropImage`, kept as a `CGImage` for the magnifier — which reads raw
  /// pixels on every mouse move and would otherwise pay `NSImage` overhead each time.
  let backdropCGImage: CGImage

  var id: CGDirectDisplayID { displayID }
}

nonisolated enum InlineAreaAnnotatePhase {
  case selecting
  case annotating
}

nonisolated enum InlineAreaKeyEventSource {
  case local
  case global
}

nonisolated enum InlineAreaKeyAction: Equatable {
  case passThrough
  case cancel
  case finish
  case copyCurrentImage
  case copyMagnifierColor
  case setMoveModifierActive(Bool)
  case resetMoveModifierAndPassThrough
}

/// Two complete taps of the same Command key. A shortcut, click or extra
/// modifier interrupts the sequence, even if Command stays down.
struct InlineAreaDoubleCommand {
  private var pressed: (key: UInt16, time: TimeInterval)?
  private var released: (key: UInt16, time: TimeInterval)?

  mutating func consume(_ event: NSEvent, interval: TimeInterval) -> Bool {
    guard event.type == .flagsChanged,
          event.keyCode == 55 || event.keyCode == 54, // Left or right Command.
          event.modifierFlags.isDisjoint(with: [.shift, .option, .control, .function])
    else {
      self = Self()
      return false
    }
    let key = event.keyCode
    let time = event.timestamp
    if event.modifierFlags.contains(.command) {
      guard pressed == nil else {
        self = Self()
        return false
      }
      pressed = (key, time)
      return false
    }

    guard let down = pressed, down.key == key, (0 ... interval).contains(time - down.time) else {
      self = Self()
      return false
    }
    pressed = nil
    if let last = released, last.key == key, (0 ... interval).contains(time - last.time) {
      released = nil
      return true
    }
    released = (key, time)
    return false
  }
}

/// Weakly holds a per-display magnifier host view so the session can reach it for
/// scroll-wheel zoom and the "C" copy shortcut without retaining the view.
private final class InlineAreaMagnifierHostViewBox {
  weak var view: InlineAreaMagnifierHostView?
  init(_ view: InlineAreaMagnifierHostView) {
    self.view = view
  }
}

@MainActor
final class InlineAreaAnnotateSession: ObservableObject {
  private struct InlineAreaCrop {
    let image: NSImage
    let localRect: CGRect
  }

  @Published var phase: InlineAreaAnnotatePhase = .selecting
  @Published var selectionRect: CGRect?
  /// Authoritative pointer position in desktop-local coordinates for the `.selecting` phase.
  /// Fed by every input path — SwiftUI hover/drag callbacks *and* the drag local monitor
  /// (`installSelectionMonitorIfNeeded`), which consumes `.leftMouseDragged` before AppKit
  /// dispatches it to the hosting view, starving gesture-driven state for the rest of the
  /// drag. Pointer-positioned chrome (drawn crosshair, magnifier, coordinate bubble) must
  /// read this instead of gesture-only state, or it freezes at the drag-start point.
  @Published var selectionPointerLocation: CGPoint?
  @Published var isMoveModifierActive = false
  /// The window currently under the cursor while "automatically detect window under cursor"
  /// is on (see `autoDetectWindowUnderCursor`) — mirrors plain area screenshot's
  /// `hoveredWindowCandidate`, but shared at the session level since any of the per-display
  /// views may need to render the highlight for a window on another display.
  @Published var hoveredWindowCandidate: WindowSelectionCandidate?
  /// The AX element under the cursor (`SmartElementQueryService`), in AppKit global screen
  /// coordinates — same space as `hoveredWindowCandidate.target.frame`. When present it takes
  /// priority over the whole-window highlight, mirroring plain area screenshot's
  /// `hoveredSmartElementRect`. Arrives asynchronously — see `subscribeToSmartElementHighlights`.
  @Published var hoveredSmartElementRect: CGRect?

  let state: AnnotateState
  let desktopFrame: CGRect
  let displays: [InlineAreaAnnotateDisplay]

  private let primaryDisplayID: CGDirectDisplayID
  private let screenFramesByDisplayID: [CGDirectDisplayID: CGRect]
  private let frozenSession: FrozenAreaCaptureSession
  private let saveDirectory: URL
  private let outputFormat: ImageFormat
  private let defaults: UserDefaults
  private let context: CaptureContext
  private let onComplete: (CaptureResult) -> Void
  private let windows = NSHashTable<NSWindow>.weakObjects()
  private var localKeyMonitor: Any?
  private var globalKeyMonitor: Any?
  private var selectionLocalMonitor: Any?
  private var magnifierScrollMonitor: Any?
  private var magnifierHostViewBoxes: [CGDirectDisplayID: InlineAreaMagnifierHostViewBox] = [:]
  private var selectionStartPoint: CGPoint?
  private let doubleCommandEnabled: Bool
  private var doubleCommand = InlineAreaDoubleCommand()
  private var finishingFromKeyboard = false
  private var stateChangeCancellable: AnyCancellable?
  private var agentBusyCancellable: AnyCancellable?
  private var settingsObserver: NSObjectProtocol?
  private var keyWindowObserver: NSObjectProtocol?
  private var didComplete = false
  /// Populated asynchronously in `init` (see `startWindowSelectionQuery`) — nil until the
  /// query resolves, so hover hit-testing simply has nothing to match until then.
  private var windowSelectionSnapshot: WindowSelectionSnapshot?
  private var windowSelectionTask: Task<Void, Never>?
  private var smartElementCancellable: AnyCancellable?
  /// The system cursor is hidden for the whole `.selecting` phase — `InlineAreaAnnotateWindow`
  /// draws the crosshair itself (the same image/positioning as plain area screenshot's
  /// `cursorProxyLayer`) instead of relying on a native `NSCursor.set()`, which this
  /// `.nonactivatingPanel` configuration can silently stop rendering after roughly a second of
  /// no new mouse events even though the app's own cursor bookkeeping stays correct throughout
  /// (confirmed by direct instrumentation) — a WindowServer-level quirk, not a state bug, so
  /// no amount of re-asserting the same `NSCursor` fixes it. `CGDisplayHideCursor`/`Show` are a
  /// different, lower-level mechanism unaffected by that quirk. Session activates the app via
  /// `NSApp.activate` at start, so — unlike live-passthrough capture — this doesn't need
  /// `BackgroundCursorControl`'s background-cursor-control workaround.
  private var cursorHider = LivePassthroughCursorHider()
  /// Polls the real pointer during `.selecting` so the drawn crosshair, magnifier, coordinate
  /// bubble and window hover keep tracking even when AppKit stops delivering hover/mouse-moved
  /// events to the overlay panels. On macOS 27 `onContinuousHover` was observed to report only
  /// the seeded position, freezing all pointer chrome at the trigger point while the (hidden)
  /// real cursor kept moving. Same approach as plain area screenshot's `pointerTrackingTimer`.
  /// The SwiftUI hover/drag paths still run; this only fills in what they fail to report.
  private var pointerTrackingTimer: Timer?
  private var lastTrackedScreenPoint: CGPoint?
  private var hoverEventCount = 0
  private var polledPointerMoveCount = 0

  init(
    primaryDisplayID: CGDirectDisplayID,
    desktopFrame: CGRect,
    displays: [InlineAreaAnnotateDisplay],
    frozenSession: FrozenAreaCaptureSession,
    saveDirectory: URL,
    outputFormat: ImageFormat,
    defaults: UserDefaults = .standard,
    context: CaptureContext = .empty,
    prefetchedContentTask: ShareableContentPrefetchTask? = nil,
    excludeOwnApplication: Bool = false,
    onComplete: @escaping (CaptureResult) -> Void
  ) {
    self.primaryDisplayID = primaryDisplayID
    self.desktopFrame = desktopFrame
    self.displays = displays
    self.screenFramesByDisplayID = Dictionary(uniqueKeysWithValues: displays.map {
      ($0.displayID, $0.screenFrame)
    })
    self.frozenSession = frozenSession
    self.saveDirectory = saveDirectory
    self.outputFormat = outputFormat
    self.defaults = defaults
    self.context = context
    self.onComplete = onComplete
    self.doubleCommandEnabled = defaults.bool(forKey: PreferencesKeys.captureMarkupDoubleCommand)
    self.state = AnnotateState(
      defaults: defaults,
      appliesDefaultCanvasPresetOnNewImages: false
    )
    // Capture Markup has no canvas styling (background, padding, shadow) to preview.
    self.state.allowsAgentCanvasChanges = false
    // The canvas is the selected screen area; annotations stay inside it.
    self.state.allowsCanvasAutoExpand = false
    self.state.onToolActivated = { tool in
      AnnotateToolPreference.remember(tool, userDefaults: defaults)
    }
    self.stateChangeCancellable = state.objectWillChange.sink { [weak self] _ in
      Task { @MainActor in
        self?.objectWillChange.send()
      }
    }
    // The agent publishes on its own object; the overlay only needs to know when a run
    // starts or ends (move/resize are held while it works).
    self.agentBusyCancellable = state.agent.$phase
      .map { $0 != .idle }
      .removeDuplicates()
      .dropFirst()
      .sink { [weak self] _ in
        Task { @MainActor in
          self?.objectWillChange.send()
        }
      }
    // Session always starts in `.selecting` — hide the real cursor for every display up
    // front; `beginAnnotating(with:)` shows it again once selection ends.
    cursorHider.hide(displayIDs: Set(displays.map(\.displayID)))
    startPointerTracking()
    startWindowSelectionQuery(prefetchedContentTask: prefetchedContentTask, excludeOwnApplication: excludeOwnApplication)
    if autoDetectElementUnderCursor {
      SmartElementQueryService.shared.ensureAccessibilityPermission()
    }
    subscribeToSmartElementHighlights()
  }

  deinit {
    windowSelectionTask?.cancel()
    Task { @MainActor in
      SmartElementQueryService.shared.cancelPendingQueries()
    }
  }

  private func subscribeToSmartElementHighlights() {
    smartElementCancellable = SmartElementQueryService.shared.elementDetectedPublisher
      .receive(on: DispatchQueue.main)
      .sink { [weak self] rect in
        guard let self, autoDetectElementUnderCursor, phase == .selecting else { return }
        hoveredSmartElementRect = rect
      }
  }

  /// The "automatically detect window under cursor" preference (see
  /// `PreferencesCaptureSettingsView`) — shares its key with plain area screenshot capture so
  /// both entry points behave identically.
  var autoDetectWindowUnderCursor: Bool {
    defaults.object(forKey: PreferencesKeys.screenshotAutoDetectWindowUnderCursor) as? Bool ?? false
  }

  /// The "also detect specific elements" preference, layered on top of the window-level one —
  /// only meaningful (and only exposed as enabled in Preferences) once that one is also on.
  var autoDetectElementUnderCursor: Bool {
    autoDetectWindowUnderCursor
      && (defaults.object(forKey: PreferencesKeys.screenshotAutoDetectElementUnderCursor) as? Bool ?? false)
  }

  /// Kicks off the same window enumeration plain area screenshot uses for its "A" toggle mode
  /// (`WindowSelectionQueryService`), reusing the shareable-content prefetch already started
  /// for the frozen backdrop capture rather than issuing a second query. Only worth doing when
  /// the preference is on — window enumeration briefly activates the Screen Recording prompt
  /// path on first use, which shouldn't happen for users who never enabled this.
  private func startWindowSelectionQuery(
    prefetchedContentTask: ShareableContentPrefetchTask?,
    excludeOwnApplication: Bool
  ) {
    guard autoDetectWindowUnderCursor else { return }
    windowSelectionTask = Task { [weak self] in
      let snapshot = await WindowSelectionQueryService.prepareSnapshot(
        prefetchedContentTask: prefetchedContentTask,
        excludeOwnApplication: excludeOwnApplication
      )
      guard !Task.isCancelled else { return }
      self?.windowSelectionSnapshot = snapshot
    }
  }

  /// Hit-tests the hovered window at a real screen point, mirroring plain area screenshot's
  /// `updateWindowHover`. `point` is in the same coordinate space as `WindowCaptureTarget.frame`
  /// (AppKit global screen coordinates, bottom-left origin).
  func updateHoveredWindow(atScreenPoint point: CGPoint) {
    guard autoDetectWindowUnderCursor else {
      hoveredWindowCandidate = nil
      return
    }
    hoveredWindowCandidate = windowSelectionSnapshot?.hitTest(at: point)
    // Also layers in element-level detection (a button, a popup, an element inside a browser
    // page) on top of the whole-window highlight, when that's separately turned on — the
    // result arrives later via `subscribeToSmartElementHighlights` and updates
    // `hoveredSmartElementRect` once it does.
    guard autoDetectElementUnderCursor else { return }
    // `updateLocation(_:pid:)`, not `updateMouseLocation(pid:)`: the latter internally
    // re-reads `CGEvent(source: nil)?.location`, which can go stale if anything else is
    // consuming mouse-moved events system-wide — `point` above is already a live, correct
    // position, just in AppKit's bottom-left origin instead of the top-left origin
    // `CGEvent.location` uses.
    let mainScreenHeight = NSScreen.screens.first(where: { $0.displayID == CGMainDisplayID() })?.frame.height
      ?? CGDisplayBounds(CGMainDisplayID()).height
    let quartzPoint = CGPoint(x: point.x, y: mainScreenHeight - point.y)
    SmartElementQueryService.shared.updateLocation(quartzPoint, pid: hoveredWindowCandidate?.target.ownerPID)
  }

  /// Crops the backdrop to the selected window and jumps straight to `.annotating`, the same
  /// end state a manual drag reaches via `endSelection(at:)`.
  func selectWindow(_ candidate: WindowSelectionCandidate) {
    guard phase == .selecting else { return }
    hoveredWindowCandidate = nil
    hoveredSmartElementRect = nil
    beginAnnotating(with: Self.localFrame(for: candidate.target.frame, in: desktopFrame))
  }

  /// Crops the backdrop to the detected AX element rect and jumps straight to `.annotating` —
  /// same idea as `selectWindow(_:)`, but for the finer-grained element-level highlight.
  /// `screenRect` is in the same coordinate space as `WindowCaptureTarget.frame`.
  func selectElement(atScreenRect screenRect: CGRect) {
    guard phase == .selecting else { return }
    hoveredWindowCandidate = nil
    hoveredSmartElementRect = nil
    beginAnnotating(with: Self.localFrame(for: screenRect, in: desktopFrame))
  }

  func attach(window: NSWindow) {
    windows.add(window)
    if localKeyMonitor == nil, globalKeyMonitor == nil {
      installKeyMonitors()
    }
    installMagnifierScrollMonitorIfNeeded()
  }

  /// The "show magnifier by default" preference (see `PreferencesCaptureSettingsView`) —
  /// shared with plain area screenshot capture so both entry points behave identically.
  var showsMagnifierByDefault: Bool {
    defaults.object(forKey: PreferencesKeys.screenshotShowMagnifierByDefault) as? Bool ?? false
  }

  /// The "show color picker panel" preference — same sharing rationale as above.
  var showsMagnifierColorPanel: Bool {
    defaults.object(forKey: PreferencesKeys.screenshotShowMagnifierColorPanel) as? Bool ?? true
  }

  /// The "magnifier size" preference — same sharing rationale as above.
  var magnifierSize: MagnifierSizeOption {
    MagnifierSizeOption.current(defaults: defaults)
  }

  /// Registers the per-display magnifier host view created by `InlineAreaMagnifierOverlay` so
  /// scroll-wheel zoom and the "C" copy shortcut (handled at the session level, since key
  /// events arrive via `handleKeyEvent`, not through the host view itself) can reach it.
  func registerMagnifierHostView(_ view: InlineAreaMagnifierHostView, for displayID: CGDirectDisplayID) {
    magnifierHostViewBoxes[displayID] = InlineAreaMagnifierHostViewBox(view)
  }

  func beginSelection(at localPoint: CGPoint) {
    guard phase == .selecting else { return }
    guard selectionStartPoint == nil else { return }
    selectionStartPoint = localPoint
    installSelectionMonitorIfNeeded()
    updateSelection(to: localPoint)
  }

  func updateSelection(to localPoint: CGPoint) {
    guard phase == .selecting, let start = selectionStartPoint else { return }
    selectionPointerLocation = localPoint
    selectionRect = clampedSelectionRect(CGRect(
      x: min(start.x, localPoint.x),
      y: min(start.y, localPoint.y),
      width: abs(localPoint.x - start.x),
      height: abs(localPoint.y - start.y)
    ).standardized)
  }

  func endSelection(at localPoint: CGPoint) {
    guard phase == .selecting, selectionStartPoint != nil else { return }
    updateSelection(to: localPoint)
    removeSelectionMonitor()
    selectionStartPoint = nil
    selectionPointerLocation = nil

    guard let rect = selectionRect, rect.width > 5, rect.height > 5 else {
      selectionRect = nil
      return
    }
    beginAnnotating(with: rect)
  }

  func beginAnnotating(with localRect: CGRect) {
    let clampedRect = clampedSelectionRect(localRect.standardized)
    guard clampedRect.width > 5, clampedRect.height > 5,
          let crop = cropImage(for: clampedRect) else { return }

    selectionRect = crop.localRect
    state.loadImage(crop.image, url: nil)
    state.selectedTool = AnnotateToolPreference.initialTool(userDefaults: defaults)
    phase = .annotating
    stopPointerTracking()
    cursorHider.showAll()
  }

  /// Called by `InlineAreaAnnotateRootView` for every SwiftUI hover update; only feeds the
  /// diagnostics logged by `stopPointerTracking()`.
  func recordHoverEvent() {
    hoverEventCount += 1
  }

  private func startPointerTracking() {
    guard pointerTrackingTimer == nil else { return }
    let timer = Timer(timeInterval: 1.0 / 60.0, repeats: true) { [weak self] _ in
      MainActor.assumeIsolated {
        self?.handlePointerTrackingTick()
      }
    }
    RunLoop.main.add(timer, forMode: .common)
    pointerTrackingTimer = timer
  }

  private func stopPointerTracking() {
    guard let timer = pointerTrackingTimer else { return }
    timer.invalidate()
    pointerTrackingTimer = nil
    DiagnosticLogger.shared.log(.debug, .capture, "Inline area annotate pointer tracking stopped", context: [
      "hoverEvents": "\(hoverEventCount)",
      "polledMoves": "\(polledPointerMoveCount)",
      "appActive": "\(NSApp.isActive)",
      "hasKeyPanel": "\(windows.allObjects.contains { $0.isKeyWindow })",
    ])
  }

  func handlePointerTrackingTick(screenPoint: CGPoint = NSEvent.mouseLocation) {
    guard phase == .selecting, !didComplete else {
      stopPointerTracking()
      return
    }
    let localPoint = localDesktopPoint(for: screenPoint)
    let didMove = screenPoint != lastTrackedScreenPoint
    lastTrackedScreenPoint = screenPoint

    if selectionStartPoint != nil {
      // Mid-drag: the drag monitor normally drives this; only fill in if it fell behind.
      if didMove, selectionPointerLocation != localPoint {
        updateSelection(to: localPoint)
      }
      return
    }

    // Re-publish even without movement so a stray hover `.ended` (which clears it) can't
    // leave the chrome hidden while the pointer is still over a display.
    if selectionPointerLocation != localPoint {
      selectionPointerLocation = localPoint
    }
    if didMove {
      polledPointerMoveCount += 1
      updateHoveredWindow(atScreenPoint: screenPoint)
    }
  }

  /// An AI prompt or a translation is working on the current image: the selection stays
  /// put until it ends, so its coordinates keep pointing at the same pixels.
  var isIntelligenceBusy: Bool {
    state.agent.isRunning || state.isAutoTranslateRunning
  }

  func moveSelection(to localRect: CGRect, refreshImage: Bool) {
    guard !isIntelligenceBusy else { return }
    let clampedRect = clampedSelectionRect(localRect.standardized)
    guard refreshImage else {
      selectionRect = clampedRect
      return
    }
    guard let crop = cropImage(for: clampedRect) else { return }
    selectionRect = crop.localRect
    state.replaceSourceImagePreservingAnnotations(crop.image)
  }

  func resizeSelection(to localRect: CGRect, previousRect: CGRect) {
    guard !isIntelligenceBusy else { return }
    let clampedRect = clampedSelectionRect(localRect.standardized)
    guard clampedRect.width > 5,
          clampedRect.height > 5,
          let crop = cropImage(for: clampedRect) else { return }

    let standardizedPreviousRect = previousRect.standardized
    // Local rects are top-down; annotation space is bottom-up from the image's
    // bottom edge, so vertical anchoring follows the rect's bottom (maxY).
    let annotationOffset = CGPoint(
      x: standardizedPreviousRect.minX - crop.localRect.minX,
      y: crop.localRect.maxY - standardizedPreviousRect.maxY
    )

    selectionRect = crop.localRect
    state.replaceSourceImagePreservingAnnotations(crop.image, annotationOffset: annotationOffset)
  }

  func clampedSelectionPreview(for localRect: CGRect) -> CGRect {
    clampedSelectionRect(localRect.standardized)
  }

  func handleKeyEvent(_ event: NSEvent, source: InlineAreaKeyEventSource = .local) -> Bool {
    guard !didComplete, !finishingFromKeyboard else { return false }
    if doubleCommandEnabled, event.type == .flagsChanged {
      let canFinish = phase == .annotating && !isIntelligenceBusy
        && state.editingTextAnnotationId == nil && NSEvent.pressedMouseButtons == 0
        && !windows.allObjects.contains { $0.firstResponder is NSTextView || PromptTextField.isEditing(in: $0) }
      if !canFinish {
        doubleCommand = InlineAreaDoubleCommand()
      } else if doubleCommand.consume(event, interval: NSEvent.doubleClickInterval) {
        finishFromKeyboard()
      }
    } else if event.type == .keyDown || event.type == .keyUp {
      doubleCommand = InlineAreaDoubleCommand()
    }
    // Modifier changes also drive translation peek and the system modifier state.
    guard event.type != .flagsChanged else { return false }

    if let handled = handleIntelligenceKeyEvent(event, source: source) {
      return handled
    }

    let action = Self.keyAction(
      for: event,
      source: source,
      phase: phase,
      hasTextResponder: windows.allObjects.contains { $0.firstResponder is NSTextView },
      hasKeyWindow: windows.allObjects.contains { $0.isKeyWindow }
    )

    if phase != .annotating {
      isMoveModifierActive = false
    }

    switch action {
    case .passThrough:
      return false
    case .cancel:
      cancel()
      return true
    case .finish:
      finishFromKeyboard()
      return true
    case .copyCurrentImage:
      if state.copyInteractiveTextSelection() {
        return true
      }
      copyCurrentImage()
      return true
    case .copyMagnifierColor:
      // Only claim the key when the magnifier was actually active — otherwise this falls
      // through as `.passThrough` would have, so plain "C" typing elsewhere is unaffected.
      return copyMagnifierColorForKeyWindow(event)
    case .setMoveModifierActive(let active):
      isMoveModifierActive = active
      return true
    case .resetMoveModifierAndPassThrough:
      isMoveModifierActive = false
      return false
    }
  }

  private func finishFromKeyboard() {
    // Ignore repeated presses while the first save or an AI prompt is pending.
    guard !isIntelligenceBusy, !finishingFromKeyboard else { return }
    finishingFromKeyboard = true
    Task { await finish() }
  }

  /// AI dock keys, ahead of the capture's own: Esc unwinds one layer at a time (run →
  /// translation → area pick → prompt → dock tools) before it cancels the capture, and
  /// the Annotate shortcuts for Ask / Translate / Translate Area work here too.
  /// Returns nil when the key is not for the dock.
  private func handleIntelligenceKeyEvent(_ event: NSEvent, source: InlineAreaKeyEventSource) -> Bool? {
    guard phase == .annotating, event.type == .keyDown else { return nil }
    let agent = state.agent
    let isEditingAnnotationText = state.editingTextAnnotationId != nil
    let hasTextResponder = windows.allObjects.contains { $0.firstResponder is NSTextView }
    let isPromptEditing = windows.allObjects.contains { PromptTextField.isEditing(in: $0) }

    if Self.matchesCancelShortcut(event) {
      // Editing an annotation's text: Esc belongs to that edit.
      if isEditingAnnotationText { return nil }
      if agent.isRunning {
        agent.stop()
        return true
      }
      // The prompt field closes itself on Esc.
      if isPromptEditing { return nil }
      if state.handleInteractiveTextEscape() {
        return true
      }
      if state.isAutoTranslateRunning {
        state.cancelAutoTranslate()
        return true
      }
      if state.isTranslateAreaSelecting {
        state.endTranslateAreaSelection()
        return true
      }
      if agent.isPromptPresented {
        withAnimation(Self.dockAnimation) { agent.dismissPrompt() }
        return true
      }
      if agent.isDockExpanded {
        withAnimation(Self.dockAnimation) { agent.collapseDock() }
        return true
      }
      return nil
    }

    guard source == .local else { return nil }
    let shortcuts = AnnotateShortcutManager.shared

    if AnnotateAgentProviderResolver.isFeatureAvailable,
       shortcuts.matchesAIPrompt(event),
       !isEditingAnnotationText,
       agent.isAvailable || agent.isPromptPresented {
      // On an open prompt that lost the caret, bring the caret back instead of closing it.
      if agent.isPromptPresented, !agent.isRunning, !isPromptEditing {
        agent.focusPrompt()
      } else {
        withAnimation(Self.dockAnimation) { agent.togglePrompt() }
      }
      return true
    }

    guard !hasTextResponder else { return nil }
    if state.isInteractiveTextSelectionActive || state.hasInteractiveTextSelection,
       Self.matchesCommandSelectAllShortcut(event) {
      state.selectAllInteractiveText()
      return true
    }
    if shortcuts.matchesAutoTranslate(event) {
      state.toggleAutoTranslate()
      return true
    }
    if shortcuts.matchesTranslateArea(event) {
      state.toggleTranslateAreaSelection()
      return true
    }
    return nil
  }

  private static let dockAnimation: Animation = .spring(response: 0.42, dampingFraction: 0.86)

  /// Hold ⌥ alone to peek at the text under Auto Translate overlays; any click or key ends
  /// the peek so ⌥-drag duplication keeps working.
  private func updateTranslationPeek(for event: NSEvent) {
    guard phase == .annotating else { return }
    switch event.type {
    case .flagsChanged:
      let flags = event.modifierFlags.intersection([.command, .option, .shift, .control])
      let hasTextResponder = windows.allObjects.contains { $0.firstResponder is NSTextView }
      state.setPeekingOriginalTranslations(
        flags == .option && NSEvent.pressedMouseButtons == 0 && !hasTextResponder
      )
    case .leftMouseDown, .rightMouseDown, .keyDown:
      state.setPeekingOriginalTranslations(false)
    default:
      break
    }
  }

  /// Settings opens behind a `.screenSaver` overlay. Step down to a normal window so it
  /// can come forward; the overlay returns to its level when it is clicked again.
  private func yieldToSettingsWindow() {
    guard !didComplete, phase == .annotating else { return }
    for window in windows.allObjects {
      window.level = .normal
    }
  }

  private func restoreOverlayLevelIfNeeded(for window: NSWindow) {
    guard !didComplete, windows.contains(window), window.level != .screenSaver else { return }
    for window in windows.allObjects {
      window.level = .screenSaver
      window.orderFrontRegardless()
    }
  }

  private func installWindowObservers() {
    settingsObserver = NotificationCenter.default.addObserver(
      forName: .annotateAgentWillOpenSettings,
      object: nil,
      queue: .main
    ) { [weak self] _ in
      MainActor.assumeIsolated {
        self?.yieldToSettingsWindow()
      }
    }
    keyWindowObserver = NotificationCenter.default.addObserver(
      forName: NSWindow.didBecomeKeyNotification,
      object: nil,
      queue: .main
    ) { [weak self] notification in
      MainActor.assumeIsolated {
        guard let window = notification.object as? NSWindow else { return }
        self?.restoreOverlayLevelIfNeeded(for: window)
      }
    }
  }

  private func removeWindowObservers() {
    if let settingsObserver {
      NotificationCenter.default.removeObserver(settingsObserver)
      self.settingsObserver = nil
    }
    if let keyWindowObserver {
      NotificationCenter.default.removeObserver(keyWindowObserver)
      self.keyWindowObserver = nil
    }
  }

  func cancel() {
    complete(.failure(.cancelled))
  }

  func windowDidClose() {
    complete(.failure(.cancelled), closeWindow: false)
  }

  func controlDisplayID(for localRect: CGRect) -> CGDirectDisplayID {
    let bestMatch = displays
      .compactMap { display -> (displayID: CGDirectDisplayID, area: CGFloat)? in
        let intersection = display.localFrame.intersection(localRect)
        guard !intersection.isEmpty else { return nil }
        return (display.displayID, intersection.width * intersection.height)
      }
      .max { $0.area < $1.area }

    return bestMatch?.displayID ?? primaryDisplayID
  }

  func finish() async {
    await finish(pinToScreen: false)
  }

  func finishAndPin() async {
    await finish(pinToScreen: true)
  }

  private func finish(pinToScreen: Bool) async {
    guard phase == .annotating else { return }
    stopIntelligence()
    if let selectionRect, let crop = cropImage(for: selectionRect) {
      self.selectionRect = crop.localRect
      state.replaceSourceImagePreservingAnnotations(crop.image)
    }

    guard let renderedImage = AnnotateExporter.renderFinalImage(state: state),
          let cgImage = AnnotateExporter.bestCGImage(from: renderedImage) else {
      complete(.failure(.captureFailed(L10n.ScreenCapture.failedToCropCapturedImage)))
      return
    }

    let result = await ScreenCaptureManager.shared.saveProcessedImage(
      cgImage,
      to: saveDirectory,
      format: outputFormat,
      scaleFactor: Self.imageScale(renderedImage),
      emitCompletion: !pinToScreen,
      context: context,
      captureOrigin: selectionRect.map(screenRect(for:))
    )

    if case .success = result {
      SoundManager.playScreenshotCapture()
    }
    if case .success(let url) = result {
      persistCommittedSession(for: url)
    }
    complete(result)
    if pinToScreen, case .success(let url) = result {
      await PostCaptureActionHandler.shared.handleScreenshotCapture(url: url, pinToScreen: true)
    }
  }

  func copyCurrentImage() {
    guard let image = AnnotateExporter.renderFinalImage(state: state) else { return }
    ClipboardHelper.copyImage(image)
    SoundManager.play("Pop")
  }

  private func cropImage(for localRect: CGRect) -> InlineAreaCrop? {
    do {
      let screenRect = screenRect(for: localRect)
      let displayIDs = Self.displayIDsIntersecting(
        screenRect,
        screenFramesByDisplayID: screenFramesByDisplayID
      )
      guard let displayID = Self.primaryDisplayID(
        for: screenRect,
        screenFramesByDisplayID: screenFramesByDisplayID,
        fallback: primaryDisplayID
      ) else {
        throw CaptureError.captureFailed(L10n.ScreenCapture.selectionOutsideDisplayBounds)
      }

      let selection = AreaSelectionResult(
        target: .rect(screenRect),
        displayID: displayID,
        mode: .screenshot,
        displayIDs: displayIDs.isEmpty ? [displayID] : displayIDs
      )
      let outputScaleFactor = Self.preferredOutputScaleFactor
      let result = selection.spansMultipleDisplays
        ? try frozenSession.cropCompositeImage(
          for: selection,
          minimumOutputScaleFactor: outputScaleFactor
        )
        : try frozenSession.cropImage(
          for: selection,
          minimumOutputScaleFactor: outputScaleFactor
        )
      // Normalize the editable original too, so restoring a committed session cannot
      // reintroduce a custom display profile after the first save converted it to sRGB.
      let normalizedImage = ScreenshotColorSpace.normalizedForExport(result.image) ?? result.image
      let image = NSImage(cgImage: normalizedImage, size: result.screenRect.size)
      let localRect = Self.localRect(for: result.screenRect, in: desktopFrame)
      return InlineAreaCrop(image: image, localRect: clampedSelectionRect(localRect))
    } catch {
      DiagnosticLogger.shared.logError(.capture, error, "Inline area annotate crop failed")
      return nil
    }
  }

  private func screenRect(for localRect: CGRect) -> CGRect {
    Self.screenRect(for: localRect, in: desktopFrame)
  }

  private func clampedSelectionRect(_ rect: CGRect) -> CGRect {
    var result = rect
    result.size.width = min(max(result.width, 1), desktopFrame.width)
    result.size.height = min(max(result.height, 1), desktopFrame.height)
    result.origin.x = min(max(result.minX, 0), max(0, desktopFrame.width - result.width))
    result.origin.y = min(max(result.minY, 0), max(0, desktopFrame.height - result.height))
    return result
  }

  /// A provider (process, network) or a translation must not outlive the capture.
  private func stopIntelligence() {
    state.agent.stop()
    state.cancelAutoTranslate()
    state.endTranslateAreaSelection()
    state.deactivateInteractiveTextSelection()
    state.setPeekingOriginalTranslations(false)
  }

  private func installKeyMonitors() {
    installWindowObservers()
    localKeyMonitor = NSEvent.addLocalMonitorForEvents(
      matching: [.keyDown, .keyUp, .flagsChanged, .leftMouseDown, .rightMouseDown, .otherMouseDown]
    ) { [weak self] event in
      self?.updateTranslationPeek(for: event)
      guard event.type == .keyDown || event.type == .keyUp || event.type == .flagsChanged else {
        self?.doubleCommand = InlineAreaDoubleCommand()
        // The panels only become key for text input, so a click is what brings them back.
        if event.type == .leftMouseDown || event.type == .rightMouseDown, let window = event.window {
          self?.restoreOverlayLevelIfNeeded(for: window)
        }
        return event
      }
      guard self?.handleKeyEvent(event) == true else { return event }
      return nil
    }
    var mask: NSEvent.EventTypeMask = [.keyDown, .keyUp]
    if doubleCommandEnabled { mask.insert(.flagsChanged) }
    globalKeyMonitor = NSEvent.addGlobalMonitorForEvents(matching: mask) { [weak self] event in
      Task { @MainActor in
        _ = self?.handleKeyEvent(event, source: .global)
      }
    }
  }

  private func removeKeyMonitors() {
    removeWindowObservers()
    if let localKeyMonitor {
      NSEvent.removeMonitor(localKeyMonitor)
      self.localKeyMonitor = nil
    }
    if let globalKeyMonitor {
      NSEvent.removeMonitor(globalKeyMonitor)
      self.globalKeyMonitor = nil
    }
    removeMagnifierScrollMonitor()
  }

  /// ⌘+scroll zoom for the magnifier. The host view itself never receives scroll events (it's
  /// excluded from hit-testing so the selection drag gesture underneath works), so this mirrors
  /// `AreaSelectionOverlayView.scrollWheel` at the session level instead, routed to whichever
  /// display's host view the event's window belongs to.
  private func installMagnifierScrollMonitorIfNeeded() {
    guard magnifierScrollMonitor == nil else { return }
    magnifierScrollMonitor = NSEvent.addLocalMonitorForEvents(matching: [.scrollWheel]) { [weak self] event in
      guard let self, self.phase == .selecting, event.modifierFlags.contains(.command),
            let displayID = (event.window as? InlineAreaAnnotatePanel)?.displayID,
            let hostView = self.magnifierHostViewBoxes[displayID]?.view else {
        return event
      }
      let delta = event.scrollingDeltaY != 0 ? event.scrollingDeltaY : event.deltaY
      guard delta != 0 else { return event }
      hostView.applyScroll(delta: delta, hasPreciseScrollingDeltas: event.hasPreciseScrollingDeltas)
      return nil
    }
  }

  private func removeMagnifierScrollMonitor() {
    if let magnifierScrollMonitor {
      NSEvent.removeMonitor(magnifierScrollMonitor)
      self.magnifierScrollMonitor = nil
    }
  }

  /// Copies the sampled color from whichever display's magnifier is under the key window.
  /// Falls back to the first key window when the triggering event carries no window (e.g. a
  /// global-monitor event from another app).
  @discardableResult
  private func copyMagnifierColorForKeyWindow(_ event: NSEvent) -> Bool {
    let displayID = (event.window as? InlineAreaAnnotatePanel)?.displayID
      ?? windows.allObjects.compactMap { $0 as? InlineAreaAnnotatePanel }.first(where: \.isKeyWindow)?.displayID
    guard let displayID, let hostView = magnifierHostViewBoxes[displayID]?.view else { return false }
    return hostView.magnifier.copyColorToClipboard()
  }

  private func installSelectionMonitorIfNeeded() {
    guard selectionLocalMonitor == nil else { return }
    selectionLocalMonitor = NSEvent.addLocalMonitorForEvents(
      matching: [.leftMouseDragged, .leftMouseUp]
    ) { [weak self] event in
      switch event.type {
      case .leftMouseDragged:
        MainActor.assumeIsolated {
          guard let self else { return }
          self.updateSelection(to: self.localDesktopPoint(for: NSEvent.mouseLocation))
        }
        return nil
      case .leftMouseUp:
        MainActor.assumeIsolated {
          guard let self else { return }
          self.endSelection(at: self.localDesktopPoint(for: NSEvent.mouseLocation))
        }
        return nil
      default:
        return event
      }
    }
  }

  private func removeSelectionMonitor() {
    if let selectionLocalMonitor {
      NSEvent.removeMonitor(selectionLocalMonitor)
      self.selectionLocalMonitor = nil
    }
  }

  private func localDesktopPoint(for screenPoint: CGPoint) -> CGPoint {
    CGPoint(
      x: screenPoint.x - desktopFrame.minX,
      y: desktopFrame.maxY - screenPoint.y
    )
  }

  /// The real system mouse location, in this session's desktop coordinate space. Used to seed
  /// `InlineAreaAnnotateRootView`'s pointer position (`cursorIndicatorPoint` and
  /// `selectionPointerLocation`) on first appearance: SwiftUI's `onContinuousHover` only
  /// reports a position once it observes an actual hover event, which is not guaranteed to
  /// fire immediately for a window that just appeared under an already-stationary pointer —
  /// without seeding, the magnifier/crosshair can stay invisible until the user moves the
  /// mouse.
  var currentDesktopMouseLocation: CGPoint {
    localDesktopPoint(for: NSEvent.mouseLocation)
  }

  private func complete(_ result: CaptureResult, closeWindow: Bool = true) {
    guard !didComplete else { return }
    didComplete = true
    isMoveModifierActive = false
    selectionPointerLocation = nil
    stopIntelligence()
    removeKeyMonitors()
    removeSelectionMonitor()
    stopPointerTracking()
    frozenSession.invalidate()

    // Restore cursor before closing windows — the inline overlay uses a
    // transparent 1×1 cursor that could persist if window closure does not
    // trigger cursor rect re-evaluation. `showAll()` is a no-op if
    // `beginAnnotating(with:)` already restored it.
    cursorHider.showAll()
    NSCursor.arrow.set()

    if closeWindow {
      for window in windows.allObjects {
        window.close()
      }
    }
    onComplete(result)
  }

  private func persistCommittedSession(for url: URL) {
    guard AnnotationSessionStore.shared.shouldPersist(for: url),
          let sourceImage = state.sourceImage,
          let originalImageData = AnnotateExporter.imageData(from: sourceImage, for: "png") else {
      return
    }
    let sessionData = AnnotationSessionData.snapshot(
      from: state,
      originalImageData: originalImageData
    )
    AnnotationSessionStore.shared.persist(sessionData, for: url)
  }

  private static func imageScale(_ image: NSImage) -> CGFloat {
    guard let rep = image.representations.first as? NSBitmapImageRep,
          image.size.width > 0,
          image.size.height > 0 else { return 1 }
    return max(CGFloat(rep.pixelsWide) / image.size.width, CGFloat(rep.pixelsHigh) / image.size.height, 1)
  }

  private static var preferredOutputScaleFactor: CGFloat {
    // Native density per display; mixed composites promote to the highest native scale.
    1.0
  }

  nonisolated static func matchesCommandSaveShortcut(_ event: NSEvent) -> Bool {
    guard event.type == .keyDown else { return false }
    let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
    guard flags.contains(.command),
          !flags.contains(.control),
          !flags.contains(.option) else { return false }
    return event.keyCode == 1 || event.charactersIgnoringModifiers?.lowercased() == "s"
  }

  nonisolated static func matchesCommandCopyShortcut(_ event: NSEvent) -> Bool {
    guard event.type == .keyDown else { return false }
    let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
    guard flags.contains(.command),
          !flags.contains(.control),
          !flags.contains(.option),
          !flags.contains(.shift) else { return false }
    return event.keyCode == 8 || event.charactersIgnoringModifiers?.lowercased() == "c"
  }

  nonisolated static func matchesCommandSelectAllShortcut(_ event: NSEvent) -> Bool {
    guard event.type == .keyDown else { return false }
    let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
    guard flags.contains(.command),
          !flags.contains(.control),
          !flags.contains(.option),
          !flags.contains(.shift) else { return false }
    return event.keyCode == 0 || event.charactersIgnoringModifiers?.lowercased() == "a"
  }

  nonisolated static func shouldHandleCommandCopyShortcut(
    _ event: NSEvent,
    isLocalEvent: Bool,
    hasTextResponder: Bool,
    hasKeyWindow: Bool
  ) -> Bool {
    matchesCommandCopyShortcut(event) && !hasTextResponder && (isLocalEvent || hasKeyWindow)
  }

  nonisolated static func keyAction(
    for event: NSEvent,
    source: InlineAreaKeyEventSource,
    phase: InlineAreaAnnotatePhase,
    hasTextResponder: Bool,
    hasKeyWindow: Bool
  ) -> InlineAreaKeyAction {
    guard phase == .annotating else {
      if matchesCancelShortcut(event) {
        return .cancel
      }
      return matchesMagnifierCopyColorShortcut(event) ? .copyMagnifierColor : .passThrough
    }

    if matchesCommandSaveShortcut(event) {
      return .finish
    }

    if hasTextResponder {
      return matchesMoveModifierKey(event) ? .resetMoveModifierAndPassThrough : .passThrough
    }

    if shouldHandleCommandCopyShortcut(
      event,
      isLocalEvent: source == .local,
      hasTextResponder: hasTextResponder,
      hasKeyWindow: hasKeyWindow
    ) {
      return .copyCurrentImage
    }

    if matchesMoveModifierKey(event) {
      return .setMoveModifierActive(event.type == .keyDown)
    }

    if matchesFinishShortcut(event) {
      return .finish
    }

    if matchesCancelShortcut(event) {
      return .cancel
    }

    return .passThrough
  }

  nonisolated static func matchesFinishShortcut(_ event: NSEvent) -> Bool {
    guard event.type == .keyDown else { return false }
    return event.keyCode == 36 || event.keyCode == 76
  }

  nonisolated static func matchesCancelShortcut(_ event: NSEvent) -> Bool {
    guard event.type == .keyDown else { return false }
    return event.keyCode == 53
  }

  /// Plain "C" (no modifiers), matching `AreaSelectionOverlayView.copyMagnifierColorIfActive`.
  nonisolated static func matchesMagnifierCopyColorShortcut(_ event: NSEvent) -> Bool {
    guard event.type == .keyDown, event.keyCode == 8 else { return false } // kVK_ANSI_C
    return event.modifierFlags.intersection([.command, .option, .control]).isEmpty
  }

  nonisolated static func matchesMoveModifierKey(_ event: NSEvent) -> Bool {
    event.keyCode == 49 && (event.type == .keyDown || event.type == .keyUp)
  }

  nonisolated static func desktopFrame(for screenFrames: [CGRect]) -> CGRect {
    screenFrames.reduce(CGRect.null) { partialResult, frame in
      partialResult.union(frame)
    }
  }

  nonisolated static func localFrame(for screenFrame: CGRect, in desktopFrame: CGRect) -> CGRect {
    CGRect(
      x: screenFrame.minX - desktopFrame.minX,
      y: desktopFrame.maxY - screenFrame.maxY,
      width: screenFrame.width,
      height: screenFrame.height
    )
  }

  nonisolated static func screenRect(for localRect: CGRect, in desktopFrame: CGRect) -> CGRect {
    CGRect(
      x: desktopFrame.minX + localRect.minX,
      y: desktopFrame.maxY - localRect.maxY,
      width: localRect.width,
      height: localRect.height
    )
  }

  nonisolated static func localRect(for screenRect: CGRect, in desktopFrame: CGRect) -> CGRect {
    CGRect(
      x: screenRect.minX - desktopFrame.minX,
      y: desktopFrame.maxY - screenRect.maxY,
      width: screenRect.width,
      height: screenRect.height
    )
  }

  nonisolated static func displayIDsIntersecting(
    _ screenRect: CGRect,
    screenFramesByDisplayID: [CGDirectDisplayID: CGRect]
  ) -> Set<CGDirectDisplayID> {
    Set(screenFramesByDisplayID.compactMap { displayID, frame in
      frame.intersects(screenRect) ? displayID : nil
    })
  }

  nonisolated static func primaryDisplayID(
    for screenRect: CGRect,
    screenFramesByDisplayID: [CGDirectDisplayID: CGRect],
    fallback: CGDirectDisplayID?
  ) -> CGDirectDisplayID? {
    let bestMatch = screenFramesByDisplayID
      .compactMap { displayID, frame -> (displayID: CGDirectDisplayID, area: CGFloat)? in
        let intersection = frame.intersection(screenRect)
        guard !intersection.isEmpty else { return nil }
        return (displayID, intersection.width * intersection.height)
      }
      .max { $0.area < $1.area }

    return bestMatch?.displayID ?? fallback
  }
}
