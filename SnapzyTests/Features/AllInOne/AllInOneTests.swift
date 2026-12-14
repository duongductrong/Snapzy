//
//  AllInOneTests.swift
//  SnapzyTests
//
//  Unit tests for All-in-One Capture Mode models, configuration store,
//  aspect-ratio/exact-size/nudge math, dual-piece HUD placement, deep links, and TOML config.
//

import AppKit
import CoreGraphics
import Foundation
import XCTest
@testable import Snapzy

final class AllInOneTests: XCTestCase {

  // MARK: - Models & Normalization

  func testDefaultConfigurationMatchesExpectedCoreDefaults() {
    let config = AllInOneConfiguration.default

    XCTAssertEqual(config.displayStyle, .iconAndLabel)
    XCTAssertEqual(config.entryMode, .drawSelectionFirst)
    XCTAssertEqual(config.recordBehavior, .openRecordingControls)
    XCTAssertEqual(config.doubleClickAction, .none)
    XCTAssertNil(config.primaryReturnAction)
    XCTAssertTrue(config.showsTargetScopeSwitcher)
    XCTAssertTrue(config.showsPrecisionPill)
    XCTAssertTrue(config.showsOverflowMenu)
    XCTAssertTrue(config.rememberLastArea)

    XCTAssertEqual(
      config.visibleEntries.map(\.kind),
      [.screenshot, .recordVideo, .recordGIF, .scrollingCapture, .captureText]
    )
    XCTAssertEqual(config.entries.count, AllInOneActionKind.allCases.count)
    XCTAssertEqual(config.resolvedReturnAction, .screenshot)
  }

  func testNormalizationAppendsMissingCasesDeduplicatesAndGuardsAtLeastOneVisible() {
    let partial = AllInOneConfiguration(
      entries: [
        AllInOneActionEntry(kind: .recordVideo, isVisible: false, accelerator: " r "),
        AllInOneActionEntry(kind: .recordVideo, isVisible: false, accelerator: "X"),
        AllInOneActionEntry(kind: .screenshot, isVisible: false, accelerator: "invalid"),
      ],
      displayStyle: .iconOnly,
      entryMode: .restoreLastSelection,
      recordBehavior: .startImmediately,
      doubleClickAction: .copyImage,
      primaryReturnAction: nil,
      showsTargetScopeSwitcher: true,
      showsPrecisionPill: false,
      showsOverflowMenu: true,
      rememberLastArea: true,
      dimensionUnit: .pixels
    )

    let normalized = partial.normalized()
    XCTAssertEqual(normalized.entries.count, AllInOneActionKind.allCases.count)
    XCTAssertEqual(normalized.entries.first?.kind, .recordVideo)
    XCTAssertEqual(normalized.entries.first?.accelerator, "R")
    XCTAssertNil(normalized.entries[1].accelerator)
    XCTAssertTrue(normalized.visibleEntries.count >= 1)

    // Hide every single entry -> normalization restores first entry visible
    var allHidden = AllInOneConfiguration.default
    allHidden.entries = allHidden.entries.map { AllInOneActionEntry(kind: $0.kind, isVisible: false, accelerator: $0.accelerator) }
    let recovered = allHidden.normalized()
    XCTAssertEqual(recovered.visibleEntries.count, 1)
    XCTAssertEqual(recovered.visibleEntries.first?.kind, recovered.entries.first?.kind)
  }

