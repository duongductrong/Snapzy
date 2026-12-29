//
//  AnnotateInteractiveTextLayout.swift
//  Snapzy
//
//  Vision-backed invisible text layout for WeChat-style interactive text
//  selection directly on the Annotate canvas (both main editor and inline capture).
//

import CoreGraphics
import Foundation
import Vision

/// Caret boundary inside an `AnnotateInteractiveTextLayout`.
/// `characterIndex` ranges over `0...line.characterCount`.
nonisolated struct AnnotateTextCursorPosition: Comparable, Hashable, Sendable {
  let lineIndex: Int
  let characterIndex: Int

  static func < (lhs: Self, rhs: Self) -> Bool {
    if lhs.lineIndex != rhs.lineIndex {
      return lhs.lineIndex < rhs.lineIndex
    }
    return lhs.characterIndex < rhs.characterIndex
  }
}

/// Active interactive text selection (anchor where drag started, focus at live end).
nonisolated struct AnnotateTextSelection: Equatable, Sendable {
  var anchor: AnnotateTextCursorPosition
  var focus: AnnotateTextCursorPosition

  var start: AnnotateTextCursorPosition { min(anchor, focus) }
  var end: AnnotateTextCursorPosition { max(anchor, focus) }
  var isEmpty: Bool { anchor == focus }
}

/// One recognized line of selectable text, in image-point coordinates (bottom-left origin).
nonisolated struct AnnotateSelectableTextLine: Equatable, Sendable {
  let text: String
  let bounds: CGRect
  /// Per-grapheme (`Character`) bounding rects, 1-to-1 with `Array(text)`.
  let characterRects: [CGRect]
  let isVertical: Bool

  var characterCount: Int { characterRects.count }

  init(text: String, bounds: CGRect, characterRects: [CGRect]) {
    self.text = text
    self.bounds = bounds.standardized
    self.characterRects = characterRects
    self.isVertical = bounds.height > bounds.width * 2.0 && characterRects.count >= 2
  }
}

