//
//  MemoryCaptureOverlayController.swift
//  Snapzy
//
//  Full-screen per-display Screen Memory capture overlay adhering directly to
//  Snapzy's native Area Capture design system (`AreaSelectionOverlayView` dim
//  overlay, sharp 2pt white selection border, native vector crosshair cursor,
//  `CoordinateBubbleStyle` coordinate/size indicator, and bottom mode hint bar),
//  paired with a 120Hz liquid-metaball Image/Text crescent pill on the left
//  flank of the crosshair.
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
  @Published var morphProgress: CGFloat = 1.0
  @Published var morphVelocity: CGFloat = 0.0
  @Published var isScrollingArmed: Bool = false
  @Published var isPillOnLeftSide: Bool = true

  init(initialMode: MemoryCaptureMode = .image, isScrollingArmed: Bool = false) {
    self.mode = initialMode
    self.morphProgress = initialMode == .text ? 0.0 : 1.0
    self.morphVelocity = 0.0
    self.isScrollingArmed = isScrollingArmed
  }

  // Explicit and nonisolated: see #668.
  nonisolated deinit {}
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
  private var isActive = false
  private var scrollSwitchAccumulator: CGFloat = 0
  private var lastModeSwitchTimestamp: TimeInterval = 0

  // 120Hz display-synced spring driving the curved pill's liquid-metaball morph.
  private let morphDisplayLink = ScreenMemoryDisplayLink()
  private var morphTarget: CGFloat = 1.0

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
    morphTarget = state.morphProgress
    scrollSwitchAccumulator = 0
    previousFrontmostApp = NSWorkspace.shared.frontmostApplication

    let showDimOverlay = UserDefaults.standard
      .object(forKey: PreferencesKeys.screenshotShowSelectionAreaOverlay) as? Bool ?? true
    let preferredPillSide = ScreenMemoryPreferences.modePillSide()
    state.isPillOnLeftSide = (preferredPillSide == .left)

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
        showSelectionAreaOverlay: showDimOverlay,
        preferredPillSide: preferredPillSide,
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
    NSApp.activate(ignoringOtherApps: true)
    (activeScreenPanel ?? panels.first)?.makeKeyAndOrderFront(nil)
    syncCursorAcrossScreens(globalPoint: pointer)
    for view in overlayViews.values {
      view.applyActiveCursor()
    }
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

  // MARK: - 120Hz Spring-Driven Mode Switching

  private func toggleMode() {
    let now = ProcessInfo.processInfo.systemUptime
    guard now - lastModeSwitchTimestamp > 0.07 else { return }
    lastModeSwitchTimestamp = now

    state.mode = state.mode == .image ? .text : .image
    morphTarget = state.mode == .text ? 0.0 : 1.0
    MemorySound.modeSwitch.play(reduceMotion: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
    MemorySound.hapticAlignment()

    startMorphSpring()
    for view in overlayViews.values {
      view.refreshModeHint()
    }
  }

  private func toggleScrollingArmed() {
    state.isScrollingArmed.toggle()
    MemorySound.modeSwitch.play(reduceMotion: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
    for view in overlayViews.values {
      view.refreshModeHint()
    }
  }

  private func startMorphSpring() {
    let activeScreen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) })
      ?? NSScreen.main

    if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
      morphDisplayLink.stop()
      state.morphProgress = morphTarget
      state.morphVelocity = 0
      return
    }

    // Keep existing velocity if already running so rapid toggles reverse seamlessly at 120Hz.
    guard !morphDisplayLink.isRunning else { return }

    morphDisplayLink.start(on: activeScreen) { [weak self] dt in
      self?.stepMorphSpring(dt: CGFloat(dt))
    }
  }

  private func stepMorphSpring(dt: CGFloat) {
    let clampedDT = min(max(dt, 1.0 / 240.0), 1.0 / 30.0)
    // Fluid, silky spring tuned for 120Hz liquid-metaball flow (slightly underdamped).
    let response: CGFloat = 0.28
    let dampingRatio: CGFloat = 0.78
    let omega = (2.0 * .pi) / response
    let stiffness = omega * omega
    let damping = 2.0 * dampingRatio * omega

    var p = state.morphProgress
    var v = state.morphVelocity
    let substeps = 2
    let h = clampedDT / CGFloat(substeps)
    for _ in 0..<substeps {
      let accel = stiffness * (morphTarget - p) - damping * v
      v += accel * h
      p += v * h
    }

    if abs(morphTarget - p) < 0.0005 && abs(v) < 0.005 {
      state.morphProgress = morphTarget
      state.morphVelocity = 0
      morphDisplayLink.stop()
    } else {
      state.morphProgress = p
      state.morphVelocity = v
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
      // Ignore trackpad inertia so one flick switches Image <-> Text cleanly once.
      guard event.momentumPhase == [] else { return nil }
      if event.phase == .began || event.phase == .ended || event.phase == .cancelled {
        self.scrollSwitchAccumulator = 0
      }
      let delta = event.hasPreciseScrollingDeltas ? event.scrollingDeltaY : event.scrollingDeltaY * 12
      self.scrollSwitchAccumulator += delta
      if abs(self.scrollSwitchAccumulator) >= 14 {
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

    let excludedIDs = CaptureChromeWindowRegistry.shared.screenshotExcludedWindowIDs()
    let primaryHeight = NSScreen.screens.first?.frame.height ?? screenFrame.height
    teardown()

    if scrollingArmed {
      handler?(.scrollingRequested(mode: mode, rect: globalRect, displayID: displayID))
      return
    }

    Task.detached(priority: .userInitiated) {
      let cropped: CGImage? = {
        if let fullDisplay = WindowListDisplaySnapshot.captureDisplay(displayID, excluding: excludedIDs) {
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
          if !cropPixels.isNull, cropPixels.width >= 2, cropPixels.height >= 2,
             let slice = fullDisplay.cropping(to: cropPixels) {
            return slice
          }
        }
        // Fallback if display snapshot returns nil: grab the requested global CG rect directly.
        let cgBounds = CGRect(
          x: globalRect.minX,
          y: primaryHeight - globalRect.maxY,
          width: globalRect.width,
          height: globalRect.height
        )
        return WindowListDisplaySnapshot.captureOnScreenWindows(
          bounds: cgBounds,
          imageOption: .bestResolution,
          excluding: excludedIDs
        )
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
    morphDisplayLink.stop()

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
    NSCursor.arrow.set()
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
  nonisolated deinit {}

  override var canBecomeKey: Bool { true }
  override var canBecomeMain: Bool { false }
}

// MARK: - Snapzy Design-System Capture Canvas View

@MainActor
private final class MemoryCaptureOverlayCanvasView: NSView {
  private let screen: NSScreen
  private let displayID: CGDirectDisplayID
  private let state: MemoryCaptureOverlayState
  private let showSelectionAreaOverlay: Bool
  private let preferredPillSide: ScreenMemoryModePillSide
  private let onToggleMode: () -> Void
  private let onToggleScrolling: () -> Void
  private let onCancel: () -> Void
  private let onMouseMovedGlobal: (NSPoint) -> Void
  private let onSelectionFinished: (CGRect, NSScreen, CGDirectDisplayID) -> Void

  // Layers matching Snapzy's `AreaSelectionOverlayView` 1:1.
  private let dimLayer = CALayer()
  private let reusableDimMaskLayer = CAShapeLayer()
  private let insideSelectionOverlayLayer = CAShapeLayer()
  private let selectionBorderLayer = CAShapeLayer()
  private let sizeIndicatorBackgroundLayer = CALayer()
  private let sizeIndicatorTextLayer = CATextLayer()
  private let modeHintBackgroundLayer = CALayer()
  private let modeHintTextLayer = CATextLayer()

  private var modePillHost: MemoryPassthroughHostingView<MemoryCursorModePillHostView>!
  private var dragOrigin: NSPoint?
  private var currentRect: CGRect = .zero
  private var currentMousePosition: NSPoint = .zero
  private var lastSizeIndicatorText: String?
  private var lastSizeIndicatorTextSize: CGSize = .zero
  private var trackingArea: NSTrackingArea?

  // Exact appearance constants from `AreaSelectionOverlayView` & `CoordinateBubbleStyle`.
  private static let dimColor = NSColor.black.withAlphaComponent(0.4)
  private static let selectionBorderColor = NSColor.white
  private static let selectionBorderWidth: CGFloat = 2.0
  private static let overlayFont = NSFont.systemFont(ofSize: 12, weight: .medium)
  private static let disabledActions: [String: CAAction] = [
    "position": NSNull(),
    "bounds": NSNull(),
    "path": NSNull(),
    "hidden": NSNull(),
    "opacity": NSNull(),
    "backgroundColor": NSNull(),
    "frame": NSNull(),
    "contents": NSNull(),
    "contentsScale": NSNull(),
  ]

  init(
    frame: NSRect,
    screen: NSScreen,
    displayID: CGDirectDisplayID,
    state: MemoryCaptureOverlayState,
    showSelectionAreaOverlay: Bool,
    preferredPillSide: ScreenMemoryModePillSide,
    onToggleMode: @escaping () -> Void,
    onToggleScrolling: @escaping () -> Void,
    onCancel: @escaping () -> Void,
    onMouseMovedGlobal: @escaping (NSPoint) -> Void,
    onSelectionFinished: @escaping (CGRect, NSScreen, CGDirectDisplayID) -> Void
  ) {
    self.screen = screen
    self.displayID = displayID
    self.state = state
    self.showSelectionAreaOverlay = showSelectionAreaOverlay
    self.preferredPillSide = preferredPillSide
    self.onToggleMode = onToggleMode
    self.onToggleScrolling = onToggleScrolling
    self.onCancel = onCancel
    self.onMouseMovedGlobal = onMouseMovedGlobal
    self.onSelectionFinished = onSelectionFinished
    super.init(frame: frame)

    wantsLayer = true
    setupLayers()
    setupModePill()
    refreshModeHint()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  // Explicit and nonisolated: see #668.
  nonisolated deinit {}

  override var acceptsFirstResponder: Bool { true }
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

  private var activeCursor: NSCursor {
    showSelectionAreaOverlay
      ? NSCursor.vectorScreenshotCrosshairLight
      : NSCursor.vectorScreenshotCrosshairHighContrast
  }

  func applyActiveCursor() {
    guard window?.isVisible ?? true else { return }
    activeCursor.set()
  }

  override func resetCursorRects() {
    addCursorRect(bounds, cursor: activeCursor)
  }

  override func cursorUpdate(with _: NSEvent) {
    applyActiveCursor()
  }

  override func mouseEntered(with event: NSEvent) {
    applyActiveCursor()
    onMouseMovedGlobal(NSEvent.mouseLocation)
  }

  override func mouseExited(with _: NSEvent) {
    modePillHost.isHidden = true
    hideSizeIndicator()
  }

  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    if let trackingArea {
      removeTrackingArea(trackingArea)
    }
    let area = NSTrackingArea(
      rect: bounds,
      options: [.activeAlways, .mouseMoved, .mouseEnteredAndExited, .inVisibleRect, .cursorUpdate],
      owner: self,
      userInfo: nil
    )
    addTrackingArea(area)
    trackingArea = area
  }

  // MARK: - Layer Setup (Exact AreaSelectionOverlayView Visual Parity)

  private func setupLayers() {
    guard let root = layer else { return }
    let backingScale = screen.backingScaleFactor

    CATransaction.begin()
    CATransaction.setDisableActions(true)

    root.backgroundColor = NSColor.clear.cgColor

    dimLayer.backgroundColor = showSelectionAreaOverlay ? Self.dimColor.cgColor : nil
    dimLayer.frame = bounds
    dimLayer.actions = Self.disabledActions
    root.addSublayer(dimLayer)

    reusableDimMaskLayer.fillRule = .evenOdd
    reusableDimMaskLayer.actions = Self.disabledActions

    insideSelectionOverlayLayer.fillColor = NSColor.black.withAlphaComponent(0.12).cgColor
    insideSelectionOverlayLayer.strokeColor = NSColor.black.withAlphaComponent(0.3).cgColor
    insideSelectionOverlayLayer.lineWidth = 4.0
    insideSelectionOverlayLayer.isHidden = true
    insideSelectionOverlayLayer.actions = Self.disabledActions
    root.addSublayer(insideSelectionOverlayLayer)

    selectionBorderLayer.strokeColor = Self.selectionBorderColor.cgColor
    selectionBorderLayer.fillColor = nil
    selectionBorderLayer.lineWidth = Self.selectionBorderWidth
    selectionBorderLayer.isHidden = true
    selectionBorderLayer.actions = Self.disabledActions
    root.addSublayer(selectionBorderLayer)

    sizeIndicatorBackgroundLayer.backgroundColor = CoordinateBubbleStyle.backgroundColor.cgColor
    sizeIndicatorBackgroundLayer.cornerRadius = CoordinateBubbleStyle.cornerRadius
    sizeIndicatorBackgroundLayer.actions = Self.disabledActions
    sizeIndicatorBackgroundLayer.isHidden = true
    sizeIndicatorBackgroundLayer.zPosition = 10
    root.addSublayer(sizeIndicatorBackgroundLayer)

    sizeIndicatorTextLayer.alignmentMode = .left
    sizeIndicatorTextLayer.contentsScale = backingScale
    sizeIndicatorTextLayer.font = CoordinateBubbleStyle.font as CTFont
    sizeIndicatorTextLayer.fontSize = CoordinateBubbleStyle.font.pointSize
    sizeIndicatorTextLayer.foregroundColor = CoordinateBubbleStyle.textColor.cgColor
    sizeIndicatorTextLayer.shadowColor = CoordinateBubbleStyle.shadowColor.cgColor
    sizeIndicatorTextLayer.shadowOffset = CoordinateBubbleStyle.shadowOffset
    sizeIndicatorTextLayer.shadowRadius = CoordinateBubbleStyle.shadowRadius
    sizeIndicatorTextLayer.shadowOpacity = CoordinateBubbleStyle.shadowOpacity
    sizeIndicatorTextLayer.actions = Self.disabledActions
    sizeIndicatorTextLayer.isHidden = true
    sizeIndicatorTextLayer.zPosition = 10
    root.addSublayer(sizeIndicatorTextLayer)

    modeHintBackgroundLayer.backgroundColor = NSColor.black.withAlphaComponent(0.68).cgColor
    modeHintBackgroundLayer.cornerRadius = Radius.controlS
    modeHintBackgroundLayer.actions = Self.disabledActions
    modeHintBackgroundLayer.zPosition = 10
    root.addSublayer(modeHintBackgroundLayer)

    modeHintTextLayer.alignmentMode = .center
    modeHintTextLayer.contentsScale = backingScale
    modeHintTextLayer.font = Self.overlayFont as CTFont
    modeHintTextLayer.fontSize = Self.overlayFont.pointSize
    modeHintTextLayer.foregroundColor = NSColor.white.cgColor
    modeHintTextLayer.actions = Self.disabledActions
    modeHintTextLayer.zPosition = 10
    root.addSublayer(modeHintTextLayer)

    CATransaction.commit()
  }

  private func setupModePill() {
    modePillHost = MemoryPassthroughHostingView(rootView: MemoryCursorModePillHostView(state: state))
    modePillHost.sizingOptions = []
    modePillHost.frame = NSRect(x: -200, y: -200, width: 42, height: 80)
    modePillHost.isHidden = true
    addSubview(modePillHost)
  }

  func refreshModeHint() {
    let modeLabel = state.isScrollingArmed
      ? L10n.ScreenMemory.modeScroll
      : (state.mode == .text ? L10n.ScreenMemory.modeText : L10n.ScreenMemory.modeImage)
    let body = state.isScrollingArmed
      ? L10n.ScreenMemory.overlayHintScrolling
      : L10n.ScreenMemory.overlayHint
    let hint = "\(modeLabel)  ·  \(body)"

    let attributes: [NSAttributedString.Key: Any] = [
      .font: Self.overlayFont,
      .foregroundColor: NSColor.white,
    ]
    let hintSize = hint.size(withAttributes: attributes)
    let padding = NSEdgeInsets(top: 6, left: 10, bottom: 6, right: 10)
    let backgroundRect = CGRect(
      x: round((bounds.width - hintSize.width) * 0.5 - padding.left),
      y: 24,
      width: ceil(hintSize.width + padding.left + padding.right),
      height: ceil(hintSize.height + padding.top + padding.bottom)
    )

    CATransaction.begin()
    CATransaction.setDisableActions(true)
    modeHintBackgroundLayer.frame = backgroundRect
    modeHintBackgroundLayer.isHidden = false
    modeHintTextLayer.string = hint
    modeHintTextLayer.frame = CGRect(
      x: backgroundRect.minX + padding.left,
      y: backgroundRect.minY + padding.bottom - 1,
      width: ceil(hintSize.width),
      height: ceil(hintSize.height)
    )
    modeHintTextLayer.isHidden = false
    CATransaction.commit()
  }

  // MARK: - Pointer & Left-Side Mode Pill Tracking

  func updateCursor(globalPoint: NSPoint) {
    let isOnThisScreen = screen.frame.contains(globalPoint)
    guard isOnThisScreen else {
      modePillHost.isHidden = true
      hideSizeIndicator()
      return
    }

    let local = NSPoint(x: globalPoint.x - screen.frame.minX, y: globalPoint.y - screen.frame.minY)
    currentMousePosition = local

    // Place the curved crescent pill on the user's preferred flank (left by default),
    // flipping smoothly to the opposite flank only near a screen bezel.
    let pillWidth = modePillHost.frame.width
    let pillHeight = modePillHost.frame.height
    let leftX = local.x - pillWidth - 10
    let rightX = local.x + 12
    let placeOnLeft: Bool
    switch preferredPillSide {
    case .left:
      placeOnLeft = leftX >= 6
    case .right:
      placeOnLeft = (rightX + pillWidth) > (bounds.maxX - 6)
    }
    if state.isPillOnLeftSide != placeOnLeft {
      state.isPillOnLeftSide = placeOnLeft
    }
    let pillX = placeOnLeft ? leftX : rightX
    let pillY = min(max(local.y - pillHeight * 0.5, 8), bounds.maxY - pillHeight - 8)
    modePillHost.setFrameOrigin(NSPoint(x: round(pillX), y: round(pillY)))
    modePillHost.isHidden = false

    if dragOrigin == nil {
      updateCoordinateIndicator(at: local)
    } else if currentRect.width >= 1, currentRect.height >= 1 {
      updateSizeIndicator(for: currentRect)
    }
  }

  private func updateCoordinateIndicator(at point: CGPoint) {
    let localX = Int(point.x)
    let localY = Int(bounds.height - point.y)
    renderBubbleIndicator(text: "\(localX)\n\(localY)", near: point)
  }

  private func updateSizeIndicator(for rect: CGRect) {
    let text = "\(Int(rect.width))\n\(Int(rect.height))"
    renderBubbleIndicator(text: text, near: currentMousePosition)
  }

  private func renderBubbleIndicator(text: String, near point: CGPoint) {
    let textChanged = text != lastSizeIndicatorText
    let textSize: CGSize
    if textChanged {
      let attrs: [NSAttributedString.Key: Any] = [.font: CoordinateBubbleStyle.font]
      let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
      var maxWidth: CGFloat = 0
      var totalHeight: CGFloat = 0
      for line in lines {
        let sz = String(line).size(withAttributes: attrs)
        maxWidth = max(maxWidth, sz.width)
        totalHeight += sz.height
      }
      textSize = CGSize(width: ceil(maxWidth), height: ceil(totalHeight))
      lastSizeIndicatorText = text
      lastSizeIndicatorTextSize = textSize
    } else {
      textSize = lastSizeIndicatorTextSize
    }

    let offset: CGFloat = 12
    var textRect: CGRect
    if state.isPillOnLeftSide {
      textRect = CGRect(
        x: point.x + offset,
        y: point.y - textSize.height - 4,
        width: textSize.width,
        height: textSize.height
      )
      if textRect.maxX > bounds.maxX - 4 {
        textRect.origin.x = point.x - textSize.width - offset
      }
    } else {
      textRect = CGRect(
        x: point.x - textSize.width - offset,
        y: point.y - textSize.height - 4,
        width: textSize.width,
        height: textSize.height
      )
      if textRect.minX < bounds.minX + 4 {
        textRect.origin.x = point.x + offset
      }
    }
    if textRect.minY < bounds.minY + 4 {
      textRect.origin.y = point.y + offset
    }

    CATransaction.begin()
    CATransaction.setDisableActions(true)
    sizeIndicatorBackgroundLayer.frame = textRect.insetBy(
      dx: -CoordinateBubbleStyle.horizontalInset,
      dy: -CoordinateBubbleStyle.verticalInset
    )
    sizeIndicatorBackgroundLayer.isHidden = false
    if textChanged {
      sizeIndicatorTextLayer.string = text
    }
    sizeIndicatorTextLayer.frame = textRect
    sizeIndicatorTextLayer.isHidden = false
    CATransaction.commit()
  }

  private func hideSizeIndicator() {
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    sizeIndicatorBackgroundLayer.isHidden = true
    sizeIndicatorTextLayer.isHidden = true
    CATransaction.commit()
  }

  // MARK: - Mouse Events

  override func mouseMoved(with event: NSEvent) {
    applyActiveCursor()
    onMouseMovedGlobal(NSEvent.mouseLocation)
  }

  override func rightMouseDown(with event: NSEvent) {
    onToggleMode()
  }

  override func mouseDown(with event: NSEvent) {
    applyActiveCursor()
    let local = convert(event.locationInWindow, from: nil)
    dragOrigin = local
    currentRect = CGRect(origin: local, size: .zero)
    updateMarqueeLayers()
    onMouseMovedGlobal(NSEvent.mouseLocation)
  }

  override func mouseDragged(with event: NSEvent) {
    applyActiveCursor()
    guard let origin = dragOrigin else { return }
    let current = convert(event.locationInWindow, from: nil)
    currentRect = CGRect(
      x: min(origin.x, current.x),
      y: min(origin.y, current.y),
      width: abs(current.x - origin.x),
      height: abs(current.y - origin.y)
    ).intersection(bounds)
    updateMarqueeLayers()
    onMouseMovedGlobal(NSEvent.mouseLocation)
  }

  override func mouseUp(with event: NSEvent) {
    guard dragOrigin != nil else { return }
    dragOrigin = nil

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

    if currentRect.width >= 1, currentRect.height >= 1 {
      // Exact sharp rectangular selection matching Snapzy's `AreaSelectionOverlayView`.
      let selectionPath = CGPath(rect: currentRect, transform: nil)
      selectionBorderLayer.path = selectionPath
      selectionBorderLayer.isHidden = false

      if showSelectionAreaOverlay {
        let maskPath = CGMutablePath()
        maskPath.addRect(bounds)
        maskPath.addRect(currentRect)
        reusableDimMaskLayer.path = maskPath
        dimLayer.mask = reusableDimMaskLayer
        insideSelectionOverlayLayer.isHidden = true
      } else {
        dimLayer.mask = nil
        insideSelectionOverlayLayer.path = selectionPath
        insideSelectionOverlayLayer.isHidden = false
      }
      updateSizeIndicator(for: currentRect)
    } else {
      selectionBorderLayer.isHidden = true
      dimLayer.mask = nil
      insideSelectionOverlayLayer.isHidden = true
    }

    CATransaction.commit()
  }
}

// MARK: - Hosted SwiftUI Mode Pill

private struct MemoryCursorModePillHostView: View {
  @ObservedObject var state: MemoryCaptureOverlayState

  var body: some View {
    MemoryCursorModePillView(
      mode: state.mode,
      morphProgress: state.morphProgress,
      morphVelocity: state.morphVelocity,
      isScrollingArmed: state.isScrollingArmed,
      isLeftSide: state.isPillOnLeftSide
    )
    .frame(maxWidth: .infinity, maxHeight: .infinity)
  }
}

@MainActor
private final class MemoryPassthroughHostingView<Content: View>: NSHostingView<Content> {
  nonisolated deinit {}

  override func hitTest(_ point: NSPoint) -> NSView? {
    nil
  }
}
