//
//  RecordingShortcutKeyTapTests.swift
//  SnapzyTests
//
//  Routing tests for the consuming pre-record shortcut key tap.
//

import AppKit
import Carbon.HIToolbox
@testable import Snapzy
import XCTest

@MainActor
final class RecordingShortcutKeyTapTests: XCTestCase {

  private func makeKeyEvent(_ keyCode: Int, keyDown: Bool) throws -> CGEvent {
    try XCTUnwrap(
      CGEvent(
        keyboardEventSource: nil,
        virtualKey: CGKeyCode(keyCode),
        keyDown: keyDown
      )
    )
  }

  func testMatchingKeyDownIsConsumed() throws {
    let tap = RecordingShortcutKeyTap(dependencies: .unavailable)
    tap.shouldConsume = { $0.keyCode == UInt16(kVK_ANSI_A) }

    let event = try makeKeyEvent(kVK_ANSI_A, keyDown: true)

    XCTAssertNil(tap.handleTapEvent(type: .keyDown, event: event))
  }

  func testUnmatchedKeyDownPassesThrough() throws {
    let tap = RecordingShortcutKeyTap(dependencies: .unavailable)
    tap.shouldConsume = { $0.keyCode == UInt16(kVK_ANSI_A) }

    let event = try makeKeyEvent(kVK_ANSI_B, keyDown: true)

    XCTAssertNotNil(tap.handleTapEvent(type: .keyDown, event: event))
  }

  func testKeyUpIsConsumedOnlyWhenItsKeyDownWas() throws {
    let tap = RecordingShortcutKeyTap(dependencies: .unavailable)
    tap.shouldConsume = { $0.keyCode == UInt16(kVK_ANSI_A) }

    XCTAssertNil(
      tap.handleTapEvent(type: .keyDown, event: try makeKeyEvent(kVK_ANSI_A, keyDown: true))
    )
    XCTAssertNil(
      tap.handleTapEvent(type: .keyUp, event: try makeKeyEvent(kVK_ANSI_A, keyDown: false))
    )
    // A second release has no matching consumed press and must pass through.
    XCTAssertNotNil(
      tap.handleTapEvent(type: .keyUp, event: try makeKeyEvent(kVK_ANSI_A, keyDown: false))
    )
  }

  func testStartFailsWithoutAccessibilityTrust() {
    let tap = RecordingShortcutKeyTap(dependencies: .unavailable)

    XCTAssertFalse(tap.start())
    XCTAssertFalse(tap.isRunning)
  }
}
