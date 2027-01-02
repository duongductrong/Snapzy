//
//  AnnotateCoreTests.swift
//  SnapzyTests
//
//  Unit tests for annotation creation and geometry helpers.
//

import CoreGraphics
import AppKit
import Combine
import SwiftUI
import XCTest
@testable import Snapzy

final class AnnotateCoreTests: XCTestCase {
  // Keep AnnotateState alive for the test process; XCTest scope cleanup can
  // crash while deinitializing this MainActor app-level ObservableObject.
  @MainActor private static var retainedAnnotateStates: [AnnotateState] = []
  @MainActor private static var retainedCanvasPresetStores: [AnnotateCanvasPresetStore] = []
  @MainActor private static var retainedUserDefaults: [UserDefaults] = []

  @MainActor
  private func makeAnnotateState() -> AnnotateState {
    let state = AnnotateState()
    Self.retainedAnnotateStates.append(state)
    return state
  }

  @MainActor
  private func makeAnnotateState(defaults: UserDefaults) -> AnnotateState {
    let state = AnnotateState(defaults: defaults)
    Self.retainedUserDefaults.append(defaults)
    Self.retainedAnnotateStates.append(state)
    return state
  }

  @MainActor
  private func makeCanvasPresetStore() -> (AnnotateCanvasPresetStore, UserDefaults) {
    let defaults = UserDefaultsFactory.make()
    let store = AnnotateCanvasPresetStore(defaults: defaults)
    Self.retainedUserDefaults.append(defaults)
    Self.retainedCanvasPresetStores.append(store)
    return (store, defaults)
  }

  func testAnnotateCanvasDefaultsUseNoCornerRadius() {
    XCTAssertEqual(AnnotateCanvasDefaults.cornerRadius, 0)
    XCTAssertEqual(AnnotationCanvasEffects().cornerRadius, 0)
    XCTAssertFalse(AnnotationCanvasEffects().isBlurredBackgroundEnabled)
    XCTAssertEqual(AnnotationCanvasEffects().blurredBackgroundEffect, .soft)
  }

  func testAnnotateDragCompletionPolicyClosesOnSuccessfulDragWhenEnabled() {
    XCTAssertEqual(
      AnnotateDragCompletionPolicy.action(
        success: true,
        closeAfterDrag: true,
        bringForwardAfterDrag: false
      ),
      .closeAndDismiss
    )
  }

  func testAnnotateDragCompletionPolicyRestoresInBackgroundWhenKeepingEditor() {
    XCTAssertEqual(
      AnnotateDragCompletionPolicy.action(
        success: true,
        closeAfterDrag: false,
        bringForwardAfterDrag: false
      ),
      .restore(presentation: .background)
    )
  }

  func testAnnotateDragCompletionPolicyRestoresInForegroundWhenRequested() {
    XCTAssertEqual(
      AnnotateDragCompletionPolicy.action(
        success: true,
        closeAfterDrag: false,
        bringForwardAfterDrag: true
      ),
      .restore(presentation: .foreground)
    )
  }

  func testAnnotateDragCompletionPolicyRestoresWithActivationWhenDragFails() {
    XCTAssertEqual(
      AnnotateDragCompletionPolicy.action(
        success: false,
        closeAfterDrag: true,
        bringForwardAfterDrag: false
      ),
      .restore(presentation: .foreground)
    )
    XCTAssertEqual(
      AnnotateDragCompletionPolicy.action(
        success: false,
        closeAfterDrag: false,
        bringForwardAfterDrag: true
      ),
      .restore(presentation: .foreground)
    )
  }

  private class MockAnnotateWindow: AnnotateWindow {
    var stubbedIsKeyWindow = false
    var stubbedIsMainWindow = false

    override var isKeyWindow: Bool { stubbedIsKeyWindow }
    override var isMainWindow: Bool { stubbedIsMainWindow }
  }

  @MainActor
  func testAnnotateWindowFocusSyncKeepsInactiveWindowAtRestingLevel() {
    let window = MockAnnotateWindow(
      contentRect: NSRect(x: 0, y: 0, width: 800, height: 600)
    )
    defer { window.close() }

    let activeLevel = NSWindow.Level(rawValue: NSWindow.Level.floating.rawValue + 1)
    
    // 1. Neither key nor main -> should be normal
    window.stubbedIsKeyWindow = false
    window.stubbedIsMainWindow = false
    window.syncLevelWithFocusState()
    XCTAssertEqual(window.level, .normal)

    // 2. Key but not main -> should be activeLevel
    window.stubbedIsKeyWindow = true
    window.stubbedIsMainWindow = false
    window.syncLevelWithFocusState()
    XCTAssertEqual(window.level, activeLevel)

    // 3. Main but not key -> should be activeLevel (crucial for popovers/dropdowns)
    window.stubbedIsKeyWindow = false
    window.stubbedIsMainWindow = true
    window.syncLevelWithFocusState()
    XCTAssertEqual(window.level, activeLevel)

    // 4. Both key and main -> should be activeLevel
    window.stubbedIsKeyWindow = true
    window.stubbedIsMainWindow = true
    window.syncLevelWithFocusState()
    XCTAssertEqual(window.level, activeLevel)

    // 5. Rest resting level test
    window.setRestingLevel(.floating)
    window.stubbedIsKeyWindow = false
    window.stubbedIsMainWindow = false
    window.syncLevelWithFocusState()
    XCTAssertEqual(window.level, .floating)
  }

  @MainActor
  func testAnnotateStateToggleSidebarVisibilitySkipsPreviewMode() {
    let state = makeAnnotateState()

    state.toggleSidebarVisibility()
    XCTAssertTrue(state.showSidebar)

    state.editorMode = .preview
    state.toggleSidebarVisibility()
    XCTAssertTrue(state.showSidebar)

    state.editorMode = .annotate
    state.toggleSidebarVisibility()
    XCTAssertFalse(state.showSidebar)
  }

  func testSensitiveDataDetectorFindsCommonSensitivePatterns() {
    let detector = AnnotateSensitiveDataDetector()
    let text = """
    Email admin@example.com, URL https://snapzy.app/share, card 4111 1111 1111 1111,
    invalid raw card 4111111111111112, token ghp_abcdefghijklmnopqrstuvwxyz123456,
    api_key = sk-localSecret12345
    """

    let matches = detector.detect(in: text)
    let kinds = Set(matches.map(\.kind))

    XCTAssertTrue(kinds.contains(.email))
    XCTAssertTrue(kinds.contains(.url))
    XCTAssertTrue(kinds.contains(.creditCard))
    XCTAssertTrue(kinds.contains(.accessToken))
    XCTAssertTrue(kinds.contains(.credential))
    XCTAssertEqual(matches.filter { $0.kind == .creditCard }.count, 1)
  }

  func testSensitiveDataDetectorTreatsGroupedPaymentCardsAsSensitiveEvenWhenLuhnInvalid() {
    let detector = AnnotateSensitiveDataDetector()

    let groupedMatches = detector.detect(in: "Card 4532 3100 9999 1048")
    let rawMatches = detector.detect(in: "Build 4532310099991048")
    let genericGroupedMatches = detector.detect(in: "Order 1234 5678 9012 3456")

    XCTAssertTrue(groupedMatches.contains { $0.kind == .creditCard })
    XCTAssertFalse(rawMatches.contains { $0.kind == .creditCard })
    XCTAssertFalse(genericGroupedMatches.contains { $0.kind == .creditCard })
  }

  func testSensitiveRedactionContextDetectsPaymentCardFieldsSplitByOCR() {
    let imageSize = CGSize(width: 544.5, height: 398)
    let lines = [
      AnnotateSensitiveOCRLine(text: "/ BANK NAME", bounds: CGRect(x: 111, y: 102, width: 141, height: 20), confidence: 1),
      AnnotateSensitiveOCRLine(text: "4532 3100 9999", bounds: CGRect(x: 106, y: 210, width: 211, height: 20), confidence: 1),
      AnnotateSensitiveOCRLine(text: "1048", bounds: CGRect(x: 333, y: 211, width: 61, height: 20), confidence: 1),
      AnnotateSensitiveOCRLine(text: "MEMBER", bounds: CGRect(x: 108, y: 255, width: 37, height: 8), confidence: 1),
      AnnotateSensitiveOCRLine(text: "SINCE", bounds: CGRect(x: 108, y: 264, width: 25, height: 9), confidence: 1),
      AnnotateSensitiveOCRLine(text: "00", bounds: CGRect(x: 152, y: 255, width: 21, height: 14), confidence: 1),
      AnnotateSensitiveOCRLine(text: "VALID", bounds: CGRect(x: 215, y: 255, width: 26, height: 8), confidence: 1),
      AnnotateSensitiveOCRLine(text: "THRU", bounds: CGRect(x: 215, y: 264, width: 24, height: 8), confidence: 1),
      AnnotateSensitiveOCRLine(text: "00-00", bounds: CGRect(x: 260, y: 254, width: 48, height: 15), confidence: 1),
      AnnotateSensitiveOCRLine(text: "CARDHOLDER NAME", bounds: CGRect(x: 108, y: 290, width: 155, height: 15), confidence: 1)
    ]

    let regions = AnnotateSensitiveRedactionService.contextualRegions(from: lines, imageSize: imageSize)
    let kinds = Set(regions.map(\.kind))

    XCTAssertTrue(kinds.contains(.creditCard))
    XCTAssertTrue(kinds.contains(.paymentCardExpiration))
    XCTAssertTrue(kinds.contains(.paymentCardholderName))
    XCTAssertEqual(regions.filter { $0.kind == .creditCard }.count, 1)
    XCTAssertTrue(
      regions.contains {
        $0.kind == .creditCard
          && $0.bounds.contains(CGRect(x: 106, y: 210, width: 288, height: 21))
      }
    )
    XCTAssertFalse(regions.contains { $0.bounds.intersects(CGRect(x: 152, y: 255, width: 21, height: 14)) && $0.kind != .creditCard })
  }

  func testSensitiveRedactionContextDetectsPaymentCardFieldsSplitIntoFourOCRFragments() {
    let imageSize = CGSize(width: 667, height: 521.5)
    let cardNumberBounds = CGRect(x: 145, y: 238.4, width: 285, height: 22.9)
    let lines = [
      AnnotateSensitiveOCRLine(text: "/ BANK NAME", bounds: CGRect(x: 154, y: 131.9, width: 135, height: 16), confidence: 1),
      AnnotateSensitiveOCRLine(text: "4532", bounds: CGRect(x: 145, y: 238.7, width: 58.1, height: 20.2), confidence: 1),
      AnnotateSensitiveOCRLine(text: "3100", bounds: CGRect(x: 211.1, y: 238.4, width: 66.8, height: 22.6), confidence: 1),
      AnnotateSensitiveOCRLine(text: "9999", bounds: CGRect(x: 294, y: 238.7, width: 59.1, height: 20.2), confidence: 1),
      AnnotateSensitiveOCRLine(text: "1048", bounds: CGRect(x: 370, y: 238.8, width: 60, height: 20), confidence: 1),
      AnnotateSensitiveOCRLine(text: "MEMBER", bounds: CGRect(x: 143.9, y: 283.4, width: 38.1, height: 8.6), confidence: 1),
      AnnotateSensitiveOCRLine(text: "SINCE", bounds: CGRect(x: 145, y: 291.7, width: 25, height: 9), confidence: 1),
      AnnotateSensitiveOCRLine(text: "00", bounds: CGRect(x: 189, y: 282.7, width: 21, height: 14), confidence: 1),
      AnnotateSensitiveOCRLine(text: "VALID", bounds: CGRect(x: 252, y: 283.7, width: 25, height: 8), confidence: 1),
      AnnotateSensitiveOCRLine(text: "THRU", bounds: CGRect(x: 252, y: 292.7, width: 23, height: 8), confidence: 1),
      AnnotateSensitiveOCRLine(text: "00-00", bounds: CGRect(x: 297, y: 282.7, width: 48, height: 14), confidence: 1),
      AnnotateSensitiveOCRLine(text: "CARDHOLDER NAME", bounds: CGRect(x: 145, y: 318.7, width: 154, height: 14), confidence: 1)
    ]

    let regions = AnnotateSensitiveRedactionService.contextualRegions(from: lines, imageSize: imageSize)

    XCTAssertEqual(regions.filter { $0.kind == .creditCard }.count, 1)
    XCTAssertTrue(regions.contains { $0.kind == .creditCard && $0.bounds.contains(cardNumberBounds) })
    XCTAssertTrue(regions.contains { $0.kind == .paymentCardExpiration })
    XCTAssertTrue(regions.contains { $0.kind == .paymentCardholderName })
    XCTAssertFalse(regions.contains { $0.bounds.intersects(CGRect(x: 189, y: 282.7, width: 21, height: 14)) && $0.kind != .creditCard })
  }

  func testSensitiveRedactionContextDetectsPaymentCardInsideAnnotateWindowScreenshotOCRNoise() {
    let imageSize = CGSize(width: 1272, height: 826)
    let cardNumberBounds = CGRect(x: 482.5, y: 437.9, width: 284.8, height: 22.2)
    let lines = [
      AnnotateSensitiveOCRLine(text: "Save as...", bounds: CGRect(x: 1094.5, y: 40.5, width: 61, height: 13.1), confidence: 1),
      AnnotateSensitiveOCRLine(text: "Done", bounds: CGRect(x: 1185.1, y: 40.7, width: 33.3, height: 12.9), confidence: 1),
      AnnotateSensitiveOCRLine(text: "Selected Blur", bounds: CGRect(x: 94.3, y: 88.5, width: 74, height: 9.5), confidence: 1),
      AnnotateSensitiveOCRLine(text: "Blur Type", bounds: CGRect(x: 245.9, y: 88.5, width: 48.2, height: 11.4), confidence: 1),
      AnnotateSensitiveOCRLine(text: "4532 3100", bounds: CGRect(x: 482.5, y: 437.9, width: 131.3, height: 22.2), confidence: 1),
      AnnotateSensitiveOCRLine(text: "9999 1048", bounds: CGRect(x: 630.5, y: 437.9, width: 136.8, height: 22.2), confidence: 1),
      AnnotateSensitiveOCRLine(text: "MEMBER 00", bounds: CGRect(x: 482.5, y: 482.3, width: 64.7, height: 14.8), confidence: 1),
      AnnotateSensitiveOCRLine(text: "SINCE", bounds: CGRect(x: 482.5, y: 491.5, width: 24, height: 9.2), confidence: 1),
      AnnotateSensitiveOCRLine(text: "VALID", bounds: CGRect(x: 589.8, y: 482.3, width: 25.9, height: 11.1), confidence: 1),
      AnnotateSensitiveOCRLine(text: "THRU", bounds: CGRect(x: 589.8, y: 491.5, width: 24, height: 9.2), confidence: 1),
      AnnotateSensitiveOCRLine(text: "00-00", bounds: CGRect(x: 632.3, y: 482.3, width: 49.9, height: 16.6), confidence: 1),
      AnnotateSensitiveOCRLine(text: "CARDHOLDER NAME", bounds: CGRect(x: 480.7, y: 519.3, width: 157.2, height: 14.8), confidence: 1)
    ]

    let regions = AnnotateSensitiveRedactionService.contextualRegions(from: lines, imageSize: imageSize)

    XCTAssertEqual(regions.filter { $0.kind == .creditCard }.count, 1)
    XCTAssertTrue(regions.contains { $0.kind == .creditCard && $0.bounds.contains(cardNumberBounds) })
    XCTAssertTrue(regions.contains { $0.kind == .paymentCardExpiration })
    XCTAssertTrue(regions.contains { $0.kind == .paymentCardholderName })
  }

  func testSensitiveDataDetectorPrecisionRecallGateMeetsP99OnCuratedCorpus() {
    struct Sample {
      let text: String
      let expectedKinds: Set<AnnotateSensitiveDataKind>
    }

    let detector = AnnotateSensitiveDataDetector()
    let samples: [Sample] = [
      Sample(text: "Email admin@example.com", expectedKinds: [.email]),
      Sample(text: "URL https://snapzy.app/share", expectedKinds: [.url]),
      Sample(text: "Phone +1 415-555-2671", expectedKinds: [.phoneNumber]),
      Sample(text: "Card 4111 1111 1111 1111", expectedKinds: [.creditCard]),
      Sample(text: "Mock card 4532 3100 9999 1048", expectedKinds: [.creditCard]),
      Sample(text: "api_key = sk-localSecret12345", expectedKinds: [.credential]),
      Sample(text: "Authorization: Bearer abcdefghijklmnop", expectedKinds: [.accessToken]),
      Sample(text: "GitHub ghp_abcdefghijklmnopqrstuvwxyz123456", expectedKinds: [.accessToken]),
      Sample(text: "Build 4532310099991048", expectedKinds: []),
      Sample(text: "Order 1234 5678 9012 3456", expectedKinds: []),
      Sample(text: "Version 2026-06-07 build 973", expectedKinds: []),
      Sample(text: "Member since 00", expectedKinds: []),
      Sample(text: "Invoice total 1048", expectedKinds: [])
    ]

    var truePositives = 0
    var falsePositives = 0
    var falseNegatives = 0

    for sample in samples {
      let actualKinds = Set(detector.detect(in: sample.text).map(\.kind))
      truePositives += actualKinds.intersection(sample.expectedKinds).count
      falsePositives += actualKinds.subtracting(sample.expectedKinds).count
      falseNegatives += sample.expectedKinds.subtracting(actualKinds).count
    }

    let precision = Double(truePositives) / Double(max(truePositives + falsePositives, 1))
    let recall = Double(truePositives) / Double(max(truePositives + falseNegatives, 1))

    XCTAssertGreaterThanOrEqual(precision, 0.99)
    XCTAssertGreaterThanOrEqual(recall, 0.99)
  }

  func testSensitiveRedactionVisionBoxConvertsToImageCoordinates() {
    let rect = AnnotateSensitiveRedactionService.imageRect(
      fromVisionBoundingBox: CGRect(x: 0.25, y: 0.2, width: 0.5, height: 0.1),
      imageSize: CGSize(width: 400, height: 200)
    )

    XCTAssertEqual(rect.origin.x, 100, accuracy: 0.0001)
    XCTAssertEqual(rect.origin.y, 140, accuracy: 0.0001)
    XCTAssertEqual(rect.width, 200, accuracy: 0.0001)
    XCTAssertEqual(rect.height, 20, accuracy: 0.0001)
  }

  func testVisionBoxConvertsToAnnotateCanvasCoordinates() {
    // Annotate bounds are bottom-left: a box near the top of the image has a large y.
    let rect = VisionImageGeometry.annotateRect(
      fromVisionBoundingBox: CGRect(x: 0.25, y: 0.8, width: 0.5, height: 0.1),
      imageSize: CGSize(width: 400, height: 200)
    )

    XCTAssertEqual(rect.origin.x, 100, accuracy: 0.0001)
    XCTAssertEqual(rect.origin.y, 160, accuracy: 0.0001)
    XCTAssertEqual(rect.width, 200, accuracy: 0.0001)
    XCTAssertEqual(rect.height, 20, accuracy: 0.0001)
  }

  func testSensitiveRedactionRegionsAreFlippedIntoAnnotateSpace() {
    let imageSize = CGSize(width: 400, height: 200)
    let visionBox = CGRect(x: 0.25, y: 0.8, width: 0.5, height: 0.1)
    let topLeft = AnnotateSensitiveRedactionService.imageRect(fromVisionBoundingBox: visionBox, imageSize: imageSize)

    let regions = AnnotateSensitiveRedactionService.annotateRegions(
      fromTopLeftRegions: [AnnotateSensitiveRedactionRegion(kind: .email, bounds: topLeft, confidence: 1)],
      imageSize: imageSize
    )

    XCTAssertEqual(regions.count, 1)
    XCTAssertEqual(regions[0].kind, .email)
    XCTAssertEqual(
      regions[0].bounds,
      VisionImageGeometry.annotateRect(fromVisionBoundingBox: visionBox, imageSize: imageSize)
    )
  }

  func testSensitiveRedactionDetectsEmailAtImageTopInAnnotateSpace() async throws {
    let imageSize = CGSize(width: 900, height: 600)
    let image = NSImage(size: imageSize, flipped: false) { bounds in
      NSColor.white.setFill()
      bounds.fill()
      let attributes: [NSAttributedString.Key: Any] = [
        .font: NSFont.systemFont(ofSize: 36, weight: .regular),
        .foregroundColor: NSColor.black,
      ]
      // Drawn near the top edge (bottom-left drawing space, like the canvas).
      ("Contact: john.appleseed@example.com" as NSString)
        .draw(at: CGPoint(x: 40, y: bounds.height - 90), withAttributes: attributes)
      ("Plain text near the bottom" as NSString)
        .draw(at: CGPoint(x: 40, y: 40), withAttributes: attributes)
      return true
    }

    let result = try await AnnotateSensitiveRedactionService().detectRegions(in: image)
    let emails = result.regions.filter { $0.kind == .email }

    XCTAssertFalse(emails.isEmpty, "Vision should find the e-mail address")
    for region in emails {
      XCTAssertGreaterThan(region.bounds.minY, imageSize.height / 2, "Region must sit at the top, not mirrored to the bottom")
      XCTAssertTrue(region.bounds.intersects(CGRect(x: 40, y: imageSize.height - 90, width: 800, height: 50)))
    }
  }

  func testSensitiveRedactionRectUsesFullLineBoundsWhenMatchCoversMostOCRLine() {
    let text = "admin@example.com"
    let matchRange = NSRange(text.startIndex..<text.endIndex, in: text)
    let lineRect = CGRect(x: 10, y: 18, width: 120, height: 18)
    let tightMatchRect = CGRect(x: 28, y: 22, width: 80, height: 10)

    let rect = AnnotateSensitiveRedactionService.redactionRect(
      forMatchRect: tightMatchRect,
      lineRect: lineRect,
      matchRange: matchRange,
      text: text,
      kind: .email,
      imageSize: CGSize(width: 200, height: 100)
    )

    XCTAssertTrue(rect.contains(lineRect))
  }

  func testSensitiveRedactionRectKeepsSubstringBoundsScopedInsideLongOCRLine() {
    let text = "Email admin@example.com sent to finance"
    let matchRange = (text as NSString).range(of: "admin@example.com")
    let lineRect = CGRect(x: 10, y: 18, width: 240, height: 18)
    let tightMatchRect = CGRect(x: 60, y: 22, width: 100, height: 10)

    let rect = AnnotateSensitiveRedactionService.redactionRect(
      forMatchRect: tightMatchRect,
      lineRect: lineRect,
      matchRange: matchRange,
      text: text,
      kind: .email,
      imageSize: CGSize(width: 300, height: 100)
    )

    XCTAssertTrue(rect.contains(tightMatchRect))
    XCTAssertFalse(rect.contains(lineRect))
    XCTAssertGreaterThan(rect.minX, lineRect.minX)
    XCTAssertLessThan(rect.maxX, lineRect.maxX)
  }

  @MainActor
  func testApplySensitiveRedactionsAddsEditableBlurBatchWithSingleUndo() throws {
    let cgImage = try XCTUnwrap(TestImageFactory.solidColor(width: 200, height: 100))
    let image = NSImage(cgImage: cgImage, size: NSSize(width: 200, height: 100))
    let state = makeAnnotateState()
    state.loadImage(image)
    let expectedBlurProperties = state.annotationCreationProperties(for: .blur)

    let insertedCount = state.applySensitiveRedactionRegions([
      AnnotateSensitiveRedactionRegion(
        kind: .email,
        bounds: CGRect(x: 10, y: 12, width: 80, height: 18),
        confidence: 0.95
      ),
      AnnotateSensitiveRedactionRegion(
        kind: .accessToken,
        bounds: CGRect(x: 120, y: 48, width: 60, height: 16),
        confidence: 0.98
      )
    ])

    XCTAssertEqual(insertedCount, 2)
    XCTAssertEqual(state.annotations.count, 2)
    XCTAssertEqual(state.selectedAnnotationIds.count, 2)
    XCTAssertTrue(state.hasUnsavedChanges)
    XCTAssertTrue(state.canUndo)
    for annotation in state.annotations {
      guard case .blur(.pixelated) = annotation.type else {
        XCTFail("Expected pixelated blur annotation")
        return
      }
      XCTAssertEqual(annotation.properties, expectedBlurProperties)
    }

    state.undo()

    XCTAssertTrue(state.annotations.isEmpty)
    XCTAssertFalse(state.hasSelectedAnnotations)
  }

  @MainActor
  func testApplySensitiveRedactionsUsesBlurQuickPropertiesDefaults() throws {
    let cgImage = try XCTUnwrap(TestImageFactory.solidColor(width: 200, height: 100))
    let image = NSImage(cgImage: cgImage, size: NSSize(width: 200, height: 100))
    let state = makeAnnotateState(defaults: UserDefaultsFactory.make())
    state.loadImage(image)
    state.activateTool(.blur)

    XCTAssertEqual(state.annotationCreationProperties(for: .blur).strokeWidth, 1)
    XCTAssertEqual(state.quickStrokeWidthDisplayText, "8")

    state.quickStrokeWidthBinding.wrappedValue = 6
    state.setActiveBlurType(.gaussian)
    let expectedBlurProperties = state.annotationCreationProperties(for: .blur)

    let insertedCount = state.applySensitiveRedactionRegions([
      AnnotateSensitiveRedactionRegion(
        kind: .email,
        bounds: CGRect(x: 10, y: 12, width: 80, height: 18),
        confidence: 0.95
      )
    ])

    XCTAssertEqual(insertedCount, 1)
    let annotation = try XCTUnwrap(state.annotations.first)
    guard case .blur(.gaussian) = annotation.type else {
      XCTFail("Expected gaussian blur annotation")
      return
    }
    XCTAssertEqual(annotation.properties, expectedBlurProperties)
    XCTAssertEqual(state.quickPropertiesTool, .blur)
    XCTAssertTrue(state.quickPropertiesSupportsBlurType)
    XCTAssertTrue(state.quickPropertiesSupportsStrokeWidth)
    XCTAssertEqual(state.quickStrokeWidthBinding.wrappedValue, 6)
  }

  @MainActor
  func testActivateToolNotifiesOnlyForExplicitActivation() {
    let state = makeAnnotateState(defaults: UserDefaultsFactory.make())
    var activatedTools: [AnnotationToolType] = []
    state.onToolActivated = { activatedTools.append($0) }

    state.activateTool(.arrow)
    state.selectedTool = .text

    XCTAssertEqual(state.selectedTool, .text)
    XCTAssertEqual(activatedTools, [.arrow])
  }

  func testInlineAreaControls_nearFullscreenSelectionUsesBottomInnerPlacement() {
    let containerSize = CGSize(width: 1512, height: 982)
    let rect = CGRect(origin: .zero, size: containerSize)

    let placement = InlineAreaControlGeometry.placement(
      for: rect,
      containerSize: containerSize,
      showsProperties: true,
      propertiesContentWidth: 0,
      controlInsets: .zero
    )

    let reservedHeight = InlineAreaLayout.reservedControlHeight(showsProperties: true)
    let expectedGroupTop = containerSize.height - InlineAreaLayout.screenPadding - reservedHeight
    XCTAssertEqual(
      placement.toolbarCenter.y,
      expectedGroupTop + InlineAreaLayout.toolbarHeight / 2,
      accuracy: 0.0001
    )
    XCTAssertEqual(
      placement.propertiesCenter.y + InlineAreaLayout.propertiesHeight / 2,
      containerSize.height - InlineAreaLayout.screenPadding,
      accuracy: 0.0001
    )
    XCTAssertGreaterThan(placement.toolbarCenter.y, containerSize.height / 2)
  }

  func testInlineAreaControls_respectsTopInsetWhenClampedAboveSelection() {
    let containerSize = CGSize(width: 1512, height: 982)
    let rect = CGRect(x: 80, y: 120, width: 1200, height: 862)
    let controlInsets = InlineAreaControlInsets(top: 60)

    let placement = InlineAreaControlGeometry.placement(
      for: rect,
      containerSize: containerSize,
      showsProperties: false,
      propertiesContentWidth: 0,
      controlInsets: controlInsets
    )

    XCTAssertEqual(
      placement.toolbarCenter.y - InlineAreaLayout.toolbarHeight / 2,
      controlInsets.controlTopPadding,
      accuracy: 0.0001
    )
    XCTAssertLessThanOrEqual(
      placement.toolbarCenter.y + InlineAreaLayout.toolbarHeight / 2,
      rect.minY + 0.0001
    )
  }

