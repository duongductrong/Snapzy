//
//  MemoryCardDraggingTests.swift
//  SnapzyTests
//

import AppKit
@testable import Snapzy
import XCTest

@MainActor
final class MemoryCardDraggingTests: XCTestCase {
  func testExternalWindowMoveAndResizeKeepCardGeometryAndDisplayInSync() {
    let displays = [
      MemoryDisplayGeometry(displayID: 1, frame: CGRect(x: 0, y: 0, width: 1200, height: 900)),
      MemoryDisplayGeometry(displayID: 2, frame: CGRect(x: -1200, y: 0, width: 1200, height: 900)),
    ]
    let controller = makeController(mouseLocation: { .zero }, displays: displays)
    defer { controller.close() }
    let window = controller.window
    window.alphaValue = 0
    window.orderFrontRegardless()

    window.setFrameOrigin(NSPoint(x: -600, y: 200))
    RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
    XCTAssertEqual(controller.card.frame, window.frame)
    XCTAssertEqual(controller.card.displayID, 2)

    var resizedFrame = window.frame
    resizedFrame.size.width += 40
    window.setFrame(resizedFrame, display: false)
    RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
    XCTAssertEqual(controller.card.frame, window.frame)
    XCTAssertEqual(controller.card.displayID, 2)
  }

  func testLaidOutHeaderMovesInactivePanelWithoutPublishingEveryDrag() throws {
    var pointer = NSPoint(x: 250, y: 400)
    let controller = makeController(mouseLocation: { pointer }, isOCRLoading: true)
    defer { controller.close() }
    let surface = try laidOutSurface(in: controller)
    let window = controller.window
    let initialFrame = window.frame
    let initialCardFrame = controller.card.frame

    XCTAssertFalse(window.isKeyWindow)
    XCTAssertTrue(window.styleMask.contains(.nonactivatingPanel))
    let down = try event(.leftMouseDown, in: surface)
    XCTAssertTrue(surface.acceptsFirstMouse(for: down))
    XCTAssertFalse(surface.mouseDownCanMoveWindow)
    XCTAssertTrue(try hitTarget(at: surface.bounds.center, in: surface) === surface)

    surface.mouseDown(with: down)
    controller.applyOCRResult(text: "OCR finished during the drag", isLoading: false)
    XCTAssertTrue(try laidOutSurface(in: controller) === surface, "OCR updates must retain the gesture's native owner")
    pointer.x += 80
    pointer.y -= 35
    try surface.mouseDragged(with: event(.leftMouseDragged, in: surface))

    XCTAssertEqual(window.frame.origin, NSPoint(x: initialFrame.minX + 80, y: initialFrame.minY - 35))
    XCTAssertEqual(window.frame.size, initialFrame.size)
    XCTAssertEqual(
      controller.card.frame,
      initialCardFrame,
      "Dragging must not rebuild the editor on every mouse event"
    )

    try surface.mouseUp(with: event(.leftMouseUp, in: surface))
    XCTAssertEqual(controller.card.frame, window.frame)
    let finalFrame = window.frame
    pointer.x += 100
    try surface.mouseDragged(with: event(.leftMouseDragged, in: surface))
    XCTAssertEqual(window.frame, finalFrame, "Mouse-up must release drag ownership")
  }

  func testHeaderDragCrossesDisplaySeamAndCommitsDestinationDisplay() throws {
    var pointer = NSPoint(x: 250, y: 400)
    let displays = [
      MemoryDisplayGeometry(displayID: 1, frame: CGRect(x: 0, y: 0, width: 1200, height: 900)),
      MemoryDisplayGeometry(displayID: 2, frame: CGRect(x: -1200, y: 0, width: 1200, height: 900)),
    ]
    let controller = makeController(mouseLocation: { pointer }, displays: displays)
    defer { controller.close() }
    let surface = try laidOutSurface(in: controller)
    let start = controller.window.frame.origin
    try surface.mouseDown(with: event(.leftMouseDown, in: surface))
    pointer.x += -180 - start.x
    try surface.mouseDragged(with: event(.leftMouseDragged, in: surface))

    XCTAssertEqual(controller.window.frame.minX, -180)
    XCTAssertEqual(controller.card.displayID, 1, "Display metadata is committed on release")
    try surface.mouseUp(with: event(.leftMouseUp, in: surface))
    XCTAssertEqual(controller.window.frame.minX, -180, "A reachable handle can remain across the seam")
    XCTAssertEqual(controller.card.displayID, 2)
    XCTAssertEqual(controller.card.frame, controller.window.frame)
  }

