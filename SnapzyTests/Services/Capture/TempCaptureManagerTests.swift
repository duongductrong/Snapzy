//
//  TempCaptureManagerTests.swift
//  SnapzyTests
//
//  Unit tests for TempCaptureManager file lifecycle management.
//

import XCTest
@testable import Snapzy

@MainActor
final class TempCaptureManagerTests: XCTestCase {

  private final class FakeSandboxFileAccess: SandboxFileAccessing {
    let exportDirectory: URL

    init(exportDirectory: URL) {
      self.exportDirectory = exportDirectory
    }

    func resolvedExportDirectoryURL() -> URL {
      exportDirectory
    }

    func beginAccessingURL(_ targetURL: URL) -> SandboxFileAccessManager.ScopedAccess {
      SandboxFileAccessManager.ScopedAccess(
        url: targetURL,
        accessURL: targetURL,
        didStartAccessing: false
      )
    }
  }

  private var fakePreferences: FakePreferencesProvider!
  private var fakeFileAccess: FakeSandboxFileAccess!
  private var defaults: UserDefaults!
  private var manager: TempCaptureManager!
  private var testFiles: [URL] = []

  override func setUp() {
    super.setUp()
    fakePreferences = FakePreferencesProvider()
    let exportDirectory = FileManager.default.temporaryDirectory
      .appendingPathComponent("SnapzyTests_Export_\(UUID().uuidString)", isDirectory: true)
    try? FileManager.default.createDirectory(at: exportDirectory, withIntermediateDirectories: true)
    fakeFileAccess = FakeSandboxFileAccess(exportDirectory: exportDirectory)
    defaults = UserDefaultsFactory.make()
    manager = TempCaptureManager(
      preferences: fakePreferences,
      fileAccess: fakeFileAccess,
      defaults: defaults
    )
    testFiles.append(exportDirectory)
  }

  override func tearDown() async throws {
    // Clean up any test files created in temp directory
    for url in testFiles {
      try? FileManager.default.removeItem(at: url)
    }
    testFiles.removeAll()
    try await super.tearDown()
  }

  /// Create a test file in the temp capture directory.
  private func createTempTestFile(
    name: String = "test_\(UUID().uuidString).png"
  ) throws -> URL {
    let url = manager.tempCaptureDirectory.appendingPathComponent(name)
    try FileManager.default.createDirectory(
      at: url.deletingLastPathComponent(),
      withIntermediateDirectories: true
    )
    try Data("test".utf8).write(to: url)
    testFiles.append(url)
    return url
  }

  /// Create a test file in an arbitrary directory.
  private func createExternalTestFile() throws -> URL {
    let dir = FileManager.default.temporaryDirectory
      .appendingPathComponent("SnapzyTests_External_\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let url = dir.appendingPathComponent("external_file.png")
    try Data("test".utf8).write(to: url)
    testFiles.append(dir) // Clean up dir
    return url
  }

  // MARK: - isTempFile

  func testIsTempFile_fileInTempDir_returnsTrue() throws {
    let url = try createTempTestFile()
    XCTAssertTrue(manager.isTempFile(url))
  }

  func testIsTempFile_fileOutsideTempDir_returnsFalse() throws {
    let url = try createExternalTestFile()
    XCTAssertFalse(manager.isTempFile(url))
  }

  func testIsTempFile_nonexistentFileInTempDir_stillReturnsTrue() {
    let url = manager.tempCaptureDirectory.appendingPathComponent("nonexistent.png")
    // isTempFile checks path prefix, not file existence
    XCTAssertTrue(manager.isTempFile(url))
  }

  func testIsTempFile_siblingPathWithSamePrefix_returnsFalse() throws {
    let siblingDir = URL(fileURLWithPath: manager.tempCaptureDirectory.path + "_Sibling", isDirectory: true)
    try FileManager.default.createDirectory(at: siblingDir, withIntermediateDirectories: true)
    let url = siblingDir.appendingPathComponent("not_temp.png")
    try Data("test".utf8).write(to: url)
    testFiles.append(siblingDir)

    XCTAssertFalse(manager.isTempFile(url))
  }

  // MARK: - saveToExportLocation

  func testSaveToExportLocation_nestedTempFile_preservesRelativeSubfolder() throws {
    let tempURL = try createTempTestFile(name: "Shots/May/nested.png")
    testFiles.append(manager.tempCaptureDirectory.appendingPathComponent("Shots", isDirectory: true))

    let savedURL = manager.saveToExportLocation(tempURL: tempURL)

    let expectedURL = fakeFileAccess.exportDirectory
      .appendingPathComponent("Shots/May/nested.png")
    XCTAssertEqual(savedURL?.path, expectedURL.path)
    XCTAssertTrue(FileManager.default.fileExists(atPath: expectedURL.path))
    XCTAssertFalse(FileManager.default.fileExists(atPath: tempURL.path))
    XCTAssertFalse(
      FileManager.default.fileExists(
        atPath: manager.tempCaptureDirectory.appendingPathComponent("Shots").path
      )
    )
  }

  // MARK: - deleteTempFile

  func testDeleteTempFile_removesFileFromDisk() throws {
    let url = try createTempTestFile()
    XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))

