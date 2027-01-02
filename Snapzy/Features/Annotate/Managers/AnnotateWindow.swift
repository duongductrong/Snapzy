//
//  AnnotateWindow.swift
//  Snapzy
//
//  Dark mode annotation window with proper styling
//

import AppKit
import Combine
import SwiftUI

// MARK: - Notifications

extension Notification.Name {
  static let annotateSave = Notification.Name("annotateSave")
  static let annotateSaveAs = Notification.Name("annotateSaveAs")
  static let annotateCopyAndClose = Notification.Name("annotateCopyAndClose")
  static let annotateCloudUpload = Notification.Name("annotateCloudUpload")
  static let annotateAutoRedactSensitiveData = Notification.Name("annotateAutoRedactSensitiveData")
  static let annotateAutoTranslate = Notification.Name("annotateAutoTranslate")
  static let annotateTranslateArea = Notification.Name("annotateTranslateArea")
  static let annotateAIPrompt = Notification.Name("annotateAIPrompt")
  static let annotatePasteImage = Notification.Name("annotatePasteImage")
  static let annotateAddImage = Notification.Name("annotateAddImage")
  static let annotateTogglePin = Notification.Name("annotateTogglePin")
  static let annotateDragStarted = Notification.Name("annotateDragStarted")
  static let annotateDragEnded = Notification.Name("annotateDragEnded")
  static let annotateZoomIn = Notification.Name("annotateZoomIn")
  static let annotateZoomOut = Notification.Name("annotateZoomOut")
  static let annotateZoomReset = Notification.Name("annotateZoomReset")
  static let annotateScrollZoom = Notification.Name("annotateScrollZoom")
  static let annotateMagnifyZoom = Notification.Name("annotateMagnifyZoom")
  static let annotateSpaceDown = Notification.Name("annotateSpaceDown")
  static let annotateSpaceUp = Notification.Name("annotateSpaceUp")
  static let annotatePanDrag = Notification.Name("annotatePanDrag")
  static let annotatePanScroll = Notification.Name("annotatePanScroll")
}

/// Routes full-editor notifications to the view tree belonging to one window.
/// The weak reference keeps the SwiftUI content from retaining a closed window.
final class AnnotateWindowEventRouter {
  /// The synthesized main-actor deinit hops through the back-deployed
  /// `swift_task_deinitOnExecutor`, which aborts on macOS 13-15 (#668).
  nonisolated deinit {}

  private weak var window: NSWindow?

  init(window: NSWindow) {
    self.window = window
  }

  func publisher(for name: Notification.Name) -> AnyPublisher<Notification, Never> {
    NotificationCenter.default.publisher(for: name)
      .filter { [weak self] notification in
        guard let object = notification.object as? NSWindow,
              let window = self?.window else { return false }
        return object === window
      }
      .eraseToAnyPublisher()
  }
}

enum AnnotateObjectShortcut: Equatable {
  case copy
  case paste
  case duplicate
}

/// Custom panel for annotation editing with dark mode appearance
class AnnotateWindow: NSPanel {
  /// Avoid the main-actor deinit back-deploy abort on macOS 13-15 (#668).
  nonisolated deinit {}

  weak var interactionState: AnnotateState?
  var onEscape: (() -> Bool)?
  private static let activeEditorLevel = NSWindow.Level(rawValue: NSWindow.Level.floating.rawValue + 1)
  private var restingLevel: NSWindow.Level = .normal
  private var themeObserver: AnyCancellable?

  init(contentRect: NSRect) {
    super.init(
      contentRect: contentRect,
      styleMask: [.titled, .closable, .miniaturizable, .resizable, .nonactivatingPanel],
      backing: .buffered,
      defer: false
    )
    configure()
  }

