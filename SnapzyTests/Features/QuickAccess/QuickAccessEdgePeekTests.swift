//
//  QuickAccessEdgePeekTests.swift
//  SnapzyTests
//
//  Collapse-to-edge (#591): swipe resolution, peek strip geometry, stack
//  visibility, peek windows and config round-trip.
//

import AppKit
import Carbon.HIToolbox
@testable import Snapzy
import SwiftUI
import XCTest

@MainActor
final class QuickAccessEdgePeekTests: XCTestCase {
  private let allEnabled: (QuickAccessActionKind) -> Bool = { _ in true }
  private let visibleFrame = CGRect(x: 0, y: 80, width: 1440, height: 800)

  private func resolver(
    left: QuickAccessActionKind? = .dismiss,
    right: QuickAccessActionKind? = .dismiss,
    collapses: Bool,
    edge: CGFloat
  ) -> QuickAccessSwipeResolver {
    QuickAccessSwipeResolver(
      leftAction: left,
      rightAction: right,
      hideCardWhenWindowOpen: true,
      collapsesTowardEdge: collapses,
      edgeDirection: edge
    )
  }

  private func makeItem(collapsed: Bool = false) -> QuickAccessItem {
    QuickAccessItem(
      id: UUID(),
      url: URL(fileURLWithPath: "/tmp/peek-\(UUID().uuidString).png"),
      thumbnail: NSImage(size: CGSize(width: 32, height: 20)),
      capturedAt: Date(),
      itemType: .screenshot,
      duration: nil,
      isCollapsed: collapsed
    )
  }

  // MARK: - Swipe resolution

  func testResolver_settingOffKeepsConfiguredActionTowardEdge() {
    let resolver = resolver(collapses: false, edge: 1)

    XCTAssertEqual(
      resolver.resolveEnd(translation: 120, velocity: 0, isActionEnabled: allEnabled),
      .perform(.dismiss, hidesCard: true)
    )
  }

  func testResolver_rightPanelSwipeTowardEdgeCollapses() {
    let resolver = resolver(left: .copy, right: .dismiss, collapses: true, edge: 1)

    XCTAssertEqual(resolver.resolveEnd(translation: 120, velocity: 0, isActionEnabled: allEnabled), .collapse)
    XCTAssertEqual(resolver.resolveEnd(translation: 10, velocity: 400, isActionEnabled: allEnabled), .collapse)
    // Away from the edge still runs that side's action.
    XCTAssertEqual(
      resolver.resolveEnd(translation: -120, velocity: 0, isActionEnabled: allEnabled),
      .perform(.copy, hidesCard: false)
    )
  }

  func testResolver_leftPanelSwipeTowardEdgeCollapses() {
    let resolver = resolver(left: .dismiss, right: .copy, collapses: true, edge: -1)

    XCTAssertEqual(resolver.resolveEnd(translation: -120, velocity: 0, isActionEnabled: allEnabled), .collapse)
    XCTAssertEqual(
      resolver.resolveEnd(translation: 120, velocity: 0, isActionEnabled: allEnabled),
      .perform(.copy, hidesCard: false)
    )
  }

  func testResolver_collapseNeedsThresholdButNoConfiguredAction() {
    let resolver = resolver(left: nil, right: nil, collapses: true, edge: 1)

    XCTAssertEqual(resolver.resolveEnd(translation: 80, velocity: 300, isActionEnabled: allEnabled), .snapBack)
    XCTAssertEqual(resolver.resolveEnd(translation: 81, velocity: 0, isActionEnabled: { _ in false }), .collapse)
    XCTAssertEqual(resolver.liveTranslation(50), 50, "card follows the pointer toward the edge")
    XCTAssertEqual(resolver.liveTranslation(-50), 0, "no action away from the edge")
  }

  // MARK: - Peek geometry

  func testLayout_bottomRightColumnHugsRightEdgeFromBottomCorner() {
    let frames = QuickAccessEdgePeekLayout.stripFrames(
      count: 2,
      position: .bottomRight,
      visibleFrame: visibleFrame,
      scale: 1
    )

    XCTAssertEqual(frames.count, 2)
    for frame in frames {
      XCTAssertEqual(frame.maxX, visibleFrame.maxX)
      XCTAssertEqual(frame.width, QuickAccessEdgePeekLayout.restingVisibleWidth)
      XCTAssertEqual(frame.height, QuickAccessLayout.cardHeight, "peek keeps the full card height")
    }
    // Last card sits on the bottom padding; first card is above it.
    XCTAssertEqual(frames[1].minY, visibleFrame.minY + QuickAccessEdgePeekLayout.edgePadding)
    XCTAssertEqual(frames[0].minY, frames[1].maxY + QuickAccessEdgePeekLayout.spacing)
  }

  func testLayout_topLeftColumnHugsLeftEdgeFromTopCorner() {
    let frames = QuickAccessEdgePeekLayout.stripFrames(
      count: 3,
      position: .topLeft,
      visibleFrame: visibleFrame,
      scale: 1.25
    )

    XCTAssertEqual(frames[0].maxY, visibleFrame.maxY - QuickAccessEdgePeekLayout.edgePadding)
    XCTAssertEqual(frames[0].height, QuickAccessLayout.scaledCardHeight(1.25))
    for frame in frames {
      XCTAssertEqual(frame.minX, visibleFrame.minX)
    }
    XCTAssertGreaterThan(frames[0].minY, frames[1].maxY)
    XCTAssertGreaterThan(frames[1].minY, frames[2].maxY)
  }

  func testLayout_crowdedColumnOverlapsCardsInsteadOfShrinkingThem() {
    let shortFrame = CGRect(x: 0, y: 0, width: 1280, height: 400)
    let frames = QuickAccessEdgePeekLayout.stripFrames(
      count: 5, position: .bottomRight, visibleFrame: shortFrame, scale: 1.5
    )
    let cardHeight = QuickAccessLayout.scaledCardHeight(1.5)

    XCTAssertEqual(frames[0].height, cardHeight, "card size never changes")
    XCTAssertLessThan(frames[1].maxY, frames[0].maxY)
    XCTAssertGreaterThan(frames[1].maxY, frames[0].minY, "cards overlap like a deck")
    let visibleShare = (frames[0].maxY - frames[1].maxY) / cardHeight
    XCTAssertGreaterThanOrEqual(visibleShare, QuickAccessEdgePeekLayout.minimumVisibleShare - 0.001)
  }

