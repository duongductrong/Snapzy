//
//  OCRQRPayloadComposer.swift
//  Snapzy
//
//  Builds the plain-text clipboard payload for OCR text plus QR content.
//

import Foundation

enum OCRQRPayloadComposer {
  static func compose(
    recognizedText: String?,
    qrDetections: [QRCodeDetection],
    qrSectionTitle: String
  ) -> String? {
    let text = recognizedText?
      .trimmingCharacters(in: .whitespacesAndNewlines)
      ?? ""

    let qrPayloads = uniquePayloads(from: qrDetections)
      .filter { payload in
        !payload.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
      }
      .filter { payload in
        !containsCompletePayload(payload, in: text)
      }

    if text.isEmpty {
      guard !qrPayloads.isEmpty else { return nil }
      return qrPayloads.count == 1 ? qrPayloads[0] : "\(qrSectionTitle):\n\(qrPayloads.joined(separator: "\n"))"
    }

    guard !qrPayloads.isEmpty else { return text }
    return "\(text)\n\n\(qrSectionTitle):\n\(qrPayloads.joined(separator: "\n"))"
  }

  /// A printed URL or reference number can share a prefix with a different QR value.
  /// Allow surrounding punctuation, but keep the QR value if the token continues.
  private static func containsCompletePayload(_ payload: String, in text: String) -> Bool {
    text.ranges(of: payload).contains { range in
      if let before = text[..<range.lowerBound].unicodeScalars.last,
         before != "<", !before.properties.isWhitespace, !before.properties.isQuotationMark,
         before.properties.generalCategory != .openPunctuation {
        return false
      }
      let suffix = text[range.upperBound...].unicodeScalars.lazy.prefix { !$0.properties.isWhitespace }
      return suffix.allSatisfy { scalar in
        scalar == ">" || scalar.properties.isQuotationMark || scalar.properties.isTerminalPunctuation
          || scalar.properties.generalCategory == .closePunctuation
      }
    }
  }

  private static func uniquePayloads(from detections: [QRCodeDetection]) -> [String] {
    var seen = Set<String>()
    var payloads: [String] = []

    for detection in detections {
      if seen.insert(detection.payload).inserted {
        payloads.append(detection.payload)
      }
    }

    return payloads
  }
}
