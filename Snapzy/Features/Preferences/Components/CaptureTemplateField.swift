//
//  CaptureTemplateField.swift
//  Snapzy
//

import AppKit
import SwiftUI

/// Only the editor uses attachments. Preferences, the pasteboard and TOML keep
/// the original template spelling, including legacy aliases and unknown fields.
enum CaptureTemplateFields {
  private typealias Labels = L10n.CaptureNaming

  static let columns = [
    ["year", "yearShort", "month", "monthName", "monthShort", "day", "weekday"],
    ["hour", "minute", "second", "ms", "ampm", "time", "timestamp"],
    ["type", "appName", "windowTitle", "random", "counter", "date", "datetime"],
  ]

  static let labels = [
    "year": Labels.year, "yearShort": Labels.yearShort,
    "month": Labels.month, "monthName": Labels.monthName, "monthShort": Labels.monthShort,
    "day": Labels.day, "weekday": Labels.weekday, "hour": Labels.hour,
    "minute": Labels.minute, "second": Labels.second, "ms": Labels.ms, "ampm": Labels.ampm,
    "time": Labels.time, "timestamp": Labels.timestamp, "type": Labels.type,
    "appName": Labels.appName, "windowTitle": Labels.windowTitle,
    "random": Labels.random, "counter": Labels.counter, "date": Labels.date, "datetime": Labels.datetime,
  ]

  private static let aliases = [
    "yy": "yearShort", "year_short": "yearShort", "month_name": "monthName",
    "month_short": "monthShort", "app_name": "appName", "window.title": "windowTitle",
  ]

  static let textAttributes: [NSAttributedString.Key: Any] = [
    .font: NSFont.systemFont(ofSize: 13), .foregroundColor: NSColor.labelColor,
  ]

  static func attributed(_ template: String) -> NSAttributedString {
    let result = NSMutableAttributedString(string: template, attributes: textAttributes)
    for match in template.matches(of: #/\{([a-zA-Z_.]+)\}/#).reversed() {
      let key = String(match.1)
      guard let label = labels[aliases[key] ?? key] else { continue }
      let attachment = NSTextAttachment()
      let cell = TemplateTokenCell(token: String(match.0), title: label)
      cell.setAccessibilityLabel(label)
      attachment.attachmentCell = cell
      result.replaceCharacters(in: NSRange(match.range, in: template), with: NSAttributedString(attachment: attachment))
    }
    return result
  }

  static func template(from text: NSAttributedString) -> String {
    var result = ""
    text.enumerateAttribute(.attachment, in: NSRange(location: 0, length: text.length)) { value, range, _ in
      if let cell = (value as? NSTextAttachment)?.attachmentCell as? TemplateTokenCell {
        result += cell.token
      } else {
        result += (text.string as NSString).substring(with: range)
      }
    }
    return result
  }
}

private final class TemplateTokenCell: NSTextAttachmentCell {
  let token: String
  private let label: NSAttributedString
  private nonisolated let size: NSSize

  init(token: String, title: String) {
    self.token = token
    label = NSAttributedString(string: title, attributes: [
      .font: NSFont.systemFont(ofSize: 12, weight: .medium), .foregroundColor: NSColor.labelColor,
    ])
    size = NSSize(width: ceil(label.size().width) + 16, height: 22)
    super.init(textCell: title)
  }

  required convenience init(coder: NSCoder) {
    let token = coder.decodeObject(of: NSString.self, forKey: "token") as String? ?? ""
    let title = coder.decodeObject(of: NSString.self, forKey: "title") as String? ?? token
    self.init(token: token, title: title)
  }

  override func encode(with coder: NSCoder) {
    super.encode(with: coder)
    coder.encode(token, forKey: "token")
    coder.encode(stringValue, forKey: "title")
  }

  nonisolated override func cellSize() -> NSSize { size }
  nonisolated override func cellBaselineOffset() -> NSPoint { NSPoint(x: 0, y: -6) }

  override func draw(withFrame frame: NSRect, in controlView: NSView?) {
    NSColor.controlAccentColor.withAlphaComponent(0.22).setFill()
    let radius = Radius.control(forHeight: frame.height)
    NSBezierPath(roundedRect: frame.insetBy(dx: 1, dy: 1), xRadius: radius, yRadius: radius).fill()
    label.draw(at: NSPoint(x: frame.minX + 8, y: floor(frame.midY - label.size().height / 2)))
  }
}

