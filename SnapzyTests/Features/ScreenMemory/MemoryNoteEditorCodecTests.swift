//
//  MemoryNoteEditorCodecTests.swift
//  SnapzyTests
//
//  Unit tests for bidirectional `MemoryNoteEditorCodec` round-tripping,
//  clipboard serialization, multi-line paste, auto-format, and native
//  `MemoryNoteTextView` Command key-equivalent editing (Cmd+A/C/X/V/Z).
//

import AppKit
import Carbon.HIToolbox
import XCTest
@testable import Snapzy

@MainActor
final class MemoryNoteEditorCodecTests: XCTestCase {
  private let style = MemoryNoteEditorStyle(
    primaryInk: .labelColor,
    mutedInk: .secondaryLabelColor,
    hairlineInk: .separatorColor,
    accentInk: .controlAccentColor,
    isDarkSurface: false
  )

  func testAttributedStringRoundTripPreservesAllBlockKindsAndIDs() {
    let original = MemoryTextDocument(blocks: [
      MemoryTextBlock(kind: .heading, text: "Sprint Notes"),
      MemoryTextBlock(kind: .checklist(isChecked: true), text: "Fix NSTextView editing"),
      MemoryTextBlock(kind: .checklist(isChecked: false), text: "Verify drag selection"),
      MemoryTextBlock(kind: .divider, text: ""),
      MemoryTextBlock(kind: .numbered(index: 1), text: "First step"),
      MemoryTextBlock(kind: .numbered(index: 2), text: "Second step"),
      MemoryTextBlock(kind: .paragraph, text: "86% of 250 ="),
    ])

    let attributed = MemoryNoteEditorCodec.attributedString(from: original, style: style)
    let decoded = MemoryNoteEditorCodec.document(from: attributed, preserving: original)

    XCTAssertEqual(decoded.blocks.count, original.blocks.count)
    for (lhs, rhs) in zip(decoded.blocks, original.blocks) {
      XCTAssertEqual(lhs.id, rhs.id)
      XCTAssertEqual(lhs.kind, rhs.kind)
      XCTAssertEqual(lhs.text, rhs.text)
    }
  }

  func testClipboardSerializationHandlesPartialAndMultiLineSelections() {
    let doc = MemoryTextDocument(blocks: [
      MemoryTextBlock(kind: .heading, text: "Title"),
      MemoryTextBlock(kind: .checklist(isChecked: true), text: "Done task"),
      MemoryTextBlock(kind: .checklist(isChecked: false), text: "Open task"),
      MemoryTextBlock(kind: .divider, text: ""),
      MemoryTextBlock(kind: .numbered(index: 1), text: "Item one"),
    ])

    let attributed = MemoryNoteEditorCodec.attributedString(from: doc, style: style)
    let fullText = attributed.string as NSString

    // Partial selection inside a checklist copies raw substring without markdown prefix.
    let wordRange = fullText.range(of: "Done")
    XCTAssertEqual(
      MemoryNoteEditorCodec.serializedSelection(range: wordRange, in: attributed),
      "Done"
    )

    // Full document selection preserves checklist / divider / numbered structure.
    let allRange = NSRange(location: 0, length: fullText.length)
    XCTAssertEqual(
      MemoryNoteEditorCodec.serializedSelection(range: allRange, in: attributed),
      "Title\n- [x] Done task\n- [ ] Open task\n---\n1. Item one"
    )
  }

  func testMultiLinePasteParsesStructuredBlocks() {
    let pasted = "Shopping\n- [ ] Coffee\n- [x] Milk\n---\n1. Bread"
    let attr = MemoryNoteEditorCodec.attributedStringForPaste(
      plainText: pasted,
      into: .paragraph,
      style: style
    )
    let doc = MemoryNoteEditorCodec.document(from: attr, preserving: .empty)

    XCTAssertEqual(doc.blocks.count, 5)
    XCTAssertEqual(doc.blocks[1].kind, .checklist(isChecked: false))
    XCTAssertEqual(doc.blocks[1].text, "Coffee")
    XCTAssertEqual(doc.blocks[2].kind, .checklist(isChecked: true))
    XCTAssertEqual(doc.blocks[2].text, "Milk")
    XCTAssertEqual(doc.blocks[3].kind, .divider)
    XCTAssertEqual(doc.blocks[4].kind, .numbered(index: 1))
    XCTAssertEqual(doc.blocks[4].text, "Bread")
  }