  func testInlineAreaControls_keepsAbovePlacementWhenThereIsEnoughRoom() {
    let containerSize = CGSize(width: 1512, height: 982)
    let rect = CGRect(x: 120, y: 200, width: 900, height: 300)

    let placement = InlineAreaControlGeometry.placement(
      for: rect,
      containerSize: containerSize,
      showsProperties: false,
      propertiesContentWidth: 0,
      controlInsets: .zero
    )

    XCTAssertEqual(
      placement.toolbarCenter.y,
      rect.minY - InlineAreaLayout.selectionGap - InlineAreaLayout.toolbarHeight / 2,
      accuracy: 0.0001
    )
  }

  func testInlineAreaActionRail_usesLeftOutsideWhenRightOutsideUnavailable() {
    let containerSize = CGSize(width: 400, height: 300)
    let rect = CGRect(x: 320, y: 60, width: 64, height: 180)

    let placement = InlineAreaControlGeometry.placement(
      for: rect,
      containerSize: containerSize,
      showsProperties: false,
      propertiesContentWidth: 0,
      controlInsets: .zero
    )

    XCTAssertLessThan(
      placement.actionRailCenter.x + InlineAreaLayout.actionRailWidth / 2,
      rect.minX
    )
  }

  func testInlineAreaActionRail_usesRightInnerWhenNoOutsideHorizontalRoom() {
    let containerSize = CGSize(width: 400, height: 300)
    let rect = CGRect(x: 0, y: 20, width: 400, height: 260)

    let placement = InlineAreaControlGeometry.placement(
      for: rect,
      containerSize: containerSize,
      showsProperties: false,
      propertiesContentWidth: 0,
      controlInsets: .zero
    )

    let maximumX = containerSize.width
      - InlineAreaLayout.actionRailWidth / 2
      - InlineAreaLayout.screenPadding
    XCTAssertEqual(placement.actionRailCenter.x, maximumX, accuracy: 0.0001)
    XCTAssertGreaterThan(placement.actionRailCenter.x, rect.midX)
    XCTAssertLessThanOrEqual(
      placement.actionRailCenter.x + InlineAreaLayout.actionRailWidth / 2,
      rect.maxX + 0.0001
    )
  }

  func testInlineAreaIntelligenceDock_hangsBelowSelectionWhenToolbarIsAbove() {
    let containerSize = CGSize(width: 1512, height: 982)
    let rect = CGRect(x: 120, y: 200, width: 900, height: 300)

    let placement = InlineAreaControlGeometry.placement(
      for: rect,
      containerSize: containerSize,
      showsProperties: true,
      propertiesContentWidth: 0,
      controlInsets: .zero
    )

    XCTAssertLessThan(placement.toolbarCenter.y, rect.minY)
    XCTAssertTrue(placement.intelligenceDockGrowsDown)
    XCTAssertEqual(placement.intelligenceDockAnchor.x, rect.midX, accuracy: 0.0001)
    XCTAssertEqual(
      placement.intelligenceDockAnchor.y,
      rect.maxY + InlineAreaLayout.selectionGap,
      accuracy: 0.0001
    )
  }

  func testInlineAreaIntelligenceDock_sitsInsideBottomWhenSelectionReachesScreenBottom() {
    let containerSize = CGSize(width: 1512, height: 982)
    let rect = CGRect(x: 120, y: 300, width: 900, height: 682)
    let controlInsets = InlineAreaControlInsets.zero

    let placement = InlineAreaControlGeometry.placement(
      for: rect,
      containerSize: containerSize,
      showsProperties: false,
      propertiesContentWidth: 0,
      controlInsets: controlInsets
    )

    XCTAssertLessThan(placement.toolbarCenter.y, rect.minY)
    XCTAssertFalse(placement.intelligenceDockGrowsDown)
    XCTAssertEqual(
      placement.intelligenceDockAnchor.y,
      containerSize.height - controlInsets.controlBottomPadding,
      accuracy: 0.0001
    )
  }

  func testInlineAreaIntelligenceDock_fullscreenSelectionKeepsDockAwayFromInnerToolbar() {
    let containerSize = CGSize(width: 1512, height: 982)
    let rect = CGRect(origin: .zero, size: containerSize)
    let controlInsets = InlineAreaControlInsets.zero

    let placement = InlineAreaControlGeometry.placement(
      for: rect,
      containerSize: containerSize,
      showsProperties: true,
      propertiesContentWidth: 0,
      controlInsets: controlInsets
    )

    XCTAssertGreaterThan(placement.toolbarCenter.y, rect.midY)
    XCTAssertTrue(placement.intelligenceDockGrowsDown)
    XCTAssertEqual(
      placement.intelligenceDockAnchor.y,
      controlInsets.controlTopPadding,
      accuracy: 0.0001
    )
  }

  func testInlineAreaToolbarPreferredWidthFitsEveryInlineTool() {
    let toolCount = AnnotationToolType.inlineToolGroups.reduce(0) { $0 + $1.count }
    XCTAssertEqual(toolCount, AnnotationToolType.inlineAnnotateTools.count)
    // Tools plus the move grip, undo and redo, each at least one button wide.
    XCTAssertGreaterThan(
      InlineAreaLayout.toolbarPreferredWidth,
      CGFloat(toolCount + 3) * ToolbarConstants.iconButtonSize
    )
  }

  func testInlineAreaControlInsetsPreferVisibleFrameAndSafeArea() {
    let insets = InlineAreaControlInsets(
      screenFrame: CGRect(x: 0, y: 0, width: 1512, height: 982),
      visibleFrame: CGRect(x: 40, y: 50, width: 1432, height: 900),
      safeAreaInsets: NSEdgeInsets(top: 70, left: 12, bottom: 10, right: 24)
    )

    XCTAssertEqual(insets.top, 70)
    XCTAssertEqual(insets.leading, 40)
    XCTAssertEqual(insets.bottom, 50)
    XCTAssertEqual(insets.trailing, 40)
  }

  func testInlineAreaDesktopFrameUsesUnionOfDisplayFrames() {
    let desktopFrame = InlineAreaAnnotateSession.desktopFrame(for: [
      CGRect(x: 0, y: 0, width: 300, height: 200),
      CGRect(x: 300, y: -100, width: 200, height: 160),
    ])

    XCTAssertEqual(desktopFrame, CGRect(x: 0, y: -100, width: 500, height: 300))
  }

  func testInlineAreaLocalFrameMapsScreenFrameIntoTopLeftDesktopCoordinates() {
    let desktopFrame = CGRect(x: -200, y: -100, width: 700, height: 300)
    let screenFrame = CGRect(x: 300, y: -100, width: 200, height: 160)

    let localFrame = InlineAreaAnnotateSession.localFrame(for: screenFrame, in: desktopFrame)

    XCTAssertEqual(localFrame, CGRect(x: 500, y: 140, width: 200, height: 160))
  }

  func testInlineAreaScreenRectConvertsDesktopLocalSelectionToScreenCoordinates() {
    let desktopFrame = CGRect(x: -200, y: -100, width: 700, height: 300)
    let localRect = CGRect(x: 250, y: 40, width: 120, height: 80)

    let screenRect = InlineAreaAnnotateSession.screenRect(for: localRect, in: desktopFrame)

    XCTAssertEqual(screenRect, CGRect(x: 50, y: 80, width: 120, height: 80))
  }

  func testInlineAreaLocalRectConvertsAlignedScreenRectToDesktopLocalCoordinates() {
    let desktopFrame = CGRect(x: -200, y: -100, width: 700, height: 300)
    let screenRect = CGRect(x: 50, y: 80, width: 120.5, height: 80.5)

    let localRect = InlineAreaAnnotateSession.localRect(for: screenRect, in: desktopFrame)

    XCTAssertEqual(localRect.origin.x, 250.0, accuracy: 0.0001)
    XCTAssertEqual(localRect.origin.y, 39.5, accuracy: 0.0001)
    XCTAssertEqual(localRect.width, 120.5, accuracy: 0.0001)
    XCTAssertEqual(localRect.height, 80.5, accuracy: 0.0001)
  }

  func testInlineAreaDisplayIDsIntersectingSpanningSelectionReturnsAllTouchedDisplays() {
    let screenFramesByDisplayID: [CGDirectDisplayID: CGRect] = [
      1: CGRect(x: 0, y: 0, width: 200, height: 200),
      2: CGRect(x: 200, y: 0, width: 200, height: 200),
      3: CGRect(x: 0, y: 200, width: 200, height: 200),
    ]
    let selection = CGRect(x: 150, y: 40, width: 120, height: 80)

    let displayIDs = InlineAreaAnnotateSession.displayIDsIntersecting(
      selection,
      screenFramesByDisplayID: screenFramesByDisplayID
    )

    XCTAssertEqual(displayIDs, [1, 2])
  }

  func testInlineAreaPrimaryDisplayIDUsesLargestIntersection() {
    let screenFramesByDisplayID: [CGDirectDisplayID: CGRect] = [
      1: CGRect(x: 0, y: 0, width: 200, height: 200),
      2: CGRect(x: 200, y: 0, width: 200, height: 200),
    ]
    let selection = CGRect(x: 170, y: 40, width: 160, height: 80)

    let displayID = InlineAreaAnnotateSession.primaryDisplayID(
      for: selection,
      screenFramesByDisplayID: screenFramesByDisplayID,
      fallback: 1
    )

    XCTAssertEqual(displayID, 2)
  }

  @MainActor
  func testAnnotateState_undoAfterNewTextCreationRemovesTextAnnotation() {
    let state = makeAnnotateState()

    state.saveState()
    let annotation = AnnotationItem(
      type: .text("Hello"),
      bounds: CGRect(x: 20, y: 20, width: 120, height: 32),
      properties: AnnotationProperties(fontSize: 18)
    )
    state.annotations.append(annotation)
    state.selectedAnnotationId = annotation.id
    state.beginTextEditing(id: annotation.id, recordsUndo: false)
    state.commitTextEditing()

    state.undo()

    XCTAssertTrue(state.annotations.isEmpty)
  }

  @MainActor
  func testAnnotateState_undoRedoExistingTextEditRestoresText() throws {
    let state = makeAnnotateState()
    let annotation = AnnotationItem(
      type: .text("Original"),
      bounds: CGRect(x: 20, y: 20, width: 140, height: 32),
      properties: AnnotationProperties(fontSize: 18)
    )
    state.annotations = [annotation]
    state.selectedAnnotationId = annotation.id

    state.beginTextEditing(id: annotation.id)
    state.updateAnnotationText(id: annotation.id, text: "Changed")
    state.commitTextEditing()
    state.undo()

    let undone = try XCTUnwrap(state.annotations.first)
    guard case .text(let undoneText) = undone.type else {
      return XCTFail("Expected text annotation after undo")
    }
    XCTAssertEqual(undoneText, "Original")

    state.redo()

    let redone = try XCTUnwrap(state.annotations.first)
    guard case .text(let redoneText) = redone.type else {
      return XCTFail("Expected text annotation after redo")
    }
    XCTAssertEqual(redoneText, "Changed")
  }

  @MainActor
  func testAnnotateState_undoRedoTextFontSizeRestoresPropertiesAndBounds() throws {
    let state = makeAnnotateState()
    let originalBounds = CGRect(x: 20, y: 20, width: 180, height: 32)
    let annotation = AnnotationItem(
      type: .text("Resizable text"),
      bounds: originalBounds,
      properties: AnnotationProperties(fontSize: 18)
    )
    state.annotations = [annotation]
    state.selectedAnnotationId = annotation.id

    state.updateAnnotationProperties(id: annotation.id, fontSize: 36, recordsUndo: true)

    let resized = try XCTUnwrap(state.annotations.first)
    XCTAssertEqual(resized.properties.fontSize, 36)
    XCTAssertNotEqual(resized.bounds, originalBounds)

    state.undo()

    let undone = try XCTUnwrap(state.annotations.first)
    XCTAssertEqual(undone.properties.fontSize, 18)
    XCTAssertEqual(undone.bounds, originalBounds)

    state.redo()

    let redone = try XCTUnwrap(state.annotations.first)
    XCTAssertEqual(redone.properties.fontSize, 36)
  }

  @MainActor
  func testAnnotateState_replaceSourceImagePreservingAnnotationsAppliesOffset() throws {
    let state = makeAnnotateState()
    let rectangle = AnnotationItem(
      type: .rectangle,
      bounds: CGRect(x: 20, y: 30, width: 80, height: 44),
      properties: AnnotationProperties()
    )
    let line = AnnotationItem(
      type: .line(start: CGPoint(x: 12, y: 18), end: CGPoint(x: 48, y: 52)),
      bounds: CGRect(x: 12, y: 18, width: 36, height: 34),
      properties: AnnotationProperties()
    )
    state.annotations = [rectangle, line]

    state.replaceSourceImagePreservingAnnotations(
      NSImage(size: CGSize(width: 320, height: 220)),
      annotationOffset: CGPoint(x: 14, y: -6)
    )

    XCTAssertEqual(state.sourceImage?.size.width ?? 0, 320, accuracy: 0.0001)
    XCTAssertEqual(state.sourceImage?.size.height ?? 0, 220, accuracy: 0.0001)

    let shiftedRectangle = try XCTUnwrap(state.annotations.first(where: { $0.id == rectangle.id }))
    XCTAssertEqual(shiftedRectangle.bounds, rectangle.bounds.offsetBy(dx: 14, dy: -6))

    let shiftedLine = try XCTUnwrap(state.annotations.first(where: { $0.id == line.id }))
    guard case .line(let start, let end) = shiftedLine.type else {
      return XCTFail("Expected shifted line annotation")
    }
    XCTAssertEqual(start, CGPoint(x: 26, y: 12))
    XCTAssertEqual(end, CGPoint(x: 62, y: 46))
    XCTAssertEqual(shiftedLine.bounds, line.bounds.offsetBy(dx: 14, dy: -6))
  }

  @MainActor
  func testAnnotateState_updateTextKeepsWidthAndTopLeftAnchor() throws {
    let state = makeAnnotateState()
    state.sourceImage = NSImage(size: CGSize(width: 300, height: 200))
    let originalBounds = CGRect(x: 20, y: 140, width: 80, height: 28)
    let annotation = AnnotationItem(
      type: .text(""),
      bounds: originalBounds,
      properties: AnnotationProperties(fontSize: 18)
    )
    state.annotations = [annotation]

    state.updateAnnotationText(
      id: annotation.id,
      text: "A much longer textbox value"
    )

    let resized = try XCTUnwrap(state.annotations.first)
    XCTAssertEqual(resized.bounds.minX, originalBounds.minX, accuracy: 0.0001)
    XCTAssertEqual(resized.bounds.maxY, originalBounds.maxY, accuracy: 0.0001)
    XCTAssertEqual(resized.bounds.width, originalBounds.width, accuracy: 0.0001)
    XCTAssertGreaterThan(resized.bounds.height, originalBounds.height)
  }

  @MainActor
  func testAnnotateState_updateTextExpandsTooShortInitialHeight() throws {
    let state = makeAnnotateState()
    state.sourceImage = NSImage(size: CGSize(width: 300, height: 200))
    let originalBounds = CGRect(x: 20, y: 160, width: 200, height: 8)
    let annotation = AnnotationItem(
      type: .text(""),
      bounds: originalBounds,
      properties: AnnotationProperties(fontSize: 18)
    )
    state.annotations = [annotation]

    state.updateAnnotationText(id: annotation.id, text: "asdasdsad")

    let resized = try XCTUnwrap(state.annotations.first)
    XCTAssertEqual(resized.bounds.minX, originalBounds.minX, accuracy: 0.0001)
    XCTAssertEqual(resized.bounds.maxY, originalBounds.maxY, accuracy: 0.0001)
    XCTAssertGreaterThan(resized.bounds.height, originalBounds.height)
    XCTAssertGreaterThanOrEqual(
      resized.bounds.height,
      AnnotateTextLayout.minimumHeight(for: AnnotateTextLayout.font(size: 18))
    )
  }

  @MainActor
  func testAnnotateState_updateTextWrapsAtActiveCanvasRightEdge() throws {
    let state = makeAnnotateState()
    state.sourceImage = NSImage(size: CGSize(width: 120, height: 120))
    let originalBounds = CGRect(x: 80, y: 80, width: 30, height: 28)
    let annotation = AnnotationItem(
      type: .text(""),
      bounds: originalBounds,
      properties: AnnotationProperties(fontSize: 18)
    )
    state.annotations = [annotation]

    state.updateAnnotationText(
      id: annotation.id,
      text: "asdasdasdaasdasdasdaasdasdasdaasdasdasda"
    )

    let resized = try XCTUnwrap(state.annotations.first)
    XCTAssertLessThanOrEqual(resized.bounds.maxX, state.activeAnnotationBounds.maxX + 0.0001)
    XCTAssertEqual(resized.bounds.minX, originalBounds.minX, accuracy: 0.0001)
    XCTAssertEqual(resized.bounds.maxY, originalBounds.maxY, accuracy: 0.0001)
    XCTAssertGreaterThan(resized.bounds.height, originalBounds.height)
  }

  func testAnnotateTextLayout_textEditorInsetScalesWithCanvasZoom() {
    let halfScaleInset = AnnotateTextLayout.textEditorInset(scale: 0.5)
    XCTAssertEqual(halfScaleInset.width, AnnotateTextLayout.horizontalPadding * 0.5, accuracy: 0.0001)
    XCTAssertEqual(halfScaleInset.height, AnnotateTextLayout.verticalPadding * 0.5, accuracy: 0.0001)

    let doubleScaleInset = AnnotateTextLayout.textEditorInset(scale: 2)
    XCTAssertEqual(doubleScaleInset.width, AnnotateTextLayout.horizontalPadding * 2, accuracy: 0.0001)
    XCTAssertEqual(doubleScaleInset.height, AnnotateTextLayout.verticalPadding * 2, accuracy: 0.0001)
  }

  func testAnnotationFactory_createsCounterCenteredAtStart() {
    let annotation = AnnotationFactory.createAnnotation(
      tool: .counter,
      from: CGPoint(x: 50, y: 60),
      to: CGPoint(x: 50, y: 60),
      path: [],
      context: makeContext(counterValue: 5)
    )

    guard case .counter(5) = annotation?.type else {
      return XCTFail("Expected counter value 5, got \(String(describing: annotation?.type))")
    }
    XCTAssertEqual(annotation?.bounds, CGRect(x: 38, y: 48, width: 24, height: 24))
  }

  func testAnnotationFactory_rejectsNonDrawingToolsAndSinglePointPaths() {
    let context = makeContext()
    let start = CGPoint(x: 10, y: 20)

    XCTAssertNil(AnnotationFactory.createAnnotation(tool: .selection, from: start, to: start, path: [], context: context))
    XCTAssertNil(AnnotationFactory.createAnnotation(tool: .crop, from: start, to: start, path: [], context: context))
    XCTAssertNil(AnnotationFactory.createAnnotation(tool: .text, from: start, to: start, path: [], context: context))
    XCTAssertNil(AnnotationFactory.createAnnotation(tool: .mockup, from: start, to: start, path: [], context: context))
    XCTAssertNil(AnnotationFactory.createAnnotation(tool: .pencil, from: start, to: start, path: [start], context: context))
    XCTAssertNil(AnnotationFactory.createAnnotation(tool: .highlighter, from: start, to: start, path: [start], context: context))
  }

  func testAnnotationToolCreationPolicy_requiresDragExceptClickPlacementTools() {
    for tool in [AnnotationToolType.rectangle, .filledRectangle, .oval, .arrow, .line, .blur, .watermark] {
      XCTAssertTrue(tool.requiresDragToCreateAnnotation, "\(tool) should not create a new item from an empty click.")
    }

    for tool in [AnnotationToolType.selection, .crop, .text, .highlighter, .counter, .pencil, .mockup] {
      XCTAssertFalse(tool.requiresDragToCreateAnnotation, "\(tool) keeps its existing non-drag behavior.")
    }
  }

  @MainActor
  func testCanvasFirstMouseHandlingIsOptIn() {
    let state = makeAnnotateState()
    let editorCanvas = DrawingCanvasNSView(state: state)
    let inlineCanvas = DrawingCanvasNSView(state: state, acceptsFirstMouse: true)

    XCTAssertFalse(editorCanvas.acceptsFirstMouse(for: nil))
    XCTAssertTrue(inlineCanvas.acceptsFirstMouse(for: nil))
  }

  @MainActor
  func testCanvasBlankClickWithActiveShapeToolDeselectsItemButKeepsTool() {
    let state = makeAnnotateState()
    let annotation = AnnotationItem(
      type: .rectangle,
      bounds: CGRect(x: 10, y: 10, width: 40, height: 40),
      properties: AnnotationProperties()
    )
    state.annotations = [annotation]
    state.selectedAnnotationId = annotation.id
    state.selectedTool = .rectangle

    let canvas = DrawingCanvasNSView(state: state)
    canvas.frame = CGRect(x: 0, y: 0, width: 400, height: 300)
    canvas.displayScale = 1
    canvas.canvasBounds = CGRect(x: 0, y: 0, width: 400, height: 300)

    let clickPoint = CGPoint(x: 220, y: 180)
    let mouseDown = makeMouseEvent(type: .leftMouseDown, location: clickPoint)
    let mouseUp = makeMouseEvent(type: .leftMouseUp, location: clickPoint)

    canvas.mouseDown(with: mouseDown)
    canvas.mouseUp(with: mouseUp)

    XCTAssertNil(state.selectedAnnotationId)
    XCTAssertFalse(state.hasSelectedAnnotations)
    XCTAssertEqual(state.selectedTool, .rectangle)
    XCTAssertEqual(state.annotations.count, 1)
  }

  @MainActor
  func testCanvasRectangleToolStartsDrawingOnExistingAnnotation() throws {
    let state = makeAnnotateState()
    let existing = AnnotationItem(
      type: .rectangle,
      bounds: CGRect(x: 10, y: 10, width: 80, height: 80),
      properties: AnnotationProperties()
    )
    state.annotations = [existing]
    state.selectedTool = .rectangle

    let canvas = DrawingCanvasNSView(state: state)
    canvas.frame = CGRect(x: 0, y: 0, width: 400, height: 300)
    canvas.displayScale = 1
    canvas.canvasBounds = CGRect(x: 0, y: 0, width: 400, height: 300)

    let start = CGPoint(x: 30, y: 30)
    let end = CGPoint(x: 160, y: 120)
    canvas.mouseDown(with: makeMouseEvent(type: .leftMouseDown, location: start))
    canvas.mouseDragged(with: makeMouseEvent(type: .leftMouseDragged, location: end))
    canvas.mouseUp(with: makeMouseEvent(type: .leftMouseUp, location: end))

    XCTAssertEqual(state.annotations.count, 2)
    XCTAssertEqual(state.annotations[0].id, existing.id)
    XCTAssertEqual(state.annotations[0].bounds, existing.bounds)

    let created = try XCTUnwrap(state.annotations.last)
    guard case .rectangle = created.type else {
      return XCTFail("Expected a new rectangle annotation, got \(created.type)")
    }
    XCTAssertEqual(created.bounds, CGRect(x: 30, y: 30, width: 130, height: 90))
    XCTAssertEqual(state.selectedAnnotationId, created.id)
  }

  @MainActor
  func testCanvasSpotlightToolCreatesNewSpotlightOverExistingSpotlight() throws {
    let state = makeAnnotateState()
    let existing = AnnotationItem(
      type: .spotlight,
      bounds: CGRect(x: 10, y: 10, width: 80, height: 80),
      properties: AnnotationProperties()
    )
    state.annotations = [existing]
    state.selectedAnnotationId = existing.id
    state.selectedTool = .spotlight

    let canvas = DrawingCanvasNSView(state: state)
    canvas.frame = CGRect(x: 0, y: 0, width: 400, height: 300)
    canvas.displayScale = 1
    canvas.canvasBounds = CGRect(x: 0, y: 0, width: 400, height: 300)

    let start = CGPoint(x: 30, y: 30)
    let end = CGPoint(x: 160, y: 120)
    canvas.mouseDown(with: makeMouseEvent(type: .leftMouseDown, location: start))
    canvas.mouseDragged(with: makeMouseEvent(type: .leftMouseDragged, location: end))
    canvas.mouseUp(with: makeMouseEvent(type: .leftMouseUp, location: end))

    XCTAssertEqual(state.annotations.count, 2)
    XCTAssertEqual(state.annotations[0].id, existing.id)
    XCTAssertEqual(state.annotations[0].bounds, existing.bounds)

    let created = try XCTUnwrap(state.annotations.last)
    XCTAssertEqual(created.type, .spotlight)
    XCTAssertEqual(created.bounds, CGRect(x: 30, y: 30, width: 130, height: 90))
  }

  @MainActor
  func testCanvasRectangleToolCreatesNewRectangleOverExistingSpotlight() throws {
    let state = makeAnnotateState()
    let existing = AnnotationItem(
      type: .spotlight,
      bounds: CGRect(x: 10, y: 10, width: 80, height: 80),
      properties: AnnotationProperties()
    )
    state.annotations = [existing]
    state.selectedTool = .rectangle

    let canvas = DrawingCanvasNSView(state: state)
    canvas.frame = CGRect(x: 0, y: 0, width: 400, height: 300)
    canvas.displayScale = 1
    canvas.canvasBounds = CGRect(x: 0, y: 0, width: 400, height: 300)

    let start = CGPoint(x: 30, y: 30)
    let end = CGPoint(x: 160, y: 120)
    canvas.mouseDown(with: makeMouseEvent(type: .leftMouseDown, location: start))
    canvas.mouseDragged(with: makeMouseEvent(type: .leftMouseDragged, location: end))
    canvas.mouseUp(with: makeMouseEvent(type: .leftMouseUp, location: end))

    XCTAssertEqual(state.annotations.count, 2)
    XCTAssertEqual(state.annotations[0].id, existing.id)
    XCTAssertEqual(state.annotations[0].bounds, existing.bounds)

    let created = try XCTUnwrap(state.annotations.last)
    XCTAssertEqual(created.type, .rectangle)
    XCTAssertEqual(created.bounds, CGRect(x: 30, y: 30, width: 130, height: 90))
  }

  @MainActor
  func testCanvasArrowToolStartsDrawingOnExistingAnnotation() throws {
    let state = makeAnnotateState()
    let existing = AnnotationItem(
      type: .rectangle,
      bounds: CGRect(x: 10, y: 10, width: 80, height: 80),
      properties: AnnotationProperties()
    )
    state.annotations = [existing]
    state.selectedTool = .arrow
    state.arrowStyle = .straight

    let canvas = DrawingCanvasNSView(state: state)
    canvas.frame = CGRect(x: 0, y: 0, width: 400, height: 300)
    canvas.displayScale = 1
    canvas.canvasBounds = CGRect(x: 0, y: 0, width: 400, height: 300)

    let start = CGPoint(x: 30, y: 30)
    let end = CGPoint(x: 160, y: 120)
    canvas.mouseDown(with: makeMouseEvent(type: .leftMouseDown, location: start))
    canvas.mouseDragged(with: makeMouseEvent(type: .leftMouseDragged, location: end))
    canvas.mouseUp(with: makeMouseEvent(type: .leftMouseUp, location: end))

    XCTAssertEqual(state.annotations.count, 2)
    XCTAssertEqual(state.annotations[0].id, existing.id)
    XCTAssertEqual(state.annotations[0].bounds, existing.bounds)

    let created = try XCTUnwrap(state.annotations.last)
    guard case .arrow(let geometry) = created.type else {
      return XCTFail("Expected a new arrow annotation, got \(created.type)")
    }
    XCTAssertEqual(geometry.start, start)
    XCTAssertEqual(geometry.end, end)
    XCTAssertEqual(state.selectedAnnotationId, created.id)
  }

  @MainActor
  func testCanvasSelectionToolMovesExistingAnnotation() throws {
    let state = makeAnnotateState()
    let existing = AnnotationItem(
      type: .rectangle,
      bounds: CGRect(x: 10, y: 10, width: 80, height: 80),
      properties: AnnotationProperties()
    )
    state.annotations = [existing]
    state.selectedTool = .selection

    let canvas = DrawingCanvasNSView(state: state)
    canvas.frame = CGRect(x: 0, y: 0, width: 400, height: 300)
    canvas.displayScale = 1
    canvas.canvasBounds = CGRect(x: 0, y: 0, width: 400, height: 300)

    let start = CGPoint(x: 30, y: 30)
    let end = CGPoint(x: 160, y: 120)
    canvas.mouseDown(with: makeMouseEvent(type: .leftMouseDown, location: start))
    canvas.mouseDragged(with: makeMouseEvent(type: .leftMouseDragged, location: end))
    canvas.mouseUp(with: makeMouseEvent(type: .leftMouseUp, location: end))

    XCTAssertEqual(state.annotations.count, 1)
    let moved = try XCTUnwrap(state.annotations.first)
    XCTAssertEqual(moved.id, existing.id)
    XCTAssertEqual(moved.bounds, existing.bounds.offsetBy(dx: 130, dy: 90))
    XCTAssertEqual(state.selectedAnnotationId, existing.id)
  }

