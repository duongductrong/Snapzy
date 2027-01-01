//
//  CaptureFileRenameServiceTests.swift
//  SnapzyTests
//
//  Name validation, the no-overwrite rename, and the references that must
//  follow a renamed capture (#948).
//

import Foundation
import XCTest
@testable import Snapzy

@MainActor
final class CaptureFileRenameServiceTests: XCTestCase {
  private var directory: URL!
  private var defaults: UserDefaults!
  private var defaultsSuiteName: String!

  override func setUp() {
    super.setUp()
    defaultsSuiteName = "SnapzyTests.CaptureFileRenameServiceTests.\(UUID().uuidString)"
    defaults = UserDefaults(suiteName: defaultsSuiteName)
    defaults.set(true, forKey: PreferencesKeys.historyEnabled)
    CaptureHistoryStore.shared.userDefaults = defaults
    CaptureHistoryStore.shared.removeAll()

    directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("SnapzyTests_CaptureRename_\(UUID().uuidString)", isDirectory: true)
    try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
  }

  override func tearDown() {
    CaptureHistoryStore.shared.removeAll()
    CaptureHistoryStore.shared.userDefaults = .standard
    UserDefaults.standard.removePersistentDomain(forName: defaultsSuiteName)
    try? FileManager.default.removeItem(at: directory)
    super.tearDown()
  }

  // MARK: - destinationURL

  func testDestinationKeepsFolderAndExtension() throws {
    let source = directory.appendingPathComponent("Snapzy 2026-12-21.png")
    let destination = try CaptureFileRenameService.destinationURL(renaming: source, to: "  login bug  ")
    XCTAssertEqual(destination, directory.appendingPathComponent("login bug.png"))
  }

  func testDestinationDropsATypedCopyOfTheExtension() throws {
    let source = directory.appendingPathComponent("clip.mp4")
    let destination = try CaptureFileRenameService.destinationURL(renaming: source, to: "demo.MP4")
    XCTAssertEqual(destination.lastPathComponent, "demo.mp4")
  }

  func testDestinationNeverChangesTheExtension() throws {
    let source = directory.appendingPathComponent("loop.gif")
    let destination = try CaptureFileRenameService.destinationURL(renaming: source, to: "loop.png")
    XCTAssertEqual(destination.lastPathComponent, "loop.png.gif")
  }

  func testDestinationAcceptsUnicodeNames() throws {
    let source = directory.appendingPathComponent("a.png")
    let destination = try CaptureFileRenameService.destinationURL(renaming: source, to: "Ảnh lỗi đăng nhập 截图")
    XCTAssertEqual(destination.lastPathComponent, "Ảnh lỗi đăng nhập 截图.png")
  }

  func testDestinationRejectsInvalidNames() {
    let source = directory.appendingPathComponent("a.png")
    assertRename(source, "   ", throws: .emptyName)
    assertRename(source, ".png", throws: .emptyName)
    assertRename(source, ".hidden", throws: .invalidName)
    assertRename(source, "a/b", throws: .invalidName)
    assertRename(source, "a:b", throws: .invalidName)
    assertRename(source, "line\nbreak", throws: .invalidName)
    assertRename(source, String(repeating: "a", count: 252), throws: .nameTooLong)
    XCTAssertNoThrow(try CaptureFileRenameService.destinationURL(renaming: source, to: String(repeating: "a", count: 251)))
  }

  // MARK: - moveFile

  func testMoveFileRenamesOnDisk() throws {
    let source = try makeFile("shot.png", contents: "pixels")
    let destination = directory.appendingPathComponent("client.png")

    try CaptureFileRenameService.moveFile(at: source, to: destination)

    XCTAssertFalse(FileManager.default.fileExists(atPath: source.path))
    XCTAssertEqual(try String(contentsOf: destination, encoding: .utf8), "pixels")
  }

  func testMoveFileNeverOverwritesAnotherFile() throws {
    let source = try makeFile("shot.png", contents: "new")
    let existing = try makeFile("taken.png", contents: "keep me")

    XCTAssertThrowsError(try CaptureFileRenameService.moveFile(at: source, to: existing)) { error in
      XCTAssertEqual(error as? CaptureFileRenameError, .alreadyExists)
    }
    XCTAssertEqual(try String(contentsOf: existing, encoding: .utf8), "keep me")
    XCTAssertTrue(FileManager.default.fileExists(atPath: source.path))
  }

  func testMoveFileAllowsCaseOnlyRename() throws {
    let source = try makeFile("shot.png", contents: "pixels")
    let destination = directory.appendingPathComponent("Shot.png")

    try CaptureFileRenameService.moveFile(at: source, to: destination)

    let names = try FileManager.default.contentsOfDirectory(atPath: directory.path)
    XCTAssertEqual(names, ["Shot.png"])
  }

  func testMoveFileReportsAMissingSource() {
    let source = directory.appendingPathComponent("gone.png")
    XCTAssertThrowsError(
      try CaptureFileRenameService.moveFile(at: source, to: directory.appendingPathComponent("new.png"))
    ) { error in
      XCTAssertEqual(error as? CaptureFileRenameError, .sourceMissing)
    }
  }

