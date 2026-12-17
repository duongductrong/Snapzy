//
//  MemoryCardWindowController.swift
//  Snapzy
//
//  Borderless floating NSPanel controller for a single Screen Memory card.
//  Drives 120Hz two-finger throw flights (interruptible mid-flight), Shake-to-Drop
//  window dragging, pinch-to-scale (active + inactive), click-through lock mode
//  with hover-dimming, and zero-relayout compositor flight morphs.
//

import AppKit
import Carbon.HIToolbox
import Combine
import QuartzCore
import SwiftUI

@MainActor
struct MemoryCardWindowCallbacks {
  let onDock: (UUID, UInt32, MemoryCardEdge, CGFloat) -> Void
  let onArchive: (UUID) -> Void
  let onDeletePermanently: (UUID) -> Void
  let onOpenInNotes: (UUID) -> Void
  let onExtractTextFromImage: (UUID) -> Void
  let onOpenImageInAnnotate: (UUID) -> Void
  let onUndoDismissal: () -> Void
}

@MainActor
private final class MemoryCardViewModel: ObservableObject {
  @Published var card: MemoryCard
  @Published var image: NSImage?
  @Published var imageFileURL: URL?
  @Published var isHovered: Bool = false
  @Published var isShakeArmed: Bool = false
  @Published var isTranslating: Bool = false
  @Published var tiltDegrees: Double = 0
  @Published var flightScale: CGFloat = 1.0

  init(card: MemoryCard, image: NSImage?, imageFileURL: URL?) {
    self.card = card
    self.image = image
    self.imageFileURL = imageFileURL
  }

  // Explicit and nonisolated: see #668.
  nonisolated deinit {}
}

@MainActor
final class MemoryCardWindowController {
  let cardID: UUID

  private let store: ScreenMemoryStore
  private let callbacks: MemoryCardWindowCallbacks
  private let viewModel: MemoryCardViewModel
  private let panel: MemoryCardPanel
  private let displayLink = ScreenMemoryDisplayLink()

  private var entranceFrom: CGRect?
  private var hasVerticalScrollOverflow = false
  private var isHiddenByCoordinator = false

  // Two-finger throw gesture state with axis lock
  private enum ScrollAxisLock {
    case undecided
    case vertical
    case horizontalThrow
  }
  private var scrollAxisLock: ScrollAxisLock = .undecided
  private var throwVelocityBuffer = MemoryThrowPhysics.VelocityBuffer()
  private var activeFlight: ActiveFlight?

  // Window drag + Shake-to-Drop state (native-first: click always reaches SwiftUI; drag claims after 5pt)
  private struct PendingDrag {
    let startMouse: NSPoint
    let startFrame: CGRect
  }
  private var pendingDrag: PendingDrag?
  private var isDraggingWindow = false
  private var isResizingCorner = false
  private var dragInitialMouseLocation: NSPoint = .zero
  private var dragInitialFrame: CGRect = .zero
  private var shakeDetector = MemoryShakeDetector()

  // Lock click-through hover dim monitors (both global & local so active/inactive Snapzy behave identically)
  private var globalLockHoverMonitor: Any?
  private var localLockHoverMonitor: Any?
  private var isDimmedByLockHover = false
  private var translationTask: Task<Void, Never>?

  private struct ActiveFlight {
    var spring: MemoryThrowPhysics.Spring2D
    var targetSize: CGSize
    var initialSize: CGSize
    var restoringSize: CGSize
    var initialDistance: CGFloat
    var onArrive: () -> Void
  }

  private static let minCardSize = CGSize(width: 190, height: 112)
  private static let dragActivationDistance: CGFloat = 5.0

  init(
    card: MemoryCard,
    entranceFrom: CGRect? = nil,
    store: ScreenMemoryStore,
    callbacks: MemoryCardWindowCallbacks
  ) {
    self.cardID = card.id
    self.entranceFrom = entranceFrom
    self.store = store
    self.callbacks = callbacks

    let cachedImage: NSImage?
    let fileURL: URL?
    if case .image(let imgContent) = card.payload {
      cachedImage = store.cachedImage(for: imgContent.imageFileName)
      fileURL = store.imageURL(for: imgContent.imageFileName)
    } else {
      cachedImage = nil
      fileURL = nil
    }

    self.viewModel = MemoryCardViewModel(card: card, image: cachedImage, imageFileURL: fileURL)

    let initialFrame: CGRect
    if case .floating(_, let frame) = card.placement {
      initialFrame = frame
    } else {
      initialFrame = card.placement.lastKnownFloatingFrame ?? CGRect(x: 240, y: 240, width: 320, height: 240)
    }

    self.panel = MemoryCardPanel(contentRect: initialFrame)
    CaptureChromeWindowRegistry.configureAppWindow(panel)

    configurePanelHandlers()
    mountRootView()
    applyCardWindowState(card)

    if case .image(let imgContent) = card.payload, cachedImage == nil {
      store.loadImageAsync(for: imgContent.imageFileName) { [weak self] loaded in
        self?.viewModel.image = loaded
      }
    }
  }

  // Explicit and nonisolated: see #668.
  nonisolated deinit {}

  var windowFrame: CGRect {
    panel.frame
  }

