//
//  MemoryNoteTextView.swift
//  Snapzy
//
//  Minimal native AppKit `NSTextView` editor for floating OCR text cards.
//  Supports drag selection, double/triple-click, IME composition, native
//  Undo/Redo, and Cmd+A/C/X/V/Z/Shift+Cmd+Z inside non-activating panels.
//

import AppKit
import Carbon.HIToolbox
import SwiftUI

struct MemoryNoteEditorStyle: Equatable {
  let primaryInk: NSColor
  let mutedInk: NSColor
  let isDarkSurface: Bool
}

struct MemoryNativeNoteEditor: NSViewRepresentable {
  let text: String
  let style: MemoryNoteEditorStyle
  let isEditable: Bool
  let topContentPadding: CGFloat
  let onTextChange: (String) -> Void

  func makeCoordinator() -> Coordinator {
    Coordinator(parent: self)
  }

  func makeNSView(context: Context) -> NSScrollView {
    let scrollView = NSScrollView()
    scrollView.drawsBackground = false
    scrollView.borderType = .noBorder
    scrollView.hasVerticalScroller = true
    scrollView.hasHorizontalScroller = false
    scrollView.autohidesScrollers = true
    scrollView.scrollerStyle = .overlay

    let textView = MemoryPlainTextView()
    textView.delegate = context.coordinator
    textView.minSize = NSSize(width: 0, height: 0)
    textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
    textView.isVerticallyResizable = true
    textView.isHorizontallyResizable = false
    textView.autoresizingMask = [.width]
    textView.drawsBackground = false
    textView.isRichText = false
    textView.importsGraphics = false
    textView.allowsUndo = true
    textView.usesFindBar = false
    textView.isAutomaticQuoteSubstitutionEnabled = false
    textView.isAutomaticDashSubstitutionEnabled = false
    textView.isAutomaticTextReplacementEnabled = false
    textView.isAutomaticSpellingCorrectionEnabled = false
    textView.smartInsertDeleteEnabled = false
    textView.font = NSFont.systemFont(ofSize: 13.5, weight: .regular)
    textView.textContainer?.widthTracksTextView = true
    textView.textContainer?.lineFragmentPadding = 0
    textView.textContainerInset = NSSize(width: 16, height: topContentPadding)
    textView.placeholderText = L10n.ScreenMemory.editorPlaceholder
    applyStyle(style, to: textView)
    textView.isEditable = isEditable
    textView.isSelectable = isEditable
    textView.string = text

    scrollView.documentView = textView
    context.coordinator.textView = textView
    context.coordinator.lastSyncedText = text
    context.coordinator.lastStyle = style
    return scrollView
  }

  func updateNSView(_: NSScrollView, context: Context) {
    context.coordinator.parent = self
    guard let textView = context.coordinator.textView else { return }

    let insets = NSSize(width: 16, height: topContentPadding)
    if textView.textContainerInset != insets {
      textView.textContainerInset = insets
    }

    if context.coordinator.lastStyle != style {
      applyStyle(style, to: textView)
      context.coordinator.lastStyle = style
      textView.needsDisplay = true
    }

    if textView.isEditable != isEditable {
      textView.isEditable = isEditable
      textView.isSelectable = isEditable
    }

    if text != context.coordinator.lastSyncedText, !textView.hasMarkedText() {
      let selected = textView.selectedRanges
      context.coordinator.isApplyingFromParent = true
      textView.string = text
      context.coordinator.lastSyncedText = text
      textView.selectedRanges = selected.compactMap { value -> NSValue? in
        let range = value.rangeValue
        let maxLength = (text as NSString).length
        guard range.location <= maxLength else { return nil }
        return NSValue(range: NSRange(location: range.location, length: min(range.length, maxLength - range.location)))
      }
      context.coordinator.isApplyingFromParent = false
      textView.needsDisplay = true
    }
  }

  private func applyStyle(_ style: MemoryNoteEditorStyle, to textView: MemoryPlainTextView) {
    textView.textColor = style.primaryInk
    textView.insertionPointColor = style.primaryInk
    textView.mutedInk = style.mutedInk
    textView.selectedTextAttributes = [
      .backgroundColor: NSColor.controlAccentColor.withAlphaComponent(style.isDarkSurface ? 0.36 : 0.26),
    ]
    let paragraph = NSMutableParagraphStyle()
    paragraph.lineSpacing = 3
    textView.defaultParagraphStyle = paragraph
    textView.typingAttributes = [
      .font: NSFont.systemFont(ofSize: 13.5, weight: .regular),
      .foregroundColor: style.primaryInk,
      .paragraphStyle: paragraph,
    ]
  }

  @MainActor
  final class Coordinator: NSObject, NSTextViewDelegate {
    var parent: MemoryNativeNoteEditor
    weak var textView: MemoryPlainTextView?
    var lastSyncedText = ""
    var lastStyle: MemoryNoteEditorStyle?
    var isApplyingFromParent = false

    init(parent: MemoryNativeNoteEditor) {
      self.parent = parent
    }

    func textDidChange(_: Notification) {
      guard !isApplyingFromParent, let textView, !textView.hasMarkedText() else { return }
      let updated = textView.string
      lastSyncedText = updated
      parent.onTextChange(updated)
      textView.needsDisplay = true
    }
  }
}

@MainActor
final class MemoryPlainTextView: NSTextView {
  var placeholderText = ""
  var mutedInk: NSColor = .secondaryLabelColor

  override func acceptsFirstMouse(for _: NSEvent?) -> Bool {
    true
  }

  override func performKeyEquivalent(with event: NSEvent) -> Bool {
    guard event.type == .keyDown, !hasMarkedText() else {
      return super.performKeyEquivalent(with: event)
    }
    let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
    guard modifiers.contains(.command),
          !modifiers.contains(.control),
          !modifiers.contains(.option),
          window?.firstResponder === self else {
      return super.performKeyEquivalent(with: event)
    }

    let isShift = modifiers.contains(.shift)
    switch Int(event.keyCode) {
    case kVK_ANSI_A where !isShift:
      selectAll(nil)
      return true
    case kVK_ANSI_C where !isShift:
      copy(nil)
      return true
    case kVK_ANSI_X where !isShift:
      cut(nil)
      return true
    case kVK_ANSI_V where !isShift:
      pasteAsPlainText(nil)
      return true
    case kVK_ANSI_Z:
      if isShift {
        undoManager?.redo()
      } else {
        undoManager?.undo()
      }
      return true
    default:
      return super.performKeyEquivalent(with: event)
    }
  }

  override func draw(_ dirtyRect: NSRect) {
    super.draw(dirtyRect)
    guard string.isEmpty, !placeholderText.isEmpty else { return }
    let attributes: [NSAttributedString.Key: Any] = [
      .font: font ?? NSFont.systemFont(ofSize: 13.5, weight: .regular),
      .foregroundColor: mutedInk,
    ]
    let origin = NSPoint(x: textContainerInset.width, y: textContainerInset.height)
    (placeholderText as NSString).draw(at: origin, withAttributes: attributes)
  }
}
