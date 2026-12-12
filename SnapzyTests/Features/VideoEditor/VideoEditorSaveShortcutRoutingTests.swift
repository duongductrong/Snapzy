//
//  VideoEditorSaveShortcutRoutingTests.swift
//  SnapzyTests
//
//  ⌘S has one meaning per window: captures / plain videos / GIFs commit the edit (Save or
//  Convert, as before projects existed); a window that belongs to a `.snapzy` project saves
//  the project. Promoting a capture with Save Project switches the window over.
//

import AppKit
import ImageIO
@testable import Snapzy
import UniformTypeIdentifiers
import XCTest

@MainActor
final class VideoEditorSaveShortcutRoutingTests: XCTestCase {
  private var tempDir: URL!

  override func setUpWithError() throws {
    tempDir = FileManager.default.temporaryDirectory
      .appendingPathComponent("SaveShortcutRoutingTests_\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
  }

  override func tearDownWithError() throws {
    VideoEditorManager.shared.closeAll()
    if let tempDir {
      try? FileManager.default.removeItem(at: tempDir)
    }
  }

  func testCaptureWindowCommitsEdit_untilPromotedToProject() async throws {
    let video = try await VideoEditorProjectMediaFixtures.makeVideo(in: tempDir, name: "capture.mov", seconds: 2)
    let controller = VideoEditorWindowController(url: video)
    defer { controller.window?.close() }
    let state = try XCTUnwrap(controller.editorState)
    await state.loadMetadata()

    XCTAssertEqual(controller.saveShortcutAction, .commitEdit)
    XCTAssertFalse(controller.projectContext.hasProjectPackage)

    let pkg = tempDir.appendingPathComponent("Promoted.snapzy", isDirectory: true)
    _ = try controller.performSaveProjectPackageSync(to: pkg)

    XCTAssertEqual(controller.saveShortcutAction, .saveProject)
    XCTAssertTrue(controller.projectContext.hasProjectPackage, "Bottom bar switches to Export… once promoted")
  }

  func testProjectWindowSavesProject() async throws {
    let video = try await VideoEditorProjectMediaFixtures.makeVideo(in: tempDir, name: "source.mov", seconds: 2)
    let authoring = VideoEditorState(url: video)
    addTeardownBlock { @MainActor in authoring.cancelPendingPerformanceWork() }
    await authoring.loadMetadata()
    let pkg = tempDir.appendingPathComponent("Opened.snapzy", isDirectory: true)
    _ = try SnapzyProjectPackage.save(state: authoring, to: pkg)

    let controller = VideoEditorWindowController(project: try SnapzyProjectPackage.load(from: pkg))
    defer { controller.window?.close() }
    XCTAssertEqual(controller.saveShortcutAction, .saveProject)
  }

  func testGIFWindowAlwaysCommitsEdit() throws {
    let gif = try makeGIF(named: "anim.gif")
    let controller = VideoEditorWindowController(url: gif)
    defer { controller.window?.close() }
    XCTAssertEqual(controller.saveShortcutAction, .commitEdit)
  }

  private func makeGIF(named name: String) throws -> URL {
    let url = tempDir.appendingPathComponent(name)
    let destination = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, UTType.gif.identifier as CFString, 2, nil))
    let context = try XCTUnwrap(CGContext(
      data: nil,
      width: 16,
      height: 16,
      bitsPerComponent: 8,
      bytesPerRow: 0,
      space: CGColorSpaceCreateDeviceRGB(),
      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ))
    for shade in [0.2, 0.8] {
      context.setFillColor(CGColor(gray: shade, alpha: 1))
      context.fill(CGRect(x: 0, y: 0, width: 16, height: 16))
      CGImageDestinationAddImage(destination, try XCTUnwrap(context.makeImage()), nil)
    }
    XCTAssertTrue(CGImageDestinationFinalize(destination))
    return url
  }
}
