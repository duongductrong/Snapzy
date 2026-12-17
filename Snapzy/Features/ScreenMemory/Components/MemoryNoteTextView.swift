//
//  MemoryNoteTextView.swift
//  Snapzy
//
//  Native AppKit `NSTextView` note editor shared by floating Text Memory Cards
//  and Snapzy Notes. Provides full macOS text editing (drag selection across
//  lines, double/triple-click, Cmd+A/C/X/V/Z/Shift+Cmd+Z even in non-activating
//  floating panels, native Undo/Redo, multi-line paste, clickable checklist
//  circles, numbered gutters, wavy dividers, and clickable inline `=` math pills).
//

import AppKit
import Carbon.HIToolbox
import SwiftUI

struct MemoryNativeNoteEditor: NSViewRepresentable {
  let document: MemoryTextDocument
  let style: MemoryNoteEditorStyle
  let isLocked: Bool
  let inlineCalculatorEnabled: Bool
  let topContentPadding: CGFloat
  let reduceMotion: Bool
  let onDocumentChange: (MemoryTextDocument) -> Void
  let onScrollOverflowChanged: ((Bool) -> Void)?

  func makeCoordinator() -> Coordinator {
    Coordinator(parent: self)
  }

  func makeNSView(context: Context) -> MemoryNoteScrollView {
    let scrollView = MemoryNoteScrollView()
    scrollView.drawsBackground = false
    scrollView.borderType = .noBorder
    scrollView.hasVerticalScroller = true
    scrollView.hasHorizontalScroller = false
    scrollView.autohidesScrollers = true
    scrollView.scrollerStyle = .overlay

    let textView = MemoryNoteTextView()
    textView.delegate = context.coordinator
    textView.minSize = NSSize(width: 0, height: 0)
    textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
    textView.isVerticallyResizable = true
    textView.isHorizontallyResizable = false
    textView.autoresizingMask = [.width]
    textView.drawsBackground = false
    textView.isRichText = true
    textView.importsGraphics = false
    textView.allowsUndo = true
    textView.usesFindBar = false
    textView.isAutomaticQuoteSubstitutionEnabled = false
    textView.isAutomaticDashSubstitutionEnabled = false
    textView.isAutomaticTextReplacementEnabled = false
    textView.isAutomaticLinkDetectionEnabled = false
    textView.isAutomaticSpellingCorrectionEnabled = false
    textView.smartInsertDeleteEnabled = false
    textView.textContainer?.widthTracksTextView = true
    textView.textContainer?.lineFragmentPadding = 0
    textView.textContainerInset = NSSize(width: 18, height: topContentPadding)
    textView.editorStyle = style
    textView.inlineCalculatorEnabled = inlineCalculatorEnabled
    textView.reduceMotion = reduceMotion
    textView.isLocked = isLocked
    textView.placeholderText = L10n.ScreenMemory.editorPlaceholder
    textView.onStructuralMutation = { [weak coordinator = context.coordinator] in
      coordinator?.emitCurrentDocument()
    }

    scrollView.documentView = textView
    scrollView.onOverflowChanged = { [weak coordinator = context.coordinator] overflow in
      coordinator?.reportOverflow(overflow)
    }

    context.coordinator.scrollView = scrollView
    context.coordinator.textView = textView
    context.coordinator.applyDocumentFromParent(document, style: style, force: true)
    return scrollView
  }

  func updateNSView(_ scrollView: MemoryNoteScrollView, context: Context) {
    context.coordinator.parent = self
    guard let textView = context.coordinator.textView else { return }

    let insets = NSSize(width: 18, height: topContentPadding)
    if textView.textContainerInset != insets {
      textView.textContainerInset = insets
    }

    let styleChanged = context.coordinator.styleDiffers(from: style)
    textView.editorStyle = style
    textView.inlineCalculatorEnabled = inlineCalculatorEnabled
    textView.reduceMotion = reduceMotion
    textView.isLocked = isLocked
    textView.isEditable = !isLocked
    textView.isSelectable = !isLocked
    textView.insertionPointColor = style.primaryInk
    textView.selectedTextAttributes = [
      .backgroundColor: style.isDarkSurface
        ? NSColor.controlAccentColor.withAlphaComponent(0.36)
        : NSColor.controlAccentColor.withAlphaComponent(0.26),
    ]

    if styleChanged && !textView.hasMarkedText() {
      context.coordinator.restyleInPlace(with: style)
    }

    if document != context.coordinator.lastSyncedDocument && !textView.hasMarkedText() {
      context.coordinator.applyDocumentFromParent(document, style: style, force: false)
    } else if styleChanged || textView.needsInlineRecalcDisplay {
      textView.needsInlineRecalcDisplay = false
      textView.needsDisplay = true
    }

    scrollView.refreshOverflowState()
  }

