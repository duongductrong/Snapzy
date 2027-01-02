//
//  LiveAreaMouseUpSnapshotTests.swift
//  SnapzyTests
//
//  Unit tests for the live area-capture mouse-up fast-grab gating and all-or-nothing
//  per-display gather (ScreenCaptureViewModel.gatherLiveMouseUpSnapshots). The snapshot
//  provider is injected, so these run without displays or Screen Recording permission.
//

import AppKit
import CoreGraphics
import XCTest
@testable import Snapzy

@MainActor
final class LiveAreaMouseUpSnapshotTests: XCTestCase {

  // MARK: - Helpers

  private func makeSnapshot(displayID: CGDirectDisplayID) -> FrozenDisplaySnapshot? {
    guard let image = TestImageFactory.solidColor(
      width: 20,
      height: 20,
      red: 10, green: 20, blue: 30
    ) else {
      return nil
    }
    return FrozenDisplaySnapshot(
      displayID: displayID,
      screenFrame: CGRect(x: 0, y: 0, width: 10, height: 10),
      scaleFactor: 2.0,
      colorSpaceName: nil,
      image: image
    )
  }

  func testControlReleaseOnlyOverridesInteractiveAreaScreenshots() {
    let rect = CGRect(x: 0, y: 0, width: 10, height: 10)
    func selected(_ target: AreaSelectionTarget, mode: SelectionMode = .screenshot) -> AreaSelectionResult {
      AreaSelectionResult(target: target, displayID: 1, mode: mode, controlDownOnRelease: true)
    }

    let area = selected(.rect(rect))
    XCTAssertTrue(area.copiesImageOnly(routing: .standard))
    XCTAssertFalse(area.copiesImageOnly(routing: .automation(runID: UUID())))
    XCTAssertFalse(selected(.rect(rect), mode: .recording).copiesImageOnly(routing: .standard))
    XCTAssertFalse(selected(.rect(rect), mode: .scrollingCapture).copiesImageOnly(routing: .standard))
    XCTAssertFalse(selected(.display(1, frame: rect)).copiesImageOnly(routing: .standard))
    let ordinary = AreaSelectionResult(target: .rect(rect), displayID: 1, mode: .screenshot)
    XCTAssertFalse(ordinary.copiesImageOnly(routing: .standard))
  }

  func testAreaClipboardContainsOneRetinaImageWithoutAFile() async throws {
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    let snapshot = try XCTUnwrap(makeSnapshot(displayID: 1))
    let copied = await ClipboardHelper.copyAreaImageOnly(snapshot.image, scale: 2, to: board)
    XCTAssertTrue(copied)
    XCTAssertEqual(board.pasteboardItems?.count, 1)
    XCTAssertNil(board.data(forType: .fileURL))
    XCTAssertNil(board.string(forType: .string))
    let png = try XCTUnwrap(board.data(forType: .png))
    let data = try XCTUnwrap(board.data(forType: .tiff))
    XCTAssertEqual(NSBitmapImageRep(data: png)?.pixelsWide, 20)
    let rep = try XCTUnwrap(NSBitmapImageRep(data: data))
    XCTAssertEqual(rep.pixelsHigh, 20)
    XCTAssertEqual(rep.size.width, 10, accuracy: 0.1)
  }

  // MARK: - Gating

  func testNoFastPathFilter_returnsEmptyWithoutCallingProvider() {
    var providerCalls = 0
    let snapshots = ScreenCaptureViewModel.gatherLiveMouseUpSnapshots(
      displayIDs: [1],
      hiding: nil
    ) { displayID, _ in
      providerCalls += 1
      return self.makeSnapshot(displayID: displayID)
    }

    XCTAssertTrue(snapshots.isEmpty)
    XCTAssertEqual(providerCalls, 0, "Gating must short-circuit before any display grab")
  }

  func testHiddenDesktopElements_useFastPathAndReachTheProvider() {
    let filter = DesktopElementFilter(hidesIcons: true, hidesWidgets: true, hidesOwnApplication: true)
    var received: [DesktopElementFilter] = []
    let snapshots = ScreenCaptureViewModel.gatherLiveMouseUpSnapshots(
      displayIDs: [1, 2],
      hiding: filter
    ) { displayID, filter in
      received.append(filter)
      return self.makeSnapshot(displayID: displayID)
    }

    XCTAssertEqual(snapshots.count, 2)
    XCTAssertEqual(received, [filter, filter], "Dropping the filter would leak icons into the capture")
  }

  // MARK: - Gather

  func testSingleDisplay_returnsItsSnapshot() {
    let snapshots = ScreenCaptureViewModel.gatherLiveMouseUpSnapshots(
      displayIDs: [7],
      hiding: DesktopElementFilter.none
    ) { displayID, _ in self.makeSnapshot(displayID: displayID) }

    XCTAssertEqual(snapshots.map(\.displayID), [7])
  }

  func testMultiDisplay_returnsOneSnapshotPerDisplay() {
    let displayIDs: Set<CGDirectDisplayID> = [1, 2, 3]
    let snapshots = ScreenCaptureViewModel.gatherLiveMouseUpSnapshots(
      displayIDs: displayIDs,
      hiding: DesktopElementFilter.none
    ) { displayID, _ in self.makeSnapshot(displayID: displayID) }

    XCTAssertEqual(Set(snapshots.map(\.displayID)), displayIDs)
    XCTAssertEqual(snapshots.count, displayIDs.count)
  }

  func testAnyDisplayGrabFailure_returnsEmpty_neverPartial() {
    // A partial result would produce a mixed-source composite (some displays from the
    // mouse-up grab, some from the later fallback path) — the contract is all-or-nothing.
    let snapshots = ScreenCaptureViewModel.gatherLiveMouseUpSnapshots(
      displayIDs: [1, 2, 3],
      hiding: DesktopElementFilter.none
    ) { displayID, _ in
      displayID == 2 ? nil : self.makeSnapshot(displayID: displayID)
    }

    XCTAssertTrue(snapshots.isEmpty, "One failed display must abort the whole fast grab")
  }
}
