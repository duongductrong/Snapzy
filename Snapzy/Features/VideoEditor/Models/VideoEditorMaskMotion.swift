//
//  VideoEditorMaskMotion.swift
//  Snapzy
//

import CoreGraphics
import Foundation

/// Like the mask, samples use the structural timeline until projected into
/// the player's source clock or the exported video's output clock. No image
/// or Vision observation is retained in a saved project.
nonisolated struct VideoEditorMaskMotion: Codable, Equatable, Sendable {
  struct Sample: Equatable, Sendable {
    let time: TimeInterval
    /// Missing means the tracker lost the object. Cover the entire frame
    /// rather than following the last known position into unrelated footage.
    let rect: CGRect?
  }

  static let unit = CGRect(x: 0, y: 0, width: 1, height: 1)
  static let sampleLimit = 36_000
  let samples: [Sample]
  private let lossTimes: [TimeInterval]

  init(_ samples: [Sample]) {
    self.samples = samples
    // Inspectors and timeline labels also redraw during playback.
    lossTimes = samples.compactMap { $0.rect == nil ? $0.time : nil }
  }

  /// Each row is five little-endian binary64 values: time, x, y, width and
  /// height. A missing observation uses (-1, 0, 0, 0), outside the unit square.
  /// This keeps a 20 minute path below 2 MB in the 8 MB JSON project manifest.
  private enum CodingKeys: String, CodingKey { case samplesV1 }
  private static let rowSize = 5 * MemoryLayout<UInt64>.size

  init(from decoder: Decoder) throws {
    let values = try decoder.container(keyedBy: CodingKeys.self)
    let data = try values.decode(Data.self, forKey: .samplesV1)
    func invalid(_ reason: String) -> DecodingError {
      .dataCorruptedError(forKey: .samplesV1, in: values, debugDescription: reason)
    }
    // Validate the complete row count before any read. Leave headroom for
    // the additional observations introduced by cuts and freeze frames.
    guard !data.isEmpty, data.count.isMultiple(of: Self.rowSize),
          data.count / Self.rowSize <= Self.sampleLimit * 2 else {
      throw invalid("Invalid tracking data size")
    }
    var result: [Sample] = []
    result.reserveCapacity(data.count / Self.rowSize)
    try data.withUnsafeBytes { bytes in
      func value(_ offset: Int) -> Double {
        let bits = bytes.loadUnaligned(fromByteOffset: offset, as: UInt64.self)
        return Double(bitPattern: UInt64(littleEndian: bits))
      }
      for start in stride(from: 0, to: bytes.count, by: Self.rowSize) {
        let time = value(start)
        guard time.isFinite, time >= 0, time > (result.last?.time ?? -1) else {
          throw invalid("Invalid tracking time")
        }
        let x = value(start + 8), y = value(start + 16)
        let width = value(start + 24), height = value(start + 32)
        if x == -1 && y == 0 && width == 0 && height == 0 {
          result.append(Sample(time: time, rect: nil))
          continue
        }
        guard x >= 0, y >= 0, width > 0, height > 0, x + width <= 1, y + height <= 1 else {
          throw invalid("Invalid tracking rectangle")
        }
        result.append(Sample(time: time, rect: CGRect(x: x, y: y, width: width, height: height)))
      }
    }
    self.init(result)
  }

  func encode(to encoder: Encoder) throws {
    var values = encoder.container(keyedBy: CodingKeys.self)
    var data = Data(capacity: samples.count * Self.rowSize)
    func append(_ value: Double) {
      withUnsafeBytes(of: value.bitPattern.littleEndian) { data.append(contentsOf: $0) }
    }
    for sample in samples {
      append(sample.time)
      let rect = sample.rect ?? CGRect(x: -1, y: 0, width: 0, height: 0)
      append(Double(rect.origin.x))
      append(Double(rect.origin.y))
      append(Double(rect.size.width))
      append(Double(rect.size.height))
    }
    try values.encode(data, forKey: .samplesV1)
  }

  /// Binary search is on the render path, including every paused seek.
  func position(at time: TimeInterval) -> CGRect? {
    guard let first = samples.first, let last = samples.last,
          time >= first.time, time <= last.time else { return nil }
    var low = 0
    var high = samples.count
    while low + 1 < high {
      let middle = (low + high) / 2
      if samples[middle].time <= time { low = middle } else { high = middle }
    }
    let a = samples[low]
    guard let start = a.rect else { return nil }
    guard time > a.time, high < samples.count, let end = samples[high].rect else { return start }
    let fraction = CGFloat((time - a.time) / (samples[high].time - a.time))
    return CGRect(
      x: start.minX + (end.minX - start.minX) * fraction,
      y: start.minY + (end.minY - start.minY) * fraction,
      width: start.width + (end.width - start.width) * fraction,
      height: start.height + (end.height - start.height) * fraction
    ).intersection(Self.unit)
  }

  func firstLoss(in range: Range<TimeInterval>) -> TimeInterval? {
    guard position(at: range.lowerBound) != nil else { return range.lowerBound }
    if let lost = lossTimes.first(where: range.contains) { return lost }
    if let last = samples.last, last.time < range.upperBound - 0.000001 { return last.time }
    return nil
  }

  /// A cut has two adjacent floating-point times. Shifting or scaling them
  /// can round both to exactly the same value. Keep the post-cut sample at
  /// the seam and the preceding sample immediately before it, so neither
  /// the renderer nor a saved project interpolates across the cut.
  private static func afterEdit(_ samples: [Sample]) -> Self {
    var ordered = samples
    var next = TimeInterval.infinity
    for index in samples.indices.reversed() {
      if next <= 0 {
        ordered.removeFirst(index + 1)
        break
      }
      if samples[index].time >= next {
        ordered[index] = Sample(time: next.nextDown, rect: samples[index].rect)
      }
      next = ordered[index].time
    }
    return Self(ordered)
  }

  /// Add exact boundary positions when a clip, trim or rate change falls
  /// between observations. A crop must not interpolate across a hidden cut.
  func mapped(
    from start: TimeInterval, to end: TimeInterval,
    splittingAt boundaries: [TimeInterval] = [],
    time: (TimeInterval) -> TimeInterval
  ) -> Self {
    // Both input sequences are ordered. Preserve each speed boundary
    // exactly once, including when it coincides with an observation.
    var marks = boundaries.filter { $0 > start && $0 < end }[...]
    var mapped = [Sample(time: time(start), rect: position(at: start))]
    func append(_ point: TimeInterval, _ rect: CGRect?) {
      mapped.append(Sample(time: time(point), rect: rect))
    }
    func addBoundaries(before point: TimeInterval) {
      while let mark = marks.first, mark < point {
        append(mark, position(at: mark))
        marks = marks.dropFirst()
      }
    }
    for sample in samples where sample.time > start && sample.time < end {
      addBoundaries(before: sample.time)
      if marks.first == sample.time { marks = marks.dropFirst() }
      append(sample.time, sample.rect)
    }
    // A later extension of the mask has no observations. End the last
    // known position here instead of holding it over unverified frames.
    if let last = samples.last, last.rect != nil, last.time >= start, last.time < end {
      let unknown = time(last.time).nextUp
      if unknown < time(end) { mapped.append(Sample(time: unknown, rect: nil)) }
    }
    addBoundaries(before: end)
    append(end, position(at: end))
    return Self.afterEdit(mapped)
  }

  /// At a cut the two positions on either side are unrelated. Keep the old
  /// position up to the seam, then jump to the first frame after the cut.
  func removing(_ spans: [ClosedRange<TimeInterval>]) -> Self {
    var result: [Sample] = []
    var index = 0
    var offset = 0.0
    for span in spans {
      guard let last = samples.last, span.lowerBound <= last.time else { break }
      let seam = span.lowerBound - offset
      while index < samples.count, samples[index].time < span.lowerBound {
        let sample = samples[index]
        if sample.time - offset < seam.nextDown {
          result.append(Sample(time: sample.time - offset, rect: sample.rect))
        }
        index += 1
      }
      if seam > 0, let last = result.last, last.time < seam.nextDown {
        result.append(Sample(time: seam.nextDown, rect: position(at: span.lowerBound)))
      }
      while index < samples.count, samples[index].time <= span.upperBound { index += 1 }
      offset += span.upperBound - span.lowerBound
      result.append(Sample(time: max(0, seam), rect: position(at: span.upperBound)))
    }
    for sample in samples.dropFirst(index) {
      result.append(Sample(time: sample.time - offset, rect: sample.rect))
    }
    return Self.afterEdit(result)
  }

  func insertingHold(at time: TimeInterval, duration: TimeInterval, reference: TimeInterval) -> Self {
    guard let first = samples.first, let last = samples.last, time <= last.time else { return self }
    if time < first.time, reference < first.time {
      return Self.afterEdit(samples.map { Sample(time: $0.time + duration, rect: $0.rect) })
    }
    let held = position(at: reference)
    var result = Array(samples.prefix { $0.time < time })
    result.append(Sample(time: time, rect: held))
    result.append(Sample(time: time + duration, rect: held))
    for sample in samples where sample.time > time {
      result.append(Sample(time: sample.time + duration, rect: sample.rect))
    }
    return Self.afterEdit(result)
  }
}
