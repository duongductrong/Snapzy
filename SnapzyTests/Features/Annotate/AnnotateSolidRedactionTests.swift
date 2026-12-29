//
//  AnnotateSolidRedactionTests.swift
//  SnapzyTests
//

import AppKit
import SwiftUI
import XCTest
@testable import Snapzy

@MainActor
final class AnnotateSolidRedactionTests: XCTestCase {
  private static var retainedStates: [AnnotateState] = []

  private let word = CGPoint(x: 40, y: 50)
  private let line = CGRect(x: 20, y: 40, width: 110, height: 20)

  private func makeCanvas(splitBackground: Bool = false) -> (AnnotateState, DrawingCanvasNSView) {
    let defaults = UserDefaultsFactory.make()
    defaults.set(false, forKey: PreferencesKeys.annotateAutoSelectTextEnabled)
    let state = AnnotateState(defaults: defaults, appliesDefaultCanvasPresetOnNewImages: false)
    Self.retainedStates.append(state)
    let pixels = ColorPickerTestImages.image(width: 200, height: 100, colorSpace: ColorPickerTestImages.sRGB) { x, _ in
      splitBackground && x >= 45 ? (0, 0, 0) : (255, 255, 255)
    }
    let size = CGSize(width: 200, height: 100)
    state.loadImage(NSImage(cgImage: pixels, size: size))
    let text = "Alice Smith"
    let boxes = (0..<text.count).map {
      CGRect(x: 20 + $0 * 10, y: 40, width: 10, height: 20)
    }
    state.setInteractiveTextLayoutForTesting(AnnotateInteractiveTextLayout(lines: [
      AnnotateSelectableTextLine(text: text, bounds: line, characterRects: boxes)
    ]))
    state.activateTool(.blur)
    state.setActiveBlurType(.solid)
    let canvas = DrawingCanvasNSView(state: state)
    canvas.frame = CGRect(origin: .zero, size: size)
    canvas.displayScale = 1
    canvas.canvasBounds = canvas.frame
    return (state, canvas)
  }

  private func event(_ type: NSEvent.EventType, _ point: CGPoint, _ flags: NSEvent.ModifierFlags = []) -> NSEvent {
    NSEvent.mouseEvent(
      with: type, location: point, modifierFlags: flags, timestamp: 0,
      windowNumber: 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1
    )!
  }

  private func pixel(_ state: AnnotateState, x: Int, y: Int) throws -> NSColor {
    let image = try XCTUnwrap(AnnotateExporter.renderFinalImage(state: state))
    let bitmap = try XCTUnwrap(AnnotateExporter.bestCGImage(from: image))
    return try XCTUnwrap(NSBitmapImageRep(cgImage: bitmap).colorAt(x: x, y: y)?.usingColorSpace(.sRGB))
  }

  func testHoverIsPreviewOnlyAndClickCommitsExactlyOneEditableWord() throws {
    let (state, canvas) = makeCanvas()
    canvas.mouseMoved(with: event(.mouseMoved, word))
    let hover = try XCTUnwrap(canvas.redactionHoverBounds)
    XCTAssertTrue(hover.contains(CGRect(x: 20, y: 40, width: 50, height: 20)))
    XCTAssertLessThan(hover.maxX, 80)
    XCTAssertTrue(state.annotations.isEmpty)
    XCTAssertFalse(state.isInteractiveTextSelectionActive)
    XCTAssertGreaterThan(try pixel(state, x: 40, y: 50).redComponent, 0.99)
    canvas.mouseDown(with: event(.leftMouseDown, word))
    canvas.mouseUp(with: event(.leftMouseUp, CGPoint(x: 41, y: 50)))
    XCTAssertEqual(state.annotations.count, 1)
    let item = try XCTUnwrap(state.annotations.first)
    XCTAssertEqual(item.type, .blur(.solid))
    XCTAssertEqual(item.bounds, hover)
    XCTAssertLessThan(try pixel(state, x: 40, y: 50).redComponent, 0.01)
    XCTAssertGreaterThan(try pixel(state, x: 100, y: 50).redComponent, 0.99)
    canvas.mouseMoved(with: event(.mouseMoved, word))
    XCTAssertNil(canvas.redactionHoverBounds)
    canvas.mouseDown(with: event(.leftMouseDown, word))
    canvas.mouseUp(with: event(.leftMouseUp, word))
    XCTAssertEqual(state.annotations.count, 1)
    state.undo()
    XCTAssertTrue(state.annotations.isEmpty)
    state.redo()
    XCTAssertEqual(state.annotations.first?.bounds, hover)
  }

