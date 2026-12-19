//
//  MemoryTextDocumentTests.swift
//  SnapzyTests
//

import CoreGraphics
@testable import Snapzy
import XCTest

final class MemoryTextDocumentTests: XCTestCase {
  func testCardOpacityClamping() {
    var card = MemoryCard(
      displayID: 1,
      frame: CGRect(x: 100, y: 100, width: 320, height: 240),
      document: MemoryTextDocument(text: "Hello OCR"),
      palette: .mint
    )
    card.opacity = 0.05
    XCTAssertEqual(card.opacity, MemoryCard.minOpacity, accuracy: 0.001)
    card.opacity = 2.0
    XCTAssertEqual(card.opacity, MemoryCard.maxOpacity, accuracy: 0.001)
  }

  func testDisplayGeometryClampFrameStaysInsideVisibleBounds() {
    let bounds = CGRect(x: 0, y: 0, width: 1440, height: 900)
    let offscreen = CGRect(x: -120, y: 820, width: 320, height: 200)
    let clamped = MemoryDisplayGeometry.clampFrame(offscreen, inside: bounds)
    XCTAssertEqual(clamped, CGRect(x: 0, y: 700, width: 320, height: 200))

    let oversized = CGRect(x: 100, y: 100, width: 2000, height: 1200)
    let fitted = MemoryDisplayGeometry.clampFrame(oversized, inside: bounds)
    XCTAssertEqual(fitted, bounds)
  }

  func testPaletteSurfaceClassification() {
    XCTAssertFalse(MemoryCardPalette.glass.isSolidSurface)
    for palette in MemoryCardPalette.allCases where palette != .glass {
      XCTAssertTrue(palette.isSolidSurface)
    }
  }
}
