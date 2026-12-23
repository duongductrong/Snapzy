//
//  VideoEditorAudioWaveformCache.swift
//  Snapzy
//
//  Background AVAssetReader peak extractor and URL-keyed cache for timeline clip waveforms.
//

import AVFoundation
import Combine
import Foundation

@MainActor
final class VideoEditorAudioWaveformCache: ObservableObject {
  private struct Key: Hashable {
    let url: URL
    /// One audio track of the file, or all of them mixed.
    let track: Int?
  }

  @Published private var waveforms: [Key: VideoEditorAudioWaveform] = [:]

  private var inFlightTokens: [Key: VideoEditorLoadingToken] = [:]
  private var isClosed = false

  /// Explicit and nonisolated: avoids macOS 13-15 swift_task_deinitOnExecutor abort (#668).
  nonisolated deinit {}

  func waveform(for url: URL, track: Int? = nil) -> VideoEditorAudioWaveform? {
    waveforms[Key(url: url, track: track)]
  }

  /// Decode and cache a downsampled waveform for `url` unless already cached or in progress.
  func ensureLoaded(for url: URL, track: Int? = nil) {
    guard !isClosed else { return }
    let key = Key(url: url, track: track)
    guard waveforms[key] == nil, inFlightTokens[key] == nil else { return }
    let token = VideoEditorLoadingToken()
    inFlightTokens[key] = token

    Task { [weak self] in
      let extracted = await Self.extractWaveform(for: url, track: track, token: token)
      guard let self else { return }
      // Respect cache invalidation & prevent ABA stale writes if `forget(url:)` + reload raced.
      guard inFlightTokens[key] === token else { return }
      waveforms[key] = extracted
      inFlightTokens[key] = nil
    }
  }

  func forget(url: URL) {
    waveforms = waveforms.filter { $0.key.url != url }
    for (key, token) in inFlightTokens where key.url == url { token.cancel() }
    inFlightTokens = inFlightTokens.filter { $0.key.url != url }
  }

  func clearAll() {
    waveforms.removeAll()
    inFlightTokens.values.forEach { $0.cancel() }
    inFlightTokens.removeAll()
  }

  /// The editor is closing: stop decoding and start nothing new.
  func close() {
    isClosed = true
    inFlightTokens.values.forEach { $0.cancel() }
    inFlightTokens.removeAll()
  }

  // MARK: - Extraction

  private nonisolated static let sampleRate: Double = 8000

  nonisolated static func extractWaveform(
    for url: URL,
    track: Int? = nil,
    token: VideoEditorLoadingToken = VideoEditorLoadingToken()
  ) async -> VideoEditorAudioWaveform {
    let asset = AVURLAsset(url: url)
    guard let duration = try? await asset.load(.duration) else { return .empty }
    let rawSeconds = CMTimeGetSeconds(duration)
    guard rawSeconds.isFinite, rawSeconds > 0 else { return .empty }
    let seconds = min(rawSeconds, VideoEditorAudioWaveform.maxSupportedDuration)

    guard var audioTracks = try? await asset.loadTracks(withMediaType: .audio) else { return .empty }
    if let track {
      audioTracks = audioTracks.indices.contains(track) ? [audioTracks[track]] : []
    }
    guard !audioTracks.isEmpty else { return .empty }

    let targetBuckets = VideoEditorAudioWaveform.recommendedBucketCount(for: seconds)
    return await withCheckedContinuation { continuation in
      DispatchQueue.global(qos: .utility).async {
        autoreleasepool {
          let result = Self.readPeaksSync(
            asset: asset,
            audioTracks: audioTracks,
            duration: seconds,
            bucketCount: targetBuckets,
            token: token
          )
          continuation.resume(returning: result)
        }
      }
    }
  }

  private nonisolated static let pcmOutputSettings: [String: Any] = [
    AVFormatIDKey: kAudioFormatLinearPCM,
    AVLinearPCMBitDepthKey: 32,
    AVLinearPCMIsFloatKey: true,
    AVLinearPCMIsBigEndianKey: false,
    AVLinearPCMIsNonInterleaved: false,
    AVNumberOfChannelsKey: 1,
    AVSampleRateKey: sampleRate,
  ]

  private nonisolated static func readPeaksSync(
    asset: AVAsset,
    audioTracks: [AVAssetTrack],
    duration: TimeInterval,
    bucketCount: Int,
    token: VideoEditorLoadingToken
  ) -> VideoEditorAudioWaveform {
    guard !token.isCancelled, let reader = try? AVAssetReader(asset: asset) else { return .empty }

    let output = AVAssetReaderAudioMixOutput(audioTracks: audioTracks, audioSettings: pcmOutputSettings)
    output.alwaysCopiesSampleData = false
    guard reader.canAdd(output) else { return .empty }
    reader.add(output)
    guard reader.startReading() else { return .empty }

    let clampedDuration = duration.isFinite && duration > 0
      ? min(duration, VideoEditorAudioWaveform.maxSupportedDuration)
      : 0
    let scaledSamples = min(clampedDuration * sampleRate, Double(Int.max / 2048))
    let expectedTotalSamples = max(1, Int(scaledSamples.rounded()))
    var bucketPeaks = [Float](repeating: 0, count: bucketCount)
    var sampleCursor = 0
    var globalPeak: Float = 0
    var scratchSamples: [Float] = []

    // One pool per buffer: a long file otherwise keeps every decoded buffer until the end.
    while reader.status == .reading, autoreleasepool(invoking: {
      guard !token.isCancelled, let sampleBuffer = output.copyNextSampleBuffer() else { return false }
      guard let blockBuffer = CMSampleBufferGetDataBuffer(sampleBuffer) else { return true }
      let byteLength = CMBlockBufferGetDataLength(blockBuffer)
      let floatCount = byteLength / MemoryLayout<Float>.size
      guard floatCount > 0 else { return true }

      if scratchSamples.count < floatCount {
        scratchSamples = [Float](repeating: 0, count: max(floatCount, 4096))
      }
      let copyByteCount = floatCount * MemoryLayout<Float>.size
      let copyStatus = scratchSamples.withUnsafeMutableBytes { rawBuffer -> OSStatus in
        guard let baseAddress = rawBuffer.baseAddress else {
          return kCMBlockBufferBadPointerParameterErr
        }
        return CMBlockBufferCopyDataBytes(
          blockBuffer,
          atOffset: 0,
          dataLength: copyByteCount,
          destination: baseAddress
        )
      }
      guard copyStatus == kCMBlockBufferNoErr else { return true }

      for i in 0 ..< floatCount {
        let magnitude = abs(scratchSamples[i])
        if magnitude.isFinite {
          let clampedCursor = min(sampleCursor, expectedTotalSamples)
          let bucketIdx = min(bucketCount - 1, (clampedCursor * bucketCount) / expectedTotalSamples)
          if magnitude > bucketPeaks[bucketIdx] {
            bucketPeaks[bucketIdx] = magnitude
          }
          if magnitude > globalPeak {
            globalPeak = magnitude
          }
        }
        sampleCursor &+= 1
      }
      return true
    }) {}

    if token.isCancelled {
      reader.cancelReading()
      return .empty
    }
    guard sampleCursor > 0, globalPeak > VideoEditorAudioWaveform.silenceFloor else { return .empty }

    let normalized = bucketPeaks.map { VideoEditorAudioWaveform.shapePeak($0, globalPeak: globalPeak) }
    return VideoEditorAudioWaveform(samples: normalized, duration: max(duration, clampedDuration))
  }
}
