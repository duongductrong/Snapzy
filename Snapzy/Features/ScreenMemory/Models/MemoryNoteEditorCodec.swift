//
//  MemoryNoteEditorCodec.swift
//  Snapzy
//
//  Bidirectional codec between `MemoryTextDocument` (persisted structured blocks)
//  and `NSAttributedString` backed by a single native `NSTextView`.
//  Every paragraph in the text storage maps 1:1 to a `MemoryTextBlock`, so native
//  drag selection, Cmd+A/C/X/V/Z, arrow navigation, and multi-line editing work
//  uniformly without splitting lines into separate text fields.
//

import AppKit
import Foundation

extension NSAttributedString.Key {
  nonisolated static let memoryBlockKind = NSAttributedString.Key("com.trongduong.snapzy.memoryBlockKind")
  nonisolated static let memoryBlockID = NSAttributedString.Key("com.trongduong.snapzy.memoryBlockID")
}

struct MemoryNoteEditorStyle {
  let primaryInk: NSColor
  let mutedInk: NSColor
  let hairlineInk: NSColor
  let accentInk: NSColor
  let isDarkSurface: Bool

  static let bodyFont = NSFont.systemFont(ofSize: 13.5, weight: .regular)
  static let headingFont = NSFont.systemFont(ofSize: 19, weight: .bold)
  static let numberFont = NSFont.monospacedDigitSystemFont(ofSize: 13.5, weight: .medium)
  static let dividerFont = NSFont.systemFont(ofSize: 10, weight: .regular)
  static let leadingGutterIndent: CGFloat = 24
}

enum MemoryNoteEditorCodec {

  // MARK: - Block Kind Tag Encoding (Value-Safe for AppKit Undo / Copy)

  nonisolated static func encodeKind(_ kind: MemoryTextBlock.Kind) -> String {
    switch kind {
    case .heading: return "heading"
    case .paragraph: return "paragraph"
    case .checklist(let checked): return checked ? "check:1" : "check:0"
    case .numbered(let index): return "num:\(max(index, 1))"
    case .divider: return "divider"
    }
  }

  nonisolated static func decodeKind(_ raw: Any?) -> MemoryTextBlock.Kind {
    guard let tag = raw as? String else { return .paragraph }
    switch tag {
    case "heading":
      return .heading
    case "paragraph":
      return .paragraph
    case "check:1":
      return .checklist(isChecked: true)
    case "check:0":
      return .checklist(isChecked: false)
    case "divider":
      return .divider
    default:
      if tag.hasPrefix("num:"), let n = Int(tag.dropFirst(4)), n > 0 {
        return .numbered(index: n)
      }
      return .paragraph
    }
  }

  // MARK: - Paragraph Attributes

  static func attributes(
    for kind: MemoryTextBlock.Kind,
    blockID: UUID? = nil,
    style: MemoryNoteEditorStyle
  ) -> [NSAttributedString.Key: Any] {
    let paragraph = NSMutableParagraphStyle()
    var attrs: [NSAttributedString.Key: Any] = [
      .memoryBlockKind: encodeKind(kind),
    ]
    if let blockID {
      attrs[.memoryBlockID] = blockID.uuidString
    }

    switch kind {
    case .heading:
      paragraph.lineSpacing = 2
      paragraph.paragraphSpacing = 6
      attrs[.font] = MemoryNoteEditorStyle.headingFont
      attrs[.foregroundColor] = style.primaryInk
      attrs[.kern] = -0.38 as CGFloat

    case .paragraph:
      paragraph.lineSpacing = 3
      paragraph.paragraphSpacing = 5
      attrs[.font] = MemoryNoteEditorStyle.bodyFont
      attrs[.foregroundColor] = style.primaryInk

    case .checklist(let isChecked):
      paragraph.firstLineHeadIndent = MemoryNoteEditorStyle.leadingGutterIndent
      paragraph.headIndent = MemoryNoteEditorStyle.leadingGutterIndent
      paragraph.lineSpacing = 3
      paragraph.paragraphSpacing = 5
      attrs[.font] = MemoryNoteEditorStyle.bodyFont
      attrs[.foregroundColor] = isChecked ? style.mutedInk : style.primaryInk
      if isChecked {
        attrs[.strikethroughStyle] = NSUnderlineStyle.single.rawValue
        attrs[.strikethroughColor] = style.mutedInk
      }

    case .numbered:
      paragraph.firstLineHeadIndent = MemoryNoteEditorStyle.leadingGutterIndent
      paragraph.headIndent = MemoryNoteEditorStyle.leadingGutterIndent
      paragraph.lineSpacing = 3
      paragraph.paragraphSpacing = 5
      attrs[.font] = MemoryNoteEditorStyle.bodyFont
      attrs[.foregroundColor] = style.primaryInk

    case .divider:
      paragraph.paragraphSpacingBefore = 6
      paragraph.paragraphSpacing = 8
      paragraph.minimumLineHeight = 14
      paragraph.maximumLineHeight = 14
      attrs[.font] = MemoryNoteEditorStyle.dividerFont
      attrs[.foregroundColor] = NSColor.clear
    }

    attrs[.paragraphStyle] = paragraph
    return attrs
  }

