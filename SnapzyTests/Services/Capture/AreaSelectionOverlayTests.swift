//
//  AreaSelectionOverlayTests.swift
//  SnapzyTests
//
//  Remaining overlay tests: coordinates indicator visibility and
//  application-window interaction mode.
//

import XCTest
import AppKit
@testable import Snapzy

final class AreaSelectionOverlayTests: AreaSelectionOverlayTestCase {

  func testCoordinatesIndicator_visibleOnStartSelectionWithoutMouseMove() {
    // 1. GIVEN: overlayView with selection enabled, manual mode, and not selecting
    overlayView.setSelectionEnabled(true)
    overlayView.setInteractionMode(.manualRegion, resetSelection: false)

    // 2. WHEN: resetSelection is called
    overlayView.resetSelection()

    // 3. THEN: The coordinate label text layer and background layer should be visible
    XCTAssertFalse(overlayView.testSizeIndicatorTextLayer.isHidden)
    XCTAssertFalse(overlayView.testSizeIndicatorBackgroundLayer.isHidden)
  }

  /// Regression: AppKit runs a layout pass when the freshly ordered-in overlay window is
  /// displayed — after the session-start indicator was already shown. The layout pass must
  /// re-evaluate the indicator, not hide it, so it stays visible without a mouse move.
  func testCoordinatesIndicator_survivesLayoutPassWithoutMouseMove() {
    // GIVEN: indicator shown at session start (no mouse movement yet)
    overlayView.setSelectionEnabled(true)
    overlayView.setInteractionMode(.manualRegion, resetSelection: false)
    overlayView.resetSelection()
    XCTAssertFalse(overlayView.testSizeIndicatorTextLayer.isHidden)

    // WHEN: AppKit performs a layout pass on the overlay
    overlayView.layout()

    // THEN: the coordinate indicator stays visible
    XCTAssertFalse(overlayView.testSizeIndicatorTextLayer.isHidden)
    XCTAssertFalse(overlayView.testSizeIndicatorBackgroundLayer.isHidden)
  }

  /// Regression: right after a live (backdrop-less) session starts, the async background
  /// snapshot lands and the controller re-renders the (empty) manual selection via
  /// `renderManualSelection(screenRect: nil, currentScreenPoint: nil)`. That re-render must
  /// not hide the coordinate indicator that was shown at session start.
  func testCoordinatesIndicator_survivesEmptySelectionReRenderWithoutMouseMove() {
    // GIVEN: indicator shown at session start (no mouse movement yet)
    overlayView.setSelectionEnabled(true)
    overlayView.setInteractionMode(.manualRegion, resetSelection: false)
    overlayView.resetSelection()
    XCTAssertFalse(overlayView.testSizeIndicatorTextLayer.isHidden)

    // WHEN: the controller re-renders the empty selection (async backdrop applied)
    overlayView.renderManualSelection(screenRect: nil, currentScreenPoint: nil)

    // THEN: the coordinate indicator stays visible
    XCTAssertFalse(overlayView.testSizeIndicatorTextLayer.isHidden)
    XCTAssertFalse(overlayView.testSizeIndicatorBackgroundLayer.isHidden)
  }

  /// Regression: pressing the mouse button starts a selection with a zero-size rect, which
  /// routes through the empty-rect branch of `renderManualSelection`. The coordinate
  /// indicator must stay visible until the drag produces a non-empty rect — the user
  /// should never see the crosshair label vanish between mouseDown and the first movement.
  func testCoordinatesIndicator_survivesMouseDownBeforeFirstDrag() {
    // GIVEN: indicator shown at session start
    overlayView.setSelectionEnabled(true)
    overlayView.setInteractionMode(.manualRegion, resetSelection: false)
    overlayView.resetSelection()
    XCTAssertFalse(overlayView.testSizeIndicatorTextLayer.isHidden)

    // WHEN: the user presses the mouse button (selection begins, rect still zero-size)
    guard let mouseDown = NSEvent.mouseEvent(
      with: .leftMouseDown,
      location: CGPoint(x: 120, y: 120),
      modifierFlags: [],
      timestamp: 0,
      windowNumber: 0,
      context: nil,
      eventNumber: 0,
      clickCount: 1,
      pressure: 1
    ) else {
      XCTFail("Failed to synthesize mouse-down event")
      return
    }
    overlayView.mouseDown(with: mouseDown)
    overlayView.renderManualSelection(screenRect: .zero, currentScreenPoint: nil)

    // THEN: the coordinate indicator stays visible
    XCTAssertFalse(overlayView.testSizeIndicatorTextLayer.isHidden, "Coordinate indicator must stay visible between mouseDown and first drag")
    XCTAssertFalse(overlayView.testSizeIndicatorBackgroundLayer.isHidden, "Background layer must stay visible between mouseDown and first drag")
  }

