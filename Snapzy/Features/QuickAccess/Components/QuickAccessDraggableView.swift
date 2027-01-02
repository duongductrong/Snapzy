//
//  QuickAccessDraggableView.swift
//  Snapzy
//
//  Shared AppKit bridge for Quick Access gestures and History drag-to-app behavior.
//

import AppKit
import SwiftUI

enum QuickAccessCardDragIntent: Equatable {
  case undetermined
  case swipeToDismiss
  case dragToApp
  case reservedForScroll
}

enum QuickAccessDragScrollAxis: Equatable {
  case horizontal
  case vertical
}

struct QuickAccessCardDragPolicy {
  static let directionThreshold: CGFloat = 30
  static let directDragDistanceThreshold: CGFloat = 6
  static let scrollAxisDominanceRatio: CGFloat = 1.35
  static let dismissDistanceThreshold: CGFloat = 80
  static let dismissVelocityThreshold: CGFloat = 300

  static func shouldBeginDirectDrag(
    horizontalTranslation: CGFloat,
    verticalTranslation: CGFloat,
    reservedScrollAxis: QuickAccessDragScrollAxis? = nil
  ) -> Bool {
    guard horizontalTranslation.isFinite, verticalTranslation.isFinite else {
      return false
    }

    let distanceSquared =
      horizontalTranslation * horizontalTranslation + verticalTranslation * verticalTranslation
    guard distanceSquared >= directDragDistanceThreshold * directDragDistanceThreshold else {
      return false
    }

    return !isPrimaryScrollGesture(
      horizontalTranslation: horizontalTranslation,
      verticalTranslation: verticalTranslation,
      reservedScrollAxis: reservedScrollAxis
    )
  }

  static func isPrimaryScrollGesture(
    horizontalTranslation: CGFloat,
    verticalTranslation: CGFloat,
    reservedScrollAxis: QuickAccessDragScrollAxis?
  ) -> Bool {
    guard horizontalTranslation.isFinite,
          verticalTranslation.isFinite,
          let reservedScrollAxis else {
      return false
    }

    let distanceSquared =
      horizontalTranslation * horizontalTranslation + verticalTranslation * verticalTranslation
    guard distanceSquared >= directDragDistanceThreshold * directDragDistanceThreshold else {
      return false
    }

    let scrollTranslation: CGFloat
    let crossAxisTranslation: CGFloat
    switch reservedScrollAxis {
    case .horizontal:
      scrollTranslation = abs(horizontalTranslation)
      crossAxisTranslation = abs(verticalTranslation)
    case .vertical:
      scrollTranslation = abs(verticalTranslation)
      crossAxisTranslation = abs(horizontalTranslation)
    }

    // Let the containing list keep an unambiguous primary-axis drag. A
    // diagonal or cross-axis movement remains eligible for direct export.
    return scrollTranslation > crossAxisTranslation * Self.scrollAxisDominanceRatio
  }

  let dismissDirection: CGFloat

  func intent(forHorizontalTranslation translation: CGFloat) -> QuickAccessCardDragIntent {
    guard abs(translation) > Self.directionThreshold else {
      return .undetermined
    }

    return translation * dismissDirection > 0 ? .swipeToDismiss : .dragToApp
  }

  func shouldDismiss(
    horizontalTranslation translation: CGFloat,
    horizontalVelocity velocity: CGFloat
  ) -> Bool {
    let hasDismissDirection =
      translation * dismissDirection > 0 || velocity * dismissDirection > 0
    guard hasDismissDirection else { return false }

    return abs(translation) > Self.dismissDistanceThreshold || abs(velocity) > Self.dismissVelocityThreshold
  }
}

