//
//  SimpleTOMLValue.swift
//  Snapzy
//
//  Minimal TOML value tree for Snapzy's user-editable configuration.
//

import Foundation

enum SimpleTOMLValue: Equatable {
  case string(String)
  case bool(Bool)
  case integer(Int)
  case double(Double)
  case array([SimpleTOMLValue])
  case table([String: SimpleTOMLValue])

  var stringValue: String? {
    if case .string(let value) = self { return value }
    return nil
  }

  var boolValue: Bool? {
    if case .bool(let value) = self { return value }
    return nil
  }

  var intValue: Int? {
    switch self {
    case .integer(let value):
      return value
    case .double(let value):
      return Int(exactly: value)
    default:
      return nil
    }
  }

  var doubleValue: Double? {
    switch self {
    case .double(let value):
      return value
    case .integer(let value):
      return Double(value)
    default:
      return nil
    }
  }

  var stringArrayValue: [String]? {
    guard case .array(let values) = self else { return nil }
    var strings: [String] = []
    for value in values {
      guard let string = value.stringValue else { return nil }
      strings.append(string)
    }
    return strings
  }
}

struct SimpleTOMLDocument {
  private(set) var root: [String: SimpleTOMLValue] = [:]

  func value(at path: String...) -> SimpleTOMLValue? {
    value(at: path)
  }

  func value(at path: [String]) -> SimpleTOMLValue? {
    guard !path.isEmpty else { return .table(root) }
    var current = root

    for segment in path.dropLast() {
      guard case .table(let next)? = current[segment] else { return nil }
      current = next
    }

    return current[path[path.count - 1]]
  }

  mutating func set(_ value: SimpleTOMLValue, at path: [String], line: Int) throws {
    guard !path.isEmpty else { throw SimpleTOMLError.invalidKey("Empty TOML key") }
    try Self.insert(value, at: path[...], in: &root, line: line)
  }

  mutating func ensureTable(at path: [String], line: Int) throws {
    try Self.insert(nil, at: path[...], in: &root, line: line)
  }

  /// A header can extend a table created by a dotted key. An assignment
  /// must always create a new leaf and cannot replace an existing table.
  private static func insert(
    _ value: SimpleTOMLValue?,
    at path: ArraySlice<String>,
    in table: inout [String: SimpleTOMLValue],
    line: Int
  ) throws {
    guard let head = path.first else { return }
    if path.count == 1, let value {
      guard table[head] == nil else { throw SimpleTOMLError.conflictingKey(line, head) }
      table[head] = value
      return
    }

    var child: [String: SimpleTOMLValue]
    if case .table(let existing)? = table[head] {
      child = existing
    } else if table[head] == nil {
      child = [:]
    } else {
      throw SimpleTOMLError.conflictingKey(line, head)
    }

    if path.count > 1 {
      try Self.insert(value, at: path.dropFirst(), in: &child, line: line)
    }
    table[head] = .table(child)
  }
}

enum SimpleTOMLError: LocalizedError, Equatable {
  case invalidLine(Int, String)
  case invalidKey(String)
  case conflictingKey(Int, String)
  case invalidValue(Int, String)

  var errorDescription: String? {
    switch self {
    case .invalidLine(let line, let text):
      return "Invalid TOML at line \(line): \(text)"
    case .invalidKey(let text):
      return "Invalid TOML key: \(text)"
    case .conflictingKey(let line, let key):
      return "Conflicting TOML key '\(key)' at line \(line)"
    case .invalidValue(let line, let text):
      return "Invalid TOML value at line \(line): \(text)"
    }
  }
}
