//
//  QuickAccessPinPinchEventTap.swift
//  Snapzy
//
//  Delivers trackpad pinches to pinned windows while another app is active.
//

import AppKit
import CoreGraphics

/// The window server sends trackpad gestures to the active application, not to
/// the window under the pointer. Pinned windows are non-activating panels, so
/// while the user works in another app a pinch over a pin goes to that app and
/// Snapzy never sees a `.magnify` event.
///
/// This tap watches raw gesture events for the whole session. When a zoom
/// gesture bound for another process starts over an unlocked, topmost pin,
/// the tap takes the gesture: it applies each step to the pin and swallows it,
/// so the app underneath does not zoom too. A gesture bound for Snapzy itself
/// reaches the pin through AppKit (`QuickAccessPinWindow.sendEvent(_:)`), so
/// the tap lets it through.
///
/// The event's target process decides, not `NSApp.isActive`: hovering keys
/// the pin, which makes AppKit report Snapzy as active while the window
/// server still sends gestures to the frontmost app.
///
/// An active tap needs Accessibility access. Without it the tap is not
/// installed and pinch works only while Snapzy is active.
@MainActor
final class QuickAccessPinPinchEventTap {
  static let shared = QuickAccessPinPinchEventTap()

  /// `NSEventTypeGesture`: the raw trackpad gesture event, with no public
  /// `CGEventType` case.
  nonisolated static let gestureEventType: UInt32 = 29

  /// Private `CGEventField` numbers carried by gesture events. Field 113 holds
  /// the same per-step value AppKit reports as `NSEvent.magnification`.
  nonisolated static let gestureHIDTypeField: UInt32 = 110
  nonisolated static let gestureZoomValueField: UInt32 = 113
  nonisolated static let gesturePhaseField: UInt32 = 132

  /// `kIOHIDEventTypeZoom`.
  nonisolated static let zoomHIDType: Int64 = 8

  /// Raw gesture phase values (`CGSGesturePhase`).
  enum Phase: Int64 {
    case began = 1
    case changed = 2
    case ended = 4
    case cancelled = 8
  }

  /// Per-gesture ownership, kept apart from the tap so it can be tested
  /// without a live event stream.
  struct Tracker {
    enum Decision: Equatable {
      /// Not ours: let the event reach the active application.
      case pass
      /// Ours: apply this delta to the pin and swallow the event.
      case apply(delta: CGFloat)
      /// Ours, nothing to apply (a phase boundary): swallow the event.
      case swallow
    }

    private(set) var isOwningGesture = false

    /// - Parameters:
    ///   - phase: Raw phase of a zoom gesture event.
    ///   - delta: The event's magnification step.
    ///   - acquire: Asks whether a pin under the pointer takes a new gesture.
    mutating func handle(phase: Int64, delta: CGFloat, acquire: () -> Bool) -> Decision {
      switch Phase(rawValue: phase) {
      case .began:
        isOwningGesture = acquire()
        return isOwningGesture ? .swallow : .pass
      case .changed:
        // A gesture whose start was missed (the tap came up mid-pinch, or the
        // pin was unlocked mid-pinch) may still be taken on its next step.
        if !isOwningGesture {
          isOwningGesture = acquire()
        }
        guard isOwningGesture else { return .pass }
        return delta.isFinite ? .apply(delta: delta) : .swallow
      case .ended, .cancelled:
        let wasOwning = isOwningGesture
        isOwningGesture = false
        return wasOwning ? .swallow : .pass
      case nil:
        return isOwningGesture ? .swallow : .pass
      }
    }

    mutating func reset() {
      isOwningGesture = false
    }
  }

  private final class WeakPinWindow {
    /// Explicit and nonisolated: the synthesized main-actor deinit hops through the
    /// back-deployed swift_task_deinitOnExecutor, which aborts on macOS 13-15 (#668).
    nonisolated deinit {}

    weak var window: QuickAccessPinWindow?
    init(_ window: QuickAccessPinWindow) { self.window = window }
  }

  private var pinWindows: [WeakPinWindow] = []
  private var tracker = Tracker()
  private weak var owningWindow: QuickAccessPinWindow?
  private var eventTap: CFMachPort?
  private var runLoopSource: CFRunLoopSource?

  /// Every trackpad gesture in the session (scrolls included) waits on the
  /// tap callback, so the callback runs on its own thread and only zoom
  /// events wait for the main thread. A busy main thread then delays pinches
  /// over pins, not every scroll on the Mac.
  private static let tapRunLoop: CFRunLoop = {
    let ready = DispatchSemaphore(value: 0)
    nonisolated(unsafe) var runLoop: CFRunLoop?
    let thread = Thread {
      runLoop = CFRunLoopGetCurrent()
      // A run loop with no sources returns at once; this port keeps it alive.
      let keepAlive = NSMachPort()
      RunLoop.current.add(keepAlive, forMode: .default)
      ready.signal()
      CFRunLoopRun()
    }
    thread.name = "com.trongduong.snapzy.pin-pinch-tap"
    thread.qualityOfService = .userInteractive
    thread.start()
    ready.wait()
    return runLoop!
  }()

