//
//  QuickAccessPinDraggingTests.swift
//  SnapzyTests
//

import AppKit
import Combine
import QuartzCore
@testable import Snapzy
import XCTest

@MainActor
final class QuickAccessPinDraggingTests: XCTestCase {
  /// Match the existing Quick Access fixtures: keep observable state alive through
  /// XCTest teardown while every test explicitly closes its own panel/monitors.
  private static var retainedStates: [QuickAccessPinWindowState] = []

  func testVisiblePinTraceClassifiesAppKitConstraintInsteadOfTrackingDrift() throws {
    let fixture = makeFixture()
    defer { fixture.window.close() }
    fixture.window.alphaValue = 0
    fixture.window.orderFrontRegardless()
    let screen = try XCTUnwrap(fixture.window.screen ?? NSScreen.main)
    let size = fixture.window.frame.size
    let start = NSPoint(x: screen.visibleFrame.midX - size.width / 2, y: screen.visibleFrame.midY - size.height / 2)
    fixture.window.setFrameOrigin(start)
    fixture.input.location = NSPoint(x: fixture.window.frame.minX + 50, y: fixture.window.frame.minY + 50)
    try fixture.send(.leftMouseDown)
    fixture.input.location.x += 20.75
    fixture.input.location.y = screen.visibleFrame.maxY - size.height + 150.25 + 50
    try fixture.send(.leftMouseDragged)
    let trace = try XCTUnwrap(fixture.window.lastDragPlacement)
    XCTAssertGreaterThan(trace.rawErrorPt, 2, "A visible panel must exercise the real top-edge constraint")
    XCTAssertNotNil(trace.constrained, "Capture the actual AppKit constraint call rather than infer its result")
    let constraintInput = try XCTUnwrap(trace.constraintInput)
    XCTAssertLessThanOrEqual(
      hypot(constraintInput.minX - trace.requested.minX, constraintInput.minY - trace.requested.minY),
      1.5,
      "Associate the actual constraint even when AppKit quantizes fractional input"
    )
    XCTAssertLessThanOrEqual(
      trace.unexplainedErrorPt,
      1.5,
      "The constraint plus point rounding must explain the residual"
    )
    XCTAssertEqual(trace.actual, fixture.window.frame)
  }

  func testVisibleInteriorPinTraceOnlyHasPointRounding() throws {
    let fixture = makeFixture()
    defer { fixture.window.close() }
    fixture.window.alphaValue = 0
    fixture.window.orderFrontRegardless()
    let screen = try XCTUnwrap(fixture.window.screen ?? NSScreen.main)
    let size = fixture.window.frame.size
    fixture.window.setFrameOrigin(NSPoint(
      x: screen.visibleFrame.midX - size.width / 2,
      y: screen.visibleFrame.midY - size.height / 2
    ))
    fixture.input.location = NSPoint(x: fixture.window.frame.minX + 50, y: fixture.window.frame.minY + 50)
    try fixture.send(.leftMouseDown)
    fixture.input.location.x += 20.75
    fixture.input.location.y += 10.25
    try fixture.send(.leftMouseDragged)
    let trace = try XCTUnwrap(fixture.window.lastDragPlacement)
    XCTAssertLessThanOrEqual(trace.rawErrorPt, 1.5)
    XCTAssertLessThanOrEqual(trace.unexplainedErrorPt, 1.5)
  }

  func testWindowMovesOnFirstThresholdEventAndConsumesBackgroundClickSequence() throws {
    let fixture = makeFixture()
    defer { fixture.window.close() }
    let start = fixture.window.frame

    XCTAssertTrue(fixture.window.isMovable, "Keep AppKit's display-reconfiguration placement behavior")
    XCTAssertFalse(fixture.window.isMovableByWindowBackground)
    try fixture.send(.leftMouseDown)
    fixture.input.location.x += PinWindowDragDecider.movementThreshold - 1
    try fixture.send(.leftMouseDragged, timestamp: 1.001)
    XCTAssertEqual(fixture.window.frame, start)

    fixture.input.location.x += 1
    try fixture.send(.leftMouseDragged, timestamp: 1.002)
    XCTAssertEqual(fixture.window.frame.origin, NSPoint(x: start.minX + 4, y: start.minY))
    XCTAssertEqual(fixture.window.frame.size, start.size)
    fixture.input.isPressed = false
    try fixture.send(.leftMouseUp, timestamp: 1.003)
    XCTAssertTrue(fixture.content.events.isEmpty, "Background down/drag/up must have one owner")
  }

