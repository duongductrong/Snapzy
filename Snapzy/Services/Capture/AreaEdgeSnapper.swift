//
//  AreaEdgeSnapper.swift
//  Snapzy
//

import CoreGraphics
import Foundation

/// Work on a small crop of the existing backdrop. A display-sized search or
/// a second screen capture would put latency on every selection gesture.
nonisolated enum AreaEdgeSnapper {
  private static let radius: CGFloat = 5
  private static let support: CGFloat = 12
  private static let cornerRadius: CGFloat = 18

  struct Selection: Equatable {
    let start: CGPoint
    let end: CGPoint

    var rect: CGRect {
      CGRect(x: min(start.x, end.x), y: min(start.y, end.y),
             width: abs(end.x - start.x), height: abs(end.y - start.y))
    }
  }

  /// Keep a click a click and never collapse a valid selection into a line.
  static func selection(
    from start: CGPoint,
    to end: CGPoint,
    enabled: Bool,
    snap: (CGPoint) -> CGPoint
  ) -> Selection {
    let raw = Selection(start: start, end: end)
    guard enabled, raw.rect.width > 5, raw.rect.height > 5 else { return raw }
    let snapped = Selection(start: snap(start), end: snap(end))
    return snapped.rect.width > 5 && snapped.rect.height > 5 ? snapped : raw
  }

  /// AppKit uses a bottom-left origin. Inline markup uses top-left desktop
  /// coordinates. Both nominal live snapshots and Retina images are valid.
  static func point(
    _ point: CGPoint, image: CGImage, frame: CGRect, flipped: Bool = false, outward: CGFloat = 0
  ) -> CGPoint {
    guard frame.contains(point), frame.width > 0, frame.height > 0 else { return point }
    let sx = CGFloat(image.width) / frame.width
    let sy = CGFloat(image.height) / frame.height
    let x = (point.x - frame.minX) * sx
    let y = (flipped ? point.y - frame.minY : frame.maxY - point.y) * sy
    let padding = radius + support + cornerRadius + 2
    let sample = CGRect(x: x - padding * sx, y: y - padding * sy,
                        width: 2 * padding * sx, height: 2 * padding * sy)
      .integral.intersection(CGRect(x: 0, y: 0, width: image.width, height: image.height))
    guard sample.width >= 2, sample.height >= 2, sample.width <= 256, sample.height <= 256,
          let crop = image.cropping(to: sample),
          let tile = AreaSelectionBackdropPixelCache.build(from: crop, maxLongEdge: 256, bandCount: 1)
    else { return point }

    let localX = x - sample.minX
    let localY = y - sample.minY
    var result = point
    let vertical = nearest(in: tile, target: localX, across: localY, scale: sx, crossScale: sy, vertical: true, preferredOffset: outward)
    let horizontal = nearest(in: tile, target: localY, across: localX, scale: sy, crossScale: sx, vertical: false, preferredOffset: -outward)
    // A rounded corner interrupts both lines before they meet. Extend the
    // sides only when their visible ends imply a similar radius in points.
    var corner = false
    if let vertical, let horizontal {
      let xGap = horizontal.gap(to: vertical.position) / sx
      let yGap = vertical.gap(to: horizontal.position) / sy
      corner = max(xGap, yGap) <= cornerRadius && abs(xGap - yGap) <= radius
    }
    if let vertical, corner || vertical.gap(to: localY) <= radius * sy {
      result.x = frame.minX + (sample.minX + vertical.position) / sx
    }
    if let horizontal, corner || horizontal.gap(to: localX) <= radius * sx {
      let distance = (sample.minY + horizontal.position) / sy
      result.y = flipped ? frame.minY + distance : frame.maxY - distance
    }
    return result
  }

  private struct Edge {
    let position: CGFloat
    let start: CGFloat
    let end: CGFloat

    func gap(to point: CGFloat) -> CGFloat {
      max(0, start - point, point - end)
    }
  }

  /// Only a continuous run of RGB contrast in the same direction counts.
  /// The run may start just beside the pointer so corners work from outside.
  private static func nearest(
    in tile: AreaSelectionBackdropPixelCache, target: CGFloat, across: CGFloat,
    scale: CGFloat, crossScale: CGFloat, vertical: Bool, preferredOffset: CGFloat
  ) -> Edge? {
    let edgeLimit = vertical ? tile.width : tile.height
    let crossLimit = vertical ? tile.height : tile.width
    let low = max(1, Int(ceil(target - radius * scale)))
    let high = min(edgeLimit - 1, Int(floor(target + radius * scale)))
    let required = max(6, Int(ceil(support * crossScale)))
    guard low <= high, crossLimit >= required else { return nil }
    let stride = vertical ? 4 : tile.width * 4
    let crossStride = vertical ? tile.width * 4 : 4
    // A closed panel already has four supporting sides. Refine its faint
    // boundary as well as high-contrast edges near a manual drag.
    let minimumContrast = preferredOffset == 0 ? 24 : 12
    var direct: (edge: Edge, score: CGFloat)?
    var projected: (edge: Edge, score: CGFloat)?
    for edge in low...high {
      var run = 0
      var polarity = 0
      var strength = 0
      for index in 0..<crossLimit {
        let offset = edge * stride + index * crossStride
        var delta = 0
        for channel in 0..<3 {
          let difference = Int(tile.pixels[offset + channel]) - Int(tile.pixels[offset - stride + channel])
          if abs(difference) > abs(delta) { delta = difference }
        }
        if abs(delta) < minimumContrast || delta.signum() != polarity {
          run = 0
          strength = 0
        }
        guard abs(delta) >= minimumContrast else { continue }
        polarity = delta.signum()
        run += 1
        strength += min(128, abs(delta))
        guard run >= required else { continue }
        let line = Edge(position: CGFloat(edge), start: CGFloat(index + 1 - run), end: CGFloat(index + 1))
        let gap = line.gap(to: across) / crossScale
        guard gap <= cornerRadius + radius else { continue }
        let distance = abs((CGFloat(edge) - target) / scale - preferredOffset)
        let contrast = CGFloat(strength) / CGFloat(run)
        let score = contrast + min(20, CGFloat(run) / crossScale) - distance * 8
          - max(0, gap - radius) * 2
        if gap <= radius {
          if score > (direct?.score ?? 0) { direct = (line, score) }
        } else if score > (projected?.score ?? 0) {
          projected = (line, score)
        }
      }
    }
    return direct?.edge ?? projected?.edge
  }
}

