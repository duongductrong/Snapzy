//
//  LocalizationUntranslatedKeyTests.swift
//  SnapzyTests
//
//  A partly translated catalog can compile entries whose value is the key itself.
//  The lookup then finds that entry and shows the raw key (e.g. `video-editor.ai.step-cut`)
//  instead of falling back to the English default.
//

import XCTest
@testable import Snapzy

final class LocalizationUntranslatedKeyTests: XCTestCase {
  func testReviewedLanguagesCoverAllEnglishStrings() throws {
    let resources = try XCTUnwrap(Bundle.main.resourceURL)
    let tables = try FileManager.default.contentsOfDirectory(
      at: resources.appendingPathComponent("en.lproj"), includingPropertiesForKeys: nil
    ).filter { $0.pathExtension == "strings" }
    XCTAssertFalse(tables.isEmpty)

    func entries(in url: URL) throws -> [String: String] {
      let plist = try PropertyListSerialization.propertyList(from: Data(contentsOf: url), format: nil)
      return try XCTUnwrap(plist as? [String: String])
    }

    for table in tables {
      let expected = try entries(in: table)
      for language in ["de", "fr", "es", "he"] {
        let path = "\(language).lproj/\(table.lastPathComponent)"
        let translated = try entries(in: resources.appendingPathComponent(path))
        let missing = expected.keys.filter { key in
          guard let text = translated[key] else { return true }
          // Relative times can be expressed entirely with a prefix.
          return key != "cloud-usage.ago-suffix" && text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        XCTAssertTrue(missing.isEmpty, "\(path) missing translations for \(missing.sorted())")
      }
    }
  }

  func testNoShippedStringEqualsItsOwnKey() throws {
    let bundle = Bundle.main
    let languages = bundle.localizations.filter { $0 != "Base" }
    XCTAssertFalse(languages.isEmpty)

    var checkedTables = 0
    var offenders: [String: [String]] = [:]
    for language in languages {
      guard let folder = bundle.url(forResource: language, withExtension: "lproj") else { continue }
      let tables = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
        .filter { $0.pathExtension == "strings" && $0.lastPathComponent != "InfoPlist.strings" }
      for table in tables {
        checkedTables += 1
        let plist = try PropertyListSerialization.propertyList(from: Data(contentsOf: table), format: nil)
        let entries = try XCTUnwrap(plist as? [String: Any]).compactMapValues { $0 as? String }
        let raw = entries.filter { $0.key == $0.value }.map(\.key).sorted()
        if !raw.isEmpty {
          offenders["\(language)/\(table.lastPathComponent)"] = raw
        }
      }
    }

    XCTAssertGreaterThan(checkedTables, 100)
    for (table, keys) in offenders.sorted(by: { $0.key < $1.key }) {
      XCTFail("\(table): \(keys.count) entries equal their key, e.g. \(keys.prefix(3).joined(separator: ", "))")
    }
  }

  func testPortugueseLookupFallsBackToEnglishForVideoEditor() throws {
    let english = "Removed clip %@"
    let value = L10n.string(
      "video-editor.ai.step-delete-clip",
      defaultValue: english,
      localeIdentifier: "pt-BR",
      comment: ""
    )
    XCTAssertNotEqual(value, "video-editor.ai.step-delete-clip")
  }

  func testPortugueseScreenMemoryStillTranslated() throws {
    let english = "Close"
    let value = L10n.string(
      "screen-memory.action-close",
      defaultValue: english,
      localeIdentifier: "pt-BR",
      comment: ""
    )
    XCTAssertNotEqual(value, "screen-memory.action-close")
    XCTAssertNotEqual(value, english)
  }
}