  func testBackgroundClickBelowThresholdDoesNotReachContent() throws {
    let fixture = makeFixture()
    defer { fixture.window.close() }
    let start = fixture.window.frame

    try fixture.send(.leftMouseDown)
    fixture.input.location.x += 2
    fixture.input.isPressed = false
    try fixture.send(.leftMouseUp)

    XCTAssertEqual(fixture.window.frame, start)
    XCTAssertTrue(fixture.content.events.isEmpty)
  }

  func testGrabOffsetUsesSamePointerSnapshotAsDragStart() throws {
    let fixture = makeFixture()
    defer { fixture.window.close() }
    let start = fixture.window.frame

    // The event can be older than the sampled pointer. Mixing this stale local
    // position with a fresh screen position creates a jump on the first move.
    try fixture.send(.leftMouseDown, location: NSPoint(x: 5, y: 10))
    fixture.input.location.x += 25
    fixture.input.location.y -= 12
    try fixture.send(.leftMouseDragged)

    XCTAssertEqual(fixture.window.frame.origin, NSPoint(x: start.minX + 25, y: start.minY - 12))
    XCTAssertEqual(fixture.window.frame.size, start.size)
  }

  func testMouseUpAppliesLastPointerPositionAndEndsDrag() throws {
    let fixture = makeFixture()
    defer { fixture.window.close() }
    let start = fixture.window.frame.origin
    try fixture.send(.leftMouseDown)
    fixture.input.location.x += 20
    try fixture.send(.leftMouseDragged)

    fixture.input.location.x += 11
    fixture.input.location.y -= 7
    fixture.input.isPressed = false
    try fixture.send(.leftMouseUp)
    XCTAssertEqual(fixture.window.frame.origin, NSPoint(x: start.x + 31, y: start.y - 7))
    let finalFrame = fixture.window.frame
    fixture.input.location.x += 40
    try fixture.send(.leftMouseDragged)
    XCTAssertEqual(fixture.window.frame, finalFrame)
  }

  func testRepeatedNegativeCoordinatesAndFrameAdjustmentsKeepOriginalGrabPoint() throws {
    let fixture = makeFixture()
    defer { fixture.window.close() }
    let start = fixture.window.frame
    let grab = NSPoint(x: fixture.input.location.x - start.minX, y: fixture.input.location.y - start.minY)
    try fixture.send(.leftMouseDown)

    for point in [NSPoint(x: -20, y: 100), NSPoint(x: -400, y: -120), NSPoint(x: 350, y: 300)] {
      fixture.window.setFrameOrigin(NSPoint(x: 10, y: 10))
      fixture.input.location = point
      try fixture.send(.leftMouseDragged)
      XCTAssertEqual(fixture.window.frame.origin, NSPoint(x: point.x - grab.x, y: point.y - grab.y))
      XCTAssertEqual(fixture.window.frame.size, start.size)
    }
  }

  func testUnchangedHoverDoesNotPublishBeforeOrDuring240DragEvents() throws {
    let fixture = makeFixture()
    defer { fixture.window.close() }
    fixture.window.updateMousePassthrough(at: fixture.input.location)
    XCTAssertTrue(fixture.state.isMouseInside)
    var publications = 0
    let observer = fixture.state.objectWillChange.sink { publications += 1 }
    defer { observer.cancel() }

    for _ in 0 ..< 240 {
      fixture.window.updateMousePassthrough(at: fixture.input.location)
    }
    XCTAssertEqual(publications, 0, "Repeated hover samples must not invalidate SwiftUI")
    try fixture.send(.leftMouseDown)
    let start = fixture.window.frame
    for index in 1 ... 240 {
      fixture.input.location.x += 0.5
      fixture.input.location.y += index.isMultiple(of: 2) ? 1 : -1
      fixture.window.updateMousePassthrough(at: fixture.input.location)
      try fixture.send(.leftMouseDragged)
    }

    XCTAssertEqual(publications, 0, "Dragging unchanged content must not rebuild the image or chrome")
    XCTAssertEqual(fixture.window.frame.origin, NSPoint(x: start.minX + 120, y: start.minY))
    fixture.input.isPressed = false
    try fixture.send(.leftMouseUp)
    XCTAssertEqual(publications, 0)
    fixture.window.updateMousePassthrough(at: NSPoint(
      x: fixture.window.frame.maxX + 1,
      y: fixture.window.frame.maxY + 1
    ))
    XCTAssertEqual(publications, 1, "A real hover exit must still publish")
  }