  func testLayout_windowIsFixedAndFlushWithEdge() {
    let strip = CGRect(x: 1424, y: 100, width: 16, height: 112)
    let inset = QuickAccessEdgePeekLayout.shadowInset
    let right = QuickAccessEdgePeekLayout.windowFrame(forStrip: strip, position: .bottomRight)

    XCTAssertEqual(right.maxX, strip.maxX)
    XCTAssertEqual(right.width, QuickAccessEdgePeekLayout.hoverVisibleWidth + inset)
    XCTAssertEqual(right.minY, strip.minY - inset)
    XCTAssertEqual(right.height, strip.height + inset * 2)

    let leftStrip = CGRect(x: 0, y: 100, width: 16, height: 112)
    let left = QuickAccessEdgePeekLayout.windowFrame(forStrip: leftStrip, position: .topLeft)
    XCTAssertEqual(left.minX, leftStrip.minX)
    XCTAssertEqual(left.width, right.width)
  }

  func testLayout_cardOffsetRevealsRequestedSliverFromEdge() {
    let windowWidth: CGFloat = 56
    let cardWidth: CGFloat = 180

    // Right edge: card's leading edge sits `visible` points inside the window's right edge.
    let resting = QuickAccessEdgePeekLayout.cardOffsetX(
      visibleWidth: 16, windowWidth: windowWidth, cardWidth: cardWidth, isLeftSide: false
    )
    XCTAssertEqual(windowWidth - resting, 16)
    let hover = QuickAccessEdgePeekLayout.cardOffsetX(
      visibleWidth: 44, windowWidth: windowWidth, cardWidth: cardWidth, isLeftSide: false
    )
    XCTAssertEqual(windowWidth - hover, 44)
    let hidden = QuickAccessEdgePeekLayout.cardOffsetX(
      visibleWidth: QuickAccessEdgePeekLayout.hiddenVisibleWidth,
      windowWidth: windowWidth, cardWidth: cardWidth, isLeftSide: false
    )
    XCTAssertGreaterThanOrEqual(hidden, windowWidth, "hidden card and shadow sit past the edge")

    // Left edge: card's trailing edge sits `visible` points inside the window's left edge.
    let leftResting = QuickAccessEdgePeekLayout.cardOffsetX(
      visibleWidth: 16, windowWidth: windowWidth, cardWidth: cardWidth, isLeftSide: true
    )
    XCTAssertEqual(leftResting + cardWidth, 16)
  }

  func testLayout_emptyColumn() {
    XCTAssertTrue(
      QuickAccessEdgePeekLayout.stripFrames(count: 0, position: .bottomRight, visibleFrame: visibleFrame, scale: 1)
        .isEmpty
    )
  }

  func testModel_visibleWidthFollowsPhaseAndHover() {
    let model = QuickAccessEdgePeekModel(item: makeItem(collapsed: true), isLeftSide: false, scale: 1)
    XCTAssertEqual(model.visibleWidth, QuickAccessEdgePeekLayout.hiddenVisibleWidth)

    model.phase = .resting
    XCTAssertEqual(model.visibleWidth, QuickAccessEdgePeekLayout.restingVisibleWidth)

    model.isHovered = true
    XCTAssertEqual(model.visibleWidth, QuickAccessEdgePeekLayout.hoverVisibleWidth)

    model.phase = .hidden
    XCTAssertEqual(model.visibleWidth, QuickAccessEdgePeekLayout.hiddenVisibleWidth)
  }

  // MARK: - Item state

  func testItem_collapsedCardsLeaveTheStack() {
    var item = makeItem()
    item.isCollapsed = true

    XCTAssertFalse(item.isShownInPanel(hideCardWhenWindowOpen: true))
    XCTAssertFalse(item.isShownInPanel(hideCardWhenWindowOpen: false))
  }

  func testItem_equalityAndReplacementTrackCollapsedState() {
    let item = makeItem()
    var collapsed = item
    collapsed.isCollapsed = true

    XCTAssertNotEqual(item, collapsed)
    XCTAssertTrue(collapsed.replacingThumbnail(NSImage(size: CGSize(width: 8, height: 8))).isCollapsed)
    XCTAssertTrue(collapsed.replacingURL(URL(fileURLWithPath: "/tmp/other.png")).isCollapsed)
  }

  // MARK: - Peek windows

  func testController_createsOneStripWindowPerCollapsedItemInStackOrder() throws {
    let screen = try XCTUnwrap(NSScreen.main ?? NSScreen.screens.first, "No screen available")
    let controller = QuickAccessEdgePeekController()
    defer { controller.closeAll() }

    let first = makeItem(collapsed: true)
    let visible = makeItem()
    let second = makeItem(collapsed: true)

    controller.sync(items: [first, visible, second], position: .bottomRight, scale: 1, screen: screen)

    XCTAssertEqual(controller.collapsedIDs, [first.id, second.id])
    XCTAssertNil(controller.window(for: visible.id))
    let window = try XCTUnwrap(controller.window(for: first.id))
    XCTAssertTrue(window.isVisible)
    XCTAssertFalse(window.canBecomeKey)
    XCTAssertEqual(window.level, .floating)

    var restored = first
    restored.isCollapsed = false
    controller.sync(items: [restored, visible, second], position: .bottomRight, scale: 1, screen: screen)
    XCTAssertEqual(controller.collapsedIDs, [second.id])
    XCTAssertNil(controller.window(for: first.id))

    controller.closeAll()
    XCTAssertTrue(controller.collapsedIDs.isEmpty)
  }

  func testController_stripWindowsFollowCaptureVisibilityRules() throws {
    let screen = try XCTUnwrap(NSScreen.main ?? NSScreen.screens.first, "No screen available")
    let controller = QuickAccessEdgePeekController()
    defer { controller.closeAll() }
    let item = makeItem(collapsed: true)

    controller.sync(items: [item], position: .topLeft, scale: 1, screen: screen)

    let window = try XCTUnwrap(controller.window(for: item.id))
    let defaults = UserDefaults.standard
    let expected = CaptureChromeWindowRegistry.appWindowSharingType(
      includeInScreenshots: defaults.bool(forKey: PreferencesKeys.screenshotIncludeOwnApp),
      includeInRecordings: defaults.bool(forKey: PreferencesKeys.recordingIncludeOwnApp)
    )
    XCTAssertEqual(window.sharingType, expected)
  }

  // MARK: - Configuration

  func testConfig_defaultDocumentKeepsCollapseOff() throws {
    let document = try SimpleTOMLParser.parse(SnapzyConfigurationDefaultDocument.toml())

    XCTAssertEqual(document.value(at: "quick_access", "swipe_toward_edge_collapses")?.boolValue, false)
  }

