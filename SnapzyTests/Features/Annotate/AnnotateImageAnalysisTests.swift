//
//  AnnotateImageAnalysisTests.swift
//  SnapzyTests
//

import AppKit
import os
import XCTest
@testable import Snapzy

@MainActor
final class AnnotateImageAnalysisTests: XCTestCase {
  private static var retainedStates: [AnnotateState] = []

  private func makeImage() throws -> CountingImage {
    let pixels = try XCTUnwrap(TestImageFactory.solidColor(width: 128, height: 96))
    let image = CountingImage(size: NSSize(width: 128, height: 96))
    image.addRepresentation(NSBitmapImageRep(cgImage: pixels))
    return image
  }

  func testReopeningCropWhileDetectionIsPendingReadsTheImageOnce() throws {
    let state = AnnotateState(defaults: UserDefaultsFactory.make())
    Self.retainedStates.append(state)
    let image = try makeImage()
    state.sourceImage = image
    let initial = image.reads

    // Keep these actions in one main-actor turn so the first scan is still pending.
    state.beginCropInteraction()
    state.cancelCrop()
    state.beginCropInteraction()
    XCTAssertEqual(image.reads - initial, 1)

    state.cancelCrop()
    let replacement = try makeImage()
    state.sourceImage = replacement
    let beforeCrop = replacement.reads
    state.beginCropInteraction()
    XCTAssertEqual(replacement.reads - beforeCrop, 1)
  }

  func testTextAndMeasurePreparationSkipRedundantReads() throws {
    let state = AnnotateState(defaults: UserDefaultsFactory.make())
    Self.retainedStates.append(state)
    let image = try makeImage()
    state.sourceImage = image
    state.isHighlighterTextSnappingEnabled = true
    let initial = image.reads

    state.selectedTool = .highlighter
    state.selectedTool = .selection
    state.selectedTool = .highlighter
    XCTAssertEqual(image.reads - initial, 1)

    let beforeMeasure = image.reads
    state.selectedTool = .measure
    state.prepareMeasureMapperIfNeeded()
    XCTAssertEqual(image.reads - beforeMeasure, 1)

    state.selectedTool = .selection
    state.selectedTool = .measure
    XCTAssertEqual(image.reads - beforeMeasure, 2, "Leaving Measure releases its raster.")
  }
}

private nonisolated final class CountingImage: NSImage {
  private let count = OSAllocatedUnfairLock(initialState: 0)
  var reads: Int { count.withLock { $0 } }

  override func cgImage(
    forProposedRect proposedDestRect: UnsafeMutablePointer<NSRect>?,
    context referenceContext: NSGraphicsContext?,
    hints: [NSImageRep.HintKey: Any]? = nil
  ) -> CGImage? {
    count.withLock { $0 += 1 }
    return super.cgImage(forProposedRect: proposedDestRect, context: referenceContext, hints: hints)
  }
}
