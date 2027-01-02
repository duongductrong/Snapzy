//
//  QuickAccessSwipeMotionTests.swift
//  SnapzyTests
//
//  Unit tests for Quick Access horizontal swipe runway placement, click-through
//  isolation, 120Hz trackpad continuation deltas, fluid throw kinematics, and
//  threshold haptic hysteresis.
//

import AppKit
@testable import Snapzy
import XCTest

@MainActor
final class QuickAccessSwipeMotionTests: XCTestCase {
  func testSwipeRunway_keepsRestingCardColumnIdenticalAcrossAllCornersAndScales() throws {
    let screen = try XCTUnwrap(NSScreen.main ?? NSScreen.screens.first, "No screen available")
    let panelPadding: CGFloat = 20
    let scales: [CGFloat] = [0.5, 1.0, 1.5]

    for scale in scales {
      let compactWidth = QuickAccessLayout.panelWidth(scale: scale, includeSwipeRunway: false)
      let expandedWidth = QuickAccessLayout.panelWidth(scale: scale, includeSwipeRunway: true)
      let runway = QuickAccessLayout.swipeRunway(scale)
      let panelHeight: CGFloat = 520

      let compactSize = CGSize(width: compactWidth, height: panelHeight)
      let expandedSize = CGSize(width: expandedWidth, height: panelHeight)

      for position in QuickAccessPosition.allCases {
        let compactOrigin = position.calculateOrigin(
          for: compactSize,
          on: screen,
          padding: panelPadding
        )
        let expandedOrigin = position.calculateOrigin(
          for: expandedSize,
          on: screen,
          padding: panelPadding,
          horizontalRunway: runway
        )

        // The resting card column starts `runway` points inside the expanded panel.
        XCTAssertEqual(
          expandedOrigin.x + runway,
          compactOrigin.x,
          accuracy: 0.001,
          "Resting card column X drifted for \(position) at scale \(scale)"
        )
        XCTAssertEqual(expandedOrigin.y, compactOrigin.y, accuracy: 0.001)

        // Slide-in / slide-out travel vector must remain unchanged.
        let compactOffscreen = position.offscreenOrigin(
          for: compactSize,
          on: screen,
          padding: panelPadding
        )
        let expandedOffscreen = position.offscreenOrigin(
          for: expandedSize,
          on: screen,
          padding: panelPadding,
          horizontalRunway: runway
        )
        XCTAssertEqual(
          expandedOffscreen.x - expandedOrigin.x,
          compactOffscreen.x - compactOrigin.x,
          accuracy: 0.001,
          "Slide distance drifted for \(position) at scale \(scale)"
        )

        // Full throw distance plus shadow clearance must stay strictly inside panel bounds.
        let cardWidth = QuickAccessLayout.scaledCardWidth(scale)
        let throwDistance = QuickAccessSwipeMotion.throwDistance(cardWidth: cardWidth)
        let shadowClearance: CGFloat = 12
        let halfRunwayBudget = QuickAccessLayout.containerPadding + runway
        XCTAssertLessThan(
          throwDistance + shadowClearance,
          halfRunwayBudget,
          "Thrown card would clip panel edge at scale \(scale)"
        )
      }
    }
  }

  func testQuickAccessPanel_passesClicksThroughHorizontalSwipeRunways() {
    let scale: CGFloat = 1.0
    let runway = QuickAccessLayout.swipeRunway(scale)
    let panelWidth = QuickAccessLayout.panelWidth(scale: scale, includeSwipeRunway: true)
    let panelHeight =
      QuickAccessLayout.scaledCardHeight(scale) * 5
        + QuickAccessLayout.cardSpacing * 4
        + QuickAccessLayout.containerPadding * 2

    let panel = QuickAccessPanel(
      contentRect: NSRect(x: 200, y: 100, width: panelWidth, height: panelHeight)
    )
    defer { panel.close() }

    panel.updatePassthroughRegion(itemCount: 1, scale: scale, horizontalRunway: runway)

    let cardColumnMidX = panel.frame.midX
    let cardMidY = panel.frame.minY + 60
    let cardsTop = panel.frame.minY + QuickAccessLayout.cardHeight + QuickAccessLayout.containerPadding * 2

    // Inside resting card column: interactive and accepts clicks.
    XCTAssertTrue(panel.containsInteractivePoint(NSPoint(x: cardColumnMidX, y: cardMidY)))
    XCTAssertFalse(panel.shouldPassMouseThrough(at: NSPoint(x: cardColumnMidX, y: cardMidY)))
    // Approaching card column from below (#698): already accepts clicks.
    XCTAssertFalse(panel.shouldPassMouseThrough(at: NSPoint(x: cardColumnMidX, y: panel.frame.minY - 12)))

    // Left and right swipe runways: must pass mouse clicks through to apps behind.
    let leftRunwayPoint = NSPoint(x: panel.frame.minX + runway - 8, y: cardMidY)
    let rightRunwayPoint = NSPoint(x: panel.frame.maxX - runway + 8, y: cardMidY)
    XCTAssertFalse(panel.containsInteractivePoint(leftRunwayPoint))
    XCTAssertFalse(panel.containsInteractivePoint(rightRunwayPoint))
    XCTAssertTrue(panel.shouldPassMouseThrough(at: leftRunwayPoint))
    XCTAssertTrue(panel.shouldPassMouseThrough(at: rightRunwayPoint))

    // Empty area above card stack: passes through everywhere.
    XCTAssertTrue(panel.shouldPassMouseThrough(at: NSPoint(x: cardColumnMidX, y: cardsTop + 2)))
  }

