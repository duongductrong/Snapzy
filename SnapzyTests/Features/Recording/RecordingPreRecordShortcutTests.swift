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

  /// Fake tap backend that reports Accessibility trust and records enable/invalidate calls,
  /// so the coordinator's tap lifecycle can be asserted without a real CGEventTap.
  private final class FakeTapBackend {
    /// Explicit and nonisolated: the synthesized main-actor deinit hops through the
    /// back-deployed swift_task_deinitOnExecutor, which aborts on macOS 13-15 (#668).
    nonisolated deinit {}

    var enableCalls: [Bool] = []
    var invalidateCount = 0

    var dependencies: RecordingShortcutKeyTap.Dependencies {
      RecordingShortcutKeyTap.Dependencies(
        isAccessibilityTrusted: { true },
        createTap: { _, _ in NSObject() },
        createRunLoopSource: { _ in
          var context = CFRunLoopSourceContext()
          return CFRunLoopSourceCreate(nil, 0, &context)
        },
        setTapEnabled: { [self] _, enabled in enableCalls.append(enabled) },
        invalidateTap: { [self] _ in invalidateCount += 1 }
      )
    }
  }

  func testCoordinatorRunsTapForPreRecordSessionAndStopsItOnCancel() async throws {
    let backend = FakeTapBackend()
    let tap = RecordingShortcutKeyTap(dependencies: backend.dependencies)
    let coordinator = RecordingCoordinator(shortcutKeyTap: tap)
    var sessionEnded: CheckedContinuation<Void, Never>?
    coordinator.showToolbar(
      for: CGRect(x: 100, y: 100, width: 640, height: 480),
      onSessionEnded: { sessionEnded?.resume() }
    )

    XCTAssertTrue(tap.isRunning)
    XCTAssertNotNil(tap.shouldConsume)

    await withCheckedContinuation { continuation in
      sessionEnded = continuation
      coordinator.cancel()
    }

    XCTAssertFalse(tap.isRunning)
    XCTAssertNil(tap.shouldConsume)
    XCTAssertEqual(backend.invalidateCount, 1)
  }

  func testTapConsumesToggleWithoutRunningItsActionInsideTheCallback() async throws {
    let backend = FakeTapBackend()
    let tap = RecordingShortcutKeyTap(dependencies: backend.dependencies)
    let coordinator = RecordingCoordinator(shortcutKeyTap: tap)
    var deferred: [@MainActor () -> Void] = []
    coordinator.preRecordActionScheduler = { deferred.append($0) }
    var sessionEnded: CheckedContinuation<Void, Never>?
    coordinator.showToolbar(
      for: CGRect(x: 100, y: 100, width: 640, height: 480),
      onSessionEnded: { sessionEnded?.resume() }
    )
    let toolbar = try XCTUnwrap(coordinator.toolbarWindow)

    let consumed = tap.shouldConsume?(try makeKeyEvent(kVK_ANSI_A, characters: "a"))

    // Consumed, but nothing ran yet: the tap, the toolbar and the mode are untouched.
    XCTAssertEqual(consumed, true)
    XCTAssertEqual(deferred.count, 1)
    XCTAssertTrue(tap.isRunning)
    XCTAssertEqual(toolbar.captureMode, .area)

    let unrelated = tap.shouldConsume?(try makeKeyEvent(kVK_ANSI_B, characters: "b"))
    XCTAssertEqual(unrelated, false)
    XCTAssertEqual(deferred.count, 1)

    await withCheckedContinuation { continuation in
      sessionEnded = continuation
      coordinator.cancel()
    }
  }

  func testTapObservesEscapeWithoutSwallowingAndCancelsSession() async throws {
    let backend = FakeTapBackend()
    let tap = RecordingShortcutKeyTap(dependencies: backend.dependencies)
    let coordinator = RecordingCoordinator(shortcutKeyTap: tap)
    var deferred: [@MainActor () -> Void] = []
    coordinator.preRecordActionScheduler = { deferred.append($0) }
    var sessionEnded: CheckedContinuation<Void, Never>?
    coordinator.showToolbar(
      for: CGRect(x: 100, y: 100, width: 640, height: 480),
      onSessionEnded: { sessionEnded?.resume() }
    )

    let escape = try makeKeyEvent(kVK_Escape, characters: "\u{1B}")
    let repeatEscape = try makeKeyEvent(kVK_Escape, characters: "\u{1B}", isARepeat: true)

    // The tap must not swallow Escape: it types nothing, and the app beneath keeps it.
    // Observing it passively still schedules a deferred cancel so Escape works even when
    // AppKit's global monitor stops delivering events after sleep/wake or long uptime.
    XCTAssertEqual(tap.shouldConsume?(escape), false)
    XCTAssertEqual(deferred.count, 1)
    XCTAssertEqual(tap.shouldConsume?(repeatEscape), false)
    XCTAssertEqual(deferred.count, 1, "auto-repeat Escape must not schedule another cancel")
    // The session itself still treats Escape as handled (monitor path).
    XCTAssertTrue(coordinator.testShouldConsumePreRecordKeyEvent(escape))

    await withCheckedContinuation { continuation in
      sessionEnded = continuation
      deferred.removeFirst()()
    }

    XCTAssertFalse(coordinator.isActive)
    XCTAssertFalse(tap.isRunning)
    XCTAssertEqual(backend.invalidateCount, 1)
  }

  func testStaleTapEscapeDoesNotCancelSubsequentRecordingSession() async throws {
    let backend = FakeTapBackend()
    let tap = RecordingShortcutKeyTap(dependencies: backend.dependencies)
    let coordinator = RecordingCoordinator(shortcutKeyTap: tap)
    var deferred: [@MainActor () -> Void] = []
    coordinator.preRecordActionScheduler = { deferred.append($0) }
    var sessionEnded: CheckedContinuation<Void, Never>?
    coordinator.showToolbar(
      for: CGRect(x: 100, y: 100, width: 640, height: 480),
      onSessionEnded: { sessionEnded?.resume() }
    )

    let escape = try makeKeyEvent(kVK_Escape, characters: "\u{1B}")
    XCTAssertEqual(tap.shouldConsume?(escape), false)
    XCTAssertEqual(deferred.count, 1)
    let staleEscapeAction = deferred.removeFirst()

    // Session 1 ends via another path (e.g. local/global monitor) before the deferred tap work runs.
    await withCheckedContinuation { continuation in
      sessionEnded = continuation
      coordinator.cancel()
    }

    // Session 2 opens; firing the stale deferred action from session 1 must be a no-op.
    coordinator.showToolbar(
      for: CGRect(x: 100, y: 100, width: 640, height: 480),
      onSessionEnded: { sessionEnded?.resume() }
    )
    staleEscapeAction()
    XCTAssertTrue(coordinator.isActive)
    XCTAssertTrue(tap.isRunning)

    await withCheckedContinuation { continuation in
      sessionEnded = continuation
      coordinator.cancel()
    }
  }

  private func makeKeyEvent(_ keyCode: Int, characters: String, isARepeat: Bool = false) throws -> NSEvent {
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
        isARepeat: isARepeat,
        keyCode: UInt16(keyCode)
      )
    )
  }
}
