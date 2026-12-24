import AppKit
import XCTest
@testable import Snapzy

@MainActor
final class AnnotateImportOriginTests: XCTestCase {
  func testFinderAndCaptureWindowsKeepDifferentCopyPoliciesForTheSameFile() throws {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).png")
    defer { try? FileManager.default.removeItem(at: url) }
    let cgImage = try XCTUnwrap(TestImageFactory.solidColor(width: 20, height: 20))
    let image = NSImage(cgImage: cgImage, size: NSSize(width: 20, height: 20))
    try XCTUnwrap(AnnotateExporter.imageData(from: image, for: "png")).write(to: url)

    let manual = AnnotateWindowController(url: url, isManualImport: true)
    let capture = AnnotateWindowController(url: url)
    defer {
      manual.close()
      capture.close()
    }
    let imported = try XCTUnwrap((manual.window as? AnnotateWindow)?.interactionState)
    let captured = try XCTUnwrap((capture.window as? AnnotateWindow)?.interactionState)
    XCTAssertTrue(imported.isManualImportSession)
    XCTAssertFalse(imported.isCombineMode)
    XCTAssertFalse(captured.isManualImportSession)
  }
}
