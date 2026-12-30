//
//  VideoEditorMaskTrackingTests.swift
//  SnapzyTests
//

import AVFoundation
import XCTest
@testable import Snapzy

@MainActor
final class VideoEditorMaskTrackingTests: XCTestCase {
  private let left = CGRect(x: 0.1, y: 0.1, width: 0.2, height: 0.4)
  private let right = CGRect(x: 0.7, y: 0.5, width: 0.2, height: 0.4)

  private func trackedMask() -> VideoEditorPrivacyMask {
    VideoEditorPrivacyMask(
      style: .blur, rect: left, startTime: 1, duration: 6,
      motion: VideoEditorMaskMotion([.init(time: 1, rect: left), .init(time: 7, rect: right)])
    )
  }

  func testPreviewAndOutputMapMovingRectangleThroughTrimAndSpeed() throws {
    let mask = trackedMask()
    let clip = TimelineClip(
      source: .primary, sourceDuration: 9, sourceStart: 2, sourceEnd: 8, slotStart: 0, slotEnd: 9
    )
    let placements = TimelineSequence.layout([clip])
    let speed = SpeedSegment(startTime: 2, duration: 2, rate: 2)
    let map = TimelineSequenceMap(clips: [clip], speedSegments: [speed])
    let preview = try XCTUnwrap(mask.onSource(placements[0]))
    let output = try XCTUnwrap(mask.onOutput(
      from: placements, to: TimelineSequence.playableLayout([clip]), map: map
    ).first)

    XCTAssertEqual(output.startTime, 0)
    XCTAssertEqual(output.endTime, 4)
    for (input, rendered) in [(2.0, 0.0), (3, 0.5), (4, 1), (5, 2), (6, 3)] {
      XCTAssertEqual(preview.rect(at: input).minX, input * 0.1, accuracy: 0.00001)
      XCTAssertEqual(output.rect(at: rendered).minX, input * 0.1, accuracy: 0.00001)
    }
    XCTAssertFalse(output.contains(4))
  }

  func testCutJumpsAcrossRemovedMotionAndStillHoldsCorrectPosition() throws {
    let mask = trackedMask()
    let cut = try XCTUnwrap(mask.shifted(removing: [2...4, 5...6]))
    XCTAssertEqual(cut.startTime, 1)
    XCTAssertEqual(cut.endTime, 4)
    XCTAssertEqual(cut.rect(at: 1.99).minX, 0.199, accuracy: 0.00001)
    XCTAssertEqual(cut.rect(at: 2).minX, 0.4, accuracy: 0.00001)
    XCTAssertEqual(cut.rect(at: 3).minX, 0.6, accuracy: 0.00001)
    let motion = try XCTUnwrap(mask.motion)
    let held = motion.insertingHold(at: 3, duration: 2, reference: 3)
    for time in [3.0, 4, 4.999] {
      XCTAssertEqual(try XCTUnwrap(held.position(at: time)).minX, 0.3, accuracy: 0.00001)
    }
    XCTAssertEqual(try XCTUnwrap(held.position(at: 6)).minX, 0.4, accuracy: 0.00001)
    let restored = held.removing([3...5])
    XCTAssertEqual(try XCTUnwrap(restored.position(at: 6)).minX, 0.6, accuracy: 0.00001)
    let data = try JSONEncoder().encode(cut)
    XCTAssertEqual(try JSONDecoder().decode(VideoEditorPrivacyMask.self, from: data), cut)
  }

  func testInsertingStillBeforeCutPreservesBothSidesAfterReopening() throws {
    let motion = try XCTUnwrap(trackedMask().motion)
    let cut = motion.removing([2...4])
    // Both 2.nextDown + 3 and 2 + 3 round to 5 without seam handling.
    let shifted = cut.insertingHold(at: 1, duration: 3, reference: 1)
    let bytes = try JSONEncoder().encode(shifted)
    let loaded = try JSONDecoder().decode(VideoEditorMaskMotion.self, from: bytes)
    let mapped = cut.mapped(from: 1, to: 5, time: { $0 + 3 })
    for path in [loaded, mapped] {
      XCTAssertEqual(try XCTUnwrap(path.position(at: 4.99)).minX, 0.199, accuracy: 0.00001)
      XCTAssertEqual(try XCTUnwrap(path.position(at: 5)).minX, 0.4, accuracy: 0.00001)
    }
  }

