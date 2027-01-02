//
//  VideoEditorPerformanceProbe.swift
//  SnapzyTests
//
//  Measuring tools for `VideoEditorPerformanceTests`: main-thread busy spans, displayed
//  frames, camera updates, memory and CPU.
//

import AppKit
import AVFoundation
import Darwin
import QuartzCore
@testable import Snapzy

enum VideoEditorPerformanceOutput {
  /// Appends one line to `SNAPZY_VE_PERF_OUT` (xcodebuild does not surface test stdout).
  static func emit(_ line: String) {
    print(line)
    guard let path = ProcessInfo.processInfo.environment["SNAPZY_VE_PERF_OUT"] else { return }
    let data = Data((line + "\n").utf8)
    if let handle = FileHandle(forWritingAtPath: path) {
      handle.seekToEndOfFile()
      handle.write(data)
      try? handle.close()
    } else {
      try? data.write(to: URL(fileURLWithPath: path))
    }
  }

  /// Memory charged to the process, as Activity Monitor and jetsam count it.
  static func footprintMB() -> Double {
    var info = task_vm_info_data_t()
    var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
    let result = withUnsafeMutablePointer(to: &info) {
      $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
        task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
      }
    }
    return result == KERN_SUCCESS ? Double(info.phys_footprint) / 1_048_576 : -1
  }
}

/// Busy spans of the main run loop: from waking up to going back to sleep. Observers sit at
/// the far ends of the order so Core Animation commits and SwiftUI layout, which run in
/// `beforeWaiting` observers themselves, are counted.
@MainActor
final class MainThreadSpanRecorder {
  private var observer: CFRunLoopObserver?
  private var opened: CFTimeInterval?
  private(set) var spans: [Double] = []

  func start() {
    spans.removeAll()
    opened = CACurrentMediaTime()
    let begin = CFRunLoopActivity.afterWaiting.rawValue | CFRunLoopActivity.entry.rawValue
    let end = CFRunLoopActivity.beforeWaiting.rawValue | CFRunLoopActivity.exit.rawValue
    let first = CFRunLoopObserverCreateWithHandler(nil, begin, true, CFIndex.min) { [weak self] _, _ in
      MainActor.assumeIsolated { self?.open() }
    }
    let last = CFRunLoopObserverCreateWithHandler(nil, end, true, CFIndex.max) { [weak self] _, _ in
      MainActor.assumeIsolated { self?.close() }
    }
    CFRunLoopAddObserver(CFRunLoopGetMain(), first, .commonModes)
    CFRunLoopAddObserver(CFRunLoopGetMain(), last, .commonModes)
    observer = first
    lastObserver = last
  }

  private var lastObserver: CFRunLoopObserver?

  func stop() {
    if let observer { CFRunLoopObserverInvalidate(observer) }
    if let lastObserver { CFRunLoopObserverInvalidate(lastObserver) }
    observer = nil
    lastObserver = nil
  }

  private func open() {
    if opened == nil { opened = CACurrentMediaTime() }
  }

  private func close() {
    guard let start = opened else { return }
    opened = nil
    spans.append((CACurrentMediaTime() - start) * 1000)
  }
}

/// Samples what reaches the screen at every display refresh: new video frames and distinct
/// on-screen positions of the player layer (the zoom camera).
@available(macOS 14.0, *)
@MainActor
final class DisplaySampler: NSObject {
  private weak var state: VideoEditorState?
  private weak var window: NSWindow?
  private var link: CADisplayLink?
  private let output = AVPlayerItemVideoOutput(pixelBufferAttributes: nil)
  private weak var attachedItem: AVPlayerItem?
  private weak var playerLayer: CALayer?
  private var lastFrame: CGRect?
  private var lastVideoTime: CFTimeInterval = 0

  private(set) var refreshes = 0
  private(set) var videoFrames = 0
  private(set) var cameraUpdates = 0
  /// Longest time without a new video frame (a stall while playing), ms.
  private(set) var longestFreeze: Double = 0
  /// Freezes over 50 ms.
  private(set) var freezes = 0
  private(set) var occludedRefreshes = 0

