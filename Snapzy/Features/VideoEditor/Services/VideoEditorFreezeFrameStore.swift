//
//  VideoEditorFreezeFrameStore.swift
//  Snapzy
//

import AVFoundation

/// Build a silent, one-sample asset in memory. The same asset supplies the
/// player, the speed preview and the export composition. No sidecar to move
/// when a project is saved, and no re-encoding when the duration changes.
@MainActor
final class VideoEditorFreezeFrameStore {
  private struct Media {
    let trackID: CMPersistentTrackID
    let timescale: CMTimeScale
    let range: CMTimeRange
    let transform: CGAffineTransform
  }

  private struct Key: Hashable {
    let url: URL
    let frame: VideoEditorFreezeFrame
    let duration: TimeInterval
  }

  private var media: [UUID: Media] = [:]
  private var stills: [Key: AVComposition] = [:]

  nonisolated deinit {}

  private func load(from asset: AVAsset) async throws -> Media {
    guard let track = try await asset.loadTracks(withMediaType: .video).first else {
      throw CocoaError(.fileReadCorruptFile)
    }
    let (timescale, range, transform) = try await track.load(.naturalTimeScale, .timeRange, .preferredTransform)
    guard timescale > 0, range.duration > .zero else { throw CocoaError(.fileReadCorruptFile) }
    return Media(trackID: track.trackID, timescale: timescale, range: range, transform: transform)
  }

  func restore(_ clip: TimelineClip, from asset: AVAsset) async throws {
    guard let frame = clip.freezeFrame, frame.isValid else { throw CocoaError(.fileReadCorruptFile) }
    guard let url = (asset as? AVURLAsset)?.url else { throw CocoaError(.fileReadCorruptFile) }
    media[frame.id] = try await load(from: asset)
    guard composition(for: clip, url: url) != nil else { throw CocoaError(.fileReadCorruptFile) }
  }

  func makeStill(
    in clip: TimelineClip, from asset: AVAsset, at sourceTime: TimeInterval, duration: TimeInterval
  ) async throws -> TimelineClip {
    guard let url = (asset as? AVURLAsset)?.url, url.isFileURL,
          (0...TimelineClip.maxDurationSeconds).contains(sourceTime),
          (TimelineClip.minDuration...TimelineClip.maxDurationSeconds).contains(duration)
    else { throw CocoaError(.fileReadCorruptFile) }
    let loaded = try await load(from: asset)
    let generator = AVAssetImageGenerator(asset: asset)
    generator.maximumSize = CGSize(width: 64, height: 64)
    generator.requestedTimeToleranceBefore = .zero
    generator.requestedTimeToleranceAfter = .zero
    let tick = CMTime(value: 1, timescale: loaded.timescale)
    let scale = max(loaded.timescale, 60_000)
    let requested = CMTime(value: Int64((sourceTime * Double(scale)).rounded()), timescale: scale)
    let time = max(loaded.range.start, min(requested, loaded.range.end - tick))
    let (_, actualTime) = try await generator.image(at: time)
    let frame = VideoEditorFreezeFrame(
      id: UUID(), sampleValue: actualTime.value, sampleScale: actualTime.timescale,
      mediaDuration: clip.sourceDuration
    )
    media[frame.id] = loaded
    let still = TimelineClip(source: clip.source, sourceDuration: duration, freezeFrame: frame)
    guard frame.isValid, composition(for: still, url: url) != nil else { throw CocoaError(.fileReadCorruptFile) }
    return still
  }

  /// Resolve the URL on each request. Saving or renaming a .snapzy package
  /// can move the backing media while the project is still open.
  func composition(for clip: TimelineClip, url: URL) -> AVComposition? {
    guard let frame = clip.freezeFrame, frame.isValid,
          let loaded = media[frame.id] else { return nil }
    let key = Key(url: url, frame: frame, duration: clip.sourceDuration)
    if let existing = stills[key] { return existing }

    let composition = AVMutableComposition()
    let start = frame.sampleTime
    let tick = CMTime(value: 1, timescale: loaded.timescale)
    guard loaded.range.containsTime(start),
          let track = composition.addMutableTrack(
            withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid
          ) else { return nil }
    track.preferredTransform = loaded.transform
    track.naturalTimeScale = loaded.timescale
    let segment = AVCompositionTrackSegment(
      url: url, trackID: loaded.trackID,
      sourceTimeRange: CMTimeRange(start: start, duration: tick),
      targetTimeRange: CMTimeRange(
        start: .zero, duration: CMTime(seconds: clip.sourceDuration, preferredTimescale: 600)
      )
    )
    do {
      try track.validateSegments([segment])
    } catch {
      return nil
    }
    track.segments = [segment]
    if stills.count >= 24 { stills.removeAll(keepingCapacity: true) }
    stills[key] = composition
    return composition
  }
}
