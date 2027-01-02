//
//  QuickAccessEdgePeekView.swift
//  Snapzy
//
//  A collapsed Quick Access card peeking out of the screen edge (#591), plus
//  the compact docked trigger pill that opens the full Edge Sidebar Panel.
//  Hover uses a pure GPU offset inside a fixed-frame transparent window with
//  stable view hierarchy so NSTrackingArea never churns or stutters.
//

import AppKit
import Combine
import SwiftUI

@MainActor
final class QuickAccessEdgePeekModel: ObservableObject {
  enum Phase: Equatable {
    /// Fully past the edge (before entering, after leaving).
    case hidden
    /// Resting sliver against the edge.
    case resting
  }

  @Published var item: QuickAccessItem
  @Published var isLeftSide: Bool
  @Published var scale: CGFloat
  @Published var phase: Phase = .hidden
  @Published var isHovered = false
  /// 0...1 progress of a live two-finger move up/inward that will restore the card.
  @Published var restoreSwipeProgress: CGFloat = 0

  init(item: QuickAccessItem, isLeftSide: Bool, scale: CGFloat) {
    self.item = item
    self.isLeftSide = isLeftSide
    self.scale = scale
  }

  var visibleWidth: CGFloat {
    switch phase {
    case .hidden:
      QuickAccessEdgePeekLayout.hiddenVisibleWidth
    case .resting:
      isHovered
        ? QuickAccessEdgePeekLayout.hoverVisibleWidth
        : QuickAccessEdgePeekLayout.restingVisibleWidth
    }
  }

  /// Effective visible width including 1:1 120Hz two-finger pull-out progress.
  var renderedVisibleWidth: CGFloat {
    guard phase == .resting, restoreSwipeProgress > 0 else {
      return visibleWidth
    }
    let base = visibleWidth
    let target = max(base, QuickAccessEdgePeekLayout.hoverVisibleWidth)
    return base + (target - base) * restoreSwipeProgress
  }

  /// Explicit and nonisolated: the synthesized main-actor deinit hops through the
  /// back-deployed swift_task_deinitOnExecutor, which aborts on macOS 13-15 (#668).
  nonisolated deinit {}
}

struct QuickAccessEdgePeekView: View {
  @ObservedObject var model: QuickAccessEdgePeekModel
  let onHover: (Bool) -> Void
  let onRestore: () -> Void

  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  /// Snappy zero-overshoot spring for pointer hover peek.
  static let hoverMotion = Animation.spring(response: 0.20, dampingFraction: 0.86)
  /// Silky, graceful spring when emerging from or tucking behind the physical screen bezel.
  static let enterExitMotion = Animation.spring(response: 0.32, dampingFraction: 0.88)
  static let motion = hoverMotion
  /// Subtle growth at the end of a restore pull's travel.
  static let restoreGrowth: CGFloat = 0.06

  var body: some View {
    let cardSize = QuickAccessEdgePeekLayout.cardSize(scale: model.scale)
    let inset = QuickAccessEdgePeekLayout.shadowInset
    let windowWidth = QuickAccessEdgePeekLayout.hoverVisibleWidth + inset

    ZStack(alignment: .topLeading) {
      QuickAccessCardThumbnail(image: model.item.thumbnail, size: cardSize)
        .frame(width: cardSize.width, height: cardSize.height)
        .quickAccessCardSurface()
        .scaleEffect(
          reduceMotion ? 1 : 1 + Self.restoreGrowth * model.restoreSwipeProgress,
          anchor: model.isLeftSide ? .leading : .trailing
        )
        .overlay(alignment: model.isLeftSide ? .trailing : .leading) {
          edgeHint
        }
        .onHover(perform: handleHover)
        .onTapGesture(perform: onRestore)
        .help(L10n.QuickAccess.restoreCollapsedCard)
        .accessibilityElement()
        .accessibilityLabel(L10n.QuickAccess.restoreCollapsedCard)
        .accessibilityAddTraits(.isButton)
        .offset(
          x: reduceMotion
            ? restingOffset(cardSize: cardSize, windowWidth: windowWidth)
            : offset(cardSize: cardSize, windowWidth: windowWidth),
          y: inset
        )
        .opacity(reduceMotion && model.phase == .hidden ? 0 : 1)
        .animation(reduceMotion ? QuickAccessAnimations.reducedFade : Self.hoverMotion, value: model.isHovered)
        .animation(reduceMotion ? QuickAccessAnimations.reducedFade : Self.enterExitMotion, value: model.phase)

      // Stationary AppKit `.activeAlways` tracking bridge on the active edge zone so
      // touching the 16pt screen bezel triggers hover in 0ms without cursor wiggle.
      QuickAccessEdgeHoverTrackingBridge(
        // Zero while hidden, so a pointer already on the edge registers on reveal.
        activeWidth: model.phase == .hidden ? 0 : model.isHovered
          ? QuickAccessEdgePeekLayout.hoverVisibleWidth
          : QuickAccessEdgePeekLayout.restingVisibleWidth,
        isLeftSide: model.isLeftSide,
        verticalInset: inset,
        onHoverChanged: handleHover
      )
      .allowsHitTesting(false)
    }
    .frame(width: windowWidth, height: cardSize.height + inset * 2, alignment: .topLeading)
  }

