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
    in directory: URL, name: String, seconds: Double, striped: Bool = false, alternating: Bool = false,
    movingPatchFrames: Int? = nil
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
              if let movingPatchFrames {
                // An asymmetric textured region on a flat background. Its
                // centre moves right by three pixels per frame, then vanishes.
                memset(base, 198, CVPixelBufferGetDataSize(buffer))
                if frame < movingPatchFrames {
                  let stride = CVPixelBufferGetBytesPerRow(buffer)
                  let offset = min(width - 84, 20 + 3 * frame)
                  for y in 0..<48 {
                    let row = base.advanced(by: (y + 55) * stride).assumingMemoryBound(to: UInt32.self)
                    for x in 0..<84 {
                      let bar = (20...38).contains(y) && x > 7 && x < 72 && (x / 6).isMultiple(of: 2)
                      let badge = (7...13).contains(y) && (10...43).contains(x)
                      row[x + offset] = bar ? 0xFFF5FAFF : badge ? 0xFF32ADFF : 0xFF14284D
                    }
                  }
                }
              } else if striped {
                let stride = CVPixelBufferGetBytesPerRow(buffer)
                for y in 0..<height {
                  let row = base.advanced(by: y * stride).assumingMemoryBound(to: UInt32.self)
                  for x in 0..<width {
                    let level: UInt32 = (x / 4).isMultiple(of: 2) ? 24 : 232
                    row[x] = 0xFF000000 | (level * 0x010101)
                  }
                }
              } else {
                let level = alternating ? (frame.isMultiple(of: 2) ? 36 : 213) : (40 + (frame * 3) % 150)
                memset(base, Int32(level), CVPixelBufferGetDataSize(buffer))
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

  static func measureAudioRMS(from url: URL, rangeSeconds: ClosedRange<Double>) async throws -> Double {
    let asset = AVURLAsset(url: url)
    let audioTracks = try await asset.loadTracks(withMediaType: .audio)
    let track = try XCTUnwrap(audioTracks.first)
    let reader = try AVAssetReader(asset: asset)
    reader.timeRange = CMTimeRange(
      start: CMTime(seconds: rangeSeconds.lowerBound, preferredTimescale: 600),
      duration: CMTime(seconds: rangeSeconds.upperBound - rangeSeconds.lowerBound, preferredTimescale: 600)
    )
    let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
      AVFormatIDKey: kAudioFormatLinearPCM,
      AVLinearPCMBitDepthKey: 32,
      AVLinearPCMIsFloatKey: true,
      AVLinearPCMIsNonInterleaved: false,
    ])
    reader.add(output)
    reader.startReading()
    var sumSquares: Double = 0
    var count = 0
    while let sampleBuffer = output.copyNextSampleBuffer() {
      guard let blockBuffer = CMSampleBufferGetDataBuffer(sampleBuffer) else { continue }
      let byteLength = CMBlockBufferGetDataLength(blockBuffer)
      let floatCount = byteLength / MemoryLayout<Float>.size
      guard floatCount > 0 else { continue }
      var floats = [Float](repeating: 0, count: floatCount)
      let status = floats.withUnsafeMutableBytes { raw -> OSStatus in
        guard let dst = raw.baseAddress else { return -1 }
        return CMBlockBufferCopyDataBytes(
          blockBuffer,
          atOffset: 0,
          dataLength: floatCount * MemoryLayout<Float>.size,
          destination: dst
        )
      }
      guard status == kCMBlockBufferNoErr else { continue }
      for v in floats {
        let d = Double(v)
        sumSquares += d * d
      }
      count += floatCount
    }
    reader.cancelReading()
    guard count > 0 else { return 0 }
    return sqrt(sumSquares / Double(count))
  }
}