  func testOtherPinDefersHoverAndKeyChangesUntilCapturedDragEnds() throws {
    try XCTSkipIf(NSScreen.screens.isEmpty, "A real key-window assertion needs a display")
    let first = makeFixture()
    let second = makeFixture()
    defer { first.window.close()
      second.window.close()
    }
    second.window.orderFrontRegardless()
    first.window.orderFrontRegardless()
    first.window.updateMousePassthrough(at: first.input.location)
    XCTAssertTrue(first.window.isKeyWindow)
    XCTAssertTrue(first.state.isMouseInside)
    XCTAssertFalse(second.state.isMouseInside)

    try first.send(.leftMouseDown)
    first.window.updateMousePassthrough(at: NSPoint(x: -1000, y: -1000))
    second.window.updateMousePassthrough(at: second.input.location)
    XCTAssertTrue(first.window.isKeyWindow)
    XCTAssertFalse(second.window.isKeyWindow)
    XCTAssertTrue(first.state.isMouseInside)
    XCTAssertFalse(second.state.isMouseInside)

    first.input.isPressed = false
    try first.send(.leftMouseUp)
    second.window.updateMousePassthrough(at: second.input.location)
    XCTAssertTrue(second.state.isMouseInside)
    XCTAssertTrue(second.window.isKeyWindow)
  }

  func testMissedMouseUpAndFreshMouseDownUseNewGrabPoint() throws {
    let fixture = makeFixture()
    defer { fixture.window.close() }
    try fixture.send(.leftMouseDown)
    fixture.input.location.x += 20
    try fixture.send(.leftMouseDragged)
    let afterFirstDrag = fixture.window.frame

    fixture.input.isPressed = false
    fixture.input.location.x += 50
    try fixture.send(.leftMouseDragged)
    XCTAssertEqual(fixture.window.frame, afterFirstDrag)

    fixture.input.isPressed = true
    fixture.input.location = NSPoint(x: afterFirstDrag.minX + 90, y: afterFirstDrag.minY + 80)
    try fixture.send(.leftMouseDown)
    fixture.input.location.x -= 15
    fixture.input.location.y += 25
    try fixture.send(.leftMouseDragged)
    XCTAssertEqual(fixture.window.frame.origin, NSPoint(x: afterFirstDrag.minX - 15, y: afterFirstDrag.minY + 25))
  }

  func testSuspendAndCloseReleaseOwnerSoAnotherPinCanUpdateHover() throws {
    let first = makeFixture()
    let second = makeFixture()
    defer { first.window.close()
      second.window.close()
    }
    try first.send(.leftMouseDown)
    first.window.suspendMouseMonitors()
    second.window.updateMousePassthrough(at: second.input.location)
    XCTAssertTrue(second.state.isMouseInside)
    let suspendedFrame = first.window.frame
    try first.send(.leftMouseDown)
    first.input.location.x += 30
    try first.send(.leftMouseDragged)
    XCTAssertEqual(first.window.frame, suspendedFrame, "Capture suspension must reject a new drag until resumed")
    first.window.resumeMouseMonitors()
    try first.send(.leftMouseDown)
    first.window.close()
    second.window.updateMousePassthrough(at: NSPoint(x: -1000, y: -1000))
    XCTAssertFalse(second.state.isMouseInside, "A closed owner must not freeze remaining pins")
  }

  func testLockAndFlightCancelDragAndRejectFurtherMovement() throws {
    let fixture = makeFixture()
    defer { fixture.window.close() }
    try fixture.send(.leftMouseDown)
    fixture.input.location.x += 20
    try fixture.send(.leftMouseDragged)
    let movedFrame = fixture.window.frame
    fixture.state.isLocked = true
    fixture.window.updateMousePassthrough()
    fixture.input.location.x += 30
    try fixture.send(.leftMouseDragged)
    XCTAssertEqual(fixture.window.frame, movedFrame)
    XCTAssertTrue(fixture.window.ignoresMouseEvents)

    fixture.state.isLocked = false
    fixture.window.updateMousePassthrough()
    fixture.input.location = NSPoint(x: movedFrame.minX + 50, y: movedFrame.minY + 50)
    try fixture.send(.leftMouseDown)
    fixture.window.isInFlight = true
    fixture.window.isInFlight = false
    fixture.input.location.x += 30
    try fixture.send(.leftMouseDragged)
    XCTAssertEqual(fixture.window.frame, movedFrame, "A flight must cancel the old gesture rather than resume it")

    fixture.window.isInFlight = true
    fixture.window.updateMousePassthrough()
    try fixture.send(.leftMouseDown)
    fixture.input.location.x += 30
    try fixture.send(.leftMouseDragged)
    XCTAssertEqual(fixture.window.frame, movedFrame)
    XCTAssertTrue(fixture.window.ignoresMouseEvents)
  }

