//
//  VideoEditorTrimAndGapPlaybackTests.swift
//  SnapzyTests
//
//  The preview must play what the export writes: footage the user trimmed away is never
//  seen or heard, and only gaps the user made are black.
//

import AVFoundation
@testable import Snapzy
import SwiftUI
import XCTest

@MainActor
final class VideoEditorTrimAndGapPlaybackTests: XCTestCase {
  private var tempDir: URL!

  override func setUpWithError() throws {
    tempDir = FileManager.default.temporaryDirectory
      .appendingPathComponent("snapzy-trim-gap-tests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
  }

  override func tearDownWithError() throws {
    if let tempDir {
      try? FileManager.default.removeItem(at: tempDir)
    }
  }

  // MARK: - Trim

  func testTrimmedRecordingPlaysOnlyItsActiveRange() async throws {
    let state = try await makeState(seconds: 6)
    trim(state, 2, 4)
    XCTAssertFalse(state.usesIndependentAudioPlayback)

    state.seek(to: time(1))
    XCTAssertEqual(now(state), 2, accuracy: 0.02)
    state.seek(to: time(5))
    XCTAssertEqual(now(state), 4, accuracy: 0.02)
    state.scrub(to: time(0.5))
    XCTAssertEqual(now(state), 2, accuracy: 0.02)
    XCTAssertFalse(state.isPlayheadInVideoGap)

    state.play()
    XCTAssertNil(state.audioTailPlaybackTimer)
    try await waitUntil(timeout: 8) { !state.isPlaying }
    XCTAssertFalse(state.isPlaying)
    XCTAssertEqual(now(state), 2, accuracy: 0.02)
  }

  func testTrimmedTwoSourceRecordingIsNotIndependentAudio() async throws {
    let state = try await makeState(seconds: 4, audioTracks: 2)
    XCTAssertEqual(state.audioClips.count, 2)
    trim(state, 1, 3)
    XCTAssertFalse(state.usesIndependentAudioPlayback)
    state.seek(to: time(0.5))
    XCTAssertEqual(now(state), 1, accuracy: 0.02)

    // Cutting a source short is still an audio edit.
    let mic = try XCTUnwrap(state.audioClips.last)
    state.trimAudioClipTrailing(id: mic.id, by: -1.5)
    XCTAssertTrue(state.usesIndependentAudioPlayback)
  }

  func testTrimOnlyExportKeepsThePassthroughPath() async throws {
    let state = try await makeState(seconds: 4)
    trim(state, 1, 3)
    XCTAssertFalse(VideoEditorExporter.needsComposition(VideoEditorExportSnapshot(state: state)))
    let duration = try await exportedDuration(state)
    XCTAssertEqual(duration, 2, accuracy: 0.1)

    let clip = try XCTUnwrap(state.audioClips.first)
    state.moveAudioClip(id: clip.id, to: 0.5)
    XCTAssertTrue(VideoEditorExporter.needsComposition(VideoEditorExportSnapshot(state: state)))
  }

  func testMusicOverTrimmedFootageDoesNotOpenBlackScreen() async throws {
    let state = try await makeState(seconds: 6)
    trim(state, 2, 4)
    let music = try makeTone("music.caf", seconds: 1, frequency: 900)
    _ = await state.addAudioClip(url: music, at: 0.5)
    state.seek(to: time(1))
    XCTAssertEqual(now(state), 2, accuracy: 0.02)
  }

  func testReverseShuttleStopsAtTheTrimmedStart() async throws {
    let state = try await makeState(seconds: 6)
    trim(state, 2, 5)
    state.seek(to: time(2.3))
    state.shuttleReverse()
    try await waitUntil(timeout: 3) { !state.isPlaying }
    XCTAssertFalse(state.isPlaying)
    XCTAssertEqual(now(state), 2, accuracy: 0.02)
  }

  func testReverseShuttleSkipsTrimmedFootageBetweenClips() async throws {
    let state = try await makeState(seconds: 6)
    state.splitClip(atTimeline: 2)
    state.updateClip(id: state.clips[1].id, sourceStart: 4)
    state.seek(to: time(4.1))
    state.shuttleReverse()
    try await waitUntil(timeout: 3) { self.now(state) < 2 }
    state.shuttlePause()
    XCTAssertLessThan(now(state), 2.01)
    XCTAssertGreaterThan(now(state), 1.5)
  }

  func testTrimmingPastAParkedPlayheadDoesNotBlackOutThePreview() async throws {
    let state = try await makeState(seconds: 4)
    state.seek(to: time(0.5))
    trim(state, 1, 4)
    XCTAssertFalse(state.showsBlackScreen(at: 0.5))
    state.splitClip(atTimeline: 2)
    state.moveClipOnTimeline(id: state.clips[1].id, toActiveStart: 3)
    XCTAssertTrue(state.showsBlackScreen(at: 2.5))
  }

  // MARK: - Audio past the video

  func testTextOverTheAudioTailIsExported() async throws {
    let state = try await makeState(seconds: 2)
    let music = try makeTone("music.caf", seconds: 3, frequency: 900)
    _ = await state.addAudioClip(url: music, at: 1)
    XCTAssertNotNil(state.addTextOverlay(text: "HELLO HELLO", at: 2.5, duration: 1.2))
    let url = try await export(state)
    let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
    generator.requestedTimeToleranceBefore = .zero
    generator.requestedTimeToleranceAfter = .zero
    let withText = try brightestPixel(generator.copyCGImage(at: time(3.1), actualTime: nil))
    XCTAssertGreaterThan(withText, 120)
    let withoutText = try brightestPixel(generator.copyCGImage(at: time(2.2), actualTime: nil))
    XCTAssertLessThan(withoutText, 40)
  }

  func testMusicPastTheVideoPlaysAndExportsItsTail() async throws {
    let state = try await makeState(seconds: 3)
    trim(state, 0, 2)
    let music = try makeTone("music.caf", seconds: 2, frequency: 900)
    let added = await state.addAudioClip(url: music, at: 1)
    let clip = try XCTUnwrap(added)
    state.seek(to: time(2.5))
    XCTAssertEqual(now(state), 2.5, accuracy: 0.02)
    let exported = try await exportedDuration(state)
    XCTAssertEqual(exported, 3, accuracy: 0.1)
    XCTAssertEqual(CMTimeGetSeconds(state.effectiveOutputDuration), exported, accuracy: 0.1)

    // Silenced audio adds nothing to the export, so it must not extend the preview.
    state.toggleAudioClipMute(id: clip.id)
    state.seek(to: time(2.5))
    XCTAssertEqual(now(state), 2, accuracy: 0.02)
    let muted = try await exportedDuration(state)
    XCTAssertEqual(muted, 2, accuracy: 0.1)
    XCTAssertEqual(CMTimeGetSeconds(state.effectiveOutputDuration), muted, accuracy: 0.1)
  }

  func testMutedLaneDoesNotExtendThePreview() async throws {
    let state = try await makeState(seconds: 2)
    let music = try makeTone("music.caf", seconds: 2, frequency: 900)
    let added = await state.addAudioClip(url: music, at: 1)
    let clip = try XCTUnwrap(added)
    state.toggleAudioLaneMute(clip.trackIndex)
    state.seek(to: time(2.5))
    XCTAssertEqual(now(state), 2, accuracy: 0.02)
  }

  func testSpeedPreviewPlaysTheAudioTail() async throws {
    let state = try await makeState(seconds: 3)
    let music = try makeTone("music.caf", seconds: 1.5, frequency: 900)
    _ = await state.addAudioClip(url: music, at: 2.5)
    let speed = try XCTUnwrap(state.addSpeed(at: 0.5))
    state.updateSpeed(id: speed, rate: 2)
    try await waitUntil(timeout: 5) { state.isPreviewTransportReadyForImmediateRateChange }
    state.seek(to: time(2.6))
    try await Task.sleep(nanoseconds: 300_000_000)
    state.play()
    try await waitUntil(timeout: 3) { self.now(state) > 3.2 }
    XCTAssertGreaterThan(now(state), 3.2)
    state.pause()
  }

  // MARK: - Gaps

  func testMovingAClipMovesItsRecordingAudioInOneUndoStep() async throws {
    let state = try await makeState(seconds: 4)
    state.seek(to: time(2))
    state.splitAtPlayhead()
    let before = state.audioClips
    let clipsBefore = state.clips
    state.moveClipOnTimeline(id: state.clips[1].id, toActiveStart: 3)
    XCTAssertEqual(state.audioClips.map(\.timelineStart).sorted(), [0, 3])
    XCTAssertEqual(Set(state.audioClips.map(\.trackIndex)), [0])
    let tones = try await exportedTones(state)
    XCTAssertEqual(tones, [0, 1, nil, 2, 3])

    state.undo()
    XCTAssertEqual(state.audioClips, before)
    XCTAssertEqual(state.clips, clipsBefore)
    state.redo()
    XCTAssertEqual(state.audioClips.map(\.timelineStart).sorted(), [0, 3])
  }

  func testMovingAClipWhoseAudioWasNeverCutKeepsItInSync() async throws {
    let state = try await makeState(seconds: 4)
    state.splitClip(atTimeline: 2)
    state.moveClipOnTimeline(id: state.clips[1].id, toActiveStart: 3)
    let tones = try await exportedTones(state)
    XCTAssertEqual(tones, [0, 1, nil, 2, 3])
  }

  func testMovingADetachedClipLeavesItsAudio() async throws {
    let state = try await makeState(seconds: 4)
    state.seek(to: time(2))
    state.splitAtPlayhead()
    let id = state.clips[1].id
    _ = await state.detachAudio(fromClipId: id)
    let before = state.audioClips.map(\.timelineStart)
    state.moveClipOnTimeline(id: id, toActiveStart: 3)
    XCTAssertEqual(state.audioClips.map(\.timelineStart), before)
  }

  func testMovingAClipLeavesMusicInPlace() async throws {
    let state = try await makeState(seconds: 4)
    let music = try makeTone("music.caf", seconds: 1, frequency: 900)
    let added = await state.addAudioClip(url: music, at: 0)
    let clip = try XCTUnwrap(added)
    state.moveClipOnTimeline(id: state.clips[0].id, toActiveStart: 2)
    XCTAssertEqual(state.audioClips.first { $0.id == clip.id }?.timelineStart, 0)
    XCTAssertEqual(state.audioClips.first(where: \.isPrimary)?.timelineStart ?? -1, 2, accuracy: 0.01)
  }

  func testGapDoesNotBringBackTrimmedAudio() async throws {
    let state = try await makeState(seconds: 6)
    state.seek(to: time(3))
    state.splitAtPlayhead()
    state.updateClip(id: state.clips[0].id, sourceStart: 1)
    state.updateClip(id: state.clips[1].id, sourceEnd: 5)
    // The gap opens after both trims; second 0 and second 5 were cut out.
    state.moveClipOnTimeline(id: state.clips[1].id, toActiveStart: 4)
    let tones = try await exportedTones(state)
    XCTAssertEqual(tones, [1, 2, nil, 3, 4])
    XCTAssertEqual(CMTimeGetSeconds(state.effectiveOutputDuration), 5, accuracy: 0.1)
    state.seek(to: time(0.5))
    XCTAssertEqual(now(state), 1, accuracy: 0.02)
    state.seek(to: time(6.5))
    XCTAssertEqual(now(state), 6, accuracy: 0.02)
  }

  func testAGapLeavesOtherTrimsAlone() async throws {
    let state = try await makeState(seconds: 9)
    state.splitClip(atTimeline: 6)
    state.splitClip(atTimeline: 3)
    state.updateClip(id: state.clips[0].id, sourceEnd: 2)
    state.updateClip(id: state.clips[1].id, sourceStart: 4)
    let music = try makeTone("music.caf", seconds: 1, frequency: 1_800)
    state.moveClipOnTimeline(id: state.clips[2].id, toActiveStart: 7)
    _ = await state.addAudioClip(url: music, at: 6)
    XCTAssertNotNil(state.addTextOverlay(text: "HELLO HELLO", at: 6.1, duration: 0.8))

    let snapshot = VideoEditorExportSnapshot(state: state)
    XCTAssertEqual(snapshot.sequenceDuration, 8, accuracy: 0.02)
    XCTAssertEqual(CMTimeGetSeconds(state.effectiveOutputDuration), 8, accuracy: 0.02)
    let url = try await export(state)
    let tones = try await tones(in: url)
    // The music in the gap sounds like second 7; second 8 is above the range `tones` tells apart.
    XCTAssertEqual(tones, [0, 1, 4, 5, 7, 6, 7, nil])
    let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
    generator.requestedTimeToleranceBefore = .zero
    generator.requestedTimeToleranceAfter = .zero
    for second in [1.9, 2.1, 3.9, 5.1] {
      let frame = try centerAndCorner(generator.copyCGImage(at: time(second), actualTime: nil))
      XCTAssertGreaterThan(frame.center, 120, "\(second)")
    }
    let gap = try generator.copyCGImage(at: time(4.5), actualTime: nil)
    XCTAssertLessThan(try centerAndCorner(gap).center, 30)
    XCTAssertGreaterThan(try brightestPixel(gap), 120)

    // The preview jumps the trim and stops at the gap.
    state.seek(to: time(3))
    XCTAssertFalse(state.isPlayheadInVideoGap)
    state.seek(to: time(1.6))
    state.play()
    var sawBlack = false
    var sawTrimmed = false
    try await waitUntil(timeout: 8) {
      let t = self.now(state)
      sawTrimmed = sawTrimmed || (t > 2.1 && t < 3.9)
      sawBlack = sawBlack || (t > 6.2 && t < 6.8 && state.showsBlackScreen(at: t))
      return t > 7.2
    }
    state.pause()
    XCTAssertFalse(sawTrimmed)
    XCTAssertTrue(sawBlack)
    XCTAssertGreaterThan(now(state), 7.2)
  }

  func testGapNextToTrimmedFootagePlaysOnce() async throws {
    let state = try await makeState(seconds: 6)
    state.splitClip(atTimeline: 3)
    // Clip 0 keeps a trimmed tail, clip 1 a trimmed head, with one second of gap between.
    state.updateClip(id: state.clips[0].id, sourceEnd: 2)
    state.moveClipOnTimeline(id: state.clips[1].id, toActiveStart: 4)
    state.updateClip(id: state.clips[1].id, sourceStart: 4)
    let tones = try await exportedTones(state)
    XCTAssertEqual(tones, [0, 1, nil, 4, 5])

    state.seek(to: time(1.6))
    state.play()
    var times: [Double] = []
    try await waitUntil(timeout: 8) {
      times.append(self.now(state))
      return self.now(state) > 5.3
    }
    XCTAssertGreaterThan(now(state), 5.3)
    XCTAssertFalse(times.contains { $0 > 2.1 && $0 < 2.95 })
    XCTAssertTrue(times.contains { $0 > 3.2 && $0 < 3.8 })
    XCTAssertFalse(times.contains { $0 > 4.1 && $0 < 4.95 })

    state.shuttleReverse()
    times = []
    try await waitUntil(timeout: 8) {
      times.append(self.now(state))
      return self.now(state) < 1.8
    }
    state.shuttlePause()
    XCTAssertTrue(times.contains { $0 > 3.1 && $0 < 3.9 })
    XCTAssertLessThan(now(state), 1.9)
  }

  func testExtendingAClipIntoAGapBringsItsAudio() async throws {
    let state = try await makeState(seconds: 6)
    state.seek(to: time(3))
    state.splitAtPlayhead()
    let id = state.clips[1].id
    state.updateClip(id: id, sourceEnd: 5)
    state.moveClipOnTimeline(id: id, toActiveStart: 4)
    let audioBefore = state.audioClips
    state.beginClipTrim(id: id)
    state.updateClip(id: id, sourceEnd: 5.5)
    state.updateClip(id: id, sourceEnd: 6)
    state.endClipTrim()
    let tones = try await exportedTones(state)
    XCTAssertEqual(tones, [0, 1, 2, nil, 3, 4, 5])
    state.undo()
    XCTAssertEqual(state.audioClips, audioBefore)
    XCTAssertEqual(state.clips[1].sourceEnd, 5, accuracy: 0.01)
  }

  func testGapOutputDurationMatchesTheExport() async throws {
    let state = try await makeState(seconds: 4)
    state.splitClip(atTimeline: 2)
    state.moveClipOnTimeline(id: state.clips[1].id, toActiveStart: 3)
    let exported = try await exportedDuration(state)
    XCTAssertEqual(CMTimeGetSeconds(state.effectiveOutputDuration), exported, accuracy: 0.1)
    XCTAssertEqual(exported, 5, accuracy: 0.1)
  }

  func testGapsExportBlackAndKeepTheBackground() async throws {
    let state = try await makeState(seconds: 4)
    state.splitClip(atTimeline: 2)
    state.moveClipOnTimeline(id: state.clips[1].id, toActiveStart: 3)
    for padded in [false, true] {
      if padded {
        state.backgroundStyle = .solidColor(.white)
        state.backgroundPadding = 40
      }
      let url = try await export(state)
      let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
      generator.requestedTimeToleranceBefore = .zero
      generator.requestedTimeToleranceAfter = .zero
      let gap = try centerAndCorner(generator.copyCGImage(at: time(2.5), actualTime: nil))
      XCTAssertLessThan(gap.center, 30)
      XCTAssertEqual(gap.corner > 200, padded)
      for second in [0.1, 1.9, 3.1, 4.8] {
        let video = try centerAndCorner(generator.copyCGImage(at: time(second), actualTime: nil))
        XCTAssertGreaterThan(video.center, 120, "\(second)")
      }
    }
  }

  func testGapIsPlayedWhenASpeedBlockExists() async throws {
    let state = try await makeState(seconds: 4)
    state.splitClip(atTimeline: 2)
    state.moveClipOnTimeline(id: state.clips[1].id, toActiveStart: 3)
    let speed = try XCTUnwrap(state.addSpeed(at: 0.2))
    state.updateSpeed(id: speed, rate: 2)
    state.seek(to: time(1.8))
    try await Task.sleep(nanoseconds: 500_000_000)
    state.play()
    var sawGap = false
    try await waitUntil(timeout: 4) {
      sawGap = sawGap || (self.now(state) > 2.2 && self.now(state) < 2.8)
      return self.now(state) > 3.2
    }
    XCTAssertTrue(sawGap)
    XCTAssertGreaterThan(now(state), 3.2)
    state.pause()
  }

  func testSeekingIntoAGapWhilePlayingKeepsPlaying() async throws {
    let state = try await makeState(seconds: 4)
    state.splitClip(atTimeline: 2)
    state.moveClipOnTimeline(id: state.clips[1].id, toActiveStart: 4)
    state.seek(to: .zero)
    try await Task.sleep(nanoseconds: 300_000_000)
    state.play()
    try await Task.sleep(nanoseconds: 500_000_000)
    state.seek(to: time(2.5))
    try await waitUntil(timeout: 4) { self.now(state) > 4.2 }
    XCTAssertGreaterThan(now(state), 4.2)
    XCTAssertTrue(state.isPlaying)
    state.pause()
  }

  // MARK: - Helpers

  private func time(_ seconds: Double) -> CMTime {
    CMTime(seconds: seconds, preferredTimescale: 600)
  }

  private func now(_ state: VideoEditorState) -> Double {
    CMTimeGetSeconds(state.currentTime)
  }

  private func trim(_ state: VideoEditorState, _ start: Double, _ end: Double) {
    let id = state.clips[0].id
    state.beginClipTrim(id: id)
    state.updateClip(id: id, sourceStart: start, sourceEnd: end)
    state.endClipTrim()
  }

  private func waitUntil(timeout: Double, _ condition: () -> Bool) async throws {
    let deadline = Date().addingTimeInterval(timeout)
    while !condition(), Date() < deadline {
      try await Task.sleep(nanoseconds: 20_000_000)
    }
  }

  private func grayPixels(_ image: CGImage) throws -> [UInt8] {
    var pixels = [UInt8](repeating: 0, count: image.width * image.height)
    try pixels.withUnsafeMutableBytes { bytes in
      let context = try XCTUnwrap(CGContext(
        data: bytes.baseAddress, width: image.width, height: image.height, bitsPerComponent: 8,
        bytesPerRow: image.width, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue
      ))
      context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
    }
    return pixels
  }

  private func brightestPixel(_ image: CGImage) throws -> UInt8 {
    try grayPixels(image).max() ?? 0
  }

  private func centerAndCorner(_ image: CGImage) throws -> (center: UInt8, corner: UInt8) {
    let pixels = try grayPixels(image)
    return (pixels[image.height / 2 * image.width + image.width / 2], pixels[5 * image.width + 5])
  }

  private func makeState(seconds: Double, audioTracks: Int = 1) async throws -> VideoEditorState {
    let url = try await makeMovie(seconds: seconds, audioTracks: audioTracks)
    let state = VideoEditorState(url: url)
    await state.loadMetadata()
    addTeardownBlock { @MainActor in
      state.pause()
      state.cancelPendingPerformanceWork()
    }
    XCTAssertEqual(state.audioTrackRoles.count, audioTracks)
    return state
  }

  private func export(_ state: VideoEditorState) async throws -> URL {
    let url = tempDir.appendingPathComponent("\(UUID().uuidString).mov")
    try await VideoEditorExporter.exportTrimmed(state: state, to: url) { _ in }
    return url
  }

  private func exportedDuration(_ state: VideoEditorState) async throws -> Double {
    let url = try await export(state)
    return try await CMTimeGetSeconds(AVURLAsset(url: url).load(.duration))
  }

  /// Recording second heard in the middle of each exported second, `nil` for silence.
  private func exportedTones(_ state: VideoEditorState) async throws -> [Int?] {
    try await tones(in: export(state))
  }

  private func tones(in url: URL) async throws -> [Int?] {
    let asset = AVURLAsset(url: url)
    let seconds = try await Int(CMTimeGetSeconds(asset.load(.duration)).rounded())
    let pcm = try await samples(in: asset)
    return (0 ..< seconds).map { second in
      let start = second * 44_100 + 15_000
      guard start + 14_000 <= pcm.count else { return nil }
      let window = pcm[start ..< start + 14_000]
      return (0 ..< 8).first { Self.amplitude(of: 400 + 200 * Double($0), in: window) > 0.02 }
    }
  }

  private static func amplitude(of frequency: Double, in window: ArraySlice<Float>) -> Double {
    let k = 2 * cos(2 * .pi * frequency / 44_100)
    var s1 = 0.0
    var s2 = 0.0
    for sample in window {
      let s0 = Double(sample) + k * s1 - s2
      s2 = s1
      s1 = s0
    }
    return 2 * sqrt(max(0, s1 * s1 + s2 * s2 - k * s1 * s2)) / Double(window.count)
  }

  private func samples(in asset: AVAsset) async throws -> [Float] {
    let tracks = try await asset.loadTracks(withMediaType: .audio)
    guard !tracks.isEmpty else { return [] }
    let reader = try AVAssetReader(asset: asset)
    let output = AVAssetReaderAudioMixOutput(audioTracks: tracks, audioSettings: [
      AVFormatIDKey: kAudioFormatLinearPCM,
      AVLinearPCMBitDepthKey: 32,
      AVLinearPCMIsFloatKey: true,
      AVLinearPCMIsNonInterleaved: false,
      AVLinearPCMIsBigEndianKey: false,
      AVNumberOfChannelsKey: 1,
      AVSampleRateKey: 44_100,
    ])
    reader.add(output)
    XCTAssertTrue(reader.startReading())
    var pcm: [Float] = []
    while let buffer = output.copyNextSampleBuffer(), let block = CMSampleBufferGetDataBuffer(buffer) {
      let length = CMBlockBufferGetDataLength(block)
      var chunk = [Float](repeating: 0, count: length / 4)
      CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: length, destination: &chunk)
      pcm += chunk
    }
    return pcm
  }

