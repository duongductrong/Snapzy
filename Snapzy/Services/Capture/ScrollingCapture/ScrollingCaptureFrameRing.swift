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
  static let defaultMaxBytes = 64 * 1024 * 1024

  private let capacity: Int
  private let maxBytes: Int
  private(set) var frames: [ScrollingCaptureFrame] = []
  private(set) var estimatedBytes = 0
  private(set) var lastCommittedSequenceNumber: Int?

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

  func markCommitted(sequenceNumber: Int?) {
    guard let sequenceNumber else { return }
    lastCommittedSequenceNumber = max(lastCommittedSequenceNumber ?? sequenceNumber, sequenceNumber)
  }

  func reset() {
    frames.removeAll()
    estimatedBytes = 0
    lastCommittedSequenceNumber = nil
  }

  private func evictIfNeeded() {
    while frames.count > capacity {
      let removed = frames.removeFirst()
      estimatedBytes = max(0, estimatedBytes - removed.estimatedByteCount)
    }
    // Always preserve at least two newest frames when byte budget is tight so
    // bridge selection / stability checks remain functional on large displays.
    let minimumRetained = min(2, capacity)
    while frames.count > minimumRetained, estimatedBytes > maxBytes {
      let removed = frames.removeFirst()
      estimatedBytes = max(0, estimatedBytes - removed.estimatedByteCount)
    }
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
