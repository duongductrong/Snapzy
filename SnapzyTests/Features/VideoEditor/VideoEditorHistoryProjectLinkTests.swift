//
//  VideoEditorHistoryProjectLinkTests.swift
//  SnapzyTests
//
//  Tests for soft-linking Capture History video records to `.snapzy` project packages:
//  - Legacy v3 -> v4 SQLite migration safety (existing users keep all records intact)
//  - Automatic linking on Save Project, live rename, and Save Project As (even after reopen)
//  - Bookmark resolution & self-healing when a `.snapzy` package is moved/renamed in Finder
//  - Missing/trashed project detection, original-video escape hatch, and Unlink
//  - Preservation of `.snapzy` user documents when deleting History records
//  - Preservation of committed `VideoEditorSessionStore` sidecars & clean capture close behavior
//

import Foundation
import GRDB
@testable import Snapzy
import XCTest

@MainActor
final class VideoEditorHistoryProjectLinkTests: XCTestCase {
  private var tempDir: URL!
  private var defaults: UserDefaults!
  private var defaultsSuiteName: String!

  override func setUpWithError() throws {
    try super.setUpWithError()
    tempDir = FileManager.default.temporaryDirectory
      .appendingPathComponent("HistoryProjectLinkTests_\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)

    defaultsSuiteName = "SnapzyTests.HistoryProjectLink.\(UUID().uuidString)"
    defaults = UserDefaults(suiteName: defaultsSuiteName)
    defaults.removePersistentDomain(forName: defaultsSuiteName)
    defaults.set(true, forKey: PreferencesKeys.historyEnabled)
    CaptureHistoryStore.shared.userDefaults = defaults

    CaptureHistoryStore.shared.removeAll()
    CaptureHistoryStore.shared.refreshRecords()
  }

  override func tearDownWithError() throws {
    VideoEditorManager.shared.closeAll()
    CaptureHistoryStore.shared.removeAll()
    CaptureHistoryStore.shared.refreshRecords()
    CaptureHistoryStore.shared.userDefaults = .standard
    if let defaultsSuiteName {
      UserDefaults.standard.removePersistentDomain(forName: defaultsSuiteName)
    }
    if let tempDir {
      try? FileManager.default.removeItem(at: tempDir)
    }
    try super.tearDownWithError()
  }

  // MARK: - 1. Backward-Compatible v3 -> v4 SQLite Migration

  func testDatabaseMigrationV4_preservesLegacyV3CaptureHistoryRecords() throws {
    let dbURL = tempDir.appendingPathComponent("legacy-v3.db")

    // Seed a database matching the exact pre-PR-#818 v3 schema and migration history.
    let legacyPool = try DatabasePool(path: dbURL.path)
    var legacyMigrator = DatabaseMigrator()
    legacyMigrator.registerMigration("v1_createCloudUploadRecords") { db in
      try db.create(table: "cloudUploadRecord") { t in
        t.column("id", .text).primaryKey()
        t.column("fileName", .text).notNull()
        t.column("publicURL", .text).notNull()
        t.column("key", .text).notNull()
        t.column("fileSize", .integer).notNull()
        t.column("uploadedAt", .datetime).notNull()
        t.column("providerType", .text).notNull()
        t.column("expireTime", .text).notNull()
        t.column("contentType", .text)
      }
      try db.create(index: "idx_cloudUploadRecord_uploadedAt", on: "cloudUploadRecord", columns: ["uploadedAt"])
      try db.create(index: "idx_cloudUploadRecord_key", on: "cloudUploadRecord", columns: ["key"])
    }
    legacyMigrator.registerMigration("v2_createCaptureHistoryRecords") { db in
      try db.create(table: "captureHistoryRecord") { t in
        t.column("id", .text).primaryKey()
        t.column("filePath", .text).notNull()
        t.column("fileName", .text).notNull()
        t.column("captureType", .text).notNull()
        t.column("fileSize", .integer).notNull()
        t.column("capturedAt", .datetime).notNull()
        t.column("width", .integer)
        t.column("height", .integer)
        t.column("duration", .double)
        t.column("thumbnailPath", .text)
        t.column("isDeleted", .boolean).notNull().defaults(to: false)
      }
      try db.create(index: "idx_captureHistory_type", on: "captureHistoryRecord", columns: ["captureType"])
      try db.create(index: "idx_captureHistory_capturedAt", on: "captureHistoryRecord", columns: ["capturedAt"])
      try db.create(index: "idx_captureHistory_deleted", on: "captureHistoryRecord", columns: ["isDeleted"])
    }
    legacyMigrator.registerMigration("v3_addCloudUploadDeleteURL") { db in
      try db.alter(table: "cloudUploadRecord") { t in
        t.add(column: "deleteURL", .text)
      }
    }
    try legacyMigrator.migrate(legacyPool)

    let legacyVideoID = UUID()
    let legacyShotID = UUID()
    try legacyPool.write { db in
      try db.execute(
        sql: """
          INSERT INTO captureHistoryRecord
            (id, filePath, fileName, captureType, fileSize, capturedAt, width, height, duration, thumbnailPath, isDeleted)
          VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
          """,
        arguments: [
          legacyVideoID.uuidString,
          "/tmp/legacy-recording.mov",
          "legacy-recording.mov",
          "video",
          2048,
          Date(timeIntervalSince1970: 1_700_000_000),
          1920,
          1080,
          12.5,
          nil,
          false,
        ]
      )
      try db.execute(
        sql: """
          INSERT INTO captureHistoryRecord
            (id, filePath, fileName, captureType, fileSize, capturedAt, width, height, duration, thumbnailPath, isDeleted)
          VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
          """,
        arguments: [
          legacyShotID.uuidString,
          "/tmp/legacy-shot.png",
          "legacy-shot.png",
          "screenshot",
          512,
          Date(timeIntervalSince1970: 1_700_000_100),
          800,
          600,
          nil,
          nil,
          false,
        ]
      )
    }

    // Reopen through production `DatabaseManager.openDatabase(at:)` -> runs v4 migration in place.
    let upgradedManager = try DatabaseManager.openDatabase(at: dbURL)
    let records = try upgradedManager.dbPool.read { db in
      try CaptureHistoryRecord.order(Column("capturedAt").asc).fetchAll(db)
    }

    XCTAssertEqual(records.count, 2, "Upgrading from v3 to v4 must preserve every existing history row")
    XCTAssertEqual(records[0].id, legacyVideoID)
    XCTAssertEqual(records[0].filePath, "/tmp/legacy-recording.mov")
    XCTAssertEqual(records[0].captureType, .video)
    XCTAssertNil(records[0].projectPath)
    XCTAssertNil(records[0].projectBookmarkData)
    XCTAssertFalse(records[0].hasLinkedProject)

    XCTAssertEqual(records[1].id, legacyShotID)
    XCTAssertEqual(records[1].captureType, .screenshot)
    XCTAssertNil(records[1].projectPath)
  }

  // MARK: - 2. Save Project, Rename, Save Project As, and Bookmark Relocation

  func testSaveProject_linksHistoryRecordAndTracksRenameSaveAsAndFinderMove() async throws {
    let videoURL = try await VideoEditorProjectMediaFixtures.makeVideo(
      in: tempDir,
      name: "demo_capture.mov",
      seconds: 2
    )
    CaptureHistoryStore.shared.addCapture(url: videoURL, captureType: .video, duration: 2)
    CaptureHistoryStore.shared.refreshRecords()

    let initialRecord = try XCTUnwrap(CaptureHistoryStore.shared.record(forFilePath: videoURL.path))
    XCTAssertEqual(
      HistoryWindowController.shared.resolveOpenAction(for: initialRecord),
      .openCaptureFile,
      "Unlinked legacy videos must keep opening the capture file"
    )

    // 1) Open capture, promote to `.snapzy` -> History record is automatically linked.
    let captureController = VideoEditorWindowController(url: videoURL)
    let captureState = try XCTUnwrap(captureController.editorState)
    await captureState.loadMetadata()
    _ = captureState.addZoom(at: 0.5)

    let projectV1 = tempDir.appendingPathComponent("DemoV1.snapzy", isDirectory: true)
    _ = try captureController.performSaveProjectPackageSync(to: projectV1)
    captureController.window?.close()

    CaptureHistoryStore.shared.refreshRecords()
    let linkedV1 = try XCTUnwrap(CaptureHistoryStore.shared.record(forFilePath: videoURL.path))
    XCTAssertTrue(linkedV1.hasLinkedProject)
    XCTAssertEqual(
      linkedV1.storedProjectURL?.standardizedFileURL,
      projectV1.standardizedFileURL
    )
    XCTAssertNotNil(linkedV1.projectBookmarkData)
    XCTAssertEqual(
      HistoryWindowController.shared.resolveOpenAction(for: linkedV1),
      .openProject(projectV1.standardizedFileURL)
    )
    XCTAssertEqual(
      HistoryWindowController.shared.resolveOpenAction(for: linkedV1, preferLinkedProject: false),
      .openCaptureFile,
      "Explicit Edit Original Video must bypass the linked project"
    )

    // 2) Reopen directly as a `.snapzy` project (simulating a fresh app session with `originCaptureURL == nil`),
    //    live-rename it, and verify the History record follows the rename.
    let reopened = try XCTUnwrap(VideoEditorManager.shared.openProjectSync(at: projectV1))
    let reopenedState = try XCTUnwrap(reopened.editorState)
    await reopenedState.loadMetadata()
    XCTAssertEqual(reopened.saveShortcutAction, .saveProject)

    try reopened.projectContext.onRenameProject?("DemoRenamed")
    let renamedURL = tempDir.appendingPathComponent("DemoRenamed.snapzy", isDirectory: true)
    CaptureHistoryStore.shared.refreshRecords()
    let linkedAfterRename = try XCTUnwrap(CaptureHistoryStore.shared.record(forFilePath: videoURL.path))
    XCTAssertEqual(
      linkedAfterRename.storedProjectURL?.standardizedFileURL,
      renamedURL.standardizedFileURL
    )

    // 3) Save Project As to a brand-new location -> History record updates to the latest project.
    let projectV2 = tempDir.appendingPathComponent("DemoV2.snapzy", isDirectory: true)
    _ = try reopened.performSaveProjectPackageSync(to: projectV2)
    VideoEditorManager.shared.closeAll()

    CaptureHistoryStore.shared.refreshRecords()
    let linkedV2 = try XCTUnwrap(CaptureHistoryStore.shared.record(forFilePath: videoURL.path))
    XCTAssertEqual(
      linkedV2.storedProjectURL?.standardizedFileURL,
      projectV2.standardizedFileURL
    )

    // 4) Move `.snapzy` externally (simulating Finder move/rename) -> bookmark resolves & self-heals DB!
    let movedDir = tempDir.appendingPathComponent("MovedInFinder", isDirectory: true)
    try FileManager.default.createDirectory(at: movedDir, withIntermediateDirectories: true)
    let movedProjectURL = movedDir.appendingPathComponent("ClientFinal.snapzy", isDirectory: true)
    try FileManager.default.moveItem(at: projectV2, to: movedProjectURL)

    let resolvedAfterMove = HistoryWindowController.shared.resolveOpenAction(for: linkedV2)
    guard case .openProject(let resolvedURL) = resolvedAfterMove else {
      return XCTFail("Expected bookmark resolution to locate moved project, got \(resolvedAfterMove)")
    }
    XCTAssertEqual(
      resolvedURL.standardizedFileURL.resolvingSymlinksInPath(),
      movedProjectURL.standardizedFileURL.resolvingSymlinksInPath()
    )

    CaptureHistoryStore.shared.refreshRecords()
    let healedRecord = try XCTUnwrap(CaptureHistoryStore.shared.record(forFilePath: videoURL.path))
    XCTAssertEqual(
      healedRecord.storedProjectURL?.standardizedFileURL.resolvingSymlinksInPath(),
      movedProjectURL.standardizedFileURL.resolvingSymlinksInPath(),
      "Stored projectPath should self-heal after Finder relocation"
    )

    // 5) Moving the underlying capture file (temp -> export promotion) must keep the project link intact.
    let promotedVideoURL = tempDir.appendingPathComponent("demo_capture_exported.mov")
    try FileManager.default.moveItem(at: videoURL, to: promotedVideoURL)
    let movedCount = CaptureHistoryStore.shared.updateFilePath(from: videoURL.path, to: promotedVideoURL.path)
    XCTAssertEqual(movedCount, 1)

    CaptureHistoryStore.shared.refreshRecords()
    let promotedRecord = try XCTUnwrap(CaptureHistoryStore.shared.record(forFilePath: promotedVideoURL.path))
    XCTAssertEqual(
      promotedRecord.storedProjectURL?.standardizedFileURL.resolvingSymlinksInPath(),
      movedProjectURL.standardizedFileURL.resolvingSymlinksInPath()
    )

    // 6) Deleting the `.snapzy` package reports `.missingLinkedProject` instead of crashing or opening stale data.
    try FileManager.default.removeItem(at: movedProjectURL)
    XCTAssertEqual(
      HistoryWindowController.shared.resolveOpenAction(for: promotedRecord),
      .missingLinkedProject(displayName: "ClientFinal.snapzy", hasOriginalFile: true)
    )

    // 7) Unlinking clears the reference cleanly back to `.openCaptureFile`.
    XCTAssertTrue(CaptureHistoryStore.shared.updateProjectLink(id: promotedRecord.id, projectURL: nil))
    CaptureHistoryStore.shared.refreshRecords()
    let unlinked = try XCTUnwrap(CaptureHistoryStore.shared.record(forFilePath: promotedVideoURL.path))
    XCTAssertFalse(unlinked.hasLinkedProject)
    XCTAssertEqual(HistoryWindowController.shared.resolveOpenAction(for: unlinked), .openCaptureFile)
  }

  // MARK: - 3. User Data Protection: Delete History Never Trashes `.snapzy`, Committed Session Survives

  func testDeleteHistoryRecord_neverDeletesLinkedSnapzyPackage() async throws {
    let videoURL = try await VideoEditorProjectMediaFixtures.makeVideo(
      in: tempDir,
      name: "ephemeral_capture.mov",
      seconds: 2
    )
    CaptureHistoryStore.shared.addCapture(url: videoURL, captureType: .video, duration: 2)
    CaptureHistoryStore.shared.refreshRecords()

    let controller = VideoEditorWindowController(url: videoURL)
    let state = try XCTUnwrap(controller.editorState)
    await state.loadMetadata()
    let userProjectURL = tempDir.appendingPathComponent("ImportantUserProject.snapzy", isDirectory: true)
    _ = try controller.performSaveProjectPackageSync(to: userProjectURL)
    controller.window?.close()

    CaptureHistoryStore.shared.refreshRecords()
    let record = try XCTUnwrap(CaptureHistoryStore.shared.record(forFilePath: videoURL.path))
    XCTAssertTrue(record.hasLinkedProject)

    let deletedCount = HistoryWindowController.shared.deleteRecords([record], asksConfirmation: false)
    XCTAssertEqual(deletedCount, 1)
    XCTAssertTrue(
      FileManager.default.fileExists(atPath: userProjectURL.path),
      "Deleting a History record must never delete or trash the user's .snapzy project package"
    )
    XCTAssertTrue(
      FileManager.default.fileExists(atPath: userProjectURL.appendingPathComponent("manifest.json").path)
    )
  }

  func testSavingSnapzyProject_preservesCommittedSessionAndDiscardedCaptureEditsDoNotPersist() async throws {
    let videoURL = try await VideoEditorProjectMediaFixtures.makeVideo(
      in: tempDir,
      name: "committed_session.mov",
      seconds: 2
    )
    defer { VideoEditorSessionStore.shared.deleteSession(for: videoURL) }

    // 1) Closing a capture with unsaved edits must NOT silently write a draft into VideoEditorSessionStore.
    do {
      let controller = VideoEditorWindowController(url: videoURL)
      let state = try XCTUnwrap(controller.editorState)
      await state.loadMetadata()
      _ = state.addZoom(at: 0.4)
      XCTAssertTrue(state.hasUnsavedChanges)
      controller.window?.close()
    }
    XCTAssertNil(
      VideoEditorSessionStore.shared.load(for: videoURL),
      "Closing a capture without saving must not silently persist discarded edits"
    )

    // 2) An existing committed VideoEditorSessionStore sidecar must survive when saving a `.snapzy` project.
    let authorState = VideoEditorState(url: videoURL)
    defer { authorState.cancelPendingPerformanceWork() }
    await authorState.loadMetadata()
    _ = authorState.addZoom(at: 0.6)
    let committedSnapshot = VideoEditorSessionData.snapshot(
      from: authorState,
      sourceSnapshotURL: videoURL
    )
    XCTAssertTrue(VideoEditorSessionStore.shared.persist(committedSnapshot, for: videoURL))
    XCTAssertNotNil(VideoEditorSessionStore.shared.load(for: videoURL))

    let controller = VideoEditorWindowController(
      url: videoURL,
      sessionData: VideoEditorSessionStore.shared.load(for: videoURL)
    )
    let state = try XCTUnwrap(controller.editorState)
    await state.loadMetadata()
    let pkgURL = tempDir.appendingPathComponent("PreservesCommitted.snapzy", isDirectory: true)
    _ = try controller.performSaveProjectPackageSync(to: pkgURL)
    controller.window?.close()

    XCTAssertNotNil(
      VideoEditorSessionStore.shared.load(for: videoURL),
      "Promoting to .snapzy must not destroy an existing committed VideoEditorSessionStore master"
    )
  }

  func testTrashedProjectPackage_isTreatedAsMissing() async throws {
    let trashLikeDir = tempDir.appendingPathComponent(".Trash", isDirectory: true)
    try FileManager.default.createDirectory(at: trashLikeDir, withIntermediateDirectories: true)
    let trashedPackage = trashLikeDir.appendingPathComponent("Deleted.snapzy", isDirectory: true)
    try FileManager.default.createDirectory(at: trashedPackage, withIntermediateDirectories: true)

    let bookmark = CaptureHistoryRecord.makeProjectBookmarkData(for: trashedPackage)
    let resolved = CaptureHistoryRecord.resolveLinkedProject(
      projectPath: trashedPackage.path,
      projectBookmarkData: bookmark
    )
    XCTAssertNil(resolved, "Packages inside Trash must never be resolved as active linked projects")
  }
}
