//
//  QuickAccessEdgePeekController.swift
//  Snapzy
//
//  Owns the collapsed Quick Access edge strips (#591), the compact docked
//  trigger pill, and the expandable Edge Sidebar Panel that displays all
//  parked screenshots and videos in full.
//

import AppKit
import Carbon.HIToolbox
import Combine
import QuartzCore
import SwiftUI

/// Borderless, non-activating window hosting one peek strip or the trigger pill.
///
/// Never assign `ignoresMouseEvents` on a live window, not even `false`: once it is
/// set, AppKit stops letting clicks fall through the transparent pixels, and the
/// window blocks whatever lies behind it. Hidden content sits past the edge, so a
/// hidden strip is already click-through. Only a window about to close sets it.
final class QuickAccessEdgePeekWindow: NSPanel {
  init(contentRect: NSRect) {
    super.init(
      contentRect: contentRect,
      styleMask: [.borderless, .nonactivatingPanel],
      backing: .buffered,
      defer: false
    )
    level = .floating
    isFloatingPanel = true
    hidesOnDeactivate = false
    isOpaque = false
    backgroundColor = .clear
    hasShadow = false
    isReleasedWhenClosed = false
    collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary]
    acceptsMouseMovedEvents = true
    // Same capture rules as the Quick Access panel (#628, #660).
    CaptureChromeWindowRegistry.configureAppWindow(self)
  }

  /// Receives two-finger scrolls over the peek (#591).
  var onScrollWheel: ((NSEvent) -> Void)?
  /// Presents the peek context menu on right-click or Control-click.
  var onContextMenu: ((NSEvent) -> Void)?

  override func sendEvent(_ event: NSEvent) {
    if event.type == .scrollWheel, let onScrollWheel {
      onScrollWheel(event)
      return
    }
    if event.type == .rightMouseDown || (event.type == .leftMouseDown && event.modifierFlags.contains(.control)),
       let onContextMenu {
      onContextMenu(event)
      return
    }
    super.sendEvent(event)
  }

  override func constrainFrameRect(_ frameRect: NSRect, to _: NSScreen?) -> NSRect {
    frameRect
  }

  override var canBecomeKey: Bool {
    false
  }

  override var canBecomeMain: Bool {
    false
  }
}

/// Floating window hosting the expanded bezel-molded Edge Blade drawer.
///
/// Takes the keyboard while open (without activating Snapzy) so its shortcuts work
/// over any app and never act on keys meant for another Snapzy window. Uses
/// `acceptsClicks` instead of `ignoresMouseEvents`; see `QuickAccessEdgePeekWindow`.
final class QuickAccessEdgeShelfWindow: NSPanel {
  var onEscape: (() -> Void)?
  var onScrollWheel: ((NSEvent) -> Void)?
  /// False while the drawer slides open or shut, so a moving button cannot fire.
  var acceptsClicks = false

  init(contentRect: NSRect) {
    super.init(
      contentRect: contentRect,
      styleMask: [.borderless, .nonactivatingPanel],
      backing: .buffered,
      defer: false
    )
    level = NSWindow.Level(rawValue: NSWindow.Level.floating.rawValue + 2)
    isFloatingPanel = true
    hidesOnDeactivate = false
    isOpaque = false
    backgroundColor = .clear
    hasShadow = false
    isReleasedWhenClosed = false
    collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary]
    acceptsMouseMovedEvents = true
    autorecalculatesKeyViewLoop = false
    CaptureChromeWindowRegistry.configureAppWindow(self)
  }

  override func makeFirstResponder(_ responder: NSResponder?) -> Bool {
    if let view = responder as? NSView, view !== contentView {
      return false
    }
    return super.makeFirstResponder(responder)
  }

  override func sendEvent(_ event: NSEvent) {
    switch event.type {
    case .scrollWheel:
      onScrollWheel?(event)
    case .leftMouseDown, .rightMouseDown, .otherMouseDown:
      guard acceptsClicks else { return }
    default:
      break
    }
    super.sendEvent(event)
  }

  override func keyDown(with event: NSEvent) {
    if Int(event.keyCode) == kVK_Escape {
      onEscape?()
      return
    }
    super.keyDown(with: event)
  }

  override func cancelOperation(_: Any?) {
    onEscape?()
  }

  override func constrainFrameRect(_ frameRect: NSRect, to _: NSScreen?) -> NSRect {
    frameRect
  }

  override var canBecomeKey: Bool {
    true
  }

  override var canBecomeMain: Bool {
    false
  }
}

/// Shared 120Hz ProMotion `CADisplayLink` spring animator for Edge Peek strip
/// and trigger window positions. Replaces AppKit's 60Hz `NSWindow.animator().setFrame`
/// with an unconditionally-stable analytical critically-damped spring (`zeta = 1`)
/// that preserves live velocity across rapid consecutive gestures and moves windows
/// via `setFrameOrigin` (`display: false`, zero `NSHostingView` re-layout).
@MainActor
private final class QuickAccessEdgeWindowSpringDriver: NSObject {
  private struct BodyState {
    weak var window: NSWindow?
    var currentX: CGFloat
    var currentY: CGFloat
    var velocityX: CGFloat = 0
    var velocityY: CGFloat = 0
    var targetFrame: CGRect
    var delayRemaining: TimeInterval
  }

  /// Natural angular frequency (rad/s) — snappy, fluid, zero-overshoot settle (~220ms).
  private let omega: CGFloat = 25.0
  private let positionEpsilon: CGFloat = 0.35
  private let velocityEpsilon: CGFloat = 4.0

  private var bodies: [ObjectIdentifier: BodyState] = [:]
  private var activeDisplayLink: AnyObject?
  private var fallbackTimer: Timer?
  private var lastTimestamp: CFTimeInterval?

  func animate(
    window: NSWindow,
    to targetFrame: CGRect,
    delay: TimeInterval = 0,
    screen: NSScreen?
  ) {
    let key = ObjectIdentifier(window)
    if var existing = bodies[key], existing.window === window {
      if existing.targetFrame.size != targetFrame.size {
        window.setFrame(
          CGRect(origin: CGPoint(x: existing.currentX, y: existing.currentY), size: targetFrame.size),
          display: false
        )
      }
      existing.targetFrame = targetFrame
      // Only a strip still waiting for its turn can wait longer. One already in
      // motion keeps moving to the new target instead of freezing mid-air.
      if existing.delayRemaining > 0 {
        existing.delayRemaining = max(existing.delayRemaining, delay)
      }
      bodies[key] = existing
      ensureRunning(on: screen ?? window.screen)
      return
    }

    guard window.frame != targetFrame else { return }
    if window.frame.size != targetFrame.size {
      window.setFrame(CGRect(origin: window.frame.origin, size: targetFrame.size), display: false)
    }

    bodies[key] = BodyState(
      window: window,
      currentX: window.frame.origin.x,
      currentY: window.frame.origin.y,
      targetFrame: targetFrame,
      delayRemaining: max(0, delay)
    )
    ensureRunning(on: screen ?? window.screen)
  }

  func snap(window: NSWindow, to frame: CGRect) {
    bodies[ObjectIdentifier(window)] = nil
    if window.frame != frame {
      window.setFrame(frame, display: true)
    }
    stopIfIdle()
  }

  func cancel(window: NSWindow) {
    bodies[ObjectIdentifier(window)] = nil
    stopIfIdle()
  }

  func stopAll() {
    bodies.removeAll()
    tearDownTicker()
  }