  func testOptionCoversVisibleLineAndDragAlwaysWinsOverText() throws {
    let (state, canvas) = makeCanvas()
    canvas.mouseMoved(with: event(.mouseMoved, word, .option))
    let hover = try XCTUnwrap(canvas.redactionHoverBounds)
    XCTAssertTrue(hover.contains(line))
    canvas.mouseDown(with: event(.leftMouseDown, word, .option))
    canvas.mouseUp(with: event(.leftMouseUp, word))
    XCTAssertEqual(state.annotations.first?.bounds, hover)
    state.undo()
    let end = CGPoint(x: 110, y: 80)
    canvas.mouseDown(with: event(.leftMouseDown, word))
    canvas.mouseDragged(with: event(.leftMouseDragged, end))
    canvas.mouseUp(with: event(.leftMouseUp, end))
    XCTAssertEqual(state.annotations.count, 1)
    XCTAssertEqual(state.annotations.first?.bounds, CGRect(x: 40, y: 50, width: 70, height: 30))
  }

  func testNoTextNoClickAndNoChangeToExistingBlurGestures() {
    let (state, canvas) = makeCanvas()
    for point in [CGPoint(x: 75, y: 50), CGPoint(x: 120, y: 85)] {
      canvas.mouseMoved(with: event(.mouseMoved, point))
      XCTAssertNil(canvas.redactionHoverBounds)
      canvas.mouseDown(with: event(.leftMouseDown, point))
      canvas.mouseUp(with: event(.leftMouseUp, point))
    }
    state.setActiveBlurType(.pixelated)
    canvas.mouseMoved(with: event(.mouseMoved, word))
    XCTAssertNil(canvas.redactionHoverBounds)
    canvas.mouseDown(with: event(.leftMouseDown, word))
    canvas.mouseUp(with: event(.leftMouseUp, word))
    XCTAssertTrue(state.annotations.isEmpty)
    XCTAssertTrue(state.quickPropertiesSupportsStrokeWidth)
    XCTAssertFalse(state.quickPropertiesSupportsStrokeColor)
  }

  func testClippedAndStaleTextCannotCoverOtherPixels() throws {
    let (state, canvas) = makeCanvas()
    let layout = try XCTUnwrap(state.interactiveTextLayout)
    let crop = CGRect(x: 35, y: 44, width: 45, height: 20)
    let cover = try XCTUnwrap(layout.redactionBounds(at: word, wholeLine: true, visibleBounds: crop))
    XCTAssertTrue(crop.contains(cover))
    XCTAssertNil(layout.redactionBounds(at: CGPoint(x: 90, y: 50), wholeLine: false, visibleBounds: crop))
    canvas.mouseDown(with: event(.leftMouseDown, word))
    state.interactiveTextLayoutImageID = nil
    XCTAssertNil(state.textRedactionBounds(at: word, wholeLine: false))
    canvas.mouseUp(with: event(.leftMouseUp, word))
    XCTAssertTrue(state.annotations.isEmpty)
  }

  func testVerticalTextAndRepeatedVisionWordBoxes() throws {
    let boxes = [
      CGRect(x: 5, y: 64, width: 12, height: 30),
      CGRect(x: 5, y: 64, width: 12, height: 30),
      CGRect(x: 5, y: 58, width: 12, height: 6),
      CGRect(x: 5, y: 28, width: 12, height: 30),
      CGRect(x: 5, y: 28, width: 12, height: 30)
    ]
    let bounds = CGRect(x: 5, y: 28, width: 12, height: 66)
    let line = AnnotateSelectableTextLine(text: "Äa Bb", bounds: bounds, characterRects: boxes)
    let layout = AnnotateInteractiveTextLayout(lines: [line])
    let visible = CGRect(x: 0, y: 0, width: 100, height: 100)
    let target = CGPoint(x: 10, y: 42)
    let word = try XCTUnwrap(layout.redactionBounds(at: target, wholeLine: false, visibleBounds: visible))
    XCTAssertTrue(word.contains(boxes[3]))
    XCTAssertFalse(word.intersects(boxes[0]))
    XCTAssertNil(layout.redactionBounds(at: CGPoint(x: 10, y: 61), wholeLine: false, visibleBounds: visible))
    let full = try XCTUnwrap(layout.redactionBounds(at: target, wholeLine: true, visibleBounds: visible))
    XCTAssertTrue(full.contains(bounds))
  }

