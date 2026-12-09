//
//  RecordingShortcutKeyTapTests.swift
//  SnapzyTests
//
//  Routing tests for the consuming pre-record shortcut key tap.
//

import AppKit
import Carbon.HIToolbox
@testable import Snapzy
import XCTest

@MainActor
final class RecordingShortcutKeyTapTests: XCTestCase {

  private func makeKeyEvent(_ keyCode: Int, keyDown: Bool) throws -> CGEvent {
    try XCTUnwrap(
      CGEvent(
        keyboardEventSource: nil,
        virtualKey: CGKeyCode(keyCode),
        keyDown: keyDown
      )
    )
  }

  func testMatchingKeyDownIsConsumed() throws {
    let tap = RecordingShortcutKeyTap(dependencies: .unavailable)
    tap.shouldConsume = { $0.keyCode == UInt16(kVK_ANSI_A) }

    let event = try makeKeyEvent(kVK_ANSI_A, keyDown: true)

    XCTAssertNil(tap.handleTapEvent(type: .keyDown, event: event))
  }

  func testUnmatchedKeyDownPassesThrough() throws {
    let tap = RecordingShortcutKeyTap(dependencies: .unavailable)
    tap.shouldConsume = { $0.keyCode == UInt16(kVK_ANSI_A) }

    let event = try makeKeyEvent(kVK_ANSI_B, keyDown: true)

    XCTAssertNotNil(tap.handleTapEvent(type: .keyDown, event: event))
  }

  func testKeyUpIsConsumedOnlyWhenItsKeyDownWas() throws {
    let tap = RecordingShortcutKeyTap(dependencies: .unavailable)
    tap.shouldConsume = { $0.keyCode == UInt16(kVK_ANSI_A) }

    XCTAssertNil(
      tap.handleTapEvent(type: .keyDown, event: try makeKeyEvent(kVK_ANSI_A, keyDown: true))
    )
    XCTAssertNil(
      tap.handleTapEvent(type: .keyUp, event: try makeKeyEvent(kVK_ANSI_A, keyDown: false))
    )
    // A second release has no matching consumed press and must pass through.
    XCTAssertNotNil(
      tap.handleTapEvent(type: .keyUp, event: try makeKeyEvent(kVK_ANSI_A, keyDown: false))
    )
  }

  func testStartFailsWithoutAccessibilityTrust() {
    let tap = RecordingShortcutKeyTap(dependencies: .unavailable)

    XCTAssertFalse(tap.start())
    XCTAssertFalse(tap.isRunning)
  }

  func testStartAfterTimeoutRestartIsNotStoppedByStaleDeferredStop() async throws {
    var trusted = true
    let dependencies = RecordingShortcutKeyTap.Dependencies(
      isAccessibilityTrusted: { trusted },
      createTap: { _, _ in NSObject() },
      createRunLoopSource: { _ in
        var context = CFRunLoopSourceContext()
        return CFRunLoopSourceCreate(nil, 0, &context)
      },
      setTapEnabled: { _, _ in },
      invalidateTap: { _ in }
    )
    let tap = RecordingShortcutKeyTap(dependencies: dependencies)
    XCTAssertTrue(tap.start())

    // Timeout queues a deferred stop; the session restarts before the queue drains.
    _ = tap.handleTapEvent(type: .tapDisabledByTimeout, event: try makeKeyEvent(kVK_ANSI_A, keyDown: true))
    tap.stop()
    XCTAssertTrue(tap.start())
    trusted = false

    await MainActor.run {}
    try await Task.sleep(nanoseconds: 50_000_000)

    XCTAssertTrue(tap.isRunning, "a stale timeout teardown must not stop the newer tap")
    tap.stop()
  }

  // MARK: - Draining a held key

  private final class TapProbe {
    /// Explicit and nonisolated: the synthesized main-actor deinit hops through the
    /// back-deployed swift_task_deinitOnExecutor, which aborts on macOS 13-15 (#668).
    nonisolated deinit {}

    var invalidateCount = 0

    func dependencies() -> RecordingShortcutKeyTap.Dependencies {
      RecordingShortcutKeyTap.Dependencies(
        isAccessibilityTrusted: { true },
        createTap: { _, _ in NSObject() },
        createRunLoopSource: { _ in
          var context = CFRunLoopSourceContext()
          return CFRunLoopSourceCreate(nil, 0, &context)
        },
        setTapEnabled: { _, _ in },
        invalidateTap: { [self] _ in invalidateCount += 1 }
      )
    }
  }