  @MainActor
  func testCanvasSelectionToolKeepsMovingSelectedAnnotationAcrossRepeatedDrags() async {
    let state = makeAnnotateState()
    let existing = AnnotationItem(
      type: .rectangle,
      bounds: CGRect(x: 10, y: 10, width: 80, height: 80),
      properties: AnnotationProperties()
    )
    state.annotations = [existing]
    state.selectedTool = .selection

    let canvas = DrawingCanvasNSView(state: state)
    canvas.frame = CGRect(x: 0, y: 0, width: 400, height: 300)
    canvas.displayScale = 1
    canvas.canvasBounds = CGRect(x: 0, y: 0, width: 400, height: 300)

    func drag(from start: CGPoint, to end: CGPoint) {
      canvas.mouseDown(with: makeMouseEvent(type: .leftMouseDown, location: start))
      canvas.mouseDragged(with: makeMouseEvent(type: .leftMouseDragged, location: end))
      canvas.mouseUp(with: makeMouseEvent(type: .leftMouseUp, location: end))
    }

    drag(from: CGPoint(x: 30, y: 30), to: CGPoint(x: 160, y: 120))
    await Task.yield()

    XCTAssertEqual(state.selectedTool, .selection)
    XCTAssertEqual(state.selectedAnnotationIds, [existing.id])
    XCTAssertEqual(state.annotations.count, 1)
    XCTAssertEqual(
      state.annotations[0].bounds,
      CGRect(x: 140, y: 100, width: 80, height: 80)
    )

    drag(from: CGPoint(x: 160, y: 120), to: CGPoint(x: 210, y: 150))
    drag(from: CGPoint(x: 210, y: 150), to: CGPoint(x: 250, y: 180))

    XCTAssertEqual(state.selectedTool, .selection)
    XCTAssertEqual(state.selectedAnnotationIds, [existing.id])
    XCTAssertEqual(state.annotations.count, 1)
    XCTAssertEqual(
      state.annotations[0].bounds,
      CGRect(x: 230, y: 160, width: 80, height: 80)
    )
  }

  @MainActor
  func testCanvasEmptyDoubleClickOnlyFiresForAnUnmodifiedSelectionClick() {
    let state = makeAnnotateState()
    state.selectedTool = .selection
    let canvas = makeClickSelectCanvas(state: state)
    let point = CGPoint(x: 20, y: 20)
    var copies = 0
    canvas.onEmptyDoubleClick = { copies += 1 }

    func click(_ count: Int, flags: NSEvent.ModifierFlags = [], end: CGPoint? = nil) {
      canvas.mouseDown(with: makeMouseEvent(
        type: .leftMouseDown, location: point, modifierFlags: flags, clickCount: count))
      if let end {
        canvas.mouseDragged(with: makeMouseEvent(type: .leftMouseDragged, location: end))
      }
      canvas.mouseUp(with: makeMouseEvent(
        type: .leftMouseUp, location: end ?? point, modifierFlags: flags, clickCount: count))
    }

    click(1)
    XCTAssertEqual(copies, 0)
    click(2)
    XCTAssertEqual(copies, 1)
    click(3)
    for flag: NSEvent.ModifierFlags in [.shift, .control, .option, .command] {
      click(2, flags: flag)
    }
    click(2, end: CGPoint(x: 140, y: 110))

    let shape = AnnotationItem(
      type: .oval, bounds: CGRect(x: 10, y: 10, width: 20, height: 20),
      properties: AnnotationProperties()
    )
    state.annotations = [shape]
    click(2)
    XCTAssertEqual(state.selectedAnnotationIds, [shape.id])
    state.deselectAnnotation()
    state.annotations = []
    state.selectedTool = .rectangle
    click(2)
    XCTAssertEqual(copies, 1)
  }

  @MainActor
  func testCanvasDoubleClickOnRecognizedTextStillSelectsAWord() throws {
    let state = makeAnnotateState(defaults: UserDefaultsFactory.make())
    state.loadImage(try makeRetinaPixelPatternImage(pixelWidth: 400, pixelHeight: 300, scale: 1), url: nil)
    state.activateTool(.selection)
    let line = AnnotateSelectableTextLine(
      text: "Copy me",
      bounds: CGRect(x: 20, y: 100, width: 70, height: 20),
      characterRects: (0..<7).map { CGRect(x: 20 + $0 * 10, y: 100, width: 10, height: 20) }
    )
    state.setInteractiveTextLayoutForTesting(AnnotateInteractiveTextLayout(lines: [line]))
    let canvas = makeClickSelectCanvas(state: state)
    canvas.onEmptyDoubleClick = { XCTFail("Word selection must not copy the image") }
    let point = CGPoint(x: 35, y: 110)
    canvas.mouseDown(with: makeMouseEvent(type: .leftMouseDown, location: point, clickCount: 2))
    canvas.mouseUp(with: makeMouseEvent(type: .leftMouseUp, location: point, clickCount: 2))
    XCTAssertEqual(state.selectedInteractiveText(), "Copy")
  }

  @MainActor
  func testCanvasMarqueeSelectionKeepsSelectionToolActiveForFollowUpMove() {
    let state = makeAnnotateState()
    let existing = AnnotationItem(
      type: .oval,
      bounds: CGRect(x: 40, y: 40, width: 80, height: 80),
      properties: AnnotationProperties()
    )
    state.annotations = [existing]
    state.selectedTool = .selection

    let canvas = DrawingCanvasNSView(state: state)
    canvas.frame = CGRect(x: 0, y: 0, width: 400, height: 300)
    canvas.displayScale = 1
    canvas.canvasBounds = CGRect(x: 0, y: 0, width: 400, height: 300)

    canvas.mouseDown(with: makeMouseEvent(type: .leftMouseDown, location: CGPoint(x: 20, y: 20)))
    canvas.mouseDragged(with: makeMouseEvent(type: .leftMouseDragged, location: CGPoint(x: 140, y: 140)))
    canvas.mouseUp(with: makeMouseEvent(type: .leftMouseUp, location: CGPoint(x: 140, y: 140)))

    XCTAssertEqual(state.selectedTool, .selection)
    XCTAssertEqual(state.selectedAnnotationIds, [existing.id])

    canvas.mouseDown(with: makeMouseEvent(type: .leftMouseDown, location: CGPoint(x: 60, y: 60)))
    canvas.mouseDragged(with: makeMouseEvent(type: .leftMouseDragged, location: CGPoint(x: 150, y: 110)))
    canvas.mouseUp(with: makeMouseEvent(type: .leftMouseUp, location: CGPoint(x: 150, y: 110)))

    XCTAssertEqual(state.annotations.count, 1)
    XCTAssertEqual(state.annotations[0].id, existing.id)
    XCTAssertEqual(
      state.annotations[0].bounds,
      CGRect(x: 130, y: 90, width: 80, height: 80)
    )

    canvas.mouseDown(with: makeMouseEvent(type: .leftMouseDown, location: CGPoint(x: 150, y: 110)))
    canvas.mouseDragged(with: makeMouseEvent(type: .leftMouseDragged, location: CGPoint(x: 180, y: 140)))
    canvas.mouseUp(with: makeMouseEvent(type: .leftMouseUp, location: CGPoint(x: 180, y: 140)))

    XCTAssertEqual(state.annotations.count, 1)
    XCTAssertEqual(state.annotations[0].id, existing.id)
    XCTAssertEqual(
      state.annotations[0].bounds,
      CGRect(x: 160, y: 120, width: 80, height: 80)
    )
    XCTAssertEqual(state.selectedTool, .selection)
  }

  @MainActor
  func testCanvasResizeHandleTakesPriorityOverDrawingTool() throws {
    let state = makeAnnotateState()
    let existing = AnnotationItem(
      type: .rectangle,
      bounds: CGRect(x: 50, y: 50, width: 80, height: 60),
      properties: AnnotationProperties()
    )
    state.annotations = [existing]
    state.selectedAnnotationId = existing.id
    state.selectedTool = .rectangle

    let canvas = DrawingCanvasNSView(state: state)
    canvas.frame = CGRect(x: 0, y: 0, width: 400, height: 300)
    canvas.displayScale = 1
    canvas.canvasBounds = CGRect(x: 0, y: 0, width: 400, height: 300)

    let handle = CGPoint(x: existing.bounds.maxX, y: existing.bounds.maxY)
    let resizedHandle = CGPoint(x: 160, y: 140)
    canvas.mouseDown(with: makeMouseEvent(type: .leftMouseDown, location: handle))
    canvas.mouseDragged(with: makeMouseEvent(type: .leftMouseDragged, location: resizedHandle))
    canvas.mouseUp(with: makeMouseEvent(type: .leftMouseUp, location: resizedHandle))

    XCTAssertEqual(state.annotations.count, 1)
    let resized = try XCTUnwrap(state.annotations.first)
    XCTAssertEqual(resized.id, existing.id)
    XCTAssertEqual(resized.bounds, CGRect(x: 50, y: 50, width: 110, height: 90))
    XCTAssertEqual(state.selectedAnnotationId, existing.id)
  }

  // MARK: - Click an annotation's edge to select it with a drawing tool

  @MainActor
  private func makeClickSelectCanvas(
    state: AnnotateState,
    bounds: CGRect = CGRect(x: 0, y: 0, width: 400, height: 300)
  ) -> DrawingCanvasNSView {
    let canvas = DrawingCanvasNSView(state: state)
    canvas.frame = CGRect(origin: .zero, size: bounds.size)
    canvas.displayScale = 1
    canvas.canvasBounds = bounds
    return canvas
  }

  @MainActor
  private func click(_ canvas: DrawingCanvasNSView, at point: CGPoint, modifierFlags: NSEvent.ModifierFlags = []) {
    canvas.mouseDown(with: makeMouseEvent(type: .leftMouseDown, location: point, modifierFlags: modifierFlags))
    canvas.mouseUp(with: makeMouseEvent(type: .leftMouseUp, location: point, modifierFlags: modifierFlags))
  }

  @MainActor
  private func drag(
    _ canvas: DrawingCanvasNSView,
    from start: CGPoint,
    to end: CGPoint,
    modifierFlags: NSEvent.ModifierFlags = []
  ) {
    canvas.mouseDown(with: makeMouseEvent(type: .leftMouseDown, location: start, modifierFlags: modifierFlags))
    canvas.mouseDragged(with: makeMouseEvent(type: .leftMouseDragged, location: end))
    canvas.mouseUp(with: makeMouseEvent(type: .leftMouseUp, location: end))
  }

  func testEdgeBandContainsRectangleAndFilledRectangleOnlyNearTheOutline() {
    for type in [AnnotationType.rectangle, .filledRectangle, .blur(.pixelated), .spotlight, .watermark("W")] {
      // Outlined shapes widen the band by half the stroke width (6 + 4 / 2 = 8);
      // blur and watermark keep the plain 6.
      let tolerance: CGFloat
      switch type {
      case .blur(_), .watermark: tolerance = 6
      default: tolerance = 8
      }
      let item = AnnotationItem(
        type: type,
        bounds: CGRect(x: 100, y: 100, width: 100, height: 80),
        properties: AnnotationProperties(strokeWidth: 4)
      )
      XCTAssertTrue(item.edgeBandContains(CGPoint(x: 100, y: 140), baseTolerance: 6), "\(type) left edge")
      XCTAssertTrue(item.edgeBandContains(CGPoint(x: 150, y: 180 + tolerance - 2), baseTolerance: 6), "\(type) just outside top edge")
      XCTAssertTrue(item.edgeBandContains(CGPoint(x: 100 + tolerance - 1, y: 140), baseTolerance: 6), "\(type) just inside left edge")
      XCTAssertFalse(item.edgeBandContains(CGPoint(x: 150, y: 140), baseTolerance: 6), "\(type) interior")
      XCTAssertFalse(item.edgeBandContains(CGPoint(x: 110, y: 140), baseTolerance: 6), "\(type) inside the band")
      XCTAssertFalse(item.edgeBandContains(CGPoint(x: 90, y: 140), baseTolerance: 6), "\(type) outside the band")
      // The full hit test still claims the interior.
      XCTAssertTrue(item.containsPoint(CGPoint(x: 150, y: 140), baseTolerance: 6), "\(type) containsPoint interior")
    }
  }

  func testEdgeBandContainsBlurAndWatermarkIgnoreStrokeWidthButOutlinedShapesKeepIt() {
    // For blur strokeWidth is the blur strength and watermark draws no outline,
    // so a high value must not widen the grab band. Tolerance stays 6.
    for type in [AnnotationType.blur(.pixelated), .watermark("W")] {
      let item = AnnotationItem(
        type: type,
        bounds: CGRect(x: 100, y: 100, width: 100, height: 80),
        properties: AnnotationProperties(strokeWidth: 20)
      )
      XCTAssertTrue(item.edgeBandContains(CGPoint(x: 103, y: 140), baseTolerance: 6), "\(type) inside the band")
      XCTAssertTrue(item.edgeBandContains(CGPoint(x: 95, y: 140), baseTolerance: 6), "\(type) outside, within the band")
      XCTAssertFalse(item.edgeBandContains(CGPoint(x: 110, y: 140), baseTolerance: 6), "\(type) beyond the plain band")
      XCTAssertFalse(item.edgeBandContains(CGPoint(x: 90, y: 140), baseTolerance: 6), "\(type) outside the band")

      // A small strong blur keeps an interior instead of becoming all edge.
      let small = AnnotationItem(
        type: type,
        bounds: CGRect(x: 100, y: 100, width: 20, height: 20),
        properties: AnnotationProperties(strokeWidth: 20)
      )
      XCTAssertFalse(small.edgeBandContains(CGPoint(x: 110, y: 110), baseTolerance: 6), "\(type) small interior")
      XCTAssertTrue(small.edgeBandContains(CGPoint(x: 103, y: 110), baseTolerance: 6), "\(type) small edge")
    }

    // Shapes that draw an outline at that width keep the wider band.
    for type in [AnnotationType.rectangle, .filledRectangle, .spotlight] {
      let item = AnnotationItem(
        type: type,
        bounds: CGRect(x: 100, y: 100, width: 100, height: 80),
        properties: AnnotationProperties(strokeWidth: 20)
      )
      XCTAssertTrue(item.edgeBandContains(CGPoint(x: 110, y: 140), baseTolerance: 6), "\(type) wide outline band")
      XCTAssertFalse(item.edgeBandContains(CGPoint(x: 150, y: 140), baseTolerance: 6), "\(type) interior")
    }
  }

  func testBlurOccludesItsWholeBodyRegardlessOfStrength() {
    let small = AnnotationItem(
      type: .blur(.pixelated),
      bounds: CGRect(x: 100, y: 100, width: 20, height: 20),
      properties: AnnotationProperties(strokeWidth: 20)
    )
    XCTAssertTrue(small.occludesItemsBelow(at: CGPoint(x: 110, y: 110), baseTolerance: 6))
    // Inside the body, edge band and occlusion agree: whatever the band claims
    // there, the body covers.
    for x in stride(from: CGFloat(100), through: 118, by: 2) {
      for y in stride(from: CGFloat(100), through: 118, by: 2) {
        let point = CGPoint(x: x, y: y)
        if small.edgeBandContains(point, baseTolerance: 6) {
          XCTAssertTrue(small.occludesItemsBelow(at: point, baseTolerance: 6), "\(point)")
        }
      }
    }
  }

  func testEdgeBandContainsTinyShapeCountsWholeOuterRect() {
    let tiny = AnnotationItem(
      type: .rectangle,
      bounds: CGRect(x: 100, y: 100, width: 10, height: 10),
      properties: AnnotationProperties(strokeWidth: 4)
    )
    XCTAssertTrue(tiny.edgeBandContains(CGPoint(x: 105, y: 105), baseTolerance: 6))
    XCTAssertTrue(tiny.edgeBandContains(CGPoint(x: 94, y: 105), baseTolerance: 6))
    XCTAssertFalse(tiny.edgeBandContains(CGPoint(x: 90, y: 105), baseTolerance: 6))

    let tinyOval = AnnotationItem(
      type: .oval,
      bounds: CGRect(x: 100, y: 100, width: 10, height: 10),
      properties: AnnotationProperties(strokeWidth: 4)
    )
    XCTAssertTrue(tinyOval.edgeBandContains(CGPoint(x: 105, y: 105), baseTolerance: 6))
    XCTAssertFalse(tinyOval.edgeBandContains(CGPoint(x: 90, y: 90), baseTolerance: 6))
  }

  func testEdgeBandContainsOvalOnlyNearThePerimeter() {
    let oval = AnnotationItem(
      type: .oval,
      bounds: CGRect(x: 100, y: 100, width: 100, height: 60),
      properties: AnnotationProperties(strokeWidth: 4)
    )
    XCTAssertTrue(oval.edgeBandContains(CGPoint(x: 100, y: 130), baseTolerance: 6), "left vertex")
    XCTAssertTrue(oval.edgeBandContains(CGPoint(x: 150, y: 165), baseTolerance: 6), "just outside top")
    XCTAssertFalse(oval.edgeBandContains(CGPoint(x: 150, y: 130), baseTolerance: 6), "center")
    XCTAssertFalse(oval.edgeBandContains(CGPoint(x: 85, y: 130), baseTolerance: 6), "outside")
    // The bounding-box corner lies outside the ellipse band.
    XCTAssertFalse(oval.edgeBandContains(CGPoint(x: 101, y: 101), baseTolerance: 6), "bounds corner")
  }

  func testEdgeBandContainsMatchesContainsPointForStrokeTextAndCounterTypes() {
    let arrowGeometry = ArrowGeometry(start: CGPoint(x: 10, y: 10), end: CGPoint(x: 200, y: 120), style: .straight)
    let items = [
      AnnotationItem(type: .arrow(arrowGeometry), bounds: arrowGeometry.bounds(), properties: AnnotationProperties()),
      AnnotationItem(
        type: .line(start: CGPoint(x: 10, y: 10), end: CGPoint(x: 200, y: 120)),
        bounds: CGRect(x: 10, y: 10, width: 190, height: 110),
        properties: AnnotationProperties()
      ),
      AnnotationItem(
        type: .path([CGPoint(x: 10, y: 10), CGPoint(x: 100, y: 60), CGPoint(x: 200, y: 120)]),
        bounds: CGRect(x: 10, y: 10, width: 190, height: 110),
        properties: AnnotationProperties()
      ),
      AnnotationItem(
        type: .highlight([CGPoint(x: 10, y: 60), CGPoint(x: 200, y: 60)]),
        bounds: CGRect(x: 10, y: 59, width: 190, height: 2),
        properties: AnnotationProperties()
      ),
      AnnotationItem(type: .text("Hi"), bounds: CGRect(x: 40, y: 40, width: 80, height: 30), properties: AnnotationProperties()),
      AnnotationItem(type: .counter(1), bounds: CGRect(x: 90, y: 50, width: 24, height: 24), properties: AnnotationProperties()),
    ]
    var probes: [CGPoint] = []
    for x in stride(from: CGFloat(0), through: 210, by: 7) {
      for y in stride(from: CGFloat(0), through: 130, by: 7) {
        probes.append(CGPoint(x: x, y: y))
      }
    }
    for item in items {
      var hits = 0
      for probe in probes {
        let expected = item.containsPoint(probe, baseTolerance: 6)
        if expected { hits += 1 }
        XCTAssertEqual(item.edgeBandContains(probe, baseTolerance: 6), expected, "\(item.type) at \(probe)")
      }
      XCTAssertGreaterThan(hits, 0, "\(item.type) probes never hit")
    }
  }

  func testEdgeBandContainsIsAlwaysFalseForEmbeddedImages() {
    let image = AnnotationItem(
      type: .embeddedImage(UUID()),
      bounds: CGRect(x: 100, y: 100, width: 200, height: 100),
      properties: AnnotationProperties()
    )
    for point in [CGPoint(x: 100, y: 150), CGPoint(x: 200, y: 150), CGPoint(x: 300, y: 200)] {
      XCTAssertFalse(image.edgeBandContains(point, baseTolerance: 6), "\(point)")
    }
  }

  // 1
  @MainActor
  func testCanvasRectangleToolClickOnEdgeSelectsExistingRectangle() {
    let state = makeAnnotateState()
    let existing = AnnotationItem(
      type: .rectangle,
      bounds: CGRect(x: 10, y: 10, width: 80, height: 80),
      properties: AnnotationProperties()
    )
    state.annotations = [existing]
    state.selectedTool = .rectangle
    let canvas = makeClickSelectCanvas(state: state)

    click(canvas, at: CGPoint(x: 10, y: 50))

    XCTAssertEqual(state.selectedAnnotationIds, [existing.id])
    XCTAssertEqual(state.selectedAnnotationId, existing.id)
    XCTAssertEqual(state.annotations.count, 1)
    XCTAssertEqual(state.annotations[0].bounds, existing.bounds)
    XCTAssertEqual(state.selectedTool, .rectangle)
    XCTAssertFalse(state.canUndo, "A click-select must not record an undo step")
  }

  // 2
  @MainActor
  func testCanvasRectangleToolClickInsideExistingRectangleSelectsNothing() {
    let state = makeAnnotateState()
    let existing = AnnotationItem(
      type: .rectangle,
      bounds: CGRect(x: 10, y: 10, width: 80, height: 80),
      properties: AnnotationProperties()
    )
    state.annotations = [existing]
    state.selectedTool = .rectangle
    let canvas = makeClickSelectCanvas(state: state)

    click(canvas, at: CGPoint(x: 50, y: 50))

    XCTAssertFalse(state.hasSelectedAnnotations)
    XCTAssertEqual(state.annotations.count, 1)
    XCTAssertEqual(state.selectedTool, .rectangle)
  }

  // 3
  @MainActor
  func testCanvasRectangleToolDragOnSelectedEdgeMovesItWithOneUndoStep() throws {
    let state = makeAnnotateState()
    let existing = AnnotationItem(
      type: .rectangle,
      bounds: CGRect(x: 10, y: 10, width: 80, height: 80),
      properties: AnnotationProperties()
    )
    state.annotations = [existing]
    state.selectedAnnotationId = existing.id
    state.selectedTool = .rectangle
    let canvas = makeClickSelectCanvas(state: state)

    drag(canvas, from: CGPoint(x: 10, y: 50), to: CGPoint(x: 60, y: 80))

    XCTAssertEqual(state.annotations.count, 1)
    let moved = try XCTUnwrap(state.annotations.first)
    XCTAssertEqual(moved.id, existing.id)
    XCTAssertEqual(moved.bounds, existing.bounds.offsetBy(dx: 50, dy: 30))
    XCTAssertEqual(state.selectedAnnotationIds, [existing.id])
    XCTAssertEqual(state.selectedTool, .rectangle)

    state.undo()
    XCTAssertEqual(state.annotations.count, 1)
    XCTAssertEqual(state.annotations[0].bounds, existing.bounds)
    XCTAssertFalse(state.canUndo, "The move must record exactly one undo step")
  }

  // 4
  @MainActor
  func testCanvasRectangleToolDragOnUnselectedEdgeDrawsNewRectangle() throws {
    let state = makeAnnotateState()
    let existing = AnnotationItem(
      type: .rectangle,
      bounds: CGRect(x: 10, y: 10, width: 80, height: 80),
      properties: AnnotationProperties()
    )
    state.annotations = [existing]
    state.selectedTool = .rectangle
    let canvas = makeClickSelectCanvas(state: state)

    drag(canvas, from: CGPoint(x: 10, y: 50), to: CGPoint(x: 160, y: 120))

    XCTAssertEqual(state.annotations.count, 2)
    XCTAssertEqual(state.annotations[0].id, existing.id)
    XCTAssertEqual(state.annotations[0].bounds, existing.bounds)
    let created = try XCTUnwrap(state.annotations.last)
    XCTAssertEqual(created.type, .rectangle)
    XCTAssertEqual(created.bounds, CGRect(x: 10, y: 50, width: 150, height: 70))
    XCTAssertEqual(state.selectedAnnotationId, created.id)
  }

  // 5
  @MainActor
  func testCanvasArrowToolClickOnArrowShaftSelectsIt() {
    let state = makeAnnotateState()
    let geometry = ArrowGeometry(start: CGPoint(x: 50, y: 50), end: CGPoint(x: 250, y: 50), style: .straight)
    let arrow = AnnotationItem(type: .arrow(geometry), bounds: geometry.bounds(), properties: AnnotationProperties())
    state.annotations = [arrow]
    state.selectedTool = .arrow
    state.arrowStyle = .straight
    let canvas = makeClickSelectCanvas(state: state)

    click(canvas, at: CGPoint(x: 150, y: 52))

    XCTAssertEqual(state.selectedAnnotationIds, [arrow.id])
    XCTAssertEqual(state.annotations.count, 1)
    XCTAssertEqual(state.selectedTool, .arrow)
  }

  // 6
  @MainActor
  func testCanvasTextToolClickInsideBoxPlacesNewText() async throws {
    let state = makeAnnotateState()
    let box = AnnotationItem(
      type: .rectangle,
      bounds: CGRect(x: 10, y: 10, width: 120, height: 120),
      properties: AnnotationProperties()
    )
    state.annotations = [box]
    state.selectedTool = .text
    let canvas = makeClickSelectCanvas(state: state)

    click(canvas, at: CGPoint(x: 60, y: 60))
    await Task.yield()

    XCTAssertEqual(state.annotations.count, 2)
    XCTAssertEqual(state.annotations[0].bounds, box.bounds)
    let created = try XCTUnwrap(state.annotations.last)
    guard case .text = created.type else {
      return XCTFail("Expected a new text annotation, got \(created.type)")
    }
    XCTAssertEqual(state.editingTextAnnotationId, created.id)
  }

  // 7
  @MainActor
  func testCanvasTextToolClickOnExistingTextEntersEditMode() {
    let state = makeAnnotateState()
    let text = AnnotationItem(
      type: .text("Hello"),
      bounds: CGRect(x: 100, y: 100, width: 120, height: 30),
      properties: AnnotationProperties()
    )
    state.annotations = [text]
    state.selectedTool = .text
    let canvas = makeClickSelectCanvas(state: state)

    click(canvas, at: CGPoint(x: 150, y: 115))

    XCTAssertEqual(state.editingTextAnnotationId, text.id)
    XCTAssertEqual(state.selectedAnnotationId, text.id)
    XCTAssertEqual(state.annotations.count, 1)
    XCTAssertEqual(state.selectedTool, .text)
  }

  // 8
  @MainActor
  func testCanvasCounterToolClickOnExistingCounterSelectsIt() {
    let state = makeAnnotateState()
    let counter = AnnotationItem(
      type: .counter(1),
      bounds: CGRect(x: 100, y: 100, width: 24, height: 24),
      properties: AnnotationProperties()
    )
    state.annotations = [counter]
    state.selectedTool = .counter
    let canvas = makeClickSelectCanvas(state: state)

    click(canvas, at: CGPoint(x: 112, y: 112))

    XCTAssertEqual(state.selectedAnnotationIds, [counter.id])
    XCTAssertEqual(state.annotations.count, 1)
    XCTAssertEqual(state.selectedTool, .counter)
  }

  // 9
  @MainActor
  func testCanvasPencilToolJitteryClickOnStrokeSelectsPath() {
    let state = makeAnnotateState()
    let path = AnnotationItem(
      type: .path([CGPoint(x: 50, y: 100), CGPoint(x: 150, y: 100), CGPoint(x: 250, y: 100)]),
      bounds: CGRect(x: 50, y: 100, width: 200, height: 0),
      properties: AnnotationProperties()
    )
    state.annotations = [path]
    state.selectedTool = .pencil
    let canvas = makeClickSelectCanvas(state: state)

    drag(canvas, from: CGPoint(x: 150, y: 101), to: CGPoint(x: 151, y: 101))

    XCTAssertEqual(state.selectedAnnotationIds, [path.id])
    XCTAssertEqual(state.annotations.count, 1)
    XCTAssertEqual(state.selectedTool, .pencil)
  }

