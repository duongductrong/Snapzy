//
//  AllInOneLiveDragUpdateTests.swift
//  SnapzyTests
//
//  Issue #900: live drags must not re-render the whole All-in-One HUD, and must apply at most
//  once per display frame without losing the gesture's final rect.
//

import AppKit
import Combine
import XCTest
@testable import Snapzy

@MainActor
final class AllInOneLiveDragUpdateTests: XCTestCase {
  private var cancellables: Set<AnyCancellable> = []

  override func tearDown() {
    cancellables.removeAll()
    super.tearDown()
  }

  private struct Counts {
    var hud = 0
    var dimensions = 0
    var targets: [AllInOneSelectionTarget] = []
  }

  private func observe(_ state: AllInOneSessionState) -> () -> Counts {
    var counts = Counts()
    state.objectWillChange.sink { _ in counts.hud += 1 }.store(in: &cancellables)
    state.liveDimensions.objectWillChange.sink { _ in counts.dimensions += 1 }.store(in: &cancellables)
    state.targetDidChange.sink { counts.targets.append($0) }.store(in: &cancellables)
    return { counts }
  }

  private let start = CGRect(x: 200, y: 200, width: 735, height: 420)

  func testOriginOnlyMovePublishesNothingToSwiftUI() {
    let state = AllInOneSessionState(target: .rect(start))
    let counts = observe(state)

    for step in 1...50 {
      state.updateTarget(.rect(start.offsetBy(dx: CGFloat(step), dy: CGFloat(step) / 2)))
    }

    XCTAssertEqual(counts().hud, 0, "a pure move must not invalidate the HUD")
    XCTAssertEqual(counts().dimensions, 0, "size did not change")
    XCTAssertEqual(counts().targets.count, 50, "AppKit consumers still see every move")
    XCTAssertEqual(state.rect, start.offsetBy(dx: 50, dy: 25))
  }

  func testResizePublishesOnlyLiveDimensions() {
    let state = AllInOneSessionState(target: .rect(start))
    let counts = observe(state)

    var resized = start
    resized.size.width += 40
    state.updateTarget(.rect(resized))

    XCTAssertEqual(counts().hud, 0, "only the W × H readouts should re-render on resize")
    XCTAssertGreaterThanOrEqual(counts().dimensions, 1)
    XCTAssertEqual(state.liveDimensions.size, resized.size)
    XCTAssertEqual(state.displayDimensions(unit: .points).width, 775)
  }

  func testDeferredLiveResizePublishesOnceOnSync() {
    let state = AllInOneSessionState(target: .rect(start))
    let counts = observe(state)

    for step in 1...20 {
      var resized = start
      resized.size.width += CGFloat(step * 4)
      state.updateTarget(.rect(resized), publishLiveDimensions: false)
    }

    XCTAssertEqual(counts().hud, 0)
    XCTAssertEqual(counts().dimensions, 0, "hidden HUD must not receive per-frame dimension publishes")
    XCTAssertEqual(state.rect.width, start.width + 80)

    state.syncLiveDimensionsIfNeeded()
    XCTAssertEqual(counts().dimensions, 1, "flushing after drag publishes liveDimensions once")
    XCTAssertEqual(state.liveDimensions.size.width, start.width + 80)
  }

  func testScopeChangeInvalidatesWholeHUD() {
    let state = AllInOneSessionState(target: .rect(start))
    let counts = observe(state)

    state.updateTarget(.display(CGMainDisplayID(), frame: CGRect(x: 0, y: 0, width: 1512, height: 982)))

    // >= 1: on multi-display layouts `spansMultipleDisplays` may publish as well.
    XCTAssertGreaterThanOrEqual(counts().hud, 1)
    XCTAssertEqual(state.scope, .fullscreen)
  }

  func testUnchangedTargetIsIgnored() {
    let state = AllInOneSessionState(target: .rect(start))
    let counts = observe(state)

    state.updateTarget(.rect(start))

    XCTAssertEqual(counts().targets.count, 0)
    XCTAssertEqual(counts().hud + counts().dimensions, 0)
  }

  // MARK: - Coalescer

  func testCoalescerAppliesFirstRectAtOnceAndFlushesTheNewest() throws {
    guard #available(macOS 14.0, *) else { throw XCTSkip("display-link path needs macOS 14") }
    var applied: [CGRect] = []
    let coalescer = AllInOneLiveRegionUpdateCoalescer { applied.append($0) }
    defer { coalescer.invalidate() }
    let view = NSView(frame: CGRect(x: 0, y: 0, width: 10, height: 10))

    let a = start
    let b = start.offsetBy(dx: 5, dy: 0)
    let c = start.offsetBy(dx: 10, dy: 0)
    coalescer.submit(a, from: view)
    XCTAssertEqual(applied, [a], "first update of a frame applies with no added latency")

    coalescer.submit(b, from: view)
    coalescer.submit(c, from: view)
    XCTAssertEqual(applied, [a], "later updates in the same frame wait for the next tick")

    coalescer.flush()
    XCTAssertEqual(applied, [a, c], "gesture end lands only the newest rect")

    coalescer.flush()
    XCTAssertEqual(applied, [a, c], "nothing pending after a flush")
  }

  func testCoalescerDiscardDropsPendingRect() throws {
    guard #available(macOS 14.0, *) else { throw XCTSkip("display-link path needs macOS 14") }
    var applied: [CGRect] = []
    let coalescer = AllInOneLiveRegionUpdateCoalescer { applied.append($0) }
    defer { coalescer.invalidate() }
    let view = NSView(frame: CGRect(x: 0, y: 0, width: 10, height: 10))

    coalescer.submit(start, from: view)
    coalescer.submit(start.offsetBy(dx: 1, dy: 0), from: view)
    coalescer.discardPending()
    coalescer.flush()

    XCTAssertEqual(applied, [start])
  }

  func testCoalescerWithoutDisplayLinkThrottlesTo60HzAndKeepsTheNewest() {
    var applied: [CGRect] = []
    let coalescer = AllInOneLiveRegionUpdateCoalescer { applied.append($0) }
    defer { coalescer.invalidate() }
    let last = start.offsetBy(dx: 3, dy: 0)

    coalescer.submit(start, from: nil)
    XCTAssertEqual(applied, [start], "first update applies with no added latency")

    coalescer.submit(start.offsetBy(dx: 1, dy: 0), from: nil)
    coalescer.submit(last, from: nil)
    XCTAssertEqual(applied, [start], "updates inside the 60 Hz window wait")

    let drained = expectation(description: "throttle window elapsed")
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { drained.fulfill() }
    wait(for: [drained], timeout: 1)
    XCTAssertEqual(applied, [start, last], "the window ends with the newest rect")
  }
}
