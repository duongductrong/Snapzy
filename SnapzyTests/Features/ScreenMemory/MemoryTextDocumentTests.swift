//
//  MemoryTextDocumentTests.swift
//  SnapzyTests
//

import XCTest
@testable import Snapzy

final class MemoryTextDocumentTests: XCTestCase {
  func testParseOCRTextBuildsStructuredBlocks() {
    let raw = """
    Showcase:
    - [x] Text and image card capture
    - [ ] Text checklist
    ---
    1. In text calculator
    2. Recents cards
    Plain note line
    """

    let doc = MemoryTextDocument.parse(fromOCRText: raw)
    XCTAssertEqual(doc.blocks.count, 7)
    XCTAssertEqual(doc.blocks[0].kind, .heading)
    XCTAssertEqual(doc.blocks[0].text, "Showcase:")
    XCTAssertEqual(doc.blocks[1].kind, .checklist(isChecked: true))
    XCTAssertEqual(doc.blocks[1].text, "Text and image card capture")
    XCTAssertEqual(doc.blocks[2].kind, .checklist(isChecked: false))
    XCTAssertEqual(doc.blocks[2].text, "Text checklist")
    XCTAssertEqual(doc.blocks[3].kind, .divider)
    XCTAssertEqual(doc.blocks[4].kind, .numbered(index: 1))
    XCTAssertEqual(doc.blocks[4].text, "In text calculator")
    XCTAssertEqual(doc.blocks[5].kind, .numbered(index: 2))
    XCTAssertEqual(doc.blocks[6].kind, .paragraph)
    XCTAssertEqual(doc.blocks[6].text, "Plain note line")
  }

  func testToggleChecklistFlipsCheckedState() throws {
    var doc = MemoryTextDocument.parse(fromOCRText: "- [ ] Buy milk")
    let id = try XCTUnwrap(doc.blocks.first?.id)
    doc.toggleChecklist(blockID: id)
    XCTAssertEqual(doc.blocks[0].kind, .checklist(isChecked: true))
    doc.toggleChecklist(blockID: id)
    XCTAssertEqual(doc.blocks[0].kind, .checklist(isChecked: false))
  }

  func testAutoFormatConvertsChecklistAndDividerPrefixes() throws {
    var doc = MemoryTextDocument(blocks: [
      MemoryTextBlock(kind: .paragraph, text: "[] Review PR"),
      MemoryTextBlock(kind: .paragraph, text: "---"),
      MemoryTextBlock(kind: .paragraph, text: "1. First step"),
    ])

    XCTAssertTrue(doc.applyAutoFormatIfNeeded(blockID: doc.blocks[0].id))
    XCTAssertEqual(doc.blocks[0].kind, .checklist(isChecked: false))
    XCTAssertEqual(doc.blocks[0].text, "Review PR")

    XCTAssertTrue(doc.applyAutoFormatIfNeeded(blockID: doc.blocks[1].id))
    XCTAssertEqual(doc.blocks[1].kind, .divider)
    XCTAssertEqual(doc.blocks[1].text, "")

    XCTAssertTrue(doc.applyAutoFormatIfNeeded(blockID: doc.blocks[2].id))
    XCTAssertEqual(doc.blocks[2].kind, .numbered(index: 1))
    XCTAssertEqual(doc.blocks[2].text, "First step")
  }

  func testMarkdownRoundTripPreservesChecklistsDividersAndHeadings() {
    let original = MemoryTextDocument(blocks: [
      MemoryTextBlock(kind: .heading, text: "Release Notes"),
      MemoryTextBlock(kind: .checklist(isChecked: true), text: "Verify tests"),
      MemoryTextBlock(kind: .checklist(isChecked: false), text: "Ship build"),
      MemoryTextBlock(kind: .divider, text: ""),
      MemoryTextBlock(kind: .numbered(index: 1), text: "Check logs"),
      MemoryTextBlock(kind: .paragraph, text: "Done."),
    ])

    let md = original.markdown()
    XCTAssertTrue(md.contains("# Release Notes"))
    XCTAssertTrue(md.contains("- [x] Verify tests"))
    XCTAssertTrue(md.contains("- [ ] Ship build"))
    XCTAssertTrue(md.contains("---"))
    XCTAssertTrue(md.contains("1. Check logs"))

    let reparsed = MemoryTextDocument.parse(fromOCRText: md)
    XCTAssertEqual(reparsed.blocks.map(\.kind), original.blocks.map(\.kind))
    XCTAssertEqual(reparsed.blocks.map(\.text), original.blocks.map(\.text))
  }

  func testCardOpacityClampingAndPaletteContrast() {
    var card = MemoryCard.makeTextCard(
      document: .empty,
      frame: CGRect(x: 100, y: 100, width: 320, height: 240),
      displayID: 1,
      palette: .mint
    )
    card.opacity = 0.05
    XCTAssertEqual(card.opacity, MemoryCard.minOpacity, accuracy: 0.001)
    card.opacity = 2.0
    XCTAssertEqual(card.opacity, 1.0, accuracy: 0.001)
    XCTAssertTrue(MemoryCardPalette.mint.isSolidSurface)
    XCTAssertFalse(MemoryCardPalette.glass.isSolidSurface)
  }
}
