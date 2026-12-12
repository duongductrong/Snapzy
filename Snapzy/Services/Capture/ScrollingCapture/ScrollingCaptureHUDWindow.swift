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
  private var anchorRect: CGRect
  private var modelObservation: AnyCancellable?
  private var isRefreshScheduled = false

  init(
    anchorRect: CGRect,
    model: ScrollingCaptureSessionModel,
    onStart: @escaping () -> Void,
    onDone: @escaping () -> Void,
    onCancel: @escaping () -> Void,
    onToggleAutoScroll: @escaping () -> Void
  ) {
    self.anchorRect = anchorRect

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
    hasShadow = true
    hidesOnDeactivate = false
    collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
    appearance = ThemeManager.shared.nsAppearance
    contentView = NSHostingView(rootView: ScrollingCaptureHUDView(
      model: model,
      onStart: onStart,
      onDone: onDone,
      onCancel: onCancel,
      onToggleAutoScroll: onToggleAutoScroll
    ))

    // The model publishes many times a second while a capture scrolls, and each
    // refresh ran a full layout plus a window setFrame (~80 ms of main thread per
    // second in a trace). Coalesce to one refresh per main-queue turn.
    modelObservation = model.objectWillChange.sink { [weak self] _ in
      guard let self, !self.isRefreshScheduled else { return }
      self.isRefreshScheduled = true
      DispatchQueue.main.async { [weak self] in
        guard let self else { return }
        self.isRefreshScheduled = false
        self.refreshContentSize()
      }
    }

    refreshContentSize()
  }

  func updateAnchorRect(_ rect: CGRect) {
    anchorRect = rect
    refreshContentSize()
  }

  func refreshContentSize() {
    guard let contentView else { return }

    contentView.layoutSubtreeIfNeeded()
    let size = Self.resolvedContentSize(for: contentView.fittingSize)
    if frame.size != size {
      setContentSize(size)
    }
    position(near: anchorRect, size: size)
  }

  nonisolated static func resolvedContentSize(for fittingSize: CGSize) -> CGSize {
    CGSize(
      width: max(180, fittingSize.width.rounded(.up)),
      height: max(34, fittingSize.height.rounded(.up))
    )
  }

  private func position(near rect: CGRect, size: CGSize) {
    guard let screen = NSScreen.screens.first(where: { $0.frame.intersects(rect) }) ?? NSScreen.main else {
      return
    }

    let visible = screen.visibleFrame
    let x = min(max(visible.minX + 12, rect.midX - size.width / 2), visible.maxX - size.width - 12)
    let y = min(visible.maxY - size.height - 12, rect.maxY + 16)
    let target = CGRect(x: x, y: y, width: size.width, height: size.height)
    guard frame != target else { return }
    setFrame(target, display: false)
  }

  override var canBecomeKey: Bool { false }
  override var canBecomeMain: Bool { false }
}