  /// A tone; with `steps`, it rises 200 Hz every second so each second can be told apart.
  private func makeTone(_ name: String, seconds: Double, frequency: Double, steps: Bool = false) throws -> URL {
    let url = tempDir.appendingPathComponent("\(UUID().uuidString)-\(name)")
    let frames = AVAudioFrameCount(seconds * 44_100)
    let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 1))
    let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames))
    buffer.frameLength = frames
    let channel = try XCTUnwrap(buffer.floatChannelData?[0])
    for frame in 0 ..< Int(frames) {
      let t = Double(frame) / 44_100
      channel[frame] = Float(sin(2 * .pi * (frequency + (steps ? 200 * floor(t) : 0)) * t) * 0.2)
    }
    try AVAudioFile(forWriting: url, settings: format.settings).write(from: buffer)
    return url
  }

  private func makeMovie(seconds: Double, audioTracks: Int) async throws -> URL {
    let videoURL = tempDir.appendingPathComponent("\(UUID().uuidString).mov")
    let writer = try AVAssetWriter(outputURL: videoURL, fileType: .mov)
    let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
      AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 320, AVVideoHeightKey: 180,
    ])
    let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
      kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
      kCVPixelBufferWidthKey as String: 320, kCVPixelBufferHeightKey as String: 180,
    ])
    writer.add(input)
    XCTAssertTrue(writer.startWriting())
    writer.startSession(atSourceTime: .zero)
    for frame in 0 ..< Int(seconds * 30) {
      while !input.isReadyForMoreMediaData {
        try await Task.sleep(nanoseconds: 1_000_000)
      }
      var buffer: CVPixelBuffer?
      CVPixelBufferCreate(nil, 320, 180, kCVPixelFormatType_32BGRA, nil, &buffer)
      let pixels = try XCTUnwrap(buffer)
      CVPixelBufferLockBaseAddress(pixels, [])
      memset(CVPixelBufferGetBaseAddress(pixels), 180, CVPixelBufferGetDataSize(pixels))
      CVPixelBufferUnlockBaseAddress(pixels, [])
      adaptor.append(pixels, withPresentationTime: CMTime(value: CMTimeValue(frame), timescale: 30))
    }
    input.markAsFinished()
    writer.endSession(atSourceTime: time(seconds))
    await writer.finishWriting()

    var sources = [videoURL]
    for track in 0 ..< audioTracks {
      try sources.append(makeTone("a.caf", seconds: seconds, frequency: 400 + Double(track) * 3_000, steps: true))
    }
    let composition = AVMutableComposition()
    for source in sources {
      let asset = AVURLAsset(url: source)
      let range = CMTimeRange(start: .zero, duration: time(seconds))
      for track in try await asset.load(.tracks) {
        try composition.addMutableTrack(
          withMediaType: track.mediaType,
          preferredTrackID: kCMPersistentTrackID_Invalid
        )?.insertTimeRange(range, of: track, at: .zero)
      }
    }
    let url = tempDir.appendingPathComponent("\(UUID().uuidString).mov")
    let exporter = try XCTUnwrap(AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetPassthrough))
    exporter.outputURL = url
    exporter.outputFileType = .mov
    await exporter.export()
    XCTAssertEqual(exporter.status, .completed)
    return url
  }
}
