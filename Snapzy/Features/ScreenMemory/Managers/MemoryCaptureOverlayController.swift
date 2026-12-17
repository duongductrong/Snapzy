//
//  MemoryCaptureOverlayController.swift
//  Snapzy
//
//  Full-screen per-display Screen Memory capture overlay with a custom high-contrast
//  crosshair, curved liquid-metaball Image/Text mode pill, zero-relayout CAShapeLayer
//  selection marquee, and clean off-main region capture.
//

import AppKit
import Carbon.HIToolbox
import Combine
import CoreGraphics
import QuartzCore
import SwiftUI

@MainActor
final class MemoryCaptureOverlayState: ObservableObject {
  @Published var mode: MemoryCaptureMode = .image
  @Published var isScrollingArmed: Bool = false
  @Published var selectionSize: CGSize = .zero
  @Published var isSelecting: Bool = false

  init(initialMode: MemoryCaptureMode = .image, isScrollingArmed: Bool = false) {
    self.mode = initialMode
    self.isScrollingArmed = isScrollingArmed
  }

  // Explicit and nonisolated: see #668.
  deinit {}
}

@MainActor
final class MemoryCaptureOverlayController {
  enum CaptureOutcome {
    case captured(
      mode: MemoryCaptureMode,
      rect: CGRect,
      displayID: CGDirectDisplayID,
      image: CGImage,
      scaleFactor: CGFloat
    )
    case scrollingRequested(
      mode: MemoryCaptureMode,
      rect: CGRect,
      displayID: CGDirectDisplayID
    )
    case cancelled
  }

  private var panels: [MemoryCaptureOverlayPanel] = []
  private var overlayViews: [CGDirectDisplayID: MemoryCaptureOverlayCanvasView] = [:]
  private var state = MemoryCaptureOverlayState()
  private var completion: ((CaptureOutcome) -> Void)?
  private var keyMonitor: Any?
  private var globalKeyMonitor: Any?
  private var localScrollMonitor: Any?
  private var previousFrontmostApp: NSRunningApplication?
  private var isSystemCursorHidden = false
  private var isActive = false
  private var scrollSwitchAccumulator: CGFloat = 0
  private var lastModeSwitchTimestamp: TimeInterval = 0

  init() {}

  // Explicit and nonisolated: see #668.
  nonisolated deinit {}

  var isOverlayActive: Bool { isActive }

  func start(
    initialMode: MemoryCaptureMode = .image,
    armScrolling: Bool = false,
    onComplete: @escaping (CaptureOutcome) -> Void
  ) {
    if isActive {
      cancel()
    }

    guard !NSScreen.screens.isEmpty else {
      onComplete(.cancelled)
      return
    }

    isActive = true
    completion = onComplete
    state = MemoryCaptureOverlayState(initialMode: initialMode, isScrollingArmed: armScrolling)
    scrollSwitchAccumulator = 0
    previousFrontmostApp = NSWorkspace.shared.frontmostApplication

    let pointer = NSEvent.mouseLocation
    var activeScreenPanel: MemoryCaptureOverlayPanel?

    for screen in NSScreen.screens {
      let displayID = Self.displayID(for: screen)
      let panel = MemoryCaptureOverlayPanel(screen: screen)
      CaptureChromeWindowRegistry.configure(panel, role: .captureOverlay)

      let canvas = MemoryCaptureOverlayCanvasView(
        frame: NSRect(origin: .zero, size: screen.frame.size),
        screen: screen,
        displayID: displayID,
        state: state,
        onToggleMode: { [weak self] in self?.toggleMode() },
        onToggleScrolling: { [weak self] in self?.toggleScrollingArmed() },
        onCancel: { [weak self] in self?.cancel() },
        onMouseMovedGlobal: { [weak self] point in self?.syncCursorAcrossScreens(globalPoint: point) },
        onSelectionFinished: { [weak self] globalRect, screen, displayID in
          self?.handleSelectionFinished(globalRect: globalRect, on: screen, displayID: displayID)
        }
      )

      panel.contentView = canvas
      panel.orderFrontRegardless()
      panels.append(panel)
      overlayViews[displayID] = canvas

      if screen.frame.contains(pointer) {
        activeScreenPanel = panel
      }
    }

    installEventMonitors()
    // Activate Snapzy so local key events (Esc/Tab/Space/S) and NSCursor.hide() work even
    // when Screen Memory was triggered via global shortcut from another active application.
    NSApp.activate(ignoringOtherApps: true)
    (activeScreenPanel ?? panels.first)?.makeKeyAndOrderFront(nil)
    hideSystemCursorIfNeeded()
    syncCursorAcrossScreens(globalPoint: pointer)
  }