  func testExcludedControlReceivesWholeMouseSequenceWithoutMovingWindow() throws {
    let fixture = makeFixture()
    defer { fixture.window.close() }
    let marker = PinWindowDragExclusionView(frame: NSRect(x: 20, y: 20, width: 100, height: 90))
    let control = PinDragRecordingView(frame: marker.bounds)
    marker.addSubview(control)
    fixture.content.addSubview(marker)
    // AppKit's real sendEvent click routing ignores a hidden panel even when
    // hitTest finds the control. Make the panel eligible for native dispatch.
    fixture.window.orderFrontRegardless()
    fixture.window.makeKey()
    fixture.window.layoutIfNeeded()
    fixture.content.layoutSubtreeIfNeeded()
    XCTAssertTrue(fixture.window.isKeyWindow)
    let frame = fixture.window.frame
    let location = NSPoint(x: 50, y: 50)

    try fixture.send(.leftMouseDown, location: location)
    fixture.input.location.x += 25
    try fixture.send(.leftMouseDragged, location: location)
    fixture.input.isPressed = false
    try fixture.send(.leftMouseUp, location: location)

    XCTAssertEqual(fixture.window.frame, frame)
    XCTAssertEqual(control.events, [.leftMouseDown, .leftMouseDragged, .leftMouseUp])
    XCTAssertFalse(marker.mouseDownCanMoveWindow)
  }

  func testMainImageViewportDragsAtEveryZoomInBothModes() throws {
    for mode in [QuickAccessPinZoomMode.fixedViewport, .windowFollowsImage] {
      for percent in [40, 100, 200, 800] {
        let fixture = makeFixture(zoomMode: mode, zoomPercent: percent)
        defer { fixture.window.close() }
        let scroll = QuickAccessPinImageScrollView(frame: NSRect(origin: .zero, size: fixture.window.frame.size))
        fixture.window.contentView = scroll
        scroll.update(
          image: fixture.state.image, viewportSize: fixture.state.displaySize,
          imageSize: fixture.state.baseSize, zoomMode: mode,
          magnification: fixture.state.zoomFactor, panOffset: .zero
        )
        let document = try XCTUnwrap(scroll.documentView)
        XCTAssertFalse(scroll.mouseDownCanMoveWindow)
        XCTAssertFalse(document.mouseDownCanMoveWindow)
        let frame = fixture.window.frame
        try fixture.send(.leftMouseDown)
        fixture.input.location.x += 30
        fixture.input.location.y -= 20
        try fixture.send(.leftMouseDragged)
        XCTAssertEqual(
          fixture.window.frame.origin,
          NSPoint(x: frame.minX + 30, y: frame.minY - 20),
          "mode=\(mode), zoom=\(percent)"
        )
        XCTAssertEqual(fixture.window.frame.size, frame.size)
      }
    }
  }

