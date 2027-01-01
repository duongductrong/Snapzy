//
//  AnnotateInteractiveTextTests.swift
//  SnapzyTests
//
//  Unit tests for WeChat-style interactive OCR text layout, selection geometry,
//  AnnotateState lifecycle, and Inline Area Annotate shortcut routing.
//

import AppKit
import CoreGraphics
import XCTest
@testable import Snapzy

final class AnnotateInteractiveTextTests: XCTestCase {

  // MARK: - Helpers

  private func makeHorizontalLine(
    _ text: String,
    origin: CGPoint,
    charWidth: CGFloat = 10,
    height: CGFloat = 20
  ) -> AnnotateSelectableTextLine {
    let chars = Array(text)
    let rects = chars.enumerated().map { idx, _ in
      CGRect(
        x: origin.x + CGFloat(idx) * charWidth,
        y: origin.y,
        width: charWidth,
        height: height
      )
    }
    let bounds = CGRect(
      x: origin.x,
      y: origin.y,
      width: CGFloat(chars.count) * charWidth,
      height: height
    )
    return AnnotateSelectableTextLine(text: text, bounds: bounds, characterRects: rects)
  }

  private func makeTestImage(size: CGSize = CGSize(width: 400, height: 300)) -> NSImage {
    let image = NSImage(size: size)
    image.lockFocus()
    NSColor.white.setFill()
    NSRect(origin: .zero, size: size).fill()
    image.unlockFocus()
    return image
  }

  private func makeKeyEvent(
    keyCode: UInt16,
    characters: String,
    flags: NSEvent.ModifierFlags
  ) throws -> NSEvent {
    try XCTUnwrap(
      NSEvent.keyEvent(
        with: .keyDown,
        location: .zero,
        modifierFlags: flags,
        timestamp: 0,
        windowNumber: 0,
        context: nil,
        characters: characters,
        charactersIgnoringModifiers: characters,
        isARepeat: false,
        keyCode: keyCode
      )
    )
  }

  // MARK: - Reading Order & Interpolation

  func testSortInReadingOrderOrdersRowsTopToBottomAndLeftToRight() {
    let bottomLine = makeHorizontalLine("Bottom", origin: CGPoint(x: 10, y: 20))
    let topRight = makeHorizontalLine("Right", origin: CGPoint(x: 140, y: 102))
    let topLeft = makeHorizontalLine("Left", origin: CGPoint(x: 10, y: 100))

    let sorted = AnnotateInteractiveTextLayout.sortInReadingOrder([bottomLine, topRight, topLeft])
    XCTAssertEqual(sorted.map(\.text), ["Left", "Right", "Bottom"])
  }

  func testFillMissingCharacterRectsInterpolatesSpaceBetweenCharacters() {
    let lineBounds = CGRect(x: 0, y: 0, width: 30, height: 20)
    let aRect = CGRect(x: 0, y: 0, width: 10, height: 20)
    let bRect = CGRect(x: 20, y: 0, width: 10, height: 20)

    let filled = AnnotateInteractiveTextDetector.fillMissingCharacterRects(
      [aRect, nil, bRect],
      in: lineBounds
    )
    XCTAssertEqual(filled.count, 3)
    XCTAssertEqual(filled[1].minX, 10, accuracy: 0.01)
    XCTAssertEqual(filled[1].maxX, 20, accuracy: 0.01)
  }

  // MARK: - Selection, Word/Line Expansion, and Formatting

  func testCharacterSelectionHandlesForwardAndBackwardMultiLineDrags() {
    let layout = AnnotateInteractiveTextLayout(lines: [
      makeHorizontalLine("Hello world", origin: CGPoint(x: 10, y: 100)),
      makeHorizontalLine("Second line", origin: CGPoint(x: 10, y: 60)),
    ])

    // Hover hit test
    XCTAssertTrue(layout.containsText(at: CGPoint(x: 25, y: 110)))
    XCTAssertFalse(layout.containsText(at: CGPoint(x: 25, y: 10)))

    // Drag backward from "Sec" end on line 1 to "world" start on line 0
    let anchor = layout.nearestPosition(to: CGPoint(x: 41, y: 70), maxDistance: 6)
    let focus = layout.nearestPosition(to: CGPoint(x: 71, y: 110), maxDistance: nil)
    XCTAssertEqual(anchor, AnnotateTextCursorPosition(lineIndex: 1, characterIndex: 3))
    XCTAssertEqual(focus, AnnotateTextCursorPosition(lineIndex: 0, characterIndex: 6))

    let selection = AnnotateTextSelection(anchor: anchor!, focus: focus!)
    XCTAssertEqual(layout.selectedText(for: selection), "world\nSec")

    let highlights = layout.highlightRects(for: selection)
    XCTAssertEqual(highlights.count, 2)
    XCTAssertEqual(highlights[0], CGRect(x: 70, y: 100, width: 50, height: 20))
    XCTAssertEqual(highlights[1], CGRect(x: 10, y: 60, width: 30, height: 20))
  }