  // 9a
  @MainActor
  func testCanvasHighlighterClickOnHighlightNearTextSelectsInsteadOfSnapping() async throws {
    try skipIfRunningInCI("Vision text detection is nondeterministic in CI")
    let state = makeAnnotateState(defaults: UserDefaultsFactory.make())
    let size = CGSize(width: 600, height: 300)
    let image = NSImage(size: size)
    image.lockFocus()
    NSColor.white.setFill()
    NSBezierPath(rect: CGRect(origin: .zero, size: size)).fill()
    ("Highlight this sentence" as NSString).draw(
      at: NSPoint(x: 40, y: 230),
      withAttributes: [
        .font: NSFont.systemFont(ofSize: 34),
        .foregroundColor: NSColor.black
      ]
    )
    image.unlockFocus()
    state.loadImage(image)
    state.isHighlighterTextSnappingEnabled = true
    state.activateTool(.highlighter)
    state.prepareTextLineProfileIfNeeded()

    for _ in 0 ..< 200 where state.textLineProfile == nil {
      try await Task.sleep(nanoseconds: 50_000_000)
    }
    let profile = try XCTUnwrap(state.textLineProfile, "Vision found no text in the rendered sample")
    let line = try XCTUnwrap(profile.lines.first)

    let highlight = AnnotationItem(
      type: .highlight([
        CGPoint(x: line.bounds.minX, y: line.bounds.midY),
        CGPoint(x: line.bounds.maxX, y: line.bounds.midY),
      ]),
      bounds: CGRect(x: line.bounds.minX, y: line.bounds.midY - 1, width: line.bounds.width, height: 2),
      properties: AnnotationProperties()
    )
    state.annotations.append(highlight)
    // At a very low zoom the whole line spans under the 2-screen-point click
    // threshold, so the gesture is a click that would otherwise resolve to a
    // snapped bar (mouseUp snaps before the drawing commit check).
    state.zoomLevel = 0.003
    let canvas = makeClickSelectCanvas(state: state, bounds: CGRect(origin: .zero, size: size))

    let start = CGPoint(x: line.bounds.minX, y: line.bounds.midY)
    let end = CGPoint(x: line.bounds.maxX, y: line.bounds.midY)
    XCTAssertFalse(
      AnnotateTextSnapping.resolve(
        start: start,
        current: end,
        path: [start, end],
        profile: profile,
        pointerTolerance: 8 / state.zoomLevel
      ).isEmpty,
      "Precondition: this gesture resolves to a snapped bar"
    )

    drag(canvas, from: start, to: end)

    XCTAssertEqual(state.selectedAnnotationIds, [highlight.id])
    XCTAssertEqual(state.annotations.count, 1)
    XCTAssertEqual(state.selectedTool, .highlighter)
  }

  // 9b
  @MainActor
  func testCanvasTextToolDoubleClickOnExistingTextStaysInEditMode() async {
    let state = makeAnnotateState()
    let text = AnnotationItem(
      type: .text("Hello"),
      bounds: CGRect(x: 100, y: 100, width: 120, height: 30),
      properties: AnnotationProperties()
    )
    state.annotations = [text]
    state.selectedTool = .text
    let canvas = makeClickSelectCanvas(state: state)
    let point = CGPoint(x: 150, y: 115)

    canvas.mouseDown(with: makeMouseEvent(type: .leftMouseDown, location: point))
    canvas.mouseUp(with: makeMouseEvent(type: .leftMouseUp, location: point))
    await Task.yield()
    canvas.mouseDown(with: makeMouseEvent(type: .leftMouseDown, location: point, clickCount: 2))
    canvas.mouseUp(with: makeMouseEvent(type: .leftMouseUp, location: point, clickCount: 2))
    await Task.yield()
    await Task.yield()

    XCTAssertEqual(state.editingTextAnnotationId, text.id)
    XCTAssertEqual(state.selectedAnnotationId, text.id)
    XCTAssertEqual(state.annotations.count, 1)
    XCTAssertEqual(state.annotations[0].type, .text("Hello"))
  }

  // D-2 with a selected text: a click edits, a drag moves.
  @MainActor
  func testCanvasTextToolClickOnSelectedTextEntersEditMode() {
    let state = makeAnnotateState()
    let text = AnnotationItem(
      type: .text("Hello"),
      bounds: CGRect(x: 100, y: 100, width: 120, height: 30),
      properties: AnnotationProperties()
    )
    state.annotations = [text]
    state.selectedTool = .text
    state.selectedAnnotationId = text.id
    let canvas = makeClickSelectCanvas(state: state)

    click(canvas, at: CGPoint(x: 150, y: 115))

    XCTAssertEqual(state.editingTextAnnotationId, text.id)
    XCTAssertEqual(state.selectedAnnotationId, text.id)
    XCTAssertEqual(state.annotations.count, 1)
    XCTAssertEqual(state.annotations[0].type, .text("Hello"))
    XCTAssertEqual(state.annotations[0].bounds, text.bounds)
    XCTAssertFalse(state.canUndo, "Entering edit mode by click must not record an undo step")
  }

  @MainActor
  func testCanvasTextToolDragOnSelectedTextMovesItWithoutEditing() throws {
    let state = makeAnnotateState()
    let text = AnnotationItem(
      type: .text("Hello"),
      bounds: CGRect(x: 100, y: 100, width: 120, height: 30),
      properties: AnnotationProperties()
    )
    state.annotations = [text]
    state.selectedTool = .text
    state.selectedAnnotationId = text.id
    let canvas = makeClickSelectCanvas(state: state)

    drag(canvas, from: CGPoint(x: 150, y: 115), to: CGPoint(x: 190, y: 145))

    XCTAssertNil(state.editingTextAnnotationId)
    XCTAssertEqual(state.annotations.count, 1)
    let moved = try XCTUnwrap(state.annotations.first)
    XCTAssertEqual(moved.id, text.id)
    XCTAssertEqual(moved.type, .text("Hello"))
    XCTAssertEqual(moved.bounds, text.bounds.offsetBy(dx: 40, dy: 30))
    XCTAssertEqual(state.selectedAnnotationIds, [text.id])

    state.undo()
    XCTAssertEqual(state.annotations.count, 1)
    XCTAssertEqual(state.annotations[0].bounds, text.bounds)
    XCTAssertFalse(state.canUndo, "The move must record exactly one undo step")
  }

  @MainActor
  func testCanvasTextToolDragOnUnselectedTextMovesItWithoutEditing() throws {
    let state = makeAnnotateState()
    let text = AnnotationItem(
      type: .text("Hello"),
      bounds: CGRect(x: 100, y: 100, width: 120, height: 30),
      properties: AnnotationProperties()
    )
    state.annotations = [text]
    state.selectedTool = .text
    let canvas = makeClickSelectCanvas(state: state)

    drag(canvas, from: CGPoint(x: 150, y: 115), to: CGPoint(x: 190, y: 145))

    XCTAssertNil(state.editingTextAnnotationId)
    XCTAssertEqual(state.annotations.count, 1)
    let moved = try XCTUnwrap(state.annotations.first)
    XCTAssertEqual(moved.type, .text("Hello"))
    XCTAssertEqual(moved.bounds, text.bounds.offsetBy(dx: 40, dy: 30))
    XCTAssertEqual(state.selectedAnnotationIds, [text.id])

    state.undo()
    XCTAssertEqual(state.annotations[0].bounds, text.bounds)
    XCTAssertFalse(state.canUndo, "The move must record exactly one undo step")
  }

  @MainActor
  func testCanvasRectangleToolJitterOnSelectedEdgeDoesNotMoveIt() {
    let state = makeAnnotateState()
    let existing = AnnotationItem(
      type: .rectangle,
      bounds: CGRect(x: 10, y: 10, width: 80, height: 80),
      properties: AnnotationProperties()
    )
    state.annotations = [existing]
    state.selectedAnnotationId = existing.id
    state.selectedTool = .rectangle
    let canvas = makeClickSelectCanvas(state: state)

    drag(canvas, from: CGPoint(x: 10, y: 50), to: CGPoint(x: 11, y: 50))

    XCTAssertEqual(state.annotations.count, 1)
    XCTAssertEqual(state.annotations[0].bounds, existing.bounds)
    XCTAssertEqual(state.selectedAnnotationIds, [existing.id])
    XCTAssertFalse(state.canUndo, "A sub-threshold press must not record an undo step")
  }

  @MainActor
  func testCanvasTextToolJitteryClickOnSelectedTextEntersEditMode() {
    let state = makeAnnotateState()
    let text = AnnotationItem(
      type: .text("Hello"),
      bounds: CGRect(x: 100, y: 100, width: 120, height: 30),
      properties: AnnotationProperties()
    )
    state.annotations = [text]
    state.selectedTool = .text
    state.selectedAnnotationId = text.id
    let canvas = makeClickSelectCanvas(state: state)

    drag(canvas, from: CGPoint(x: 150, y: 115), to: CGPoint(x: 151, y: 115))

    XCTAssertEqual(state.editingTextAnnotationId, text.id)
    XCTAssertEqual(state.annotations.count, 1)
    XCTAssertEqual(state.annotations[0].bounds, text.bounds)
    XCTAssertFalse(state.canUndo)
  }

  @MainActor
  func testCanvasTextToolClickDoesNotEditTextDeletedDuringPress() {
    let state = makeAnnotateState()
    let text = AnnotationItem(
      type: .text("Hello"),
      bounds: CGRect(x: 100, y: 100, width: 120, height: 30),
      properties: AnnotationProperties()
    )
    state.annotations = [text]
    state.selectedTool = .text
    let canvas = makeClickSelectCanvas(state: state)
    let point = CGPoint(x: 150, y: 115)

    canvas.mouseDown(with: makeMouseEvent(type: .leftMouseDown, location: point))
    XCTAssertEqual(state.selectedAnnotationIds, [text.id])
    state.deleteSelectedAnnotation()
    XCTAssertTrue(state.annotations.isEmpty)
    canvas.mouseUp(with: makeMouseEvent(type: .leftMouseUp, location: point))

    XCTAssertNil(state.editingTextAnnotationId)
    XCTAssertTrue(state.annotations.isEmpty)
  }

  // 10
  @MainActor
  func testCanvasOptionKeyAlwaysDrawsOnAnnotationEdge() throws {
    let state = makeAnnotateState()
    let existing = AnnotationItem(
      type: .rectangle,
      bounds: CGRect(x: 10, y: 10, width: 80, height: 80),
      properties: AnnotationProperties()
    )
    state.annotations = [existing]
    state.selectedTool = .rectangle
    let canvas = makeClickSelectCanvas(state: state)

    // Option-click on an unselected edge does not select it.
    click(canvas, at: CGPoint(x: 10, y: 50), modifierFlags: .option)
    XCTAssertFalse(state.hasSelectedAnnotations)
    XCTAssertEqual(state.annotations.count, 1)

    // Option-drag on a selected edge draws instead of moving it.
    state.selectedAnnotationId = existing.id
    drag(canvas, from: CGPoint(x: 10, y: 50), to: CGPoint(x: 160, y: 120), modifierFlags: .option)

    XCTAssertEqual(state.annotations.count, 2)
    XCTAssertEqual(state.annotations[0].id, existing.id)
    XCTAssertEqual(state.annotations[0].bounds, existing.bounds)
    let created = try XCTUnwrap(state.annotations.last)
    XCTAssertEqual(created.type, .rectangle)
    XCTAssertEqual(created.bounds, CGRect(x: 10, y: 50, width: 150, height: 70))
  }

  // 11
  @MainActor
  func testCanvasRectangleToolDrawsOverCombinedImageWithoutSelectingIt() throws {
    let state = makeAnnotateState()
    let base = try XCTUnwrap(TestImageFactory.solidColor(width: 400, height: 300))
    let secondary = try XCTUnwrap(TestImageFactory.solidColor(width: 200, height: 100))
    state.loadImage(NSImage(cgImage: base, size: NSSize(width: 400, height: 300)))
    XCTAssertTrue(state.importImage(NSImage(cgImage: secondary, size: NSSize(width: 200, height: 100))))
    XCTAssertTrue(state.isCombineMode)
    let embedded = try XCTUnwrap(state.annotations.first(where: {
      if case .embeddedImage = $0.type { return true }
      return false
    }))
    state.activateTool(.rectangle)

    let contentBounds = state.effectiveContentBounds.standardized
    let canvas = makeClickSelectCanvas(state: state, bounds: contentBounds)
    func display(_ point: CGPoint) -> CGPoint {
      CGPoint(x: point.x - contentBounds.minX, y: point.y - contentBounds.minY)
    }

    // A click on the image's edge does not select it.
    let edge = CGPoint(x: embedded.bounds.minX, y: embedded.bounds.midY)
    click(canvas, at: display(edge))
    XCTAssertFalse(state.hasSelectedAnnotations)

    // A drag starting on the image's edge draws a rectangle over it.
    let end = CGPoint(x: embedded.bounds.midX, y: embedded.bounds.maxY - 10)
    drag(canvas, from: display(edge), to: display(end))

    XCTAssertFalse(state.isAnnotationSelected(embedded.id))
    let created = try XCTUnwrap(state.annotations.last)
    XCTAssertEqual(created.type, .rectangle)
    XCTAssertEqual(state.selectedAnnotationId, created.id)
    XCTAssertEqual(state.annotations.first(where: { $0.id == embedded.id })?.bounds, embedded.bounds)
  }

  @MainActor
  private func hover(_ canvas: DrawingCanvasNSView, at point: CGPoint, modifierFlags: NSEvent.ModifierFlags = []) {
    canvas.mouseMoved(with: makeMouseEvent(type: .mouseMoved, location: point, modifierFlags: modifierFlags))
  }

  @MainActor
  private func stroke(_ canvas: DrawingCanvasNSView, through points: [CGPoint], modifierFlags: NSEvent.ModifierFlags = []) {
    guard let first = points.first, let last = points.last else { return }
    canvas.mouseDown(with: makeMouseEvent(type: .leftMouseDown, location: first, modifierFlags: modifierFlags))
    for point in points.dropFirst() {
      canvas.mouseDragged(with: makeMouseEvent(type: .leftMouseDragged, location: point))
    }
    canvas.mouseUp(with: makeMouseEvent(type: .leftMouseUp, location: last))
  }

  // MARK: F1 - a just-drawn (auto-selected) item does not steal the next stroke

  @MainActor
  func testCanvasLineToolSecondLineStartingOnJustDrawnLineDrawsInsteadOfMovingIt() throws {
    let state = makeAnnotateState()
    state.selectedTool = .line
    let canvas = makeClickSelectCanvas(state: state)

    drag(canvas, from: CGPoint(x: 50, y: 100), to: CGPoint(x: 200, y: 100))
    let first = try XCTUnwrap(state.annotations.first)
    XCTAssertEqual(state.selectedAnnotationIds, [first.id], "Precondition: the new line is auto-selected")

    // On the stroke near B, outside B's 8-point resize handle.
    drag(canvas, from: CGPoint(x: 190, y: 100), to: CGPoint(x: 250, y: 200))

    XCTAssertEqual(state.annotations.count, 2)
    XCTAssertEqual(state.annotations[0].id, first.id)
    XCTAssertEqual(state.annotations[0].bounds, first.bounds)
    XCTAssertEqual(state.annotations[0].type, first.type)
    let second = try XCTUnwrap(state.annotations.last)
    XCTAssertEqual(second.type, .line(start: CGPoint(x: 190, y: 100), end: CGPoint(x: 250, y: 200)))
    XCTAssertEqual(state.selectedAnnotationIds, [second.id])
  }

  @MainActor
  func testCanvasLineToolOptionPressOnJustDrawnEndpointHandleDrawsNewLine() throws {
    let state = makeAnnotateState()
    state.selectedTool = .line
    let canvas = makeClickSelectCanvas(state: state)

    drag(canvas, from: CGPoint(x: 50, y: 100), to: CGPoint(x: 200, y: 100))
    let first = try XCTUnwrap(state.annotations.first)

    // Exactly on B, which is the auto-selected line's lineEnd handle (D-3).
    drag(canvas, from: CGPoint(x: 200, y: 100), to: CGPoint(x: 250, y: 200), modifierFlags: .option)

    XCTAssertEqual(state.annotations.count, 2)
    XCTAssertEqual(state.annotations[0].type, first.type)
    XCTAssertEqual(state.annotations[0].bounds, first.bounds)
    let second = try XCTUnwrap(state.annotations.last)
    XCTAssertEqual(second.type, .line(start: CGPoint(x: 200, y: 100), end: CGPoint(x: 250, y: 200)))
  }

  @MainActor
  func testCanvasPencilStrokeStartingOnJustDrawnStrokeDrawsSecondPath() throws {
    let state = makeAnnotateState()
    state.selectedTool = .pencil
    let canvas = makeClickSelectCanvas(state: state)

    stroke(canvas, through: [
      CGPoint(x: 50, y: 150), CGPoint(x: 100, y: 150), CGPoint(x: 150, y: 150), CGPoint(x: 250, y: 150),
    ])
    let first = try XCTUnwrap(state.annotations.first)
    XCTAssertEqual(state.selectedAnnotationIds, [first.id], "Precondition: the new stroke is auto-selected")

    stroke(canvas, through: [CGPoint(x: 150, y: 150), CGPoint(x: 150, y: 200), CGPoint(x: 150, y: 250)])

    XCTAssertEqual(state.annotations.count, 2)
    XCTAssertEqual(state.annotations[0].id, first.id)
    XCTAssertEqual(state.annotations[0].type, first.type)
    XCTAssertEqual(state.annotations[0].bounds, first.bounds)
    guard case .path(let points) = state.annotations[1].type else {
      return XCTFail("Expected a second path, got \(state.annotations[1].type)")
    }
    XCTAssertEqual(points.first, CGPoint(x: 150, y: 150))
  }

  @MainActor
  func testCanvasClickOnJustDrawnRectangleEdgeSelectsItSoADragMovesIt() throws {
    let state = makeAnnotateState()
    state.selectedTool = .rectangle
    let canvas = makeClickSelectCanvas(state: state)

    drag(canvas, from: CGPoint(x: 10, y: 10), to: CGPoint(x: 90, y: 90))
    let drawn = try XCTUnwrap(state.annotations.first)

    // The click makes the auto-selection explicit (same id) ...
    click(canvas, at: CGPoint(x: 10, y: 50))
    XCTAssertEqual(state.selectedAnnotationIds, [drawn.id])
    XCTAssertEqual(state.annotations.count, 1)

    // ... so a drag on its edge now moves it (D-1).
    drag(canvas, from: CGPoint(x: 10, y: 50), to: CGPoint(x: 60, y: 80))

    XCTAssertEqual(state.annotations.count, 1)
    XCTAssertEqual(state.annotations[0].bounds, drawn.bounds.offsetBy(dx: 50, dy: 30))
    XCTAssertEqual(state.selectedAnnotationIds, [drawn.id])
  }

  @MainActor
  func testCanvasSelectionToolSelectionCountsForDrawingToolDragEvenOnJustDrawnItem() throws {
    let state = makeAnnotateState()
    state.selectedTool = .rectangle
    let canvas = makeClickSelectCanvas(state: state)

    drag(canvas, from: CGPoint(x: 10, y: 10), to: CGPoint(x: 90, y: 90))
    let drawn = try XCTUnwrap(state.annotations.first)

    // The Selection tool click keeps the (unchanged) selection, but it is now
    // the user's own.
    state.selectedTool = .selection
    click(canvas, at: CGPoint(x: 50, y: 50))
    XCTAssertEqual(state.selectedAnnotationIds, [drawn.id])

    state.selectedTool = .rectangle
    drag(canvas, from: CGPoint(x: 10, y: 50), to: CGPoint(x: 60, y: 80))

    XCTAssertEqual(state.annotations.count, 1)
    XCTAssertEqual(state.annotations[0].bounds, drawn.bounds.offsetBy(dx: 50, dy: 30))
  }

  @MainActor
  func testCanvasSelectionToolSelectedItemMovesWithDrawingToolDrag() throws {
    let state = makeAnnotateState()
    let existing = AnnotationItem(
      type: .rectangle,
      bounds: CGRect(x: 10, y: 10, width: 80, height: 80),
      properties: AnnotationProperties()
    )
    state.annotations = [existing]
    state.selectedTool = .selection
    let canvas = makeClickSelectCanvas(state: state)

    click(canvas, at: CGPoint(x: 50, y: 50))
    XCTAssertEqual(state.selectedAnnotationIds, [existing.id])

    state.selectedTool = .arrow
    drag(canvas, from: CGPoint(x: 10, y: 50), to: CGPoint(x: 60, y: 80))

    XCTAssertEqual(state.annotations.count, 1)
    XCTAssertEqual(state.annotations[0].bounds, existing.bounds.offsetBy(dx: 50, dy: 30))
  }

  @MainActor
  func testCanvasExplicitReselectionOfJustDrawnItemWithoutPressCountsAsSelected() throws {
    let state = makeAnnotateState()
    state.selectedTool = .rectangle
    let canvas = makeClickSelectCanvas(state: state)

    drag(canvas, from: CGPoint(x: 10, y: 10), to: CGPoint(x: 90, y: 90))
    let drawn = try XCTUnwrap(state.annotations.first)
    // E.g. select all / layers: the same single id, selected explicitly.
    state.setSelectedAnnotationIds([drawn.id])

    drag(canvas, from: CGPoint(x: 10, y: 50), to: CGPoint(x: 60, y: 80))

    XCTAssertEqual(state.annotations.count, 1)
    XCTAssertEqual(state.annotations[0].bounds, drawn.bounds.offsetBy(dx: 50, dy: 30))
  }

  @MainActor
  func testCanvasHoverOnJustDrawnItemEdgePromisesSelectNotMove() throws {
    let state = makeAnnotateState()
    state.selectedTool = .rectangle
    let canvas = makeClickSelectCanvas(state: state)

    drag(canvas, from: CGPoint(x: 10, y: 10), to: CGPoint(x: 90, y: 90))
    hover(canvas, at: CGPoint(x: 10, y: 50))
    XCTAssertTrue(NSCursor.current === NSCursor.pointingHand)

    click(canvas, at: CGPoint(x: 10, y: 50))
    hover(canvas, at: CGPoint(x: 10, y: 50))
    XCTAssertTrue(NSCursor.current === NSCursor.openHand)
  }

  // MARK: F2 - presses in the margin outside the canvas never hit the border

  @MainActor
  func testCanvasRectangleToolDragFromMarginDrawsInsteadOfMovingBorderShape() throws {
    let state = makeAnnotateState()
    let border = AnnotationItem(
      type: .rectangle,
      bounds: CGRect(x: 0, y: 50, width: 100, height: 80),
      properties: AnnotationProperties()
    )
    state.annotations = [border]
    state.selectedAnnotationId = border.id
    state.selectedTool = .rectangle
    let canvas = makeClickSelectCanvas(state: state)

    drag(canvas, from: CGPoint(x: -20, y: 90), to: CGPoint(x: 60, y: 200))

    XCTAssertEqual(state.annotations.count, 2)
    XCTAssertEqual(state.annotations[0].bounds, border.bounds)
    let created = try XCTUnwrap(state.annotations.last)
    XCTAssertEqual(created.type, .rectangle)
    XCTAssertEqual(created.bounds, CGRect(x: 0, y: 90, width: 60, height: 110))
  }

  @MainActor
  func testCanvasCounterToolClickInMarginPlacesCounterInsteadOfSelectingBorderShape() throws {
    let state = makeAnnotateState()
    let border = AnnotationItem(
      type: .rectangle,
      bounds: CGRect(x: 0, y: 50, width: 100, height: 80),
      properties: AnnotationProperties()
    )
    state.annotations = [border]
    state.selectedTool = .counter
    let canvas = makeClickSelectCanvas(state: state)

    click(canvas, at: CGPoint(x: -20, y: 90))

    XCTAssertEqual(state.annotations.count, 2)
    XCTAssertFalse(state.isAnnotationSelected(border.id))
    let created = try XCTUnwrap(state.annotations.last)
    guard case .counter = created.type else {
      return XCTFail("Expected a counter, got \(created.type)")
    }
  }

  @MainActor
  func testCanvasHoverInMarginDoesNotPromiseBorderShapeSelection() {
    let state = makeAnnotateState()
    let border = AnnotationItem(
      type: .rectangle,
      bounds: CGRect(x: 0, y: 50, width: 100, height: 80),
      properties: AnnotationProperties()
    )
    state.annotations = [border]
    state.selectedTool = .rectangle
    let canvas = makeClickSelectCanvas(state: state)

    hover(canvas, at: CGPoint(x: -5, y: 90))
    XCTAssertTrue(NSCursor.current === NSCursor.arrow)
    hover(canvas, at: CGPoint(x: 2, y: 90))
    XCTAssertTrue(NSCursor.current === NSCursor.pointingHand)
  }

  @MainActor
  func testCanvasTextToolDragOutwardFromBorderTextNeverEntersEditMode() {
    let state = makeAnnotateState()
    let text = AnnotationItem(
      type: .text("Hello"),
      bounds: CGRect(x: 0, y: 100, width: 120, height: 30),
      properties: AnnotationProperties()
    )
    state.annotations = [text]
    state.selectedAnnotationId = text.id
    state.selectedTool = .text
    let canvas = makeClickSelectCanvas(state: state)

    // Clamping pins the drag at x = 0, so nothing moves, but it is a drag.
    drag(canvas, from: CGPoint(x: 0, y: 115), to: CGPoint(x: -30, y: 115))

    XCTAssertNil(state.editingTextAnnotationId)
    XCTAssertEqual(state.annotations.count, 1)
    XCTAssertEqual(state.annotations[0].bounds, text.bounds)
  }

  // MARK: F3 - an opaque body hides the items beneath it

  @MainActor
  func testCanvasArrowToolClickInsideFilledRectangleDoesNotSelectArrowBeneath() throws {
    let state = makeAnnotateState()
    let geometry = ArrowGeometry(start: CGPoint(x: 50, y: 150), end: CGPoint(x: 250, y: 150), style: .straight)
    let arrow = AnnotationItem(type: .arrow(geometry), bounds: geometry.bounds(), properties: AnnotationProperties())
    let cover = AnnotationItem(
      type: .filledRectangle,
      bounds: CGRect(x: 100, y: 100, width: 100, height: 100),
      properties: AnnotationProperties(fillColor: .red)
    )
    state.annotations = [arrow, cover]
    state.selectedTool = .arrow
    state.arrowStyle = .straight
    let canvas = makeClickSelectCanvas(state: state)

    hover(canvas, at: CGPoint(x: 150, y: 150))
    XCTAssertFalse(NSCursor.current === NSCursor.pointingHand)

    click(canvas, at: CGPoint(x: 150, y: 150))
    XCTAssertFalse(state.hasSelectedAnnotations)
    XCTAssertEqual(state.annotations.count, 2)

    // A drag there draws a new arrow.
    drag(canvas, from: CGPoint(x: 150, y: 150), to: CGPoint(x: 180, y: 190))
    XCTAssertEqual(state.annotations.count, 3)
    XCTAssertEqual(state.annotations[0].bounds, arrow.bounds)

    // The arrow's visible shaft outside the fill still selects it.
    click(canvas, at: CGPoint(x: 70, y: 150))
    XCTAssertEqual(state.selectedAnnotationIds, [arrow.id])
  }

  @MainActor
  func testCanvasArrowToolClickThroughRoundedFilledRectangleCornerSelectsArrowBeneath() {
    let state = makeAnnotateState()
    // The arrow runs under the cover's rounded top-left corner.
    let geometry = ArrowGeometry(start: CGPoint(x: 20, y: 103), end: CGPoint(x: 160, y: 103), style: .straight)
    let arrow = AnnotationItem(type: .arrow(geometry), bounds: geometry.bounds(), properties: AnnotationProperties())
    let cover = AnnotationItem(
      type: .filledRectangle,
      bounds: CGRect(x: 100, y: 100, width: 100, height: 100),
      properties: AnnotationProperties(fillColor: .red, cornerRadius: 40)
    )
    state.annotations = [arrow, cover]
    state.selectedTool = .arrow
    state.arrowStyle = .straight
    let canvas = makeClickSelectCanvas(state: state)

    // (103, 103) is inside the cover's bounds but in its transparent corner,
    // 12 points from the rounded outline: the arrow there is visible.
    hover(canvas, at: CGPoint(x: 103, y: 103))
    XCTAssertTrue(NSCursor.current === NSCursor.pointingHand)
    click(canvas, at: CGPoint(x: 103, y: 103))
    XCTAssertEqual(state.selectedAnnotationIds, [arrow.id])
  }

