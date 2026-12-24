//
//  EditorWindowEscapeBehaviorTests.swift
//  SnapzyTests
//
//  Regression tests for PR #967: Escape must cancel IME marked text without
//  committing it or dropping focus, and the NSPanel default `cancelOperation(_:)`
//  must never close the Annotate or Video Editor panels behind that handling.
//

import AppKit
@testable import Snapzy
import XCTest

@MainActor
final class EditorWindowEscapeBehaviorTests: XCTestCase {

  // MARK: - Panel Escape must not close the editor

  func testVideoEditorEscapeWithoutTextFocusDoesNotClosePanel() throws {
    let spy = WindowCloseSpy()
    let window = VideoEditorWindow(contentRect: NSRect(x: 0, y: 0, width: 500, height: 300))
    window.contentView = NSView(frame: NSRect(x: 0, y: 0, width: 500, height: 300))
    window.delegate = spy
    window.makeKeyAndOrderFront(nil)
    defer { window.close() }

    let down = try makeKeyEvent(type: .keyDown, keyCode: 53, chars: "\u{1B}", windowNumber: window.windowNumber)
    let up = try makeKeyEvent(type: .keyUp, keyCode: 53, chars: "\u{1B}", windowNumber: window.windowNumber)
    window.sendEvent(down)
    window.sendEvent(up)
    window.cancelOperation(nil)

    XCTAssertEqual(spy.shouldCloseCount, 0, "Escape must not reach NSPanel's default performClose")
  }

  func testAnnotateEscapeWithoutClosingHandlerDoesNotClosePanelAndExplicitOnEscapeStillRuns() throws {
    let spy = WindowCloseSpy()
    let window = AnnotateWindow(contentRect: NSRect(x: 0, y: 0, width: 500, height: 300))
    window.contentView = NSView(frame: NSRect(x: 0, y: 0, width: 500, height: 300))
    window.delegate = spy
    window.makeKeyAndOrderFront(nil)
    defer { window.close() }

    var onEscapeCalls = 0
    window.onEscape = {
      onEscapeCalls += 1
      return false
    }

    let down = try makeKeyEvent(type: .keyDown, keyCode: 53, chars: "\u{1B}", windowNumber: window.windowNumber)
    let up = try makeKeyEvent(type: .keyUp, keyCode: 53, chars: "\u{1B}", windowNumber: window.windowNumber)
    window.sendEvent(down)
    window.sendEvent(up)
    XCTAssertEqual(onEscapeCalls, 1)
    XCTAssertEqual(spy.shouldCloseCount, 0, "Declining onEscape must not fall through to NSPanel's performClose")

    window.onEscape = {
      onEscapeCalls += 1
      return true
    }
    window.sendEvent(down)
    window.sendEvent(up)
    XCTAssertEqual(onEscapeCalls, 2)
    XCTAssertEqual(spy.shouldCloseCount, 0)
  }

  // MARK: - IME Escape cancellation