  private func ensureRunning(on screen: NSScreen?) {
    guard activeDisplayLink == nil, fallbackTimer == nil else { return }
    guard let hostScreen = screen ?? NSScreen.main ?? NSScreen.screens.first else {
      flushImmediately()
      return
    }
    lastTimestamp = nil
    if #available(macOS 14.0, *) {
      let link = hostScreen.displayLink(target: self, selector: #selector(handleDisplayLinkTick(_:)))
      link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
      link.add(to: .main, forMode: .common)
      activeDisplayLink = link
    } else {
      let timer = Timer(timeInterval: 1.0 / 120.0, repeats: true) { [weak self] _ in
        MainActor.assumeIsolated {
          self?.advance(at: CACurrentMediaTime())
        }
      }
      RunLoop.main.add(timer, forMode: .common)
      fallbackTimer = timer
    }
  }

  private func flushImmediately() {
    for state in bodies.values {
      state.window?.setFrame(state.targetFrame, display: true)
    }
    bodies.removeAll()
  }

  private func stopIfIdle() {
    guard bodies.isEmpty else { return }
    tearDownTicker()
  }

  private func tearDownTicker() {
    if #available(macOS 14.0, *), let link = activeDisplayLink as? CADisplayLink {
      link.invalidate()
    }
    activeDisplayLink = nil
    fallbackTimer?.invalidate()
    fallbackTimer = nil
    lastTimestamp = nil
  }

  @available(macOS 14.0, *)
  @objc private func handleDisplayLinkTick(_ link: CADisplayLink) {
    advance(at: link.timestamp)
  }

  private func advance(at now: CFTimeInterval) {
    let rawDt = lastTimestamp.map { now - $0 } ?? (1.0 / 120.0)
    lastTimestamp = now
    let dt = min(max(rawDt, 1.0 / 240.0), 1.0 / 20.0)

    var finishedKeys: [ObjectIdentifier] = []

    for (key, var body) in bodies {
      guard let window = body.window else {
        finishedKeys.append(key)
        continue
      }

      if body.delayRemaining > 0 {
        body.delayRemaining = max(0, body.delayRemaining - dt)
        bodies[key] = body
        continue
      }

      let dtCG = CGFloat(dt)
      let expTerm = CGFloat(exp(Double(-omega * dtCG)))

      let dx0 = body.currentX - body.targetFrame.origin.x
      let tempX = (body.velocityX + omega * dx0) * dtCG
      let dx1 = (dx0 + tempX) * expTerm
      let vx1 = (body.velocityX - omega * tempX) * expTerm

      let dy0 = body.currentY - body.targetFrame.origin.y
      let tempY = (body.velocityY + omega * dy0) * dtCG
      let dy1 = (dy0 + tempY) * expTerm
      let vy1 = (body.velocityY - omega * tempY) * expTerm

      let settledX = abs(dx1) <= positionEpsilon && abs(vx1) <= velocityEpsilon
      let settledY = abs(dy1) <= positionEpsilon && abs(vy1) <= velocityEpsilon

      if settledX, settledY {
        window.setFrameOrigin(body.targetFrame.origin)
        finishedKeys.append(key)
      } else {
        body.currentX = body.targetFrame.origin.x + dx1
        body.currentY = body.targetFrame.origin.y + dy1
        body.velocityX = vx1
        body.velocityY = vy1
        window.setFrameOrigin(CGPoint(x: body.currentX, y: body.currentY))
        bodies[key] = body
      }
    }

    for key in finishedKeys {
      bodies[key] = nil
    }
    stopIfIdle()
  }
}

@MainActor
final class QuickAccessEdgePeekController {
  private struct Entry {
    let window: QuickAccessEdgePeekWindow
    let model: QuickAccessEdgePeekModel
  }

  private static let waveStepDelay: TimeInterval = 0.012
  private static let maxWaveDelay: TimeInterval = 0.072
  private static let revealWaveStepDelay: TimeInterval = 0.016
  private static let maxRevealWaveDelay: TimeInterval = 0.112
  private static let insertionSlotLeadDelay: TimeInterval = 0.035
  private static let stripRevealLeadDelay: TimeInterval = 0.135
  private static let shelfOrderOutDelay: TimeInterval = 0.34
  private static let interactiveMorphSpan: CGFloat = 200
  /// Long enough for the exit spring to settle before the window closes.
  private static let exitDuration: TimeInterval = 0.38

  /// Callbacks wired by `QuickAccessManager`.
  var onRestore: ((UUID) -> Void)?
  var onCopy: ((UUID) -> Void)?
  var onCopyInPlace: ((UUID) -> Void)?
  var onDismiss: ((UUID) -> Void)?
  var onDragCompleted: ((UUID) -> Void)?
  var onOpenEditor: ((UUID) -> Void)?
  var onPin: ((UUID, NSRect?) -> Void)?
  var onSaveOrReveal: ((UUID) -> Void)?
  var onRestoreAll: (() -> Void)?
  var onDismissAll: (() -> Void)?

  private var entries: [UUID: Entry] = [:]
  private let windowSpringDriver = QuickAccessEdgeWindowSpringDriver()
  private var restoreSwipes: [UUID: RestoreSwipe] = [:]

  private var triggerWindow: QuickAccessEdgePeekWindow?
  private var triggerModel: QuickAccessEdgeShelfTriggerModel?
  private var triggerSwipe = RestoreSwipe()

  private var shelfWindow: QuickAccessEdgeShelfWindow?
  private var shelfModel: QuickAccessEdgeShelfModel?
  private var shelfPresentation: QuickAccessEdgeShelfPresentationModel?
  private var shelfPrewarmTask: Task<Void, Never>?
  private var shelfRetractTracker = QuickAccessVerticalSwipeTracker()
  private var shelfRetractCandidate = false
  private var shelfRetractPendingDx: CGFloat = 0
  private var shelfRetractPendingDy: CGFloat = 0
  private var shelfRetractRejected = false
  private var shelfRetractLastTimestamp: TimeInterval = 0
  private var isInteractiveExpandingFromTrigger = false
  private var latestStripFrames: [CGRect] = []
  private(set) var isSidebarExpanded = false
  private var shelfTransitionToken: UInt64 = 0
  private var shelfOutsideClickGlobalMonitor: Any?
  private var shelfOutsideClickLocalMonitor: Any?
  private var shelfEscapeLocalMonitor: Any?

  /// One two-finger move over a peek; the first real movement picks the axis.
  private struct RestoreSwipe {
    enum Axis {
      /// Fingers up restores.
      case vertical
      /// Fingers sideways, back out of the edge, restores.
      case horizontal
    }

    var tracker = QuickAccessVerticalSwipeTracker()
    var hapticGate = QuickAccessCollapseHapticGate()
    var axis: Axis = .vertical
    var isCandidate = false
    var pendingDx: CGFloat = 0
    var pendingDy: CGFloat = 0
    var rejectedUntilEnd = false
    var lastTimestamp: TimeInterval = 0
  }

  private var order: [UUID] = []
  private var latestCollapsedItems: [QuickAccessItem] = []
  /// How many cards "Restore (N)" brings back right now.
  private var restoreAllCount = 0
  private var position: QuickAccessPosition = .bottomRight
  private var scale: CGFloat = 1
  private var visibleFrame: CGRect = .zero
  private weak var currentScreen: NSScreen?

  private var reduceMotion: Bool {
    NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
  }

  /// Explicit and nonisolated: see #668.
  nonisolated deinit {}

  /// IDs of the strips on screen, in stack order.
  var collapsedIDs: [UUID] {
    order
  }

  func window(for id: UUID) -> NSWindow? {
    entries[id]?.window
  }

  var sidebarWindow: NSWindow? {
    isSidebarExpanded ? shelfWindow : nil
  }

