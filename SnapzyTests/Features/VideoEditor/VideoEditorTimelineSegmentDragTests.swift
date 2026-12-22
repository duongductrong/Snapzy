//
//  VideoEditorTimelineSegmentDragTests.swift
//  SnapzyTests
//

@testable import Snapzy
import XCTest

final class VideoEditorTimelineSegmentDragTests: XCTestCase {
  private typealias Resolver = VideoEditorTimelineSegmentDragResolver

  private let track: [ClosedRange<TimeInterval>] = [0 ... 20]

  // MARK: - Edges

  func testStartEdgePastEnd_keepsEndFixedAtMinDuration() {
    let range = Resolver.resolve(mode: .startEdge, time: 9, initial: 2 ... 5, minDuration: 0.5, gaps: track)
    XCTAssertEqual(range.lowerBound, 4.5, accuracy: 1e-9)
    XCTAssertEqual(range.upperBound, 5, accuracy: 1e-9)
  }

  func testEndEdgeBeforeStart_keepsStartFixedAtMinDuration() {
    let range = Resolver.resolve(mode: .endEdge, time: 0, initial: 2 ... 5, minDuration: 0.5, gaps: track)
    XCTAssertEqual(range.lowerBound, 2, accuracy: 1e-9)
    XCTAssertEqual(range.upperBound, 2.5, accuracy: 1e-9)
  }

  func testEdgesFollowPointerFreely() {
    let start = Resolver.resolve(mode: .startEdge, time: 1.25, initial: 2 ... 5, minDuration: 0.5, gaps: track)
    XCTAssertEqual(start, 1.25 ... 5)
    let end = Resolver.resolve(mode: .endEdge, time: 7.75, initial: 2 ... 5, minDuration: 0.5, gaps: track)
    XCTAssertEqual(end, 2 ... 7.75)
  }

  func testEdgesStopAtNeighbours() {
    let gaps = Resolver.freeGaps(in: 0 ... 20, occupied: [0 ... 1, 8 ... 10])
    let start = Resolver.resolve(mode: .startEdge, time: 0.2, initial: 2 ... 5, minDuration: 0.5, gaps: gaps)
    XCTAssertEqual(start, 1 ... 5)
    let end = Resolver.resolve(mode: .endEdge, time: 9.5, initial: 2 ... 5, minDuration: 0.5, gaps: gaps)
    XCTAssertEqual(end, 2 ... 8)
  }

  // MARK: - Move

  func testMoveIntoNeighbour_keepsDurationAndRestsAgainstIt() {
    let gaps = Resolver.freeGaps(in: 0 ... 20, occupied: [8 ... 10])
    // Desired 6...9 overlaps the neighbour by 1s: the block rests at 5...8, same length.
    let range = Resolver.resolve(mode: .move, time: 6, initial: 2 ... 5, minDuration: 0.5, gaps: gaps)
    XCTAssertEqual(range, 5 ... 8)
  }

  func testMoveFarPastNeighbour_hopsIntoNextGapWithSameDuration() {
    let gaps = Resolver.freeGaps(in: 0 ... 20, occupied: [8 ... 10])
    let range = Resolver.resolve(mode: .move, time: 9.8, initial: 2 ... 5, minDuration: 0.5, gaps: gaps)
    XCTAssertEqual(range, 10 ... 13)
  }

  func testMoveClampsInsideTrack() {
    let left = Resolver.resolve(mode: .move, time: -4, initial: 2 ... 5, minDuration: 0.5, gaps: track)
    XCTAssertEqual(left, 0 ... 3)
    let right = Resolver.resolve(mode: .move, time: 19, initial: 2 ... 5, minDuration: 0.5, gaps: track)
    XCTAssertEqual(right, 17 ... 20)
  }

  func testMoveDurationIsStableAcrossAWholeSweep() {
    let gaps = Resolver.freeGaps(in: 0 ... 20, occupied: [6 ... 7, 12 ... 15])
    for step in 0 ... 400 {
      let time = -2 + Double(step) * 0.06
      let range = Resolver.resolve(mode: .move, time: time, initial: 2 ... 4.5, minDuration: 0.5, gaps: gaps)
      XCTAssertEqual(range.upperBound - range.lowerBound, 2.5, accuracy: 1e-9, "time \(time)")
      XCTAssertFalse(range.overlaps(6.0001 ... 6.9999), "time \(time)")
      XCTAssertFalse(range.overlaps(12.0001 ... 14.9999), "time \(time)")
    }
  }