    manager.deleteTempFile(at: url)

    XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
    testFiles.removeAll { $0 == url } // Already deleted
  }

  func testDeleteTempFile_nonTempFile_noOp() throws {
    let url = try createExternalTestFile()
    let existedBefore = FileManager.default.fileExists(atPath: url.path)

    manager.deleteTempFile(at: url)

    // File should still exist — not in temp dir
    XCTAssertTrue(existedBefore)
    XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))
  }

  func testDeleteTempFile_nestedTempFile_prunesEmptySubfolders() throws {
    let url = try createTempTestFile(name: "DeleteMe/May/nested.png")
    let rootSubfolder = manager.tempCaptureDirectory.appendingPathComponent("DeleteMe", isDirectory: true)
    testFiles.append(rootSubfolder)

    manager.deleteTempFile(at: url)

    XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
    XCTAssertFalse(FileManager.default.fileExists(atPath: rootSubfolder.path))
  }

  func testDeleteTempFile_nonexistentFile_doesNotCrash() {
    let url = manager.tempCaptureDirectory.appendingPathComponent("ghost_\(UUID().uuidString).png")
    // Should complete without crash
    manager.deleteTempFile(at: url)
  }

  // MARK: - makeRecoveredRecordingURL

  func testMakeRecoveredRecordingURL_returnsURLInTempDir() {
    let sourceURL = URL(fileURLWithPath: "/tmp/recording.mov")
    let recoveredURL = manager.makeRecoveredRecordingURL(for: sourceURL)

    XCTAssertTrue(
      manager.isTempFile(recoveredURL),
      "Recovered URL should be in temp capture directory"
    )
    XCTAssertEqual(recoveredURL.pathExtension, "mov")
  }

  func testMakeRecoveredRecordingURL_preservesExtension() {
    let sourceURL = URL(fileURLWithPath: "/tmp/clip.mp4")
    let recoveredURL = manager.makeRecoveredRecordingURL(for: sourceURL)

    XCTAssertEqual(recoveredURL.pathExtension, "mp4")
  }

  func testMakeRecoveredRecordingURL_noExtension_defaultsToMov() {
    let sourceURL = URL(fileURLWithPath: "/tmp/recording")
    let recoveredURL = manager.makeRecoveredRecordingURL(for: sourceURL)

    XCTAssertEqual(recoveredURL.pathExtension, "mov")
  }

  func testMakeRecoveredRecordingURL_uniqueNames() {
    let sourceURL = URL(fileURLWithPath: "/tmp/recording.mov")
    let url1 = manager.makeRecoveredRecordingURL(for: sourceURL)

    // Create the first file so the next call must find a unique name
    try? Data("test".utf8).write(to: url1)
    testFiles.append(url1)

    let url2 = manager.makeRecoveredRecordingURL(for: sourceURL)
    XCTAssertNotEqual(url1.lastPathComponent, url2.lastPathComponent)
    testFiles.append(url2)
  }

  // MARK: - resolveSaveDirectory

  func testResolveSaveDirectory_autoSaveOn_returnsExportDir() {
    // Ensure auto-save is enabled for screenshots
    fakePreferences.setAction(.save, for: .screenshot, enabled: true)

    let exportDir = FileManager.default.temporaryDirectory
      .appendingPathComponent("SnapzyTests_Export_\(UUID().uuidString)")

    let result = manager.resolveSaveDirectory(
      for: .screenshot,
      exportDirectory: exportDir
    )

    XCTAssertEqual(result, exportDir)
  }

  func testResolveSaveDirectory_autoSaveOff_returnsTempDir() {
    // Disable auto-save for screenshots
    fakePreferences.setAction(.save, for: .screenshot, enabled: false)

    let exportDir = FileManager.default.temporaryDirectory
      .appendingPathComponent("SnapzyTests_Export_\(UUID().uuidString)")

    let result = manager.resolveSaveDirectory(
      for: .screenshot,
      exportDirectory: exportDir
    )

    XCTAssertEqual(result, manager.tempCaptureDirectory)
  }

  // MARK: - tempCaptureDirectory

  func testTempCaptureDirectory_exists() {
    XCTAssertTrue(FileManager.default.fileExists(atPath: manager.tempCaptureDirectory.path))
  }

  func testTempCaptureDirectory_isInAppSupport() {
    let path = manager.tempCaptureDirectory.path
    XCTAssertTrue(
      path.contains("Application Support/Snapzy/Captures")
        || path.contains("Snapzy_Captures"),
      "Temp directory should be in App Support or fallback: \(path)"
    )
  }

  // MARK: - RecordingSavePlan

  func testRecordingSavePlan_structure() throws {
    let exportDir = FileManager.default.temporaryDirectory
      .appendingPathComponent("SnapzyTests_Export_\(UUID().uuidString)")

    let plan = try manager.makeRecordingSavePlan(exportDirectory: exportDir)

    // Processing directory should exist
    XCTAssertTrue(FileManager.default.fileExists(atPath: plan.processingDirectory.path))

    // Clean up
    try? FileManager.default.removeItem(at: plan.processingDirectory)
  }

  func testRecordingSavePlan_autoSaveOn_finalDirIsExport() throws {
    fakePreferences.setAction(.save, for: .recording, enabled: true)

    let exportDir = FileManager.default.temporaryDirectory
      .appendingPathComponent("SnapzyTests_Export_\(UUID().uuidString)")

    let plan = try manager.makeRecordingSavePlan(exportDirectory: exportDir)
    XCTAssertEqual(plan.finalDirectory, exportDir)
    XCTAssertTrue(plan.autoSaveEnabled)

    try? FileManager.default.removeItem(at: plan.processingDirectory)
  }

  func testRecordingSavePlan_autoSaveOff_finalDirIsTemp() throws {
    fakePreferences.setAction(.save, for: .recording, enabled: false)

    let exportDir = FileManager.default.temporaryDirectory
      .appendingPathComponent("SnapzyTests_Export_\(UUID().uuidString)")

    let plan = try manager.makeRecordingSavePlan(exportDirectory: exportDir)
    XCTAssertEqual(plan.finalDirectory, manager.tempCaptureDirectory)
    XCTAssertFalse(plan.autoSaveEnabled)

    try? FileManager.default.removeItem(at: plan.processingDirectory)
  }

  // MARK: - deleteRecordingProcessingDirectory

  func testDeleteRecordingProcessingDirectory_validDir_removesIt() throws {
    let exportDir = FileManager.default.temporaryDirectory
      .appendingPathComponent("SnapzyTests_Export_\(UUID().uuidString)")

    let plan = try manager.makeRecordingSavePlan(exportDirectory: exportDir)
    XCTAssertTrue(FileManager.default.fileExists(atPath: plan.processingDirectory.path))

    manager.deleteRecordingProcessingDirectory(plan.processingDirectory)
    XCTAssertFalse(FileManager.default.fileExists(atPath: plan.processingDirectory.path))
  }

  func testDeleteRecordingProcessingDirectory_outsideRoot_noOp() {
    let outsideDir = FileManager.default.temporaryDirectory
      .appendingPathComponent("NotRecordingProcessing")
    try? FileManager.default.createDirectory(at: outsideDir, withIntermediateDirectories: true)

    manager.deleteRecordingProcessingDirectory(outsideDir)

    // Should still exist — not inside the recording processing root
    XCTAssertTrue(FileManager.default.fileExists(atPath: outsideDir.path))
    try? FileManager.default.removeItem(at: outsideDir)
  }

  // MARK: - cleanupOrphanedFiles

  func testCleanupOrphanedFiles_whenHistoryLookupFails_preservesExpiredTempFiles() throws {
    let isolatedTempDir = FileManager.default.temporaryDirectory
      .resolvingSymlinksInPath()
      .appendingPathComponent("SnapzyTests_IsolatedCaptures_\(UUID().uuidString)", isDirectory: true)
    testFiles.append(isolatedTempDir)

    for historyEnabled in [true, false] {
      defaults.set(historyEnabled, forKey: PreferencesKeys.historyEnabled)
      defaults.set(7, forKey: PreferencesKeys.historyRetentionDays)

      let failingManager = TempCaptureManager(
        preferences: fakePreferences,
        fileAccess: fakeFileAccess,
        defaults: defaults,
        tempCaptureDirectory: isolatedTempDir,
        referencedHistoryPaths: { nil }
      )
      let expiredFile = isolatedTempDir.appendingPathComponent("expired_\(historyEnabled).png")
      try Data("stale".utf8).write(to: expiredFile)
      try FileManager.default.setAttributes(
        [.modificationDate: Date(timeIntervalSinceNow: -86_400 * 30)],
        ofItemAtPath: expiredFile.path
      )

      failingManager.cleanupOrphanedFiles()

      XCTAssertTrue(
        FileManager.default.fileExists(atPath: expiredFile.path),
        "Failed history lookup must preserve temp captures (historyEnabled=\(historyEnabled))"
      )
    }
  }

  func testCleanupOrphanedFiles_whenHistoryLookupSucceeds_deletesOnlyUnreferencedExpiredFiles() throws {
    let isolatedTempDir = FileManager.default.temporaryDirectory
      .resolvingSymlinksInPath()
      .appendingPathComponent("SnapzyTests_IsolatedCaptures_\(UUID().uuidString)", isDirectory: true)
    testFiles.append(isolatedTempDir)
    try FileManager.default.createDirectory(at: isolatedTempDir, withIntermediateDirectories: true)

    let referencedFile = isolatedTempDir.appendingPathComponent("referenced.png")
    let protectedFile = isolatedTempDir.appendingPathComponent("protected.png")
    let recentFile = isolatedTempDir.appendingPathComponent("recent.png")
    let orphanFile = isolatedTempDir.appendingPathComponent("orphan.png")
    let expiredDate = Date(timeIntervalSinceNow: -86_400 * 30)

    for url in [referencedFile, protectedFile, recentFile, orphanFile] {
      try Data("capture".utf8).write(to: url)
    }
    for url in [referencedFile, protectedFile, orphanFile] {
      try FileManager.default.setAttributes([.modificationDate: expiredDate], ofItemAtPath: url.path)
    }

    defaults.set(true, forKey: PreferencesKeys.historyEnabled)
    defaults.set(7, forKey: PreferencesKeys.historyRetentionDays)

    XCTAssertTrue(CaptureFileLifetime.shared.retain(protectedFile))
    defer { CaptureFileLifetime.shared.release(protectedFile) }

    var lookupCount = 0
    let isolatedManager = TempCaptureManager(
      preferences: fakePreferences,
      fileAccess: fakeFileAccess,
      defaults: defaults,
      tempCaptureDirectory: isolatedTempDir,
      referencedHistoryPaths: {
        lookupCount += 1
        return [referencedFile.path]
      }
    )

    isolatedManager.cleanupOrphanedFiles()

    XCTAssertEqual(lookupCount, 1, "Startup cleanup should batch history lookup into one query")
    XCTAssertTrue(FileManager.default.fileExists(atPath: referencedFile.path))
    XCTAssertTrue(FileManager.default.fileExists(atPath: protectedFile.path))
    XCTAssertTrue(FileManager.default.fileExists(atPath: recentFile.path))
    XCTAssertFalse(FileManager.default.fileExists(atPath: orphanFile.path))
  }
}