/// Immutable, reading-ordered collection of selectable text lines for one image.
nonisolated struct AnnotateInteractiveTextLayout: Equatable, Sendable {
  let lines: [AnnotateSelectableTextLine]

  static let empty = AnnotateInteractiveTextLayout(lines: [])

  var isEmpty: Bool { lines.isEmpty }

  // MARK: - Visible Range Filtering

  func visibleCharacterRange(
    for lineIndex: Int,
    visibleBounds: CGRect?
  ) -> Range<Int>? {
    guard lines.indices.contains(lineIndex) else { return nil }
    let line = lines[lineIndex]
    guard line.characterCount > 0 else { return nil }
    guard let visibleBounds else {
      return 0..<line.characterCount
    }
    guard line.bounds.intersects(visibleBounds) else { return nil }
    // Fast path: uncropped images and interior lines skip per-character intersection scans.
    if visibleBounds.contains(line.bounds) {
      return 0..<line.characterCount
    }

    var firstVisible: Int?
    var lastVisible: Int?
    for (index, rect) in line.characterRects.enumerated() where rect.intersects(visibleBounds) {
      if firstVisible == nil { firstVisible = index }
      lastVisible = index
    }
    guard let start = firstVisible, let end = lastVisible else { return nil }
    return start..<(end + 1)
  }

  private func visibleLineRect(
    for lineIndex: Int,
    range: Range<Int>,
    visibleBounds: CGRect?
  ) -> CGRect {
    let line = lines[lineIndex]
    if range.lowerBound == 0 && range.upperBound == line.characterCount {
      if let visibleBounds, !visibleBounds.contains(line.bounds) {
        return line.bounds.intersection(visibleBounds)
      }
      return line.bounds
    }
    let rect = spanRect(for: line, range: range)
    if let visibleBounds {
      return rect.intersection(visibleBounds)
    }
    return rect
  }

  // MARK: - Hit Testing

  /// Whether `point` hovers directly over selectable text (drives the I-beam cursor).
  func containsText(
    at point: CGPoint,
    visibleBounds: CGRect? = nil,
    tolerance: CGFloat = 3
  ) -> Bool {
    if let visibleBounds, !visibleBounds.insetBy(dx: -tolerance, dy: -tolerance).contains(point) {
      return false
    }
    for index in lines.indices {
      let line = lines[index]
      // Coarse O(1) reject before inspecting visible character slices.
      guard line.bounds.insetBy(dx: -tolerance, dy: -tolerance).contains(point) else { continue }
      guard let range = visibleCharacterRange(for: index, visibleBounds: visibleBounds) else { continue }
      let rect = visibleLineRect(for: index, range: range, visibleBounds: visibleBounds)
      if !rect.isNull && rect.insetBy(dx: -tolerance, dy: -tolerance).contains(point) {
        return true
      }
    }
    return false
  }

  /// Redaction needs a direct hit. A nearest-caret match could hide the wrong word
  /// when a user clicks the gap between two values in a form.
  func redactionBounds(at point: CGPoint, wholeLine: Bool, visibleBounds: CGRect) -> CGRect? {
    guard visibleBounds.contains(point),
          let line = lines.first(where: { $0.bounds.contains(point) }) else { return nil }
    let target: CGRect
    if wholeLine {
      target = line.bounds
    } else {
      guard let index = line.characterRects.firstIndex(where: { $0.contains(point) }),
            line.characterCount == line.text.count,
            !line.text[line.text.index(line.text.startIndex, offsetBy: index)].isWhitespace else { return nil }
      let range = wordCharacterRange(in: line.text, around: index)
      target = spanRect(for: line, range: range)
    }

    // Vision's tight glyph boxes can omit antialiased edges and descenders.
    let thickness = line.isVertical ? line.bounds.width : line.bounds.height
    let padding = max(1, min(3, thickness * 0.12))
    // Vision often places a word box partly inside the preceding space. Limit
    // the extra padding there so the next word stays legible on small screens.
    var padded = target.insetBy(dx: -padding, dy: -padding)
    if !wholeLine && !line.isVertical {
      if target.minX > line.bounds.minX + padding {
        padded.origin.x += padding - 1
        padded.size.width -= padding - 1
      }
      if target.maxX < line.bounds.maxX - padding {
        padded.size.width -= padding - 1
      }
    }
    let cover = padded.intersection(visibleBounds)
    return cover.isEmpty ? nil : cover
  }

  /// Closest caret position to `point`. Pass a finite `maxDistance` on mouse-down
  /// so clicks in empty margins clear the selection; pass `nil` while dragging so
  /// selection tracks smoothly across whitespace and line breaks.
  func nearestPosition(
    to point: CGPoint,
    visibleBounds: CGRect? = nil,
    maxDistance: CGFloat? = nil
  ) -> AnnotateTextCursorPosition? {
    guard let (lineIndex, range) = bestLine(
      for: point,
      visibleBounds: visibleBounds,
      maxDistance: maxDistance
    ) else {
      return nil
    }
    let charIndex = caretIndex(in: lines[lineIndex], visibleRange: range, for: point)
    return AnnotateTextCursorPosition(lineIndex: lineIndex, characterIndex: charIndex)
  }

  /// Word selection for double-click at `point`.
  func wordSelection(
    at point: CGPoint,
    visibleBounds: CGRect? = nil,
    tolerance: CGFloat = 4
  ) -> AnnotateTextSelection? {
    guard let (lineIndex, visibleRange) = bestLine(
      for: point,
      visibleBounds: visibleBounds,
      maxDistance: tolerance
    ) else {
      return nil
    }
    let line = lines[lineIndex]
    guard let hitChar = characterIndex(in: line, visibleRange: visibleRange, for: point) else {
      return nil
    }
    let wordRange = wordCharacterRange(in: line.text, around: hitChar)
    let clampedLower = max(wordRange.lowerBound, visibleRange.lowerBound)
    let clampedUpper = min(wordRange.upperBound, visibleRange.upperBound)
    guard clampedLower < clampedUpper else { return nil }
    return AnnotateTextSelection(
      anchor: AnnotateTextCursorPosition(lineIndex: lineIndex, characterIndex: clampedLower),
      focus: AnnotateTextCursorPosition(lineIndex: lineIndex, characterIndex: clampedUpper)
    )
  }

  /// Full-line selection for triple-click at `point`.
  func lineSelection(
    at point: CGPoint,
    visibleBounds: CGRect? = nil,
    tolerance: CGFloat = 4
  ) -> AnnotateTextSelection? {
    guard let (lineIndex, visibleRange) = bestLine(
      for: point,
      visibleBounds: visibleBounds,
      maxDistance: tolerance
    ) else {
      return nil
    }
    return AnnotateTextSelection(
      anchor: AnnotateTextCursorPosition(lineIndex: lineIndex, characterIndex: visibleRange.lowerBound),
      focus: AnnotateTextCursorPosition(lineIndex: lineIndex, characterIndex: visibleRange.upperBound)
    )
  }

  /// Selects all visible recognized text (⌘A).
  func selectAll(visibleBounds: CGRect? = nil) -> AnnotateTextSelection? {
    var firstVisible: (Int, Range<Int>)?
    var lastVisible: (Int, Range<Int>)?
    for index in lines.indices {
      guard let range = visibleCharacterRange(for: index, visibleBounds: visibleBounds) else { continue }
      if firstVisible == nil { firstVisible = (index, range) }
      lastVisible = (index, range)
    }
    guard let first = firstVisible, let last = lastVisible else { return nil }
    return AnnotateTextSelection(
      anchor: AnnotateTextCursorPosition(lineIndex: first.0, characterIndex: first.1.lowerBound),
      focus: AnnotateTextCursorPosition(lineIndex: last.0, characterIndex: last.1.upperBound)
    )
  }

  /// Expands an anchor-to-focus drag to whole-word boundaries (double-click drag).
  func expandedWordSelection(
    anchorWord: AnnotateTextSelection,
    draggingTo point: CGPoint,
    visibleBounds: CGRect? = nil
  ) -> AnnotateTextSelection {
    guard let (lineIndex, visibleRange) = bestLine(
      for: point,
      visibleBounds: visibleBounds,
      maxDistance: nil
    ) else {
      return anchorWord
    }
    let line = lines[lineIndex]
    guard let hitChar = characterIndex(in: line, visibleRange: visibleRange, for: point) else {
      return anchorWord
    }
    let wordRange = wordCharacterRange(in: line.text, around: hitChar)
    let lower = AnnotateTextCursorPosition(
      lineIndex: lineIndex,
      characterIndex: max(wordRange.lowerBound, visibleRange.lowerBound)
    )
    let upper = AnnotateTextCursorPosition(
      lineIndex: lineIndex,
      characterIndex: min(wordRange.upperBound, visibleRange.upperBound)
    )
    if upper <= anchorWord.start {
      return AnnotateTextSelection(anchor: anchorWord.end, focus: lower)
    }
    if lower >= anchorWord.end {
      return AnnotateTextSelection(anchor: anchorWord.start, focus: upper)
    }
    return anchorWord
  }

  /// Expands an anchor-to-focus drag to full-line boundaries (triple-click drag).
  func expandedLineSelection(
    anchorLine: AnnotateTextSelection,
    draggingTo point: CGPoint,
    visibleBounds: CGRect? = nil
  ) -> AnnotateTextSelection {
    guard let (lineIndex, visibleRange) = bestLine(
      for: point,
      visibleBounds: visibleBounds,
      maxDistance: nil
    ) else {
      return anchorLine
    }
    let lower = AnnotateTextCursorPosition(lineIndex: lineIndex, characterIndex: visibleRange.lowerBound)
    let upper = AnnotateTextCursorPosition(lineIndex: lineIndex, characterIndex: visibleRange.upperBound)
    if upper <= anchorLine.start {
      return AnnotateTextSelection(anchor: anchorLine.end, focus: lower)
    }
    if lower >= anchorLine.end {
      return AnnotateTextSelection(anchor: anchorLine.start, focus: upper)
    }
    return anchorLine
  }

  // MARK: - Highlight Rects & Selected String

  /// Smooth, uniform-height highlight rects in image-point coordinates.
  func highlightRects(
    for selection: AnnotateTextSelection,
    visibleBounds: CGRect? = nil
  ) -> [CGRect] {
    guard !selection.isEmpty, !lines.isEmpty else { return [] }
    let start = selection.start
    let end = selection.end
    let lowLine = max(0, min(start.lineIndex, lines.count - 1))
    let highLine = max(0, min(end.lineIndex, lines.count - 1))
    guard lowLine <= highLine else { return [] }

    var rects: [CGRect] = []
    for lineIndex in lowLine...highLine {
      guard let visibleRange = visibleCharacterRange(for: lineIndex, visibleBounds: visibleBounds) else {
        continue
      }
      let line = lines[lineIndex]
      let rawLower = lineIndex == start.lineIndex ? start.characterIndex : 0
      let rawUpper = lineIndex == end.lineIndex ? end.characterIndex : line.characterCount
      let lower = max(rawLower, visibleRange.lowerBound)
      let upper = min(rawUpper, visibleRange.upperBound)
      guard lower < upper else { continue }

      var rect = spanRect(for: line, range: lower..<upper)
      if let visibleBounds {
        rect = rect.intersection(visibleBounds)
      }
      if !rect.isNull, rect.width > 0.1, rect.height > 0.1 {
        rects.append(rect)
      }
    }
    return rects
  }

  /// Extracts the selected text in reading order, preserving same-row spaces and line breaks.
  func selectedText(
    for selection: AnnotateTextSelection,
    visibleBounds: CGRect? = nil
  ) -> String {
    guard !selection.isEmpty, !lines.isEmpty else { return "" }
    let start = selection.start
    let end = selection.end
    let lowLine = max(0, min(start.lineIndex, lines.count - 1))
    let highLine = max(0, min(end.lineIndex, lines.count - 1))
    guard lowLine <= highLine else { return "" }

    var output = ""
    var previousBounds: CGRect?

    for lineIndex in lowLine...highLine {
      guard let visibleRange = visibleCharacterRange(for: lineIndex, visibleBounds: visibleBounds) else {
        continue
      }
      let line = lines[lineIndex]
      let rawLower = lineIndex == start.lineIndex ? start.characterIndex : 0
      let rawUpper = lineIndex == end.lineIndex ? end.characterIndex : line.characterCount
      let lower = max(rawLower, visibleRange.lowerBound)
      let upper = min(rawUpper, visibleRange.upperBound)
      guard lower < upper else { continue }

      let chars = Array(line.text)
      guard upper <= chars.count else { continue }
      let slice = String(chars[lower..<upper])
      guard !slice.isEmpty else { continue }

      let currentBounds = line.bounds
      if let prev = previousBounds {
        if Self.isSameVisualRow(prev, currentBounds) && currentBounds.minX >= prev.minX - 2 {
          if !output.hasSuffix(" ") && !slice.hasPrefix(" ") {
            output.append(" ")
          }
        } else {
          output.append("\n")
        }
      }
      output.append(slice)
      previousBounds = currentBounds
    }

    return output
  }

  // MARK: - Reading Order

  /// Deterministic row-bucket sort (top → bottom, left → right within each visual row).
  /// Avoids non-transitive comparator crashes on multi-column layouts.
  static func sortInReadingOrder(_ lines: [AnnotateSelectableTextLine]) -> [AnnotateSelectableTextLine] {
    guard lines.count > 1 else { return lines }
    let byMidY = lines.sorted { lhs, rhs in
      if lhs.bounds.midY != rhs.bounds.midY {
        return lhs.bounds.midY > rhs.bounds.midY
      }
      return lhs.bounds.minX < rhs.bounds.minX
    }

    struct VisualRow {
      var lines: [AnnotateSelectableTextLine]
      var anchorMidY: CGFloat
      var maxHeight: CGFloat
    }

    var rows: [VisualRow] = []
    for line in byMidY {
      if var last = rows.last,
         abs(line.bounds.midY - last.anchorMidY) <= max(last.maxHeight, line.bounds.height) * 0.55 {
        last.lines.append(line)
        let count = CGFloat(last.lines.count)
        last.anchorMidY = (last.anchorMidY * (count - 1) + line.bounds.midY) / count
        last.maxHeight = max(last.maxHeight, line.bounds.height)
        rows[rows.count - 1] = last
      } else {
        rows.append(VisualRow(lines: [line], anchorMidY: line.bounds.midY, maxHeight: line.bounds.height))
      }
    }

    return rows.flatMap { row in
      row.lines.sorted { lhs, rhs in
        if lhs.bounds.minX != rhs.bounds.minX {
          return lhs.bounds.minX < rhs.bounds.minX
        }
        return lhs.bounds.midY > rhs.bounds.midY
      }
    }
  }

  private static func isSameVisualRow(_ lhs: CGRect, _ rhs: CGRect) -> Bool {
    abs(lhs.midY - rhs.midY) <= max(lhs.height, rhs.height) * 0.55
  }

  // MARK: - Internal Geometry Helpers

  private func spanRect(for line: AnnotateSelectableTextLine, range: Range<Int>) -> CGRect {
    guard !range.isEmpty else { return .zero }
    if line.isVertical {
      var minY = CGFloat.greatestFiniteMagnitude
      var maxY = -CGFloat.greatestFiniteMagnitude
      for idx in range {
        let rect = line.characterRects[idx]
        if rect.minY < minY { minY = rect.minY }
        if rect.maxY > maxY { maxY = rect.maxY }
      }
      return CGRect(
        x: line.bounds.minX,
        y: minY,
        width: line.bounds.width,
        height: max(maxY - minY, 0)
      ).standardized
    }
    var minX = CGFloat.greatestFiniteMagnitude
    var maxX = -CGFloat.greatestFiniteMagnitude
    for idx in range {
      let rect = line.characterRects[idx]
      if rect.minX < minX { minX = rect.minX }
      if rect.maxX > maxX { maxX = rect.maxX }
    }
    return CGRect(
      x: minX,
      y: line.bounds.minY,
      width: max(maxX - minX, 0),
      height: line.bounds.height
    ).standardized
  }

  private func bestLine(
    for point: CGPoint,
    visibleBounds: CGRect?,
    maxDistance: CGFloat?
  ) -> (Int, Range<Int>)? {
    var bestMatch: (index: Int, range: Range<Int>, dy: CGFloat, dx: CGFloat, dist: CGFloat)?

    for index in lines.indices {
      guard let range = visibleCharacterRange(for: index, visibleBounds: visibleBounds) else { continue }
      let rect = visibleLineRect(for: index, range: range, visibleBounds: visibleBounds)
      guard !rect.isNull else { continue }

      let dx = point.x < rect.minX ? rect.minX - point.x : (point.x > rect.maxX ? point.x - rect.maxX : 0)
      let dy = point.y < rect.minY ? rect.minY - point.y : (point.y > rect.maxY ? point.y - rect.maxY : 0)
      let dist = hypot(dx, dy)
      if let maxDistance, dist > maxDistance { continue }

      if let current = bestMatch {
        let onRow = dy == 0
        let currentOnRow = current.dy == 0
        let isBetter: Bool
        if onRow != currentOnRow {
          isBetter = onRow
        } else if onRow {
          isBetter = dx < current.dx
        } else if abs(dy - current.dy) > 1 {
          isBetter = dy < current.dy
        } else {
          isBetter = dx < current.dx
        }
        if isBetter {
          bestMatch = (index, range, dy, dx, dist)
        }
      } else {
        bestMatch = (index, range, dy, dx, dist)
      }
    }

    guard let bestMatch else { return nil }
    return (bestMatch.index, bestMatch.range)
  }

  private func caretIndex(
    in line: AnnotateSelectableTextLine,
    visibleRange: Range<Int>,
    for point: CGPoint
  ) -> Int {
    if line.isVertical {
      for idx in visibleRange {
        if point.y > line.characterRects[idx].midY {
          return idx
        }
      }
      return visibleRange.upperBound
    }

    for idx in visibleRange {
      if point.x < line.characterRects[idx].midX {
        return idx
      }
    }
    return visibleRange.upperBound
  }

  private func characterIndex(
    in line: AnnotateSelectableTextLine,
    visibleRange: Range<Int>,
    for point: CGPoint
  ) -> Int? {
    guard !visibleRange.isEmpty else { return nil }
    var closestIndex = visibleRange.lowerBound
    var closestDistance = CGFloat.greatestFiniteMagnitude

    for idx in visibleRange {
      let rect = line.characterRects[idx]
      let dx = point.x < rect.minX ? rect.minX - point.x : (point.x > rect.maxX ? point.x - rect.maxX : 0)
      let dy = point.y < rect.minY ? rect.minY - point.y : (point.y > rect.maxY ? point.y - rect.maxY : 0)
      let dist = hypot(dx, dy)
      if dist < closestDistance {
        closestDistance = dist
        closestIndex = idx
        if dist == 0 { break }
      }
    }
    return closestIndex
  }

  private func wordCharacterRange(in text: String, around characterOffset: Int) -> Range<Int> {
    let chars = Array(text)
    guard chars.indices.contains(characterOffset) else {
      return 0..<chars.count
    }

    // Use ICU word segmentation so English, Vietnamese, and CJK work natively.
    let targetIndex = text.index(text.startIndex, offsetBy: characterOffset)
    var matchedRange: Range<Int>?
    text.enumerateSubstrings(in: text.startIndex..<text.endIndex, options: [.byWords, .substringNotRequired]) { _, range, _, stop in
      if range.contains(targetIndex) {
        let lower = text.distance(from: text.startIndex, to: range.lowerBound)
        let upper = text.distance(from: text.startIndex, to: range.upperBound)
        matchedRange = lower..<upper
        stop = true
      }
    }
    if let matchedRange {
      return matchedRange
    }

    // Non-word character (whitespace or punctuation/symbol): select contiguous run of same kind.
    let isWhitespace = chars[characterOffset].isWhitespace
    var lower = characterOffset
    var upper = characterOffset + 1
    while lower > 0 && chars[lower - 1].isWhitespace == isWhitespace && !chars[lower - 1].isLetter && !chars[lower - 1].isNumber {
      lower -= 1
    }
    while upper < chars.count && chars[upper].isWhitespace == isWhitespace && !chars[upper].isLetter && !chars[upper].isNumber {
      upper += 1
    }
    return lower..<upper
  }
}