  func testSelectedTextJoinsSameRowColumnsWithSpaceAndNextRowWithNewline() {
    let layout = AnnotateInteractiveTextLayout(lines: [
      makeHorizontalLine("ColA", origin: CGPoint(x: 10, y: 100)),
      makeHorizontalLine("ColB", origin: CGPoint(x: 100, y: 101)),
      makeHorizontalLine("Row2", origin: CGPoint(x: 10, y: 50)),
    ])

    let all = try! XCTUnwrap(layout.selectAll())
    XCTAssertEqual(layout.selectedText(for: all), "ColA ColB\nRow2")
  }

  func testWordAndLineSelectionRespectsUnicodeAndVietnameseDiacritics() {
    let layout = AnnotateInteractiveTextLayout(lines: [
      makeHorizontalLine("Chọn Tiếng Việt nhanh", origin: CGPoint(x: 0, y: 50)),
    ])

    // Click inside "Tiếng" (characters 5..<10, x in 50..<100)
    let wordSel = try! XCTUnwrap(layout.wordSelection(at: CGPoint(x: 72, y: 60)))
    XCTAssertEqual(layout.selectedText(for: wordSel), "Tiếng")

    // Drag word selection forward into "Việt" (x ~ 125)
    let expandedWord = layout.expandedWordSelection(anchorWord: wordSel, draggingTo: CGPoint(x: 125, y: 60))
    XCTAssertEqual(layout.selectedText(for: expandedWord), "Tiếng Việt")

    // Triple-click selects full line
    let lineSel = try! XCTUnwrap(layout.lineSelection(at: CGPoint(x: 72, y: 60)))
    XCTAssertEqual(layout.selectedText(for: lineSel), "Chọn Tiếng Việt nhanh")
  }

  func testVisibleBoundsExcludesCroppedOutText() {
    let layout = AnnotateInteractiveTextLayout(lines: [
      makeHorizontalLine("Hidden top", origin: CGPoint(x: 10, y: 200)),
      makeHorizontalLine("Visible text", origin: CGPoint(x: 10, y: 80)),
    ])
    let cropBounds = CGRect(x: 0, y: 0, width: 90, height: 150)

    XCTAssertFalse(layout.containsText(at: CGPoint(x: 20, y: 210), visibleBounds: cropBounds))
    XCTAssertTrue(layout.containsText(at: CGPoint(x: 20, y: 90), visibleBounds: cropBounds))

    let allVisible = try! XCTUnwrap(layout.selectAll(visibleBounds: cropBounds))
    // "Visible text" starts at x=10, 10px per char -> indices 0..<8 fall in x=10..<90 -> "Visible "
    XCTAssertEqual(layout.selectedText(for: allVisible, visibleBounds: cropBounds), "Visible ")
  }

  // MARK: - AnnotateState Lifecycle & Pasteboard

