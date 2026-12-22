//
//  VideoEditorTimelineSegmentDragResolver.swift
//  Snapzy
//
//  Pure drag math shared by the zoom and speed timeline tracks.
//

import Foundation

/// Resolves a segment's range during a timeline drag so the block follows the
/// pointer 1:1 and only the edge being dragged ever moves.
///
/// Rules:
/// - Move keeps the duration fixed and stops at the free room's edge; it never
///   shrinks the block to make it fit.
/// - Start edge never moves the end; end edge never moves the start.
/// - Every call returns a valid range, so a drag preview never falls back to a
///   stale value mid-gesture.
enum VideoEditorTimelineSegmentDragResolver {
  enum Mode: Equatable {
    case move
    case startEdge
    case endEdge
  }

  /// Distance between the pointer and the anchor it grabbed (the start for move
  /// and start edge, the end for end edge). Keeping it for the whole drag stops
  /// the anchor jumping to the pointer when the drag starts.
  static func grabOffset(
    mode: Mode,
    pointerTime: TimeInterval,
    initial: ClosedRange<TimeInterval>
  ) -> TimeInterval {
    switch mode {
    case .move, .startEdge: pointerTime - initial.lowerBound
    case .endEdge: pointerTime - initial.upperBound
    }
  }

  /// Free intervals inside `total` that no range in `occupied` covers.
  static func freeGaps(
    in total: ClosedRange<TimeInterval>,
    occupied: [ClosedRange<TimeInterval>]
  ) -> [ClosedRange<TimeInterval>] {
    var gaps: [ClosedRange<TimeInterval>] = []
    var cursor = total.lowerBound
    for range in occupied.sorted(by: { $0.lowerBound < $1.lowerBound }) {
      let lower = max(total.lowerBound, range.lowerBound)
      let upper = min(total.upperBound, range.upperBound)
      guard upper > lower else { continue }
      if lower > cursor {
        gaps.append(cursor ... lower)
      }
      cursor = max(cursor, upper)
    }
    if total.upperBound > cursor {
      gaps.append(cursor ... total.upperBound)
    }
    return gaps
  }

  /// Resolves the range for one pointer update.
  /// - Parameters:
  ///   - time: The already-snapped anchor time: the new start for move and start
  ///     edge, the new end for end edge.
  ///   - initial: The segment's range when the drag began.
  ///   - gaps: Free room the segment may occupy (from `freeGaps`).
  static func resolve(
    mode: Mode,
    time: TimeInterval,
    initial: ClosedRange<TimeInterval>,
    minDuration: TimeInterval,
    gaps: [ClosedRange<TimeInterval>]
  ) -> ClosedRange<TimeInterval> {
    guard time.isFinite else { return initial }
    switch mode {
    case .move:
      return resolveMove(start: time, initial: initial, gaps: gaps)
    case .startEdge:
      let room = homeGap(for: initial, in: gaps)
      let latestStart = initial.upperBound - minDuration
      let earliestStart = min(room?.lowerBound ?? initial.lowerBound, latestStart)
      let start = clamp(time, earliestStart, latestStart)
      return start ... initial.upperBound
    case .endEdge:
      let room = homeGap(for: initial, in: gaps)
      let earliestEnd = initial.lowerBound + minDuration
      let latestEnd = max(room?.upperBound ?? initial.upperBound, earliestEnd)
      let end = clamp(time, earliestEnd, latestEnd)
      return initial.lowerBound ... end
    }
  }

  // MARK: - Private

  /// Places a fixed-length range at the valid start nearest to `start`. A gap
  /// big enough elsewhere lets the block hop over a neighbour once the pointer
  /// gets there; otherwise it rests against the neighbour.
  private static func resolveMove(
    start: TimeInterval,
    initial: ClosedRange<TimeInterval>,
    gaps: [ClosedRange<TimeInterval>]
  ) -> ClosedRange<TimeInterval> {
    let duration = initial.upperBound - initial.lowerBound
    var best: TimeInterval?
    for gap in gaps where gap.upperBound - gap.lowerBound >= duration - 1e-9 {
      let candidate = clamp(start, gap.lowerBound, gap.upperBound - duration)
      if let current = best, abs(current - start) <= abs(candidate - start) {
        continue
      }
      best = candidate
    }
    guard let best else { return initial }
    return best ... (best + duration)
  }

  /// The gap the segment started in. Falls back to the gap that overlaps it most
  /// so legacy overlapping data still gets sensible limits.
  private static func homeGap(
    for initial: ClosedRange<TimeInterval>,
    in gaps: [ClosedRange<TimeInterval>]
  ) -> ClosedRange<TimeInterval>? {
    let epsilon = 1e-6
    if let home = gaps.first(where: {
      $0.lowerBound <= initial.lowerBound + epsilon && $0.upperBound >= initial.upperBound - epsilon
    }) {
      return home
    }
    guard let best = gaps.max(by: { overlap($0, initial) < overlap($1, initial) }),
          overlap(best, initial) > 0 else { return nil }
    return best
  }

  private static func overlap(_ a: ClosedRange<TimeInterval>, _ b: ClosedRange<TimeInterval>) -> TimeInterval {
    max(0, min(a.upperBound, b.upperBound) - max(a.lowerBound, b.lowerBound))
  }

  private static func clamp(_ value: TimeInterval, _ lower: TimeInterval, _ upper: TimeInterval) -> TimeInterval {
    guard upper >= lower else { return lower }
    return min(max(value, lower), upper)
  }
}
