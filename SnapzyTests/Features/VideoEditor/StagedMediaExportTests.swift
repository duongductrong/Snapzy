import AVFoundation
import CoreMedia
import Foundation
import ImageIO
@testable import Snapzy
import UniformTypeIdentifiers
import XCTest

@MainActor
final class StagedMediaExportTests: XCTestCase {
  func testFailedSessionCommitRestoresOriginal() async throws {
    try await withExistingFile { export in
      let originalDate = Date(timeIntervalSince1970: 1_700_000_000.25)
      try FileManager.default.setAttributes(
        [.modificationDate: originalDate],
        ofItemAtPath: export.destination.path
      )
      let beforeAttrs = try FileManager.default.attributesOfItem(atPath: export.destination.path)
      let beforeTimestamp = (beforeAttrs[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
      let beforeMtimeMs = Int64((beforeTimestamp * 1000).rounded())

      try Data("edited-payload".utf8).write(to: export.renderURL)
      do {
        try await export.publish {
          XCTAssertEqual(try Data(contentsOf: export.destination), Data("edited-payload".utf8))
          throw CocoaError(.fileWriteOutOfSpace)
        }
        XCTFail("Expected session write failure")
      } catch CocoaError.fileWriteOutOfSpace {}

      XCTAssertEqual(try Data(contentsOf: export.destination), Data("original".utf8))
      let afterAttrs = try FileManager.default.attributesOfItem(atPath: export.destination.path)
      let afterTimestamp = (afterAttrs[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
      let afterMtimeMs = Int64((afterTimestamp * 1000).rounded())
      XCTAssertEqual(afterMtimeMs, beforeMtimeMs)
      XCTAssertEqual(afterAttrs[.size] as? NSNumber, beforeAttrs[.size] as? NSNumber)
    }
  }

  func testFailedSessionCommitPreservesExistingVideoEditorSession() async throws {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    let sessionsDir = root.appendingPathComponent("Sessions", isDirectory: true)
    try fm.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: root) }

    let store = VideoEditorSessionStore(rootDirectory: sessionsDir)
    let masterURL = root.appendingPathComponent("master.mov")
    let destination = root.appendingPathComponent("video.mov")
    try Data("master-bytes".utf8).write(to: masterURL)
    try Data("first-render".utf8).write(to: destination)

    let firstSession = VideoEditorSessionData(sourceSnapshotURL: masterURL, isMuted: true)
    XCTAssertTrue(store.persist(firstSession, for: destination))
    XCTAssertNotNil(store.load(for: destination))

    let export = StagedMediaExport(destination: destination)
    defer { export.discard() }
    try Data("second-render-failed".utf8).write(to: export.renderURL)

    do {
      try await export.publish {
        XCTAssertEqual(try Data(contentsOf: destination), Data("second-render-failed".utf8))
        throw VideoEditorSessionStore.StoreError.packageUnavailable
      }
      XCTFail("Expected session persistence failure")
    } catch VideoEditorSessionStore.StoreError.packageUnavailable {}

    XCTAssertEqual(try Data(contentsOf: destination), Data("first-render".utf8))
    let restoredSession = try XCTUnwrap(store.load(for: destination))
    XCTAssertEqual(restoredSession.isMuted, true)
  }

  func testSuccessfulCommitKeepsEditedBytes() async throws {
    try await withExistingFile { export in
      try Data("edited".utf8).write(to: export.renderURL)
      try await export.publish {}
      XCTAssertEqual(try Data(contentsOf: export.destination), Data("edited".utf8))
    }
  }

  func testIncompleteRenderLeavesExistingCopyAlone() async throws {
    try await withExistingFile { export in
      try Data().write(to: export.renderURL)
      do {
        try await export.publish()
        XCTFail("Unexpected empty export")
      } catch CocoaError.fileReadCorruptFile {}
      XCTAssertEqual(try Data(contentsOf: export.destination), Data("original".utf8))
    }
  }

  func testCancelledPublishLeavesExistingCopyAlone() async throws {
    try await withExistingFile { export in
      try Data("edited".utf8).write(to: export.renderURL)
      let task = Task { @MainActor in
        withUnsafeCurrentTask { $0?.cancel() }
        try await export.publish()
      }
      do {
        try await task.value
        XCTFail("Expected CancellationError")
      } catch is CancellationError {}
      XCTAssertEqual(try Data(contentsOf: export.destination), Data("original".utf8))
    }
  }

  func testFailedSessionCommitWhenDestinationMissingCleansUpAndRethrowsOriginalError() async throws {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    try fm.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: root) }

    let destination = root.appendingPathComponent("missing.mov")
    let export = StagedMediaExport(destination: destination)
    try Data("edited".utf8).write(to: export.renderURL)

    do {
      try await export.publish {
        XCTAssertEqual(try Data(contentsOf: destination), Data("edited".utf8))
        throw CocoaError(.fileWriteOutOfSpace)
      }
      XCTFail("Expected original session write error")
    } catch CocoaError.fileWriteOutOfSpace {}

    export.discard()
    XCTAssertFalse(fm.fileExists(atPath: destination.path))
    XCTAssertEqual(try fm.contentsOfDirectory(atPath: root.path), [])
  }

