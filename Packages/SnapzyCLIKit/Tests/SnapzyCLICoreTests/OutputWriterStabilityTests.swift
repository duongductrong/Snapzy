import Foundation
import SnapzyCLICore
import SnapzyCLIProtocol
import XCTest

private final class ConcurrentWriter: FileManager, @unchecked Sendable {
  var newFile: URL?
  var failOnSource: URL?

  override func copyItem(at srcURL: URL, to dstURL: URL) throws {
    if srcURL == failOnSource { throw CocoaError(.fileWriteOutOfSpace) }
    try super.copyItem(at: srcURL, to: dstURL)
    if let newFile {
      self.newFile = nil
      try Data("other writer".utf8).write(to: newFile, options: .withoutOverwriting)
    }
  }
}

final class OutputWriterStabilityTests: XCTestCase {
  func testConcurrentOutputIsPreservedWithoutForce() throws {
    let fm = ConcurrentWriter()
    let dir = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    try fm.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: dir) }
    let source = dir.appendingPathComponent("staged.mov")
    let target = dir.appendingPathComponent("final.mov")
    try Data("capture".utf8).write(to: source)
    fm.newFile = target
    XCTAssertThrowsError(try OutputWriter(fileManager: fm).deliver(
      stagedPath: source.path, to: .file(target), force: false
    ))
    XCTAssertEqual(try String(contentsOf: target, encoding: .utf8), "other writer")
    XCTAssertTrue(fm.fileExists(atPath: source.path))
  }

  func testDeliveryToStagingDirectoryDoesNotDeleteRecording() throws {
    let fm = FileManager.default
    let dir = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    try fm.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: dir) }
    let source = dir.appendingPathComponent("sample.mov")
    try Data("capture".utf8).write(to: source)
    let path = try OutputWriter().deliver(stagedPath: source.path, to: .directory(dir), force: true)
    XCTAssertTrue(fm.fileExists(atPath: path), "Successful delivery must leave the reported file in place")
  }

  func testPartialFailureDoesNotListMissingFilesAsStaged() throws {
    let fm = FileManager.default
    let dir = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    try fm.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: dir) }
    let urls = ["first.png", "second.png"].map { dir.appendingPathComponent($0) }
    for url in urls { try Data("capture".utf8).write(to: url) }
    let files = urls.map { CLICapturedFile(path: $0.path, format: .png, width: 10, height: 10, scale: 1, bytes: 7) }
    let result = CLICaptureResult(files: files, durationMs: 1)
    let writer = ConcurrentWriter()
    writer.failOnSource = urls[1]
    let dest = dir.appendingPathComponent("out", isDirectory: true)
    XCTAssertThrowsError(try OutputWriter(fileManager: writer).apply(result, to: .directory(dest), force: false, writeStandardOutput: { _ in })) { error in
      guard let failure = error as? CLIError else { return XCTFail("Expected CLIError") }
      if !fm.fileExists(atPath: urls[0].path) {
        XCTAssertFalse(failure.hint?.contains(urls[0].path) == true)
      }
    }
  }
}
