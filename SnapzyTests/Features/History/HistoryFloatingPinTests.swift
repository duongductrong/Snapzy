//
//  HistoryFloatingPinTests.swift
//  SnapzyTests
//
//  Unit tests for History Floating Panel pin functionality (Issue #552).
//

import AppKit
import Carbon.HIToolbox
import XCTest
@testable import Snapzy

@MainActor
final class HistoryFloatingPinTests: XCTestCase {

  override func setUp() async throws {
    try await super.setUp()
    HistoryFloatingManager.shared.hide()
  }

  override func tearDown() async throws {
    HistoryFloatingManager.shared.hide()
    try await super.tearDown()
  }

  // MARK: - Manager Pin State

  func testInitialPinState_isFalse() {
    XCTAssertFalse(HistoryFloatingManager.shared.isPinned)
  }

  func testTogglePin_togglesState() {
    let manager = HistoryFloatingManager.shared
    XCTAssertFalse(manager.isPinned)

    manager.togglePin()
    XCTAssertTrue(manager.isPinned)

    manager.togglePin()
    XCTAssertFalse(manager.isPinned)
  }

  func testHide_resetsPinnedState() {
    let manager = HistoryFloatingManager.shared
    manager.togglePin()
    XCTAssertTrue(manager.isPinned)

    manager.hide()
    XCTAssertFalse(manager.isPinned)
  }

  // MARK: - Panel Window Level

  func testPanelWindowLevel_elevatesWhenPinned() {
    let panel = HistoryFloatingPanel(contentRect: NSRect(x: 0, y: 0, width: 200, height: 200))
    XCTAssertEqual(panel.level, .floating)

    panel.updateWindowLevel(isPinned: true)
    let expectedPinnedLevel = NSWindow.Level(rawValue: NSWindow.Level.floating.rawValue + 2)
    XCTAssertEqual(panel.level, expectedPinnedLevel)

    // Higher than AnnotateWindow.activeEditorLevel (.floating + 1)
    let annotateActiveLevel = NSWindow.Level(rawValue: NSWindow.Level.floating.rawValue + 1)
    XCTAssertGreaterThan(panel.level.rawValue, annotateActiveLevel.rawValue)

    panel.updateWindowLevel(isPinned: false)
    XCTAssertEqual(panel.level, .floating)
  }

  // The monitor's decision is tested through `localArrowMonitorResult` with key state passed
  // in: CI runners do not reliably grant key-window status, so tests must not wait for it.

  func testLocalArrowMonitorRoutesPanelArrow() throws {
    let panel = HistoryFloatingPanel(contentRect: NSRect(x: 0, y: 0, width: 200, height: 200))
    defer { panel.close() }

    let expectation = expectation(forNotification: .historyMoveFocus, object: panel) { notification in
      notification.userInfo?["keyCode"] as? UInt16 == 124 &&
        notification.userInfo?["extendsSelection"] as? Bool == false
    }

    let event = try makeArrowEvent(keyCode: 124, modifiers: [.numericPad, .function], windowNumber: panel.windowNumber)
    XCTAssertNil(panel.localArrowMonitorResult(for: event, isActivePanel: true))
    wait(for: [expectation], timeout: 1.0)
  }

  func testLocalArrowMonitorRoutesShiftPanelArrow() throws {
    let panel = HistoryFloatingPanel(contentRect: NSRect(x: 0, y: 0, width: 200, height: 200))
    defer { panel.close() }

    let expectation = expectation(forNotification: .historyMoveFocus, object: panel) { notification in
      notification.userInfo?["keyCode"] as? UInt16 == 125 &&
        notification.userInfo?["extendsSelection"] as? Bool == true
    }

    let event = try makeArrowEvent(
      keyCode: 125,
      modifiers: [.numericPad, .function, .shift],
      windowNumber: panel.windowNumber
    )
    XCTAssertNil(panel.localArrowMonitorResult(for: event, isActivePanel: true))
    wait(for: [expectation], timeout: 1.0)
  }

