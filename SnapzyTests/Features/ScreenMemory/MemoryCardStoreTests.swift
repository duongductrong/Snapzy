//
//  MemoryCardStoreTests.swift
//  SnapzyTests
//

import CoreGraphics
import Foundation
import XCTest
@testable import Snapzy

@MainActor
final class MemoryCardStoreTests: XCTestCase {
  private var tempDir: URL!

  private let primaryDisplay = MemoryDisplayGeometry(
    displayID: 1,
    frame: CGRect(x: 0, y: 0, width: 1512, height: 982),
    visibleFrame: CGRect(x: 0, y: 64, width: 1512, height: 880)
  )

  override func setUp() {
    super.setUp()
    tempDir = FileManager.default.temporaryDirectory
      .appendingPathComponent("ScreenMemoryStoreTests-\(UUID().uuidString)", isDirectory: true)
  }

  override func tearDown() {
    try? FileManager.default.removeItem(at: tempDir)
    super.tearDown()
  }

  func testPersistenceRoundTripAndPlacementTransitions() throws {
    let store = ScreenMemoryStore(storageDirectory: tempDir)
    let card = MemoryCard.makeTextCard(
      document: MemoryTextDocument.parse(fromOCRText: "Showcase:\n- [ ] Test"),
      frame: CGRect(x: 120, y: 200, width: 320, height: 240),
      displayID: 1,
      palette: .paper
    )
    store.addCard(card)
    store.dockCard(card.id, displayID: 1, edge: .right, anchorY: 0.5)
    XCTAssertEqual(store.dockedCards(displayID: 1, edge: .right).count, 1)

    let floated = try XCTUnwrap(store.floatCard(card.id, on: [primaryDisplay]))
    XCTAssertTrue(floated.placement.isFloating)

    let archived = try XCTUnwrap(store.archiveCard(card.id))
    XCTAssertTrue(archived.placement.isInLibrary)
    XCTAssertTrue(store.canUndoDismissal)

    let restored = try XCTUnwrap(store.undoLastDismissal(on: [primaryDisplay]))
    XCTAssertTrue(restored.placement.isFloating)

    store.flushNow()
    let reloaded = ScreenMemoryStore(storageDirectory: tempDir)
    XCTAssertEqual(reloaded.cards.count, 1)
    XCTAssertEqual(reloaded.cards.first?.id, card.id)
    XCTAssertEqual(reloaded.cards.first?.palette, .paper)
  }

  func testLibraryEvictsOnlyExcessUnpinnedImageCardsAndDeletesPNGAssets() throws {
    let store = ScreenMemoryStore(storageDirectory: tempDir)
    let cgImage = try XCTUnwrap(TestImageFactory.solidColor(width: 24, height: 24))

    // Add 5 text cards to library — must never be evicted.
    var textIDs: [UUID] = []
    for i in 0..<5 {
      let card = MemoryCard.makeTextCard(
        document: MemoryTextDocument.parse(fromOCRText: "Note \(i)"),
        frame: CGRect(x: 100, y: 100, width: 300, height: 200),
        displayID: 1
      )
      store.addCard(card)
      store.archiveCard(card.id)
      textIDs.append(card.id)
    }

    // Add 5 pinned image cards to library — must never be evicted.
    var pinnedImageFiles: [String] = []
    for _ in 0..<5 {
      let id = UUID()
      let file = try XCTUnwrap(store.saveImageAsset(cgImage, for: id))
      var card = MemoryCard(
        id: id,
        payload: .image(MemoryImageContent(imageFileName: file, pixelWidth: 24, pixelHeight: 24, scaleFactor: 2)),
        placement: .floating(displayID: 1, frame: CGRect(x: 100, y: 100, width: 200, height: 200)),
        isPinnedInNotes: true
      )
      card.updatedAt = Date().addingTimeInterval(-10_000)
      store.addCard(card)
      store.archiveCard(card.id)
      pinnedImageFiles.append(file)
    }

    // Add 45 unpinned image cards to library — oldest 5 must be evicted + PNG deleted.
    var unpinnedFiles: [String] = []
    for idx in 0..<45 {
      let id = UUID()
      let file = try XCTUnwrap(store.saveImageAsset(cgImage, for: id))
      let card = MemoryCard(
        id: id,
        createdAt: Date().addingTimeInterval(Double(idx)),
        updatedAt: Date().addingTimeInterval(Double(idx)),
        payload: .image(MemoryImageContent(imageFileName: file, pixelWidth: 24, pixelHeight: 24, scaleFactor: 2)),
        placement: .floating(displayID: 1, frame: CGRect(x: 100, y: 100, width: 200, height: 200)),
        isPinnedInNotes: false
      )
      store.addCard(card)
      store.archiveCard(card.id)
      store.updateCard(card.id, touchUpdatedAt: false) { $0.updatedAt = Date(timeIntervalSince1970: 1_000 + Double(idx)) }
      unpinnedFiles.append(file)
    }
    // Trigger one final archive so eviction checks the stamped updatedAt ordering.
    let trigger = MemoryCard.makeTextCard(
      document: MemoryTextDocument.parse(fromOCRText: "Trigger"),
      frame: CGRect(x: 100, y: 100, width: 200, height: 200),
      displayID: 1
    )
    store.addCard(trigger)
    store.archiveCard(trigger.id)
    store.flushNow()

    // All 5 text cards (+ trigger) and all 5 pinned images remain intact.
    for id in textIDs {
      XCTAssertNotNil(store.card(id: id))
    }
    for file in pinnedImageFiles {
      XCTAssertTrue(FileManager.default.fileExists(atPath: store.imageURL(for: file).path))
    }

    let remainingUnpinnedImages = store.libraryCards.filter { $0.payload.isImage && !$0.isPinnedInNotes }
    XCTAssertEqual(remainingUnpinnedImages.count, ScreenMemoryStore.maxUnpinnedLibraryImages)

    // The 5 oldest unpinned PNG files were deleted from disk.
    for oldFile in unpinnedFiles.prefix(5) {
      XCTAssertFalse(FileManager.default.fileExists(atPath: store.imageURL(for: oldFile).path))
    }
  }

