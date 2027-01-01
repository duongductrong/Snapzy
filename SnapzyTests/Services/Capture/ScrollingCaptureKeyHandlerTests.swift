//
//  ScrollingCaptureKeyHandlerTests.swift
//  SnapzyTests
//
//  Unit tests for scrolling capture key ownership and the discard confirmation policy.
//

import AppKit
import Carbon.HIToolbox
import XCTest
@testable import Snapzy

@MainActor
final class ScrollingCaptureKeyHandlerTests: XCTestCase {
  private final class FakeTapBackend {
    nonisolated deinit {}
    var createCount = 0
    var invalidateCount = 0

    var dependencies: RecordingShortcutKeyTap.Dependencies {
      RecordingShortcutKeyTap.Dependencies(
        isAccessibilityTrusted: { true },
        createTap: { [self] _, _ in
          createCount += 1
          return NSObject()
        },
        createRunLoopSource: { _ in
          var context = CFRunLoopSourceContext()
          return CFRunLoopSourceCreate(nil, 0, &context)
        },
        setTapEnabled: { _, _ in },
        invalidateTap: { [self] _ in invalidateCount += 1 }
      )
    }
  }

  // MARK: - Cancel Policy

  func testCancelAction_endsImmediatelyWhenNothingWouldBeLost() {
    XCTAssertEqual(resolve(.ready), .cancel)
    XCTAssertEqual(resolve(.capturing, frames: 0), .cancel)
    XCTAssertEqual(resolve(.capturing, frames: 1), .cancel)
  }

  func testCancelAction_confirmsWhenStitchedContentWouldBeLost() {
    XCTAssertEqual(resolve(.capturing, frames: 2), .confirm)
    XCTAssertEqual(resolve(.capturing, frames: 1, autoScrolling: true), .confirm)
  }

  func testCancelAction_secondRequestKeepsCapturing() {
    XCTAssertEqual(resolve(.capturing, frames: 5, confirming: true), .keepCapturing)
  }

  func testCancelAction_isIgnoredWhileFinishing() {
    XCTAssertEqual(resolve(.finalizing, frames: 5), .ignore)
    XCTAssertEqual(resolve(.saving, frames: 5), .ignore)
  }

  func testEscape_staysAwayFromThePageUntilTheImageIsSaved() {
    XCTAssertEqual(ScrollingCaptureKeyOwnership.escape(during: .ready), .observe)
    for phase in [ScrollingCapturePhase.capturing, .finalizing, .saving] {
      XCTAssertEqual(ScrollingCaptureKeyOwnership.escape(during: phase), .consume, "\(phase)")
    }
  }

  func testSavingEscape_savesStitchedContentInsteadOfAsking() {
    XCTAssertEqual(resolve(.capturing, frames: 2, autoScrolling: true, saves: true), .finish)
    XCTAssertEqual(resolve(.capturing, frames: 2, saves: true), .finish, "after the user took over by hand")
  }

  func testSavingEscape_cancelsBeforeAnythingHasScrolled() {
    XCTAssertEqual(resolve(.ready, saves: true), .cancel)
    XCTAssertEqual(resolve(.capturing, frames: 0, autoScrolling: true, saves: true), .cancel)
    XCTAssertEqual(resolve(.capturing, frames: 1, autoScrolling: true, saves: true), .cancel)
  }

  func testSavingEscape_dismissesTheDiscardQuestionAndIsIgnoredWhileFinishing() {
    XCTAssertEqual(resolve(.capturing, frames: 5, confirming: true, saves: true), .keepCapturing)
    XCTAssertEqual(resolve(.finalizing, frames: 5, saves: true), .ignore)
    XCTAssertEqual(resolve(.saving, frames: 5, saves: true), .ignore)
  }

  // MARK: - Key Ownership

