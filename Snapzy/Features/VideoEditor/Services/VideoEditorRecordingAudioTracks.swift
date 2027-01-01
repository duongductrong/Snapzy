//
//  VideoEditorRecordingAudioTracks.swift
//  Snapzy
//
//  Copies each audio track of a recording (system audio, microphone) into its own
//  temporary file. `AVAudioPlayer` and `AVAudioFile` only read the first track of a movie,
//  and skip the silence before a track that starts late, so live preview can't use the
//  recording itself.
//

import AVFoundation
import Foundation

@MainActor
final class VideoEditorRecordingAudioTracks {
  struct Track: Equatable {
    let url: URL
    /// Where the track's audio starts inside the recording.
    let startOffset: TimeInterval
  }

  /// One entry per audio track in recording order. Empty until `prepare` finishes.
  private(set) var tracks: [Track] = []
  private var directory: URL?
  private var task: Task<Void, Never>?
  /// Cancelling `task` alone leaves its session copying the whole recording.
  private var exportSession: AVAssetExportSession?
  private var isDiscarded = false

  /// Explicit and nonisolated: avoids macOS 13-15 swift_task_deinitOnExecutor abort (#668).
  nonisolated deinit {}

  /// Split `asset` once in the background. Later calls do nothing, also after a failure.
  func prepare(asset: AVAsset, onReady: @escaping @MainActor () -> Void) {
    guard task == nil, !isDiscarded else { return }
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("VideoEditorAudio_\(UUID().uuidString)", isDirectory: true)
    self.directory = directory
    task = Task { [weak self] in
      do {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let tracks = try await Self.split(asset, into: directory) { [weak self] session in
          // Closed in the meantime: say so instead of starting a copy nothing could stop.
          guard let self, !isDiscarded else { throw CancellationError() }
          exportSession = session
        }
        self?.exportSession = nil
        guard let self, !Task.isCancelled else {
          try? FileManager.default.removeItem(at: directory)
          return
        }
        self.tracks = tracks
        onReady()
      } catch {
        try? FileManager.default.removeItem(at: directory)
        guard !Task.isCancelled else { return }
        DiagnosticLogger.shared.logError(.editor, error, "Failed to split recording audio for preview")
      }
    }
  }

  /// Stop any work and delete the temporary files.
  func discard() {
    isDiscarded = true
    task?.cancel()
    task = nil
    exportSession?.cancelExport()
    exportSession = nil
    tracks = []
    if let directory {
      try? FileManager.default.removeItem(at: directory)
    }
    directory = nil
  }

  private static func split(
    _ asset: AVAsset,
    into directory: URL,
    willExport: @MainActor (AVAssetExportSession) throws -> Void
  ) async throws -> [Track] {
    var result: [Track] = []
    for (index, source) in try await asset.loadTracks(withMediaType: .audio).enumerated() {
      try Task.checkCancellation()
      var range = try await source.load(.timeRange)
      let sounding = try await source.load(.segments).filter { !$0.isEmpty }
      // Players ignore gaps, so one before the audio becomes `startOffset`. A track with more
      // gaps is re-encoded, which turns them into real silence.
      let isContinuous = sounding.count <= 1
      if isContinuous, let start = sounding.first?.timeMapping.target.start {
        range = CMTimeRange(start: start, end: range.end)
      }
      let composition = AVMutableComposition()
      guard let target = composition.addMutableTrack(
        withMediaType: .audio,
        preferredTrackID: kCMPersistentTrackID_Invalid
      ), let exporter = AVAssetExportSession(
        asset: composition,
        presetName: isContinuous ? AVAssetExportPresetPassthrough : AVAssetExportPresetAppleM4A
      )
      else { throw CocoaError(.fileWriteUnknown) }
      try target.insertTimeRange(range, of: source, at: .zero)

      let url = directory.appendingPathComponent("\(index).\(isContinuous ? "mov" : "m4a")")
      exporter.outputURL = url
      exporter.outputFileType = isContinuous ? .mov : .m4a
      try willExport(exporter)
      await exporter.export()
      guard exporter.status == .completed else {
        throw exporter.error ?? CocoaError(.fileWriteUnknown)
      }
      result.append(Track(url: url, startOffset: CMTimeGetSeconds(range.start)))
    }
    return result
  }
}
