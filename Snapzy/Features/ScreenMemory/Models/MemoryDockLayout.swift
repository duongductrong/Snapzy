//
//  MemoryDockLayout.swift
//  Snapzy
//
//  Pure geometry for outer-bezel edge docking, Quick Access corner avoidance,
//  hover-peek sliver expansion, neighbor ripple spacing, and rubber-banding.
//

import CoreGraphics
import Foundation

nonisolated enum MemoryDockCornerAvoidance: Equatable, Sendable {
  case none
  case avoidBottom
  case avoidTop
}

nonisolated enum MemoryDockLayout {
  /// Resting sliver width exposed from the physical display bezel.
  static let restingPeekWidth: CGFloat = 16
  /// Expanded sliver width on hover so the card's color/thumbnail/title is legible.
  static let expandedPeekWidth: CGFloat = 78
  /// Total panel width (accommodates expanded sliver + shadow margin without resizing NSWindow).
  static let dockPanelWidth: CGFloat = 112
  /// Height of each docked card sliver.
  static let sliverHeight: CGFloat = 108
  /// Resting vertical gap between slivers when stack is uncrowded.
  static let sliverSpacing: CGFloat = 10
  /// Vertical padding inside the dock panel.
  static let verticalPadding: CGFloat = 24
  /// Vertical separation applied to neighbors when a sliver is hovered.
  static let hoverRippleOffset: CGFloat = 14
  /// Tolerance (pt) used to detect adjacent displays touching along a shared seam.
  static let seamAdjacencyTolerance: CGFloat = 6

  struct SliverFrame: Equatable, Sendable {
    let id: UUID
    let frame: CGRect
    let peekWidth: CGFloat
    let zIndex: Double
    let isHovered: Bool
  }

  /// Returns only the outer physical bezel edges (left/right) of `display` that do NOT
  /// border another display in `allDisplays`.
  static func outerBezelEdges(
    for display: MemoryDisplayGeometry,
    among allDisplays: [MemoryDisplayGeometry]
  ) -> Set<MemoryCardEdge> {
    var edges: Set<MemoryCardEdge> = [.left, .right]

    for other in allDisplays where other.displayID != display.displayID {
      let verticalOverlap =
        min(display.frame.maxY, other.frame.maxY) - max(display.frame.minY, other.frame.minY)
      guard verticalOverlap > 32 else { continue }

      if abs(other.frame.maxX - display.frame.minX) <= seamAdjacencyTolerance {
        edges.remove(.left)
      }
      if abs(other.frame.minX - display.frame.maxX) <= seamAdjacencyTolerance {
        edges.remove(.right)
      }
    }

    return edges
  }

  /// Maps Snapzy's `QuickAccessPosition` to vertical avoidance when sharing the same edge.
  @MainActor
  static func cornerAvoidance(
    for edge: MemoryCardEdge,
    quickAccessPosition: QuickAccessPosition
  ) -> MemoryDockCornerAvoidance {
    switch (edge, quickAccessPosition) {
    case (.left, .bottomLeft), (.right, .bottomRight):
      return .avoidBottom
    case (.left, .topLeft), (.right, .topRight):
      return .avoidTop
    default:
      return .none
    }
  }

  /// Progressive boundary resistance (Apple rubber-band formula).
  static func rubberBand(overshoot: CGFloat, dimension: CGFloat, constant: CGFloat = 0.55) -> CGFloat {
    guard dimension > 0 else { return 0 }
    return (overshoot * dimension * constant) / (dimension + constant * abs(overshoot))
  }

  /// Screen-space frame for the bezel-flush edge dock panel on `display`.
  static func panelFrame(
    for edge: MemoryCardEdge,
    on display: MemoryDisplayGeometry,
    avoidance: MemoryDockCornerAvoidance,
    cardCount: Int
  ) -> CGRect {
    let safeCount = max(cardCount, 1)
    let visible = display.visibleFrame
    let reservedForQuickAccess: CGFloat = avoidance == .none ? 0 : 180
    let maxAvailableHeight = max(220, visible.height - reservedForQuickAccess - 32)
    let idealHeight = CGFloat(safeCount) * sliverHeight
      + CGFloat(max(0, safeCount - 1)) * sliverSpacing
      + verticalPadding * 2
      + hoverRippleOffset * 2
    let height = min(max(idealHeight, sliverHeight + verticalPadding * 2 + 24), maxAvailableHeight)

    let originX: CGFloat = edge == .left
      ? display.frame.minX
      : display.frame.maxX - dockPanelWidth

    let originY: CGFloat
    switch avoidance {
    case .none:
      originY = visible.midY - height / 2
    case .avoidBottom:
      // Bias into the upper-middle zone so bottom Quick Access edge-peek strips stay clear.
      let safeMinY = visible.minY + reservedForQuickAccess
      let upperCenter = safeMinY + (visible.maxY - safeMinY - height) * 0.55
      originY = min(max(upperCenter, safeMinY), visible.maxY - height - 16)
    case .avoidTop:
      let safeMaxY = visible.maxY - reservedForQuickAccess
      let lowerCenter = visible.minY + (safeMaxY - visible.minY - height) * 0.45
      originY = max(min(lowerCenter, safeMaxY - height), visible.minY + 16)
    }

    return CGRect(x: originX, y: originY, width: dockPanelWidth, height: height)
  }

  /// Computes local SwiftUI-coordinate (top-down) sliver frames inside `containerSize`.
  static func sliverFrames(
    cardIDs: [UUID],
    edge: MemoryCardEdge,
    containerSize: CGSize,
    hoveredID: UUID?,
    scrollOffset: CGFloat
  ) -> [SliverFrame] {
    guard !cardIDs.isEmpty else { return [] }
    let count = cardIDs.count
    let usableHeight = max(sliverHeight, containerSize.height - verticalPadding * 2)

    // Compress step smoothly into overlapping stack when more cards than fit comfortably.
    let idealStep = sliverHeight + sliverSpacing
    let maxSpan = max(0, usableHeight - sliverHeight)
    let step: CGFloat = count > 1
      ? min(idealStep, max(42, maxSpan / CGFloat(count - 1)))
      : 0

    let totalStackHeight = sliverHeight + step * CGFloat(max(0, count - 1))
    let maxScroll = max(0, totalStackHeight - usableHeight)
    let effectiveScroll: CGFloat
    if scrollOffset < 0 {
      effectiveScroll = rubberBand(overshoot: scrollOffset, dimension: usableHeight)
    } else if scrollOffset > maxScroll {
      effectiveScroll = maxScroll + rubberBand(overshoot: scrollOffset - maxScroll, dimension: usableHeight)
    } else {
      effectiveScroll = scrollOffset
    }

    let baseTopY: CGFloat = totalStackHeight <= usableHeight
      ? (containerSize.height - totalStackHeight) / 2
      : verticalPadding - effectiveScroll

    let hoveredIndex = hoveredID.flatMap { id in cardIDs.firstIndex(of: id) }

    return cardIDs.enumerated().map { index, id in
      let isHovered = (id == hoveredID)
      let peekWidth = isHovered ? expandedPeekWidth : restingPeekWidth

      var y = baseTopY + CGFloat(index) * step
      if let hoveredIndex, !isHovered {
        if index < hoveredIndex {
          y -= hoverRippleOffset
        } else {
          y += hoverRippleOffset
        }
      }

      let x: CGFloat = edge == .left
        ? 0
        : containerSize.width - peekWidth

      return SliverFrame(
        id: id,
        frame: CGRect(x: x, y: y, width: peekWidth, height: sliverHeight),
        peekWidth: peekWidth,
        zIndex: isHovered ? Double(count + 10) : Double(index + 1),
        isHovered: isHovered
      )
    }
  }
}
