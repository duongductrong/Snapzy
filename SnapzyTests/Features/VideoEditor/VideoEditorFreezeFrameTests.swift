//
//  VideoEditorFreezeFrameTests.swift
//  SnapzyTests
//

import AVFoundation
import XCTest
@testable import Snapzy

@MainActor
final class VideoEditorFreezeFrameTests: XCTestCase {
  func testDurationFieldAcceptsDecimalCommaAndPoint() {
    XCTAssertEqual(VideoEffectTimeField.parse(" 2,75 "), 2.75)
    XCTAssertEqual(VideoEffectTimeField.parse("2.75"), 2.75)
    XCTAssertEqual(VideoEffectTimeField.parse(".125"), 0.125)
    for invalid in ["", "-1", "1,2.3", "infinity", "nan", "1e6", "5 s"] {
      XCTAssertNil(VideoEffectTimeField.parse(invalid), invalid)
    }
  }

  func testPreviewAndExportHoldOneFrameWithSilentAudioThenResume() async throws {
    let dir = try temporaryDirectory()
    let url = try await VideoEditorProjectMediaFixtures.makeVideoWithAudio(
      in: dir, name: "source.mov", seconds: 3
    )
    let state = VideoEditorState(url: url)
    defer { state.cancelPendingPerformanceWork() }
    await state.loadMetadata()
    state.seek(to: time(0.6))
    let id = try await state.insertFreezeFrame(duration: 1.2)
    let still = try XCTUnwrap(state.selectedClip)
    XCTAssertEqual(still.id, id)
    XCTAssertEqual(state.clips.count, 3)
    XCTAssertFalse(state.canDetachAudio(forClipId: id))
    XCTAssertEqual(state.timelineDuration.seconds, 4.2, accuracy: 0.04)
    XCTAssertEqual(still.freezeFrame?.time ?? -1, 0.6, accuracy: 0.01)
    let preview = try XCTUnwrap(state.player.currentItem?.asset)
    XCTAssertTrue(preview === state.clipAsset(for: still))
    let source = AVURLAsset(url: url)
    let expected = try await gray(source, at: 0.6)
    for moment in [0.033, 0.55, 1.15] {
      let value = try await gray(preview, at: moment)
      XCTAssertEqual(value, expected, accuracy: 2, "Preview at \(moment)")
    }
    state.seek(to: time(2.2))
    XCTAssertTrue(state.player.currentItem?.asset === state.asset)

    let output = dir.appendingPathComponent("export.mov")
    try await VideoEditorExporter.exportTrimmed(state: state, to: output) { _ in }
    let result = AVURLAsset(url: output)
    let duration = try await result.load(.duration)
    XCTAssertEqual(duration.seconds, 4.2, accuracy: 0.05)
    for moment in [0.67, 1.17, 1.73] {
      let value = try await gray(result, at: moment)
      XCTAssertEqual(value, expected, accuracy: 3, "Export at \(moment)")
    }
    for (before, after) in [(0.2, 0.2), (1.3, 2.5), (2.5, 3.7)] {
      let src = try await gray(source, at: before)
      let dst = try await gray(result, at: after)
      XCTAssertEqual(dst, src, accuracy: 5, "Resumed frame at \(after)")
    }
    let head = try await VideoEditorProjectMediaFixtures.measureAudioRMS(from: output, rangeSeconds: 0.12...0.4)
    let held = try await VideoEditorProjectMediaFixtures.measureAudioRMS(from: output, rangeSeconds: 0.7...1.7)
    let tail = try await VideoEditorProjectMediaFixtures.measureAudioRMS(from: output, rangeSeconds: 2.2...2.6)
    XCTAssertGreaterThan(head, 0.03)
    XCTAssertLessThan(held, 0.002)
    XCTAssertGreaterThan(tail, 0.03)
  }