  func testConfig_exportAndImportSwipeTowardEdgeCollapses() throws {
    let manager = QuickAccessManager.shared
    let original = manager.swipeTowardEdgeCollapses
    defer { manager.swipeTowardEdgeCollapses = original }

    manager.swipeTowardEdgeCollapses = true
    let exported = try SimpleTOMLParser.parse(
      SnapzyConfigurationExporter.exportTOML(defaults: UserDefaultsFactory.make())
    )
    XCTAssertEqual(exported.value(at: "quick_access", "swipe_toward_edge_collapses")?.boolValue, true)

    let result = SnapzyConfigurationImporter.importTOML(
      """
      schema_version = 1

      [quick_access]
      swipe_toward_edge_collapses = false
      """,
      defaults: UserDefaultsFactory.make()
    )
    XCTAssertFalse(result.hasErrors)
    XCTAssertFalse(manager.swipeTowardEdgeCollapses)
  }

  // MARK: - Collapse action and hover shortcut

  func testCollapseAction_shipsWithOptionHAndNoDuplicateDefault() {
    let optionH = ShortcutConfig(keyCode: UInt32(kVK_ANSI_H), modifiers: UInt32(optionKey))
    XCTAssertEqual(QuickAccessActionShortcutStore.defaultShortcuts[.collapseToEdge], optionH)
    XCTAssertTrue(QuickAccessActionShortcutStore.hasRequiredModifier(optionH))

    let others = QuickAccessActionShortcutStore.defaultShortcuts
      .filter { $0.key != .collapseToEdge }
      .map(\.value)
    XCTAssertFalse(others.contains(optionH))
  }

  func testCollapseAction_optionHIsAcceptedWithoutConflict() {
    let optionH = ShortcutConfig(keyCode: UInt32(kVK_ANSI_H), modifiers: UInt32(optionKey))
    let decision = ShortcutValidationService.shared.validateQuickAccessActionShortcut(optionH, for: .collapseToEdge)

    guard case let .accept(issue) = decision else {
      return XCTFail("⌥H should be accepted, got \(decision)")
    }
    XCTAssertNil(issue, "⌥H should not shadow a default global shortcut")
  }

  func testCollapseAction_isANonDestructiveCornerActionEnabledForExistingUsers() {
    XCTAssertEqual(QuickAccessActionKind.collapseToEdge.displayStyle, .corner)
    XCTAssertFalse(QuickAccessActionKind.collapseToEdge.isContextMenuDestructiveGroup)
    XCTAssertEqual(QuickAccessActionKind.defaultOrder.last, .collapseToEdge)
    XCTAssertFalse(QuickAccessActionSlot.defaultAssignments.values.contains(.collapseToEdge))
    XCTAssertEqual(QuickAccessActionKind.collapseToEdge.configKey, "collapse_to_edge")

    // A list saved before this action existed must not read as an explicit disable.
    let savedBefore = [QuickAccessActionKind.copy.rawValue]
    let knownBefore = QuickAccessActionKind.allCases.filter { $0 != .collapseToEdge }.map(\.rawValue)
    let enabled = QuickAccessActionConfigurationStore.normalizedEnabledActions(from: savedBefore, known: knownBefore)
    XCTAssertTrue(enabled.contains(.collapseToEdge))
    XCTAssertFalse(enabled.contains(.dismiss))
  }

  func testResolver_collapseAsSwipeActionCollapsesFromEitherDirection() {
    let resolver = resolver(left: .collapseToEdge, right: .collapseToEdge, collapses: false, edge: 1)

    XCTAssertEqual(resolver.liveTranslation(-40), -40)
    XCTAssertEqual(resolver.resolveEnd(translation: -120, velocity: 0, isActionEnabled: allEnabled), .collapse)
    XCTAssertEqual(resolver.resolveEnd(translation: 120, velocity: 0, isActionEnabled: allEnabled), .collapse)
    XCTAssertEqual(
      resolver.resolveEnd(translation: 120, velocity: 0, isActionEnabled: { $0 != .collapseToEdge }),
      .snapBack
    )
  }

  // MARK: - Two-finger vertical move

  func testVerticalHelpers_claimOnlyPreciseClearlyVerticalMoves() {
    XCTAssertTrue(QuickAccessVerticalSwipeHelpers.isVerticalDominant(
      scrollingDeltaX: 1, scrollingDeltaY: 4, hasPreciseScrollingDeltas: true
    ))
    XCTAssertFalse(QuickAccessVerticalSwipeHelpers.isVerticalDominant(
      scrollingDeltaX: 3, scrollingDeltaY: 4, hasPreciseScrollingDeltas: true
    ), "diagonal stays with the horizontal swipe")
    XCTAssertFalse(QuickAccessVerticalSwipeHelpers.isVerticalDominant(
      scrollingDeltaX: 0, scrollingDeltaY: 4, hasPreciseScrollingDeltas: false
    ), "mouse wheels never collapse cards")
    XCTAssertFalse(QuickAccessVerticalSwipeHelpers.isVerticalDominant(
      scrollingDeltaX: 0, scrollingDeltaY: 0.2, hasPreciseScrollingDeltas: true
    ))
    XCTAssertFalse(QuickAccessVerticalSwipeHelpers.isVerticalDominant(
      scrollingDeltaX: .nan, scrollingDeltaY: 4, hasPreciseScrollingDeltas: true
    ))
  }

  func testVerticalHelpers_fingerDirectionIgnoresScrollDirectionSetting() {
    // Natural scrolling (inverted from device): fingers down report positive deltas.
    XCTAssertEqual(
      QuickAccessVerticalSwipeHelpers.fingerDeltaY(scrollingDeltaY: 5, isDirectionInvertedFromDevice: true),
      5
    )
    // Classic scrolling: fingers down report negative deltas.
    XCTAssertEqual(
      QuickAccessVerticalSwipeHelpers.fingerDeltaY(scrollingDeltaY: -5, isDirectionInvertedFromDevice: false),
      5
    )
    XCTAssertEqual(
      QuickAccessVerticalSwipeHelpers.fingerDeltaY(scrollingDeltaY: .infinity, isDirectionInvertedFromDevice: true),
      0
    )
  }

  func testVerticalTracker_accumulatesDistanceAndReleaseVelocity() {
    var tracker = QuickAccessVerticalSwipeTracker()

    XCTAssertNil(tracker.add(fingerDelta: 10, timestamp: 0), "ignored until begun")
    tracker.begin(timestamp: 1)
    XCTAssertEqual(tracker.add(fingerDelta: 20, timestamp: 1.1), .changed(distance: 20))
    XCTAssertEqual(tracker.add(fingerDelta: 30, timestamp: 1.15), .changed(distance: 50))
    XCTAssertEqual(tracker.velocity, 600, accuracy: 0.001)

    guard case let .ended(distance, velocity) = tracker.finish(cancelled: false) else {
      return XCTFail("expected ended")
    }
    XCTAssertEqual(distance, 50)
    XCTAssertEqual(velocity, 600, accuracy: 0.001)
    XCTAssertFalse(tracker.isTracking)
    XCTAssertNil(tracker.finish(cancelled: false))
  }

