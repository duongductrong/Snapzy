//
//  AllInOneTests.swift
//  SnapzyTests
//
//  Unit tests for All-in-One Capture Mode models, configuration store,
//  aspect-ratio/exact-size/nudge math, dual-piece HUD placement, deep links, and TOML config.
//

import AppKit
import Carbon.HIToolbox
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

  func testOptionResizeKeepsCenterAndFollowsEachHandle() {
    let start = CGRect(x: 200, y: 160, width: 120, height: 80)
    let deltas: [(RecordingResizeHandle, CGFloat, CGFloat)] = [
      (.topLeft, -10, 5), (.top, 0, 5), (.topRight, 10, 5),
      (.left, -10, 0), (.right, 10, 0),
      (.bottomLeft, -10, -5), (.bottom, 0, -5), (.bottomRight, 10, -5),
    ]
    for (handle, dx, dy) in deltas {
      let delta = CGPoint(x: dx, y: dy)
      let centered = AllInOneRectMath.resizedRect(from: start, handle: handle, delta: delta, fromCenter: true)
      XCTAssertEqual(centered, start.insetBy(dx: -abs(dx), dy: -abs(dy)), "\(handle)")

      let ordinary = AllInOneRectMath.resizedRect(from: start, handle: handle, delta: delta)
      XCTAssertEqual(ordinary.width, start.width + abs(dx))
      XCTAssertEqual(ordinary.height, start.height + abs(dy))
    }
  }

  func testOptionResizeRespectsAspectMinimumAndNearestDesktopEdge() {
    let desktop = CGRect(x: -1200, y: -100, width: 1200, height: 900)
    let start = CGRect(x: -1190, y: 200, width: 200, height: 100)
    let expanded = AllInOneRectMath.resizedRect(
      from: start, handle: .topRight, delta: CGPoint(x: 80, y: 50),
      aspectRatio: 2, desktopFrame: desktop, fromCenter: true
    )
    XCTAssertEqual(expanded, start.insetBy(dx: -10, dy: -5))

    let contracted = AllInOneRectMath.resizedRect(
      from: start, handle: .bottomLeft, delta: CGPoint(x: 300, y: 300),
      minSize: 16, desktopFrame: desktop, fromCenter: true
    )
    XCTAssertEqual(contracted, CGRect(x: start.midX - 8, y: start.midY - 8, width: 16, height: 16))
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

  // MARK: - Frozen Area

  @MainActor
  func testFrozenAreaBackdropStaysBehindHandlesAndCanBeRemoved() throws {
    guard let screen = NSScreen.main else { throw XCTSkip("Requires a display") }
    let image = try XCTUnwrap(TestImageFactory.solidColor(width: 300, height: 200))
    let rect = CGRect(x: screen.frame.midX, y: screen.frame.midY, width: 120, height: 80)
    let overlay = RecordingRegionOverlayWindow(screen: screen, highlightRect: rect, chromeRole: .captureOverlay)
    defer { overlay.close() }
    let root = try XCTUnwrap(overlay.contentView?.layer)
    let originalLayers = root.sublayers ?? []
    overlay.setFrozenBackdrop(AreaSelectionBackdrop(displayID: 1, image: image, scaleFactor: 2))
    overlay.updateHighlightRect(rect.offsetBy(dx: 25, dy: 20))
    let backdrop = try XCTUnwrap(root.sublayers?.first)
    XCTAssertTrue(backdrop.contents as AnyObject? === image)
    XCTAssertEqual(backdrop.frame, root.bounds)
    XCTAssertEqual(backdrop.contentsScale, 2)
    overlay.setFrozenBackdrop(nil)
    XCTAssertEqual(root.sublayers ?? [], originalLayers)
  }

  /// An app switch during the crosshair must not swap the frozen preview for live pixels:
  /// framing and the crop still use the snapshot.
  @MainActor
  func testFrozenSelectionKeepsBackdropAfterAppActivation() async throws {
    try skipIfRunningInCI("presents the area selection overlay")
    let screen = try XCTUnwrap(NSScreen.main)
    let displayID = try XCTUnwrap(screen.displayID)
    let image = try XCTUnwrap(TestImageFactory.solidColor(width: 300, height: 200))
    let suiteName = "AllInOneTests.frozen.\(UUID().uuidString)"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
    defer { defaults.removePersistentDomain(forName: suiteName) }
    let controller = AllInOneCaptureController(configurationStore: AllInOneConfigurationStore(defaults: defaults))
    controller.start(
      backdrops: [displayID: AreaSelectionBackdrop(displayID: displayID, image: image, scaleFactor: 1)],
      onExecuteAction: { _, _, _, _ in },
      onSessionCleanup: {}
    )
    defer { controller.cancel() }
    XCTAssertTrue(controller.isActive)

    NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: NSApp)
    try await Task.sleep(for: .seconds(1.5))

    let window = try XCTUnwrap(
      NSApp.windows.compactMap { $0 as? AreaSelectionWindow }.first { $0.isVisible && $0.displayID == displayID }
    )
    let snapshotLayer = try XCTUnwrap(window.overlayView.layer?.sublayers?.first)
    XCTAssertFalse(snapshotLayer.isHidden)
    XCTAssertTrue(snapshotLayer.contents as AnyObject? === image)
  }

  /// Snapshots only match the display layout they were taken in, so a frozen crosshair ends when
  /// the displays change. A live crosshair has nothing to go stale and stays.
  @MainActor
  func testDisplayChangeEndsFrozenSelectionButNotLiveSelection() async throws {
    try skipIfRunningInCI("presents the area selection overlay")
    let displayID = try XCTUnwrap(NSScreen.main?.displayID)
    let image = try XCTUnwrap(TestImageFactory.solidColor(width: 300, height: 200))
    let suiteName = "AllInOneTests.displayChange.\(UUID().uuidString)"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
    defer { defaults.removePersistentDomain(forName: suiteName) }

    for isFrozen in [true, false] {
      let controller = AllInOneCaptureController(configurationStore: AllInOneConfigurationStore(defaults: defaults))
      var cleanupCount = 0
      controller.start(
        backdrops: isFrozen
          ? [displayID: AreaSelectionBackdrop(displayID: displayID, image: image, scaleFactor: 1)]
          : [:],
        onExecuteAction: { _, _, _, _ in },
        onSessionCleanup: { cleanupCount += 1 }
      )
      defer { controller.cancel() }
      XCTAssertTrue(controller.isActive)

      NotificationCenter.default.post(name: NSApplication.didChangeScreenParametersNotification, object: NSApp)
      try await Task.sleep(for: .milliseconds(200))

      XCTAssertEqual(controller.isActive, !isFrozen)
      XCTAssertEqual(cleanupCount, isFrozen ? 1 : 0)
    }
  }

  /// Switching apps before picking an action must not rename a capture of the earlier app.
  @MainActor
  func testFrozenAreaKeepsContextFromSnapshot() throws {
    let image = try XCTUnwrap(TestImageFactory.solidColor(width: 20, height: 10))
    let snapshot = FrozenDisplaySnapshot(
      displayID: 1,
      screenFrame: CGRect(x: 0, y: 0, width: 20, height: 10),
      scaleFactor: 1,
      colorSpaceName: nil,
      image: image
    )
    let context = CaptureContext(appName: "Snapshot App", windowTitle: nil, bundleID: "test.snapshot-app")
    let frozenArea = AllInOneFrozenArea(session: .fromSnapshot(snapshot), context: context)
    let rect = CGRect(x: 0, y: 0, width: 10, height: 10)

    XCTAssertEqual(
      ScreenCaptureViewModel.allInOneCaptureContext(for: .rect(rect), frozenArea: frozenArea), context
    )
    // Live areas and whole displays are read when the action runs, so they use the current app.
    XCTAssertEqual(
      ScreenCaptureViewModel.allInOneCaptureContext(for: .rect(rect), frozenArea: nil), .fromFrontmostApp()
    )
    XCTAssertEqual(
      ScreenCaptureViewModel.allInOneCaptureContext(for: .display(1, frame: rect), frozenArea: frozenArea),
      .fromFrontmostApp()
    )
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

  // MARK: - Liquid Glass Architecture, Hit-Testing & Safe Teardown

  @MainActor
  func testNativeGlassUsesSingleBatchedPassWithoutNestedGlassLayers() throws {
    try skipIfRunningInCI("Requires AppKit window server for CALayer glass inspection")
    try XCTSkipUnless(LiquidGlassCapabilities.isSystemSupported, "Requires macOS 26+")

    let originalPref = UserDefaults.standard.object(forKey: PreferencesKeys.useLiquidGlass)
    let originalRuntime = LiquidGlassCapabilities.runtimeLegacyOverride
    defer {
      UserDefaults.standard.set(originalPref, forKey: PreferencesKeys.useLiquidGlass)
      LiquidGlassCapabilities.runtimeLegacyOverride = originalRuntime
    }
    UserDefaults.standard.set(true, forKey: PreferencesKeys.useLiquidGlass)
    LiquidGlassCapabilities.runtimeLegacyOverride = nil

    let suiteName = "com.snapzy.tests.allInOne.glassTree.\(UUID().uuidString)"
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
    RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.25))

    XCTAssertFalse(window.hasShadow, "Borderless Liquid Glass dock must rely on glass/per-pod shadow, not window shadow")

    var sdfLayerCount = 0
    var backdropLayerCount = 0
    var vibrantLayerCount = 0

    func inspect(_ layer: CALayer?) {
      guard let layer else { return }
      let typeName = String(describing: type(of: layer))
      if typeName == "SDFLayer" {
        sdfLayerCount += 1
      }
      if let cls = NSClassFromString("CABackdropLayer"), layer.isKind(of: cls) {
        backdropLayerCount += 1
      }
      if let filters = layer.filters, filters.contains(where: { "\($0)".contains("vibrantColorMatrix") }) {
        vibrantLayerCount += 1
      }
      for sub in layer.sublayers ?? [] {
        inspect(sub)
      }
    }
    inspect(window.contentView?.layer)

    if !NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency {
      XCTAssertEqual(sdfLayerCount, 1, "Twin pods must share one batched SDFLayer with zero nested child glass layers")
      XCTAssertEqual(backdropLayerCount, 1, "Twin pods must share one CABackdropLayer pass")
      XCTAssertGreaterThan(vibrantLayerCount, 0, "Tile glyphs and labels must inherit vibrantColorMatrix inside native glass")
    }
  }

  @MainActor
  func testLegacyGlassFallbackAndSafeCloseLifecycle() throws {
    try skipIfRunningInCI("Requires AppKit window server for NSHostingView layout")

    let originalRuntime = LiquidGlassCapabilities.runtimeLegacyOverride
    defer { LiquidGlassCapabilities.runtimeLegacyOverride = originalRuntime }
    LiquidGlassCapabilities.runtimeLegacyOverride = true

    let suiteName = "com.snapzy.tests.allInOne.legacyLifecycle.\(UUID().uuidString)"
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
    window.orderFrontRegardless()
    RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.15))

    let initialSize = window.dockView.frame.size
    XCTAssertGreaterThan(initialSize.width, 200)
    XCTAssertGreaterThan(initialSize.height, 60)

    // Verify asymmetric shadow margin (top=12, bottom=20) and empty canvas outside the dock
    // pass hit-tests through accurately while keeping the dock interior interactive.
    if let contentView = window.contentView {
      let dockFrame = window.dockView.frame
      XCTAssertNil(
        contentView.hitTest(NSPoint(x: 4, y: 4)),
        "Empty canvas area outside the dock must pass clicks through to the selection overlay"
      )
      XCTAssertNil(
        contentView.hitTest(NSPoint(x: dockFrame.midX, y: dockFrame.minY + 14)),
        "Bottom 20pt shadow margin must pass clicks through"
      )
      XCTAssertNil(
        contentView.hitTest(NSPoint(x: dockFrame.midX, y: dockFrame.maxY - 6)),
        "Top 12pt shadow margin must pass clicks through"
      )
      XCTAssertNotNil(
        contentView.hitTest(NSPoint(x: dockFrame.midX, y: dockFrame.maxY - 16)),
        "Top edge of visible dock (just below 12pt top inset) must remain interactive"
      )
      XCTAssertNotNil(
        contentView.hitTest(NSPoint(x: dockFrame.midX, y: dockFrame.midY)),
        "Dock interior must remain interactive"
      )
    }

    // Simulate GPU transform-follow live drag: dock stays visible, moves via layer.transform
    // without moving the NSWindow frame, then commits its settled origin on endLiveDrag.
    let initialWindowFrame = window.frame
    let initialDockOrigin = window.dockView.frame.origin
    window.beginLiveDrag(hideToolbar: false)
    for i in 1...40 {
      let moved = CGRect(x: 300 + CGFloat(i * 2), y: 300 + CGFloat(i), width: 842, height: 516)
      state.updateTarget(.rect(moved), publishLiveDimensions: false)
      window.updateAnchorRect(moved)
    }
    XCTAssertEqual(window.frame, initialWindowFrame, "GPU follow must not move the host NSWindow frame")
    XCTAssertEqual(window.dockView.frame.size, initialSize)
    XCTAssertEqual(window.dockView.frame.origin, initialDockOrigin, "Live drag must translate via layer.transform, not AppKit frame")
    // Either axis may be pinned by screen-edge clamping (the CI display is narrower than the
    // 842 pt selection), so check the translation vector rather than X alone.
    let dragTransform = window.dockView.layer?.transform ?? CATransform3DIdentity
    XCTAssertGreaterThan(hypot(dragTransform.m41, dragTransform.m42), 0, "GPU layer.transform must track drag offset")
    window.endLiveDrag()
    XCTAssertEqual(window.dockView.layer?.transform.m41 ?? 1, 0, accuracy: 0.001)
    XCTAssertEqual(window.dockView.layer?.transform.m42 ?? 1, 0, accuracy: 0.001)
    XCTAssertNotEqual(window.dockView.frame.origin, initialDockOrigin, "endLiveDrag must commit settled dock origin")

    // Closing while transient UI is open must cleanly dismiss and tolerate repeated/late calls.
    state.editingDimensionField = .width
    RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
    window.close()

    XCTAssertFalse(state.isEditingDimensions)
    XCTAssertFalse(state.hasOpenPopover)
    XCTAssertFalse(window.canBecomeKey)

    // Idempotent close & post-close calls must be no-ops without crashing.
    window.refreshLayout(animated: false)
    window.updateAnchorRect(anchorRect)
    window.close()
  }

  @MainActor
  func testFramingTapObservesEscapeWithoutSwallowingAndCancelsSession() throws {
    final class FakeTapBackend {
      nonisolated deinit {}
      var invalidateCount = 0
      var dependencies: RecordingShortcutKeyTap.Dependencies {
        RecordingShortcutKeyTap.Dependencies(
          isAccessibilityTrusted: { true },
          createTap: { _, _ in NSObject() },
          createRunLoopSource: { _ in
            var context = CFRunLoopSourceContext()
            return CFRunLoopSourceCreate(nil, 0, &context)
          },
          setTapEnabled: { _, _ in },
          invalidateTap: { [self] _ in invalidateCount += 1 }
        )
      }
    }

    let suiteName = "com.snapzy.tests.allInOne.escape.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suiteName)!
    addTeardownBlock { defaults.removePersistentDomain(forName: suiteName) }

    let backend = FakeTapBackend()
    let tap = RecordingShortcutKeyTap(dependencies: backend.dependencies)
    let controller = AllInOneCaptureController(
      configurationStore: AllInOneConfigurationStore(defaults: defaults),
      shortcutKeyTap: tap
    )
    var deferred: [@MainActor () -> Void] = []
    controller.framingTapActionScheduler = { deferred.append($0) }

    let rect = CGRect(x: 100, y: 100, width: 640, height: 480)
    controller.perfHarnessEnterFraming(rect: rect)
    XCTAssertTrue(controller.isActive)
    XCTAssertTrue(tap.isRunning)

    let escape = try XCTUnwrap(
      NSEvent.keyEvent(
        with: .keyDown,
        location: .zero,
        modifierFlags: [],
        timestamp: 0,
        windowNumber: 0,
        context: nil,
        characters: "\u{1B}",
        charactersIgnoringModifiers: "\u{1B}",
        isARepeat: false,
        keyCode: UInt16(kVK_Escape)
      )
    )
    let repeatEscape = try XCTUnwrap(
      NSEvent.keyEvent(
        with: .keyDown,
        location: .zero,
        modifierFlags: [],
        timestamp: 0,
        windowNumber: 0,
        context: nil,
        characters: "\u{1B}",
        charactersIgnoringModifiers: "\u{1B}",
        isARepeat: true,
        keyCode: UInt16(kVK_Escape)
      )
    )

    // Passively observed: not swallowed from the frontmost app, yet cancels asynchronously.
    XCTAssertEqual(tap.shouldConsume?(escape), false)
    XCTAssertEqual(deferred.count, 1)
    XCTAssertEqual(tap.shouldConsume?(repeatEscape), false)
    XCTAssertEqual(deferred.count, 1)

    let cancelAction = deferred.removeFirst()
    cancelAction()

    XCTAssertFalse(controller.isActive)
    XCTAssertFalse(tap.isRunning)
    XCTAssertEqual(backend.invalidateCount, 1)

    // A stale deferred Escape from session 1 must not cancel a newly opened session 2.
    controller.perfHarnessEnterFraming(rect: rect)
    cancelAction()
    XCTAssertTrue(controller.isActive)
    XCTAssertTrue(tap.isRunning)

    controller.cancel()
    XCTAssertFalse(controller.isActive)
  }
}
