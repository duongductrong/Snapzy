import AppKit
import Combine
import XCTest
@testable import Snapzy

final class SmartElementScrollQueryTests: XCTestCase {
  private var cancellables = Set<AnyCancellable>()

  override func tearDown() {
    cancellables.removeAll()
    super.tearDown()
  }

  func testScrollDoesNotRepeatHitTestAndSameHitPreservesSelection() throws {
    let (leaf, parent) = makeTree()
    let provider = CountingAXSnapshotProvider(snapshot: leaf)
    let service = SmartElementQueryService(snapshotProvider: provider, permissionChecker: { true })
    let parentRect = try XCTUnwrap(AXElementInspector.screenRect(forTopLeftRect: parent.rect))
    var received: [CGRect?] = []
    let enlarged = expectation(description: "Enlarged")
    service.elementDetectedPublisher.sink { rect in
      received.append(rect)
      if rect == parentRect { enlarged.fulfill() }
    }.store(in: &cancellables)

    service.queryElement(at: .zero, pid: 1)
    service.handleScroll(delta: 1, hasPreciseScrollingDeltas: false)
    wait(for: [enlarged], timeout: 1)
    XCTAssertEqual(provider.callCount, 1)
    service.queryElement(at: CGPoint(x: 1, y: 1), pid: 1)
    XCTAssertEqual(received.count, 2, "A repeated hit must retain the enlarged selection.")
    XCTAssertEqual(received.last!, parentRect)
  }

  func testChangingOwnerResetsSelectionEvenWhenElementGeometryMatches() throws {
    let (leaf, parent) = makeTree()
    let service = SmartElementQueryService(
      snapshotProvider: CountingAXSnapshotProvider(snapshot: leaf), permissionChecker: { true })
    let parentRect = try XCTUnwrap(AXElementInspector.screenRect(forTopLeftRect: parent.rect))
    let leafRect = try XCTUnwrap(AXElementInspector.screenRect(forTopLeftRect: leaf.rect))
    var latest: CGRect?
    let enlarged = expectation(description: "Enlarged")
    service.elementDetectedPublisher.sink { rect in
      latest = rect
      if rect == parentRect { enlarged.fulfill() }
    }.store(in: &cancellables)
    service.queryElement(at: .zero, pid: 1)
    service.handleScroll(delta: 1, hasPreciseScrollingDeltas: false)
    wait(for: [enlarged], timeout: 1)

    service.queryElement(at: .zero, pid: 2)
    XCTAssertEqual(latest, leafRect)
  }

  func testCancelDiscardsPendingHoverAndScrollResults() throws {
    let (leaf, _) = makeTree()
    _ = try XCTUnwrap(AXElementInspector.screenRect(forTopLeftRect: leaf.rect))
    let service = SmartElementQueryService(
      snapshotProvider: CountingAXSnapshotProvider(snapshot: leaf), permissionChecker: { true })
    var received: [CGRect?] = []
    let lateHighlight = expectation(description: "No late highlight")
    lateHighlight.isInverted = true
    service.elementDetectedPublisher.sink { rect in
      received.append(rect)
      if rect != nil { lateHighlight.fulfill() }
    }.store(in: &cancellables)

    service.updateLocation(.zero, pid: 1)
    service.handleScroll(delta: 1, hasPreciseScrollingDeltas: false)
    service.cancelPendingQueries()
    service.handleScroll(delta: 1, hasPreciseScrollingDeltas: false)
    wait(for: [lateHighlight], timeout: 0.15)
    XCTAssertEqual(received.count, 1)
    XCTAssertNil(received[0])
  }

  func testResetScrollGestureDiscardsPartialTrackpadRemainderAcrossGestures() throws {
    let (leaf, parent) = makeTree()
    let service = SmartElementQueryService(
      snapshotProvider: CountingAXSnapshotProvider(snapshot: leaf),
      permissionChecker: { true }
    )
    let parentRect = try XCTUnwrap(AXElementInspector.screenRect(forTopLeftRect: parent.rect))
    let leafRect = try XCTUnwrap(AXElementInspector.screenRect(forTopLeftRect: leaf.rect))
    var received: [CGRect?] = []
    let enlarged = expectation(description: "Enlarged after fresh gesture reaches threshold")
    service.elementDetectedPublisher.sink { rect in
      received.append(rect)
      if rect == parentRect { enlarged.fulfill() }
    }.store(in: &cancellables)

    service.queryElement(at: .zero, pid: 1)
    XCTAssertEqual(received, [leafRect])

    // Sub-threshold gesture ends; next gesture must start from 0 rather than carrying over +18.
    service.handleScroll(delta: 18, hasPreciseScrollingDeltas: true)
    service.resetScrollGesture()
    service.handleScroll(delta: 12, hasPreciseScrollingDeltas: true)
    service.handleScroll(delta: 12, hasPreciseScrollingDeltas: true)
    wait(for: [enlarged], timeout: 1)
    XCTAssertEqual(received, [leafRect, parentRect])
  }

  private func makeTree() -> (AXElementSnapshot, AXElementSnapshot) {
    let parent = AXElementSnapshot(role: "AXGroup", position: CGPoint(x: 10, y: 10),
                                  size: CGSize(width: 200, height: 150))
    let leaf = AXElementSnapshot(role: "AXButton", position: CGPoint(x: 30, y: 30),
                                size: CGSize(width: 40, height: 30), parent: { parent })
    return (leaf, parent)
  }
}
