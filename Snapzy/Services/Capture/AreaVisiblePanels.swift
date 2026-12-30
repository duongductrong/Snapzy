//
//  AreaVisiblePanels.swift
//  Snapzy
//

import CoreGraphics

/// A chart drawn on a canvas may have no Accessibility element. Look for
/// flat, rectangular panels in the same small RGB preview used for luma.
/// Index it once per backdrop. Pointer movement only hit-tests rectangles.
nonisolated enum AreaVisiblePanels {
  /// The preview provides approximate bounds. Use the full-resolution
  /// corners to refine both sides, preferring the outside of a thin border.
  @concurrent
  static func detect(in cache: AreaSelectionBackdropPixelCache, size: CGSize, image: CGImage) async -> [CGRect] {
    let frame = CGRect(origin: .zero, size: size)
    return rectangles(in: cache, size: size).compactMap { rect in
      guard !Task.isCancelled else { return nil }
      let min = AreaEdgeSnapper.point(
        CGPoint(x: rect.minX, y: rect.minY), image: image, frame: frame, outward: -4
      )
      let max = AreaEdgeSnapper.point(
        CGPoint(x: rect.maxX, y: rect.maxY), image: image, frame: frame, outward: 4
      )
      return CGRect(x: min.x, y: min.y, width: max.x - min.x, height: max.y - min.y)
    }
  }

  private static func rectangles(in cache: AreaSelectionBackdropPixelCache, size: CGSize) -> [CGRect] {
    let width = cache.width
    let height = cache.height
    guard width >= 10, height >= 10, width <= 512, height <= 512,
          cache.pixels.count == width * height * 4, size.width > 0, size.height > 0 else { return [] }
    let sx = size.width / CGFloat(width)
    let sy = size.height / CGFloat(height)
    let pixels = cache.pixels
    var seen = [Bool](repeating: false, count: width * height)
    var region: [Int] = []
    var panels: [CGRect] = []
    // Bound colour differences against the starting pixel so a gradient
    // cannot gradually connect an entire desktop to an unrelated panel.
    for seed in seen.indices where !seen[seed] {
      if Task.isCancelled { return [] }
      region.removeAll(keepingCapacity: true)
      let sample = 4 * seed
      func visit(_ index: Int) {
        guard !seen[index] else { return }
        let other = 4 * index
        for channel in 0..<3 where abs(Int(pixels[other + channel]) - Int(pixels[sample + channel])) > 5 {
          return
        }
        seen[index] = true
        region.append(index)
      }

      var left = seed % width
      var right = left
      let top = seed / width
      var bottom = top
      visit(seed)
      var i = 0
      while i < region.count {
        let index = region[i]
        i += 1
        let x = index % width
        let y = index / width
        left = min(left, x)
        right = max(right, x)
        bottom = max(bottom, y)
        if x > 0 { visit(index - 1) }
        if x + 1 < width { visit(index + 1) }
        if y > 0 { visit(index - width) }
        if y + 1 < height { visit(index + width) }
      }

      // Require a closed shape with four substantial sides. Ignore screen
      // edges, single glyphs, narrow bars within charts and busy textures.
      let w = right - left + 1
      let h = bottom - top + 1
      guard left > 0, top > 0, right + 1 < width, bottom + 1 < height,
            w >= 12, h >= 8, CGFloat(w) * sx >= 48, CGFloat(h) * sy >= 24,
            region.count * 2 >= w * h else { continue }

      var l = 0, r = 0, t = 0, b = 0
      for index in region {
        let x = index % width
        let y = index / width
        if x == left { l += 1 }
        if x == right { r += 1 }
        if y == top { t += 1 }
        if y == bottom { b += 1 }
      }
      guard min(l, r) * 2 >= h, min(t, b) * 2 >= w else { continue }
      // The pixel cache starts at the top, the overlay at the bottom.
      panels.append(CGRect(
        x: CGFloat(left) * sx, y: CGFloat(height - bottom - 1) * sy,
        width: CGFloat(w) * sx, height: CGFloat(h) * sy
      ))
    }
    return panels.sorted { $0.width * $0.height < $1.width * $1.height }
  }
}
