//
//  MemoryEdgeDockController.swift
//  Snapzy
//
//  Non-activating bezel-anchored NSPanel managing docked Screen Memory slivers
//  along one physical outer display edge (left or right). Supports hover-peek
//  expansion, vertical two-finger stack scrubbing with rubber-banding, and
//  inward-swipe or click pop-out back into floating space.
//

import AppKit
import SwiftUI

@MainActor
final class MemoryEdgeDockController {
  let displayID: UInt32
  let edge: MemoryCardEdge

  private let state = MemoryEdgeDockState()
  private let panel: MemoryEdgeDockPanel
  private let store: ScreenMemoryStore
  private let onPopOut: (UUID, CGRect) -> Void

  private var inwardSwipeAccumulator: CGFloat = 0

  init(
    display: MemoryDisplayGeometry,
    edge: MemoryCardEdge,
    quickAccessPosition: QuickAccessPosition,
    store: ScreenMemoryStore,
    onPopOut: @escaping (UUID, CGRect) -> Void
  ) {
    self.displayID = display.displayID
    self.edge = edge
    self.store = store
    self.onPopOut = onPopOut

    let avoidance = MemoryDockLayout.cornerAvoidance(for: edge, quickAccessPosition: quickAccessPosition)
    let frame = MemoryDockLayout.panelFrame(for: edge, on: display, avoidance: avoidance, cardCount: 1)
    self.panel = MemoryEdgeDockPanel(contentRect: frame)
    CaptureChromeWindowRegistry.configureAppWindow(panel)

    panel.onScrollWheel = { [weak self] event in
      self?.handleScrollWheel(event) ?? false
    }

    let rootView = MemoryEdgeDockView(
      edge: edge,
      state: state,
      store: store,
      onPopOut: { [weak self] cardID, localSliverRect in
        guard let self else { return }
        let globalRect = self.convertTopDownLocalToScreen(localSliverRect)
        self.onPopOut(cardID, globalRect)
      }
    )
    let hostingView = NSHostingView(rootView: rootView)
    hostingView.sizingOptions = []
    panel.contentView = hostingView
  }

  // Explicit and nonisolated: see #668.
  deinit {}

  func update(
    cards: [MemoryCard],
    display: MemoryDisplayGeometry,
    quickAccessPosition: QuickAccessPosition,
    isHidden: Bool
  ) {
    state.cards = cards
    if let hovered = state.hoveredCardID, !cards.contains(where: { $0.id == hovered }) {
      state.hoveredCardID = nil
    }

    let avoidance = MemoryDockLayout.cornerAvoidance(for: edge, quickAccessPosition: quickAccessPosition)
    let targetFrame = MemoryDockLayout.panelFrame(
      for: edge,
      on: display,
      avoidance: avoidance,
      cardCount: max(cards.count, 1)
    )
    if panel.frame != targetFrame {
      panel.setFrame(targetFrame, display: true)
    }

    clampScrollOffset()

    if isHidden || cards.isEmpty {
      panel.orderOut(nil)
    } else {
      panel.orderFrontRegardless()
    }
  }

  func sliverScreenFrame(for cardID: UUID) -> CGRect {
    let frames = MemoryDockLayout.sliverFrames(
      cardIDs: state.cards.map(\.id),
      edge: edge,
      containerSize: panel.frame.size,
      hoveredID: state.hoveredCardID,
      scrollOffset: state.scrollOffset
    )
    if let match = frames.first(where: { $0.id == cardID }) {
      return convertTopDownLocalToScreen(match.frame)
    }
    return CGRect(
      x: edge == .left ? panel.frame.minX : panel.frame.maxX - MemoryDockLayout.restingPeekWidth,
      y: panel.frame.midY - MemoryDockLayout.sliverHeight * 0.5,
      width: MemoryDockLayout.restingPeekWidth,
      height: MemoryDockLayout.sliverHeight
    )
  }