  func testEscape_isConsumedAndDeferredOncePerPress() throws {
    var deferred: [@MainActor () -> Void] = []
    var escapes = 0
    let (handler, tap, _) = makeHandler { deferred.append($0) }
    handler.start(ownership: { _ in .consume }, onKey: { _ in escapes += 1 })
    defer { handler.stop() }

    XCTAssertEqual(tap.shouldConsume?(try key()), true)
    XCTAssertEqual(escapes, 0, "the action must not run inside the tap callback")
    XCTAssertEqual(tap.shouldConsume?(try key(isARepeat: true)), true)
    XCTAssertEqual(deferred.count, 1, "a held key must not trigger again")

    deferred.removeFirst()()
    XCTAssertEqual(escapes, 1)
  }

  func testEscape_passesThroughWhenNotOwnedOrNotPlain() throws {
    var deferredCount = 0
    var ownership = ScrollingCaptureKeyOwnership.none
    let (handler, tap, _) = makeHandler { _ in deferredCount += 1 }
    handler.start(ownership: { _ in ownership }, onKey: { _ in })
    defer { handler.stop() }

    XCTAssertEqual(tap.shouldConsume?(try key()), false)
    ownership = .consume
    XCTAssertEqual(tap.shouldConsume?(try key(modifiers: [.command, .option])), false)
    XCTAssertEqual(tap.shouldConsume?(try key(code: kVK_ANSI_A)), false)
    XCTAssertEqual(deferredCount, 0)
  }

  func testEscape_observedPressReachesTheFrontmostAppAndStillActs() throws {
    var escapes = 0
    let (handler, tap, _) = makeHandler { $0() }
    handler.start(ownership: { _ in .observe }, onKey: { _ in escapes += 1 })
    defer { handler.stop() }

    XCTAssertEqual(tap.shouldConsume?(try key()), false)
    XCTAssertEqual(escapes, 1)
  }

  func testEscape_deliveredByTapAndMonitorActsOnce() throws {
    var escapes = 0
    let (handler, tap, _) = makeHandler { $0() }
    handler.start(ownership: { _ in .observe }, onKey: { _ in escapes += 1 })
    defer { handler.stop() }

    let press = try key()
    _ = tap.shouldConsume?(press)
    _ = handler.handleFromMonitor(press)
    XCTAssertEqual(escapes, 1)
  }

  func testEscape_fallsBackToMonitorsWithoutTap() throws {
    var escapes = 0
    let handler = ScrollingCaptureKeyHandler(
      keyTap: RecordingShortcutKeyTap(dependencies: .unavailable),
      schedule: { $0() }
    )
    handler.start(ownership: { _ in .consume }, onKey: { _ in escapes += 1 })
    defer { handler.stop() }

    XCTAssertTrue(handler.handleFromMonitor(try key()))
    XCTAssertEqual(escapes, 1)
  }

  func testReturnAndKeypadEnter_areConsumedAndStartOncePerPress() throws {
    for code in [kVK_Return, kVK_ANSI_KeypadEnter] {
      var deferred: [@MainActor () -> Void] = []
      var keys: [ScrollingCaptureSessionKey] = []
      let (handler, tap, _) = makeHandler { deferred.append($0) }
      handler.start(ownership: { $0 == .start ? .consume : .none }, onKey: { keys.append($0) })
      defer { handler.stop() }

      let modifiers: NSEvent.ModifierFlags = code == kVK_ANSI_KeypadEnter ? .numericPad : []
      XCTAssertEqual(tap.shouldConsume?(try key(code: code, modifiers: modifiers)), true)
      XCTAssertEqual(tap.shouldConsume?(try key(code: code, modifiers: modifiers, isARepeat: true)), true)
      XCTAssertEqual(tap.shouldConsume?(try key()), false, "ownership is asked per key")
      XCTAssertTrue(keys.isEmpty, "the action must not run inside the tap callback")
      deferred.forEach { $0() }
      XCTAssertEqual(keys, [.start])
    }
  }

  func testReturn_passesThroughWhenStartIsUnavailableOrChorded() throws {
    var deferredCount = 0
    var ownership = ScrollingCaptureKeyOwnership.none
    let (handler, tap, _) = makeHandler { _ in deferredCount += 1 }
    handler.start(ownership: { _ in ownership }, onKey: { _ in })
    defer { handler.stop() }

    XCTAssertEqual(tap.shouldConsume?(try key(code: kVK_Return)), false)
    ownership = .consume
    for modifiers: NSEvent.ModifierFlags in [.command, .shift, .option, .control] {
      XCTAssertEqual(tap.shouldConsume?(try key(code: kVK_Return, modifiers: modifiers)), false)
    }
    XCTAssertEqual(deferredCount, 0)
  }

