//
//  RecordingToolbarDisplayStyleTests.swift
//  SnapzyTests
//
//  Pre-record toolbar (⌘⇧5) display style preference and its config round-trip.
//

import XCTest
@testable import Snapzy

@MainActor
final class RecordingToolbarDisplayStyleTests: XCTestCase {

  private var defaults: UserDefaults!
  private let suiteName = "RecordingToolbarDisplayStyleTests"

  override func setUp() {
    super.setUp()
    defaults = UserDefaults(suiteName: suiteName)
    defaults.removePersistentDomain(forName: suiteName)
  }

  override func tearDown() {
    defaults.removePersistentDomain(forName: suiteName)
    defaults = nil
    super.tearDown()
  }

  func testDefaultsToStackedTiles() {
    let style = RecordingToolbarPreferences.toolbarDisplayStyle(defaults: defaults)
    XCTAssertEqual(style, .iconAndLabel)
    XCTAssertFalse(style.usesClassicRecordingToolbar)
  }

  func testReadsEveryStoredStyle() {
    for style in RecordingToolbarDisplayStyle.allCases {
      defaults.set(style.rawValue, forKey: PreferencesKeys.recordingToolbarDisplayStyle)
      XCTAssertEqual(RecordingToolbarPreferences.toolbarDisplayStyle(defaults: defaults), style)
    }
  }

  func testUnknownStoredValueFallsBackToIconOnly() {
    defaults.set("holographic", forKey: PreferencesKeys.recordingToolbarDisplayStyle)
    XCTAssertEqual(RecordingToolbarPreferences.toolbarDisplayStyle(defaults: defaults), .iconAndLabel)
  }

  func testOnlyIconOnlyKeepsClassicToolbar() {
    let classic = RecordingToolbarDisplayStyle.allCases.filter(\.usesClassicRecordingToolbar)
    XCTAssertEqual(classic, [.iconOnly])
  }

  func testTallStylesUseTallerDivider() {
    XCTAssertGreaterThan(
      RecordingToolbarDisplayStyle.iconAndLabel.recordingToolbarDividerHeight,
      RecordingToolbarDisplayStyle.compactPill.recordingToolbarDividerHeight
    )
    XCTAssertEqual(
      RecordingToolbarDisplayStyle.iconOnly.recordingToolbarDividerHeight,
      ToolbarConstants.dividerHeight
    )
  }
}