  func testCancelMarkedTextCompositionOnRealTextViewClearsMarkedTextWithoutCommitting() throws {
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 400, height: 200),
      styleMask: [.titled],
      backing: .buffered,
      defer: false
    )
    window.isReleasedWhenClosed = false
    let textView = NSTextView(frame: NSRect(x: 0, y: 0, width: 300, height: 100))
    textView.isEditable = true
    window.contentView = textView
    window.makeKeyAndOrderFront(nil)
    defer { window.close() }

    XCTAssertTrue(window.makeFirstResponder(textView))
    textView.setMarkedText(
      "abc",
      selectedRange: NSRange(location: 3, length: 0),
      replacementRange: NSRange(location: NSNotFound, length: 0)
    )
    XCTAssertTrue(textView.hasMarkedTextComposition)

    XCTAssertTrue(textView.cancelMarkedTextComposition())
    XCTAssertFalse(textView.hasMarkedText())
    XCTAssertEqual(textView.string, "", "Marked characters must be removed, not committed")
    XCTAssertTrue(window.firstResponder === textView)
    XCTAssertFalse(textView.hasMarkedTextComposition)
    XCTAssertFalse(textView.cancelMarkedTextComposition())
  }

  func testAnnotateWindowEscapeCancelsIMEMarkedTextAndKeepsFocus() throws {
    let window = AnnotateWindow(contentRect: NSRect(x: 0, y: 0, width: 500, height: 300))
    let textView = NSTextView(frame: NSRect(x: 0, y: 0, width: 400, height: 200))
    textView.isEditable = true
    window.contentView = textView
    window.makeKeyAndOrderFront(nil)
    defer { window.close() }

    var onEscapeCalls = 0
    window.onEscape = {
      onEscapeCalls += 1
      return false
    }

    XCTAssertTrue(window.makeFirstResponder(textView))
    textView.setMarkedText(
      "abc",
      selectedRange: NSRange(location: 3, length: 0),
      replacementRange: NSRange(location: NSNotFound, length: 0)
    )
    XCTAssertTrue(textView.hasMarkedText())

    let down = try makeKeyEvent(type: .keyDown, keyCode: 53, chars: "\u{1B}", windowNumber: window.windowNumber)
    let up = try makeKeyEvent(type: .keyUp, keyCode: 53, chars: "\u{1B}", windowNumber: window.windowNumber)
    window.sendEvent(down)
    XCTAssertFalse(textView.hasMarkedText(), "Escape must clear marked IME text")
    XCTAssertEqual(textView.string, "", "Escape must remove marked characters without committing them")
    XCTAssertTrue(window.firstResponder === textView, "IME cancellation must keep focus")
    XCTAssertEqual(onEscapeCalls, 0)

    // The matching keyUp is consumed too and must not run any action.
    window.sendEvent(up)
    XCTAssertTrue(window.firstResponder === textView)
    XCTAssertEqual(onEscapeCalls, 0)

    // A later Escape with no marked text follows Annotate's existing explicit path:
    // while text input is active, onEscape is not invoked and the panel stays open.
    window.sendEvent(down)
    window.sendEvent(up)
    XCTAssertEqual(onEscapeCalls, 0)
    XCTAssertTrue(window.firstResponder === textView)
  }

  func testBothEditorPanelsCancelIMEMarkedTextForGenericTextInputClientResponder() throws {
    let annotate = AnnotateWindow(contentRect: NSRect(x: 0, y: 0, width: 500, height: 300))
    let video = VideoEditorWindow(contentRect: NSRect(x: 0, y: 0, width: 500, height: 300))
    annotate.contentView = NSView(frame: NSRect(x: 0, y: 0, width: 500, height: 300))
    video.contentView = NSView(frame: NSRect(x: 0, y: 0, width: 500, height: 300))
    annotate.makeKeyAndOrderFront(nil)
    video.makeKeyAndOrderFront(nil)
    defer {
      annotate.close()
      video.close()
    }

    for window in [annotate, video] as [NSWindow] {
      let responder = GenericMarkedTextClient(markedText: "abc")
      XCTAssertTrue(window.makeFirstResponder(responder))

      let down = try makeKeyEvent(type: .keyDown, keyCode: 53, chars: "\u{1B}", windowNumber: window.windowNumber)
      let up = try makeKeyEvent(type: .keyUp, keyCode: 53, chars: "\u{1B}", windowNumber: window.windowNumber)
      window.sendEvent(down)
      window.sendEvent(up)

      XCTAssertFalse(
        responder.hasMarkedText(),
        "\(type(of: window)) must cancel marked text for generic NSTextInputClient responders"
      )
      XCTAssertEqual(responder.insertions.map(\.text), [""])
      XCTAssertEqual(responder.insertions.first?.replacementRange, NSRange(location: 0, length: 3))
      XCTAssertTrue(
        window.firstResponder === responder,
        "\(type(of: window)) must keep the generic responder focused after cancelling IME"
      )
    }
  }

  // MARK: - Fixtures

  private func makeKeyEvent(
    type: NSEvent.EventType,
    keyCode: UInt16,
    chars: String,
    windowNumber: Int
  ) throws -> NSEvent {
    try XCTUnwrap(
      NSEvent.keyEvent(
        with: type,
        location: .zero,
        modifierFlags: [],
        timestamp: ProcessInfo.processInfo.systemUptime,
        windowNumber: windowNumber,
        context: nil,
        characters: chars,
        charactersIgnoringModifiers: chars,
        isARepeat: false,
        keyCode: keyCode
      )
    )
  }
}

private final class WindowCloseSpy: NSObject, NSWindowDelegate {
  private(set) var shouldCloseCount = 0

  func windowShouldClose(_ sender: NSWindow) -> Bool {
    shouldCloseCount += 1
    return false
  }
}

/// A generic `NSTextInputClient` responder that is not an `NSTextView`.
private final class GenericMarkedTextClient: NSResponder, NSTextInputClient {
  private(set) var markedText: String
  private(set) var insertions: [(text: String, replacementRange: NSRange)] = []

  init(markedText: String) {
    self.markedText = markedText
    super.init()
  }

  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  func insertText(_ string: Any, replacementRange: NSRange) {
    insertions.append((string as? String ?? "", replacementRange))
    markedText = ""
  }

  override func doCommand(by selector: Selector) {}

  func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
    markedText = string as? String ?? ""
  }

  func unmarkText() {
    markedText = ""
  }

  func selectedRange() -> NSRange {
    markedText.isEmpty
      ? NSRange(location: 0, length: 0)
      : NSRange(location: markedText.utf16.count, length: 0)
  }

  func markedRange() -> NSRange {
    markedText.isEmpty
      ? NSRange(location: NSNotFound, length: 0)
      : NSRange(location: 0, length: markedText.utf16.count)
  }

  func hasMarkedText() -> Bool {
    !markedText.isEmpty
  }

  func attributedSubstring(forProposedRange range: NSRange, actualRange: NSRangePointer?) -> NSAttributedString? {
    nil
  }

  func validAttributesForMarkedText() -> [NSAttributedString.Key] {
    []
  }

  func firstRect(forCharacterRange range: NSRange, actualRange: NSRangePointer?) -> NSRect {
    .zero
  }

  func characterIndex(for point: NSPoint) -> Int {
    NSNotFound
  }
}
