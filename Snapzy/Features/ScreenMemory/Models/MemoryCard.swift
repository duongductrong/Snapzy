//
//  MemoryCard.swift
//  Snapzy
//
//  Value-type data model for Screen Memory floating cards, edge dock slivers,
//  and the unified Snapzy Notes library.
//

import AppKit
import CoreGraphics
import Foundation
import SwiftUI

nonisolated enum MemoryCaptureMode: String, Codable, Equatable, CaseIterable, Sendable {
  case image
  case text
}

nonisolated enum MemoryCardPalette: String, Codable, Equatable, CaseIterable, Sendable {
  case glass
  case paper
  case mint
  case amber
  case sky
  case coral

  var isSolidSurface: Bool {
    self != .glass
  }
}

@MainActor
extension MemoryCardPalette {
  /// Primary surface color for solid cards; `.clear` for `.glass` (rendered via `LiquidGlassSurface`).
  var backgroundColor: Color {
    switch self {
    case .glass:
      return .clear
    case .paper:
      return Color(red: 0.985, green: 0.985, blue: 0.988)
    case .mint:
      return Color(red: 0.275, green: 0.815, blue: 0.545)
    case .amber:
      return Color(red: 0.992, green: 0.882, blue: 0.455)
    case .sky:
      return Color(red: 0.440, green: 0.775, blue: 0.985)
    case .coral:
      return Color(red: 0.985, green: 0.605, blue: 0.565)
    }
  }

  /// Swatch color displayed in the palette picker and Notes sidebar dot.
  var swatchColor: Color {
    switch self {
    case .glass:
      return Color(red: 0.48, green: 0.52, blue: 0.58)
    default:
      return backgroundColor
    }
  }

  /// Primary ink guaranteed > 4.5:1 contrast against the card surface.
  var inkColor: Color {
    switch self {
    case .glass:
      return LiquidGlassTokens.inkPrimary
    case .paper, .mint, .amber, .sky, .coral:
      return Color.black.opacity(0.88)
    }
  }

  /// Secondary/muted ink (strikethrough checklist text, dividers, subtle metadata).
  var mutedInkColor: Color {
    switch self {
    case .glass:
      return LiquidGlassTokens.inkBody
    case .paper, .mint, .amber, .sky, .coral:
      return Color.black.opacity(0.46)
    }
  }

  /// Faint accent hairline and wavy divider color on the surface.
  var hairlineColor: Color {
    switch self {
    case .glass:
      return LiquidGlassTokens.inkFaint
    case .paper:
      return Color.black.opacity(0.11)
    case .mint, .amber, .sky, .coral:
      return Color.black.opacity(0.14)
    }
  }
}

nonisolated enum MemoryCardPlacement: Codable, Equatable, Sendable {
  case floating(displayID: UInt32, frame: CGRect)
  case library(archivedAt: Date, lastFloatingFrame: CGRect?)

  var isFloating: Bool {
    if case .floating = self { return true }
    return false
  }

  var isInLibrary: Bool {
    if case .library = self { return true }
    return false
  }

  var lastKnownFloatingFrame: CGRect? {
    switch self {
    case .floating(_, let frame):
      return frame
    case .library(_, let lastFloatingFrame):
      return lastFloatingFrame
    }
  }

  private enum CodingKeys: String, CodingKey {
    case floating
    case docked
    case library
  }

  private enum FloatingKeys: String, CodingKey {
    case displayID
    case frame
  }

  private enum LegacyDockedKeys: String, CodingKey {
    case displayID
    case lastFloatingFrame
  }

  private enum LibraryKeys: String, CodingKey {
    case archivedAt
    case lastFloatingFrame
  }

  init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    if container.contains(.floating) {
      let nested = try container.nestedContainer(keyedBy: FloatingKeys.self, forKey: .floating)
      let displayID = try nested.decode(UInt32.self, forKey: .displayID)
      let frame = try nested.decode(CGRect.self, forKey: .frame)
      self = .floating(displayID: displayID, frame: frame)
    } else if container.contains(.docked) {
      // Migrate any previously persisted docked card seamlessly into a floating card.
      let nested = try container.nestedContainer(keyedBy: LegacyDockedKeys.self, forKey: .docked)
      let displayID = try nested.decode(UInt32.self, forKey: .displayID)
      let frame = try nested.decode(CGRect.self, forKey: .lastFloatingFrame)
      self = .floating(displayID: displayID, frame: frame)
    } else {
      let nested = try container.nestedContainer(keyedBy: LibraryKeys.self, forKey: .library)
      let archivedAt = try nested.decode(Date.self, forKey: .archivedAt)
      let lastFrame = try nested.decodeIfPresent(CGRect.self, forKey: .lastFloatingFrame)
      self = .library(archivedAt: archivedAt, lastFloatingFrame: lastFrame)
    }
  }

  func encode(to encoder: Encoder) throws {
    var container = encoder.container(keyedBy: CodingKeys.self)
    switch self {
    case .floating(let displayID, let frame):
      var nested = container.nestedContainer(keyedBy: FloatingKeys.self, forKey: .floating)
      try nested.encode(displayID, forKey: .displayID)
      try nested.encode(frame, forKey: .frame)
    case .library(let archivedAt, let lastFloatingFrame):
      var nested = container.nestedContainer(keyedBy: LibraryKeys.self, forKey: .library)
      try nested.encode(archivedAt, forKey: .archivedAt)
      try nested.encodeIfPresent(lastFloatingFrame, forKey: .lastFloatingFrame)
    }
  }
}

