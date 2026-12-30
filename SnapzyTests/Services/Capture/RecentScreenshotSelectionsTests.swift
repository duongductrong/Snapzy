//
//  RecentScreenshotSelectionsTests.swift
//  SnapzyTests
//

import AppKit
@testable import Snapzy
import XCTest

@MainActor
final class RecentScreenshotSelectionsTests: XCTestCase {
  private let screens = [
    CGRect(x: -800, y: 0, width: 800, height: 600),
    CGRect(x: 0, y: 0, width: 800, height: 600)
  ]

  private func rect(_ x: Int) -> CGRect {
    CGRect(x: x, y: 50, width: 100, height: 60)
  }

  func testAreasAreDistinctBoundedAndRespectTheSharedLastSelection() {
    var history = RecentScreenshotSelections()
    for x in [10, 20, 30, 40, 50, 60, 40] {
      history.remember(.rect(rect(x)))
    }
    let targets = history.targets(for: .manualRegion, lastArea: rect(70), screens: screens, snapshot: nil)
    XCTAssertEqual(targets, [70, 40, 60, 50, 30].map { .rect(rect($0)) })
    let deduplicated = history.targets(for: .manualRegion, lastArea: rect(40), screens: screens, snapshot: nil)
    XCTAssertEqual(deduplicated, [40, 60, 50, 30, 20].map { .rect(rect($0)) })
  }

  func testDisconnectedDisplayIsSkippedAndSpanningAreasKeepTheirGeometry() {
    var history = RecentScreenshotSelections()
    history.remember(.rect(rect(-250)))
    history.remember(.rect(rect(-40)))
    history.remember(.rect(.zero))
    history.remember(.display(1, frame: screens[0]))
    let targets = history.targets(for: .manualRegion, lastArea: nil, screens: screens, snapshot: nil)
    XCTAssertEqual(targets, [.rect(rect(-40)), .rect(rect(-250))])
    XCTAssertTrue(history.targets(for: .fullDisplay, lastArea: nil, screens: screens, snapshot: nil).isEmpty)
    let disconnected = history.targets(for: .manualRegion, lastArea: nil, screens: [screens[1]], snapshot: nil)
    XCTAssertTrue(disconnected.isEmpty)
  }

  func testWindowSelectionUsesCurrentBoundsAndRequiresTheSameOwner() {
    func window(_ id: CGWindowID, pid: Int32 = 42, x: Int = 20, kind: WindowCaptureTargetKind = .normal)
      -> WindowCaptureTarget {
      WindowCaptureTarget(
        windowID: id, frame: rect(x), displayID: 1, title: nil, bundleIdentifier: nil, ownerPID: pid, kind: kind
      )
    }

    var history = RecentScreenshotSelections()
    history.remember(.window(window(1)))
    history.remember(.window(window(2)))
    history.remember(.window(window(3)))
    history.remember(.window(window(4, kind: .menuBarPopover)))
    let moved = window(2, x: 100)
    let snapshot = WindowSelectionSnapshot(
      orderedCandidates: [window(1, pid: 11), moved, window(4)].map {
        WindowSelectionCandidate(target: $0, ownerName: "", windowLayer: 0)
      }
    )
    let choices = history.targets(for: .applicationWindow, lastArea: rect(10), screens: screens, snapshot: snapshot)
    XCTAssertEqual(choices, [.window(moved)])
    XCTAssertTrue(history.targets(for: .applicationWindow, lastArea: nil, screens: screens, snapshot: nil).isEmpty)
    XCTAssertTrue(history.targets(for: .manualRegion, lastArea: nil, screens: screens, snapshot: snapshot).isEmpty)
  }

  func testStepsWrapInBothDirectionsAndAllowAnEmptyList() {
    let choices = [10, 20, 30].map { AreaSelectionTarget.rect(rect($0)) }
    XCTAssertNil(RecentScreenshotSelections.index(moving: .older, from: nil, in: []))
    XCTAssertEqual(RecentScreenshotSelections.index(moving: .older, from: nil, in: choices), 0)
    XCTAssertEqual(RecentScreenshotSelections.index(moving: .older, from: choices[0], in: choices), 1)
    XCTAssertEqual(RecentScreenshotSelections.index(moving: .older, from: choices[2], in: choices), 0)
    XCTAssertEqual(RecentScreenshotSelections.index(moving: .newer, from: choices[0], in: choices), 2)
    XCTAssertEqual(RecentScreenshotSelections.index(moving: .newer, from: choices[2], in: choices), 1)
  }

  func testKeysFollowTypedCharactersAndLeaveShortcutsAlone() throws {
    func direction(_ key: String, _ flags: NSEvent.ModifierFlags = []) throws -> RecentScreenshotSelections.Direction? {
      let event = try XCTUnwrap(NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0,
        context: nil, characters: key, charactersIgnoringModifiers: key, isARepeat: false, keyCode: 43
      ))
      return RecentScreenshotSelections.Direction(event: event)
    }
    XCTAssertEqual(try direction(","), .older)
    XCTAssertEqual(try direction("<", .shift), .older)
    XCTAssertEqual(try direction("."), .newer)
    XCTAssertEqual(try direction(">", .shift), .newer)
    XCTAssertNil(try direction("x"))
    for modifier in [NSEvent.ModifierFlags.command, .option, .control, .function] {
      XCTAssertNil(try direction(",", modifier))
      XCTAssertNil(try direction(".", modifier))
    }
  }
}