  func testAcceleratorLookupAndConflictDetection() {
    let config = AllInOneConfiguration.default
    XCTAssertEqual(config.action(forAcceleratorKey: "r"), .recordVideo)
    XCTAssertEqual(config.action(forAcceleratorKey: "G"), .recordGIF)
    XCTAssertEqual(config.action(forAcceleratorKey: "S"), .scrollingCapture)
    XCTAssertEqual(config.action(forAcceleratorKey: "T"), .captureText)
    // Overflow item works when overflow menu is enabled
    XCTAssertEqual(config.action(forAcceleratorKey: "C"), .copyImage)

    // Scope switcher reserves A and F
    XCTAssertTrue(config.hasAcceleratorConflict("A", for: .screenshot))
    XCTAssertTrue(config.hasAcceleratorConflict("F", for: .screenshot))
    XCTAssertTrue(config.hasAcceleratorConflict("R", for: .screenshot))
    XCTAssertFalse(config.hasAcceleratorConflict("R", for: .recordVideo))
  }

  func testCapabilitySupportMatrix() {
    XCTAssertTrue(AllInOneActionKind.scrollingCapture.isSupported(for: .area, spansMultipleDisplays: false))
    XCTAssertTrue(AllInOneActionKind.scrollingCapture.isSupported(for: .window, spansMultipleDisplays: false))
    XCTAssertFalse(AllInOneActionKind.scrollingCapture.isSupported(for: .fullscreen, spansMultipleDisplays: false))
    XCTAssertFalse(AllInOneActionKind.scrollingCapture.isSupported(for: .area, spansMultipleDisplays: true))

    XCTAssertTrue(AllInOneActionKind.objectCutout.isSupported(for: .area, spansMultipleDisplays: false, isMacOS14OrNewer: true))
    XCTAssertFalse(AllInOneActionKind.objectCutout.isSupported(for: .area, spansMultipleDisplays: false, isMacOS14OrNewer: false))
  }

  // MARK: - Configuration Store Persistence

  @MainActor
  func testConfigurationStorePersistsAndEnforcesLastVisibleGuardrail() {
    let suiteName = "com.snapzy.tests.allInOne.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suiteName)!
    addTeardownBlock { defaults.removePersistentDomain(forName: suiteName) }

    let store = AllInOneConfigurationStore(defaults: defaults)
    store.setDisplayStyle(.iconAndKeycap)
    store.setEntryMode(.restoreLastSelection)
    store.setRecordBehavior(.startImmediately)
    store.setDoubleClickAction(.copyImage)
    store.setAccelerator("R", for: .copyImage) // steals R from recordVideo cleanly
    store.moveAction(from: IndexSet(integer: 0), to: 3)

    // Hide all but one visible action
    for kind in store.visibleEntries.dropFirst().map(\.kind) {
      store.setVisible(kind, visible: false)
    }
    let lastVisible = store.visibleEntries.first!.kind
    XCTAssertFalse(store.canHide(lastVisible))
    store.setVisible(lastVisible, visible: false)
    XCTAssertTrue(store.isVisible(lastVisible))

    // Reload from same defaults suite
    let reloaded = AllInOneConfigurationStore(defaults: defaults)
    XCTAssertEqual(reloaded.configuration.displayStyle, .iconAndKeycap)
    XCTAssertEqual(reloaded.configuration.entryMode, .restoreLastSelection)
    XCTAssertEqual(reloaded.configuration.recordBehavior, .startImmediately)
    XCTAssertEqual(reloaded.configuration.doubleClickAction, .copyImage)
    XCTAssertEqual(reloaded.entry(for: .copyImage).accelerator, "R")
    XCTAssertNil(reloaded.entry(for: .recordVideo).accelerator)
    XCTAssertEqual(reloaded.visibleEntries.map(\.kind), [lastVisible])

    reloaded.resetToDefaults()
    XCTAssertEqual(reloaded.configuration, .default)
  }

  // MARK: - Geometry Math (Aspect Ratio, Exact Size, Nudging)