  func close() {
    CaptureChromeWindowRegistry.shared.unregister(panel)
    panel.orderOut(nil)
    panel.close()
  }

  // MARK: - Two-Finger Stack Scrub & Inward Swipe Pop-Out

  private func handleScrollWheel(_ event: NSEvent) -> Bool {
    guard !state.cards.isEmpty else { return false }

    if event.phase == .began {
      inwardSwipeAccumulator = 0
    }

    let dx = event.hasPreciseScrollingDeltas ? event.scrollingDeltaX : event.scrollingDeltaX * 10
    let dy = event.hasPreciseScrollingDeltas ? event.scrollingDeltaY : event.scrollingDeltaY * 10

    // Horizontal inward swipe pops the hovered (or topmost) card cleanly onto the desktop.
    // Guard momentumPhase == [] so trackpad inertia never pops out a second card.
    if abs(dx) > abs(dy) * 1.15 {
      guard event.momentumPhase == [] else { return true }
      let inwardDelta = edge == .left ? dx : -dx
      inwardSwipeAccumulator += inwardDelta
      if inwardSwipeAccumulator >= 26 {
        inwardSwipeAccumulator = 0
        if let targetID = state.hoveredCardID ?? state.cards.first?.id {
          let screenRect = sliverScreenFrame(for: targetID)
          onPopOut(targetID, screenRect)
        }
      }
      return true
    }

    // Vertical two-finger scrub across docked cards with spring rebound at ends.
    state.scrollOffset -= dy
    if event.phase == .ended || event.phase == .cancelled || event.momentumPhase == .ended {
      inwardSwipeAccumulator = 0
      withAnimation(LiquidGlassTokens.settleSpring) {
        clampScrollOffset()
      }
    }
    return true
  }

  private func clampScrollOffset() {
    let count = state.cards.count
    let usableHeight = max(MemoryDockLayout.sliverHeight, panel.frame.height - MemoryDockLayout.verticalPadding * 2)
    let idealStep = MemoryDockLayout.sliverHeight + MemoryDockLayout.sliverSpacing
    let maxSpan = max(0, usableHeight - MemoryDockLayout.sliverHeight)
    let step: CGFloat = count > 1
      ? min(idealStep, max(42, maxSpan / CGFloat(count - 1)))
      : 0
    let totalHeight = MemoryDockLayout.sliverHeight + step * CGFloat(max(0, count - 1))
    let maxScroll = max(0, totalHeight - usableHeight)
    state.scrollOffset = min(max(state.scrollOffset, 0), maxScroll)
  }

  private func convertTopDownLocalToScreen(_ topDownRect: CGRect) -> CGRect {
    // SwiftUI local rect has origin at top-left; AppKit panel.frame has origin at bottom-left.
    let screenX = panel.frame.minX + topDownRect.minX
    let screenY = panel.frame.maxY - topDownRect.maxY
    return CGRect(x: screenX, y: screenY, width: topDownRect.width, height: topDownRect.height)
  }
}

@MainActor
private final class MemoryEdgeDockPanel: NSPanel {
  var onScrollWheel: ((NSEvent) -> Bool)?

  init(contentRect: CGRect) {
    super.init(
      contentRect: contentRect,
      styleMask: [.borderless, .nonactivatingPanel],
      backing: .buffered,
      defer: false
    )
    isFloatingPanel = true
    level = .floating
    backgroundColor = .clear
    isOpaque = false
    hasShadow = false
    hidesOnDeactivate = false
    acceptsMouseMovedEvents = true
    isReleasedWhenClosed = false
    collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
  }

  // Explicit and nonisolated: see #668.
  deinit {}

  override var canBecomeKey: Bool { false }
  override var canBecomeMain: Bool { false }

  override func sendEvent(_ event: NSEvent) {
    if event.type == .scrollWheel, onScrollWheel?(event) == true {
      return
    }
    super.sendEvent(event)
  }
}