nonisolated enum QuickAccessTrackpadSwipeHelpers {
  static let minimumHorizontalDelta: CGFloat = 0.5
  static let horizontalDominanceRatio: CGFloat = 1.35
  static let dismissDistanceThreshold: CGFloat = 80
  static let dismissVelocityThreshold: CGFloat = 300

  static func horizontalDelta(
    scrollingDeltaX deltaX: CGFloat,
    scrollingDeltaY deltaY: CGFloat,
    hasPreciseScrollingDeltas: Bool,
    sensitivityMultiplier: CGFloat
  ) -> CGFloat? {
    guard hasPreciseScrollingDeltas,
          deltaX.isFinite,
          deltaY.isFinite else {
      return nil
    }

    let horizontalMagnitude = abs(deltaX)
    let verticalMagnitude = abs(deltaY)
    guard horizontalMagnitude >= Self.minimumHorizontalDelta,
          horizontalMagnitude > verticalMagnitude * Self.horizontalDominanceRatio else {
      return nil
    }

    return deltaX * sensitivityMultiplier
  }

  static func shouldDismiss(
    horizontalTranslation translation: CGFloat,
    horizontalVelocity velocity: CGFloat
  ) -> Bool {
    abs(translation) > dismissDistanceThreshold || abs(velocity) > dismissVelocityThreshold
  }
}

/// Transparent monitor view that lets SwiftUI keep normal hit testing while
/// AppKit owns the native drag session.
struct QuickAccessDraggableView: NSViewRepresentable {
  let files: () -> [QuickAccessDragFile]
  let dismissDirection: CGFloat
  let dragDropEnabled: Bool
  let twoFingerSwipeToDismissEnabled: Bool
  let swipeMode: QuickAccessTrackpadSwipeMode
  let onDragStarted: () -> Void
  let onDragEnded: ([UUID]) -> Void
  let onSwipeChanged: (CGFloat) -> Void
  let onSwipeEnded: (CGFloat, CGFloat) -> Void
  let swipeSensitivity: CGFloat
  let dragOnly: Bool
  let reservedScrollAxis: QuickAccessDragScrollAxis?
  var onShiftClick: (() -> Void)? = nil
  /// Two-finger vertical move that starts over the card (#591). Off unless a
  /// handler is given; horizontal swipes are unaffected either way.
  var onVerticalSwipe: ((QuickAccessVerticalSwipeTracker.Update) -> Void)?

  func makeNSView(context _: Context) -> QuickAccessDragMonitorView {
    QuickAccessDragMonitorView(
      files: files,
      dismissDirection: dismissDirection,
      dragDropEnabled: dragDropEnabled,
      twoFingerSwipeToDismissEnabled: twoFingerSwipeToDismissEnabled,
      swipeMode: swipeMode,
      swipeSensitivity: swipeSensitivity,
      onDragStarted: onDragStarted,
      onDragEnded: onDragEnded,
      onSwipeChanged: onSwipeChanged,
      onSwipeEnded: onSwipeEnded,
      dragOnly: dragOnly,
      reservedScrollAxis: reservedScrollAxis,
      onShiftClick: onShiftClick,
      onVerticalSwipe: onVerticalSwipe
    )
  }

  func updateNSView(_ nsView: QuickAccessDragMonitorView, context _: Context) {
    nsView.files = files
    nsView.onShiftClick = onShiftClick
    nsView.dismissDirection = dismissDirection
    nsView.dragDropEnabled = dragDropEnabled
    nsView.dragOnly = dragOnly
    nsView.reservedScrollAxis = reservedScrollAxis
    nsView.twoFingerSwipeToDismissEnabled = twoFingerSwipeToDismissEnabled
    nsView.swipeMode = swipeMode
    nsView.swipeSensitivity = swipeSensitivity
    nsView.onDragStarted = onDragStarted
    nsView.onDragEnded = onDragEnded
    nsView.onSwipeChanged = onSwipeChanged
    nsView.onSwipeEnded = onSwipeEnded
    nsView.onVerticalSwipe = onVerticalSwipe
    nsView.refreshEventMonitorMaskIfNeeded()
  }
}

final class QuickAccessDragMonitorView: NSView, NSDraggingSource {
  var files: () -> [QuickAccessDragFile]
  var dismissDirection: CGFloat
  var dragDropEnabled: Bool
  var dragOnly: Bool
  var reservedScrollAxis: QuickAccessDragScrollAxis?
  var twoFingerSwipeToDismissEnabled: Bool
  var swipeMode: QuickAccessTrackpadSwipeMode
  var swipeSensitivity: CGFloat
  var onDragStarted: () -> Void
  var onDragEnded: ([UUID]) -> Void
  var onSwipeChanged: (CGFloat) -> Void
  var onSwipeEnded: (CGFloat, CGFloat) -> Void
  var onShiftClick: (() -> Void)?
  var onVerticalSwipe: ((QuickAccessVerticalSwipeTracker.Update) -> Void)? {
    didSet {
      // Handler dropped mid-move (upload started, action disabled): release the card.
      if onVerticalSwipe == nil {
        cancelVerticalSwipe(notifying: oldValue)
      }
    }
  }