  /// Subtle video indicator at rest; crisp restore chevron on hover.
  private var edgeHint: some View {
    ZStack {
      if model.item.isVideo {
        Image(systemName: "play.fill")
          .font(.system(size: 7.5, weight: .bold))
          .foregroundStyle(Color.white.opacity(0.9))
          .shadow(color: .black.opacity(0.55), radius: 1.5)
          .opacity(model.isHovered ? 0 : 0.85)
      }

      Image(systemName: model.isLeftSide ? "chevron.right" : "chevron.left")
        .font(.system(size: 11, weight: .bold))
        .foregroundStyle(.white)
        .shadow(color: .black.opacity(0.45), radius: 2)
        .opacity(model.isHovered ? 1 : 0)
    }
    .frame(
      width: model.isHovered
        ? QuickAccessEdgePeekLayout.hoverVisibleWidth
        : QuickAccessEdgePeekLayout.restingVisibleWidth,
      height: 28
    )
    .animation(QuickAccessAnimations.hoverOverlay, value: model.isHovered)
    .allowsHitTesting(false)
  }

  private func handleHover(_ hovering: Bool) {
    if hovering, model.phase == .hidden {
      return
    }
    guard model.isHovered != hovering else {
      return
    }
    model.isHovered = hovering
    onHover(hovering)
  }

  private func offset(cardSize: CGSize, windowWidth: CGFloat) -> CGFloat {
    QuickAccessEdgePeekLayout.cardOffsetX(
      visibleWidth: model.renderedVisibleWidth,
      windowWidth: windowWidth,
      cardWidth: cardSize.width,
      isLeftSide: model.isLeftSide
    )
  }

  private func restingOffset(cardSize: CGSize, windowWidth: CGFloat) -> CGFloat {
    QuickAccessEdgePeekLayout.cardOffsetX(
      visibleWidth: model.isHovered
        ? QuickAccessEdgePeekLayout.hoverVisibleWidth
        : QuickAccessEdgePeekLayout.restingVisibleWidth,
      windowWidth: windowWidth,
      cardWidth: cardSize.width,
      isLeftSide: model.isLeftSide
    )
  }
}

// MARK: - Docked Sidebar Trigger Tab

@MainActor
final class QuickAccessEdgeShelfTriggerModel: ObservableObject {
  @Published var count: Int
  @Published var hasVideos: Bool
  @Published var isLeftSide: Bool
  @Published var isVisible: Bool = false
  @Published var isHovered: Bool = false

  init(count: Int, hasVideos: Bool, isLeftSide: Bool) {
    self.count = count
    self.hasVideos = hasVideos
    self.isLeftSide = isLeftSide
  }

  var visibleWidth: CGFloat {
    guard isVisible else {
      return -QuickAccessEdgePeekLayout.shadowInset
    }
    return isHovered
      ? QuickAccessEdgePeekLayout.triggerTabHoverWidth
      : QuickAccessEdgePeekLayout.triggerTabVisibleWidth
  }

  nonisolated deinit {}
}

/// Compact edge-docked pill tab that opens the full parked captures sidebar.
struct QuickAccessEdgeShelfTriggerView: View {
  @ObservedObject var model: QuickAccessEdgeShelfTriggerModel
  let onOpenSidebar: () -> Void

  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.colorScheme) private var colorScheme

  private let tabWidth: CGFloat = 56
  private let tabHeight: CGFloat = QuickAccessEdgePeekLayout.triggerTabHeight + 12

  var body: some View {
    let inset = QuickAccessEdgePeekLayout.shadowInset
    let windowWidth = QuickAccessEdgePeekLayout.triggerTabHoverWidth + inset
    let bladeShape = QuickAccessEdgeBladeShape(
      isLeftSide: model.isLeftSide,
      earRadius: 6,
      innerCornerRadius: 10
    )

    ZStack(alignment: .topLeading) {
      Button(action: onOpenSidebar) {
        HStack(spacing: 4) {
          if model.isLeftSide {
            Spacer(minLength: 0)
          }

          Image(systemName: model.isLeftSide ? "sidebar.left" : "sidebar.right")
            .font(.system(size: 11, weight: .semibold))

          Text("\(model.count)")
            .font(.system(size: 11, weight: .semibold, design: .rounded))
            .monospacedDigit()

          if !model.isLeftSide {
            Spacer(minLength: 0)
          }
        }
        .foregroundStyle(LiquidGlassTokens.inkBody)
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .frame(width: tabWidth, height: tabHeight)
        .background(
          QuickAccessEdgeBladeGlassSurface(
            isLeftSide: model.isLeftSide,
            earRadius: 6,
            innerCornerRadius: 10
          )
        )
        .clipShape(bladeShape)
        .shadow(
          color: Color.black.opacity(colorScheme == .dark ? 0.34 : 0.16),
          radius: 5,
          x: model.isLeftSide ? 2 : -2,
          y: 2
        )
        .contentShape(bladeShape)
      }
      .buttonStyle(.plain)
      .edgeBladeFocusRingDisabled()
      .onHover { hovering in
        if hovering, !model.isVisible {
          return
        }
        guard model.isHovered != hovering else { return }
        model.isHovered = hovering
      }
      .help(L10n.Common.preview)
      .accessibilityLabel(L10n.Common.preview)
      .offset(
        x: model.isLeftSide
          ? min(0, model.visibleWidth - tabWidth)
          : max(windowWidth - tabWidth, windowWidth - model.visibleWidth),
        y: max(0, inset - 6)
      )
      .opacity(reduceMotion && !model.isVisible ? 0 : 1)
      .animation(
        reduceMotion ? QuickAccessAnimations.reducedFade : QuickAccessEdgePeekView.hoverMotion,
        value: model.isHovered
      )
      .animation(
        reduceMotion ? QuickAccessAnimations.reducedFade : QuickAccessEdgePeekView.enterExitMotion,
        value: model.isVisible
      )

      QuickAccessEdgeHoverTrackingBridge(
        activeWidth: model.isHovered
          ? QuickAccessEdgePeekLayout.triggerTabHoverWidth
          : QuickAccessEdgePeekLayout.triggerTabVisibleWidth,
        isLeftSide: model.isLeftSide,
        verticalInset: max(0, inset - 6),
        onHoverChanged: { hovering in
          if hovering, !model.isVisible {
            return
          }
          guard model.isHovered != hovering else { return }
          model.isHovered = hovering
        }
      )
      .allowsHitTesting(false)
    }
    .frame(
      width: windowWidth,
      height: QuickAccessEdgePeekLayout.triggerTabHeight + inset * 2,
      alignment: .topLeading
    )
  }
}

