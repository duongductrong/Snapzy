//
//  QuickAccessMultiDragTests.swift
//  SnapzyTests
//

import AppKit
import XCTest
@testable import Snapzy

@MainActor
final class QuickAccessMultiDragTests: XCTestCase {
  private func mouse(
    _ type: NSEvent.EventType,
    flags: NSEvent.ModifierFlags = .shift,
    x: CGFloat = 40
  ) throws -> NSEvent {
    try XCTUnwrap(NSEvent.mouseEvent(
      with: type, location: NSPoint(x: x, y: 35), modifierFlags: flags,
      timestamp: 1, windowNumber: 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1
    ))
  }

  func testShiftClickConsumesOnlyQuickAccessSelectionClicks() throws {
    var clicks = 0
    let view = QuickAccessDragMonitorView(
      files: { [] }, dismissDirection: 1, dragDropEnabled: true,
      twoFingerSwipeToDismissEnabled: false, swipeMode: .natural, swipeSensitivity: 1,
      onDragStarted: {}, onDragEnded: { _ in }, onSwipeChanged: { _ in },
      onSwipeEnded: { _, _ in }, onShiftClick: { clicks += 1 }
    )
    view.frame = NSRect(x: 0, y: 0, width: 180, height: 112)

    XCTAssertNil(view.handle(try mouse(.leftMouseDown)))
    XCTAssertEqual(clicks, 0)
    XCTAssertNil(view.handle(try mouse(.leftMouseUp, flags: [], x: 42)))
    XCTAssertEqual(clicks, 1)

    for flags: NSEvent.ModifierFlags in [[], [.shift, .control], [.shift, .command]] {
      XCTAssertNotNil(view.handle(try mouse(.leftMouseDown, flags: flags)))
      XCTAssertNotNil(view.handle(try mouse(.leftMouseUp, flags: flags)))
    }
    XCTAssertNotNil(view.handle(try mouse(.leftMouseDown, x: 200)))
    XCTAssertNil(view.handle(try mouse(.leftMouseDown)))
    XCTAssertNil(view.handle(try mouse(.leftMouseUp, x: 60)))
    view.dragDropEnabled = false
    XCTAssertNotNil(view.handle(try mouse(.leftMouseDown)))
    XCTAssertNotNil(view.handle(try mouse(.leftMouseUp)))
    view.dragDropEnabled = true
    view.onShiftClick = nil // History handles Shift-click in SwiftUI.
    XCTAssertNotNil(view.handle(try mouse(.leftMouseDown)))
    XCTAssertNotNil(view.handle(try mouse(.leftMouseUp)))
    XCTAssertEqual(clicks, 1)
  }

  private func withCards(
    count: Int, check: (QuickAccessManager, [QuickAccessItem]) throws -> Void
  ) async throws {
    let manager = QuickAccessManager.shared
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    var cards: [QuickAccessItem] = []
    defer {
      for card in cards where manager.items.contains(where: { $0.id == card.id }) {
        manager.dismissCard(id: card.id)
      }
      try? FileManager.default.removeItem(at: directory)
    }
    let image = NSImage(size: NSSize(width: 120, height: 75), flipped: false) { rect in
      NSColor.systemBlue.setFill()
      rect.fill()
      return true
    }
    let data = try XCTUnwrap(image.tiffRepresentation)
    for index in 0..<count {
      let url = directory.appendingPathComponent("capture \(index).tiff")
      try data.write(to: url)
      let card = await manager.addScreenshot(url: url)
      cards.append(try XCTUnwrap(card))
    }

    try check(manager, cards)
  }

  func testThreeCardsDragInClickOrderAndCancelPreservesSelection() async throws {
    try await withCards(count: 4) { manager, cards in
      let selected = [cards[2], cards[0], cards[3]]
      let ids = selected.map(\.id)
      for id in ids { manager.toggleDragSelection(id: id) }
      XCTAssertEqual(manager.dragSelection, ids)
      XCTAssertTrue(ids.allSatisfy { manager.isItemCountdownHeld($0) })
      XCTAssertEqual(manager.dragFiles(startingAt: cards[1].id).map(\.id), [cards[1].id])
      for id in ids {
        XCTAssertEqual(manager.dragFiles(startingAt: id).map(\.id), ids)
      }

      let files = manager.dragFiles(startingAt: cards[0].id)
      let drag = try XCTUnwrap(QuickAccessFileDrag(files: files, at: .zero))
      XCTAssertEqual(drag.items.count, 3)
      let writers = try drag.items.map { try XCTUnwrap($0.item as? NSURL) }
      XCTAssertEqual(writers.map { $0 as URL }, selected.map(\.url))
      let board = NSPasteboard.withUniqueName()
      defer { board.releaseGlobally() }
      XCTAssertTrue(board.writeObjects(writers))
      XCTAssertEqual(board.pasteboardItems?.count, 3)
      XCTAssertTrue(drag.droppedIDs(for: []).isEmpty)
      XCTAssertEqual(manager.dragSelection, ids)

      manager.toggleDragSelection(id: cards[0].id)
      XCTAssertFalse(manager.isItemCountdownHeld(cards[0].id))
      XCTAssertEqual(manager.dragSelection, [cards[2].id, cards[3].id])
      // AppKit completion must use the snapshot, even if the UI has changed.
      XCTAssertEqual(drag.droppedIDs(for: .copy), ids)
      for id in drag.droppedIDs(for: .copy) { manager.dismissCard(id: id) }
      XCTAssertTrue(manager.dragSelection.isEmpty)
      XCTAssertTrue(manager.items.contains { $0.id == cards[1].id })
      XCTAssertTrue(cards.allSatisfy { FileManager.default.fileExists(atPath: $0.url.path) })
    }
  }

  func testCollapsingRemovesCardFromDragAndOtherHoldsSurviveDeselection() async throws {
    try await withCards(count: 2) { manager, cards in
      let first = cards[0].id
      let second = cards[1].id
      manager.toggleDragSelection(id: first)
      manager.toggleDragSelection(id: second)
      manager.collapseItem(id: first)
      XCTAssertEqual(manager.dragSelection, [second])
      XCTAssertTrue(manager.isItemCountdownHeld(first))
      XCTAssertTrue(manager.dragFiles(startingAt: first).isEmpty)
      XCTAssertEqual(manager.dragFiles(startingAt: second).map(\.id), [second])
      manager.restoreCollapsedItem(id: first)
      XCTAssertFalse(manager.isItemCountdownHeld(first))

      manager.pauseCountdownForActivity(second)
      manager.toggleDragSelection(id: second)
      XCTAssertTrue(manager.isItemCountdownHeld(second))
      manager.resumeCountdownForActivity(second)
      XCTAssertFalse(manager.isItemCountdownHeld(second))
    }
  }

  func testMissingFileRejectsWholeBatch() throws {
    let image = NSImage(size: NSSize(width: 16, height: 16))
    let url = try XCTUnwrap(Bundle.main.executableURL)
    let existing = QuickAccessDragFile(id: UUID(), url: url, thumbnail: image)
    let missing = QuickAccessDragFile(
      id: UUID(), url: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString),
      thumbnail: image
    )
    XCTAssertNil(QuickAccessFileDrag(files: [], at: .zero))
    XCTAssertNil(QuickAccessFileDrag(files: [existing, missing], at: .zero))
  }
}