  // MARK: - Document -> AttributedString

  static func attributedString(
    from document: MemoryTextDocument,
    style: MemoryNoteEditorStyle
  ) -> NSMutableAttributedString {
    let result = NSMutableAttributedString()
    let blocks = document.blocks.isEmpty
      ? [MemoryTextBlock(kind: .paragraph, text: "")]
      : document.blocks

    for (index, block) in blocks.enumerated() {
      let lineText = block.kind == .divider ? "" : block.text
      let suffix = index < blocks.count - 1 ? "\n" : ""
      let attrs = attributes(for: block.kind, blockID: block.id, style: style)
      result.append(NSAttributedString(string: lineText + suffix, attributes: attrs))
    }

    return result
  }

  // MARK: - Paragraph Enumeration Helper

  struct ParagraphSlice {
    let index: Int
    /// Range of the paragraph characters excluding the trailing newline.
    let contentRange: NSRange
    /// Range including the trailing newline when one exists.
    let fullRange: NSRange
    let text: String
    let kind: MemoryTextBlock.Kind
    let blockID: UUID?
  }

  /// Splits `attributedString` on `"\n"` so empty lines (including a trailing empty line
  /// after the final `"\n"`) always produce a paragraph slice.
  static func paragraphs(
    in attributedString: NSAttributedString,
    trailingEmptyKind: MemoryTextBlock.Kind = .paragraph
  ) -> [ParagraphSlice] {
    let nsString = attributedString.string as NSString
    let totalLength = nsString.length

    if totalLength == 0 {
      return [
        ParagraphSlice(
          index: 0,
          contentRange: NSRange(location: 0, length: 0),
          fullRange: NSRange(location: 0, length: 0),
          text: "",
          kind: trailingEmptyKind,
          blockID: nil
        ),
      ]
    }

    var slices: [ParagraphSlice] = []
    var cursor = 0
    var paragraphIndex = 0

    while cursor < totalLength {
      let searchRange = NSRange(location: cursor, length: totalLength - cursor)
      let nlRange = nsString.range(of: "\n", options: [], range: searchRange)
      let contentLength: Int
      let fullLength: Int
      if nlRange.location == NSNotFound {
        contentLength = totalLength - cursor
        fullLength = contentLength
      } else {
        contentLength = nlRange.location - cursor
        fullLength = contentLength + 1
      }

      let contentRange = NSRange(location: cursor, length: contentLength)
      let fullRange = NSRange(location: cursor, length: fullLength)
      let text = nsString.substring(with: contentRange)

      let probeIndex = min(cursor, totalLength - 1)
      let rawKind = attributedString.attribute(.memoryBlockKind, at: probeIndex, effectiveRange: nil)
      let rawID = attributedString.attribute(.memoryBlockID, at: probeIndex, effectiveRange: nil) as? String
      var kind = decodeKind(rawKind)
      if kind == .divider && !text.isEmpty {
        kind = .paragraph
      }

      slices.append(
        ParagraphSlice(
          index: paragraphIndex,
          contentRange: contentRange,
          fullRange: fullRange,
          text: text,
          kind: kind,
          blockID: rawID.flatMap(UUID.init(uuidString:))
        )
      )

      cursor += fullLength
      paragraphIndex += 1
    }

    // If the string ends with a newline, AppKit renders a final empty line after it.
    if nsString.character(at: totalLength - 1) == 0x0A {
      let endRange = NSRange(location: totalLength, length: 0)
      slices.append(
        ParagraphSlice(
          index: paragraphIndex,
          contentRange: endRange,
          fullRange: endRange,
          text: "",
          kind: trailingEmptyKind,
          blockID: nil
        )
      )
    }

    return slices
  }

  // MARK: - AttributedString -> Document

  static func document(
    from attributedString: NSAttributedString,
    trailingEmptyKind: MemoryTextBlock.Kind = .paragraph,
    preserving existing: MemoryTextDocument
  ) -> MemoryTextDocument {
    let slices = paragraphs(in: attributedString, trailingEmptyKind: trailingEmptyKind)
    let blocks: [MemoryTextBlock] = slices.map { slice in
      let id = slice.blockID ?? UUID()
      let text = slice.kind == .divider ? "" : slice.text
      return MemoryTextBlock(id: id, kind: slice.kind, text: text)
    }

    return MemoryTextDocument(
      blocks: blocks,
      isOCRLoading: false,
      translatedPreview: existing.translatedPreview
    )
  }

  // MARK: - Clean Plain-Text Clipboard Serialization

