//
//  ScrollingCaptureAxisDetection.swift
//  Snapzy
//

import CoreGraphics

extension ScrollingCaptureAxis {
  /// Only an input hint. Apps can redirect a vertical wheel onto horizontal
  /// content, and some mice report Shift-wheel on Y even when moving right.
  static func gesture(x: CGFloat, y: CGFloat, shift: Bool) -> Self? {
    let dx = abs(x)
    let dy = abs(y)
    guard max(dx, dy) > 0.5 else { return nil }
    if shift && dx == 0 { return .horizontal }
    if dx > dy * 1.25 { return .horizontal }
    if dy > dx * 1.25 { return .vertical }
    return nil
  }

  /// Compare both translations on the same small, unrotated thumbnails.
  /// This only ranks axes. The normal full-resolution stitcher still has
  /// to verify the overlap before the direction can be locked.
  static func motion(
    from previous: ScrollingCaptureAutoScrollFrameSignature,
    to current: ScrollingCaptureAutoScrollFrameSignature
  ) -> Self? {
    let size = ScrollingCaptureAutoScrollFrameSignature.gridSize
    let inset = size / 10
    let a = previous.pixels
    let b = current.pixels
    guard a != b else { return nil }
    func score(stride: Int, across: Int) -> Double {
      var best = 0.0
      // The capture grows down or right. Skip stationary toolbars at the
      // edges and compare each overlap to its own zero-displacement cost.
      for distance in 1...(size * 2 / 3) {
        var baseline = 0
        var shifted = 0
        var changed = 0
        for row in Swift.stride(from: inset, to: size - distance - inset, by: 2) {
          for column in Swift.stride(from: inset, to: size - inset, by: 2) {
            let index = row * stride + column * across
            let pixel = Int(b[index])
            let original = abs(pixel - Int(a[index]))
            if original > 5 { changed += 1 }
            baseline += min(original, 64)
            shifted += min(abs(pixel - Int(a[index + distance * stride])), 64)
          }
        }
        guard changed >= 32, baseline > 256 else { continue }
        best = max(best, 1 - Double(shifted) / Double(baseline))
      }
      return best
    }
    let vertical = score(stride: size, across: 1)
    let horizontal = score(stride: 1, across: size)
    guard max(vertical, horizontal) > 0.32, abs(vertical - horizontal) > 0.18 else { return nil }
    return vertical > horizontal ? .vertical : .horizontal
  }
}
