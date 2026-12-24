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
  /// the marked characters in place (observed on macOS 27), so the marked range is
  /// also replaced with an empty string. `unmarkText()` is not used because it
  /// commits the marked characters instead of cancelling them.
  @MainActor
  @discardableResult
  func cancelMarkedTextComposition() -> Bool {
    guard let client = self as? NSTextInputClient, client.hasMarkedText() else {
      return false
    }
    let markedRange = client.markedRange()
    (self as? NSView)?.inputContext?.discardMarkedText()
    client.insertText("", replacementRange: markedRange)
    return true
  }
}
