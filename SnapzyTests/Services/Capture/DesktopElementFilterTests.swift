//
//  DesktopElementFilterTests.swift
//  SnapzyTests
//
//  Unit tests for which windows "Hide desktop icons / widgets" leaves out of a snapshot.
//

@testable import Snapzy
import XCTest

final class DesktopElementFilterTests: XCTestCase {
  private typealias Window = DesktopElementFilter.Window

  private let finder: pid_t = 10
  private let notificationCenter: pid_t = 20
  private let widgetHost: pid_t = 21
  private let wallpaper: pid_t = 30
  private let otherApp: pid_t = 40
  private let ownPID: pid_t = 50

  private var owners: DesktopElementFilter.Owners {
    DesktopElementFilter.Owners(
      finder: [finder],
      notificationCenter: [notificationCenter],
      otherWidgetHosts: [widgetHost]
    )
  }

  /// Front to back, with the layers measured on macOS 27.
  private var windows: [Window] {
    [
      Window(id: 1, ownerPID: notificationCenter, layer: 23), // banner
      Window(id: 2, ownerPID: ownPID, layer: 25), // floating Snapzy window
      Window(id: 3, ownerPID: finder, layer: 3), // Quick Look preview
      Window(id: 4, ownerPID: finder, layer: 0), // open Finder window
      Window(id: 5, ownerPID: otherApp, layer: 0),
      Window(id: 6, ownerPID: notificationCenter, layer: -2_147_483_601), // desktop widget
      Window(id: 7, ownerPID: widgetHost, layer: 0),
      Window(id: 8, ownerPID: finder, layer: -2_147_483_603), // desktop icons
      Window(id: 9, ownerPID: wallpaper, layer: -2_147_483_625),
    ]
  }

  private func filter(icons: Bool = false, widgets: Bool = false, own: Bool = false) -> DesktopElementFilter {
    DesktopElementFilter(hidesIcons: icons, hidesWidgets: widgets, hidesOwnApplication: own)
  }

  private func ids(
    _ filter: DesktopElementFilter,
    windows: [Window]? = nil,
    owners: DesktopElementFilter.Owners? = nil,
    excluding excluded: Set<CGWindowID> = []
  ) -> [CGWindowID]? {
    filter.compositedWindowIDs(
      windows: windows ?? self.windows,
      owners: owners ?? self.owners,
      ownPID: ownPID,
      excluding: excluded
    )
  }

  func testHidesIcons_dropsOnlyTheDesktopWindowAndKeepsOpenAndRaisedFinderWindows() {
    XCTAssertEqual(ids(filter(icons: true)), [1, 2, 3, 4, 5, 6, 7, 9])
  }

  func testHidesWidgets_dropsEveryWidgetProcessWindowOnAnyLayer() {
    XCTAssertEqual(ids(filter(widgets: true)), [2, 3, 4, 5, 8, 9])
  }

  func testHidesBoth_keepsOrderAndWallpaper() {
    XCTAssertEqual(ids(filter(icons: true, widgets: true)), [2, 3, 4, 5, 9])
  }

  func testCaptureChromeIsDroppedTogetherWithDesktopElements() {
    XCTAssertEqual(ids(filter(icons: true, widgets: true), excluding: [5]), [2, 3, 4, 9])
  }

  func testHidesOwnApplication_dropsWindowsMissingFromTheChromeRegistry() {
    XCTAssertEqual(ids(filter(icons: true, widgets: true, own: true)), [3, 4, 5, 9])
  }

  func testEmptyWindowList_isRejected() {
    XCTAssertNil(ids(filter(icons: true), windows: []))
  }

  func testMissingFinder_isRejectedOnlyWhenIconsAreHidden() {
    let relaunching = DesktopElementFilter.Owners(
      finder: [],
      notificationCenter: [notificationCenter],
      otherWidgetHosts: []
    )
    XCTAssertNil(ids(filter(icons: true), owners: relaunching))
    XCTAssertNotNil(ids(filter(widgets: true), owners: relaunching))
  }

  func testIsRunning_isFalseOnceTheProcessHasQuit() throws {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/true")
    try process.run()
    process.waitUntilExit()

    XCTAssertFalse(DesktopElementFilter.Owners.isRunning(process.processIdentifier))
    XCTAssertTrue(DesktopElementFilter.Owners.isRunning(getpid()))
  }

  func testMissingNotificationCenter_isRejectedOnlyWhenWidgetsAreHidden() {
    let relaunching = DesktopElementFilter.Owners(finder: [finder], notificationCenter: [], otherWidgetHosts: [])
    XCTAssertNil(ids(filter(widgets: true), owners: relaunching))
    XCTAssertNotNil(ids(filter(icons: true), owners: relaunching))
  }

  func testUnknownProcessAtDesktopIconLevel_isRejectedOnlyWhenIconsAreHidden() {
    let iconLevel = Int(CGWindowLevelForKey(.desktopIconWindow))
    let relaunchedFinder = windows + [Window(id: 11, ownerPID: 99, layer: iconLevel)]
    XCTAssertNil(ids(filter(icons: true), windows: relaunchedFinder))
    XCTAssertNotNil(ids(filter(widgets: true), windows: relaunchedFinder))
  }

  func testNothingToHideOnScreen_keepsEveryWindow() {
    let plain = [Window(id: 5, ownerPID: otherApp, layer: 0), Window(id: 9, ownerPID: wallpaper, layer: -20)]
    XCTAssertEqual(ids(filter(icons: true, widgets: true), windows: plain), [5, 9])
  }

  func testForCoreGraphics_cursorAlwaysNeedsScreenCaptureKit() {
    XCTAssertNil(coreGraphicsFilter(showCursor: true))
    XCTAssertNil(coreGraphicsFilter(showCursor: true, icons: true))
  }

  func testForCoreGraphics_carriesEachToggle() {
    XCTAssertEqual(coreGraphicsFilter(), DesktopElementFilter.none)
    XCTAssertEqual(coreGraphicsFilter(icons: true, own: true), filter(icons: true, own: true))
    XCTAssertEqual(coreGraphicsFilter(widgets: true), filter(widgets: true))
  }

  func testForCoreGraphics_optOutOnlyAffectsHiddenDesktopElements() {
    XCTAssertNil(coreGraphicsFilter(icons: true, optOut: true))
    XCTAssertNil(coreGraphicsFilter(widgets: true, optOut: true))
    XCTAssertEqual(coreGraphicsFilter(own: true, optOut: true), filter(own: true))
  }

  private func coreGraphicsFilter(
    showCursor: Bool = false,
    icons: Bool = false,
    widgets: Bool = false,
    own: Bool = false,
    optOut: Bool = false
  ) -> DesktopElementFilter? {
    DesktopElementFilter.forCoreGraphics(
      showCursor: showCursor,
      hidesIcons: icons,
      hidesWidgets: widgets,
      hidesOwnApplication: own,
      usesScreenCaptureKit: optOut
    )
  }

  func testIsActive_ignoresOwnApplicationAlone() {
    XCTAssertFalse(DesktopElementFilter.none.isActive)
    XCTAssertFalse(filter(own: true).isActive)
    XCTAssertTrue(filter(icons: true).isActive)
    XCTAssertTrue(filter(widgets: true).isActive)
  }
}
