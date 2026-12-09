//
//  SandboxFileAccessManagerTests.swift
//  SnapzyTests
//
//  Regression tests for issue #846: export bookmark following a deleted folder into the Trash.
//

import XCTest
@testable import Snapzy

@MainActor
final class SandboxFileAccessManagerTests: XCTestCase {
  private var defaults: UserDefaults!
  private var resetCount = 0
  private var cleanup: [URL] = []

  override func setUp() {
    super.setUp()
    defaults = UserDefaultsFactory.make()
    resetCount = 0
  }

  override func tearDown() async throws {
    for url in cleanup { try? FileManager.default.removeItem(at: url) }
    cleanup = []
    try await super.tearDown()
  }

  private func makeManager(isSandboxed: Bool) -> SandboxFileAccessManager {
    SandboxFileAccessManager(
      defaults: defaults,
      isSandboxed: isSandboxed,
      onExportLocationReset: { [weak self] _ in self?.resetCount += 1 }
    )
  }

  private func makeTempDirectory(named name: String = UUID().uuidString) throws -> URL {
    let url = FileManager.default.temporaryDirectory
      .appendingPathComponent("SnapzyTests_FileAccess_\(name)", isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    cleanup.append(url)
    return url
  }

  // MARK: - Trash detection

  func testIsInsideTrash_detectsUserAndVolumeTrashPaths() {
    XCTAssertTrue(SandboxFileAccessManager.isInsideTrash(URL(fileURLWithPath: "/Users/me/.Trash/Snapzy")))
    XCTAssertTrue(SandboxFileAccessManager.isInsideTrash(URL(fileURLWithPath: "/Volumes/X/.Trashes/501/Snapzy")))
  }

  func testIsInsideTrash_acceptsOrdinaryFolders() {
    XCTAssertFalse(SandboxFileAccessManager.isInsideTrash(URL(fileURLWithPath: "/Users/me/Desktop/Snapzy")))
    XCTAssertFalse(SandboxFileAccessManager.isInsideTrash(URL(fileURLWithPath: "/Users/me/Trash-notes")))
  }

  func testIsInsideTrash_detectsRealTrashedFolder() throws {
    let home = FileManager.default.homeDirectoryForCurrentUser
    let folder = home.appendingPathComponent("SnapzyTrashTest-\(UUID().uuidString.prefix(8))", isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    var trashed: NSURL?
    do {
      try FileManager.default.trashItem(at: folder, resultingItemURL: &trashed)
    } catch {
      try? FileManager.default.removeItem(at: folder)
      throw XCTSkip("Trash unavailable in this environment: \(error)")
    }
    defer { if let url = trashed as URL? { try? FileManager.default.removeItem(at: url) } }

    let trashedURL = try XCTUnwrap(trashed as URL?)
    XCTAssertTrue(SandboxFileAccessManager.isInsideTrash(trashedURL))
  }

  // MARK: - Unsandboxed: path is the source of truth

  func testUnsandboxed_ignoresBookmarkAndUsesPath() throws {
    let folder = try makeTempDirectory()
    defaults.set(folder.path, forKey: PreferencesKeys.exportLocation)
    defaults.set(Data([0x01, 0x02]), forKey: PreferencesKeys.exportLocationBookmark)

    let manager = makeManager(isSandboxed: false)

    XCTAssertEqual(manager.resolvedExportDirectoryURL().standardizedFileURL, folder.standardizedFileURL)
    XCTAssertNil(defaults.data(forKey: PreferencesKeys.exportLocationBookmark), "stale bookmark should be dropped")
    XCTAssertEqual(resetCount, 0)
  }

  func testUnsandboxed_setExportDirectoryStoresPathOnly() throws {
    let folder = try makeTempDirectory()
    let manager = makeManager(isSandboxed: false)

    XCTAssertTrue(manager.setExportDirectory(folder))

    XCTAssertEqual(defaults.string(forKey: PreferencesKeys.exportLocation), folder.standardizedFileURL.path)
    XCTAssertNil(defaults.data(forKey: PreferencesKeys.exportLocationBookmark))
  }

  func testUnsandboxed_importedExportLocationWinsOverOldBookmark() throws {
    let oldFolder = try makeTempDirectory(named: "old")
    let importedFolder = try makeTempDirectory(named: "imported")
    let manager = makeManager(isSandboxed: false)
    XCTAssertTrue(manager.setExportDirectory(oldFolder))
    defaults.set(Data([0x09]), forKey: PreferencesKeys.exportLocationBookmark)

    // Config importer only writes the path.
    defaults.set(importedFolder.path, forKey: PreferencesKeys.exportLocation)

    XCTAssertEqual(manager.resolvedExportDirectoryURL().standardizedFileURL, importedFolder.standardizedFileURL)
  }

  // MARK: - Self-healing

  func testPersistedTrashPathResetsToDefaultWithNotice() {
    defaults.set("/Users/me/.Trash/Snapzy", forKey: PreferencesKeys.exportLocation)
    let manager = makeManager(isSandboxed: false)

    manager.ensureExportLocationInitialized()

    XCTAssertEqual(defaults.string(forKey: PreferencesKeys.exportLocation), manager.defaultExportDirectory.path)
    XCTAssertEqual(resetCount, 1)
  }

  func testValidPathDoesNotTriggerReset() throws {
    let folder = try makeTempDirectory()
    defaults.set(folder.path, forKey: PreferencesKeys.exportLocation)
    let manager = makeManager(isSandboxed: false)

    manager.ensureExportLocationInitialized()

    XCTAssertEqual(defaults.string(forKey: PreferencesKeys.exportLocation), folder.path)
    XCTAssertEqual(resetCount, 0)
  }

  func testEmptyPathInitializesDefaultWithoutNotice() {
    let manager = makeManager(isSandboxed: false)

    manager.ensureExportLocationInitialized()

    XCTAssertEqual(defaults.string(forKey: PreferencesKeys.exportLocation), manager.defaultExportDirectory.path)
    XCTAssertEqual(resetCount, 0)
  }

  func testSetExportDirectoryRejectsTrashFolder() {
    let manager = makeManager(isSandboxed: false)
    let trashFolder = URL(fileURLWithPath: "/Users/me/.Trash/Snapzy", isDirectory: true)

    XCTAssertFalse(manager.setExportDirectory(trashFolder))
    XCTAssertNil(defaults.string(forKey: PreferencesKeys.exportLocation))
  }

  // MARK: - Sandboxed: bookmark that resolves into the Trash

  func testSandboxed_bookmarkFollowingFolderIntoTrashIsNotPersisted() throws {
    let home = FileManager.default.homeDirectoryForCurrentUser
    let folder = home.appendingPathComponent("SnapzyBookmarkTest-\(UUID().uuidString.prefix(8))", isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let bookmark = try folder.bookmarkData(
      options: .withSecurityScope,
      includingResourceValuesForKeys: nil,
      relativeTo: nil
    )
    var trashed: NSURL?
    do {
      try FileManager.default.trashItem(at: folder, resultingItemURL: &trashed)
    } catch {
      try? FileManager.default.removeItem(at: folder)
      throw XCTSkip("Trash unavailable in this environment: \(error)")
    }
    defer { if let url = trashed as URL? { try? FileManager.default.removeItem(at: url) } }

    defaults.set(folder.path, forKey: PreferencesKeys.exportLocation)
    defaults.set(bookmark, forKey: PreferencesKeys.exportLocationBookmark)
    let manager = makeManager(isSandboxed: true)

    let resolved = manager.resolvedExportDirectoryURL()

    XCTAssertFalse(SandboxFileAccessManager.isInsideTrash(resolved))
    XCTAssertFalse(defaults.string(forKey: PreferencesKeys.exportLocation)?.contains(".Trash") ?? false)
    XCTAssertNil(defaults.data(forKey: PreferencesKeys.exportLocationBookmark))
    XCTAssertEqual(resetCount, 1)
  }
}
