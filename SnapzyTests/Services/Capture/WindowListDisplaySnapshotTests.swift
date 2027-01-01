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
