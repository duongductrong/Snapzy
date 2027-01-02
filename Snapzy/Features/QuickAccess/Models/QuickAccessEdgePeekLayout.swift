//
//  QuickAccessEdgePeekLayout.swift
//  Snapzy
//
//  Geometry for collapsed Quick Access cards that peek out of the screen
//  edge (#591) and the expandable Edge Sidebar Panel that displays all
//  parked screenshots and videos in full. Pure so it is unit tested.
//

import CoreGraphics

enum QuickAccessEdgePeekLayout {
  /// How much of the card shows while resting against the edge.
  static let restingVisibleWidth: CGFloat = 16
  /// How much of the card shows while the pointer is over a single strip.
  /// Kept compact so macOS WindowServer handles transparent hit-testing natively
  /// without mouse-event monitors; full inspection lives in the expandable sidebar.
  static let hoverVisibleWidth: CGFloat = 44
  /// Room around the card for its drop shadow (matches the stack's padding).
  static let shadowInset: CGFloat = QuickAccessLayout.containerPadding
  /// Distance from the panel's top/bottom screen edge, matching the panel padding.
  static let edgePadding: CGFloat = 20
  /// Vertical gap between cards, matching the card stack.
  static let spacing: CGFloat = QuickAccessLayout.cardSpacing
  /// Share of each card that must stay uncovered when the column has to overlap.
  static let minimumVisibleShare: CGFloat = 0.25

  // MARK: - Sidebar Trigger Tab & Expanded Sidebar Panel

  static let triggerTabVisibleWidth: CGFloat = 50
  static let triggerTabHoverWidth: CGFloat = 56
  static let triggerTabHeight: CGFloat = 32
  static let triggerTabGap: CGFloat = 8
  static let minimumDeckStepPoints: CGFloat = 10

  static let sidebarWidth: CGFloat = 332
  /// Flush 0pt against the screen bezel so `QuickAccessEdgeBladeShape`'s concave
  /// ears fuse directly into the physical display edge.
  static let sidebarEdgeInset: CGFloat = 0
  /// Extra transparent gutter on the non-bezel side of `QuickAccessEdgeShelfWindow`
  /// so the blade renders an in-view GPU drop shadow with `hasShadow = false`
  /// (zero WindowServer shadow-mask recomputation during 120Hz morph animations).
  static let sidebarShadowGutter: CGFloat = 18
  static let sidebarEarRadius: CGFloat = 16
  static let sidebarInnerCornerRadius: CGFloat = 22
  static let sidebarVerticalMargin: CGFloat = 10
  static let sidebarCardSpacing: CGFloat = 10
  /// Same gap on all four sides of the content. On the inner side it also holds the
  /// grip, so the grip adds no width of its own.
  static let sidebarContentPadding: CGFloat = 14
  static let sidebarHeaderControlHeight: CGFloat = 28
  static let sidebarHeaderHeight: CGFloat =
    sidebarContentPadding + sidebarHeaderControlHeight + sidebarCardSpacing
  static let sidebarContentWidth: CGFloat = sidebarWidth - sidebarContentPadding * 2
  static let sidebarCardHeightRange: ClosedRange<CGFloat> = 122 ... 196

  static func cardSize(scale: CGFloat) -> CGSize {
    let scale = max(0.1, scale)
    return CGSize(
      width: QuickAccessLayout.scaledCardWidth(scale),
      height: QuickAccessLayout.scaledCardHeight(scale)
    )
  }

  /// Vertical step between cards. Normal spacing when the column fits on
  /// screen; otherwise cards overlap like a deck so the column still fits.
  /// When `reservingTriggerSpace` is true, reserves dedicated headroom for the
  /// Sidebar trigger pill and allows tighter deck overlap so large decks never
  /// overflow into the trigger pill or menu bar.
  static func cardSpacing(
    count: Int,
    cardHeight: CGFloat,
    availableHeight: CGFloat,
    reservingTriggerSpace: Bool = false
  ) -> CGFloat {
    guard count > 1 else {
      return spacing
    }

    let triggerReserve = reservingTriggerSpace ? (triggerTabHeight + triggerTabGap) : 0
    let usable = max(cardHeight + minimumDeckStepPoints, availableHeight - edgePadding * 2 - triggerReserve)
    let needed = CGFloat(count) * cardHeight + CGFloat(count - 1) * spacing
    guard needed > usable else {
      return spacing
    }

    let fitted = (usable - CGFloat(count) * cardHeight) / CGFloat(count - 1)
    if reservingTriggerSpace {
      return max(fitted, -cardHeight + minimumDeckStepPoints)
    }
    return max(fitted, -cardHeight * (1 - minimumVisibleShare))
  }

