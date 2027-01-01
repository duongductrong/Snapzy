//
//  ScrollingCaptureFrameRing.swift
//  Snapzy
//
//  Bounded frame history shared by scrolling capture preview and commit lanes.
//

import CoreGraphics
import Foundation

enum ScrollingCaptureCommitFrameSource {
  case stream
  case stillFallback
}

struct ScrollingCaptureFrame {
  let sequenceNumber: Int
  let image: CGImage
  let capturedAt: TimeInterval
  let motionScore: Double?

  var pixelWidth: Int { image.width }
  var pixelHeight: Int { image.height }
  var estimatedByteCount: Int { max(0, image.width * image.height * 4) }
}

final class ScrollingCaptureFrameRing {
  /// Explicit nonisolated deinit avoids back-deployed main-actor executor abort on macOS 13–15 (#668).
  nonisolated deinit {}

  /// Bounded memory ceiling (96 MB holds 5–7 Retina frames on large selections
  /// and up to full `capacity` on standard viewports).
  static let defaultMaxBytes = 96 * 1024 * 1024
  /// Maximum history span preserved by temporal bridge thinning before older
  /// idle frames are evicted FIFO.
  static let maxRetainedBridgeSpan: TimeInterval = 2.5

  private let capacity: Int
  private let maxBytes: Int
  private(set) var frames: [ScrollingCaptureFrame] = []
  private(set) var estimatedBytes = 0
  private(set) var lastCommittedSequenceNumber: Int?
  private(set) var anchorCapturedAt: TimeInterval?
  private var evictableBeforeTimestamp: TimeInterval?
  private var evictableBeforeSequenceNumber: Int?

  init(capacity: Int = 8, maxBytes: Int = ScrollingCaptureFrameRing.defaultMaxBytes) {
    self.capacity = max(1, capacity)
    self.maxBytes = max(1, maxBytes)
  }

  var latest: ScrollingCaptureFrame? {
    frames.last
  }

  @discardableResult
  func append(_ frame: ScrollingCaptureFrame) -> ScrollingCaptureFrame {
    frames.append(frame)
    estimatedBytes += frame.estimatedByteCount
    evictIfNeeded()
    return frame
  }

  func frame(sequenceNumber: Int) -> ScrollingCaptureFrame? {
    frames.last { $0.sequenceNumber == sequenceNumber }
  }

  func latestFrame(after sequenceNumber: Int?) -> ScrollingCaptureFrame? {
    guard let sequenceNumber else { return latest }
    return frames.last { $0.sequenceNumber > sequenceNumber }
  }

  func latestFrame(
    capturedAfter timestamp: TimeInterval,
    afterSequenceNumber sequenceNumber: Int?
  ) -> ScrollingCaptureFrame? {
    frames.last { frame in
      frame.capturedAt > timestamp
        && (sequenceNumber.map { frame.sequenceNumber > $0 } ?? true)
    }
  }

  func candidateMetadata(
    afterSequenceNumber sequenceNumber: Int? = nil,
    capturedAfter timestamp: TimeInterval = 0
  ) -> [ScrollingCaptureFrameCandidateMetadata] {
    frames.compactMap { frame in
      if let sequenceNumber, frame.sequenceNumber <= sequenceNumber {
        return nil
      }
      if frame.capturedAt <= timestamp {
        return nil
      }
      return ScrollingCaptureFrameCandidateMetadata(
        sequenceNumber: frame.sequenceNumber,
        capturedAt: frame.capturedAt
      )
    }
  }

  func markAnchor(capturedAt: TimeInterval, sequenceNumber: Int?) {
    if let existing = anchorCapturedAt {
      anchorCapturedAt = max(existing, capturedAt)
    } else {
      anchorCapturedAt = capturedAt
    }
    advanceEvictionFloor(capturedAt: capturedAt, sequenceNumber: sequenceNumber)
    markCommitted(sequenceNumber: sequenceNumber)
  }

  /// Marks frames at or before `capturedAt` / `sequenceNumber` as obsolete for
  /// bridge-preserving thinning (for example pre-scroll idle frames or frames
  /// proven stationary against the current anchor) without changing
  /// `lastCommittedSequenceNumber`.
  func advanceEvictionFloor(capturedAt: TimeInterval?, sequenceNumber: Int? = nil) {
    if let capturedAt {
      if let existing = evictableBeforeTimestamp {
        evictableBeforeTimestamp = max(existing, capturedAt)
      } else {
        evictableBeforeTimestamp = capturedAt
      }
    }
    if let sequenceNumber {
      if let existing = evictableBeforeSequenceNumber {
        evictableBeforeSequenceNumber = max(existing, sequenceNumber)
      } else {
        evictableBeforeSequenceNumber = sequenceNumber
      }
    }
  }

