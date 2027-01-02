//
//  AnnotateTextEditReadAlignmentTests.swift
//  SnapzyTests
//
//  Text must not move when inline editing starts or ends: the editor's glyphs
//  have to land where the canvas renderer draws them, at every zoom.
//

import AppKit
import SwiftUI
import XCTest
@testable import Snapzy

@MainActor
final class AnnotateTextEditReadAlignmentTests: XCTestCase {
  // See AnnotateTextEditingTests: AnnotateState must outlive the test scope.
  private static var retainedStates: [AnnotateState] = []

  private let canvasBounds = CGRect(x: 0, y: 0, width: 320, height: 240)

  private func makeState(_ annotation: AnnotationItem) -> AnnotateState {
    let state = AnnotateState()
    Self.retainedStates.append(state)
    state.sourceImage = NSImage(size: canvasBounds.size)
    state.annotations = [annotation]
    return state
  }

  private func makeItem(
    _ text: String,
    origin: CGPoint = CGPoint(x: 20.37, y: 60.61),
    width: CGFloat? = nil,
    extraHeight: CGFloat = 0,
    fontSize: CGFloat = 16,
    presentation: TextPresentation = .plain
  ) -> AnnotationItem {
    var properties = AnnotationProperties(fontSize: fontSize)
    properties.strokeColor = .black
    properties.fillColor = presentation == .plain ? .clear : .white
    properties.textPresentation = presentation
    let font = AnnotateTextLayout.font(size: fontSize, fontName: properties.fontName)
    var bounds = AnnotateTextLayout.bounds(
      text: text,
      font: font,
      origin: origin,
      constrainedWidth: width ?? AnnotateTextLayout.preferredAutoWidth(
        text: text, font: font, minimumWidth: AnnotateTextLayout.minWidth, presentation: presentation
      ),
      presentation: presentation
    )
    bounds.size.height += extraHeight
    return AnnotationItem(type: .text(text), bounds: bounds, properties: properties)
  }

  private func findTextView(in view: NSView) -> NSTextView? {
    (view as? NSTextView) ?? view.subviews.lazy.compactMap { self.findTextView(in: $0) }.first
  }

  /// Hosts the overlay as the canvas does and runs `body` while it is on screen.
  private func withEditor(
    _ state: AnnotateState,
    scale: CGFloat,
    _ body: (NSHostingView<AnyView>, NSTextView) throws -> Void
  ) throws {
    let size = CGSize(width: canvasBounds.width * scale, height: canvasBounds.height * scale)
    let host = NSHostingView(rootView: AnyView(
      TextEditOverlay(state: state, scale: scale, canvasBounds: canvasBounds)
        .frame(width: size.width, height: size.height)
    ))
    host.frame = CGRect(origin: .zero, size: size)
    let window = NSWindow(contentRect: host.frame, styleMask: .borderless, backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = host
    defer {
      window.contentView = nil
      window.close()
    }
    settle(host)
    try body(host, XCTUnwrap(findTextView(in: host)))
  }

  private func settle(_ host: NSView) {
    host.layoutSubtreeIfNeeded()
    RunLoop.current.run(until: Date().addingTimeInterval(0.02))
    host.layoutSubtreeIfNeeded()
  }

  /// Dark ink bounds in pixels; label fills are white, so only glyphs count.
  private func inkBounds(of rep: NSBitmapImageRep) throws -> CGRect {
    let image = try XCTUnwrap(rep.cgImage)
    let context = try XCTUnwrap(CGContext(
      data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width * 4,
      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ))
    let rect = CGRect(x: 0, y: 0, width: image.width, height: image.height)
    context.setFillColor(.white)
    context.fill(rect)
    context.draw(image, in: rect)
    let pixels = try XCTUnwrap(context.data).assumingMemoryBound(to: UInt8.self)
    var ink = CGRect.null
    for y in 0..<image.height {
      for x in 0..<image.width where pixels[(y * image.width + x) * 4] < 150 {
        ink = ink.union(CGRect(x: x, y: y, width: 1, height: 1))
      }
    }
    return ink
  }

  private func readInk(_ item: AnnotationItem, scale: CGFloat, like rep: NSBitmapImageRep) throws -> CGRect {
    let bitmap = try XCTUnwrap(NSBitmapImageRep(
      bitmapDataPlanes: nil, pixelsWide: rep.pixelsWide, pixelsHigh: rep.pixelsHigh, bitsPerSample: 8,
      samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
    ))
    let graphics = try XCTUnwrap(NSGraphicsContext(bitmapImageRep: bitmap))
    let backingScale = CGFloat(rep.pixelsHigh) / (canvasBounds.height * scale)
    graphics.cgContext.scaleBy(x: scale * backingScale, y: scale * backingScale)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = graphics
    AnnotationRenderer(context: graphics.cgContext).draw(item)
    NSGraphicsContext.restoreGraphicsState()
    return try inkBounds(of: bitmap)
  }

  private func assertEditMatchesRead(
    _ item: AnnotationItem,
    scales: [CGFloat] = [0.4, 0.73, 1, 1.5],
    _ label: String,
    file: StaticString = #filePath,
    line: UInt = #line
  ) throws {
    for scale in scales {
      let state = makeState(item)
      state.beginTextEditing(id: item.id)
      try withEditor(state, scale: scale) { host, textView in
        XCTAssertNotNil(textView.textLayoutManager, "\(label) fell back to TextKit 1", file: file, line: line)
        XCTAssertEqual(state.annotations.first?.bounds, item.bounds, "\(label) refit on open", file: file, line: line)
        textView.setSelectedRange(NSRange(location: 0, length: 0))
        textView.insertionPointColor = .clear
        textView.display()

        let rep = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: rep)
        let edit = try inkBounds(of: rep)
        let read = try readInk(item, scale: scale, like: rep)
        XCTAssertFalse(read.isNull, file: file, line: line)
        // Antialiasing may tip a row or column of edge pixels either way.
        let message = "\(label) @\(scale): edit \(edit) read \(read)"
        XCTAssertEqual(edit.minX, read.minX, accuracy: 1, message, file: file, line: line)
        XCTAssertEqual(edit.minY, read.minY, accuracy: 1, message, file: file, line: line)
        XCTAssertEqual(edit.maxX, read.maxX, accuracy: 1, message, file: file, line: line)
        XCTAssertEqual(edit.maxY, read.maxY, accuracy: 1, message, file: file, line: line)
      }
    }
  }

