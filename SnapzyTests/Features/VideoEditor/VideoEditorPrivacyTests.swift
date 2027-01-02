//
//  VideoEditorPrivacyTests.swift
//  SnapzyTests
//

import AVFoundation
import CoreImage
import XCTest
@testable import Snapzy

@MainActor
final class VideoEditorPrivacyTests: XCTestCase {
  private let topLeft = CGRect(x: 0, y: 0, width: 0.5, height: 0.5)

  func testDrawingInZoomedPreviewMapsBackToTheOriginalPixels() {
    let geometry = VideoMaskGeometry(
      size: CGSize(width: 640, height: 360), zoom: 2, offset: CGSize(width: 128, height: 72)
    )
    let top = CGPoint(x: 64, y: 36)
    let bottom = CGPoint(x: 384, y: 216)
    let rect = geometry.selection(from: bottom, to: top)
    XCTAssertEqual(rect.minX, 0.2, accuracy: 0.0001)
    XCTAssertEqual(rect.minY, 0.2, accuracy: 0.0001)
    XCTAssertEqual(rect.width, 0.25, accuracy: 0.0001)
    XCTAssertEqual(rect.height, 0.25, accuracy: 0.0001)
    XCTAssertEqual(geometry.displayRect(rect).minX, top.x, accuracy: 0.0001)
    XCTAssertEqual(geometry.displayRect(rect).maxY, bottom.y, accuracy: 0.0001)
    let moved = geometry.translated(rect, by: CGSize(width: 2000, height: -1000))
    XCTAssertEqual(moved.maxX, 1, accuracy: 0.0001)
    XCTAssertEqual(moved.minY, 0, accuracy: 0.0001)
    XCTAssertFalse(geometry.usable(geometry.selection(from: top, to: top)))
  }

  func testProjectionAccountsForTrimSpeedAndEndExclusiveBoundaries() throws {
    let clip = TimelineClip(
      source: .primary, sourceDuration: 10, sourceStart: 2, sourceEnd: 8, slotStart: 0, slotEnd: 10
    )
    let mask = VideoEditorPrivacyMask(style: .blur, rect: topLeft, startTime: 1, duration: 5)
    let timeline = TimelineSequence.layout([clip])
    let map = TimelineSequenceMap(clips: [clip], speedSegments: [SpeedSegment(startTime: 2, duration: 2, rate: 2)])
    let source = try XCTUnwrap(mask.onSource(timeline[0]))
    XCTAssertEqual(source.startTime, 2)
    XCTAssertEqual(source.duration, 4)
    let projected = try XCTUnwrap(mask.onOutput(from: timeline, to: TimelineSequence.playableLayout([clip]), map: map).first)
    XCTAssertEqual(projected.startTime, 0)
    XCTAssertEqual(projected.duration, 3)
    XCTAssertTrue(projected.contains(0))
    XCTAssertFalse(projected.contains(3))
    XCTAssertEqual(mask.imageRect(in: CGRect(x: 10, y: 10, width: 200, height: 100)),
                   CGRect(x: 10, y: 60, width: 100, height: 50))
    XCTAssertEqual(mask.shifted(removing: [0...2, 4...5])?.duration, 3)
    XCTAssertNil(mask.shifted(removing: [0...7]))
  }