  func testNonFiniteTime_returnsInitial() {
    XCTAssertEqual(
      Resolver.resolve(mode: .move, time: .nan, initial: 2 ... 5, minDuration: 0.5, gaps: track),
      2 ... 5
    )
  }

  // MARK: - Grab offset

  func testGrabOffset_isMeasuredFromTheGrabbedAnchor() {
    XCTAssertEqual(Resolver.grabOffset(mode: .move, pointerTime: 3, initial: 2 ... 5), 1, accuracy: 1e-9)
    XCTAssertEqual(Resolver.grabOffset(mode: .startEdge, pointerTime: 2.05, initial: 2 ... 5), 0.05, accuracy: 1e-9)
    XCTAssertEqual(Resolver.grabOffset(mode: .endEdge, pointerTime: 4.9, initial: 2 ... 5), -0.1, accuracy: 1e-9)
  }

  func testEdgeGrabOffset_meansNoJumpOnFirstUpdate() {
    let initial: ClosedRange<TimeInterval> = 2 ... 5
    let pointer = 4.92
    let offset = Resolver.grabOffset(mode: .endEdge, pointerTime: pointer, initial: initial)
    let range = Resolver.resolve(
      mode: .endEdge, time: pointer - offset, initial: initial, minDuration: 0.5, gaps: track
    )
    XCTAssertEqual(range.upperBound, 5, accuracy: 1e-9)
  }

  // MARK: - Gaps

  func testFreeGaps_mergesOverlapsAndIgnoresOutOfRange() {
    let gaps = Resolver.freeGaps(in: 0 ... 10, occupied: [3 ... 5, 4 ... 6, 9 ... 12, -2 ... -1])
    XCTAssertEqual(gaps, [0 ... 3, 6 ... 9])
  }

  // MARK: - Block geometry

  func testGeometry_drawsTrueDuration() throws {
    // 100 px per second.
    let geometry = try XCTUnwrap(TimelineSegmentBlockGeometry(span: 2 ... 2.5, timelineDuration: 10, trackWidth: 1000))
    XCTAssertEqual(geometry.drawStartX, 200, accuracy: 1e-6)
    XCTAssertEqual(geometry.drawWidth, 50, accuracy: 1e-6)
  }

  func testGeometry_tinyBlockStaysCentredAndGrabbable() throws {
    // 0.5s on a 10 min track at 1000 px is under 1 px wide.
    let geometry = try XCTUnwrap(TimelineSegmentBlockGeometry(span: 300 ... 300.5, timelineDuration: 600, trackWidth: 1000))
    XCTAssertEqual(geometry.drawWidth, TimelineSegmentBlockGeometry.minDrawWidth, accuracy: 1e-6)
    XCTAssertEqual(geometry.drawStartX + geometry.drawWidth / 2, geometry.centerX, accuracy: 1e-6)
    XCTAssertGreaterThanOrEqual(geometry.hitEndX - geometry.hitStartX, TimelineSegmentBlockGeometry.minHitWidth)
    XCTAssertEqual(geometry.zone(atX: geometry.centerX), .body)
    XCTAssertEqual(geometry.zone(atX: geometry.hitStartX + 1), .startEdge)
    XCTAssertEqual(geometry.zone(atX: geometry.hitEndX - 1), .endEdge)
  }

  func testGeometry_wideBlockZones() throws {
    let geometry = try XCTUnwrap(TimelineSegmentBlockGeometry(span: 2 ... 5, timelineDuration: 10, trackWidth: 1000))
    XCTAssertEqual(geometry.zone(atX: 198), .startEdge) // just outside the true start
    XCTAssertEqual(geometry.zone(atX: 206), .startEdge)
    XCTAssertEqual(geometry.zone(atX: 350), .body)
    XCTAssertEqual(geometry.zone(atX: 494), .endEdge)
    XCTAssertEqual(geometry.zone(atX: 503), .endEdge)
    XCTAssertNil(geometry.zone(atX: 520))
  }
}
