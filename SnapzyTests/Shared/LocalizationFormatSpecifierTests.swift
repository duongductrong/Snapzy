//
//  LocalizationFormatSpecifierTests.swift
//  SnapzyTests
//
//  A translation whose format specifiers differ from English reads its arguments
//  with the wrong type, which can crash the app (e.g. `%s` for a Swift `String`).
//

import XCTest
@testable import Snapzy

final class LocalizationFormatSpecifierTests: XCTestCase {
  func testTranslationsUseTheSameFormatSpecifiersAsEnglish() throws {
    let bundle = Bundle.main
    let english = try XCTUnwrap(bundle.url(forResource: "en", withExtension: "lproj"))
    let tables = try FileManager.default.contentsOfDirectory(at: english, includingPropertiesForKeys: nil)
      .filter { $0.pathExtension == "strings" }
    let languages = bundle.localizations.filter { $0 != "en" && $0 != "Base" }
    XCTAssertFalse(tables.isEmpty)
    XCTAssertFalse(languages.isEmpty)

    var comparedCount = 0
    for table in tables {
      let source = try strings(at: table)
      for language in languages {
        guard let folder = bundle.url(forResource: language, withExtension: "lproj") else { continue }
        let url = folder.appendingPathComponent(table.lastPathComponent)
        guard FileManager.default.fileExists(atPath: url.path) else { continue }
        let translated = try strings(at: url)
        for (key, value) in source {
          // Untranslated entries compile to their own key and take no arguments.
          guard let translation = translated[key], translation != key else { continue }
          comparedCount += 1
          XCTAssertEqual(
            try specifiers(in: translation),
            try specifiers(in: value),
            "\(table.lastPathComponent) \(language) \(key): \(translation)"
          )
        }
      }
    }
    XCTAssertGreaterThan(comparedCount, 1_000)
  }

  private func strings(at url: URL) throws -> [String: String] {
    let plist = try PropertyListSerialization.propertyList(from: Data(contentsOf: url), format: nil)
    return try XCTUnwrap(plist as? [String: Any]).compactMapValues { $0 as? String }
  }

  /// Sorted conversions without positions, since translations may reorder arguments.
  private func specifiers(in format: String) throws -> [String] {
    let text = format.replacingOccurrences(of: "%%", with: "")
    let regex = try NSRegularExpression(pattern: "%(?:[0-9]+\\$)?((?:\\.[0-9]+)?(?:l{0,2}[du]|@|f|s))")
    return regex.matches(in: text, range: NSRange(text.startIndex..., in: text))
      .compactMap { Range($0.range(at: 1), in: text).map { String(text[$0]) } }
      .sorted()
  }
}