  func testExtensionlessDestinationStagesAndRollsBackCleanly() async throws {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    try fm.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: root) }

    let destination = root.appendingPathComponent("video")
    try Data("original".utf8).write(to: destination)
    let export = StagedMediaExport(destination: destination)
    XCTAssertFalse(export.renderURL.lastPathComponent.hasSuffix("."))

    try Data("edited".utf8).write(to: export.renderURL)
    do {
      try await export.publish {
        throw CocoaError(.fileWriteOutOfSpace)
      }
      XCTFail("Expected session write failure")
    } catch CocoaError.fileWriteOutOfSpace {}

    export.discard()
    XCTAssertEqual(try Data(contentsOf: destination), Data("original".utf8))
    XCTAssertEqual(try fm.contentsOfDirectory(atPath: root.path), ["video"])
  }

  func testFailedRestorePreservesBackupFile() async throws {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    try fm.createDirectory(at: root, withIntermediateDirectories: true)
    defer {
      try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: root.path)
      try? fm.removeItem(at: root)
    }

    let destination = root.appendingPathComponent("video.mov")
    try Data("original".utf8).write(to: destination)
    let export = StagedMediaExport(destination: destination)
    try Data("edited".utf8).write(to: export.renderURL)

    do {
      try await export.publish {
        try fm.setAttributes([.posixPermissions: 0o555], ofItemAtPath: root.path)
        throw CocoaError(.fileWriteOutOfSpace)
      }
      XCTFail("Expected restore error")
    } catch {
      XCTAssertNotNil(error)
    }

    try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: root.path)
    let entries = try fm.contentsOfDirectory(atPath: root.path)
    let backupName = try XCTUnwrap(entries.first { $0.hasPrefix(".original-") && $0.hasSuffix(".mov") })
    XCTAssertEqual(
      try Data(contentsOf: root.appendingPathComponent(backupName)),
      Data("original".utf8)
    )
  }

  func testPersistSessionAfterCommit_secondEditReloadsCanonicalSessionIntoCache() async throws {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    let sessionsDir = root.appendingPathComponent("Sessions", isDirectory: true)
    try fm.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: root) }

    let targetURL = try await VideoEditorProjectMediaFixtures.makeVideo(in: root, name: "target.mov", seconds: 2)
    let externalMasterURL = try await VideoEditorProjectMediaFixtures.makeVideo(
      in: root,
      name: "external-master.mov",
      seconds: 2
    )
    defer { VideoEditorManager.shared.clearSessionData(for: targetURL) }

    let metadata = RecordingMetadata(
      captureSize: CGSize(width: 320, height: 180),
      samplesPerSecond: 30,
      mouseSamples: [],
      audioSourceURL: externalMasterURL
    )
    let initialSession = VideoEditorSessionData(
      sourceSnapshotURL: externalMasterURL,
      recordingMetadata: metadata
    )

    let controller = VideoEditorWindowController(url: targetURL, sessionData: initialSession)
    defer { controller.window?.close() }
    let state = try XCTUnwrap(controller.editorState)
    await state.loadMetadata()

    let store = VideoEditorSessionStore(rootDirectory: sessionsDir)
    try await controller.persistSessionAfterCommit(
      for: state,
      preparedSource: nil,
      sessionStore: store
    )

    let cached = try XCTUnwrap(VideoEditorManager.shared.getSessionData(for: targetURL))
    XCTAssertTrue(
      cached.sourceSnapshotURL.standardizedFileURL.path.hasPrefix(sessionsDir.standardizedFileURL.path + "/"),
      "Second edit must reload canonical session snapshot inside the store directory"
    )
    XCTAssertEqual(cached.recordingMetadata?.audioSourceURL, cached.sourceSnapshotURL)
  }

  func testPersistSessionAfterCommit_failureLeavesCacheUntouched() async throws {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    try fm.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: root) }

    let targetURL = try await VideoEditorProjectMediaFixtures.makeVideo(in: root, name: "target.mov", seconds: 2)
    let masterURL = try await VideoEditorProjectMediaFixtures.makeVideo(in: root, name: "master.mov", seconds: 2)
    defer { VideoEditorManager.shared.clearSessionData(for: targetURL) }

    let initialSession = VideoEditorSessionData(sourceSnapshotURL: masterURL, isMuted: false)
    VideoEditorManager.shared.saveSessionData(initialSession, for: targetURL)

    let controller = VideoEditorWindowController(url: targetURL, sessionData: initialSession)
    defer { controller.window?.close() }
    let state = try XCTUnwrap(controller.editorState)
    await state.loadMetadata()
    state.isMuted = true

    // Using a regular file as rootDirectory forces VideoEditorSessionStore.persistOffMain to fail.
    let invalidStoreRoot = root.appendingPathComponent("not-a-directory")
    try Data("block".utf8).write(to: invalidStoreRoot)
    let failingStore = VideoEditorSessionStore(rootDirectory: invalidStoreRoot)

    do {
      try await controller.persistSessionAfterCommit(
        for: state,
        preparedSource: nil,
        sessionStore: failingStore
      )
      XCTFail("Expected packageUnavailable")
    } catch VideoEditorSessionStore.StoreError.packageUnavailable {}

    let cached = try XCTUnwrap(VideoEditorManager.shared.getSessionData(for: targetURL))
    XCTAssertEqual(cached.isMuted, false)
  }

  func testGIFResizerFailedSessionCommitRestoresOriginalGIF() async throws {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    try fm.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: root) }

    let gifURL = try makeGIF(at: root.appendingPathComponent("clip.gif"), size: CGSize(width: 40, height: 20))
    let originalBytes = try Data(contentsOf: gifURL)

    do {
      try await GIFResizer.resize(
        sourceURL: gifURL,
        targetSize: CGSize(width: 20, height: 10),
        outputURL: gifURL,
        persistSession: {
          let meta = try XCTUnwrap(GIFResizer.metadata(for: gifURL))
          XCTAssertEqual(meta.width, 20)
          XCTAssertEqual(meta.height, 10)
          throw CocoaError(.fileWriteOutOfSpace)
        }
      ) { _ in }
      XCTFail("Expected session persist failure")
    } catch CocoaError.fileWriteOutOfSpace {}

    XCTAssertEqual(try Data(contentsOf: gifURL), originalBytes)
    XCTAssertEqual(try fm.contentsOfDirectory(atPath: root.path), ["clip.gif"])
  }

  func testVideoExporterFailedSessionCommitRestoresOriginalVideo() async throws {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    try fm.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: root) }

    let videoURL = try await VideoEditorProjectMediaFixtures.makeVideo(in: root, name: "clip.mov", seconds: 3)
    let originalBytes = try Data(contentsOf: videoURL)

    let state = VideoEditorState(url: videoURL)
    addTeardownBlock { @MainActor in state.cancelPendingPerformanceWork() }
    await state.loadMetadata()
    state.trimEnd = CMTime(seconds: 1.0, preferredTimescale: 600)

    do {
      try await VideoEditorExporter.exportTrimmed(
        state: state,
        to: videoURL,
        persistSession: {
          let replacedDuration = try await AVURLAsset(url: videoURL).load(.duration)
          XCTAssertLessThan(CMTimeGetSeconds(replacedDuration), 2.0)
          throw CocoaError(.fileWriteOutOfSpace)
        }
      ) { _ in }
      XCTFail("Expected session persist failure")
    } catch CocoaError.fileWriteOutOfSpace {}

    XCTAssertEqual(try Data(contentsOf: videoURL), originalBytes)
    XCTAssertEqual(try fm.contentsOfDirectory(atPath: root.path), ["clip.mov"])
  }

  func testMoveSession_replacesExistingTargetDirectoryAtomically() throws {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    let sessionsDir = root.appendingPathComponent("Sessions", isDirectory: true)
    try fm.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: root) }

    let store = VideoEditorSessionStore(rootDirectory: sessionsDir)
    let oldURL = root.appendingPathComponent("old.mov")
    let newURL = root.appendingPathComponent("new.mov")
    let oldMaster = root.appendingPathComponent("old-master.mov")
    let newMaster = root.appendingPathComponent("new-master.mov")
    try Data("old-rendered".utf8).write(to: oldURL)
    try Data("new-rendered".utf8).write(to: newURL)
    try Data("old-master-bytes".utf8).write(to: oldMaster)
    try Data("new-master-bytes".utf8).write(to: newMaster)

    XCTAssertTrue(store.persist(VideoEditorSessionData(sourceSnapshotURL: oldMaster, isMuted: true), for: oldURL))
    XCTAssertTrue(store.persist(VideoEditorSessionData(sourceSnapshotURL: newMaster, isMuted: false), for: newURL))

    XCTAssertTrue(store.moveSession(from: oldURL, to: newURL))
    let moved = try XCTUnwrap(store.load(for: newURL))
    XCTAssertEqual(moved.isMuted, true)
    XCTAssertEqual(try Data(contentsOf: moved.sourceSnapshotURL), Data("old-master-bytes".utf8))
    XCTAssertNil(store.load(for: oldURL))
  }

  private func withExistingFile(_ test: (StagedMediaExport) async throws -> Void) async throws {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    try fm.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: root) }
    let export = StagedMediaExport(destination: root.appendingPathComponent("video.mov"))
    try Data("original".utf8).write(to: export.destination)
    try await test(export)
    export.discard()
    XCTAssertEqual(try fm.contentsOfDirectory(atPath: root.path), ["video.mov"])
  }

  private func makeGIF(at url: URL, size: CGSize) throws -> URL {
    let destination = try XCTUnwrap(
      CGImageDestinationCreateWithURL(url as CFURL, UTType.gif.identifier as CFString, 2, nil)
    )
    CGImageDestinationSetProperties(destination, [
      kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0],
    ] as CFDictionary)

    for index in 0 ..< 2 {
      let context = try XCTUnwrap(CGContext(
        data: nil,
        width: Int(size.width),
        height: Int(size.height),
        bitsPerComponent: 8,
        bytesPerRow: 0,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
      ))
      context.setFillColor(CGColor(red: CGFloat(index) * 0.5, green: 0.4, blue: 0.8, alpha: 1))
      context.fill(CGRect(origin: .zero, size: size))
      let image = try XCTUnwrap(context.makeImage())
      CGImageDestinationAddImage(destination, image, [
        kCGImagePropertyGIFDictionary: [
          kCGImagePropertyGIFDelayTime: 0.1,
          kCGImagePropertyGIFUnclampedDelayTime: 0.1,
        ],
      ] as CFDictionary)
    }
    XCTAssertTrue(CGImageDestinationFinalize(destination))
    return url
  }
}