  func testAutoFormatDetectsChecklistNumberedAndDividerPrefixes() {
    let check = MemoryNoteEditorCodec.detectAutoFormat(for: "[] Call Alex", currentKind: .paragraph)
    XCTAssertEqual(check?.newKind, .checklist(isChecked: false))
    XCTAssertEqual(check?.newText, "Call Alex")
    XCTAssertEqual(check?.removedPrefixLength, 3)

    let num = MemoryNoteEditorCodec.detectAutoFormat(for: "3. Ship", currentKind: .paragraph)
    XCTAssertEqual(num?.newKind, .numbered(index: 3))
    XCTAssertEqual(num?.newText, "Ship")

    let div = MemoryNoteEditorCodec.detectAutoFormat(for: "---", currentKind: .paragraph)
    XCTAssertEqual(div?.newKind, .divider)
    XCTAssertEqual(div?.newText, "")
  }

  func testNativeTextViewHandlesCmdASelectAllCopyCutPasteAndUndoInBorderlessPanel() throws {
    final class TestKeyPanel: NSPanel {
      override var canBecomeKey: Bool { true }
    }

    let previousClipboard = NSPasteboard.general.string(forType: .string)
    defer {
      NSPasteboard.general.clearContents()
      if let previousClipboard {
        NSPasteboard.general.setString(previousClipboard, forType: .string)
      }
    }

    let panel = TestKeyPanel(
      contentRect: NSRect(x: 0, y: 0, width: 320, height: 220),
      styleMask: [.borderless, .nonactivatingPanel],
      backing: .buffered,
      defer: false
    )
    let textView = MemoryNoteTextView(frame: NSRect(x: 0, y: 0, width: 300, height: 200))
    textView.editorStyle = style
    textView.isEditable = true
    textView.isSelectable = true
    textView.allowsUndo = true
    panel.contentView = textView

    let doc = MemoryTextDocument(blocks: [
      MemoryTextBlock(kind: .paragraph, text: "First line"),
      MemoryTextBlock(kind: .checklist(isChecked: false), text: "Second line"),
    ])
    let initial = MemoryNoteEditorCodec.attributedString(from: doc, style: style)
    textView.textStorage?.setAttributedString(initial)

    XCTAssertTrue(panel.makeFirstResponder(textView))
    XCTAssertFalse(textView.mouseDownCanMoveWindow)
    XCTAssertTrue(textView.needsPanelToBecomeKey)

    func keyEvent(_ key: String, code: Int, flags: NSEvent.ModifierFlags = .command) throws -> NSEvent {
      try XCTUnwrap(
        NSEvent.keyEvent(
          with: .keyDown,
          location: .zero,
          modifierFlags: flags,
          timestamp: 0,
          windowNumber: panel.windowNumber,
          context: nil,
          characters: key,
          charactersIgnoringModifiers: key,
          isARepeat: false,
          keyCode: UInt16(code)
        )
      )
    }

    // Cmd+A selects the entire multi-line buffer, not just one line.
    XCTAssertTrue(textView.performKeyEquivalent(with: try keyEvent("a", code: kVK_ANSI_A)))
    XCTAssertEqual(textView.selectedRange(), NSRange(location: 0, length: initial.length))

    // Cmd+C copies structured text cleanly to NSPasteboard.
    XCTAssertTrue(textView.performKeyEquivalent(with: try keyEvent("c", code: kVK_ANSI_C)))
    XCTAssertEqual(NSPasteboard.general.string(forType: .string), "First line\n- [ ] Second line")

    // Cmd+X cuts selection, Cmd+Z restores it, Shift+Cmd+Z redoes cut, Cmd+V pastes back.
    XCTAssertTrue(textView.performKeyEquivalent(with: try keyEvent("x", code: kVK_ANSI_X)))
    XCTAssertEqual(textView.string, "")

    XCTAssertTrue(textView.performKeyEquivalent(with: try keyEvent("z", code: kVK_ANSI_Z)))
    XCTAssertEqual(textView.string, "First line\nSecond line")

    XCTAssertTrue(textView.performKeyEquivalent(with: try keyEvent("z", code: kVK_ANSI_Z, flags: [.command, .shift])))
    XCTAssertEqual(textView.string, "")

    XCTAssertTrue(textView.performKeyEquivalent(with: try keyEvent("v", code: kVK_ANSI_V)))
    let reparsed = MemoryNoteEditorCodec.document(
      from: try XCTUnwrap(textView.textStorage),
      preserving: .empty
    )
    XCTAssertEqual(reparsed.blocks.count, 2)
    XCTAssertEqual(reparsed.blocks[0].text, "First line")
    XCTAssertEqual(reparsed.blocks[1].kind, .checklist(isChecked: false))
    XCTAssertEqual(reparsed.blocks[1].text, "Second line")
  }

