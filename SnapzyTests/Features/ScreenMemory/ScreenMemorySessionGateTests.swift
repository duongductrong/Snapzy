@testable import Snapzy
import XCTest

final class ScreenMemorySessionGateTests: XCTestCase {
  @MainActor
  func testExistingScrollingSessionIsNotReplaced() {
    let existingSession = UUID()
    var currentSession = existingSession
    var beginCalls = 0
    var blockedCalls = 0
    let gate = ScreenMemorySessionGate(
      isBusy: { true },
      onBlocked: { blockedCalls += 1 }
    )

    let admitted = gate.performIfAvailable {
      beginCalls += 1
      currentSession = UUID()
    }

    XCTAssertFalse(admitted)
    XCTAssertEqual(beginCalls, 0)
    XCTAssertEqual(currentSession, existingSession)
    XCTAssertEqual(blockedCalls, 1)
  }

  @MainActor
  func testSessionStartingDuringSelectionBlocksHandoff() {
    var isBusy = false
    var overlayStarts = 0
    var beginCalls = 0
    let gate = ScreenMemorySessionGate(isBusy: { isBusy }, onBlocked: {})

    XCTAssertTrue(gate.performIfAvailable { overlayStarts += 1 })
    isBusy = true
    XCTAssertFalse(gate.performIfAvailable { beginCalls += 1 })

    XCTAssertEqual(overlayStarts, 1)
    XCTAssertEqual(beginCalls, 0)
  }

  @MainActor
  func testAreaSelectionOrCaptureBlocksEntryAndHandoff() {
    var isOtherCaptureBusy = true
    var starts = 0
    let gate = ScreenMemorySessionGate(isBusy: { false }, onBlocked: {})

    XCTAssertFalse(gate.performIfAvailable(isOtherCaptureBusy: { isOtherCaptureBusy }) { starts += 1 })
    isOtherCaptureBusy = false
    XCTAssertTrue(gate.performIfAvailable(isOtherCaptureBusy: { isOtherCaptureBusy }) { starts += 1 })
    isOtherCaptureBusy = true
    XCTAssertFalse(gate.performIfAvailable(isOtherCaptureBusy: { isOtherCaptureBusy }) { starts += 1 })

    XCTAssertEqual(starts, 1)
  }
}