// MARK: - Vision Detector

/// Thread-safe cooperative cancellation token checked before and during Vision
/// work on `OCRWorkQueue` so stale background warm-ups exit immediately.
nonisolated final class InteractiveTextCancellationFlag: @unchecked Sendable {
  private let lock = NSLock()
  private var cancelled = false

  var isCancelled: Bool {
    lock.lock()
    defer { lock.unlock() }
    return cancelled
  }

  func cancel() {
    lock.lock()
    cancelled = true
    lock.unlock()
  }
}

nonisolated enum AnnotateInteractiveTextDetector {
  private static let minimumConfidence: Float = 0.2

  /// Runs Vision text recognition off the main actor and returns character-level
  /// selectable geometry in image points (bottom-left origin).
  ///
  /// Pass `qos: .utility` for background warm-ups so interactive UI work and
  /// user-initiated OCR always preempt it.
  static func detect(
    in image: CGImage,
    imagePointSize: CGSize,
    preferredLanguageIdentifier: String?,
    qos: DispatchQoS = .unspecified,
    cancellationFlag: InteractiveTextCancellationFlag? = nil
  ) async throws -> AnnotateInteractiveTextLayout {
    guard image.width > 2, image.height > 2,
          imagePointSize.width > 0, imagePointSize.height > 0 else {
      return .empty
    }
    if cancellationFlag?.isCancelled == true || Task.isCancelled {
      throw CancellationError()
    }

    let request = OCRRequest(
      image: image,
      preferredLanguageIdentifier: preferredLanguageIdentifier,
      contentType: .interfaceText
    )
    let profile = VisionOCRProfile.resolve(for: request)
    let configuration = profile.recognitionConfiguration

    return try await OCRWorkQueue.run(qos: qos) {
      if cancellationFlag?.isCancelled == true { throw CancellationError() }

      let normalized = VisionOCRWorker.normalizedImageForVision(image)
      if cancellationFlag?.isCancelled == true { throw CancellationError() }

      let visionImage = normalized ?? image
      let wasNormalized = normalized != nil

      let observations: [VNRecognizedTextObservation]
      do {
        observations = try performRecognition(on: visionImage, configuration: configuration)
      } catch {
        if cancellationFlag?.isCancelled == true { throw CancellationError() }
        // Fall back to `.fast` when `.accurate` hits a Neural Engine / model-load error.
        if OCREngineFailure.matches(error, imageWasNormalized: wasNormalized),
           !configuration.usesFastRecognition {
          observations = try performRecognition(on: visionImage, configuration: configuration.fastFallback)
        } else {
          throw error
        }
      }

      if cancellationFlag?.isCancelled == true { throw CancellationError() }

      var rawLines: [AnnotateSelectableTextLine] = []
      rawLines.reserveCapacity(observations.count)
      for observation in observations {
        if cancellationFlag?.isCancelled == true { throw CancellationError() }
        if let line = buildLine(from: observation, imagePointSize: imagePointSize) {
          rawLines.append(line)
        }
      }
      return AnnotateInteractiveTextLayout(
        lines: AnnotateInteractiveTextLayout.sortInReadingOrder(rawLines)
      )
    }
  }

  private static func performRecognition(
    on image: CGImage,
    configuration: VisionRecognitionConfiguration
  ) throws -> [VNRecognizedTextObservation] {
    let request = VNRecognizeTextRequest()
    configuration.configure(request)
    let handler = VNImageRequestHandler(cgImage: image, options: [:])
    try handler.perform([request])
    return request.results ?? []
  }

  private static func buildLine(
    from observation: VNRecognizedTextObservation,
    imagePointSize: CGSize
  ) -> AnnotateSelectableTextLine? {
    guard observation.confidence >= minimumConfidence,
          let candidate = observation.topCandidates(1).first else {
      return nil
    }
    let text = candidate.string
    guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
      return nil
    }

    let lineBounds = imagePointRect(fromVisionBox: observation.boundingBox, imagePointSize: imagePointSize)
    guard lineBounds.width > 0.5, lineBounds.height > 0.5 else { return nil }

    let characterRects = buildCharacterRects(
      for: candidate,
      text: text,
      lineBounds: lineBounds,
      imagePointSize: imagePointSize
    )
    guard !characterRects.isEmpty else { return nil }
    return AnnotateSelectableTextLine(text: text, bounds: lineBounds, characterRects: characterRects)
  }

  static func buildCharacterRects(
    for candidate: VNRecognizedText,
    text: String,
    lineBounds: CGRect,
    imagePointSize: CGSize
  ) -> [CGRect] {
    var optionalRects: [CGRect?] = []
    optionalRects.reserveCapacity(text.count)

    var index = text.startIndex
    while index < text.endIndex {
      let nextIndex = text.index(after: index)
      if let box = try? candidate.boundingBox(for: index..<nextIndex) {
        let raw = imagePointRect(fromVisionBox: box.boundingBox, imagePointSize: imagePointSize)
        let clamped = raw.intersection(lineBounds)
        if !clamped.isNull && clamped.width > 0.1 && clamped.height > 0.1 {
          optionalRects.append(clamped)
        } else {
          optionalRects.append(nil)
        }
      } else {
        optionalRects.append(nil)
      }
      index = nextIndex
    }

    return fillMissingCharacterRects(optionalRects, in: lineBounds)
  }

  /// Fills missing character boxes (typically spaces) by interpolating smoothly
  /// between adjacent known character boxes inside `lineBounds`.
  static func fillMissingCharacterRects(
    _ optionalRects: [CGRect?],
    in lineBounds: CGRect
  ) -> [CGRect] {
    let count = optionalRects.count
    guard count > 0 else { return [] }
    let isVertical = lineBounds.height > lineBounds.width * 2.0 && count >= 2

    var resolved = [CGRect](repeating: lineBounds, count: count)
    var i = 0
    while i < count {
      if let rect = optionalRects[i] {
        resolved[i] = rect
        i += 1
        continue
      }

      let runStart = i
      while i < count && optionalRects[i] == nil {
        i += 1
      }
      let runEnd = i // exclusive
      let runLength = CGFloat(runEnd - runStart)

      if isVertical {
        let topY = runStart > 0 ? (optionalRects[runStart - 1]?.minY ?? lineBounds.maxY) : lineBounds.maxY
        let bottomY = runEnd < count ? (optionalRects[runEnd]?.maxY ?? lineBounds.minY) : lineBounds.minY
        let span = max(topY - bottomY, 0)
        let step = span / runLength
        for offset in 0..<(runEnd - runStart) {
          let yTop = topY - CGFloat(offset) * step
          let yBottom = max(bottomY, yTop - step)
          resolved[runStart + offset] = CGRect(
            x: lineBounds.minX,
            y: yBottom,
            width: lineBounds.width,
            height: max(yTop - yBottom, 0.5)
          )
        }
      } else {
        let leftX = runStart > 0 ? (optionalRects[runStart - 1]?.maxX ?? lineBounds.minX) : lineBounds.minX
        let rightX = runEnd < count ? (optionalRects[runEnd]?.minX ?? lineBounds.maxX) : lineBounds.maxX
        let span = max(rightX - leftX, 0)
        let step = span / runLength
        for offset in 0..<(runEnd - runStart) {
          let xStart = leftX + CGFloat(offset) * step
          resolved[runStart + offset] = CGRect(
            x: xStart,
            y: lineBounds.minY,
            width: max(step, 0.5),
            height: lineBounds.height
          )
        }
      }
    }
    return resolved
  }

  private static func imagePointRect(
    fromVisionBox boundingBox: CGRect,
    imagePointSize: CGSize
  ) -> CGRect {
    CGRect(
      x: boundingBox.minX * imagePointSize.width,
      y: boundingBox.minY * imagePointSize.height,
      width: boundingBox.width * imagePointSize.width,
      height: boundingBox.height * imagePointSize.height
    ).standardized
  }
}
