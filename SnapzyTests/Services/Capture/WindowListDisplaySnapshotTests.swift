//
//  WindowListDisplaySnapshotTests.swift
//  SnapzyTests
//
//  Unit tests for choosing which on-screen windows a chrome-free snapshot composites.
//

import XCTest
@testable import Snapzy

final class WindowListDisplaySnapshotTests: XCTestCase {

  func testCompositedWindowIDs_dropsExcludedAndKeepsOrder() {
    let result = WindowListDisplaySnapshot.compositedWindowIDs(
      onScreenWindowIDs: [40, 12, 7, 99],
      excluding: [12, 99]
    )

    XCTAssertEqual(result, [40, 7])
  }

  func testCompositedWindowIDs_returnsNilWhenNoExcludedWindowIsOnScreen() {
    XCTAssertNil(
      WindowListDisplaySnapshot.compositedWindowIDs(onScreenWindowIDs: [1, 2, 3], excluding: [42])
    )
  }

  func testFrozenSelection_keepsExplicitListWhenWindowServerOmitsOverlay() {
    XCTAssertEqual(
      WindowListDisplaySnapshot.compositedWindowIDs(
        onScreenWindowIDs: [1, 2, 3],
        excluding: [42],
        forFrozenSelection: true
      ),
      [1, 2, 3]
    )
  }

  func testFrozenSelection_emptyListDoesNotAllowUnfilteredCapture() {
    XCTAssertEqual(
      WindowListDisplaySnapshot.compositedWindowIDs(onScreenWindowIDs: [], excluding: [42], forFrozenSelection: true),
      []
    )
  }

  func testRecreatedOverlay_discardsFirstImageAndExcludesBothWindowIDs() async throws {
    let dimmed = try XCTUnwrap(TestImageFactory.solidColor(width: 1, height: 1))
    let clean = try XCTUnwrap(TestImageFactory.solidColor(width: 1, height: 1, red: 255, green: 255, blue: 255))
    var attempts: [Set<CGWindowID>] = []
    let result = await WindowListDisplaySnapshot.captureWithStableExclusions(
      excluding: [42, 7],
      currentExclusions: { [43, 7] },
      capture: { ids in
        attempts.append(ids)
        return ids.contains(43) ? clean : dimmed
      }
    )

    XCTAssertEqual(attempts, [[42, 7], [42, 43, 7]])
    XCTAssertTrue(result === clean)
  }

  func testRecreatedOverlay_fallsBackIfTheReplacementChangesAgain() async throws {
    let image = try XCTUnwrap(TestImageFactory.solidColor(width: 1, height: 1))
    var windowID: CGWindowID = 42
    var attempts = 0
    let result = await WindowListDisplaySnapshot.captureWithStableExclusions(
      excluding: [windowID],
      currentExclusions: {
        windowID += 1
        return [windowID]
      },
      capture: { _ in
        attempts += 1
        return image
      }
    )

    XCTAssertEqual(attempts, 2)
    XCTAssertNil(result)
  }

  func testDisappearingOverlay_doesNotRepeatCapture() async throws {
    let image = try XCTUnwrap(TestImageFactory.solidColor(width: 1, height: 1))
    var attempts = 0
    let result = await WindowListDisplaySnapshot.captureWithStableExclusions(
      excluding: [42, 7],
      currentExclusions: { [7] },
      capture: { _ in
        attempts += 1
        return image
      }
    )

    XCTAssertEqual(attempts, 1)
    XCTAssertTrue(result === image)
  }

  // MARK: - Hiding desktop elements

  private let icons = DesktopElementFilter(hidesIcons: true, hidesWidgets: false, hidesOwnApplication: false)

  private func owners(finder: pid_t) -> DesktopElementFilter.Owners {
    DesktopElementFilter.Owners(finder: [finder], notificationCenter: [20], otherWidgetHosts: [])
  }

  private func entry(id: CGWindowID, pid: pid_t, layer: Int) -> [String: Any] {
    [
      kCGWindowNumber as String: NSNumber(value: id),
      kCGWindowOwnerPID as String: NSNumber(value: pid),
      kCGWindowLayer as String: NSNumber(value: layer),
    ]
  }

  func testHidingDesktopElements_readsWindowListEntries() {
    let result = WindowListDisplaySnapshot.compositedWindowIDs(
      hiding: icons,
      excluding: [5],
      owners: { owners(finder: 10) },
      windowInfo: {
        [
          entry(id: 4, pid: 40, layer: 0),
          entry(id: 5, pid: 40, layer: 0),
          entry(id: 8, pid: 10, layer: -20),
        ]
      }
    )
    XCTAssertEqual(result, [4])
  }

  func testHidingDesktopElements_isRejectedWhenFinderRelaunchesDuringTheLookup() {
    var finderPIDs: [pid_t] = [10, 11]
    let result = WindowListDisplaySnapshot.compositedWindowIDs(
      hiding: icons,
      excluding: [],
      owners: { owners(finder: finderPIDs.removeFirst()) },
      windowInfo: { [entry(id: 4, pid: 40, layer: 0)] }
    )
    XCTAssertNil(result)
  }

  func testHidingDesktopElements_isRejectedWhenAnEntryIsUnreadable() {
    let unreadable: [String: Any] = [kCGWindowNumber as String: NSNumber(value: 9)]
    XCTAssertNil(WindowListDisplaySnapshot.compositedWindowIDs(
      hiding: icons,
      excluding: [],
      owners: { owners(finder: 10) },
      windowInfo: { [entry(id: 4, pid: 40, layer: 0), unreadable] }
    ))
    XCTAssertNil(WindowListDisplaySnapshot.compositedWindowIDs(
      hiding: icons,
      excluding: [],
      owners: { owners(finder: 10) },
      windowInfo: { nil }
    ))
  }

  func testCompositedWindowIDs_returnsNilForEmptyExclusion() {
    XCTAssertNil(
      WindowListDisplaySnapshot.compositedWindowIDs(onScreenWindowIDs: [1, 2, 3], excluding: [])
    )
  }
}
