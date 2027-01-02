import AppKit
import XCTest
@testable import Snapzy

@MainActor
final class EditorQuitTests: XCTestCase {
  func testReviewSkipsCleanWindowsAndFindsTheNextDirtyDocument() throws {
    let first = AnnotateWindowController()
    let second = AnnotateWindowController()
    defer {
      first.close()
      second.close()
    }
    let a = try XCTUnwrap(first.window as? AnnotateWindow)
    let b = try XCTUnwrap(second.window as? AnnotateWindow)
    XCTAssertNil(AppDelegate.editorRequiringReview(in: [a, b]))
    b.interactionState?.hasUnsavedChanges = true
    XCTAssertTrue(AppDelegate.editorRequiringReview(in: [a, b]) === b)
    a.interactionState?.hasUnsavedChanges = true
    XCTAssertTrue(AppDelegate.editorRequiringReview(in: [a, b]) === a)
    a.interactionState?.markAsSaved()
    XCTAssertTrue(AppDelegate.editorRequiringReview(in: [a, b]) === b)
    b.interactionState?.markAsSaved()
    XCTAssertNil(AppDelegate.editorRequiringReview(in: [a, b]))
  }

  func testProjectSaveBlocksQuitEvenBeforeTheDirtyFlagChanges() throws {
    try XCTSkipIf(NSScreen.screens.isEmpty, "The video editor requires a display to position its window")
    let video = VideoEditorWindowController()
    defer { video.close() }
    let window = try XCTUnwrap(video.window)
    XCTAssertNil(AppDelegate.editorRequiringReview(in: [window]))
    video.projectContext.isSavingProject = true
    XCTAssertTrue(AppDelegate.editorRequiringReview(in: [window]) === window)
    video.projectContext.isSavingProject = false
    XCTAssertNil(AppDelegate.editorRequiringReview(in: [window]))
  }
}