  func testUnverifiedFramesCoverFullImageEvenAfterSavingOrExtendingMask() throws {
    var mask = trackedMask()
    mask.motion = VideoEditorMaskMotion([
      .init(time: 1, rect: left), .init(time: 3.5, rect: right), .init(time: 4, rect: nil),
    ])
    let json = try JSONEncoder().encode(mask)
    var restored = try JSONDecoder().decode(VideoEditorPrivacyMask.self, from: json)
    XCTAssertEqual(restored.firstTrackingLoss, 4)
    let extent = CGRect(x: 14, y: 40, width: 960, height: 540)
    XCTAssertNotEqual(restored.imageRect(in: extent, at: 3), extent)
    XCTAssertEqual(restored.imageRect(in: extent, at: 4), extent)
    XCTAssertEqual(restored.imageRect(in: extent, at: 6), extent)
    restored.startTime = 0.25
    XCTAssertEqual(restored.firstTrackingLoss, 0.25)
    XCTAssertEqual(restored.imageRect(in: extent, at: 0.25), extent)
    restored.startTime = 1
    restored.duration = 2
    XCTAssertNil(restored.firstTrackingLoss)
    restored.motion = nil
    let original = try JSONEncoder().encode(restored)
    XCTAssertNil(try JSONDecoder().decode(VideoEditorPrivacyMask.self, from: original).motion)
  }

  func testRejectsInvalidOrUnorderedSavedObservations() throws {
    for size in [0, 1, 39, 41, 40 * (VideoEditorMaskMotion.sampleLimit * 2 + 1)] {
      let data = try JSONEncoder().encode(["samplesV1": Data(repeating: 0, count: size)])
      XCTAssertThrowsError(try JSONDecoder().decode(VideoEditorMaskMotion.self, from: data))
    }
    for samples: [VideoEditorMaskMotion.Sample] in [
      [.init(time: .nan, rect: nil)],
      [.init(time: -0.001, rect: left)],
      [.init(time: 1, rect: CGRect(x: CGFloat.infinity, y: 0, width: 0.1, height: 0.1))],
      [.init(time: 2, rect: left), .init(time: 1, rect: right)],
      [.init(time: 1, rect: left), .init(time: 1, rect: right)],
      [.init(time: 1, rect: right.offsetBy(dx: 0.5, dy: 0))],
      [.init(time: 1, rect: .zero)],
    ] {
      let data = try JSONEncoder().encode(VideoEditorMaskMotion(samples))
      XCTAssertThrowsError(try JSONDecoder().decode(VideoEditorMaskMotion.self, from: data))
    }
  }

  func testMaximumLengthPathsFitInTheProjectManifestWithoutLosingPrecision() throws {
    var observations: [VideoEditorMaskMotion.Sample] = []
    for i in 0..<VideoEditorMaskMotion.sampleLimit {
      let t = Double(i) / 30
      let box = CGRect(
        x: 0.3 + cos(t) * 0.1, y: 0.25 + sin(t) * 0.1, width: 0.2019375, height: 0.1045625
      )
      observations.append(.init(time: t, rect: i == 1234 ? nil : box))
    }
    var mask = trackedMask()
    mask.motion = VideoEditorMaskMotion(observations)
    mask.startTime = 0
    mask.duration = 1_200
    let second = VideoEditorPrivacyMask(
      style: .pixelate, rect: right, startTime: 0, duration: 1_200, motion: mask.motion
    )
    let container = ["editState": ["privacyMasks": [mask, second]]]
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    let bytes = try encoder.encode(container)
    XCTAssertLessThan(bytes.count, SnapzyProjectPackage.maxManifestBytes)
    let copy = try JSONDecoder().decode([String: [String: [VideoEditorPrivacyMask]]].self, from: bytes)
    XCTAssertEqual(copy["editState"]?["privacyMasks"]?.first?.motion?.samples.count, observations.count)
    XCTAssertTrue(copy == container)
  }

  func testExtendingMaskDoesNotExposeUnobservedContentInPreviewOrExport() throws {
    var mask = trackedMask()
    mask.duration = 8
    XCTAssertEqual(mask.firstTrackingLoss, 7)
    let clip = TimelineClip(source: .primary, sourceDuration: 9, sourceStart: 0, sourceEnd: 9)
    let timeline = TimelineSequence.layout([clip])
    let preview = try XCTUnwrap(mask.onSource(timeline[0]))
    let map = TimelineSequenceMap(clips: [clip], speedSegments: [SpeedSegment(startTime: 7.5, duration: 1, rate: 2)])
    let output = try XCTUnwrap(mask.onOutput(
      from: timeline, to: TimelineSequence.playableLayout([clip]), map: map
    ).first)
    XCTAssertEqual(preview.rect(at: 7.1), VideoEditorMaskMotion.unit)
    XCTAssertEqual(output.rect(at: 7.1), VideoEditorMaskMotion.unit)
    XCTAssertEqual(output.rect(at: 8.25), VideoEditorMaskMotion.unit)
    XCTAssertEqual(output.rect(at: 6).minX, 0.6, accuracy: 0.00001)
  }