extension AreaEdgeSnapper {
  @MainActor static func isEnabled(in defaults: UserDefaults = .standard) -> Bool {
    defaults.object(forKey: PreferencesKeys.screenshotSnapToEdges) as? Bool ?? false
  }

  /// Space moves the rectangle already on screen, including any offsets at
  /// its corners. Releasing Space must not resize it under a stationary mouse.
  struct Drag {
    var enabled = false
    private var pinnedStart: CGPoint?
    private var move: (selection: Selection, pointer: CGPoint)?
    private var release: (end: CGPoint, pointer: CGPoint)?

    init(enabled: Bool = false) {
      self.enabled = enabled
    }

    mutating func beginMove(selection: Selection?, pointer: CGPoint) {
      guard enabled, let selection else { return }
      move = (selection, pointer)
    }

    mutating func endMove(at pointer: CGPoint) {
      guard let translated = moved(to: pointer) else { return }
      pinnedStart = translated.start
      release = (translated.end, pointer)
      move = nil
    }

    private func moved(to point: CGPoint) -> Selection? {
      guard let move else { return nil }
      func offset(_ p: CGPoint) -> CGPoint {
        CGPoint(x: p.x + point.x - move.pointer.x, y: p.y + point.y - move.pointer.y)
      }
      return Selection(start: offset(move.selection.start), end: offset(move.selection.end))
    }

    func selection(
      from start: CGPoint, to end: CGPoint, bypass: Bool, snap: (CGPoint) -> CGPoint
    ) -> Selection {
      if let moved = moved(to: end) { return moved }
      if let pinnedStart, let release, release.pointer == end {
        return Selection(start: pinnedStart, end: release.end)
      }
      return AreaEdgeSnapper.selection(from: pinnedStart ?? start, to: end, enabled: enabled && !bypass) {
        $0 == pinnedStart ? $0 : snap($0)
      }
    }
  }
}
