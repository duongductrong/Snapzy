//
//  FreeformSelection.swift
//  Snapzy
//

import CoreGraphics

/// A freehand outline in global AppKit points. Keep the unrounded bounds
/// while dragging and provide the same enclosing rect to preview and capture.
nonisolated struct FreeformSelection: Sendable {
  private var points: [CGPoint]
  private var extent: CGRect

  init(start: CGPoint) {
    points = [start]
    extent = CGRect(origin: start, size: .zero)
  }

  var bounds: CGRect { extent.integral }

  mutating func append(_ point: CGPoint) {
    // The event tap and drag monitors can deliver the same sample.
    guard point != points.last else { return }
    points.append(point)
    extent = extent.union(CGRect(origin: point, size: .zero))
  }

  /// Reject a click or straight stroke, including a diagonal with a large bounding box.
  var canCapture: Bool {
    guard extent.width > 5, extent.height > 5, points.count >= 3 else { return false }
    let start = points[0]
    guard let end = points.first(where: { hypot($0.x - start.x, $0.y - start.y) > 3 }) else { return false }
    let dx = end.x - start.x
    let dy = end.y - start.y
    let length = hypot(dx, dy)
    return points.contains { abs(dx * ($0.y - start.y) - dy * ($0.x - start.x)) > length }
  }

  func path(relativeTo origin: CGPoint) -> CGPath {
    let path = CGMutablePath()
    path.addLines(between: points, transform: CGAffineTransform(translationX: -origin.x, y: -origin.y))
    path.closeSubpath()
    return path
  }

  /// Render into a fresh transparent bitmap before writing any image data.
  /// AppKit screen coordinates and this bitmap context both have a bottom-left origin.
  func maskedImage(_ image: CGImage) -> CGImage? {
    guard canCapture, let colorSpace = image.colorSpace, colorSpace.model == .rgb,
          let context = CGContext(
            data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0,
            space: colorSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
          ) else { return nil }

    let frame = CGRect(origin: .zero, size: bounds.size)
    context.scaleBy(x: CGFloat(image.width) / frame.width, y: CGFloat(image.height) / frame.height)
    context.clear(frame)
    context.addPath(path(relativeTo: bounds.origin))
    context.clip(using: .evenOdd)
    context.draw(image, in: frame)
    return context.makeImage()
  }
}