  func testPlainTextStaysPutAtEveryScale() throws {
    try assertEditMatchesRead(makeItem("Hello world"), "latin")
    try assertEditMatchesRead(makeItem("Xin chào Ữ Ặ gỹ", fontSize: 24), "vietnamese")
  }

  func testMultilineTextStaysPutAtEveryScale() throws {
    try assertEditMatchesRead(makeItem("The quick brown fox jumps over the lazy dog", width: 120), "wrapped")
    try assertEditMatchesRead(makeItem("Line one\nLine two\n\n日本 🎉", fontSize: 20), "newlines")
  }

  func testLabelAndManuallyTallBoxStayPut() throws {
    try assertEditMatchesRead(makeItem("Label text", fontSize: 20, presentation: .label), "label")
    try assertEditMatchesRead(makeItem("Tall box", extraHeight: 50), "tall")
    try assertEditMatchesRead(makeItem("Tall label", extraHeight: 50, presentation: .label), "tall label")
  }

  func testEditorStaysOnTextKit2WhileTyping() throws {
    let item = makeItem("Hello")
    let state = makeState(item)
    state.useAutomaticTextWidth(for: item.id)
    state.beginTextEditing(id: item.id)

    try withEditor(state, scale: 0.73) { host, textView in
      textView.insertText(" world", replacementRange: NSRange(location: 5, length: 0))
      settle(host)

      XCTAssertNotNil(textView.textLayoutManager)
      let updated = try XCTUnwrap(state.annotations.first)
      guard case .text(let text) = updated.type else { return XCTFail("Expected text") }
      XCTAssertEqual(text, "Hello world")
      XCTAssertEqual(updated.bounds.minX, item.bounds.minX, accuracy: 0.0001)
      XCTAssertEqual(updated.bounds.maxY, item.bounds.maxY, accuracy: 0.0001)
      XCTAssertGreaterThan(updated.bounds.width, item.bounds.width)
      XCTAssertEqual(updated.bounds.height, item.bounds.height, accuracy: 0.0001)
    }
  }