  func testTrackingFromMiddleFollowsBothWaysAndSavesOneUndoStep() async throws {
    let url = try await makeMovie(visibleFrames: 45)
    let state = VideoEditorState(url: url)
    defer { state.cancelPendingPerformanceWork() }
    await state.loadMetadata()
    state.seek(to: .zero)
    let initial = CGRect(x: 74.0 / 320, y: 55.0 / 180, width: 84.0 / 320, height: 48.0 / 180)
    _ = try XCTUnwrap(state.addPrivacyMask(.blur, rect: initial, duration: 1.5))
    state.seek(to: CMTime(value: 18, timescale: 30))
    let original = try XCTUnwrap(state.selectedPrivacyMask)

    state.trackSelectedMask()
    let cancelled = try XCTUnwrap(state.maskTrackingTask)
    XCTAssertEqual(state.progressOperation, .trackObject)
    XCTAssertTrue(state.isExporting)
    state.cancelMaskTracking()
    XCTAssertEqual(state.selectedPrivacyMask, original)
    XCTAssertFalse(state.isExporting)

    state.trackSelectedMask()
    let finished = try XCTUnwrap(state.maskTrackingTask)
    await cancelled.value
    await finished.value
    XCTAssertFalse(state.maskTrackingFailed)
    XCTAssertFalse(state.isExporting)
    XCTAssertNil(state.maskTrackingTask)
    let followed = try XCTUnwrap(state.selectedPrivacyMask)
    XCTAssertNotNil(followed.motion)
    XCTAssertNil(followed.firstTrackingLoss)
    for frame in 0..<45 {
      let actual = followed.rect(at: Double(frame) / 30)
      let center = CGPoint(x: Double(62 + 3 * frame) / 320, y: 79.0 / 180)
      XCTAssertTrue(actual.contains(center), "Uncovered object at frame \(frame)")
      XCTAssertLessThan(actual.width, 0.7)
    }
    let session = VideoEditorSessionData.snapshot(from: state, sourceSnapshotURL: url)
    let json = try JSONEncoder().encode(PersistedVideoEditorEditState(sessionData: session))
    let saved = try JSONDecoder().decode(PersistedVideoEditorEditState.self, from: json)
    let recipe = saved.sessionData(sourceSnapshotURL: url, recordingMetadata: nil)
    XCTAssertEqual(recipe.privacyMasks, [followed])
    state.undo()
    XCTAssertEqual(state.privacyMasks, [original])
    state.redo()
    XCTAssertEqual(state.privacyMasks, [followed])
    state.selectPrivacyMask(followed)
    state.removeMaskTracking()
    XCTAssertNil(state.selectedPrivacyMask?.motion)
    XCTAssertEqual(state.privacyMasks.count, 1)
    state.undo()
    XCTAssertEqual(state.privacyMasks, [followed])
  }

  func testDisappearanceCoversFrameAndOffersJumpToFirstLoss() async throws {
    let url = try await makeMovie(visibleFrames: 20)
    let state = VideoEditorState(url: url)
    defer { state.cancelPendingPerformanceWork() }
    await state.loadMetadata()
    state.seek(to: .zero)
    let initial = CGRect(x: 20.0 / 320, y: 55.0 / 180, width: 84.0 / 320, height: 48.0 / 180)
    _ = try XCTUnwrap(state.addPrivacyMask(.pixelate, rect: initial, duration: 1.5))
    state.trackSelectedMask()
    let task = try XCTUnwrap(state.maskTrackingTask)
    await task.value
    let mask = try XCTUnwrap(state.selectedPrivacyMask)
    let gap = try XCTUnwrap(mask.firstTrackingLoss)
    XCTAssertEqual(gap, 20.0 / 30, accuracy: 0.067)
    XCTAssertNotEqual(mask.rect(at: 0.5), VideoEditorMaskMotion.unit)
    XCTAssertEqual(mask.rect(at: 1.2), VideoEditorMaskMotion.unit)
    state.showTrackingLoss()
    XCTAssertEqual(state.currentTime.seconds, gap, accuracy: 0.01)
  }

  private func makeMovie(visibleFrames: Int) async throws -> URL {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("motion-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
    return try await VideoEditorProjectMediaFixtures.makeVideo(
      in: dir, name: "moving.mov", seconds: 1.5, movingPatchFrames: visibleFrames
    )
  }
}