  func cancel() {
    guard isActive else { return }
    let handler = completion
    let appToRestore = previousFrontmostApp
    teardown()
    if let appToRestore, appToRestore.processIdentifier != ProcessInfo.processInfo.processIdentifier {
      appToRestore.activate(options: [])
    }
    handler?(.cancelled)
  }

  // MARK: - Mode & Input Handling

  private func toggleMode() {
    let now = ProcessInfo.processInfo.systemUptime
    guard now - lastModeSwitchTimestamp > 0.08 else { return }
    lastModeSwitchTimestamp = now

    state.mode = state.mode == .image ? .text : .image
    MemorySound.modeSwitch.play(reduceMotion: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
    MemorySound.hapticAlignment()
    for view in overlayViews.values {
      view.refreshAppearanceForMode()
    }
  }

  private func toggleScrollingArmed() {
    state.isScrollingArmed.toggle()
    MemorySound.modeSwitch.play(reduceMotion: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
    for view in overlayViews.values {
      view.refreshAppearanceForMode()
    }
  }

  private func syncCursorAcrossScreens(globalPoint: NSPoint) {
    for view in overlayViews.values {
      view.updateCursor(globalPoint: globalPoint)
    }
  }

  private func installEventMonitors() {
    keyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown]) { [weak self] event in
      guard let self, self.isActive else { return event }
      return self.handleOverlayKeyDown(event) ? nil : event
    }

    globalKeyMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.keyDown]) { [weak self] event in
      MainActor.assumeIsolated {
        guard let self, self.isActive else { return }
        _ = self.handleOverlayKeyDown(event)
      }
    }

    localScrollMonitor = NSEvent.addLocalMonitorForEvents(matching: [.scrollWheel]) { [weak self] event in
      guard let self, self.isActive else { return event }
      // Ignore trackpad inertia so one flick toggles Image <-> Text exactly once.
      guard event.momentumPhase == [] else { return nil }
      if event.phase == .began || event.phase == .ended || event.phase == .cancelled {
        self.scrollSwitchAccumulator = 0
      }
      let delta = event.hasPreciseScrollingDeltas ? event.scrollingDeltaY : event.scrollingDeltaY * 12
      self.scrollSwitchAccumulator += delta
      if abs(self.scrollSwitchAccumulator) >= 22 {
        self.scrollSwitchAccumulator = 0
        self.toggleMode()
      }
      return nil
    }
  }

  private func handleOverlayKeyDown(_ event: NSEvent) -> Bool {
    switch Int(event.keyCode) {
    case kVK_Escape:
      cancel()
      return true
    case kVK_Tab, kVK_Space:
      toggleMode()
      return true
    case kVK_ANSI_S:
      if event.modifierFlags.intersection([.command, .control, .option]).isEmpty {
        toggleScrollingArmed()
        return true
      }
      return false
    default:
      return false
    }
  }

  // MARK: - Region Capture

  private func handleSelectionFinished(
    globalRect: CGRect,
    on screen: NSScreen,
    displayID: CGDirectDisplayID
  ) {
    guard isActive else { return }
    guard globalRect.width >= 12, globalRect.height >= 12 else {
      cancel()
      return
    }

    let mode = state.mode
    let scrollingArmed = state.isScrollingArmed
    let handler = completion
    let screenFrame = screen.frame
    let scaleFactor = screen.backingScaleFactor

    // Hide overlays before taking the clean display snapshot so zero marquee chrome leaks.
    let excludedIDs = CaptureChromeWindowRegistry.shared.screenshotExcludedWindowIDs()
    teardown()

    if scrollingArmed {
      handler?(.scrollingRequested(mode: mode, rect: globalRect, displayID: displayID))
      return
    }

    Task.detached(priority: .userInitiated) {
      let cropped: CGImage? = {
        guard let fullDisplay = WindowListDisplaySnapshot.captureDisplay(displayID, excluding: excludedIDs) else {
          return nil
        }
        let scaleX = CGFloat(fullDisplay.width) / max(screenFrame.width, 1)
        let scaleY = CGFloat(fullDisplay.height) / max(screenFrame.height, 1)
        let localX = globalRect.minX - screenFrame.minX
        let localTopY = screenFrame.maxY - globalRect.maxY
        let cropPixels = CGRect(
          x: floor(localX * scaleX),
          y: floor(localTopY * scaleY),
          width: max(1, round(globalRect.width * scaleX)),
          height: max(1, round(globalRect.height * scaleY))
        ).intersection(CGRect(x: 0, y: 0, width: fullDisplay.width, height: fullDisplay.height))
        guard !cropPixels.isNull, cropPixels.width >= 2, cropPixels.height >= 2 else { return nil }
        return fullDisplay.cropping(to: cropPixels)
      }()

      await MainActor.run {
        if let cropped {
          MemorySound.capturePop.play(reduceMotion: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
          handler?(.captured(
            mode: mode,
            rect: globalRect,
            displayID: displayID,
            image: cropped,
            scaleFactor: scaleFactor
          ))
        } else {
          handler?(.cancelled)
        }
      }
    }
  }

  // MARK: - Teardown & Helpers

  private func teardown() {
    isActive = false
    completion = nil

    if let keyMonitor {
      NSEvent.removeMonitor(keyMonitor)
      self.keyMonitor = nil
    }
    if let globalKeyMonitor {
      NSEvent.removeMonitor(globalKeyMonitor)
      self.globalKeyMonitor = nil
    }
    if let localScrollMonitor {
      NSEvent.removeMonitor(localScrollMonitor)
      self.localScrollMonitor = nil
    }
    previousFrontmostApp = nil

    for panel in panels {
      CaptureChromeWindowRegistry.shared.unregister(panel)
      panel.orderOut(nil)
      panel.close()
    }
    panels.removeAll()
    overlayViews.removeAll()
    unhideSystemCursorIfNeeded()
  }

  private func hideSystemCursorIfNeeded() {
    guard !isSystemCursorHidden else { return }
    NSCursor.hide()
    isSystemCursorHidden = true
  }

  private func unhideSystemCursorIfNeeded() {
    guard isSystemCursorHidden else { return }
    NSCursor.unhide()
    isSystemCursorHidden = false
  }

  static func displayID(for screen: NSScreen) -> CGDirectDisplayID {
    (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
      ?? CGMainDisplayID()
  }

  static func currentDisplayGeometries() -> [MemoryDisplayGeometry] {
    NSScreen.screens.map { screen in
      MemoryDisplayGeometry(
        displayID: displayID(for: screen),
        frame: screen.frame,
        visibleFrame: screen.visibleFrame
      )
    }
  }
}

// MARK: - Overlay Panel

@MainActor
private final class MemoryCaptureOverlayPanel: NSPanel {
  init(screen: NSScreen) {
    super.init(
      contentRect: screen.frame,
      styleMask: [.borderless, .nonactivatingPanel],
      backing: .buffered,
      defer: false
    )
    isFloatingPanel = true
    level = .screenSaver
    backgroundColor = .clear
    isOpaque = false
    hasShadow = false
    hidesOnDeactivate = false
    ignoresMouseEvents = false
    acceptsMouseMovedEvents = true
    isReleasedWhenClosed = false
    collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
  }

  // Explicit and nonisolated: see #668.
  deinit {}

  override var canBecomeKey: Bool { true }
  override var canBecomeMain: Bool { false }
}

// MARK: - Zero-Relayout Overlay Canvas View

@MainActor
private final class MemoryCaptureOverlayCanvasView: NSView {
  private let screen: NSScreen
  private let displayID: CGDirectDisplayID
  private let state: MemoryCaptureOverlayState
  private let onToggleMode: () -> Void
  private let onToggleScrolling: () -> Void
  private let onCancel: () -> Void
  private let onMouseMovedGlobal: (NSPoint) -> Void
  private let onSelectionFinished: (CGRect, NSScreen, CGDirectDisplayID) -> Void

  private let dimLayer = CAShapeLayer()
  private let marqueeGlowLayer = CAShapeLayer()
  private let marqueeFillLayer = CAShapeLayer()
  private let marqueeBorderLayer = CAShapeLayer()
  private let crosshairShadowLayer = CAShapeLayer()
  private let crosshairLayer = CAShapeLayer()

  private var modePillHost: NSHostingView<MemoryCursorModePillHostView>!
  private var dimensionHost: NSHostingView<MemorySelectionDimensionPillView>!
  private var hintHost: NSHostingView<MemoryOverlayHintBarView>!

  private var dragOrigin: NSPoint?
  private var currentRect: CGRect = .zero
  private var trackingArea: NSTrackingArea?

  init(
    frame: NSRect,
    screen: NSScreen,
    displayID: CGDirectDisplayID,
    state: MemoryCaptureOverlayState,
    onToggleMode: @escaping () -> Void,
    onToggleScrolling: @escaping () -> Void,
    onCancel: @escaping () -> Void,
    onMouseMovedGlobal: @escaping (NSPoint) -> Void,
    onSelectionFinished: @escaping (CGRect, NSScreen, CGDirectDisplayID) -> Void
  ) {
    self.screen = screen
    self.displayID = displayID
    self.state = state
    self.onToggleMode = onToggleMode
    self.onToggleScrolling = onToggleScrolling
    self.onCancel = onCancel
    self.onMouseMovedGlobal = onMouseMovedGlobal
    self.onSelectionFinished = onSelectionFinished
    super.init(frame: frame)

    wantsLayer = true
    setupLayers()
    setupHostedViews()
    refreshAppearanceForMode()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  // Explicit and nonisolated: see #668.
  deinit {}

  override var acceptsFirstResponder: Bool { true }
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    if let trackingArea {
      removeTrackingArea(trackingArea)
    }
    let area = NSTrackingArea(
      rect: bounds,
      options: [.activeAlways, .mouseMoved, .mouseEnteredAndExited, .inVisibleRect],
      owner: self,
      userInfo: nil
    )
    addTrackingArea(area)
    trackingArea = area
  }

  private func setupLayers() {
    guard let root = layer else { return }
    root.backgroundColor = NSColor.clear.cgColor

    dimLayer.fillRule = .evenOdd
    dimLayer.fillColor = NSColor.black.withAlphaComponent(0.16).cgColor
    dimLayer.frame = bounds
    root.addSublayer(dimLayer)

    marqueeGlowLayer.fillColor = NSColor.clear.cgColor
    marqueeGlowLayer.lineWidth = 6
    marqueeGlowLayer.shadowOpacity = 0.55
    marqueeGlowLayer.shadowRadius = 10
    marqueeGlowLayer.shadowOffset = .zero
    root.addSublayer(marqueeGlowLayer)

    marqueeFillLayer.lineWidth = 0
    root.addSublayer(marqueeFillLayer)

    marqueeBorderLayer.fillColor = NSColor.clear.cgColor
    marqueeBorderLayer.lineWidth = 2.0
    root.addSublayer(marqueeBorderLayer)

    crosshairShadowLayer.strokeColor = NSColor.black.withAlphaComponent(0.65).cgColor
    crosshairShadowLayer.lineWidth = 3.2
    crosshairShadowLayer.lineCap = .round
    root.addSublayer(crosshairShadowLayer)

    crosshairLayer.strokeColor = NSColor.white.cgColor
    crosshairLayer.lineWidth = 1.6
    crosshairLayer.lineCap = .round
    root.addSublayer(crosshairLayer)
  }

  private func setupHostedViews() {
    modePillHost = NSHostingView(rootView: MemoryCursorModePillHostView(state: state))
    modePillHost.frame = NSRect(x: -200, y: -200, width: 38, height: 78)
    addSubview(modePillHost)

    dimensionHost = NSHostingView(rootView: MemorySelectionDimensionPillView(state: state))
    dimensionHost.frame = NSRect(x: -200, y: -200, width: 136, height: 28)
    dimensionHost.isHidden = true
    addSubview(dimensionHost)

    hintHost = MemoryPassthroughHostingView(rootView: MemoryOverlayHintBarView(state: state))
    layoutHintBar()
    addSubview(hintHost)
  }

  private func layoutHintBar() {
    let hintSize = hintHost.fittingSize
    let hintWidth = min(max(hintSize.width + 24, 340), max(340, bounds.width - 48))
    let hintHeight = max(hintSize.height, 32)
    hintHost.frame = NSRect(
      x: round((bounds.width - hintWidth) * 0.5),
      y: 34,
      width: round(hintWidth),
      height: round(hintHeight)
    )
  }

  func refreshAppearanceForMode() {
    layoutHintBar()
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    let accent = activeAccentNSColor
    marqueeBorderLayer.strokeColor = accent.cgColor
    marqueeGlowLayer.strokeColor = accent.withAlphaComponent(0.32).cgColor
    marqueeGlowLayer.shadowColor = accent.cgColor
    marqueeFillLayer.fillColor = accent.withAlphaComponent(0.08).cgColor
    CATransaction.commit()
  }

  func updateCursor(globalPoint: NSPoint) {
    let isOnThisScreen = screen.frame.contains(globalPoint)
    guard isOnThisScreen else {
      CATransaction.begin()
      CATransaction.setDisableActions(true)
      crosshairLayer.isHidden = true
      crosshairShadowLayer.isHidden = true
      CATransaction.commit()
      modePillHost.isHidden = true
      return
    }

    let local = NSPoint(x: globalPoint.x - screen.frame.minX, y: globalPoint.y - screen.frame.minY)
    let arm: CGFloat = 10
    let path = CGMutablePath()
    path.move(to: CGPoint(x: local.x - arm, y: local.y))
    path.addLine(to: CGPoint(x: local.x + arm, y: local.y))
    path.move(to: CGPoint(x: local.x, y: local.y - arm))
    path.addLine(to: CGPoint(x: local.x, y: local.y + arm))

    CATransaction.begin()
    CATransaction.setDisableActions(true)
    crosshairLayer.isHidden = false
    crosshairShadowLayer.isHidden = false
    crosshairShadowLayer.path = path
    crosshairLayer.path = path
    CATransaction.commit()

    let pillWidth = modePillHost.frame.width
    let pillHeight = modePillHost.frame.height
    let preferRightX = local.x + 16
    let pillX = (preferRightX + pillWidth <= bounds.maxX - 8)
      ? preferRightX
      : local.x - pillWidth - 14
    let pillY = min(max(local.y - pillHeight * 0.5, 8), bounds.maxY - pillHeight - 8)
    modePillHost.frame = NSRect(x: round(pillX), y: round(pillY), width: pillWidth, height: pillHeight)
    modePillHost.isHidden = false
  }

  // MARK: - Mouse Events

  override func mouseMoved(with event: NSEvent) {
    onMouseMovedGlobal(NSEvent.mouseLocation)
  }

  override func rightMouseDown(with event: NSEvent) {
    onToggleMode()
  }

  override func mouseDown(with event: NSEvent) {
    let local = convert(event.locationInWindow, from: nil)
    dragOrigin = local
    currentRect = CGRect(origin: local, size: .zero)
    state.isSelecting = true
    state.selectionSize = .zero
    updateMarqueeLayers()
    onMouseMovedGlobal(NSEvent.mouseLocation)
  }

  override func mouseDragged(with event: NSEvent) {
    guard let origin = dragOrigin else { return }
    let current = convert(event.locationInWindow, from: nil)
    currentRect = CGRect(
      x: min(origin.x, current.x),
      y: min(origin.y, current.y),
      width: abs(current.x - origin.x),
      height: abs(current.y - origin.y)
    ).intersection(bounds)
    state.selectionSize = currentRect.size
    updateMarqueeLayers()
    onMouseMovedGlobal(NSEvent.mouseLocation)
  }

  override func mouseUp(with event: NSEvent) {
    guard dragOrigin != nil else { return }
    dragOrigin = nil
    state.isSelecting = false

    let globalRect = CGRect(
      x: screen.frame.minX + currentRect.minX,
      y: screen.frame.minY + currentRect.minY,
      width: currentRect.width,
      height: currentRect.height
    )
    onSelectionFinished(globalRect, screen, displayID)
  }

  private func updateMarqueeLayers() {
    CATransaction.begin()
    CATransaction.setDisableActions(true)

    let outer = CGMutablePath()
    outer.addRect(bounds)

    if currentRect.width >= 2, currentRect.height >= 2 {
      let corner = min(Radius.card, min(currentRect.width, currentRect.height) * 0.25)
      let selectionPath = CGPath(
        roundedRect: currentRect,
        cornerWidth: corner,
        cornerHeight: corner,
        transform: nil
      )
      outer.addPath(selectionPath)
      marqueeGlowLayer.path = selectionPath
      marqueeFillLayer.path = selectionPath
      marqueeBorderLayer.path = selectionPath

      let dimWidth: CGFloat = 136
      let dimHeight: CGFloat = 28
      let dimX = min(max(currentRect.midX - dimWidth * 0.5, 12), bounds.maxX - dimWidth - 12)
      let preferredTopY = currentRect.maxY + 10
      let dimY = (preferredTopY + dimHeight <= bounds.maxY - 12)
        ? preferredTopY
        : max(12, currentRect.minY - dimHeight - 10)
      dimensionHost.frame = NSRect(x: round(dimX), y: round(dimY), width: dimWidth, height: dimHeight)
      dimensionHost.isHidden = false
    } else {
      marqueeGlowLayer.path = nil
      marqueeFillLayer.path = nil
      marqueeBorderLayer.path = nil
      dimensionHost.isHidden = true
    }

    dimLayer.path = outer
    CATransaction.commit()
  }

  private var activeAccentNSColor: NSColor {
    if state.isScrollingArmed {
      return NSColor(calibratedRed: 0.17, green: 0.80, blue: 0.58, alpha: 1.0)
    }
    switch state.mode {
    case .image:
      return NSColor(calibratedRed: 0.99, green: 0.52, blue: 0.09, alpha: 1.0)
    case .text:
      return NSColor(calibratedRed: 0.08, green: 0.56, blue: 1.00, alpha: 1.0)
    }
  }
}

// MARK: - Hosted SwiftUI Chrome Inside Overlay

private struct MemoryCursorModePillHostView: View {
  @ObservedObject var state: MemoryCaptureOverlayState

  var body: some View {
    MemoryCursorModePillView(
      mode: state.mode,
      isScrollingArmed: state.isScrollingArmed
    )
    .frame(maxWidth: .infinity, maxHeight: .infinity)
  }
}

private struct MemorySelectionDimensionPillView: View {
  @ObservedObject var state: MemoryCaptureOverlayState

  var body: some View {
    HStack(spacing: 6) {
      Circle()
        .fill(modeDotColor)
        .frame(width: 6, height: 6)

      Text("\(Int(round(state.selectionSize.width))) × \(Int(round(state.selectionSize.height)))")
        .font(.system(size: 11, weight: .semibold).monospacedDigit())
        .foregroundStyle(LiquidGlassTokens.inkOverlay)
    }
    .padding(.horizontal, 10)
    .padding(.vertical, 5)
    .liquidGlassSurface(
      shape: Capsule(style: .continuous),
      substrate: LiquidGlassTokens.baseDarkness,
      tint: 0.06,
      layer: .backdrop,
      nativeGlassTint: Color.black.opacity(0.52)
    )
    .contentShape(Capsule(style: .continuous))
  }

  private var modeDotColor: Color {
    if state.isScrollingArmed {
      return Color(red: 0.17, green: 0.80, blue: 0.58)
    }
    return state.mode == .text
      ? Color(red: 0.08, green: 0.56, blue: 1.00)
      : Color(red: 0.99, green: 0.52, blue: 0.09)
  }
}

private struct MemoryOverlayHintBarView: View {
  @ObservedObject var state: MemoryCaptureOverlayState

  var body: some View {
    HStack(spacing: 8) {
      Text(state.isScrollingArmed ? L10n.ScreenMemory.modeScroll : (state.mode == .text ? L10n.ScreenMemory.modeText : L10n.ScreenMemory.modeImage))
        .font(.system(size: 11, weight: .semibold))
        .foregroundStyle(Color.white)
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(
          Capsule(style: .continuous)
            .fill(badgeColor)
        )

      Text(state.isScrollingArmed ? L10n.ScreenMemory.overlayHintScrolling : L10n.ScreenMemory.overlayHint)
        .font(.system(size: 11.5, weight: .medium))
        .foregroundStyle(LiquidGlassTokens.inkOverlay.opacity(0.92))
    }
    .padding(.horizontal, 12)
    .padding(.vertical, 6)
    .liquidGlassSurface(
      shape: Capsule(style: .continuous),
      substrate: LiquidGlassTokens.baseDarkness,
      tint: 0.05,
      layer: .backdrop,
      nativeGlassTint: Color.black.opacity(0.56)
    )
    .contentShape(Capsule(style: .continuous))
  }

  private var badgeColor: Color {
    if state.isScrollingArmed {
      return Color(red: 0.17, green: 0.72, blue: 0.52)
    }
    return state.mode == .text
      ? Color(red: 0.08, green: 0.56, blue: 1.00)
      : Color(red: 0.96, green: 0.48, blue: 0.08)
  }
}

@MainActor
private final class MemoryPassthroughHostingView<Content: View>: NSHostingView<Content> {
  nonisolated deinit {}

  override func hitTest(_ point: NSPoint) -> NSView? {
    nil
  }
}
