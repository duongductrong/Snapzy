//
//  LaunchRecoveryLocalizationTests.swift
//  SnapzyTests
//

import AppKit
import XCTest
@testable import Snapzy

final class LaunchRecoveryLocalizationTests: XCTestCase {
  func testEveryLanguageIncludesRecoveryChoicesAndExplanations() throws {
    let bundle = Bundle.main
    let root = try XCTUnwrap(bundle.resourceURL)
    let englishURL = root.appendingPathComponent("en.lproj/Errors.strings")
    let table = try PropertyListSerialization.propertyList(from: Data(contentsOf: englishURL), format: nil)
    let english = try XCTUnwrap(table as? [String: String])
    let keys = english.keys.filter { $0.hasPrefix("launch-recovery.") }
    for key in ["migration", "fresh-details", "database", "reset-details", "reset", "repair"] {
      XCTAssertTrue(keys.contains("launch-recovery." + key), key)
    }

    for language in bundle.localizations where language != "Base" {
      let url = root.appendingPathComponent("\(language).lproj/Errors.strings")
      let table = try PropertyListSerialization.propertyList(from: Data(contentsOf: url), format: nil)
      let values = try XCTUnwrap(table as? [String: String])
      for key in keys {
        let value = values[key]?.trimmingCharacters(in: .whitespacesAndNewlines)
        XCTAssertFalse(value?.isEmpty ?? true, "\(language) is missing \(key)")
      }
    }
  }

  @MainActor
  func testRecoveryChoicesPreserveOrderAndDisplayTheOriginalError() {
    let error = NSError(domain: "Test", code: 1, userInfo: [NSLocalizedDescriptionKey: "Sample error"])
    let path = "/sample/תיקייה/data.sqlite"
    let note = "Previous attempt failed"
    let migration = LaunchRecoveryAlert.migration(error: error, note: nil)
    let fresh = LaunchRecoveryAlert.confirmStartFresh(error: error, path: path)
    let database = LaunchRecoveryAlert.database(error: error, path: path, note: note)
    let reset = LaunchRecoveryAlert.confirmReset(error: error, path: path)

    for alert in [migration, fresh, database, reset] {
      XCTAssertEqual(alert.alertStyle, .critical)
      XCTAssertFalse(alert.messageText.isEmpty)
      XCTAssertTrue(alert.informativeText.contains(error.localizedDescription))
    }
    for alert in [fresh, database, reset] {
      XCTAssertTrue(alert.informativeText.contains("\u{2066}\(path)\u{2069}"))
    }
    XCTAssertTrue(database.informativeText.contains(note))
    XCTAssertEqual(migration.buttons.map(\.title), [
      L10n.LaunchRecovery.retry, L10n.LaunchRecovery.fresh + "…", L10n.Menu.quitSnapzy,
    ])
    XCTAssertEqual(database.buttons.map(\.title), [
      L10n.LaunchRecovery.repair, L10n.LaunchRecovery.reset + "…", L10n.Menu.quitSnapzy,
    ])
    XCTAssertEqual(fresh.buttons.map(\.title), [L10n.LaunchRecovery.fresh, L10n.Common.cancel])
    XCTAssertEqual(reset.buttons.map(\.title), [L10n.LaunchRecovery.reset, L10n.Common.cancel])
  }
}
