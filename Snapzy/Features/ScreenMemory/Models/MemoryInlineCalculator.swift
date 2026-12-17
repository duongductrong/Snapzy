//
//  MemoryInlineCalculator.swift
//  Snapzy
//
//  Pure-Swift recursive-descent inline calculator for Screen Memory Text Cards.
//  Zero NSExpression / ObjC exception surface; malformed or overflowing input
//  always returns nil cleanly.
//

import Foundation

nonisolated struct MemoryCalculationMatch: Equatable, Sendable {
  let expressionText: String
  let value: Double
  let formattedResult: String
}

nonisolated enum MemoryInlineCalculator {
  private static let maxExponentMagnitude: Double = 1_000

  /// Evaluates a line ending with `=` (optionally followed by whitespace) when the trailing
  /// arithmetic phrase before `=` is a valid non-trivial expression.
  static func evaluateLine(_ line: String) -> MemoryCalculationMatch? {
    let trimmed = line.trimmingCharacters(in: .whitespaces)
    guard trimmed.hasSuffix("=") else { return nil }

    let withoutEquals = trimmed.dropLast().trimmingCharacters(in: .whitespaces)
    guard !withoutEquals.isEmpty else { return nil }

    // Allow natural prose prefixes like "Total: 40 * 3 =" or "Tổng tiền: 150 + 25% =".
    let candidate = extractTrailingExpression(from: String(withoutEquals))
    guard !candidate.isEmpty else { return nil }

    guard let tokens = tokenize(candidate), containsOperator(tokens) else {
      return nil
    }

    var parser = Parser(tokens: tokens)
    guard let value = parser.parseExpression(),
          parser.isAtEnd,
          value.isFinite,
          !value.isNaN else {
      return nil
    }

    let cleaned = abs(value) < 1e-12 ? 0.0 : value
    return MemoryCalculationMatch(
      expressionText: candidate,
      value: cleaned,
      formattedResult: format(cleaned)
    )
  }

  // MARK: - Candidate Extraction

  private static func extractTrailingExpression(from text: String) -> String {
    // If a colon precedes the math ("Total: 40 * 3"), split right after the last colon.
    if let colon = text.lastIndex(of: ":") {
      let after = text[text.index(after: colon)...].trimmingCharacters(in: .whitespaces)
      if !after.isEmpty {
        return String(after)
      }
    }
    return text
  }

  // MARK: - Tokenizer

  private enum Token: Equatable {
    case number(Double)
    case plus
    case minus
    case multiply
    case divide
    case power
    case percent
    case ofKeyword
    case leftParen
    case rightParen
  }

  private static func containsOperator(_ tokens: [Token]) -> Bool {
    tokens.contains { token in
      switch token {
      case .plus, .minus, .multiply, .divide, .power, .percent, .ofKeyword:
        return true
      case .number, .leftParen, .rightParen:
        return false
      }
    }
  }

  private static func tokenize(_ input: String) -> [Token]? {
    var tokens: [Token] = []
    let chars = Array(input)
    var i = 0

    while i < chars.count {
      let ch = chars[i]
      if ch.isWhitespace {
        i += 1
        continue
      }

      if ch.isNumber || (ch == "." && i + 1 < chars.count && chars[i + 1].isNumber) {
        var numStr = ""
        var seenDecimal = false
        while i < chars.count {
          let c = chars[i]
          if c.isNumber {
            numStr.append(c)
            i += 1
          } else if c == "." && !seenDecimal {
            seenDecimal = true
            numStr.append(c)
            i += 1
          } else if c == "," && !seenDecimal {
            // Thousands separator only if followed by exactly 3 digits (4th char must not be a digit).
            let remaining = chars.count - (i + 1)
            let fourthIsDigit = remaining >= 4 && chars[i + 4].isNumber
            if remaining >= 3,
               chars[i + 1].isNumber,
               chars[i + 2].isNumber,
               chars[i + 3].isNumber,
               !fourthIsDigit {
              i += 1
            } else {
              return nil
            }
          } else {
            break
          }
        }
        guard let value = Double(numStr), value.isFinite else { return nil }
        tokens.append(.number(value))
        continue
      }

      // Match keyword "of" (case-insensitive) for phrases like "86% of 250".
      if (ch == "o" || ch == "O"),
         i + 1 < chars.count,
         (chars[i + 1] == "f" || chars[i + 1] == "F"),
         (i + 2 == chars.count || !chars[i + 2].isLetter) {
        tokens.append(.ofKeyword)
        i += 2
        continue
      }

      switch ch {
      case "+": tokens.append(.plus)
      case "-", "−": tokens.append(.minus)
      case "*", "×", "x", "X":
        // Treat 'x' as multiply only when adjacent to a value/paren, not inside a word.
        if (ch == "x" || ch == "X"),
           (i + 1 < chars.count && chars[i + 1].isLetter) {
          return nil
        }
        tokens.append(.multiply)
      case "/", "÷": tokens.append(.divide)
      case "^": tokens.append(.power)
      case "%": tokens.append(.percent)
      case "(": tokens.append(.leftParen)
      case ")": tokens.append(.rightParen)
      default:
        return nil
      }
      i += 1
    }

    return tokens.isEmpty ? nil : tokens
  }

  // MARK: - Recursive-Descent Parser

  private static let maxRecursionDepth = 64

  private struct Parser {
    let tokens: [Token]
    var index = 0
    var depth = 0

    var isAtEnd: Bool { index >= tokens.count }

    private var current: Token? {
      index < tokens.count ? tokens[index] : nil
    }

    private mutating func advance() -> Token? {
      guard index < tokens.count else { return nil }
      defer { index += 1 }
      return tokens[index]
    }

    /// expr := term (('+' | '-') term (optional percent-of-lhs))*
    mutating func parseExpression() -> Double? {
      guard depth < MemoryInlineCalculator.maxRecursionDepth else { return nil }
      depth += 1
      defer { depth -= 1 }
      guard var lhs = parseTerm() else { return nil }

      while let op = current, op == .plus || op == .minus {
        _ = advance()
        // Support "200 + 15%" -> 200 + (200 * 0.15) and "200 - 10%" -> 200 - (200 * 0.10).
        guard let (rhs, isPercentTerm) = parseAdditiveRHS() else { return nil }
        let delta = isPercentTerm ? lhs * rhs : rhs
        lhs = (op == .plus) ? (lhs + delta) : (lhs - delta)
        guard lhs.isFinite else { return nil }
      }

      return lhs
    }

    private mutating func parseAdditiveRHS() -> (Double, Bool)? {
      let savedIndex = index
      if case .number(let n) = current,
         savedIndex + 1 < tokens.count,
         tokens[savedIndex + 1] == .percent {
        let afterPercent = savedIndex + 2
        let followedByHigherPrecedence: Bool = {
          guard afterPercent < tokens.count else { return false }
          switch tokens[afterPercent] {
          case .multiply, .divide, .power, .ofKeyword:
            return true
          default:
            return false
          }
        }()
        if !followedByHigherPrecedence {
          index = afterPercent
          return (n / 100.0, true)
        }
      }
      guard let term = parseTerm() else { return nil }
      return (term, false)
    }

    /// term := unary (('*' | '/' | 'of') unary)*
    private mutating func parseTerm() -> Double? {
      guard var lhs = parseUnary() else { return nil }

      while let op = current, op == .multiply || op == .divide || op == .ofKeyword {
        _ = advance()
        guard let rhs = parseUnary() else { return nil }
        switch op {
        case .multiply, .ofKeyword:
          lhs *= rhs
        case .divide:
          guard abs(rhs) > 1e-15 else { return nil }
          lhs /= rhs
        default:
          break
        }
        guard lhs.isFinite else { return nil }
      }

      return lhs
    }

    /// unary := ('-' unary) | power  (so -2^2 == -4, while (-2)^2 == 4)
    private mutating func parseUnary() -> Double? {
      guard depth < MemoryInlineCalculator.maxRecursionDepth else { return nil }
      if current == .minus {
        _ = advance()
        depth += 1
        defer { depth -= 1 }
        guard let value = parsePower() else { return nil }
        return -value
      }
      return parsePower()
    }

    /// power := primary ('^' unary)?  (right-associative, bounded exponent)
    private mutating func parsePower() -> Double? {
      guard depth < MemoryInlineCalculator.maxRecursionDepth else { return nil }
      guard let base = parsePrimary() else { return nil }
      if current == .power {
        _ = advance()
        depth += 1
        defer { depth -= 1 }
        guard let exp = parseUnary(),
              abs(exp) <= MemoryInlineCalculator.maxExponentMagnitude else {
          return nil
        }
        let result = pow(base, exp)
        guard result.isFinite else { return nil }
        return result
      }
      return base
    }

    /// primary := number ('%')? | '(' expr ')' ('%')?
    private mutating func parsePrimary() -> Double? {
      guard depth < MemoryInlineCalculator.maxRecursionDepth else { return nil }
      guard let tok = advance() else { return nil }
      var value: Double

      switch tok {
      case .number(let n):
        value = n
      case .leftParen:
        guard let inner = parseExpression(), advance() == .rightParen else {
          return nil
        }
        value = inner
      default:
        return nil
      }

      if current == .percent {
        _ = advance()
        value /= 100.0
      }

      return value
    }
  }

  // MARK: - Formatting

  private static func format(_ value: Double) -> String {
    guard value.isFinite else { return "" }
    // Avoid Double overflow in `(value * 1_000_000)` for large magnitudes.
    let normalized: Double
    if abs(value) < 1e9 {
      normalized = (value * 1_000_000).rounded() / 1_000_000
    } else if abs(value) < 1e15 {
      normalized = value.rounded()
    } else {
      return String(format: "%.6g", value)
    }

    let formatter = NumberFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.numberStyle = .decimal
    formatter.usesGroupingSeparator = abs(normalized) >= 1_000
    formatter.minimumFractionDigits = 0
    formatter.maximumFractionDigits = 6
    let cleaned = (normalized == 0) ? 0.0 : normalized
    return formatter.string(from: NSNumber(value: cleaned)) ?? String(cleaned)
  }
}
