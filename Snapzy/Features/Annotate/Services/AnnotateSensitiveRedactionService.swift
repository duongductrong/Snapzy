//
//  AnnotateSensitiveRedactionService.swift
//  Snapzy
//
//  Local OCR + deterministic sensitive-data detection for annotate redaction.
//

import AppKit
import CoreGraphics
import Foundation
import Network
import Vision

enum AnnotateSensitiveDataKind: String, CaseIterable, Sendable {
  case email
  case phoneNumber
  case url
  case ipAddress
  case creditCard
  case paymentCardExpiration
  case paymentCardholderName
  case credential
  case accessToken
  case face
  case person
}

/// What the Vision-based (non-text) auto-redaction looks for.
enum AnnotateVisualRedactionTarget: String, CaseIterable, Sendable {
  case faces
  case people

  var regionKind: AnnotateSensitiveDataKind {
    switch self {
    case .faces: return .face
    case .people: return .person
    }
  }
}

struct AnnotateSensitiveTextMatch: Equatable, Sendable {
  let kind: AnnotateSensitiveDataKind
  let range: NSRange
  let confidence: Float
}

struct AnnotateSensitiveRedactionRegion: Equatable, Sendable {
  let kind: AnnotateSensitiveDataKind
  let bounds: CGRect
  let confidence: Float
}

struct AnnotateSensitiveRedactionResult: Equatable, Sendable {
  let regions: [AnnotateSensitiveRedactionRegion]

  var count: Int {
    regions.count
  }
}

struct AnnotateSensitiveOCRLine: Equatable, Sendable {
  let text: String
  let bounds: CGRect
  let confidence: Float
}

enum AnnotateSensitiveRedactionError: LocalizedError {
  case imageUnavailable
  case textRecognitionFailed
  case visualDetectionFailed

  var errorDescription: String? {
    switch self {
    case .imageUnavailable:
      return "Unable to load image data for sensitive-data detection."
    case .textRecognitionFailed:
      return "Unable to recognize text for sensitive-data detection."
    case .visualDetectionFailed:
      return "Unable to detect faces or people in this image."
    }
  }
}

struct AnnotateSensitiveDataDetector {
  private static let linkAndPhoneDetector = try? NSDataDetector(
    types: NSTextCheckingResult.CheckingType.link.rawValue
      | NSTextCheckingResult.CheckingType.phoneNumber.rawValue
  )