  func testOpaqueColorAndTypeSurviveSaveAndRestore() throws {
    let (state, canvas) = makeCanvas(splitBackground: true)
    XCTAssertFalse(state.quickPropertiesSupportsStrokeWidth)
    XCTAssertTrue(state.quickPropertiesSupportsStrokeColor)
    state.quickStrokeColorBinding.wrappedValue = Color(red: 1, green: 0, blue: 0, opacity: 0.1)
    canvas.mouseDown(with: event(.leftMouseDown, word))
    canvas.mouseUp(with: event(.leftMouseUp, word))
    let item = try XCTUnwrap(state.annotations.first)
    let data = try JSONEncoder().encode(PersistedAnnotationItem(item: item))
    let restored = try XCTUnwrap(try JSONDecoder().decode(PersistedAnnotationItem.self, from: data).annotationItem)
    XCTAssertEqual(restored.type, .blur(.solid))
    XCTAssertEqual(RGBAColor(color: restored.properties.strokeColor), RGBAColor(red: 1, green: 0, blue: 0, alpha: 1))
    state.annotations = [restored]
    // The display profile can change RGB components. The same cover must yield
    // identical pixels on both sides of a black/white boundary.
    let overWhite = try pixel(state, x: 40, y: 50)
    let overBlack = try pixel(state, x: 50, y: 50)
    XCTAssertEqual(overWhite, overBlack)
    XCTAssertGreaterThan(overWhite.redComponent, max(overWhite.greenComponent, overWhite.blueComponent))
    XCTAssertEqual(overWhite.alphaComponent, 1)
    XCTAssertGreaterThan(try pixel(state, x: 10, y: 50).redComponent, 0.99)
    XCTAssertLessThan(try pixel(state, x: 100, y: 50).redComponent, 0.01)
    state.setSelectedAnnotationIds([restored.id])
    state.setActiveBlurType(.gaussian)
    XCTAssertTrue(state.quickPropertiesSupportsStrokeWidth)
    state.undo()
    XCTAssertEqual(state.annotations.first?.type, .blur(.solid))
  }

  func testThinCoversStayOpaqueThroughOverlappingEffectsAndMagnification() throws {
    let (state, _) = makeCanvas()
    let bounds = CGRect(x: 25, y: 35, width: 40, height: 30)
    let black = AnnotationProperties(strokeColor: .black.opacity(0.15))
    state.annotations = [
      AnnotationItem(type: .blur(.solid), bounds: bounds, properties: black),
      AnnotationItem(type: .blur(.pixelated), bounds: bounds, properties: AnnotationProperties()),
      AnnotationItem(
        type: .magnifier(MagnifierGeometry(sourceCenter: word, zoom: 3, showsConnector: false, showsShadow: false)),
        bounds: CGRect(x: 110, y: 20, width: 60, height: 60),
        properties: AnnotationProperties()
      ),
      AnnotationItem(type: .blur(.solid), bounds: CGRect(x: 90.8, y: 10, width: 0.4, height: 80), properties: black)
    ]
    for x in [40, 90, 91, 140] {
      XCTAssertLessThan(try pixel(state, x: x, y: 50).redComponent, 0.01, "Exposed pixel at x=\(x)")
    }
    XCTAssertGreaterThan(try pixel(state, x: 92, y: 50).redComponent, 0.99)
  }

  func testSuccessiveCoversKeepTheirOwnColorAndUndoSeparately() throws {
    let (state, canvas) = makeCanvas()
    let drawingColor = state.annotationCreationProperties(for: .arrow).strokeColor
    canvas.mouseDown(with: event(.leftMouseDown, word))
    canvas.mouseUp(with: event(.leftMouseUp, word))
    state.quickStrokeColorBinding.wrappedValue = .white
    let secondWord = CGPoint(x: 100, y: 50)
    canvas.mouseDown(with: event(.leftMouseDown, secondWord))
    canvas.mouseUp(with: event(.leftMouseUp, secondWord))
    XCTAssertEqual(state.annotations.count, 2)
    XCTAssertEqual(state.annotations.first?.properties.strokeColor, .black)
    let white = try XCTUnwrap(state.annotations.last?.properties.strokeColor)
    XCTAssertEqual(RGBAColor(color: white), RGBAColor(red: 1, green: 1, blue: 1, alpha: 1))
    XCTAssertEqual(state.annotationCreationProperties(for: .arrow).strokeColor, drawingColor)
    state.undo()
    XCTAssertEqual(state.annotations.count, 1)
    XCTAssertEqual(state.annotations.first?.properties.strokeColor, .black)
  }
}