  private func configure() {
    applyTheme()
    setupThemeObserver()

    // Enable full-size content view
    styleMask.insert(.fullSizeContentView)
    // Keep the panel visible when Snapzy is inactive and let it become key on demand.
    hidesOnDeactivate = false
    becomesKeyOnlyIfNeeded = false

    titlebarAppearsTransparent = true
    titleVisibility = .hidden
    minSize = NSSize(width: 800, height: 600)
    isReleasedWhenClosed = false

    // Explicit normal level for proper Cmd+Tab behavior
    level = restingLevel

    // Regular managed panel on the active Space (including over another app's
    // full-screen Space), keeping Cmd+` cycling and Cmd+Tab behavior.
    // `.nonactivatingPanel` also lets `.moveToActiveSpace` move the window to the
    // active Space when Snapzy already has another editor open on a different Space.
    collectionBehavior = [
      .managed,
      .participatesInCycle,
      .moveToActiveSpace,
      .fullScreenAuxiliary,
    ]

    // Increase window corner radius
    configureCornerRadius()
  }

  private func setupThemeObserver() {
    themeObserver = ThemeManager.shared.objectWillChange
      .receive(on: RunLoop.main)
      .sink { [weak self] _ in
        self?.applyTheme()
      }
  }

  /// Configure custom corner radius for the window
  private func configureCornerRadius() {
    applyCornerRadius()
  }

  /// Apply current theme from ThemeManager
  func applyTheme() {
    let themeManager = ThemeManager.shared
    appearance = themeManager.nsAppearance
    backgroundColor = WindowSurfacePalette.backgroundColor(for: themeManager.preferredAppearance)
  }

  override var canBecomeKey: Bool { true }
  override var canBecomeMain: Bool { true }

  /// Match `NSWindow`'s Escape contract instead of `NSPanel`'s: let cancel-action
  /// key equivalents (SwiftUI `.cancelAction` / `.onExitCommand`, NSButton Escape)
  /// handle `cancelOperation(_:)`, and otherwise do nothing. `NSPanel`'s default
  /// fallback calls `performClose`, which would close the editor behind `sendEvent(_:)`
  /// / `onEscape`.
  override func cancelOperation(_ sender: Any?) {
    performCancelActionKeyEquivalent()
  }

  func setRestingLevel(_ newLevel: NSWindow.Level) {
    restingLevel = newLevel
    syncLevelWithFocusState()
  }

  func applyActiveEditorLevel() {
    level = Self.activeEditorLevel
  }

  func restoreRestingLevel() {
    level = restingLevel
  }

  func syncLevelWithFocusState() {
    level = (isKeyWindow || isMainWindow) ? Self.activeEditorLevel : restingLevel
  }

  override func layoutIfNeeded() {
    super.layoutIfNeeded()
    layoutTrafficLights()
  }

  nonisolated static func annotationObjectShortcut(
    for event: NSEvent,
    isTextInputActive: Bool
  ) -> AnnotateObjectShortcut? {
    guard !isTextInputActive, event.type == .keyDown else { return nil }
    let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
    guard flags.contains(.command),
          !flags.contains(.control),
          !flags.contains(.option),
          !flags.contains(.shift) else { return nil }

    if let characters = event.charactersIgnoringModifiers?.lowercased(), !characters.isEmpty {
      switch characters {
      case "c": return .copy
      case "v": return .paste
      case "d": return .duplicate
      default: return nil
      }
    }

    switch event.keyCode {
    case 8: return .copy
    case 9: return .paste
    case 2: return .duplicate
    default: return nil
    }
  }

  nonisolated static func arrangeAction(
    for event: NSEvent,
    isTextInputActive: Bool
  ) -> AnnotationArrangeAction? {
    guard !isTextInputActive, event.type == .keyDown else { return nil }
    let flags = event.modifierFlags.intersection([.command, .option, .shift, .control])
    // Key codes, not characters: ] and [ move around on non-US layouts.
    switch (event.keyCode, flags) {
    case (30, [.command]): return .bringForward
    case (33, [.command]): return .sendBackward
    case (30, [.command, .option]): return .bringToFront
    case (33, [.command, .option]): return .sendToBack
    default: return nil
    }
  }

