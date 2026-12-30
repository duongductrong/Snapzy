//
//  AllInOneRectMath.swift
//  Snapzy
//
//  Pure geometry helpers for aspect-ratio resizing, exact W × H entry, and arrow nudging.
//

import CoreGraphics
import Foundation

nonisolated enum AllInOneRectMath {
  static let defaultMinimumSize: CGFloat = 16
  static let recordingMinimumSize: CGFloat = 50

  /// Resize `startRect` from `handle` by screen-space `delta`, optionally preserving `aspectRatio` (W / H).
  static func resizedRect(
    from startRect: CGRect,
    handle: RecordingResizeHandle,
    delta dragDelta: CGPoint,
    minSize: CGFloat = defaultMinimumSize,
    aspectRatio: CGFloat? = nil,
    desktopFrame: CGRect? = nil,
    fromCenter: Bool = false
  ) -> CGRect {
    // Both edges move by the pointer delta when resizing around the center.
    let delta = fromCenter ? CGPoint(x: 2 * dragDelta.x, y: 2 * dragDelta.y) : dragDelta
    var rect = startRect

    if let ratio = aspectRatio, ratio > 0 {
      rect = aspectLockedResize(
        from: startRect,
        handle: handle,
        delta: delta,
        ratio: ratio,
        minSize: minSize
      )
    } else {
      switch handle {
      case .topLeft:
        rect.origin.x += delta.x
        rect.size.width -= delta.x
        rect.size.height += delta.y
      case .top:
        rect.size.height += delta.y
      case .topRight:
        rect.size.width += delta.x
        rect.size.height += delta.y
      case .left:
        rect.origin.x += delta.x
        rect.size.width -= delta.x
      case .right:
        rect.size.width += delta.x
      case .bottomLeft:
        rect.origin.x += delta.x
        rect.origin.y += delta.y
        rect.size.width -= delta.x
        rect.size.height -= delta.y
      case .bottom:
        rect.origin.y += delta.y
        rect.size.height -= delta.y
      case .bottomRight:
        rect.origin.y += delta.y
        rect.size.width += delta.x
        rect.size.height -= delta.y
      }

      if rect.width < minSize {
        if handle == .left || handle == .topLeft || handle == .bottomLeft {
          rect.origin.x = startRect.maxX - minSize
        }
        rect.size.width = minSize
      }
      if rect.height < minSize {
        if handle == .bottom || handle == .bottomLeft || handle == .bottomRight {
          rect.origin.y = startRect.maxY - minSize
        }
        rect.size.height = minSize
      }
    }

    if fromCenter {
      // Clamp both sides to the nearer desktop edge so the center never drifts.
      // Use signed sizes here: dragging past the center must stop at the minimum.
      var width = max(minSize, rect.size.width)
      var height = max(minSize, rect.size.height)
      if let desktop = desktopFrame, !desktop.isNull, !desktop.isEmpty {
        let maxWidth = 2 * min(startRect.midX - desktop.minX, desktop.maxX - startRect.midX)
        let maxHeight = 2 * min(startRect.midY - desktop.minY, desktop.maxY - startRect.midY)
        if let ratio = aspectRatio, ratio > 0 {
          width = min(width, maxWidth, maxHeight * ratio)
          height = width / ratio
        } else {
          width = min(width, maxWidth)
          height = min(height, maxHeight)
        }
      }
      return CGRect(x: startRect.midX - width / 2, y: startRect.midY - height / 2, width: width, height: height)
    }

    if let desktopFrame, !desktopFrame.isNull, !desktopFrame.isEmpty {
      rect = clampResizedRect(rect, to: desktopFrame, minSize: minSize, aspectRatio: aspectRatio)
    }

    return rect.standardized
  }

  /// Apply exact width & height (in points), keeping the selection centered around its current center.
  static func applyExactSize(
    width: CGFloat,
    height: CGFloat,
    to currentRect: CGRect,
    desktopFrame: CGRect,
    minSize: CGFloat = defaultMinimumSize
  ) -> CGRect {
    guard !desktopFrame.isNull, !desktopFrame.isEmpty else {
      let w = max(minSize, width)
      let h = max(minSize, height)
      return CGRect(x: currentRect.midX - w / 2, y: currentRect.midY - h / 2, width: w, height: h)
    }

    let clampedWidth = min(max(minSize, width), desktopFrame.width)
    let clampedHeight = min(max(minSize, height), desktopFrame.height)

    let rawOrigin = CGPoint(
      x: round(currentRect.midX - clampedWidth / 2),
      y: round(currentRect.midY - clampedHeight / 2)
    )
    return clampMovedRect(
      CGRect(origin: rawOrigin, size: CGSize(width: round(clampedWidth), height: round(clampedHeight))),
      to: desktopFrame
    )
  }

  /// Adjust `currentRect` to match `ratio` (W / H) while keeping its center and fitting `desktopFrame`.
  static func applyAspectRatio(
    _ ratio: CGFloat,
    to currentRect: CGRect,
    desktopFrame: CGRect,
    minSize: CGFloat = defaultMinimumSize
  ) -> CGRect {
    guard ratio > 0 else { return currentRect }

    // Preserve the dominant dimension's approximate scale so the box doesn't wildly grow or shrink
    let area = max(currentRect.width * currentRect.height, minSize * minSize)
    var targetWidth = sqrt(area * ratio)
    var targetHeight = targetWidth / ratio

    if targetWidth < minSize {
      targetWidth = minSize
      targetHeight = targetWidth / ratio
    }
    if targetHeight < minSize {
      targetHeight = minSize
      targetWidth = targetHeight * ratio
    }

    if !desktopFrame.isNull, !desktopFrame.isEmpty {
      let maxW = desktopFrame.width
      let maxH = desktopFrame.height
      if targetWidth > maxW {
        targetWidth = maxW
        targetHeight = targetWidth / ratio
      }
      if targetHeight > maxH {
        targetHeight = maxH
        targetWidth = targetHeight * ratio
      }
    }

    return applyExactSize(
      width: round(targetWidth),
      height: round(targetHeight),
      to: currentRect,
      desktopFrame: desktopFrame,
      minSize: minSize
    )
  }

  /// Move or resize `rect` via arrow keys.
  /// - When `isResize == false`, moves the rect by `(dx, dy)` and clamps inside `desktopFrame`.
  /// - When `isResize == true`, resizes the right/top edges by `(dx, dy)` (preserving aspectRatio if locked).
  static func nudgedRect(
    _ rect: CGRect,
    dx: CGFloat,
    dy: CGFloat,
    isResize: Bool,
    aspectRatio: CGFloat? = nil,
    desktopFrame: CGRect,
    minSize: CGFloat = defaultMinimumSize
  ) -> CGRect {
    guard isResize else {
      let moved = rect.offsetBy(dx: dx, dy: dy)
      return clampMovedRect(moved, to: desktopFrame)
    }

    let handle: RecordingResizeHandle
    if dx != 0 && dy != 0 {
      handle = .topRight
    } else if dx != 0 {
      handle = .right
    } else {
      handle = .top
    }
    return resizedRect(
      from: rect,
      handle: handle,
      delta: CGPoint(x: dx, y: dy),
      minSize: minSize,
      aspectRatio: aspectRatio,
      desktopFrame: desktopFrame
    )
  }

  static func clampMovedRect(_ rect: CGRect, to desktopFrame: CGRect) -> CGRect {
    guard !desktopFrame.isNull, !desktopFrame.isEmpty else { return rect }
    let maxX = max(desktopFrame.minX, desktopFrame.maxX - rect.width)
    let maxY = max(desktopFrame.minY, desktopFrame.maxY - rect.height)
    return CGRect(
      x: min(max(rect.origin.x, desktopFrame.minX), maxX),
      y: min(max(rect.origin.y, desktopFrame.minY), maxY),
      width: rect.width,
      height: rect.height
    )
  }

  // MARK: - Private

  private static func aspectLockedResize(
    from startRect: CGRect,
    handle: RecordingResizeHandle,
    delta: CGPoint,
    ratio: CGFloat,
    minSize: CGFloat
  ) -> CGRect {
    let minW = max(minSize, minSize * ratio)
    let minH = max(minSize, minSize / ratio)

    switch handle {
    case .left, .right:
      let rawW = handle == .right ? startRect.width + delta.x : startRect.width - delta.x
      let w = max(minW, rawW)
      let h = w / ratio
      let originX = handle == .right ? startRect.minX : startRect.maxX - w
      let originY = startRect.midY - h / 2
      return CGRect(x: originX, y: originY, width: w, height: h)

    case .top, .bottom:
      let rawH = handle == .top ? startRect.height + delta.y : startRect.height - delta.y
      let h = max(minH, rawH)
      let w = h * ratio
      let originX = startRect.midX - w / 2
      let originY = handle == .top ? startRect.minY : startRect.maxY - h
      return CGRect(x: originX, y: originY, width: w, height: h)

    case .topLeft, .topRight, .bottomLeft, .bottomRight:
      let isLeft = (handle == .topLeft || handle == .bottomLeft)
      let isBottom = (handle == .bottomLeft || handle == .bottomRight)

      let candidateW = max(minW, isLeft ? startRect.width - delta.x : startRect.width + delta.x)
      let candidateH = max(minH, isBottom ? startRect.height - delta.y : startRect.height + delta.y)

      // Pick the axis with the larger relative displacement so diagonal drag feels natural
      let wDeltaRatio = abs(candidateW - startRect.width) / max(startRect.width, 1)
      let hDeltaRatio = abs(candidateH - startRect.height) / max(startRect.height, 1)

      let w: CGFloat
      let h: CGFloat
      if wDeltaRatio >= hDeltaRatio {
        w = candidateW
        h = w / ratio
      } else {
        h = candidateH
        w = h * ratio
      }

      let originX = isLeft ? startRect.maxX - w : startRect.minX
      let originY = isBottom ? startRect.maxY - h : startRect.minY
      return CGRect(x: originX, y: originY, width: w, height: h)
    }
  }

  private static func clampResizedRect(
    _ rect: CGRect,
    to desktop: CGRect,
    minSize: CGFloat,
    aspectRatio: CGFloat?
  ) -> CGRect {
    var r = rect
    if r.minX < desktop.minX {
      r.size.width -= (desktop.minX - r.minX)
      r.origin.x = desktop.minX
    }
    if r.minY < desktop.minY {
      r.size.height -= (desktop.minY - r.minY)
      r.origin.y = desktop.minY
    }
    if r.maxX > desktop.maxX {
      r.size.width = desktop.maxX - r.origin.x
    }
    if r.maxY > desktop.maxY {
      r.size.height = desktop.maxY - r.origin.y
    }

    r.size.width = max(r.width, minSize)
    r.size.height = max(r.height, minSize)

    if let ratio = aspectRatio, ratio > 0 {
      // Keep aspect ratio inside clamped box without exceeding desktop bounds
      let fittedW = min(r.width, r.height * ratio)
      let fittedH = fittedW / ratio
      r.size = CGSize(width: max(minSize, fittedW), height: max(minSize, fittedH))
    }

    return r
  }
}