  @MainActor
  final class Coordinator: NSObject, NSTextViewDelegate {
    var parent: MemoryNativeNoteEditor
    weak var scrollView: MemoryNoteScrollView?
    weak var textView: MemoryNoteTextView?

    var lastSyncedDocument: MemoryTextDocument
    private var lastStyleSignature: String = ""
    private var isApplyingFromParent = false
    private var lastReportedOverflow: Bool?

    init(parent: MemoryNativeNoteEditor) {
      self.parent = parent
      self.lastSyncedDocument = parent.document
      super.init()
    }

    // Explicit and nonisolated: see #668.
    nonisolated deinit {}

    func styleDiffers(from style: MemoryNoteEditorStyle) -> Bool {
      let sig = styleSignature(style)
      return sig != lastStyleSignature
    }

    private func styleSignature(_ style: MemoryNoteEditorStyle) -> String {
      let p = style.primaryInk.usingColorSpace(.sRGB) ?? style.primaryInk
      let m = style.mutedInk.usingColorSpace(.sRGB) ?? style.mutedInk
      return "\(p.redComponent),\(p.greenComponent),\(p.blueComponent),\(p.alphaComponent)|\(m.redComponent),\(m.alphaComponent)|\(style.isDarkSurface)"
    }

    func applyDocumentFromParent(
      _ document: MemoryTextDocument,
      style: MemoryNoteEditorStyle,
      force: Bool
    ) {
      guard let textView, let storage = textView.textStorage else { return }
      lastStyleSignature = styleSignature(style)
      lastSyncedDocument = document

      let previousSelection = textView.selectedRange()
      let built = MemoryNoteEditorCodec.attributedString(from: document, style: style)

      if !force && storage.isEqual(to: built) {
        return
      }

      isApplyingFromParent = true
      defer { isApplyingFromParent = false }

      storage.beginEditing()
      storage.setAttributedString(built)
      storage.endEditing()

      let lastKind = document.blocks.last?.kind ?? .paragraph
      textView.trailingEmptyParagraphKind = lastKind
      textView.typingAttributes = MemoryNoteEditorCodec.attributes(for: lastKind, style: style)
      textView.insertionPointColor = style.primaryInk
      textView.selectedTextAttributes = [
        .backgroundColor: style.isDarkSurface
          ? NSColor.controlAccentColor.withAlphaComponent(0.36)
          : NSColor.controlAccentColor.withAlphaComponent(0.26),
      ]

      let maxLoc = storage.length
      let clampedLoc = min(previousSelection.location, maxLoc)
      let clampedLen = min(previousSelection.length, maxLoc - clampedLoc)
      textView.setSelectedRange(NSRange(location: clampedLoc, length: clampedLen))
      textView.needsDisplay = true
      scrollView?.refreshOverflowState()
    }

    func restyleInPlace(with style: MemoryNoteEditorStyle) {
      guard let textView, let storage = textView.textStorage else { return }
      lastStyleSignature = styleSignature(style)
      let selection = textView.selectedRange()
      let slices = MemoryNoteEditorCodec.paragraphs(
        in: storage,
        trailingEmptyKind: textView.trailingEmptyParagraphKind
      )

      isApplyingFromParent = true
      defer { isApplyingFromParent = false }

      storage.beginEditing()
      for slice in slices where slice.fullRange.length > 0 {
        let attrs = MemoryNoteEditorCodec.attributes(
          for: slice.kind,
          blockID: slice.blockID,
          style: style
        )
        storage.setAttributes(attrs, range: slice.fullRange)
      }
      storage.endEditing()

      textView.syncTypingAttributesForSelection()
      textView.setSelectedRange(selection)
      textView.needsDisplay = true
    }

    func textDidChange(_ notification: Notification) {
      guard !isApplyingFromParent, let textView else { return }
      // Never rewrite attributes or sync mid-composition during Vietnamese Telex / CJK IME input.
      if textView.hasMarkedText() {
        textView.needsDisplay = true
        return
      }
      if textView.textStorage?.length == 0 {
        textView.trailingEmptyParagraphKind = .paragraph
      }
      textView.applyAutoFormatOnActiveParagraphIfNeeded()
      textView.syncTypingAttributesForSelection()
      textView.needsDisplay = true
      emitCurrentDocument()
      scrollView?.refreshOverflowState()
    }

    func textViewDidChangeSelection(_ notification: Notification) {
      guard !isApplyingFromParent, let textView else { return }
      textView.syncTypingAttributesForSelection()
    }