  func testReleaseWithUnreachableHandleClampsCardBackOntoDisplay() throws {
    var pointer = NSPoint(x: 250, y: 400)
    let bounds = CGRect(x: 0, y: 0, width: 1200, height: 900)
    let controller = makeController(
      mouseLocation: { pointer },
      displays: [MemoryDisplayGeometry(displayID: 1, frame: bounds)]
    )
    defer { controller.close() }
    let surface = try laidOutSurface(in: controller)
    try surface.mouseDown(with: event(.leftMouseDown, in: surface))
    pointer.y += 1400
    try surface.mouseDragged(with: event(.leftMouseDragged, in: surface))
    try surface.mouseUp(with: event(.leftMouseUp, in: surface))

    XCTAssertTrue(bounds.contains(controller.window.frame))
    XCTAssertEqual(controller.card.frame, controller.window.frame)
  }

  func testDragSurfaceDoesNotOwnEditorControlsOrResizeEdgesAndSurvivesOCR() throws {
    let controller = makeController(mouseLocation: { .zero }, isOCRLoading: true)
    defer { controller.close() }
    var surface = try laidOutSurface(in: controller)
    XCTAssertTrue(try hitTarget(at: surface.bounds.center, in: surface) === surface)

    controller.applyOCRResult(text: "Select this text without moving the card", isLoading: false)
    surface = try laidOutSurface(in: controller)
    XCTAssertTrue(try hitTarget(at: surface.bounds.center, in: surface) === surface)
    let content = try XCTUnwrap(controller.window.contentView)
    let editor = try XCTUnwrap(descendant(MemoryPlainTextView.self, in: content))
    let editorPoint = NSPoint(x: 25, y: 15)
    XCTAssertFalse(try hitTarget(at: editorPoint, in: editor) === surface)
    XCTAssertTrue(editor.isEditable)
    XCTAssertTrue(editor.isSelectable)

    // The drag surface is only the middle of the 36pt header: close/palette
    // are to its left, translate/copy/opacity to its right, resize above it.
    let handle = surface.convert(surface.bounds, to: nil)
    let contentBounds = content.convert(content.bounds, to: nil)
    XCTAssertGreaterThan(handle.minX - contentBounds.minX, 48)
    XCTAssertGreaterThan(contentBounds.maxX - handle.maxX, 72)
    XCTAssertGreaterThan(contentBounds.maxY - handle.maxY, 0)
    for point in [
      NSPoint(x: contentBounds.minX + 20, y: handle.midY),
      NSPoint(x: contentBounds.maxX - 20, y: handle.midY),
      NSPoint(x: contentBounds.midX, y: contentBounds.maxY - 1),
    ] {
      let local = surface.convert(point, from: nil)
      XCTAssertFalse(try hitTarget(at: local, in: surface) === surface)
    }
  }

  private func makeController(
    mouseLocation: @escaping () -> NSPoint,
    displays: [MemoryDisplayGeometry] = [
      MemoryDisplayGeometry(displayID: 1, frame: CGRect(x: -2000, y: -2000, width: 6000, height: 6000)),
    ],
    isOCRLoading: Bool = false
  ) -> MemoryCardWindowController {
    _ = NSApplication.shared
    return MemoryCardWindowController(
      card: MemoryCard(
        displayID: 1,
        frame: CGRect(x: 200, y: 200, width: 320, height: 240),
        document: MemoryTextDocument(text: "Text", isOCRLoading: isOCRLoading)
      ),
      mouseLocation: mouseLocation,
      displayGeometries: { displays },
      onClose: { _ in }
    )
  }

  private func laidOutSurface(in controller: MemoryCardWindowController) throws -> MemoryCardDragSurfaceView {
    let window = controller.window
    window.layoutIfNeeded()
    window.contentView?.layoutSubtreeIfNeeded()
    RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
    window.contentView?.layoutSubtreeIfNeeded()
    let content = try XCTUnwrap(window.contentView)
    let surface = try XCTUnwrap(descendant(MemoryCardDragSurfaceView.self, in: content))
    XCTAssertGreaterThan(surface.bounds.width, 0)
    XCTAssertGreaterThan(surface.bounds.height, 0)
    return surface
  }

  private func descendant<T: NSView>(_ type: T.Type, in view: NSView) -> T? {
    if let match = view as? T { return match }
    for subview in view.subviews {
      if let match = descendant(type, in: subview) { return match }
    }
    return nil
  }

  private func hitTarget(at point: NSPoint, in view: NSView) throws -> NSView? {
    let content = try XCTUnwrap(view.window?.contentView)
    let windowPoint = view.convert(point, to: nil)
    let superPoint = content.superview?.convert(windowPoint, from: nil) ?? windowPoint
    return content.hitTest(superPoint)
  }

  private func event(_ type: NSEvent.EventType, in view: NSView) throws -> NSEvent {
    let window = try XCTUnwrap(view.window)
    return try XCTUnwrap(NSEvent.mouseEvent(
      with: type,
      location: view.convert(view.bounds.center, to: nil),
      modifierFlags: [],
      timestamp: ProcessInfo.processInfo.systemUptime,
      windowNumber: window.windowNumber,
      context: nil,
      eventNumber: 0,
      clickCount: 1,
      pressure: 1
    ))
  }
}

private extension NSRect {
  var center: NSPoint {
    NSPoint(x: midX, y: midY)
  }
}