  func testOCRPreprocessorPadsTightCropsAndUpscalesTinyStrips() throws {
    let tiny = try XCTUnwrap(TestImageFactory.solidColor(width: 200, height: 40))
    let preparedTiny = MemoryOCRPreprocessor.prepareForOCR(tiny)
    XCTAssertEqual(preparedTiny.width, 200 * 2 + 48)
    XCTAssertEqual(preparedTiny.height, 40 * 2 + 48)

    let singleLine = try XCTUnwrap(TestImageFactory.solidColor(width: 615, height: 74))
    let preparedSingle = MemoryOCRPreprocessor.prepareForOCR(singleLine)
    XCTAssertEqual(preparedSingle.width, 615 + 48)
    XCTAssertEqual(preparedSingle.height, 74 + 48)

    let large = try XCTUnwrap(TestImageFactory.solidColor(width: 800, height: 500))
    let preparedLarge = MemoryOCRPreprocessor.prepareForOCR(large)
    XCTAssertEqual(preparedLarge.width, 800 + 32)
    XCTAssertEqual(preparedLarge.height, 500 + 32)
  }

  func testOCRPreprocessorResolvesSystemAndInputSourceLanguagesOverEnglishAppUI() {
    XCTAssertEqual(
      MemoryOCRPreprocessor.resolvePreferredLanguage(
        appLanguage: "en",
        systemLanguages: ["vi-VN", "en-VN"],
        inputSourceLanguages: ["en"]
      ),
      "vi"
    )
    XCTAssertEqual(
      MemoryOCRPreprocessor.resolvePreferredLanguage(
        appLanguage: "en",
        systemLanguages: ["en-US"],
        inputSourceLanguages: ["vi"]
      ),
      "vi"
    )
    XCTAssertEqual(
      MemoryOCRPreprocessor.resolvePreferredLanguage(
        appLanguage: "en",
        systemLanguages: ["en-US", "ja-JP"],
        inputSourceLanguages: ["en"]
      ),
      "ja"
    )
    XCTAssertEqual(
      MemoryOCRPreprocessor.resolvePreferredLanguage(
        appLanguage: "vi",
        systemLanguages: ["en-US"],
        inputSourceLanguages: ["en"]
      ),
      "vi"
    )
    XCTAssertNil(
      MemoryOCRPreprocessor.resolvePreferredLanguage(
        appLanguage: "en",
        systemLanguages: ["en-US"],
        inputSourceLanguages: ["en"]
      )
    )

    XCTAssertFalse(MemoryOCRPreprocessor.supportsFastFallback(for: "vi"))
    XCTAssertFalse(MemoryOCRPreprocessor.supportsFastFallback(for: "ja"))
    XCTAssertFalse(MemoryOCRPreprocessor.supportsFastFallback(for: "zh-Hans"))
    XCTAssertFalse(MemoryOCRPreprocessor.supportsFastFallback(for: "ru"))
    XCTAssertFalse(MemoryOCRPreprocessor.supportsFastFallback(for: nil))
    XCTAssertTrue(MemoryOCRPreprocessor.supportsFastFallback(for: "en"))
  }