  func testReturnHeldFromAreaSelection_doesNotStart() throws {
    let (handler, tap, _) = makeHandler { $0() }
    handler.start(ownership: { _ in .consume }, onKey: { _ in XCTFail("a repeat must not start") })
    defer { handler.stop() }

    XCTAssertEqual(tap.shouldConsume?(try key(code: kVK_Return, isARepeat: true)), true)
  }

  func testDeferredEscape_neverReachesALaterSession() throws {
    var deferred: [@MainActor () -> Void] = []
    var secondSessionEscapes = 0
    let (handler, tap, _) = makeHandler { deferred.append($0) }
    handler.start(ownership: { _ in .consume }, onKey: { _ in XCTFail("session already ended") })
    _ = tap.shouldConsume?(try key())
    handler.stop()

    handler.start(ownership: { _ in .consume }, onKey: { _ in secondSessionEscapes += 1 })
    defer { handler.stop() }
    deferred.removeFirst()()
    XCTAssertEqual(secondSessionEscapes, 0)
  }

  func testStop_releasesTapAndCallbacks() {
    final class Owner {
      nonisolated deinit {}
    }
    let (handler, tap, backend) = makeHandler { $0() }
    weak var weakOwner: Owner?

    for _ in 0..<3 {
      autoreleasepool {
        let owner = Owner()
        weakOwner = owner
        handler.start(
          ownership: { _ in withExtendedLifetime(owner) { .consume } },
          onKey: { _ in withExtendedLifetime(owner) {} }
        )
      }
      XCTAssertNotNil(weakOwner)
      XCTAssertTrue(tap.isRunning)
      handler.stop()
      handler.stop()
      XCTAssertNil(weakOwner)
      XCTAssertNil(tap.shouldConsume)
      XCTAssertFalse(tap.isRunning)
      XCTAssertFalse(handler.isRunning)
    }
    XCTAssertEqual(backend.createCount, 3)
    XCTAssertEqual(backend.invalidateCount, 3)
  }

  func testHandler_isNotRetainedByItsOwnRegistrations() {
    weak var weakHandler: ScrollingCaptureKeyHandler?
    autoreleasepool {
      let (handler, _, _) = makeHandler { $0() }
      weakHandler = handler
      handler.start(ownership: { _ in .consume }, onKey: { _ in })
      handler.stop()
    }
    XCTAssertNil(weakHandler)
  }

  // MARK: - Helpers

  private func resolve(
    _ phase: ScrollingCapturePhase,
    frames: Int = 0,
    autoScrolling: Bool = false,
    confirming: Bool = false,
    saves: Bool = false
  ) -> ScrollingCaptureCancelAction {
    .resolve(
      phase: phase,
      acceptedFrameCount: frames,
      isAutoScrolling: autoScrolling,
      isConfirmingDiscard: confirming,
      savesInsteadOfAsking: saves
    )
  }

  private func makeHandler(
    schedule: @escaping (@escaping @MainActor () -> Void) -> Void
  ) -> (ScrollingCaptureKeyHandler, RecordingShortcutKeyTap, FakeTapBackend) {
    let backend = FakeTapBackend()
    let tap = RecordingShortcutKeyTap(dependencies: backend.dependencies)
    return (ScrollingCaptureKeyHandler(keyTap: tap, schedule: schedule), tap, backend)
  }

  private func key(
    code: Int = kVK_Escape,
    modifiers: NSEvent.ModifierFlags = [],
    isARepeat: Bool = false
  ) throws -> NSEvent {
    let characters = code == kVK_Escape ? "\u{1B}" : "\r"
    return try XCTUnwrap(NSEvent.keyEvent(
      with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0, windowNumber: 0,
      context: nil, characters: characters, charactersIgnoringModifiers: characters,
      isARepeat: isARepeat, keyCode: UInt16(code)
    ))
  }
}
