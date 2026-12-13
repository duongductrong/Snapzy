//
//  SmartElementSelection.swift
//  Snapzy
//
//  Lazy ancestor selection for the element currently under the pointer.
//

import CoreGraphics

struct SmartElementSelection {
  private var path: [AXElementSnapshot]
  private var index = 0
  private var lastAncestor: AXElementSnapshot
  private var ancestorDepth = 0
  private var reachedRoot = false
  private var accumulatedScroll: CGFloat = 0

  init(element: AXElementSnapshot) {
    path = [element]
    lastAncestor = element
  }

  var anchorRect: CGRect { path[0].rect }
  var anchorRole: String? { path[0].role }
  var rect: CGRect { path[index].rect }

  mutating func resetScrollAccumulator() {
    accumulatedScroll = 0
  }

  /// Wheel notches select one level. Trackpad deltas accumulate into deliberate
  /// steps, and reversing direction discards the previous gesture's remainder.
  mutating func scroll(delta: CGFloat, precise: Bool) -> Bool {
    guard delta.isFinite, delta != 0 else { return false }
    if accumulatedScroll * delta < 0 { accumulatedScroll = 0 }
    if precise {
      accumulatedScroll += delta
      guard abs(accumulatedScroll) >= 24 else { return false }
    }
    accumulatedScroll = 0
    if delta < 0 {
      guard index > 0 else { return false }
      index -= 1
      return true
    }
    if index + 1 < path.count {
      index += 1
      return true
    }
    return findLargerAncestor()
  }

  private mutating func findLargerAncestor() -> Bool {
    while !reachedRoot, ancestorDepth < AXElementInspector.maxParentDepth {
      guard let parent = lastAncestor.parent else {
        reachedRoot = true
        return false
      }
      lastAncestor = parent
      ancestorDepth += 1
      guard AXElementInspector.isMeaningful(parent, allowWindowSized: true),
            parent.rect.integral != rect.integral,
            parent.rect.insetBy(dx: -0.5, dy: -0.5).contains(rect),
            parent.size.width * parent.size.height > rect.width * rect.height else { continue }
      path.append(parent)
      index += 1
      return true
    }
    reachedRoot = true
    return false
  }
}