  func testFloatingCardPointerZoneClassifiesTopDragBarSideRimButtonsAndEditorBody() {
    let size = CGSize(width: 320, height: 220)

    // Text card zones
    XCTAssertEqual(
      MemoryCardPointerZone.classify(localPoint: CGPoint(x: 314, y: 6), cardSize: size, isTextCard: true, isImageZoomMode: false),
      .cornerResize
    )
    XCTAssertEqual(
      MemoryCardPointerZone.classify(localPoint: CGPoint(x: 22, y: 200), cardSize: size, isTextCard: true, isImageZoomMode: false),
      .topBarButton
    )
    XCTAssertEqual(
      MemoryCardPointerZone.classify(localPoint: CGPoint(x: 54, y: 200), cardSize: size, isTextCard: true, isImageZoomMode: false),
      .topBarButton
    )
    XCTAssertEqual(
      MemoryCardPointerZone.classify(localPoint: CGPoint(x: 298, y: 200), cardSize: size, isTextCard: true, isImageZoomMode: false),
      .topBarButton
    )
    XCTAssertEqual(
      MemoryCardPointerZone.classify(localPoint: CGPoint(x: 160, y: 200), cardSize: size, isTextCard: true, isImageZoomMode: false),
      .topBarDrag
    )
    XCTAssertEqual(
      MemoryCardPointerZone.classify(localPoint: CGPoint(x: 6, y: 100), cardSize: size, isTextCard: true, isImageZoomMode: false),
      .sideRimDrag
    )
    XCTAssertEqual(
      MemoryCardPointerZone.classify(localPoint: CGPoint(x: 314, y: 100), cardSize: size, isTextCard: true, isImageZoomMode: false),
      .sideRimDrag
    )
    XCTAssertEqual(
      MemoryCardPointerZone.classify(localPoint: CGPoint(x: 160, y: 6), cardSize: size, isTextCard: true, isImageZoomMode: false),
      .sideRimDrag
    )
    XCTAssertEqual(
      MemoryCardPointerZone.classify(localPoint: CGPoint(x: 160, y: 110), cardSize: size, isTextCard: true, isImageZoomMode: false),
      .textEditorBody
    )

    // Image card zones
    XCTAssertEqual(
      MemoryCardPointerZone.classify(localPoint: CGPoint(x: 160, y: 200), cardSize: size, isTextCard: false, isImageZoomMode: false),
      .topBarDrag
    )
    XCTAssertEqual(
      MemoryCardPointerZone.classify(localPoint: CGPoint(x: 160, y: 24), cardSize: size, isTextCard: false, isImageZoomMode: false),
      .bottomActionBar
    )
    XCTAssertEqual(
      MemoryCardPointerZone.classify(localPoint: CGPoint(x: 160, y: 110), cardSize: size, isTextCard: false, isImageZoomMode: false),
      .imageBodyDrag
    )
    XCTAssertEqual(
      MemoryCardPointerZone.classify(localPoint: CGPoint(x: 160, y: 110), cardSize: size, isTextCard: false, isImageZoomMode: true),
      .imageZoomPan
    )
  }

  func testOCRFastFallbackRecognizesRenderedSingleLineText() async throws {
    let cs = CGColorSpace(name: CGColorSpace.sRGB)!
    let w = 615
    let h = 74
    let ctx = try XCTUnwrap(
      CGContext(
        data: nil,
        width: w,
        height: h,
        bitsPerComponent: 8,
        bytesPerRow: 0,
        space: cs,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
      )
    )
    ctx.setFillColor(NSColor.white.cgColor)
    ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
    let attrs: [NSAttributedString.Key: Any] = [
      .font: NSFont.systemFont(ofSize: 28, weight: .regular),
      .foregroundColor: NSColor.black,
    ]
    ("Snapzy Screen Memory 2026" as NSString).draw(at: NSPoint(x: 16, y: 20), withAttributes: attrs)
    NSGraphicsContext.restoreGraphicsState()
    let rawImage = try XCTUnwrap(ctx.makeImage())

    let prepared = MemoryOCRPreprocessor.prepareForOCR(rawImage)
    let text = await MemoryOCRPreprocessor.fastFallbackRecognize(in: prepared)
    let unwrapped = try XCTUnwrap(text)
    XCTAssertTrue(unwrapped.localizedCaseInsensitiveContains("Snapzy"), "Got: \(unwrapped)")
    XCTAssertTrue(unwrapped.contains("2026"), "Got: \(unwrapped)")
  }

  func testDeepLinkResolvesScreenMemorySettingsTab() throws {
    let url = try XCTUnwrap(URL(string: "snapzy://settings/screen-memory"))
    let action = SnapzyDeepLinkAction(url: url)
    XCTAssertEqual(action, .openSettings(.screenMemory))
  }
}
