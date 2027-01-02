//
//  ScrollingCaptureAxis.swift
//  Snapzy
//

import CoreGraphics

/// Fixed for one capture. The stitcher works in rows, so a move to the right
/// becomes a move down when rasterizing a frame. No rotated frame is retained.
nonisolated enum ScrollingCaptureAxis: CaseIterable, Sendable {
  case vertical
  case horizontal

  func length(of size: CGSize) -> CGFloat {
    self == .horizontal ? size.width : size.height
  }

  func scrollDelta(x: CGFloat, y: CGFloat, shift: Bool) -> CGFloat {
    switch self {
    case .vertical:
      return abs(y) >= abs(x) ? y : 0
    case .horizontal:
      // AppKit normally converts Shift-wheel to X. Some mice only send Y.
      if shift && x == 0 { return y }
      return abs(x) >= abs(y) ? x : 0
    }
  }

  func makeScrollEvent(source: CGEventSource?, delta: Int32) -> CGEvent? {
    CGEvent(
      scrollWheelEvent2Source: source,
      units: .pixel,
      wheelCount: self == .horizontal ? 2 : 1,
      wheel1: self == .vertical ? delta : 0,
      wheel2: self == .horizontal ? delta : 0,
      wheel3: 0
    )
  }

  /// Draw into the existing raster or motion thumbnail, without resampling
  /// the full-size image in a second pass.
  func drawFrame(_ image: CGImage, in context: CGContext) {
    let width = context.width
    let height = context.height
    if self == .horizontal {
      context.concatenate(CGAffineTransform(a: 0, b: -1, c: 1, d: 0, tx: 0, ty: CGFloat(height)))
      context.draw(image, in: CGRect(x: 0, y: 0, width: height, height: width))
    } else {
      context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
    }
  }
}
