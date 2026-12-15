//
//  RecordingRegionOverlayLayerTests.swift
//  SnapzyTests
//
//  The overlay's dim, hole, border and handles are solid layers re-framed per move (#900).
//

import AppKit
import XCTest
@testable import Snapzy

@MainActor
final class RecordingRegionOverlayLayerTests: XCTestCase {

  func testDimHasHoleAtHighlight() throws {
    let (overlay, local) = try makeOverlay()
    defer { overlay.close() }
    let chrome = try chromeView(of: overlay)

    XCTAssertFalse(dims(chrome, CGPoint(x: local.midX, y: local.midY)))
    XCTAssertTrue(dims(chrome, CGPoint(x: local.minX - 5, y: local.midY)))
    XCTAssertTrue(dims(chrome, CGPoint(x: local.midX, y: local.maxY + 5)))
    XCTAssertTrue(dims(chrome, CGPoint(x: local.maxX + 5, y: local.minY + 1)))
  }

  func testMoveUpdatesHoleAndBorder() throws {
    let (overlay, local) = try makeOverlay()
    defer { overlay.close() }
    let chrome = try chromeView(of: overlay)
    let screenFrame = overlay.frame

    let moved = local.offsetBy(dx: 300, dy: 100)
    overlay.updateHighlightRect(moved.offsetBy(dx: screenFrame.minX, dy: screenFrame.minY))

    XCTAssertTrue(dims(chrome, CGPoint(x: local.midX, y: local.midY)))
    XCTAssertFalse(dims(chrome, CGPoint(x: moved.midX, y: moved.midY)))
    XCTAssertEqual(chrome.borderLayer.frame, moved.insetBy(dx: -0.75, dy: -0.75))
    let bars = chrome.handleLayers.filter { !$0.isHidden }.map(\.frame)
    XCTAssertEqual(bars, RecordingRegionOverlayChromeView.handleBarRects(for: moved))
  }

  func testLiveSizeBadgeTogglesInChromeLayerWithoutWakingDecorations() throws {
    let (overlay, local) = try makeOverlay()
    defer { overlay.close() }
    let chrome = try chromeView(of: overlay)
    let screenFrame = overlay.frame
    let moved = local.offsetBy(dx: 80, dy: 40)

    XCTAssertTrue(chrome.sizeBadgeLayer.isHidden)

    overlay.updateHighlightRect(
      moved.offsetBy(dx: screenFrame.minX, dy: screenFrame.minY),
      liveSizeLabel: "240 × 160 pt"
    )
    XCTAssertFalse(chrome.sizeBadgeLayer.isHidden)
    XCTAssertGreaterThan(chrome.sizeBadgeLayer.frame.width, 40)

    overlay.updateLiveSizeLabel(nil)
    XCTAssertTrue(chrome.sizeBadgeLayer.isHidden)
  }

  func testTogglesHideLayers() throws {
    let (overlay, _) = try makeOverlay()
    defer { overlay.close() }
    let chrome = try chromeView(of: overlay)
    XCTAssertFalse(chrome.borderLayer.isHidden)
    XCTAssertFalse(allHidden(chrome.handleLayers))

    overlay.setMoveAndResizeHandlesVisible(false)
    XCTAssertFalse(chrome.borderLayer.isHidden)
    XCTAssertTrue(allHidden(chrome.handleLayers))
    XCTAssertTrue(allHidden(chrome.handleShadowLayers))

    overlay.setMoveAndResizeHandlesVisible(true)
    overlay.hideBorder()
    XCTAssertTrue(chrome.borderLayer.isHidden)
    XCTAssertTrue(allHidden(chrome.handleLayers))

    overlay.setDimEnabled(false)
    XCTAssertTrue(allHidden(chrome.dimLayers))
    overlay.setDimEnabled(true)
    XCTAssertFalse(allHidden(chrome.dimLayers))
  }

  func testHighlightOffScreenDimsWholeScreen() throws {
    let (overlay, _) = try makeOverlay()
    defer { overlay.close() }
    let chrome = try chromeView(of: overlay)
    let frame = overlay.frame

    overlay.updateHighlightRect(CGRect(x: frame.maxX + 100, y: frame.minY, width: 200, height: 100))
    XCTAssertTrue(dims(chrome, CGPoint(x: frame.width / 2, y: frame.height / 2)))
    XCTAssertTrue(dims(chrome, CGPoint(x: 1, y: 1)))
    XCTAssertTrue(chrome.borderLayer.isHidden)
    XCTAssertTrue(allHidden(chrome.handleLayers))
  }

  func testHandleBarsHugTheOutline() {
    let rect = CGRect(x: 100, y: 100, width: 200, height: 120)
    let bars = RecordingRegionOverlayChromeView.handleBarRects(for: rect)
    XCTAssertEqual(bars.count, 12)
    let union = bars.reduce(CGRect.null) { $0.union($1) }
    XCTAssertEqual(union, rect.insetBy(dx: -1.5, dy: -1.5))
  }

  func testDimStripsTileAroundHole() {
    let bounds = CGRect(x: 0, y: 0, width: 1000, height: 600)
    let hole = CGRect(x: 100, y: 200, width: 300, height: 150)
    let strips = RecordingRegionOverlayChromeView.dimRects(in: bounds, hole: hole)
    let area = strips.reduce(0) { $0 + $1.width * $1.height }
    XCTAssertEqual(area, bounds.width * bounds.height - hole.width * hole.height)
    XCTAssertTrue(strips.allSatisfy { $0.intersection(hole).isEmpty })
    XCTAssertEqual(RecordingRegionOverlayChromeView.dimRects(in: bounds, hole: nil), [bounds])
  }

  // MARK: - Helpers

  private func dims(_ chrome: RecordingRegionOverlayChromeView, _ point: CGPoint) -> Bool {
    chrome.dimLayers.contains { !$0.isHidden && $0.frame.contains(point) }
  }

  private func allHidden(_ layers: [CALayer]) -> Bool {
    layers.allSatisfy(\.isHidden)
  }

  private func makeOverlay() throws -> (RecordingRegionOverlayWindow, CGRect) {
    guard let screen = NSScreen.screens.first else {
      throw XCTSkip("Overlay rendering needs a display")
    }
    let origin = screen.frame.origin
    let highlight = CGRect(x: origin.x + 120, y: origin.y + 120, width: 240, height: 160)
    let overlay = RecordingRegionOverlayWindow(screen: screen, highlightRect: highlight)
    overlay.setFrame(screen.frame, display: false)
    let local = highlight.offsetBy(dx: -screen.frame.minX, dy: -screen.frame.minY)
    return (overlay, local)
  }

  private func chromeView(of overlay: RecordingRegionOverlayWindow) throws -> RecordingRegionOverlayChromeView {
    let view = try XCTUnwrap(overlay.contentView as? RecordingRegionOverlayView)
    return view.chromeView
  }
}
