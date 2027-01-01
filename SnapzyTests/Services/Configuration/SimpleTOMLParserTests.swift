//
//  SimpleTOMLParserTests.swift
//  SnapzyTests
//
//  Unit tests for the focused TOML parser used by config import.
//

import XCTest
@testable import Snapzy

@MainActor
final class SimpleTOMLParserTests: XCTestCase {
  func testParsesNestedTablesArraysAndComments() throws {
    let source = """
    schema_version = 1

    [general]
    language = "system" # comment
    play_sounds = true

    [shortcuts.global.fullscreen]
    key = "3"
    modifiers = ["command", "shift"]
    enabled = true
    """

    let document = try SimpleTOMLParser.parse(source)

    XCTAssertEqual(document.value(at: "schema_version")?.intValue, 1)
    XCTAssertEqual(document.value(at: "general", "language")?.stringValue, "system")
    XCTAssertEqual(document.value(at: "general", "play_sounds")?.boolValue, true)
    XCTAssertEqual(
      document.value(at: "shortcuts", "global", "fullscreen", "modifiers")?.stringArrayValue,
      ["command", "shift"]
    )
  }

  func testTableDeclarationPreservesExistingDottedKeys() throws {
    let source = """
    general.language = "system"

    [general]
    play_sounds = false
    """

    let document = try SimpleTOMLParser.parse(source)

    XCTAssertEqual(document.value(at: "general", "language")?.stringValue, "system")
    XCTAssertEqual(document.value(at: "general", "play_sounds")?.boolValue, false)
  }

  func testAssignmentsRejectDuplicateKeysAndScalarTableConflicts() throws {
    for (source, line, key) in [
      ("[general]\nplay_sounds = true\nplay_sounds = false", 3, "play_sounds"),
      ("general.\"play_sounds\" = false\r\ngeneral.play_sounds = true", 2, "play_sounds"),
      ("a = 4\na.b = 2", 2, "a"),
      ("a = 4\n[a]", 2, "a"),
      ("shortcuts.global.area.enabled = false\nshortcuts.global.area = true", 2, "area"),
    ] {
      XCTAssertThrowsError(try SimpleTOMLParser.parse(source)) { error in
        XCTAssertEqual(error as? SimpleTOMLError, .conflictingKey(line, key))
      }
    }

    let document = try SimpleTOMLParser.parse("\"a.b\" = 1\na.b = 2\na.c = 3")
    XCTAssertEqual(document.value(at: "a.b")?.intValue, 1)
    XCTAssertEqual(document.value(at: "a", "b")?.intValue, 2)
    XCTAssertEqual(document.value(at: "a", "c")?.intValue, 3)
  }

  func testInvalidValueReportsLine() {
    XCTAssertThrowsError(try SimpleTOMLParser.parse("schema_version = nope")) { error in
      XCTAssertEqual(error as? SimpleTOMLError, .invalidValue(1, "nope"))
    }
  }

