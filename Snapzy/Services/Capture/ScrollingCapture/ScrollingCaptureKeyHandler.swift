//
//  ScrollingCaptureKeyHandler.swift
//  Snapzy
//
//  Owns Escape and Return for the lifetime of one scrolling capture session.
//

import AppKit
import Carbon.HIToolbox

/// What a cancel request (Escape or the HUD's Cancel button) should do right now.
enum ScrollingCaptureCancelAction: Equatable {
  /// Nothing worth keeping yet: end the session immediately.
  case cancel
  /// Stitched content would be lost: ask inside the HUD first.
  case confirm
  /// Escape while the confirmation is showing dismisses it, like any macOS dialog.
  case keepCapturing
  /// Escape in a session that started scrolling by itself: stop and save, like Done.
  case finish
  /// Finalizing or saving: the capture can no longer be cancelled.
  case ignore

  static func resolve(
    phase: ScrollingCapturePhase,
    acceptedFrameCount: Int,
    isAutoScrolling: Bool,
    isConfirmingDiscard: Bool,
    savesInsteadOfAsking: Bool = false
  ) -> ScrollingCaptureCancelAction {
    switch phase {
    case .ready:
      return .cancel
    case .finalizing, .saving:
      return .ignore
    case .capturing:
      if isConfirmingDiscard { return .keepCapturing }
      // The first frame is just the visible viewport, which costs nothing to capture again.
      if savesInsteadOfAsking { return acceptedFrameCount > 1 ? .finish : .cancel }
      return acceptedFrameCount > 1 || isAutoScrolling ? .confirm : .cancel
    }
  }
}

/// The keys a session reacts to. Return only ever means Start; it does nothing once capturing.
enum ScrollingCaptureSessionKey: Equatable {
  case escape
  case start

  /// Chords such as ⌘⌥Esc (Force Quit) or ⌘↩ are not ours.
  init?(_ event: NSEvent) {
    switch Int(event.keyCode) {
    case kVK_Escape: self = .escape
    case kVK_Return, kVK_ANSI_KeypadEnter: self = .start
    default: return nil
    }
    guard event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty else { return nil }
  }
}

/// Who gets a plain press of a session key while a session is up.
enum ScrollingCaptureKeyOwnership {
  /// Something on top of the session handles it.
  case none
  /// The session acts on it and the frontmost app still receives it.
  case observe
  /// The session acts on it and the frontmost app does not receive it.
  case consume

  /// From the first frame until the image is saved, Escape could leave full screen or close a
  /// dialog in the page. A second press lands while the last frame is still being captured.
  static func escape(during phase: ScrollingCapturePhase) -> ScrollingCaptureKeyOwnership {
    phase == .ready ? .observe : .consume
  }
}

/// The session's panels never become key, so its keys go to the app being captured. One key tap
/// sees them first; `NSEvent` monitors take over only while the tap is not running, so one press is
/// never handled twice (the second delivery would dismiss the question the first one opened).
@MainActor
final class ScrollingCaptureKeyHandler {
  /// Explicit nonisolated deinit avoids back-deployed main-actor executor abort on macOS 13–15 (#668).
  nonisolated deinit {}

  private let keyTap: RecordingShortcutKeyTap
  /// Runs the action outside the tap callback, which blocks keyboard input until it returns.
  private let schedule: (@escaping @MainActor () -> Void) -> Void
  private var localMonitor: Any?
  private var globalMonitor: Any?
  private var ownership: ((ScrollingCaptureSessionKey) -> ScrollingCaptureKeyOwnership)?
  private var onKey: ((ScrollingCaptureSessionKey) -> Void)?
  /// Bumped by `start` and `stop` so a deferred press never reaches a later session.
  private var generation = 0

  private(set) var isRunning = false

  init(
    keyTap: RecordingShortcutKeyTap? = nil,
    schedule: @escaping (@escaping @MainActor () -> Void) -> Void = { work in
      DispatchQueue.main.async { work() }
    }
  ) {
    self.keyTap = keyTap ?? RecordingShortcutKeyTap()
    self.schedule = schedule
  }

  func start(
    ownership: @escaping (ScrollingCaptureSessionKey) -> ScrollingCaptureKeyOwnership,
    onKey: @escaping (ScrollingCaptureSessionKey) -> Void
  ) {
    stop()
    self.ownership = ownership
    self.onKey = onKey
    isRunning = true

    localMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
      self?.handleFromMonitor(event) == true ? nil : event
    }
    globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] event in
      _ = self?.handleFromMonitor(event)
    }
    keyTap.shouldConsume = { [weak self] event in
      self?.handle(event) ?? false
    }
    keyTap.start()
  }

  func stop() {
    generation += 1
    isRunning = false
    ownership = nil
    onKey = nil
    if let localMonitor {
      NSEvent.removeMonitor(localMonitor)
      self.localMonitor = nil
    }
    if let globalMonitor {
      NSEvent.removeMonitor(globalMonitor)
      self.globalMonitor = nil
    }
    keyTap.shouldConsume = nil
    keyTap.stop()
  }

  /// `isRunning` drops when the system disables the tap, which hands the keys to the monitors.
  func handleFromMonitor(_ event: NSEvent) -> Bool {
    guard !keyTap.isRunning else { return false }
    return handle(event)
  }

  /// Returns whether the frontmost app must not receive the key.
  private func handle(_ event: NSEvent) -> Bool {
    guard isRunning, let key = ScrollingCaptureSessionKey(event),
          let ownership = ownership?(key), ownership != .none else {
      return false
    }
    let consumes = ownership == .consume
    // Holding Escape must not open the confirmation and then dismiss it, and a Return still held
    // from confirming the area must not start the capture.
    guard !event.isARepeat else { return consumes }

    let generation = generation
    schedule { [weak self] in
      guard let self, self.generation == generation else { return }
      self.onKey?(key)
    }
    return consumes
  }
}
