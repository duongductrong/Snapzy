import Foundation
import XCTest
@testable import Snapzy

@MainActor
final class StagedMediaExportTests: XCTestCase {
  func testFailedSessionCommitRestoresOriginal() async throws {
    try await withExistingFile { export in
      try Data("edited".utf8).write(to: export.renderURL)
      do {
        try await export.publish {
          XCTAssertEqual(try Data(contentsOf: export.destination), Data("edited".utf8))
          throw CocoaError(.fileWriteOutOfSpace)
        }
        XCTFail("Expected session write failure")
      } catch CocoaError.fileWriteOutOfSpace {}
      XCTAssertEqual(try Data(contentsOf: export.destination), Data("original".utf8))
    }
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
}
