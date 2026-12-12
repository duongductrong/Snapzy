//
//  VideoEditorSnapzyProjectAudioPackagingTests.swift
//  SnapzyTests
//
//  `.snapzy` coverage for the editor features added alongside multi-track audio: imported and
//  detached audio clips are copied into the package and remapped on load, text overlays /
//  bookmarks / muted lanes round-trip, hostile audio entries are rejected, URLs follow a moved
//  package, and save / rename / Save As refuse unsafe concurrent states.
//

import AVFoundation
import CoreMedia
@testable import Snapzy
import XCTest

@MainActor
final class VideoEditorSnapzyProjectAudioPackagingTests: XCTestCase {
  private typealias Fixtures = VideoEditorProjectMediaFixtures
  private var tempDir: URL!

  override func setUpWithError() throws {
    tempDir = FileManager.default.temporaryDirectory
      .appendingPathComponent("SnapzyProjectAudioTests_\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
  }

  override func tearDownWithError() throws {
    VideoEditorManager.shared.closeAll()
    if let tempDir {
      try? FileManager.default.removeItem(at: tempDir)
    }
  }

  func testImportedAudio_isPackagedAndExportsAfterOriginalIsDeleted() async throws {
    let sources = try makeDirectory("Sources")
    let primary = try await Fixtures.makeVideo(in: sources, name: "primary.mov", seconds: 3)
    let music = try Fixtures.makeAudio(in: sources, name: "music.caf", seconds: 2)
    let state = try await makeState(primary)
    let added = await state.addAudioClip(url: music, at: 0.5)
    let musicClip = try XCTUnwrap(added)

    let pkg = tempDir.appendingPathComponent("Music.snapzy", isDirectory: true)
    let saved = try await SnapzyProjectPackage.saveAsync(state: state, to: pkg)
    XCTAssertNotNil(saved.manifest.audioClipRelativePaths[musicClip.id])
    try FileManager.default.removeItem(at: sources)

    let loaded = try await SnapzyProjectPackage.loadAsync(from: pkg)
    let restoredClip = try XCTUnwrap(loaded.sessionData.audioClips?.first { $0.id == musicClip.id })
    let restoredURL = try XCTUnwrap(restoredClip.fileURL)
    XCTAssertTrue(restoredURL.path.hasPrefix(pkg.standardizedFileURL.path))
    XCTAssertTrue(FileManager.default.fileExists(atPath: restoredURL.path))

    let restored = try await makeState(loaded.sessionData.sourceSnapshotURL, original: pkg, session: loaded.sessionData)
    XCTAssertTrue(restored.audioClips.contains { $0.id == musicClip.id })
    let exported = tempDir.appendingPathComponent("music_export.mp4")
    try await VideoEditorExporter.exportTrimmed(state: restored, to: exported) { _ in }
    XCTAssertTrue(FileManager.default.fileExists(atPath: exported.path))
  }

  func testDetachedAudioFromInsertedClip_sharesOneMediaCopyAndKeepsClipFields() async throws {
    let sources = try makeDirectory("Sources")
    let primary = try await Fixtures.makeVideo(in: sources, name: "primary.mov", seconds: 2)
    let broll = try await Fixtures.makeVideoWithAudio(in: sources, name: "broll.mov", seconds: 2)
    let state = try await makeState(primary)
    let insertedId = await state.insertClip(url: broll)
    let clipId = try XCTUnwrap(insertedId)
    let detached = await state.detachAudio(fromClipId: clipId)
    XCTAssertNotNil(detached)

    let pkg = tempDir.appendingPathComponent("Detached.snapzy", isDirectory: true)
    let saved = try await SnapzyProjectPackage.saveAsync(state: state, to: pkg)
    let videoRel = try XCTUnwrap(saved.manifest.secondaryClipRelativePaths[clipId])
    let audioRel = try XCTUnwrap(saved.manifest.audioClipRelativePaths.values.first)
    XCTAssertEqual(videoRel, audioRel, "Detached audio must reuse the inserted clip's packaged copy")
    let mediaFiles = try FileManager.default.contentsOfDirectory(atPath: pkg.appendingPathComponent("Media").path)
    XCTAssertEqual(mediaFiles.filter { $0.contains("broll") }.count, 1)

    let loaded = try await SnapzyProjectPackage.loadAsync(from: pkg)
    let videoClip = try XCTUnwrap(loaded.sessionData.clips.first { $0.id == clipId })
    XCTAssertTrue(videoClip.isAudioDetached)
  }

  func testTextOverlaysBookmarksAndMutedLanes_roundTrip() async throws {
    let primary = try await Fixtures.makeVideo(in: tempDir, name: "primary.mov", seconds: 3)
    let state = try await makeState(primary)
    let overlay = try XCTUnwrap(state.addTextOverlay(text: "Packaged title", at: 0.5))
    state.timelineBookmarks = [1.25]
    state.toggleAudioLaneMute(1)

    let pkg = tempDir.appendingPathComponent("Text.snapzy", isDirectory: true)
    _ = try SnapzyProjectPackage.save(state: state, to: pkg)
    let loaded = try SnapzyProjectPackage.load(from: pkg)

    XCTAssertEqual(loaded.sessionData.textOverlays?.first?.id, overlay.id)
    XCTAssertEqual(loaded.sessionData.textOverlays?.first?.text, "Packaged title")
    XCTAssertEqual(loaded.sessionData.timelineBookmarks ?? [], [1.25])
    XCTAssertEqual(loaded.sessionData.mutedAudioLanes ?? [], [1])
  }

  func testHostileManifest_rejectsUnmappedAndTraversalAudioPaths() async throws {
    let (pkg, _) = try await makeMusicProject("Hostile")
    let manifestURL = pkg.appendingPathComponent("manifest.json")
    let original = try Data(contentsOf: manifestURL)

    try rewriteManifest(manifestURL, from: original) { $0["audioClipRelativePaths"] = [String: String]() }
    XCTAssertThrowsError(try SnapzyProjectPackage.load(from: pkg)) { error in
      guard case .invalidPackageLayout = error as? SnapzyProjectPackageError else {
        return XCTFail("Unmapped audio must be rejected as invalidPackageLayout, got \(error)")
      }
    }

    try rewriteManifest(manifestURL, from: original) { json in
      let paths = json["audioClipRelativePaths"] as? [String: String] ?? [:]
      json["audioClipRelativePaths"] = paths.mapValues { _ in "../../outside.caf" }
    }
    XCTAssertThrowsError(try SnapzyProjectPackage.load(from: pkg)) { error in
      guard case .invalidPackageLayout = error as? SnapzyProjectPackageError else {
        return XCTFail("Traversal must be rejected as invalidPackageLayout, got \(error)")
      }
    }

    // A mapped clip never keeps the manifest's own URL (e.g. a remote one): it is remapped.
    try rewriteManifest(manifestURL, from: original) { json in
      var edit = json["editState"] as? [String: Any] ?? [:]
      var clips = edit["audioClips"] as? [[String: Any]] ?? []
      for index in clips.indices {
        clips[index]["source"] = ["file": ["url": "https://example.invalid/track.caf"]]
      }
      edit["audioClips"] = clips
      json["editState"] = edit
    }
    let remapped = try SnapzyProjectPackage.load(from: pkg)
    let urls = (remapped.sessionData.audioClips ?? []).compactMap(\.fileURL)
    XCTAssertFalse(urls.isEmpty)
    XCTAssertTrue(urls.allSatisfy { $0.isFileURL && $0.path.hasPrefix(pkg.standardizedFileURL.path) })
  }

  func testMissingPackagedAudio_failsLoad_andResaveFallsBackToPreviousPackageCopy() async throws {
    let (pkg, state) = try await makeMusicProject("Fallback")
    let packaged = try XCTUnwrap(SnapzyProjectPackage.load(from: pkg).sessionData.audioClips?.compactMap(\.fileURL).first)

    // Original music file is gone, but the previous package still holds a copy: re-save works.
    try FileManager.default.removeItem(at: tempDir.appendingPathComponent("music.caf"))
    let pkg2 = tempDir.appendingPathComponent("Fallback2.snapzy", isDirectory: true)
    let resaved = try SnapzyProjectPackage.save(state: state, existingPackageURL: pkg, to: pkg2)
    XCTAssertEqual(resaved.manifest.audioClipRelativePaths.count, 1)

    try FileManager.default.removeItem(at: packaged)
    XCTAssertThrowsError(try SnapzyProjectPackage.load(from: pkg)) { error in
      guard case .audioMediaMissing = error as? SnapzyProjectPackageError else {
        return XCTFail("Expected audioMediaMissing, got \(error)")
      }
    }
    XCTAssertNoThrow(try SnapzyProjectPackage.load(from: pkg2))
  }

  func testMovedPackage_rebindsAudioClipsSourceAndPrimaryAudioURLs() async throws {
    let primary = try await Fixtures.makeVideo(in: tempDir, name: "primary.mov", seconds: 2)
    let music = try Fixtures.makeAudio(in: tempDir, name: "music.caf", seconds: 1)
    let state = try await makeState(primary)
    _ = await state.addAudioClip(url: music)
    let pkgA = tempDir.appendingPathComponent("A.snapzy", isDirectory: true)
    _ = try SnapzyProjectPackage.save(state: state, to: pkgA)

    let loadedA = try SnapzyProjectPackage.load(from: pkgA)
    let opened = try await makeState(loadedA.sessionData.sourceSnapshotURL, original: pkgA, session: loadedA.sessionData)
    let pkgB = tempDir.appendingPathComponent("B.snapzy", isDirectory: true)
    try FileManager.default.moveItem(at: pkgA, to: pkgB)
    let loadedB = try SnapzyProjectPackage.load(from: pkgB)
    opened.rebindProjectMediaURLs(from: loadedB.sessionData, newPackageURL: pkgB)

    let prefix = pkgB.standardizedFileURL.path
    XCTAssertTrue(opened.sourceURL.path.hasPrefix(prefix))
    XCTAssertTrue(opened.audioClips.compactMap(\.fileURL).allSatisfy { $0.path.hasPrefix(prefix) })
    XCTAssertFalse(opened.audioClips.compactMap(\.fileURL).isEmpty)
    XCTAssertTrue(VideoEditorExportSnapshot(state: opened).primaryAudioSourceURL.path.hasPrefix(prefix))
  }

  func testRenameIsRefusedWhileSaving_andSaveAsCannotReplaceAnotherOpenWindow() async throws {
    let primary = try await Fixtures.makeVideo(in: tempDir, name: "primary.mov", seconds: 2)
    let state = try await makeState(primary)
    let pkgA = tempDir.appendingPathComponent("WindowA.snapzy", isDirectory: true)
    let pkgB = tempDir.appendingPathComponent("WindowB.snapzy", isDirectory: true)
    _ = try SnapzyProjectPackage.save(state: state, to: pkgA)
    _ = try SnapzyProjectPackage.save(state: state, to: pkgB)

    let controllerA = try XCTUnwrap(VideoEditorManager.shared.openProjectSync(at: pkgA))
    let controllerB = try XCTUnwrap(VideoEditorManager.shared.openProjectSync(at: pkgB))
    XCTAssertFalse(controllerA === controllerB)

    controllerA.projectContext.isSavingProject = true
    XCTAssertThrowsError(try controllerA.projectContext.onRenameProject?("Renamed")) { error in
      XCTAssertEqual(error as? SnapzyProjectPackageError, .renameWhileSaving)
    }
    controllerA.projectContext.isSavingProject = false
    XCTAssertTrue(FileManager.default.fileExists(atPath: pkgA.path))

    XCTAssertThrowsError(try controllerB.performSaveProjectPackageSync(to: pkgA)) { error in
      guard case .projectOpenInAnotherWindow = error as? SnapzyProjectPackageError else {
        return XCTFail("Expected projectOpenInAnotherWindow, got \(error)")
      }
    }
    XCTAssertTrue(VideoEditorManager.shared.isProjectOpenInAnotherWindow(pkgA, excluding: controllerB))
    XCTAssertFalse(VideoEditorManager.shared.isProjectOpenInAnotherWindow(pkgA, excluding: controllerA))
  }

  // MARK: - Helpers

  private func makeMusicProject(_ name: String) async throws -> (URL, VideoEditorState) {
    let primary = try await Fixtures.makeVideo(in: tempDir, name: "primary.mov", seconds: 2)
    let music = try Fixtures.makeAudio(in: tempDir, name: "music.caf", seconds: 1)
    let state = try await makeState(primary)
    _ = await state.addAudioClip(url: music)
    let pkg = tempDir.appendingPathComponent("\(name).snapzy", isDirectory: true)
    _ = try SnapzyProjectPackage.save(state: state, to: pkg)
    return (pkg, state)
  }

  private func makeDirectory(_ name: String) throws -> URL {
    let url = tempDir.appendingPathComponent(name, isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
  }

  private func makeState(
    _ url: URL,
    original: URL? = nil,
    session: VideoEditorSessionData? = nil
  ) async throws -> VideoEditorState {
    let state = if let original, let session {
      VideoEditorState(url: url, originalURL: original, sessionData: session)
    } else {
      VideoEditorState(url: url)
    }
    addTeardownBlock { @MainActor in state.cancelPendingPerformanceWork() }
    await state.loadMetadata()
    return state
  }

  private func rewriteManifest(_ url: URL, from data: Data, _ mutate: (inout [String: Any]) -> Void) throws {
    var json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    mutate(&json)
    try JSONSerialization.data(withJSONObject: json).write(to: url)
  }
}