  func testContinuingHorizontalDelta_preservesSubHalfPointSamplesOnceLatched() {
    // Before latching, sub-0.5pt micro-deltas do not claim axis ownership.
    XCTAssertNil(
      QuickAccessTrackpadSwipeHelpers.horizontalDelta(
        scrollingDeltaX: 0.3,
        scrollingDeltaY: 0,
        hasPreciseScrollingDeltas: true,
        sensitivityMultiplier: 1.0
      )
    )

    // Once latched horizontally, 120Hz sub-0.5pt deltas accumulate smoothly without drops.
    let continuing = QuickAccessTrackpadSwipeHelpers.continuingHorizontalDelta(
      scrollingDeltaX: 0.3,
      hasPreciseScrollingDeltas: true,
      sensitivityMultiplier: 1.5
    )
    XCTAssertEqual(continuing ?? 0, 0.45, accuracy: 0.0001)
    XCTAssertNil(
      QuickAccessTrackpadSwipeHelpers.continuingHorizontalDelta(
        scrollingDeltaX: 0.3,
        hasPreciseScrollingDeltas: false,
        sensitivityMultiplier: 1.0
      )
    )
  }

  func testVisualOffset_tracksOneToOnePastThresholdAndBoundsExtremeDragsInsideRunway() {
    let scales: [CGFloat] = [0.5, 1.0, 1.5]

    for scale in scales {
      let cardWidth = QuickAccessLayout.scaledCardWidth(scale)
      let halfRunwayBudget = QuickAccessLayout.containerPadding + QuickAccessLayout.swipeRunway(scale)

      // 1:1 tracking across and past the 80pt commit threshold.
      XCTAssertEqual(
        QuickAccessSwipeMotion.visualOffset(
          forLiveTranslation: 85,
          cardWidth: cardWidth,
          isActionEnabled: true
        ),
        85,
        accuracy: 0.001
      )
      XCTAssertEqual(
        QuickAccessSwipeMotion.visualOffset(
          forLiveTranslation: -85,
          cardWidth: cardWidth,
          isActionEnabled: true
        ),
        -85,
        accuracy: 0.001
      )

      // Extreme trackpad drag stays unclipped inside the panel runway.
      let extremeOffset = QuickAccessSwipeMotion.visualOffset(
        forLiveTranslation: 1200,
        cardWidth: cardWidth,
        isActionEnabled: true
      )
      XCTAssertLessThan(extremeOffset + 12, halfRunwayBudget)

      // Disabled action rubber-bands well below the 80pt commit threshold.
      let disabledOffset = QuickAccessSwipeMotion.visualOffset(
        forLiveTranslation: 240,
        cardWidth: cardWidth,
        isActionEnabled: false
      )
      XCTAssertGreaterThan(disabledOffset, 0)
      XCTAssertLessThan(disabledOffset, 30)
    }
  }