  // MARK: - rename

  func testRenameMovesTheHistoryRecordAndTheCard() throws {
    let source = try makeFile("Snapzy capture.png", contents: "pixels")
    CaptureHistoryStore.shared.add(makeRecord(for: source))
    let quickAccess = FakeQuickAccessManager()

    let renamed = try CaptureFileRenameService.rename(source, to: "for-client", quickAccess: quickAccess)

    XCTAssertEqual(renamed.lastPathComponent, "for-client.png")
    XCTAssertTrue(FileManager.default.fileExists(atPath: renamed.path))
    let record = try XCTUnwrap(CaptureHistoryStore.shared.record(forFilePath: renamed.path))
    XCTAssertEqual(record.fileName, "for-client.png")
    XCTAssertTrue(record.fileExists)
    XCTAssertNil(CaptureHistoryStore.shared.record(forFilePath: source.path))
    XCTAssertEqual(quickAccess.replacedURLs.map(\.old), [source])
    XCTAssertEqual(quickAccess.replacedURLs.map(\.new), [renamed])
  }

  func testCaseOnlyRenameUpdatesHistory() throws {
    let source = try makeFile("shot.png", contents: "pixels")
    CaptureHistoryStore.shared.add(makeRecord(for: source))

    let renamed = try CaptureFileRenameService.rename(source, to: "Shot", quickAccess: nil)

    XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path), ["Shot.png"])
    let record = try XCTUnwrap(CaptureHistoryStore.shared.record(forFilePath: renamed.path))
    XCTAssertEqual(record.fileName, "Shot.png")
  }

  func testMoveFileNeverReplacesAHardLinkOfTheSameFile() throws {
    let source = try makeFile("shot.png", contents: "pixels")
    let link = directory.appendingPathComponent("link.png")
    try FileManager.default.linkItem(at: source, to: link)

    XCTAssertThrowsError(try CaptureFileRenameService.moveFile(at: source, to: link)) { error in
      XCTAssertEqual(error as? CaptureFileRenameError, .alreadyExists)
    }
    XCTAssertTrue(FileManager.default.fileExists(atPath: source.path))
  }

  func testRenameToTheSameNameChangesNothing() throws {
    let source = try makeFile("same.png", contents: "pixels")
    let quickAccess = FakeQuickAccessManager()

    let renamed = try CaptureFileRenameService.rename(source, to: "same", quickAccess: quickAccess)

    XCTAssertEqual(renamed, source)
    XCTAssertTrue(quickAccess.replacedURLs.isEmpty)
  }

  func testConfirmingThePrefilledNameKeepsTheExactFilename() throws {
    for fileName in ["page.png.png", "demo.MP4.mp4", "take .gif"] {
      let source = try makeFile(fileName, contents: "pixels")
      let prefilled = CaptureFileRenameService.editableName(for: source)
      let destination = try CaptureFileRenameService.destinationURL(renaming: source, to: prefilled)
      XCTAssertEqual(destination, source, fileName)
    }
  }

  func testUneditedNameCannotCollideWithAShorterFilename() throws {
    let source = try makeFile("report.png.png", contents: "original")
    _ = try makeFile("report.png", contents: "other")
    let quickAccess = FakeQuickAccessManager()
    let prefilled = CaptureFileRenameService.editableName(for: source)

    let renamed = try CaptureFileRenameService.rename(source, to: prefilled, quickAccess: quickAccess)

    XCTAssertEqual(renamed, source)
    XCTAssertTrue(quickAccess.replacedURLs.isEmpty)
  }

  func testFailedRenameLeavesHistoryAlone() throws {
    let source = try makeFile("shot.png", contents: "pixels")
    _ = try makeFile("taken.png", contents: "other")
    CaptureHistoryStore.shared.add(makeRecord(for: source))

    XCTAssertThrowsError(try CaptureFileRenameService.rename(source, to: "taken", quickAccess: nil))
    XCTAssertNotNil(CaptureHistoryStore.shared.record(forFilePath: source.path))
  }

  // MARK: - Helpers

  private func assertRename(
    _ source: URL,
    _ name: String,
    throws expected: CaptureFileRenameError,
    line: UInt = #line
  ) {
    XCTAssertThrowsError(try CaptureFileRenameService.destinationURL(renaming: source, to: name), line: line) { error in
      XCTAssertEqual(error as? CaptureFileRenameError, expected, line: line)
    }
  }

  private func makeFile(_ name: String, contents: String) throws -> URL {
    let url = directory.appendingPathComponent(name)
    try Data(contents.utf8).write(to: url)
    return url
  }

  private func makeRecord(for url: URL) -> CaptureHistoryRecord {
    CaptureHistoryRecord(
      id: UUID(),
      filePath: url.path,
      fileName: url.lastPathComponent,
      captureType: .screenshot,
      fileSize: 6,
      capturedAt: Date(),
      width: 1,
      height: 1,
      duration: nil,
      thumbnailPath: nil,
      isDeleted: false
    )
  }
}
