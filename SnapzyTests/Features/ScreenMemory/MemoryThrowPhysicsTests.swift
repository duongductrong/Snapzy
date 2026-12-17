//
//  MemoryThrowPhysicsTests.swift
//  SnapzyTests
//

import CoreGraphics
import XCTest
@testable import Snapzy

final class MemoryThrowPhysicsTests: XCTestCase {
  private let primary = MemoryDisplayGeometry(
    displayID: 1,
    frame: CGRect(x: 0, y: 0, width: 1512, height: 982),
    visibleFrame: CGRect(x: 0, y: 64, width: 1512, height: 880)
  )
  private let externalRight = MemoryDisplayGeometry(
    displayID: 2,
    frame: CGRect(x: 1512, y: 0, width: 2560, height: 1080),
    visibleFrame: CGRect(x: 1512, y: 64, width: 2560, height: 980)
  )

  func testExponentialProjectionMatchesAppleFormula() {
    let projected = MemoryThrowPhysics.project(velocity: 1000, decelerationRate: 0.992)
    XCTAssertEqual(projected, 124.0, accuracy: 0.01)
    XCTAssertEqual(MemoryThrowPhysics.project(velocity: 0), 0, accuracy: 0.001)
  }

  func testVerticalTextScrollIsNotClaimedAsHorizontalThrow() {
    // Diagonal downward scroll while reading a long Text Card must stay a vertical scroll.
    XCTAssertFalse(
      MemoryThrowPhysics.shouldClaimHorizontalThrow(
        deltaX: 6,
        deltaY: 14,
        hasVerticalScrollOverflow: true
      )
    )
    // Clearly horizontal two-finger flick claims the throw.
    XCTAssertTrue(
      MemoryThrowPhysics.shouldClaimHorizontalThrow(
        deltaX: 18,
        deltaY: 4,
        hasVerticalScrollOverflow: true
      )
    )
  }

  func testSingleDisplayThrowTowardOuterBezelDocksCard() {
    let card = CGRect(x: 1120, y: 400, width: 280, height: 220)
    let rightOutcome = MemoryThrowPhysics.resolveRelease(
      currentFrame: card,
      velocity: CGVector(dx: 2400, dy: 0),
      displays: [primary]
    )
    if case .dock(let displayID, let edge, let anchorY) = rightOutcome {
      XCTAssertEqual(displayID, 1)
      XCTAssertEqual(edge, .right)
      XCTAssertGreaterThan(anchorY, 0.2)
      XCTAssertLessThan(anchorY, 0.8)
    } else {
      XCTFail("Expected dock on right outer bezel, got \(rightOutcome)")
    }

    let leftCard = CGRect(x: 140, y: 400, width: 280, height: 220)
    let leftOutcome = MemoryThrowPhysics.resolveRelease(
      currentFrame: leftCard,
      velocity: CGVector(dx: -2400, dy: 0),
      displays: [primary]
    )
    if case .dock(let displayID, let edge, _) = leftOutcome {
      XCTAssertEqual(displayID, 1)
      XCTAssertEqual(edge, .left)
    } else {
      XCTFail("Expected dock on left outer bezel, got \(leftOutcome)")
    }
  }

  func testMultiDisplayInternalSeamPassesAcrossToNeighborDisplayInsteadOfDocking() {
    let nearSeamCard = CGRect(x: 1200, y: 420, width: 280, height: 220)
    let outcome = MemoryThrowPhysics.resolveRelease(
      currentFrame: nearSeamCard,
      velocity: CGVector(dx: 2200, dy: 0),
      displays: [primary, externalRight]
    )
    if case .settle(let displayID, let frame) = outcome {
      XCTAssertEqual(displayID, externalRight.displayID)
      XCTAssertGreaterThanOrEqual(frame.minX, externalRight.visibleFrame.minX)
    } else {
      XCTFail("Throwing across an internal seam must settle on the neighboring display, got \(outcome)")
    }
  }

  func testGentleNudgeSettlesClampedInsideVisibleFrame() {
    let card = CGRect(x: 600, y: 400, width: 280, height: 220)
    let outcome = MemoryThrowPhysics.resolveRelease(
      currentFrame: card,
      velocity: CGVector(dx: 180, dy: -90),
      displays: [primary]
    )
    if case .settle(let displayID, let frame) = outcome {
      XCTAssertEqual(displayID, 1)
      XCTAssertTrue(primary.visibleFrame.contains(frame))
    } else {
      XCTFail("Gentle nudge should settle rather than dock, got \(outcome)")
    }
  }

  func testNudgeAwayFromOuterBezelDoesNotDock() {
    // Card sits near the left outer bezel, but user gently nudges it RIGHT (away from the bezel).
    let nearLeftCard = CGRect(x: 4, y: 400, width: 100, height: 120)
    let outcome = MemoryThrowPhysics.resolveRelease(
      currentFrame: nearLeftCard,
      velocity: CGVector(dx: 40, dy: 0),
      displays: [primary]
    )
    if case .settle(let displayID, _) = outcome {
      XCTAssertEqual(displayID, 1)
    } else {
      XCTFail("Nudging away from an outer bezel must settle, not dock into it: \(outcome)")
    }
  }

  func testSpring2DSettlesSmoothlyToTarget() {
    var spring = MemoryThrowPhysics.Spring2D(
      position: CGPoint(x: 100, y: 200),
      velocity: CGVector(dx: 900, dy: -300),
      target: CGPoint(x: 500, y: 240)
    )
    var settled = false
    for _ in 0..<240 {
      if spring.step(dt: 1.0 / 120.0) {
        settled = true
        break
      }
    }
    XCTAssertTrue(settled)
    XCTAssertEqual(spring.position.x, 500, accuracy: 0.5)
    XCTAssertEqual(spring.position.y, 240, accuracy: 0.5)
  }
}
