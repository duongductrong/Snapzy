//
//  CaptureDelayCountdownController.swift
//  Snapzy
//
//  Shows a small non-activating countdown HUD before a delayed screenshot.
//  The HUD never takes focus, so menus and hover states opened in other apps
//  stay open until the capture fires. Esc or clicking the HUD cancels.
//

import AppKit
import Combine
import SwiftUI

@MainActor
final class CaptureDelayCountdownController {
  static let shared = CaptureDelayCountdownController()

  /// Time for the HUD to leave the screen before the capture starts.
  private let hudDismissSettleDelay: TimeInterval = 0.15

  private let model = CaptureDelayCountdownModel()
  private var panel: NSPanel?
  private var timer: Timer?
  private var countdown = CaptureDelayCountdown(seconds: 0)
  private var onFinish: (@MainActor () -> Void)?
  private var onCancel: (@MainActor () -> Void)?
  /// The capture scheduled after the HUD settles; still part of the countdown.
  private var pendingCapture: Task<Void, Never>?
  private var globalKeyMonitor: Any?
  private var localKeyMonitor: Any?

  private init() {}

  var isActive: Bool { onFinish != nil || pendingCapture != nil }

  /// Count down `seconds`, then run `onFinish`. Ignored while another
  /// countdown is running. `detail` is an optional line under the digits
  /// (used by delayed fullscreen so the HUD says what will be captured).
  func start(
    seconds: Int,
    captureName: String,
    detail: String? = nil,
    onCancel: (@MainActor () -> Void)? = nil,
    onFinish: @escaping @MainActor () -> Void
  ) {
    guard !isActive else {
      DiagnosticLogger.shared.log(.debug, .capture, "Capture delay ignored: countdown already running", context: [
        "capture": captureName,
      ])
      onCancel?()
      return
    }
    guard seconds > 0 else {
      onFinish()
      return
    }

    DiagnosticLogger.shared.log(.info, .capture, "Capture delay started", context: [
      "capture": captureName,
      "seconds": "\(seconds)",
    ])
    self.onFinish = onFinish
    self.onCancel = onCancel
    countdown = CaptureDelayCountdown(seconds: seconds)
    model.remainingSeconds = seconds
    model.detail = detail
    showPanel()
    installKeyMonitors()

    let timer = Timer(timeInterval: 1, repeats: true) { _ in
      Task { @MainActor in CaptureDelayCountdownController.shared.tick() }
    }
    RunLoop.main.add(timer, forMode: .common)
    self.timer = timer
  }

  func cancel() {
    guard isActive else { return }
    DiagnosticLogger.shared.log(.info, .capture, "Capture delay cancelled")
    let cancelHandler = onCancel
    onFinish = nil
    onCancel = nil
    pendingCapture?.cancel()
    pendingCapture = nil
    tearDown()
    cancelHandler?()
  }

  private func tick() {
    let didFinish = countdown.tick()
    model.remainingSeconds = countdown.remainingSeconds
    guard didFinish, let onFinish else { return }

    self.onFinish = nil
    self.onCancel = nil
    tearDown()
    // Let the HUD disappear so it never ends up in the screenshot.
    let settleDelay = UInt64(hudDismissSettleDelay * 1_000_000_000)
    pendingCapture = Task { @MainActor [weak self] in
      try? await Task.sleep(nanoseconds: settleDelay)
      guard let self, !Task.isCancelled else { return }
      self.pendingCapture = nil
      onFinish()
    }
  }

  private func tearDown() {
    timer?.invalidate()
    timer = nil
    removeKeyMonitors()
    panel?.orderOut(nil)
  }

  // MARK: - Panel