  /// Resting strip of each collapsed card on screen (the visible sliver), in
  /// stack order: index 0 is the top of the column, like the card stack.
  static func stripFrames(
    count: Int,
    position: QuickAccessPosition,
    visibleFrame: CGRect,
    scale: CGFloat,
    reservingTriggerSpace: Bool = false
  ) -> [CGRect] {
    guard count > 0 else {
      return []
    }

    let height = cardSize(scale: scale).height
    let step = cardSpacing(
      count: count,
      cardHeight: height,
      availableHeight: visibleFrame.height,
      reservingTriggerSpace: reservingTriggerSpace
    )
    let columnHeight = CGFloat(count) * height + CGFloat(count - 1) * step
    let triggerReserve = reservingTriggerSpace ? (triggerTabHeight + triggerTabGap) : 0
    let maxUsableColumnHeight = max(height, visibleFrame.height - edgePadding * 2 - triggerReserve)
    let clampedColumnHeight = reservingTriggerSpace ? min(columnHeight, maxUsableColumnHeight) : columnHeight

    let columnTop: CGFloat = switch position {
    case .topLeft, .topRight:
      visibleFrame.maxY - edgePadding
    case .bottomLeft, .bottomRight:
      visibleFrame.minY + edgePadding + clampedColumnHeight
    }

    let x = position.isLeftSide ? visibleFrame.minX : visibleFrame.maxX - restingVisibleWidth
    return (0 ..< count).map { index in
      let y = columnTop - CGFloat(index + 1) * height - CGFloat(index) * step
      return CGRect(x: x, y: y, width: restingVisibleWidth, height: height)
    }
  }

  /// Fixed window holding one card: flush with the screen edge, wide enough
  /// for the hover preview, padded for the shadow on the three inner sides.
  static func windowFrame(forStrip strip: CGRect, position: QuickAccessPosition) -> CGRect {
    let width = hoverVisibleWidth + shadowInset
    let x = position.isLeftSide ? strip.minX : strip.maxX - width
    return CGRect(
      x: x,
      y: strip.minY - shadowInset,
      width: width,
      height: strip.height + shadowInset * 2
    )
  }

  /// Leading x of the card inside its window so `visibleWidth` of it shows
  /// past the screen edge. Negative visible widths park it fully off screen.
  static func cardOffsetX(
    visibleWidth: CGFloat,
    windowWidth: CGFloat,
    cardWidth: CGFloat,
    isLeftSide: Bool
  ) -> CGFloat {
    isLeftSide ? visibleWidth - cardWidth : windowWidth - visibleWidth
  }

  /// Visible width used to hide the card, shadow included, while entering or leaving.
  static let hiddenVisibleWidth: CGFloat = -shadowInset

  // MARK: - Sidebar Trigger Tab & Sidebar Panel Frames

  /// Window frame for the compact edge-docked pill button that opens the full
  /// parked sidebar panel. Positioned right above (bottom corners) or right
  /// below (top corners) the strip column without overlapping strips when space
  /// allows, clamped safely within `visibleFrame`.
  static func triggerTabWindowFrame(
    stripFrames: [CGRect],
    position: QuickAccessPosition,
    visibleFrame: CGRect
  ) -> CGRect {
    let windowWidth = triggerTabHoverWidth + shadowInset
    let windowHeight = triggerTabHeight + shadowInset * 2
    let x = position.isLeftSide ? visibleFrame.minX : visibleFrame.maxX - windowWidth

    let targetTabMinY: CGFloat
    switch position {
    case .bottomLeft, .bottomRight:
      let topStripMaxY = stripFrames.first?.maxY ?? (visibleFrame.minY + edgePadding)
      let proposed = topStripMaxY + triggerTabGap
      let ceiling = visibleFrame.maxY - edgePadding - triggerTabHeight
      targetTabMinY = min(proposed, max(visibleFrame.minY + edgePadding, ceiling))
    case .topLeft, .topRight:
      let bottomStripMinY = stripFrames.last?.minY ?? (visibleFrame.maxY - edgePadding)
      let proposed = bottomStripMinY - triggerTabGap - triggerTabHeight
      let floor = visibleFrame.minY + edgePadding
      targetTabMinY = max(proposed, min(floor, visibleFrame.maxY - edgePadding - triggerTabHeight))
    }

    return CGRect(
      x: x,
      y: targetTabMinY - shadowInset,
      width: windowWidth,
      height: windowHeight
    )
  }