  /// Brings the strips, trigger pill, and expanded Edge Blade in line with the
  /// current items. Idempotent: call it on every item, position, scale or display change.
  func sync(
    items: [QuickAccessItem],
    position: QuickAccessPosition,
    scale: CGFloat,
    screen: NSScreen
  ) {
    let orderedStrips = QuickAccessStackCapacityPolicy.orderedEdgeStripItems(items, position: position)
    let orderedSidebar = QuickAccessStackCapacityPolicy.orderedSidebarItems(items)
    latestCollapsedItems = orderedSidebar
    restoreAllCount = QuickAccessStackCapacityPolicy.itemIDsToRestoreAll(in: items).count
    let collapsedIDs = Set(orderedStrips.map(\.id))
    let sideChanged = position.isLeftSide != self.position.isLeftSide
    let hadExistingStrips = !entries.isEmpty
    let hasNewInsertion = hadExistingStrips && orderedStrips.contains { entries[$0.id] == nil }

    self.position = position
    self.scale = scale
    visibleFrame = screen.visibleFrame
    currentScreen = screen

    for id in Array(entries.keys) where !collapsedIDs.contains(id) {
      remove(id)
    }
    order = orderedStrips.map(\.id)

    let strips = QuickAccessEdgePeekLayout.stripFrames(
      count: order.count,
      position: position,
      visibleFrame: visibleFrame,
      scale: scale,
      reservingTriggerSpace: true
    )
    latestStripFrames = strips
    let frames = strips.map { QuickAccessEdgePeekLayout.windowFrame(forStrip: $0, position: position) }
    let isBottomCorner = position == .bottomLeft || position == .bottomRight
    let headIndex = isBottomCorner ? max(0, orderedStrips.count - 1) : 0

    for (index, item) in orderedStrips.enumerated() {
      let frame = frames[index]
      if let entry = entries[item.id] {
        update(entry.model, with: item)
        let waveSteps = max(0, abs(index - headIndex) - 1)
        let waveDelay = (hasNewInsertion && !sideChanged)
          ? min(Self.maxWaveDelay, TimeInterval(waveSteps) * Self.waveStepDelay)
          : 0
        place(entry.window, at: frame, animated: !sideChanged, delay: waveDelay)
        syncStripVisibilityForSidebarState(entry)
      } else {
        insert(item, at: frame, waitForSlotWave: hasNewInsertion && !sideChanged)
      }
    }

    // Avoid O(N) synchronous WindowServer `orderFrontRegardless()` IPC calls on
    // every collapse: in bottom corners, `insert` already placed the new head card
    // above older strips; only re-stack on side changes or top-corner head inserts.
    if !isSidebarExpanded, sideChanged || (hasNewInsertion && !isBottomCorner) {
      let backToFront = isBottomCorner ? orderedStrips : Array(orderedStrips.reversed())
      for item in backToFront {
        entries[item.id]?.window.orderFrontRegardless()
      }
    }

    syncTriggerTab(collapsed: orderedSidebar, stripFrames: strips, sideChanged: sideChanged)
    syncExpandedSidebar(collapsed: orderedSidebar, sideChanged: sideChanged)

    if !orderedSidebar.isEmpty, shelfWindow == nil {
      scheduleShelfPrewarm()
    }
  }

  func closeAll() {
    shelfPrewarmTask?.cancel()
    shelfPrewarmTask = nil
    windowSpringDriver.stopAll()
    tearDownSidebarImmediately()
    closeTriggerTabImmediately()
    for id in Array(entries.keys) {
      entries[id]?.window.close()
    }
    entries.removeAll()
    restoreSwipes.removeAll()
    latestCollapsedItems.removeAll()
    latestStripFrames.removeAll()
    order.removeAll()
  }

  // MARK: - Sidebar Open / Close (120Hz Realtime Dynamic Island Bezel Morph)

  private func scheduleShelfPrewarm() {
    shelfPrewarmTask?.cancel()
    shelfPrewarmTask = Task { @MainActor [weak self] in
      // Wait until all 120Hz card-collapse, stack-reflow, and edge-wave animations
      // have completely settled so `NSHostingView` allocation never steals a frame.
      try? await Task.sleep(nanoseconds: 550_000_000)
      guard !Task.isCancelled,
            let self,
            !self.latestCollapsedItems.isEmpty,
            shelfWindow == nil else { return }
      _ = prepareShelfHost()
    }
  }

  @discardableResult
  private func prepareShelfHost() -> (
    QuickAccessEdgeShelfWindow,
    QuickAccessEdgeShelfModel,
    QuickAccessEdgeShelfPresentationModel,
    Bool
  ) {
    let canvasFrame = QuickAccessEdgePeekLayout.sidebarCanvasWindowFrame(
      position: position,
      visibleFrame: visibleFrame
    )

    if let existingWindow = shelfWindow,
       let existingModel = shelfModel,
       let existingPresentation = shelfPresentation {
      if existingModel.items != latestCollapsedItems {
        existingModel.items = latestCollapsedItems
      }
      if existingModel.restoreAllCount != restoreAllCount {
        existingModel.restoreAllCount = restoreAllCount
      }
      if existingModel.isLeftSide != position.isLeftSide {
        existingModel.isLeftSide = position.isLeftSide
      }
      if existingPresentation.isLeftSide != position.isLeftSide {
        existingPresentation.isLeftSide = position.isLeftSide
      }
      let dragEnabled = QuickAccessManager.shared.dragDropEnabled
      if existingModel.dragDropEnabled != dragEnabled {
        existingModel.dragDropEnabled = dragEnabled
      }
      updateShelfMorphRects(
        model: existingModel,
        presentation: existingPresentation,
        canvasFrame: canvasFrame,
        animated: false
      )
      windowSpringDriver.snap(window: existingWindow, to: canvasFrame)
      return (existingWindow, existingModel, existingPresentation, false)
    }

    let freshModel = QuickAccessEdgeShelfModel(
      items: latestCollapsedItems,
      isLeftSide: position.isLeftSide,
      dragDropEnabled: QuickAccessManager.shared.dragDropEnabled
    )
    let freshPresentation = QuickAccessEdgeShelfPresentationModel(isLeftSide: position.isLeftSide)
    freshPresentation.progress = 0

    freshModel.restoreAllCount = restoreAllCount
    freshModel.onLayoutModeChanged = { [weak self] in
      self?.animateShelfHeightForLayoutMode()
    }
    freshModel.onInteractiveGripScrub = { [weak self] outward in
      self?.scrubExpandedShelfCollapse(outwardDistance: outward)
    }
    freshModel.onInteractiveGripEnd = { [weak self] outward, velocity in
      self?.finishExpandedShelfScrub(outwardDistance: outward, outwardVelocity: velocity)
    }
    updateShelfMorphRects(
      model: freshModel,
      presentation: freshPresentation,
      canvasFrame: canvasFrame,
      animated: false
    )

    let freshWindow = QuickAccessEdgeShelfWindow(contentRect: canvasFrame)
    freshWindow.onEscape = { [weak self] in
      self?.collapseSidebar()
    }
    freshWindow.onScrollWheel = { [weak self] event in
      self?.handleShelfScrollWheel(event)
    }

    let shelfView = QuickAccessEdgeShelfView(
      model: freshModel,
      onCollapseSidebar: { [weak self] in self?.collapseSidebar() },
      onRestoreItem: { [weak self] id in self?.restoreFromSidebar(id) },
      onCopyItem: { [weak self] id in
        if let onCopyInPlace = self?.onCopyInPlace {
          onCopyInPlace(id)
        } else {
          self?.onCopy?(id)
        }
      },
      onOpenEditor: { [weak self] id in
        self?.collapseSidebar()
        self?.onOpenEditor?(id)
      },
      onPinItem: { [weak self] id in
        let frame = self?.currentSidebarPanelFrame()
        self?.onPin?(id, frame)
      },
      onSaveOrRevealItem: { [weak self] id in self?.onSaveOrReveal?(id) },
      onDismissItem: { [weak self] id in self?.onDismiss?(id) },
      onDragCompleted: { [weak self] id in self?.onDragCompleted?(id) },
      onRestoreAll: { [weak self] in
        self?.collapseSidebar()
        self?.onRestoreAll?()
      },
      onDismissAll: { [weak self] in
        self?.collapseSidebar()
        self?.onDismissAll?()
      }
    )

    let stageHostView = QuickAccessEdgeShelfStageHostView(
      presentation: freshPresentation,
      shelfContent: shelfView
    )
    let hostingView = QuickAccessEdgePeekHostingView(rootView: stageHostView)
    hostingView.frame = NSRect(origin: .zero, size: canvasFrame.size)
    hostingView.autoresizingMask = [.width, .height]
    freshWindow.contentView = hostingView

    shelfWindow = freshWindow
    shelfModel = freshModel
    shelfPresentation = freshPresentation
    return (freshWindow, freshModel, freshPresentation, true)
  }