  func testVerticalTracker_cancelNeverCommits() {
    var tracker = QuickAccessVerticalSwipeTracker()
    tracker.begin(timestamp: 0)
    _ = tracker.add(fingerDelta: 200, timestamp: 0.1)

    XCTAssertEqual(tracker.finish(cancelled: true), .cancelled)
    XCTAssertEqual(tracker.distance, 0)
  }

  func testCollapseSwipePolicy_commitsOnDistanceOrFlickDownOnly() {
    XCTAssertFalse(QuickAccessCollapseSwipePolicy.shouldCollapse(distance: 59, velocity: 0))
    XCTAssertTrue(QuickAccessCollapseSwipePolicy.shouldCollapse(distance: 60, velocity: 0))
    XCTAssertTrue(QuickAccessCollapseSwipePolicy.shouldCollapse(distance: 20, velocity: 500), "flick")
    XCTAssertFalse(QuickAccessCollapseSwipePolicy.shouldCollapse(distance: 5, velocity: 2000), "twitch")
    XCTAssertFalse(QuickAccessCollapseSwipePolicy.shouldCollapse(distance: -200, velocity: -900), "moving up")
    XCTAssertFalse(QuickAccessCollapseSwipePolicy.shouldCollapse(distance: .nan, velocity: 0))

    XCTAssertTrue(QuickAccessCollapseSwipePolicy.shouldRestore(distance: -60, velocity: 0))
    XCTAssertTrue(QuickAccessCollapseSwipePolicy.shouldRestore(distance: -20, velocity: -500))
    XCTAssertFalse(QuickAccessCollapseSwipePolicy.shouldRestore(distance: 200, velocity: 900), "moving down")
  }

  func testCollapseSwipePolicy_progressAndCardMotion() {
    XCTAssertEqual(QuickAccessCollapseSwipePolicy.collapseProgress(distance: -40), 0)
    XCTAssertEqual(QuickAccessCollapseSwipePolicy.collapseProgress(distance: 60), 0.5)
    XCTAssertEqual(QuickAccessCollapseSwipePolicy.collapseProgress(distance: 500), 1)
    XCTAssertEqual(QuickAccessCollapseSwipePolicy.restoreProgress(distance: -60), 0.5)
    XCTAssertEqual(QuickAccessCollapseSwipePolicy.restoreProgress(distance: 60), 0)

    XCTAssertEqual(QuickAccessCollapseSwipePolicy.cardScale(progress: 0), 1)
    XCTAssertEqual(QuickAccessCollapseSwipePolicy.cardScale(progress: 1), QuickAccessCollapseSwipePolicy.collapsedScale)
    XCTAssertEqual(QuickAccessCollapseSwipePolicy.cardDrop(progress: 2), QuickAccessCollapseSwipePolicy.maxDrop)
    XCTAssertEqual(
      QuickAccessCollapseSwipePolicy.cardDrift(progress: 0.5, edgeDirection: -1),
      -QuickAccessCollapseSwipePolicy.edgeDrift / 2
    )
  }

  func testHorizontalHelpers_inwardSwipeLeavesTheEdgeOnEitherSide() {
    XCTAssertTrue(QuickAccessVerticalSwipeHelpers.isHorizontalDominant(
      scrollingDeltaX: 4, scrollingDeltaY: 1, hasPreciseScrollingDeltas: true
    ))
    XCTAssertFalse(QuickAccessVerticalSwipeHelpers.isHorizontalDominant(
      scrollingDeltaX: 4, scrollingDeltaY: 3, hasPreciseScrollingDeltas: true
    ))
    XCTAssertFalse(QuickAccessVerticalSwipeHelpers.isHorizontalDominant(
      scrollingDeltaX: 4, scrollingDeltaY: 0, hasPreciseScrollingDeltas: false
    ))

    // Fingers moving left, with natural and with classic scrolling.
    let leftNatural = QuickAccessVerticalSwipeHelpers.fingerDeltaX(
      scrollingDeltaX: -6,
      isDirectionInvertedFromDevice: true
    )
    let leftClassic = QuickAccessVerticalSwipeHelpers.fingerDeltaX(
      scrollingDeltaX: 6,
      isDirectionInvertedFromDevice: false
    )
    XCTAssertEqual(leftNatural, -6)
    XCTAssertEqual(leftClassic, -6)

    // Right-edge peek: moving left is inward. Left-edge peek: moving right is inward.
    XCTAssertEqual(QuickAccessVerticalSwipeHelpers.inwardDelta(fingerDeltaX: -6, isLeftSide: false), 6)
    XCTAssertEqual(QuickAccessVerticalSwipeHelpers.inwardDelta(fingerDeltaX: 6, isLeftSide: true), 6)
    XCTAssertEqual(QuickAccessVerticalSwipeHelpers.inwardDelta(fingerDeltaX: 6, isLeftSide: false), -6)

    // Inward travel maps to negative tracker distance, which restores.
    let inward = QuickAccessVerticalSwipeHelpers.inwardDelta(fingerDeltaX: -70, isLeftSide: false)
    XCTAssertTrue(QuickAccessCollapseSwipePolicy.shouldRestore(distance: -inward, velocity: 0))
    XCTAssertFalse(
      QuickAccessCollapseSwipePolicy.shouldRestore(distance: inward, velocity: 0),
      "outward never restores"
    )
  }

  // MARK: - Independent Parked Capacity & Non-Destructive Swap

  func testCapacityPolicy_parkedCardsDoNotConsumeActiveStackSlots() {
    let parked = (0 ..< 12).map { _ in makeItem(collapsed: true) }
    let active = (0 ..< 4).map { _ in makeItem(collapsed: false) }
    let combined = active + parked

    // With 4 active + 12 parked cards (16 total), inserting a 5th active capture evicts nothing.
    XCTAssertNil(
      QuickAccessStackCapacityPolicy.activeItemIDToEvictBeforeInsert(
        in: combined,
        maxVisibleItems: 5
      )
    )

    // With 5 active + 12 parked cards, inserting a new capture evicts only the oldest active card.
    let fifthActive = makeItem(collapsed: false)
    let fullActive = active + [fifthActive] + parked
    XCTAssertEqual(
      QuickAccessStackCapacityPolicy.activeItemIDToEvictBeforeInsert(
        in: fullActive,
        maxVisibleItems: 5
      ),
      fifthActive.id
    )
  }