  func show() {
    isHiddenByCoordinator = false
    panel.alphaValue = CGFloat(viewModel.card.opacity)

    if let source = entranceFrom {
      entranceFrom = nil
      if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
        let target = panel.frame
        panel.setFrame(source, display: false)
        panel.orderFrontRegardless()
        registerPinchRouter()
        updateLockHoverMonitors()
        viewModel.flightScale = 0.96
        startSpringFlight(
          from: source,
          to: target,
          restoringSize: target.size,
          initialVelocity: .zero,
          onArrive: { [weak self] in
            self?.viewModel.flightScale = 1.0
            self?.viewModel.tiltDegrees = 0
          }
        )
        return
      }
    }

    panel.orderFrontRegardless()
    registerPinchRouter()
    updateLockHoverMonitors()
  }

  func setHidden(_ hidden: Bool) {
    guard isHiddenByCoordinator != hidden else { return }
    isHiddenByCoordinator = hidden
    if hidden {
      removeLockHoverMonitors()
      ScreenMemoryPinchRouter.shared.unregister(cardID: cardID)
      panel.orderOut(nil)
    } else {
      panel.orderFrontRegardless()
      registerPinchRouter()
      updateLockHoverMonitors()
    }
  }

  func popOut(from dockSliverFrame: CGRect) {
    guard case .floating(_, let targetFrame) = viewModel.card.placement else {
      show()
      return
    }
    isHiddenByCoordinator = false
    entranceFrom = nil
    panel.alphaValue = CGFloat(viewModel.card.opacity)
    panel.setFrame(dockSliverFrame, display: true)
    panel.orderFrontRegardless()

    registerPinchRouter()
    updateLockHoverMonitors()

    if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
      panel.setFrame(targetFrame, display: true)
      return
    }

    let dx = targetFrame.midX - dockSliverFrame.midX
    let launchVelocity = CGVector(dx: dx >= 0 ? 520 : -520, dy: 0)
    startSpringFlight(
      from: dockSliverFrame,
      to: targetFrame,
      restoringSize: targetFrame.size,
      initialVelocity: launchVelocity,
      onArrive: { [weak self] in
        self?.viewModel.tiltDegrees = 0
        self?.viewModel.flightScale = 1.0
      }
    )
  }

  func update(card: MemoryCard) {
    let previous = viewModel.card
    viewModel.card = card

    if case .image(let imgContent) = card.payload, viewModel.image == nil {
      viewModel.imageFileURL = store.imageURL(for: imgContent.imageFileName)
      store.loadImageAsync(for: imgContent.imageFileName) { [weak self] loaded in
        self?.viewModel.image = loaded
      }
    }

    if previous.isLocked != card.isLocked || abs(previous.opacity - card.opacity) > 0.001 {
      applyCardWindowState(card)
      updateLockHoverMonitors()
    }

    if case .floating(_, let frame) = card.placement,
       activeFlight == nil,
       !isDraggingWindow,
       !isResizingCorner,
       scrollAxisLock != .horizontalThrow,
       abs(panel.frame.origin.x - frame.origin.x) > 1
         || abs(panel.frame.origin.y - frame.origin.y) > 1
         || abs(panel.frame.width - frame.width) > 1
         || abs(panel.frame.height - frame.height) > 1 {
      panel.setFrame(frame, display: true)
    }
  }

  func close(animated: Bool = false) {
    displayLink.stop()
    activeFlight = nil
    translationTask?.cancel()
    translationTask = nil
    removeLockHoverMonitors()
    ScreenMemoryPinchRouter.shared.unregister(cardID: cardID)

    let closingPanel = self.panel

    guard animated, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
      CaptureChromeWindowRegistry.shared.unregister(closingPanel)
      closingPanel.orderOut(nil)
      closingPanel.close()
      return
    }

    let current = closingPanel.frame
    let shrunk = current.insetBy(dx: current.width * 0.14, dy: current.height * 0.14)
    NSAnimationContext.runAnimationGroup({ ctx in
      ctx.duration = 0.16
      ctx.timingFunction = CAMediaTimingFunction(name: .easeIn)
      closingPanel.animator().setFrame(shrunk, display: true)
      closingPanel.animator().alphaValue = 0
    }, completionHandler: {
      // Capture closingPanel strongly so teardown always completes even after controller dealloc.
      MainActor.assumeIsolated {
        CaptureChromeWindowRegistry.shared.unregister(closingPanel)
        closingPanel.orderOut(nil)
        closingPanel.close()
      }
    })
  }

  // MARK: - Root View Mounting

  private func mountRootView() {
    let rootView = MemoryCardHostRootView(
      viewModel: viewModel,
      onDocumentChange: { [weak self] doc in
        guard let self else { return }
        self.store.updateCard(self.cardID) { $0.payload = .text(doc) }
      },
      onImageContentChange: { [weak self] imgContent in
        guard let self else { return }
        self.store.updateCard(self.cardID) { $0.payload = .image(imgContent) }
      },
      onScrollOverflowChanged: { [weak self] hasOverflow in
        self?.hasVerticalScrollOverflow = hasOverflow
      },
      onClose: { [weak self] in
        guard let self else { return }
        self.callbacks.onArchive(self.cardID)
      },
      onSelectPalette: { [weak self] palette in
        guard let self else { return }
        self.store.updateCard(self.cardID) { $0.palette = palette }
      },
      onChangeOpacity: { [weak self] opacity in
        guard let self else { return }
        self.store.updateCard(self.cardID, touchUpdatedAt: false) { $0.opacity = opacity }
      },
      onToggleLock: { [weak self] in
        guard let self else { return }
        self.store.updateCard(self.cardID, touchUpdatedAt: false) { $0.isLocked.toggle() }
        MemorySound.checkToggle.play(reduceMotion: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
      },
      onDock: { [weak self] edge in
        self?.launchManualDock(edge: edge)
      },
      onOpenInNotes: { [weak self] in
        guard let self else { return }
        self.callbacks.onOpenInNotes(self.cardID)
      },
      onCopyPrimary: { [weak self] in
        self?.copyPrimaryContent()
      },
      onCopyMarkdown: { [weak self] in
        self?.copyMarkdownContent()
      },
      onExtractText: { [weak self] in
        guard let self else { return }
        self.callbacks.onExtractTextFromImage(self.cardID)
      },
      onOpenInAnnotate: { [weak self] in
        guard let self else { return }
        self.callbacks.onOpenImageInAnnotate(self.cardID)
      },
      onTranslate: { [weak self] in
        self?.translateCurrentTextCard()
      },
      onShare: { [weak self] in
        self?.presentSharePicker()
      },
      onDeletePermanently: { [weak self] in
        guard let self else { return }
        self.callbacks.onDeletePermanently(self.cardID)
      }
    )

    let hostingView = NSHostingView(rootView: rootView)
    hostingView.sizingOptions = []
    panel.contentView = hostingView
    panel.installHoverTrackingOnce()
  }

  private func configurePanelHandlers() {
    panel.onEvent = { [weak self] event in
      guard let self else { return false }
      return self.interceptEvent(event)
    }
    panel.onHoverChanged = { [weak self] hovering in
      self?.viewModel.isHovered = hovering
    }
  }

  private func applyCardWindowState(_ card: MemoryCard) {
    panel.ignoresMouseEvents = card.isLocked
    if !isDimmedByLockHover {
      panel.alphaValue = CGFloat(card.opacity)
    }
  }

  // MARK: - Event Interception (120Hz Throw, Click-Safe Drag/Shake, Pinch, Corner Resize, Cmd+Z)

  private func interceptEvent(_ event: NSEvent) -> Bool {
    guard !viewModel.card.isLocked else { return false }

    switch event.type {
    case .keyDown:
      return handleKeyDown(event)

    case .leftMouseDown:
      if activeFlight != nil {
        cancelActiveFlightAndPersistCurrentFrame()
      }
      store.bringToFront(cardID)
      return handleLeftMouseDown(event)

    case .leftMouseDragged:
      // Guard against missed mouse-up when left button is already released.
      if (isResizingCorner || isDraggingWindow || pendingDrag != nil),
         (NSEvent.pressedMouseButtons & 0x1) == 0 {
        isResizingCorner = false
        isDraggingWindow = false
        pendingDrag = nil
        viewModel.isShakeArmed = false
        shakeDetector.reset()
        return false
      }
      if isResizingCorner {
        handleCornerResizeDragged(event)
        return true
      }
      if isDraggingWindow {
        handleWindowDragged(event)
        return true
      }
      if let pending = pendingDrag {
        let mouse = NSEvent.mouseLocation
        if hypot(mouse.x - pending.startMouse.x, mouse.y - pending.startMouse.y) >= Self.dragActivationDistance {
          pendingDrag = nil
          isDraggingWindow = true
          dragInitialMouseLocation = pending.startMouse
          dragInitialFrame = pending.startFrame
          shakeDetector.reset()
          viewModel.isShakeArmed = false
          handleWindowDragged(event)
          return true
        }
      }
      return false

    case .leftMouseUp:
      pendingDrag = nil
      if isResizingCorner {
        isResizingCorner = false
        persistCurrentFloatingFrame()
        return true
      }
      if isDraggingWindow {
        handleWindowDragEnded(event)
        return true
      }
      return false

    case .scrollWheel:
      return handleScrollWheel(event)

    case .magnify:
      let ended = event.phase == .ended || event.phase == .cancelled
      handlePinch(delta: event.magnification, flags: event.modifierFlags, isEnded: ended)
      return true

    default:
      return false
    }
  }

  private func handleKeyDown(_ event: NSEvent) -> Bool {
    let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
    // Local Cmd+Z recalls the most recently archived card when not editing text.
    if modifiers == .command,
       Int(event.keyCode) == kVK_ANSI_Z,
       !(panel.firstResponder is NSTextView),
       store.canUndoDismissal {
      callbacks.onUndoDismissal()
      return true
    }
    return false
  }

  // MARK: - Click-Safe Window Drag & Shake-to-Drop

  private func handleLeftMouseDown(_ event: NSEvent) -> Bool {
    pendingDrag = nil
    let local = event.locationInWindow
    let size = panel.frame.size

    // Bottom-right corner 14x14pt resize grip (outside bottom action buttons).
    if local.x >= size.width - 14, local.y <= 14 {
      isResizingCorner = true
      dragInitialMouseLocation = NSEvent.mouseLocation
      dragInitialFrame = panel.frame
      return true
    }

    // Never arm drag over native controls or the drag-out PNG chip.
    if let hit = panel.contentView?.hitTest(local) {
      if hit is NSTextView || hit is NSTextField || hit is NSButton || hit is NSSlider || hit is MemoryImageDragOutNSView {
        return false
      }
    }

    // Exclude SwiftUI chrome button zones so single clicks never get dragged instead of firing.
    let inTopChromeBar = local.y >= size.height - 38
    let overTopLeadingButtons = inTopChromeBar && local.x <= 72
    let overTopTrailingButtons = inTopChromeBar && local.x >= size.width - 104
    if overTopLeadingButtons || overTopTrailingButtons {
      return false
    }

    // Exclude Image Card bottom hover action bar and zoomed image panning area.
    if case .image(let imgContent) = viewModel.card.payload {
      let overBottomActionBar = local.y <= 46
      if overBottomActionBar {
        return false
      }
      if imgContent.isImageZoomMode && !inTopChromeBar {
        return false
      }
    }

    // For Text cards, arm drag only from the open middle of the top strip or outer 14pt rim;
    // clicks in the editor body focus text cleanly.
    if viewModel.card.payload.isText {
      let inSideRim = local.x <= 14 || local.x >= size.width - 14 || local.y <= 12
      guard inTopChromeBar || inSideRim else { return false }
    }

    // Record drag candidate WITHOUT swallowing mouseDown so clicks & double-clicks still fire!
    pendingDrag = PendingDrag(startMouse: NSEvent.mouseLocation, startFrame: panel.frame)
    return false
  }

  private func handleWindowDragged(_ event: NSEvent) {
    let mouse = NSEvent.mouseLocation
    let dx = mouse.x - dragInitialMouseLocation.x
    let dy = mouse.y - dragInitialMouseLocation.y
    let nextOrigin = CGPoint(x: dragInitialFrame.origin.x + dx, y: dragInitialFrame.origin.y + dy)
    panel.setFrameOrigin(nextOrigin)

    let state = shakeDetector.update(x: mouse.x, timestamp: event.timestamp)
    switch state {
    case .armed:
      if !viewModel.isShakeArmed {
        viewModel.isShakeArmed = true
        MemorySound.hapticAlignment()
      }
    case .triggered:
      isDraggingWindow = false
      triggerShakeDismissal()
    case .idle, .tracking:
      if viewModel.isShakeArmed {
        viewModel.isShakeArmed = false
      }
    }
  }

  private func handleWindowDragEnded(_ event: NSEvent) {
    isDraggingWindow = false
    let shouldDismiss = shakeDetector.endDrag(timestamp: event.timestamp)
    viewModel.isShakeArmed = false
    if shouldDismiss {
      triggerShakeDismissal()
    } else {
      persistCurrentFloatingFrame()
    }
  }

  private func triggerShakeDismissal() {
    shakeDetector.reset()
    viewModel.isShakeArmed = false
    MemorySound.shakeDrop.play(reduceMotion: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
    MemorySound.hapticAlignment()
    callbacks.onArchive(cardID)
  }

  // MARK: - Corner Resize

  private func handleCornerResizeDragged(_ event: NSEvent) {
    let mouse = NSEvent.mouseLocation
    let dx = mouse.x - dragInitialMouseLocation.x
    let dy = dragInitialMouseLocation.y - mouse.y

    var newWidth = max(Self.minCardSize.width, dragInitialFrame.width + dx)
    var newHeight = max(Self.minCardSize.height, dragInitialFrame.height + dy)

    if case .image = viewModel.card.payload, dragInitialFrame.height > 0 {
      let aspect = dragInitialFrame.width / dragInitialFrame.height
      newHeight = max(Self.minCardSize.height, newWidth / aspect)
      newWidth = max(Self.minCardSize.width, newHeight * aspect)
    }

    let maxBounds = activeDisplayGeometry().visibleFrame
    newWidth = min(newWidth, maxBounds.width * 0.85)
    newHeight = min(newHeight, maxBounds.height * 0.85)

    // Pin top-left corner while resizing bottom-right corner.
    let nextFrame = CGRect(
      x: dragInitialFrame.minX,
      y: dragInitialFrame.maxY - newHeight,
      width: round(newWidth),
      height: round(newHeight)
    )
    panel.setFrame(nextFrame, display: true)
  }

  // MARK: - Two-Finger Horizontal Throw & 120Hz Ballistic Flight

  private func handleScrollWheel(_ event: NSEvent) -> Bool {
    guard event.hasPreciseScrollingDeltas else { return false }

    // Do not throw an Image Card while the user is panning/inspecting inside zoom mode.
    if case .image(let imgContent) = viewModel.card.payload, imgContent.isImageZoomMode {
      return false
    }

    // Ignore system momentum events after we already launched our own spring flight.
    if event.momentumPhase != [] {
      return scrollAxisLock == .horizontalThrow || activeFlight != nil
    }

    // Require genuine trackpad phase lifecycle so phase-less scroll devices never leave cards tilted.
    guard event.phase != [] else { return false }

    let dx = event.scrollingDeltaX
    let dy = event.scrollingDeltaY

    if event.phase == .began {
      scrollAxisLock = .undecided
      throwVelocityBuffer.reset()
      if activeFlight != nil {
        cancelActiveFlightAndPersistCurrentFrame()
      }
      return false
    }

    if event.phase == .changed {
      switch scrollAxisLock {
      case .vertical:
        return false

      case .undecided:
        let hasOverflow = viewModel.card.payload.isText && hasVerticalScrollOverflow
        if MemoryThrowPhysics.shouldClaimHorizontalThrow(
          deltaX: dx,
          deltaY: dy,
          hasVerticalScrollOverflow: hasOverflow
        ) {
          scrollAxisLock = .horizontalThrow
        } else if hasOverflow, abs(dy) >= 2.0 {
          scrollAxisLock = .vertical
          return false
        } else {
          return false
        }

      case .horizontalThrow:
        break
      }

      // Track 1:1 with finger delta (AppKit scrollingDeltaY is top-down vs AppKit window Y up).
      let current = panel.frame
      let nextOrigin = CGPoint(x: current.origin.x + dx, y: current.origin.y - dy * 0.45)
      panel.setFrameOrigin(nextOrigin)

      throwVelocityBuffer.append(dx: dx, dy: -dy * 0.45, timestamp: event.timestamp)
      let velocity = throwVelocityBuffer.velocity(at: event.timestamp)
      if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
        viewModel.tiltDegrees = Double(MemoryThrowPhysics.aerodynamicTiltDegrees(velocityX: velocity.dx))
        viewModel.flightScale = 0.985
      }
      return true
    }

    if event.phase == .ended || event.phase == .cancelled {
      let wasThrowing = (scrollAxisLock == .horizontalThrow)
      scrollAxisLock = .undecided
      guard wasThrowing else { return false }

      let velocity = throwVelocityBuffer.velocity(at: event.timestamp)
      throwVelocityBuffer.reset()

      let displays = MemoryCaptureOverlayController.currentDisplayGeometries()
      let outcome = MemoryThrowPhysics.resolveRelease(
        currentFrame: panel.frame,
        velocity: velocity,
        displays: displays
      )

      switch outcome {
      case .dock(let displayID, let edge, let anchorY):
        MemorySound.throwWhoosh.play(reduceMotion: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
        animateThrowToDock(
          displayID: displayID,
          edge: edge,
          anchorY: anchorY,
          velocity: velocity,
          displays: displays
        )

      case .settle(let displayID, let targetFrame):
        startSpringFlight(
          from: panel.frame,
          to: targetFrame,
          restoringSize: targetFrame.size,
          initialVelocity: velocity,
          onArrive: { [weak self] in
            guard let self else { return }
            self.viewModel.tiltDegrees = 0
            self.viewModel.flightScale = 1.0
            self.store.updateCard(self.cardID, touchUpdatedAt: false) { card in
              card.placement = .floating(displayID: displayID, frame: targetFrame)
            }
          }
        )
      }
      return true
    }

    return false
  }

  private func launchManualDock(edge: MemoryCardEdge) {
    let displays = MemoryCaptureOverlayController.currentDisplayGeometries()
    let currentDisplay = activeDisplayGeometry()
    guard let target = ScreenMemoryStore.resolveOuterBezelTarget(
      preferredDisplayID: currentDisplay.displayID,
      preferredEdge: edge,
      in: displays
    ) else {
      return
    }
    let anchorY = (panel.frame.midY - target.display.visibleFrame.minY) / max(target.display.visibleFrame.height, 1)
    let launchVel = CGVector(dx: target.edge == .left ? -1200 : 1200, dy: 0)
    MemorySound.throwWhoosh.play(reduceMotion: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
    animateThrowToDock(
      displayID: target.display.displayID,
      edge: target.edge,
      anchorY: anchorY,
      velocity: launchVel,
      displays: displays
    )
  }

  private func animateThrowToDock(
    displayID: UInt32,
    edge: MemoryCardEdge,
    anchorY: CGFloat,
    velocity: CGVector,
    displays: [MemoryDisplayGeometry]
  ) {
    guard let display = displays.first(where: { $0.displayID == displayID }) ?? displays.first else {
      callbacks.onDock(cardID, displayID, edge, anchorY)
      return
    }

    let restingSize = panel.frame.size

    if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
      callbacks.onDock(cardID, display.displayID, edge, anchorY)
      return
    }

    // Align vertical landing zone with MemoryDockLayout's Quick Access avoidance so settling never snaps.
    let avoidance = MemoryDockLayout.cornerAvoidance(
      for: edge,
      quickAccessPosition: QuickAccessManager.shared.position
    )
    let dockPanel = MemoryDockLayout.panelFrame(
      for: edge,
      on: display,
      avoidance: avoidance,
      cardCount: max(store.dockedCards(displayID: display.displayID, edge: edge).count + 1, 1)
    )
    let sliverSize = CGSize(width: MemoryDockLayout.restingPeekWidth, height: MemoryDockLayout.sliverHeight)
    let targetX = edge == .left ? display.frame.minX : display.frame.maxX - sliverSize.width
    let targetY = dockPanel.midY - sliverSize.height * 0.5
    let targetRect = CGRect(origin: CGPoint(x: targetX, y: targetY), size: sliverSize)

    startSpringFlight(
      from: panel.frame,
      to: targetRect,
      restoringSize: restingSize,
      initialVelocity: velocity,
      onArrive: { [weak self] in
        guard let self else { return }
        MemorySound.dockSettle.play(reduceMotion: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
        MemorySound.hapticAlignment()
        self.callbacks.onDock(self.cardID, display.displayID, edge, anchorY)
      }
    )
  }

  private func startSpringFlight(
    from startFrame: CGRect,
    to targetFrame: CGRect,
    restoringSize: CGSize,
    initialVelocity: CGVector,
    onArrive: @escaping () -> Void
  ) {
    displayLink.stop()

    let startCenter = CGPoint(x: startFrame.midX, y: startFrame.midY)
    let targetCenter = CGPoint(x: targetFrame.midX, y: targetFrame.midY)
    let distance = max(hypot(targetCenter.x - startCenter.x, targetCenter.y - startCenter.y), 1)

    let spring = MemoryThrowPhysics.Spring2D(
      position: startCenter,
      velocity: initialVelocity,
      target: targetCenter,
      response: 0.32,
      dampingRatio: 0.84
    )

    activeFlight = ActiveFlight(
      spring: spring,
      targetSize: targetFrame.size,
      initialSize: startFrame.size,
      restoringSize: CGSize(
        width: max(restoringSize.width, Self.minCardSize.width),
        height: max(restoringSize.height, Self.minCardSize.height)
      ),
      initialDistance: distance,
      onArrive: onArrive
    )

    displayLink.start(on: panel.screen) { [weak self] dt in
      self?.stepFlight(dt: dt)
    }
  }

  private func stepFlight(dt: CFTimeInterval) {
    guard var flight = activeFlight else {
      displayLink.stop()
      return
    }

    let settled = flight.spring.step(dt: CGFloat(dt))
    let remaining = hypot(
      flight.spring.target.x - flight.spring.position.x,
      flight.spring.target.y - flight.spring.position.y
    )
    let t = min(max(1.0 - remaining / flight.initialDistance, 0), 1)

    let currentW = flight.initialSize.width + (flight.targetSize.width - flight.initialSize.width) * t
    let currentH = flight.initialSize.height + (flight.targetSize.height - flight.initialSize.height) * t

    let nextFrame = CGRect(
      x: flight.spring.position.x - currentW * 0.5,
      y: flight.spring.position.y - currentH * 0.5,
      width: max(16, currentW),
      height: max(32, currentH)
    )
    panel.setFrame(nextFrame, display: true)

    if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
      viewModel.tiltDegrees = Double(MemoryThrowPhysics.aerodynamicTiltDegrees(velocityX: flight.spring.velocity.dx))
    }

    if settled {
      let arrival = flight.onArrive
      activeFlight = nil
      displayLink.stop()
      panel.setFrame(
        CGRect(
          x: flight.spring.target.x - flight.targetSize.width * 0.5,
          y: flight.spring.target.y - flight.targetSize.height * 0.5,
          width: flight.targetSize.width,
          height: flight.targetSize.height
        ),
        display: true
      )
      arrival()
    } else {
      activeFlight = flight
    }
  }

  private func cancelActiveFlightAndPersistCurrentFrame() {
    let flight = activeFlight
    displayLink.stop()
    activeFlight = nil
    viewModel.tiltDegrees = 0
    viewModel.flightScale = 1.0

    // Never leave the card crushed at mid-flight sliver dimensions if grabbed mid-flight.
    if let flight {
      let center = CGPoint(x: panel.frame.midX, y: panel.frame.midY)
      let restored = CGRect(
        x: round(center.x - flight.restoringSize.width * 0.5),
        y: round(center.y - flight.restoringSize.height * 0.5),
        width: flight.restoringSize.width,
        height: flight.restoringSize.height
      )
      let clamped = MemoryThrowPhysics.clampFrame(restored, inside: activeDisplayGeometry().visibleFrame)
      panel.setFrame(clamped, display: true)
    }
    persistCurrentFloatingFrame()
  }

  // MARK: - Pinch Scaling (Active + Inactive Windows)

  private func registerPinchRouter() {
    ScreenMemoryPinchRouter.shared.register(
      cardID: cardID,
      window: panel,
      isEligible: { [weak self] in
        guard let self else { return false }
        return !self.isHiddenByCoordinator && !self.viewModel.card.isLocked
      },
      onPinch: { [weak self] delta, _, isEnded in
        self?.handlePinch(delta: delta, flags: NSEvent.modifierFlags, isEnded: isEnded)
      }
    )
  }

  private func handlePinch(delta: CGFloat, flags: NSEvent.ModifierFlags, isEnded: Bool) {
    guard !viewModel.card.isLocked else { return }

    if isEnded {
      persistCurrentFloatingFrame()
      return
    }
    guard delta.isFinite, abs(delta) > 1e-6 else { return }

    // Command-pinch or active Image Zoom Mode zooms inside the image frame (1x...8x).
    if case .image(var imgContent) = viewModel.card.payload,
       imgContent.isImageZoomMode || flags.contains(.command) {
      let nextScale = min(max(imgContent.imageZoomScale * (1.0 + delta), 1.0), 8.0)
      imgContent.isImageZoomMode = nextScale > 1.02
      imgContent.imageZoomScale = nextScale
      if !imgContent.isImageZoomMode {
        imgContent.imagePanOffset = .zero
      }
      store.updateCard(cardID, touchUpdatedAt: false) { $0.payload = .image(imgContent) }
      return
    }

    // Default pinch resizes the floating Memory Card smoothly around its center without store churn.
    let factor = min(max(1.0 + delta, 0.80), 1.25)
    let current = panel.frame
    let display = activeDisplayGeometry()
    let maxW = display.visibleFrame.width * 0.85
    let maxH = display.visibleFrame.height * 0.85

    var nextW = min(max(current.width * factor, Self.minCardSize.width), maxW)
    var nextH = min(max(current.height * factor, Self.minCardSize.height), maxH)

    if case .image = viewModel.card.payload, current.height > 0 {
      let aspect = current.width / current.height
      if nextW / aspect > maxH {
        nextH = maxH
        nextW = nextH * aspect
      } else {
        nextH = max(Self.minCardSize.height, nextW / aspect)
        nextW = nextH * aspect
      }
    }

    let candidate = CGRect(
      x: current.midX - nextW * 0.5,
      y: current.midY - nextH * 0.5,
      width: round(nextW),
      height: round(nextH)
    )
    let clamped = MemoryThrowPhysics.clampFrame(candidate, inside: display.visibleFrame)
    panel.setFrame(clamped, display: true)
  }

  // MARK: - Click-Through Lock Hover Dimming & Unlock Hit Zone

  private func updateLockHoverMonitors() {
    removeLockHoverMonitors()
    guard !isHiddenByCoordinator, viewModel.card.isLocked else {
      isDimmedByLockHover = false
      panel.ignoresMouseEvents = false
      panel.alphaValue = CGFloat(viewModel.card.opacity)
      return
    }

    panel.ignoresMouseEvents = true
    let mask: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged]

    globalLockHoverMonitor = NSEvent.addGlobalMonitorForEvents(matching: mask) { [weak self] _ in
      MainActor.assumeIsolated {
        self?.evaluateLockHover(at: NSEvent.mouseLocation)
      }
    }
    localLockHoverMonitor = NSEvent.addLocalMonitorForEvents(matching: mask) { [weak self] event in
      self?.evaluateLockHover(at: NSEvent.mouseLocation)
      return event
    }
    evaluateLockHover(at: NSEvent.mouseLocation)
  }

  private func evaluateLockHover(at mouseLocation: NSPoint) {
    guard viewModel.card.isLocked, !isHiddenByCoordinator else { return }
    let frame = panel.frame

    // Top-trailing 38x38pt corner stays clickable so the user can hover & click Lock to unlock.
    let unlockZone = CGRect(
      x: frame.maxX - 38,
      y: frame.maxY - 38,
      width: 38,
      height: 38
    )

    if unlockZone.contains(mouseLocation) {
      panel.ignoresMouseEvents = false
      if isDimmedByLockHover {
        isDimmedByLockHover = false
        panel.animator().alphaValue = CGFloat(viewModel.card.opacity)
      }
      return
    }

    panel.ignoresMouseEvents = true
    let insideCard = frame.contains(mouseLocation)
    if insideCard != isDimmedByLockHover {
      isDimmedByLockHover = insideCard
      let targetAlpha: CGFloat = insideCard ? 0.20 : CGFloat(viewModel.card.opacity)
      NSAnimationContext.runAnimationGroup { ctx in
        ctx.duration = 0.14
        panel.animator().alphaValue = targetAlpha
      }
    }
  }

  private func removeLockHoverMonitors() {
    if let globalLockHoverMonitor {
      NSEvent.removeMonitor(globalLockHoverMonitor)
      self.globalLockHoverMonitor = nil
    }
    if let localLockHoverMonitor {
      NSEvent.removeMonitor(localLockHoverMonitor)
      self.localLockHoverMonitor = nil
    }
  }

  // MARK: - Actions (Copy, Translate, Share)

  private func copyPrimaryContent() {
    switch viewModel.card.payload {
    case .text(let document):
      ClipboardHelper.copyText(document.plainText())
    case .image(let imgContent):
      store.ensureImageAssetsWritten()
      let url = store.imageURL(for: imgContent.imageFileName)
      ClipboardHelper.copyImage(from: url)
    }
    MemorySound.checkToggle.play(reduceMotion: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
    AppToastManager.shared.show(message: L10n.ScreenMemory.toastCopied, style: .info)
  }

  private func copyMarkdownContent() {
    guard case .text(let document) = viewModel.card.payload else { return }
    ClipboardHelper.copyText(document.markdown())
    MemorySound.checkToggle.play(reduceMotion: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
    AppToastManager.shared.show(message: L10n.ScreenMemory.toastCopied, style: .info)
  }

  private func translateCurrentTextCard() {
    guard case .text(let document) = viewModel.card.payload else { return }
    let sourceText = document.plainText().trimmingCharacters(in: .whitespacesAndNewlines)
    guard !sourceText.isEmpty else { return }

    let resolver = TranslationEngineResolver()
    let route = resolver.resolve()
    let target = TranslationLanguage.storedTarget() ?? TranslationLanguage(identifier: "en")

    translationTask?.cancel()
    viewModel.isTranslating = true

    translationTask = Task { @MainActor [weak self] in
      guard let self else { return }
      defer { self.viewModel.isTranslating = false }

      do {
        let translatedText: String
        switch route {
        case .apple:
          if #available(macOS 15.0, *) {
            translatedText = try await HeadlessTranslationHost.shared.translate(sourceText, target: target)
          } else {
            AppToastManager.shared.show(message: L10n.ScreenMemory.toastTranslateUnavailable, style: .warning)
            return
          }
        case .remote(let engine):
          let translator = RemoteBlockTranslator(engine: engine)
          let output = try await translator.translate([sourceText], to: target)
          translatedText = output.texts.compactMap { $0 }.joined(separator: "\n")
        case .unavailable:
          AppToastManager.shared.show(message: L10n.ScreenMemory.toastTranslateUnavailable, style: .warning)
          return
        }

        guard !Task.isCancelled, !translatedText.isEmpty else { return }
        self.store.updateCard(self.cardID) { card in
          if case .text(var doc) = card.payload {
            doc.translatedPreview = translatedText
            card.payload = .text(doc)
          }
        }
        MemorySound.checkToggle.play(reduceMotion: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
      } catch is CancellationError {
        return
      } catch {
        AppToastManager.shared.show(message: error.localizedDescription, style: .warning)
      }
    }
  }

  private func presentSharePicker() {
    guard let contentView = panel.contentView else { return }
    let items: [Any]
    switch viewModel.card.payload {
    case .text(let document):
      items = [document.plainText()]
    case .image(let imgContent):
      store.ensureImageAssetsWritten()
      items = [store.imageURL(for: imgContent.imageFileName)]
    }
    let picker = NSSharingServicePicker(items: items)
    let anchor = NSRect(x: contentView.bounds.maxX - 44, y: contentView.bounds.maxY - 36, width: 1, height: 1)
    picker.show(relativeTo: anchor, of: contentView, preferredEdge: .minY)
  }

  // MARK: - Helpers

  private func persistCurrentFloatingFrame() {
    let display = activeDisplayGeometry()
    let frame = panel.frame
    store.updateCard(cardID, touchUpdatedAt: false) { card in
      if case .floating = card.placement {
        card.placement = .floating(displayID: display.displayID, frame: frame)
      }
    }
  }

  private func activeDisplayGeometry() -> MemoryDisplayGeometry {
    let displays = MemoryCaptureOverlayController.currentDisplayGeometries()
    let center = CGPoint(x: panel.frame.midX, y: panel.frame.midY)
    return displays.first(where: { $0.frame.contains(center) })
      ?? displays.first
      ?? MemoryDisplayGeometry(displayID: CGMainDisplayID(), frame: CGRect(x: 0, y: 0, width: 1440, height: 900))
  }
}

// MARK: - Floating Card Panel

@MainActor
private final class MemoryCardPanel: NSPanel {
  var onEvent: ((NSEvent) -> Bool)?
  var onHoverChanged: ((Bool) -> Void)?

  private var cardTrackingArea: NSTrackingArea?

  init(contentRect: CGRect) {
    super.init(
      contentRect: contentRect,
      styleMask: [.borderless, .nonactivatingPanel],
      backing: .buffered,
      defer: false
    )
    isFloatingPanel = true
    becomesKeyOnlyIfNeeded = true
    level = .floating
    backgroundColor = .clear
    isOpaque = false
    hasShadow = true
    hidesOnDeactivate = false
    acceptsMouseMovedEvents = true
    isReleasedWhenClosed = false
    collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
  }

  // Explicit and nonisolated: see #668.
  nonisolated deinit {}

  override var canBecomeKey: Bool { true }
  override var canBecomeMain: Bool { false }

  func installHoverTrackingOnce() {
    guard let view = contentView, cardTrackingArea == nil else { return }
    let area = NSTrackingArea(
      rect: .zero,
      options: [.activeAlways, .mouseEnteredAndExited, .inVisibleRect],
      owner: self,
      userInfo: nil
    )
    view.addTrackingArea(area)
    cardTrackingArea = area
  }

  override func sendEvent(_ event: NSEvent) {
    if event.type == .mouseEntered, event.trackingArea === cardTrackingArea {
      onHoverChanged?(true)
    } else if event.type == .mouseExited, event.trackingArea === cardTrackingArea {
      onHoverChanged?(false)
    }
    if onEvent?(event) == true {
      return
    }
    super.sendEvent(event)
  }
}

// MARK: - SwiftUI Root Host

private struct MemoryCardHostRootView: View {
  @ObservedObject var viewModel: MemoryCardViewModel
  let onDocumentChange: (MemoryTextDocument) -> Void
  let onImageContentChange: (MemoryImageContent) -> Void
  let onScrollOverflowChanged: (Bool) -> Void
  let onClose: () -> Void
  let onSelectPalette: (MemoryCardPalette) -> Void
  let onChangeOpacity: (Double) -> Void
  let onToggleLock: () -> Void
  let onDock: (MemoryCardEdge) -> Void
  let onOpenInNotes: () -> Void
  let onCopyPrimary: () -> Void
  let onCopyMarkdown: () -> Void
  let onExtractText: () -> Void
  let onOpenInAnnotate: () -> Void
  let onTranslate: () -> Void
  let onShare: () -> Void
  let onDeletePermanently: () -> Void

  var body: some View {
    Group {
      switch viewModel.card.payload {
      case .text:
        MemoryTextCardView(
          card: viewModel.card,
          isHovered: viewModel.isHovered,
          isShakeArmed: viewModel.isShakeArmed,
          isTranslating: viewModel.isTranslating,
          onDocumentChange: onDocumentChange,
          onScrollOverflowChanged: onScrollOverflowChanged,
          onClose: onClose,
          onSelectPalette: onSelectPalette,
          onChangeOpacity: onChangeOpacity,
          onToggleLock: onToggleLock,
          onDock: onDock,
          onOpenInNotes: onOpenInNotes,
          onCopyPlainText: onCopyPrimary,
          onCopyMarkdown: onCopyMarkdown,
          onTranslate: onTranslate,
          onShare: onShare,
          onDeletePermanently: onDeletePermanently
        )

      case .image:
        MemoryImageCardView(
          card: viewModel.card,
          image: viewModel.image,
          imageFileURL: viewModel.imageFileURL,
          isHovered: viewModel.isHovered,
          isShakeArmed: viewModel.isShakeArmed,
          onUpdateImageContent: onImageContentChange,
          onClose: onClose,
          onChangeOpacity: onChangeOpacity,
          onToggleLock: onToggleLock,
          onDock: onDock,
          onOpenInNotes: onOpenInNotes,
          onCopyImage: onCopyPrimary,
          onExtractText: onExtractText,
          onOpenInAnnotate: onOpenInAnnotate,
          onShare: onShare,
          onDeletePermanently: onDeletePermanently
        )
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .scaleEffect(viewModel.flightScale)
    .rotationEffect(.degrees(viewModel.tiltDegrees))
  }
}
