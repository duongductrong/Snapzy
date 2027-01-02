//
//  FreeformSelectionTests.swift
//  SnapzyTests
//

import AppKit
import ImageIO
import XCTest
@testable import Snapzy

@MainActor
final class FreeformSelectionTests: XCTestCase {
  // An L with the upper-right quadrant missing on a display to the left of the main one.
  private var outline: FreeformSelection {
    var shape = FreeformSelection(start: CGPoint(x: -80, y: -20))
    shape.append(CGPoint(x: -40, y: -20))
    shape.append(CGPoint(x: -40, y: 0))
    shape.append(CGPoint(x: -60, y: 0))
    shape.append(CGPoint(x: -60, y: 20))
    shape.append(CGPoint(x: -80, y: 20))
    return shape
  }

  func testReturningToStartKeepsWholeOutline() {
    var shape = outline
    let start = CGPoint(x: -80, y: -20)
    shape.append(start)
    shape.append(start)
    XCTAssertTrue(shape.canCapture)
    XCTAssertEqual(shape.bounds, CGRect(x: -80, y: -20, width: 40, height: 40))
    let path = shape.path(relativeTo: CGPoint(x: -100, y: -40))
    XCTAssertTrue(path.contains(CGPoint(x: 50, y: 30)))
    XCTAssertFalse(path.contains(CGPoint(x: 50, y: 50)))
  }

  func testFractionalScreenPointsEncloseAllSamples() {
    var shape = outline
    shape.append(CGPoint(x: -80.25, y: 20.5))
    shape.append(CGPoint(x: -81.5, y: 20.25))
    XCTAssertEqual(shape.bounds, CGRect(x: -82, y: -20, width: 42, height: 41))
  }

  func testClickShortStrokeAndDiagonalDoNotCapture() {
    var shape = FreeformSelection(start: .zero)
    XCTAssertFalse(shape.canCapture)
    shape.append(CGPoint(x: 3, y: 3))
    shape.append(CGPoint(x: 4, y: 4))
    XCTAssertFalse(shape.canCapture)
    shape.append(CGPoint(x: 50, y: 50))
    shape.append(.zero)
    XCTAssertFalse(shape.canCapture)
  }

  func testSavedMaskUsesScreenOrientationAtBothScalesEvenWithJPEGDefault() async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer {
      CaptureOriginStore.shared.removeAll()
      try? FileManager.default.removeItem(at: directory)
    }

    for scale in [1, 2] {
      let side = 40 * scale
      let source = try XCTUnwrap(TestImageFactory.solidColor(width: side, height: side, red: 255))
      let result = await ScreenCaptureManager.shared.saveProcessedImage(
        source, to: directory, fileName: "outline-\(scale)", format: .jpeg(quality: 1),
        scaleFactor: CGFloat(scale), emitCompletion: false, captureOrigin: outline.bounds, freeform: outline
      )
      guard case .success(let url) = result else { return XCTFail("Save failed: \(result)") }
      XCTAssertEqual(CaptureOriginStore.shared.origin(for: url), outline.bounds)
      XCTAssertEqual(url.pathExtension, "png")
      let decoder = try XCTUnwrap(CGImageSourceCreateWithURL(url as CFURL, nil))
      let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(decoder, 0, nil))
      XCTAssertEqual(image.width, side)
      XCTAssertEqual(image.height, side)
      let pixels = NSBitmapImageRep(cgImage: image)
      // Bitmap rows begin at the top, unlike AppKit screen coordinates.
      XCTAssertEqual(pixels.colorAt(x: side / 4, y: side / 4)?.alphaComponent, 1)
      XCTAssertEqual(pixels.colorAt(x: side * 3 / 4, y: side / 4)?.alphaComponent, 0)
      XCTAssertEqual(pixels.colorAt(x: side * 3 / 4, y: side * 3 / 4)?.alphaComponent, 1)
    }
  }

  func testBadMaskDoesNotFallBackToSavingTheRectangle() async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let source = try XCTUnwrap(TestImageFactory.solidColor(width: 40, height: 40))
    let result = await ScreenCaptureManager.shared.saveProcessedImage(
      source, to: directory, fileName: "invalid", emitCompletion: false, freeform: FreeformSelection(start: .zero)
    )
    guard case .failure(.saveFailed) = result else { return XCTFail("Unexpected result: \(result)") }
    XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path), [])
  }

  func testOnlyOptionAtMouseDownInAnEnabledAreaStartsFreeform() throws {
    let overlay = AreaSelectionOverlayView(frame: CGRect(x: 0, y: 0, width: 400, height: 300))
    func press(_ modifiers: NSEvent.ModifierFlags) throws {
      let event = try XCTUnwrap(NSEvent.mouseEvent(
        with: .leftMouseDown, location: CGPoint(x: 10, y: 20), modifierFlags: modifiers,
        timestamp: 0, windowNumber: 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1
      ))
      overlay.mouseDown(with: event)
    }
    try press(.option)
    XCTAssertFalse(overlay.isFreeformDrag)
    overlay.allowsFreeformSelection = true
    try press(.option)
    XCTAssertTrue(overlay.isFreeformDrag)
    overlay.resetSelection()
    XCTAssertFalse(overlay.isFreeformDrag)
    try press([])
    XCTAssertFalse(overlay.isFreeformDrag)
    try press([.option, .command])
    XCTAssertFalse(overlay.isFreeformDrag)
    overlay.setInteractionMode(.applicationWindow)
    try press(.option)
    XCTAssertFalse(overlay.isFreeformDrag)
  }

  func testLivePassthroughUsesModifiersFromThePress() {
    let window = NSWindow(
      contentRect: CGRect(x: 100, y: 100, width: 400, height: 300),
      styleMask: .borderless, backing: .buffered, defer: false
    )
    let overlay = AreaSelectionOverlayView(frame: .zero)
    window.contentView = overlay
    overlay.allowsFreeformSelection = true
    overlay.setLivePassthroughInputEnabled(true)
    overlay.handleLivePassthroughMouseDown(atScreenPoint: CGPoint(x: 150, y: 150), modifiers: .option)
    XCTAssertTrue(overlay.isFreeformDrag)
    overlay.handleLivePassthroughMouseDragged(atScreenPoint: CGPoint(x: 250, y: 200))
    XCTAssertTrue(overlay.isFreeformDrag)
    overlay.resetSelection()
    overlay.handleLivePassthroughMouseDown(atScreenPoint: CGPoint(x: 150, y: 150))
    XCTAssertFalse(overlay.isFreeformDrag)
  }
}