  func testCapacityPolicy_allowsUpToSixteenParkedCardsAndSwapsOnFullRestore() {
    let candidate = makeItem(collapsed: false)
    let fifteenParked = (0 ..< 15).map { _ in makeItem(collapsed: true) }

    // Parking the 16th card evicts nothing.
    XCTAssertNil(
      QuickAccessStackCapacityPolicy.collapsedItemIDToEvictBeforeCollapse(
        in: [candidate] + fifteenParked,
        collapsingID: candidate.id,
        maxCollapsedItems: 16
      )
    )

    // Parking a 17th card evicts only the oldest parked card.
    let oldestParked = makeItem(collapsed: true)
    let sixteenParked = fifteenParked + [oldestParked]
    XCTAssertEqual(
      QuickAccessStackCapacityPolicy.collapsedItemIDToEvictBeforeCollapse(
        in: [candidate] + sixteenParked,
        collapsingID: candidate.id,
        maxCollapsedItems: 16
      ),
      oldestParked.id
    )

    // Restoring a parked card when 5 active cards are present auto-tucks the oldest active card.
    let activeFive = (0 ..< 5).map { _ in makeItem(collapsed: false) }
    let restoring = fifteenParked[0]
    XCTAssertEqual(
      QuickAccessStackCapacityPolicy.activeItemIDToAutoCollapseOnRestore(
        in: activeFive + fifteenParked,
        restoringID: restoring.id,
        maxVisibleItems: 5
      ),
      activeFive.last?.id
    )
  }

  // MARK: - 120Hz Flick Velocity, Haptic Hysteresis & Deck UX

  func testVerticalTracker_preservesFlickVelocityAcrossShortLiftZeroDelta() {
    var tracker = QuickAccessVerticalSwipeTracker()
    tracker.begin(timestamp: 1.0)
    _ = tracker.add(fingerDelta: 24, timestamp: 1.02)
    XCTAssertEqual(tracker.velocity, 1200, accuracy: 0.01)

    // Trailing 6ms zero-delta lift packet must not wipe out the flick velocity.
    _ = tracker.add(fingerDelta: 0, timestamp: 1.026)
    XCTAssertEqual(tracker.velocity, 1200, accuracy: 0.01)

    // Genuine 80ms pause resets velocity to 0.
    _ = tracker.add(fingerDelta: 0, timestamp: 1.12)
    XCTAssertEqual(tracker.velocity, 0, accuracy: 0.01)
  }

  func testCollapseHapticGate_armsOnceWithHysteresis() {
    var gate = QuickAccessCollapseHapticGate()

    XCTAssertFalse(gate.update(travelTowardCommit: 30))
    XCTAssertFalse(gate.update(travelTowardCommit: 59))
    XCTAssertTrue(gate.update(travelTowardCommit: 60))
    XCTAssertFalse(gate.update(travelTowardCommit: 75))
    XCTAssertFalse(gate.update(travelTowardCommit: 50), "above 46pt rearm threshold")
    XCTAssertFalse(gate.update(travelTowardCommit: 64))

    XCTAssertFalse(gate.update(travelTowardCommit: 44), "drops below 46pt to disarm")
    XCTAssertTrue(gate.update(travelTowardCommit: 62), "re-fires cleanly")
  }

  func testInteractiveCollapseCurves_provideUpwardResistanceAndSmoothOverTravel() {
    // Upward pull yields subtle negative lift instead of dead clamp.
    XCTAssertLessThan(QuickAccessCollapseSwipePolicy.interactiveCardDrop(distance: -30), 0)
    XCTAssertGreaterThan(QuickAccessCollapseSwipePolicy.interactiveCardDrop(distance: -30), -5)

    // Over-travel past 120pt continues breathing smoothly instead of hitting a flat wall.
    let atNominal = QuickAccessCollapseSwipePolicy.interactiveCardDrop(distance: 120)
    let pastNominal = QuickAccessCollapseSwipePolicy.interactiveCardDrop(distance: 200)
    XCTAssertEqual(atNominal, QuickAccessCollapseSwipePolicy.maxDrop, accuracy: 0.001)
    XCTAssertGreaterThan(pastNominal, atNominal)
    XCTAssertLessThan(pastNominal, QuickAccessCollapseSwipePolicy.maxDrop + 12)
  }

  func testEdgeShelfLayout_triggerTabAndSidebarGrowToFitAndClampInsideScreen() throws {
    let strips = QuickAccessEdgePeekLayout.stripFrames(
      count: 2,
      position: .bottomRight,
      visibleFrame: visibleFrame,
      scale: 1
    )
    let triggerFrame = QuickAccessEdgePeekLayout.triggerTabWindowFrame(
      stripFrames: strips,
      position: .bottomRight,
      visibleFrame: visibleFrame
    )

    XCTAssertEqual(triggerFrame.maxX, visibleFrame.maxX)
    XCTAssertGreaterThan(triggerFrame.minY, strips[0].maxY - QuickAccessEdgePeekLayout.shadowInset)

    // Sidebar grows to fit short content and clamps cleanly for large decks.
    let compactSidebar = QuickAccessEdgePeekLayout.sidebarPanelFrame(
      itemCount: 1,
      position: .bottomRight,
      visibleFrame: visibleFrame
    )
    let tallSidebar = QuickAccessEdgePeekLayout.sidebarPanelFrame(
      itemCount: 14,
      position: .bottomRight,
      visibleFrame: visibleFrame
    )

    XCTAssertLessThan(compactSidebar.height, tallSidebar.height)
    XCTAssertLessThanOrEqual(
      tallSidebar.height,
      visibleFrame.height - QuickAccessEdgePeekLayout.sidebarVerticalMargin * 2
    )
    XCTAssertEqual(
      compactSidebar.maxX,
      visibleFrame.maxX - QuickAccessEdgePeekLayout.sidebarEdgeInset
    )

    // Even with 16 parked cards at 1.5x scale on a short screen, reserving trigger
    // space keeps every strip strictly clear of the Sidebar trigger button.
    let crowdedFrame = CGRect(x: 0, y: 40, width: 1440, height: 680)
    for position in QuickAccessPosition.allCases {
      let crowdedStrips = QuickAccessEdgePeekLayout.stripFrames(
        count: 16,
        position: position,
        visibleFrame: crowdedFrame,
        scale: 1.5,
        reservingTriggerSpace: true
      )
      let crowdedTriggerWindow = QuickAccessEdgePeekLayout.triggerTabWindowFrame(
        stripFrames: crowdedStrips,
        position: position,
        visibleFrame: crowdedFrame
      )
      let triggerButtonMinY = crowdedTriggerWindow.minY + QuickAccessEdgePeekLayout.shadowInset
      let triggerButtonMaxY = crowdedTriggerWindow.maxY - QuickAccessEdgePeekLayout.shadowInset

      if position == .bottomLeft || position == .bottomRight {
        let topStripMaxY = try XCTUnwrap(crowdedStrips.first?.maxY)
        XCTAssertLessThanOrEqual(
          topStripMaxY + QuickAccessEdgePeekLayout.triggerTabGap - 0.5,
          triggerButtonMinY,
          "Top strip overlapped trigger tab for \(position)"
        )
      } else {
        let bottomStripMinY = try XCTUnwrap(crowdedStrips.last?.minY)
        XCTAssertGreaterThanOrEqual(
          bottomStripMinY - QuickAccessEdgePeekLayout.triggerTabGap + 0.5,
          triggerButtonMaxY,
          "Bottom strip overlapped trigger tab for \(position)"
        )
      }
    }

    // Live 120Hz pull-out smoothly expands renderedVisibleWidth from resting toward hover width.
    let model = QuickAccessEdgePeekModel(item: makeItem(collapsed: true), isLeftSide: false, scale: 1)
    model.phase = .resting
    model.restoreSwipeProgress = 0.5
    let expectedMid = (QuickAccessEdgePeekLayout.restingVisibleWidth + QuickAccessEdgePeekLayout.hoverVisibleWidth) / 2
    XCTAssertEqual(model.renderedVisibleWidth, expectedMid, accuracy: 0.001)
  }