  func testLocalArrowMonitorPassesArrowThroughWhenPanelIsNotActive() throws {
    let panel = HistoryFloatingPanel(contentRect: NSRect(x: 0, y: 0, width: 200, height: 200))
    defer { panel.close() }

    let unexpectedNotification = expectation(forNotification: .historyMoveFocus, object: panel, handler: nil)
    unexpectedNotification.isInverted = true

    let event = try makeArrowEvent(keyCode: 124, modifiers: [.numericPad, .function], windowNumber: panel.windowNumber)
    XCTAssertTrue(panel.localArrowMonitorResult(for: event, isActivePanel: false) === event)
    wait(for: [unexpectedNotification], timeout: 0.1)
  }

  func testLocalArrowMonitorPassesSearchTextInputArrowThrough() throws {
    let panel = HistoryFloatingPanel(contentRect: NSRect(x: 0, y: 0, width: 200, height: 200))
    let searchField = NSSearchField(frame: NSRect(x: 0, y: 0, width: 160, height: 24))
    searchField.stringValue = "abcdef"
    panel.contentView?.addSubview(searchField)
    XCTAssertTrue(panel.makeFirstResponder(searchField))
    XCTAssertTrue(panel.firstResponder is NSTextView)
    defer { panel.close() }

    let unexpectedNotification = expectation(forNotification: .historyMoveFocus, object: panel, handler: nil)
    unexpectedNotification.isInverted = true

    let event = try makeArrowEvent(keyCode: 123, modifiers: [.numericPad, .function], windowNumber: panel.windowNumber)
    XCTAssertTrue(panel.localArrowMonitorResult(for: event, isActivePanel: true) === event)
    wait(for: [unexpectedNotification], timeout: 0.1)
  }

  func testLocalArrowMonitorDoesNotRouteArrowTargetedAtAnotherWindow() throws {
    let panel = HistoryFloatingPanel(contentRect: NSRect(x: 0, y: 0, width: 200, height: 200))
    let otherWindow = NSPanel(
      contentRect: NSRect(x: 300, y: 300, width: 100, height: 100),
      styleMask: [.borderless, .nonactivatingPanel],
      backing: .buffered,
      defer: false
    )
    defer {
      panel.close()
      otherWindow.close()
    }
    XCTAssertNotEqual(otherWindow.windowNumber, panel.windowNumber)

    let unexpectedNotification = expectation(forNotification: .historyMoveFocus, object: panel, handler: nil)
    unexpectedNotification.isInverted = true

    // Even while the panel is active, an arrow aimed at another window passes through untouched.
    let event = try makeArrowEvent(keyCode: 124, modifiers: [.numericPad, .function], windowNumber: otherWindow.windowNumber)
    XCTAssertTrue(panel.localArrowMonitorResult(for: event, isActivePanel: true) === event)
    wait(for: [unexpectedNotification], timeout: 0.1)
  }

  // MARK: - Shortcut Handling

  func testHistoryCommandsIgnoreCapsLockAndKeypadFlags() throws {
    let panel = HistoryFloatingPanel(contentRect: NSRect(x: 0, y: 0, width: 200, height: 200))
    defer { panel.close() }

    let copy = try XCTUnwrap(NSEvent.keyEvent(
      with: .keyDown, location: .zero, modifierFlags: [.command, .capsLock],
      timestamp: 0, windowNumber: panel.windowNumber, context: nil,
      characters: "C", charactersIgnoringModifiers: "C", isARepeat: false, keyCode: 8
    ))
    let enter = try XCTUnwrap(NSEvent.keyEvent(
      with: .keyDown, location: .zero, modifierFlags: .numericPad,
      timestamp: 0, windowNumber: panel.windowNumber, context: nil,
      characters: "\u{3}", charactersIgnoringModifiers: "\u{3}", isARepeat: false, keyCode: 76
    ))
    let copied = expectation(forNotification: .historyCopySelection, object: panel)
    let activated = expectation(forNotification: .historyActivateSelection, object: panel)

    XCTAssertTrue(panel.performKeyEquivalent(with: copy))
    panel.keyDown(with: enter)
    wait(for: [copied, activated], timeout: 1, enforceOrder: true)
  }

