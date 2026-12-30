//
//  AreaEdgeSnapperTests.swift
//  SnapzyTests
//

import CoreGraphics
import XCTest
@testable import Snapzy

final class AreaEdgeSnapperTests: XCTestCase {
  private let frame = CGRect(x: -500, y: 200, width: 400, height: 300)

  private func fixture(
    scale: Int, detail: CGRect = CGRect(x: 50, y: 30, width: 280, height: 170), radius: CGFloat = 0
  ) throws -> CGImage {
    let context = try XCTUnwrap(CGContext(
      data: nil, width: 400 * scale, height: 300 * scale, bitsPerComponent: 8, bytesPerRow: 0,
      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ))
    context.scaleBy(x: CGFloat(scale), y: CGFloat(scale))
    context.setFillColor(gray: 0.98, alpha: 1)
    context.fill(CGRect(origin: .zero, size: frame.size))
    context.setFillColor(red: 0.1, green: 0.55, blue: 0.86, alpha: 1)
    context.addPath(CGPath(roundedRect: detail, cornerWidth: radius, cornerHeight: radius, transform: nil))
    context.fillPath()
    return try XCTUnwrap(context.makeImage())
  }

  func testPanelIndexIgnoresTheDesktopAndTinyElements() async throws {
    for detail in [CGRect(origin: .zero, size: frame.size), CGRect(x: 101, y: 89, width: 12, height: 14)] {
      let image = try fixture(scale: 2, detail: detail)
      let cache = try XCTUnwrap(AreaSelectionBackdropPixelCache.build(from: image))
      let panels = await AreaVisiblePanels.detect(in: cache, size: frame.size, image: image)
      XCTAssertTrue(panels.isEmpty)
    }
  }

  func testRoundedPanelOnRetinaUsesTheOriginalPixelEdges() async throws {
    let card = CGRect(x: 50.5, y: 30.5, width: 280, height: 170)
    let image = try fixture(scale: 2, detail: card, radius: 14)
    let cache = try XCTUnwrap(AreaSelectionBackdropPixelCache.build(from: image))
    let panels = await AreaVisiblePanels.detect(in: cache, size: frame.size, image: image)
    XCTAssertEqual(panels, [card])
  }

  func testRoundedCornersNeedTwoMatchingSidesAndNeverExtendALoneEdge() throws {
    for scale in [1, 2] {
      let card = try fixture(scale: scale, radius: 14)
      for p in [CGPoint(x: -453, y: 227), CGPoint(x: -167, y: 403),
                CGPoint(x: -453, y: 403), CGPoint(x: -167, y: 227)] {
        let snap = AreaEdgeSnapper.point(p, image: card, frame: frame)
        XCTAssertEqual(snap.x, p.x < -300 ? -450 : -170, accuracy: 0.5)
        XCTAssertEqual(snap.y, p.y < 310 ? 230 : 400, accuracy: 0.5)
      }
      let lone = CGPoint(x: -453, y: 216)
      XCTAssertEqual(AreaEdgeSnapper.point(lone, image: try fixture(scale: scale), frame: frame), lone)
    }
  }

  func testBothCornersSnapOnNominalAndRetinaDisplaysInEitherDirection() throws {
    for scale in [1, 2] {
      let image = try fixture(scale: scale)
      for (start, end) in [(CGPoint(x: -454, y: 226), CGPoint(x: -168, y: 404)),
                           (CGPoint(x: -173, y: 397), CGPoint(x: -448, y: 233))] {
        let selection = AreaEdgeSnapper.selection(from: start, to: end, enabled: true) {
          AreaEdgeSnapper.point($0, image: image, frame: frame)
        }
        XCTAssertEqual(selection.rect, CGRect(x: -450, y: 230, width: 280, height: 170))
      }
    }
  }

  func testInlineCoordinatesAndHalfPointRetinaRule() throws {
    let image = try fixture(scale: 2, detail: CGRect(x: 50.5, y: 30, width: 0.5, height: 170))
    let point = AreaEdgeSnapper.point(CGPoint(x: 48, y: 147), image: image,
                                     frame: CGRect(origin: .zero, size: frame.size), flipped: true)
    XCTAssertEqual(point, CGPoint(x: 50.5, y: 147))
    let top = AreaEdgeSnapper.point(CGPoint(x: 120, y: 98), image: try fixture(scale: 2),
                                   frame: CGRect(origin: .zero, size: frame.size), flipped: true)
    XCTAssertEqual(top, CGPoint(x: 120, y: 100))
  }

  func testShortMarksDistantEdgesAndOutsidePointsDoNotAttract() throws {
    let small = try fixture(scale: 2, detail: CGRect(x: 50, y: 30, width: 7, height: 7))
    let near = CGPoint(x: -448, y: 232)
    XCTAssertEqual(AreaEdgeSnapper.point(near, image: small, frame: frame), near)
    let image = try fixture(scale: 1)
    for p in [CGPoint(x: -456, y: 282), .zero, frame.origin, CGPoint(x: -200, y: 200)] {
      XCTAssertEqual(AreaEdgeSnapper.point(p, image: image, frame: frame), p)
    }
  }

  func testBypassTinySelectionsAndSpaceMoveKeepExactGeometry() {
    let a = CGPoint(x: 10, y: 10)
    let b = CGPoint(x: 90, y: 110)
    var drag = AreaEdgeSnapper.Drag(enabled: true)
    let raw = AreaEdgeSnapper.Selection(start: a, end: b)
    XCTAssertEqual(drag.selection(from: a, to: b, bypass: true) { _ in .zero }, raw)
    XCTAssertEqual(drag.selection(from: a, to: b, bypass: false) { _ in .zero }, raw)
    XCTAssertEqual(drag.selection(from: a, to: a, bypass: false) { _ in b }.start, a)
    let snapped = drag.selection(from: a, to: b, bypass: false) {
      $0 == a ? CGPoint(x: 12, y: 13) : CGPoint(x: 88, y: 109)
    }
    drag.beginMove(selection: snapped, pointer: b)
    let moved = CGPoint(x: 120, y: 160)
    let during = drag.selection(from: a, to: moved, bypass: false) { _ in .zero }
    XCTAssertEqual(during.rect.size, snapped.rect.size)
    XCTAssertEqual(during.start, CGPoint(x: 42, y: 63))
    drag.endMove(at: moved)
    XCTAssertEqual(drag.selection(from: a, to: moved, bypass: false) { _ in .zero }, during)
  }
}
