//
//  SimpleTOMLParser.swift
//  Snapzy
//
//  Small TOML parser for Snapzy config import. It supports comments, nested
//  tables, dotted keys, strings, booleans, numbers, and arrays.
//

import Foundation

/// Lines are scanned as unicode scalars, not Characters: a combining mark, joiner or
/// variation selector next to a quote merges with it into one Character and hides it.
enum SimpleTOMLParser {
  static func parse(_ source: String) throws -> SimpleTOMLDocument {
    var document = SimpleTOMLDocument()
    var currentPath: [String] = []

    // Only CR and LF end a line. `.newlines` also matches U+2028, U+2029, NEL, VT
    // and FF, which are legal inside pasted text and must not cut a string in half.
    // "\r\n" is a single Character, so CRLF files keep correct line numbers.
    let lines = source.split(omittingEmptySubsequences: false) { $0 == "\n" || $0 == "\r" || $0 == "\r\n" }

    for (index, line) in lines.enumerated() {
      let rawLine = String(line)
      let lineNumber = index + 1
      let line = stripComment(from: rawLine).trimmingCharacters(in: .whitespacesAndNewlines)
      guard !line.isEmpty else { continue }

      if line.unicodeScalars.first == "[" {
        guard let content = bracketedContent(of: line), content.unicodeScalars.first != "[" else {
          throw SimpleTOMLError.invalidLine(lineNumber, rawLine)
        }
        let inner = content.trimmingCharacters(in: .whitespacesAndNewlines)
        currentPath = try parseKeyPath(inner)
        try document.ensureTable(at: currentPath, line: lineNumber)
        continue
      }

      let parts = splitAssignment(line)
      guard let keyText = parts.key, let valueText = parts.value else {
        throw SimpleTOMLError.invalidLine(lineNumber, rawLine)
      }

      let keyPath = try currentPath + parseKeyPath(keyText)
      let value = try parseValue(valueText.trimmingCharacters(in: .whitespacesAndNewlines), line: lineNumber)
      try document.set(value, at: keyPath, line: lineNumber)
    }

    return document
  }

  private static func splitAssignment(_ line: String) -> (key: String?, value: String?) {
    var isInString = false
    var isEscaped = false

    let scalars = line.unicodeScalars
    for index in scalars.indices {
      let character = scalars[index]
      if isEscaped {
        isEscaped = false
        continue
      }
      if character == "\\" {
        isEscaped = isInString
        continue
      }
      if character == "\"" {
        isInString.toggle()
        continue
      }
      if character == "=", !isInString {
        let key = String(scalars[..<index]).trimmingCharacters(in: .whitespacesAndNewlines)
        let value = String(scalars[scalars.index(after: index)...])
        return (key, value)
      }
    }

    return (nil, nil)
  }

  private static func stripComment(from line: String) -> String {
    var result = String.UnicodeScalarView()
    var isInString = false
    var isEscaped = false

    for character in line.unicodeScalars {
      if isEscaped {
        result.append(character)
        isEscaped = false
        continue
      }
      if character == "\\" {
        result.append(character)
        isEscaped = isInString
        continue
      }
      if character == "\"" {
        result.append(character)
        isInString.toggle()
        continue
      }
      if character == "#", !isInString {
        break
      }
      result.append(character)
    }

    return String(result)
  }

  private static func parseKeyPath(_ key: String) throws -> [String] {
    var rawParts: [String] = []
    var current = String.UnicodeScalarView()
    var isInString = false
    var isEscaped = false

    for character in key.unicodeScalars {
      if isEscaped {
        current.append(character)
        isEscaped = false
        continue
      }
      if character == "\\" {
        current.append(character)
        isEscaped = isInString
        continue
      }
      if character == "\"" {
        current.append(character)
        isInString.toggle()
        continue
      }
      if character == ".", !isInString {
        rawParts.append(String(current).trimmingCharacters(in: .whitespacesAndNewlines))
        current = String.UnicodeScalarView()
        continue
      }
      if character == "[" || character == "]", !isInString {
        throw SimpleTOMLError.invalidKey(key)
      }
      current.append(character)
    }

    guard !isInString else {
      throw SimpleTOMLError.invalidKey(key)
    }
    rawParts.append(String(current).trimmingCharacters(in: .whitespacesAndNewlines))

    guard !rawParts.isEmpty, rawParts.allSatisfy({ !$0.isEmpty }) else {
      throw SimpleTOMLError.invalidKey(key)
    }
    return try rawParts.map { part in
      guard part.unicodeScalars.contains("\"") else { return part }
      guard let content = quotedContent(of: part) else { throw SimpleTOMLError.invalidKey(key) }
      return unescape(content)
    }
  }