  private var activeDrag: QuickAccessFileDrag?
  private var isDragging: Bool { activeDrag != nil }
  private var trackingShiftClick = false
  private var verticalSwipe = QuickAccessVerticalSwipeTracker()
  /// A scroll gesture over this card that has not yet accumulated enough travel to pick an axis.
  private var isVerticalSwipeCandidate = false
  private var verticalCandidateDx: CGFloat = 0
  private var verticalCandidateDy: CGFloat = 0
  private var verticalAxisRejectedUntilEnd = false
  private var lastScrollEventTimestamp: TimeInterval = 0
  private weak var registeredPanel: QuickAccessPanel?
  private var externalScrollScreenPoint: NSPoint?
  private var eventMonitor: Any?
  private var isMonitoringScroll = false
  private var mouseDownLocation: NSPoint?
  private var mouseDownEvent: NSEvent?
  private var gestureIntent: QuickAccessCardDragIntent = .undetermined
  private var lastDragSample: (timestamp: TimeInterval, translation: CGFloat)?
  private var latestVelocity: CGFloat = 0
  private var isTrackpadSwipeTracking = false
  private var accumulatedTrackpadSwipeX: CGFloat = 0
  private var lastTrackpadSwipeSample: (timestamp: TimeInterval, translation: CGFloat)?
  private var latestTrackpadSwipeVelocity: CGFloat = 0

  init(
    files: @escaping () -> [QuickAccessDragFile],
    dismissDirection: CGFloat,
    dragDropEnabled: Bool,
    twoFingerSwipeToDismissEnabled: Bool,
    swipeMode: QuickAccessTrackpadSwipeMode,
    swipeSensitivity: CGFloat,
    onDragStarted: @escaping () -> Void,
    onDragEnded: @escaping ([UUID]) -> Void,
    onSwipeChanged: @escaping (CGFloat) -> Void,
    onSwipeEnded: @escaping (CGFloat, CGFloat) -> Void,
    dragOnly: Bool = false,
    reservedScrollAxis: QuickAccessDragScrollAxis? = nil,
    onShiftClick: (() -> Void)? = nil,
    onVerticalSwipe: ((QuickAccessVerticalSwipeTracker.Update) -> Void)? = nil
  ) {
    self.files = files
    self.onShiftClick = onShiftClick
    self.dismissDirection = dismissDirection
    self.dragDropEnabled = dragDropEnabled
    self.dragOnly = dragOnly
    self.reservedScrollAxis = reservedScrollAxis
    self.twoFingerSwipeToDismissEnabled = twoFingerSwipeToDismissEnabled
    self.swipeMode = swipeMode
    self.swipeSensitivity = swipeSensitivity
    self.onDragStarted = onDragStarted
    self.onDragEnded = onDragEnded
    self.onSwipeChanged = onSwipeChanged
    self.onSwipeEnded = onSwipeEnded
    self.onVerticalSwipe = onVerticalSwipe

    super.init(frame: .zero)
  }

  @available(*, unavailable)
  required init?(coder _: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  override func viewWillMove(toWindow newWindow: NSWindow?) {
    if let registeredPanel, registeredPanel !== newWindow {
      registeredPanel.unregisterDragMonitor(self)
      self.registeredPanel = nil
    }
    super.viewWillMove(toWindow: newWindow)
  }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    if let panel = window as? QuickAccessPanel {
      panel.registerDragMonitor(self)
      registeredPanel = panel
    }
    updateEventMonitor()
  }

  override func hitTest(_: NSPoint) -> NSView? {
    nil
  }

  deinit {
    removeEventMonitor()
  }

  // MARK: - Event Monitoring

  private var tracksScrollGestures: Bool {
    twoFingerSwipeToDismissEnabled || onVerticalSwipe != nil
  }

  func refreshEventMonitorMaskIfNeeded() {
    if isMonitoringScroll != tracksScrollGestures {
      updateEventMonitor()
    }
  }