  private func makeRepeatKeyDown(_ keyCode: Int) throws -> CGEvent {
    let event = try makeKeyEvent(keyCode, keyDown: true)
    event.setIntegerValueField(.keyboardEventAutorepeat, value: 1)
    return event
  }

  func testStopWhileKeyHeldKeepsTapUntilItsKeyUpIsConsumed() async throws {
    let probe = TapProbe()
    let tap = RecordingShortcutKeyTap(dependencies: probe.dependencies(), drainTimeout: 5)
    tap.shouldConsume = { $0.keyCode == UInt16(kVK_ANSI_A) }
    XCTAssertTrue(tap.start())
    XCTAssertNil(tap.handleTapEvent(type: .keyDown, event: try makeKeyEvent(kVK_ANSI_A, keyDown: true)))

    tap.stop()

    XCTAssertFalse(tap.isRunning)
    XCTAssertTrue(tap.isDraining)
    XCTAssertEqual(probe.invalidateCount, 0, "the tap must outlive stop() while a consumed key is held")
    // The held key's repeats and release are still swallowed; a new key is not.
    XCTAssertNil(tap.handleTapEvent(type: .keyDown, event: try makeRepeatKeyDown(kVK_ANSI_A)))
    XCTAssertNotNil(tap.handleTapEvent(type: .keyDown, event: try makeKeyEvent(kVK_ANSI_B, keyDown: true)))
    XCTAssertNil(tap.handleTapEvent(type: .keyUp, event: try makeKeyEvent(kVK_ANSI_A, keyDown: false)))

    try await Task.sleep(nanoseconds: 50_000_000)
    XCTAssertFalse(tap.isDraining)
    XCTAssertEqual(probe.invalidateCount, 1)
  }

  func testDrainingTapDoesNotConsumeNewKeyDowns() throws {
    let tap = RecordingShortcutKeyTap(dependencies: TapProbe().dependencies(), drainTimeout: 5)
    tap.shouldConsume = { $0.keyCode == UInt16(kVK_ANSI_A) || $0.keyCode == UInt16(kVK_ANSI_B) }
    XCTAssertTrue(tap.start())
    XCTAssertNil(tap.handleTapEvent(type: .keyDown, event: try makeKeyEvent(kVK_ANSI_A, keyDown: true)))
    tap.stop()

    XCTAssertNotNil(tap.handleTapEvent(type: .keyDown, event: try makeKeyEvent(kVK_ANSI_B, keyDown: true)))
    tap.start()
  }

  func testStopWithNoHeldKeyTearsDownImmediately() throws {
    let probe = TapProbe()
    let tap = RecordingShortcutKeyTap(dependencies: probe.dependencies())
    XCTAssertTrue(tap.start())

    tap.stop()

    XCTAssertFalse(tap.isDraining)
    XCTAssertEqual(probe.invalidateCount, 1)
  }

  func testDrainTimeoutTearsDownWhenKeyUpNeverArrives() async throws {
    let probe = TapProbe()
    let tap = RecordingShortcutKeyTap(dependencies: probe.dependencies(), drainTimeout: 0.05)
    tap.shouldConsume = { _ in true }
    XCTAssertTrue(tap.start())
    XCTAssertNil(tap.handleTapEvent(type: .keyDown, event: try makeKeyEvent(kVK_ANSI_A, keyDown: true)))
    tap.stop()
    XCTAssertTrue(tap.isDraining)

    try await Task.sleep(nanoseconds: 200_000_000)

    XCTAssertFalse(tap.isDraining)
    XCTAssertEqual(probe.invalidateCount, 1)
  }

  func testStartRetiresADrainingTapBeforeInstallingANewOne() throws {
    let probe = TapProbe()
    let tap = RecordingShortcutKeyTap(dependencies: probe.dependencies(), drainTimeout: 5)
    tap.shouldConsume = { _ in true }
    XCTAssertTrue(tap.start())
    XCTAssertNil(tap.handleTapEvent(type: .keyDown, event: try makeKeyEvent(kVK_ANSI_A, keyDown: true)))
    tap.stop()

    XCTAssertTrue(tap.start())

    XCTAssertTrue(tap.isRunning)
    XCTAssertFalse(tap.isDraining)
    XCTAssertEqual(probe.invalidateCount, 1)
    tap.stop()
  }
}
