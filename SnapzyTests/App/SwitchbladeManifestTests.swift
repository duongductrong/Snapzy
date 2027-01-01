//
//  SwitchbladeManifestTests.swift
//  SnapzyTests
//
//  Keeps the bundled Switchblade launcher manifest in step with snapzy:// routes.
//

import XCTest
@testable import Snapzy

final class SwitchbladeManifestTests: XCTestCase {
  /// Published names: users' hotkeys and aliases point to them, so never rename one.
  private let expectedActions: [String: SnapzyDeepLinkAction] = [
    "capture-all-in-one": .captureAllInOne,
    "capture-area": .captureArea,
    "capture-fullscreen": .captureFullscreen,
    "capture-application": .captureApplication,
    "capture-active-window": .captureActiveWindow,
    "capture-area-annotate": .captureAreaAnnotate,
    "capture-scrolling": .captureScrolling,
    "capture-ocr": .captureOCR,
    "capture-object-cutout": .captureObjectCutout,
    "record-screen": .recordScreen,
    "record-application": .recordApplication,
    "open-annotate": .openAnnotate,
    "open-video-editor": .openVideoEditor,
    "open-cloud-uploads": .openCloudUploads,
    "open-capture-history": .openHistory,
    "show-shortcuts": .showShortcuts,
    "open-settings": .openSettings(nil),
  ]

  func testPackIdentityIsStable() throws {
    let header = try XCTUnwrap(manifestBlocks().first)

    XCTAssertEqual(header.value(at: "schema")?.intValue, 1)
    XCTAssertEqual(header.value(at: "slug")?.stringValue, "snapzy")
  }

  func testCommandsOpenTheirExpectedDeepLinks() throws {
    let commands = try manifestBlocks().dropFirst()
    var names: [String] = []

    for command in commands {
      let name = try XCTUnwrap(command.value(at: "name")?.stringValue)
      let urlString = try XCTUnwrap(command.value(at: "url")?.stringValue, name)
      let url = try XCTUnwrap(URL(string: urlString), name)
      let action = try XCTUnwrap(SnapzyDeepLinkAction(url: url), name)

      XCTAssertEqual(action, expectedActions[name], name)
      names.append(name)
    }

    XCTAssertEqual(names.sorted(), expectedActions.keys.sorted())
  }

  /// Link-only commands cannot run code, and Switchblade loads them without extra trust checks.
  func testCommandsOnlyOpenLinks() throws {
    let allowedKeys: Set<String> = ["name", "title", "subtitle", "icon", "keywords", "url"]

    for command in try manifestBlocks().dropFirst() {
      XCTAssertEqual(Set(command.root.keys), allowedKeys)
    }
  }

  /// The pack header followed by one document per command. `SimpleTOMLParser` has no
  /// arrays of tables, so the file is split on their header first.
  private func manifestBlocks() throws -> [SimpleTOMLDocument] {
    let url = try XCTUnwrap(Bundle.main.url(forResource: "switchblade", withExtension: "toml"))
    return try String(contentsOf: url, encoding: .utf8)
      .components(separatedBy: "[[commands]]")
      .map(SimpleTOMLParser.parse)
  }
}
