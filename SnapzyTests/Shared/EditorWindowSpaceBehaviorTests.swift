//
//  EditorWindowSpaceBehaviorTests.swift
//  SnapzyTests
//
//  Regression tests for editor window Space behavior and multi-display placement.
//  Covers issue #966: editors must open on the active Space (including over another
//  app's full-screen Space) and center on the capture/card display. The activation
//  ordering (order front before promoting to .regular) is verified by the runtime
//  probe on macOS 27.2.1 (18/18 checks: full-screen Space and Desktop Space opens).
//

import AppKit
@testable import Snapzy
import XCTest

@MainActor
final class EditorWindowSpaceBehaviorTests: XCTestCase {

  // MARK: - Window configuration

  func testEditorWindowsAreManagedOnActiveSpaceAtNormalLevel() {
    let annotateWindow = AnnotateWindow(
      contentRect: NSRect(x: 0, y: 0, width: 1200, height: 768)
    )
    let videoWindow = VideoEditorWindow(
      contentRect: NSRect(x: 0, y: 0, width: 1200, height: 800)
    )
    defer {
      annotateWindow.close()
      videoWindow.close()
    }

    let expectedBehaviors: [NSWindow.CollectionBehavior] = [
      .managed,
      .participatesInCycle,
      .moveToActiveSpace,
      .fullScreenAuxiliary,
    ]

    for window in [annotateWindow, videoWindow] as [NSWindow] {
      for behavior in expectedBehaviors {
        XCTAssertTrue(
          window.collectionBehavior.contains(behavior),
          "\(type(of: window)) collectionBehavior missing \(behavior)"
        )
      }
      // Guard against unintended Space behaviors (e.g. .canJoinAllSpaces would make
      // the editor follow every Space instead of staying on the active one).
      XCTAssertEqual(
        window.collectionBehavior.intersection([
          .moveToActiveSpace, .canJoinAllSpaces, .stationary, .fullScreenAuxiliary,
        ]),
        [.moveToActiveSpace, .fullScreenAuxiliary],
        "\(type(of: window)) has unexpected Space collection behaviors"
      )
      XCTAssertEqual(window.level, .normal, "\(type(of: window)) resting level must stay .normal")
    }
  }

  // MARK: - Centered frame math

  func testCenteredFrameHonorsScreenOriginAndSize() {
    let annotateSize = CGSize(width: 1200, height: 768)

    XCTAssertEqual(
      ScreenUtility.centeredFrame(
        size: annotateSize,
        in: CGRect(x: 0, y: 0, width: 1440, height: 900)
      ),
      CGRect(x: 120, y: 66, width: 1200, height: 768)
    )

    XCTAssertEqual(
      ScreenUtility.centeredFrame(
        size: annotateSize,
        in: CGRect(x: -1920, y: 0, width: 1920, height: 1080)
      ),
      CGRect(x: -1560, y: 156, width: 1200, height: 768)
    )

    XCTAssertEqual(
      ScreenUtility.centeredFrame(
        size: CGSize(width: 1200, height: 800),
        in: CGRect(x: 1440, y: 0, width: 2560, height: 1440)
      ),
      CGRect(x: 2120, y: 320, width: 1200, height: 800)
    )
  }

  // MARK: - Controller placement

  func testAnnotateControllerCentersOnProvidedScreen() throws {
    let screen = try XCTUnwrap(NSScreen.screens.first)
    let imageURL = try makeTinyPNG()
    defer { try? FileManager.default.removeItem(at: imageURL) }

    let thumbnail = NSImage(contentsOf: imageURL) ?? NSImage(size: NSSize(width: 2, height: 2))
    let item = QuickAccessItem(url: imageURL, thumbnail: thumbnail)
    let controller = AnnotateWindowController(item: item, screen: screen)
    let window = try XCTUnwrap(controller.window)
    defer { window.close() }

    let expectedFrame = ScreenUtility.centeredFrame(
      size: window.frame.size,
      in: screen.frame
    )
    XCTAssertEqual(window.frame, expectedFrame)
  }

