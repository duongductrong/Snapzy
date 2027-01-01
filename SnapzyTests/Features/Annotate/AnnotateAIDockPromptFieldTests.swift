//
//  AnnotateAIDockPromptFieldTests.swift
//  SnapzyTests
//
//  The AppKit prompt field shared by the Annotate AI dock and the Video Editor AI panel.
//

import AppKit
@testable import Snapzy
import XCTest

@MainActor
final class AnnotateAIDockPromptFieldTests: XCTestCase {
  /// A run makes the field non-editable, and AppKit then reports a plain NSTextField as static
  /// text. SwiftUI's label for a node whose role turned static resolves through the field back to
  /// itself, which overflowed the stack when an accessibility client read the prompt mid-run.
  func testAccessibilityRole_staysTextFieldWhileInactive() {
    let field = PromptTextField()
    field.setActive(true)
    XCTAssertEqual(field.accessibilityRole(), .textField)

    field.setActive(false)
    XCTAssertFalse(field.isEditable)
    XCTAssertEqual(field.accessibilityRole(), .textField)

    field.setActive(true)
    XCTAssertEqual(field.accessibilityRole(), .textField)
  }
}