  func testOccludesItemsBelowFollowsRoundedFilledRectangleCorners() {
    let rounded = AnnotationItem(
      type: .filledRectangle,
      bounds: CGRect(x: 100, y: 100, width: 100, height: 100),
      properties: AnnotationProperties(fillColor: .red, cornerRadius: 40)
    )
    XCTAssertFalse(rounded.occludesItemsBelow(at: CGPoint(x: 103, y: 103)), "transparent corner")
    XCTAssertTrue(rounded.occludesItemsBelow(at: CGPoint(x: 150, y: 150)), "body")
    XCTAssertTrue(rounded.occludesItemsBelow(at: CGPoint(x: 150, y: 101)), "straight side")

    let square = AnnotationItem(
      type: .filledRectangle,
      bounds: CGRect(x: 100, y: 100, width: 100, height: 100),
      properties: AnnotationProperties(fillColor: .red)
    )
    XCTAssertTrue(square.occludesItemsBelow(at: CGPoint(x: 103, y: 103)), "radius 0 corner")

    for type in [AnnotationType.rectangle, .spotlight, .oval] {
      let open = AnnotationItem(type: type, bounds: square.bounds, properties: AnnotationProperties())
      XCTAssertFalse(open.occludesItemsBelow(at: CGPoint(x: 150, y: 150)), "\(type) is see-through")
    }
  }

  // MARK: m3 - blur and combined images are opaque to edge clicks

  @MainActor
  func testCanvasArrowToolClickInsideBlurDoesNotSelectBlurHiddenBeneath() {
    let state = makeAnnotateState()
    let hidden = AnnotationItem(
      type: .blur(.pixelated),
      bounds: CGRect(x: 150, y: 50, width: 150, height: 150),
      properties: AnnotationProperties()
    )
    // Later blurs render above earlier ones; markup always renders above blurs.
    let cover = AnnotationItem(
      type: .blur(.pixelated),
      bounds: CGRect(x: 100, y: 100, width: 100, height: 100),
      properties: AnnotationProperties()
    )
    state.annotations = [hidden, cover]
    state.selectedTool = .arrow
    let canvas = makeClickSelectCanvas(state: state)
    // On the hidden blur's left edge, inside the cover's interior.
    let point = CGPoint(x: 150, y: 150)

    hover(canvas, at: point)
    XCTAssertFalse(NSCursor.current === NSCursor.pointingHand)
    click(canvas, at: point)
    XCTAssertFalse(state.hasSelectedAnnotations)

    // The hidden blur's edge outside the cover still selects it.
    click(canvas, at: CGPoint(x: 150, y: 60))
    XCTAssertEqual(state.selectedAnnotationIds, [hidden.id])
  }

  @MainActor
  func testCanvasArrowToolClickInsideCombinedImageSelectsNothingButMarkupAboveStaysSelectable() {
    let state = makeAnnotateState()
    let image = AnnotationItem(
      type: .embeddedImage(UUID()),
      bounds: CGRect(x: 100, y: 50, width: 200, height: 200),
      properties: AnnotationProperties()
    )
    let geometry = ArrowGeometry(start: CGPoint(x: 150, y: 150), end: CGPoint(x: 250, y: 150), style: .straight)
    let arrow = AnnotationItem(type: .arrow(geometry), bounds: geometry.bounds(), properties: AnnotationProperties())
    // Combined images render beneath all markup, whatever the array order.
    state.annotations = [arrow, image]
    state.selectedTool = .arrow
    state.arrowStyle = .straight
    let canvas = makeClickSelectCanvas(state: state)

    // Inside the image, away from the arrow: nothing, including the image.
    hover(canvas, at: CGPoint(x: 200, y: 220))
    XCTAssertFalse(NSCursor.current === NSCursor.pointingHand)
    click(canvas, at: CGPoint(x: 200, y: 220))
    XCTAssertFalse(state.hasSelectedAnnotations)

    // The arrow drawn over the image stays selectable.
    hover(canvas, at: CGPoint(x: 200, y: 150))
    XCTAssertTrue(NSCursor.current === NSCursor.pointingHand)
    click(canvas, at: CGPoint(x: 200, y: 150))
    XCTAssertEqual(state.selectedAnnotationIds, [arrow.id])
  }

  func testEdgeBandContainsFollowsRoundedSpotlightCorners() {
    let rounded = AnnotationItem(
      type: .spotlight,
      bounds: CGRect(x: 100, y: 100, width: 200, height: 160),
      properties: AnnotationProperties(strokeWidth: 4, cornerRadius: 60)
    )
    let visibleCorner = CGPoint(x: 160 - 60 / sqrt(2), y: 160 - 60 / sqrt(2))
    XCTAssertTrue(rounded.edgeBandContains(visibleCorner, baseTolerance: 6), "visible rounded corner")
    XCTAssertFalse(rounded.edgeBandContains(CGPoint(x: 102, y: 102), baseTolerance: 6), "empty square corner")
    XCTAssertTrue(rounded.edgeBandContains(CGPoint(x: 100, y: 180), baseTolerance: 6), "straight side")
    XCTAssertFalse(rounded.edgeBandContains(CGPoint(x: 200, y: 180), baseTolerance: 6), "interior")

    let square = AnnotationItem(
      type: .spotlight,
      bounds: CGRect(x: 100, y: 100, width: 200, height: 160),
      properties: AnnotationProperties(strokeWidth: 4, cornerRadius: 0)
    )
    XCTAssertTrue(square.edgeBandContains(CGPoint(x: 102, y: 102), baseTolerance: 6), "radius 0 corner")
    XCTAssertFalse(square.edgeBandContains(visibleCorner, baseTolerance: 6), "radius 0 inside")
    XCTAssertFalse(square.edgeBandContains(CGPoint(x: 200, y: 180), baseTolerance: 6), "radius 0 interior")
  }

  // MARK: F4 - rounded rectangles hit their rounded outline

  func testEdgeBandContainsFollowsRoundedCorners() {
    for type in [AnnotationType.rectangle, .filledRectangle] {
      let rounded = AnnotationItem(
        type: type,
        bounds: CGRect(x: 100, y: 100, width: 200, height: 160),
        properties: AnnotationProperties(strokeWidth: 4, cornerRadius: 60)
      )
      // Arc center (160, 160); its 45° point is the visible corner.
      let visibleCorner = CGPoint(x: 160 - 60 / sqrt(2), y: 160 - 60 / sqrt(2))
      XCTAssertTrue(rounded.edgeBandContains(visibleCorner, baseTolerance: 6), "\(type) visible rounded corner")
      XCTAssertFalse(rounded.edgeBandContains(CGPoint(x: 102, y: 102), baseTolerance: 6), "\(type) empty square corner")
      XCTAssertTrue(rounded.edgeBandContains(CGPoint(x: 100, y: 180), baseTolerance: 6), "\(type) straight side")
      XCTAssertTrue(rounded.edgeBandContains(CGPoint(x: 107, y: 180), baseTolerance: 6), "\(type) just inside the side")
      XCTAssertFalse(rounded.edgeBandContains(CGPoint(x: 200, y: 180), baseTolerance: 6), "\(type) interior")
      XCTAssertFalse(rounded.edgeBandContains(CGPoint(x: 90, y: 180), baseTolerance: 6), "\(type) outside the band")

      let square = AnnotationItem(
        type: type,
        bounds: CGRect(x: 100, y: 100, width: 200, height: 160),
        properties: AnnotationProperties(strokeWidth: 4, cornerRadius: 0)
      )
      XCTAssertTrue(square.edgeBandContains(CGPoint(x: 102, y: 102), baseTolerance: 6), "\(type) radius 0 corner")
      XCTAssertFalse(square.edgeBandContains(visibleCorner, baseTolerance: 6), "\(type) radius 0 inside")
    }
  }

  func testEdgeBandContainsTinyRoundedRectangleKeepsItsBodyGrabbable() {
    let tiny = AnnotationItem(
      type: .rectangle,
      bounds: CGRect(x: 100, y: 100, width: 12, height: 12),
      properties: AnnotationProperties(strokeWidth: 4, cornerRadius: 60)
    )
    XCTAssertTrue(tiny.edgeBandContains(CGPoint(x: 106, y: 106), baseTolerance: 6))
    XCTAssertFalse(tiny.edgeBandContains(CGPoint(x: 80, y: 106), baseTolerance: 6))
  }

  func testEdgeBandContainsRoundedFastPathMatchesStrokedOutlineReference() {
    // The fast path only skips work: every point must match stroking the
    // rounded outline and applying the small-shape rule directly.
    func reference(_ item: AnnotationItem, outline: CGPath, _ point: CGPoint) -> Bool {
      let tolerance = 6 + item.properties.strokeWidth / 2
      let band = outline.copy(strokingWithWidth: tolerance * 2, lineCap: .butt, lineJoin: .round, miterLimit: 10)
      if band.contains(point) { return true }
      let inner = item.bounds.insetBy(dx: tolerance, dy: tolerance)
      return (inner.isNull || inner.isEmpty) && outline.contains(point)
    }

    let shapes: [(CGRect, CGFloat, CGFloat)] = [
      (CGRect(x: 100, y: 100, width: 200, height: 160), 60, 4),
      (CGRect(x: 100, y: 100, width: 200, height: 160), 10, 2),
      (CGRect(x: 100, y: 100, width: 200, height: 160), 400, 6),
      (CGRect(x: 100, y: 100, width: 30, height: 30), 12, 4),
      (CGRect(x: 100, y: 100, width: 12, height: 12), 60, 4),
      (CGRect(x: 100, y: 100, width: 200, height: 10), 100, 4),
      (CGRect(x: 100, y: 100, width: 200, height: 20), 100, 4),
    ]
    for type in [AnnotationType.rectangle, .filledRectangle, .spotlight] {
      for (bounds, radius, strokeWidth) in shapes {
        let item = AnnotationItem(
          type: type,
          bounds: bounds,
          properties: AnnotationProperties(strokeWidth: strokeWidth, cornerRadius: radius)
        )
        let outline = type == .spotlight
          ? SpotlightCompositor.outlinePath(in: bounds, cornerRadius: radius)
          : AnnotationRenderer.roundedRectPath(in: bounds, cornerRadius: radius)
        for x in stride(from: bounds.minX - 40, through: bounds.maxX + 40, by: 3) {
          for y in stride(from: bounds.minY - 40, through: bounds.maxY + 40, by: 3) {
            let point = CGPoint(x: x, y: y)
            XCTAssertEqual(
              item.edgeBandContains(point, baseTolerance: 6),
              reference(item, outline: outline, point),
              "\(type) \(bounds) r\(radius) at \(point)"
            )
          }
        }
      }
    }
  }

  // MARK: F5 - Option hover refresh only where the canvas gets the pointer

  @MainActor
  func testCanvasReceivesPointerOnlyWhereWindowHitTestReachesIt() {
    let state = makeAnnotateState()
    let canvas = makeClickSelectCanvas(state: state)
    let window = NSWindow(
      contentRect: CGRect(x: 0, y: 0, width: 500, height: 300),
      styleMask: .borderless,
      backing: .buffered,
      defer: false
    )
    let root = NSView(frame: CGRect(x: 0, y: 0, width: 500, height: 300))
    window.contentView = root
    defer { window.contentView = nil }
    root.addSubview(canvas)
    // Chrome (e.g. the sidebar) drawn over part of the canvas.
    let chrome = NSView(frame: CGRect(x: 0, y: 0, width: 100, height: 300))
    root.addSubview(chrome)

    XCTAssertTrue(canvas.receivesPointer(atWindowPoint: CGPoint(x: 200, y: 150)))
    XCTAssertFalse(canvas.receivesPointer(atWindowPoint: CGPoint(x: 50, y: 150)), "over chrome")
    XCTAssertFalse(canvas.receivesPointer(atWindowPoint: CGPoint(x: 450, y: 150)), "outside the canvas")

    // The zoom proxy forwards to the canvas only inside its visual bounds.
    let bridge = CanvasInteractionBridge()
    bridge.drawingCanvas = canvas
    let proxy = CanvasInteractionProxyNSView(bridge: bridge)
    proxy.frame = root.bounds
    root.addSubview(proxy)
    XCTAssertTrue(canvas.receivesPointer(atWindowPoint: CGPoint(x: 200, y: 150)), "through the proxy")
    XCTAssertFalse(canvas.receivesPointer(atWindowPoint: CGPoint(x: 450, y: 150)), "proxy outside the canvas")
  }

  // MARK: F5 - hover does not promise a resize that mouseDown refuses

  @MainActor
  func testCanvasHoverOnCombineImageHandleShowsResizeCursor() throws {
    let state = makeAnnotateState()
    let base = try XCTUnwrap(TestImageFactory.solidColor(width: 400, height: 300))
    let secondary = try XCTUnwrap(TestImageFactory.solidColor(width: 200, height: 100))
    state.loadImage(NSImage(cgImage: base, size: NSSize(width: 400, height: 300)))
    XCTAssertTrue(state.importImage(NSImage(cgImage: secondary, size: NSSize(width: 200, height: 100))))
    let embedded = try XCTUnwrap(state.annotations.first(where: {
      if case .embeddedImage = $0.type { return true }
      return false
    }))
    state.activateTool(.rectangle)
    state.selectedAnnotationId = embedded.id

    let contentBounds = state.effectiveContentBounds.standardized
    let canvas = makeClickSelectCanvas(state: state, bounds: contentBounds)
    func display(_ point: CGPoint) -> CGPoint {
      CGPoint(x: point.x - contentBounds.minX, y: point.y - contentBounds.minY)
    }
    // Layout changes with the mode, so read the handle from the live item.
    func handlePoint() throws -> CGPoint {
      let live = try XCTUnwrap(state.annotations.first(where: { $0.id == embedded.id }))
      return display(CGPoint(x: live.bounds.maxX, y: live.bounds.maxY))
    }
    let idle = display(CGPoint(x: contentBounds.minX + 5, y: contentBounds.minY + 5))

    // Combine images are free layers, so the handle promises (and grants) a resize.
    hover(canvas, at: idle)
    let idleCursor = NSCursor.current
    hover(canvas, at: try handlePoint())
    XCTAssertFalse(NSCursor.current === idleCursor)
  }

  // MARK: F6 - while text is edited a click only commits, for every tool

  @MainActor
  func testCanvasSelectionToolHoverOnHandleWhileEditingTextShowsArrow() {
    let state = makeAnnotateState()
    let text = AnnotationItem(
      type: .text("Hello"),
      bounds: CGRect(x: 100, y: 100, width: 120, height: 30),
      properties: AnnotationProperties()
    )
    state.annotations = [text]
    state.selectedAnnotationId = text.id
    state.selectedTool = .selection
    let canvas = makeClickSelectCanvas(state: state)
    let handle = CGPoint(x: text.bounds.maxX, y: text.bounds.maxY)

    hover(canvas, at: handle)
    XCTAssertFalse(NSCursor.current === NSCursor.arrow, "Precondition: the handle shows a resize cursor")

    state.beginTextEditing(id: text.id)
    hover(canvas, at: handle)
    XCTAssertTrue(NSCursor.current === NSCursor.arrow)
  }

  // MARK: F9 - click-selecting another item never passes through no selection

  @MainActor
  func testCanvasRectangleToolClickOnOtherEdgeSwitchesSelectionWithoutEmptyStep() {
    let state = makeAnnotateState()
    let first = AnnotationItem(
      type: .rectangle,
      bounds: CGRect(x: 10, y: 10, width: 80, height: 80),
      properties: AnnotationProperties()
    )
    let second = AnnotationItem(
      type: .rectangle,
      bounds: CGRect(x: 200, y: 10, width: 80, height: 80),
      properties: AnnotationProperties()
    )
    state.annotations = [first, second]
    state.selectedAnnotationId = first.id
    state.selectedTool = .rectangle
    let canvas = makeClickSelectCanvas(state: state)

    var published: [Set<UUID>] = []
    let observer = state.$selectedAnnotationIds.dropFirst().sink { published.append($0) }
    defer { observer.cancel() }

    click(canvas, at: CGPoint(x: 200, y: 50))

    XCTAssertEqual(state.selectedAnnotationIds, [second.id])
    XCTAssertFalse(published.contains([]), "Selection passed through empty: \(published)")
  }

  @MainActor
  func testCanvasRectangleToolDragFromOtherEdgeKeepsSelectionUntilItBecomesADrawing() throws {
    let state = makeAnnotateState()
    let first = AnnotationItem(
      type: .rectangle,
      bounds: CGRect(x: 10, y: 10, width: 80, height: 80),
      properties: AnnotationProperties()
    )
    let second = AnnotationItem(
      type: .rectangle,
      bounds: CGRect(x: 200, y: 10, width: 80, height: 80),
      properties: AnnotationProperties()
    )
    state.annotations = [first, second]
    state.selectedAnnotationId = first.id
    state.selectedTool = .rectangle
    let canvas = makeClickSelectCanvas(state: state)

    canvas.mouseDown(with: makeMouseEvent(type: .leftMouseDown, location: CGPoint(x: 200, y: 50)))
    XCTAssertEqual(state.selectedAnnotationIds, [first.id], "Kept while the press may be a click")
    canvas.mouseDragged(with: makeMouseEvent(type: .leftMouseDragged, location: CGPoint(x: 260, y: 150)))
    XCTAssertFalse(state.hasSelectedAnnotations, "Blurred once the press is a drawing")
    canvas.mouseUp(with: makeMouseEvent(type: .leftMouseUp, location: CGPoint(x: 260, y: 150)))

    XCTAssertEqual(state.annotations.count, 3)
    let created = try XCTUnwrap(state.annotations.last)
    XCTAssertEqual(created.bounds, CGRect(x: 200, y: 50, width: 60, height: 100))
    XCTAssertEqual(state.selectedAnnotationIds, [created.id])
  }

  // MARK: F11 - Counter clicks, multi-select moves, zoomed drag threshold

  @MainActor
  func testCanvasCounterToolClickPlacesCountersAndClickOnUnselectedCounterSelectsIt() throws {
    let state = makeAnnotateState()
    state.selectedTool = .counter
    let canvas = makeClickSelectCanvas(state: state)

    click(canvas, at: CGPoint(x: 100, y: 100))
    XCTAssertEqual(state.annotations.count, 1)
    let first = try XCTUnwrap(state.annotations.first)
    guard case .counter = first.type else {
      return XCTFail("Expected a counter, got \(first.type)")
    }

    click(canvas, at: CGPoint(x: 250, y: 200))
    XCTAssertEqual(state.annotations.count, 2)
    let second = try XCTUnwrap(state.annotations.last)
    XCTAssertEqual(state.selectedAnnotationIds, [second.id])

    click(canvas, at: CGPoint(x: first.bounds.midX, y: first.bounds.midY))
    XCTAssertEqual(state.annotations.count, 2, "A click on a counter selects it instead of placing one")
    XCTAssertEqual(state.selectedAnnotationIds, [first.id])
    XCTAssertEqual(state.annotations[0].bounds, first.bounds)
  }

  @MainActor
  func testCanvasDrawingToolDragOnOneOfSeveralSelectedItemsMovesThemAll() {
    let state = makeAnnotateState()
    let first = AnnotationItem(
      type: .rectangle,
      bounds: CGRect(x: 10, y: 10, width: 80, height: 80),
      properties: AnnotationProperties()
    )
    let second = AnnotationItem(
      type: .oval,
      bounds: CGRect(x: 200, y: 10, width: 80, height: 60),
      properties: AnnotationProperties()
    )
    state.annotations = [first, second]
    state.setSelectedAnnotationIds([first.id, second.id])
    state.selectedTool = .pencil
    let canvas = makeClickSelectCanvas(state: state)

    drag(canvas, from: CGPoint(x: 10, y: 50), to: CGPoint(x: 40, y: 70))

    XCTAssertEqual(state.annotations.count, 2)
    XCTAssertEqual(state.annotations[0].bounds, first.bounds.offsetBy(dx: 30, dy: 20))
    XCTAssertEqual(state.annotations[1].bounds, second.bounds.offsetBy(dx: 30, dy: 20))
    XCTAssertEqual(state.selectedAnnotationIds, [first.id, second.id])
  }

  @MainActor
  func testCanvasDrawingToolMoveThresholdUsesScreenDistanceAtZoom() {
    let state = makeAnnotateState()
    let existing = AnnotationItem(
      type: .rectangle,
      bounds: CGRect(x: 10, y: 10, width: 80, height: 80),
      properties: AnnotationProperties()
    )
    state.annotations = [existing]
    state.selectedAnnotationId = existing.id
    state.selectedTool = .rectangle
    state.zoomLevel = 2
    let canvas = makeClickSelectCanvas(state: state)

    // 0.75 display points × zoom 2 = 1.5 screen points: under the 2-point threshold.
    drag(canvas, from: CGPoint(x: 10, y: 50), to: CGPoint(x: 10.75, y: 50))
    XCTAssertEqual(state.annotations[0].bounds, existing.bounds)
    XCTAssertFalse(state.canUndo)

    // 1.5 display points × zoom 2 = 3 screen points: a move.
    drag(canvas, from: CGPoint(x: 10, y: 50), to: CGPoint(x: 11.5, y: 50))
    XCTAssertEqual(state.annotations[0].bounds, existing.bounds.offsetBy(dx: 1.5, dy: 0))
  }

  @MainActor
  func testCanvasCurvedArrowControlHandleUpdatesCurveWithoutMovingEndpoints() throws {
    let state = makeAnnotateState()
    state.loadImage(NSImage(size: CGSize(width: 400, height: 300)))
    let geometry = ArrowGeometry(
      start: CGPoint(x: 80, y: 100),
      end: CGPoint(x: 280, y: 100),
      style: .curvedLeft,
      controlPoint: CGPoint(x: 180, y: 180)
    )
    let arrow = AnnotationItem(
      type: .arrow(geometry),
      bounds: geometry.bounds(),
      properties: AnnotationProperties()
    )
    state.annotations = [arrow]
    state.selectedAnnotationId = arrow.id
    state.selectedTool = .selection

    let canvas = DrawingCanvasNSView(state: state)
    canvas.frame = CGRect(x: 0, y: 0, width: 400, height: 300)
    canvas.displayScale = 1
    canvas.canvasBounds = CGRect(x: 0, y: 0, width: 400, height: 300)

    canvas.mouseDown(with: makeMouseEvent(type: .leftMouseDown, location: CGPoint(x: 180, y: 180)))
    canvas.mouseDragged(with: makeMouseEvent(type: .leftMouseDragged, location: CGPoint(x: 180, y: 240)))
    canvas.mouseUp(with: makeMouseEvent(type: .leftMouseUp, location: CGPoint(x: 180, y: 240)))

    let updated = try XCTUnwrap(state.annotations.first)
    guard case .arrow(let updatedGeometry) = updated.type else {
      return XCTFail("Expected arrow annotation")
    }
    XCTAssertEqual(updatedGeometry.start, geometry.start)
    XCTAssertEqual(updatedGeometry.end, geometry.end)
    XCTAssertEqual(updatedGeometry.resolvedControlPoint, CGPoint(x: 180, y: 240))
    XCTAssertEqual(updatedGeometry.style, .curvedLeft)

    XCTAssertTrue(state.canUndo)
    state.undo()
    let undone = try XCTUnwrap(state.annotations.first)
    guard case .arrow(let undoneGeometry) = undone.type else {
      return XCTFail("Expected arrow annotation after undo")
    }
    XCTAssertEqual(undoneGeometry.start, geometry.start)
    XCTAssertEqual(undoneGeometry.end, geometry.end)
    XCTAssertEqual(undoneGeometry.resolvedControlPoint, geometry.resolvedControlPoint)
    XCTAssertFalse(state.canUndo)
  }

  @MainActor
  func testCanvasCurvedArrowControlHandleClampsToActiveCanvasBounds() throws {
    let state = makeAnnotateState()
    // Clamping applies only when the canvas does not auto-expand (#492).
    state.allowsCanvasAutoExpand = false
    state.loadImage(NSImage(size: CGSize(width: 400, height: 300)))
    let geometry = ArrowGeometry(
      start: CGPoint(x: 80, y: 100),
      end: CGPoint(x: 280, y: 100),
      style: .curvedLeft,
      controlPoint: CGPoint(x: 180, y: 180)
    )
    let arrow = AnnotationItem(
      type: .arrow(geometry),
      bounds: geometry.bounds(),
      properties: AnnotationProperties()
    )
    state.annotations = [arrow]
    state.selectedAnnotationId = arrow.id
    state.selectedTool = .selection

    let canvas = DrawingCanvasNSView(state: state)
    canvas.frame = CGRect(x: 0, y: 0, width: 400, height: 300)
    canvas.displayScale = 1
    canvas.canvasBounds = CGRect(x: 0, y: 0, width: 400, height: 300)

    canvas.mouseDown(with: makeMouseEvent(type: .leftMouseDown, location: CGPoint(x: 180, y: 180)))
    canvas.mouseDragged(with: makeMouseEvent(type: .leftMouseDragged, location: CGPoint(x: 500, y: 500)))
    canvas.mouseUp(with: makeMouseEvent(type: .leftMouseUp, location: CGPoint(x: 500, y: 500)))

    let updated = try XCTUnwrap(state.annotations.first)
    guard case .arrow(let updatedGeometry) = updated.type else {
      return XCTFail("Expected arrow annotation")
    }
    XCTAssertEqual(updatedGeometry.resolvedControlPoint, CGPoint(x: 400, y: 300))
  }

  @MainActor
  func testCanvasTinyFitScaleDoesNotTreatFarCanvasPointAsResizeHandle() {
    let state = makeAnnotateState()
    state.loadImage(NSImage(size: CGSize(width: 4_000, height: 4_000)))
    let existing = AnnotationItem(
      type: .rectangle,
      bounds: CGRect(x: 1_000, y: 1_000, width: 100, height: 100),
      properties: AnnotationProperties()
    )
    state.annotations = [existing]
    state.selectedAnnotationId = existing.id
    state.selectedTool = .rectangle

    let canvas = DrawingCanvasNSView(state: state)
    canvas.frame = CGRect(x: 0, y: 0, width: 200, height: 200)
    canvas.displayScale = 0.05
    canvas.canvasBounds = CGRect(x: 0, y: 0, width: 4_000, height: 4_000)

    // The selected item's visible corner is at (55, 55). Before this fix, the
    // image-space handle size was reused here and a 160pt hit rect swallowed
    // this distant point instead of starting the requested rectangle.
    let start = CGPoint(x: 120, y: 120)
    let end = CGPoint(x: 140, y: 140)
    canvas.mouseDown(with: makeMouseEvent(type: .leftMouseDown, location: start))
    canvas.mouseDragged(with: makeMouseEvent(type: .leftMouseDragged, location: end))
    canvas.mouseUp(with: makeMouseEvent(type: .leftMouseUp, location: end))

    XCTAssertEqual(state.annotations.count, 2)
    XCTAssertEqual(state.annotations[0].bounds, existing.bounds)
  }

  @MainActor
  func testCanvasZoomedSmallDragCommitsUsingScreenDistance() {
    let state = makeAnnotateState()
    state.zoomLevel = 16
    state.selectedTool = .rectangle

    let canvas = DrawingCanvasNSView(state: state)
    canvas.frame = CGRect(x: 0, y: 0, width: 400, height: 300)
    canvas.displayScale = 1
    canvas.canvasBounds = CGRect(x: 0, y: 0, width: 400, height: 300)

    // The event location is in the pre-zoom canvas space. A quarter-point
    // local drag is four physical screen points at 16× zoom and should count
    // as an intentional drawing gesture.
    let start = CGPoint(x: 100, y: 100)
    let end = CGPoint(x: 100.25, y: 100.25)
    canvas.mouseDown(with: makeMouseEvent(type: .leftMouseDown, location: start))
    canvas.mouseDragged(with: makeMouseEvent(type: .leftMouseDragged, location: end))
    canvas.mouseUp(with: makeMouseEvent(type: .leftMouseUp, location: end))

    XCTAssertEqual(state.annotations.count, 1)
    XCTAssertEqual(state.annotations[0].bounds, CGRect(x: 100, y: 100, width: 0.25, height: 0.25))
  }

