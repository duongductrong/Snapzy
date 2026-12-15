//
//  AllInOneHUDWindows.swift
//  Snapzy
//
//  Single unified floating NSPanel hosting the Twin-Pod Liquid Glass Dock.
//  One window = one GlassEffectContainer = native macOS 26/27 batched Liquid Glass rendering,
//  with a transparent shadow margin (`hasShadow = false`) so native glass shadows and macOS 13–15
//  per-pod drop shadows never clip or box. Dynamically enables key focus only while editing inline
//  W × H fields.
//

import AppKit
import Combine
import SwiftUI

@MainActor
final class AllInOneActionBarWindow: NSPanel {
  /// Transparent margin around the twin pods inside the borderless panel so native Liquid Glass
  /// elevation shadows (macOS 26/27) and per-pod fallback shadows (macOS 13–15) are never clipped
  /// square at the window edge. Pointer events inside this margin pass straight through via
  /// `AllInOneDockHostingView.hitTest(_:)`.
  static let shadowInsets = EdgeInsets(top: 12, leading: 16, bottom: 20, trailing: 16)

  private static var horizontalShadowMargin: CGFloat {
    shadowInsets.leading + shadowInsets.trailing
  }

  private static var verticalShadowMargin: CGFloat {
    shadowInsets.top + shadowInsets.bottom
  }

  private weak var sessionState: AllInOneSessionState?
  private var targetObservation: AnyCancellable?
  private var configObservation: AnyCancellable?
  private var themeObservation: AnyCancellable?
  private var anchorRect: CGRect
  private var lastLayoutScope: AllInOneTargetScope
  private var isLayoutRefreshScheduled = false
  private var isHiddenForLiveDrag = false
  private var isClosed = false

  /// Non-activating during normal framing; becomes key only while inline W × H fields are active.
  var allowsKeyFocus: Bool = false

  init(
    anchorRect: CGRect,
    state: AllInOneSessionState,
    store: AllInOneConfigurationStore,
    onSelectScope: @escaping (AllInOneTargetScope) -> Void,
    onExecuteAction: @escaping (AllInOneActionKind) -> Void,
    onApplySize: @escaping (_ width: CGFloat, _ height: CGFloat) -> Void,
    onSelectAspectPreset: @escaping (AllInOneAspectRatioPreset) -> Void,
    onToggleAspectLock: @escaping () -> Void,
    onCenterOnDisplay: @escaping () -> Void,
    onRecallLastArea: @escaping () -> Void,
    onInteractiveFocusChanged: @escaping (Bool) -> Void,
    onOpenCustomize: @escaping () -> Void
  ) {
    self.anchorRect = anchorRect
    self.sessionState = state
    self.lastLayoutScope = state.scope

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
    // Depth comes from native Liquid Glass (macOS 26+) or per-pod fallback shadows (macOS 13–15);
    // a window-level shadow boxes twin borderless pods and stalls WindowServer during drags.
    hasShadow = false
    animationBehavior = .none
    hidesOnDeactivate = false
    isReleasedWhenClosed = false
    collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
    appearance = ThemeManager.shared.nsAppearance
    CaptureChromeWindowRegistry.configure(self, role: .captureOverlay)

    let root = AllInOneActionBarHostView(
      shadowInsets: Self.shadowInsets,
      content: AllInOneActionBarView(
        state: state,
        store: store,
        onSelectScope: onSelectScope,
        onExecuteAction: onExecuteAction,
        onApplySize: onApplySize,
        onSelectAspectPreset: onSelectAspectPreset,
        onToggleAspectLock: onToggleAspectLock,
        onCenterOnDisplay: onCenterOnDisplay,
        onRecallLastArea: onRecallLastArea,
        onInteractiveFocusChanged: onInteractiveFocusChanged,
        onEditingDimensionsChanged: { [weak self] isEditing in
          guard let self, !self.isClosed else { return }
          self.allowsKeyFocus = isEditing
          if isEditing {
            self.makeKeyAndOrderFront(nil)
          } else {
            self.makeFirstResponder(nil)
          }
        },
        onOpenCustomize: onOpenCustomize
      )
    )

    let hosting = AllInOneDockHostingView(rootView: root)
    hosting.shadowInsets = Self.shadowInsets
    // Keep intrinsic sizing for explicit `fittingSize` measurement without `.minSize`/`.maxSize`
    // auto-resizing fighting `setFrame` inside a Liquid Glass container.
    hosting.sizingOptions = [.intrinsicContentSize]
    hosting.wantsLayer = true
    hosting.layer?.backgroundColor = NSColor.clear.cgColor
    contentView = hosting

    // Only relayout when geometry can actually change (scope change or read-only window/display
    // text change). In `.area` mode, W × H wells are fixed-width so live drags only reposition.
    // `targetDidChange` is a plain subject: unlike `$target` it never replays the current value.
    targetObservation = state.targetDidChange
      .sink { [weak self] newTarget in
        guard let self, !self.isClosed else { return }
        let scopeChanged = newTarget.scope != self.lastLayoutScope
        if scopeChanged {
          self.lastLayoutScope = newTarget.scope
        }
        if scopeChanged || newTarget.scope != .area {
          self.scheduleLayoutRefresh()
        }
      }

    configObservation = store.$configuration
      .dropFirst()
      .sink { [weak self] _ in
        self?.scheduleLayoutRefresh()
      }

    themeObservation = ThemeManager.shared.objectWillChange
      .receive(on: DispatchQueue.main)
      .sink { [weak self] _ in
        guard let self, !self.isClosed else { return }
        self.appearance = ThemeManager.shared.nsAppearance
      }

    refreshLayout(animated: false)
  }