  private func updateEventMonitor() {
    removeEventMonitor()
    guard window != nil else { return }

    // Hosts without swipe gestures (History tiles, Edge Blade cards) skip
    // `.scrollWheel`, which keeps 120Hz scrolling monitor-free.
    isMonitoringScroll = tracksScrollGestures
    let mask: NSEvent.EventTypeMask = isMonitoringScroll
      ? [.leftMouseDown, .leftMouseDragged, .leftMouseUp, .scrollWheel]
      : [.leftMouseDown, .leftMouseDragged, .leftMouseUp]

    eventMonitor = NSEvent.addLocalMonitorForEvents(matching: mask) { [weak self] event in
      guard let self else { return event }
      return handle(event)
    }
  }

  private func removeEventMonitor() {
    if let eventMonitor {
      NSEvent.removeMonitor(eventMonitor)
      self.eventMonitor = nil
    }
  }

  func handle(_ event: NSEvent) -> NSEvent? {
    guard event.window === window else { return event }

    switch event.type {
    case .leftMouseDown:
      beginTrackingIfNeeded(event)
      // Own the entire Shift-click so a button under the pointer cannot fire.
      if trackingShiftClick { return nil }
    case .leftMouseDragged:
      let consumed = trackingShiftClick
      continueTracking(event)
      if consumed { return nil }
    case .leftMouseUp:
      let consumed = trackingShiftClick
      endTracking(event)
      if consumed { return nil }
    case .scrollWheel:
      handleScrollWheel(event)
    default:
      break
    }

    return event
  }

  private func beginTrackingIfNeeded(_ event: NSEvent) {
    resetTracking()
    guard !event.modifierFlags.contains(.control) else { return }

    let location = convert(event.locationInWindow, from: nil)
    guard bounds.contains(location) else { return }

    trackingShiftClick = dragDropEnabled && onShiftClick != nil
      && event.modifierFlags.intersection([.shift, .control, .option, .command]) == .shift
    mouseDownLocation = location
    mouseDownEvent = event
    gestureIntent = .undetermined
    latestVelocity = 0
    lastDragSample = (event.timestamp, 0)
  }

  private func continueTracking(_ event: NSEvent) {
    guard let mouseDownLocation, !isDragging else { return }

    let location = convert(event.locationInWindow, from: nil)
    let translation = location.x - mouseDownLocation.x
    let verticalTranslation = location.y - mouseDownLocation.y
    updateVelocity(translation: translation, timestamp: event.timestamp)

    let policy = QuickAccessCardDragPolicy(dismissDirection: dismissDirection)
    if gestureIntent == .undetermined {
      if dragOnly {
        guard dragDropEnabled else {
          return
        }

        if QuickAccessCardDragPolicy.isPrimaryScrollGesture(
          horizontalTranslation: translation,
          verticalTranslation: verticalTranslation,
          reservedScrollAxis: reservedScrollAxis
        ) {
          gestureIntent = .reservedForScroll
          return
        }

        guard QuickAccessCardDragPolicy.shouldBeginDirectDrag(
          horizontalTranslation: translation,
          verticalTranslation: verticalTranslation,
          reservedScrollAxis: reservedScrollAxis
        ) else {
          return
        }

        gestureIntent = .dragToApp
        beginFileDrag()
        return
      }

      gestureIntent = policy.intent(forHorizontalTranslation: translation)

      if gestureIntent == .dragToApp {
        guard dragDropEnabled else { return }
        beginFileDrag()
        return
      }
    }

    guard gestureIntent != .reservedForScroll else { return }

    if gestureIntent == .swipeToDismiss {
      onSwipeChanged(translation)
    }
  }

  private func endTracking(_ event: NSEvent) {
    guard let mouseDownLocation else {
      resetTracking()
      return
    }

    if trackingShiftClick, gestureIntent == .undetermined, containsEventLocation(event) {
      let point = convert(event.locationInWindow, from: nil)
      if hypot(point.x - mouseDownLocation.x, point.y - mouseDownLocation.y)
          < QuickAccessCardDragPolicy.directDragDistanceThreshold {
        onShiftClick?()
      }
    }

    if gestureIntent == .swipeToDismiss {
      let location = convert(event.locationInWindow, from: nil)
      let translation = location.x - mouseDownLocation.x
      onSwipeEnded(translation, latestVelocity)
    }

    resetTracking()
  }

