//
//  MemoryDockLayoutTests.swift
//  SnapzyTests
//

import CoreGraphics
import XCTest
@testable import Snapzy

final class MemoryDockLayoutTests: XCTestCase {
  func testOuterBezelEdgesExcludeSharedInternalSeam() {
    let leftDisplay = MemoryDisplayGeometry(displayID: 1, frame: CGRect(x: 0, y: 0, width: 1512, height: 982))
    let rightDisplay = MemoryDisplayGeometry(displayID: 2, frame: CGRect(x: 1512, y: 0, width: 2560, height: 1080))

    XCTAssertEqual(MemoryDockLayout.outerBezelEdges(for: leftDisplay, among: [leftDisplay]), [.left, .right])
    XCTAssertEqual(MemoryDockLayout.outerBezelEdges(for: leftDisplay, among: [leftDisplay, rightDisplay]), [.left])
    XCTAssertEqual(MemoryDockLayout.outerBezelEdges(for: rightDisplay, among: [leftDisplay, rightDisplay]), [.right])
  }

  func testQuickAccessBottomAvoidanceShiftsDockUpward() {
    let display = MemoryDisplayGeometry(
      displayID: 1,
      frame: CGRect(x: 0, y: 0, width: 1512, height: 982),
      visibleFrame: CGRect(x: 0, y: 64, width: 1512, height: 880)
    )
    let normal = MemoryDockLayout.panelFrame(for: .right, on: display, avoidance: .none, cardCount: 3)
    let avoided = MemoryDockLayout.panelFrame(for: .right, on: display, avoidance: .avoidBottom, cardCount: 3)

    XCTAssertEqual(normal.maxX, display.frame.maxX)
    XCTAssertEqual(avoided.maxX, display.frame.maxX)
    XCTAssertGreaterThan(avoided.minY, display.visibleFrame.minY + 170)
    XCTAssertGreaterThan(avoided.minY, normal.minY)
  }

  func testHoverExpandsSliverAndRipplesNeighbors() {
    let ids = [UUID(), UUID(), UUID()]
    let size = CGSize(width: MemoryDockLayout.dockPanelWidth, height: 480)
    let resting = MemoryDockLayout.sliverFrames(cardIDs: ids, edge: .right, containerSize: size, hoveredID: nil, scrollOffset: 0)
    let hovered = MemoryDockLayout.sliverFrames(cardIDs: ids, edge: .right, containerSize: size, hoveredID: ids[1], scrollOffset: 0)

    XCTAssertEqual(resting[1].peekWidth, MemoryDockLayout.restingPeekWidth)
    XCTAssertEqual(hovered[1].peekWidth, MemoryDockLayout.expandedPeekWidth)
    XCTAssertTrue(hovered[1].isHovered)
    XCTAssertGreaterThan(hovered[1].zIndex, hovered[0].zIndex)
    XCTAssertLessThan(hovered[0].frame.minY, resting[0].frame.minY)
    XCTAssertGreaterThan(hovered[2].frame.minY, resting[2].frame.minY)
  }

  func testRubberBandAppliesProgressiveResistance() {
    let small = MemoryDockLayout.rubberBand(overshoot: 20, dimension: 400)
    let large = MemoryDockLayout.rubberBand(overshoot: 400, dimension: 400)
    XCTAssertGreaterThan(small, 0)
    XCTAssertLessThan(small, 20)
    XCTAssertGreaterThan(large, small)
    XCTAssertLessThan(large, 400)
  }
}