  func testAnnotateURLControllerCentersOnProvidedScreen() throws {
    let screen = try XCTUnwrap(NSScreen.screens.first)
    let imageURL = try makeTinyPNG()
    defer { try? FileManager.default.removeItem(at: imageURL) }

    let controller = AnnotateWindowController(url: imageURL, screen: screen)
    let window = try XCTUnwrap(controller.window)
    defer { window.close() }

    let expectedFrame = ScreenUtility.centeredFrame(
      size: window.frame.size,
      in: screen.frame
    )
    XCTAssertEqual(window.frame, expectedFrame)
  }

  func testVideoEditorControllerCentersOnProvidedScreen() throws {
    let screen = try XCTUnwrap(NSScreen.screens.first)
    let controller = VideoEditorWindowController(screen: screen)
    let window = try XCTUnwrap(controller.window as? VideoEditorWindow)
    defer { window.close() }

    let expectedFrame = ScreenUtility.centeredFrame(
      size: window.frame.size,
      in: screen.frame
    )
    XCTAssertEqual(window.frame, expectedFrame)
  }

  func testVideoEditorCreateWindowCentersOnProvidedScreen() throws {
    let screen = try XCTUnwrap(NSScreen.screens.first)
    let window = VideoEditorWindowController.createWindow(on: screen)
    defer { window.close() }

    let expectedFrame = ScreenUtility.centeredFrame(
      size: window.frame.size,
      in: screen.frame
    )
    XCTAssertEqual(window.frame, expectedFrame)
  }

  func testDefaultPlacementUsesActiveScreen() {
    let activeScreen = ScreenUtility.activeScreen()
    let window = VideoEditorWindowController.createWindow(on: nil)
    defer { window.close() }

    let expectedFrame = ScreenUtility.centeredFrame(
      size: window.frame.size,
      in: activeScreen.frame
    )
    XCTAssertEqual(window.frame, expectedFrame)
  }

  func testControllerCentersOnSecondaryScreenWhenAvailable() throws {
    try XCTSkipUnless(NSScreen.screens.count > 1, "Requires a multi-display setup")
    let screen = try XCTUnwrap(NSScreen.screens.dropFirst().first)
    let imageURL = try makeTinyPNG()
    defer { try? FileManager.default.removeItem(at: imageURL) }

    let controller = AnnotateWindowController(url: imageURL, screen: screen)
    let window = try XCTUnwrap(controller.window)
    defer { window.close() }

    let expectedFrame = ScreenUtility.centeredFrame(
      size: window.frame.size,
      in: screen.frame
    )
    XCTAssertEqual(window.frame, expectedFrame)
  }

  func testPlacementScreenKeepsConnectedScreenDisplay() throws {
    let screen = try XCTUnwrap(NSScreen.screens.first)
    let resolved = ScreenUtility.placementScreen(preferring: screen)
    XCTAssertEqual(
      ScreenUtility.displayID(of: resolved),
      ScreenUtility.displayID(of: screen)
    )
  }

  // MARK: - Fixtures

  private func makeTinyPNG() throws -> URL {
    let rep = try XCTUnwrap(NSBitmapImageRep(
      bitmapDataPlanes: nil,
      pixelsWide: 2,
      pixelsHigh: 2,
      bitsPerSample: 8,
      samplesPerPixel: 4,
      hasAlpha: true,
      isPlanar: false,
      colorSpaceName: .deviceRGB,
      bytesPerRow: 0,
      bitsPerPixel: 0
    ))
    let data = try XCTUnwrap(rep.representation(using: .png, properties: [:]))
    let url = FileManager.default.temporaryDirectory
      .appendingPathComponent("editor-placement-\(UUID().uuidString).png")
    try data.write(to: url)
    return url
  }
}