    func emitCurrentDocument() {
      guard !isApplyingFromParent, let textView, let storage = textView.textStorage else { return }
      let decoded = MemoryNoteEditorCodec.document(
        from: storage,
        trailingEmptyKind: textView.trailingEmptyParagraphKind,
        preserving: lastSyncedDocument
      )
      guard decoded != lastSyncedDocument else { return }
      lastSyncedDocument = decoded
      parent.onDocumentChange(decoded)
    }

    func reportOverflow(_ overflow: Bool) {
      guard lastReportedOverflow != overflow else { return }
      lastReportedOverflow = overflow
      parent.onScrollOverflowChanged?(overflow)
    }
  }
}

// MARK: - Drag-Safe NSScrollView & NSClipView

@MainActor
final class MemoryNoteScrollView: NSScrollView {
  var onOverflowChanged: ((Bool) -> Void)?

  override init(frame frameRect: NSRect) {
    super.init(frame: frameRect)
    contentView = MemoryNoteClipView()
    contentView.drawsBackground = false
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  // Explicit and nonisolated: see #668.
  nonisolated deinit {}

  override var mouseDownCanMoveWindow: Bool { false }

  override func layout() {
    super.layout()
    refreshOverflowState()
  }

  func refreshOverflowState() {
    guard let docView = documentView else { return }
    let overflow = docView.bounds.height > contentView.bounds.height + 6
    onOverflowChanged?(overflow)
  }
}

@MainActor
private final class MemoryNoteClipView: NSClipView {
  // Explicit and nonisolated: see #668.
  nonisolated deinit {}

  override var mouseDownCanMoveWindow: Bool { false }
}

// MARK: - Native AppKit NSTextView for Screen Memory & Snapzy Notes

@MainActor
final class MemoryNoteTextView: NSTextView {
  var editorStyle = MemoryNoteEditorStyle(
    primaryInk: .labelColor,
    mutedInk: .secondaryLabelColor,
    hairlineInk: .separatorColor,
    accentInk: .controlAccentColor,
    isDarkSurface: true
  )
  var inlineCalculatorEnabled: Bool = true {
    didSet {
      if oldValue != inlineCalculatorEnabled {
        needsInlineRecalcDisplay = true
        needsDisplay = true
      }
    }
  }
  var reduceMotion: Bool = false
  var isLocked: Bool = false
  var placeholderText: String = ""
  var trailingEmptyParagraphKind: MemoryTextBlock.Kind = .paragraph
  var needsInlineRecalcDisplay: Bool = false
  var onStructuralMutation: (() -> Void)?

  private struct CheckboxHitTarget {
    let paragraphRange: NSRange
    let isChecked: Bool
    let blockID: UUID?
    let rect: NSRect
  }

  private struct CalcPillHitTarget {
    let contentRange: NSRange
    let match: MemoryCalculationMatch
    let rect: NSRect
  }

  private var checkboxTargets: [CheckboxHitTarget] = []
  private var calcPillTargets: [CalcPillHitTarget] = []
  private var hoverTrackingArea: NSTrackingArea?

  // Explicit and nonisolated: see #668.
  nonisolated deinit {}

  override var mouseDownCanMoveWindow: Bool { false }
  override var needsPanelToBecomeKey: Bool { true }
  override var acceptsFirstResponder: Bool { !isLocked }

  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    if let hoverTrackingArea {
      removeTrackingArea(hoverTrackingArea)
    }
    let area = NSTrackingArea(
      rect: .zero,
      options: [.activeInActiveApp, .activeAlways, .mouseMoved, .mouseEnteredAndExited, .inVisibleRect],
      owner: self,
      userInfo: nil
    )
    addTrackingArea(area)
    hoverTrackingArea = area
  }

  // MARK: - Direct Standard macOS Key Equivalents (Works Even in Non-Activating Panels)

  override func performKeyEquivalent(with event: NSEvent) -> Bool {
    guard !isLocked, window?.firstResponder === self else {
      return super.performKeyEquivalent(with: event)
    }

    let modifiers = event.modifierFlags.intersection([.command, .shift, .option, .control])
    let key = event.charactersIgnoringModifiers?.lowercased()
    let code = Int(event.keyCode)

    if modifiers == .command {
      if key == "a" || code == kVK_ANSI_A {
        selectAll(nil)
        return true
      }
      if key == "c" || code == kVK_ANSI_C {
        copy(nil)
        return true
      }
      if key == "x" || code == kVK_ANSI_X {
        cut(nil)
        return true
      }
      if key == "v" || code == kVK_ANSI_V {
        paste(nil)
        return true
      }
      if key == "z" || code == kVK_ANSI_Z {
        undoManager?.undo()
        return true
      }
      if key == "l" || code == kVK_ANSI_L {
        toggleChecklistOnSelectedParagraphs()
        return true
      }
    }

    if modifiers == [.command, .shift], (key == "z" || code == kVK_ANSI_Z) {
      undoManager?.redo()
      return true
    }

    if modifiers == [.command, .shift, .option], (key == "v" || code == kVK_ANSI_V) {
      pasteAsPlainText(nil)
      return true
    }

    return super.performKeyEquivalent(with: event)
  }

