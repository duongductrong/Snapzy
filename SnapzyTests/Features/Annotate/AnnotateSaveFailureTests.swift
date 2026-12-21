import AppKit
import XCTest
@testable import Snapzy

@MainActor
final class AnnotateSaveFailureTests: XCTestCase {
  func testFailedWriteKeepsEditsAvailableForRetry() async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }

    // A regular file as a parent reliably rejects writes, even for a privileged test runner.
    let blocker = directory.appendingPathComponent("file")
    let original = Data("unchanged".utf8)
    try original.write(to: blocker)
    let source = blocker.appendingPathComponent("image.png")
    let state = AnnotateState()
    let image = try XCTUnwrap(TestImageFactory.solidColor(width: 64, height: 32))
    state.loadImage(NSImage(cgImage: image, size: NSSize(width: 64, height: 32)), url: source)
    state.annotations = [
      AnnotationItem(type: .rectangle, bounds: CGRect(x: 2, y: 2, width: 22, height: 12), properties: AnnotationProperties())
    ]
    state.hasUnsavedChanges = true
    let snapshot = try XCTUnwrap(state.makeRenderSnapshot())
    let failed = await AnnotateWindowController.renderAndWrite(snapshot, to: source)
    XCTAssertNil(failed)
    XCTAssertTrue(state.hasUnsavedChanges)
    XCTAssertEqual(state.annotations.count, 1)
    XCTAssertEqual(try Data(contentsOf: blocker), original)

    let copy = directory.appendingPathComponent("recovered.png")
    let saved = await AnnotateWindowController.renderAndWrite(snapshot, to: copy)
    XCTAssertNotNil(saved)
    XCTAssertNotNil(NSImage(contentsOf: copy))
  }
}