  private func updateShelfMorphRects(
    model: QuickAccessEdgeShelfModel,
    presentation: QuickAccessEdgeShelfPresentationModel,
    canvasFrame: CGRect,
    animated: Bool
  ) {
    let pillScreenRect = QuickAccessEdgePeekLayout.triggerPillScreenFrame(
      stripFrames: latestStripFrames,
      position: position,
      visibleFrame: visibleFrame
    )
    let panelScreenRect = QuickAccessEdgePeekLayout.sidebarPanelFrame(
      itemCount: max(1, model.items.count),
      position: position,
      visibleFrame: visibleFrame,
      cardHeights: model.items.map { QuickAccessEdgePeekLayout.sidebarCardHeight(forMediaSize: $0.thumbnail.size) },
      preferFullStreamHeight: model.layoutMode == .stream
    )
    let pillCanvas = QuickAccessNotchMorphGeometry.canvasRect(
      forScreenRect: pillScreenRect,
      inCanvasScreenFrame: canvasFrame,
      isLeftSide: position.isLeftSide
    )
    let bladeCanvas = QuickAccessNotchMorphGeometry.canvasRect(
      forScreenRect: panelScreenRect,
      inCanvasScreenFrame: canvasFrame,
      isLeftSide: position.isLeftSide
    )

    let applyRects = {
      if presentation.canvasSize != canvasFrame.size {
        presentation.canvasSize = canvasFrame.size
      }
      if presentation.pillCanvasRect != pillCanvas {
        presentation.pillCanvasRect = pillCanvas
      }
      if presentation.bladeCanvasRect != bladeCanvas {
        presentation.bladeCanvasRect = bladeCanvas
      }
    }

    if animated, !reduceMotion {
      withAnimation(QuickAccessEdgeShelfView.layoutHeightSpring) {
        applyRects()
      }
    } else {
      var tx = Transaction()
      tx.disablesAnimations = true
      withTransaction(tx) {
        applyRects()
      }
    }
  }

  private func animateShelfHeightForLayoutMode() {
    guard let shelfModel, let shelfPresentation else { return }
    let canvasFrame = QuickAccessEdgePeekLayout.sidebarCanvasWindowFrame(
      position: position,
      visibleFrame: visibleFrame
    )
    updateShelfMorphRects(
      model: shelfModel,
      presentation: shelfPresentation,
      canvasFrame: canvasFrame,
      animated: true
    )
  }

  func expandSidebar(initialVelocity: Double = 0) {
    guard !latestCollapsedItems.isEmpty else { return }
    if isSidebarExpanded, !isInteractiveExpandingFromTrigger {
      return
    }
    isSidebarExpanded = true
    isInteractiveExpandingFromTrigger = false
    shelfTransitionToken &+= 1
    let token = shelfTransitionToken

    let (window, _, presentation, isColdBuild) = prepareShelfHost()

    window.acceptsClicks = true
    window.alphaValue = 1
    installSidebarDismissMonitors()

    if reduceMotion {
      presentation.progress = 1
      triggerModel?.isVisible = false
      for entry in entries.values {
        entry.model.isHovered = false
        entry.model.phase = .hidden
      }
      window.orderFrontRegardless()
      window.makeKey()
      return
    }

    window.orderFrontRegardless()
    window.makeKey()
    if isColdBuild {
      Task { @MainActor in
        await Task.yield()
        guard self.shelfTransitionToken == token, self.isSidebarExpanded else { return }
        withAnimation(QuickAccessEdgeShelfView.expandSpring(initialVelocity: initialVelocity)) {
          presentation.progress = 1
        }
      }
    } else {
      withAnimation(QuickAccessEdgeShelfView.expandSpring(initialVelocity: initialVelocity)) {
        presentation.progress = 1
      }
    }

    // Tuck underlying trigger pill and strips behind the 0pt bezel on the very
    // next turn after frame 0 commits to the Render Server, so they are always
    // parked at `-12pt` behind the bezel ready to glide smoothly back out on collapse.
    Task { @MainActor in
      await Task.yield()
      if isColdBuild {
        await Task.yield()
      }
      guard self.shelfTransitionToken == token, self.isSidebarExpanded else { return }
      self.triggerModel?.isHovered = false
      self.triggerModel?.isVisible = false
      for entry in self.entries.values {
        entry.model.isHovered = false
        entry.model.phase = .hidden
      }
    }
  }

  func collapseSidebar(initialVelocity: Double = 0) {
    guard isSidebarExpanded || isInteractiveExpandingFromTrigger else { return }
    isSidebarExpanded = false
    isInteractiveExpandingFromTrigger = false
    removeSidebarDismissMonitors()
    shelfTransitionToken &+= 1
    let token = shelfTransitionToken
    shelfModel?.stopPlaybackSignal.send()

    guard let window = shelfWindow, let presentation = shelfPresentation else {
      revealUnderlyingStripsInWave(token: token, immediate: true)
      return
    }

    window.acceptsClicks = false

    if reduceMotion || latestCollapsedItems.isEmpty {
      var tx = Transaction()
      tx.disablesAnimations = true
      withTransaction(tx) {
        presentation.progress = 0
      }
      window.orderOut(nil)
      revealUnderlyingStripsInWave(token: token, immediate: true)
    } else {
      // Frame 0: ONLY animate the isolated outer presentation stage into the bezel.
      // `QuickAccessEdgeShelfView` and its cards execute 0 `body` diffs.
      withAnimation(QuickAccessEdgeShelfView.collapseSpring(initialVelocity: initialVelocity)) {
        presentation.progress = 0
      }

      // As the blade retracts past the resting strip column, glide the trigger tab
      // and parked strips smoothly back out from behind the bezel in a soft wave.
      Task { @MainActor in
        try? await Task.sleep(nanoseconds: UInt64(Self.stripRevealLeadDelay * 1_000_000_000))
        guard self.shelfTransitionToken == token, !self.isSidebarExpanded else { return }
        self.revealUnderlyingStripsInWave(token: token, immediate: false)
      }

      // Order out only after the spring has 100% settled past the physical bezel.
      Task { @MainActor in
        try? await Task.sleep(nanoseconds: UInt64(Self.shelfOrderOutDelay * 1_000_000_000))
        guard self.shelfTransitionToken == token, !self.isSidebarExpanded else { return }
        window.orderOut(nil)
      }
    }
  }

  /// Synchronously orders out the Edge Blade drawer in 0ms without waiting for
  /// a spring animation so incoming screenshots, screen recordings, and frozen
  /// overlays never capture or get obstructed by an open sidebar panel.
  func collapseSidebarImmediately() {
    // `isVisible` also covers the closing spring, which still draws the drawer.
    guard isSidebarExpanded || isInteractiveExpandingFromTrigger || shelfWindow?.isVisible == true else { return }
    isSidebarExpanded = false
    isInteractiveExpandingFromTrigger = false
    removeSidebarDismissMonitors()
    shelfTransitionToken &+= 1
    let token = shelfTransitionToken
    shelfModel?.stopPlaybackSignal.send()

    if let presentation = shelfPresentation {
      var tx = Transaction()
      tx.disablesAnimations = true
      withTransaction(tx) {
        presentation.progress = 0
      }
    }
    if let window = shelfWindow {
      window.acceptsClicks = false
      window.orderOut(nil)
    }
    revealUnderlyingStripsInWave(token: token, immediate: true)
  }