  // MARK: - Clean Clipboard Copy & Paste

  override func copy(_ sender: Any?) {
    guard let storage = textStorage else {
      super.copy(sender)
      return
    }
    let range = selectedRange()
    guard range.length > 0 else { return }
    let text = MemoryNoteEditorCodec.serializedSelection(
      range: range,
      in: storage,
      trailingEmptyKind: trailingEmptyParagraphKind
    )
    let pasteboard = NSPasteboard.general
    pasteboard.clearContents()
    pasteboard.setString(text, forType: .string)
  }

  override func cut(_ sender: Any?) {
    guard !isLocked else { return }
    let range = selectedRange()
    guard range.length > 0 else { return }
    copy(sender)
    if shouldChangeText(in: range, replacementString: "") {
      textStorage?.replaceCharacters(in: range, with: "")
      didChangeText()
    }
  }

  override func paste(_ sender: Any?) {
    pasteStructuredPlainText()
  }

  override func pasteAsPlainText(_ sender: Any?) {
    pasteStructuredPlainText()
  }

  private func pasteStructuredPlainText() {
    guard !isLocked,
          let storage = textStorage,
          let raw = NSPasteboard.general.string(forType: .string),
          !raw.isEmpty else {
      return
    }

    let replaceRange = selectedRange()
    let currentKind = activeParagraphSlice()?.kind ?? .paragraph
    let styled = MemoryNoteEditorCodec.attributedStringForPaste(
      plainText: raw,
      into: currentKind,
      style: editorStyle
    )

    if shouldChangeText(in: replaceRange, replacementString: styled.string) {
      storage.beginEditing()
      storage.replaceCharacters(in: replaceRange, with: styled)
      storage.endEditing()
      let newCaret = min(replaceRange.location + styled.length, storage.length)
      setSelectedRange(NSRange(location: newCaret, length: 0))
      didChangeText()
    }
  }

  // MARK: - Natural Return, Backspace, and Tab-to-Commit Calculator

  override func insertNewline(_ sender: Any?) {
    guard !isLocked, let storage = textStorage else {
      super.insertNewline(sender)
      return
    }

    let sel = selectedRange()
    guard sel.length == 0, let slice = activeParagraphSlice() else {
      super.insertNewline(sender)
      return
    }

    // Pressing Return on an empty checklist or numbered line reverts it cleanly to a plain paragraph.
    if slice.text.trimmingCharacters(in: .whitespaces).isEmpty {
      switch slice.kind {
      case .checklist, .numbered:
        setParagraphKind(.paragraph, for: slice)
        return
      default:
        break
      }
    }

    // Continue checklist / numbered list on the new line, or fall back to paragraph after a heading/divider.
    let nextKind: MemoryTextBlock.Kind
    switch slice.kind {
    case .checklist:
      nextKind = .checklist(isChecked: false)
    case .numbered(let n):
      nextKind = .numbered(index: n + 1)
    case .heading, .paragraph, .divider:
      nextKind = .paragraph
    }

    let isAtEndOfDocument = sel.location == storage.length
    let newlineAttrs = MemoryNoteEditorCodec.attributes(
      for: slice.kind,
      blockID: slice.blockID,
      style: editorStyle
    )
    let inserted = NSAttributedString(string: "\n", attributes: newlineAttrs)

    if shouldChangeText(in: sel, replacementString: "\n") {
      storage.beginEditing()
      storage.replaceCharacters(in: sel, with: inserted)
      // If splitting mid-paragraph, style the split trailing half with `nextKind`.
      let afterNL = sel.location + 1
      let lineEndAfterSplit = (storage.string as NSString).lineRange(
        for: NSRange(location: min(afterNL, storage.length), length: 0)
      )
      if lineEndAfterSplit.length > 0 && afterNL < storage.length {
        let nextAttrs = MemoryNoteEditorCodec.attributes(for: nextKind, blockID: UUID(), style: editorStyle)
        storage.setAttributes(nextAttrs, range: NSRange(location: afterNL, length: lineEndAfterSplit.location + lineEndAfterSplit.length - afterNL))
      }
      storage.endEditing()

      if isAtEndOfDocument {
        trailingEmptyParagraphKind = nextKind
      }
      typingAttributes = MemoryNoteEditorCodec.attributes(for: nextKind, blockID: UUID(), style: editorStyle)
      setSelectedRange(NSRange(location: afterNL, length: 0))
      didChangeText()
    }
  }

