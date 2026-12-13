import XCTest
@testable import Snapzy

final class SmartElementSelectionTests: XCTestCase {
  func testScrollLazilySkipsDuplicateAndNonContainingAncestorsAndCachesPath() {
    var reads = 0
    let outer = node(CGRect(x: 0, y: 0, width: 200, height: 200))
    let unrelated = node(CGRect(x: 300, y: 300, width: 100, height: 100), parent: { outer })
    let innerRect = CGRect(x: 20, y: 20, width: 40, height: 30)
    let duplicate = node(innerRect, parent: { unrelated })
    let inner = node(innerRect, parent: { reads += 1; return duplicate })
    var selection = SmartElementSelection(element: inner)

    XCTAssertEqual(reads, 0, "Hovering must not fetch ancestors preemptively.")
    XCTAssertFalse(selection.scroll(delta: -1, precise: false))
    XCTAssertTrue(selection.scroll(delta: 1, precise: false))
    XCTAssertEqual(selection.rect, outer.rect)
    XCTAssertEqual(reads, 1)
    XCTAssertTrue(selection.scroll(delta: -1, precise: false))
    XCTAssertEqual(selection.rect, inner.rect)
    XCTAssertTrue(selection.scroll(delta: 1, precise: false))
    XCTAssertEqual(selection.rect, outer.rect)
    XCTAssertEqual(reads, 1, "Previously visited ancestors should be reused.")
    XCTAssertFalse(selection.scroll(delta: 1, precise: false))
    XCTAssertEqual(selection.rect, outer.rect)
  }

  func testExplicitEnlargementCanSelectWindowButRejectsOversizedAncestor() {
    let windowSize = CGSize(width: 500, height: 400)
    let window = AXElementSnapshot(role: "AXWindow", position: .zero, size: windowSize,
                                   containingWindowSize: windowSize)
    let oversized = AXElementSnapshot(role: "AXWebArea", position: .zero,
      size: CGSize(width: 500, height: 4000), containingWindowSize: windowSize, parent: { window })
    let inner = node(CGRect(x: 20, y: 20, width: 40, height: 30), parent: { oversized })
    var selection = SmartElementSelection(element: inner)

    XCTAssertFalse(AXElementInspector.isMeaningful(window), "Default hover filtering stays unchanged.")
    XCTAssertTrue(selection.scroll(delta: 1, precise: false))
    XCTAssertEqual(selection.rect, window.rect)
    XCTAssertFalse(selection.scroll(delta: 1, precise: false))
    XCTAssertTrue(selection.scroll(delta: -1, precise: false))
    XCTAssertEqual(selection.rect, inner.rect)
  }

  func testTrackpadAccumulatesAndDiscardsRemainderOnDirectionChange() {
    let outer = node(CGRect(x: 0, y: 0, width: 200, height: 200))
    let inner = node(CGRect(x: 20, y: 20, width: 40, height: 30), parent: { outer })
    var selection = SmartElementSelection(element: inner)

    XCTAssertFalse(selection.scroll(delta: 12, precise: true))
    XCTAssertFalse(selection.scroll(delta: 11, precise: true))
    XCTAssertEqual(selection.rect, inner.rect)
    XCTAssertTrue(selection.scroll(delta: 1, precise: true))
    XCTAssertEqual(selection.rect, outer.rect)
    XCTAssertFalse(selection.scroll(delta: 20, precise: true))
    XCTAssertFalse(selection.scroll(delta: -12, precise: true))
    XCTAssertTrue(selection.scroll(delta: -12, precise: true))
    XCTAssertEqual(selection.rect, inner.rect)
  }

  func testResetScrollAccumulatorDiscardsPartialTrackpadRemainder() {
    let outer = node(CGRect(x: 0, y: 0, width: 200, height: 200))
    let inner = node(CGRect(x: 20, y: 20, width: 40, height: 30), parent: { outer })
    var selection = SmartElementSelection(element: inner)

    XCTAssertFalse(selection.scroll(delta: 18, precise: true))
    selection.resetScrollAccumulator()
    XCTAssertFalse(selection.scroll(delta: 10, precise: true))
    XCTAssertEqual(selection.rect, inner.rect)
    XCTAssertTrue(selection.scroll(delta: 14, precise: true))
    XCTAssertEqual(selection.rect, outer.rect)
  }

  func testAncestorWalkIsBoundedEvenWhenEveryFrameIsIdentical() {
    var reads = 0
    let rect = CGRect(x: 20, y: 20, width: 40, height: 30)
    var ancestor = node(CGRect(x: 0, y: 0, width: 200, height: 200))
    for _ in 0..<(AXElementInspector.maxParentDepth + 2) {
      let parent = ancestor
      ancestor = node(rect, parent: { reads += 1; return parent })
    }
    var selection = SmartElementSelection(element: ancestor)

    XCTAssertFalse(selection.scroll(delta: 1, precise: false))
    XCTAssertEqual(reads, AXElementInspector.maxParentDepth)
    XCTAssertFalse(selection.scroll(delta: 1, precise: false))
    XCTAssertEqual(reads, AXElementInspector.maxParentDepth)
    XCTAssertEqual(selection.rect, rect)
  }

  func testInvalidScrollDeltasAndInvalidGeometryDoNotChangeSelection() {
    let invalid = node(CGRect(x: CGFloat.nan, y: 0, width: 100, height: 100))
    let inner = node(CGRect(x: 20, y: 20, width: 40, height: 30), parent: { invalid })
    var selection = SmartElementSelection(element: inner)
    for delta: CGFloat in [0, .nan, .infinity, -.infinity] {
      XCTAssertFalse(selection.scroll(delta: delta, precise: true))
    }
    XCTAssertFalse(selection.scroll(delta: 1, precise: false))
    XCTAssertEqual(selection.rect, inner.rect)
  }

  private func node(_ rect: CGRect, parent: @escaping () -> AXElementSnapshot? = { nil }) -> AXElementSnapshot {
    AXElementSnapshot(role: "AXGroup", position: rect.origin, size: rect.size, parent: parent)
  }
}