  private func resetTracking() {
    trackingShiftClick = false
    mouseDownLocation = nil
    mouseDownEvent = nil
    gestureIntent = .undetermined
    lastDragSample = nil
    latestVelocity = 0
  }

  private func handleScrollWheel(_ event: NSEvent) {
    if handleVerticalSwipe(event) {
      return
    }

    guard containsEventLocation(event) else {
      finishTrackpadSwipe(cancelled: true)
      return
    }

    guard twoFingerSwipeToDismissEnabled,
          !isDragging else {
      finishTrackpadSwipe(cancelled: true)
      return
    }

    guard event.momentumPhase.isEmpty else {
      finishTrackpadSwipe(cancelled: false)
      return
    }

    let disallowedModifiers: NSEvent.ModifierFlags = [.command, .option, .control, .shift]
    guard event.modifierFlags.intersection(disallowedModifiers).isEmpty else {
      finishTrackpadSwipe(cancelled: true)
      return
    }

    if event.phase.contains(.began) {
      resetTrackpadSwipe()
    }

    guard let rawDeltaX = QuickAccessTrackpadSwipeHelpers.horizontalDelta(
      scrollingDeltaX: event.scrollingDeltaX,
      scrollingDeltaY: event.scrollingDeltaY,
      hasPreciseScrollingDeltas: event.hasPreciseScrollingDeltas,
      sensitivityMultiplier: swipeSensitivity
    ) else {
      if event.phase.contains(.ended) || event.phase.contains(.cancelled) {
        finishTrackpadSwipe(cancelled: event.phase.contains(.cancelled))
      }
      return
    }

    let deltaX = rawDeltaX * swipeMode.translationMultiplier

    if !isTrackpadSwipeTracking {
      isTrackpadSwipeTracking = true
      accumulatedTrackpadSwipeX = 0
      latestTrackpadSwipeVelocity = 0
      lastTrackpadSwipeSample = (event.timestamp, 0)
    }

    accumulatedTrackpadSwipeX += deltaX
    updateTrackpadSwipeVelocity(
      translation: accumulatedTrackpadSwipeX,
      timestamp: event.timestamp
    )

    // Report the live translation so the card follows the user's finger
    // direction regardless of whether the swipe is toward the dismiss edge.
    onSwipeChanged(accumulatedTrackpadSwipeX)

    if event.phase.contains(.ended) || event.phase.contains(.cancelled) {
      finishTrackpadSwipe(cancelled: event.phase.contains(.cancelled))
    }
  }

  // MARK: - Vertical move (collapse to edge, #591)

  /// Minimum cumulative movement (points) before locking horizontal vs vertical
  /// axis, preventing sub-0.5pt finger-settle packets from aborting vertical swipes.
  private static let axisLockDistance: CGFloat = 1.6