  @MainActor
  func testCanvasZoomNormalizesAnnotationHitToleranceToScreenSpace() {
    let state = makeAnnotateState()
    state.zoomLevel = 16
    let existing = AnnotationItem(
      type: .line(start: CGPoint(x: 50, y: 100), end: CGPoint(x: 350, y: 100)),
      bounds: CGRect(x: 50, y: 100, width: 300, height: 0),
      properties: AnnotationProperties()
    )
    state.annotations = [existing]
    state.selectedTool = .selection

    let canvas = DrawingCanvasNSView(state: state)
    canvas.frame = CGRect(x: 0, y: 0, width: 400, height: 300)
    canvas.displayScale = 1
    canvas.canvasBounds = CGRect(x: 0, y: 0, width: 400, height: 300)

    // Five image points are 80 physical screen points at 16× zoom. The old
    // fixed six-image-point tolerance incorrectly selected the line here;
    // hit testing should stay within a roughly six-screen-point target.
    let point = CGPoint(x: 200, y: 105)
    canvas.mouseDown(with: makeMouseEvent(type: .leftMouseDown, location: point))
    canvas.mouseUp(with: makeMouseEvent(type: .leftMouseUp, location: point))

    XCTAssertTrue(state.selectedAnnotationIds.isEmpty)
  }

  @MainActor
  func testCanvasFitScaledSelectionDoesNotRerunModelOnlyHitTest() {
    let state = makeAnnotateState()
    state.loadImage(NSImage(size: CGSize(width: 4_000, height: 4_000)))
    let existing = AnnotationItem(
      type: .line(start: CGPoint(x: 50, y: 100), end: CGPoint(x: 350, y: 100)),
      bounds: CGRect(x: 50, y: 100, width: 300, height: 0),
      properties: AnnotationProperties()
    )
    state.annotations = [existing]
    state.selectedTool = .selection

    let canvas = DrawingCanvasNSView(state: state)
    canvas.frame = CGRect(x: 0, y: 0, width: 200, height: 200)
    canvas.displayScale = 0.05
    canvas.canvasBounds = CGRect(x: 0, y: 0, width: 4_000, height: 4_000)

    // Eight image points are only 0.4 screen points at this fit scale. The
    // canvas hit test accepts the visible stroke, then selection must preserve
    // that result instead of re-running AnnotateState's fixed image tolerance.
    let point = CGPoint(x: 10, y: 5.4)
    canvas.mouseDown(with: makeMouseEvent(type: .leftMouseDown, location: point))
    canvas.mouseUp(with: makeMouseEvent(type: .leftMouseUp, location: point))

    XCTAssertEqual(state.selectedAnnotationIds, [existing.id])
  }

  @MainActor
  func testCanvasShiftRectangleDragCommitsConstrainedPreviewEndpoint() throws {
    let state = makeAnnotateState()
    state.selectedTool = .rectangle

    let canvas = DrawingCanvasNSView(state: state)
    canvas.frame = CGRect(x: 0, y: 0, width: 400, height: 300)
    canvas.displayScale = 1
    canvas.canvasBounds = CGRect(x: 0, y: 0, width: 400, height: 300)

    canvas.mouseDown(with: makeMouseEvent(type: .leftMouseDown, location: CGPoint(x: 100, y: 100)))
    canvas.mouseDragged(with: makeMouseEvent(
      type: .leftMouseDragged,
      location: CGPoint(x: 140, y: 120),
      modifierFlags: .shift
    ))
    canvas.mouseUp(with: makeMouseEvent(type: .leftMouseUp, location: CGPoint(x: 170, y: 110)))

    let annotation = try XCTUnwrap(state.annotations.last)
    guard case .rectangle = annotation.type else {
      return XCTFail("Expected rectangle annotation, got \(annotation.type)")
    }
    XCTAssertEqual(annotation.bounds.width, annotation.bounds.height, accuracy: 0.0001)
    XCTAssertEqual(annotation.bounds, CGRect(x: 100, y: 100, width: 40, height: 40))
  }

  @MainActor
  func testCanvasMouseDownMakesCanvasFirstResponder() {
    let state = makeAnnotateState()
    state.selectedTool = .rectangle

    let canvas = DrawingCanvasNSView(state: state)
    let window = makeWindowHostingCanvas(canvas)
    defer { window.contentView = nil }

    XCTAssertFalse(window.firstResponder === canvas)

    canvas.mouseDown(with: makeMouseEvent(
      type: .leftMouseDown,
      location: CGPoint(x: 100, y: 100),
      windowNumber: window.windowNumber
    ))

    XCTAssertTrue(window.firstResponder === canvas)
  }

  @MainActor
  func testCanvasPressingShiftWhilePointerIsStationaryUpdatesRectanglePreviewBeforeCommit() throws {
    let state = makeAnnotateState()
    state.selectedTool = .rectangle

    let canvas = DrawingCanvasNSView(state: state)
    canvas.frame = CGRect(x: 0, y: 0, width: 400, height: 300)
    canvas.displayScale = 1
    canvas.canvasBounds = CGRect(x: 0, y: 0, width: 400, height: 300)
    let window = makeWindowHostingCanvas(canvas)
    defer { window.contentView = nil }

    canvas.mouseDown(with: makeMouseEvent(
      type: .leftMouseDown,
      location: CGPoint(x: 100, y: 100),
      windowNumber: window.windowNumber
    ))
    canvas.mouseDragged(with: makeMouseEvent(type: .leftMouseDragged, location: CGPoint(x: 140, y: 120)))
    window.sendEvent(makeFlagsChangedEvent(modifierFlags: .shift, windowNumber: window.windowNumber))
    canvas.mouseUp(with: makeMouseEvent(type: .leftMouseUp, location: CGPoint(x: 170, y: 110)))

    let annotation = try XCTUnwrap(state.annotations.last)
    XCTAssertEqual(annotation.bounds, CGRect(x: 100, y: 100, width: 40, height: 40))
  }

  @MainActor
  func testCanvasReleasingShiftWhilePointerIsStationaryRestoresRawRectangleBeforeCommit() throws {
    let state = makeAnnotateState()
    state.selectedTool = .rectangle

    let canvas = DrawingCanvasNSView(state: state)
    canvas.frame = CGRect(x: 0, y: 0, width: 400, height: 300)
    canvas.displayScale = 1
    canvas.canvasBounds = CGRect(x: 0, y: 0, width: 400, height: 300)
    let window = makeWindowHostingCanvas(canvas)
    defer { window.contentView = nil }

    canvas.mouseDown(with: makeMouseEvent(
      type: .leftMouseDown,
      location: CGPoint(x: 100, y: 100),
      windowNumber: window.windowNumber
    ))
    canvas.mouseDragged(with: makeMouseEvent(
      type: .leftMouseDragged,
      location: CGPoint(x: 140, y: 120),
      modifierFlags: .shift
    ))
    window.sendEvent(makeFlagsChangedEvent(modifierFlags: [], windowNumber: window.windowNumber))
    canvas.mouseUp(with: makeMouseEvent(type: .leftMouseUp, location: CGPoint(x: 170, y: 110)))

    let annotation = try XCTUnwrap(state.annotations.last)
    XCTAssertEqual(annotation.bounds, CGRect(x: 100, y: 100, width: 40, height: 20))
  }

  @MainActor
  func testCanvasShiftRectangleAtBoundaryCommitsSquareInsideDrawingBounds() throws {
    let state = makeAnnotateState()
    state.selectedTool = .rectangle

    let canvas = DrawingCanvasNSView(state: state)
    canvas.frame = CGRect(x: 0, y: 0, width: 400, height: 300)
    canvas.displayScale = 1
    canvas.canvasBounds = CGRect(x: 0, y: 0, width: 400, height: 300)

    canvas.mouseDown(with: makeMouseEvent(type: .leftMouseDown, location: CGPoint(x: 395, y: 100)))
    canvas.mouseDragged(with: makeMouseEvent(
      type: .leftMouseDragged,
      location: CGPoint(x: 395, y: 140),
      modifierFlags: .shift
    ))
    canvas.mouseUp(with: makeMouseEvent(type: .leftMouseUp, location: CGPoint(x: 350, y: 200)))

    let annotation = try XCTUnwrap(state.annotations.last)
    guard case .rectangle = annotation.type else {
      return XCTFail("Expected rectangle annotation, got \(annotation.type)")
    }
    XCTAssertEqual(annotation.bounds, CGRect(x: 395, y: 100, width: 5, height: 5))
    XCTAssertLessThanOrEqual(annotation.bounds.maxX, state.activeAnnotationBounds.maxX)
    XCTAssertLessThanOrEqual(annotation.bounds.maxY, state.activeAnnotationBounds.maxY)
  }

  @MainActor
  func testCanvasShiftRectangleStartingAtBoundaryDoesNotCommitZeroSizeAnnotation() {
    let state = makeAnnotateState()
    state.selectedTool = .rectangle

    let canvas = DrawingCanvasNSView(state: state)
    canvas.frame = CGRect(x: 0, y: 0, width: 400, height: 300)
    canvas.displayScale = 1
    canvas.canvasBounds = CGRect(x: 0, y: 0, width: 400, height: 300)

    canvas.mouseDown(with: makeMouseEvent(type: .leftMouseDown, location: CGPoint(x: 400, y: 100)))
    canvas.mouseDragged(with: makeMouseEvent(
      type: .leftMouseDragged,
      location: CGPoint(x: 400, y: 140),
      modifierFlags: .shift
    ))
    canvas.mouseUp(with: makeMouseEvent(type: .leftMouseUp, location: CGPoint(x: 350, y: 200)))

    XCTAssertTrue(state.annotations.isEmpty)
  }

  @MainActor
  func testCanvasShiftLineDragSnapsAndCommitsPreviewEndpoint() throws {
    enum ExpectedDirection {
      case horizontal
      case vertical
      case diagonal
    }
    struct ShiftLineCase {
      let name: String
      let dragPoint: CGPoint
      let releasePoint: CGPoint
      let expectedEnd: CGPoint
      let expectedDirection: ExpectedDirection
    }
    let startPoint = CGPoint(x: 100, y: 100)
    let horizontalOffset = hypot(CGFloat(40), CGFloat(5))
    let diagonalOffset = hypot(CGFloat(40), CGFloat(20)) / CGFloat(2).squareRoot()
    let cases = [
      ShiftLineCase(
        name: "near-horizontal",
        dragPoint: CGPoint(x: 140, y: 105),
        releasePoint: CGPoint(x: 170, y: 110),
        expectedEnd: CGPoint(x: startPoint.x + horizontalOffset, y: startPoint.y),
        expectedDirection: .horizontal
      ),
      ShiftLineCase(
        name: "near-vertical",
        dragPoint: CGPoint(x: 105, y: 140),
        releasePoint: CGPoint(x: 170, y: 110),
        expectedEnd: CGPoint(x: startPoint.x, y: startPoint.y + horizontalOffset),
        expectedDirection: .vertical
      ),
      ShiftLineCase(
        name: "near-diagonal",
        dragPoint: CGPoint(x: 140, y: 120),
        releasePoint: CGPoint(x: 170, y: 110),
        expectedEnd: CGPoint(x: startPoint.x + diagonalOffset, y: startPoint.y + diagonalOffset),
        expectedDirection: .diagonal
      ),
    ]

    for testCase in cases {
      let state = makeAnnotateState()
      state.selectedTool = .line

      let canvas = DrawingCanvasNSView(state: state)
      canvas.frame = CGRect(x: 0, y: 0, width: 400, height: 300)
      canvas.displayScale = 1
      canvas.canvasBounds = CGRect(x: 0, y: 0, width: 400, height: 300)

      canvas.mouseDown(with: makeMouseEvent(type: .leftMouseDown, location: startPoint))
      canvas.mouseDragged(with: makeMouseEvent(
        type: .leftMouseDragged,
        location: testCase.dragPoint,
        modifierFlags: .shift
      ))
      canvas.mouseUp(with: makeMouseEvent(
        type: .leftMouseUp,
        location: testCase.releasePoint,
        modifierFlags: .shift
      ))

      let annotation = try XCTUnwrap(state.annotations.last, "Expected \(testCase.name) line annotation")
      guard case .line(let start, let end) = annotation.type else {
        return XCTFail("Expected line annotation, got \(annotation.type)")
      }
      XCTAssertEqual(start, startPoint, "\(testCase.name) start point")
      XCTAssertEqual(end.x, testCase.expectedEnd.x, accuracy: 0.0001, "\(testCase.name) end x")
      XCTAssertEqual(end.y, testCase.expectedEnd.y, accuracy: 0.0001, "\(testCase.name) end y")

      switch testCase.expectedDirection {
      case .horizontal:
        XCTAssertEqual(end.y, start.y, accuracy: 0.0001, "\(testCase.name) endpoint")
      case .vertical:
        XCTAssertEqual(end.x, start.x, accuracy: 0.0001, "\(testCase.name) endpoint")
      case .diagonal:
        XCTAssertEqual(abs(end.x - start.x), abs(end.y - start.y), accuracy: 0.0001, "\(testCase.name) endpoint")
      }
    }
  }

  @MainActor
  func testCanvasShiftLineAtBoundaryCommitsClippedDiagonal() throws {
    let state = makeAnnotateState()
    state.selectedTool = .line

    let canvas = DrawingCanvasNSView(state: state)
    canvas.frame = CGRect(x: 0, y: 0, width: 400, height: 300)
    canvas.displayScale = 1
    canvas.canvasBounds = CGRect(x: 0, y: 0, width: 400, height: 300)

    let startPoint = CGPoint(x: 395, y: 100)
    canvas.mouseDown(with: makeMouseEvent(type: .leftMouseDown, location: startPoint))
    canvas.mouseDragged(with: makeMouseEvent(
      type: .leftMouseDragged,
      location: CGPoint(x: 400, y: 108),
      modifierFlags: .shift
    ))
    canvas.mouseUp(with: makeMouseEvent(type: .leftMouseUp, location: CGPoint(x: 350, y: 200)))

    let annotation = try XCTUnwrap(state.annotations.last)
    guard case .line(let start, let end) = annotation.type else {
      return XCTFail("Expected line annotation, got \(annotation.type)")
    }
    XCTAssertEqual(start, startPoint)
    XCTAssertEqual(end.x, 400, accuracy: 0.0001)
    XCTAssertEqual(end.y, 105, accuracy: 0.0001)
    XCTAssertEqual(abs(end.x - start.x), abs(end.y - start.y), accuracy: 0.0001)
    XCTAssertLessThanOrEqual(end.x, state.activeAnnotationBounds.maxX)
    XCTAssertLessThanOrEqual(end.y, state.activeAnnotationBounds.maxY)
  }

  @MainActor
  func testCanvasShiftStraightArrowAtBoundaryCommitsClippedDiagonal() throws {
    let state = makeAnnotateState()
    state.selectedTool = .arrow
    state.arrowStyle = .straight

    let canvas = DrawingCanvasNSView(state: state)
    canvas.frame = CGRect(x: 0, y: 0, width: 400, height: 300)
    canvas.displayScale = 1
    canvas.canvasBounds = CGRect(x: 0, y: 0, width: 400, height: 300)

    let startPoint = CGPoint(x: 395, y: 100)
    canvas.mouseDown(with: makeMouseEvent(type: .leftMouseDown, location: startPoint))
    canvas.mouseDragged(with: makeMouseEvent(
      type: .leftMouseDragged,
      location: CGPoint(x: 400, y: 108),
      modifierFlags: .shift
    ))
    canvas.mouseUp(with: makeMouseEvent(type: .leftMouseUp, location: CGPoint(x: 350, y: 200)))

    let annotation = try XCTUnwrap(state.annotations.last)
    guard case .arrow(let geometry) = annotation.type else {
      return XCTFail("Expected arrow annotation, got \(annotation.type)")
    }
    XCTAssertEqual(geometry.start, startPoint)
    XCTAssertEqual(geometry.end.x, 400, accuracy: 0.0001)
    XCTAssertEqual(geometry.end.y, 105, accuracy: 0.0001)
    XCTAssertEqual(
      abs(geometry.end.x - geometry.start.x),
      abs(geometry.end.y - geometry.start.y),
      accuracy: 0.0001
    )
    XCTAssertLessThanOrEqual(geometry.end.x, state.activeAnnotationBounds.maxX)
    XCTAssertLessThanOrEqual(geometry.end.y, state.activeAnnotationBounds.maxY)
  }

  @MainActor
  func testCanvasShiftConstraintUsesCombineContentBoundsInsteadOfCropBounds() throws {
    let state = makeAnnotateState()
    state.loadImage(NSImage(size: CGSize(width: 400, height: 300)))
    state.cropRect = CGRect(x: 0, y: 0, width: 200, height: 300)
    state.activateCombineMode()
    state.selectedTool = .rectangle

    let canvas = DrawingCanvasNSView(state: state)
    canvas.frame = CGRect(x: 0, y: 0, width: 400, height: 300)
    canvas.displayScale = 1
    canvas.canvasBounds = CGRect(x: 0, y: 0, width: 400, height: 300)

    canvas.mouseDown(with: makeMouseEvent(type: .leftMouseDown, location: CGPoint(x: 195, y: 100)))
    canvas.mouseDragged(with: makeMouseEvent(
      type: .leftMouseDragged,
      location: CGPoint(x: 230, y: 120),
      modifierFlags: .shift
    ))
    canvas.mouseUp(with: makeMouseEvent(type: .leftMouseUp, location: CGPoint(x: 350, y: 200)))

    let annotation = try XCTUnwrap(state.annotations.last)
    guard case .rectangle = annotation.type else {
      return XCTFail("Expected rectangle annotation, got \(annotation.type)")
    }
    XCTAssertEqual(state.activeAnnotationBounds.maxX, 200)
    XCTAssertEqual(state.effectiveContentBounds.maxX, 400)
    XCTAssertEqual(annotation.bounds, CGRect(x: 195, y: 100, width: 35, height: 35))
    XCTAssertGreaterThan(annotation.bounds.maxX, state.activeAnnotationBounds.maxX)
    XCTAssertLessThanOrEqual(annotation.bounds.maxX, state.effectiveContentBounds.maxX)
  }

  func testAnnotationFactory_normalizesNearlyHorizontalHighlighterStroke() throws {
    let path = [
      CGPoint(x: 10, y: 100),
      CGPoint(x: 30, y: 102),
      CGPoint(x: 60, y: 98),
      CGPoint(x: 90, y: 101),
    ]

    let annotation = try XCTUnwrap(AnnotationFactory.createAnnotation(
      tool: .highlighter,
      from: path[0],
      to: path.last!,
      path: path,
      context: makeContext()
    ))

    guard case .highlight(let points) = annotation.type else {
      return XCTFail("Expected highlighter annotation, got \(annotation.type)")
    }
    XCTAssertEqual(points.count, 2)
    XCTAssertEqual(points[0].x, 10, accuracy: 0.0001)
    XCTAssertEqual(points[1].x, 90, accuracy: 0.0001)
    XCTAssertEqual(points[0].y, 100.5, accuracy: 0.0001)
    XCTAssertEqual(points[1].y, 100.5, accuracy: 0.0001)
    XCTAssertEqual(annotation.bounds, CGRect(x: 10, y: 100, width: 80, height: 1))
  }

  func testAnnotationFactory_smallWatermarkDragUsesCanvasSizedDefaultBounds() throws {
    let annotation = try XCTUnwrap(AnnotationFactory.createAnnotation(
      tool: .watermark,
      from: CGPoint(x: 500, y: 250),
      to: CGPoint(x: 504, y: 254),
      path: [],
      context: makeContext(watermarkText: "   ", bounds: CGRect(x: 0, y: 0, width: 1000, height: 500))
    ))

    guard case .watermark(let text) = annotation.type else {
      return XCTFail("Expected watermark annotation, got \(annotation.type)")
    }
    XCTAssertEqual(text, "Snapzy")
    XCTAssertEqual(annotation.bounds, CGRect(x: 290, y: 205, width: 420, height: 90))
  }

  func testAnnotationFactory_usesArrowStyleAndBoundsFromGeometry() throws {
    let annotation = try XCTUnwrap(AnnotationFactory.createAnnotation(
      tool: .arrow,
      from: CGPoint(x: 10, y: 20),
      to: CGPoint(x: 90, y: 80),
      path: [],
      context: makeContext(arrowStyle: .curvedRight)
    ))

    guard case .arrow(let geometry) = annotation.type else {
      return XCTFail("Expected arrow annotation, got \(annotation.type)")
    }
    XCTAssertEqual(geometry.style, .curvedRight)
    XCTAssertEqual(annotation.bounds, geometry.bounds())
    XCTAssertGreaterThan(annotation.bounds.width, 0)
    XCTAssertGreaterThan(annotation.bounds.height, 0)
  }

  func testAnnotationFactory_usesArrowBendDirectionFromContext() throws {
    let annotation = try XCTUnwrap(AnnotationFactory.createAnnotation(
      tool: .arrow,
      from: CGPoint(x: 10, y: 20),
      to: CGPoint(x: 90, y: 80),
      path: [],
      context: makeContext(arrowStyle: .curvedLeft, arrowBendDirection: .alternate)
    ))

    guard case .arrow(let geometry) = annotation.type else {
      return XCTFail("Expected arrow annotation, got \(annotation.type)")
    }
    XCTAssertEqual(geometry.style, .curvedRight) // alternating curvedLeft style flips it to curvedRight
    XCTAssertEqual(geometry.bendDirection, .alternate)
  }

  @MainActor
  func testAnnotateStateArrowBendDirectionUpdatesNextCreatedArrow() throws {
    let state = makeAnnotateState()
    state.arrowStyle = .curvedLeft
    state.setActiveArrowBendDirection(.alternate)

    let annotation = try XCTUnwrap(AnnotationFactory.createAnnotation(
      tool: .arrow,
      from: CGPoint(x: 10, y: 20),
      to: CGPoint(x: 90, y: 80),
      path: [],
      state: state
    ))

    guard case .arrow(let geometry) = annotation.type else {
      return XCTFail("Expected arrow annotation, got \(annotation.type)")
    }
    XCTAssertEqual(geometry.bendDirection, .alternate)
  }

  @MainActor
  func testAnnotateStateArrowBendDirectionUpdatesSelectedArrow() throws {
    let state = makeAnnotateState()
    let geometry = ArrowGeometry(
      start: CGPoint(x: 10, y: 20),
      end: CGPoint(x: 90, y: 80),
      style: .curvedLeft
    )
    let annotation = AnnotationItem(
      type: .arrow(geometry),
      bounds: geometry.bounds(),
      properties: AnnotationProperties()
    )
    state.annotations.append(annotation)
    state.selectedAnnotationId = annotation.id

    state.setActiveArrowBendDirection(.alternate)

    let updated = try XCTUnwrap(state.annotations.first)
    guard case .arrow(let updatedGeometry) = updated.type else {
      return XCTFail("Expected arrow annotation, got \(updated.type)")
    }
    XCTAssertEqual(updatedGeometry.bendDirection, .alternate)
    XCTAssertEqual(updated.bounds, updatedGeometry.bounds())
  }

  @MainActor
  func testAnnotateStateArrowBendDirectionRecordsUndoAndDirtyState() throws {
    let state = makeAnnotateState()
    let geometry = ArrowGeometry(
      start: CGPoint(x: 10, y: 20),
      end: CGPoint(x: 90, y: 80),
      style: .curvedLeft
    )
    let annotation = AnnotationItem(
      type: .arrow(geometry),
      bounds: geometry.bounds(),
      properties: AnnotationProperties()
    )
    state.annotations.append(annotation)
    state.selectedAnnotationId = annotation.id

    state.hasUnsavedChanges = false
    state.setActiveArrowBendDirection(.alternate)

    XCTAssertTrue(state.hasUnsavedChanges)
    XCTAssertTrue(state.canUndo)

    state.undo()

    let restored = try XCTUnwrap(state.annotations.first)
    guard case .arrow(let restoredGeometry) = restored.type else {
      return XCTFail("Expected arrow annotation, got \(restored.type)")
    }
    XCTAssertEqual(restoredGeometry.bendDirection, .primary)
    XCTAssertTrue(state.canRedo)
  }

  func testAnnotationProperties_clampControlValueAndDerivedSizes() {
    XCTAssertEqual(AnnotationProperties.clampedControlValue(-10), 1)
    XCTAssertEqual(AnnotationProperties.clampedControlValue(30), 20)
    XCTAssertEqual(AnnotationProperties.counterDiameter(for: 3), 24)
    XCTAssertEqual(AnnotationProperties.pixelatedBlurSize(for: 2), 10)
    XCTAssertEqual(AnnotationProperties.gaussianBlurRadius(for: 2), 16)
  }

