//
//  VideoEditorObjectTracker.swift
//  Snapzy
//

import AVFoundation
import Vision

/// One short-lived, off-main analysis per user request. Read the original
/// clip, never the filtered AVPlayer output. No video frames leave the Mac.
actor VideoEditorObjectTracker {
  private typealias Sample = VideoEditorMaskMotion.Sample
  enum Failure: Error { case noVideo, invalidSelection }

  private var generator: AVAssetImageGenerator?
  private var sourceURL: URL?

  /// Track outwards in each direction from the frame where the user drew
  /// the rectangle. Only the current frame and the anchor stay in memory.
  func track(
    mask: VideoEditorPrivacyMask, at playhead: TimeInterval,
    timeline: [TimelineSequence.Placement], primaryURL: URL,
    progress: @MainActor @Sendable (Double) -> Void
  ) async throws -> VideoEditorMaskMotion {
    try Task.checkCancellation()
    let start = mask.startTime
    let end = mask.endTime
    guard start.isFinite, end.isFinite, end > start,
          let first = timeline.first(where: { $0.activeEnd > start && $0.activeStart < end })
    else { throw Failure.noVideo }

    let anchor = mask.contains(playhead) && TimelineSequence.activePlacement(at: playhead, in: timeline) != nil
      ? playhead : max(start, first.activeStart)
    let seed = try await frame(at: anchor, timeline: timeline, primaryURL: primaryURL)
    guard mask.rect.width * CGFloat(seed.width) >= 4, mask.rect.height * CGFloat(seed.height) >= 4,
          VideoEditorMaskMotion.unit.contains(mask.rect) else { throw Failure.invalidSelection }

    let step = max(1.0 / 30, mask.duration / Double(VideoEditorMaskMotion.sampleLimit - 4))
    // Preserve the original rectangle as a minimum, even if Vision gradually
    // shrinks its box to the high-contrast parts of a label.
    let reference = mask.rect
    let initial = Self.padded(reference, minimum: reference.size, image: seed)
    var before: [Sample] = []
    var after: [Sample] = []
    var reported = 0.0

    for direction in [1.0, -1.0] {
      let limit = direction > 0 ? end : start
      guard abs(limit - anchor) > 0.000001 else { continue }
      let handler = VNSequenceRequestHandler()
      let request = VNTrackObjectRequest(
        detectedObjectObservation: VNDetectedObjectObservation(boundingBox: Self.flip(reference))
      )
      request.trackingLevel = .accurate
      _ = try Self.observe(seed, request: request, handler: handler)
      var previous = reference
      let count = max(1, Int(ceil(abs(limit - anchor) / step - 1e-8)))
      for index in 1...count {
        try Task.checkCancellation()
        let time = index == count ? limit : anchor + direction * step * Double(index)
        // The mask's end is exclusive. Read just inside it, including the
        // final sample of a video whose duration equals the mask's end.
        let query = min(time, max(start, end - 1.0 / 6000))
        let sample: CGRect?
        do {
          let image = try await frame(at: query, timeline: timeline, primaryURL: primaryURL)
          try Task.checkCancellation()
          request.isLastFrame = index == count
          let found = try Self.observe(image, request: request, handler: handler)
          if let found, Self.plausible(found, after: previous) {
            previous = found
            sample = Self.padded(found, minimum: reference.size, image: image)
          } else {
            sample = nil
          }
        } catch {
          try Task.checkCancellation()
          sample = nil
        }
        let key = Sample(time: time, rect: sample)
        if direction > 0 { after.append(key) } else { before.append(key) }
        // A gap, cut or uncertain observation must not silently reveal the
        // subject. Stop this pass and mark the unverified remainder.
        guard sample != nil else { break }
        let fraction = (abs(time - anchor) + (direction < 0 ? end - anchor : 0)) / mask.duration
        if fraction >= reported + 0.01 {
          reported = fraction
          await progress(min(fraction, 1))
        }
      }
    }
    try Task.checkCancellation()
    await progress(1)
    try Task.checkCancellation()
    return VideoEditorMaskMotion(before.reversed() + [Sample(time: anchor, rect: initial)] + after)
  }

  private func frame(
    at time: TimeInterval, timeline: [TimelineSequence.Placement], primaryURL: URL
  ) async throws -> CGImage {
    guard let placement = TimelineSequence.activePlacement(at: time, in: timeline) else { throw Failure.noVideo }
    let url = placement.clip.url ?? primaryURL
    guard url.isFileURL else { throw Failure.noVideo }
    // A matching position in an unrelated file is not evidence of a
    // match. A new clip can have its own mask and seed.
    if let sourceURL, sourceURL != url { throw Failure.noVideo }
    if generator == nil {
      let reader = AVAssetImageGenerator(asset: AVURLAsset(url: url))
      reader.appliesPreferredTrackTransform = true
      reader.maximumSize = CGSize(width: 960, height: 960)
      reader.requestedTimeToleranceBefore = .zero
      reader.requestedTimeToleranceAfter = .zero
      generator = reader
      sourceURL = url
    }
    guard let generator else { throw Failure.noVideo }
    let sampleTime = placement.clip.freezeFrame?.sampleTime
      ?? CMTime(seconds: placement.sourceTime(at: time), preferredTimescale: 60_000)
    return try await generator.image(at: sampleTime).image
  }

  /// Vision and the editor have opposite vertical origins.
  private static func flip(_ rect: CGRect) -> CGRect {
    CGRect(x: rect.minX, y: 1 - rect.maxY, width: rect.width, height: rect.height)
  }

  private static func observe(
    _ image: CGImage, request: VNTrackObjectRequest, handler: VNSequenceRequestHandler
  ) throws -> CGRect? {
    try autoreleasepool {
      try handler.perform([request], on: image)
      guard let match = request.results?.first as? VNDetectedObjectObservation,
            match.confidence >= 0.5 else { return nil }
      request.inputObservation = match
      return flip(match.boundingBox)
    }
  }

  /// Reject jumps to a different object and abrupt scale changes, even if
  /// the tracker reported a confident match across a scene boundary.
  private static func plausible(_ rect: CGRect, after previous: CGRect) -> Bool {
    rect.intersects(VideoEditorMaskMotion.unit)
      && (0.5...2).contains(rect.width / previous.width)
      && (0.5...2).contains(rect.height / previous.height)
      && abs(rect.midX - previous.midX) < max(0.045, previous.width * 0.8)
      && abs(rect.midY - previous.midY) < max(0.045, previous.height * 0.8)
  }

  private static func padded(_ rect: CGRect, minimum: CGSize, image: CGImage) -> CGRect {
    let width = max(rect.width, minimum.width)
    let height = max(rect.height, minimum.height)
    return CGRect(x: rect.midX - width / 2, y: rect.midY - height / 2, width: width, height: height)
      .insetBy(dx: -max(7 / CGFloat(image.width), width * 0.08),
               dy: -max(7 / CGFloat(image.height), height * 0.08))
      .intersection(VideoEditorMaskMotion.unit)
  }
}