  /// The still-escaped text between the quotes, or `nil` unless `text` is exactly
  /// one quoted string: the first unescaped closing quote must be its last character.
  private static func quotedContent(of text: String) -> String? {
    guard text.unicodeScalars.first == "\"" else { return nil }
    let content = text.unicodeScalars.dropFirst()
    var isEscaped = false

    for index in content.indices {
      if isEscaped {
        isEscaped = false
      } else if content[index] == "\\" {
        isEscaped = true
      } else if content[index] == "\"" {
        return content.index(after: index) == content.endIndex ? String(content[..<index]) : nil
      }
    }
    return nil
  }

  /// The text between a leading `[` and a trailing `]`, or `nil` if either is missing.
  private static func bracketedContent(of text: String) -> String? {
    let scalars = text.unicodeScalars
    guard scalars.count >= 2, scalars.first == "[", scalars.last == "]" else { return nil }
    return String(scalars.dropFirst().dropLast())
  }

  private static func parseValue(_ value: String, line: Int) throws -> SimpleTOMLValue {
    if value.unicodeScalars.first == "\"" {
      guard let content = quotedContent(of: value) else { throw SimpleTOMLError.invalidValue(line, value) }
      return .string(unescape(content))
    }
    if value == "true" { return .bool(true) }
    if value == "false" { return .bool(false) }
    if value.unicodeScalars.first == "[" {
      guard let inner = bracketedContent(of: value) else { throw SimpleTOMLError.invalidValue(line, value) }
      let values = try splitArray(inner, line: line, fullValue: value).map { try parseValue($0, line: line) }
      return .array(values)
    }
    if let intValue = Int(value) { return .integer(intValue) }
    if let doubleValue = Double(value) { return .double(doubleValue) }
    throw SimpleTOMLError.invalidValue(line, value)
  }

  private static func splitArray(_ value: String, line: Int, fullValue: String) throws -> [String] {
    var result: [String] = []
    var current = String.UnicodeScalarView()
    var isInString = false
    var isEscaped = false
    var depth = 0

    for character in value.unicodeScalars {
      if isEscaped {
        current.append(character)
        isEscaped = false
        continue
      }
      if character == "\\" {
        current.append(character)
        isEscaped = isInString
        continue
      }
      if character == "\"" {
        current.append(character)
        isInString.toggle()
        continue
      }
      if character == "[", !isInString { depth += 1 }
      if character == "]", !isInString {
        depth -= 1
        if depth < 0 {
          throw SimpleTOMLError.invalidValue(line, fullValue)
        }
      }
      if character == ",", !isInString, depth == 0 {
        let item = String(current).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !item.isEmpty else { throw SimpleTOMLError.invalidValue(line, fullValue) }
        result.append(item)
        current = String.UnicodeScalarView()
        continue
      }
      current.append(character)
    }

    guard !isInString, depth == 0 else {
      throw SimpleTOMLError.invalidValue(line, fullValue)
    }

    // Empty here means an empty array or one trailing comma; both are valid.
    let item = String(current).trimmingCharacters(in: .whitespacesAndNewlines)
    if !item.isEmpty { result.append(item) }
    return result
  }

  /// Decodes TOML escape sequences in a single left-to-right pass.
  ///
  /// Each `\` is consumed together with the character that follows it, so a
  /// pass can never re-process output produced by an earlier pass. This is the
  /// exact inverse of `SimpleTOMLWriter.quote`, which makes export/import
  /// lossless — a value containing a backslash followed by `n`/`t` (e.g.
  /// `a\nb`) survives the round-trip instead of being turned into a real
  /// newline/tab. Unknown escapes (`\x`) and a trailing backslash are kept
  /// literal.
  private static func unescape(_ value: String) -> String {
    // Scalars, not Characters: a combining mark or joiner after `\n` would
    // otherwise merge with the `n` and hide the escape.
    var result = String.UnicodeScalarView()
    var isEscaped = false
    for scalar in value.unicodeScalars {
      guard isEscaped else {
        if scalar == "\\" { isEscaped = true } else { result.append(scalar) }
        continue
      }
      isEscaped = false
      switch scalar {
      case "\"", "\\": result.append(scalar)
      case "r": result.append("\r")
      case "n": result.append("\n")
      case "t": result.append("\t")
      default:
        result.append("\\")
        result.append(scalar)
      }
    }
    if isEscaped { result.append("\\") }
    return String(result)
  }
}