  func testCmdPTogglesPin() {
    let manager = HistoryFloatingManager.shared
    let panel = HistoryFloatingPanel(contentRect: NSRect(x: 0, y: 0, width: 200, height: 200))

    XCTAssertFalse(manager.isPinned)

    let event = NSEvent.keyEvent(
      with: .keyDown,
      location: .zero,
      modifierFlags: .command,
      timestamp: 0,
      windowNumber: 0,
      context: nil,
      characters: "p",
      charactersIgnoringModifiers: "p",
      isARepeat: false,
      keyCode: 35
    )

    guard let event else {
      XCTFail("Failed to create Cmd+P event")
      return
    }

    let handled = panel.performKeyEquivalent(with: event)
    XCTAssertTrue(handled)
    XCTAssertTrue(manager.isPinned)

    let handledSecond = panel.performKeyEquivalent(with: event)
    XCTAssertTrue(handledSecond)
    XCTAssertFalse(manager.isPinned)
  }

  func testCmdP_ignoredWhenTextInputActive() {
    let manager = HistoryFloatingManager.shared
    let panel = HistoryFloatingPanel(contentRect: NSRect(x: 0, y: 0, width: 200, height: 200))

    let textView = NSTextView(frame: NSRect(x: 0, y: 0, width: 50, height: 50))
    panel.contentView?.addSubview(textView)
    let madeFirstResponder = panel.makeFirstResponder(textView)
    XCTAssertTrue(madeFirstResponder)

    XCTAssertFalse(manager.isPinned)

    let event = NSEvent.keyEvent(
      with: .keyDown,
      location: .zero,
      modifierFlags: .command,
      timestamp: 0,
      windowNumber: 0,
      context: nil,
      characters: "p",
      charactersIgnoringModifiers: "p",
      isARepeat: false,
      keyCode: 35
    )

    guard let event else {
      XCTFail("Failed to create Cmd+P event")
      return
    }

    let handled = panel.performKeyEquivalent(with: event)
    XCTAssertFalse(handled)
    XCTAssertFalse(manager.isPinned)
  }

  // MARK: - Localization

  func testPinLocalizationKeys_existAndAreNonEmpty() {
    let pinTitle = L10n.PreferencesHistory.pinPanel
    let unpinTitle = L10n.PreferencesHistory.unpinPanel

    XCTAssertFalse(pinTitle.isEmpty)
    XCTAssertFalse(unpinTitle.isEmpty)
    XCTAssertTrue(pinTitle.contains("⌘P"))
    XCTAssertTrue(unpinTitle.contains("⌘P"))
  }

  /// `makeKeyAndOrderFront` only takes effect synchronously when macOS lets the
  /// test host take focus. While another app holds focus (the user typing
  /// elsewhere during a long run), key status can be denied or arrive late, so
  /// ask for activation and wait for the window server before asserting.
  private func makeArrowEvent(
    keyCode: UInt16,
    modifiers: NSEvent.ModifierFlags,
    windowNumber: Int
  ) throws -> NSEvent {
    let characters: String
    switch keyCode {
    case 123: characters = "\u{F702}"
    case 124: characters = "\u{F703}"
    case 125: characters = "\u{F701}"
    case 126: characters = "\u{F700}"
    default: throw XCTSkip("Expected an arrow key code, got \(keyCode)")
    }

    return try XCTUnwrap(
      NSEvent.keyEvent(
        with: .keyDown,
        location: .zero,
        modifierFlags: modifiers,
        timestamp: 0,
        windowNumber: windowNumber,
        context: nil,
        characters: characters,
        charactersIgnoringModifiers: characters,
        isARepeat: false,
        keyCode: keyCode
      )
    )
  }
}
