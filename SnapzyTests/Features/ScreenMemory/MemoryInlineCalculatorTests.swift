//
//  MemoryInlineCalculatorTests.swift
//  SnapzyTests
//

import XCTest
@testable import Snapzy

final class MemoryInlineCalculatorTests: XCTestCase {
  func testOperatorPrecedenceAndParentheses() throws {
    let precedence = try XCTUnwrap(MemoryInlineCalculator.evaluateLine("2 + 3 * 4 ="))
    XCTAssertEqual(precedence.value, 14, accuracy: 1e-9)
    XCTAssertEqual(precedence.formattedResult, "14")

    let parens = try XCTUnwrap(MemoryInlineCalculator.evaluateLine("(120 + 45) / 3 ="))
    XCTAssertEqual(parens.value, 55, accuracy: 1e-9)
    XCTAssertEqual(parens.formattedResult, "55")

    let unary = try XCTUnwrap(MemoryInlineCalculator.evaluateLine("-12.5 * -2 + 5 ="))
    XCTAssertEqual(unary.value, 30, accuracy: 1e-9)
    XCTAssertEqual(unary.formattedResult, "30")

    let unicodeOps = try XCTUnwrap(MemoryInlineCalculator.evaluateLine("18 × 4 ÷ 6 ="))
    XCTAssertEqual(unicodeOps.value, 12, accuracy: 1e-9)
    XCTAssertEqual(unicodeOps.formattedResult, "12")
  }

  func testDecimalsThousandsAndExponents() throws {
    let tax = try XCTUnwrap(MemoryInlineCalculator.evaluateLine("1,250.50 * 1.08 ="))
    XCTAssertEqual(tax.value, 1350.54, accuracy: 1e-6)
    XCTAssertEqual(tax.formattedResult, "1,350.54")

    let power = try XCTUnwrap(MemoryInlineCalculator.evaluateLine("2 ^ 10 ="))
    XCTAssertEqual(power.value, 1024, accuracy: 1e-9)
    XCTAssertEqual(power.formattedResult, "1,024")
  }

  func testPercentagePhrasesAndModifiers() throws {
    let percentOf = try XCTUnwrap(MemoryInlineCalculator.evaluateLine("86% of 250 ="))
    XCTAssertEqual(percentOf.value, 215, accuracy: 1e-9)
    XCTAssertEqual(percentOf.formattedResult, "215")

    let addPercent = try XCTUnwrap(MemoryInlineCalculator.evaluateLine("200 + 15% ="))
    XCTAssertEqual(addPercent.value, 230, accuracy: 1e-9)
    XCTAssertEqual(addPercent.formattedResult, "230")

    let subPercent = try XCTUnwrap(MemoryInlineCalculator.evaluateLine("200 - 10% ="))
    XCTAssertEqual(subPercent.value, 180, accuracy: 1e-9)
    XCTAssertEqual(subPercent.formattedResult, "180")
  }

  func testEvaluatesExpressionAfterProsePrefix() throws {
    let prefixed = try XCTUnwrap(MemoryInlineCalculator.evaluateLine("Total: 40 * 3 ="))
    XCTAssertEqual(prefixed.value, 120, accuracy: 1e-9)
    XCTAssertEqual(prefixed.formattedResult, "120")

    let vietnamesePrefix = try XCTUnwrap(MemoryInlineCalculator.evaluateLine("Tổng tiền: 150 + 25% = "))
    XCTAssertEqual(vietnamesePrefix.value, 187.5, accuracy: 1e-9)
    XCTAssertEqual(vietnamesePrefix.formattedResult, "187.5")
  }

  func testMalformedAndAdversarialInputsReturnNilWithoutCrashing() {
    XCTAssertNil(MemoryInlineCalculator.evaluateLine("1 / 0 ="))
    XCTAssertNil(MemoryInlineCalculator.evaluateLine("((2 + 3 ="))
    XCTAssertNil(MemoryInlineCalculator.evaluateLine("9^9^9 ="))
    XCTAssertNil(MemoryInlineCalculator.evaluateLine("2^1001 ="))
    XCTAssertNil(MemoryInlineCalculator.evaluateLine("hello ="))
    XCTAssertNil(MemoryInlineCalculator.evaluateLine("++5 ="))
    XCTAssertNil(MemoryInlineCalculator.evaluateLine("42 ="))
    XCTAssertNil(MemoryInlineCalculator.evaluateLine("2 + 3"))
    XCTAssertNil(MemoryInlineCalculator.evaluateLine("="))
    XCTAssertNil(MemoryInlineCalculator.evaluateLine("2 + 3 = 5"))
    XCTAssertNil(MemoryInlineCalculator.evaluateLine("1,2345 + 1 ="))

    // Deeply nested parentheses must reject cleanly without stack overflow.
    let deep = String(repeating: "(", count: 500) + "1" + String(repeating: ")", count: 500) + " ="
    XCTAssertNil(MemoryInlineCalculator.evaluateLine(deep))
  }

  func testUnaryPowerPrecedenceAndLargeFiniteFormatting() throws {
    let negPower = try XCTUnwrap(MemoryInlineCalculator.evaluateLine("-2 ^ 2 ="))
    XCTAssertEqual(negPower.value, -4, accuracy: 1e-9)
    XCTAssertEqual(negPower.formattedResult, "-4")

    let parenPower = try XCTUnwrap(MemoryInlineCalculator.evaluateLine("(-2) ^ 2 ="))
    XCTAssertEqual(parenPower.value, 4, accuracy: 1e-9)
    XCTAssertEqual(parenPower.formattedResult, "4")

    let huge = try XCTUnwrap(MemoryInlineCalculator.evaluateLine("10 ^ 305 ="))
    XCTAssertFalse(huge.formattedResult.contains("∞"))
    XCTAssertFalse(huge.formattedResult.lowercased().contains("inf"))
  }
}