  private func revealUnderlyingStripsInWave(token: UInt64, immediate: Bool) {
    guard !latestCollapsedItems.isEmpty, !isSidebarExpanded else { return }

    if let triggerModel, let triggerWindow {
      triggerWindow.alphaValue = 1
      triggerModel.isVisible = true
      triggerWindow.orderFrontRegardless()
    }

    let isBottomCorner = position == .bottomLeft || position == .bottomRight
    let revealSequence = isBottomCorner ? Array(order.reversed()) : order

    if immediate || reduceMotion {
      for id in revealSequence {
        guard let entry = entries[id] else { continue }
        entry.window.alphaValue = 1
        entry.model.phase = .resting
      }
      return
    }

    for (step, id) in revealSequence.enumerated() {
      let delay = min(Self.maxRevealWaveDelay, TimeInterval(step) * Self.revealWaveStepDelay)
      if delay == 0 {
        if let entry = entries[id] {
          entry.window.alphaValue = 1
          entry.model.phase = .resting
        }
      } else {
        Task { @MainActor [weak self] in
          try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
          guard let self,
                shelfTransitionToken == token,
                !self.isSidebarExpanded,
                let entry = entries[id] else { return }
          entry.window.alphaValue = 1
          entry.model.phase = .resting
        }
      }
    }
  }

  private func scrubExpandedShelfCollapse(outwardDistance: CGFloat) {
    guard isSidebarExpanded, let shelfPresentation, !reduceMotion else { return }
    let normalized = outwardDistance / Self.interactiveMorphSpan
    let targetProgress: CGFloat = if normalized <= 0 {
      1.0 - normalized * 0.16
    } else {
      max(0.02, 1.0 - normalized)
    }
    var tx = Transaction()
    tx.disablesAnimations = true
    withTransaction(tx) {
      shelfPresentation.progress = targetProgress
    }
  }