  func testHoldSurvivesUndoDurationChangesProjectReloadAndRemoval() async throws {
    let dir = try temporaryDirectory()
    let url = try await VideoEditorProjectMediaFixtures.makeVideo(in: dir, name: "edit.mov", seconds: 3)
    let state = VideoEditorState(url: url)
    defer { state.cancelPendingPerformanceWork() }
    await state.loadMetadata()
    let original = state.clips
    state.timelineBookmarks = [0.2, 1.4]
    let rect = CGRect(x: 0.1, y: 0.3, width: 0.2, height: 0.25)
    let mask = VideoEditorPrivacyMask(style: .blur, rect: rect, startTime: 0.7, duration: 1)
    state.privacyMasks = [mask]
    state.speedSegments = [SpeedSegment(startTime: 0, duration: 2, rate: 2)]
    let normal = state.sequenceMap.toOutput(3)
    state.seek(to: time(1))
    let id = try await state.insertFreezeFrame(duration: 1.25)
    XCTAssertEqual(state.sequenceMap.toOutput(4.25), normal + 1.25, accuracy: 0.001)
    XCTAssertEqual(state.sequenceMap.rate(atSequence: 1.4), 1)
    XCTAssertEqual(state.privacyMasks.first?.duration, 2.25)
    XCTAssertEqual(state.timelineBookmarks.last ?? -1, 2.65, accuracy: 0.001)
    state.undo()
    XCTAssertEqual(state.clips, original)
    XCTAssertEqual(state.privacyMasks, [mask])
    XCTAssertEqual(state.timelineBookmarks, [0.2, 1.4])
    state.redo()
    state.resizeFreezeFrame(id: id, duration: 2.75)
    XCTAssertEqual(state.selectedClip?.duration, 2.75)
    XCTAssertEqual(state.privacyMasks.first?.duration, 3.75)
    state.resizeFreezeFrame(id: id, duration: 0.8)
    XCTAssertEqual(state.sequenceMap.toOutput(3.8), normal + 0.8, accuracy: 0.001)
    XCTAssertEqual(state.privacyMasks.first?.duration ?? -1, 1.8, accuracy: 0.001)

    let session = VideoEditorSessionData.snapshot(from: state, sourceSnapshotURL: url)
    let json = try JSONEncoder().encode(PersistedVideoEditorEditState(sessionData: session))
    let saved = try JSONDecoder().decode(PersistedVideoEditorEditState.self, from: json)
    let recipe = saved.sessionData(sourceSnapshotURL: url, recordingMetadata: nil)
    let reopened = VideoEditorState(url: url, sessionData: recipe)
    defer { reopened.cancelPendingPerformanceWork() }
    await reopened.loadMetadata()
    XCTAssertFalse(reopened.sessionRestoreFailed)
    XCTAssertFalse(reopened.hasUnsavedChanges)
    XCTAssertEqual(reopened.clips, state.clips)
    let still = try XCTUnwrap(reopened.clips.first(where: { $0.id == id }))
    let held = try await gray(reopened.clipAsset(for: still), at: 0.65)
    let src = try await gray(state.asset, at: 1)
    XCTAssertEqual(held, src, accuracy: 2)
    reopened.removeClip(id: id)
    XCTAssertEqual(reopened.timelineDuration.seconds, 3, accuracy: 0.04)
    XCTAssertEqual(reopened.privacyMasks.first?.duration ?? -1, 1, accuracy: 0.001)
    XCTAssertEqual(reopened.timelineBookmarks.last ?? -1, 1.4, accuracy: 0.001)
  }

  func testInsertedMediaCanMoveWhileStillIsSelectedAndCanBeSplit() async throws {
    let dir = try temporaryDirectory()
    let url = try await VideoEditorProjectMediaFixtures.makeVideo(in: dir, name: "main.mov", seconds: 2)
    let added = try await VideoEditorProjectMediaFixtures.makeVideo(
      in: dir, name: "added.mov", seconds: 3, alternating: true
    )
    let state = VideoEditorState(url: url)
    defer { state.cancelPendingPerformanceWork() }
    await state.loadMetadata()
    let inserted = await state.insertClip(url: added, at: state.clips.count)
    XCTAssertNotNil(inserted)
    state.seek(to: time(2.75))
    XCTAssertEqual(state.activePlacement?.id, inserted)
    XCTAssertEqual(state.sourceContext(atSequence: 2.75)?.sourceTime ?? -1, 0.75, accuracy: 0.001)
    let id = try await state.insertFreezeFrame(duration: 1.36)
    let clip = try XCTUnwrap(state.selectedClip)
    let expected = try await gray(AVURLAsset(url: added), at: 0.75)
    let held = try await gray(state.clipAsset(for: clip), at: 0.6)
    let next = try await gray(AVURLAsset(url: added), at: 0.78)
    XCTAssertGreaterThan(abs(next - expected), 100)
    XCTAssertEqual(clip.freezeFrame?.time ?? -1, 22.0 / 30, accuracy: 0.0001)
    XCTAssertEqual(held, expected, accuracy: 2)
    let destination = dir.appendingPathComponent("relocated.mov")
    try FileManager.default.moveItem(at: added, to: destination)
    var session = VideoEditorSessionData.snapshot(from: state, sourceSnapshotURL: url)
    session.clips = session.clips.map {
      $0.url == nil ? $0 : $0.withSource(.file(url: destination))
    }
    state.rebindProjectMediaURLs(from: session)
    state.resizeFreezeFrame(id: id, duration: 2)
    let moved = try XCTUnwrap(state.selectedClip)
    XCTAssertEqual(moved.url, destination)
    XCTAssertEqual(moved.duration, 2)
    let resized = try await gray(state.clipAsset(for: moved), at: 1.85)
    XCTAssertEqual(resized, expected, accuracy: 2)
    _ = try XCTUnwrap(state.splitClip(atTimeline: 3.5))
    let pieces = state.clips.filter { $0.freezeFrame != nil }
    XCTAssertEqual(pieces.count, 2)
    XCTAssertEqual(pieces.map(\.duration).reduce(0, +), 2, accuracy: 0.001)
    XCTAssertTrue(pieces.allSatisfy { $0.freezeFrame == moved.freezeFrame })
  }