  private static let emailRegex = makeRegex(
    #"\b[A-Z0-9._%+-]+@[A-Z0-9.-]+\.[A-Z]{2,}\b"#,
    options: [.caseInsensitive]
  )
  private static let creditCardRegex = makeRegex(#"\b(?:\d[ -]?){13,19}\b"#)
  private static let groupedCardRegex = makeRegex(#"^\d{4}(?:[ -]\d{4}){2,4}$"#)
  private static let credentialValueRegex = makeRegex(
    #"\b(?:api[_-]?key|api[_-]?secret|access[_-]?token|auth[_-]?token|password|passwd|secret|client[_-]?secret|private[_-]?key)\b\s*[:=]\s*["']?([A-Za-z0-9_./+=:-]{6,})"#,
    options: [.caseInsensitive]
  )
  private static let bearerTokenRegex = makeRegex(
    #"\bAuthorization\s*:\s*Bearer\s+([A-Za-z0-9._~+/=-]{10,})"#,
    options: [.caseInsensitive]
  )
  private static let accessTokenRegexes: [NSRegularExpression] = [
    makeRegex(#"\b(?:AKIA|ASIA)[0-9A-Z]{16}\b"#),
    makeRegex(#"\bgh[pousr]_[A-Za-z0-9_]{20,}\b"#),
    makeRegex(#"\bxox[baprs]-[A-Za-z0-9-]{10,}\b"#),
    makeRegex(#"\b(?:sk|pk)_(?:live|test)_[A-Za-z0-9]{16,}\b"#),
    makeRegex(#"\bsk-[A-Za-z0-9]{20,}\b"#),
    makeRegex(#"\beyJ[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]{8,}\b"#)
  ]

  // Find candidates only. Network.framework validates the octets, compressed
  // IPv6 notation and IPv4-mapped addresses. A port or prefix is not part of an IP.
  private static let ipCandidate = makeRegex(
    #"(?<![\w.:])(?:[0-9a-fA-F]{0,4}:){2,8}(?:[0-9]{1,3}(?:\.[0-9]{1,3}){3}|[0-9a-fA-F]{0,4})(?![\w:]|\.\d)|(?<![\w.])(?:[0-9]{1,3}\.){3}[0-9]{1,3}(?!\w|\.\d)"#
  )

  func detect(
    in text: String,
    categories: Set<SensitiveDataCategory> = Set(SensitiveDataCategory.allCases)
  ) -> [AnnotateSensitiveTextMatch] {
    guard !text.isEmpty else { return [] }
    let fullRange = NSRange(text.startIndex..<text.endIndex, in: text)
    var matches: [AnnotateSensitiveTextMatch] = []

    appendNSDataDetectorMatches(in: text, fullRange: fullRange, to: &matches)
    appendRegexMatches(Self.emailRegex, kind: .email, confidence: 0.94, in: text, fullRange: fullRange, to: &matches)
    appendCreditCardMatches(in: text, fullRange: fullRange, to: &matches)
    appendCapturedRegexMatches(
      Self.credentialValueRegex,
      kind: .credential,
      confidence: 0.96,
      in: text,
      fullRange: fullRange,
      to: &matches
    )
    appendCapturedRegexMatches(
      Self.bearerTokenRegex,
      kind: .accessToken,
      confidence: 0.97,
      in: text,
      fullRange: fullRange,
      to: &matches
    )

    for regex in Self.accessTokenRegexes {
      appendRegexMatches(regex, kind: .accessToken, confidence: 0.98, in: text, fullRange: fullRange, to: &matches)
    }

    let addresses = Self.addressRanges(in: text)

    // Classify before filtering. NSDataDetector reports some payment cards
    // and dotted addresses as phone numbers, even with those types unchecked.
    let stronger = matches.filter { $0.kind != .phoneNumber }.map(\.range) + addresses
    var selected: [AnnotateSensitiveTextMatch] = []
    for match in matches where categories.contains(SensitiveDataCategory(match.kind)) {
      if match.kind == .phoneNumber, stronger.contains(where: match.range.intersects) { continue }
      if match.kind == .url, !categories.contains(.ipAddresses), !addresses.isEmpty,
         let host = Self.literalHost(in: text, link: match.range), addresses.contains(host) {
        // Only the host may remain visible. A password, path or query can
        // itself look like an address and still belong to a selected link.
        let prefix = NSRange(location: match.range.location, length: host.location - match.range.location)
        let suffix = NSRange(location: NSMaxRange(host), length: NSMaxRange(match.range) - NSMaxRange(host))
        for range in [prefix, suffix] where range.length > 0 {
          selected.append(.init(kind: .url, range: range, confidence: match.confidence))
        }
      } else {
        selected.append(match)
      }
    }
    if categories.contains(.ipAddresses) {
      for range in addresses where !selected.contains(where: {
        $0.kind == .url && NSIntersectionRange($0.range, range) == range
      }) {
        selected.append(.init(kind: .ipAddress, range: range, confidence: 0.99))
      }
    }
    return selected.sorted {
      if $0.range.location == $1.range.location {
        return $0.range.length < $1.range.length
      }
      return $0.range.location < $1.range.location
    }
  }

  private static func literalHost(in text: String, link: NSRange) -> NSRange? {
    let raw = text.nsSubstring(with: link)
    let prefix = raw.contains("://") ? "" : "//"
    let source = prefix + raw
    guard let parts = URLComponents(string: source), parts.string == source,
          let range = parts.rangeOfHost else { return nil }
    var host = NSRange(range, in: source)
    if source[range].hasPrefix("["), source[range].hasSuffix("]") {
      host.location += 1
      host.length -= 2
    }
    host.location += link.location - prefix.utf16.count
    return host
  }

  static func addressRanges(in text: String) -> [NSRange] {
    let fullRange = NSRange(text.startIndex..<text.endIndex, in: text)
    return ipCandidate.matches(in: text, range: fullRange).compactMap { match in
      let value = text.nsSubstring(with: match.range)
      return IPv4Address(value) != nil || IPv6Address(value) != nil ? match.range : nil
    }
  }

  private func appendNSDataDetectorMatches(
    in text: String,
    fullRange: NSRange,
    to matches: inout [AnnotateSensitiveTextMatch]
  ) {
    guard let detector = Self.linkAndPhoneDetector else { return }

    detector.enumerateMatches(in: text, options: [], range: fullRange) { result, _, _ in
      guard let result else { return }
      switch result.resultType {
      case .link:
        if result.url?.scheme?.lowercased() == "mailto" {
          appendUnique(.init(kind: .email, range: result.range, confidence: 0.93), to: &matches)
        } else {
          appendUnique(.init(kind: .url, range: result.range, confidence: 0.88), to: &matches)
        }
      case .phoneNumber:
        appendUnique(.init(kind: .phoneNumber, range: result.range, confidence: 0.82), to: &matches)
      default:
        break
      }
    }
  }

  private func appendRegexMatches(
    _ regex: NSRegularExpression,
    kind: AnnotateSensitiveDataKind,
    confidence: Float,
    in text: String,
    fullRange: NSRange,
    to matches: inout [AnnotateSensitiveTextMatch]
  ) {
    regex.enumerateMatches(in: text, options: [], range: fullRange) { result, _, _ in
      guard let result else { return }
      appendUnique(.init(kind: kind, range: result.range, confidence: confidence), to: &matches)
    }
  }

  private func appendCapturedRegexMatches(
    _ regex: NSRegularExpression,
    kind: AnnotateSensitiveDataKind,
    confidence: Float,
    in text: String,
    fullRange: NSRange,
    to matches: inout [AnnotateSensitiveTextMatch]
  ) {
    regex.enumerateMatches(in: text, options: [], range: fullRange) { result, _, _ in
      guard let result, result.numberOfRanges > 1 else { return }
      let valueRange = result.range(at: 1)
      guard valueRange.location != NSNotFound, valueRange.length > 0 else { return }
      appendUnique(.init(kind: kind, range: valueRange, confidence: confidence), to: &matches)
    }
  }

  private func appendCreditCardMatches(
    in text: String,
    fullRange: NSRange,
    to matches: inout [AnnotateSensitiveTextMatch]
  ) {
    Self.creditCardRegex.enumerateMatches(in: text, options: [], range: fullRange) { result, _, _ in
      guard let result else { return }
      let candidate = text.nsSubstring(with: result.range)
      let digits = candidate.filter(\.isNumber)
      guard (13...19).contains(digits.count),
            Self.hasPlausiblePaymentCardPrefix(digits),
            Self.passesLuhn(digits) || Self.isGroupedPaymentCardNumber(candidate) else { return }
      appendUnique(.init(kind: .creditCard, range: result.range, confidence: 0.98), to: &matches)
    }
  }

  private func appendUnique(
    _ candidate: AnnotateSensitiveTextMatch,
    to matches: inout [AnnotateSensitiveTextMatch]
  ) {
    if let overlappingIndex = matches.firstIndex(where: {
      SensitiveDataCategory($0.kind) == SensitiveDataCategory(candidate.kind) && $0.range.intersects(candidate.range)
    }) {
      let existing = matches[overlappingIndex]
      if candidate.confidence > existing.confidence || candidate.range.length > existing.range.length {
        matches[overlappingIndex] = candidate
      }
      return
    }
    matches.append(candidate)
  }

  private static func makeRegex(
    _ pattern: String,
    options: NSRegularExpression.Options = []
  ) -> NSRegularExpression {
    do {
      return try NSRegularExpression(pattern: pattern, options: options)
    } catch {
      preconditionFailure("Invalid sensitive-data regex: \(pattern)")
    }
  }

  fileprivate static func isGroupedPaymentCardNumber(_ text: String) -> Bool {
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    let fullRange = NSRange(trimmed.startIndex..<trimmed.endIndex, in: trimmed)
    let digits = trimmed.filter(\.isNumber)
    return groupedCardRegex.firstMatch(in: trimmed, options: [], range: fullRange) != nil
      && hasPlausiblePaymentCardPrefix(digits)
  }

  fileprivate static func hasPlausiblePaymentCardPrefix(_ digits: String) -> Bool {
    guard digits.count >= 2 else { return false }
    let prefix2 = Int(digits.prefix(2)) ?? -1
    let prefix3 = Int(digits.prefix(3)) ?? -1
    let prefix4 = Int(digits.prefix(4)) ?? -1

    return digits.hasPrefix("4")
      || (51...55).contains(prefix2)
      || prefix2 == 34
      || prefix2 == 37
      || (2221...2720).contains(prefix4)
      || digits.hasPrefix("6011")
      || digits.hasPrefix("65")
      || (644...649).contains(prefix3)
      || digits.hasPrefix("35")
      || prefix2 == 30
      || prefix2 == 36
      || prefix2 == 38
      || prefix2 == 39
      || digits.hasPrefix("62")
  }

  fileprivate static func passesLuhn(_ digits: String) -> Bool {
    var sum = 0
    var shouldDouble = false

    for character in digits.reversed() {
      guard let digit = character.wholeNumberValue else { return false }
      var value = digit
      if shouldDouble {
        value *= 2
        if value > 9 { value -= 9 }
      }
      sum += value
      shouldDouble.toggle()
    }

    return sum > 0 && sum.isMultiple(of: 10)
  }
}

final class AnnotateSensitiveRedactionService {
  static let shared = AnnotateSensitiveRedactionService()

  private let detector: AnnotateSensitiveDataDetector

  init(detector: AnnotateSensitiveDataDetector = AnnotateSensitiveDataDetector()) {
    self.detector = detector
  }

  /// Returns regions in annotate image space (bottom-left origin), ready to be
  /// inserted as `AnnotationItem.bounds`.
  /// - Parameter preferredLanguageIdentifier: the user's OCR language, so Vision
  ///   reads e.g. Vietnamese diacritics or CJK the same way Capture Text does.
  func detectRegions(
    in image: NSImage,
    preferredLanguageIdentifier: String? = nil,
    categories: Set<SensitiveDataCategory> = Set(SensitiveDataCategory.allCases.filter(\.isText))
  ) async throws -> AnnotateSensitiveRedactionResult {
    var regions: [AnnotateSensitiveRedactionRegion] = []
    if categories.contains(where: \.isText) {
      regions = try await detectTextRegions(
        in: image, preferredLanguageIdentifier: preferredLanguageIdentifier, categories: categories
      ).regions
    }
    for target in AnnotateVisualRedactionTarget.allCases
    where categories.contains(SensitiveDataCategory(target.regionKind)) {
      try Task.checkCancellation()
      regions += try await detectVisualRegions(in: image, target: target).regions
    }
    return AnnotateSensitiveRedactionResult(regions: regions)
  }

  private func detectTextRegions(
    in image: NSImage,
    preferredLanguageIdentifier: String?,
    categories: Set<SensitiveDataCategory>
  ) async throws -> AnnotateSensitiveRedactionResult {
    guard let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
      throw AnnotateSensitiveRedactionError.imageUnavailable
    }

    let imageSize = image.size.width > 0 && image.size.height > 0
      ? image.size
      : CGSize(width: cgImage.width, height: cgImage.height)
    let detector = detector
    let languageProfile = VisionOCRProfile.resolve(
      for: OCRRequest(image: cgImage, preferredLanguageIdentifier: preferredLanguageIdentifier)
    )
    let recognitionLanguages = languageProfile.recognitionLanguages
    let automaticallyDetectsLanguage = languageProfile.automaticallyDetectsLanguage

    return try await withCheckedThrowingContinuation { continuation in
      DispatchQueue.global(qos: .userInitiated).async {
        let request = VNRecognizeTextRequest { request, error in
          if let error {
            continuation.resume(throwing: error)
            return
          }

          guard let observations = request.results as? [VNRecognizedTextObservation] else {
            continuation.resume(throwing: AnnotateSensitiveRedactionError.textRecognitionFailed)
            return
          }

          // Analysis runs in top-left space (its "below"/row heuristics read
          // downward); the canvas is bottom-left, so flip once at the boundary.
          let regions = Self.annotateRegions(
            fromTopLeftRegions: Self.extractRegions(
              from: observations,
              image: cgImage,
              imageSize: imageSize,
              detector: detector,
              categories: categories
            ),
            imageSize: imageSize
          )
          continuation.resume(returning: AnnotateSensitiveRedactionResult(regions: regions))
        }

        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        request.minimumTextHeight = 0.01
        if !recognitionLanguages.isEmpty {
          request.recognitionLanguages = recognitionLanguages
        }
        if #available(macOS 13.0, *) {
          request.automaticallyDetectsLanguage = automaticallyDetectsLanguage
        }

        do {
          try VNImageRequestHandler(cgImage: cgImage, options: [:]).perform([request])
        } catch {
          continuation.resume(throwing: error)
        }
      }
    }
  }

  /// Detects faces or people with on-device Vision and returns padded regions in
  /// annotate image space (bottom-left origin). No image data leaves the device.
  func detectVisualRegions(
    in image: NSImage,
    target: AnnotateVisualRedactionTarget
  ) async throws -> AnnotateSensitiveRedactionResult {
    guard let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
      throw AnnotateSensitiveRedactionError.imageUnavailable
    }

    let imageSize = image.size.width > 0 && image.size.height > 0
      ? image.size
      : CGSize(width: cgImage.width, height: cgImage.height)

    return try await withCheckedThrowingContinuation { continuation in
      DispatchQueue.global(qos: .userInitiated).async {
        let request: VNImageBasedRequest
        switch target {
        case .faces:
          request = VNDetectFaceRectanglesRequest()
        case .people:
          let humanRequest = VNDetectHumanRectanglesRequest()
          // macOS 12+: full-body boxes. Earlier systems only report upper bodies.
          if #available(macOS 12.0, *) {
            humanRequest.upperBodyOnly = false
          }
          request = humanRequest
        }

        do {
          try VNImageRequestHandler(cgImage: cgImage, options: [:]).perform([request])
        } catch {
          continuation.resume(throwing: error)
          return
        }

        guard let observations = request.results as? [VNDetectedObjectObservation] else {
          continuation.resume(throwing: AnnotateSensitiveRedactionError.visualDetectionFailed)
          return
        }

        let regions = Self.visualRegions(
          fromVisionBoundingBoxes: observations.map { ($0.boundingBox, $0.confidence) },
          target: target,
          imageSize: imageSize
        )
        continuation.resume(returning: AnnotateSensitiveRedactionResult(regions: regions))
      }
    }
  }

  /// Normalized Vision boxes → padded, clamped annotate-space regions (bottom-left origin),
  /// ordered top-to-bottom then left-to-right. Faces get extra room above the box because
  /// Vision's face rectangle stops at the brow line and leaves out forehead and hair.
  static func visualRegions(
    fromVisionBoundingBoxes boxes: [(boundingBox: CGRect, confidence: Float)],
    target: AnnotateVisualRedactionTarget,
    imageSize: CGSize
  ) -> [AnnotateSensitiveRedactionRegion] {
    guard imageSize.width > 0, imageSize.height > 0 else { return [] }
    let imageBounds = CGRect(origin: .zero, size: imageSize)

    return boxes
      .compactMap { box -> AnnotateSensitiveRedactionRegion? in
        let rect = VisionImageGeometry.annotateRect(fromVisionBoundingBox: box.boundingBox, imageSize: imageSize)
        guard rect.width >= 2, rect.height >= 2 else { return nil }

        let padded: CGRect
        switch target {
        case .faces:
          let horizontal = rect.width * 0.2
          let above = rect.height * 0.45
          let below = rect.height * 0.15
          // Annotate space is bottom-left: "above" grows maxY.
          padded = CGRect(
            x: rect.minX - horizontal,
            y: rect.minY - below,
            width: rect.width + horizontal * 2,
            height: rect.height + above + below
          )
        case .people:
          padded = rect.insetBy(dx: -max(4, rect.width * 0.06), dy: -max(4, rect.height * 0.04))
        }

        let clamped = padded.standardized.intersection(imageBounds).standardized
        guard !clamped.isNull, clamped.width >= 2, clamped.height >= 2 else { return nil }
        return AnnotateSensitiveRedactionRegion(kind: target.regionKind, bounds: clamped, confidence: box.confidence)
      }
      .sorted {
        if abs($0.bounds.maxY - $1.bounds.maxY) > 0.5 {
          return $0.bounds.maxY > $1.bounds.maxY
        }
        return $0.bounds.minX < $1.bounds.minX
      }
  }

  /// Top-left image rect (y grows downward), used for the internal analysis only.
  /// Convert with `annotateRegions(fromTopLeftRegions:imageSize:)` before inserting.
  static func imageRect(fromVisionBoundingBox boundingBox: CGRect, imageSize: CGSize) -> CGRect {
    VisionImageGeometry.topLeftRect(fromVisionBoundingBox: boundingBox, imageSize: imageSize)
  }

  /// Top-left analysis regions → annotate canvas regions (bottom-left origin).
  static func annotateRegions(
    fromTopLeftRegions regions: [AnnotateSensitiveRedactionRegion],
    imageSize: CGSize
  ) -> [AnnotateSensitiveRedactionRegion] {
    regions.map { region in
      AnnotateSensitiveRedactionRegion(
        kind: region.kind,
        bounds: VisionImageGeometry.flippedVertically(region.bounds, imageHeight: imageSize.height),
        confidence: region.confidence
      )
    }
  }

  static func contextualRegions(
    from lines: [AnnotateSensitiveOCRLine],
    imageSize: CGSize
  ) -> [AnnotateSensitiveRedactionRegion] {
    let rows = groupedRows(from: lines)
    let cardRegions = rows.flatMap { paymentCardNumberRegions(in: $0, imageSize: imageSize) }
    guard !cardRegions.isEmpty else { return [] }

    return cardRegions
      + paymentCardExpirationRegions(in: lines, imageSize: imageSize)
      + paymentCardholderRegions(in: lines, cardRegions: cardRegions, imageSize: imageSize)
  }

  private static func extractRegions(
    from observations: [VNRecognizedTextObservation],
    image: CGImage,
    imageSize: CGSize,
    detector: AnnotateSensitiveDataDetector,
    categories: Set<SensitiveDataCategory>
  ) -> [AnnotateSensitiveRedactionRegion] {
    let lines = observations.compactMap { observation -> AnnotateSensitiveOCRLine? in
      guard let candidate = observation.topCandidates(1).first else { return nil }
      return AnnotateSensitiveOCRLine(
        text: candidate.string,
        bounds: imageRect(fromVisionBoundingBox: observation.boundingBox, imageSize: imageSize),
        confidence: observation.confidence
      )
    }

    var regions = categories.contains(.paymentCards) ? contextualRegions(from: lines, imageSize: imageSize) : []
    // Accurate Vision reports a whole word for substrings of URLs. Only
    // request character boxes if an address actually shares a word.
    var characterObservations: [VNRecognizedTextObservation]?

    for observation in observations {
      guard let candidate = observation.topCandidates(1).first else { continue }
      let text = candidate.string
      let matches = detector.detect(in: text, categories: categories)
      guard !matches.isEmpty else { continue }

      let lineRect = imageRect(fromVisionBoundingBox: observation.boundingBox, imageSize: imageSize)
      let needsBoundaries = !categories.contains(.ipAddresses) || matches.contains { $0.kind == .ipAddress }
      let ranges = needsBoundaries ? AnnotateSensitiveDataDetector.addressRanges(in: text) : []
      let addresses = ranges.compactMap {
        address -> (range: NSRange, rect: CGRect)? in
        guard let range = Range(address, in: text),
              let box = try? candidate.boundingBox(for: range) else { return nil }
        let coarse = imageRect(fromVisionBoundingBox: box.boundingBox, imageSize: imageSize)
        if text[..<range.lowerBound].last?.isWhitespace == false
          || text[range.upperBound...].first?.isWhitespace == false {
          if characterObservations == nil {
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .fast
            request.usesLanguageCorrection = false
            try? VNImageRequestHandler(cgImage: image).perform([request])
            characterObservations = request.results ?? []
          }
          if let precise = characterBounds(
            of: String(text[range]), in: characterObservations ?? [], near: coarse, imageSize: imageSize
          ) { return (address, precise) }
          // If we cannot separate a URL and its host, keep the full mask
          // rather than exposing a path or credential.
          return nil
        }
        return (address, coarse)
      }
      for match in matches {
        let matchRect: CGRect
        if match.kind == .ipAddress, let address = addresses.first(where: { $0.range == match.range }) {
          matchRect = address.rect
        } else if let range = Range(match.range, in: text),
           let box = try? candidate.boundingBox(for: range) {
          matchRect = imageRect(fromVisionBoundingBox: box.boundingBox, imageSize: imageSize)
        } else {
          guard matchCoversLine(match.range, in: text) else { continue }
          matchRect = lineRect
        }

        var paddedRect = redactionRect(
          forMatchRect: matchRect,
          lineRect: lineRect,
          matchRange: match.range,
          text: text,
          kind: match.kind,
          imageSize: imageSize
        )
        if !categories.contains(.ipAddresses) {
          for address in addresses where !match.range.intersects(address.range) && paddedRect.intersects(address.rect) {
            // Use the visual order for separate words in bidirectional text.
            // Vision gives the entire word for both parts of a split link.
            let before = matchRect.contains(CGPoint(x: address.rect.midX, y: address.rect.midY))
              ? NSMaxRange(match.range) <= address.range.location
              : matchRect.midX < address.rect.midX
            let left = before ? paddedRect.minX : address.rect.maxX
            let right = before ? address.rect.minX : paddedRect.maxX
            paddedRect = CGRect(x: left, y: paddedRect.minY, width: max(0, right - left), height: paddedRect.height)
          }
        }
        guard paddedRect.width > 0, paddedRect.height > 0 else { continue }

        regions.append(
          AnnotateSensitiveRedactionRegion(
            kind: match.kind,
            bounds: paddedRect,
            confidence: min(observation.confidence, match.confidence)
          )
        )
      }
    }

    return mergeOverlappingRegions(regions)
  }

  private static func characterBounds(
    of address: String, in observations: [VNRecognizedTextObservation], near word: CGRect, imageSize: CGSize
  ) -> CGRect? {
    // Fast recognition sometimes inserts spaces between digits and dots.
    let pattern = address.map { NSRegularExpression.escapedPattern(for: String($0)) }.joined(separator: #"\s*"#)
    guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return nil }
    for observation in observations {
      guard imageRect(fromVisionBoundingBox: observation.boundingBox, imageSize: imageSize).intersects(word),
            let candidate = observation.topCandidates(1).first else { continue }
      let text = candidate.string
      for match in regex.matches(in: text, range: NSRange(text.startIndex..<text.endIndex, in: text)) {
        guard let range = Range(match.range, in: text),
              let box = try? candidate.boundingBox(for: range) else { continue }
        let rect = imageRect(fromVisionBoundingBox: box.boundingBox, imageSize: imageSize)
        if word.contains(CGPoint(x: rect.midX, y: rect.midY)) { return rect }
      }
    }
    return nil
  }

  private static func groupedRows(from lines: [AnnotateSensitiveOCRLine]) -> [[AnnotateSensitiveOCRLine]] {
    let sortedLines = lines.sorted {
      if abs($0.bounds.midY - $1.bounds.midY) < 0.5 {
        return $0.bounds.minX < $1.bounds.minX
      }
      return $0.bounds.midY < $1.bounds.midY
    }

    return sortedLines.reduce(into: [[AnnotateSensitiveOCRLine]]()) { rows, line in
      if let index = rows.firstIndex(where: { row in
        let rowBounds = rowBounds(row)
        let tolerance = max(line.bounds.height, rowBounds.height) * 0.85
        return abs(line.bounds.midY - rowBounds.midY) <= tolerance
      }) {
        rows[index].append(line)
      } else {
        rows.append([line])
      }
    }
    .map { $0.sorted { $0.bounds.minX < $1.bounds.minX } }
  }

  private static func paymentCardNumberRegions(
    in row: [AnnotateSensitiveOCRLine],
    imageSize: CGSize
  ) -> [AnnotateSensitiveRedactionRegion] {
    var regions: [AnnotateSensitiveRedactionRegion] = []
    var sequence: [AnnotateSensitiveOCRLine] = []

    func flushSequence() {
      guard !sequence.isEmpty else { return }
      defer { sequence.removeAll() }

      let combinedText = sequence.map(\.text).joined(separator: " ")
      let digits = combinedText.filter(\.isNumber)
      guard (13...19).contains(digits.count),
            AnnotateSensitiveDataDetector.passesLuhn(digits)
              || AnnotateSensitiveDataDetector.isGroupedPaymentCardNumber(combinedText) else { return }

      let bounds = clampedRect(rowBounds(sequence), imageSize: imageSize)
      guard !bounds.isEmpty else { return }
      regions.append(
        AnnotateSensitiveRedactionRegion(
          kind: .creditCard,
          bounds: paddedClampedRect(bounds, kind: .creditCard, imageSize: imageSize),
          confidence: min(sequence.map(\.confidence).min() ?? 0.95, 0.97)
        )
      )
    }

    for line in row {
      if isPaymentCardNumberFragment(line.text) {
        sequence.append(line)
      } else {
        flushSequence()
      }
    }
    flushSequence()

    return regions
  }

  private static func paymentCardExpirationRegions(
    in lines: [AnnotateSensitiveOCRLine],
    imageSize: CGSize
  ) -> [AnnotateSensitiveRedactionRegion] {
    let labels = lines.filter { isExpirationLabel($0.text) }
    guard !labels.isEmpty else { return [] }

    return lines.compactMap { line in
      guard isPaymentCardExpirationValue(line.text),
            labels.contains(where: { isNearbyExpirationLabel($0, value: line) }) else { return nil }

      return AnnotateSensitiveRedactionRegion(
        kind: .paymentCardExpiration,
        bounds: paddedClampedRect(line.bounds, imageSize: imageSize),
        confidence: min(line.confidence, 0.94)
      )
    }
  }

  private static func paymentCardholderRegions(
    in lines: [AnnotateSensitiveOCRLine],
    cardRegions: [AnnotateSensitiveRedactionRegion],
    imageSize: CGSize
  ) -> [AnnotateSensitiveRedactionRegion] {
    guard let lowestCardNumberY = cardRegions.map(\.bounds.maxY).max() else { return [] }
    let cardNumberMinX = cardRegions.map(\.bounds.minX).min() ?? 0
    let leftAlignmentTolerance = max(imageSize.width * 0.12, 48)

    return lines.compactMap { line in
      let normalized = normalizedWords(line.text)
      guard line.bounds.midY > lowestCardNumberY,
            abs(line.bounds.minX - cardNumberMinX) <= leftAlignmentTolerance,
            containsCardholderKeyword(normalized) || looksLikeCardholderName(normalized) else { return nil }

      return AnnotateSensitiveRedactionRegion(
        kind: .paymentCardholderName,
        bounds: paddedClampedRect(line.bounds, imageSize: imageSize),
        confidence: min(line.confidence, 0.92)
      )
    }
  }

  private static func isPaymentCardNumberFragment(_ text: String) -> Bool {
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    let digits = trimmed.filter(\.isNumber)
    guard digits.count >= 4 else { return false }
    return trimmed.allSatisfy { $0.isNumber || $0 == " " || $0 == "-" }
  }

  private static func isPaymentCardExpirationValue(_ text: String) -> Bool {
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    let pattern = #"^(?:0[0-9]|1[0-2]|[0-9]{2})[/-](?:[0-9]{2}|[0-9]{4})$"#
    return trimmed.range(of: pattern, options: .regularExpression) != nil
  }

  private static func isExpirationLabel(_ text: String) -> Bool {
    let normalized = normalizedWords(text)
    return normalized.contains("VALID")
      || normalized.contains("THRU")
      || normalized.contains("EXP")
      || normalized.contains("EXPIRES")
      || normalized.contains("EXPIRY")
  }

  private static func isNearbyExpirationLabel(
    _ label: AnnotateSensitiveOCRLine,
    value: AnnotateSensitiveOCRLine
  ) -> Bool {
    let verticalTolerance = max(label.bounds.height, value.bounds.height) * 2.4
    let sameBand = abs(label.bounds.midY - value.bounds.midY) <= verticalTolerance
    let horizontallyNear = value.bounds.minX >= label.bounds.minX
      && value.bounds.minX - label.bounds.maxX <= max(value.bounds.width * 1.4, 64)
    return sameBand && horizontallyNear
  }

  private static func containsCardholderKeyword(_ text: String) -> Bool {
    text.contains("CARDHOLDER") || text.contains("CARD HOLDER")
  }

  private static func looksLikeCardholderName(_ text: String) -> Bool {
    let excluded: Set<String> = ["BANK", "VALID", "THRU", "MEMBER", "SINCE", "CARD", "NAME"]
    let tokens = text
      .split(separator: " ")
      .map(String.init)
      .filter { !$0.isEmpty }

    guard (2...4).contains(tokens.count),
          tokens.allSatisfy({ token in
            token.count >= 2
              && token.allSatisfy(\.isLetter)
              && !excluded.contains(token)
          }) else { return false }

    return true
  }

  private static func normalizedWords(_ text: String) -> String {
    text
      .uppercased()
      .components(separatedBy: CharacterSet.alphanumerics.inverted)
      .filter { !$0.isEmpty }
      .joined(separator: " ")
  }

  private static func rowBounds(_ lines: [AnnotateSensitiveOCRLine]) -> CGRect {
    lines.reduce(CGRect.null) { $0.union($1.bounds) }.standardized
  }

  private static func clampedRect(_ rect: CGRect, imageSize: CGSize) -> CGRect {
    rect.standardized.intersection(CGRect(origin: .zero, size: imageSize)).standardized
  }

  static func redactionRect(
    forMatchRect matchRect: CGRect,
    lineRect: CGRect,
    matchRange: NSRange,
    text: String,
    kind: AnnotateSensitiveDataKind,
    imageSize: CGSize
  ) -> CGRect {
    let normalizedMatchRect = clampedRect(matchRect, imageSize: imageSize)
    let normalizedLineRect = clampedRect(lineRect, imageSize: imageSize)
    let baseRect = matchCoversLine(matchRange, in: text)
      ? normalizedMatchRect.union(normalizedLineRect).standardized
      : normalizedMatchRect

    let padded = paddedClampedRect(baseRect, kind: kind, imageSize: imageSize)
    guard !matchCoversLine(matchRange, in: text) else { return padded }
    // A full safety margin can cover digits in the next word. Keep the
    // vertical margin and pad only by a fraction of a character on each side.
    let horizontal = min(4, max(1, baseRect.height * 0.10))
    return padded.intersection(CGRect(
      x: baseRect.minX - horizontal, y: padded.minY,
      width: baseRect.width + 2 * horizontal, height: padded.height
    ))
  }

  private static func matchCoversLine(_ range: NSRange, in text: String) -> Bool {
    // Expanding a long match to the entire line can cover a shorter,
    // explicitly excluded neighbour such as an IP address.
    guard let range = Range(range, in: text) else { return false }
    return text[..<range.lowerBound].allSatisfy(\.isWhitespace)
      && text[range.upperBound...].allSatisfy(\.isWhitespace)
  }

  private static func paddedClampedRect(_ rect: CGRect, imageSize: CGSize) -> CGRect {
    let padding = max(4, min(12, max(rect.width, rect.height) * 0.18))
    let padded = rect.insetBy(dx: -padding, dy: -padding).standardized
    let imageBounds = CGRect(origin: .zero, size: imageSize)
    return padded.intersection(imageBounds).standardized
  }

  private static func paddedClampedRect(
    _ rect: CGRect,
    kind: AnnotateSensitiveDataKind,
    imageSize: CGSize
  ) -> CGRect {
    guard kind == .creditCard else {
      return paddedClampedRect(rect, imageSize: imageSize)
    }

    let horizontalPadding = max(8, min(18, rect.width * 0.06))
    let verticalPadding = max(8, min(18, rect.height * 0.85))
    let padded = rect.insetBy(dx: -horizontalPadding, dy: -verticalPadding).standardized
    return clampedRect(padded, imageSize: imageSize)
  }

  private static func mergeOverlappingRegions(
    _ regions: [AnnotateSensitiveRedactionRegion]
  ) -> [AnnotateSensitiveRedactionRegion] {
    regions.reduce(into: []) { merged, region in
      if let index = merged.firstIndex(where: {
        $0.kind == region.kind && $0.bounds.intersects(region.bounds)
          && $0.bounds.intersection(region.bounds).height >= 0.6 * min($0.bounds.height, region.bounds.height)
      }) {
        let existing = merged[index]
        merged[index] = AnnotateSensitiveRedactionRegion(
          kind: existing.kind,
          bounds: existing.bounds.union(region.bounds).standardized,
          confidence: max(existing.confidence, region.confidence)
        )
      } else {
        merged.append(region)
      }
    }
  }
}

private extension NSRange {
  func intersects(_ other: NSRange) -> Bool {
    NSIntersectionRange(self, other).length > 0
  }
}

private extension String {
  func nsSubstring(with range: NSRange) -> String {
    guard let swiftRange = Range(range, in: self) else { return "" }
    return String(self[swiftRange])
  }
}