  func testSameImageViewportUpdateDoesNotRedrawButChangedImageAndGeometryDo() throws {
    let size = NSSize(width: 320, height: 220)
    let scroll = QuickAccessPinImageScrollView(frame: NSRect(origin: .zero, size: size))
    // AppKit may report needsDisplay as false while its backing layer is dirty,
    // or true because an ancestor is dirty. Observe actual image draws instead.
    let window = NSWindow(contentRect: scroll.frame, styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = scroll
    window.orderFrontRegardless()
    defer { window.close() }
    let image = PinDragDrawingImage(size: size)
    let update: (NSImage) -> Void = { image in
      scroll.update(
        image: image,
        viewportSize: size,
        imageSize: size,
        zoomMode: .fixedViewport,
        magnification: 1,
        panOffset: .zero
      )
    }
    update(image)
    scroll.layoutSubtreeIfNeeded()
    let document = try XCTUnwrap(scroll.documentView)
    let flushDrawing = {
      window.displayIfNeeded()
      document.displayIfNeeded()
      document.layer?.displayIfNeeded()
      CATransaction.flush()
    }
    flushDrawing()
    let initialDraws = image.drawCount
    XCTAssertGreaterThan(initialDraws, 0, "The fixture must exercise real document drawing")

    for _ in 0 ..< 240 {
      update(image)
      flushDrawing()
    }
    XCTAssertEqual(image.drawCount, initialDraws, "Unchanged image and geometry must not redraw")
    let replacement = PinDragDrawingImage(size: size)
    update(replacement)
    flushDrawing()
    XCTAssertGreaterThan(replacement.drawCount, 0, "A replacement image must still redraw")
    let replacementDraws = replacement.drawCount
    scroll.setFrameSize(NSSize(width: 360, height: 240))
    scroll.update(
      image: replacement, viewportSize: NSSize(width: 360, height: 240), imageSize: size,
      zoomMode: .fixedViewport, magnification: 1, panOffset: .zero
    )
    flushDrawing()
    XCTAssertGreaterThan(replacement.drawCount, replacementDraws, "Viewport geometry changes must still redraw")
  }

  private func makeFixture(
    zoomMode: QuickAccessPinZoomMode = .fixedViewport,
    zoomPercent: Int = 100
  ) -> PinDragFixture {
    _ = NSApplication.shared
    let image = NSImage(size: NSSize(width: 320, height: 220))
    let state = QuickAccessPinWindowState(
      id: UUID(), url: URL(fileURLWithPath: "/tmp/pin-drag-test.png"), image: image,
      thumbnail: image, baseSize: image.size, zoomMode: zoomMode
    )
    state.setZoomPercent(zoomPercent)
    Self.retainedStates.append(state)
    return PinDragFixture(state: state)
  }
}

private final class PinDragDrawingImage: NSImage {
  @MainActor private(set) var drawCount = 0

  override nonisolated func draw(
    in rect: NSRect,
    from sourceRect: NSRect,
    operation op: NSCompositingOperation,
    fraction delta: CGFloat,
    respectFlipped: Bool,
    hints: [NSImageRep.HintKey: Any]?
  ) {
    MainActor.assumeIsolated { drawCount += 1 }
    super.draw(in: rect, from: sourceRect, operation: op, fraction: delta, respectFlipped: respectFlipped, hints: hints)
  }
}

@MainActor
private final class PinDragInput {
  /// Explicit and nonisolated: see #668 (macOS 13–15 isolated-deinit abort).
  nonisolated deinit {}

  var location: NSPoint
  var isPressed = true

  init(location: NSPoint) {
    self.location = location
  }
}

@MainActor
private final class PinDragFixture {
  /// Tests close the window explicitly; teardown only releases stored references.
  /// Avoid the isolated-deinit back-deployment runtime on macOS 13–15 (#668).
  nonisolated deinit {}

  let state: QuickAccessPinWindowState
  let window: QuickAccessPinWindow
  let input: PinDragInput
  let content: PinDragRecordingView

  init(state: QuickAccessPinWindowState) {
    self.state = state
    window = QuickAccessPinWindow(
      contentRect: NSRect(origin: NSPoint(x: 200, y: 200), size: state.displaySize),
      state: state
    )
    window.isReleasedWhenClosed = false
    input = PinDragInput(location: NSPoint(x: window.frame.minX + 50, y: window.frame.minY + 50))
    let capturedInput = input
    window.mouseLocationProvider = { capturedInput.location }
    window.leftMousePressedProvider = { capturedInput.isPressed }
    content = PinDragRecordingView(frame: NSRect(origin: .zero, size: window.frame.size))
    window.contentView = content
  }

  func send(
    _ type: NSEvent.EventType,
    location: NSPoint? = nil,
    timestamp: TimeInterval = ProcessInfo.processInfo.systemUptime
  ) throws {
    let event = try XCTUnwrap(NSEvent.mouseEvent(
      with: type, location: location ?? window.convertPoint(fromScreen: input.location),
      modifierFlags: [], timestamp: timestamp, windowNumber: window.windowNumber,
      context: nil, eventNumber: 0, clickCount: 1, pressure: 1
    ))
    window.sendEvent(event)
  }
}

@MainActor
private final class PinDragRecordingView: NSView {
  var events: [NSEvent.EventType] = []

  override var mouseDownCanMoveWindow: Bool {
    false
  }

  override func acceptsFirstMouse(for _: NSEvent?) -> Bool {
    true
  }

  override func mouseDown(with _: NSEvent) {
    events.append(.leftMouseDown)
  }

  override func mouseDragged(with _: NSEvent) {
    events.append(.leftMouseDragged)
  }

  override func mouseUp(with _: NSEvent) {
    events.append(.leftMouseUp)
  }
}