  /// Once the drag produces a non-empty selection rect, the dimensions label owns the size
  /// indicator layers — a passive refresh (e.g. layout pass) must not bring the coordinate
  /// label back over it.
  func testCoordinateIndicator_staysHiddenWhileSelectionRectVisible() {
    // GIVEN: an in-progress drag with a non-empty selection rect
    overlayView.setSelectionEnabled(true)
    overlayView.setInteractionMode(.manualRegion, resetSelection: false)
    overlayView.resetSelection()
    overlayView.renderManualSelection(
      screenRect: CGRect(x: 10, y: 10, width: 200, height: 100),
      currentScreenPoint: nil
    )

    // WHEN: a passive re-evaluation happens (layout pass on the overlay)
    overlayView.layout()

    // THEN: the coordinate indicator is not restored over the active selection
    XCTAssertTrue(overlayView.testSizeIndicatorTextLayer.isHidden, "Coordinate indicator must not reappear while a sized selection rect is visible")
  }

  func testApplicationWindowMode_hasNoManualDragInProgress() {
    // GIVEN: application-window interaction mode
    overlayView.setSelectionEnabled(true)
    overlayView.setInteractionMode(.applicationWindow)

    // WHEN: a left mouse-down lands inside the overlay
    guard let mouseDown = NSEvent.mouseEvent(
      with: .leftMouseDown,
      location: CGPoint(x: 120, y: 120),
      modifierFlags: [],
      timestamp: 0,
      windowNumber: 0,
      context: nil,
      eventNumber: 0,
      clickCount: 1,
      pressure: 1
    ) else {
      XCTFail("Failed to synthesize mouse-down event")
      return
    }
    overlayView.mouseDown(with: mouseDown)

    // THEN: window mode is not a manual drag, so re-assertion stays a no-op
    XCTAssertFalse(
      overlayView.isManualSelectionInProgress,
      "Application-window mode must not report a drag in progress"
    )
    overlayView.reassertCursorDuringDrag()
    XCTAssertFalse(overlayView.isManualSelectionInProgress)
  }

  func testAreaDragShowsFullDimensionsAndRestoresCoordinateStyle() {
    let panel = NSPanel(
      contentRect: CGRect(x: 100, y: 100, width: 800, height: 600),
      styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false
    )
    panel.contentView = overlayView
    panel.ignoresMouseEvents = true
    panel.orderFrontRegardless()
    defer {
      panel.orderOut(nil)
      panel.contentView = nil
    }

    let point = panel.convertPoint(toScreen: CGPoint(x: 795, y: 5))
    overlayView.testMouseLocationOverride = point
    overlayView.setSelectionEnabled(true)
    overlayView.testMagnifierZoom = 1
    let label = overlayView.testSizeIndicatorTextLayer

    // The selection starts on a neighboring display. Show its entire width.
    let rect = CGRect(x: point.x - 1280, y: point.y, width: 1280, height: 720)
    overlayView.renderManualSelection(screenRect: rect, currentScreenPoint: point)
    XCTAssertFalse(label.isHidden)
    XCTAssertEqual(label.string as? String, "1280 × 720")
    XCTAssertGreaterThan(label.fontSize, CoordinateBubbleStyle.font.pointSize)
    XCTAssertTrue(overlayView.bounds.contains(overlayView.testSizeIndicatorBackgroundLayer.frame))

    overlayView.layout()
    XCTAssertFalse(label.isHidden, "Layout must not hide the in-progress dimensions")
    let dark = createSolidColorImage(color: .black, size: panel.frame.size)
    overlayView.applyBackdrop(AreaSelectionBackdrop(displayID: 1, image: dark, scaleFactor: 1))
    XCTAssertFalse(label.isHidden, "A late backdrop must not hide the in-progress dimensions")
    XCTAssertEqual(label.string as? String, "1280 × 720")
    XCTAssertEqual(label.foregroundColor, NSColor.white.cgColor)

    // An inactive display must not bring the label back on its next layout pass.
    overlayView.renderManualSelection(screenRect: rect, currentScreenPoint: nil)
    overlayView.layout()
    XCTAssertTrue(label.isHidden)

    overlayView.renderManualSelection(screenRect: nil, currentScreenPoint: point)
    XCTAssertFalse(label.isHidden)
    XCTAssertEqual(label.string as? String, "795\n595")
    XCTAssertEqual(label.fontSize, CoordinateBubbleStyle.font.pointSize)
    XCTAssertEqual(label.foregroundColor, CoordinateBubbleStyle.textColor.cgColor)
  }

