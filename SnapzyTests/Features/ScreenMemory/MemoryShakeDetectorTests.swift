//
//  MemoryShakeDetectorTests.swift
//  SnapzyTests
//

import CoreGraphics
import XCTest
@testable import Snapzy

final class MemoryShakeDetectorTests: XCTestCase {
  func testThreeRapidReversalsArmAndTriggerOnRelease() {
    var detector = MemoryShakeDetector()
    XCTAssertEqual(detector.update(x: 100, timestamp: 1.00), .idle)
    XCTAssertEqual(detector.update(x: 170, timestamp: 1.05), .idle) // right leg (+70)
    XCTAssertEqual(detector.update(x: 100, timestamp: 1.12), .tracking(reversals: 1)) // flip left
    XCTAssertEqual(detector.update(x: 175, timestamp: 1.19), .tracking(reversals: 2)) // flip right
    XCTAssertEqual(detector.update(x: 105, timestamp: 1.26), .armed) // 3rd reversal arms

    XCTAssertTrue(detector.endDrag(timestamp: 1.30))
    XCTAssertEqual(detector.state, .idle)
  }

  func testFourthReversalTriggersImmediately() {
    var detector = MemoryShakeDetector()
    detector.update(x: 200, timestamp: 0.00)
    detector.update(x: 265, timestamp: 0.05)
    detector.update(x: 200, timestamp: 0.11)
    detector.update(x: 265, timestamp: 0.17)
    XCTAssertEqual(detector.update(x: 200, timestamp: 0.23), .armed)
    XCTAssertEqual(detector.update(x: 265, timestamp: 0.29), .triggered)
  }

  func testSlowCasualRepositioningNeverTriggers() {
    var detector = MemoryShakeDetector()
    detector.update(x: 100, timestamp: 0.0)
    detector.update(x: 300, timestamp: 0.7)
    detector.update(x: 100, timestamp: 1.4)
    detector.update(x: 300, timestamp: 2.1)
    detector.update(x: 100, timestamp: 2.8)
    XCTAssertNotEqual(detector.state, .armed)
    XCTAssertNotEqual(detector.state, .triggered)
    XCTAssertFalse(detector.endDrag(timestamp: 3.0))
  }

  func testPauseAfterArmingDisarmsCleanly() {
    var detector = MemoryShakeDetector()
    detector.update(x: 100, timestamp: 0.00)
    detector.update(x: 170, timestamp: 0.05)
    detector.update(x: 100, timestamp: 0.12)
    detector.update(x: 175, timestamp: 0.19)
    XCTAssertEqual(detector.update(x: 105, timestamp: 0.26), .armed)

    // User stops shaking and holds steadily for > 0.35s before releasing.
    XCTAssertEqual(detector.update(x: 105, timestamp: 0.75), .idle)
    XCTAssertFalse(detector.endDrag(timestamp: 0.80))
  }
}