  /// Exact screen rect of the visible bezel-docked trigger pill (`44 x 42` flush
  /// with the bezel), used as the `progress = 0` Dynamic Island morph origin.
  static func triggerPillScreenFrame(
    stripFrames: [CGRect],
    position: QuickAccessPosition,
    visibleFrame: CGRect
  ) -> CGRect {
    let winFrame = triggerTabWindowFrame(
      stripFrames: stripFrames,
      position: position,
      visibleFrame: visibleFrame
    )
    let pillWidth = triggerTabVisibleWidth
    let pillHeight = triggerTabHeight
    let x = position.isLeftSide ? visibleFrame.minX : visibleFrame.maxX - pillWidth
    let y = winFrame.minY + shadowInset
    return CGRect(x: x, y: y, width: pillWidth, height: pillHeight)
  }

  /// Height of a full-width drawer card showing media of `size`.
  static func sidebarCardHeight(forMediaSize size: CGSize) -> CGFloat {
    guard size.width > 1, size.height > 1 else { return 156 }
    let natural = (sidebarContentWidth * size.height / size.width).rounded()
    return min(sidebarCardHeightRange.upperBound, max(sidebarCardHeightRange.lowerBound, natural))
  }

  /// On-screen frame for the expanded Edge Blade drawer. Docks flush (`0pt`)
  /// against the screen bezel so its concave Bezier ears merge directly into
  /// the display edge; expands all the way up toward the menu bar as captures
  /// accumulate so 4+ stream captures or 5+ grid captures use the full vertical height.
  static func sidebarPanelFrame(
    itemCount: Int,
    position: QuickAccessPosition,
    visibleFrame: CGRect,
    cardHeights: [CGFloat] = [],
    preferFullStreamHeight _: Bool = false
  ) -> CGRect {
    let count = max(1, itemCount)
    let maxHeight = max(260, visibleFrame.height - sidebarVerticalMargin * 2)

    let height: CGFloat
    if count >= 4 {
      height = maxHeight
    } else {
      let cards = cardHeights.count == count
        ? cardHeights.reduce(0, +)
        : CGFloat(count) * sidebarCardHeightRange.upperBound
      let contentHeight =
        sidebarEarRadius * 2
          + sidebarHeaderHeight
          + cards
          + CGFloat(count - 1) * sidebarCardSpacing
          + sidebarContentPadding
      height = min(maxHeight, contentHeight)
    }

    let x = position.isLeftSide
      ? visibleFrame.minX + sidebarEdgeInset
      : visibleFrame.maxX - sidebarWidth - sidebarEdgeInset

    let y: CGFloat = switch position {
    case .bottomLeft, .bottomRight:
      visibleFrame.minY + sidebarVerticalMargin
    case .topLeft, .topRight:
      visibleFrame.maxY - height - sidebarVerticalMargin
    }

    return CGRect(x: x, y: y, width: sidebarWidth, height: height)
  }

  /// Full-height stationary host window canvas spanning the usable vertical
  /// bezel height so the Edge Blade can morph smoothly in-place between the
  /// compact trigger pill (`triggerPillScreenFrame`) and any `sidebarPanelFrame`
  /// at 120Hz without ever resizing or moving the `NSWindow`.
  static func sidebarCanvasWindowFrame(
    position: QuickAccessPosition,
    visibleFrame: CGRect
  ) -> CGRect {
    let fullPanel = CGRect(
      x: position.isLeftSide ? visibleFrame.minX : visibleFrame.maxX - sidebarWidth,
      y: visibleFrame.minY + sidebarVerticalMargin,
      width: sidebarWidth,
      height: max(260, visibleFrame.height - sidebarVerticalMargin * 2)
    )
    return sidebarWindowFrame(forPanelFrame: fullPanel, position: position)
  }

  /// Stationary window frame hosting the Edge Blade drawer (`sidebarPanelFrame`
  /// plus `sidebarShadowGutter` on the inner side and top/bottom so the blade
  /// slides in/out purely via 120Hz GPU layer offset without moving the NSWindow).
  static func sidebarWindowFrame(
    forPanelFrame panelFrame: CGRect,
    position: QuickAccessPosition
  ) -> CGRect {
    let gutter = sidebarShadowGutter
    let x = position.isLeftSide ? panelFrame.minX : panelFrame.minX - gutter
    return CGRect(
      x: x,
      y: panelFrame.minY - gutter,
      width: panelFrame.width + gutter,
      height: panelFrame.height + gutter * 2
    )
  }
}