nonisolated struct MemoryTextBlock: Identifiable, Codable, Equatable, Sendable {
  enum Kind: Codable, Equatable, Sendable {
    case heading
    case paragraph
    case checklist(isChecked: Bool)
    case numbered(index: Int)
    case divider
  }

  let id: UUID
  var kind: Kind
  var text: String

  init(id: UUID = UUID(), kind: Kind, text: String) {
    self.id = id
    self.kind = kind
    self.text = text
  }
}

nonisolated struct MemoryTextDocument: Codable, Equatable, Sendable {
  var blocks: [MemoryTextBlock]
  var isOCRLoading: Bool = false
  var translatedPreview: String? = nil

  static let empty = MemoryTextDocument(blocks: [MemoryTextBlock(kind: .paragraph, text: "")])

  init(blocks: [MemoryTextBlock], isOCRLoading: Bool = false, translatedPreview: String? = nil) {
    self.blocks = blocks.isEmpty ? [MemoryTextBlock(kind: .paragraph, text: "")] : blocks
    self.isOCRLoading = isOCRLoading
    self.translatedPreview = translatedPreview
  }

  /// Parses raw OCR or Markdown-flavored text into structured editor blocks.
  static func parse(fromOCRText rawText: String) -> MemoryTextDocument {
    let normalized = rawText
      .replacingOccurrences(of: "\r\n", with: "\n")
      .replacingOccurrences(of: "\r", with: "\n")
    let rawLines = normalized.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
    var parsed: [MemoryTextBlock] = []

    for (index, rawLine) in rawLines.enumerated() {
      let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
      if trimmed.isEmpty {
        continue
      }

      if isDividerLine(trimmed) {
        parsed.append(MemoryTextBlock(kind: .divider, text: ""))
        continue
      }

      if let headingText = parseMarkdownHeading(trimmed) {
        parsed.append(MemoryTextBlock(kind: .heading, text: headingText))
        continue
      }

      if let (isChecked, body) = parseChecklistLine(trimmed) {
        parsed.append(MemoryTextBlock(kind: .checklist(isChecked: isChecked), text: body))
        continue
      }

      if let (number, body) = parseNumberedLine(trimmed) {
        parsed.append(MemoryTextBlock(kind: .numbered(index: number), text: body))
        continue
      }

      // First short colon-terminated title line (like "Showcase:") promotes to heading
      // when followed by additional lines.
      if index == 0,
         rawLines.count > 1,
         trimmed.count <= 42,
         trimmed.hasSuffix(":") {
        parsed.append(MemoryTextBlock(kind: .heading, text: trimmed))
        continue
      }

      parsed.append(MemoryTextBlock(kind: .paragraph, text: trimmed))
    }

    return MemoryTextDocument(blocks: parsed)
  }

  var title: String {
    for block in blocks where block.kind != .divider {
      let trimmed = block.text.trimmingCharacters(in: .whitespacesAndNewlines)
      if !trimmed.isEmpty {
        return String(trimmed.prefix(80))
      }
    }
    return "Untitled Note"
  }

  var previewSnippet: String {
    var skippedTitle = false
    for block in blocks where block.kind != .divider {
      let trimmed = block.text.trimmingCharacters(in: .whitespacesAndNewlines)
      guard !trimmed.isEmpty else { continue }
      if !skippedTitle {
        skippedTitle = true
        continue
      }
      return String(trimmed.prefix(120))
    }
    let checklistCount = blocks.reduce(into: (done: 0, total: 0)) { acc, block in
      if case .checklist(let checked) = block.kind {
        acc.total += 1
        if checked { acc.done += 1 }
      }
    }
    if checklistCount.total > 0 {
      return "\(checklistCount.done)/\(checklistCount.total) checked"
    }
    return ""
  }

  func plainText() -> String {
    blocks.map { block in
      switch block.kind {
      case .heading, .paragraph:
        return block.text
      case .checklist(let isChecked):
        return "\(isChecked ? "[x]" : "[ ]") \(block.text)"
      case .numbered(let index):
        return "\(index). \(block.text)"
      case .divider:
        return "---"
      }
    }.joined(separator: "\n")
  }

  func markdown() -> String {
    blocks.map { block in
      switch block.kind {
      case .heading:
        return "# \(block.text)"
      case .paragraph:
        return block.text
      case .checklist(let isChecked):
        return "\(isChecked ? "- [x]" : "- [ ]") \(block.text)"
      case .numbered(let index):
        return "\(index). \(block.text)"
      case .divider:
        return "---"
      }
    }.joined(separator: "\n")
  }

  mutating func toggleChecklist(blockID: UUID) {
    guard let idx = blocks.firstIndex(where: { $0.id == blockID }) else { return }
    switch blocks[idx].kind {
    case .checklist(let isChecked):
      blocks[idx].kind = .checklist(isChecked: !isChecked)
    default:
      blocks[idx].kind = .checklist(isChecked: false)
    }
  }

  /// Auto-converts typed Markdown shortcuts (`[] `, `- [ ] `, `---`, `1. `) on a paragraph block.
  @discardableResult
  mutating func applyAutoFormatIfNeeded(blockID: UUID) -> Bool {
    guard let idx = blocks.firstIndex(where: { $0.id == blockID }) else { return false }
    guard blocks[idx].kind == .paragraph else { return false }
    let text = blocks[idx].text
    let trimmed = text.trimmingCharacters(in: .whitespaces)

    if Self.isDividerLine(trimmed) {
      blocks[idx].kind = .divider
      blocks[idx].text = ""
      return true
    }

    if let (isChecked, body) = Self.parseChecklistLine(text) {
      blocks[idx].kind = .checklist(isChecked: isChecked)
      blocks[idx].text = body
      return true
    }

    if let (number, body) = Self.parseNumberedLine(text) {
      blocks[idx].kind = .numbered(index: number)
      blocks[idx].text = body
      return true
    }

    if let headingText = Self.parseMarkdownHeading(text) {
      blocks[idx].kind = .heading
      blocks[idx].text = headingText
      return true
    }

    return false
  }

  // MARK: - Line Parsers

  private static func isDividerLine(_ trimmed: String) -> Bool {
    guard trimmed.count >= 3 else { return false }
    return trimmed.allSatisfy { $0 == "-" || $0 == "~" || $0 == "_" }
  }

  private static func parseMarkdownHeading(_ line: String) -> String? {
    let trimmed = line.trimmingCharacters(in: .whitespaces)
    guard trimmed.hasPrefix("# ") else { return nil }
    return String(trimmed.dropFirst(2))
  }

  private static func parseChecklistLine(_ line: String) -> (Bool, String)? {
    let trimmed = line.trimmingCharacters(in: .whitespaces)
    let uncheckedPrefixes = ["- [ ] ", "* [ ] ", "[ ] ", "[] ", "☐ "]
    for prefix in uncheckedPrefixes where trimmed.hasPrefix(prefix) {
      return (false, String(trimmed.dropFirst(prefix.count)))
    }
    let checkedPrefixes = ["- [x] ", "- [X] ", "* [x] ", "* [X] ", "[x] ", "[X] ", "☑ ", "✓ "]
    for prefix in checkedPrefixes where trimmed.hasPrefix(prefix) {
      return (true, String(trimmed.dropFirst(prefix.count)))
    }
    return nil
  }

  private static func parseNumberedLine(_ line: String) -> (Int, String)? {
    let trimmed = line.trimmingCharacters(in: .whitespaces)
    guard let dotIdx = trimmed.firstIndex(of: ".") else { return nil }
    let numberSlice = trimmed[..<dotIdx]
    guard !numberSlice.isEmpty, numberSlice.count <= 3, let number = Int(numberSlice), number > 0 else {
      return nil
    }
    let afterDot = trimmed.index(after: dotIdx)
    guard afterDot < trimmed.endIndex, trimmed[afterDot] == " " else { return nil }
    let bodyStart = trimmed.index(after: afterDot)
    return (number, String(trimmed[bodyStart...]))
  }
}

