//
//  CaptureWindowLevelTests.swift
//  SnapzyTests
//

import AppKit
import XCTest
@testable import Snapzy

final class CaptureWindowLevelTests: XCTestCase {
  private let ownPID: pid_t = 42
  private let screenSaver = NSWindow.Level.screenSaver.rawValue

  func testLevel_staysAtScreenSaverWhenOtherWindowsAreLower() {
    let level = CaptureWindowLevel.level(
      samples: [
        CaptureWindowLevelSample(ownerPID: 7, layer: 0),
        CaptureWindowLevelSample(ownerPID: 8, layer: NSWindow.Level.floating.rawValue),
      ],
      ownPID: ownPID
    )

    XCTAssertEqual(level.rawValue, screenSaver)
  }

  func testLevel_risesAboveAlwaysOnTopAppWindows() {
    let level = CaptureWindowLevel.level(
      samples: [
        CaptureWindowLevelSample(ownerPID: 7, layer: 99_999),
      ],
      ownPID: ownPID
    )

    XCTAssertEqual(level.rawValue, 100_000)
    XCTAssertGreaterThan(level.rawValue, screenSaver)
  }

  func testLevel_ignoresOwnWindowsSoRepeatedRaisesDoNotClimb() {
    let level = CaptureWindowLevel.level(
      samples: [
        CaptureWindowLevelSample(ownerPID: ownPID, layer: 100_000),
        CaptureWindowLevelSample(ownerPID: 7, layer: 99_999),
      ],
      ownPID: ownPID
    )

    XCTAssertEqual(level.rawValue, 100_000)
  }

  func testLevel_ignoresCursorAndDesktopLayers() {
    let cursor = Int(CGWindowLevelForKey(.cursorWindow))
    let level = CaptureWindowLevel.level(
      samples: [
        CaptureWindowLevelSample(ownerPID: 7, layer: -1),
        CaptureWindowLevelSample(ownerPID: 8, layer: cursor),
      ],
      ownPID: ownPID
    )

    XCTAssertEqual(level.rawValue, screenSaver)
  }

  func testLevel_keepsCaptureControlsAboveTheOverlay() {
    let samples = [CaptureWindowLevelSample(ownerPID: 7, layer: 99_999)]
    let overlay = CaptureWindowLevel.level(samples: samples, ownPID: ownPID, offset: CaptureWindowLevel.overlayOffset)
    let controls = CaptureWindowLevel.level(samples: samples, ownPID: ownPID, offset: CaptureWindowLevel.controlOffset)
    let modal = CaptureWindowLevel.level(samples: samples, ownPID: ownPID, offset: CaptureWindowLevel.modalOffset)

    XCTAssertEqual(controls.rawValue, overlay.rawValue + CaptureWindowLevel.controlOffset)
    XCTAssertEqual(modal.rawValue, overlay.rawValue + CaptureWindowLevel.modalOffset)
  }

  func testLevel_doesNotRiseToTheCursorLevel() {
    let cursor = Int(CGWindowLevelForKey(.cursorWindow))
    let level = CaptureWindowLevel.level(
      samples: [
        CaptureWindowLevelSample(ownerPID: 7, layer: cursor - 2),
      ],
      ownPID: ownPID,
      offset: CaptureWindowLevel.modalOffset
    )

    XCTAssertLessThan(level.rawValue, cursor)
  }
}