  func testMaskUndoAndRoundTripInProjectRecipe() async throws {
    let dir = try temporaryDirectory()
    let url = try await VideoEditorProjectMediaFixtures.makeVideo(in: dir, name: "edit.mov", seconds: 3)
    let state = VideoEditorState(url: url)
    defer { state.cancelPendingPerformanceWork() }
    await state.loadMetadata()
    state.seek(to: CMTime(seconds: 1, preferredTimescale: 600))
    let id = try XCTUnwrap(state.addPrivacyMask(.pixelate, rect: topLeft))
    XCTAssertEqual(state.privacyMasks.first?.duration ?? -1, 2, accuracy: 0.05)
    XCTAssertTrue(state.hasUnsavedChanges)
    XCTAssertNotNil(state.player.currentItem?.videoComposition)
    var mask = try XCTUnwrap(state.selectedPrivacyMask)
    mask.rect = CGRect(x: 0.2, y: 0.3, width: 0.9, height: 0.2)
    state.updatePrivacyMask(mask)
    XCTAssertEqual(state.privacyMasks.first?.rect.maxX, 1)
    state.undo()
    XCTAssertEqual(state.privacyMasks.first?.rect, topLeft)
    state.undo()
    XCTAssertTrue(state.privacyMasks.isEmpty)
    XCTAssertNil(state.player.currentItem?.videoComposition)
    state.redo()
    let session = VideoEditorSessionData.snapshot(from: state, sourceSnapshotURL: url)
    let json = try JSONEncoder().encode(PersistedVideoEditorEditState(sessionData: session))
    let saved = try JSONDecoder().decode(PersistedVideoEditorEditState.self, from: json)
    let recipe = saved.sessionData(sourceSnapshotURL: url, recordingMetadata: nil)
    XCTAssertEqual(recipe.privacyMasks, state.privacyMasks)
    let reopened = VideoEditorState(url: url, sessionData: recipe)
    defer { reopened.cancelPendingPerformanceWork() }
    await reopened.loadMetadata()
    XCTAssertFalse(reopened.sessionRestoreFailed)
    XCTAssertEqual(reopened.privacyMasks, state.privacyMasks)
    XCTAssertFalse(reopened.hasUnsavedChanges)
    state.removePrivacyMask(id: id)
    XCTAssertTrue(state.privacyMasks.isEmpty)
  }

  func testExportAndPreviewFilterOnlyTheMarkedAreaWithinEachTimeWindow() async throws {
    let dir = try temporaryDirectory()
    let source = try await VideoEditorProjectMediaFixtures.makeVideo(
      in: dir, name: "input.mov", seconds: 3, striped: true
    )
    let destination = dir.appendingPathComponent("output.mov")
    let state = VideoEditorState(url: source)
    defer { state.cancelPendingPerformanceWork() }
    await state.loadMetadata()
    state.privacyMasks = [
      .init(style: .blur, rect: topLeft, startTime: 0.5, duration: 0.5),
      .init(style: .pixelate, rect: topLeft, startTime: 1.5, duration: 0.5, strength: 0.7),
    ]
    XCTAssertTrue(VideoEditorExporter.needsComposition(VideoEditorExportSnapshot(state: state)))
    let preview = AVAssetImageGenerator(asset: state.asset)
    preview.videoComposition = try XCTUnwrap(state.player.currentItem?.videoComposition)
    try await VideoEditorExporter.exportTrimmed(state: state, to: destination) { _ in }
    let exported = AVAssetImageGenerator(asset: AVURLAsset(url: destination))
    for generator in [preview, exported] {
      generator.requestedTimeToleranceAfter = .zero
      generator.requestedTimeToleranceBefore = .zero
      for (time, active) in [(0.25, false), (0.75, true), (1.25, false), (1.75, true), (2.25, false)] {
        let (image, _) = try await generator.image(at: CMTime(seconds: time, preferredTimescale: 600))
        let filtered = try contrast(in: image, x: 0.1, y: 0.25)
        let beside = try contrast(in: image, x: 0.6, y: 0.25)
        let below = try contrast(in: image, x: 0.1, y: 0.75)
        XCTAssertGreaterThan(beside, 25, "side at \(time)")
        XCTAssertGreaterThan(below, 25, "bottom at \(time)")
        if active {
          XCTAssertLessThan(filtered, beside * 0.65, "Active mask at \(time)")
        } else {
          XCTAssertGreaterThan(filtered, beside * 0.8, "Inactive mask at \(time)")
        }
      }
    }
  }