  func presentSmoothly() {
    guard !isClosed else { return }
    if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
      alphaValue = 1
      orderFrontRegardless()
      return
    }
    alphaValue = 0
    orderFrontRegardless()
    NSAnimationContext.runAnimationGroup { ctx in
      ctx.duration = 0.14
      ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
      animator().alphaValue = 1
    }
  }

  func updateAnchorRect(_ rect: CGRect) {
    guard !isClosed else { return }
    anchorRect = rect
    guard !isHiddenForLiveDrag else { return }
    reposition()
  }

  /// Hides the floating glass panel while a move/resize drag is in progress so macOS 26/27
  /// never stalls the main thread on per-frame `setFrameOrigin` fence IPCs (`_CASCreateFencePort`)
  /// or Liquid Glass backdrop re-sampling. Reveals smoothly at the settled anchor on release.
  func setHiddenForLiveDrag(_ hidden: Bool) {
    guard !isClosed, isHiddenForLiveDrag != hidden else { return }
    isHiddenForLiveDrag = hidden
    if hidden {
      orderOut(nil)
      return
    }
    reposition()
    if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
      alphaValue = 1
      orderFrontRegardless()
      return
    }
    alphaValue = 0
    orderFrontRegardless()
    NSAnimationContext.runAnimationGroup { ctx in
      ctx.duration = 0.10
      ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
      animator().alphaValue = 1
    }
  }

  func refreshLayout(animated: Bool) {
    guard !isClosed, let contentView else { return }
    contentView.layoutSubtreeIfNeeded()
    let fitting = contentView.fittingSize
    let size = CGSize(
      width: max(140 + Self.horizontalShadowMargin, fitting.width.rounded(.up)),
      height: max(40 + Self.verticalShadowMargin, fitting.height.rounded(.up))
    )
    let origin = computeOrigin(for: size)
    let targetFrame = CGRect(origin: origin, size: size)
    guard frame != targetFrame else { return }
    setFrame(targetFrame, display: true, animate: animated)
  }

  override func close() {
    guard !isClosed else { return }
    isClosed = true
    isLayoutRefreshScheduled = false
    allowsKeyFocus = false

    targetObservation?.cancel()
    targetObservation = nil
    configObservation?.cancel()
    configObservation = nil
    themeObservation?.cancel()
    themeObservation = nil

    makeFirstResponder(nil)
    sessionState?.dismissTransientUI()

    // Detach any lingering popover child windows before tearing down the host panel.
    for child in childWindows ?? [] {
      removeChildWindow(child)
      child.orderOut(nil)
    }

    orderOut(nil)
    super.close()
  }

  private func scheduleLayoutRefresh() {
    guard !isClosed, !isLayoutRefreshScheduled else { return }
    isLayoutRefreshScheduled = true
    DispatchQueue.main.async { [weak self] in
      guard let self else { return }
      self.isLayoutRefreshScheduled = false
      guard !self.isClosed else { return }
      self.refreshLayout(animated: false)
    }
  }

  private func reposition() {
    let origin = computeOrigin(for: frame.size)
    guard frame.origin != origin else { return }
    setFrameOrigin(origin)
  }

  private func computeOrigin(for windowSize: CGSize) -> CGPoint {
    let screen = containingScreen(for: anchorRect)
    let visibleBarSize = CGSize(
      width: max(1, windowSize.width - Self.horizontalShadowMargin),
      height: max(1, windowSize.height - Self.verticalShadowMargin)
    )
    let visibleOrigin = AllInOneToolbarPlacement.actionBarOrigin(
      barSize: visibleBarSize,
      anchorRect: anchorRect,
      screenFrame: screen.visibleFrame
    )
    return CGPoint(
      x: visibleOrigin.x - Self.shadowInsets.leading,
      y: visibleOrigin.y - Self.shadowInsets.bottom
    )
  }

  private func containingScreen(for rect: CGRect) -> NSScreen {
    let intersecting = NSScreen.screens.filter { !$0.frame.intersection(rect).isNull && !$0.frame.intersection(rect).isEmpty }
    if let best = intersecting.max(by: { a, b in
      let areaA = a.frame.intersection(rect).width * a.frame.intersection(rect).height
      let areaB = b.frame.intersection(rect).width * b.frame.intersection(rect).height
      return areaA < areaB
    }) {
      return best
    }
    return ScreenUtility.activeScreen()
  }

  override var canBecomeKey: Bool { allowsKeyFocus && !isClosed }
  override var canBecomeMain: Bool { false }
}

