//
//  CaptureTemplateFieldTests.swift
//  SnapzyTests
//

import AppKit
import XCTest
@testable import Snapzy

@MainActor
final class CaptureTemplateFieldTests: XCTestCase {
  func testPlainTextAndTokensShareTheSameDraft() {
    let editor = CaptureTemplateTextView(frame: .init(x: 0, y: 0, width: 500, height: 60))
    editor.isRichText = true
    editor.plainText = true
    editor.display("{year}-📷")
    editor.setSelectedRange(NSRange(location: 7, length: 0))
    editor.insertTemplate("{month}")
    XCTAssertEqual(editor.string, "{year}-{month}📷")
    editor.plainText = false
    editor.display(editor.template)
    XCTAssertEqual(editor.string, "\u{fffc}-\u{fffc}📷")
    XCTAssertEqual(editor.template, "{year}-{month}📷")
  }

  func testEveryFieldResolvesAndRoundTripsAsOneAttachment() {
    for field in CaptureTemplateFields.columns.joined() {
      let token = "{\(field)}"
      let display = CaptureTemplateFields.attributed(token)
      XCTAssertEqual(display.length, 1, token)
      XCTAssertEqual(CaptureTemplateFields.template(from: display), token)
      let resolved = CaptureOutputNaming.resolveTemplateBaseName(
        token, kind: .screenshot, context: CaptureContext(appName: "Safari", windowTitle: "Home")
      )
      XCTAssertFalse(resolved.contains("{"), token)
    }
  }

  func testAliasesUnknownTokensAndUnicodeSurviveEditing() {
    let template = "📷/{year_short}{month_name}/{app_name}-{window.title} {unknown} – Zürich{year}{year}"
    let display = CaptureTemplateFields.attributed(template)
    XCTAssertEqual(display.string, "📷/\u{fffc}\u{fffc}/\u{fffc}-\u{fffc} {unknown} – Zürich\u{fffc}\u{fffc}")
    XCTAssertEqual(CaptureTemplateFields.template(from: display), template)
  }

  func testInsertionSelectionAndDeletionUseEditorPositions() {
    let editor = CaptureTemplateTextView(frame: .init(x: 0, y: 0, width: 500, height: 60))
    editor.isRichText = true
    var edited = ""
    editor.onEdit = { edited = $0 }
    editor.display("📷{date}-image")
    editor.setSelectedRange(NSRange(location: 3, length: 0))
    editor.insertTemplate("{time}")
    XCTAssertEqual(edited, "📷{date}{time}-image")
    editor.deleteBackward(nil)
    XCTAssertEqual(edited, "📷{date}-image")
    editor.setSelectedRange(NSRange(location: 2, length: 1))
    editor.insertTemplate("{year}-{month}-{day}")
    XCTAssertEqual(edited, "📷{year}-{month}-{day}-image")
  }

  func testPasteboardExchangesPlainTemplateText() {
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    let editor = CaptureTemplateTextView(frame: .init(x: 0, y: 0, width: 500, height: 60))
    editor.isRichText = true
    editor.display("{date}-{time}-screenshot")
    editor.setSelectedRange(NSRange(location: 0, length: 3))
    board.declareTypes([.string], owner: nil)
    XCTAssertTrue(editor.writeSelection(to: board, type: .string))
    XCTAssertEqual(board.string(forType: .string), "{date}-{time}")
    editor.display("Copy/")
    XCTAssertTrue(editor.readSelection(from: board, type: .string))
    XCTAssertEqual(editor.template, "Copy/{date}-{time}")
    XCTAssertEqual(editor.string, "Copy/\u{fffc}-\u{fffc}")
  }

  func testMovingWholeTokensAcrossTextPreservesAliasesAndEmoji() {
    let editor = CaptureTemplateTextView(frame: .init(x: 0, y: 0, width: 500, height: 60))
    editor.isRichText = true
    editor.display("{yy}📷-{time}")
    editor.moveToken(at: 4, to: 0)
    XCTAssertEqual(editor.template, "{time}{yy}📷-")
    editor.moveToken(at: 0, to: 5)
    XCTAssertEqual(editor.template, "{yy}📷-{time}")
    editor.moveToken(at: 0, to: 1)
    editor.moveToken(at: 3, to: 0)
    XCTAssertEqual(editor.template, "{yy}📷-{time}")
  }

  func testDraggingAnAttachmentMovesItAsOneUndoableEdit() throws {
    let bounds = NSRect(x: 0, y: 0, width: 500, height: 62)
    let window = NSWindow(contentRect: bounds, styleMask: [.borderless], backing: .buffered, defer: false)
    let editor = CaptureTemplateTextView(frame: bounds)
    editor.isRichText = true
    editor.allowsUndo = true
    window.contentView = editor
    editor.display("{year}report")
    let layout = try XCTUnwrap(editor.layoutManager)
    let container = try XCTUnwrap(editor.textContainer)
    layout.ensureLayout(for: container)
    let rect = layout.boundingRect(forGlyphRange: NSRange(location: 0, length: 1), in: container)
    let origin = editor.textContainerOrigin
    let y = origin.y + rect.midY
    func event(_ type: NSEvent.EventType, x: CGFloat) throws -> NSEvent {
      try XCTUnwrap(NSEvent.mouseEvent(
        with: type, location: editor.convert(NSPoint(x: x, y: y), to: nil), modifierFlags: [],
        timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1
      ))
    }
    editor.mouseDown(with: try event(.leftMouseDown, x: origin.x + rect.midX))
    XCTAssertEqual(editor.selectedRange(), NSRange(location: 0, length: 1))
    editor.mouseDragged(with: try event(.leftMouseDragged, x: 300))
    editor.mouseUp(with: try event(.leftMouseUp, x: 300))
    XCTAssertEqual(editor.template, "report{year}")
    let undo = try XCTUnwrap(editor.undoManager)
    undo.undo()
    XCTAssertEqual(editor.template, "{year}report")
  }

  func testPaletteDropUsesLocationAndIgnoresDropsOutsideTheField() {
    let bounds = NSRect(x: 0, y: 0, width: 500, height: 62)
    let window = NSWindow(contentRect: bounds, styleMask: [.borderless], backing: .buffered, defer: false)
    let scroll = NSScrollView(frame: bounds)
    let editor = CaptureTemplateTextView(frame: bounds)
    editor.isRichText = true
    editor.textContainerInset = .init(width: 6, height: 7)
    scroll.documentView = editor
    window.contentView = scroll
    editor.display("report")
    window.contentView?.layoutSubtreeIfNeeded()
    let target = CaptureTemplateField.Target()
    target.editor = editor
    target.drag(to: CGPoint(x: -30, y: 15), dropping: "{counter}")
    XCTAssertEqual(editor.template, "report")
    target.drag(to: CGPoint(x: 8, y: 15), dropping: "{year}")
    XCTAssertEqual(editor.template, "{year}report")
    target.drag(to: CGPoint(x: 300, y: 15), dropping: "{time}")
    XCTAssertEqual(editor.template, "{year}report{time}")
    XCTAssertEqual(editor.string, "\u{fffc}report\u{fffc}")
  }
}