  func testEdgeShelfModel_progressiveDisclosureFiltersScreenshotsAndVideos() {
    let screenshot = makeItem(collapsed: true)
    let video = QuickAccessItem(
      id: UUID(),
      url: URL(fileURLWithPath: "/tmp/peek-video.mov"),
      thumbnail: NSImage(size: CGSize(width: 32, height: 20)),
      capturedAt: Date(),
      itemType: .video,
      duration: 14.2,
      isCollapsed: true
    )

    let imagesOnly = QuickAccessEdgeShelfModel(
      items: [screenshot],
      isLeftSide: false,
      dragDropEnabled: true
    )
    XCTAssertFalse(imagesOnly.hasMixedMedia)
    XCTAssertEqual(imagesOnly.filteredItems.count, 1)

    let mixed = QuickAccessEdgeShelfModel(
      items: [screenshot, video],
      isLeftSide: true,
      dragDropEnabled: true
    )
    XCTAssertTrue(mixed.hasMixedMedia)
    XCTAssertEqual(mixed.filteredItems.map(\.id), [screenshot.id, video.id])

    mixed.filter = .screenshots
    XCTAssertEqual(mixed.filteredItems.map(\.id), [screenshot.id])

    mixed.filter = .videos
    XCTAssertEqual(mixed.filteredItems.map(\.id), [video.id])
  }

  func testController_expandsAndCollapsesSidebarCleanly() throws {
    let screen = try XCTUnwrap(NSScreen.main ?? NSScreen.screens.first, "No screen available")
    let controller = QuickAccessEdgePeekController()
    defer { controller.closeAll() }

    let first = makeItem(collapsed: true)
    let second = QuickAccessItem(
      id: UUID(),
      url: URL(fileURLWithPath: "/tmp/peek-vid.mov"),
      thumbnail: NSImage(size: CGSize(width: 32, height: 20)),
      capturedAt: Date(),
      itemType: .video,
      duration: 8.0,
      isCollapsed: true
    )

    controller.sync(items: [first, second], position: .bottomRight, scale: 1, screen: screen)
    XCTAssertFalse(controller.isSidebarExpanded)
    XCTAssertNil(controller.sidebarWindow)

    controller.expandSidebar()
    XCTAssertTrue(controller.isSidebarExpanded)
    let sidebarWindow = try XCTUnwrap(controller.sidebarWindow)
    XCTAssertTrue(sidebarWindow.canBecomeKey, "The drawer's shortcuts need the keyboard")
    let dummyButton = NSButton(frame: NSRect(x: 0, y: 0, width: 20, height: 20))
    sidebarWindow.contentView?.addSubview(dummyButton)
    XCTAssertFalse(
      sidebarWindow.makeFirstResponder(dummyButton),
      "Edge Blade window must never focus subview controls with a blue macOS focus ring"
    )
    dummyButton.removeFromSuperview()

    // Draining all collapsed items automatically closes the sidebar.
    controller.sync(items: [], position: .bottomRight, scale: 1, screen: screen)
    XCTAssertFalse(controller.isSidebarExpanded)
  }

  func testController_collapseSidebarImmediatelyOrdersOutDrawerSynchronouslyForCapture() throws {
    let screen = try XCTUnwrap(NSScreen.main ?? NSScreen.screens.first, "No screen available")
    let controller = QuickAccessEdgePeekController()
    defer { controller.closeAll() }

    let first = makeItem(collapsed: true)
    let second = makeItem(collapsed: true)
    controller.sync(items: [first, second], position: .bottomRight, scale: 1, screen: screen)

    controller.expandSidebar()
    let sidebarWindow = try XCTUnwrap(controller.sidebarWindow)
    XCTAssertTrue(controller.isSidebarExpanded)
    XCTAssertTrue(sidebarWindow.isVisible)

    // Starting any capture must hide the drawer in 0ms without waiting for the 340ms spring.
    controller.collapseSidebarImmediately()
    XCTAssertFalse(controller.isSidebarExpanded)
    XCTAssertNil(controller.sidebarWindow)
    XCTAssertFalse(sidebarWindow.isVisible)
    XCTAssertEqual(controller.collapsedIDs, [first.id, second.id])
  }

  func testController_collapseSidebarImmediatelyAlsoEndsTheClosingAnimation() throws {
    let screen = try XCTUnwrap(NSScreen.main ?? NSScreen.screens.first, "No screen available")
    let controller = QuickAccessEdgePeekController()
    defer { controller.closeAll() }

    controller.sync(items: [makeItem(collapsed: true)], position: .bottomRight, scale: 1, screen: screen)
    controller.expandSidebar()
    let sidebarWindow = try XCTUnwrap(controller.sidebarWindow)

    controller.collapseSidebar()
    controller.collapseSidebarImmediately()
    XCTAssertFalse(sidebarWindow.isVisible, "A capture starting mid-close must not include the drawer")
  }

  // MARK: - Restore order