  func testInsertAtFirstFrameAndRejectNestedHoldOrInvalidLength() async throws {
    let dir = try temporaryDirectory()
    let url = try await VideoEditorProjectMediaFixtures.makeVideo(in: dir, name: "start.mov", seconds: 2)
    let state = VideoEditorState(url: url)
    defer { state.cancelPendingPerformanceWork() }
    await state.loadMetadata()
    let id = try await state.insertFreezeFrame(duration: 0.75)
    XCTAssertEqual(state.clips.first?.id, id)
    XCTAssertEqual(state.clips.count, 2)
    let initial = state.clips
    for value in [Double.nan, -Double.infinity, 0, -1, 2] {
      do {
        try await state.insertFreezeFrame(duration: value)
        XCTFail("Unexpected nested or invalid hold")
      } catch {
        XCTAssertEqual(state.clips, initial)
      }
    }
    state.undo()
    XCTAssertEqual(state.clips.count, 1)
    XCTAssertNil(state.clips.first?.freezeFrame)
  }

  func testShortAudioAtTheSeamStaysSilentAfterReopenAndResize() async throws {
    let dir = try temporaryDirectory()
    let url = try await VideoEditorProjectMediaFixtures.makeVideoWithAudio(
      in: dir, name: "audio-boundary.mov", seconds: 2
    )
    let state = VideoEditorState(url: url)
    defer { state.cancelPendingPerformanceWork() }
    await state.loadMetadata()
    state.seek(to: time(0.12))
    let id = try await state.insertFreezeFrame(duration: 1.25)
    XCTAssertEqual(state.audioClips.count, 2)
    let session = VideoEditorSessionData.snapshot(from: state, sourceSnapshotURL: url)
    let json = try JSONEncoder().encode(PersistedVideoEditorEditState(sessionData: session))
    let saved = try JSONDecoder().decode(PersistedVideoEditorEditState.self, from: json)
    let recipe = saved.sessionData(sourceSnapshotURL: url, recordingMetadata: nil)
    let reopened = VideoEditorState(url: url, sessionData: recipe)
    defer { reopened.cancelPendingPerformanceWork() }
    await reopened.loadMetadata()
    XCTAssertFalse(reopened.sessionRestoreFailed)
    XCTAssertEqual(reopened.audioClips.first?.timelineEnd ?? -1, 0.12, accuracy: 0.002)
    reopened.resizeFreezeFrame(id: id, duration: 0.75)
    XCTAssertEqual(reopened.audioClips.first?.timelineEnd ?? -1, 0.12, accuracy: 0.002)
    XCTAssertEqual(reopened.audioClips.last?.timelineStart ?? -1, 0.87, accuracy: 0.002)
  }

  func testNativePlaybackCrossesTheStillAndReturnsToTheSource() async throws {
    let dir = try temporaryDirectory()
    let url = try await VideoEditorProjectMediaFixtures.makeVideo(in: dir, name: "play.mov", seconds: 2)
    let state = VideoEditorState(url: url)
    defer {
      state.pause()
      state.cancelPendingPerformanceWork()
    }
    await state.loadMetadata()
    state.seek(to: time(0.5))
    let id = try await state.insertFreezeFrame(duration: 0.9)
    let still = try XCTUnwrap(state.clips.first { $0.id == id })
    let asset = state.clipAsset(for: still)
    state.seek(to: .zero)
    state.play()
    var sawHold = false
    var resumed = false
    let deadline = Date().addingTimeInterval(8)
    while Date() < deadline, !resumed {
      let position = state.currentTime.seconds
      if position > 0.6, position < 1.3, state.player.currentItem?.asset === asset {
        sawHold = true
      }
      if position > 1.5, state.player.currentItem?.asset === state.asset {
        resumed = true
      }
      try await Task.sleep(for: .milliseconds(20))
    }
    XCTAssertTrue(sawHold, "The player should switch to the one-frame asset")
    XCTAssertTrue(resumed, "The player should continue from the original clip")
  }

  private func time(_ value: Double) -> CMTime { CMTime(seconds: value, preferredTimescale: 600) }

  private func gray(_ asset: AVAsset, at seconds: Double) async throws -> Double {
    let generator = AVAssetImageGenerator(asset: asset)
    generator.requestedTimeToleranceBefore = .zero
    generator.requestedTimeToleranceAfter = .zero
    let (image, _) = try await generator.image(at: time(seconds))
    let context = try XCTUnwrap(CGContext(
      data: nil, width: 32, height: 16, bitsPerComponent: 8, bytesPerRow: 32,
      space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue
    ))
    context.draw(image, in: CGRect(x: 0, y: 0, width: 32, height: 16))
    let bytes = try XCTUnwrap(context.data).assumingMemoryBound(to: UInt8.self)
    let samples = UnsafeBufferPointer(start: bytes, count: 32 * 16)
    return samples.reduce(0.0) { $0 + Double($1) } / Double(samples.count)
  }

  private func temporaryDirectory() throws -> URL {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("hold-tests-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
    return dir
  }
}
