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
import QuartzCore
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
  private var isGPUFollowingDrag = false
  private var dragBaseLocalOrigin: CGPoint = .zero
  private var lastDragTransformOffset: CGPoint = .zero
  private var dockSize: CGSize = .zero
  private var dockHostingView: NSView!
  private var isClosed = false

  /// The compact dock hosting view inside the full-screen transparent canvas.
  var dockView: NSView { dockHostingView }

  /// Current settled dock frame in global screen coordinates (including `shadowInsets`).
  var dockFrameInScreen: CGRect {
    let localOrigin = isGPUFollowingDrag
      ? CGPoint(
        x: dragBaseLocalOrigin.x + lastDragTransformOffset.x,
        y: dragBaseLocalOrigin.y + lastDragTransformOffset.y
      )
      : dockHostingView.frame.origin
    return CGRect(
      x: frame.minX + localOrigin.x,
      y: frame.minY + localOrigin.y,
      width: dockSize.width,
      height: dockSize.height
    )
  }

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
    applyCaptureWindowLevel(offset: CaptureWindowLevel.controlOffset)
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
    dockHostingView = hosting

    // Full-screen transparent pass-through canvas lets the dock follow the selection at 120 Hz
    // via GPU `layer.transform` with zero per-frame `NSWindow.setFrameOrigin` WindowServer stalls.
    let canvas = AllInOneDockCanvasView(frame: .zero)
    canvas.dockHostingView = hosting
    canvas.addSubview(hosting)
    contentView = canvas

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

  override func orderFrontRegardless() {
    applyCaptureWindowLevel(offset: CaptureWindowLevel.controlOffset)
    super.orderFrontRegardless()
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
    if isGPUFollowingDrag {
      repositionDuringGPUDrag()
    } else {
      repositionCommitted()
    }
  }

  /// Starts a live move/resize gesture:
  /// - `hideToolbar == false` (default): keeps the dock visible and follows the selection at
  ///   120 Hz via GPU `layer.transform` inside the fixed full-screen canvas (zero per-frame
  ///   `NSWindow.setFrameOrigin` fence IPCs or AppKit view relayout).
  /// - `hideToolbar == true`: temporarily hides the panel until release for an unobstructed view.
  func beginLiveDrag(hideToolbar: Bool) {
    guard !isClosed else { return }
    if hideToolbar {
      if isGPUFollowingDrag {
        isGPUFollowingDrag = false
        resetDragTransform()
      }
      guard !isHiddenForLiveDrag else { return }
      isHiddenForLiveDrag = true
      orderOut(nil)
      return
    }
    guard !isGPUFollowingDrag else { return }
    isGPUFollowingDrag = true
    dragBaseLocalOrigin = dockHostingView.frame.origin
    lastDragTransformOffset = .zero
  }

  /// Finishes a live move/resize gesture, committing the settled frame or fading back in.
  func endLiveDrag() {
    guard !isClosed else { return }
    if isHiddenForLiveDrag {
      isHiddenForLiveDrag = false
      repositionCommitted()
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
      return
    }
    if isGPUFollowingDrag {
      isGPUFollowingDrag = false
      repositionCommitted()
    }
  }

  func refreshLayout(animated: Bool) {
    guard !isClosed, let dockHostingView else { return }
    dockHostingView.layoutSubtreeIfNeeded()
    let fitting = dockHostingView.fittingSize
    let size = CGSize(
      width: max(140 + Self.horizontalShadowMargin, fitting.width.rounded(.up)),
      height: max(40 + Self.verticalShadowMargin, fitting.height.rounded(.up))
    )
    dockSize = size
    let bounds = resolvedScreenBounds(for: anchorRect)
    if frame != bounds.frame {
      setFrame(bounds.frame, display: false)
    }
    let globalOrigin = computeGlobalOrigin(for: size, visibleFrame: bounds.visibleFrame)
    let localOrigin = CGPoint(
      x: globalOrigin.x - bounds.frame.minX,
      y: globalOrigin.y - bounds.frame.minY
    )
    let targetDockFrame = CGRect(origin: localOrigin, size: size)
    CATransaction.begin()
    CATransaction.setDisableActions(!animated)
    dockHostingView.layer?.transform = CATransform3DIdentity
    if dockHostingView.frame != targetDockFrame {
      dockHostingView.frame = targetDockFrame
    }
    CATransaction.commit()
    dragBaseLocalOrigin = localOrigin
    lastDragTransformOffset = .zero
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

  private func resetDragTransform() {
    lastDragTransformOffset = .zero
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    dockHostingView?.layer?.transform = CATransform3DIdentity
    CATransaction.commit()
  }

  private func repositionDuringGPUDrag() {
    guard let dockHostingView else { return }
    let bounds = resolvedScreenBounds(for: anchorRect)
    let globalOrigin = computeGlobalOrigin(for: dockSize, visibleFrame: bounds.visibleFrame)
    let localOrigin = CGPoint(
      x: globalOrigin.x - bounds.frame.minX,
      y: globalOrigin.y - bounds.frame.minY
    )

    if frame != bounds.frame {
      // Selection crossed onto another display: relocate canvas once and reset drag baseline.
      CATransaction.begin()
      CATransaction.setDisableActions(true)
      dockHostingView.layer?.transform = CATransform3DIdentity
      setFrame(bounds.frame, display: false)
      dockHostingView.frame.origin = localOrigin
      CATransaction.commit()
      dragBaseLocalOrigin = localOrigin
      lastDragTransformOffset = .zero
      return
    }

    let offset = CGPoint(
      x: localOrigin.x - dragBaseLocalOrigin.x,
      y: localOrigin.y - dragBaseLocalOrigin.y
    )
    guard offset != lastDragTransformOffset else { return }
    lastDragTransformOffset = offset
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    dockHostingView.layer?.transform = CATransform3DMakeTranslation(offset.x, offset.y, 0)
    CATransaction.commit()
  }

  private func repositionCommitted() {
    guard let dockHostingView else { return }
    let bounds = resolvedScreenBounds(for: anchorRect)
    if frame != bounds.frame {
      setFrame(bounds.frame, display: false)
    }
    let globalOrigin = computeGlobalOrigin(for: dockSize, visibleFrame: bounds.visibleFrame)
    let localOrigin = CGPoint(
      x: globalOrigin.x - bounds.frame.minX,
      y: globalOrigin.y - bounds.frame.minY
    )
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    dockHostingView.layer?.transform = CATransform3DIdentity
    if dockHostingView.frame.origin != localOrigin {
      dockHostingView.frame.origin = localOrigin
    }
    CATransaction.commit()
    dragBaseLocalOrigin = localOrigin
    lastDragTransformOffset = .zero
  }

  private func computeGlobalOrigin(for windowSize: CGSize, visibleFrame: CGRect) -> CGPoint {
    let visibleBarSize = CGSize(
      width: max(1, windowSize.width - Self.horizontalShadowMargin),
      height: max(1, windowSize.height - Self.verticalShadowMargin)
    )
    let visibleOrigin = AllInOneToolbarPlacement.actionBarOrigin(
      barSize: visibleBarSize,
      anchorRect: anchorRect,
      screenFrame: visibleFrame
    )
    return CGPoint(
      x: visibleOrigin.x - Self.shadowInsets.leading,
      y: visibleOrigin.y - Self.shadowInsets.bottom
    )
  }

  private func resolvedScreenBounds(for rect: CGRect) -> (frame: CGRect, visibleFrame: CGRect) {
    if let cached = sessionState?.resolvedScreenBounds(for: rect) {
      return cached
    }
    let screen = containingScreen(for: rect)
    return (screen.frame, screen.visibleFrame)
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

/// Transparent full-screen canvas hosting `AllInOneDockHostingView`.
/// Forwards hit-tests only inside the dock bounds so clicks anywhere else pass straight through
/// to the selection overlay beneath, and forwards `fittingSize` for layout/test measurement.
private final class AllInOneDockCanvasView: NSView {
  weak var dockHostingView: NSView?

  override init(frame frameRect: NSRect) {
    super.init(frame: frameRect)
    wantsLayer = true
    layer?.backgroundColor = NSColor.clear.cgColor
    autoresizingMask = [.width, .height]
  }

  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  override var isOpaque: Bool { false }

  override var fittingSize: NSSize {
    dockHostingView?.fittingSize ?? super.fittingSize
  }

  override func hitTest(_ point: NSPoint) -> NSView? {
    guard let dockHostingView, !dockHostingView.isHidden else { return nil }
    let localPoint = convert(point, from: superview)
    guard dockHostingView.frame.contains(localPoint) else { return nil }
    return dockHostingView.hitTest(localPoint)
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