  private func finishExpandedShelfScrub(outwardDistance: CGFloat, outwardVelocity: CGFloat) {
    guard isSidebarExpanded, let shelfPresentation else { return }
    let normalizedVelocity = Double(-outwardVelocity / Self.interactiveMorphSpan)
    if outwardDistance >= 52 || (outwardDistance >= 14 && outwardVelocity >= 360) {
      NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .default)
      collapseSidebar(initialVelocity: normalizedVelocity)
    } else {
      withAnimation(QuickAccessEdgeShelfView.expandSpring(initialVelocity: normalizedVelocity)) {
        shelfPresentation.progress = 1
      }
    }
  }

  private func currentSidebarPanelFrame() -> CGRect {
    QuickAccessEdgePeekLayout.sidebarPanelFrame(
      itemCount: max(1, latestCollapsedItems.count),
      position: position,
      visibleFrame: visibleFrame,
      cardHeights: latestCollapsedItems.map {
        QuickAccessEdgePeekLayout.sidebarCardHeight(forMediaSize: $0.thumbnail.size)
      },
      preferFullStreamHeight: shelfModel?.layoutMode == .stream
    )
  }

  private func syncExpandedSidebar(collapsed: [QuickAccessItem], sideChanged: Bool) {
    guard isSidebarExpanded else { return }
    if collapsed.isEmpty {
      collapseSidebar()
      return
    }
    guard let shelfModel, let shelfPresentation, let shelfWindow else { return }
    shelfModel.items = collapsed
    shelfModel.restoreAllCount = restoreAllCount
    shelfModel.isLeftSide = position.isLeftSide
    shelfPresentation.isLeftSide = position.isLeftSide
    shelfModel.dragDropEnabled = QuickAccessManager.shared.dragDropEnabled

    let canvasFrame = QuickAccessEdgePeekLayout.sidebarCanvasWindowFrame(
      position: position,
      visibleFrame: visibleFrame
    )
    windowSpringDriver.snap(window: shelfWindow, to: canvasFrame)
    updateShelfMorphRects(
      model: shelfModel,
      presentation: shelfPresentation,
      canvasFrame: canvasFrame,
      animated: !sideChanged
    )
  }

  private func tearDownSidebarImmediately() {
    isSidebarExpanded = false
    isInteractiveExpandingFromTrigger = false
    shelfTransitionToken &+= 1
    removeSidebarDismissMonitors()
    if let shelfWindow {
      windowSpringDriver.cancel(window: shelfWindow)
      shelfWindow.close()
    }
    shelfWindow = nil
    shelfModel = nil
    shelfPresentation = nil
  }

  private func installSidebarDismissMonitors() {
    removeSidebarDismissMonitors()

    let clickMask: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
    shelfOutsideClickGlobalMonitor = NSEvent.addGlobalMonitorForEvents(matching: clickMask) { [weak self] _ in
      MainActor.assumeIsolated {
        self?.dismissSidebarIfClickedOutside()
      }
    }
    shelfOutsideClickLocalMonitor = NSEvent.addLocalMonitorForEvents(matching: clickMask) { [weak self] event in
      MainActor.assumeIsolated {
        guard let self else { return }
        // Clicks on the blade itself are sorted out by frame below, so the window's
        // empty area dismisses like any other outside click. Menus never dismiss.
        if let eventWindow = event.window,
           String(describing: type(of: eventWindow)).contains("Menu") {
          return
        }
        self.dismissSidebarIfClickedOutside()
      }
      return event
    }
    shelfEscapeLocalMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown]) { [weak self] event in
      var consumed = false
      MainActor.assumeIsolated {
        // Keys typed into another Snapzy window (Annotate, Settings) are not ours.
        guard let self, self.isSidebarExpanded, event.window === self.shelfWindow else { return }
        if Int(event.keyCode) == kVK_Escape {
          self.collapseSidebar()
          consumed = true
        } else {
          consumed = self.handleSidebarKeyDown(event)
        }
      }
      return consumed ? nil : event
    }
  }

  /// The drawer floats above the stack, so close it or the restored card stays
  /// hidden behind it while its countdown runs.
  private func restoreFromSidebar(_ id: UUID) {
    collapseSidebar()
    onRestore?(id)
  }

  private func handleSidebarKeyDown(_ event: NSEvent) -> Bool {
    guard let shelfModel else { return false }
    let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)

    switch Int(event.keyCode) {
    case kVK_UpArrow, kVK_LeftArrow:
      shelfModel.moveSelection(by: -1)
      return true
    case kVK_DownArrow, kVK_RightArrow:
      shelfModel.moveSelection(by: 1)
      return true
    case kVK_Return:
      guard let selected = shelfModel.selectedItem else { return false }
      if flags.contains(.command) {
        collapseSidebar()
        onOpenEditor?(selected.id)
      } else {
        restoreFromSidebar(selected.id)
      }
      return true
    case kVK_ANSI_C where flags.contains(.command):
      guard let selected = shelfModel.selectedItem else { return false }
      if let onCopyInPlace {
        onCopyInPlace(selected.id)
      } else {
        onCopy?(selected.id)
      }
      return true
    case kVK_Delete:
      guard let selected = shelfModel.selectedItem else { return false }
      onDismiss?(selected.id)
      return true
    default:
      return false
    }
  }

  private func handleShelfScrollWheel(_ event: NSEvent) {
    guard isSidebarExpanded, event.hasPreciseScrollingDeltas else { return }

    if shelfRetractTracker.isTracking {
      let lifted = !event.momentumPhase.isEmpty || event.phase.contains(.ended)
      if !lifted {
        let fingerX = QuickAccessVerticalSwipeHelpers.fingerDeltaX(
          scrollingDeltaX: event.scrollingDeltaX,
          isDirectionInvertedFromDevice: event.isDirectionInvertedFromDevice
        )
        let outward = -QuickAccessVerticalSwipeHelpers.inwardDelta(
          fingerDeltaX: fingerX,
          isLeftSide: position.isLeftSide
        )
        if let update = shelfRetractTracker.add(fingerDelta: outward, timestamp: event.timestamp),
           case let .changed(distance) = update {
          scrubExpandedShelfCollapse(outwardDistance: distance)
        }
      }
      if lifted || event.phase.contains(.cancelled) {
        if event.phase.contains(.cancelled) {
          _ = shelfRetractTracker.finish(cancelled: true)
          finishExpandedShelfScrub(outwardDistance: 0, outwardVelocity: 0)
        } else if case let .ended(distance, velocity) = shelfRetractTracker.finish(cancelled: false) {
          finishExpandedShelfScrub(outwardDistance: distance, outwardVelocity: velocity)
        }
      }
      return
    }

    if event.timestamp - shelfRetractLastTimestamp > 0.12 {
      shelfRetractRejected = false
    }
    shelfRetractLastTimestamp = event.timestamp

    if event.phase.contains(.ended) || event.phase.contains(.cancelled) || !event.momentumPhase.isEmpty {
      shelfRetractCandidate = false
      shelfRetractPendingDx = 0
      shelfRetractPendingDy = 0
      shelfRetractRejected = false
      return
    }

    if event.phase.contains(.began) {
      shelfRetractCandidate = true
      shelfRetractPendingDx = 0
      shelfRetractPendingDy = 0
      shelfRetractRejected = false
    } else if !shelfRetractCandidate, !shelfRetractRejected,
              event.phase.contains(.changed) {
      shelfRetractCandidate = true
      shelfRetractPendingDx = 0
      shelfRetractPendingDy = 0
    }

    guard shelfRetractCandidate, event.scrollingDeltaX != 0 || event.scrollingDeltaY != 0 else {
      return
    }

    shelfRetractPendingDx += event.scrollingDeltaX
    shelfRetractPendingDy += event.scrollingDeltaY
    guard hypot(shelfRetractPendingDx, shelfRetractPendingDy) >= 1.6 else { return }

    shelfRetractCandidate = false
    guard QuickAccessVerticalSwipeHelpers.isHorizontalDominant(
      scrollingDeltaX: shelfRetractPendingDx,
      scrollingDeltaY: shelfRetractPendingDy,
      hasPreciseScrollingDeltas: event.hasPreciseScrollingDeltas
    ) else {
      shelfRetractRejected = true
      shelfRetractPendingDx = 0
      shelfRetractPendingDy = 0
      return
    }

    let fingerX = QuickAccessVerticalSwipeHelpers.fingerDeltaX(
      scrollingDeltaX: shelfRetractPendingDx,
      isDirectionInvertedFromDevice: event.isDirectionInvertedFromDevice
    )
    shelfRetractPendingDx = 0
    shelfRetractPendingDy = 0

    let outward = -QuickAccessVerticalSwipeHelpers.inwardDelta(
      fingerDeltaX: fingerX,
      isLeftSide: position.isLeftSide
    )
    guard outward > 0 else {
      shelfRetractRejected = true
      return
    }

    shelfRetractTracker.begin(timestamp: event.timestamp)
    if let update = shelfRetractTracker.add(fingerDelta: outward, timestamp: event.timestamp),
       case let .changed(distance) = update {
      scrubExpandedShelfCollapse(outwardDistance: distance)
    }
  }

  private func dismissSidebarIfClickedOutside() {
    guard isSidebarExpanded else { return }
    let pointer = NSEvent.mouseLocation
    if !currentSidebarPanelFrame().contains(pointer) {
      collapseSidebar()
    }
  }

  private func removeSidebarDismissMonitors() {
    if let shelfOutsideClickGlobalMonitor {
      NSEvent.removeMonitor(shelfOutsideClickGlobalMonitor)
      self.shelfOutsideClickGlobalMonitor = nil
    }
    if let shelfOutsideClickLocalMonitor {
      NSEvent.removeMonitor(shelfOutsideClickLocalMonitor)
      self.shelfOutsideClickLocalMonitor = nil
    }
    if let shelfEscapeLocalMonitor {
      NSEvent.removeMonitor(shelfEscapeLocalMonitor)
      self.shelfEscapeLocalMonitor = nil
    }
  }

  // MARK: - Trigger Tab

  private func syncTriggerTab(
    collapsed: [QuickAccessItem],
    stripFrames: [CGRect],
    sideChanged: Bool
  ) {
    guard !collapsed.isEmpty else {
      closeTriggerTabAnimated()
      return
    }

    let frame = QuickAccessEdgePeekLayout.triggerTabWindowFrame(
      stripFrames: stripFrames,
      position: position,
      visibleFrame: visibleFrame
    )
    let hasVideos = collapsed.contains(where: \.isVideo)

    if let triggerWindow, let triggerModel {
      if triggerModel.count != collapsed.count {
        triggerModel.count = collapsed.count
      }
      if triggerModel.hasVideos != hasVideos {
        triggerModel.hasVideos = hasVideos
      }
      if triggerModel.isLeftSide != position.isLeftSide {
        triggerModel.isLeftSide = position.isLeftSide
      }
      place(triggerWindow, at: frame, animated: !sideChanged, delay: 0)
      triggerWindow.alphaValue = 1
      if !(isSidebarExpanded || isInteractiveExpandingFromTrigger) {
        triggerModel.isVisible = true
        if !triggerWindow.isVisible {
          triggerWindow.orderFrontRegardless()
        }
      }
      return
    }

    let model = QuickAccessEdgeShelfTriggerModel(
      count: collapsed.count,
      hasVideos: hasVideos,
      isLeftSide: position.isLeftSide
    )
    let window = QuickAccessEdgePeekWindow(contentRect: frame)
    // Elevate one sub-level above strip panels so no strip shadow or frame can ever intercept clicks.
    window.level = NSWindow.Level(rawValue: NSWindow.Level.floating.rawValue + 1)
    let view = QuickAccessEdgeShelfTriggerView(
      model: model,
      onOpenSidebar: { [weak self] in self?.expandSidebar() }
    )
    let hostingView = QuickAccessEdgePeekHostingView(rootView: view)
    hostingView.frame = NSRect(origin: .zero, size: frame.size)
    hostingView.autoresizingMask = [.width, .height]
    window.contentView = hostingView
    window.onScrollWheel = { [weak self] event in
      self?.handleTriggerScrollWheel(event)
    }
    triggerWindow = window
    triggerModel = model
    window.orderFrontRegardless()

    Task { @MainActor in
      await Task.yield()
      if !self.isSidebarExpanded {
        model.isVisible = true
      }
    }
  }

  private func handleTriggerScrollWheel(_ event: NSEvent) {
    guard !isSidebarExpanded, event.hasPreciseScrollingDeltas else {
      return
    }
    if event.phase.contains(.began), event.momentumPhase.isEmpty {
      triggerSwipe.tracker.begin(timestamp: event.timestamp)
      triggerSwipe.hapticGate.reset()
    } else if !triggerSwipe.tracker.isTracking, event.momentumPhase.isEmpty,
              event.phase.contains(.changed) {
      triggerSwipe.tracker.begin(timestamp: event.timestamp)
      triggerSwipe.hapticGate.reset()
    }
    guard triggerSwipe.tracker.isTracking else { return }

    let lifted = !event.momentumPhase.isEmpty || event.phase.contains(.ended)
    if !lifted {
      let fingerX = QuickAccessVerticalSwipeHelpers.fingerDeltaX(
        scrollingDeltaX: event.scrollingDeltaX,
        isDirectionInvertedFromDevice: event.isDirectionInvertedFromDevice
      )
      let inward = QuickAccessVerticalSwipeHelpers.inwardDelta(
        fingerDeltaX: fingerX,
        isLeftSide: position.isLeftSide
      )
      if let update = triggerSwipe.tracker.add(fingerDelta: -inward, timestamp: event.timestamp),
         case let .changed(negDistance) = update {
        let inwardDistance = max(0, -negDistance)
        if inwardDistance > 1.5, !reduceMotion {
          scrubTriggerExpand(inwardDistance: inwardDistance)
        }
        if triggerSwipe.hapticGate.update(travelTowardCommit: inwardDistance) {
          NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .default)
        }
      }
    }

    if lifted || event.phase.contains(.cancelled) {
      let cancelled = event.phase.contains(.cancelled)
      triggerSwipe.hapticGate.reset()
      if case let .ended(negDistance, negVelocity) = triggerSwipe.tracker.finish(cancelled: cancelled) {
        let inwardVelocity = Double(-negVelocity / Self.interactiveMorphSpan)
        if !cancelled,
           QuickAccessCollapseSwipePolicy.shouldRestore(distance: negDistance, velocity: negVelocity) {
          expandSidebar(initialVelocity: inwardVelocity)
        } else if isInteractiveExpandingFromTrigger {
          collapseSidebar(initialVelocity: inwardVelocity)
        }
      } else if isInteractiveExpandingFromTrigger {
        collapseSidebar()
      }
    }
  }

  private func scrubTriggerExpand(inwardDistance: CGFloat) {
    guard !latestCollapsedItems.isEmpty else { return }
    let (window, _, presentation, _) = prepareShelfHost()
    if !isInteractiveExpandingFromTrigger {
      isInteractiveExpandingFromTrigger = true
      triggerModel?.isHovered = false
      triggerModel?.isVisible = false
      for entry in entries.values {
        entry.model.isHovered = false
        entry.model.phase = .hidden
      }
      window.acceptsClicks = false
      window.alphaValue = 1
      window.orderFrontRegardless()
    }
    let progress = min(1.04, max(0, inwardDistance / Self.interactiveMorphSpan))
    var tx = Transaction()
    tx.disablesAnimations = true
    withTransaction(tx) {
      presentation.progress = progress
    }
  }

  private func closeTriggerTabAnimated() {
    guard let window = triggerWindow, let model = triggerModel else { return }
    triggerWindow = nil
    triggerModel = nil
    windowSpringDriver.cancel(window: window)
    window.onScrollWheel = nil
    window.ignoresMouseEvents = true
    model.isHovered = false
    model.isVisible = false
    Task { @MainActor in
      try? await Task.sleep(nanoseconds: UInt64(Self.exitDuration * 1_000_000_000))
      window.close()
    }
  }

  private func closeTriggerTabImmediately() {
    if let triggerWindow {
      windowSpringDriver.cancel(window: triggerWindow)
    }
    triggerWindow?.onScrollWheel = nil
    triggerWindow?.close()
    triggerWindow = nil
    triggerModel = nil
  }

  // MARK: - Strip Windows

  private func syncStripVisibilityForSidebarState(_ entry: Entry) {
    entry.window.alphaValue = 1
    if isSidebarExpanded || isInteractiveExpandingFromTrigger {
      entry.model.isHovered = false
      entry.model.phase = .hidden
    } else if entry.model.phase == .hidden {
      entry.model.phase = .resting
    }
  }

  private func update(_ model: QuickAccessEdgePeekModel, with item: QuickAccessItem) {
    if model.item != item {
      model.item = item
    }
    if model.isLeftSide != position.isLeftSide {
      model.isLeftSide = position.isLeftSide
    }
    if model.scale != scale {
      model.scale = scale
    }
  }

  private func insert(_ item: QuickAccessItem, at frame: CGRect, waitForSlotWave: Bool) {
    let model = QuickAccessEdgePeekModel(item: item, isLeftSide: position.isLeftSide, scale: scale)
    let window = QuickAccessEdgePeekWindow(contentRect: frame)
    let id = item.id
    let view = QuickAccessEdgePeekView(
      model: model,
      onHover: { [weak self] hovering in self?.setHovered(id, hovering: hovering) },
      onRestore: { [weak self] in self?.onRestore?(id) }
    )
    let hostingView = QuickAccessEdgePeekHostingView(rootView: view)
    hostingView.frame = NSRect(origin: .zero, size: frame.size)
    hostingView.autoresizingMask = [.width, .height]
    window.contentView = hostingView
    window.onScrollWheel = { [weak self] event in self?.handleScrollWheel(event, for: id) }
    window.onContextMenu = { [weak self] event in self?.presentContextMenu(event, for: id) }
    entries[id] = Entry(window: window, model: model)
    window.orderFrontRegardless()

    // First frame renders the card past the edge; when pushing an existing deck
    // upward, give the bottom slot a 55ms head start before gliding out.
    let shouldWaitForWave = waitForSlotWave && !reduceMotion
    Task { @MainActor in
      if shouldWaitForWave {
        try? await Task.sleep(nanoseconds: UInt64(Self.insertionSlotLeadDelay * 1_000_000_000))
      } else {
        await Task.yield()
      }
      guard self.entries[id] != nil else { return }
      if !self.isSidebarExpanded {
        model.phase = .resting
      }
    }
  }

  private func remove(_ id: UUID) {
    guard let entry = entries.removeValue(forKey: id) else { return }
    restoreSwipes[id] = nil
    let window = entry.window
    windowSpringDriver.cancel(window: window)
    window.onScrollWheel = nil
    window.onContextMenu = nil

    window.ignoresMouseEvents = true
    entry.model.isHovered = false
    entry.model.phase = .hidden

    Task { @MainActor in
      try? await Task.sleep(nanoseconds: UInt64(Self.exitDuration * 1_000_000_000))
      window.close()
    }
  }

  /// Moves a window when the column changes (cards added/removed, display or
  /// position change) using the 120Hz `CADisplayLink` critically-damped spring.
  /// Never called on hover so windows never shift under the pointer.
  private func place(
    _ window: NSWindow,
    at frame: CGRect,
    animated: Bool,
    delay: TimeInterval = 0
  ) {
    guard animated, !reduceMotion else {
      windowSpringDriver.snap(window: window, to: frame)
      return
    }
    windowSpringDriver.animate(
      window: window,
      to: frame,
      delay: delay,
      screen: currentScreen
    )
  }

  // MARK: - 120Hz Two-Finger Pull-Out Restore

  private func handleScrollWheel(_ event: NSEvent, for id: UUID) {
    guard let model = entries[id]?.model else { return }
    var swipe = restoreSwipes[id] ?? RestoreSwipe()
    defer { restoreSwipes[id] = swipe }

    if swipe.tracker.isTracking {
      let lifted = !event.momentumPhase.isEmpty || event.phase.contains(.ended)
      if !lifted,
         let update = swipe.tracker.add(
           fingerDelta: restoreDelta(event, axis: swipe.axis),
           timestamp: event.timestamp
         ) {
        apply(update, to: model, swipe: &swipe, id: id)
      }
      if lifted || event.phase.contains(.cancelled),
         let update = swipe.tracker.finish(cancelled: event.phase.contains(.cancelled)) {
        apply(update, to: model, swipe: &swipe, id: id)
      }
      return
    }

    if event.timestamp - swipe.lastTimestamp > 0.12 {
      swipe.rejectedUntilEnd = false
    }
    swipe.lastTimestamp = event.timestamp

    if event.phase.contains(.ended) || event.phase.contains(.cancelled) || !event.momentumPhase.isEmpty {
      swipe.isCandidate = false
      swipe.pendingDx = 0
      swipe.pendingDy = 0
      swipe.rejectedUntilEnd = false
      return
    }

    if event.phase.contains(.began) {
      swipe.isCandidate = true
      swipe.pendingDx = 0
      swipe.pendingDy = 0
      swipe.rejectedUntilEnd = false
      swipe.hapticGate.reset()
    } else if !swipe.isCandidate, !swipe.rejectedUntilEnd,
              event.phase.contains(.changed) {
      swipe.isCandidate = true
      swipe.pendingDx = 0
      swipe.pendingDy = 0
      swipe.hapticGate.reset()
    }

    guard swipe.isCandidate,
          event.scrollingDeltaX != 0 || event.scrollingDeltaY != 0 else { return }

    swipe.pendingDx += event.scrollingDeltaX
    swipe.pendingDy += event.scrollingDeltaY
    guard hypot(swipe.pendingDx, swipe.pendingDy) >= 1.6 else { return }

    swipe.isCandidate = false
    let accDx = swipe.pendingDx
    let accDy = swipe.pendingDy
    swipe.pendingDx = 0
    swipe.pendingDy = 0

    if QuickAccessVerticalSwipeHelpers.isVerticalDominant(
      scrollingDeltaX: accDx,
      scrollingDeltaY: accDy,
      hasPreciseScrollingDeltas: event.hasPreciseScrollingDeltas
    ) {
      swipe.axis = .vertical
    } else if QuickAccessVerticalSwipeHelpers.isHorizontalDominant(
      scrollingDeltaX: accDx,
      scrollingDeltaY: accDy,
      hasPreciseScrollingDeltas: event.hasPreciseScrollingDeltas
    ) {
      swipe.axis = .horizontal
    } else {
      swipe.rejectedUntilEnd = true
      return
    }

    let initialDelta: CGFloat
    switch swipe.axis {
    case .vertical:
      initialDelta = QuickAccessVerticalSwipeHelpers.fingerDeltaY(
        scrollingDeltaY: accDy,
        isDirectionInvertedFromDevice: event.isDirectionInvertedFromDevice
      )
    case .horizontal:
      let fingerX = QuickAccessVerticalSwipeHelpers.fingerDeltaX(
        scrollingDeltaX: accDx,
        isDirectionInvertedFromDevice: event.isDirectionInvertedFromDevice
      )
      initialDelta = -QuickAccessVerticalSwipeHelpers.inwardDelta(
        fingerDeltaX: fingerX,
        isLeftSide: position.isLeftSide
      )
    }

    swipe.tracker.begin(timestamp: event.timestamp)
    swipe.hapticGate.reset()
    if let update = swipe.tracker.add(
      fingerDelta: initialDelta,
      timestamp: event.timestamp
    ) {
      apply(update, to: model, swipe: &swipe, id: id)
    }
  }

  private func restoreDelta(_ event: NSEvent, axis: RestoreSwipe.Axis) -> CGFloat {
    switch axis {
    case .vertical:
      return QuickAccessVerticalSwipeHelpers.fingerDeltaY(
        scrollingDeltaY: event.scrollingDeltaY,
        isDirectionInvertedFromDevice: event.isDirectionInvertedFromDevice
      )
    case .horizontal:
      let fingerDeltaX = QuickAccessVerticalSwipeHelpers.fingerDeltaX(
        scrollingDeltaX: event.scrollingDeltaX,
        isDirectionInvertedFromDevice: event.isDirectionInvertedFromDevice
      )
      return -QuickAccessVerticalSwipeHelpers.inwardDelta(
        fingerDeltaX: fingerDeltaX,
        isLeftSide: position.isLeftSide
      )
    }
  }

  private func apply(
    _ update: QuickAccessVerticalSwipeTracker.Update,
    to model: QuickAccessEdgePeekModel,
    swipe: inout RestoreSwipe,
    id: UUID
  ) {
    switch update {
    case let .changed(distance):
      if swipe.hapticGate.update(travelTowardCommit: -distance) {
        NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .default)
      }
      guard !reduceMotion else { return }
      var transaction = Transaction()
      transaction.disablesAnimations = true
      withTransaction(transaction) {
        model.restoreSwipeProgress = QuickAccessCollapseSwipePolicy.restoreProgress(distance: distance)
      }
    case let .ended(distance, velocity):
      swipe.hapticGate.reset()
      if QuickAccessCollapseSwipePolicy.shouldRestore(distance: distance, velocity: velocity) {
        onRestore?(id)
      }
      withAnimation(QuickAccessEdgePeekView.motion) {
        model.restoreSwipeProgress = 0
      }
    case .cancelled:
      swipe.hapticGate.reset()
      withAnimation(QuickAccessEdgePeekView.motion) {
        model.restoreSwipeProgress = 0
      }
    }
  }

  private func setHovered(_ id: UUID, hovering: Bool) {
    guard hovering else { return }
    // Keep the hovered strip in front without shifting any window frames.
    entries[id]?.window.orderFrontRegardless()
    if !isSidebarExpanded {
      triggerWindow?.orderFrontRegardless()
    }
  }

  // MARK: - Strip Context Menu

  private func presentContextMenu(_ event: NSEvent, for id: UUID) {
    guard let entry = entries[id] else { return }
    let item = entry.model.item
    let totalParked = order.count

    let menu = NSMenu()
    menu.autoenablesItems = false

    menu.addItem(makeMenuItem(
      title: "\(L10n.Common.preview) (\(totalParked))",
      symbol: position.isLeftSide ? "sidebar.left" : "sidebar.right"
    ) { [weak self] in
      self?.expandSidebar()
    })

    menu.addItem(.separator())

    menu.addItem(makeMenuItem(
      title: L10n.Common.restore,
      symbol: "arrow.uturn.backward"
    ) { [weak self] in
      self?.onRestore?(id)
    })

    menu.addItem(makeMenuItem(
      title: L10n.Common.copy,
      symbol: "doc.on.doc"
    ) { [weak self] in
      self?.onCopy?(id)
    })

    menu.addItem(makeMenuItem(
      title: item.isVideo ? L10n.QuickAccess.editVideo : L10n.AnnotateUI.modeAnnotate,
      symbol: item.isVideo ? "slider.horizontal.3" : "pencil.and.outline"
    ) { [weak self] in
      self?.onOpenEditor?(id)
    })

    if !item.isVideo {
      let frame = entry.window.frame
      menu.addItem(makeMenuItem(
        title: L10n.PreferencesQuickAccess.pinToScreenAction,
        symbol: "pin"
      ) { [weak self] in
        self?.onPin?(id, frame)
      })
    }

    menu.addItem(.separator())

    if totalParked > 1 {
      menu.addItem(makeMenuItem(
        title: "\(L10n.Common.restore) (\(restoreAllCount))",
        symbol: "rectangle.stack"
      ) { [weak self] in
        self?.onRestoreAll?()
      })
    }

    menu.addItem(makeMenuItem(
      title: L10n.Common.close,
      symbol: "xmark"
    ) { [weak self] in
      self?.onDismiss?(id)
    })

    if totalParked > 1 {
      menu.addItem(makeMenuItem(
        title: "\(L10n.Common.close) (\(totalParked))",
        symbol: "xmark.circle"
      ) { [weak self] in
        self?.onDismissAll?()
      })
    }

    NSMenu.popUpContextMenu(menu, with: event, for: entry.window.contentView ?? NSView())
  }

  private func makeMenuItem(
    title: String,
    symbol: String,
    action: @escaping () -> Void
  ) -> NSMenuItem {
    let box = EdgePeekMenuActionBox(action: action)
    let item = NSMenuItem(title: title, action: #selector(EdgePeekMenuActionBox.invoke), keyEquivalent: "")
    item.target = box
    item.representedObject = box
    item.isEnabled = true
    item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: title)
    return item
  }
}

private final class EdgePeekMenuActionBox: NSObject {
  private let action: () -> Void

  init(action: @escaping () -> Void) {
    self.action = action
  }

  @objc func invoke() {
    action()
  }
}