  override func deleteBackward(_ sender: Any?) {
    guard !isLocked else { return }
    let sel = selectedRange()
    if sel.length == 0,
       let slice = activeParagraphSlice(),
       sel.location == slice.contentRange.location {
      switch slice.kind {
      case .checklist, .numbered:
        setParagraphKind(.paragraph, for: slice)
        return
      case .divider:
        setParagraphKind(.paragraph, for: slice)
        return
      default:
        break
      }
    }
    super.deleteBackward(sender)
  }

  override func insertTab(_ sender: Any?) {
    guard !isLocked, inlineCalculatorEnabled, let slice = activeParagraphSlice() else {
      super.insertTab(sender)
      return
    }
    if let match = MemoryInlineCalculator.evaluateLine(slice.text) {
      commitInlineCalculation(match: match, contentRange: slice.contentRange)
      return
    }
    super.insertTab(sender)
  }

  // MARK: - Mouse Interaction (Immediate Key Focus + Checkbox / Calc Click + Native Drag Selection)

  override func mouseDown(with event: NSEvent) {
    guard !isLocked else { return }

    // Ensure floating borderless non-activating panels become key immediately on click.
    if let win = window {
      if !win.isKeyWindow {
        win.makeKey()
      }
      if win.firstResponder !== self {
        win.makeFirstResponder(self)
      }
    }

    let point = convert(event.locationInWindow, from: nil)

    // 1. Click on a checklist circle in the leading gutter toggles checked state without starting drag.
    if let target = checkboxTargets.first(where: { $0.rect.insetBy(dx: -4, dy: -4).contains(point) }) {
      toggleCheckbox(target)
      return
    }

    // 2. Click on an inline calculator result pill commits the evaluated value into the note.
    if let target = calcPillTargets.first(where: { $0.rect.insetBy(dx: -3, dy: -3).contains(point) }) {
      commitInlineCalculation(match: target.match, contentRange: target.contentRange)
      return
    }

    // 3. Everywhere else: pure native AppKit drag-selection, double-click word, triple-click paragraph.
    super.mouseDown(with: event)
  }

  override func mouseMoved(with event: NSEvent) {
    let local = event.locationInWindow
    if let panel = window as? NSPanel {
      let size = panel.frame.size
      if local.y >= size.height - 38
        || local.x <= 12
        || local.x >= size.width - 12
        || local.y <= 12 {
        NSCursor.arrow.set()
        if toolTip != nil { toolTip = nil }
        return
      }
    }

    let point = convert(local, from: nil)
    let overCheckbox = checkboxTargets.contains { $0.rect.insetBy(dx: -4, dy: -4).contains(point) }
    let overCalc = calcPillTargets.contains { $0.rect.insetBy(dx: -3, dy: -3).contains(point) }
    if overCheckbox || overCalc {
      NSCursor.pointingHand.set()
    } else {
      NSCursor.iBeam.set()
    }
    let nextTooltip = overCalc ? L10n.ScreenMemory.calcInsertHint : nil
    if toolTip != nextTooltip {
      toolTip = nextTooltip
    }
  }

  override func mouseExited(with event: NSEvent) {
    super.mouseExited(with: event)
    NSCursor.arrow.set()
    if toolTip != nil {
      toolTip = nil
    }
  }

  // MARK: - Paragraph Helpers

  private func activeParagraphSlice() -> MemoryNoteEditorCodec.ParagraphSlice? {
    guard let storage = textStorage else { return nil }
    let selLoc = min(selectedRange().location, storage.length)
    let slices = MemoryNoteEditorCodec.paragraphs(
      in: storage,
      trailingEmptyKind: trailingEmptyParagraphKind
    )
    return slices.first { slice in
      selLoc >= slice.fullRange.location
        && selLoc <= slice.contentRange.location + slice.contentRange.length
    } ?? slices.last
  }

  func syncTypingAttributesForSelection() {
    guard let storage = textStorage else { return }
    let sel = selectedRange()
    if sel.location == storage.length,
       storage.length > 0,
       (storage.string as NSString).character(at: storage.length - 1) == 0x0A {
      typingAttributes = MemoryNoteEditorCodec.attributes(
        for: trailingEmptyParagraphKind,
        style: editorStyle
      )
      return
    }
    let kind = activeParagraphSlice()?.kind ?? .paragraph
    typingAttributes = MemoryNoteEditorCodec.attributes(for: kind, style: editorStyle)
  }

