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

  mutating func stringPairs(_ key: String, _ pairs: [(String, String)]) {
    let encoded = pairs.map { "[\(quote($0.0)), \(quote($0.1))]" }.joined(separator: ", ")
    lines.append("\(key) = [\(encoded)]")
  }

  /// Escapes byte by byte: string search skips a line break that is followed by a
  /// combining mark, which would leave a raw line break inside the string. Every
  /// escaped character is ASCII, so no byte of a longer UTF-8 sequence can match.
  private func quote(_ value: String) -> String {
    var escaped: [UInt8] = []
    escaped.reserveCapacity(value.utf8.count + 16)
    for byte in value.utf8 {
      switch byte {
      case UInt8(ascii: "\\"): escaped.append(contentsOf: #"\\"#.utf8)
      case UInt8(ascii: "\""): escaped.append(contentsOf: #"\""#.utf8)
      case UInt8(ascii: "\r"): escaped.append(contentsOf: #"\r"#.utf8)
      case UInt8(ascii: "\n"): escaped.append(contentsOf: #"\n"#.utf8)
      case UInt8(ascii: "\t"): escaped.append(contentsOf: #"\t"#.utf8)
      default: escaped.append(byte)
      }
    }
    return "\"\(String(decoding: escaped, as: UTF8.self))\""
  }
}
