//
//  L10n+SelectiveRedaction.swift
//  Snapzy
//

import Foundation

extension L10n {
  nonisolated enum SelectiveRedaction {
    static let addresses = string(
      "annotate.redact.addresses",
      defaultValue: "IP addresses",
      comment: "Category for IPv4 and IPv6 addresses"
    )
    static let categories = string(
      "annotate.redact.categories",
      defaultValue: "Data types to redact",
      comment: "Choose which data types automatic redaction covers"
    )
    static let review = string(
      "annotate.redact.review",
      defaultValue: "Check the result before sharing. Detection can miss details.",
      comment: "Note below automatic redaction choices"
    )
    static let empty = string(
      "annotate.redact.empty",
      defaultValue: "Select at least one data type.",
      comment: "Warning when no redaction types are enabled"
    )
  }
}
