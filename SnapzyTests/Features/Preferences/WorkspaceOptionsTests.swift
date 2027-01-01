//
//  WorkspaceOptionsTests.swift
//  SnapzyTests
//

import XCTest
@testable import Snapzy

@MainActor
final class WorkspaceOptionsTests: XCTestCase {
  func testSidebarAndFooterReachEveryPageExactlyOnce() {
    let pages = PreferencesTab.workspaceGroups.flatMap(\.tabs) + [.about]
    XCTAssertEqual(Set(pages), Set(PreferencesTab.allCases))
    XCTAssertEqual(pages.count, PreferencesTab.allCases.count)
    for page in pages {
      let entries = WorkspaceOptions.forPage(page)
      XCTAssertFalse(entries.isEmpty, "Missing options in \(page)")
      XCTAssertEqual(Set(entries.map(\.id)).count, entries.count, "Duplicate entry in \(page)")
    }
  }

  func testClassicOptionsRemainSearchableWithUpdateSettingsUnderAbout() {
    for original in PreferencesSearchEntry.catalog() {
      let moved = original.tab == .general && original.section == L10n.PreferencesGeneral.updatesSection
      let destination = moved ? PreferencesTab.about : original.tab
      let options = WorkspaceOptions.forPage(destination)
      XCTAssertTrue(options.contains { $0.title == original.title }, "\(destination) · \(original.title)")
    }
    XCTAssertTrue(WorkspaceOptions.results(for: "beta").contains { $0.tab == .about })
    XCTAssertTrue(WorkspaceOptions.results(for: "compact").contains { $0.tab == .menuBar })
  }

  func testSearchReplacesPageOptionsAndClearsStaleSelection() {
    var workspace = PreferencesWorkspace()
    workspace.catalog = true
    XCTAssertTrue(workspace.showingList)
    XCTAssertEqual(workspace.entries(for: .general).map(\.id), WorkspaceOptions.forPage(.general).map(\.id))

    workspace.query = "beta"
    XCTAssertFalse(workspace.catalog)
    XCTAssertTrue(workspace.entries(for: .general).contains { $0.tab == .about })
    workspace.active = workspace.results.first?.id

    workspace.query = "compact"
    XCTAssertNil(workspace.active)
    XCTAssertTrue(workspace.results.contains { $0.tab == .menuBar })
    workspace.query = "  "
    XCTAssertFalse(workspace.showingList)
    XCTAssertTrue(workspace.results.isEmpty)
    XCTAssertEqual(workspace.title(for: .general), PreferencesTab.general.title)
  }

  func testStandaloneResultPathIncludesPageAndPane() throws {
    let page = PreferencesSearchEntry(page: .capture)
    XCTAssertEqual(WorkspaceOptions.path(for: page, includingPage: true), "")
    let entry = try XCTUnwrap(WorkspaceOptions.forPage(.capture).first {
      $0.title == L10n.PreferencesCapture.frameRateTitle
    })
    let detail = WorkspaceOptions.path(for: entry)
    XCTAssertTrue(detail.hasPrefix(CaptureSettingsPane.recording.title))
    XCTAssertEqual(WorkspaceOptions.path(for: entry, includingPage: true), "\(page.title) › \(detail)")
  }

  func testResultsIncludeTheRightPaneForControlsOutsideTheInitialPage() throws {
    func pane(_ tab: PreferencesTab, _ title: String) throws -> String {
      try XCTUnwrap(WorkspaceOptions.forPage(tab).first { $0.title == title }?.pane)
    }
    XCTAssertEqual(try pane(.quickAccess, L10n.PreferencesQuickAccess.twoFingerSwipeTitle), "swipe")
    XCTAssertEqual(try pane(.quickAccess, L10n.PreferencesQuickAccess.overlaySizeTitle), "appearance")
    XCTAssertEqual(try pane(.quickAccess, L10n.PreferencesQuickAccess.dragAndDropTitle), "behaviour")
    XCTAssertEqual(try pane(.shortcuts, L10n.Actions.captureArea), "capture")
    XCTAssertEqual(try pane(.shortcuts, L10n.ShortcutOverlay.copyAndClose), "editor")
    XCTAssertEqual(try pane(.automations, L10n.Automations.pageActivity), "activity")
    XCTAssertEqual(try pane(.capture, L10n.PreferencesCapture.frameRateTitle), "recording")
  }
}