  func testAspectLockedResizePreservesRatioAcrossHandles() {
    let desktop = CGRect(x: 0, y: 0, width: 1920, height: 1080)
    let start = CGRect(x: 400, y: 300, width: 320, height: 180) // 16:9
    let ratio: CGFloat = 16.0 / 9.0

    let handles: [RecordingResizeHandle] = [.topLeft, .top, .topRight, .left, .right, .bottomLeft, .bottom, .bottomRight]
    for handle in handles {
      let delta = CGPoint(x: 80, y: 45)
      let resized = AllInOneRectMath.resizedRect(
        from: start,
        handle: handle,
        delta: delta,
        minSize: 16,
        aspectRatio: ratio,
        desktopFrame: desktop
      )
      XCTAssertEqual(resized.width / resized.height, ratio, accuracy: 0.02, "Ratio drifted for handle \(handle)")
      XCTAssertTrue(desktop.contains(resized), "Resized rect escaped desktop for handle \(handle)")
    }
  }

  func testApplyExactSizeCentersAndClampsToDesktop() {
    let desktop = CGRect(x: -1440, y: 0, width: 1440, height: 900)
    let start = CGRect(x: -800, y: 400, width: 200, height: 200)

    let resized = AllInOneRectMath.applyExactSize(
      width: 600,
      height: 400,
      to: start,
      desktopFrame: desktop
    )
    XCTAssertEqual(resized.width, 600, accuracy: 0.5)
    XCTAssertEqual(resized.height, 400, accuracy: 0.5)
    XCTAssertEqual(resized.midX, start.midX, accuracy: 1.0)
    XCTAssertEqual(resized.midY, start.midY, accuracy: 1.0)
    XCTAssertTrue(desktop.contains(resized))

    // Oversized input clamps safely to desktop bounds
    let clamped = AllInOneRectMath.applyExactSize(
      width: 5000,
      height: 5000,
      to: start,
      desktopFrame: desktop
    )
    XCTAssertEqual(clamped.width, desktop.width)
    XCTAssertEqual(clamped.height, desktop.height)
    XCTAssertEqual(clamped.origin, desktop.origin)
  }

  func testArrowNudgeMovesAndResizesWithinDesktop() {
    let desktop = CGRect(x: 0, y: 0, width: 1440, height: 900)
    let start = CGRect(x: 100, y: 100, width: 300, height: 200)

    let moved = AllInOneRectMath.nudgedRect(start, dx: 10, dy: -10, isResize: false, desktopFrame: desktop)
    XCTAssertEqual(moved, CGRect(x: 110, y: 90, width: 300, height: 200))

    let resized = AllInOneRectMath.nudgedRect(start, dx: 20, dy: 0, isResize: true, desktopFrame: desktop)
    XCTAssertEqual(resized, CGRect(x: 100, y: 100, width: 320, height: 200))

    // Clamping at left boundary
    let clampedLeft = AllInOneRectMath.nudgedRect(
      CGRect(x: 5, y: 100, width: 300, height: 200),
      dx: -20,
      dy: 0,
      isResize: false,
      desktopFrame: desktop
    )
    XCTAssertEqual(clampedLeft.minX, 0)
  }

  // MARK: - Unified Twin-Pod HUD Placement

  func testActionBarPlacesBelowFlipsAboveAndTucksInsideForFullscreen() {
    let screen = CGRect(x: 0, y: 40, width: 1440, height: 835) // respects Dock & Menu Bar
    let barSize = CGSize(width: 680, height: 58)

    // 1. Plenty of space below -> sits centered below selection
    let midRect = CGRect(x: 400, y: 300, width: 500, height: 300)
    let belowOrigin = AllInOneToolbarPlacement.actionBarOrigin(
      barSize: barSize,
      anchorRect: midRect,
      screenFrame: screen
    )
    XCTAssertLessThan(belowOrigin.y + barSize.height, midRect.minY)
    XCTAssertEqual(belowOrigin.x, midRect.midX - barSize.width / 2, accuracy: 1)

    // 2. Near bottom Dock -> flips cleanly above selection
    let bottomRect = CGRect(x: 400, y: 50, width: 500, height: 200)
    let aboveOrigin = AllInOneToolbarPlacement.actionBarOrigin(
      barSize: barSize,
      anchorRect: bottomRect,
      screenFrame: screen
    )
    XCTAssertGreaterThan(aboveOrigin.y, bottomRect.maxY)

    // 3. Fullscreen selection -> tucks neatly inside bottom edge
    let fullOrigin = AllInOneToolbarPlacement.actionBarOrigin(
      barSize: barSize,
      anchorRect: screen,
      screenFrame: screen
    )
    XCTAssertGreaterThanOrEqual(fullOrigin.y, screen.minY)
    XCTAssertLessThanOrEqual(fullOrigin.y + barSize.height, screen.maxY)
  }