  /// Claims two-finger vertical moves over this card. Latches immediately on
  /// `.began` or mid-stream `.changed` (e.g. when a card just appeared under a
  /// stationary cursor or the pointer slid onto the card with fingers already
  /// moving on the trackpad), accumulating sub-pixel touch-settle samples instead
  /// of dropping the gesture on frame 1.
  private func handleVerticalSwipe(_ event: NSEvent) -> Bool {
    guard let onVerticalSwipe else {
      resetVerticalCandidate()
      return false
    }

    let gapSinceLastScroll = event.timestamp - lastScrollEventTimestamp
    lastScrollEventTimestamp = event.timestamp
    if gapSinceLastScroll > 0.12 {
      verticalAxisRejectedUntilEnd = false
    }

    if verticalSwipe.isTracking {
      let disallowedModifiers: NSEvent.ModifierFlags = [.command, .option, .control, .shift]
      if !event.momentumPhase.isEmpty {
        // Fingers lifted into a fling: the release velocity decides.
        finishVerticalSwipe(cancelled: false)
      } else if !event.modifierFlags.intersection(disallowedModifiers).isEmpty {
        finishVerticalSwipe(cancelled: true)
      } else {
        let delta = QuickAccessVerticalSwipeHelpers.fingerDeltaY(
          scrollingDeltaY: event.scrollingDeltaY,
          isDirectionInvertedFromDevice: event.isDirectionInvertedFromDevice
        )
        if let update = verticalSwipe.add(fingerDelta: delta, timestamp: event.timestamp) {
          onVerticalSwipe(update)
        }
        if event.phase.contains(.ended) || event.phase.contains(.cancelled) {
          finishVerticalSwipe(cancelled: event.phase.contains(.cancelled))
        }
      }
      return true
    }

    if event.phase.contains(.ended) || event.phase.contains(.cancelled) || !event.momentumPhase.isEmpty {
      resetVerticalCandidate()
      verticalAxisRejectedUntilEnd = false
      return false
    }

    let eligible =
      containsEventLocation(event)
        && event.hasPreciseScrollingDeltas
        && event.momentumPhase.isEmpty
        && !isDragging
        && mouseDownLocation == nil
        && !isTrackpadSwipeTracking
        && event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty

    if event.phase.contains(.began) {
      verticalAxisRejectedUntilEnd = false
      verticalCandidateDx = 0
      verticalCandidateDy = 0
      isVerticalSwipeCandidate = eligible
    } else if !isVerticalSwipeCandidate, !verticalAxisRejectedUntilEnd, eligible,
              event.phase.contains(.changed) {
      // Allow instant mid-stream pickup if `.began` occurred right as the pointer
      // crossed onto the card or before WindowServer flipped `ignoresMouseEvents`.
      // Phase-less events (smooth-scrolling mice) never report an end, so they
      // must not start a gesture: the card would stay stuck mid-collapse.
      verticalCandidateDx = 0
      verticalCandidateDy = 0
      isVerticalSwipeCandidate = true
    }

    guard isVerticalSwipeCandidate, eligible else {
      return false
    }
    guard event.scrollingDeltaX != 0 || event.scrollingDeltaY != 0 else { return false }

    verticalCandidateDx += event.scrollingDeltaX
    verticalCandidateDy += event.scrollingDeltaY

    let totalMovement = hypot(verticalCandidateDx, verticalCandidateDy)
    guard totalMovement >= Self.axisLockDistance else {
      // Wait for at least 1.6pt of cumulative finger travel before committing or rejecting.
      return false
    }

    isVerticalSwipeCandidate = false
    guard QuickAccessVerticalSwipeHelpers.isVerticalDominant(
      scrollingDeltaX: verticalCandidateDx,
      scrollingDeltaY: verticalCandidateDy,
      hasPreciseScrollingDeltas: event.hasPreciseScrollingDeltas
    ) else {
      verticalAxisRejectedUntilEnd = true
      verticalCandidateDx = 0
      verticalCandidateDy = 0
      return false
    }

    let initialFingerDy = QuickAccessVerticalSwipeHelpers.fingerDeltaY(
      scrollingDeltaY: verticalCandidateDy,
      isDirectionInvertedFromDevice: event.isDirectionInvertedFromDevice
    )
    verticalCandidateDx = 0
    verticalCandidateDy = 0

    verticalSwipe.begin(timestamp: event.timestamp)
    if let update = verticalSwipe.add(fingerDelta: initialFingerDy, timestamp: event.timestamp) {
      onVerticalSwipe(update)
    }
    return true
  }

  private func resetVerticalCandidate() {
    isVerticalSwipeCandidate = false
    verticalCandidateDx = 0
    verticalCandidateDy = 0
  }

  private func finishVerticalSwipe(cancelled: Bool) {
    if let update = verticalSwipe.finish(cancelled: cancelled) {
      onVerticalSwipe?(update)
    }
  }

  private func cancelVerticalSwipe(notifying handler: ((QuickAccessVerticalSwipeTracker.Update) -> Void)?) {
    resetVerticalCandidate()
    verticalAxisRejectedUntilEnd = false
    if verticalSwipe.finish(cancelled: true) != nil {
      handler?(.cancelled)
    }
  }

  func containsScreenPoint(_ screenPoint: NSPoint) -> Bool {
    guard let window else { return false }
    let windowPoint = window.convertPoint(fromScreen: screenPoint)
    return bounds.contains(convert(windowPoint, from: nil))
  }