  func testCapacityPolicy_restoringTwoCardsIntoFullStackKeepsBoth() {
    let active = (0 ..< 4).map { _ in makeItem() }
    let restored = makeItem() // oldest capture, just brought back
    let restoring = makeItem(collapsed: true)
    let items = active + [restored, restoring]

    XCTAssertEqual(
      QuickAccessStackCapacityPolicy.activeItemIDToAutoCollapseOnRestore(
        in: items,
        restoringID: restoring.id,
        restoredIDs: [restored.id, restoring.id]
      ),
      active[3].id
    )
    XCTAssertEqual(
      QuickAccessStackCapacityPolicy.activeItemIDToAutoCollapseOnRestore(
        in: items,
        restoringID: restoring.id,
        restoredIDs: [restored.id, restoring.id],
        selectedIDs: [active[3].id]
      ),
      active[2].id
    )

    // Once every active card was restored, the earliest restore goes first.
    let allRestored = [active[1].id, active[0].id, active[2].id, active[3].id, restored.id]
    XCTAssertEqual(
      QuickAccessStackCapacityPolicy.activeItemIDToAutoCollapseOnRestore(
        in: items,
        restoringID: restoring.id,
        restoredIDs: allRestored
      ),
      active[1].id
    )
  }

  func testCapacityPolicy_evictBeforeInsertSparesDragSelection() {
    let active = (0 ..< 5).map { _ in makeItem() }
    XCTAssertEqual(
      QuickAccessStackCapacityPolicy.activeItemIDToEvictBeforeInsert(in: active, selectedIDs: [active[4].id]),
      active[3].id
    )
    XCTAssertEqual(
      QuickAccessStackCapacityPolicy.activeItemIDToEvictBeforeInsert(in: active, selectedIDs: Set(active.map(\.id))),
      active[4].id
    )
  }

  func testCapacityPolicy_restoreAllFillsFreeSlotsInDrawerOrder() {
    var parked = (0 ..< 4).map { _ in makeItem(collapsed: true) }
    for (index, sequence) in [2, 4, 1, 3].enumerated() {
      parked[index].collapsedSequence = UInt64(sequence)
    }
    let active = (0 ..< 5).map { _ in makeItem() }

    XCTAssertEqual(
      QuickAccessStackCapacityPolicy.itemIDsToRestoreAll(in: Array(active.prefix(3)) + parked),
      [parked[1].id, parked[3].id]
    )
    XCTAssertEqual(
      QuickAccessStackCapacityPolicy.itemIDsToRestoreAll(in: active + parked),
      [parked[1].id],
      "A full stack swaps in the newest parked card, not the newest capture"
    )
    XCTAssertEqual(QuickAccessStackCapacityPolicy.itemIDsToRestoreAll(in: active), [])
  }

  // MARK: - Phase-less scrolling & GIFs

  func testVerticalSwipe_ignoresPreciseScrollWithoutPhase() throws {
    var updates = 0
    let monitor = QuickAccessDragMonitorView(
      files: { [] },
      dismissDirection: 1,
      dragDropEnabled: true,
      twoFingerSwipeToDismissEnabled: false,
      swipeMode: .natural,
      swipeSensitivity: 1,
      onDragStarted: {},
      onDragEnded: { _ in },
      onSwipeChanged: { _ in },
      onSwipeEnded: { _, _ in },
      onVerticalSwipe: { _ in updates += 1 }
    )
    let window = NSWindow(
      contentRect: NSRect(x: 100, y: 100, width: 200, height: 200),
      styleMask: .borderless,
      backing: .buffered,
      defer: false
    )
    window.isReleasedWhenClosed = false
    defer { window.close() }
    monitor.frame = NSRect(x: 0, y: 0, width: 200, height: 200)
    window.contentView = monitor
    let point = NSPoint(x: window.frame.midX, y: window.frame.midY)

    func scroll(phase: Int64) throws {
      let event = try XCTUnwrap(CGEvent(
        scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: 20, wheel2: 0, wheel3: 0
      ))
      event.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
      event.setIntegerValueField(.scrollWheelEventScrollPhase, value: phase)
      try monitor.handleExternalScrollWheel(XCTUnwrap(NSEvent(cgEvent: event)), atScreenPoint: point)
    }

    for _ in 0 ..< 3 { try scroll(phase: 0) }
    XCTAssertEqual(updates, 0, "No end event will come, so the card would stay stuck mid-collapse")

    try scroll(phase: 1) // began
    XCTAssertGreaterThan(updates, 0)
  }

  func testItem_gifRecordingIsNotPlayable() {
    func video(_ name: String) -> QuickAccessItem {
      QuickAccessItem(url: URL(fileURLWithPath: "/tmp/\(name)"), thumbnail: NSImage(), duration: 2)
    }
    XCTAssertFalse(video("clip.GIF").isPlayableVideo)
    XCTAssertTrue(video("clip.mp4").isPlayableVideo)
    XCTAssertFalse(makeItem().isPlayableVideo)
  }

  // MARK: - Logical Corner-Head Stacking & Bezel-Molded Edge Blade

  func testEdgeStripOrdering_docksNewestCollapsedAtCornerHeadAndPushesOlderUpward() {
    var first = makeItem(collapsed: true)
    first.collapsedSequence = 1
    var second = makeItem(collapsed: true)
    second.collapsedSequence = 2
    var third = makeItem(collapsed: true)
    third.collapsedSequence = 3

    // QuickAccessManager stores newest-captured first, regardless of collapse order.
    let managerOrder = [third, first, second]

    // Bottom corner: index 0 is top-most, index count-1 is bottom-most corner anchor.
    // Newest collapsed (`third`, seq 3) must land at the bottom head slot (`last`),
    // pushing `first` (seq 1) and `second` (seq 2) upward.
    let bottomOrdered = QuickAccessStackCapacityPolicy.orderedEdgeStripItems(
      managerOrder,
      position: .bottomRight
    )
    XCTAssertEqual(bottomOrdered.map(\.id), [first.id, second.id, third.id])

    let bottomFrames = QuickAccessEdgePeekLayout.stripFrames(
      count: bottomOrdered.count,
      position: .bottomRight,
      visibleFrame: visibleFrame,
      scale: 1,
      reservingTriggerSpace: true
    )
    XCTAssertEqual(bottomFrames[2].minY, visibleFrame.minY + QuickAccessEdgePeekLayout.edgePadding)
    XCTAssertGreaterThan(bottomFrames[1].minY, bottomFrames[2].minY, "older card pushed above newest")
    XCTAssertGreaterThan(bottomFrames[0].minY, bottomFrames[1].minY, "oldest card pushed to top")

    // Top corner: index 0 is top-most corner anchor, so newest collapsed lands at index 0.
    let topOrdered = QuickAccessStackCapacityPolicy.orderedEdgeStripItems(
      managerOrder,
      position: .topLeft
    )
    XCTAssertEqual(topOrdered.map(\.id), [third.id, second.id, first.id])

    // Sidebar always ranks newest collapsed first (#1).
    let sidebarOrdered = QuickAccessStackCapacityPolicy.orderedSidebarItems(managerOrder)
    XCTAssertEqual(sidebarOrdered.map(\.id), [third.id, second.id, first.id])

    // Eviction at max capacity drops the oldest collapsed sequence (seq 1).
    let candidate = makeItem(collapsed: false)
    XCTAssertEqual(
      QuickAccessStackCapacityPolicy.collapsedItemIDToEvictBeforeCollapse(
        in: [candidate] + managerOrder,
        collapsingID: candidate.id,
        maxCollapsedItems: 3
      ),
      first.id
    )
  }