  func testAnnotateExporterGenerateCopyURL_incrementsExistingCopies() throws {
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("SnapzyTests_AnnotateCopyURL_\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }

    let original = directory.appendingPathComponent("capture.png")
    try Data("original".utf8).write(to: original)
    try Data("copy".utf8).write(to: directory.appendingPathComponent("capture_copy.png"))

    let copyURL = AnnotateExporter.generateCopyURL(from: original)

    XCTAssertEqual(copyURL.lastPathComponent, "capture_copy2.png")
  }

  @MainActor
  func testAnnotateExporter_renderFinalImagePreservesRetinaPixelDetail() throws {
    let state = makeAnnotateState()
    let sourceImage = try makeRetinaPixelPatternImage(pixelWidth: 96, pixelHeight: 48, scale: 2)
    state.loadImage(sourceImage)

    let renderedImage = try XCTUnwrap(AnnotateExporter.renderFinalImage(state: state))
    let sourceCGImage = try XCTUnwrap(sourceImage.cgImage(forProposedRect: nil, context: nil, hints: nil))
    let renderedCGImage = try XCTUnwrap(AnnotateExporter.bestCGImage(from: renderedImage))

    XCTAssertEqual(renderedImage.size.width, sourceImage.size.width, accuracy: 0.0001)
    XCTAssertEqual(renderedImage.size.height, sourceImage.size.height, accuracy: 0.0001)
    XCTAssertEqual(renderedCGImage.width, sourceCGImage.width)
    XCTAssertEqual(renderedCGImage.height, sourceCGImage.height)
    guard renderedCGImage.width == sourceCGImage.width, renderedCGImage.height == sourceCGImage.height else {
      return
    }

    let sourceBytes = try rgbaBytes(from: sourceCGImage)
    let renderedBytes = try rgbaBytes(from: renderedCGImage)
    XCTAssertEqual(renderedBytes.count, sourceBytes.count)
    guard renderedBytes.count == sourceBytes.count else { return }
    var mismatchedPixels = 0
    for index in stride(from: 0, to: sourceBytes.count, by: 4) {
      let pixelMatches = (0..<4).allSatisfy { channel in
        abs(Int(sourceBytes[index + channel]) - Int(renderedBytes[index + channel])) <= 2
      }
      if !pixelMatches {
        mismatchedPixels += 1
      }
    }
    XCTAssertEqual(mismatchedPixels, 0)

    var softenedStripePixels = 0
    let centerY = renderedCGImage.height / 2
    for x in 0..<renderedCGImage.width {
      let red = renderedBytes[rgbaIndex(x: x, y: centerY, width: renderedCGImage.width)]
      if red > 2 && red < 253 {
        softenedStripePixels += 1
      }
    }
    XCTAssertEqual(softenedStripePixels, 0)
  }

  @MainActor
  func testAnnotateExporter_renderFinalImageCropsRetinaSourceInImageCoordinates() throws {
    let scale: CGFloat = 2
    let state = makeAnnotateState()
    let sourceImage = try makeRetinaPixelPatternImage(pixelWidth: 96, pixelHeight: 48, scale: scale)
    let cropRect = CGRect(x: 4, y: 3, width: 20, height: 8)
    state.loadImage(sourceImage)
    state.cropRect = cropRect

    let renderedImage = try XCTUnwrap(AnnotateExporter.renderFinalImage(state: state))
    let sourceCGImage = try XCTUnwrap(sourceImage.cgImage(forProposedRect: nil, context: nil, hints: nil))
    let renderedCGImage = try XCTUnwrap(AnnotateExporter.bestCGImage(from: renderedImage))

    XCTAssertEqual(renderedCGImage.width, Int(cropRect.width * scale))
    XCTAssertEqual(renderedCGImage.height, Int(cropRect.height * scale))
    guard renderedCGImage.width == Int(cropRect.width * scale),
          renderedCGImage.height == Int(cropRect.height * scale) else {
      return
    }

    let sourceBytes = try rgbaBytes(from: sourceCGImage)
    let renderedBytes = try rgbaBytes(from: renderedCGImage)
    let sourceStartX = Int(cropRect.minX * scale)
    let sourceStartY = Int((sourceImage.size.height - cropRect.maxY) * scale)
    var mismatchedPixels = 0
    for y in 0..<renderedCGImage.height {
      for x in 0..<renderedCGImage.width {
        let sourceIndex = rgbaIndex(x: sourceStartX + x, y: sourceStartY + y, width: sourceCGImage.width)
        let renderedIndex = rgbaIndex(x: x, y: y, width: renderedCGImage.width)
        let pixelMatches = (0..<4).allSatisfy { channel in
          abs(Int(sourceBytes[sourceIndex + channel]) - Int(renderedBytes[renderedIndex + channel])) <= 2
        }
        if !pixelMatches {
          mismatchedPixels += 1
        }
      }
    }
    XCTAssertEqual(mismatchedPixels, 0)
  }

  func testAspectRatioOptionOriginalKeepsForegroundRatioWithMinimumPadding() {
    let foregroundSize = CGSize(width: 1000, height: 600)

    let canvasSize = AspectRatioOption.auto.canvasSize(
      for: foregroundSize,
      padding: 100,
      alignmentSpace: 0
    )

    XCTAssertEqual(canvasSize.height, 800, accuracy: 0.0001)
    XCTAssertEqual(canvasSize.width, 800 * (1000.0 / 600.0), accuracy: 0.0001)
    XCTAssertEqual(canvasSize.width / canvasSize.height, 1000.0 / 600.0, accuracy: 0.0001)
    XCTAssertGreaterThanOrEqual((canvasSize.width - foregroundSize.width) / 2, 100)
    XCTAssertGreaterThanOrEqual((canvasSize.height - foregroundSize.height) / 2, 100)
  }

  func testAspectRatioOptionFreeKeepsPaddingOnlyCanvasSize() {
    let canvasSize = AspectRatioOption.free.canvasSize(
      for: CGSize(width: 1000, height: 600),
      padding: 100,
      alignmentSpace: 0
    )

    XCTAssertEqual(canvasSize, CGSize(width: 1200, height: 800))
  }

  func testAspectRatioOptionVerticalOrientationInvertsFixedRatio() {
    let foregroundSize = CGSize(width: 1000, height: 600)

    let canvasSize = AspectRatioOption.ratio16x9.canvasSize(
      for: foregroundSize,
      padding: 100,
      alignmentSpace: 0,
      orientation: .vertical
    )

    XCTAssertEqual(canvasSize.width, 1200, accuracy: 0.0001)
    XCTAssertEqual(canvasSize.width / canvasSize.height, 9.0 / 16.0, accuracy: 0.0001)
    XCTAssertGreaterThanOrEqual((canvasSize.width - foregroundSize.width) / 2, 100)
    XCTAssertGreaterThanOrEqual((canvasSize.height - foregroundSize.height) / 2, 100)
  }

  @MainActor
  func testAnnotateExporter_renderFinalImageUsesSelectedBackgroundAspectRatio() throws {
    let state = makeAnnotateState()
    let sourceImage = try makeRetinaPixelPatternImage(pixelWidth: 1000, pixelHeight: 600, scale: 1)
    state.loadImage(sourceImage)
    state.backgroundStyle = .solidColor(.white)
    state.padding = 100
    state.aspectRatio = .ratio16x9

    let renderedImage = try XCTUnwrap(AnnotateExporter.renderFinalImage(state: state))

    XCTAssertEqual(renderedImage.size.width / renderedImage.size.height, 16.0 / 9.0, accuracy: 0.0001)
    XCTAssertGreaterThanOrEqual((renderedImage.size.width - sourceImage.size.width) / 2, 100)
    XCTAssertGreaterThanOrEqual((renderedImage.size.height - sourceImage.size.height) / 2, 100)
  }

  @MainActor
  func testAnnotateExporter_renderFinalImageUsesVerticalBackgroundAspectRatio() throws {
    let state = makeAnnotateState()
    let sourceImage = try makeRetinaPixelPatternImage(pixelWidth: 1000, pixelHeight: 600, scale: 1)
    state.loadImage(sourceImage)
    state.backgroundStyle = .solidColor(.white)
    state.padding = 100
    state.aspectRatio = .ratio16x9
    state.aspectRatioOrientation = .vertical

    let renderedImage = try XCTUnwrap(AnnotateExporter.renderFinalImage(state: state))

    XCTAssertEqual(renderedImage.size.width / renderedImage.size.height, 9.0 / 16.0, accuracy: 0.0001)
    XCTAssertGreaterThanOrEqual((renderedImage.size.width - sourceImage.size.width) / 2, 100)
    XCTAssertGreaterThanOrEqual((renderedImage.size.height - sourceImage.size.height) / 2, 100)
  }

  func testCodableBackgroundStyle_roundTripsSupportedStyles() throws {
    let wallpaperURL = URL(string: "file:///tmp/wallpaper.jpg")!
    let blurredURL = URL(string: "file:///tmp/blurred.jpg")!

    XCTAssertEqual(try XCTUnwrap(CodableBackgroundStyle(from: BackgroundStyle.none)).toBackgroundStyle(), .none)
    XCTAssertEqual(try XCTUnwrap(CodableBackgroundStyle(from: .gradient(.cyanBlue))).toBackgroundStyle(), .gradient(.cyanBlue))
    XCTAssertEqual(try XCTUnwrap(CodableBackgroundStyle(from: .wallpaper(wallpaperURL))).toBackgroundStyle(), .wallpaper(wallpaperURL))
    XCTAssertEqual(try XCTUnwrap(CodableBackgroundStyle(from: .blurred(blurredURL))).toBackgroundStyle(), .blurred(blurredURL))

    let solid = try XCTUnwrap(CodableBackgroundStyle(from: .solidColor(.red)))
    XCTAssertEqual(solid.kind, .solidColor)
    XCTAssertNotNil(solid.solidColorRGBA)
  }

  func testRGBAColorClampsComponents() {
    let color = RGBAColor(red: -1, green: 0.25, blue: 2, alpha: 1.5)

    XCTAssertEqual(color.red, 0)
    XCTAssertEqual(color.green, 0.25)
    XCTAssertEqual(color.blue, 1)
    XCTAssertEqual(color.alpha, 1)
  }

  func testAnnotateCanvasPresetPayloadApproximatelyEqualsHonorsTolerance() {
    let first = AnnotateCanvasPresetPayload(
      backgroundStyle: CodableBackgroundStyle(from: .gradient(.bluePurple))!,
      padding: 40,
      shadowIntensity: 0.3,
      cornerRadius: 12
    )
    let close = AnnotateCanvasPresetPayload(
      backgroundStyle: CodableBackgroundStyle(from: .gradient(.bluePurple))!,
      padding: 40.00005,
      shadowIntensity: 0.30005,
      cornerRadius: 12.00005
    )
    let different = AnnotateCanvasPresetPayload(
      backgroundStyle: CodableBackgroundStyle(from: .gradient(.orangeRed))!,
      padding: 40,
      shadowIntensity: 0.3,
      cornerRadius: 12
    )

    XCTAssertTrue(first.approximatelyEquals(close))
    XCTAssertFalse(first.approximatelyEquals(different))
  }

  func testAnnotateCanvasPresetPayloadDefaultsMissingAspectRatioToOriginal() throws {
    let data = Data("""
    {
      "backgroundStyle": {
        "kind": "gradient",
        "gradientPresetRawValue": "bluePurple"
      },
      "padding": 40,
      "shadowIntensity": 0.3,
      "cornerRadius": 12
    }
    """.utf8)

    let payload = try JSONDecoder().decode(AnnotateCanvasPresetPayload.self, from: data)

    XCTAssertEqual(payload.aspectRatio, .auto)
    XCTAssertEqual(payload.aspectRatioOrientation, .horizontal)
    XCTAssertFalse(payload.isBlurredBackgroundEnabled)
    XCTAssertEqual(payload.blurredBackgroundEffect, .soft)
  }

  func testAnnotateCanvasPresetPayloadApproximatelyEqualsIncludesBlurredBackgroundEffect() {
    let wallpaperURL = URL(fileURLWithPath: "/tmp/snapzy-wallpaper.png")
    let soft = AnnotateCanvasPresetPayload(
      backgroundStyle: CodableBackgroundStyle(from: .wallpaper(wallpaperURL))!,
      isBlurredBackgroundEnabled: true,
      blurredBackgroundEffect: .soft,
      padding: 40,
      shadowIntensity: 0.3,
      cornerRadius: 12
    )
    let vivid = AnnotateCanvasPresetPayload(
      backgroundStyle: CodableBackgroundStyle(from: .wallpaper(wallpaperURL))!,
      isBlurredBackgroundEnabled: true,
      blurredBackgroundEffect: .vivid,
      padding: 40,
      shadowIntensity: 0.3,
      cornerRadius: 12
    )

    XCTAssertFalse(soft.approximatelyEquals(vivid))
  }

  func testAnnotateCanvasPresetPayloadApproximatelyEqualsIncludesBlurredBackgroundEnabled() {
    let wallpaperURL = URL(fileURLWithPath: "/tmp/snapzy-wallpaper.png")
    let disabled = AnnotateCanvasPresetPayload(
      backgroundStyle: CodableBackgroundStyle(from: .wallpaper(wallpaperURL))!,
      isBlurredBackgroundEnabled: false,
      blurredBackgroundEffect: .soft,
      padding: 40,
      shadowIntensity: 0.3,
      cornerRadius: 12
    )
    let enabled = AnnotateCanvasPresetPayload(
      backgroundStyle: CodableBackgroundStyle(from: .wallpaper(wallpaperURL))!,
      isBlurredBackgroundEnabled: true,
      blurredBackgroundEffect: .soft,
      padding: 40,
      shadowIntensity: 0.3,
      cornerRadius: 12
    )

    XCTAssertFalse(disabled.approximatelyEquals(enabled))
  }

  func testAnnotateCanvasPresetPayloadApproximatelyEqualsIgnoresBlurredEffectForNonBlurredBackgrounds() {
    let soft = AnnotateCanvasPresetPayload(
      backgroundStyle: CodableBackgroundStyle(from: .gradient(.bluePurple))!,
      isBlurredBackgroundEnabled: false,
      blurredBackgroundEffect: .soft,
      padding: 40,
      shadowIntensity: 0.3,
      cornerRadius: 12
    )
    let vivid = AnnotateCanvasPresetPayload(
      backgroundStyle: CodableBackgroundStyle(from: .gradient(.bluePurple))!,
      isBlurredBackgroundEnabled: false,
      blurredBackgroundEffect: .vivid,
      padding: 40,
      shadowIntensity: 0.3,
      cornerRadius: 12
    )

    XCTAssertTrue(soft.approximatelyEquals(vivid))
  }

  func testAnnotateCanvasPresetPayloadApproximatelyEqualsIncludesAspectRatio() {
    let originalRatio = AnnotateCanvasPresetPayload(
      backgroundStyle: CodableBackgroundStyle(from: .gradient(.bluePurple))!,
      padding: 40,
      shadowIntensity: 0.3,
      cornerRadius: 12,
      aspectRatio: .auto
    )
    let fixedRatio = AnnotateCanvasPresetPayload(
      backgroundStyle: CodableBackgroundStyle(from: .gradient(.bluePurple))!,
      padding: 40,
      shadowIntensity: 0.3,
      cornerRadius: 12,
      aspectRatio: .ratio16x9
    )

    XCTAssertFalse(originalRatio.approximatelyEquals(fixedRatio))
  }

  func testAnnotateCanvasPresetPayloadApproximatelyEqualsIncludesAspectRatioOrientation() {
    let horizontalRatio = AnnotateCanvasPresetPayload(
      backgroundStyle: CodableBackgroundStyle(from: .gradient(.bluePurple))!,
      padding: 40,
      shadowIntensity: 0.3,
      cornerRadius: 12,
      aspectRatio: .ratio16x9,
      aspectRatioOrientation: .horizontal
    )
    let verticalRatio = AnnotateCanvasPresetPayload(
      backgroundStyle: CodableBackgroundStyle(from: .gradient(.bluePurple))!,
      padding: 40,
      shadowIntensity: 0.3,
      cornerRadius: 12,
      aspectRatio: .ratio16x9,
      aspectRatioOrientation: .vertical
    )

    XCTAssertFalse(horizontalRatio.approximatelyEquals(verticalRatio))
  }

  @MainActor
  func testAnnotateCanvasPresetStoreClearsInvalidDefaultPreset() {
    let (store, defaults) = makeCanvasPresetStore()
    let preset = AnnotateCanvasPreset(
      name: "Share",
      payload: AnnotateCanvasPresetPayload(
        backgroundStyle: CodableBackgroundStyle(from: .gradient(.bluePurple))!,
        padding: 40,
        shadowIntensity: 0.3,
        cornerRadius: 12
      )
    )

    store.savePresets([preset])
    store.saveDefaultPresetId(preset.id)
    XCTAssertEqual(store.loadDefaultPresetId(validating: [preset]), preset.id)

    store.savePresets([])

    XCTAssertNil(store.loadDefaultPresetId(validating: []))
    XCTAssertNil(defaults.string(forKey: PreferencesKeys.annotateDefaultCanvasPresetId))
  }

  @MainActor
  func testAnnotateCanvasPresetStoreClearsMalformedDefaultPresetId() {
    let (store, defaults) = makeCanvasPresetStore()
    defaults.set("not-a-uuid", forKey: PreferencesKeys.annotateDefaultCanvasPresetId)

    XCTAssertNil(store.loadDefaultPresetId(validating: []))
    XCTAssertNil(defaults.string(forKey: PreferencesKeys.annotateDefaultCanvasPresetId))
  }

  @MainActor
  func testAnnotateStateAppliesDefaultCanvasPresetToNewImageWithoutDirtyFlag() {
    let (store, _) = makeCanvasPresetStore()
    let preset = AnnotateCanvasPreset(
      name: "Default Share",
      payload: AnnotateCanvasPresetPayload(
        backgroundStyle: CodableBackgroundStyle(from: .gradient(.orangeRed))!,
        padding: 48,
        shadowIntensity: 0.35,
        cornerRadius: 16
      )
    )
    store.savePresets([preset])
    store.saveDefaultPresetId(preset.id)

    let state = AnnotateState(
      image: NSImage(size: NSSize(width: 20, height: 20)),
      url: URL(fileURLWithPath: "/tmp/snapzy-default-preset.png"),
      canvasPresetStore: store
    )
    Self.retainedAnnotateStates.append(state)

    XCTAssertEqual(state.defaultCanvasPresetId, preset.id)
    XCTAssertEqual(state.selectedCanvasPresetId, preset.id)
    XCTAssertEqual(state.backgroundStyle, .gradient(.orangeRed))
    XCTAssertEqual(state.padding, 48)
    XCTAssertEqual(state.shadowIntensity, 0.35)
    XCTAssertEqual(state.cornerRadius, 16)
    XCTAssertFalse(state.hasUnsavedChanges)
    XCTAssertTrue(state.isDefaultCanvasPresetAutoApplied)
    XCTAssertTrue(state.requiresRenderedOutputForSharing)

    state.applyCanvasPreset(preset)

    XCTAssertFalse(state.hasUnsavedChanges)
    XCTAssertTrue(state.isDefaultCanvasPresetAutoApplied)
    XCTAssertTrue(state.requiresRenderedOutputForSharing)
  }

  @MainActor
  func testAnnotateStateCanOptOutOfDefaultCanvasPresetApplication() {
    let (store, _) = makeCanvasPresetStore()
    let preset = AnnotateCanvasPreset(
      name: "Default Share",
      payload: AnnotateCanvasPresetPayload(
        backgroundStyle: CodableBackgroundStyle(from: .gradient(.orangeRed))!,
        padding: 48,
        shadowIntensity: 0.35,
        cornerRadius: 16
      )
    )
    store.savePresets([preset])
    store.saveDefaultPresetId(preset.id)

    let state = AnnotateState(
      image: NSImage(size: NSSize(width: 20, height: 20)),
      url: URL(fileURLWithPath: "/tmp/snapzy-default-preset.png"),
      canvasPresetStore: store,
      appliesDefaultCanvasPresetOnNewImages: false
    )
    Self.retainedAnnotateStates.append(state)

    XCTAssertEqual(state.defaultCanvasPresetId, preset.id)
    XCTAssertNil(state.selectedCanvasPresetId)
    XCTAssertEqual(state.backgroundStyle, .none)
    XCTAssertFalse(state.isDefaultCanvasPresetAutoApplied)
    XCTAssertFalse(state.requiresRenderedOutputForSharing)
  }

  func testCropAspectRatioNumericValues() {
    XCTAssertEqual(CropAspectRatio.free.ratio, 0)
    XCTAssertEqual(CropAspectRatio.square.ratio, 1)
    XCTAssertEqual(CropAspectRatio.ratio4x3.ratio, 4.0 / 3.0, accuracy: 0.0001)
    XCTAssertEqual(CropAspectRatio.ratio16x9.ratio, 16.0 / 9.0, accuracy: 0.0001)
    XCTAssertEqual(CropAspectRatio.ratio21x9.ratio, 21.0 / 9.0, accuracy: 0.0001)
  }

  func testAnnotationToolTypeDefaultShortcutsAreUniqueAndQuickPropertiesAreScoped() {
    let shortcuts = AnnotationToolType.allCases.map(\.defaultShortcut)
    XCTAssertEqual(Set(shortcuts).count, shortcuts.count)

    XCTAssertFalse(AnnotationToolType.selection.supportsQuickPropertiesBar)
    XCTAssertFalse(AnnotationToolType.crop.supportsQuickPropertiesBar)
    XCTAssertFalse(AnnotationToolType.mockup.supportsQuickPropertiesBar)
    XCTAssertTrue(AnnotationToolType.rectangle.supportsQuickPropertiesBar)
    XCTAssertTrue(AnnotationToolType.watermark.supportsQuickPropertiesBar)
    XCTAssertTrue(AnnotationToolType.filledRectangle.supportsQuickStrokeColor)
    XCTAssertFalse(AnnotationToolType.filledRectangle.supportsQuickFillColor)
    XCTAssertFalse(AnnotationToolType.rectangle.supportsQuickFillColor)
    XCTAssertTrue(AnnotationToolType.rectangle.supportsQuickCornerRadius)
    XCTAssertFalse(AnnotationToolType.oval.supportsQuickCornerRadius)
  }

  @MainActor
  func testFilledRectangleQuickColorUpdatesStrokeAndFill() throws {
    let state = makeAnnotateState()
    let annotation = AnnotationItem(
      type: .filledRectangle,
      bounds: CGRect(x: 0, y: 0, width: 80, height: 40),
      properties: AnnotationProperties(strokeColor: .red, fillColor: .green)
    )
    state.annotations = [annotation]
    state.setSelectedAnnotationIds([annotation.id])

    XCTAssertFalse(state.quickPropertiesSupportsFill)

    state.quickStrokeColorBinding.wrappedValue = .blue

    let updated = try XCTUnwrap(state.annotations.first)
    XCTAssertEqual(updated.properties.strokeColor, .blue)
    XCTAssertEqual(updated.properties.fillColor, .blue)
  }

  @MainActor
  func testFilledRectangleDefaultColorAppliesToStrokeAndFill() {
    let state = makeAnnotateState()
    state.activateTool(.filledRectangle)

    XCTAssertFalse(state.quickPropertiesSupportsFill)

    state.quickStrokeColorBinding.wrappedValue = .purple

    let properties = state.annotationCreationProperties(for: .filledRectangle)
    XCTAssertEqual(properties.strokeColor, .purple)
    XCTAssertEqual(properties.fillColor, .purple)
  }

  @MainActor
  func testPrimaryAnnotationColorAppliesAcrossToolDefaults() {
    let state = makeAnnotateState()
    state.activateTool(.rectangle)

    state.quickStrokeColorBinding.wrappedValue = .blue

    assertColorsMatch(state.annotationCreationProperties(for: .rectangle).strokeColor, .blue)
    assertColorsMatch(state.annotationCreationProperties(for: .arrow).strokeColor, .blue)
    assertColorsMatch(state.annotationCreationProperties(for: .text).strokeColor, .blue)
    assertColorsMatch(state.annotationCreationProperties(for: .filledRectangle).strokeColor, .blue)
    assertColorsMatch(state.annotationCreationProperties(for: .filledRectangle).fillColor, .blue)

    state.activateTool(.arrow)
    assertColorsMatch(state.quickStrokeColorBinding.wrappedValue, .blue)
  }

  @MainActor
  func testPrimaryAnnotationColorPersistsAcrossAnnotateStateInstances() {
    let defaults = UserDefaultsFactory.make()
    let firstState = makeAnnotateState(defaults: defaults)
    firstState.activateTool(.arrow)

    firstState.quickStrokeColorBinding.wrappedValue = .purple

    let reloadedState = makeAnnotateState(defaults: defaults)
    reloadedState.activateTool(.rectangle)

    assertColorsMatch(reloadedState.quickStrokeColorBinding.wrappedValue, .purple)
    assertColorsMatch(reloadedState.annotationCreationProperties(for: .filledRectangle).strokeColor, .purple)
    assertColorsMatch(reloadedState.annotationCreationProperties(for: .filledRectangle).fillColor, .purple)
  }

  @MainActor
  func testSelectedItemPrimaryColorAlsoUpdatesFutureToolDefaults() throws {
    let state = makeAnnotateState()
    let annotation = AnnotationItem(
      type: .rectangle,
      bounds: CGRect(x: 0, y: 0, width: 80, height: 40),
      properties: AnnotationProperties(strokeColor: .red, fillColor: .clear)
    )
    state.annotations = [annotation]
    state.setSelectedAnnotationIds([annotation.id])

    state.quickStrokeColorBinding.wrappedValue = .green

    let updated = try XCTUnwrap(state.annotations.first)
    assertColorsMatch(updated.properties.strokeColor, .green)
    assertColorsMatch(state.annotationCreationProperties(for: .line).strokeColor, .green)
    assertColorsMatch(state.annotationCreationProperties(for: .filledRectangle).fillColor, .green)
  }

  @MainActor
  func testStrokeWidthDefaultAppliesAcrossStrokeWidthTools() {
    let state = makeAnnotateState(defaults: UserDefaultsFactory.make())
    state.activateTool(.rectangle)

    state.quickStrokeWidthBinding.wrappedValue = 9

    XCTAssertEqual(state.annotationCreationProperties(for: .rectangle).strokeWidth, 9)
    XCTAssertEqual(state.annotationCreationProperties(for: .filledRectangle).strokeWidth, 9)
    XCTAssertEqual(state.annotationCreationProperties(for: .arrow).strokeWidth, 9)
    XCTAssertEqual(state.annotationCreationProperties(for: .blur).strokeWidth, 9)
    XCTAssertEqual(state.annotationCreationProperties(for: .pencil).strokeWidth, 9)

    state.activateTool(.arrow)
    XCTAssertEqual(state.quickStrokeWidthBinding.wrappedValue, 9)
  }

  @MainActor
  func testCornerRadiusDefaultAppliesAcrossRectangleTools() {
    let state = makeAnnotateState(defaults: UserDefaultsFactory.make())
    state.activateTool(.rectangle)

    state.quickCornerRadiusBinding.wrappedValue = 12

    XCTAssertEqual(state.annotationCreationProperties(for: .rectangle).cornerRadius, 12)
    XCTAssertEqual(state.annotationCreationProperties(for: .filledRectangle).cornerRadius, 12)

    state.activateTool(.filledRectangle)
    XCTAssertEqual(state.quickCornerRadiusBinding.wrappedValue, 12)
  }

  @MainActor
  func testLineStyleDefaultAppliesAcrossLineStyleTools() {
    let state = makeAnnotateState(defaults: UserDefaultsFactory.make())
    state.activateTool(.rectangle)

    state.quickLineStyleBinding.wrappedValue = .dashed

    XCTAssertEqual(state.annotationCreationProperties(for: .rectangle).lineStyle, .dashed)
    XCTAssertEqual(state.annotationCreationProperties(for: .filledRectangle).lineStyle, .dashed)
    XCTAssertEqual(state.annotationCreationProperties(for: .oval).lineStyle, .dashed)
    XCTAssertEqual(state.annotationCreationProperties(for: .line).lineStyle, .dashed)
    XCTAssertEqual(state.annotationCreationProperties(for: .arrow).lineStyle, .dashed)
    // Freehand tools are not stroked geometry and stay solid.
    XCTAssertEqual(state.annotationCreationProperties(for: .pencil).lineStyle, .solid)

    state.activateTool(.line)
    XCTAssertEqual(state.quickLineStyleBinding.wrappedValue, .dashed)
  }

  @MainActor
  func testLineStyleBindingAppliesToSelectedShapeWithUndo() throws {
    let state = makeAnnotateState(defaults: UserDefaultsFactory.make())
    let annotation = AnnotationItem(
      type: .rectangle,
      bounds: CGRect(x: 0, y: 0, width: 80, height: 40),
      properties: AnnotationProperties()
    )
    state.annotations = [annotation]
    state.setSelectedAnnotationIds([annotation.id])

    state.quickLineStyleBinding.wrappedValue = .dotted

    XCTAssertEqual(try XCTUnwrap(state.annotations.first).properties.lineStyle, .dotted)
    XCTAssertTrue(state.canUndo)

    state.undo()

    XCTAssertEqual(try XCTUnwrap(state.annotations.first).properties.lineStyle, .solid)
  }

  @MainActor
  func testLineStyleControlHiddenForNonClassicArrowTool() {
    let state = makeAnnotateState(defaults: UserDefaultsFactory.make())
    state.activateTool(.rectangle)
    XCTAssertTrue(state.quickPropertiesSupportsLineStyle)

    state.activateTool(.arrow)
    state.setActiveArrowType(.tapered)
    XCTAssertFalse(state.quickPropertiesSupportsLineStyle)

    state.setActiveArrowType(.classic)
    XCTAssertTrue(state.quickPropertiesSupportsLineStyle)
  }

  @MainActor
  func testFontSizeDefaultAppliesAcrossTextAndWatermarkTools() {
    let state = makeAnnotateState(defaults: UserDefaultsFactory.make())
    state.activateTool(.text)

    state.quickTextFontSizeBinding.wrappedValue = 30

    XCTAssertEqual(state.annotationCreationProperties(for: .text).fontSize, 30)
    XCTAssertEqual(state.annotationCreationProperties(for: .watermark).fontSize, 30)

    state.activateTool(.watermark)
    XCTAssertEqual(state.quickTextFontSizeBinding.wrappedValue, 30)
  }

  @MainActor
  func testSelectedItemNumericControlsDoNotUpdateFutureToolDefaults() throws {
    let state = makeAnnotateState(defaults: UserDefaultsFactory.make())
    let annotation = AnnotationItem(
      type: .rectangle,
      bounds: CGRect(x: 0, y: 0, width: 80, height: 40),
      properties: AnnotationProperties(strokeWidth: 3)
    )
    state.annotations = [annotation]
    state.setSelectedAnnotationIds([annotation.id])

    state.quickStrokeWidthBinding.wrappedValue = 12

    let updated = try XCTUnwrap(state.annotations.first)
    XCTAssertEqual(updated.properties.strokeWidth, 12)
    XCTAssertEqual(state.annotationCreationProperties(for: .arrow).strokeWidth, 3)
    XCTAssertEqual(state.annotationCreationProperties(for: .rectangle).strokeWidth, 3)
  }

  @MainActor
  func testQuickPropertiesSliderGestureRecordsSingleUndoCheckpoint() throws {
    let state = makeAnnotateState(defaults: UserDefaultsFactory.make())
    let annotation = AnnotationItem(
      type: .blur(.pixelated),
      bounds: CGRect(x: 0, y: 0, width: 120, height: 80),
      properties: AnnotationProperties(strokeWidth: 3)
    )
    state.annotations = [annotation]
    state.setSelectedAnnotationIds([annotation.id])

    state.setQuickPropertiesControlEditing(true)
    state.quickStrokeWidthBinding.wrappedValue = 8
    state.quickStrokeWidthBinding.wrappedValue = 12
    state.setQuickPropertiesControlEditing(false)

    XCTAssertEqual(try XCTUnwrap(state.annotations.first).properties.strokeWidth, 12)

    state.undo()

    XCTAssertEqual(try XCTUnwrap(state.annotations.first).properties.strokeWidth, 3)
    XCTAssertFalse(state.canUndo)
  }

  @MainActor
  func testPropertySliderGestureRecordsSingleUndoCheckpoint() throws {
    let state = makeAnnotateState()
    let annotation = AnnotationItem(
      type: .text("Sized text"),
      bounds: CGRect(x: 20, y: 20, width: 180, height: 32),
      properties: AnnotationProperties(fontSize: 18)
    )
    state.annotations = [annotation]
    state.selectedAnnotationId = annotation.id

    state.setPropertySliderGestureEditing(true)
    state.updateAnnotationProperties(id: annotation.id, fontSize: 24, recordsUndo: true)
    state.updateAnnotationProperties(id: annotation.id, fontSize: 36, recordsUndo: true)
    state.updateAnnotationProperties(id: annotation.id, fontSize: 48, recordsUndo: true)
    state.setPropertySliderGestureEditing(false)

    XCTAssertEqual(try XCTUnwrap(state.annotations.first).properties.fontSize, 48)

    state.undo()

    XCTAssertEqual(try XCTUnwrap(state.annotations.first).properties.fontSize, 18)
    XCTAssertFalse(state.canUndo)
  }

  @MainActor
  func testPropertySliderGestureWithoutChangeRecordsNoUndo() throws {
    let state = makeAnnotateState()
    let annotation = AnnotationItem(
      type: .text("Sized text"),
      bounds: CGRect(x: 20, y: 20, width: 180, height: 32),
      properties: AnnotationProperties(fontSize: 18)
    )
    state.annotations = [annotation]
    state.selectedAnnotationId = annotation.id

    state.setPropertySliderGestureEditing(true)
    state.setPropertySliderGestureEditing(false)

    XCTAssertFalse(state.canUndo)
  }

  @MainActor
  func testUndoStackIsCappedDuringRapidPropertyEdits() throws {
    let state = makeAnnotateState()
    let annotation = AnnotationItem(
      type: .text("Sized text"),
      bounds: CGRect(x: 20, y: 20, width: 180, height: 32),
      properties: AnnotationProperties(fontSize: 12)
    )
    state.annotations = [annotation]
    state.selectedAnnotationId = annotation.id

    // 60 individual (non-gesture) property edits push 60 undo checkpoints.
    for size in 13 ... 72 {
      state.updateAnnotationProperties(id: annotation.id, fontSize: CGFloat(size), recordsUndo: true)
    }

    var undoCount = 0
    while state.canUndo {
      state.undo()
      undoCount += 1
    }
    XCTAssertEqual(undoCount, 50)
    XCTAssertEqual(try XCTUnwrap(state.annotations.first).properties.fontSize, 22)
  }

  @MainActor
  func testSharedParameterDefaultsPersistAcrossAnnotateStateInstances() {
    let defaults = UserDefaultsFactory.make()
    let firstState = makeAnnotateState(defaults: defaults)

    firstState.activateTool(.rectangle)
    firstState.quickStrokeWidthBinding.wrappedValue = 11
    firstState.quickCornerRadiusBinding.wrappedValue = 7
    firstState.activateTool(.text)
    firstState.quickTextFontSizeBinding.wrappedValue = 32
    firstState.activateTool(.watermark)
    firstState.quickWatermarkOpacityBinding.wrappedValue = 0.4
    firstState.quickWatermarkRotationBinding.wrappedValue = -12

    let reloadedState = makeAnnotateState(defaults: defaults)

    XCTAssertEqual(reloadedState.annotationCreationProperties(for: .line).strokeWidth, 11)
    XCTAssertEqual(reloadedState.annotationCreationProperties(for: .blur).strokeWidth, 11)
    XCTAssertEqual(reloadedState.annotationCreationProperties(for: .filledRectangle).cornerRadius, 7)
    XCTAssertEqual(reloadedState.annotationCreationProperties(for: .text).fontSize, 32)
    XCTAssertEqual(reloadedState.annotationCreationProperties(for: .watermark).fontSize, 32)
    XCTAssertEqual(reloadedState.annotationCreationProperties(for: .watermark).opacity, 0.4)
    XCTAssertEqual(reloadedState.annotationCreationProperties(for: .watermark).rotationDegrees, -12)
  }

  @MainActor
  func testArrowPreferencesPersistAcrossAnnotateStateInstances() {
    let defaults = UserDefaultsFactory.make()
    let firstState = makeAnnotateState(defaults: defaults)

    firstState.activateTool(.arrow)
    firstState.quickArrowStyleBinding.wrappedValue = .curvedRight
    firstState.quickArrowTypeBinding.wrappedValue = .outlined
    firstState.quickArrowBendDirectionBinding.wrappedValue = .alternate

    let reloadedState = makeAnnotateState(defaults: defaults)

    XCTAssertEqual(reloadedState.arrowStyle, .curvedRight)
    XCTAssertEqual(reloadedState.arrowType, .outlined)
    XCTAssertEqual(reloadedState.arrowBendDirection, .alternate)
  }

  @MainActor
  func testQuickPropertiesSyncOffKeepsShapeDefaultsIndependent() {
    let defaults = UserDefaultsFactory.make()
    defaults.set(false, forKey: PreferencesKeys.annotateQuickPropertiesSyncEnabled)
    let state = makeAnnotateState(defaults: defaults)

    state.activateTool(.rectangle)
    state.quickStrokeColorBinding.wrappedValue = .blue
    state.quickStrokeWidthBinding.wrappedValue = 9
    state.quickCornerRadiusBinding.wrappedValue = 12

    state.activateTool(.arrow)
    state.quickStrokeColorBinding.wrappedValue = .green
    state.quickStrokeWidthBinding.wrappedValue = 5

    XCTAssertEqual(state.annotationCreationProperties(for: .rectangle).strokeWidth, 9)
    XCTAssertEqual(state.annotationCreationProperties(for: .rectangle).cornerRadius, 12)
    assertColorsMatch(state.annotationCreationProperties(for: .rectangle).strokeColor, .blue)

    XCTAssertEqual(state.annotationCreationProperties(for: .arrow).strokeWidth, 5)
    XCTAssertEqual(state.annotationCreationProperties(for: .arrow).cornerRadius, 0)
    assertColorsMatch(state.annotationCreationProperties(for: .arrow).strokeColor, .green)

    XCTAssertEqual(state.annotationCreationProperties(for: .filledRectangle).strokeWidth, 3)
    XCTAssertEqual(state.annotationCreationProperties(for: .filledRectangle).cornerRadius, 0)
    assertColorsMatch(state.annotationCreationProperties(for: .filledRectangle).strokeColor, .red)
  }

  @MainActor
  func testQuickPropertiesSyncOffKeepsTextAndWatermarkFontDefaultsIndependent() {
    let defaults = UserDefaultsFactory.make()
    defaults.set(false, forKey: PreferencesKeys.annotateQuickPropertiesSyncEnabled)
    let state = makeAnnotateState(defaults: defaults)

    state.activateTool(.text)
    state.quickTextFontSizeBinding.wrappedValue = 30

    XCTAssertEqual(state.annotationCreationProperties(for: .text).fontSize, 30)
    XCTAssertEqual(state.annotationCreationProperties(for: .watermark).fontSize, 36)

    state.activateTool(.watermark)
    state.quickTextFontSizeBinding.wrappedValue = 42

    XCTAssertEqual(state.annotationCreationProperties(for: .text).fontSize, 30)
    XCTAssertEqual(state.annotationCreationProperties(for: .watermark).fontSize, 42)
  }

  @MainActor
  func testQuickPropertiesSyncOffKeepsSelectedItemPrimaryColorLocal() throws {
    let defaults = UserDefaultsFactory.make()
    defaults.set(false, forKey: PreferencesKeys.annotateQuickPropertiesSyncEnabled)
    let state = makeAnnotateState(defaults: defaults)
    let annotation = AnnotationItem(
      type: .rectangle,
      bounds: CGRect(x: 0, y: 0, width: 80, height: 40),
      properties: AnnotationProperties(strokeColor: .red, fillColor: .clear)
    )
    state.annotations = [annotation]
    state.setSelectedAnnotationIds([annotation.id])

    state.quickStrokeColorBinding.wrappedValue = .green

    let updated = try XCTUnwrap(state.annotations.first)
    assertColorsMatch(updated.properties.strokeColor, .green)
    assertColorsMatch(state.annotationCreationProperties(for: .line).strokeColor, .red)
    assertColorsMatch(state.annotationCreationProperties(for: .rectangle).strokeColor, .red)
  }

  @MainActor
  func testQuickPropertiesSyncOffPersistsPerToolDefaultsAcrossStateInstances() {
    let defaults = UserDefaultsFactory.make()
    defaults.set(false, forKey: PreferencesKeys.annotateQuickPropertiesSyncEnabled)
    let firstState = makeAnnotateState(defaults: defaults)

    firstState.activateTool(.rectangle)
    firstState.quickStrokeColorBinding.wrappedValue = .blue
    firstState.quickStrokeWidthBinding.wrappedValue = 9
    firstState.quickCornerRadiusBinding.wrappedValue = 12

    firstState.activateTool(.arrow)
    firstState.quickStrokeColorBinding.wrappedValue = .green
    firstState.quickStrokeWidthBinding.wrappedValue = 5

    firstState.activateTool(.text)
    firstState.quickTextFontSizeBinding.wrappedValue = 30

    let reloadedState = makeAnnotateState(defaults: defaults)

    XCTAssertEqual(reloadedState.annotationCreationProperties(for: .rectangle).strokeWidth, 9)
    XCTAssertEqual(reloadedState.annotationCreationProperties(for: .rectangle).cornerRadius, 12)
    assertColorsMatch(reloadedState.annotationCreationProperties(for: .rectangle).strokeColor, .blue)

    XCTAssertEqual(reloadedState.annotationCreationProperties(for: .arrow).strokeWidth, 5)
    assertColorsMatch(reloadedState.annotationCreationProperties(for: .arrow).strokeColor, .green)

    XCTAssertEqual(reloadedState.annotationCreationProperties(for: .text).fontSize, 30)
    XCTAssertEqual(reloadedState.annotationCreationProperties(for: .watermark).fontSize, 36)
  }

  @MainActor
  func testQuickPropertiesSyncOffKeepsExistingSharedDefaultsAsBaseline() {
    let defaults = UserDefaultsFactory.make()
    let sharedState = makeAnnotateState(defaults: defaults)
    sharedState.activateTool(.rectangle)
    sharedState.quickStrokeColorBinding.wrappedValue = .blue
    sharedState.quickStrokeWidthBinding.wrappedValue = 9

    defaults.set(false, forKey: PreferencesKeys.annotateQuickPropertiesSyncEnabled)
    let independentState = makeAnnotateState(defaults: defaults)

    XCTAssertEqual(independentState.annotationCreationProperties(for: .rectangle).strokeWidth, 9)
    XCTAssertEqual(independentState.annotationCreationProperties(for: .arrow).strokeWidth, 9)
    assertColorsMatch(independentState.annotationCreationProperties(for: .rectangle).strokeColor, .blue)
    assertColorsMatch(independentState.annotationCreationProperties(for: .arrow).strokeColor, .blue)

    independentState.activateTool(.arrow)
    independentState.quickStrokeColorBinding.wrappedValue = .green
    independentState.quickStrokeWidthBinding.wrappedValue = 5

    XCTAssertEqual(independentState.annotationCreationProperties(for: .rectangle).strokeWidth, 9)
    XCTAssertEqual(independentState.annotationCreationProperties(for: .arrow).strokeWidth, 5)
    assertColorsMatch(independentState.annotationCreationProperties(for: .rectangle).strokeColor, .blue)
    assertColorsMatch(independentState.annotationCreationProperties(for: .arrow).strokeColor, .green)
  }

  @MainActor
  func testQuickPropertiesSyncOnOverridesPersistedIndependentDefaults() {
    let defaults = UserDefaultsFactory.make()
    let sharedState = makeAnnotateState(defaults: defaults)
    sharedState.activateTool(.rectangle)
    sharedState.quickStrokeColorBinding.wrappedValue = .blue
    sharedState.quickStrokeWidthBinding.wrappedValue = 9
    sharedState.quickCornerRadiusBinding.wrappedValue = 12
    sharedState.activateTool(.watermark)
    sharedState.quickWatermarkOpacityBinding.wrappedValue = 0.4
    sharedState.quickWatermarkRotationBinding.wrappedValue = -12

    defaults.set(false, forKey: PreferencesKeys.annotateQuickPropertiesSyncEnabled)
    let independentState = makeAnnotateState(defaults: defaults)
    independentState.activateTool(.arrow)
    independentState.quickStrokeColorBinding.wrappedValue = .green
    independentState.quickStrokeWidthBinding.wrappedValue = 5
    independentState.activateTool(.filledRectangle)
    independentState.quickCornerRadiusBinding.wrappedValue = 4
    independentState.activateTool(.watermark)
    independentState.quickWatermarkOpacityBinding.wrappedValue = 0.55
    independentState.quickWatermarkRotationBinding.wrappedValue = -3

    defaults.set(true, forKey: PreferencesKeys.annotateQuickPropertiesSyncEnabled)
    let syncedState = makeAnnotateState(defaults: defaults)

    XCTAssertEqual(syncedState.annotationCreationProperties(for: .rectangle).strokeWidth, 9)
    XCTAssertEqual(syncedState.annotationCreationProperties(for: .arrow).strokeWidth, 9)
    XCTAssertEqual(syncedState.annotationCreationProperties(for: .rectangle).cornerRadius, 12)
    XCTAssertEqual(syncedState.annotationCreationProperties(for: .filledRectangle).cornerRadius, 12)
    XCTAssertEqual(syncedState.annotationCreationProperties(for: .watermark).opacity, 0.4)
    XCTAssertEqual(syncedState.annotationCreationProperties(for: .watermark).rotationDegrees, -12)
    assertColorsMatch(syncedState.annotationCreationProperties(for: .rectangle).strokeColor, .blue)
    assertColorsMatch(syncedState.annotationCreationProperties(for: .arrow).strokeColor, .blue)
  }

  func testMockupPresetCatalogContainsUniqueBuiltInPresets() {
    let presets = MockupPreset.allPresets

    XCTAssertEqual(presets.count, 8)
    XCTAssertEqual(Set(presets.map(\.id)).count, presets.count)
    XCTAssertEqual(DefaultPresets.all, presets)
    XCTAssertEqual(DefaultPresets.preset(named: "Hero Shot"), .heroShot)
    XCTAssertNil(DefaultPresets.preset(named: "Missing"))
  }

  private func makeContext(
    properties: AnnotationProperties = AnnotationProperties(),
    arrowStyle: ArrowStyle = .straight,
    arrowBendDirection: ArrowBendDirection = .primary,
    blurType: BlurType = .pixelated,
    counterValue: Int = 1,
    watermarkText: String = "Snapzy",
    bounds: CGRect = CGRect(x: 0, y: 0, width: 400, height: 300)
  ) -> AnnotationFactory.CreationContext {
    AnnotationFactory.CreationContext(
      properties: properties,
      arrowStyle: arrowStyle,
      arrowBendDirection: arrowBendDirection,
      blurType: blurType,
      counterValue: counterValue,
      watermarkText: watermarkText,
      activeAnnotationBounds: bounds
    )
  }

  private func makeMouseEvent(
    type: NSEvent.EventType,
    location: CGPoint,
    modifierFlags: NSEvent.ModifierFlags = [],
    windowNumber: Int = 0,
    clickCount: Int = 1
  ) -> NSEvent {
    NSEvent.mouseEvent(
      with: type,
      location: location,
      modifierFlags: modifierFlags,
      timestamp: 0,
      windowNumber: windowNumber,
      context: nil,
      eventNumber: 0,
      clickCount: clickCount,
      pressure: 1
    )!
  }

  private func makeFlagsChangedEvent(
    modifierFlags: NSEvent.ModifierFlags,
    windowNumber: Int = 0
  ) -> NSEvent {
    NSEvent.keyEvent(
      with: .flagsChanged,
      location: .zero,
      modifierFlags: modifierFlags,
      timestamp: 0,
      windowNumber: windowNumber,
      context: nil,
      characters: "",
      charactersIgnoringModifiers: "",
      isARepeat: false,
      keyCode: 56
    )!
  }

  @MainActor
  private func makeWindowHostingCanvas(_ canvas: DrawingCanvasNSView) -> NSWindow {
    let window = NSWindow(
      contentRect: CGRect(x: 0, y: 0, width: 400, height: 300),
      styleMask: .borderless,
      backing: .buffered,
      defer: false
    )
    window.contentView = canvas
    return window
  }

  private func makeRetinaPixelPatternImage(
    pixelWidth: Int,
    pixelHeight: Int,
    scale: CGFloat
  ) throws -> NSImage {
    var pixels = [UInt8](repeating: 0, count: pixelWidth * pixelHeight * 4)
    for y in 0..<pixelHeight {
      for x in 0..<pixelWidth {
        let index = rgbaIndex(x: x, y: y, width: pixelWidth)
        let whiteStripe = x.isMultiple(of: 2)
        let topBand = y < pixelHeight / 2
        pixels[index] = whiteStripe ? 255 : 0
        pixels[index + 1] = topBand ? 48 : 208
        pixels[index + 2] = topBand ? 32 : 192
        pixels[index + 3] = 255
      }
    }

    let provider = try XCTUnwrap(CGDataProvider(data: Data(pixels) as CFData))
    let cgImage = try XCTUnwrap(CGImage(
      width: pixelWidth,
      height: pixelHeight,
      bitsPerComponent: 8,
      bitsPerPixel: 32,
      bytesPerRow: pixelWidth * 4,
      space: CGColorSpaceCreateDeviceRGB(),
      bitmapInfo: rgbaBitmapInfo,
      provider: provider,
      decode: nil,
      shouldInterpolate: false,
      intent: .defaultIntent
    ))

    return NSImage(
      cgImage: cgImage,
      size: CGSize(width: CGFloat(pixelWidth) / scale, height: CGFloat(pixelHeight) / scale)
    )
  }

  private func rgbaBytes(from image: CGImage) throws -> [UInt8] {
    var bytes = [UInt8](repeating: 0, count: image.width * image.height * 4)
    try bytes.withUnsafeMutableBytes { buffer in
      let context = try XCTUnwrap(CGContext(
        data: buffer.baseAddress,
        width: image.width,
        height: image.height,
        bitsPerComponent: 8,
        bytesPerRow: image.width * 4,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: rgbaBitmapInfo.rawValue
      ))
      context.interpolationQuality = .none
      context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
    }
    return bytes
  }

  private func assertColorsMatch(
    _ lhs: Color,
    _ rhs: Color,
    file: StaticString = #filePath,
    line: UInt = #line
  ) {
    XCTAssertEqual(RGBAColor(color: lhs), RGBAColor(color: rhs), file: file, line: line)
  }

  private var rgbaBitmapInfo: CGBitmapInfo {
    CGBitmapInfo.byteOrder32Big.union(CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue))
  }

