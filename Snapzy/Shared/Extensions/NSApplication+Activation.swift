//
//  NSApplication+Activation.swift
//  Snapzy
//
//  Coordinated activation policy changes for multi-window management.
//

import AppKit

extension NSApplication {
  /// Present an editor window on the active Space, then promote the app to a
  /// regular app (Dock + Cmd+Tab) and activate it.
  ///
  /// Order matters: switching to `.regular` before the window is ordered front
  /// makes macOS assign the new window to the Desktop Space when the user is in
  /// another app's full-screen Space, ignoring `.moveToActiveSpace`.
  @MainActor
  func presentEditorWindow(_ window: NSWindow?) {
    guard let window else { return }
    // `withoutSpaceMigration` may still have this off right after a capture or drag.
    window.collectionBehavior.insert(.moveToActiveSpace)
    // An existing editor on another Space must be ordered out and back in so macOS
    // moves it to the active Space instead of switching to its previous Space.
    if window.isVisible && !window.isOnActiveSpace {
      window.orderOut(nil)
      DispatchQueue.main.async { [weak self, weak window] in
        MainActor.assumeIsolated {
          guard let self, let window else { return }
          self.presentEditorWindow(window)
        }
      }
      return
    }
    window.makeKeyAndOrderFront(nil)
    window.makeMain()
    if activationPolicy() != .regular {
      setActivationPolicy(.regular)
    }
    activate(ignoringOtherApps: true)
  }

  /// Revert activation policy to .accessory if no visible normal windows remain
  @MainActor
  func revertActivationPolicyToAccessoryIfNeeded(excluding closingWindow: NSWindow? = nil) {
    let visibleWindows = windows.filter { window in
      window.isVisible &&
      window !== closingWindow &&
      window.className != "NSStatusBarWindow" &&
      window.level == .normal
    }

    if visibleWindows.isEmpty && activationPolicy() != .accessory {
      PerfSignpost.measure("policyRevert") {
        _ = setActivationPolicy(.accessory)
      }
      DiagnosticLogger.shared.log(.debug, .ui, "Activation policy restored to accessory coordinates")
    }
  }
}