  func applyAutoFormatOnActiveParagraphIfNeeded() {
    guard !hasMarkedText(), let storage = textStorage, let slice = activeParagraphSlice() else { return }
    guard let rewrite = MemoryNoteEditorCodec.detectAutoFormat(for: slice.text, currentKind: slice.kind) else {
      return
    }

    let currentCaret = selectedRange().location
    let newCaret = max(slice.contentRange.location, currentCaret - rewrite.removedPrefixLength)
    let attrs = MemoryNoteEditorCodec.attributes(
      for: rewrite.newKind,
      blockID: slice.blockID ?? UUID(),
      style: editorStyle
    )

    storage.beginEditing()
    storage.replaceCharacters(in: slice.contentRange, with: rewrite.newText)
    let updatedFullLen = rewrite.newText.utf16.count + (slice.fullRange.length > slice.contentRange.length ? 1 : 0)
    if updatedFullLen > 0 {
      storage.setAttributes(attrs, range: NSRange(location: slice.contentRange.location, length: updatedFullLen))
    } else {
      trailingEmptyParagraphKind = rewrite.newKind
    }
    storage.endEditing()

    typingAttributes = attrs
    setSelectedRange(NSRange(location: min(newCaret, storage.length), length: 0))
  }

  private func setParagraphKind(_ newKind: MemoryTextBlock.Kind, for slice: MemoryNoteEditorCodec.ParagraphSlice) {
    guard let storage = textStorage else { return }
    let attrs = MemoryNoteEditorCodec.attributes(
      for: newKind,
      blockID: slice.blockID ?? UUID(),
      style: editorStyle
    )

    if slice.fullRange.length == 0 {
      trailingEmptyParagraphKind = newKind
      typingAttributes = attrs
      needsDisplay = true
      onStructuralMutation?()
      return
    }

    let sel = selectedRange()
    storage.beginEditing()
    storage.setAttributes(attrs, range: slice.fullRange)
    storage.endEditing()
    typingAttributes = attrs
    setSelectedRange(sel)
    needsDisplay = true
    onStructuralMutation?()
  }

  private func toggleCheckbox(_ target: CheckboxHitTarget) {
    guard let storage = textStorage else { return }
    let nextKind: MemoryTextBlock.Kind = .checklist(isChecked: !target.isChecked)
    let attrs = MemoryNoteEditorCodec.attributes(
      for: nextKind,
      blockID: target.blockID ?? UUID(),
      style: editorStyle
    )

    let sel = selectedRange()
    if target.paragraphRange.length == 0 {
      trailingEmptyParagraphKind = nextKind
    } else if target.paragraphRange.location + target.paragraphRange.length <= storage.length {
      storage.beginEditing()
      storage.setAttributes(attrs, range: target.paragraphRange)
      storage.endEditing()
    }
    setSelectedRange(sel)
    syncTypingAttributesForSelection()
    MemorySound.checkToggle.play(reduceMotion: reduceMotion)
    needsDisplay = true
    onStructuralMutation?()
  }

  private func toggleChecklistOnSelectedParagraphs() {
    guard let storage = textStorage else { return }
    let sel = selectedRange()
    let slices = MemoryNoteEditorCodec.paragraphs(
      in: storage,
      trailingEmptyKind: trailingEmptyParagraphKind
    )
    let covered = slices.filter { slice in
      let end = slice.contentRange.location + slice.contentRange.length
      if sel.length == 0 {
        return sel.location >= slice.fullRange.location && sel.location <= end
      }
      return slice.fullRange.location <= sel.location + sel.length && end >= sel.location
    }
    guard !covered.isEmpty else { return }

    let allChecklist = covered.allSatisfy {
      if case .checklist = $0.kind { return true }
      return false
    }

    storage.beginEditing()
    for slice in covered where slice.kind != .divider {
      let nextKind: MemoryTextBlock.Kind = allChecklist ? .paragraph : .checklist(isChecked: false)
      let attrs = MemoryNoteEditorCodec.attributes(
        for: nextKind,
        blockID: slice.blockID ?? UUID(),
        style: editorStyle
      )
      if slice.fullRange.length == 0 {
        trailingEmptyParagraphKind = nextKind
      } else {
        storage.setAttributes(attrs, range: slice.fullRange)
      }
    }
    storage.endEditing()
    syncTypingAttributesForSelection()
    needsDisplay = true
    onStructuralMutation?()
  }

