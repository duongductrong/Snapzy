//
//  AllInOneHUDWindows.swift
//  Snapzy
//
//  Single unified floating NSPanel hosting the Twin-Pod Liquid Glass Dock.
//  One window = one GlassEffectContainer = native macOS 26 optical merging across pods.
//  Dynamically enables key focus only while editing inline W × H fields.
//

import AppKit
import Combine
import SwiftUI

@MainActor
final class AllInOneActionBarWindow: NSPanel {
  private var stateObservation: AnyCancellable?
  private var configObservation: AnyCancellable?
  private var anchorRect: CGRect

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
    hasShadow = true
    hidesOnDeactivate = false
    isReleasedWhenClosed = false
    collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
    appearance = ThemeManager.shared.nsAppearance
    CaptureChromeWindowRegistry.configure(self, role: .captureOverlay)

    let root = AllInOneActionBarView(
      state: state,
      store: store,
      onSelectScope: onSelectScope,
      onExecuteAction: onExecuteAction,
      onApplySize: onApplySize,
      onSelectAspectPreset: onSelectAspectPreset,
      onToggleAspectLock: onToggleAspectLock,
      onCenterOnDisplay: onCenterOnDisplay,
      onRecallLastArea: onRecallLastArea,
      onInteractiveFocusChanged: { [weak self] needsFocus in
        self?.allowsKeyFocus = needsFocus
        if needsFocus {
          self?.makeKeyAndOrderFront(nil)
        } else {
          self?.resignKey()
        }
        onInteractiveFocusChanged(needsFocus)
      },
      onOpenCustomize: onOpenCustomize
    )
    .preferredColorScheme(ThemeManager.shared.systemAppearance)

    let hosting = NSHostingView(rootView: root)
    hosting.layer?.backgroundColor = .clear
    contentView = hosting

    stateObservation = state.objectWillChange.sink { [weak self] _ in
      DispatchQueue.main.async {
        self?.refreshLayout(animated: false)
      }
    }
    configObservation = store.objectWillChange.sink { [weak self] _ in
      DispatchQueue.main.async {
        self?.refreshLayout(animated: false)
      }
    }

    refreshLayout(animated: false)
  }

  func presentSmoothly() {
    alphaValue = 0
    orderFrontRegardless()
    NSAnimationContext.runAnimationGroup { ctx in
      ctx.duration = 0.14
      ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
      animator().alphaValue = 1
    }
  }

  func updateAnchorRect(_ rect: CGRect) {
    anchorRect = rect
    reposition()
  }

  func refreshLayout(animated: Bool) {
    guard let contentView else { return }
    contentView.layoutSubtreeIfNeeded()
    let fitting = contentView.fittingSize
    let size = CGSize(
      width: max(140, fitting.width.rounded(.up)),
      height: max(40, fitting.height.rounded(.up))
    )
    let origin = computeOrigin(for: size)
    let targetFrame = CGRect(origin: origin, size: size)
    guard frame != targetFrame else { return }
    setFrame(targetFrame, display: true, animate: animated)
    invalidateShadow()
  }

  private func reposition() {
    let origin = computeOrigin(for: frame.size)
    setFrameOrigin(origin)
  }

  private func computeOrigin(for size: CGSize) -> CGPoint {
    let screen = containingScreen(for: anchorRect)
    return AllInOneToolbarPlacement.actionBarOrigin(
      barSize: size,
      anchorRect: anchorRect,
      screenFrame: screen.visibleFrame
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

  override var canBecomeKey: Bool { allowsKeyFocus }
  override var canBecomeMain: Bool { false }
}