  // MARK: - Deep Link & TOML Round-Trip

  func testDeepLinkParsesAllInOneRoutes() {
    let urls = [
      "snapzy://capture/all-in-one",
      "snapzy://capture/allinone",
      "snapzy://capture/aio",
      "snapzy://all-in-one",
      "snapzy://allinone",
    ]
    for raw in urls {
      let url = URL(string: raw)!
      XCTAssertEqual(SnapzyDeepLinkAction(url: url), .captureAllInOne, "Failed to parse \(raw)")
    }
  }

  @MainActor
  func testTOMLConfigurationRoundTripForAllInOne() throws {
    let suiteA = "com.snapzy.tests.allInOne.tomlA.\(UUID().uuidString)"
    let suiteB = "com.snapzy.tests.allInOne.tomlB.\(UUID().uuidString)"
    let defaultsA = UserDefaults(suiteName: suiteA)!
    let defaultsB = UserDefaults(suiteName: suiteB)!
    addTeardownBlock {
      defaultsA.removePersistentDomain(forName: suiteA)
      defaultsB.removePersistentDomain(forName: suiteB)
    }

    var custom = AllInOneConfiguration.default
    custom.displayStyle = .iconOnly
    custom.entryMode = .restoreLastSelection
    custom.recordBehavior = .startImmediately
    custom.doubleClickAction = .annotate
    custom.primaryReturnAction = .recordVideo
    custom.showsTargetScopeSwitcher = false
    custom.showsPrecisionPill = false
    custom.dimensionUnit = .pixels
    let encoded = try JSONEncoder().encode(custom)
    defaultsA.set(encoded, forKey: PreferencesKeys.allInOneConfiguration)

    let exportedTOML = SnapzyConfigurationExporter.exportTOML(defaults: defaultsA)
    XCTAssertTrue(exportedTOML.contains("[capture.all_in_one]"))
    XCTAssertTrue(exportedTOML.contains(#"display_style = "iconOnly""#))
    XCTAssertTrue(exportedTOML.contains(#"record_behavior = "startImmediately""#))
    XCTAssertTrue(exportedTOML.contains(#"double_click_action = "annotate""#))

    let result = SnapzyConfigurationImporter.importTOML(exportedTOML, defaults: defaultsB)
    XCTAssertFalse(result.hasErrors, "TOML import errors: \(result.issues.map(\.message))")

    let importedData = try XCTUnwrap(defaultsB.data(forKey: PreferencesKeys.allInOneConfiguration))
    let imported = try JSONDecoder().decode(AllInOneConfiguration.self, from: importedData)
    XCTAssertEqual(imported.displayStyle, .iconOnly)
    XCTAssertEqual(imported.entryMode, .restoreLastSelection)
    XCTAssertEqual(imported.recordBehavior, .startImmediately)
    XCTAssertEqual(imported.doubleClickAction, .annotate)
    XCTAssertEqual(imported.primaryReturnAction, .recordVideo)
    XCTAssertFalse(imported.showsTargetScopeSwitcher)
    XCTAssertFalse(imported.showsPrecisionPill)
    XCTAssertEqual(imported.dimensionUnit, .pixels)
  }

  // MARK: - W×H Inline Input Layout Stability

  @MainActor
  func testEditingDimensionsCausesNoToolbarLayoutShift() throws {
    try skipIfRunningInCI("Requires AppKit window server for NSHostingView layout measurement")
    let suiteName = "com.snapzy.tests.allInOne.layoutShift.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suiteName)!
    addTeardownBlock { defaults.removePersistentDomain(forName: suiteName) }

    let store = AllInOneConfigurationStore(defaults: defaults)
    let anchorRect = CGRect(x: 300, y: 300, width: 842, height: 516)
    let state = AllInOneSessionState(target: .rect(anchorRect))

    let window = AllInOneActionBarWindow(
      anchorRect: anchorRect,
      state: state,
      store: store,
      onSelectScope: { _ in },
      onExecuteAction: { _ in },
      onApplySize: { _, _ in },
      onSelectAspectPreset: { _ in },
      onToggleAspectLock: {},
      onCenterOnDisplay: {},
      onRecallLastArea: {},
      onInteractiveFocusChanged: { _ in },
      onOpenCustomize: {}
    )
    defer { window.close() }
    window.orderFrontRegardless()

    for style in AllInOneDisplayStyle.allCases {
      store.setDisplayStyle(style)
      RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.15))
      window.refreshLayout(animated: false)
      RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))

      let idleFrame = window.frame
      let idleFitting = window.contentView?.fittingSize ?? .zero

      for field in [AllInOneDimensionField.width, AllInOneDimensionField.height] {
        state.editingDimensionField = field
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.15))
        window.refreshLayout(animated: false)
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))

        let editingFrame = window.frame
        let editingFitting = window.contentView?.fittingSize ?? .zero

        XCTAssertEqual(
          editingFitting.width,
          idleFitting.width,
          accuracy: 0.01,
          "Style \(style) (\(field)): fitting width shifted from \(idleFitting.width) to \(editingFitting.width)"
        )
        XCTAssertEqual(
          editingFitting.height,
          idleFitting.height,
          accuracy: 0.01,
          "Style \(style) (\(field)): fitting height shifted from \(idleFitting.height) to \(editingFitting.height)"
        )
        XCTAssertEqual(
          editingFrame,
          idleFrame,
          "Style \(style) (\(field)): window frame shifted from \(idleFrame) to \(editingFrame)"
        )
      }

