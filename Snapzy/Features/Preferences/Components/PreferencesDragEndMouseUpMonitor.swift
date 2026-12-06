//
//  PreferencesDragEndMouseUpMonitor.swift
//  Snapzy
//
//  Owns the app-local `leftMouseUp` monitor the reorderable settings lists use as the
//  authoritative drag-end signal. Lives in a `@StateObject` so the monitor is removed when
//  the view graph is released, because SwiftUI does not fire `onDisappear` when the
//  Preferences window tears its hosting view down (`contentView = nil`).
//

import AppKit
import Combine

final class PreferencesDragEndMouseUpMonitor: ObservableObject {
  private var token: Any?
  private var handler: (() -> Void)?

  /// Installs the monitor. Idempotent: any previous monitor is removed first, so repeated
  /// `onAppear` calls (one per section, or re-appearance) can never orphan a monitor.
  func start(_ handler: @escaping () -> Void) {
    stop()
    self.handler = handler
    // `[weak self]`: the global monitor registry must never keep this object (or the view
    // state captured by `handler`) alive if removal is somehow missed.
    token = NSEvent.addLocalMonitorForEvents(matching: .leftMouseUp) { [weak self] event in
      self?.handler?()
      return event
    }
  }

  func stop() {
    if let token {
      NSEvent.removeMonitor(token)
    }
    token = nil
    handler = nil
  }

  /// Deliberately not `@MainActor`: a main-actor deinit would hop through the back-deployed
  /// swift_task_deinitOnExecutor, which aborts on macOS 13-15 (#668).
  deinit {
    if let token {
      NSEvent.removeMonitor(token)
    }
  }
}