  override func performKeyEquivalent(with event: NSEvent) -> Bool {
    guard event.type == .keyDown else {
      return super.performKeyEquivalent(with: event)
    }

    let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
    let textInputActive = isTextInputActive || interactionState?.editingTextAnnotationId != nil

    // Own Annotate undo/redo at the window boundary so Cmd+Z never falls
    // through to stale AppKit text-system undo actions from inline editing.
    if event.keyCode == 6 && flags == .command {
      interactionState?.undo()
      return true
    }

    if event.keyCode == 6 && flags == [.command, .shift] {
      interactionState?.redo()
      return true
    }

    // Cmd+S while actively editing crop confirms the crop first.
    if event.keyCode == 1 && flags == .command && interactionState?.isCropInteractionActive == true && !isTextInputActive {
      interactionState?.confirmCropInteraction()
      return true
    }

    // Cmd+S - Save (Done action) — standard macOS
    if event.keyCode == 1 && flags == .command {
      NotificationCenter.default.post(name: .annotateSave, object: self)
      return true
    }

    // Cmd+Shift+S - Save As — standard macOS
    if event.keyCode == 1 && flags == [.command, .shift] {
      NotificationCenter.default.post(name: .annotateSaveAs, object: self)
      return true
    }

    // Toggle Sidebar — configurable (default: ⌘B)
    if AnnotateShortcutManager.shared.matchesToggleSidebar(event) {
      guard !isTextInputActive, let interactionState else {
        return super.performKeyEquivalent(with: event)
      }
      interactionState.toggleSidebarVisibility()
      return true
    }

    // Copy & Close — configurable (default: ⌘⇧C)
    if AnnotateShortcutManager.shared.matchesCopyAndClose(event) {
      NotificationCenter.default.post(name: .annotateCopyAndClose, object: self)
      return true
    }

    // Toggle Pin — configurable (default: ⌃⌘P)
    if AnnotateShortcutManager.shared.matchesTogglePin(event) {
      NotificationCenter.default.post(name: .annotateTogglePin, object: self)
      return true
    }

    // Cloud Upload — configurable (default: ⌘U)
    if AnnotateShortcutManager.shared.matchesCloudUpload(event) {
      NotificationCenter.default.post(name: .annotateCloudUpload, object: self)
      return true
    }

    // Auto Redact Sensitive Data — configurable (default: unset)
    if AnnotateShortcutManager.shared.matchesAutoRedactSensitiveData(event) {
      if isTextInputActive {
        return super.performKeyEquivalent(with: event)
      }
      NotificationCenter.default.post(name: .annotateAutoRedactSensitiveData, object: self)
      return true
    }

    // Auto Translate — configurable (default: ⌘⇧T)
    if AnnotateShortcutManager.shared.matchesAutoTranslate(event) {
      if isTextInputActive {
        return super.performKeyEquivalent(with: event)
      }
      NotificationCenter.default.post(name: .annotateAutoTranslate, object: self)
      return true
    }

    // Translate Area — configurable (default: ⌥⌘T)
    if AnnotateShortcutManager.shared.matchesTranslateArea(event) {
      if isTextInputActive {
        return super.performKeyEquivalent(with: event)
      }
      NotificationCenter.default.post(name: .annotateTranslateArea, object: self)
      return true
    }

    // AI prompt — configurable (default: ⌘K). Also works from inside the prompt field
    // (it toggles the prompt), but not while editing an annotation's text.
    if AnnotateAgentProviderResolver.isFeatureAvailable,
       AnnotateShortcutManager.shared.matchesAIPrompt(event),
       interactionState?.editingTextAnnotationId == nil,
       let agent = interactionState?.agent,
       agent.isAvailable || agent.isPromptPresented {
      NotificationCenter.default.post(name: .annotateAIPrompt, object: self)
      return true
    }

    // Arrange: ⌘] / ⌘[ step forward/backward, ⌥⌘] / ⌥⌘[ to front/back.
    if let arrangeAction = Self.arrangeAction(for: event, isTextInputActive: textInputActive),
       interactionState?.arrangeSelectedAnnotations(arrangeAction) == true {
      return true
    }

    // ⌘L / ⌘R — rotate left / right (Preview convention). Key codes keep it layout-independent.
    if flags == .command, !textInputActive, event.keyCode == 37 || event.keyCode == 15,
       let interactionState, interactionState.canRotateImage {
      interactionState.rotateImage(clockwise: event.keyCode == 15)
      return true
    }

    // ⌃⌘H / ⌃⌘V — flip horizontal / vertical (⇧⌘H is the global History hotkey).
    if flags == [.command, .control], !textInputActive, event.keyCode == 4 || event.keyCode == 9,
       let interactionState, interactionState.canRotateImage {
      interactionState.flipImage(event.keyCode == 4 ? .horizontal : .vertical)
      return true
    }

    if !textInputActive,
       flags == .command,
       interactionState?.isInteractiveTextSelectionActive == true || interactionState?.hasInteractiveTextSelection == true,
       event.keyCode == 0 || event.charactersIgnoringModifiers?.lowercased() == "a" {
      interactionState?.selectAllInteractiveText()
      return true
    }

    if let objectShortcut = Self.annotationObjectShortcut(
      for: event,
      isTextInputActive: textInputActive
    ) {
      switch objectShortcut {
      case .copy:
        if interactionState?.copyInteractiveTextSelection() == true {
          return true
        }
        interactionState?.copySelectedAnnotations()
        return true
      case .paste:
        if interactionState?.pasteAnnotationsFromClipboard() == true {
          return true
        }
        NotificationCenter.default.post(name: .annotatePasteImage, object: self)
        return true
      case .duplicate:
        interactionState?.duplicateSelectedAnnotations()
        return true
      }
    }

    // Cmd+V - Paste image into current annotate canvas.
    if event.keyCode == 9 && flags == .command {
      // Allow normal text paste while editing text annotations.
      if textInputActive {
        return super.performKeyEquivalent(with: event)
      }
      NotificationCenter.default.post(name: .annotatePasteImage, object: self)
      return true
    }

    // Cmd+= or Cmd++ — zoom in
    if event.keyCode == 24 && flags == .command {
      NotificationCenter.default.post(name: .annotateZoomIn, object: self)
      return true
    }

    // Cmd+- — zoom out
    if event.keyCode == 27 && flags == .command {
      NotificationCenter.default.post(name: .annotateZoomOut, object: self)
      return true
    }

    // Cmd+0 — zoom to fit
    if event.keyCode == 29 && flags == .command {
      NotificationCenter.default.post(name: .annotateZoomReset, object: self)
      return true
    }

    return super.performKeyEquivalent(with: event)
  }