      // Toggling pt <-> px and varying digit counts must also keep bar geometry invariant.
      store.setDimensionUnit(.pixels)
      state.updateTarget(.rect(CGRect(x: 300, y: 300, width: 5120, height: 2160)))
      RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.15))
      window.refreshLayout(animated: false)

      let pixelFitting = window.contentView?.fittingSize ?? .zero
      XCTAssertEqual(
        pixelFitting.width,
        idleFitting.width,
        accuracy: 0.01,
        "Style \(style): px/5-digit width shifted from \(idleFitting.width) to \(pixelFitting.width)"
      )
      XCTAssertEqual(
        pixelFitting.height,
        idleFitting.height,
        accuracy: 0.01,
        "Style \(style): px/5-digit height shifted from \(idleFitting.height) to \(pixelFitting.height)"
      )

      state.editingDimensionField = nil
      store.setDimensionUnit(.points)
      state.updateTarget(.rect(anchorRect))
      RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.1))
    }

    // With precision pill hidden, overflow menu folds into Pod 1 and toggles width cleanly.
    store.setDisplayStyle(.iconAndLabel)
    store.setShowsPrecisionPill(false)
    store.setShowsOverflowMenu(true)
    RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.15))
    window.refreshLayout(animated: false)
    let singlePodWithMoreWidth = window.contentView?.fittingSize.width ?? 0

    store.setShowsOverflowMenu(false)
    RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.15))
    window.refreshLayout(animated: false)
    let singlePodWithoutMoreWidth = window.contentView?.fittingSize.width ?? 0

    XCTAssertGreaterThan(singlePodWithMoreWidth, singlePodWithoutMoreWidth)
  }
}