final class CaptureTemplateTextView: NSTextView {
  var plainText = false
  var onEdit: ((String) -> Void)?
  var onSubmit: (() -> Void)?

  var template: String { CaptureTemplateFields.template(from: attributedString()) }

  func display(_ template: String) {
    textStorage?.setAttributedString(content(template))
    setSelectedRange(NSRange(location: string.utf16.count, length: 0))
    typingAttributes = CaptureTemplateFields.textAttributes
  }

  override func didChangeText() {
    super.didChangeText()
    typingAttributes = CaptureTemplateFields.textAttributes
    onEdit?(template)
  }

  func insertTemplate(_ value: String) {
    let clean = value.components(separatedBy: .newlines).joined()
    insertText(content(clean), replacementRange: selectedRange())
  }

  private func content(_ value: String) -> NSAttributedString {
    plainText ? NSAttributedString(string: value, attributes: CaptureTemplateFields.textAttributes)
              : CaptureTemplateFields.attributed(value)
  }

  override func insertNewline(_ sender: Any?) { onSubmit?() }
  override func insertTab(_ sender: Any?) { window?.selectNextKeyView(self) }
  override func insertBacktab(_ sender: Any?) { window?.selectPreviousKeyView(self) }

  override var readablePasteboardTypes: [NSPasteboard.PasteboardType] { [.string] }
  override var writablePasteboardTypes: [NSPasteboard.PasteboardType] { [.string] }

  override func readSelection(from pboard: NSPasteboard, type: NSPasteboard.PasteboardType) -> Bool {
    guard let value = pboard.string(forType: .string) else { return false }
    insertTemplate(value)
    return true
  }

  override func writeSelection(to pboard: NSPasteboard, type: NSPasteboard.PasteboardType) -> Bool {
    let selection = attributedString().attributedSubstring(from: selectedRange())
    return pboard.setString(CaptureTemplateFields.template(from: selection), forType: .string)
  }

  // Keep token moves inside this editor. No RTF, object replacement characters
  // or user clipboard contents need to travel through a system drag session.
  private var pendingDrag: (index: Int, start: NSPoint)?
  private var insertionMarker: NSRect? {
    didSet { needsDisplay = true }
  }

  override func draw(_ dirtyRect: NSRect) {
    super.draw(dirtyRect)
    if let insertionMarker {
      NSColor.controlAccentColor.setFill()
      insertionMarker.fill()
    }
  }

  func showInsertion(at point: NSPoint?) -> Int? {
    guard let point, visibleRect.contains(point), let window else {
      insertionMarker = nil
      return nil
    }
    let index = min(characterIndexForInsertion(at: point), string.utf16.count)
    let screenRect = firstRect(forCharacterRange: NSRange(location: index, length: 0), actualRange: nil)
    var caret = convert(window.convertFromScreen(screenRect), from: nil)
    caret.size.width = 2
    insertionMarker = caret
    return index
  }

  func moveToken(at source: Int, to destination: Int) {
    let text = attributedString()
    guard source >= 0, source < text.length, (0...text.length).contains(destination),
          text.attribute(.attachment, at: source, effectiveRange: nil) != nil,
          destination != source, destination != source + 1 else { return }
    let lowerBound = min(source, destination)
    let span = NSRange(lowerBound..<max(source + 1, destination))
    let replacement = NSMutableAttributedString(attributedString: text.attributedSubstring(from: span))
    let original = NSRange(location: source - span.location, length: 1)
    let token = replacement.attributedSubstring(from: original)
    replacement.deleteCharacters(in: original)
    let target = destination < source ? 0 : replacement.length
    replacement.insert(token, at: target)
    insertText(replacement, replacementRange: span)
    setSelectedRange(NSRange(location: span.location + target + 1, length: 0))
  }