  func testReconcileDisplaysMovesCardsFromDisconnectedMonitorOntoPrimary() {
    let store = ScreenMemoryStore(storageDirectory: tempDir)
    let offscreenCard = MemoryCard.makeTextCard(
      document: MemoryTextDocument.parse(fromOCRText: "External monitor note"),
      frame: CGRect(x: 2400, y: 500, width: 320, height: 220),
      displayID: 99
    )
    store.addCard(offscreenCard)

    store.reconcileDisplays([primaryDisplay])

    if case .floating(let displayID, let frame) = store.card(id: offscreenCard.id)?.placement {
      XCTAssertEqual(displayID, primaryDisplay.displayID)
      XCTAssertTrue(primaryDisplay.visibleFrame.contains(frame))
    } else {
      XCTFail("Expected floating card reconciled onto primary display")
    }
  }

  func testReconcileThreeDisplayMiddleMonitorNeverDocksOnInternalSeam() {
    let left = MemoryDisplayGeometry(displayID: 1, frame: CGRect(x: 0, y: 0, width: 1440, height: 900))
    let middle = MemoryDisplayGeometry(displayID: 2, frame: CGRect(x: 1440, y: 0, width: 1440, height: 900))
    let right = MemoryDisplayGeometry(displayID: 3, frame: CGRect(x: 2880, y: 0, width: 1440, height: 900))
    let displays = [left, middle, right]

    let store = ScreenMemoryStore(storageDirectory: tempDir)
    let card = MemoryCard(
      payload: .text(MemoryTextDocument.parse(fromOCRText: "Middle screen card")),
      placement: .docked(
        displayID: middle.displayID,
        edge: .right,
        anchorY: 0.5,
        lastFloatingFrame: CGRect(x: 1600, y: 300, width: 300, height: 220)
      )
    )
    store.addCard(card)

    store.reconcileDisplays(displays)

    if case .docked(let resolvedDisplayID, let resolvedEdge, _, _) = store.card(id: card.id)?.placement {
      let resolvedDisplay = displays.first { $0.displayID == resolvedDisplayID }!
      let outerEdges = MemoryDockLayout.outerBezelEdges(for: resolvedDisplay, among: displays)
      XCTAssertTrue(outerEdges.contains(resolvedEdge), "Docked card must reside on a true outer bezel edge")
      XCTAssertEqual(resolvedDisplayID, right.displayID)
      XCTAssertEqual(resolvedEdge, .right)
    } else {
      XCTFail("Expected docked card migrated to true outer bezel on rightmost display")
    }
  }
}
