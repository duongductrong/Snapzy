//
//  MemoryUndoToastController.swift
//  Snapzy
//
//  Transient non-activating Liquid Glass pill toast with an interactive Undo
//  button shown for 3.5s after shaking or closing a Screen Memory card into
//  Snapzy Notes.
//

import AppKit
import Combine
import SwiftUI

@MainActor
private final class MemoryUndoToastState: ObservableObject {
  @Published var message: String = ""
  @Published var isVisible: Bool = false

  init() {}

  // Explicit and nonisolated: see #668.
  deinit {}
}

@MainActor
final class MemoryUndoToastController {
  static let shared = MemoryUndoToastController()

  private var panel: MemoryUndoToastPanel?
  private let state = MemoryUndoToastState()
  private var onUndo: (() -> Void)?
  private var hideWorkItem: DispatchWorkItem?
  private var orderOutWorkItem: DispatchWorkItem?

  private init() {}

  // Explicit and nonisolated: see #668.
  deinit {}

  func show(message: String, on screen: NSScreen? = nil, onUndo: @escaping () -> Void) {
    hideWorkItem?.cancel()
    orderOutWorkItem?.cancel()

    self.onUndo = onUndo
    state.message = message

    let targetScreen = screen ?? NSScreen.main ?? NSScreen.screens.first
    guard let targetScreen else { return }

    let toastPanel = ensurePanel()
    let fittingWidth = toastPanel.contentView?.fittingSize.width ?? 296
    let width = min(max(ceil(fittingWidth) + 28, 280), 420)
    let height: CGFloat = 44
    let visible = targetScreen.visibleFrame
    let frame = CGRect(
      x: round(visible.midX - width * 0.5),
      y: round(visible.minY + 34),
      width: width,
      height: height
    )
    toastPanel.setFrame(frame, display: true)
    toastPanel.orderFrontRegardless()

    state.isVisible = true

    let hideItem = DispatchWorkItem { [weak self] in
      self?.dismiss()
    }
    hideWorkItem = hideItem
    DispatchQueue.main.asyncAfter(deadline: .now() + 3.5, execute: hideItem)
  }

  func dismiss() {
    hideWorkItem?.cancel()
    hideWorkItem = nil
    orderOutWorkItem?.cancel()

    state.isVisible = false
    let closeItem = DispatchWorkItem { [weak self] in
      self?.panel?.orderOut(nil)
    }
    orderOutWorkItem = closeItem
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.22, execute: closeItem)
  }

  private func triggerUndo() {
    let handler = onUndo
    onUndo = nil
    dismiss()
    handler?()
  }

  private func ensurePanel() -> MemoryUndoToastPanel {
    if let existing = panel {
      return existing
    }
    let created = MemoryUndoToastPanel()
    CaptureChromeWindowRegistry.configureAppWindow(created)
    let view = MemoryUndoToastView(state: state) { [weak self] in
      self?.triggerUndo()
    }
    created.contentView = NSHostingView(rootView: view)
    panel = created
    return created
  }
}

@MainActor
private final class MemoryUndoToastPanel: NSPanel {
  init() {
    super.init(
      contentRect: NSRect(x: 0, y: 0, width: 296, height: 44),
      styleMask: [.borderless, .nonactivatingPanel],
      backing: .buffered,
      defer: false
    )
    isFloatingPanel = true
    level = .floating
    backgroundColor = .clear
    isOpaque = false
    hasShadow = true
    hidesOnDeactivate = false
    isReleasedWhenClosed = false
    collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
  }

  // Explicit and nonisolated: see #668.
  deinit {}

  override var canBecomeKey: Bool { false }
  override var canBecomeMain: Bool { false }
}

private struct MemoryUndoToastView: View {
  @ObservedObject var state: MemoryUndoToastState
  let onUndo: () -> Void

  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    HStack(spacing: 10) {
      Image(systemName: "note.text")
        .font(.system(size: 12, weight: .semibold))
        .foregroundStyle(LiquidGlassTokens.inkOverlay.opacity(0.85))
        .opacity(state.isVisible ? 1 : 0)

      Text(state.message)
        .font(.system(size: 12.5, weight: .medium))
        .foregroundStyle(LiquidGlassTokens.inkOverlay)
        .lineLimit(1)
        .opacity(state.isVisible ? 1 : 0)

      Spacer(minLength: 4)

      Button(action: onUndo) {
        Text(L10n.ScreenMemory.actionUndo)
          .font(.system(size: 12, weight: .semibold))
          .foregroundStyle(LiquidGlassTokens.inkOnAccent)
          .padding(.horizontal, 10)
          .padding(.vertical, 4)
          .background(
            Capsule(style: .continuous)
              .fill(Color.accentColor)
          )
          .contentShape(Capsule(style: .continuous))
          .opacity(state.isVisible ? 1 : 0)
      }
      .buttonStyle(.plain)
      .allowsHitTesting(state.isVisible)
    }
    .padding(.horizontal, 14)
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .liquidGlassSurface(
      shape: Capsule(style: .continuous),
      isVisible: state.isVisible,
      substrate: LiquidGlassTokens.baseDarkness,
      tint: 0.08,
      layer: .backdrop,
      isInteractive: true,
      nativeGlassTint: Color.black.opacity(0.56)
    )
    .contentShape(Capsule(style: .continuous))
    .scaleEffect(state.isVisible ? 1.0 : 0.90)
    .animation(reduceMotion ? .easeOut(duration: 0.14) : LiquidGlassTokens.settleSpring, value: state.isVisible)
  }
}