  @objc func undo(_ sender: Any?) {
    interactionState?.undo()
  }

  @objc func redo(_ sender: Any?) {
    interactionState?.redo()
  }

  override func close() {
    interactionState?.cancelInteractiveTextWarmUp()
    // Restore cursor if the window is closed during a space-hold pan gesture
    // (e.g., user presses ⌘W while Space is held). The keyUp event that would
    // normally restore the arrow cursor never fires after window closure.
    if isSpaceHeld {
      isSpaceHeld = false
      NSCursor.arrow.set()
    }
    super.close()
  }

  // MARK: - Scroll Wheel, Magnification Zoom & Pan

  /// Track whether Space key is currently held for pan mode
  private var isSpaceHeld = false
  /// Esc keyDown consumed by IME cancellation; swallow its matching keyUp.
  private var consumedEscapeKeyDown = false

  /// Whether the current first responder is a text input (TextEditor, NSTextView, etc.)
  private var isTextInputActive: Bool {
    guard let responder = firstResponder else { return false }
    return responder is NSTextView || responder is NSTextField
  }

  private func viewUnderCursor(for event: NSEvent) -> NSView? {
    guard let contentView else { return nil }
    let point = contentView.convert(event.locationInWindow, from: nil)
    return contentView.hitTest(point)
  }

  private func isCursorOverScrollableView(for event: NSEvent) -> Bool {
    var currentView = viewUnderCursor(for: event)
    while let view = currentView {
      if view is NSScrollView || view is NSScroller {
        return true
      }
      currentView = view.superview
    }
    return false
  }

  /// Trackpad scroll distance that steps a magnifier one zoom preset.
  private static let magnifierScrollStep: CGFloat = 24
  private var magnifierScrollAccumulator: CGFloat = 0

  private func shouldZoomMagnifierForScrollEvent(_ event: NSEvent) -> Bool {
    guard !event.modifierFlags.contains(.command),
          !isTextInputActive,
          let state = interactionState,
          state.isPointerOverSelectedMagnifier else { return false }
    return event.scrollingDeltaY != 0 || !event.momentumPhase.isEmpty
  }