  func markCommitted(sequenceNumber: Int?) {
    guard let sequenceNumber else { return }
    lastCommittedSequenceNumber = max(lastCommittedSequenceNumber ?? sequenceNumber, sequenceNumber)
    advanceEvictionFloor(capturedAt: nil, sequenceNumber: sequenceNumber)
  }

  func reset() {
    frames.removeAll()
    estimatedBytes = 0
    lastCommittedSequenceNumber = nil
    anchorCapturedAt = nil
    evictableBeforeTimestamp = nil
    evictableBeforeSequenceNumber = nil
  }

  private func evictIfNeeded() {
    // Always preserve at least two newest frames when byte budget is tight so
    // bridge selection / stability checks remain functional on large displays.
    let minimumRetained = min(2, capacity)
    while frames.count > capacity || (frames.count > minimumRetained && estimatedBytes > maxBytes) {
      let removeIndex = evictionIndex()
      let removed = frames.remove(at: removeIndex)
      estimatedBytes = max(0, estimatedBytes - removed.estimatedByteCount)
    }
  }

  /// Chooses which frame to evict when the ring hits its frame or byte ceiling:
  /// 1. Already-committed, pre-anchor, stationary, or pre-scroll idle frames (oldest first).
  /// 2. Frames older than `maxRetainedBridgeSpan` behind the newest frame (oldest first).
  /// 3. When an active anchor exists and >=3 post-floor uncommitted frames remain, thin the
  ///    densest interior frame so chronological bridge frames survive long stitches
  ///    or fast Retina flicks instead of keeping only the last ~150 ms.
  /// 4. Otherwise fall back to strict FIFO (oldest first).
  private func evictionIndex() -> Int {
    guard frames.count > 1 else { return 0 }

    if let committedSeq = lastCommittedSequenceNumber, frames[0].sequenceNumber <= committedSeq {
      return 0
    }
    if let floorSeq = evictableBeforeSequenceNumber, frames[0].sequenceNumber <= floorSeq {
      return 0
    }
    if let floorTime = evictableBeforeTimestamp, frames[0].capturedAt <= floorTime {
      return 0
    }
    if let newest = frames.last, newest.capturedAt - frames[0].capturedAt > Self.maxRetainedBridgeSpan {
      return 0
    }

    guard lastCommittedSequenceNumber != nil || anchorCapturedAt != nil, frames.count >= 3 else {
      return 0
    }

    var bestIndex = 1
    var smallestNeighborSpan = TimeInterval.greatestFiniteMagnitude
    var idx = 1
    while idx < frames.count - 1 {
      let span = frames[idx + 1].capturedAt - frames[idx - 1].capturedAt
      if span < smallestNeighborSpan {
        smallestNeighborSpan = span
        bestIndex = idx
      }
      idx += 1
    }
    return bestIndex
  }
}

/// Samples the whole viewport so freshly delivered animation frames are not
/// mistaken for a settled page. Re-observing an unchanged frame is intentional:
/// ScreenCaptureKit can stop publishing when the desktop is idle.
nonisolated struct ScrollingCaptureFrameStability: Sendable {
  private var previousPixels: [UInt8]?
  private var lastChangedAt: TimeInterval?
  static let quietInterval: TimeInterval = 0.10

  mutating func observe(_ image: CGImage, at time: TimeInterval) -> Bool {
    let size = 64
    var pixels = [UInt8](repeating: 0, count: size * size)
    let drew = pixels.withUnsafeMutableBytes { buffer -> Bool in
      guard let context = CGContext(
        data: buffer.baseAddress,
        width: size,
        height: size,
        bitsPerComponent: 8,
        bytesPerRow: size,
        space: CGColorSpaceCreateDeviceGray(),
        bitmapInfo: CGImageAlphaInfo.none.rawValue
      ) else { return false }
      context.interpolationQuality = .low
      context.draw(image, in: CGRect(x: 0, y: 0, width: size, height: size))
      return true
    }
    guard drew else { return false }
    if let previousPixels {
      let difference = zip(pixels, previousPixels).reduce(0) { $0 + abs(Int($1.0) - Int($1.1)) }
      if Double(difference) / Double(pixels.count) > 0.5 {
        lastChangedAt = time
      }
    } else {
      lastChangedAt = time
    }
    previousPixels = pixels
    return time - (lastChangedAt ?? time) >= Self.quietInterval
  }
}