  @MainActor
  func testAnnotateStateInteractiveOCRLifecycleAndEscapeUnwind() {
    let suiteName = "AnnotateInteractiveTextLifecycle.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suiteName)!
    defer { defaults.removePersistentDomain(forName: suiteName) }

    let state = AnnotateState(defaults: defaults, appliesDefaultCanvasPresetOnNewImages: false)
    defer { state.cancelInteractiveTextWarmUp() }
    state.loadImage(makeTestImage(), url: nil)
    state.activateTool(.rectangle)
    XCTAssertTrue(state.showsQuickPropertiesBar)

    let layout = AnnotateInteractiveTextLayout(lines: [
      makeHorizontalLine("Snapzy OCR", origin: CGPoint(x: 20, y: 100)),
    ])
    state.setInteractiveTextLayoutForTesting(layout)
    state.activateInteractiveTextSelection()

    XCTAssertTrue(state.isInteractiveTextSelectionActive)
    XCTAssertFalse(state.showsQuickPropertiesBar)

    // Select All and copy to a dedicated pasteboard
    state.selectAllInteractiveText()
    XCTAssertTrue(state.hasInteractiveTextSelection)
    let pasteboard = NSPasteboard.withUniqueName()
    defer { pasteboard.releaseGlobally() }
    XCTAssertTrue(state.copyInteractiveTextSelection(to: pasteboard))
    XCTAssertEqual(pasteboard.string(forType: .string), "Snapzy OCR")

    // First Esc clears text selection while staying in interactive OCR mode
    XCTAssertTrue(state.handleInteractiveTextEscape())
    XCTAssertTrue(state.isInteractiveTextSelectionActive)
    XCTAssertFalse(state.hasInteractiveTextSelection)

    // Second Esc exits interactive OCR mode
    XCTAssertTrue(state.handleInteractiveTextEscape())
    XCTAssertFalse(state.isInteractiveTextSelectionActive)

    // Activating a drawing tool also exits interactive OCR mode
    state.setInteractiveTextLayoutForTesting(layout)
    state.activateInteractiveTextSelection()
    XCTAssertTrue(state.isInteractiveTextSelectionActive)
    state.activateTool(.arrow)
    XCTAssertFalse(state.isInteractiveTextSelectionActive)
  }

  func testInlineSelectAllShortcutMatcher() throws {
    let cmdA = try makeKeyEvent(keyCode: 0, characters: "a", flags: .command)
    let shiftCmdA = try makeKeyEvent(keyCode: 0, characters: "a", flags: [.command, .shift])
    let plainA = try makeKeyEvent(keyCode: 0, characters: "a", flags: [])

    XCTAssertTrue(InlineAreaAnnotateSession.matchesCommandSelectAllShortcut(cmdA))
    XCTAssertFalse(InlineAreaAnnotateSession.matchesCommandSelectAllShortcut(shiftCmdA))
    XCTAssertFalse(InlineAreaAnnotateSession.matchesCommandSelectAllShortcut(plainA))
  }

  // MARK: - Passive Auto-Select (Mức 2) & Preference Toggle

  @MainActor
  func testAutoSelectTextDefaultsEnabledAndWorksPassivelyInSelectionTool() {
    let suiteName = "AnnotateInteractiveTextTests.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suiteName)!
    defer { defaults.removePersistentDomain(forName: suiteName) }

    let state = AnnotateState(defaults: defaults, appliesDefaultCanvasPresetOnNewImages: false)
    // A private monitor keeps a stalled Vision call from an earlier test in this
    // process from suppressing the warm-up asserted below.
    state.interactiveTextStallMonitor = VisionAccurateStallMonitor()
    defer { state.cancelInteractiveTextWarmUp() }
    XCTAssertTrue(state.isAutoSelectTextEnabled)

    state.loadImage(makeTestImage(), url: nil)
    // Background warm-up task should be scheduled when preference defaults to on.
    XCTAssertNotNil(state.interactiveTextWarmUpTask)

    let layout = AnnotateInteractiveTextLayout(lines: [
      makeHorizontalLine("Preview text", origin: CGPoint(x: 20, y: 100)),
    ])
    state.setInteractiveTextLayoutForTesting(layout)

    // Without activating explicit OCR mode, Selection tool supports passive text selection.
    XCTAssertFalse(state.isInteractiveTextSelectionActive)
    XCTAssertEqual(state.selectedTool, .selection)
    XCTAssertTrue(state.canPassiveSelectText)

    state.interactiveTextSelection = layout.selectAll()
    XCTAssertTrue(state.hasInteractiveTextSelection)
    XCTAssertEqual(state.interactiveTextHighlightRects().count, 1)

    let pasteboard = NSPasteboard.withUniqueName()
    defer { pasteboard.releaseGlobally() }
    XCTAssertTrue(state.copyInteractiveTextSelection(to: pasteboard))
    XCTAssertEqual(pasteboard.string(forType: .string), "Preview text")

    // Esc clears passive text selection without activating explicit mode.
    XCTAssertTrue(state.handleInteractiveTextEscape())
    XCTAssertFalse(state.hasInteractiveTextSelection)
    XCTAssertFalse(state.handleInteractiveTextEscape())

    // Switching to a drawing tool disables passive mode and clears selection.
    state.interactiveTextSelection = layout.selectAll()
    state.activateTool(.rectangle)
    XCTAssertFalse(state.canPassiveSelectText)
    XCTAssertFalse(state.hasInteractiveTextSelection)

    // Turning the preference OFF disables passive mode & skips scheduling warm-up,
    // while explicit `text.viewfinder` mode still works on demand.
    defaults.set(false, forKey: PreferencesKeys.annotateAutoSelectTextEnabled)
    XCTAssertFalse(state.isAutoSelectTextEnabled)
    state.activateTool(.selection)
    XCTAssertFalse(state.canPassiveSelectText)

    state.loadImage(makeTestImage(), url: nil)
    XCTAssertNil(state.interactiveTextWarmUpTask)

    state.setInteractiveTextLayoutForTesting(layout)
    state.activateInteractiveTextSelection()
    XCTAssertTrue(state.isInteractiveTextSelectionActive)
    state.selectAllInteractiveText()
    XCTAssertTrue(state.hasInteractiveTextSelection)
  }