  private func commitInlineCalculation(match: MemoryCalculationMatch, contentRange: NSRange) {
    guard let storage = textStorage else { return }
    let insertLoc = min(contentRange.location + contentRange.length, storage.length)
    let lineText = (storage.string as NSString).substring(with: contentRange)
    let prefix = lineText.hasSuffix(" ") ? "" : " "
    let insertion = "\(prefix)\(match.formattedResult)"
    let replaceRange = NSRange(location: insertLoc, length: 0)

    if shouldChangeText(in: replaceRange, replacementString: insertion) {
      let attrs = insertLoc > 0
        ? storage.attributes(at: insertLoc - 1, effectiveRange: nil)
        : typingAttributes
      storage.beginEditing()
      storage.replaceCharacters(in: replaceRange, with: NSAttributedString(string: insertion, attributes: attrs))
      storage.endEditing()
      setSelectedRange(NSRange(location: insertLoc + insertion.utf16.count, length: 0))
      MemorySound.checkToggle.play(reduceMotion: reduceMotion)
      didChangeText()
    }
  }

  // MARK: - Custom Gutter Drawing (Checklists, Numbers, Wavy Dividers, Inline Math Pills, Placeholder)

  override func draw(_ dirtyRect: NSRect) {
    super.draw(dirtyRect)
    drawNoteDecorations(in: dirtyRect)
  }

  private func drawNoteDecorations(in dirtyRect: NSRect) {
    guard let layoutManager, let textContainer, let storage = textStorage else { return }
    let origin = textContainerOrigin

    // Draw subtle placeholder when document is empty.
    if storage.length == 0 && !isLocked && !placeholderText.isEmpty {
      let attrs: [NSAttributedString.Key: Any] = [
        .font: MemoryNoteEditorStyle.bodyFont,
        .foregroundColor: editorStyle.mutedInk.withAlphaComponent(0.65),
      ]
      let placeholderRect = NSRect(
        x: origin.x,
        y: origin.y,
        width: max(bounds.width - origin.x * 2, 40),
        height: 22
      )
      (placeholderText as NSString).draw(in: placeholderRect, withAttributes: attrs)
    }

    checkboxTargets.removeAll(keepingCapacity: true)
    calcPillTargets.removeAll(keepingCapacity: true)

    let slices = MemoryNoteEditorCodec.paragraphs(
      in: storage,
      trailingEmptyKind: trailingEmptyParagraphKind
    )
    let glyphCount = layoutManager.numberOfGlyphs

    for slice in slices {
      let lineRect = firstLineRect(
        for: slice,
        glyphCount: glyphCount,
        layoutManager: layoutManager,
        origin: origin
      )
      guard !lineRect.isNull else { continue }

      switch slice.kind {
      case .checklist(let isChecked):
        let circleSize: CGFloat = 16
        let circleRect = NSRect(
          x: origin.x + 1,
          y: round(lineRect.minY + (lineRect.height - circleSize) * 0.5),
          width: circleSize,
          height: circleSize
        )
        checkboxTargets.append(
          CheckboxHitTarget(
            paragraphRange: slice.fullRange,
            isChecked: isChecked,
            blockID: slice.blockID,
            rect: circleRect
          )
        )
        if dirtyRect.intersects(circleRect.insetBy(dx: -4, dy: -4)) {
          drawCheckbox(in: circleRect, isChecked: isChecked)
        }

      case .numbered(let number):
        let label = "\(number)." as NSString
        let labelRect = NSRect(
          x: origin.x,
          y: lineRect.minY,
          width: MemoryNoteEditorStyle.leadingGutterIndent - 5,
          height: lineRect.height
        )
        if dirtyRect.intersects(labelRect.insetBy(dx: -2, dy: -2)) {
          let style = NSMutableParagraphStyle()
          style.alignment = .right
          label.draw(
            in: labelRect,
            withAttributes: [
              .font: MemoryNoteEditorStyle.numberFont,
              .foregroundColor: editorStyle.mutedInk,
              .paragraphStyle: style,
            ]
          )
        }

      case .divider:
        let waveRect = NSRect(
          x: origin.x,
          y: lineRect.minY + lineRect.height * 0.5 - 4,
          width: max(bounds.width - origin.x * 2, 24),
          height: 8
        )
        if dirtyRect.intersects(waveRect.insetBy(dx: -2, dy: -4)) {
          drawWavyDivider(in: waveRect)
        }

      case .heading, .paragraph:
        break
      }

      // Live inline calculator result pill right after expressions ending with "=".
      if inlineCalculatorEnabled,
         !isLocked,
         slice.kind != .divider,
         slice.contentRange.length > 0,
         glyphCount > 0,
         let match = MemoryInlineCalculator.evaluateLine(slice.text) {
        let endGlyphIndex = layoutManager.glyphIndexForCharacter(
          at: slice.contentRange.location + slice.contentRange.length - 1
        )
        guard endGlyphIndex < glyphCount else { continue }
        let lastCharRect = layoutManager.boundingRect(
          forGlyphRange: NSRange(location: endGlyphIndex, length: 1),
          in: textContainer
        )
        let pillFont = NSFont.monospacedDigitSystemFont(ofSize: 11.5, weight: .semibold)
        let label = match.formattedResult as NSString
        let textSize = label.size(withAttributes: [.font: pillFont])
        let pillWidth = ceil(textSize.width) + 14
        let pillHeight: CGFloat = 19
        let pillX = min(
          origin.x + lastCharRect.maxX + 7,
          max(origin.x, bounds.width - origin.x - pillWidth)
        )
        let pillY = round(origin.y + lastCharRect.minY + (lastCharRect.height - pillHeight) * 0.5)
        let pillRect = NSRect(x: pillX, y: pillY, width: pillWidth, height: pillHeight)

        calcPillTargets.append(
          CalcPillHitTarget(contentRange: slice.contentRange, match: match, rect: pillRect)
        )

        if dirtyRect.intersects(pillRect.insetBy(dx: -4, dy: -4)) {
          drawCalcPill(label: label, font: pillFont, in: pillRect)
        }
      }
    }
  }

