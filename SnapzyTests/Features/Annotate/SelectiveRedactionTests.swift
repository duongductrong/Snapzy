//
//  SelectiveRedactionTests.swift
//  SnapzyTests
//

import XCTest
@testable import Snapzy

final class SelectiveRedactionTests: XCTestCase {
  private let detector = AnnotateSensitiveDataDetector()

  func testCategoryStorageSeparatesMissingFromEmptyAndPreservesAutomationDefaults() throws {
    let suite = "redact-tests-\(UUID().uuidString)"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    XCTAssertEqual(EditorRedactionSelection.current(in: defaults).categories,
                   [.emails, .phoneNumbers, .urls, .ipAddresses, .paymentCards, .credentials])
    defaults.set("", forKey: PreferencesKeys.editorRedactionCategories)
    XCTAssertTrue(EditorRedactionSelection.current(in: defaults).categories.isEmpty)
    defaults.set("unknown,faces,ipAddresses,faces", forKey: PreferencesKeys.editorRedactionCategories)
    XCTAssertEqual(EditorRedactionSelection.current(in: defaults).stored, "ipAddresses,faces")
    XCTAssertEqual(AutomationRedactConfig().categories, [.emails, .phoneNumbers, .paymentCards, .credentials])
    let config = AutomationRedactConfig(categories: [.ipAddresses, .urls], style: .solid)
    let encoded = try JSONEncoder().encode(config)
    XCTAssertEqual(try JSONDecoder().decode(AutomationRedactConfig.self, from: encoded), config)
  }

  func testIPAddressesAreValidatedAndDoNotIncludePortsOrNetworkPrefixes() {
    let text = "🌍 10.1.2.3/24 192.0.2.1:443 [2001:db8::cafe]:80 ::1 ::ffff:10.0.0.1 999.1.2.3 3.14 12:30:44"
    let matches = detector.detect(in: text, categories: [.ipAddresses])
    XCTAssertEqual(matches.map { (text as NSString).substring(with: $0.range) },
                   ["10.1.2.3", "192.0.2.1", "2001:db8::cafe", "::1", "::ffff:10.0.0.1"])
    XCTAssertTrue(matches.allSatisfy { $0.kind == .ipAddress })
  }

  func testExcludingAnIPKeepsItVisibleEvenInALinkWithoutDisclosingThePath() {
    let text = "server https://192.0.2.13:443/path?token=private contact admin@example.org"
    let ranges = detector.detect(in: text, categories: EditorRedactionSelection.initial.categories.subtracting([.ipAddresses])).map(\.range)
    let address = (text as NSString).range(of: "192.0.2.13")
    XCTAssertTrue(ranges.allSatisfy { NSIntersectionRange($0, address).length == 0 })
    for fragment in ["private", "admin@example.org"] {
      let range = (text as NSString).range(of: fragment)
      XCTAssertTrue(ranges.contains { NSIntersectionRange($0, range) == range })
    }
    XCTAssertEqual(detector.detect(in: text, categories: [.ipAddresses]).map(\.range), [address])
  }

  func testOnlyTheLiteralHostIsExemptFromLinkRedaction() {
    let text = "https://192.0.2.17:443/share/198.51.100.1?key=203.0.113.24"
    let ranges = detector.detect(in: text, categories: [.urls]).map(\.range)
    let host = (text as NSString).range(of: "192.0.2.17")
    XCTAssertTrue(ranges.allSatisfy { NSIntersectionRange($0, host).length == 0 })
    for fragment in ["198.51.100.1", "203.0.113.24"] {
      let range = (text as NSString).range(of: fragment)
      XCTAssertTrue(ranges.contains { NSIntersectionRange($0, range) == range }, fragment)
    }

    let link = "https://[2001:db8::1]:8080/path"
    let hidden = detector.detect(in: link, categories: [.urls]).map { (link as NSString).substring(with: $0.range) }
    XCTAssertEqual(hidden, ["https://[", "]:8080/path"])
  }

  func testSelectionIsAppliedBeforeMergingOrExpanding() {
    let text = "long-address@example.org 10.0.0.1"
    XCTAssertTrue(detector.detect(in: text, categories: []).isEmpty)
    let matches = detector.detect(in: text, categories: [.emails])
    XCTAssertEqual(matches.map(\.kind), [.email])
    let rect = AnnotateSensitiveRedactionService.redactionRect(
      forMatchRect: CGRect(x: 10, y: 15, width: 200, height: 20),
      lineRect: CGRect(x: 10, y: 15, width: 295, height: 20),
      matchRange: (text as NSString).range(of: "long-address@example.org"),
      text: text, kind: .email, imageSize: CGSize(width: 320, height: 100)
    )
    XCTAssertLessThan(rect.maxX, 225)
    XCTAssertTrue(detector.detect(in: "4111 1111 1111 1111", categories: [.phoneNumbers]).isEmpty)
    XCTAssertTrue(detector.detect(in: "server 192.168.128.222", categories: [.phoneNumbers, .urls]).isEmpty)
    XCTAssertEqual(detector.detect(in: "password=192.0.2.42", categories: [.credentials]).map(\.kind), [.credential])
  }
}
