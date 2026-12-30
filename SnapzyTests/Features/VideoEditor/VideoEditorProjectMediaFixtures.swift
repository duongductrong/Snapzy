//
//  VideoEditorProjectMediaFixtures.swift
//  SnapzyTests
//
//  Small real-media builders (silent video, sine-tone audio, video with an audio track)
//  for `.snapzy` project package tests.
//

import AVFoundation
import CoreMedia
import XCTest

enum VideoEditorProjectMediaFixtures {
  /// H.264 `.mov` with a single video track and no audio.
  static func makeVideo(
    in directory: URL, name: String, seconds: Double, striped: Bool = false
  ) async throws -> URL {
    let url = directory.appendingPathComponent(name)
    try? FileManager.default.removeItem(at: url)
    let width = 320
    let height = 180
    let fps: Int32 = 30
    let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
    let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
      AVVideoCodecKey: AVVideoCodecType.h264,
      AVVideoWidthKey: width,
      AVVideoHeightKey: height,
    ])
    input.expectsMediaDataInRealTime = false
    let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
      kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
      kCVPixelBufferWidthKey as String: width,
      kCVPixelBufferHeightKey as String: height,
    ])
    writer.add(input)
    guard writer.startWriting() else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
    writer.startSession(atSourceTime: .zero)

    let totalFrames = max(6, Int(seconds * Double(fps)))
    let queue = DispatchQueue(label: "snapzy.tests.project-fixture.\(UUID().uuidString)")
    await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
      var frame = 0
      input.requestMediaDataWhenReady(on: queue) {
        while input.isReadyForMoreMediaData, frame < totalFrames {
          var buffer: CVPixelBuffer?
          CVPixelBufferCreate(kCFAllocatorDefault, width, height, kCVPixelFormatType_32BGRA, nil, &buffer)
          if let buffer {
            CVPixelBufferLockBaseAddress(buffer, [])
            if let base = CVPixelBufferGetBaseAddress(buffer) {
              if striped {
                let stride = CVPixelBufferGetBytesPerRow(buffer)
                for y in 0..<height {
                  let row = base.advanced(by: y * stride).assumingMemoryBound(to: UInt32.self)
                  for x in 0..<width {
                    let level: UInt32 = (x / 4).isMultiple(of: 2) ? 24 : 232
                    row[x] = 0xFF000000 | (level * 0x010101)
                  }
                }
              } else {
                memset(base, Int32(40 + (frame * 3) % 150), CVPixelBufferGetDataSize(buffer))
              }
            }
            CVPixelBufferUnlockBaseAddress(buffer, [])
            adaptor.append(buffer, withPresentationTime: CMTime(value: CMTimeValue(frame), timescale: fps))
          }
          frame += 1
        }
        if frame >= totalFrames {
          input.markAsFinished()
          continuation.resume()
        }
      }
    }
    await writer.finishWriting()
    if let error = writer.error { throw error }
    return url
  }

  /// Mono 440 Hz `.caf` tone.
  static func makeAudio(in directory: URL, name: String, seconds: Double) throws -> URL {
    let url = directory.appendingPathComponent(name)
    try? FileManager.default.removeItem(at: url)
    let sampleRate: Double = 44100
    let frameCount = AVAudioFrameCount(max(1, Int(seconds * sampleRate)))
    let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1))
    let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frameCount))
    buffer.frameLength = frameCount
    if let channel = buffer.floatChannelData?[0] {
      for i in 0 ..< Int(frameCount) {
        channel[i] = sin(2 * .pi * 440 * Float(i) / Float(sampleRate)) * 0.25
      }
    }
    try AVAudioFile(forWriting: url, settings: format.settings).write(from: buffer)
    return url
  }

  /// `.mov` carrying both a video track and an audio track (for detach-audio flows).
  static func makeVideoWithAudio(in directory: URL, name: String, seconds: Double) async throws -> URL {
    let videoURL = try await makeVideo(in: directory, name: "v_\(UUID().uuidString).mov", seconds: seconds)
    let audioURL = try makeAudio(in: directory, name: "a_\(UUID().uuidString).caf", seconds: seconds)
    defer {
      try? FileManager.default.removeItem(at: videoURL)
      try? FileManager.default.removeItem(at: audioURL)
    }
    let videoAsset = AVURLAsset(url: videoURL)
    let audioAsset = AVURLAsset(url: audioURL)
    let videoDuration = try await videoAsset.load(.duration)
    let audioDuration = try await audioAsset.load(.duration)
    let videoTracks = try await videoAsset.loadTracks(withMediaType: .video)
    let audioTracks = try await audioAsset.loadTracks(withMediaType: .audio)
    let videoTrack = try XCTUnwrap(videoTracks.first)
    let audioTrack = try XCTUnwrap(audioTracks.first)

    let composition = AVMutableComposition()
    let compVideo = try XCTUnwrap(composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid))
    let compAudio = try XCTUnwrap(composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid))
    try compVideo.insertTimeRange(CMTimeRange(start: .zero, duration: videoDuration), of: videoTrack, at: .zero)
    try compAudio.insertTimeRange(
      CMTimeRange(start: .zero, duration: CMTimeMinimum(videoDuration, audioDuration)),
      of: audioTrack,
      at: .zero
    )

    let outputURL = directory.appendingPathComponent(name)
    try? FileManager.default.removeItem(at: outputURL)
    let exporter = try XCTUnwrap(AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetHighestQuality))
    exporter.outputURL = outputURL
    exporter.outputFileType = .mov
    await exporter.export()
    if let error = exporter.error { throw error }
    return outputURL
  }
}
