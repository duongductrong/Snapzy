//
//  VideoEditorAudioSyncTests.swift
//  SnapzyTests
//
//  Real-export checks that audio stays with its video after structural edits. Every
//  fixture second carries its own tone, so the exported audio names the second it came from.
//

import AVFoundation
import CoreMedia
@testable import Snapzy
import XCTest

@MainActor
final class VideoEditorAudioSyncTests: XCTestCase {
  private var tempDir: URL!
  /// Base frequency for inserted clips and music, clear of the recording's own tones.
  private let importedBase: Double = 3_000

  override func setUpWithError() throws {
    tempDir = FileManager.default.temporaryDirectory
      .appendingPathComponent("snapzy-audio-sync-tests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
  }

  override func tearDownWithError() throws {
    if let tempDir {
      try? FileManager.default.removeItem(at: tempDir)
    }
  }

  // MARK: - Structural edits

  func testSplitDeleteAndTrimKeepAudioWithVideo() async throws {
    let state = try await makeState(seconds: 6)
    split(state, at: 2)
    split(state, at: 4)
    try await assertExport(state, ["s0", "s1", "s2", "s3", "s4", "s5"])

    state.removeClip(id: state.clips[1].id)
    try await assertExport(state, ["s0", "s1", "s4", "s5"])

    let second = state.clips[1].id
    state.beginClipTrim(id: second)
    state.updateClip(id: second, sourceStart: 5)
    state.endClipTrim()
    try await assertExport(state, ["s0", "s1", "s5"])
  }

  func testReorderMovesRecordingAudioAndUndoesInOneStep() async throws {
    let state = try await makeState(seconds: 4)
    split(state, at: 2)
    let audioBefore = state.audioClips

    state.moveClip(id: state.clips[1].id, toIndex: 0)
    try await assertExport(state, ["s2", "s3", "s0", "s1"])

    state.undo()
    XCTAssertEqual(state.audioClips, audioBefore)
    try await assertExport(state, ["s0", "s1", "s2", "s3"])

    state.redo()
    try await assertExport(state, ["s2", "s3", "s0", "s1"])
  }

  func testReorderTrimmedClipsKeepsAudioWithVideo() async throws {
    let state = try await makeState(seconds: 6)
    split(state, at: 3)
    let first = state.clips[0].id
    state.beginClipTrim(id: first)
    state.updateClip(id: first, sourceStart: 1)
    state.endClipTrim()
    state.moveClip(id: first, toIndex: 1)
    try await assertExport(state, ["s3", "s4", "s5", "s1", "s2"])
  }

  func testReorderCarriesHandEditedAudioAndLeavesMusicInPlace() async throws {
    let state = try await makeState(seconds: 4)
    let music = try makeToneFile("music.caf", seconds: 1, baseFrequency: importedBase)
    _ = await state.addAudioClip(url: music, at: 0)
    // A selected audio clip would be split on its own.
    state.selectClip(id: state.clips[0].id)
    split(state, at: 2)
    let muted = try XCTUnwrap(state.audioClips.first { $0.isPrimary && $0.timelineStart > 1 })
    state.toggleAudioClipMute(id: muted.id)

    state.moveClip(id: state.clips[1].id, toIndex: 0)
    try await assertExport(state, ["m0", "", "s0", "s1"])
  }

  func testInsertClipPushesRecordingAudio() async throws {
    let inserted = try await makeMovie("inserted.mov", seconds: 2, baseFrequency: importedBase)

    let front = try await makeState(seconds: 4)
    let frontId = await front.insertClip(url: inserted, at: 0)
    XCTAssertNotNil(frontId)
    try await assertExport(front, ["m0", "m1", "s0", "s1", "s2", "s3"])
    front.undo()
    try await assertExport(front, ["s0", "s1", "s2", "s3"])

    let middle = try await makeState(seconds: 4)
    split(middle, at: 2)
    let middleId = await middle.insertClip(url: inserted, at: 1)
    XCTAssertNotNil(middleId)
    try await assertExport(middle, ["s0", "s1", "m0", "m1", "s2", "s3"])
  }

  func testDuplicateClipDuplicatesItsAudio() async throws {
    let state = try await makeState(seconds: 4)
    split(state, at: 2)
    state.duplicateClip(id: state.clips[0].id)
    try await assertExport(state, ["s0", "s1", "s0", "s1", "s2", "s3"])
    state.undo()
    try await assertExport(state, ["s0", "s1", "s2", "s3"])
  }

  func testDuplicateDetachedClipPlaysAudioOnce() async throws {
    let inserted = try await makeMovie("inserted.mov", seconds: 2, baseFrequency: importedBase)
    let state = try await makeState(seconds: 2)
    let insertedId = await state.insertClip(url: inserted, at: 1)
    let id = try XCTUnwrap(insertedId)
    _ = await state.detachAudio(fromClipId: id)
    state.duplicateClip(id: id)
    XCTAssertTrue(state.clips[2].isAudioDetached)
  }

  // MARK: - Sessions

  func testSessionSavedBeforeAudioLanesRestoresAudioPerClip() async throws {
    let url = try await makeMovie("legacy.mov", seconds: 6)
    let edited = VideoEditorState(url: url)
    await edited.loadMetadata()
    split(edited, at: 2)
    split(edited, at: 4)
    edited.removeClip(id: edited.clips[1].id)
    var session = VideoEditorSessionData.snapshot(from: edited, sourceSnapshotURL: url)
    session.audioClips = nil

    let restored = VideoEditorState(url: url, sessionData: session)
    await restored.loadMetadata()
    XCTAssertEqual(restored.clips.count, 2)
    XCTAssertFalse(restored.hasUnsavedChanges)
    try await assertExport(restored, ["s0", "s1", "s4", "s5"])
  }

  func testDeletedRecordingAudioStaysDeletedAfterReopen() async throws {
    let url = try await makeMovie("reopen.mov", seconds: 2)
    let state = VideoEditorState(url: url)
    await state.loadMetadata()
    let primary = try XCTUnwrap(state.audioClips.first)
    state.deleteAudioClip(id: primary.id)

    let restored = VideoEditorState(
      url: url,
      sessionData: VideoEditorSessionData.snapshot(from: state, sourceSnapshotURL: url)
    )
    await restored.loadMetadata()
    XCTAssertTrue(restored.audioClips.isEmpty)
    try await assertExport(restored, [])
  }

  // MARK: - Mute

  func testRemovingRecordingAudioKeepsMusic() async throws {
    let music = try makeToneFile("music.caf", seconds: 2, baseFrequency: importedBase)

    let deleted = try await makeState(seconds: 2)
    _ = await deleted.addAudioClip(url: music, at: 0)
    let deletedClip = try XCTUnwrap(deleted.audioClips.first(where: \.isPrimary))
    deleted.deleteAudioClip(id: deletedClip.id)
    try await assertExport(deleted, ["m0", "m1"])
    deleted.undo()
    try await assertExport(deleted, ["s0+m0", "s1+m1"])

    let muted = try await makeState(seconds: 2)
    _ = await muted.addAudioClip(url: music, at: 0)
    let mutedClip = try XCTUnwrap(muted.audioClips.first(where: \.isPrimary))
    muted.toggleAudioClipMute(id: mutedClip.id)
    try await assertExport(muted, ["m0", "m1"])
    muted.toggleAudioClipMute(id: mutedClip.id)
    try await assertExport(muted, ["s0+m0", "s1+m1"])
  }

  func testMutingUntouchedRecordingSilencesExport() async throws {
    let state = try await makeState(seconds: 2)
    let primary = try XCTUnwrap(state.audioClips.first)
    state.toggleAudioClipMute(id: primary.id)
    try await assertExport(state, [])
    state.toggleAudioClipMute(id: primary.id)
    try await assertExport(state, ["s0", "s1"])
  }

  func testExportMuteSilencesEveryClipInPreviewAndExport() async throws {
    let music = try makeToneFile("music.caf", seconds: 2, baseFrequency: importedBase)
    let state = try await makeState(seconds: 2)
    let added = await state.addAudioClip(url: music, at: 0)
    let clip = try XCTUnwrap(added)
    var settings = state.exportSettings
    settings.audioMode = .mute
    state.updateExportSettings(settings)

    XCTAssertTrue(state.isAudioClipEffectivelyMuted(clip))
    state.addedAudioPlayer.play(at: 0.1)
    XCTAssertEqual(state.addedAudioPlayer.previewStateForTesting(clipId: clip.id)?.isPlaying, false)
    state.addedAudioPlayer.pause()
    try await assertExport(state, [])

    settings.audioMode = .keep
    state.updateExportSettings(settings)
    try await assertExport(state, ["s0+m0", "s1+m1"])
  }

  // MARK: - Gain

  func testClipVolumeAppliesToUntouchedRecording() async throws {
    let state = try await makeState(seconds: 2)
    let primary = try XCTUnwrap(state.audioClips.first)
    state.setAudioClipVolume(id: primary.id, volume: 0)
    try await assertExport(state, ["", ""])
  }

  func testRecordingFadeIsNotAppliedTwiceAfterSplit() async throws {
    let state = try await makeState(seconds: 4)
    let primary = try XCTUnwrap(state.audioClips.first)
    state.setAudioClipFade(id: primary.id, fadeIn: 2)
    let wholeURL = try await export(state)
    let whole = try await amplitude(of: 400, in: wholeURL, at: 0.4)
    split(state, at: 3)
    let cutURL = try await export(state)
    let cut = try await amplitude(of: 400, in: cutURL, at: 0.4)
    XCTAssertEqual(whole, 0.05, accuracy: 0.01)
    XCTAssertEqual(state.clips.count, 2)
    XCTAssertEqual(cut / whole, 1, accuracy: 0.15)
  }

  func testDetachRecordingAudioPlaysItOnce() async throws {
    let state = try await makeState(seconds: 4)
    split(state, at: 2)
    let reference = try await export(state)
    let before = try await amplitude(of: 400, in: reference, at: 0.5)
    _ = await state.detachAudio(fromClipId: state.clips[0].id)
    let detached = try await export(state)
    let after = try await amplitude(of: 400, in: detached, at: 0.5)
    XCTAssertEqual(after / before, 1, accuracy: 0.15)
  }

  func testDetachFromTrimmedRecordingPlaysItOnce() async throws {
    let state = try await makeState(seconds: 4)
    let id = state.clips[0].id
    state.updateClip(id: id, sourceStart: 1)
    let reference = try await export(state)
    let before = try await amplitude(of: 600, in: reference, at: 0.5)
    _ = await state.detachAudio(fromClipId: id)
    let detached = try await export(state)
    let after = try await amplitude(of: 600, in: detached, at: 0.5)
    XCTAssertEqual(after / before, 1, accuracy: 0.15)
  }

  // MARK: - Preview

  func testPreviewPlaysEveryRecordingTrackAtItsExportVolume() async throws {
    let movie = try await makeMovie("system.mov", seconds: 4)
    let mic = try makeToneFile("mic.caf", seconds: 4, baseFrequency: importedBase)
    let url = try await addAudioTrack(from: mic, to: movie)
    let state = VideoEditorState(url: url)
    await state.loadMetadata()
    defer { state.cancelPendingPerformanceWork() }
    XCTAssertEqual(state.audioTrackRoles, [.systemAudio, .microphone])

    split(state, at: 2)
    for _ in 0 ..< 100 where state.recordingAudioTracks.tracks.count < 2 {
      try await Task.sleep(nanoseconds: 50_000_000)
    }
    let tracks = state.recordingAudioTracks.tracks
    XCTAssertEqual(tracks.count, 2)
    let system = try await amplitude(of: 400, in: tracks[0].url, at: 0.5)
    let microphone = try await amplitude(of: importedBase, in: tracks[1].url, at: 0.5)
    XCTAssertGreaterThan(system, 0.1)
    XCTAssertGreaterThan(microphone, 0.1)

    var settings = state.exportSettings
    settings.audioMode = .custom
    settings.systemAudioVolume = 0.25
    settings.microphoneAudioVolume = 0.75
    state.updateExportSettings(settings)
    state.addedAudioPlayer.play(at: 0.5)
    // Two pieces of two tracks; the piece past the cut is not playing yet.
    XCTAssertEqual(state.addedAudioPlayer.playerVolumesForTesting, [0.25, 0.75, 1, 1])
    state.addedAudioPlayer.pause()

    let folder = tracks[0].url.deletingLastPathComponent()
    state.cancelPendingPerformanceWork()
    XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path))
  }

  // MARK: - System audio and microphone lanes

  func testEachRecordingSourceGetsItsOwnLane() async throws {
    let state = try await makeTwoSourceState(seconds: 2)
    XCTAssertEqual(state.audioClips.map(\.sourceTrack), [0, 1])
    XCTAssertEqual(state.audioClips.map(\.trackIndex), [0, 1])
    XCTAssertEqual(state.recordingRole(forAudioLane: 0), .systemAudio)
    XCTAssertEqual(state.recordingRole(forAudioLane: 1), .microphone)
    XCTAssertFalse(state.usesIndependentAudioPlayback)
    XCTAssertFalse(state.hasUnsavedChanges)
    try await assertExport(state, ["s0+m0", "s1+m1"])

    // Imported audio stays off the recording's lanes.
    let music = try makeToneFile("music.caf", seconds: 1, baseFrequency: 5_000)
    let added = await state.addAudioClip(url: music, at: 5)
    XCTAssertEqual(added?.trackIndex, 2)
    XCTAssertEqual(state.audioLaneLabel(2), L10n.VideoEditor.additionalAudioTrackShort(1))
  }

  func testMutingAndTrimmingOneSourceLeavesTheOther() async throws {
    let state = try await makeTwoSourceState(seconds: 4)
    state.toggleAudioLaneMute(1)
    try await assertExport(state, ["s0", "s1", "s2", "s3"])
    state.toggleAudioLaneMute(1)

    let mic = try XCTUnwrap(state.audioClips.first { $0.sourceTrack == 1 })
    let pieces = try XCTUnwrap(state.splitAudioClip(id: mic.id, at: 2))
    state.toggleAudioClipMute(id: pieces.0)
    try await assertExport(state, ["s0", "s1", "s2+m2", "s3+m3"])

    let system = try XCTUnwrap(state.audioClips.first { $0.sourceTrack == 0 })
    state.deleteAudioClip(id: system.id)
    try await assertExport(state, ["", "", "m2", "m3"])
  }

  func testBothSourcesFollowTheirClips() async throws {
    let state = try await makeTwoSourceState(seconds: 4)
    split(state, at: 2)
    let before = state.audioClips
    state.moveClip(id: state.clips[1].id, toIndex: 0)
    XCTAssertEqual(Set(state.audioClips.filter { $0.sourceTrack == 0 }.map(\.trackIndex)), [0])
    XCTAssertEqual(Set(state.audioClips.filter { $0.sourceTrack == 1 }.map(\.trackIndex)), [1])
    try await assertExport(state, ["s2+m2", "s3+m3", "s0+m0", "s1+m1"])
    state.undo()
    XCTAssertEqual(state.audioClips, before)

    state.removeClip(id: state.clips[0].id)
    try await assertExport(state, ["s2+m2", "s3+m3"])
  }

  func testSwapRespectsDetachRelationshipAcrossSystemAudioAndMic() async throws {
    let state = try await makeTwoSourceState(seconds: 4)
    split(state, at: 2)

    // Detach only clip 1; clip 0 keeps its linked Sys + Mic relationship.
    let detachedVideoId = state.clips[1].id
    _ = await state.detachAudio(fromClipId: detachedVideoId)
    let detachedAudioBefore = state.audioClips
      .filter { $0.isPrimary && $0.timelineStart >= 1.9 }
      .sorted { ($0.sourceTrack ?? 0) < ($1.sourceTrack ?? 0) }
    XCTAssertEqual(detachedAudioBefore.count, 2)

    let beforeSwapAudio = state.audioClips
    state.moveClip(id: detachedVideoId, toIndex: 0)

    // Clip 1's detached Sys + Mic stay fixed at [2..4] on their original lanes.
    for clip in detachedAudioBefore {
      let live = try XCTUnwrap(state.audioClips.first { $0.id == clip.id })
      XCTAssertEqual(live.timelineStart, clip.timelineStart, accuracy: 0.01)
      XCTAssertEqual(live.trackIndex, clip.trackIndex)
    }

    // Clip 0's still-linked Sys + Mic follow Clip 0 from [0..2] to [2..4] on free non-overlapping lanes.
    let movedLinked = state.audioClips.filter { clip in
      clip.isPrimary && !detachedAudioBefore.contains(where: { $0.id == clip.id })
    }
    XCTAssertEqual(movedLinked.count, 2)
    for clip in movedLinked {
      XCTAssertEqual(clip.timelineStart, 2.0, accuracy: 0.01)
      XCTAssertEqual(clip.sourceStart, 0.0, accuracy: 0.01)
    }
    // No two audio clips share the same lane while overlapping in time.
    for i in state.audioClips.indices {
      for j in (i + 1) ..< state.audioClips.count where state.audioClips[i].trackIndex == state.audioClips[j].trackIndex {
        let a = state.audioClips[i]
        let b = state.audioClips[j]
        XCTAssertFalse(a.timelineStart < b.timelineEnd - 0.001 && b.timelineStart < a.timelineEnd - 0.001)
      }
    }

    // Single Undo restores both video order and linked audio cleanly.
    state.undo()
    XCTAssertEqual(state.audioClips, beforeSwapAudio)
  }

  func testSwapWhenBothClipsDetachedLeavesAllAudioInPlace() async throws {
    let state = try await makeTwoSourceState(seconds: 4)
    split(state, at: 2)
    _ = await state.detachAudio(fromClipId: state.clips[0].id)
    _ = await state.detachAudio(fromClipId: state.clips[1].id)
    let audioBefore = state.audioClips

    state.moveClip(id: state.clips[1].id, toIndex: 0)
    XCTAssertEqual(state.audioClips, audioBefore)
    try await assertExport(state, ["s0+m0", "s1+m1", "s2+m2", "s3+m3"])
  }

  func testSwapKeepsHandMovedMicInPlaceWhileMovingLinkedTracks() async throws {
    let state = try await makeTwoSourceState(seconds: 4)
    split(state, at: 2)
    let handMovedMic = try XCTUnwrap(state.audioClips.first { $0.sourceTrack == 1 && $0.timelineStart >= 1.9 })
    state.moveAudioClip(id: handMovedMic.id, to: 0.5, trackIndex: 2)

    state.moveClip(id: state.clips[1].id, toIndex: 0)

    let liveHandMoved = try XCTUnwrap(state.audioClips.first { $0.id == handMovedMic.id })
    XCTAssertEqual(liveHandMoved.timelineStart, 0.5, accuracy: 0.01)
    XCTAssertEqual(liveHandMoved.trackIndex, 2)

    // Both Sys pieces and the linked Mic piece still swapped cleanly with their video clips.
    let sysPieces = state.audioClips
      .filter { $0.sourceTrack == 0 }
      .sorted { $0.timelineStart < $1.timelineStart }
    XCTAssertEqual(sysPieces.count, 2)
    XCTAssertEqual(sysPieces[0].timelineStart, 0, accuracy: 0.01)
    XCTAssertEqual(sysPieces[0].sourceStart, 2, accuracy: 0.01)
    XCTAssertEqual(sysPieces[1].timelineStart, 2, accuracy: 0.01)
    XCTAssertEqual(sysPieces[1].sourceStart, 0, accuracy: 0.01)

    let linkedMic = try XCTUnwrap(state.audioClips.first { $0.sourceTrack == 1 && $0.id != handMovedMic.id })
    XCTAssertEqual(linkedMic.timelineStart, 2, accuracy: 0.01)
    XCTAssertEqual(linkedMic.sourceStart, 0, accuracy: 0.01)
  }

  func testConsecutiveSwapsKeepBothRecordingSourcesSynced() async throws {
    let state = try await makeTwoSourceState(seconds: 4)
    split(state, at: 2)

    state.moveClip(id: state.clips[1].id, toIndex: 0)
    try await assertExport(state, ["s2+m2", "s3+m3", "s0+m0", "s1+m1"])

    state.moveClip(id: state.clips[1].id, toIndex: 0)
    XCTAssertEqual(Set(state.audioClips.filter { $0.sourceTrack == 0 }.map(\.trackIndex)), [0])
    XCTAssertEqual(Set(state.audioClips.filter { $0.sourceTrack == 1 }.map(\.trackIndex)), [1])
    try await assertExport(state, ["s0+m0", "s1+m1", "s2+m2", "s3+m3"])
  }

  func testFadingOneSourceLeavesTheOther() async throws {
    let state = try await makeTwoSourceState(seconds: 4)
    let mic = try XCTUnwrap(state.audioClips.first { $0.sourceTrack == 1 })
    state.setAudioClipFade(id: mic.id, fadeIn: 2)
    XCTAssertEqual(state.exportSettings.audioFadeIn, 0)
    let url = try await export(state)
    let system = try await amplitude(of: 400, in: url, at: 0.4)
    let microphone = try await amplitude(of: importedBase, in: url, at: 0.4)
    XCTAssertEqual(microphone / system, 0.2, accuracy: 0.05)
  }

  func testLaneVolumeIsTheExportVolume() async throws {
    let state = try await makeTwoSourceState(seconds: 2)
    let before = state.exportSettings
    state.setRecordingVolume(0.5, for: .microphone)
    state.setRecordingVolume(0, for: .microphone)
    state.commitRecordingVolume(from: before)
    XCTAssertEqual(state.exportSettings.audioMode, .custom)
    XCTAssertEqual(state.exportSettings.effectiveVolume(for: .systemAudio), 1)
    try await assertExport(state, ["s0", "s1"])
    split(state, at: 1)
    try await assertExport(state, ["s0", "s1"])
    state.undo()
    state.undo()
    XCTAssertEqual(state.exportSettings, before)
    try await assertExport(state, ["s0+m0", "s1+m1"])
  }

  func testSessionWithCombinedRecordingAudioOpensAsTwoLanes() async throws {
    let state = try await makeTwoSourceState(seconds: 4)
    split(state, at: 2)
    var session = VideoEditorSessionData.snapshot(from: state, sourceSnapshotURL: state.sourceURL)
    session.audioClips = state.audioClips.filter { $0.sourceTrack == 0 }.map {
      var clip = $0
      clip.sourceTrack = nil
      return clip
    }

    let restored = VideoEditorState(url: state.sourceURL, sessionData: session)
    await restored.loadMetadata()
    XCTAssertEqual(restored.audioClips.map(\.sourceTrack), [0, 0, 1, 1])
    XCTAssertFalse(restored.hasUnsavedChanges)
    try await assertExport(restored, ["s0+m0", "s1+m1", "s2+m2", "s3+m3"])

    session.mutedAudioLanes = [0]
    let muted = VideoEditorState(url: state.sourceURL, sessionData: session)
    await muted.loadMetadata()
    try await assertExport(muted, [])

    // A deleted source stays deleted.
    state.audioClips.removeAll { $0.sourceTrack == 1 }
    let reopened = VideoEditorState(
      url: state.sourceURL,
      sessionData: VideoEditorSessionData.snapshot(from: state, sourceSnapshotURL: state.sourceURL)
    )
    await reopened.loadMetadata()
    try await assertExport(reopened, ["s0", "s1", "s2", "s3"])
  }

  func testDetachKeepsSourcesApart() async throws {
    let state = try await makeTwoSourceState(seconds: 4)
    split(state, at: 2)
    state.updateClip(id: state.clips[0].id, sourceStart: 1)
    let mic = try XCTUnwrap(state.audioClips.first { $0.sourceTrack == 1 && $0.timelineStart < 1 })
    state.deleteAudioClip(id: mic.id)
    _ = await state.detachAudio(fromClipId: state.clips[0].id)
    XCTAssertEqual(Set(state.audioClips.filter { $0.sourceTrack == 0 }.map(\.trackIndex)), [0])
    XCTAssertEqual(state.audioClips.filter { $0.sourceTrack == 1 }.count, 1)
    XCTAssertFalse(state.audioClips.contains { $0.sourceTrack == nil })
  }

  func testPreviewKeepsTheSilenceBeforeALateTrack() async throws {
    let movie = try await makeMovie("system.mov", seconds: 4)
    let mic = try makeToneFile("mic.caf", seconds: 3, baseFrequency: importedBase)
    let url = try await addAudioTrack(from: mic, to: movie, at: 0.5)
    let state = try await openTwoSource(url)
    split(state, at: 2)
    try await waitForTracks(state)
    XCTAssertEqual(state.recordingAudioTracks.tracks.map(\.startOffset), [0, 0.5])
    let system = try await amplitude(of: 400, in: state.recordingAudioTracks.tracks[0].url, at: 0.5)
    let microphone = try await amplitude(of: importedBase, in: state.recordingAudioTracks.tracks[1].url, at: 0.15)
    XCTAssertGreaterThan(system, 0.1)
    XCTAssertGreaterThan(microphone, 0.1)
  }

  private func makeTwoSourceState(seconds: Double) async throws -> VideoEditorState {
    let movie = try await makeMovie("system.mov", seconds: seconds)
    let mic = try makeToneFile("mic.caf", seconds: seconds, baseFrequency: importedBase)
    return try await openTwoSource(addAudioTrack(from: mic, to: movie))
  }

  private func openTwoSource(_ url: URL) async throws -> VideoEditorState {
    let state = VideoEditorState(url: url)
    await state.loadMetadata()
    addTeardownBlock { @MainActor in state.cancelPendingPerformanceWork() }
    XCTAssertEqual(state.audioTrackRoles, [.systemAudio, .microphone])
    return state
  }

  private func waitForTracks(_ state: VideoEditorState) async throws {
    for _ in 0 ..< 100 where state.recordingAudioTracks.tracks.count < 2 {
      try await Task.sleep(nanoseconds: 50_000_000)
    }
  }

  // MARK: - Fixtures

  private func addAudioTrack(from audio: URL, to movie: URL, at start: Double = 0) async throws -> URL {
    let composition = AVMutableComposition()
    for source in [movie, audio] {
      let asset = AVURLAsset(url: source)
      let range = try await CMTimeRange(start: .zero, duration: asset.load(.duration))
      for track in try await asset.load(.tracks) {
        let target = composition.addMutableTrack(
          withMediaType: track.mediaType,
          preferredTrackID: kCMPersistentTrackID_Invalid
        )
        try target?.insertTimeRange(
          range,
          of: track,
          at: source == audio ? CMTime(seconds: start, preferredTimescale: 600) : .zero
        )
      }
    }
    let url = tempDir.appendingPathComponent("two-tracks.mov")
    let exporter = try XCTUnwrap(AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetPassthrough))
    exporter.outputURL = url
    exporter.outputFileType = .mov
    await exporter.export()
    XCTAssertEqual(exporter.status, .completed)
    return url
  }

  private func makeState(seconds: Double) async throws -> VideoEditorState {
    let url = try await makeMovie("\(UUID().uuidString).mov", seconds: seconds)
    let state = VideoEditorState(url: url)
    await state.loadMetadata()
    addTeardownBlock { @MainActor in state.cancelPendingPerformanceWork() }
    return state
  }

  private func split(_ state: VideoEditorState, at seconds: Double) {
    state.seek(to: CMTime(seconds: seconds, preferredTimescale: 600))
    state.splitAtPlayhead()
  }

  private func export(_ state: VideoEditorState) async throws -> URL {
    let url = tempDir.appendingPathComponent("\(UUID().uuidString).mov")
    try await VideoEditorExporter.exportTrimmed(state: state, to: url) { _ in }
    return url
  }

  /// Tones heard in each exported second: `s2` = third second of the recording, `m0` =
  /// first second of an imported file, empty = silence. No entries when there is no audio.
  private func assertExport(
    _ state: VideoEditorState,
    _ expected: [String],
    file: StaticString = #filePath,
    line: UInt = #line
  ) async throws {
    let url = try await export(state)
    let pcm = try await samples(in: url)
    guard !pcm.isEmpty else {
      XCTAssertEqual([], expected, file: file, line: line)
      return
    }
    var candidates: [(name: String, frequency: Double)] = (0 ..< 8).map { ("s\($0)", 400 + 200 * Double($0)) }
    candidates += (0 ..< 8).map { ("m\($0)", importedBase + 200 * Double($0)) }
    let heard = (0 ..< Int((Double(pcm.count) / 44_100).rounded())).map { second -> String in
      let start = second * 44_100 + 11_025
      let window = pcm[min(start, pcm.count) ..< min(start + 22_050, pcm.count)]
      return candidates.filter { Self.amplitude(of: $0.frequency, in: window) > 0.02 }
        .map(\.name)
        .joined(separator: "+")
    }
    XCTAssertEqual(heard, expected, file: file, line: line)
  }

  private func amplitude(of frequency: Double, in url: URL, at seconds: Double) async throws -> Double {
    let pcm = try await samples(in: url)
    let start = Int((seconds - 0.1) * 44_100)
    return Self.amplitude(of: frequency, in: pcm[start ..< start + 8_820])
  }

  /// Goertzel amplitude of one frequency.
  private static func amplitude(of frequency: Double, in window: ArraySlice<Float>) -> Double {
    guard !window.isEmpty else { return 0 }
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

  private func samples(in url: URL) async throws -> [Float] {
    let asset = AVURLAsset(url: url)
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

  /// A tone that steps up 200 Hz every second.
  private func makeToneFile(_ name: String, seconds: Double, baseFrequency: Double) throws -> URL {
    let url = tempDir.appendingPathComponent(name)
    let frameCount = AVAudioFrameCount(seconds * 44_100)
    let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 1))
    let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frameCount))
    buffer.frameLength = frameCount
    let channel = try XCTUnwrap(buffer.floatChannelData?[0])
    for frame in 0 ..< Int(frameCount) {
      let time = Double(frame) / 44_100
      channel[frame] = Float(sin(2 * .pi * (baseFrequency + 200 * floor(time)) * time) * 0.25)
    }
    let file = try AVAudioFile(forWriting: url, settings: format.settings)
    try file.write(from: buffer)
    return url
  }

  /// Build a real H.264 + AAC `.mov` fixture cleanly without dual-input `AVAssetWriter`
  /// backpressure stalls: writes video via single-input `AVAssetWriter`, writes audio via
  /// `AVAudioFile`, and muxes them with `AVMutableComposition` + `AVAssetExportSession`.
  private func makeMovie(_ name: String, seconds durationSeconds: Double,
                         baseFrequency: Double = 400) async throws -> URL {
    let videoOnlyURL = tempDir.appendingPathComponent("vid_\(UUID().uuidString).mov")
    let audioOnlyURL = try makeToneFile(
      "aud_\(UUID().uuidString).caf",
      seconds: durationSeconds,
      baseFrequency: baseFrequency
    )
    let outputURL = tempDir.appendingPathComponent(name)
    try? FileManager.default.removeItem(at: outputURL)

    let writer = try AVAssetWriter(outputURL: videoOnlyURL, fileType: .mov)
    let width = 320
    let height = 180
    let fps: Int32 = 30
    let videoInput = AVAssetWriterInput(
      mediaType: .video,
      outputSettings: [
        AVVideoCodecKey: AVVideoCodecType.h264,
        AVVideoWidthKey: width,
        AVVideoHeightKey: height,
      ]
    )
    videoInput.expectsMediaDataInRealTime = false
    let adaptor = AVAssetWriterInputPixelBufferAdaptor(
      assetWriterInput: videoInput,
      sourcePixelBufferAttributes: [
        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
        kCVPixelBufferWidthKey as String: width,
        kCVPixelBufferHeightKey as String: height,
      ]
    )
    writer.add(videoInput)
    XCTAssertTrue(writer.startWriting())
    writer.startSession(atSourceTime: .zero)

    let frameCount = Int(durationSeconds * Double(fps))
    let writeQueue = DispatchQueue(label: "snapzy.tests.video-writer.\(UUID().uuidString)")
    try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
      var nextFrame = 0
      videoInput.requestMediaDataWhenReady(on: writeQueue) {
        while videoInput.isReadyForMoreMediaData, nextFrame < frameCount {
          var pixelBuffer: CVPixelBuffer?
          let status = CVPixelBufferCreate(
            kCFAllocatorDefault,
            width,
            height,
            kCVPixelFormatType_32BGRA,
            nil,
            &pixelBuffer
          )
          guard status == kCVReturnSuccess, let pb = pixelBuffer else {
            videoInput.markAsFinished()
            continuation.resume(throwing: NSError(domain: "AudioSyncTests", code: 1))
            return
          }
          CVPixelBufferLockBaseAddress(pb, [])
          if let base = CVPixelBufferGetBaseAddress(pb) {
            let byteCount = CVPixelBufferGetBytesPerRow(pb) * height
            let fillByte = UInt8(min(255, 40 + (nextFrame / Int(fps)) * 35))
            memset(base, Int32(fillByte), byteCount)
          }
          CVPixelBufferUnlockBaseAddress(pb, [])
          let pts = CMTime(value: Int64(nextFrame), timescale: fps)
          guard adaptor.append(pb, withPresentationTime: pts) else {
            videoInput.markAsFinished()
            continuation.resume(throwing: writer.error ?? NSError(domain: "AudioSyncTests", code: 2))
            return
          }
          nextFrame += 1
        }
        if nextFrame >= frameCount {
          videoInput.markAsFinished()
          continuation.resume()
        }
      }
    }
    await writer.finishWriting()
    XCTAssertEqual(writer.status, .completed, "Video writer error: \(String(describing: writer.error))")

    let composition = AVMutableComposition()
    let vAsset = AVURLAsset(url: videoOnlyURL)
    let aAsset = AVURLAsset(url: audioOnlyURL)
    let vDuration = try await vAsset.load(.duration)
    let aDuration = try await aAsset.load(.duration)
    let rawVTrack = try await vAsset.loadTracks(withMediaType: .video).first
    let rawATrack = try await aAsset.loadTracks(withMediaType: .audio).first
    let vTrack = try XCTUnwrap(rawVTrack)
    let aTrack = try XCTUnwrap(rawATrack)
    let compV = try XCTUnwrap(composition.addMutableTrack(
      withMediaType: .video,
      preferredTrackID: kCMPersistentTrackID_Invalid
    ))
    let compA = try XCTUnwrap(composition.addMutableTrack(
      withMediaType: .audio,
      preferredTrackID: kCMPersistentTrackID_Invalid
    ))
    try compV.insertTimeRange(CMTimeRange(start: .zero, duration: vDuration), of: vTrack, at: .zero)
    let audioDur = CMTimeMinimum(vDuration, aDuration)
    try compA.insertTimeRange(CMTimeRange(start: .zero, duration: audioDur), of: aTrack, at: .zero)

    let exporter = try XCTUnwrap(AVAssetExportSession(
      asset: composition,
      presetName: AVAssetExportPresetHighestQuality
    ))
    exporter.outputURL = outputURL
    exporter.outputFileType = .mov
    await exporter.export()
    XCTAssertEqual(exporter.status, .completed, "Fixture mux failed: \(String(describing: exporter.error))")
    try? FileManager.default.removeItem(at: videoOnlyURL)
    try? FileManager.default.removeItem(at: audioOnlyURL)
    return outputURL
  }
}