  func containsEventLocation(_ event: NSEvent) -> Bool {
    if let externalScrollScreenPoint, let window {
      let windowLocation = window.convertPoint(fromScreen: externalScrollScreenPoint)
      let location = convert(windowLocation, from: nil)
      return bounds.contains(location)
    }
    let location = convert(event.locationInWindow, from: nil)
    return bounds.contains(location)
  }

  /// Receives a trackpad scroll event captured by `QuickAccessPanel`'s global
  /// monitor when WindowServer routed the scroll sequence to a background app
  /// right as the pointer entered the card (or right after a capture spawned
  /// under a stationary cursor).
  func handleExternalScrollWheel(_ event: NSEvent, atScreenPoint screenPoint: NSPoint) {
    guard let window else { return }
    let windowPoint = window.convertPoint(fromScreen: screenPoint)
    let localPoint = convert(windowPoint, from: nil)
    guard bounds.contains(localPoint) || verticalSwipe.isTracking || isTrackpadSwipeTracking else {
      return
    }
    externalScrollScreenPoint = screenPoint
    defer { externalScrollScreenPoint = nil }
    handleScrollWheel(event)
  }

  private func finishTrackpadSwipe(cancelled: Bool) {
    defer { resetTrackpadSwipe() }
    guard isTrackpadSwipeTracking else { return }

    guard !cancelled,
          QuickAccessTrackpadSwipeHelpers.shouldDismiss(
            horizontalTranslation: accumulatedTrackpadSwipeX,
            horizontalVelocity: latestTrackpadSwipeVelocity
          ) else {
      onSwipeEnded(0, 0)
      return
    }

    onSwipeEnded(accumulatedTrackpadSwipeX, latestTrackpadSwipeVelocity)
  }

  private func resetTrackpadSwipe() {
    isTrackpadSwipeTracking = false
    accumulatedTrackpadSwipeX = 0
    lastTrackpadSwipeSample = nil
    latestTrackpadSwipeVelocity = 0
  }

  private func updateVelocity(translation: CGFloat, timestamp: TimeInterval) {
    defer {
      lastDragSample = (timestamp, translation)
    }

    guard let lastDragSample else { return }
    let elapsed = timestamp - lastDragSample.timestamp
    guard elapsed > 0 else { return }

    latestVelocity = (translation - lastDragSample.translation) / CGFloat(elapsed)
  }

  private func updateTrackpadSwipeVelocity(translation: CGFloat, timestamp: TimeInterval) {
    defer {
      lastTrackpadSwipeSample = (timestamp, translation)
    }

    guard let lastTrackpadSwipeSample else { return }
    let elapsed = timestamp - lastTrackpadSwipeSample.timestamp
    guard elapsed > 0 else { return }

    latestTrackpadSwipeVelocity = (translation - lastTrackpadSwipeSample.translation) / CGFloat(elapsed)
  }

  // MARK: - Drag Initiation

  private func beginFileDrag() {
    guard !isDragging, let mouseDownEvent, let mouseDownLocation else { return }
    guard let drag = QuickAccessFileDrag(files: files(), at: mouseDownLocation) else {
      resetTracking()
      return
    }

    activeDrag = drag
    onDragStarted()
    let session = beginDraggingSession(with: drag.items, event: mouseDownEvent, source: self)
    if drag.items.count > 1 { session.draggingFormation = .stack }
    session.animatesToStartingPositionsOnCancelOrFail = true
    DiagnosticLogger.shared.log(
      .info,
      .action,
      "Native file drag started",
      context: ["fileCount": String(drag.items.count)]
    )
  }

  // MARK: - NSDraggingSource

  func draggingSession(
    _: NSDraggingSession,
    sourceOperationMaskFor _: NSDraggingContext
  ) -> NSDragOperation {
    .copy
  }

  func draggingSession(
    _: NSDraggingSession,
    endedAt _: NSPoint,
    operation: NSDragOperation
  ) {
    let droppedIDs = activeDrag?.droppedIDs(for: operation) ?? []
    activeDrag = nil
    resetTracking()
    DiagnosticLogger.shared.log(
      .info,
      .action,
      "Native file drag ended",
      context: [
        "operation": "\(operation.rawValue)",
        "success": droppedIDs.isEmpty ? "false" : "true",
      ]
    )
    onDragEnded(droppedIDs)
  }
}