  func testUnescapePreservesBackslashFollowedByN() throws {
    // In TOML, `\\` is an escaped backslash, so the quoted literal "a\\nb"
    // decodes to the 4-char value a, \, n, b — NOT "a" + newline + "b".
    let document = try SimpleTOMLParser.parse(#"key = "a\\nb""#)

    XCTAssertEqual(document.value(at: "key")?.stringValue, "a\\nb")
    XCTAssertEqual(document.value(at: "key")?.stringValue?.count, 4)
  }

  func testUnescapePreservesBackslashFollowedByT() throws {
    // Mirror of the above for `\t`: the literal "a\\tb" decodes to a, \, t, b.
    let document = try SimpleTOMLParser.parse(#"key = "a\\tb""#)

    XCTAssertEqual(document.value(at: "key")?.stringValue, "a\\tb")
    XCTAssertEqual(document.value(at: "key")?.stringValue?.count, 4)
  }

  func testRoundTripPreservesBackslashFollowedByNAndT() throws {
    // A stored value that literally contains a backslash followed by n/t must
    // survive a writer → parser round-trip. Real newline/tab are mixed in to
    // prove the legitimate `\n` / `\t` escapes still round-trip too.
    let original = "a\\nb\nc\td" // a, \, n, b, <newline>, c, <tab>, d
    var writer = SimpleTOMLWriter()
    writer.value("key", original)

    let document = try SimpleTOMLParser.parse(writer.output)

    XCTAssertEqual(document.value(at: "key")?.stringValue, original)
    XCTAssertEqual(document.value(at: "key")?.stringValue?.count, original.count)
  }

  func testRoundTripPreservesEmbeddedDoubleQuote() throws {
    // An embedded double quote is the one remaining escape `quote()` emits
    // (`\"`); guard that the `\"` → `"` branch round-trips so it cannot be
    // silently removed.
    let original = "a\"b" // a, ", b
    var writer = SimpleTOMLWriter()
    writer.value("key", original)

    let document = try SimpleTOMLParser.parse(writer.output)

    XCTAssertEqual(document.value(at: "key")?.stringValue, original)
    XCTAssertEqual(document.value(at: "key")?.stringValue?.count, 3)
  }

  func testRoundTripPreservesCarriageReturnsAndCRLF() throws {
    let original = "Line 1\r\nLine 2\rLine 3"
    var writer = SimpleTOMLWriter()
    writer.value("prompt", original)

    let document = try SimpleTOMLParser.parse(writer.output)
    XCTAssertEqual(document.value(at: "prompt")?.stringValue, original)
  }

  func testParsesQuotedKeyContainingDot() throws {
    let document = try SimpleTOMLParser.parse(#""a.b" = 42"#)
    XCTAssertEqual(document.value(at: "a.b")?.intValue, 42)
    XCTAssertNil(document.value(at: ["\"a", "b\""]))
  }

  func testRejectsMalformedArrayWithUnbalancedBrackets() {
    XCTAssertThrowsError(try SimpleTOMLParser.parse(#"items = ["a"], ["b"]"#)) { error in
      XCTAssertEqual(error as? SimpleTOMLError, .invalidValue(1, #"["a"], ["b"]"#))
    }
  }

  func testRejectsArrayWithMissingNestedBracketOrUnterminatedString() {
    for value in [#"[["a"]"#, #"["a]"#] {
      XCTAssertThrowsError(try SimpleTOMLParser.parse("items = \(value)"), value) { error in
        XCTAssertEqual(error as? SimpleTOMLError, .invalidValue(1, value))
      }
    }
  }

  func testRejectsStringsWithInteriorOrEscapedClosingQuote() {
    for source in [#"key = "a" "b""#, #"key = "abc\""#, #"key = ["command" "shift"]"#] {
      XCTAssertThrowsError(try SimpleTOMLParser.parse(source), source)
    }
  }

  func testRejectsMalformedQuotedKeys() {
    for key in [#""a"x"b""#, #"a"b.c""#, "a..b"] {
      XCTAssertThrowsError(try SimpleTOMLParser.parse("\(key) = 1"), key) { error in
        XCTAssertEqual(error as? SimpleTOMLError, .invalidKey(key))
      }
    }
  }

  func testParsesQuotedDottedSegmentInTableHeader() throws {
    let document = try SimpleTOMLParser.parse("[a.\"b.c\"]\nx = 1")
    XCTAssertEqual(document.value(at: "a", "b.c", "x")?.intValue, 1)
  }

  func testRoundTripPreservesUnicodeLineSeparators() throws {
    for separator in ["\u{2028}", "\u{2029}", "\u{85}", "\u{0B}", "\u{0C}"] {
      let original = "Line 1\(separator)Line 2"
      var writer = SimpleTOMLWriter()
      writer.value("prompt", original)

      let document = try SimpleTOMLParser.parse(writer.output)
      XCTAssertEqual(document.value(at: "prompt")?.stringValue, original)
    }
  }

  func testRoundTripPreservesMarksAndJoinersAfterEscapedCharacters() throws {
    for escaped in ["\n", "\r", "\r\n", "\t", "\"", "\\"] {
      for mark in ["\u{301}", "\u{200D}", "\u{FE0F}"] {
        let original = "a\(escaped)\(mark)b"
        var writer = SimpleTOMLWriter()
        writer.value("prompt", original)
        writer.stringArray("items", [original, "z"])

        let document = try SimpleTOMLParser.parse(writer.output)
        let parsed = [document.value(at: "prompt")?.stringValue, document.value(at: "items")?.stringArrayValue?.first]
        for value in parsed {
          XCTAssertEqual(value.map { Array($0.unicodeScalars) }, Array(original.unicodeScalars))
        }
      }
    }
  }

  func testRoundTripPreservesScalarsThatMergeWithQuotes() throws {
    // U+301, U+200D, U+FE0F and U+1F3FD join the quote before them; U+600 joins the scalar after it.
    let values = [
      "\u{301}a", "\u{200D}a", "\u{FE0F}a", "\u{1F3FD}a",
      "a\u{600}", "\u{600}\"x", "\u{600}\\", "\u{600}\nx",
    ]
    for original in values {
      var writer = SimpleTOMLWriter()
      writer.value("prompt", original)
      writer.stringArray("items", ["z", original, original])
      writer.value("after", true)

      let document = try SimpleTOMLParser.parse(writer.output)
      let items = document.value(at: "items")?.stringArrayValue
      XCTAssertEqual(items?.count, 3)
      for value in [document.value(at: "prompt")?.stringValue, items?[1], items?.last] {
        XCTAssertEqual(value.map { Array($0.unicodeScalars) }, Array(original.unicodeScalars))
      }
      XCTAssertEqual(document.value(at: "after")?.boolValue, true)
    }
  }

  func testCommentMayStartWithKeycapEmoji() throws {
    let document = try SimpleTOMLParser.parse("#\u{FE0F}\u{20E3} notes\na = 1")
    XCTAssertEqual(document.value(at: "a")?.intValue, 1)
  }

  func testRejectsEmptyArrayItemsButAllowsTrailingComma() throws {
    for value in [#"["x",,"y"]"#, "[,]", #"[,"x"]"#, #"["x",,]"#] {
      XCTAssertThrowsError(try SimpleTOMLParser.parse("items = \(value)"), value) { error in
        XCTAssertEqual(error as? SimpleTOMLError, .invalidValue(1, value))
      }
    }
    let document = try SimpleTOMLParser.parse("trailing = [\"x\",]\nempty = []")
    XCTAssertEqual(document.value(at: "trailing")?.stringArrayValue, ["x"])
    XCTAssertEqual(document.value(at: "empty")?.stringArrayValue, [])
  }

  func testRejectsStrayBracketsInUnquotedKeys() throws {
    for (source, key) in [("[a]b]", "a]b"), ("a[b = 1", "a[b")] {
      XCTAssertThrowsError(try SimpleTOMLParser.parse(source), source) { error in
        XCTAssertEqual(error as? SimpleTOMLError, .invalidKey(key))
      }
    }
    let document = try SimpleTOMLParser.parse("[\"a]b\"]\nx = 1")
    XCTAssertEqual(document.value(at: "a]b", "x")?.intValue, 1)
  }

  func testCRLFSourceReportsCorrectLineNumber() {
    XCTAssertThrowsError(try SimpleTOMLParser.parse("a = 1\r\nb = 2\r\nc = nope\r\n")) { error in
      XCTAssertEqual(error as? SimpleTOMLError, .invalidValue(3, "nope"))
    }
  }

  func testDoubleIntValueReturnsNilInsteadOfTrappingOnOverflow() throws {
    let document = try SimpleTOMLParser.parse("huge = 1e20\nwhole = 42.0\nfrac = 42.5")
    XCTAssertNil(document.value(at: "huge")?.intValue)
    XCTAssertEqual(document.value(at: "whole")?.intValue, 42)
    XCTAssertNil(document.value(at: "frac")?.intValue)
  }
}