  /// Copies the exact substring when selecting part of a single line, or formats
  /// checklist / numbered / divider prefixes cleanly when selecting whole structured
  /// lines or multiple lines.
  static func serializedSelection(
    range: NSRange,
    in attributedString: NSAttributedString,
    trailingEmptyKind: MemoryTextBlock.Kind = .paragraph
  ) -> String {
    let nsString = attributedString.string as NSString
    let safeLoc = min(max(range.location, 0), nsString.length)
    let safeLen = min(max(range.length, 0), nsString.length - safeLoc)
    let safeRange = NSRange(location: safeLoc, length: safeLen)
    guard safeRange.length > 0 else { return "" }

    let slices = paragraphs(in: attributedString, trailingEmptyKind: trailingEmptyKind)
    let covered = slices.filter { slice in
      let end = slice.fullRange.location + slice.fullRange.length
      let selEnd = safeRange.location + safeRange.length
      if slice.fullRange.length == 0 {
        return slice.fullRange.location >= safeRange.location && slice.fullRange.location < selEnd
      }
      return slice.fullRange.location < selEnd && end > safeRange.location
    }

    if covered.count == 1, let single = covered.first {
      let coversWholeLine = safeRange.location <= single.contentRange.location
        && (safeRange.location + safeRange.length) >= (single.contentRange.location + single.contentRange.length)
      if !coversWholeLine && single.kind != .divider {
        return nsString.substring(with: safeRange)
      }
    }

    var lines: [String] = []
    for slice in covered {
      let interStart = max(safeRange.location, slice.contentRange.location)
      let interEnd = min(safeRange.location + safeRange.length, slice.contentRange.location + slice.contentRange.length)
      let fragment = interEnd >= interStart
        ? nsString.substring(with: NSRange(location: interStart, length: interEnd - interStart))
        : ""
      let startsAtLineStart = safeRange.location <= slice.contentRange.location

      switch slice.kind {
      case .divider:
        lines.append("---")
      case .checklist(let checked):
        lines.append(startsAtLineStart ? (checked ? "- [x] \(fragment)" : "- [ ] \(fragment)") : fragment)
      case .numbered(let n):
        lines.append(startsAtLineStart ? "\(n). \(fragment)" : fragment)
      case .heading, .paragraph:
        lines.append(fragment)
      }
    }

    return lines.joined(separator: "\n")
  }

  // MARK: - Auto-Format Prefix Detection

  struct AutoFormatRewrite {
    let newKind: MemoryTextBlock.Kind
    let newText: String
    /// Number of leading characters removed from the line so caret shifts cleanly.
    let removedPrefixLength: Int
  }

  /// Detects Markdown-like shortcuts at the start of a paragraph (`[] `, `- [ ] `, `[x] `,
  /// `1. `, `---`) matching `MemoryTextDocument.applyAutoFormatIfNeeded`.
  nonisolated static func detectAutoFormat(
    for line: String,
    currentKind: MemoryTextBlock.Kind
  ) -> AutoFormatRewrite? {
    guard currentKind == .paragraph else { return nil }
    let trimmed = line.trimmingCharacters(in: .whitespaces)

    if trimmed == "---" || trimmed == "***" || trimmed == "___" {
      return AutoFormatRewrite(newKind: .divider, newText: "", removedPrefixLength: line.utf16.count)
    }

    let checklistPrefixes: [(prefix: String, checked: Bool)] = [
      ("- [ ] ", false),
      ("- [x] ", true),
      ("- [X] ", true),
      ("[] ", false),
      ("[ ] ", false),
      ("[x] ", true),
      ("[X] ", true),
    ]
    for entry in checklistPrefixes {
      if line.hasPrefix(entry.prefix) {
        let remainder = String(line.dropFirst(entry.prefix.count))
        return AutoFormatRewrite(
          newKind: .checklist(isChecked: entry.checked),
          newText: remainder,
          removedPrefixLength: entry.prefix.utf16.count
        )
      }
    }

    if let dotRange = line.range(of: ". "),
       dotRange.lowerBound > line.startIndex,
       line[line.startIndex..<dotRange.lowerBound].allSatisfy(\.isNumber),
       let number = Int(line[line.startIndex..<dotRange.lowerBound]),
       number > 0 {
      let prefixLen = line[line.startIndex..<dotRange.upperBound].utf16.count
      let remainder = String(line[dotRange.upperBound...])
      return AutoFormatRewrite(
        newKind: .numbered(index: number),
        newText: remainder,
        removedPrefixLength: prefixLen
      )
    }

    return nil
  }

  /// Parses pasted plain text into styled attributed string lines so multi-line paste
  /// preserves checklists, numbered items, and dividers while plain single-line text
  /// adopts the destination paragraph's attributes.
  static func attributedStringForPaste(
    plainText: String,
    into currentKind: MemoryTextBlock.Kind,
    style: MemoryNoteEditorStyle
  ) -> NSAttributedString {
    let normalized = plainText
      .replacingOccurrences(of: "\r\n", with: "\n")
      .replacingOccurrences(of: "\r", with: "\n")

    if !normalized.contains("\n") {
      if let rewrite = detectAutoFormat(for: normalized, currentKind: currentKind) {
        return NSAttributedString(
          string: rewrite.newText,
          attributes: attributes(for: rewrite.newKind, blockID: UUID(), style: style)
        )
      }
      return NSAttributedString(
        string: normalized,
        attributes: attributes(for: currentKind, style: style)
      )
    }

    let parsed = MemoryTextDocument.parse(fromOCRText: normalized)
    return attributedString(from: parsed, style: style)
  }
}