  func testAreaDimensionsKeepPaddingAtTheEdgesAndRecordingKeepsItsFormat() {
    let panel = NSPanel(
      contentRect: CGRect(x: 100, y: 100, width: 800, height: 600),
      styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false
    )
    panel.contentView = overlayView
    defer { panel.contentView = nil }
    let rect = panel.frame
    let label = overlayView.testSizeIndicatorTextLayer
    for y in 0...40 {
      let point = panel.convertPoint(toScreen: CGPoint(x: 799, y: y))
      overlayView.renderManualSelection(screenRect: rect, currentScreenPoint: point)
      XCTAssertFalse(label.isHidden)
      XCTAssertTrue(overlayView.bounds.contains(overlayView.testSizeIndicatorBackgroundLayer.frame))
    }
    overlayView.selectionMode = .recording
    let point = panel.convertPoint(toScreen: CGPoint(x: 750, y: 50))
    overlayView.renderManualSelection(screenRect: rect, currentScreenPoint: point)
    XCTAssertEqual(label.string as? String, "800\n600")
    XCTAssertEqual(label.fontSize, CoordinateBubbleStyle.font.pointSize)
  }

  /// A fast trackpad drag can deliver its last drag sample short of the pointer, then release
  /// immediately. The committed endpoint is the release, not the lagging drag (#527).
  func testRapidTrackpadDrag_commitsReleaseWhenLastDragLags() {
    let hostFrame = CGRect(x: 100, y: 100, width: 800, height: 600)
    let hostWindow = NSWindow(
      contentRect: hostFrame,
      styleMask: .borderless,
      backing: .buffered,
      defer: false
    )
    hostWindow.contentView = overlayView
    hostWindow.setIsVisible(true)
    defer {
      hostWindow.contentView = nil
      hostWindow.setIsVisible(false)
    }

    // Upper-left start, a drag that stops short, and the lower-right release.
    let start = CGPoint(x: 50, y: 540)
    let staleDrag = CGPoint(x: 260, y: 320)
    let release = CGPoint(x: 660, y: 80)
    func screenPoint(_ local: CGPoint) -> CGPoint {
      CGPoint(x: local.x + hostFrame.origin.x, y: local.y + hostFrame.origin.y)
    }
    func selectionRect(from start: CGPoint, to end: CGPoint) -> CGRect {
      CGRect(
        x: min(start.x, end.x),
        y: min(start.y, end.y),
        width: abs(end.x - start.x),
        height: abs(end.y - start.y)
      )
    }
    func mouseEvent(_ type: NSEvent.EventType, at local: CGPoint) -> NSEvent {
      NSEvent.mouseEvent(
        with: type,
        location: local,
        modifierFlags: [],
        timestamp: 0,
        windowNumber: hostWindow.windowNumber,
        context: nil,
        eventNumber: 1,
        clickCount: 1,
        pressure: type == .leftMouseDown ? 1 : 0
      )!
    }

    // GIVEN: live passthrough, manual region, no auto-window click promotion
    overlayView.setSelectionEnabled(true)
    overlayView.setInteractionMode(.manualRegion, resetSelection: false)
    overlayView.setLivePassthroughInputEnabled(true)

    // WHEN: the last drag sample lags and the button releases at the lower-right
    overlayView.handleLivePassthroughMouseDown(atScreenPoint: screenPoint(start))
    overlayView.handleLivePassthroughMouseDragged(atScreenPoint: screenPoint(staleDrag))
    overlayView.handleLivePassthroughMouseDragged(atScreenPoint: screenPoint(staleDrag))
    overlayView.handleLivePassthroughMouseUp(atScreenPoint: screenPoint(release))

    // THEN: the endpoint is the release, so the rect is the full path
    XCTAssertEqual(overlayView.testCurrentMousePosition, release)
    XCTAssertFalse(overlayView.isManualSelectionInProgress)
    let committed = selectionRect(from: start, to: overlayView.testCurrentMousePosition)
    let lagged = selectionRect(from: start, to: staleDrag)
    XCTAssertEqual(committed, selectionRect(from: start, to: release))
    XCTAssertGreaterThan(committed.width, lagged.width)
    XCTAssertGreaterThan(committed.height, lagged.height)

    // Window-event input: the release event's own location is committed.
    overlayView.setLivePassthroughInputEnabled(false)
    overlayView.setInteractionMode(.manualRegion, resetSelection: true)
    overlayView.mouseDown(with: mouseEvent(.leftMouseDown, at: start))
    overlayView.mouseDragged(with: mouseEvent(.leftMouseDragged, at: staleDrag))
    overlayView.mouseUp(with: mouseEvent(.leftMouseUp, at: release))
    XCTAssertEqual(overlayView.testCurrentMousePosition, release)

    // Monitors read the event's own location, converted to screen space.
    XCTAssertEqual(
      AreaSelectionPointerEndpoint.screenPoint(from: mouseEvent(.leftMouseUp, at: release)),
      hostWindow.convertPoint(toScreen: release)
    )
  }
}