  /// A mouse wheel notch is one zoom step; a trackpad steps every `magnifierScrollStep` points.
  /// Momentum after the fingers lift is swallowed so the zoom stops where the user stopped.
  private func handleMagnifierZoomScroll(_ event: NSEvent) {
    guard let state = interactionState, event.momentumPhase.isEmpty else { return }
    if event.phase == .began { magnifierScrollAccumulator = 0 }
    guard event.hasPreciseScrollingDeltas else {
      state.stepSelectedMagnifierZoom(up: event.scrollingDeltaY > 0)
      return
    }
    magnifierScrollAccumulator += event.scrollingDeltaY
    while abs(magnifierScrollAccumulator) >= Self.magnifierScrollStep {
      let up = magnifierScrollAccumulator > 0
      state.stepSelectedMagnifierZoom(up: up)
      magnifierScrollAccumulator -= up ? Self.magnifierScrollStep : -Self.magnifierScrollStep
    }
    if event.phase == .ended || event.phase == .cancelled { magnifierScrollAccumulator = 0 }
  }

  private func shouldPanForScrollEvent(_ event: NSEvent) -> Bool {
    guard !event.modifierFlags.contains(.command),
          !isTextInputActive,
          interactionState?.canPanInteractively == true,
          !isCursorOverScrollableView(for: event) else { return false }
    return event.scrollingDeltaX != 0 || event.scrollingDeltaY != 0
  }

  private func gesturePanDelta(for event: NSEvent) -> CGSize {
    // Direct manipulation UX: finger gesture direction should match image movement.
    // `state.pan(by:)` eventually feeds `.offset(...)` on the canvas, so using the
    // raw scroll deltas here keeps touchpad pan feeling like "grab and move".
    CGSize(width: event.scrollingDeltaX, height: event.scrollingDeltaY)
  }

  /// Intercept scroll wheel (Cmd+scroll), trackpad magnify, Space key,
  /// and mouse drag events at the window level for zoom & pan.
  /// Hold ⌥ alone (no mouse button down) to peek at the text under Auto Translate
  /// overlays; any click ends the peek so ⌥-drag duplication keeps working.
  private func updateTranslationPeek(for event: NSEvent) {
    switch event.type {
    case .flagsChanged:
      let flags = event.modifierFlags.intersection([.command, .option, .shift, .control])
      interactionState?.setPeekingOriginalTranslations(
        flags == .option && NSEvent.pressedMouseButtons == 0 && !isTextInputActive
      )
    case .leftMouseDown, .rightMouseDown, .keyDown:
      interactionState?.setPeekingOriginalTranslations(false)
    default:
      break
    }
  }

  override func resignKey() {
    super.resignKey()
    interactionState?.setPeekingOriginalTranslations(false)
  }

