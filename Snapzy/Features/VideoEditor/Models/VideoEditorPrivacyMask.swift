//
//  VideoEditorPrivacyMask.swift
//  Snapzy
//

import CoreGraphics
import Foundation

/// Structural timeline seconds and a top-left, unit-square rectangle in
/// the source video. The mask therefore follows zoom, crop and export scale.
nonisolated struct VideoEditorPrivacyMask: Identifiable, Equatable, Codable, Sendable {
  enum Style: String, Codable, CaseIterable, Sendable {
    case pixelate
    case blur
  }

  static let minimumDuration: TimeInterval = 0.05
  let id: UUID
  var style: Style
  var rect: CGRect
  var startTime: TimeInterval
  var duration: TimeInterval
  var strength: Double
  /// Optional for projects created before automatic tracking.
  var motion: VideoEditorMaskMotion?

  var endTime: TimeInterval { startTime + duration }

  init(
    id: UUID = UUID(), style: Style, rect: CGRect,
    startTime: TimeInterval, duration: TimeInterval, strength: Double = 0.55,
    motion: VideoEditorMaskMotion? = nil
  ) {
    self.id = id
    self.style = style
    self.rect = rect
    self.startTime = startTime
    self.duration = duration
    self.strength = strength
    self.motion = motion
  }

  func contains(_ time: TimeInterval) -> Bool {
    time >= startTime && time < endTime
  }

  /// Validate persisted values before turning them into layer geometry.
  func clamped(to length: TimeInterval) -> Self? {
    guard length.isFinite, length > 0, startTime.isFinite, duration.isFinite, duration > 0,
          endTime.isFinite, strength.isFinite, !rect.isNull,
          [rect.origin.x, rect.origin.y, rect.width, rect.height].allSatisfy(\.isFinite) else { return nil }
    let crop = rect.standardized.intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
    guard !crop.isEmpty, endTime > 0, startTime < length else { return nil }
    var result = self
    result.startTime = max(0, startTime)
    result.duration = min(length, endTime) - result.startTime
    result.strength = max(0, min(1, strength))
    result.rect = crop
    return result
  }

  var firstTrackingLoss: TimeInterval? {
    motion?.firstLoss(in: startTime..<endTime)
  }

  func rect(at time: TimeInterval) -> CGRect {
    guard let motion else { return rect }
    return motion.position(at: time) ?? VideoEditorMaskMotion.unit
  }

  /// Core Image measures y upwards. Round outwards so the final row and
  /// column of the selected region are filtered even at fractional scales.
  func imageRect(in extent: CGRect, at time: TimeInterval? = nil) -> CGRect {
    let rect = rect(at: time ?? startTime)
    return CGRect(
      x: extent.minX + extent.width * rect.minX,
      y: extent.maxY - extent.height * rect.maxY,
      width: extent.width * rect.width, height: extent.height * rect.height
    ).integral.intersection(extent)
  }

  func shifted(removing spans: [ClosedRange<TimeInterval>]) -> Self? {
    guard let range = VideoEditorTimelineCut.shifted(
      start: startTime, end: endTime, removing: spans, minDuration: 0.0001
    ), range.upperBound > range.lowerBound else { return nil }
    var copy = timed(from: range.lowerBound, to: range.upperBound)
    copy.motion = motion?.removing(spans)
    return copy
  }

  private func timed(from start: TimeInterval, to end: TimeInterval) -> Self {
    var copy = self
    copy.startTime = start
    copy.duration = end - start
    return copy
  }

  /// A standard preview item reads source time. Repeated clips from the
  /// same asset can have entirely different masks.
  func onSource(_ placement: TimelineSequence.Placement) -> Self? {
    let start = max(startTime, placement.activeStart)
    let end = min(endTime, placement.activeEnd)
    guard end > start else { return nil }
    var copy = timed(from: placement.sourceTime(at: start), to: placement.sourceTime(at: end))
    copy.motion = motion?.mapped(from: start, to: end, time: placement.sourceTime(at:))
    return copy
  }

  /// The composed speed preview and export both read output seconds.
  func onOutput(
    from timeline: [TimelineSequence.Placement], to playable: [TimelineSequence.Placement],
    map: TimelineSequenceMap
  ) -> [Self] {
    if let motion {
      // Each clip has its own trim offset. Project the path separately on
      // either side of cuts, even if the resulting ranges are adjacent.
      return timeline.compactMap { placement in
        let start = max(startTime, placement.activeStart)
        let end = min(endTime, placement.activeEnd)
        guard start < end, let output = playable.first(where: { $0.id == placement.id }) else { return nil }
        func outputTime(_ time: TimeInterval) -> TimeInterval {
          map.toOutput(output.sequenceTime(atSource: placement.sourceTime(at: time)))
        }
        var copy = timed(from: outputTime(start), to: outputTime(end))
        guard copy.duration > 0 else { return nil }
        let boundaries = map.spans.dropFirst().compactMap { span -> TimeInterval? in
          guard output.containsActive(span.seqStart) else { return nil }
          return placement.sequenceTime(atSource: output.sourceTime(at: span.seqStart))
        }
        copy.motion = motion.mapped(from: start, to: end, splittingAt: boundaries, time: outputTime)
        return copy
      }
    }
    return TimelineSequence.project(
      timelineRange: startTime ... endTime, from: timeline, to: playable
    ).compactMap { piece in
      let start = map.toOutput(piece.lowerBound)
      let end = map.toOutput(piece.upperBound)
      guard end > start else { return nil }
      return timed(from: start, to: end)
    }
  }
}
