//
//  QuickAccessPinWindow.swift
//  Snapzy
//
//  Borderless pin window with lock-mode mouse passthrough.
//

import AppKit

#if DEBUG
  struct PinDragPlacementTrace: Codable {
    var requested: NSRect
    var actual: NSRect
    var constraintInput: NSRect?
    var constrained: NSRect?
    var constraintScreenFrame: NSRect?
    var constraintVisibleFrame: NSRect?
    var screenName: String?
    var backingScale: CGFloat?
    var rawErrorPt: Double
    /// Remaining distance after the actual AppKit constraint, including point rounding.
    var unexplainedErrorPt: Double
  }

  private struct PinDragConstraintTrace {
    var requested: NSRect
    var resolved: NSRect
    var screenFrame: NSRect?
    var visibleFrame: NSRect?
    var name: String?
    var scale: CGFloat?
  }
#endif

/// One application-owned gesture, using a fixed screen-space grab offset.
/// Native dragging is disabled for the background, so ownership never changes
/// mid-drag and movement starts on the first event past the click threshold.
struct PinWindowDragDecider: Equatable {
  enum Mode: Equatable {
    case idle
    case tracking(startScreenPoint: NSPoint, grabOffset: NSPoint, initialFrameOrigin: NSPoint)
    case manual(grabOffset: NSPoint)
  }

  enum Action: Equatable {
    case forward
    case move(to: NSPoint)
  }

  static let movementThreshold: CGFloat = 4
  private(set) var mode: Mode = .idle

  var isManual: Bool {
    if case .manual = mode { return true }
    return false
  }

  var isWindowDriven: Bool {
    ownsGesture
  }

  var ownsGesture: Bool {
    mode != .idle
  }

  mutating func begin(startScreenPoint: NSPoint, grabOffset: NSPoint, initialFrameOrigin: NSPoint) {
    mode = .tracking(startScreenPoint: startScreenPoint, grabOffset: grabOffset, initialFrameOrigin: initialFrameOrigin)
  }

  mutating func dragged(
    screenPoint: NSPoint,
    currentFrameOrigin _: NSPoint,
    timestamp _: TimeInterval
  ) -> Action {
    let offset: NSPoint
    switch mode {
    case .idle:
      return .forward
    case let .tracking(start, grabOffset, _):
      guard hypot(screenPoint.x - start.x, screenPoint.y - start.y) >= Self.movementThreshold else {
        return .forward
      }
      offset = grabOffset
    case let .manual(grabOffset):
      offset = grabOffset
    }
    mode = .manual(grabOffset: offset)
    return .move(to: NSPoint(x: screenPoint.x - offset.x, y: screenPoint.y - offset.y))
  }

  mutating func end() {
    mode = .idle
  }
}

@MainActor
final class QuickAccessPinWindow: NSPanel {
  private static let pinnedWindowLevel = NSWindow.Level(rawValue: NSWindow.Level.floating.rawValue + 2)

  var onEscapeRequested: (() -> Void)?
  var onClosed: (() -> Void)?

  /// While a flight runs, the window is a transparent frame around content that is being scaled along
  /// its path. It must not take the mouse, become key, or light hover chrome from a cursor that is
  /// nowhere near where the pin will end up.
  var isInFlight = false {
    didSet { if isInFlight { endBackgroundDrag() } }
  }

  private weak var pinState: QuickAccessPinWindowState?
  private var localMouseMonitor: Any?
  private var globalMouseMonitor: Any?
  private var localKeyMonitor: Any?
  private var globalKeyMonitor: Any?

  private var backgroundDrag = PinWindowDragDecider()
  #if DEBUG
    private var dragEventCount = 0
    private var dragMaxEventAge: Double = 0
    private var dragMaxFrameTime: Double = 0
    private var dragTotalFrameTime: Double = 0
    private var dragMaxOriginError: Double = 0
    private var dragLastUpdate: Double = 0
    private var dragMaxUpdateGap: Double = 0
    private var dragConstraints: [PinDragConstraintTrace] = []
    private var dragWorstPlacement: PinDragPlacementTrace?
    private var dragMaxUnexplainedError: Double = 0
    private var dragConstrainedMoves = 0
    private(set) var lastDragPlacement: PinDragPlacementTrace?
  #endif
  private weak static var dragOwner: QuickAccessPinWindow?
  // Injectable input snapshots let integration tests exercise the real event path.
  var mouseLocationProvider: () -> NSPoint = { NSEvent.mouseLocation }
  var leftMousePressedProvider: () -> Bool = { NSEvent.pressedMouseButtons & 0x1 != 0 }