  func testEdgeBladeDrawer_shortDeckFitsItsCardsWithoutSlack() {
    typealias Layout = QuickAccessEdgePeekLayout
    let sizes = [CGSize(width: 1600, height: 1000), CGSize(width: 2400, height: 1000), CGSize(width: 600, height: 1200)]
    let heights = sizes.map(Layout.sidebarCardHeight(forMediaSize:))
    XCTAssertEqual(heights, [190, 127, 196], "Natural height, clamped for tall media")

    let frame = Layout.sidebarPanelFrame(
      itemCount: 3,
      position: .bottomRight,
      visibleFrame: visibleFrame,
      cardHeights: heights
    )
    let content = heights.reduce(0, +) + Layout.sidebarCardSpacing * 2
    XCTAssertEqual(
      frame.height,
      Layout.sidebarEarRadius * 2 + Layout.sidebarHeaderHeight + content + Layout.sidebarContentPadding
    )
  }

  func testEdgeBladeDrawer_hugsPhysicalBezelAndAdaptsLayoutAndSelection() {
    XCTAssertEqual(QuickAccessEdgePeekLayout.sidebarEdgeInset, 0, "Edge Blade sits 0pt flush with bezel")

    let rightBladeFrame = QuickAccessEdgePeekLayout.sidebarPanelFrame(
      itemCount: 6,
      position: .bottomRight,
      visibleFrame: visibleFrame
    )
    let leftBladeFrame = QuickAccessEdgePeekLayout.sidebarPanelFrame(
      itemCount: 6,
      position: .bottomLeft,
      visibleFrame: visibleFrame
    )
    let expectedFullHeight = visibleFrame.height - QuickAccessEdgePeekLayout.sidebarVerticalMargin * 2
    XCTAssertEqual(rightBladeFrame.height, expectedFullHeight, "6 items expand full height up to menu bar")
    XCTAssertEqual(
      QuickAccessEdgePeekLayout.sidebarPanelFrame(
        itemCount: 4,
        position: .bottomRight,
        visibleFrame: visibleFrame,
        preferFullStreamHeight: false
      ).height,
      expectedFullHeight,
      "4 items in Spotlight + 2x2 grid expand full height without clipping row 2"
    )
    XCTAssertEqual(
      QuickAccessEdgePeekLayout.sidebarPanelFrame(
        itemCount: 4,
        position: .bottomRight,
        visibleFrame: visibleFrame,
        preferFullStreamHeight: true
      ).height,
      expectedFullHeight,
      "4+ items in full stream mode also expand full height"
    )
    XCTAssertEqual(rightBladeFrame.maxX, visibleFrame.maxX)
    XCTAssertEqual(leftBladeFrame.minX, visibleFrame.minX)

    let rightHostWindowFrame = QuickAccessEdgePeekLayout.sidebarWindowFrame(
      forPanelFrame: rightBladeFrame,
      position: .bottomRight
    )
    let leftHostWindowFrame = QuickAccessEdgePeekLayout.sidebarWindowFrame(
      forPanelFrame: leftBladeFrame,
      position: .bottomLeft
    )
    XCTAssertEqual(rightHostWindowFrame.maxX, visibleFrame.maxX, "Right host window stays 0pt flush with bezel")
    XCTAssertEqual(leftHostWindowFrame.minX, visibleFrame.minX, "Left host window stays 0pt flush with bezel")
    XCTAssertEqual(
      rightHostWindowFrame.width,
      rightBladeFrame.width + QuickAccessEdgePeekLayout.sidebarShadowGutter
    )

    let sampleRect = CGRect(x: 0, y: 0, width: 316, height: 420)
    let rightPath = QuickAccessEdgeBladeShape(isLeftSide: false, earRadius: 16, innerCornerRadius: 22)
      .path(in: sampleRect)
    let leftPath = QuickAccessEdgeBladeShape(isLeftSide: true, earRadius: 16, innerCornerRadius: 22)
      .path(in: sampleRect)
    XCTAssertFalse(rightPath.isEmpty)
    XCTAssertFalse(leftPath.isEmpty)
    XCTAssertEqual(rightPath.boundingRect.maxX, sampleRect.maxX, accuracy: 0.5)
    XCTAssertEqual(leftPath.boundingRect.minX, sampleRect.minX, accuracy: 0.5)

    // 1-3 items default to full stream; 4+ items default to Spotlight Stage + 2-up Contact Sheet.
    let twoItems = (0 ..< 2).map { _ in makeItem(collapsed: true) }
    let fiveItems = (0 ..< 5).map { _ in makeItem(collapsed: true) }

    let smallModel = QuickAccessEdgeShelfModel(items: twoItems, isLeftSide: false, dragDropEnabled: true)
    XCTAssertEqual(smallModel.layoutMode, .stream)

    let deckModel = QuickAccessEdgeShelfModel(items: fiveItems, isLeftSide: false, dragDropEnabled: true)
    XCTAssertEqual(deckModel.layoutMode, .spotlightGrid)
    XCTAssertEqual(deckModel.selectedItem?.id, fiveItems[0].id)

    deckModel.moveSelection(by: 1)
    XCTAssertEqual(deckModel.selectedItem?.id, fiveItems[1].id)
    deckModel.moveSelection(by: -5)
    XCTAssertEqual(deckModel.selectedItem?.id, fiveItems[0].id, "clamps at start")
    deckModel.moveSelection(by: 99)
    XCTAssertEqual(deckModel.selectedItem?.id, fiveItems[4].id, "clamps at end")

    deckModel.toggleLayoutMode()
    XCTAssertEqual(deckModel.layoutMode, .stream)
  }
}