/// Stationary AppKit `.activeAlways` tracking view pinned to the screen edge so
/// `mouseEntered` fires the instant the cursor touches the bezel — even when
/// another app is frontmost and without requiring an extra inward wiggle.
private struct QuickAccessEdgeHoverTrackingBridge: NSViewRepresentable {
  let activeWidth: CGFloat
  let isLeftSide: Bool
  let verticalInset: CGFloat
  let onHoverChanged: (Bool) -> Void

  func makeNSView(context _: Context) -> QuickAccessEdgeHoverTrackingNSView {
    let view = QuickAccessEdgeHoverTrackingNSView()
    view.activeWidth = activeWidth
    view.isLeftSide = isLeftSide
    view.verticalInset = verticalInset
    view.onHoverChanged = onHoverChanged
    return view
  }

  func updateNSView(_ nsView: QuickAccessEdgeHoverTrackingNSView, context _: Context) {
    nsView.activeWidth = activeWidth
    nsView.isLeftSide = isLeftSide
    nsView.verticalInset = verticalInset
    nsView.onHoverChanged = onHoverChanged
  }
}

private final class QuickAccessEdgeHoverTrackingNSView: NSView {
  var activeWidth: CGFloat = 16 {
    didSet {
      if oldValue != activeWidth {
        recheckPointerInside()
      }
    }
  }

  var isLeftSide = false
  var verticalInset: CGFloat = 0
  var onHoverChanged: ((Bool) -> Void)?
  private var trackingAreaRef: NSTrackingArea?
  private var isInside = false

  override func hitTest(_: NSPoint) -> NSView? {
    nil
  }

  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    if let trackingAreaRef {
      removeTrackingArea(trackingAreaRef)
    }
    let area = NSTrackingArea(
      rect: bounds,
      options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect],
      owner: self,
      userInfo: nil
    )
    addTrackingArea(area)
    trackingAreaRef = area
  }

  override func mouseEntered(with event: NSEvent) {
    evaluate(locationInWindow: event.locationInWindow)
  }

  override func mouseMoved(with event: NSEvent) {
    evaluate(locationInWindow: event.locationInWindow)
  }

  override func mouseExited(with _: NSEvent) {
    setHovering(false)
  }

  private func recheckPointerInside() {
    guard let window else { return }
    let windowPoint = window.convertPoint(fromScreen: NSEvent.mouseLocation)
    evaluate(locationInWindow: windowPoint)
  }

  private func evaluate(locationInWindow: NSPoint) {
    let pt = convert(locationInWindow, from: nil)
    let minY = verticalInset
    let maxY = max(minY, bounds.height - verticalInset)
    guard pt.y >= minY, pt.y <= maxY else {
      setHovering(false)
      return
    }
    let withinX = isLeftSide
      ? (pt.x >= 0 && pt.x <= activeWidth)
      : (pt.x >= bounds.width - activeWidth && pt.x <= bounds.width)
    setHovering(withinX)
  }

  private func setHovering(_ hovering: Bool) {
    guard isInside != hovering else { return }
    isInside = hovering
    onHoverChanged?(hovering)
  }
}

/// Clicks on a non-activating panel must work while another app is active.
final class QuickAccessEdgePeekHostingView<Content: View>: NSHostingView<Content> {
  override func acceptsFirstMouse(for _: NSEvent?) -> Bool {
    true
  }
}