  private func firstLineRect(
    for slice: MemoryNoteEditorCodec.ParagraphSlice,
    glyphCount: Int,
    layoutManager: NSLayoutManager,
    origin: NSPoint
  ) -> NSRect {
    if slice.fullRange.length == 0 {
      let extra = layoutManager.extraLineFragmentRect
      if extra.height > 0 {
        return extra.offsetBy(dx: origin.x, dy: origin.y)
      }
      return NSRect(x: origin.x, y: origin.y, width: max(bounds.width - origin.x * 2, 40), height: 18)
    }

    let glyphIndex = layoutManager.glyphIndexForCharacter(at: slice.fullRange.location)
    guard glyphIndex < glyphCount else { return .null }
    let used = layoutManager.lineFragmentUsedRect(forGlyphAt: glyphIndex, effectiveRange: nil)
    return used.offsetBy(dx: origin.x, dy: origin.y)
  }

  private func drawCheckbox(in rect: NSRect, isChecked: Bool) {
    let circlePath = NSBezierPath(ovalIn: rect)
    if isChecked {
      NSColor(red: 0.14, green: 0.72, blue: 0.42, alpha: 1.0).setFill()
      circlePath.fill()

      let check = NSBezierPath()
      check.move(to: NSPoint(x: rect.minX + rect.width * 0.28, y: rect.minY + rect.height * 0.52))
      check.line(to: NSPoint(x: rect.minX + rect.width * 0.45, y: rect.minY + rect.height * 0.69))
      check.line(to: NSPoint(x: rect.minX + rect.width * 0.74, y: rect.minY + rect.height * 0.34))
      check.lineWidth = 1.8
      check.lineCapStyle = .round
      check.lineJoinStyle = .round
      NSColor.white.setStroke()
      check.stroke()
    } else {
      let strokeRect = rect.insetBy(dx: 0.75, dy: 0.75)
      let ring = NSBezierPath(ovalIn: strokeRect)
      ring.lineWidth = 1.4
      editorStyle.mutedInk.withAlphaComponent(0.75).setStroke()
      ring.stroke()
    }
  }

  private func drawWavyDivider(in rect: NSRect) {
    let path = NSBezierPath()
    let midY = rect.midY
    let amplitude = min(2.2, rect.height * 0.35)
    let wavelength: CGFloat = 14
    let step: CGFloat = 2

    path.move(to: NSPoint(x: rect.minX, y: midY))
    var x = rect.minX
    while x <= rect.maxX {
      let angle = ((x - rect.minX) / wavelength) * (.pi * 2)
      let y = midY + sin(angle) * amplitude
      path.line(to: NSPoint(x: x, y: y))
      x += step
    }
    path.lineWidth = 1.5
    path.lineCapStyle = .round
    path.lineJoinStyle = .round
    editorStyle.hairlineInk.setStroke()
    path.stroke()
  }

  private func drawCalcPill(label: NSString, font: NSFont, in rect: NSRect) {
    let pillPath = NSBezierPath(roundedRect: rect, xRadius: rect.height * 0.5, yRadius: rect.height * 0.5)
    NSColor(red: 0.08, green: 0.56, blue: 1.00, alpha: 1.0).setFill()
    pillPath.fill()

    let textSize = label.size(withAttributes: [.font: font])
    let textOrigin = NSPoint(
      x: round(rect.midX - textSize.width * 0.5),
      y: round(rect.midY - textSize.height * 0.5)
    )
    label.draw(
      at: textOrigin,
      withAttributes: [
        .font: font,
        .foregroundColor: NSColor.white,
      ]
    )
  }
}
