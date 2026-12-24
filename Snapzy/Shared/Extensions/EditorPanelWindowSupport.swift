//
//  EditorPanelWindowSupport.swift
//  Snapzy
//
//  Shared support for the Annotate and Video Editor panels: Space-preserving
//  non-presentation window ordering and IME Escape cancellation.
//

import AppKit

// MARK: - Space-preserving non-presentation ordering

extension NSWindow {
  /// Temporarily removes `.moveToActiveSpace` from every window in `windows` while
  /// `body` orders them for a non-presentation reason (restoring capture-hidden
  /// windows, returning a drag source window), then restores each window's exact
  /// original `collectionBehavior`.
  ///
  /// This keeps AppKit from migrating a desktop editor onto the user's current Space,
  /// including during any `NSApp.activate(ignoringOtherApps:)` performed inside `body`.
  /// Every other bit (`.managed`, `.participatesInCycle`, `.fullScreenAuxiliary`, ...)
  /// is preserved. Editor presentation (`NSApp.presentEditorWindow`) intentionally
  /// keeps `.moveToActiveSpace` and must not use this helper.
  @MainActor
  @discardableResult
  static func withoutSpaceMigration<Result>(
    for windows: [NSWindow],
    during body: () -> Result
  ) -> Result {
    let originalBehaviors = windows.map { ($0, $0.collectionBehavior) }
    for (window, behavior) in originalBehaviors where behavior.contains(.moveToActiveSpace) {
      var stripped = behavior
      stripped.remove(.moveToActiveSpace)
      window.collectionBehavior = stripped
    }
    defer {
      for (window, behavior) in originalBehaviors {
        window.collectionBehavior = behavior
      }
    }
    return body()
  }

  /// Single-window convenience for `withoutSpaceMigration(for:during:)`.
  @MainActor
  @discardableResult
  func withoutSpaceMigration<Result>(during body: () -> Result) -> Result {
    NSWindow.withoutSpaceMigration(for: [self], during: body)
  }
}

// MARK: - Escape cancel-action key equivalent

extension NSWindow {
  /// Runs the Escape cancel-action key equivalent without `NSPanel`'s default
  /// `performClose` fallback, matching `NSWindow`'s `cancelOperation(_:)` contract.
  ///
  /// Reuses the current Escape keyDown event when there is one; otherwise
  /// synthesizes an equivalent event for this window and asks
  /// `performKeyEquivalent(with:)`, which invokes cancel-action controls
  /// (`.keyboardShortcut(.cancelAction)`, NSButton Escape key equivalents) and
  /// `.onExitCommand`. Returns whether a responder consumed it.
  @MainActor
  @discardableResult
  func performCancelActionKeyEquivalent() -> Bool {
    let escapeEvent: NSEvent?
    if let current = NSApp.currentEvent,
       current.type == .keyDown,
       current.keyCode == 53,
       current.windowNumber == windowNumber,
       current.modifierFlags.intersection(.deviceIndependentFlagsMask).isEmpty {
      escapeEvent = current
    } else {
      escapeEvent = NSEvent.keyEvent(
        with: .keyDown,
        location: .zero,
        modifierFlags: [],
        timestamp: ProcessInfo.processInfo.systemUptime,
        windowNumber: windowNumber,
        context: nil,
        characters: "\u{1B}",
        charactersIgnoringModifiers: "\u{1B}",
        isARepeat: false,
        keyCode: 53
      )
    }
    guard let escapeEvent else { return false }
    return performKeyEquivalent(with: escapeEvent)
  }
}

// MARK: - IME marked-text Escape cancellation

extension NSResponder {
  /// Whether this responder currently hosts uncommitted IME marked text.
  @MainActor
  var hasMarkedTextComposition: Bool {
    (self as? NSTextInputClient)?.hasMarkedText() == true
  }

  /// Cancels an active IME composition on this responder without committing the
  /// marked characters and without changing first responder. Returns `true` when
  /// marked text was present and cleared, so the caller can consume Escape.
  ///
  /// Works for any `NSTextInputClient` responder, not only `NSTextView`.
  /// `inputContext?.discardMarkedText()` alone leaves `hasMarkedText() == true` and
  /// the marked characters in place (observed on macOS 27), so the remaining marked
  /// range is also replaced with an empty string. Some OS versions may clear marked
  /// text during `discardMarkedText()` itself, so the client is re-queried first and
  /// `insertText` only runs while a valid marked range remains. `unmarkText()` is
  /// not used because it commits the marked characters instead of cancelling them.
  @MainActor
  @discardableResult
  func cancelMarkedTextComposition() -> Bool {
    guard let client = self as? NSTextInputClient, client.hasMarkedText() else {
      return false
    }
    (self as? NSView)?.inputContext?.discardMarkedText()
    if client.hasMarkedText() {
      let remainingMarkedRange = client.markedRange()
      if remainingMarkedRange.location != NSNotFound, remainingMarkedRange.length > 0 {
        client.insertText("", replacementRange: remainingMarkedRange)
      }
    }
    return true
  }
}