  func testMaskStaysOnTheSameFrameThroughASpeedChangeAndAStill() async throws {
    let dir = try temporaryDirectory()
    let source = try await VideoEditorProjectMediaFixtures.makeVideo(
      in: dir, name: "speed-hold.mov", seconds: 3, striped: true
    )
    let destination = dir.appendingPathComponent("speed-hold-export.mov")
    let state = VideoEditorState(url: source)
    defer { state.cancelPendingPerformanceWork() }
    await state.loadMetadata()
    state.speedSegments = [SpeedSegment(startTime: 0, duration: 2, rate: 2)]
    state.privacyMasks = [.init(style: .blur, rect: topLeft, startTime: 0.7, duration: 0.45)]
    state.seek(to: CMTime(seconds: 1, preferredTimescale: 600))
    let id = try await state.insertFreezeFrame(duration: 0.5)
    state.resizeFreezeFrame(id: id, duration: 1.35)
    try await VideoEditorExporter.exportTrimmed(state: state, to: destination) { _ in }
    let result = AVURLAsset(url: destination)
    let duration = try await result.load(.duration)
    XCTAssertEqual(duration.seconds, 3.35, accuracy: 0.05)
    let generator = AVAssetImageGenerator(asset: result)
    generator.requestedTimeToleranceBefore = .zero
    generator.requestedTimeToleranceAfter = .zero
    // The original [0.7, 1.15) mask projects to [0.35, 1.925) including the hold.
    for (time, active) in [(0.15, false), (0.45, true), (0.7, true), (1.75, true), (2.15, false)] {
      let (image, _) = try await generator.image(at: CMTime(seconds: time, preferredTimescale: 600))
      let filtered = try contrast(in: image, x: 0.1, y: 0.25)
      let beside = try contrast(in: image, x: 0.6, y: 0.25)
      XCTAssertGreaterThan(beside, 25, "Unmasked pixels at \(time)")
      if active {
        XCTAssertLessThan(filtered, beside * 0.65, "Held mask at \(time)")
      } else {
        XCTAssertGreaterThan(filtered, beside * 0.8, "Unmasked at \(time)")
      }
    }
  }

  func testExportFollowsMotionAcrossSpeedAndHoldAndCoversLostFrames() async throws {
    let dir = try temporaryDirectory()
    let source = try await VideoEditorProjectMediaFixtures.makeVideo(
      in: dir, name: "moving-mask.mov", seconds: 3, striped: true
    )
    let state = VideoEditorState(url: source)
    defer { state.cancelPendingPerformanceWork() }
    await state.loadMetadata()
    let right = topLeft.offsetBy(dx: 0.5, dy: 0)
    let path = VideoEditorMaskMotion([
      .init(time: 0, rect: topLeft), .init(time: 0.5, rect: topLeft),
      .init(time: 1, rect: right), .init(time: 1.4, rect: right), .init(time: 1.6, rect: nil),
    ])
    state.privacyMasks = [.init(style: .blur, rect: topLeft, startTime: 0, duration: 3, motion: path)]
    state.speedSegments = [SpeedSegment(startTime: 0, duration: 3, rate: 2)]
    state.seek(to: CMTime(seconds: 1, preferredTimescale: 600))
    _ = try await state.insertFreezeFrame(duration: 0.6)
    let destination = dir.appendingPathComponent("motion-export.mov")
    try await VideoEditorExporter.exportTrimmed(state: state, to: destination) { _ in }
    let generator = AVAssetImageGenerator(asset: AVURLAsset(url: destination))
    generator.requestedTimeToleranceBefore = .zero
    generator.requestedTimeToleranceAfter = .zero
    // The still occupies 0.5 to 1.1 output seconds. Tracking is lost at 1.4.
    for (time, leftClear, rightClear) in [
      (0.1, false, true), (0.8, true, false), (1.2, true, false), (1.9, false, false),
    ] {
      let (image, _) = try await generator.image(at: CMTime(seconds: time, preferredTimescale: 600))
      XCTAssertEqual(try contrast(in: image, x: 0.1, y: 0.25) > 25, leftClear, "Left at \(time)")
      XCTAssertEqual(try contrast(in: image, x: 0.6, y: 0.25) > 25, rightClear, "Right at \(time)")
      XCTAssertEqual(try contrast(in: image, x: 0.6, y: 0.75) > 25, time < 1.4, "Bottom at \(time)")
    }
  }

  private func contrast(in image: CGImage, x: Double, y: Double) throws -> Double {
    let crop = try XCTUnwrap(image.cropping(to: CGRect(
      x: x * Double(image.width), y: y * Double(image.height), width: Double(image.width) * 0.3, height: 8
    )))
    var row = [UInt8](repeating: 0, count: 96)
    try row.withUnsafeMutableBytes { bytes in
      let context = try XCTUnwrap(CGContext(
        data: bytes.baseAddress, width: 96, height: 1, bitsPerComponent: 8, bytesPerRow: 96,
        space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue
      ))
      context.draw(crop, in: CGRect(x: 0, y: 0, width: 96, height: 1))
    }
    return zip(row, row.dropFirst()).reduce(0.0) { $0 + abs(Double($1.0) - Double($1.1)) } / 95
  }

  private func temporaryDirectory() throws -> URL {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("privacy-tests-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
    return dir
  }
}
