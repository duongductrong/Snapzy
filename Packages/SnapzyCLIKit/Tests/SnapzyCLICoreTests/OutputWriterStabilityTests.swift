import Darwin
import Foundation
@testable import SnapzyCLICore
import SnapzyCLIProtocol
import XCTest

private final class ConcurrentWriter: FileManager, @unchecked Sendable {
  var newFile: URL?
  var newFileOnSource: URL?
  var failOnSource: URL?

  override func copyItem(at srcURL: URL, to dstURL: URL) throws {
    if srcURL == failOnSource { throw CocoaError(.fileWriteOutOfSpace) }
    try super.copyItem(at: srcURL, to: dstURL)
    if let newFile, newFileOnSource == nil || srcURL == newFileOnSource {
      self.newFile = nil
      self.newFileOnSource = nil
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
    )) { error in
      guard let failure = error as? CLIError else { return XCTFail("Expected CLIError") }
      XCTAssertEqual(failure.code, .invalidArguments)
      XCTAssertTrue(failure.hint?.contains("--force") == true, String(describing: failure.hint))
      XCTAssertTrue(failure.hint?.contains(source.path) == true, String(describing: failure.hint))
    }

    XCTAssertEqual(try String(contentsOf: target, encoding: .utf8), "other writer")
    XCTAssertTrue(fm.fileExists(atPath: source.path))
    let leftovers = try fm.contentsOfDirectory(atPath: dir.path).filter { $0.contains(".snapzy-") }
    XCTAssertEqual(leftovers, [])
  }

  func testExclusiveMoveFallsBackToHardLinkWhenRenameExclUnsupported() throws {
    let fm = ConcurrentWriter()
    let dir = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    try fm.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: dir) }

    // Target absent: RENAME_EXCL -> ENOTSUP, hard-link fallback delivers cleanly.
    let source = dir.appendingPathComponent("staged.mov")
    let target = dir.appendingPathComponent("final.mov")
    try Data("capture".utf8).write(to: source)
    let writer = OutputWriter(fileManager: fm, exclusiveRename: { _, _ in ENOTSUP })
    let delivered = try writer.deliver(stagedPath: source.path, to: .file(target), force: false)
    XCTAssertEqual(delivered, target.path)
    XCTAssertEqual(try String(contentsOf: target, encoding: .utf8), "capture")
    XCTAssertFalse(fm.fileExists(atPath: source.path))
    XCTAssertEqual(try fm.contentsOfDirectory(atPath: dir.path).filter { $0.contains(".snapzy-") }, [])

    // Competing file created mid-copy: hard-link fallback still fails with invalidArguments.
    let source2 = dir.appendingPathComponent("staged2.mov")
    let target2 = dir.appendingPathComponent("final2.mov")
    try Data("capture2".utf8).write(to: source2)
    fm.newFile = target2
    XCTAssertThrowsError(try writer.deliver(stagedPath: source2.path, to: .file(target2), force: false)) { error in
      XCTAssertEqual((error as? CLIError)?.code, .invalidArguments)
    }
    XCTAssertEqual(try String(contentsOf: target2, encoding: .utf8), "other writer")
    XCTAssertTrue(fm.fileExists(atPath: source2.path))
    XCTAssertEqual(try fm.contentsOfDirectory(atPath: dir.path).filter { $0.contains(".snapzy-") }, [])
  }

  func testExclusiveMoveFallsBackToMoveItemWhenHardLinksAlsoUnsupported() throws {
    let fm = ConcurrentWriter()
    let dir = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    try fm.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: dir) }

    let source = dir.appendingPathComponent("staged.mov")
    let target = dir.appendingPathComponent("final.mov")
    try Data("exfat-capture".utf8).write(to: source)
    let writer = OutputWriter(
      fileManager: fm,
      exclusiveRename: { _, _ in ENOTSUP },
      hardLink: { _, _ in ENOTSUP }
    )
    let delivered = try writer.deliver(stagedPath: source.path, to: .file(target), force: false)
    XCTAssertEqual(delivered, target.path)
    XCTAssertEqual(try String(contentsOf: target, encoding: .utf8), "exfat-capture")
    XCTAssertFalse(fm.fileExists(atPath: source.path))

    let source2 = dir.appendingPathComponent("staged2.mov")
    let target2 = dir.appendingPathComponent("final2.mov")
    try Data("capture2".utf8).write(to: source2)
    fm.newFile = target2
    XCTAssertThrowsError(try writer.deliver(stagedPath: source2.path, to: .file(target2), force: false)) { error in
      XCTAssertEqual((error as? CLIError)?.code, .invalidArguments)
    }
    XCTAssertEqual(try String(contentsOf: target2, encoding: .utf8), "other writer")
    XCTAssertTrue(fm.fileExists(atPath: source2.path))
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

  func testDeliveryToSamePathFailsWhenStagedFileIsMissing() throws {
    let fm = FileManager.default
    let dir = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    try fm.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: dir) }
    let missing = dir.appendingPathComponent("missing.mov")
    XCTAssertThrowsError(try OutputWriter().deliver(stagedPath: missing.path, to: .directory(dir), force: true))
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
    let deliveredFirst = dest.appendingPathComponent("first.png")

    XCTAssertThrowsError(try OutputWriter(fileManager: writer).apply(result, to: .directory(dest), force: false, writeStandardOutput: { _ in })) { error in
      guard let failure = error as? CLIError else { return XCTFail("Expected CLIError") }
      XCTAssertEqual(failure.code, .internal)
      XCTAssertFalse(fm.fileExists(atPath: urls[0].path))
      XCTAssertTrue(fm.fileExists(atPath: deliveredFirst.path))
      XCTAssertTrue(fm.fileExists(atPath: urls[1].path))
      XCTAssertFalse(failure.hint?.contains(urls[0].path) == true, String(describing: failure.hint))
      XCTAssertTrue(failure.hint?.contains(deliveredFirst.path) == true, String(describing: failure.hint))
      XCTAssertTrue(failure.hint?.contains(urls[1].path) == true, String(describing: failure.hint))
    }
  }

  func testPartialFailureOnConcurrentSecondTargetReportsInvalidArgumentsAndLocations() throws {
    let fm = FileManager.default
    let dir = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    try fm.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: dir) }
    let urls = ["first.png", "second.png"].map { dir.appendingPathComponent($0) }
    for url in urls { try Data("capture".utf8).write(to: url) }
    let files = urls.map { CLICapturedFile(path: $0.path, format: .png, width: 10, height: 10, scale: 1, bytes: 7) }
    let result = CLICaptureResult(files: files, durationMs: 1)
    let dest = dir.appendingPathComponent("out", isDirectory: true)
    let deliveredFirst = dest.appendingPathComponent("first.png")
    let competingSecond = dest.appendingPathComponent("second.png")

    let writer = ConcurrentWriter()
    writer.newFileOnSource = urls[1]
    writer.newFile = competingSecond

    XCTAssertThrowsError(try OutputWriter(fileManager: writer).apply(result, to: .directory(dest), force: false, writeStandardOutput: { _ in })) { error in
      guard let failure = error as? CLIError else { return XCTFail("Expected CLIError") }
      XCTAssertEqual(failure.code, .invalidArguments)
      XCTAssertTrue(failure.hint?.contains("--force") == true, String(describing: failure.hint))
      XCTAssertTrue(failure.hint?.contains(deliveredFirst.path) == true, String(describing: failure.hint))
      XCTAssertTrue(failure.hint?.contains(urls[1].path) == true, String(describing: failure.hint))
    }

    XCTAssertEqual(try String(contentsOf: competingSecond, encoding: .utf8), "other writer")
    XCTAssertTrue(fm.fileExists(atPath: deliveredFirst.path))
    XCTAssertTrue(fm.fileExists(atPath: urls[1].path))
  }
}
