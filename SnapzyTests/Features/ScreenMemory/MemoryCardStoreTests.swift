//
//  MemoryCardStoreTests.swift
//  SnapzyTests
//
//

import CoreGraphics
import Foundation
import XCTest
@testable import Snapzy

@MainActor
final class MemoryCardStoreTests: XCTestCase {
  private var tempDir: URL!
  private var defaultsSuiteName: String!
  private var testDefaults: UserDefaults!

  private let primaryDisplay = MemoryDisplayGeometry(
    displayID: 1,
    frame: CGRect(x: 0, y: 0, width: 1512, height: 982),
    visibleFrame: CGRect(x: 0, y: 64, width: 1512, height: 880)
  )

  override func setUp() {
    super.setUp()
    tempDir = FileManager.default.temporaryDirectory
      .appendingPathComponent("ScreenMemoryStoreTests-\(UUID().uuidString)", isDirectory: true)
    defaultsSuiteName = "ScreenMemoryStoreTests.\(UUID().uuidString)"
    testDefaults = UserDefaults(suiteName: defaultsSuiteName)!
  }

  override func tearDown() {
    try? FileManager.default.removeItem(at: tempDir)
    if let defaultsSuiteName {
      UserDefaults.standard.removePersistentDomain(forName: defaultsSuiteName)
    }
    testDefaults = nil
    super.tearDown()
  }

  func testPersistenceRoundTripAndPlacementTransitions() throws {
    let store = ScreenMemoryStore(storageDirectory: tempDir, userDefaults: testDefaults)
    let card = MemoryCard.makeTextCard(
      document: MemoryTextDocument.parse(fromOCRText: "Showcase:\n- [ ] Test"),
      frame: CGRect(x: 120, y: 200, width: 320, height: 240),
      displayID: 1,
      palette: .paper
    )
    store.addCard(card)
    XCTAssertEqual(store.floatingCards.count, 1)

    let archived = try XCTUnwrap(store.archiveCard(card.id))
    XCTAssertTrue(archived.placement.isInLibrary)
    XCTAssertTrue(store.canUndoDismissal)

    let restored = try XCTUnwrap(store.undoLastDismissal(on: [primaryDisplay]))
    XCTAssertTrue(restored.placement.isFloating)

    let floated = try XCTUnwrap(store.floatCard(card.id, on: [primaryDisplay]))
    XCTAssertTrue(floated.placement.isFloating)

    store.flushNow()
    let reloaded = ScreenMemoryStore(storageDirectory: tempDir, userDefaults: testDefaults)
    XCTAssertEqual(reloaded.cards.count, 1)
    XCTAssertEqual(reloaded.cards.first?.id, card.id)
    XCTAssertEqual(reloaded.cards.first?.palette, .paper)
  }

  func testLegacyDockedPlacementMigratesCleanlyToFloatingOnDecode() throws {
    let legacyJSON = """
    {
      "docked": {
        "anchorY": 0.5,
        "displayID": 1,
        "edge": "right",
        "lastFloatingFrame": [[100, 200], [320, 240]]
      }
    }
    """
    let decoded = try JSONDecoder().decode(MemoryCardPlacement.self, from: Data(legacyJSON.utf8))
    if case .floating(let displayID, let frame) = decoded {
      XCTAssertEqual(displayID, 1)
      XCTAssertEqual(frame, CGRect(x: 100, y: 200, width: 320, height: 240))
    } else {
      XCTFail("Expected legacy docked placement to decode as floating, got \(decoded)")
    }
  }

  func testLibraryEvictsOnlyExcessUnpinnedImageCardsAndDeletesPNGAssets() throws {
    let store = ScreenMemoryStore(storageDirectory: tempDir, userDefaults: testDefaults)
    let cgImage = try XCTUnwrap(TestImageFactory.solidColor(width: 24, height: 24))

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
    let trigger = MemoryCard.makeTextCard(
      document: MemoryTextDocument.parse(fromOCRText: "Trigger"),
      frame: CGRect(x: 100, y: 100, width: 200, height: 200),
      displayID: 1
    )
    store.addCard(trigger)
    store.archiveCard(trigger.id)
    store.flushNow()

    for id in textIDs {
      XCTAssertNotNil(store.card(id: id))
    }
    for file in pinnedImageFiles {
      XCTAssertTrue(FileManager.default.fileExists(atPath: store.imageURL(for: file).path))
    }

    let remainingUnpinnedImages = store.libraryCards.filter { $0.payload.isImage && !$0.isPinnedInNotes }
    XCTAssertEqual(remainingUnpinnedImages.count, ScreenMemoryStore.maxUnpinnedLibraryImages)

    for oldFile in unpinnedFiles.prefix(5) {
      XCTAssertFalse(FileManager.default.fileExists(atPath: store.imageURL(for: oldFile).path))
    }
  }

  func testReconcileDisplaysMovesCardsFromDisconnectedMonitorOntoPrimary() {
    let store = ScreenMemoryStore(storageDirectory: tempDir, userDefaults: testDefaults)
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

  func testDynamicCapAndClearArchivedUnpinnedImagesPreserveTextAndPinnedImages() throws {
    testDefaults.set(20, forKey: PreferencesKeys.screenMemoryMaxLibraryImages)
    let store = ScreenMemoryStore(storageDirectory: tempDir, userDefaults: testDefaults)
    let cgImage = try XCTUnwrap(TestImageFactory.solidColor(width: 16, height: 16))

    let note = MemoryCard.makeTextCard(
      document: MemoryTextDocument.parse(fromOCRText: "Keep this note"),
      frame: CGRect(x: 80, y: 80, width: 280, height: 180),
      displayID: 1
    )
    store.addCard(note)
    store.archiveCard(note.id)

    let pinnedID = UUID()
    let pinnedFile = try XCTUnwrap(store.saveImageAsset(cgImage, for: pinnedID))
    let pinnedImg = MemoryCard(
      id: pinnedID,
      payload: .image(MemoryImageContent(imageFileName: pinnedFile, pixelWidth: 16, pixelHeight: 16, scaleFactor: 2)),
      placement: .floating(displayID: 1, frame: CGRect(x: 80, y: 80, width: 160, height: 160)),
      isPinnedInNotes: true
    )
    store.addCard(pinnedImg)
    store.archiveCard(pinnedImg.id)

    for idx in 0..<24 {
      let id = UUID()
      let file = try XCTUnwrap(store.saveImageAsset(cgImage, for: id))
      let img = MemoryCard(
        id: id,
        createdAt: Date().addingTimeInterval(Double(idx)),
        updatedAt: Date().addingTimeInterval(Double(idx)),
        payload: .image(MemoryImageContent(imageFileName: file, pixelWidth: 16, pixelHeight: 16, scaleFactor: 2)),
        placement: .library(archivedAt: Date().addingTimeInterval(Double(idx)), lastFloatingFrame: nil)
      )
      store.addCard(img)
    }

    store.applyLibraryImageCap()
    XCTAssertEqual(store.unpinnedArchivedImageCount, 20)
    XCTAssertNotNil(store.card(id: note.id))
    XCTAssertNotNil(store.card(id: pinnedImg.id))

    let cleared = store.clearArchivedUnpinnedImages()
    store.flushNow()
    XCTAssertEqual(cleared, 20)
    XCTAssertEqual(store.unpinnedArchivedImageCount, 0)
    XCTAssertEqual(store.textNoteCount, 1)
    XCTAssertNotNil(store.card(id: note.id))
    XCTAssertNotNil(store.card(id: pinnedImg.id))
  }
}