  override func sendEvent(_ event: NSEvent) {
    if !NSApp.isActive, (event.type == .leftMouseDown || event.type == .rightMouseDown) {
      NSApp.activate(ignoringOtherApps: true)
    }
    // Cancel an active IME composition directly instead of forwarding Escape to
    // NSPanel, whose default handler can close the panel or resign the text
    // responder. Only unmodified Escape cancels IME (matching VideoEditorWindow);
    // the helper clears marked text for any NSTextInputClient responder.
    let escapeModifiers = event.modifierFlags.intersection([
      .command, .shift, .option, .control, .function,
    ])
    if event.type == .keyDown, event.keyCode == 53,
       escapeModifiers.isEmpty,
       firstResponder?.cancelMarkedTextComposition() == true {
      consumedEscapeKeyDown = true
      return
    }
    if event.type == .keyUp, event.keyCode == 53, consumedEscapeKeyDown {
      consumedEscapeKeyDown = false
      return
    }
    updateTranslationPeek(for: event)

    switch event.type {
    case .keyDown where event.keyCode == 53:
      // Editing an annotation's text: Esc belongs to that edit.
      if interactionState?.editingTextAnnotationId != nil { break }
      if interactionState?.agent.isRunning == true {
        interactionState?.agent.stop()
        return
      }
      if isTextInputActive { break }
      if interactionState?.handleInteractiveTextEscape() == true {
        return
      }
      if interactionState?.isAutoTranslateRunning == true {
        interactionState?.cancelAutoTranslate()
        return
      }
      if interactionState?.isTranslateAreaSelecting == true {
        interactionState?.endTranslateAreaSelection()
        return
      }
      if interactionState?.agent.isPromptPresented == true {
        interactionState?.agent.dismissPrompt()
        return
      }
      if interactionState?.isCutOutInteractionActive == true {
        interactionState?.cancelCutOutInteraction()
        return
      }
      if interactionState?.isCropInteractionActive == true {
        interactionState?.cancelCrop()
        return
      }
      // AI dock tools open: fold them into the orb instead of closing the window.
      if interactionState?.agent.isDockExpanded == true {
        withAnimation(.spring(response: 0.42, dampingFraction: 0.86)) {
          interactionState?.agent.collapseDock()
        }
        return
      }
      if onEscape?() == true { return }

    case .keyDown where event.keyCode == 36 || event.keyCode == 76:
      guard !isTextInputActive, let state = interactionState else { break }
      if state.isCutOutInteractionActive {
        if state.cutOutPreviewStrip != nil { state.commitCutOut() }
        return
      }
      guard state.isCropInteractionActive else { break }
      state.confirmCropInteraction()
      return

    case .scrollWheel where event.modifierFlags.contains(.command):
      // Cmd + scroll wheel → zoom
      let delta = event.scrollingDeltaY
      guard delta != 0 else { break }
      NotificationCenter.default.post(
        name: .annotateScrollZoom,
        object: self,
        userInfo: ["delta": delta]
      )
      return  // Consume event

    case .scrollWheel where shouldZoomMagnifierForScrollEvent(event):
      // Scroll over a selected magnifier changes its zoom instead of panning.
      handleMagnifierZoomScroll(event)
      return

    case .scrollWheel where shouldPanForScrollEvent(event):
      let delta = gesturePanDelta(for: event)
      NotificationCenter.default.post(
        name: .annotatePanScroll,
        object: self,
        userInfo: [
          "deltaX": delta.width,
          "deltaY": delta.height
        ]
      )
      return

    case .magnify:
      // Trackpad pinch → zoom
      let magnification = event.magnification
      NotificationCenter.default.post(
        name: .annotateMagnifyZoom,
        object: self,
        userInfo: ["magnification": magnification]
      )
      return  // Consume event

    case .keyDown where event.keyCode == 49:
      // If a text input is focused, let Space pass through for typing
      if isTextInputActive { break }
      // Space key down — consume ALL (including repeats) to prevent system beep
      if !event.isARepeat, interactionState?.canPanInteractively == true {
        isSpaceHeld = true
        NSCursor.openHand.set()
        NotificationCenter.default.post(name: .annotateSpaceDown, object: self)
      }
      return  // Always consume to silence beep

    case .keyUp where event.keyCode == 49:
      // If a text input is focused, let Space pass through
      if isTextInputActive { break }
      // Space key up → deactivate pan mode
      let wasSpaceHeld = isSpaceHeld
      isSpaceHeld = false
      if wasSpaceHeld {
        NSCursor.arrow.set()
        NotificationCenter.default.post(name: .annotateSpaceUp, object: self)
      }
      return

    case .leftMouseDragged where isSpaceHeld || (interactionState?.isCanvasPanningMode == true && !isTextInputActive):
      // Mouse drag while the hand tool is active → pan.
      NSCursor.closedHand.set()
      let dx = event.deltaX
      let dy = event.deltaY
      NotificationCenter.default.post(
        name: .annotatePanDrag,
        object: self,
        userInfo: ["deltaX": dx, "deltaY": dy]
      )
      return  // Consume — don't forward to drawing canvas

    case .leftMouseDown where isSpaceHeld || (interactionState?.isCanvasPanningMode == true && !isTextInputActive):
      // Consume mouse-down during pan to prevent drawing.
      return

    case .leftMouseUp where isSpaceHeld || interactionState?.isCanvasPanningMode == true:
      // Consume mouse-up during pan, restore the appropriate hand cursor.
      if interactionState?.isCanvasPanningMode == true {
        NSCursor.openHand.set()
      } else {
        NSCursor.arrow.set()
      }
      return

    default:
      break
    }
    super.sendEvent(event)
  }
}
