//
//  RecordingPreRecordShortcutTests.swift
//  SnapzyTests
//
//  Regression coverage for the pre-record shortcut leak: a key that toggles the
//  recording selection mode must be consumed instead of reaching the focused app.
//

import AppKit
import Carbon.HIToolbox
@testable import Snapzy
import XCTest

@MainActor
final class RecordingPreRecordShortcutTests: XCTestCase {

  private var savedShortcutDefaults: UserDefaults!
  private var savedLastArea: Any?

  override func setUp() {
    super.setUp()
    savedShortcutDefaults = CaptureOverlayShortcutSettings.defaults
    CaptureOverlayShortcutSettings.defaults = UserDefaultsFactory.make()
    savedLastArea = UserDefaults.standard.object(forKey: PreferencesKeys.recordingLastAreaRect)
  }

  override func tearDown() {
    CaptureOverlayShortcutSettings.defaults = savedShortcutDefaults ?? .standard
    UserDefaults.standard.set(savedLastArea, forKey: PreferencesKeys.recordingLastAreaRect)
    super.tearDown()
  }

  func testApplicationToggleShortcutIsConsumedBeforeRecording() async throws {
    let coordinator = RecordingCoordinator(
      shortcutKeyTap: RecordingShortcutKeyTap(dependencies: .unavailable)
    )
    let rect = CGRect(x: 100, y: 100, width: 640, height: 480)
    var sessionEnded: CheckedContinuation<Void, Never>?
    coordinator.showToolbar(for: rect, onSessionEnded: { sessionEnded?.resume() })
    let toolbar = try XCTUnwrap(coordinator.toolbarWindow)

    let toggleEvent = try makeKeyEvent(kVK_ANSI_A, characters: "a")
    XCTAssertTrue(coordinator.testShouldConsumePreRecordKeyEvent(toggleEvent))
    // The decision is side-effect free: the mode only changes when the event is handled.
    XCTAssertEqual(toolbar.captureMode, .area)

    let unrelatedEvent = try makeKeyEvent(kVK_ANSI_B, characters: "b")
    XCTAssertFalse(coordinator.testShouldConsumePreRecordKeyEvent(unrelatedEvent))

    await withCheckedContinuation { continuation in
      sessionEnded = continuation
      coordinator.cancel()
    }
  }

  func testCustomizedToggleShortcutMovesConsumptionToThatKey() async throws {
    CaptureOverlayShortcutSettings.setRecordingApplicationCaptureShortcut(
      CaptureOverlayShortcut(keyCode: UInt32(kVK_ANSI_B), modifiers: 0)
    )

    let coordinator = RecordingCoordinator(
      shortcutKeyTap: RecordingShortcutKeyTap(dependencies: .unavailable)
    )
    let rect = CGRect(x: 100, y: 100, width: 640, height: 480)
    var sessionEnded: CheckedContinuation<Void, Never>?
    coordinator.showToolbar(for: rect, onSessionEnded: { sessionEnded?.resume() })

    XCTAssertFalse(
      coordinator.testShouldConsumePreRecordKeyEvent(try makeKeyEvent(kVK_ANSI_A, characters: "a"))
    )
    XCTAssertTrue(
      coordinator.testShouldConsumePreRecordKeyEvent(try makeKeyEvent(kVK_ANSI_B, characters: "b"))
    )

    await withCheckedContinuation { continuation in
      sessionEnded = continuation
      coordinator.cancel()
    }
  }

  private func makeKeyEvent(_ keyCode: Int, characters: String) throws -> NSEvent {
    try XCTUnwrap(
      NSEvent.keyEvent(
        with: .keyDown,
        location: .zero,
        modifierFlags: [],
        timestamp: 0,
        windowNumber: 0,
        context: nil,
        characters: characters,
        charactersIgnoringModifiers: characters,
        isARepeat: false,
        keyCode: UInt16(keyCode)
      )
    )
  }
}