  override func mouseDown(with event: NSEvent) {
    pendingDrag = nil
    let point = convert(event.locationInWindow, from: nil)
    let origin = textContainerOrigin
    let location = NSPoint(x: point.x - origin.x, y: point.y - origin.y)
    if event.clickCount == 1, !event.modifierFlags.contains(.shift),
       let layoutManager, let textContainer,
       let index = attachmentIndex(at: location, layout: layoutManager, container: textContainer) {
      window?.makeFirstResponder(self)
      setSelectedRange(NSRange(location: index, length: 1))
      pendingDrag = (index, event.locationInWindow)
      return
    }
    super.mouseDown(with: event)
  }

  override func mouseDragged(with event: NSEvent) {
    guard let pendingDrag else { return super.mouseDragged(with: event) }
    let a = pendingDrag.start, b = event.locationInWindow
    guard hypot(b.x - a.x, b.y - a.y) >= 3 else { return }
    autoscroll(with: event)
    _ = showInsertion(at: convert(b, from: nil))
  }

  override func mouseUp(with event: NSEvent) {
    guard let drag = pendingDrag else { return super.mouseUp(with: event) }
    defer {
      pendingDrag = nil
      insertionMarker = nil
    }
    if insertionMarker != nil, let index = showInsertion(at: convert(event.locationInWindow, from: nil)) {
      moveToken(at: drag.index, to: index)
    }
  }

  private func attachmentIndex(at point: NSPoint, layout: NSLayoutManager, container: NSTextContainer) -> Int? {
    let glyph = layout.glyphIndex(for: point, in: container)
    guard glyph < layout.numberOfGlyphs,
          layout.boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: container).contains(point)
    else { return nil }
    let index = layout.characterIndexForGlyph(at: glyph)
    return textStorage?.attribute(.attachment, at: index, effectiveRange: nil) == nil ? nil : index
  }
}

struct CaptureTemplateField: NSViewRepresentable {
  final class Target {
    weak var editor: CaptureTemplateTextView?

    // Only a weak reference needs cleanup. Avoid the back-deployed main-actor
    // deinit that can abort on macOS 13–15 (#668).
    nonisolated deinit {}

    func insert(_ token: String) {
      guard let editor else { return }
      editor.window?.makeFirstResponder(editor)
      editor.insertTemplate(token)
    }

    func drag(to location: CGPoint, dropping token: String? = nil) {
      guard let editor, let scroll = editor.enclosingScrollView else { return }
      let y = scroll.isFlipped ? location.y : scroll.bounds.height - location.y
      let point = editor.convert(NSPoint(x: location.x, y: y), from: scroll)
      let index = editor.showInsertion(at: point)
      if let token {
        _ = editor.showInsertion(at: nil)
        guard let index else { return }
        editor.setSelectedRange(NSRange(location: index, length: 0))
        insert(token)
      }
    }
  }

  @Binding var template: String
  let target: Target
  let title: String
  let plainText: Bool
  let submit: () -> Void

  func makeNSView(context: Context) -> NSScrollView {
    let scroll = NSScrollView()
    scroll.hasVerticalScroller = true
    scroll.autohidesScrollers = true
    scroll.drawsBackground = false
    let editor = CaptureTemplateTextView(frame: scroll.contentView.bounds)
    editor.isRichText = true
    editor.importsGraphics = false
    editor.allowsUndo = true
    editor.isAutomaticQuoteSubstitutionEnabled = false
    editor.isAutomaticDashSubstitutionEnabled = false
    editor.isAutomaticTextReplacementEnabled = false
    editor.isAutomaticSpellingCorrectionEnabled = false
    editor.drawsBackground = false
    editor.isHorizontallyResizable = false
    editor.isVerticallyResizable = true
    editor.autoresizingMask = [.width]
    editor.textContainer?.widthTracksTextView = true
    editor.textContainerInset = .init(width: 6, height: 7)
    editor.setAccessibilityLabel(title)
    editor.plainText = plainText
    editor.display(template)
    editor.onEdit = { template = $0 }
    scroll.documentView = editor
    target.editor = editor
    DispatchQueue.main.async { [weak editor] in editor?.window?.makeFirstResponder(editor) }
    return scroll
  }

  func updateNSView(_ scroll: NSScrollView, context: Context) {
    guard let editor = target.editor else { return }
    editor.onSubmit = submit
    if (editor.plainText != plainText || editor.template != template) && !editor.hasMarkedText() {
      editor.plainText = plainText
      editor.display(template)
      editor.undoManager?.removeAllActions(withTarget: editor)
    }
  }
}
