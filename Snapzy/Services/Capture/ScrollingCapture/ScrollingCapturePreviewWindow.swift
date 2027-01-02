//
//  ScrollingCapturePreviewWindow.swift
//  Snapzy
//
//  Floating non-interactive preview window for scrolling capture sessions.
//

import AppKit
import Combine
import QuartzCore
import SwiftUI

/// Coalesces MainActor window geometry applies to at most once per display frame.
@MainActor
final class ScrollingCaptureDisplayUpdateCoalescer: NSObject {
  /// Explicit nonisolated deinit avoids back-deployed main-actor executor abort on macOS 13–15.
  nonisolated deinit {}

  private static let idleFramesBeforePause = 30
  private static let stalledLinkInterval: CFTimeInterval = 0.05
  private static let fallbackInterval: CFTimeInterval = 1.0 / 60.0

  private let apply: () -> Void
  private var hasPending = false
  private var appliedThisFrame = false
  private var lastApplyTime: CFTimeInterval = 0
  private var idleFrames = 0
  private var link: AnyObject?
  private weak var linkView: NSView?
  private var isFallbackFlushScheduled = false

  init(apply: @escaping () -> Void) {
    self.apply = apply
    super.init()
  }

  func schedule(from view: NSView?) {
    let now = CACurrentMediaTime()
    if #available(macOS 14.0, *), let view, view.window != nil {
      startLinkIfNeeded(on: view)
      idleFrames = 0
      if appliedThisFrame, now - lastApplyTime < Self.stalledLinkInterval {
        hasPending = true
        return
      }
      appliedThisFrame = true
      applyNow(at: now)
      return
    }
    scheduleWithoutDisplayLink(now: now)
  }

  func invalidate() {
    hasPending = false
    appliedThisFrame = false
    idleFrames = 0
    stopLink()
  }

  private func applyNow(at time: CFTimeInterval) {
    hasPending = false
    lastApplyTime = time
    apply()
  }

  private func scheduleWithoutDisplayLink(now: CFTimeInterval) {
    let wait = Self.fallbackInterval - (now - lastApplyTime)
    guard wait > 0 else {
      applyNow(at: now)
      return
    }
    hasPending = true
    guard !isFallbackFlushScheduled else { return }
    isFallbackFlushScheduled = true
    DispatchQueue.main.asyncAfter(deadline: .now() + wait) { [weak self] in
      guard let self else { return }
      self.isFallbackFlushScheduled = false
      if self.hasPending {
        self.applyNow(at: CACurrentMediaTime())
      }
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
    if let link = link as? CADisplayLink, linkView === view {
      link.isPaused = false
      return
    }
    stopLink()
    let link = view.displayLink(target: self, selector: #selector(tick(_:)))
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
    if hasPending {
      applyNow(at: CACurrentMediaTime())
      return
    }
    appliedThisFrame = false
    idleFrames += 1
    if idleFrames >= Self.idleFramesBeforePause {
      link.isPaused = true
    }
  }
}

final class ScrollingCapturePreviewWindow: NSPanel {
  /// Explicit nonisolated deinit avoids back-deployed main-actor executor abort on macOS 13–15 (#668).
  nonisolated deinit {}

  private var anchorRect: CGRect
  private weak var model: ScrollingCaptureSessionModel?
  private var sizeObservation: AnyCancellable?
  private var targetSize: CGSize
  private var targetAxis: ScrollingCaptureAxis
  private var lastAppliedSize: CGSize = .zero
  private var lastAppliedAnchorRect: CGRect = .zero
  private var pinnedTopY: CGFloat?
  private lazy var layoutCoalescer = ScrollingCaptureDisplayUpdateCoalescer { [weak self] in
    self?.applyLayoutIfNeeded()
  }

  init(anchorRect: CGRect, model: ScrollingCaptureSessionModel) {
    self.anchorRect = anchorRect
    self.model = model
    self.targetAxis = model.axis
    self.targetSize = ScrollingCapturePreviewLayout.panelSize(for: model.activePreviewImage, axis: model.axis)

    super.init(
      contentRect: .zero,
      styleMask: [.borderless, .nonactivatingPanel],
      backing: .buffered,
      defer: false
    )

    isFloatingPanel = true
    // Keep the preview above the interactive region overlay (.floating)
    // while still leaving the HUD on top at .popUpMenu.
    level = NSWindow.Level(rawValue: NSWindow.Level.floating.rawValue + 1)
    isOpaque = false
    backgroundColor = .clear
    CaptureChromeWindowRegistry.configure(self, role: .captureOverlay)
    // WindowServer outlines a transparent panel's shadow with a dark rim that reads as a black
    // border around the rounded chrome, so depth comes from the glass itself.
    hasShadow = false
    hidesOnDeactivate = false
    isReleasedWhenClosed = false
    ignoresMouseEvents = true
    collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
    appearance = ThemeManager.shared.nsAppearance
    contentView = NSHostingView(rootView: ScrollingCapturePreviewView(model: model))

    // Only the capture direction and image dimensions affect panel geometry.
    sizeObservation = Publishers.CombineLatest3(model.$previewImage, model.$livePreviewImage, model.$axis)
      .map { preview, live, axis in
        (ScrollingCapturePreviewLayout.panelSize(for: preview ?? live, axis: axis), axis)
      }
      .removeDuplicates { $0 == $1 }
      .sink { [weak self] newSize, axis in
        guard let self else { return }
        if self.targetAxis != axis { self.pinnedTopY = nil }
        self.targetAxis = axis
        self.targetSize = newSize
        self.layoutCoalescer.schedule(from: self.contentView)
      }

    applyLayoutIfNeeded()
  }

  override func orderOut(_ sender: Any?) {
    layoutCoalescer.invalidate()
    super.orderOut(sender)
  }

  override func close() {
    layoutCoalescer.invalidate()
    sizeObservation?.cancel()
    sizeObservation = nil
    super.close()
    // Panels that were on screen have been seen to outlive `close()`. Drop the content so the
    // model and its preview images go regardless; deferred because the HUD closes from its own button.
    DispatchQueue.main.async { self.contentView = nil }
  }

  func updateAnchorRect(_ rect: CGRect) {
    guard anchorRect != rect else { return }
    anchorRect = rect
    pinnedTopY = nil
    layoutCoalescer.schedule(from: contentView)
  }

  private func applyLayoutIfNeeded() {
    guard lastAppliedSize != targetSize || lastAppliedAnchorRect != anchorRect else {
      return
    }

    let interval = ScrollingCaptureSignpost.begin(
      "Layout preview window",
      session: model?.sessionID ?? 0,
      revision: model?.previewRevision ?? model?.acceptedFrameCount ?? 0
    )
    defer { ScrollingCaptureSignpost.end(interval) }

    lastAppliedSize = targetSize
    lastAppliedAnchorRect = anchorRect
    // Place the visible glass, then grow the window by its transparent margin.
    let inset = ScrollingCaptureChromeMetrics.windowInset
    let targetFrame = resolvedFrame(near: anchorRect, size: targetSize).insetBy(dx: -inset, dy: -inset)
    guard frame != targetFrame else { return }
    setFrame(targetFrame, display: false)
  }

  private func resolvedFrame(near rect: CGRect, size: CGSize) -> CGRect {
    guard let screen = NSScreen.screens.first(where: { $0.frame.intersects(rect) }) ?? NSScreen.main else {
      let inset = ScrollingCaptureChromeMetrics.windowInset
      return CGRect(x: frame.minX + inset, y: frame.minY + inset, width: size.width, height: size.height)
    }

    let visible = screen.visibleFrame
    if targetAxis == .horizontal,
       let placement = Self.horizontalFrame(near: rect, size: size, visible: visible) {
      return placement
    }
    let preferredX = rect.maxX + 20
    let fallbackX = rect.minX - size.width - 20
    let x = preferredX + size.width <= visible.maxX - 12
      ? preferredX
      : max(visible.minX + 12, fallbackX)

    // Keep the top edge anchored once placed so growing height expands downward
    // steadily without shifting the header or top of the preview during scrolling.
    let topY: CGFloat
    if let pinnedTopY {
      topY = pinnedTopY
    } else {
      let centeredY = min(
        max(visible.minY + 12, rect.midY - size.height / 2),
        visible.maxY - size.height - 12
      )
      topY = centeredY + size.height
      pinnedTopY = topY
    }

    let y = min(max(visible.minY + 12, topY - size.height), visible.maxY - size.height - 12)
    return CGRect(x: x.rounded(), y: y.rounded(), width: size.width, height: size.height)
  }

  /// Reserve the whole possible rail height so the preview never jumps across
  /// the selection as new columns arrive. Leave room for the scrollbar and HUD.
  static func horizontalFrame(near rect: CGRect, size: CGSize, visible: CGRect) -> CGRect? {
    let bounds = visible.insetBy(dx: 12, dy: 12)
    let maxHeight = ScrollingCapturePreviewLayout.panelSize(
      forPreviewHeight: ScrollingCapturePreviewLayout.maximumSize(for: .horizontal).height,
      showsCaption: true, axis: .horizontal
    ).height
    let x = min(max(bounds.minX, rect.midX - size.width / 2), bounds.maxX - size.width)
    let y: CGFloat
    if rect.minY - 36 - maxHeight >= bounds.minY {
      y = rect.minY - 36 - size.height
    } else if rect.maxY + 80 + maxHeight <= bounds.maxY {
      y = rect.maxY + 80
    } else {
      return nil
    }
    return CGRect(x: x.rounded(), y: y.rounded(), width: size.width, height: size.height)
  }

  override var canBecomeKey: Bool { false }
  override var canBecomeMain: Bool { false }
}