  func testCardOpacity_preservesCrispDeadbandAndFadesSmoothly() {
    let cardWidth: CGFloat = 180

    // Deadband keeps preview 100% opaque at rest and during initial swipe.
    for offset: CGFloat in [0, 10, -18, 22] {
      XCTAssertEqual(
        QuickAccessSwipeMotion.cardOpacity(
          offset: offset,
          cardWidth: cardWidth,
          isDismissing: false,
          isCollapseMotion: false,
          isDragging: false,
          reduceMotion: false
        ),
        1.0,
        accuracy: 0.0001
      )
    }

    // Remains vibrant (> 0.80) at the 80pt threshold instead of washing out linearly.
    let thresholdOpacity = QuickAccessSwipeMotion.cardOpacity(
      offset: 80,
      cardWidth: cardWidth,
      isDismissing: false,
      isCollapseMotion: false,
      isDragging: false,
      reduceMotion: false
    )
    XCTAssertGreaterThan(thresholdOpacity, 0.80)
    XCTAssertLessThan(thresholdOpacity, 1.0)

    // Collapse motion and Reduce Motion preserve full opacity; dismissing reaches 0.
    XCTAssertEqual(
      QuickAccessSwipeMotion.cardOpacity(
        offset: 140,
        cardWidth: cardWidth,
        isDismissing: false,
        isCollapseMotion: true,
        isDragging: false,
        reduceMotion: false
      ),
      1.0
    )
    XCTAssertEqual(
      QuickAccessSwipeMotion.cardOpacity(
        offset: 140,
        cardWidth: cardWidth,
        isDismissing: true,
        isCollapseMotion: false,
        isDragging: false,
        reduceMotion: false
      ),
      0.0
    )
  }

  func testScaleAndThrowVelocity_areRefinedAndBounded() {
    let cardWidth: CGFloat = 180

    XCTAssertEqual(QuickAccessSwipeMotion.cardScale(offset: 0, cardWidth: cardWidth, isDismissing: false), 1.0)
    XCTAssertEqual(
      QuickAccessSwipeMotion.cardScale(offset: 180, cardWidth: cardWidth, isDismissing: false),
      0.984,
      accuracy: 0.0001
    )
    XCTAssertEqual(QuickAccessSwipeMotion.cardScale(offset: 180, cardWidth: cardWidth, isDismissing: true), 0.95)

    // Fast forward flick seeds positive spring velocity; opposing velocity clamps to 0.
    let fastFlick = QuickAccessSwipeMotion.normalizedThrowVelocity(
      releaseVelocity: 900,
      currentOffset: 90,
      targetOffset: 220
    )
    XCTAssertGreaterThan(fastFlick, 5)
    XCTAssertLessThanOrEqual(fastFlick, 18)

    let opposingFlick = QuickAccessSwipeMotion.normalizedThrowVelocity(
      releaseVelocity: -400,
      currentOffset: 90,
      targetOffset: 220
    )
    XCTAssertEqual(opposingFlick, 0)
  }

  func testHapticGate_usesHysteresisAndDirectionReversalWithoutChatter() {
    var gate = QuickAccessSwipeHapticGate()

    XCTAssertFalse(gate.update(offset: 40, isActionEnabled: true))
    XCTAssertFalse(gate.update(offset: 80, isActionEnabled: true))
    // Crossing above 80pt triggers once.
    XCTAssertTrue(gate.update(offset: 81, isActionEnabled: true))
    XCTAssertEqual(gate.armedDirection, .right)

    // Hovering around the 80pt threshold must not chatter.
    XCTAssertFalse(gate.update(offset: 95, isActionEnabled: true))
    XCTAssertFalse(gate.update(offset: 70, isActionEnabled: true))
    XCTAssertFalse(gate.update(offset: 85, isActionEnabled: true))

    // Pulling back below 64pt disarms so crossing > 80pt again fires cleanly.
    XCTAssertFalse(gate.update(offset: 60, isActionEnabled: true))
    XCTAssertNil(gate.armedDirection)
    XCTAssertTrue(gate.update(offset: 84, isActionEnabled: true))

    // Direct reversal to opposite side past threshold re-arms and fires.
    XCTAssertTrue(gate.update(offset: -86, isActionEnabled: true))
    XCTAssertEqual(gate.armedDirection, .left)

    // Disabled actions never arm or fire.
    gate.reset()
    XCTAssertFalse(gate.update(offset: 120, isActionEnabled: false))
    XCTAssertNil(gate.armedDirection)
  }

  func testPreviewAction_accountsForEdgeCollapseOverride() {
    let resolver = QuickAccessSwipeResolver(
      leftAction: .copy,
      rightAction: .delete,
      hideCardWhenWindowOpen: true,
      collapsesTowardEdge: true,
      edgeDirection: 1
    )

    XCTAssertNil(resolver.previewAction(forTranslation: 0))
    XCTAssertEqual(resolver.previewAction(forTranslation: -50), .copy)
    XCTAssertEqual(resolver.previewAction(forTranslation: 50), .collapseToEdge)
  }
}
