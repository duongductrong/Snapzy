//
//  ScrollingCaptureHUDWindow.swift
//  Snapzy
//
//  Floating control HUD for scrolling capture sessions.
//

import AppKit
import Combine
import SwiftUI

final class ScrollingCaptureHUDWindow: NSPanel {
  /// Explicit nonisolated deinit avoids back-deployed main-actor executor abort on macOS 13–15 (#668).
  nonisolated deinit {}

  private var anchorRect: CGRect
  private let prefersBelow: Bool
  private weak var model: ScrollingCaptureSessionModel?
  private var phaseObservation: AnyCancellable?
  private var lastMeasuredPhase: ScrollingCapturePhase?
  private var cachedSize: CGSize = .zero
  private lazy var layoutCoalescer = ScrollingCaptureDisplayUpdateCoalescer { [weak self] in
    self?.refreshContentSize()
  }

  init(
    anchorRect: CGRect,
    model: ScrollingCaptureSessionModel,
    onStart: @escaping () -> Void,
    onDone: @escaping () -> Void,
    onCancel: @escaping () -> Void,
    onToggleAutoScroll: @escaping () -> Void,
    onKeepCapturing: @escaping () -> Void = {},
    onDiscard: @escaping () -> Void = {}
  ) {
    self.anchorRect = anchorRect
    // Sample once so moving to a control or changing capture phase cannot flip the HUD.
    prefersBelow = NSEvent.mouseLocation.y <= anchorRect.midY
    self.model = model

    super.init(
      contentRect: .zero,
      styleMask: [.borderless, .nonactivatingPanel],
      backing: .buffered,
      defer: false
    )

    isFloatingPanel = true
    level = .popUpMenu
    isOpaque = false
    backgroundColor = .clear
    CaptureChromeWindowRegistry.configure(self, role: .captureOverlay)
    // WindowServer outlines a transparent panel's shadow with a dark rim that reads as a black
    // border around the rounded chrome, so depth comes from the glass itself.
    hasShadow = false
    hidesOnDeactivate = false
    isReleasedWhenClosed = false
    collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
    appearance = ThemeManager.shared.nsAppearance
    contentView = NSHostingView(rootView: ScrollingCaptureHUDView(
      model: model,
      onStart: onStart,
      onDone: onDone,
      onCancel: onCancel,
      onToggleAutoScroll: onToggleAutoScroll,
      onKeepCapturing: onKeepCapturing,
      onDiscard: onDiscard
    ))

    // HUD button widths stay fixed while capturing; only phase changes and the discard
    // confirmation alter HUD layout.
    phaseObservation = model.$phase
      .map { $0 == .ready }
      .combineLatest(model.$isConfirmingDiscard)
      .removeDuplicates { $0 == $1 }
      .dropFirst()
      .sink { [weak self] _ in
        DispatchQueue.main.async {
          guard let self else { return }
          self.lastMeasuredPhase = nil
          self.layoutCoalescer.schedule(from: self.contentView)
        }
      }

    refreshContentSize()
  }

  override func orderOut(_ sender: Any?) {
    layoutCoalescer.invalidate()
    super.orderOut(sender)
  }

  override func close() {
    layoutCoalescer.invalidate()
    phaseObservation?.cancel()
    phaseObservation = nil
    super.close()
    // Panels that were on screen have been seen to outlive `close()`. Drop the content so the
    // model and its preview images go regardless; deferred because the HUD closes from its own button.
    DispatchQueue.main.async { self.contentView = nil }
  }

  func updateAnchorRect(_ rect: CGRect) {
    guard anchorRect != rect else { return }
    anchorRect = rect
    layoutCoalescer.schedule(from: contentView)
  }

  func refreshContentSize() {
    guard let contentView else { return }

    let currentPhase = model?.phase
    let size: CGSize
    if lastMeasuredPhase == currentPhase, cachedSize.width > 0, cachedSize.height > 0 {
      size = cachedSize
    } else {
      let interval = ScrollingCaptureSignpost.begin(
        "Layout HUD",
        session: model?.sessionID ?? 0,
        revision: model?.previewRevision ?? model?.acceptedFrameCount ?? 0
      )
      defer { ScrollingCaptureSignpost.end(interval) }
      contentView.layoutSubtreeIfNeeded()
      let inset = ScrollingCaptureChromeMetrics.windowInset
      let fitting = contentView.fittingSize
      size = Self.resolvedContentSize(
        for: CGSize(width: fitting.width - inset * 2, height: fitting.height - inset * 2)
      )
      cachedSize = size
      lastMeasuredPhase = currentPhase
    }

    // Place the visible glass, then grow the window by its transparent margin.
    let inset = ScrollingCaptureChromeMetrics.windowInset
    let targetFrame = resolvedFrame(near: anchorRect, size: size).insetBy(dx: -inset, dy: -inset)
    guard frame != targetFrame else { return }
    setFrame(targetFrame, display: false)
  }

  nonisolated static func resolvedContentSize(for fittingSize: CGSize) -> CGSize {
    CGSize(
      width: max(180, fittingSize.width.rounded(.up)),
      height: max(34, fittingSize.height.rounded(.up))
    )
  }

  private func resolvedFrame(near rect: CGRect, size: CGSize) -> CGRect {
    guard let screen = NSScreen.screens.first(where: { $0.frame.intersects(rect) }) ?? NSScreen.main else {
      let inset = ScrollingCaptureChromeMetrics.windowInset
      return CGRect(x: frame.minX + inset, y: frame.minY + inset, width: size.width, height: size.height)
    }

    return Self.resolvedContentFrame(near: rect, size: size, visible: screen.visibleFrame, prefersBelow: prefersBelow)
  }

  nonisolated static func resolvedContentFrame(
    near rect: CGRect, size: CGSize, visible: CGRect, prefersBelow: Bool
  ) -> CGRect {
    let minY = visible.minY + 12
    let maxY = visible.maxY - size.height - 12
    let below = rect.minY - 16 - size.height
    let above = rect.maxY + 16
    let fitsBelow = below >= minY
    let fitsAbove = above <= maxY
    // Prefer the finishing edge when both sides fit. With a full-height selection,
    // keep the controls on screen at that edge instead of hiding them behind the Dock.
    let useBelow = fitsBelow == fitsAbove ? prefersBelow : fitsBelow
    let y = min(max(useBelow ? below : above, minY), maxY)
    let x = min(max(visible.minX + 12, rect.midX - size.width / 2), visible.maxX - size.width - 12)
    return CGRect(x: x.rounded(), y: y.rounded(), width: size.width, height: size.height)
  }

  override var canBecomeKey: Bool { false }
  override var canBecomeMain: Bool { false }
}