  func testBoxTooShortForItsTextGrowsWithoutMovingText() throws {
    for presentation in [TextPresentation.plain, .label] {
      let item = makeItem(
        "Hello world again", width: 90, extraHeight: -19, fontSize: 16, presentation: presentation
      )
      let state = makeState(item)
      state.beginTextEditing(id: item.id)
      let grown = try XCTUnwrap(state.annotations.first)
      XCTAssertEqual(grown.bounds.minX, item.bounds.minX, accuracy: 0.0001)
      XCTAssertEqual(grown.bounds.maxY, item.bounds.maxY, accuracy: 0.0001)
      XCTAssertEqual(grown.bounds.width, item.bounds.width, accuracy: 0.0001)
      XCTAssertEqual(grown.bounds.height, item.bounds.height + 19, accuracy: 0.0001)

      let font = AnnotateTextLayout.font(size: 16, fontName: item.properties.fontName)
      func textTop(_ bounds: CGRect) -> CGFloat {
        AnnotateTextLayout.textRect(for: "Hello world again", font: font, in: bounds, presentation: presentation).maxY
      }
      XCTAssertEqual(textTop(grown.bounds), textTop(item.bounds), accuracy: 0.0001)

      state.commitTextEditing()
      XCTAssertEqual(state.annotations.first?.bounds, grown.bounds)
      try assertEditMatchesRead(grown, scales: [0.73, 1.5], "grown \(presentation)")
    }
  }

  /// Canvas with the editor on top, in a window, as both annotate windows build it.
  private func withCanvasAndEditor(
    _ state: AnnotateState,
    scale: CGFloat = 0.73,
    _ body: (NSView, DrawingCanvasNSView, NSWindow) throws -> Void
  ) throws {
    let size = CGSize(width: canvasBounds.width * scale, height: canvasBounds.height * scale)
    let host = NSHostingView(rootView: ZStack {
      CanvasDrawingView(state: state, displayScale: scale, canvasBounds: canvasBounds)
        .frame(width: size.width, height: size.height)
      TextEditOverlay(state: state, scale: scale, canvasBounds: canvasBounds)
        .frame(width: size.width, height: size.height)
    })
    let window = NSWindow(
      contentRect: CGRect(origin: .zero, size: size), styleMask: .borderless, backing: .buffered, defer: false
    )
    window.isReleasedWhenClosed = false
    window.contentView = host
    defer {
      window.contentView = nil
      window.close()
    }
    settle(host)
    func findCanvas(in view: NSView) -> DrawingCanvasNSView? {
      (view as? DrawingCanvasNSView) ?? view.subviews.lazy.compactMap { findCanvas(in: $0) }.first
    }
    try body(host, XCTUnwrap(findCanvas(in: host)), window)
  }

  private func mouseEvent(
    _ type: NSEvent.EventType,
    at point: CGPoint,
    scale: CGFloat = 0.73,
    timestamp: TimeInterval = 1,
    flags: NSEvent.ModifierFlags = []
  ) throws -> NSEvent {
    try XCTUnwrap(NSEvent.mouseEvent(
      with: type, location: CGPoint(x: point.x * scale, y: point.y * scale), modifierFlags: flags,
      timestamp: timestamp, windowNumber: 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1
    ))
  }

  /// The inline area window has no interaction proxy, so clicks beside the text
  /// must fall through the editor to the canvas.
  func testClicksBesideTextReachTheCanvas() throws {
    let item = makeItem("Hello", origin: CGPoint(x: 100, y: 100))
    let state = makeState(item)
    state.beginTextEditing(id: item.id)
    try withCanvasAndEditor(state) { host, _, _ in
      func target(atImagePoint point: CGPoint) -> NSView? {
        let windowPoint = CGPoint(x: point.x * 0.73, y: point.y * 0.73)
        return host.hitTest(host.superview?.convert(windowPoint, from: nil) ?? windowPoint)
      }
      XCTAssertTrue(target(atImagePoint: CGPoint(x: item.bounds.midX, y: item.bounds.midY)) is NSTextView)
      XCTAssertTrue(target(atImagePoint: CGPoint(x: 20, y: 20)) is DrawingCanvasNSView)
    }
  }

  /// - Parameter focusMovesFirst: AppKit gives the canvas focus before
  ///   `mouseDown` when the canvas itself is the hit view (inline area window).
  private func clickBesideEditedText(focusMovesFirst: Bool, flags: NSEvent.ModifierFlags = []) throws -> AnnotateState {
    let item = makeItem("Hello", origin: CGPoint(x: 100, y: 100))
    let state = makeState(item)
    state.selectedTool = .text
    state.selectedAnnotationId = item.id
    state.beginTextEditing(id: item.id)
    try withCanvasAndEditor(state) { host, canvas, window in
      let textView = try XCTUnwrap(findTextView(in: host))
      XCTAssertTrue(window.makeFirstResponder(textView))

      var down = try mouseEvent(.leftMouseDown, at: CGPoint(x: 20, y: 20), timestamp: 5, flags: flags)
      if focusMovesFirst {
        // Going through the queue makes it `NSApp.currentEvent`.
        NSApp.postEvent(down, atStart: true)
        down = try XCTUnwrap(NSApp.nextEvent(matching: .leftMouseDown, until: .distantPast, inMode: .default, dequeue: true))
        window.makeFirstResponder(canvas)
        XCTAssertNil(state.editingTextAnnotationId)
      }
      canvas.mouseDown(with: down)
      canvas.mouseUp(with: try mouseEvent(.leftMouseUp, at: CGPoint(x: 20, y: 20), timestamp: 5.1, flags: flags))
      settle(host)
    }
    return state
  }