  private func rgbaIndex(x: Int, y: Int, width: Int) -> Int {
    (y * width + x) * 4
  }

  func testSpotlightSupportsRectangleStyleProperties() {
    XCTAssertTrue(AnnotationToolType.spotlight.supportsQuickStrokeColor)
    XCTAssertTrue(AnnotationToolType.spotlight.supportsQuickStrokeWidth)
    XCTAssertTrue(AnnotationToolType.spotlight.supportsQuickLineStyle)
    XCTAssertTrue(AnnotationType.spotlight.supportsQuickStrokeColor)
    XCTAssertTrue(AnnotationType.spotlight.supportsQuickStrokeWidth)
    XCTAssertTrue(AnnotationType.spotlight.supportsQuickLineStyle)
  }

  func testSpotlightCompositorDrawsConfiguredBorder() throws {
    let width = 100
    let height = 100
    var bytes = [UInt8](repeating: 0, count: width * height * 4)

    try bytes.withUnsafeMutableBytes { buffer in
      let context = try XCTUnwrap(CGContext(
        data: buffer.baseAddress,
        width: width,
        height: height,
        bitsPerComponent: 8,
        bytesPerRow: width * 4,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: rgbaBitmapInfo.rawValue
      ))
      context.setFillColor(NSColor.white.cgColor)
      context.fill(CGRect(x: 0, y: 0, width: width, height: height))

      SpotlightCompositor.drawOverlay(
        regions: [
          SpotlightRegion(
            rect: CGRect(x: 20, y: 20, width: 60, height: 60),
            cornerRadius: 0,
            opacity: 0.5,
            strokeColor: NSColor.red.cgColor,
            strokeWidth: 4,
            lineStyle: .solid
          ),
        ],
        previewRegion: nil,
        canvasRect: CGRect(x: 0, y: 0, width: width, height: height),
        in: context
      )
    }

    let borderIndex = rgbaIndex(x: 20, y: 50, width: width)
    XCTAssertGreaterThan(bytes[borderIndex], 200)
    XCTAssertLessThan(bytes[borderIndex + 1], 100)
    XCTAssertLessThan(bytes[borderIndex + 2], 100)
  }

  func testSpotlightCompositorSkipsTransparentBorder() throws {
    let width = 100
    let height = 100
    var bytes = [UInt8](repeating: 0, count: width * height * 4)

    try bytes.withUnsafeMutableBytes { buffer in
      let context = try XCTUnwrap(CGContext(
        data: buffer.baseAddress,
        width: width,
        height: height,
        bitsPerComponent: 8,
        bytesPerRow: width * 4,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: rgbaBitmapInfo.rawValue
      ))
      context.setFillColor(NSColor.white.cgColor)
      context.fill(CGRect(x: 0, y: 0, width: width, height: height))

      SpotlightCompositor.drawOverlay(
        regions: [
          SpotlightRegion(
            rect: CGRect(x: 20, y: 20, width: 60, height: 60),
            cornerRadius: 0,
            opacity: 0.5,
            strokeColor: NSColor.clear.cgColor,
            strokeWidth: 4,
            lineStyle: .solid
          ),
        ],
        previewRegion: nil,
        canvasRect: CGRect(x: 0, y: 0, width: width, height: height),
        in: context
      )
    }

    let borderIndex = rgbaIndex(x: 20, y: 50, width: width)
    XCTAssertEqual(bytes[borderIndex], bytes[borderIndex + 1])
    XCTAssertEqual(bytes[borderIndex + 1], bytes[borderIndex + 2])
  }

  @MainActor
  func testSpotlightAnnotationCreation() {
    let defaults = UserDefaultsFactory.make()
    let state = makeAnnotateState(defaults: defaults)
    let start = CGPoint(x: 10, y: 10)
    let end = CGPoint(x: 100, y: 100)
    let item = AnnotationFactory.createAnnotation(
      tool: .spotlight,
      from: start,
      to: end,
      path: [],
      state: state
    )
    XCTAssertNotNil(item)
    XCTAssertEqual(item?.type, .spotlight)
    XCTAssertEqual(item?.bounds, CGRect(x: 10, y: 10, width: 90, height: 90))
    XCTAssertEqual(item?.properties.spotlightOpacity, 0.5)
    XCTAssertEqual(item?.properties.cornerRadius, 14)
    XCTAssertTrue(AnnotateColorPaletteStore.isClear(item?.properties.strokeColor ?? .red))
  }

  @MainActor
  func testSpotlightQuickPropertiesApplyToNewAnnotations() throws {
    let state = makeAnnotateState(defaults: UserDefaultsFactory.make())
    state.selectedTool = .spotlight

    XCTAssertTrue(state.quickPropertiesSupportsStrokeColor)
    XCTAssertTrue(state.quickPropertiesSupportsStrokeWidth)
    XCTAssertTrue(state.quickPropertiesSupportsLineStyle)
    XCTAssertTrue(AnnotateColorPaletteStore.isClear(state.quickStrokeColorBinding.wrappedValue))

    state.selectedTool = .rectangle
    state.quickStrokeColorBinding.wrappedValue = .green
    state.selectedTool = .spotlight
    XCTAssertTrue(AnnotateColorPaletteStore.isClear(state.quickStrokeColorBinding.wrappedValue))

    state.quickStrokeColorBinding.wrappedValue = .blue
    state.quickStrokeWidthBinding.wrappedValue = 8
    state.quickLineStyleBinding.wrappedValue = .dashed

    let properties = state.annotationCreationProperties(for: .spotlight)
    assertColorsMatch(properties.strokeColor, .blue)
    XCTAssertEqual(properties.strokeWidth, 8)
    XCTAssertEqual(properties.lineStyle, .dashed)

    let item = try XCTUnwrap(AnnotationFactory.createAnnotation(
      tool: .spotlight,
      from: CGPoint(x: 10, y: 10),
      to: CGPoint(x: 100, y: 100),
      path: [],
      state: state
    ))
    assertColorsMatch(item.properties.strokeColor, .blue)
    XCTAssertEqual(item.properties.strokeWidth, 8)
    XCTAssertEqual(item.properties.lineStyle, .dashed)

    state.quickStrokeColorBinding.wrappedValue = .clear
    XCTAssertTrue(AnnotateColorPaletteStore.isClear(state.annotationCreationProperties(for: .spotlight).strokeColor))

    state.selectedTool = .rectangle
    assertColorsMatch(state.annotationCreationProperties(for: .rectangle).strokeColor, .blue)
  }

  @MainActor
  func testSpotlightAnnotationCreationDegenerateDrag() {
    let defaults = UserDefaultsFactory.make()
    let state = makeAnnotateState(defaults: defaults)
    let start = CGPoint(x: 10, y: 10)
    let end = CGPoint(x: 15, y: 15) // less than 8px drag
    let item = AnnotationFactory.createAnnotation(
      tool: .spotlight,
      from: start,
      to: end,
      path: [],
      state: state
    )
    XCTAssertNil(item)
  }

  @MainActor
  func testSpotlightCornerRadiusIsolation() {
    let defaults = UserDefaultsFactory.make()
    let state = makeAnnotateState(defaults: defaults)
    
    // Set rectangle corner radius default to 0
    state.selectedTool = .rectangle
    state.quickCornerRadiusBinding.wrappedValue = 0
    
    // Creating a spotlight annotation should still default to 14 corner radius
    let start = CGPoint(x: 10, y: 10)
    let end = CGPoint(x: 100, y: 100)
    let item = AnnotationFactory.createAnnotation(
      tool: .spotlight,
      from: start,
      to: end,
      path: [],
      state: state
    )
    XCTAssertEqual(item?.properties.cornerRadius, 14)
  }

  @MainActor
  func testSpotlightOpacityStoredPerItem() throws {
    // Verifies the opacity-source fix: per-item spotlightOpacity is what gets persisted
    // and read by the compositor, not the global state.spotlightOpacity.
    let defaults = UserDefaultsFactory.make()
    let state = makeAnnotateState(defaults: defaults)

    // Change global opacity before creating the item
    state.spotlightOpacity = 0.8

    let item = AnnotationFactory.createAnnotation(
      tool: .spotlight,
      from: CGPoint(x: 0, y: 0),
      to: CGPoint(x: 100, y: 100),
      path: [],
      state: state
    )
    let unwrapped = try XCTUnwrap(item)
    // Item must carry the opacity at creation time, not the default 0.5
    XCTAssertEqual(unwrapped.properties.spotlightOpacity, 0.8, accuracy: 0.001)
  }

  @MainActor
  func testSpotlightOpacityClamp() {
    XCTAssertEqual(AnnotationProperties.clampedSpotlightOpacity(0.0), 0.1, accuracy: 0.001)
    XCTAssertEqual(AnnotationProperties.clampedSpotlightOpacity(1.0), 0.9, accuracy: 0.001)
    XCTAssertEqual(AnnotationProperties.clampedSpotlightOpacity(0.5), 0.5, accuracy: 0.001)
  }

  @MainActor
  func testSpotlightRegionCarriesOpacity() {
    // SpotlightRegion must carry opacity so the compositor can source it per-item.
    let region = SpotlightRegion(rect: CGRect(x: 0, y: 0, width: 100, height: 100), cornerRadius: 14, opacity: 0.75)
    XCTAssertEqual(region.opacity, 0.75, accuracy: 0.001)
  }

  @MainActor
  func testSpotlightOpacityPersistence() throws {
    let defaults = UserDefaultsFactory.make()
    let firstState = makeAnnotateState(defaults: defaults)
    firstState.activateTool(.spotlight)

    // Change the spotlight opacity (darkness) tool default property
    firstState.quickSpotlightOpacityBinding.wrappedValue = 0.75

    // Re-initialize state with the same defaults to simulate reload/reopen
    let reloadedState = makeAnnotateState(defaults: defaults)

    // Assert that the default spotlight opacity for the spotlight tool has persisted
    let spotlightProperties = reloadedState.annotationCreationProperties(for: .spotlight)
    XCTAssertEqual(spotlightProperties.spotlightOpacity, 0.75, accuracy: 0.001)
  }
}