  private func showPanel() {
    let panel = self.panel ?? makePanel()
    self.panel = panel

    let size = Self.panelSize(showsDetail: model.detail != nil)
    let mouseLocation = NSEvent.mouseLocation
    let screen = NSScreen.screens.first { NSMouseInRect(mouseLocation, $0.frame, false) } ?? NSScreen.main
    if let visibleFrame = screen?.visibleFrame {
      panel.setFrame(
        NSRect(
          x: visibleFrame.midX - size.width / 2,
          y: visibleFrame.midY - size.height / 2,
          width: size.width,
          height: size.height
        ),
        display: false
      )
    } else {
      panel.setContentSize(size)
    }
    panel.applyCaptureWindowLevel(offset: CaptureWindowLevel.controlOffset)
    panel.orderFrontRegardless()
  }

  private static func panelSize(showsDetail: Bool) -> NSSize {
    showsDetail ? NSSize(width: 200, height: 176) : NSSize(width: 150, height: 150)
  }

  private func makePanel() -> NSPanel {
    let size = NSSize(width: 150, height: 150)
    let panel = NSPanel(
      contentRect: NSRect(origin: .zero, size: size),
      styleMask: [.borderless, .nonactivatingPanel],
      backing: .buffered,
      defer: true
    )
    panel.isFloatingPanel = true
    // Above menus and other app windows, so the countdown stays visible.
    panel.applyCaptureWindowLevel(offset: CaptureWindowLevel.controlOffset)
    panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
    panel.isOpaque = false
    panel.backgroundColor = .clear
    panel.hasShadow = true
    panel.hidesOnDeactivate = false
    panel.isReleasedWhenClosed = false
    CaptureChromeWindowRegistry.configure(panel, role: .captureOverlay)
    panel.contentView = FirstMouseHostingView(rootView: CaptureDelayCountdownView(model: model) { [weak self] in
      self?.cancel()
    })
    return panel
  }

  // MARK: - Esc to cancel

  private func installKeyMonitors() {
    // Global monitor covers the usual case (another app is frontmost); it only
    // delivers events when Snapzy has Accessibility permission. The local
    // monitor covers Snapzy itself being active.
    globalKeyMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] event in
      guard event.keyCode == 53 else { return }
      Task { @MainActor in self?.cancel() }
    }
    localKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
      guard event.keyCode == 53, self?.isActive == true else { return event }
      self?.cancel()
      return nil
    }
  }

  private func removeKeyMonitors() {
    if let globalKeyMonitor { NSEvent.removeMonitor(globalKeyMonitor) }
    if let localKeyMonitor { NSEvent.removeMonitor(localKeyMonitor) }
    globalKeyMonitor = nil
    localKeyMonitor = nil
  }
}

// MARK: - HUD view

/// The panel never becomes key, so the first click must reach SwiftUI directly.
private final class FirstMouseHostingView<Content: View>: NSHostingView<Content> {
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

@MainActor
private final class CaptureDelayCountdownModel: ObservableObject {
  @Published var remainingSeconds = 0
  @Published var detail: String?
}

private struct CaptureDelayCountdownView: View {
  @ObservedObject var model: CaptureDelayCountdownModel
  let onCancel: () -> Void

  var body: some View {
    VStack(spacing: 6) {
      Text(verbatim: "\(model.remainingSeconds)")
        .font(.system(size: 64, weight: .semibold, design: .rounded))
        .monospacedDigit()
      if let detail = model.detail {
        Text(detail)
          .font(.system(size: 12, weight: .semibold))
          .lineLimit(1)
      }
      Text(L10n.ScreenCapture.captureDelayCancelHint)
        .font(.system(size: 11, weight: .medium))
        .foregroundStyle(.secondary)
    }
    .frame(
      width: model.detail == nil ? 150 : 200,
      height: model.detail == nil ? 150 : 176
    )
    .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
    .overlay(
      RoundedRectangle(cornerRadius: 24, style: .continuous)
        .strokeBorder(Color.primary.opacity(0.1))
    )
    .contentShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
    .onTapGesture(perform: onCancel)
    .accessibilityElement(children: .combine)
    .accessibilityAddTraits(.isButton)
  }
}
