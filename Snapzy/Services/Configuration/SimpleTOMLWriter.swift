//
//  SimpleTOMLWriter.swift
//  Snapzy
//
//  Deterministic TOML string helpers for Snapzy configuration export.
//

import Foundation

struct SimpleTOMLWriter {
  private var lines: [String] = []

  var output: String {
    lines.joined(separator: "\n") + "\n"
  }

  mutating func root(_ key: String, _ value: Int) {
    lines.append("\(key) = \(value)")
  }

  mutating func root(_ key: String, _ value: String) {
    lines.append("\(key) = \(quote(value))")
  }

  mutating func section(_ name: String) {
    if !lines.isEmpty, lines.last != "" {
      lines.append("")
    }
    lines.append("[\(name)]")
  }

  mutating func value(_ key: String, _ value: String) {
    lines.append("\(key) = \(quote(value))")
  }

  mutating func value(_ key: String, _ value: Bool) {
    lines.append("\(key) = \(value ? "true" : "false")")
  }

  mutating func value(_ key: String, _ value: Int) {
    lines.append("\(key) = \(value)")
  }

  mutating func value(_ key: String, _ value: Double) {
    let formatted = value.rounded() == value ? String(format: "%.1f", value) : String(value)
    lines.append("\(key) = \(formatted)")
  }

  mutating func stringArray(_ key: String, _ values: [String]) {
    let encoded = values.map(quote).joined(separator: ", ")
    lines.append("\(key) = [\(encoded)]")
  }

  /// Escapes scalar by scalar: string search skips a line break that is followed
  /// by a combining mark, which would leave a raw line break inside the string.
  private func quote(_ value: String) -> String {
    var escaped = String.UnicodeScalarView()
    for scalar in value.unicodeScalars {
      switch scalar {
      case "\\": escaped.append(contentsOf: "\\\\".unicodeScalars)
      case "\"": escaped.append(contentsOf: "\\\"".unicodeScalars)
      case "\r": escaped.append(contentsOf: "\\r".unicodeScalars)
      case "\n": escaped.append(contentsOf: "\\n".unicodeScalars)
      case "\t": escaped.append(contentsOf: "\\t".unicodeScalars)
      default: escaped.append(scalar)
      }
    }
    return "\"\(String(escaped))\""
  }
}
