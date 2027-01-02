//
//  RecordingShortcutKeyTap.swift
//  Snapzy
//
//  Consuming key tap for the recording pre-record toolbar.
//
//  The toolbar is a non-activating window shown with `orderFrontRegardless()` and
//  never becomes key while another app is frontmost. Keys therefore reach that
//  app's first responder before any `NSEvent` monitor sees them: a local monitor
//  is not called at all, and a global monitor can observe the event but cannot
//  suppress it. That leaked the application-toggle shortcut (bare `A` by default)
//  into the focused text field: the selection mode toggled AND "a" was typed.
//
//  This tap is the only consume-capable path that does not change key-window
//  ownership (and so does not dismiss the front app's hover UI). It consumes only
//  the keys the pre-record session handles; everything else passes through
//  unchanged. Requires Accessibility trust, the same permission global key
//  monitors already need to deliver those events at all.
//

import AppKit
import Foundation

@MainActor
final class RecordingShortcutKeyTap {
  /// Explicit and nonisolated: the synthesized main-actor deinit hops through the
  /// back-deployed swift_task_deinitOnExecutor, which aborts on macOS 13-15 (#668).
  /// A nonisolated deinit cannot call the main-actor `stop()`, so the owner must stop a
  /// running tap before releasing it: the callback holds this object unretained.
  nonisolated deinit {}

  struct Dependencies {
    typealias TapHandle = AnyObject

    var isAccessibilityTrusted: () -> Bool
    var createTap: (_ callback: CGEventTapCallBack, _ userInfo: UnsafeMutableRawPointer?) -> TapHandle?
    var createRunLoopSource: (_ tap: TapHandle) -> CFRunLoopSource?
    var setTapEnabled: (_ tap: TapHandle, _ enabled: Bool) -> Void
    var invalidateTap: (_ tap: TapHandle) -> Void

    nonisolated static func live(eventMask: CGEventMask) -> Dependencies {
      Dependencies(
        isAccessibilityTrusted: { AXIsProcessTrusted() },
        createTap: { callback, userInfo in
          CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: eventMask,
            callback: callback,
            userInfo: userInfo
          )
        },
        createRunLoopSource: { tap in
          CFMachPortCreateRunLoopSource(nil, unsafeDowncast(tap, to: CFMachPort.self), 0)
        },
        setTapEnabled: { tap, enabled in
          CGEvent.tapEnable(tap: unsafeDowncast(tap, to: CFMachPort.self), enable: enabled)
        },
        invalidateTap: { tap in
          CFMachPortInvalidate(unsafeDowncast(tap, to: CFMachPort.self))
        }
      )
    }

