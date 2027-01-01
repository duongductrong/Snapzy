//
//  QuickAccessMultiDragTests.swift
//  SnapzyTests
//

import AppKit
import SwiftUI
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

  func testPartialDeliveryDismissesOnlyAcceptedCards() async throws {
    try await withCards(count: 3) { manager, cards in
      let ids = [cards[1].id, cards[2].id, cards[0].id]
      for id in ids { manager.toggleDragSelection(id: id) }

      var drag = QuickAccessFileDrag(files: manager.dragFiles(startingAt: ids[0]), at: .zero)
      XCTAssertTrue(QuickAccessFileDrag.current === drag)
      XCTAssertEqual(drag?.droppedIDs(for: .copy), ids) // Other apps report nothing.
      QuickAccessFileDrag.current?.reportAccepted([1])
      XCTAssertEqual(drag?.droppedIDs(for: []), [])
      let dropped = try XCTUnwrap(drag?.droppedIDs(for: .copy))
      XCTAssertEqual(dropped, [ids[1]])

      for id in dropped { manager.dismissCard(id: id) }
      XCTAssertEqual(manager.dragSelection, [ids[0], ids[2]])
      XCTAssertTrue([ids[0], ids[2]].allSatisfy { id in manager.items.contains { $0.id == id } })

      drag = nil
      XCTAssertNil(QuickAccessFileDrag.current)
    }
  }

  /// Drops three dragged files on the view through its real AppKit drop handling and returns
  /// the pasteboard positions Quick Access would dismiss once AppKit ends the session.
  private func droppedPositions(on makeView: (NSWindow) -> some View) throws -> [Int] {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let image = NSImage(size: NSSize(width: 40, height: 30), flipped: false) { rect in
      NSColor.systemBlue.setFill()
      rect.fill()
      return true
    }
    let data = try XCTUnwrap(image.tiffRepresentation)
    let files = try (0 ..< 3).map { index in
      let url = directory.appendingPathComponent("capture \(index).tiff")
      try data.write(to: url)
      return QuickAccessDragFile(id: UUID(), url: url, thumbnail: image)
    }

    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 800, height: 600),
      styleMask: [.titled], backing: .buffered, defer: false
    )
    window.isReleasedWhenClosed = false
    defer { window.close() }
    let host = NSHostingView(rootView: makeView(window))
    window.contentView = host
    window.layoutIfNeeded()
    RunLoop.main.run(until: Date().addingTimeInterval(0.2))

    let drag = try XCTUnwrap(QuickAccessFileDrag(files: files, at: .zero))
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    XCTAssertTrue(board.writeObjects(files.map { $0.url as NSURL }))
    let info = FakeDraggingInfo(window: window, pasteboard: board, itemCount: files.count)

    let targets = registeredDropViews(in: host)
    let target = try XCTUnwrap(
      targets.first { $0.draggingEntered(info) == .copy },
      "No drop target among \(targets.map { type(of: $0) })"
    )
    XCTAssertEqual(target.draggingUpdated(info), .copy)
    XCTAssertTrue(target.prepareForDragOperation(info))
    XCTAssertTrue(target.performDragOperation(info))
    // Read at once: the source is told the session ended right after the drop is performed.
    let dropped = drag.droppedIDs(for: .copy)
    target.concludeDragOperation(info)
    return files.indices.filter { dropped.contains(files[$0].id) }
  }

  private func registeredDropViews(in view: NSView) -> [NSView] {
    view.subviews.flatMap { registeredDropViews(in: $0) } + (view.registeredDraggedTypes.isEmpty ? [] : [view])
  }

  func testSnapzyDropTargetsReportTheFilesTheyTake() throws {
    let empty = AnnotateState()
    XCTAssertEqual(try droppedPositions { AnnotateCanvasView(state: empty, eventRouter: .init(window: $0)) }, [0])
    XCTAssertEqual(try droppedPositions { _ in MockupCanvasView(state: MockupState()) }, [0])
    XCTAssertEqual(try droppedPositions { _ in VideoEditorEmptyStateView { _, _ in } }, [0])

    // A canvas that already has an image combines every dropped file.
    let state = AnnotateState()
    state.loadImage(NSImage(size: NSSize(width: 400, height: 300), flipped: false) { rect in
      NSColor.white.setFill()
      rect.fill()
      return true
    })
    XCTAssertEqual(try droppedPositions { AnnotateCanvasView(state: state, eventRouter: .init(window: $0)) }, [0, 1, 2])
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

private final class FakeDraggingInfo: NSObject, NSDraggingInfo {
  let draggingDestinationWindow: NSWindow?
  let draggingPasteboard: NSPasteboard
  let draggingSourceOperationMask: NSDragOperation = .copy
  let draggingLocation = NSPoint(x: 400, y: 300)
  let draggedImageLocation = NSPoint(x: 400, y: 300)
  let draggedImage: NSImage? = nil
  let draggingSource: Any? = nil
  let draggingSequenceNumber = 950
  var draggingFormation: NSDraggingFormation = .default
  var animatesToDestination = false
  var numberOfValidItemsForDrop: Int
  let springLoadingHighlight: NSSpringLoadingHighlight = .none

  init(window: NSWindow, pasteboard: NSPasteboard, itemCount: Int) {
    draggingDestinationWindow = window
    draggingPasteboard = pasteboard
    numberOfValidItemsForDrop = itemCount
  }

  func slideDraggedImage(to _: NSPoint) {}
  func resetSpringLoading() {}
  func enumerateDraggingItems(
    options _: NSDraggingItemEnumerationOptions,
    for _: NSView?,
    classes _: [AnyClass],
    searchOptions _: [NSPasteboard.ReadingOptionKey: Any],
    using _: (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void
  ) {}
}
