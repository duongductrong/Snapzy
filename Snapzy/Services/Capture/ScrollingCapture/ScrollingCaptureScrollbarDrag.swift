//
//  ScrollingCaptureScrollbarDrag.swift
//  Snapzy
//

import CoreGraphics

/// Scrollbars can be just outside the crop, or overlaid on its last few pixels.
/// A drag that starts on the content should remain a normal selection gesture.
nonisolated struct ScrollingCaptureScrollbarDrag {
  private var origin: CGPoint?
  private var isDragging = false
  private(set) var axis: ScrollingCaptureAxis?
  private var candidates: [ScrollingCaptureAxis] = []

  mutating func begin(at point: CGPoint, in region: CGRect, axis: ScrollingCaptureAxis?, outsideMargin: CGFloat) {
    self = Self()
    candidates = ScrollingCaptureAxis.allCases.filter { candidate in
      guard axis == nil || axis == candidate else { return false }
      let horizontal = candidate == .horizontal
      let along = horizontal ? point.x - region.minX : point.y - region.minY
      let across = horizontal ? point.y - region.minY : point.x - region.minX
      let breadth = horizontal ? region.height : region.width
      let distanceToEdge = min(across, breadth - across)
      return (0...candidate.length(of: region.size)).contains(along)
        && (-outsideMargin...min(16, breadth / 4)).contains(distanceToEdge)
    }
    if !candidates.isEmpty { origin = point }
  }

  mutating func moved(to point: CGPoint) -> Bool {
    guard let origin else { return false }
    let dx = abs(point.x - origin.x)
    let dy = abs(point.y - origin.y)
    if isDragging {
      self.origin = point
      return axis == .horizontal ? dx > 0 : dy > 0
    }
    guard max(dx, dy) >= 1 else { return false }
    if dx == dy, candidates.count > 1 { return false }
    let direction: ScrollingCaptureAxis = dx > dy ? .horizontal : .vertical
    guard dx != dy, candidates.contains(direction) else {
      self.origin = nil
      return false
    }
    axis = direction
    self.origin = point
    isDragging = true
    return true
  }

  mutating func end() -> Bool {
    defer { self = Self() }
    return isDragging
  }
}