  init(contentRect: NSRect, state: QuickAccessPinWindowState) {
    pinState = state
    super.init(
      contentRect: contentRect,
      styleMask: [.borderless, .nonactivatingPanel],
      backing: .buffered,
      defer: false
    )
    configure()
    installMouseMonitors()
    QuickAccessPinPinchEventTap.shared.register(self)
  }

  override var canBecomeKey: Bool {
    true
  }

  override var canBecomeMain: Bool {
    false
  }

  #if DEBUG
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
      let result = super.constrainFrameRect(frameRect, to: screen)
      if backgroundDrag.ownsGesture, dragConstraints.count < 8 {
        dragConstraints.append(PinDragConstraintTrace(
          requested: frameRect, resolved: result, screenFrame: screen?.frame,
          visibleFrame: screen?.visibleFrame, name: screen?.localizedName, scale: screen?.backingScaleFactor
        ))
      }
      return result
    }
  #endif

  override func keyDown(with event: NSEvent) {
    if handleEscapeIfNeeded(event) {
      return
    }

    super.keyDown(with: event)
  }

  override func sendEvent(_ event: NSEvent) {
    switch event.type {
    case .magnify:
      if isInFlight {
        return
      }
      if !routeMagnifyToImageScrollView(event) {
        super.sendEvent(event)
      }
    case .scrollWheel:
      super.sendEvent(event)
    case .leftMouseDown:
      beginBackgroundDragIfEligible(with: event)
      if !backgroundDrag.ownsGesture { super.sendEvent(event) }
    case .leftMouseDragged where continueBackgroundDrag(with: event):
      return
    case .leftMouseUp:
      let ownedGesture = backgroundDrag.ownsGesture
      if backgroundDrag.isManual, pinState?.isLocked == false {
        applyBackgroundDrag(at: mouseLocationProvider(), timestamp: event.timestamp)
      }
      endBackgroundDrag()
      updateMousePassthrough()
      if ownedGesture {
        return
      }
      super.sendEvent(event)
    default:
      super.sendEvent(event)
    }
  }

  @discardableResult
  private func routeMagnifyToImageScrollView(_ event: NSEvent) -> Bool {
    routeMagnifyToImageScrollView(delta: event.magnification, atWindowPoint: event.locationInWindow)
  }

  @discardableResult
  func routeMagnifyToImageScrollView(delta: CGFloat, atWindowPoint windowPoint: NSPoint) -> Bool {
    guard delta.isFinite, let scrollView = routeTarget(atWindowPoint: windowPoint) else {
      return false
    }
    scrollView.handleMagnify(delta: delta, atWindowPoint: windowPoint)
    return true
  }

  private func routeTarget(atWindowPoint windowPoint: NSPoint) -> QuickAccessPinImageScrollView? {
    guard !isInFlight, let contentView, let pinState, !pinState.isLocked else {
      return nil
    }
    guard let scrollView = findPinImageScrollView(in: contentView) else {
      return nil
    }
    let localPoint = scrollView.convert(windowPoint, from: nil)
    return scrollView.bounds.contains(localPoint) ? scrollView : nil
  }

  private func findPinImageScrollView(in rootView: NSView) -> QuickAccessPinImageScrollView? {
    var stack: [NSView] = [rootView]
    while let view = stack.popLast() {
      if let scrollView = view as? QuickAccessPinImageScrollView, !scrollView.isHidden {
        return scrollView
      }
      if !view.isHidden {
        stack.append(contentsOf: view.subviews)
      }
    }
    return nil
  }

  // MARK: - Pinch While Another App Is Active

  /// Whether a pinch the event tap saw at this screen point belongs to this
  /// pin: visible, settled, unlocked, and not covered by another window.
  func acceptsExternalMagnify(atScreenPoint screenPoint: NSPoint) -> Bool {
    guard isVisible, !isInFlight, let pinState, !pinState.isLocked else {
      return false
    }
    guard frame.contains(screenPoint), isTopmostWindow(at: screenPoint) else {
      return false
    }
    return routeTarget(atWindowPoint: convertPoint(fromScreen: screenPoint)) != nil
  }

  /// Applies a pinch step the event tap took for this pin. The pointer can
  /// leave the frame mid-gesture (a window-follows-image zoom resizes the
  /// pin), so a step outside the image anchors at the viewport center rather
  /// than being dropped.
  func applyExternalMagnify(delta: CGFloat, atScreenPoint screenPoint: NSPoint) {
    let windowPoint = convertPoint(fromScreen: screenPoint)
    if routeMagnifyToImageScrollView(delta: delta, atWindowPoint: windowPoint) {
      return
    }
    guard let contentView, let scrollView = findPinImageScrollView(in: contentView) else { return }
    let center = scrollView.convert(
      NSPoint(x: scrollView.bounds.midX, y: scrollView.bounds.midY),
      to: nil
    )
    routeMagnifyToImageScrollView(delta: delta, atWindowPoint: center)
  }

  private func isTopmostWindow(at screenPoint: NSPoint) -> Bool {
    windowNumber > 0
      && NSWindow.windowNumber(at: screenPoint, belowWindowWithWindowNumber: 0) == windowNumber
  }

  private var isMouseMonitorsSuspended = false

  override func close() {
    endBackgroundDrag()
    if !isMouseMonitorsSuspended {
      removeMouseMonitorsOnly()
    }
    if let localKeyMonitor {
      NSEvent.removeMonitor(localKeyMonitor)
      self.localKeyMonitor = nil
    }
    if let globalKeyMonitor {
      NSEvent.removeMonitor(globalKeyMonitor)
      self.globalKeyMonitor = nil
    }
    isMouseMonitorsSuspended = false
    QuickAccessPinPinchEventTap.shared.unregister(self)
    super.close()
    let completion = onClosed
    onClosed = nil
    completion?()
  }

  func updateMousePassthrough() {
    updateMousePassthrough(at: mouseLocationProvider())
  }

  func updateMousePassthrough(at mouseLocation: NSPoint) {
    if isInFlight {
      endBackgroundDrag()
      ignoresMouseEvents = true
      return
    }

    guard let pinState else {
      ignoresMouseEvents = false
      return
    }

    if pinState.isLocked { endBackgroundDrag() }
    if let owner = Self.dragOwner {
      if owner.leftMousePressedProvider() {
        // All pins defer hover and key changes until the captured gesture ends.
        return
      }
      owner.endBackgroundDrag()
    }
    let isInside = frame.contains(mouseLocation)
    if pinState.isMouseInside != isInside { pinState.isMouseInside = isInside }

    guard pinState.isLocked else {
      ignoresMouseEvents = false
      if isInside {
        if !isKeyWindow {
          makeKey()
        }
      } else {
        if isKeyWindow {
          if let otherWindow = NSApp.windows.first(where: { $0 != self && $0.canBecomeKey && $0.isVisible }) {
            otherWindow.makeKey()
          }
        }
      }
      return
    }

    ignoresMouseEvents = isInside && !lockButtonScreenRect.contains(mouseLocation)
  }

  private func configure() {
    isFloatingPanel = true
    hidesOnDeactivate = false
    isOpaque = false
    backgroundColor = .clear
    hasShadow = true
    // Keep display-reconfiguration behavior, but background events are owned
    // entirely by sendEvent rather than AppKit's native move machinery.
    isMovableByWindowBackground = false
    collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
    acceptsMouseMovedEvents = true
    ignoresMouseEvents = false
    applyCornerRadius()
    level = Self.pinnedWindowLevel
    // AppKit may key the panel from a hit-tested view only when that view opts
    // in. The existing pointer-hover path can also key this nonactivating pin
    // directly, without activating the Snapzy application.
    becomesKeyOnlyIfNeeded = true
  }

  private var lockButtonScreenRect: NSRect {
    NSRect(x: frame.maxX - 48, y: frame.maxY - 48, width: 48, height: 48)
  }

  private func installMouseMonitors() {
    let mask: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged]

    if localMouseMonitor == nil {
      localMouseMonitor = NSEvent.addLocalMonitorForEvents(matching: mask) { [weak self] event in
        MainActor.assumeIsolated {
          self?.updateMousePassthrough()
        }
        return event
      }
    }

    if globalMouseMonitor == nil {
      globalMouseMonitor = NSEvent.addGlobalMonitorForEvents(matching: mask) { [weak self] _ in
        Task { @MainActor in
          self?.updateMousePassthrough()
        }
      }
    }

    if localKeyMonitor == nil {
      localKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
        let didHandle = MainActor.assumeIsolated {
          self?.handleEscapeIfNeeded(event) ?? false
        }
        return didHandle ? nil : event
      }
    }

    if globalKeyMonitor == nil {
      globalKeyMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] event in
        Task { @MainActor in
          _ = self?.handleEscapeIfNeeded(event)
        }
      }
    }
  }

  private func removeEventMonitors() {
    removeMouseMonitorsOnly()
    if let localKeyMonitor {
      NSEvent.removeMonitor(localKeyMonitor)
      self.localKeyMonitor = nil
    }
    if let globalKeyMonitor {
      NSEvent.removeMonitor(globalKeyMonitor)
      self.globalKeyMonitor = nil
    }
  }

  private func removeMouseMonitorsOnly() {
    if let localMouseMonitor {
      NSEvent.removeMonitor(localMouseMonitor)
      self.localMouseMonitor = nil
    }
    if let globalMouseMonitor {
      NSEvent.removeMonitor(globalMouseMonitor)
      self.globalMouseMonitor = nil
    }
  }

  func suspendMouseMonitors() {
    endBackgroundDrag()
    guard !isMouseMonitorsSuspended else { return }
    isMouseMonitorsSuspended = true
    removeMouseMonitorsOnly()
  }

  func resumeMouseMonitors() {
    guard isMouseMonitorsSuspended else { return }
    isMouseMonitorsSuspended = false
    installMouseMonitors()
  }

  // MARK: - Background Drag Ownership

  private func beginBackgroundDragIfEligible(with event: NSEvent) {
    Self.dragOwner?.endBackgroundDrag()
    endBackgroundDrag()
    guard !isInFlight, !isMouseMonitorsSuspended, let pinState, !pinState.isLocked else { return }
    guard !isOverInteractiveControl(event) else { return }

    let point = mouseLocationProvider()
    backgroundDrag.begin(
      startScreenPoint: point,
      grabOffset: NSPoint(x: point.x - frame.minX, y: point.y - frame.minY),
      initialFrameOrigin: frame.origin
    )
    Self.dragOwner = self
    #if DEBUG
      dragEventCount = 0
      dragMaxEventAge = 0
      dragMaxFrameTime = 0
      dragTotalFrameTime = 0
      dragMaxOriginError = 0
      dragLastUpdate = 0
      dragMaxUpdateGap = 0
      dragWorstPlacement = nil
      dragMaxUnexplainedError = 0
      dragConstrainedMoves = 0
      lastDragPlacement = nil
    #endif
  }

  private func endBackgroundDrag() {
    #if DEBUG
      if dragEventCount > 0 {
        let worst = dragWorstPlacement.flatMap { try? JSONEncoder().encode($0) }
          .flatMap { String(data: $0, encoding: .utf8) } ?? "none"
        DiagnosticLogger.shared.log(.info, .ui, "Pin drag performance", context: [
          "pid": "\(ProcessInfo.processInfo.processIdentifier)",
          "window": "\(windowNumber)",
          "events": "\(dragEventCount)",
          "maxEventAgeMs": String(format: "%.2f", dragMaxEventAge * 1000),
          "maxFrameMs": String(format: "%.2f", dragMaxFrameTime * 1000),
          "meanFrameMs": String(format: "%.2f", dragTotalFrameTime * 1000 / Double(dragEventCount)),
          "maxOriginErrorPt": String(format: "%.2f", dragMaxOriginError),
          "maxUpdateGapMs": String(format: "%.2f", dragMaxUpdateGap * 1000),
          "constrainedMoves": "\(dragConstrainedMoves)",
          "maxUnexplainedErrorPt": String(format: "%.3f", dragMaxUnexplainedError),
          "worstPlacement": worst,
        ])
        dragEventCount = 0
      }
    #endif
    backgroundDrag.end()
    if Self.dragOwner === self { Self.dragOwner = nil }
  }

  private func continueBackgroundDrag(with event: NSEvent) -> Bool {
    guard backgroundDrag.ownsGesture else { return false }
    guard leftMousePressedProvider(), !isInFlight, pinState?.isLocked == false else {
      endBackgroundDrag()
      return true
    }
    applyBackgroundDrag(at: mouseLocationProvider(), timestamp: event.timestamp)
    return true
  }

  private func applyBackgroundDrag(at point: NSPoint, timestamp: TimeInterval) {
    #if DEBUG
      let now = ProcessInfo.processInfo.systemUptime
      dragMaxEventAge = max(dragMaxEventAge, now - timestamp)
      if dragLastUpdate > 0 { dragMaxUpdateGap = max(dragMaxUpdateGap, now - dragLastUpdate) }
      dragLastUpdate = now
    #endif
    let before = backgroundDrag.mode
    let action = backgroundDrag.dragged(screenPoint: point, currentFrameOrigin: frame.origin, timestamp: timestamp)
    if before != backgroundDrag.mode {
      logDragTransition("dragged", from: before, to: backgroundDrag.mode)
    }
    if case let .move(target) = action {
      #if DEBUG
        let started = DispatchTime.now().uptimeNanoseconds
        let requested = NSRect(origin: target, size: frame.size)
        dragConstraints.removeAll(keepingCapacity: true)
      #endif
      setFrameOrigin(target)
      #if DEBUG
        let elapsed = Double(DispatchTime.now().uptimeNanoseconds - started) / 1_000_000_000
        dragEventCount += 1
        dragMaxFrameTime = max(dragMaxFrameTime, elapsed)
        dragTotalFrameTime += elapsed
        dragMaxOriginError = max(dragMaxOriginError, hypot(frame.minX - target.x, frame.minY - target.y))
        // AppKit can quantize the requested origin before consulting its
        // constraint hook. Match that input within point rounding, preserving
        // it in the trace rather than losing the observed constraint.
        let constraint = dragConstraints.last {
          $0.requested.size == requested.size
            && hypot($0.requested.minX - requested.minX, $0.requested.minY - requested.minY) <= 1.5
        }
        let expected = constraint?.resolved ?? requested
        let placement = PinDragPlacementTrace(
          requested: requested, actual: frame, constraintInput: constraint?.requested,
          constrained: constraint?.resolved,
          constraintScreenFrame: constraint?.screenFrame, constraintVisibleFrame: constraint?.visibleFrame,
          screenName: constraint?.name, backingScale: constraint?.scale,
          rawErrorPt: hypot(frame.minX - target.x, frame.minY - target.y),
          unexplainedErrorPt: hypot(frame.minX - expected.minX, frame.minY - expected.minY)
        )
        lastDragPlacement = placement
        if placement.rawErrorPt >= (dragWorstPlacement?.rawErrorPt ?? -1) { dragWorstPlacement = placement }
        dragMaxUnexplainedError = max(dragMaxUnexplainedError, placement.unexplainedErrorPt)
        if let constraint, constraint.resolved != constraint.requested { dragConstrainedMoves += 1 }
      #endif
    }
  }

  private func logDragTransition(
    _ event: String,
    from: PinWindowDragDecider.Mode,
    to: PinWindowDragDecider.Mode,
    context: [String: String] = [:]
  ) {
    guard from != to else { return }
    var context = context
    context["event"] = event
    context["from"] = "\(from)"
    context["to"] = "\(to)"
    DiagnosticLogger.shared.log(
      .info,
      .ui,
      "Pin drag ownership changed",
      context: context
    )
  }

  private func isOverInteractiveControl(_ event: NSEvent) -> Bool {
    guard let contentView else { return false }
    // `locationInWindow` is in the window's base (unflipped) coordinate
    // system; the SwiftUI hosting contentView is flipped, so convert before
    // any geometry math or the y axis comes out upside down.
    let windowPoint = event.locationInWindow
    let point = contentView.convert(windowPoint, from: nil)

    // Marker views are realized behind their controls as sibling subviews
    // (SwiftUI `.background`), so ancestor hit-testing never reaches them —
    // test their bounds directly.
    var stack: [NSView] = [contentView]
    while let view = stack.popLast() {
      if let exclusion = view as? PinWindowDragExclusionView, !exclusion.isHidden {
        let exclusionRect = exclusion.convert(exclusion.bounds, to: contentView)
        if NSPointInRect(point, exclusionRect) {
          return true
        }
      }
      stack.append(contentsOf: view.subviews)
    }

    // The bottom file-drag handle owns its own NSDraggingSession. hitTest
    // expects the point in the receiver's superview coordinate system.
    let superPoint = contentView.superview?.convert(windowPoint, from: nil) ?? windowPoint
    guard let hitView = contentView.hitTest(superPoint) else { return false }
    var current: NSView? = hitView
    while let view = current {
      if view is QuickAccessPinDragHandleNSView || view is PinWindowDragExclusionView {
        return true
      }
      current = view.superview
    }
    return false
  }

  private func handleEscapeIfNeeded(_ event: NSEvent) -> Bool {
    guard event.keyCode == 53 else { return false }
    guard let pinState, !pinState.isLocked else { return false }
    guard isKeyWindow || frame.contains(NSEvent.mouseLocation) else { return false }

    onEscapeRequested?()
    return true
  }
}
