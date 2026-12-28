//
//  MenuBarLayoutTests.swift
//  SnapzyTests
//

import AppKit
import XCTest
@testable import Snapzy

@MainActor
final class MenuBarLayoutTests: XCTestCase {
  func testCompactKeepsEveryCaptureAndClampsToSixThroughNine() {
    var layout = MenuBarLayout()
    XCTAssertEqual(layout.mode, .compact)
    XCTAssertEqual(layout.primary, [
      .allInOne, .captureArea, .captureAreaAnnotate, .captureFullscreen, .captureActiveWindow,
      .scrollingCapture, .captureOCR, .captureTranslate,
    ])
    for (requested, visible) in [(-1, 6), (6, 6), (7, 7), (8, 8), (9, 9), (20, 9)] {
      layout.setCount(requested)
      XCTAssertEqual(layout.primary.count, visible)
      assertComplete(layout)
    }
  }

  func testFullUsesOriginalOrderAndMovingFavoritesDoesNotChangeCompact() {
    var layout = MenuBarLayout()
    let initial = layout.primary
    layout.mode = .custom
    layout.move(.scrollingCapture, up: true)
    layout.setPinned(.allInOne, false)
    let custom = layout.primary
    XCTAssertEqual(custom[2], .scrollingCapture)
    XCTAssertTrue(layout.overflow.contains(.allInOne))
    layout.mode = .full
    XCTAssertEqual(layout.primary, MenuBarLayout.captures)
    XCTAssertTrue(layout.overflow.isEmpty)
    layout.mode = .compact
    XCTAssertEqual(layout.primary, initial)
    layout.mode = .custom
    XCTAssertEqual(layout.primary, custom)
    assertComplete(layout)
  }

  func testCustomPersistsEmptySelectionAndLeavesClassicPreferencesAlone() throws {
    let id = "SnapzyTests.Layout.\(UUID())"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: id))
    defer { defaults.removePersistentDomain(forName: id) }
    defaults.set(["captureArea"], forKey: PreferencesKeys.menuBarHiddenItems)
    defaults.set(["scrollingCapture", "allInOne"], forKey: PreferencesKeys.menuBarItemOrder)
    var layout = MenuBarLayout()
    layout.mode = .custom
    layout.setCount(9)
    layout.move(.captureArea, up: false)
    for item in MenuBarLayout.captures { layout.setPinned(item, false) }
    layout.setPinned(.screenMemory, true)
    layout.setPinned(.recordScreen, true)
    layout.save(to: defaults)
    let restored = MenuBarLayout(defaults: defaults)
    XCTAssertEqual(restored, layout)
    XCTAssertTrue(restored.primary.isEmpty)
    assertComplete(restored)
    XCTAssertEqual(defaults.stringArray(forKey: PreferencesKeys.menuBarHiddenItems), ["captureArea"])
    XCTAssertEqual(defaults.stringArray(forKey: PreferencesKeys.menuBarItemOrder), ["scrollingCapture", "allInOne"])
  }

  func testUnknownAndDuplicateItemsNeverDropCommandsOrBreakReordering() throws {
    let id = "SnapzyTests.Layout.\(UUID())"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: id))
    defer { defaults.removePersistentDomain(forName: id) }
    defaults.set("futureMode", forKey: PreferencesKeys.menuLayoutMode)
    defaults.set(99, forKey: PreferencesKeys.menuCompactCount)
    let order = ["removed", "captureTranslate", "captureTranslate", "automations", "recordScreen", "captureArea"]
    defaults.set(order, forKey: PreferencesKeys.menuCaptureOrder)
    defaults.set(order, forKey: PreferencesKeys.menuPinnedCaptures)
    var layout = MenuBarLayout(defaults: defaults)
    XCTAssertEqual(layout.mode, .compact)
    XCTAssertEqual(layout.compactCount, 9)
    layout.mode = .custom
    XCTAssertEqual(layout.primary, [.captureTranslate, .captureArea])
    let original = layout.order
    layout.move(.captureTranslate, up: true)
    layout.move(try XCTUnwrap(layout.order.last), up: false)
    layout.move(.openHistory, up: false)
    XCTAssertEqual(layout.order, original)
    layout.setPinned(.scrollingCapture, true)
    assertComplete(layout)
    layout.resetOrder()
    XCTAssertEqual(layout.order, MenuBarLayout().order)
    XCTAssertEqual(layout.pinned, MenuBarLayout().pinned)
    XCTAssertEqual(layout.compactCount, 9)
  }

  func testShortcutPreviewUsesTheMenuKeyIncludingFunctionKeys() {
    let item = NSMenuItem(title: "Test", action: nil, keyEquivalent: "a")
    item.keyEquivalentModifierMask = [.command, .shift, .option, .control]
    XCTAssertEqual(WorkspaceMenuPreview.shortcut(for: item), "⌃⌥⇧⌘A")
    item.keyEquivalentModifierMask = [.shift]
    item.keyEquivalent = "\u{F70F}"
    XCTAssertEqual(WorkspaceMenuPreview.shortcut(for: item), "⇧F12")
    item.keyEquivalent = "\u{F703}"
    XCTAssertEqual(WorkspaceMenuPreview.shortcut(for: item), "⇧→")
    item.keyEquivalent = ""
    XCTAssertEqual(WorkspaceMenuPreview.shortcut(for: item), "")
  }

  private func assertComplete(_ layout: MenuBarLayout, file: StaticString = #filePath, line: UInt = #line) {
    let all = layout.primary + layout.overflow
    XCTAssertEqual(Set(all), Set(MenuBarLayout.captures), file: file, line: line)
    XCTAssertEqual(all.count, MenuBarLayout.captures.count, file: file, line: line)
    XCTAssertFalse(all.contains(.screenMemory), file: file, line: line)
    XCTAssertFalse(all.contains(.automations), file: file, line: line)
  }
}
