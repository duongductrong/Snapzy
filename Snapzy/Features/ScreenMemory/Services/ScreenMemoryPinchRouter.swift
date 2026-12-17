//
//  ScreenMemoryPinchRouter.swift
//  Snapzy
//
//  Delivers trackpad two-finger pinch gestures to unlocked floating Memory Cards
//  even while another application is frontmost. Runs the CGEventTap on a dedicated
//  run loop thread (matching QuickAccessPinPinchEventTap) so non-zoom trackpad
//  events never wait on Snapzy's main thread.
//

import AppKit
import CoreGraphics

@MainActor
final class ScreenMemoryPinchRouter {
  static let shared = ScreenMemoryPinchRouter()

  private struct Registration {
    weak var window: NSWindow?
    let isEligible: () -> Bool
    let onPinch: (CGFloat, CGPoint, Bool) -> Void
  }

  private nonisolated static let gestureEventType: UInt32 = 29
  private nonisolated static let gestureHIDTypeField: UInt32 = 110
  private nonisolated static let gestureZoomValueField: UInt32 = 113
  private nonisolated static let gesturePhaseField: UInt32 = 132
  private nonisolated static let zoomHIDType: Int64 = 8

  private static let tapRunLoop: CFRunLoop = {
    let ready = DispatchSemaphore(value: 0)
    nonisolated(unsafe) var runLoop: CFRunLoop?
    let thread = Thread {
      runLoop = CFRunLoopGetCurrent()
      let keepAlive = NSMachPort()
      RunLoop.current.add(keepAlive, forMode: .default)
      ready.signal()
      CFRunLoopRun()
    }
    thread.name = "com.trongduong.snapzy.screenmemory-pinch-tap"
    thread.qualityOfService = .userInteractive
    thread.start()
    ready.wait()
    return runLoop!
  }()

  private var registrations: [UUID: Registration] = [:]
  private var activeCardID: UUID?
  private nonisolated(unsafe) var eventTap: CFMachPort?
  private var runLoopSource: CFRunLoopSource?
  private nonisolated let ownPID = Int64(ProcessInfo.processInfo.processIdentifier)

  private init() {}

  // Explicit and nonisolated: see #668.
  nonisolated deinit {}

  func register(
    cardID: UUID,
    window: NSWindow,
    isEligible: @escaping () -> Bool,
    onPinch: @escaping (CGFloat, CGPoint, Bool) -> Void
  ) {
    registrations[cardID] = Registration(window: window, isEligible: isEligible, onPinch: onPinch)
    installTapIfNeeded()
  }

  func unregister(cardID: UUID) {
    registrations.removeValue(forKey: cardID)
    if activeCardID == cardID {
      activeCardID = nil
    }
    if registrations.isEmpty {
      removeTap()
    }
  }

  private func installTapIfNeeded() {
    guard eventTap == nil, !registrations.isEmpty, AXIsProcessTrusted() else { return }
    let mask = CGEventMask(1) << CGEventMask(Self.gestureEventType)
    let userInfo = Unmanaged.passUnretained(self).toOpaque()

    guard let tap = CGEvent.tapCreate(
      tap: .cgSessionEventTap,
      place: .headInsertEventTap,
      options: .defaultTap,
      eventsOfInterest: mask,
      callback: { _, type, event, refcon in
        guard let refcon else { return Unmanaged.passUnretained(event) }
        let router = Unmanaged<ScreenMemoryPinchRouter>.fromOpaque(refcon).takeUnretainedValue()
        return router.handleTapCallbackOnTapThread(type: type, event: event)
      },
      userInfo: userInfo
    ) else {
      return
    }

    let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
    CFRunLoopAddSource(Self.tapRunLoop, source, .commonModes)
    CFRunLoopWakeUp(Self.tapRunLoop)
    CGEvent.tapEnable(tap: tap, enable: true)
    eventTap = tap
    runLoopSource = source
  }

  private func removeTap() {
    if let source = runLoopSource {
      CFRunLoopRemoveSource(Self.tapRunLoop, source, .commonModes)
      CFRunLoopWakeUp(Self.tapRunLoop)
      runLoopSource = nil
    }
    if let tap = eventTap {
      CGEvent.tapEnable(tap: tap, enable: false)
      CFMachPortInvalidate(tap)
      eventTap = nil
    }
    activeCardID = nil
  }

  private nonisolated func handleTapCallbackOnTapThread(
    type: CGEventType,
    event: CGEvent
  ) -> Unmanaged<CGEvent>? {
    if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
      if let tap = eventTap {
        CGEvent.tapEnable(tap: tap, enable: true)
      }
      DispatchQueue.main.async { [weak self] in
        self?.activeCardID = nil
      }
      return Unmanaged.passUnretained(event)
    }

    // Fast-path filter on the dedicated tap thread: pass every non-zoom gesture untouched.
    guard type.rawValue == Self.gestureEventType else {
      return Unmanaged.passUnretained(event)
    }
    let hidType = event.getIntegerValueField(CGEventField(rawValue: Self.gestureHIDTypeField)!)
    guard hidType == Self.zoomHIDType else {
      return Unmanaged.passUnretained(event)
    }
    let targetPID = event.getIntegerValueField(.eventTargetUnixProcessID)
    guard targetPID != ownPID else {
      return Unmanaged.passUnretained(event)
    }

    let phase = event.getIntegerValueField(CGEventField(rawValue: Self.gesturePhaseField)!)
    let delta = CGFloat(event.getDoubleValueField(CGEventField(rawValue: Self.gestureZoomValueField)!))

    let shouldSwallow: Bool = DispatchQueue.main.sync {
      MainActor.assumeIsolated {
        self.handleZoomOnMain(phase: phase, delta: delta)
      }
    }
    return shouldSwallow ? nil : Unmanaged.passUnretained(event)
  }

  private func handleZoomOnMain(phase: Int64, delta: CGFloat) -> Bool {
    switch phase {
    case 1: // began
      activeCardID = topmostEligibleCardID(at: NSEvent.mouseLocation)
      return activeCardID != nil
    case 2: // changed
      if activeCardID == nil {
        activeCardID = topmostEligibleCardID(at: NSEvent.mouseLocation)
      }
      guard let id = activeCardID, let reg = registrations[id] else {
        return false
      }
      if delta.isFinite {
        reg.onPinch(delta, NSEvent.mouseLocation, false)
      }
      return true
    case 4, 8: // ended / cancelled
      let endedID = activeCardID
      activeCardID = nil
      if let endedID, let reg = registrations[endedID] {
        reg.onPinch(0, NSEvent.mouseLocation, true)
        return true
      }
      return false
    default:
      return activeCardID != nil
    }
  }

  private func topmostEligibleCardID(at mouseLocation: NSPoint) -> UUID? {
    registrations = registrations.filter { $0.value.window != nil }
    if registrations.isEmpty {
      removeTap()
      return nil
    }

    let windowNumber = NSWindow.windowNumber(at: mouseLocation, belowWindowWithWindowNumber: 0)
    for (id, reg) in registrations {
      guard let window = reg.window,
            window.isVisible,
            window.windowNumber == windowNumber,
            reg.isEligible() else {
        continue
      }
      return id
    }
    return nil
  }
}
