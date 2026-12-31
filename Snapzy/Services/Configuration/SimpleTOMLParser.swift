//
//  SimpleTOMLParser.swift
//  Snapzy
//
//  Small TOML parser for Snapzy config import. It supports comments, nested
//  tables, dotted keys, strings, booleans, numbers, and arrays.
//

import Foundation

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

      if line.hasPrefix("[") {
        guard line.hasSuffix("]"), !line.hasPrefix("[[") else {
          throw SimpleTOMLError.invalidLine(lineNumber, rawLine)
        }
        let inner = String(line.dropFirst().dropLast()).trimmingCharacters(in: .whitespacesAndNewlines)
        currentPath = try parseKeyPath(inner)
        try document.ensureTable(at: currentPath)
        continue
      }

      let parts = splitAssignment(line)
      guard let keyText = parts.key, let valueText = parts.value else {
        throw SimpleTOMLError.invalidLine(lineNumber, rawLine)
      }

      let keyPath = try currentPath + parseKeyPath(keyText)
      let value = try parseValue(valueText.trimmingCharacters(in: .whitespacesAndNewlines), line: lineNumber)
      try document.set(value, at: keyPath)
    }

    return document
  }

  private static func splitAssignment(_ line: String) -> (key: String?, value: String?) {
    var isInString = false
    var isEscaped = false

    for index in line.indices {
      let character = line[index]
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
        let key = String(line[..<index]).trimmingCharacters(in: .whitespacesAndNewlines)
        let value = String(line[line.index(after: index)...])
        return (key, value)
      }
    }

    return (nil, nil)
  }

  private static func stripComment(from line: String) -> String {
    var result = ""
    var isInString = false
    var isEscaped = false

    for character in line {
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

    return result
  }

  private static func parseKeyPath(_ key: String) throws -> [String] {
    var rawParts: [String] = []
    var current = ""
    var isInString = false
    var isEscaped = false

    for character in key {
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
        rawParts.append(current.trimmingCharacters(in: .whitespacesAndNewlines))
        current = ""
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
    rawParts.append(current.trimmingCharacters(in: .whitespacesAndNewlines))

    guard !rawParts.isEmpty, rawParts.allSatisfy({ !$0.isEmpty }) else {
      throw SimpleTOMLError.invalidKey(key)
    }
    return try rawParts.map { part in
      guard part.contains("\"") else { return part }
      guard let content = quotedContent(of: part) else { throw SimpleTOMLError.invalidKey(key) }
      return unescape(content)
    }
  }

  /// The still-escaped text between the quotes, or `nil` unless `text` is exactly
  /// one quoted string: the first unescaped closing quote must be its last character.
  private static func quotedContent(of text: String) -> String? {
    guard text.hasPrefix("\"") else { return nil }
    let content = text.dropFirst()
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

  private static func parseValue(_ value: String, line: Int) throws -> SimpleTOMLValue {
    if value.hasPrefix("\"") {
      guard let content = quotedContent(of: value) else { throw SimpleTOMLError.invalidValue(line, value) }
      return .string(unescape(content))
    }
    if value == "true" { return .bool(true) }
    if value == "false" { return .bool(false) }
    if value.hasPrefix("[") {
      guard value.hasSuffix("]") else { throw SimpleTOMLError.invalidValue(line, value) }
      let inner = String(value.dropFirst().dropLast())
      let values = try splitArray(inner, line: line, fullValue: value).map { try parseValue($0, line: line) }
      return .array(values)
    }
    if let intValue = Int(value) { return .integer(intValue) }
    if let doubleValue = Double(value) { return .double(doubleValue) }
    throw SimpleTOMLError.invalidValue(line, value)
  }

  private static func splitArray(_ value: String, line: Int, fullValue: String) throws -> [String] {
    var result: [String] = []
    var current = ""
    var isInString = false
    var isEscaped = false
    var depth = 0

    for character in value {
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
        let item = current.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !item.isEmpty else { throw SimpleTOMLError.invalidValue(line, fullValue) }
        result.append(item)
        current = ""
        continue
      }
      current.append(character)
    }

    guard !isInString, depth == 0 else {
      throw SimpleTOMLError.invalidValue(line, fullValue)
    }

    // Empty here means an empty array or one trailing comma; both are valid.
    let item = current.trimmingCharacters(in: .whitespacesAndNewlines)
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