// MARK: - Appearance-Synced Host Wrapper & Pass-Through Hosting View

/// Wraps `AllInOneActionBarView` with the transparent shadow margin and live `ThemeManager` sync.
/// Leaves `.preferredColorScheme(nil)` when Snapzy follows `.system` so macOS 26/27 Appearance →
/// Liquid Glass (Clear ↔ Tinted), Light/Dark, Increase Contrast, and Reduce Transparency propagate
/// directly from AppKit.
private struct AllInOneActionBarHostView: View {
  let shadowInsets: EdgeInsets
  let content: AllInOneActionBarView

  @ObservedObject private var themeManager = ThemeManager.shared

  private var resolvedColorScheme: ColorScheme? {
    themeManager.preferredAppearance == .system ? nil : themeManager.systemAppearance
  }

  var body: some View {
    content
      .padding(shadowInsets)
      .preferredColorScheme(resolvedColorScheme)
  }
}

/// Passes pointer events inside the transparent shadow margin straight through to the selection
/// overlay beneath, so selection resize handles near the dock remain unobstructed.
private final class AllInOneDockHostingView<Content: View>: NSHostingView<Content> {
  var shadowInsets = EdgeInsets()

  override func hitTest(_ point: NSPoint) -> NSView? {
    let localPoint = convert(point, from: superview)
    let minYInset = isFlipped ? shadowInsets.top : shadowInsets.bottom
    let interactiveBounds = NSRect(
      x: bounds.minX + shadowInsets.leading,
      y: bounds.minY + minYInset,
      width: max(0, bounds.width - shadowInsets.leading - shadowInsets.trailing),
      height: max(0, bounds.height - shadowInsets.top - shadowInsets.bottom)
    )
    guard interactiveBounds.contains(localPoint) else { return nil }
    return super.hitTest(point)
  }
}