    /// Test seam: never creates a real tap.
    nonisolated static let unavailable = Dependencies(
      isAccessibilityTrusted: { false },
      createTap: { _, _ in nil },
      createRunLoopSource: { _ in nil },
      setTapEnabled: { _, _ in },
      invalidateTap: { _ in }
    )
  }

  nonisolated static let eventMask: CGEventMask =
    (CGEventMask(1) << CGEventType.keyDown.rawValue)
    | (CGEventMask(1) << CGEventType.keyUp.rawValue)

  /// Returns `true` when the session handles the key-down and the app beneath must
  /// not receive it. Callers may also passively observe a key (e.g. Escape) and return
  /// `false` so it passes through unconsumed. Called on the main thread.
  var shouldConsume: ((NSEvent) -> Bool)?

  private let dependencies: Dependencies
  private var tap: Dependencies.TapHandle?
  private var runLoopSource: CFRunLoopSource?
  /// Key-downs this tap consumed; their key-ups must be consumed too so the app
  /// beneath does not observe a release without a press.
  private var consumedKeyCodes = Set<UInt16>()

  /// The tap is installed and may consume new key-downs.
  private(set) var isRunning = false
  /// `stop()` ran while a consumed key was still held. The tap stays installed, consuming
  /// nothing new, until that key's release is swallowed (or `drainTimeout` passes), so the
  /// app beneath never sees a release without its press or the held key's auto-repeats.
  private(set) var isDraining = false
  private let drainTimeout: TimeInterval
  /// Bumped by every `start()`. A deferred timeout teardown only applies to the run that
  /// timed out, never to a newer tap installed before the main queue drained it.
  private var generation = 0

  init(
    dependencies: Dependencies = .live(eventMask: RecordingShortcutKeyTap.eventMask),
    drainTimeout: TimeInterval = 1
  ) {
    self.dependencies = dependencies
    self.drainTimeout = drainTimeout
  }

  /// Install the tap. Returns `false` when Accessibility permission is missing (the
  /// caller keeps its passive monitors, which cannot consume) or creation failed.
  @discardableResult
  func start() -> Bool {
    guard !isRunning else { return true }
    // A tap still draining a held key belongs to the previous session; retire it first.
    teardown()
    guard dependencies.isAccessibilityTrusted() else {
      DiagnosticLogger.shared.log(
        .warning,
        .recording,
        "Recording shortcut key tap unavailable: accessibility permission not granted"
      )
      return false
    }

    let userInfo = Unmanaged.passUnretained(self).toOpaque()
    guard let tap = dependencies.createTap(Self.tapCallback, userInfo) else {
      DiagnosticLogger.shared.log(
        .error,
        .recording,
        "Failed to create recording shortcut key tap"
      )
      return false
    }
    guard let runLoopSource = dependencies.createRunLoopSource(tap) else {
      dependencies.invalidateTap(tap)
      DiagnosticLogger.shared.log(
        .error,
        .recording,
        "Failed to create run-loop source for recording shortcut key tap"
      )
      return false
    }

    CFRunLoopAddSource(CFRunLoopGetMain(), runLoopSource, .commonModes)
    dependencies.setTapEnabled(tap, true)

    self.tap = tap
    self.runLoopSource = runLoopSource
    consumedKeyCodes.removeAll()
    generation += 1
    isRunning = true
    return true
  }

  /// End the session. Safe to call repeatedly and from any exit path. When a consumed key
  /// is still held the tap lingers in a draining state (see `isDraining`) instead of
  /// disappearing mid-keystroke; it never consumes new keys after this call.
  func stop() {
    guard isRunning else { return }
    isRunning = false
    guard tap != nil, !consumedKeyCodes.isEmpty else {
      teardown()
      return
    }
    isDraining = true
    let drainingGeneration = generation
    DispatchQueue.main.asyncAfter(deadline: .now() + drainTimeout) { [weak self] in
      guard let self, generation == drainingGeneration else { return }
      teardown()
    }
  }

  /// Disable and unregister the tap now. Never call from inside the tap callback:
  /// invalidating the tap's mach port while it delivers an event is not safe.
  private func teardown() {
    if let tap {
      dependencies.setTapEnabled(tap, false)
    }
    if let runLoopSource {
      CFRunLoopRemoveSource(CFRunLoopGetMain(), runLoopSource, .commonModes)
      CFRunLoopSourceInvalidate(runLoopSource)
    }
    if let tap {
      dependencies.invalidateTap(tap)
    }
    tap = nil
    runLoopSource = nil
    consumedKeyCodes.removeAll()
    isRunning = false
    isDraining = false
  }

  // MARK: - Tap Callback

  private static let tapCallback: CGEventTapCallBack = { _, type, event, userInfo in
    guard let userInfo else { return Unmanaged.passUnretained(event) }
    let tap = Unmanaged<RecordingShortcutKeyTap>.fromOpaque(userInfo).takeUnretainedValue()
    return MainActor.assumeIsolated {
      tap.handleTapEvent(type: type, event: event)
    }
  }

  /// Internal so tests can exercise routing without a real (Accessibility-gated) tap.
  func handleTapEvent(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
    switch type {
    case .keyDown:
      guard let keyEvent = NSEvent(cgEvent: event) else {
        return Unmanaged.passUnretained(event)
      }
      // Auto-repeats of a key we already consumed stay consumed, even while draining.
      if keyEvent.isARepeat, consumedKeyCodes.contains(keyEvent.keyCode) {
        return nil
      }
      guard !isDraining, shouldConsume?(keyEvent) == true else {
        return Unmanaged.passUnretained(event)
      }
      // `shouldConsume` must only decide: the owner defers any action that can stop this
      // tap or do slow work, because this callback blocks all keyboard input system-wide.
      consumedKeyCodes.insert(keyEvent.keyCode)
      return nil

    case .keyUp:
      guard let keyEvent = NSEvent(cgEvent: event),
            consumedKeyCodes.remove(keyEvent.keyCode) != nil else {
        return Unmanaged.passUnretained(event)
      }
      if isDraining, consumedKeyCodes.isEmpty {
        // Last held key released: retire the tap, outside this callback.
        let drainingGeneration = generation
        DispatchQueue.main.async { [weak self] in
          guard let self, isDraining, generation == drainingGeneration else { return }
          teardown()
        }
      }
      return nil

    case .tapDisabledByTimeout:
      // The main run loop stopped answering the tap in time. Re-enabling would hand
      // key delivery back to that stalled thread, so fall back to the passive
      // monitors and stop consuming (their known limitation is the original leak).
      DiagnosticLogger.shared.log(
        .warning,
        .recording,
        "Recording shortcut key tap disabled by timeout; falling back to key monitors"
      )
      // Tear down outside the callback: invalidating the tap's CFMachPort while it is
      // delivering this event is not safe.
      let timedOutGeneration = generation
      DispatchQueue.main.async { [weak self] in
        guard let self, generation == timedOutGeneration else { return }
        teardown()
      }
      return Unmanaged.passUnretained(event)

    case .tapDisabledByUserInput:
      // Not a stall (e.g. Secure Event Input toggling): resume the session.
      if let tap {
        dependencies.setTapEnabled(tap, true)
      }
      return Unmanaged.passUnretained(event)

    default:
      return Unmanaged.passUnretained(event)
    }
  }
}