  func testClickingAwayFromEditedTextOnlyBlursIt() throws {
    for focusMovesFirst in [false, true] {
      let state = try clickBesideEditedText(focusMovesFirst: focusMovesFirst)
      XCTAssertNil(state.editingTextAnnotationId, "focus first: \(focusMovesFirst)")
      XCTAssertEqual(state.annotations.count, 1, "focus first: \(focusMovesFirst)")
      XCTAssertTrue(state.selectedAnnotationIds.isEmpty)
      XCTAssertEqual(state.selectedTool, .text)
      XCTAssertFalse(state.canUndo, "Blurring must not record an undo step")
    }
  }

  func testNextClickAfterBlurCreatesText() throws {
    let state = try clickBesideEditedText(focusMovesFirst: false)
    try withCanvasAndEditor(state) { host, canvas, _ in
      canvas.mouseDown(with: try mouseEvent(.leftMouseDown, at: CGPoint(x: 30, y: 40), timestamp: 9))
      canvas.mouseUp(with: try mouseEvent(.leftMouseUp, at: CGPoint(x: 30, y: 40), timestamp: 9.1))
      settle(host)
      XCTAssertEqual(state.annotations.count, 2)
      XCTAssertEqual(state.editingTextAnnotationId, state.annotations.last?.id)
    }
  }

  func testOptionClickWhileEditingStillCreatesText() throws {
    let state = try clickBesideEditedText(focusMovesFirst: false, flags: .option)
    XCTAssertEqual(state.annotations.count, 2)
  }

  func testOpeningAndCommittingUnchangedTextKeepsBounds() {
    // Taller than its text and hanging over the right canvas edge: both used to refit.
    let item = makeItem("Hello world again", origin: CGPoint(x: 280, y: 60), width: 120, extraHeight: 40)
    let state = makeState(item)

    state.beginTextEditing(id: item.id)
    state.updateAnnotationText(id: item.id, text: "Hello world again")
    state.commitTextEditing()

    XCTAssertEqual(state.annotations.first?.bounds, item.bounds)
  }

  func testTypingKeepsManuallyTallBox() {
    let item = makeItem("Hello", width: 200, extraHeight: 60)
    let state = makeState(item)

    state.beginTextEditing(id: item.id)
    state.updateAnnotationText(id: item.id, text: "Hello there")

    XCTAssertEqual(state.annotations.first?.bounds, item.bounds)
  }

  func testTypingKeepsWidthOfBoxOverCanvasEdge() throws {
    let item = makeItem("Hello", origin: CGPoint(x: 280, y: 60), width: 120)
    let state = makeState(item)

    state.beginTextEditing(id: item.id)
    state.updateAnnotationText(id: item.id, text: "Hello you")

    XCTAssertEqual(try XCTUnwrap(state.annotations.first).bounds.width, 120, accuracy: 0.0001)
  }

  func testAddingBackgroundKeepsTextPosition() throws {
    let item = makeItem("Hello world", fontSize: 24)
    let state = makeState(item)
    let font = AnnotateTextLayout.font(size: 24, fontName: item.properties.fontName)
    let before = AnnotateTextLayout.textRect(for: "Hello world", font: font, in: item.bounds)

    state.updateAnnotationProperties(id: item.id, fillColor: .red)

    let label = try XCTUnwrap(state.annotations.first)
    XCTAssertEqual(label.properties.textPresentation, .label)
    let after = AnnotateTextLayout.textRect(for: "Hello world", font: font, in: label.bounds, presentation: .label)
    XCTAssertEqual(after.minX, before.minX, accuracy: 0.0001)
    XCTAssertEqual(after.maxY, before.maxY, accuracy: 0.0001)
    XCTAssertEqual(after.size.width, before.size.width, accuracy: 0.0001)
    XCTAssertEqual(after.size.height, before.size.height, accuracy: 0.0001)
  }
}
