//
//  AllInOneLiveRegionUpdateCoalescer.swift
//  Snapzy
//
//  Caps live All-in-One drag geometry at one apply per display frame (#900). Each apply
//  redraws the region overlay and moves the Liquid Glass dock, which WindowServer then has to
//  re-sample, so applying faster than the display refreshes only burns CPU on both sides.
//

import AppKit
import QuartzCore

@MainActor
final class AllInOneLiveRegionUpdateCoalescer: NSObject {
  /// Explicit nonisolated deinit avoids back-deployed main-actor executor abort on macOS 13–15 (#668).
  nonisolated deinit {}

  /// Stop ticking after ~0.5 s at 60 Hz without updates; the next submit restarts the link.
  private static let idleFramesBeforePause = 30
  /// If no tick arrived for this long the link is not running (hidden window, display change):
  /// apply directly rather than let a drag freeze until mouse-up.
  private static let stalledLinkInterval: CFTimeInterval = 0.05
  /// macOS 13 has no `NSView` display link: throttle to 60 Hz on a timer instead.
  private static let fallbackInterval: CFTimeInterval = 1.0 / 60.0

  private let apply: (CGRect) -> Void
  private var pending: CGRect?
  private var appliedThisFrame = false
  private var lastApplyTime: CFTimeInterval = 0
  private var idleFrames = 0
  private var link: AnyObject?
  private weak var linkView: NSView?
  private var isFallbackFlushScheduled = false

  init(apply: @escaping (CGRect) -> Void) {
    self.apply = apply
    super.init()
  }

  /// Applies `rect` now when this frame has not applied one yet, so the first update of a frame
  /// adds no latency. Later updates in the same frame collapse into one apply on the next tick.
  func submit(_ rect: CGRect, from view: NSView?) {
    let now = CACurrentMediaTime()
    if #available(macOS 14.0, *), let view {
      startLinkIfNeeded(on: view)
      idleFrames = 0
      if appliedThisFrame, now - lastApplyTime < Self.stalledLinkInterval {
        pending = rect
        return
      }
      appliedThisFrame = true
      applyNow(rect, at: now)
      return
    }
    submitWithoutDisplayLink(rect, now: now)
  }

  /// Applies the pending rect now. Call when the gesture ends, before committing its result.
  func flush() {
    guard let rect = pending else { return }
    applyNow(rect, at: CACurrentMediaTime())
  }

  /// Drops the pending rect. Call before a direct geometry change so a late tick can't undo it.
  func discardPending() {
    pending = nil
  }

  /// Stops the display link and breaks its retain on `self`. Call when the overlays close.
  func invalidate() {
    pending = nil
    appliedThisFrame = false
    idleFrames = 0
    stopLink()
  }

  private func applyNow(_ rect: CGRect, at time: CFTimeInterval) {
    pending = nil
    lastApplyTime = time
    apply(rect)
  }

  private func submitWithoutDisplayLink(_ rect: CGRect, now: CFTimeInterval) {
    let wait = Self.fallbackInterval - (now - lastApplyTime)
    guard wait > 0 else {
      applyNow(rect, at: now)
      return
    }
    pending = rect
    guard !isFallbackFlushScheduled else { return }
    isFallbackFlushScheduled = true
    DispatchQueue.main.asyncAfter(deadline: .now() + wait) { [weak self] in
      guard let self else { return }
      self.isFallbackFlushScheduled = false
      self.flush()
    }
  }

  private func stopLink() {
    if #available(macOS 14.0, *) {
      (link as? CADisplayLink)?.invalidate()
    }
    link = nil
    linkView = nil
  }

  @available(macOS 14.0, *)
  private func startLinkIfNeeded(on view: NSView) {
    // Pace to the display under the drag: rebind when the gesture moves to another overlay.
    if let link = link as? CADisplayLink, linkView === view {
      link.isPaused = false
      return
    }
    stopLink()
    let link = view.displayLink(target: self, selector: #selector(tick(_:)))
    // Request full display refresh rate (e.g. 120 Hz on ProMotion) even when Snapzy is a
    // non-activating background UIElement app.
    if let maxFPS = view.window?.screen?.maximumFramesPerSecond, maxFPS > 60 {
      let maxRate = Float(maxFPS)
      link.preferredFrameRateRange = CAFrameRateRange(
        minimum: 60,
        maximum: maxRate,
        preferred: maxRate
      )
    }
    link.add(to: .main, forMode: .common)
    self.link = link
    linkView = view
  }

  @available(macOS 14.0, *)
  @objc private func tick(_ link: CADisplayLink) {
    if let rect = pending {
      // Spend this frame's budget on the newest rect; `appliedThisFrame` stays true.
      applyNow(rect, at: CACurrentMediaTime())
      return
    }
    appliedThisFrame = false
    idleFrames += 1
    if idleFrames >= Self.idleFramesBeforePause {
      link.isPaused = true
    }
  }
}