  /// The warm-up guard must read the state's own monitor, never the process-wide one,
  /// so other tests' slow Vision calls cannot change whether warm-up is scheduled.
  @MainActor
  func testWarmUpSkipsWhileInjectedStallMonitorIsStalled() async {
    let monitor = VisionAccurateStallMonitor()
    let hang = Task<Void, Error> { try await Task.sleep(nanoseconds: 60_000_000_000) }
    defer { hang.cancel() }
    _ = await monitor.result(of: hang, within: 0)
    XCTAssertTrue(monitor.isStalled)

    let state = AnnotateState(defaults: UserDefaultsFactory.make(), appliesDefaultCanvasPresetOnNewImages: false)
    state.interactiveTextStallMonitor = monitor
    defer { state.cancelInteractiveTextWarmUp() }
    state.loadImage(makeTestImage(), url: nil)
    XCTAssertNil(state.interactiveTextWarmUpTask)

    state.interactiveTextStallMonitor = VisionAccurateStallMonitor()
    state.scheduleInteractiveTextWarmUpIfNeeded()
    XCTAssertNotNil(state.interactiveTextWarmUpTask)
  }

  /// `NSView` does not implement `selectAll:`, so forwarding to `super` raised
  /// `NSInvalidArgumentException` on ⌘A without an active text selection.
  @MainActor
  func testCanvasSelectAllIsDisabledAndHarmlessWithoutTextSelection() {
    let state = AnnotateState(defaults: UserDefaultsFactory.make(), appliesDefaultCanvasPresetOnNewImages: false)
    state.loadImage(makeTestImage(), url: nil)
    let canvas = DrawingCanvasNSView(state: state)
    let menuItem = NSMenuItem(title: "Select All", action: #selector(NSResponder.selectAll(_:)), keyEquivalent: "a")

    canvas.selectAll(nil)
    XCTAssertFalse(state.hasInteractiveTextSelection)
    XCTAssertFalse(canvas.validateMenuItem(menuItem))

    state.setInteractiveTextLayoutForTesting(AnnotateInteractiveTextLayout(lines: [
      makeHorizontalLine("Preview text", origin: CGPoint(x: 20, y: 100)),
    ]))
    state.activateInteractiveTextSelection()
    XCTAssertTrue(canvas.validateMenuItem(menuItem))
    canvas.selectAll(nil)
    XCTAssertEqual(state.selectedInteractiveText(), "Preview text")
  }

  func testCancellationFlagStopsDetectorBeforeVisionRuns() async {
    let flag = InteractiveTextCancellationFlag()
    flag.cancel()

    let image = makeTestImage()
    let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil)!
    do {
      _ = try await AnnotateInteractiveTextDetector.detect(
        in: cgImage,
        imagePointSize: image.size,
        preferredLanguageIdentifier: "en",
        qos: .utility,
        cancellationFlag: flag
      )
      XCTFail("Expected CancellationError when cancellationFlag is already cancelled")
    } catch is CancellationError {
      // Expected
    } catch {
      XCTFail("Unexpected error: \(error)")
    }
  }
}