  init(state: VideoEditorState, window: NSWindow) {
    self.state = state
    self.window = window
  }

  func start() {
    guard let view = window?.contentView else { return }
    playerLayer = Self.findPlayerLayer(in: view.layer)
    lastVideoTime = CACurrentMediaTime()
    link = view.displayLink(target: self, selector: #selector(tick))
    link?.add(to: .main, forMode: .common)
  }

  func stop() {
    link?.invalidate()
    link = nil
    attachedItem?.remove(output)
    attachedItem = nil
  }

  @objc private func tick() {
    refreshes += 1
    if window?.occlusionState.contains(.visible) != true { occludedRefreshes += 1 }
    if let item = state?.player.currentItem {
      if item !== attachedItem {
        attachedItem?.remove(output)
        item.add(output)
        attachedItem = item
      }
      let now = CACurrentMediaTime()
      let itemTime = output.itemTime(forHostTime: now)
      if output.hasNewPixelBuffer(forItemTime: itemTime) {
        _ = output.copyPixelBuffer(forItemTime: itemTime, itemTimeForDisplay: nil)
        // The first frame also carries the time playback took to start.
        if videoFrames > 0 { noteGap(until: now) }
        videoFrames += 1
        lastVideoTime = now
      }
    }
    if let layer = playerLayer, let root = window?.contentView?.layer {
      let frame = (layer.presentation() ?? layer).convert(layer.bounds, to: root)
      if let lastFrame, !frame.isClose(to: lastFrame) { cameraUpdates += 1 }
      lastFrame = frame
    }
  }

  private func noteGap(until now: CFTimeInterval) {
    let gap = (now - lastVideoTime) * 1000
    longestFreeze = max(longestFreeze, gap)
    if gap > 50 { freezes += 1 }
  }

  static func findPlayerLayer(in layer: CALayer?) -> CALayer? {
    guard let layer else { return nil }
    if layer is AVPlayerLayer { return layer }
    for sub in layer.sublayers ?? [] {
      if let found = findPlayerLayer(in: sub) { return found }
    }
    return nil
  }
}

private extension CGRect {
  func isClose(to other: CGRect) -> Bool {
    abs(minX - other.minX) < 0.01 && abs(minY - other.minY) < 0.01
      && abs(width - other.width) < 0.01 && abs(height - other.height) < 0.01
  }
}

/// A trackpad-like scroll event for the timeline.
final class PerformanceScrollEvent: NSEvent {
  private let eventLocation: NSPoint
  private let eventDeltaX: CGFloat
  private weak var eventWindow: NSWindow?

  init(window: NSWindow?, location: NSPoint, deltaX: CGFloat) {
    eventWindow = window
    eventLocation = location
    eventDeltaX = deltaX
    super.init()
  }

  @available(*, unavailable)
  required init?(coder _: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  override var type: NSEvent.EventType {
    .scrollWheel
  }

  override var window: NSWindow? {
    eventWindow
  }

  override var locationInWindow: NSPoint {
    eventLocation
  }

  override var scrollingDeltaX: CGFloat {
    eventDeltaX
  }

  override var scrollingDeltaY: CGFloat {
    0
  }

  override var modifierFlags: NSEvent.ModifierFlags {
    []
  }

  override var hasPreciseScrollingDeltas: Bool {
    true
  }

  override var phase: NSEvent.Phase {
    .changed
  }

  override var momentumPhase: NSEvent.Phase {
    []
  }
}

/// `CGWindowListCreateImage`, looked up at run time: the SDK hides it, and it can still read
/// this process's own windows without a Screen Recording grant.
enum OwnWindowSnapshot {
  private typealias Create = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?

  static func image(of window: NSWindow) -> CGImage? {
    guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImage") else { return nil }
    let create = unsafeBitCast(symbol, to: Create.self)
    // optionIncludingWindow, boundsIgnoreFraming
    return create(.null, 1 << 3, UInt32(window.windowNumber), 1 << 0)?.takeRetainedValue()
  }
}