  private init() {}

  func register(_ window: QuickAccessPinWindow) {
    pinWindows.removeAll { $0.window == nil || $0.window === window }
    pinWindows.append(WeakPinWindow(window))
    installIfNeeded()
  }

  func unregister(_ window: QuickAccessPinWindow) {
    pinWindows.removeAll { $0.window == nil || $0.window === window }
    if owningWindow === window {
      owningWindow = nil
      tracker.reset()
    }
    if pinWindows.isEmpty {
      uninstall()
    }
  }

  // MARK: - Tap lifecycle

  /// Accessibility may be granted after the first pin opened, so every new
  /// pin tries again.
  private func installIfNeeded() {
    guard eventTap == nil, AXIsProcessTrusted() else { return }
    let mask = CGEventMask(1) << CGEventMask(Self.gestureEventType)
    guard let tap = CGEvent.tapCreate(
      tap: .cgSessionEventTap,
      place: .headInsertEventTap,
      options: .defaultTap,
      eventsOfInterest: mask,
      callback: quickAccessPinPinchTapCallback,
      userInfo: nil
    ) else {
      DiagnosticLogger.shared.log(.warning, .ui, "Pin pinch event tap could not be created")
      return
    }
    let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
    CFRunLoopAddSource(Self.tapRunLoop, source, .commonModes)
    CGEvent.tapEnable(tap: tap, enable: true)
    eventTap = tap
    runLoopSource = source
    DiagnosticLogger.shared.log(.info, .ui, "Pin pinch event tap installed")
  }

  private func uninstall() {
    tracker.reset()
    owningWindow = nil
    if let tap = eventTap {
      CGEvent.tapEnable(tap: tap, enable: false)
      CFMachPortInvalidate(tap)
    }
    if let source = runLoopSource {
      CFRunLoopRemoveSource(Self.tapRunLoop, source, .commonModes)
    }
    eventTap = nil
    runLoopSource = nil
  }

  fileprivate func reenableAfterSystemDisable() {
    tracker.reset()
    owningWindow = nil
    if let tap = eventTap {
      CGEvent.tapEnable(tap: tap, enable: true)
    }
  }

  // MARK: - Event handling

  /// Returns whether the event is swallowed.
  fileprivate func handleZoomGesture(phase: Int64, delta: CGFloat, targetsSnapzy: Bool) -> Bool {
    let screenPoint = NSEvent.mouseLocation

    let decision = tracker.handle(phase: phase, delta: delta) {
      // A gesture sent to Snapzy reaches the pin through AppKit.
      guard !targetsSnapzy, let window = pinWindow(acceptingPinchAt: screenPoint) else {
        return false
      }
      owningWindow = window
      return true
    }

    switch decision {
    case .pass:
      return false
    case .swallow:
      if !tracker.isOwningGesture {
        owningWindow = nil
      }
      return true
    case let .apply(delta):
      owningWindow?.applyExternalMagnify(delta: delta, atScreenPoint: screenPoint)
      return true
    }
  }

  private func pinWindow(acceptingPinchAt screenPoint: NSPoint) -> QuickAccessPinWindow? {
    pinWindows.lazy
      .compactMap(\.window)
      .first { $0.acceptsExternalMagnify(atScreenPoint: screenPoint) }
  }
}

nonisolated private func quickAccessPinPinchTapCallback(
  proxy _: CGEventTapProxy,
  type: CGEventType,
  event: CGEvent,
  userInfo _: UnsafeMutableRawPointer?
) -> Unmanaged<CGEvent>? {
  switch type {
  case .tapDisabledByTimeout, .tapDisabledByUserInput:
    DispatchQueue.main.async {
      MainActor.assumeIsolated {
        QuickAccessPinPinchEventTap.shared.reenableAfterSystemDisable()
      }
    }
    return Unmanaged.passUnretained(event)
  default:
    // Runs on the tap thread: everything but a zoom step leaves right away.
    guard type.rawValue == QuickAccessPinPinchEventTap.gestureEventType,
          let hidField = CGEventField(rawValue: QuickAccessPinPinchEventTap.gestureHIDTypeField),
          let zoomField = CGEventField(rawValue: QuickAccessPinPinchEventTap.gestureZoomValueField),
          let phaseField = CGEventField(rawValue: QuickAccessPinPinchEventTap.gesturePhaseField),
          event.getIntegerValueField(hidField) == QuickAccessPinPinchEventTap.zoomHIDType
    else {
      return Unmanaged.passUnretained(event)
    }
    let phase = event.getIntegerValueField(phaseField)
    let delta = CGFloat(event.getDoubleValueField(zoomField))
    let targetsSnapzy = event.getIntegerValueField(.eventTargetUnixProcessID) == Int64(getpid())
    let swallow = DispatchQueue.main.sync {
      MainActor.assumeIsolated {
        QuickAccessPinPinchEventTap.shared.handleZoomGesture(
          phase: phase,
          delta: delta,
          targetsSnapzy: targetsSnapzy
        )
      }
    }
    return swallow ? nil : Unmanaged.passUnretained(event)
  }
}