nonisolated struct MemoryImageContent: Codable, Equatable, Sendable {
  /// Filename stored inside `Application Support/Snapzy/ScreenMemory/images/`.
  var imageFileName: String
  var pixelWidth: Int
  var pixelHeight: Int
  var scaleFactor: CGFloat
  var isImageZoomMode: Bool = false
  var imageZoomScale: CGFloat = 1.0
  var imagePanOffset: CGSize = .zero

  var logicalSize: CGSize {
    let scale = max(scaleFactor, 1.0)
    return CGSize(
      width: CGFloat(pixelWidth) / scale,
      height: CGFloat(pixelHeight) / scale
    )
  }

  var dimensionsLabel: String {
    "\(pixelWidth) × \(pixelHeight)"
  }
}

nonisolated enum MemoryCardPayload: Codable, Equatable, Sendable {
  case text(MemoryTextDocument)
  case image(MemoryImageContent)

  var isText: Bool {
    if case .text = self { return true }
    return false
  }

  var isImage: Bool {
    if case .image = self { return true }
    return false
  }
}

nonisolated struct MemoryCard: Identifiable, Codable, Equatable, Sendable {
  static let minOpacity: Double = 0.25
  static let maxOpacity: Double = 1.0

  let id: UUID
  var createdAt: Date
  var updatedAt: Date
  var payload: MemoryCardPayload
  var placement: MemoryCardPlacement
  var palette: MemoryCardPalette
  private var storedOpacity: Double
  var isLocked: Bool
  var isPinnedInNotes: Bool
  var zOrder: Int

  var opacity: Double {
    get { storedOpacity }
    set { storedOpacity = min(max(newValue, Self.minOpacity), Self.maxOpacity) }
  }

  enum CodingKeys: String, CodingKey {
    case id, createdAt, updatedAt, payload, placement, palette
    case storedOpacity = "opacity"
    case isLocked, isPinnedInNotes, zOrder
  }

  init(
    id: UUID = UUID(),
    createdAt: Date = Date(),
    updatedAt: Date = Date(),
    payload: MemoryCardPayload,
    placement: MemoryCardPlacement,
    palette: MemoryCardPalette = .mint,
    opacity: Double = 1.0,
    isLocked: Bool = false,
    isPinnedInNotes: Bool = false,
    zOrder: Int = 0
  ) {
    self.id = id
    self.createdAt = createdAt
    self.updatedAt = updatedAt
    self.payload = payload
    self.placement = placement
    self.palette = palette
    self.storedOpacity = min(max(opacity, Self.minOpacity), Self.maxOpacity)
    self.isLocked = isLocked
    self.isPinnedInNotes = isPinnedInNotes
    self.zOrder = zOrder
  }

  static func makeTextCard(
    document: MemoryTextDocument,
    frame: CGRect,
    displayID: UInt32,
    palette: MemoryCardPalette = .mint,
    opacity: Double = 1.0,
    zOrder: Int = 0
  ) -> MemoryCard {
    MemoryCard(
      payload: .text(document),
      placement: .floating(displayID: displayID, frame: frame),
      palette: palette,
      opacity: opacity,
      zOrder: zOrder
    )
  }

  static func makeImageCard(
    imageContent: MemoryImageContent,
    frame: CGRect,
    displayID: UInt32,
    zOrder: Int = 0
  ) -> MemoryCard {
    MemoryCard(
      payload: .image(imageContent),
      placement: .floating(displayID: displayID, frame: frame),
      palette: .glass,
      zOrder: zOrder
    )
  }

  var displayTitle: String {
    switch payload {
    case .text(let document):
      return document.title
    case .image(let content):
      return "Image (\(content.dimensionsLabel))"
    }
  }

  var displaySubtitle: String {
    switch payload {
    case .text(let document):
      return document.previewSnippet
    case .image(let content):
      return content.dimensionsLabel
    }
  }
}
