//
//  AreaSelectionWindow.swift
//  Snapzy
//
//  Overlay window for area selection with mouse
//  Optimized with window pooling and CALayer-based rendering for <150ms activation
//

import AppKit
import Carbon
import Combine
import Foundation
import QuartzCore

/// Callback type for when area selection is completed
typealias AreaSelectionCompletion = (CGRect?) -> Void

/// Mode for area selection
enum SelectionMode {
  case screenshot
  case recording
  case scrollingCapture
}

/// Callback type with mode
typealias AreaSelectionCompletionWithMode = (CGRect?, SelectionMode) -> Void

/// Callback type for displays that should be prepared during a selection session.
typealias AreaSelectionDisplayActivationHandler = (CGDirectDisplayID) -> Void

/// Callback type invoked when a frozen session should re-freeze its displays after a
/// Space/app/desktop transition settles. Only frozen screenshot sessions provide this;
/// its presence is the immutable frozen-vs-live discriminator (unlike the mutable
/// `selectionBackdrops` visibility, which the luma recapture overwrites).
typealias AreaSelectionTransitionRecaptureHandler = @MainActor () -> Void

/// Where a manual-selection drag or release actually happened.
///
/// `NSEvent` monitors must not read `NSEvent.mouseLocation`: inside the callback it can still
/// hold the previous pointer sample, so a fast trackpad release commits the lagging drag and
/// the rect comes out smaller than the path the pointer travelled (#527). The event carries
/// its own location, which is the sample that produced it.
enum AreaSelectionPointerEndpoint {
  /// Screen point carried by `event` itself. A nil window (global monitor) already reports
  /// the screen point in `locationInWindow`.
  static func screenPoint(from event: NSEvent) -> CGPoint {
    if let window = event.window {
      return window.convertPoint(toScreen: event.locationInWindow)
    }
    return event.locationInWindow
  }
}

// MARK: - NSScreen Extension for Display ID

extension NSScreen {
  /// Get the CGDirectDisplayID for this screen
  var displayID: CGDirectDisplayID? {
    guard let screenNumber = deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else {
      return nil
    }
    return CGDirectDisplayID(screenNumber.uint32Value)
  }
}

/// Reason for triggering a backdrop recapture
enum RecaptureReason {
  case spaceChange
  case appActivation
}

/// Controller for managing area selection overlay across all screens
/// Uses window pooling for instant activation (<150ms vs 400-600ms)
@MainActor
final class AreaSelectionController: NSObject {
  /// Shared instance for app-wide access
  static let shared = AreaSelectionController()

  // MARK: - Window Pool (Phase 1 Optimization)

  /// Pool of pre-allocated windows keyed by display ID
  private var windowPool: [CGDirectDisplayID: AreaSelectionWindow] = [:]

  /// Whether the window pool has been initialized
  private var isPoolReady = false

  /// Screen change observer token
  private var screenChangeObserver: NSObjectProtocol?

  // MARK: - Selection State

  private var completion: AreaSelectionCompletion?
  private var completionWithMode: AreaSelectionCompletionWithMode?
  private var completionWithResult: AreaSelectionResultCompletion?
  /// Read-only to other overlays (e.g. `RecordingCoordinator` uses it to decide whether a
  /// presenting session is recording-owned before reacting to its app-toggle shortcut).
  private(set) var selectionMode: SelectionMode = .screenshot
  private var selectionBackdrops: [CGDirectDisplayID: AreaSelectionBackdrop] = [:]
  private var liveFallbackDisplayIDs = Set<CGDirectDisplayID>()
  private var manualSelectionDisplayActivationSettled = false
  private var interactionMode: AreaSelectionInteractionMode = .manualRegion
  /// Display whose overlay draws the whole-display highlight in `.fullDisplay` mode. Driven by
  /// the controller, not by each overlay's own mouse events: only the key overlay receives
  /// `mouseMoved`, so an overlay the pointer just left would never clear its own highlight.
  private var fullDisplayHighlightedDisplayID: CGDirectDisplayID?
  private var allowsApplicationWindowSelection = false
  private var applicationConfiguration: AreaSelectionApplicationConfiguration?
  private var displayActivationHandler: AreaSelectionDisplayActivationHandler?
  private var transitionRecaptureHandler: AreaSelectionTransitionRecaptureHandler?
  private var windowSelectionSnapshot: WindowSelectionSnapshot?
  private var windowSelectionTask: Task<Void, Never>?
  private var retainedPopoverVisibilityRefreshTask: Task<Void, Never>?
  private var selectionSessionID = UUID()
  private var activeWindow: AreaSelectionWindow?
  private var keyboardOwnerDisplayID: CGDirectDisplayID?
  /// True while a selection overlay session is presented (from `startSelectionSession` until
  /// teardown via `resetCallbacks`). Read cross-actor by other overlays (e.g. `RecordingCoordinator`)
  /// to yield Escape to this topmost overlay. Deterministic — does not depend on window-key timing.
  private(set) var isPresenting = false
  private var localEscapeMonitor: Any?
  private var globalEscapeMonitor: Any?
  /// Drives "key-follows-pointer" for non-activated live sessions. Backdrop-less sessions (live
  /// screenshot, recording, OCR, cutout) deliberately skip `NSApp.activate` to avoid dimming the
  /// windows being captured, so the app stays inactive. While inactive, only the KEY overlay panel
  /// gets mouse-moved / cursor-rect handling — that is why the crosshair shows only on the display
  /// whose overlay was made key at session start. macOS never re-keys a nonactivating panel on
  /// hover, and (proven empirically) neither `NSEvent` monitors nor `NSCursor.set()` reliably reach
  /// a non-key overlay of an inactive app during idle hover. This lightweight timer polls the
  /// pointer location (no permission required, unlike a `CGEventTap`) and moves keyboard/key
  /// ownership to the overlay under the pointer, so that overlay's own cursor rects render the
  /// crosshair — exactly replicating the working active-display behavior on every display without
  /// making Snapzy the foreground application.
  private var pointerTrackingTimer: Timer?
  private var requestedDisplayActivationIDs = Set<CGDirectDisplayID>()
  private var deferredBackdropDisplayIDs = Set<CGDirectDisplayID>()
  private var manualSelectionStartPoint: CGPoint?
  private var manualSelectionCurrentPoint: CGPoint?
  private var edgeDrag = AreaEdgeSnapper.Drag()
  private weak var manualSelectionSourceWindow: AreaSelectionWindow?
  private var manualSelectionLocalMonitor: Any?
  /// Observe-only global counterpart to `manualSelectionLocalMonitor`. The local monitor only
  /// fires while Snapzy is the active app; on a `.nonactivatingPanel` shown via a global
  /// shortcut (e.g. ⌘⇧4 while another app is frontmost) the first drag/up can land before the
  /// app activates, so the local monitor never sees them and the selection silently resets.
  /// A global monitor still receives those events, ensuring the first gesture commits.
  private var manualSelectionGlobalMonitor: Any?
  /// Recording sessions only. A press is parked as a pending click until it resolves as a click
  /// or a drag (see `AreaSelectionOverlayView.hasPendingClick`), but on a nonactivating overlay
  /// shown while another app is frontmost the first drag/up can bypass Snapzy entirely (see
  /// `manualSelectionGlobalMonitor`). This observe-only monitor forwards exactly those
  /// undelivered events to the overlay holding the pending press. Global monitors never see
  /// events Snapzy itself receives, so nothing is handled twice.
  private var pendingClickGlobalMonitor: Any?
  private var manualSelectionKeyLocalMonitor: Any?
  private var manualSelectionKeyGlobalMonitor: Any?
  /// Re-asserts the crosshair if the app regains focus mid-drag (e.g. after a background capture
  /// tool bounces focus). Installed alongside the drag monitors, torn down with them.
  private var appActivationObserver: Any?
  private var sessionSpaceChangeObserver: Any?
  private var sessionAppActivationObserver: Any?
  private var sessionAppSwitchObserver: Any?
  private var lumaRecapturingTask: Task<Void, Never>?
  /// Bounded per-session watchdog that re-verifies pooled windows are actually presenting
  /// (see `scheduleSessionPresentationWatchdog`). `orderFrontRegardless()` is best-effort —
  /// WindowServer can silently refuse it or leave a stale frame/space/occlusion state that
  /// still reports `isVisible == true` while compositing nothing. In live-passthrough
  /// sessions the event tap keeps selection fully functional, so such a session looks
  /// alive but paints nothing (no crosshair, no selection rect). The one-shot `isVisible`
  /// assertion this replaces could neither detect nor heal those states.
  private var sessionPresentationWatchdogTimer: Timer?
  private var sessionPresentationWatchdogTicks = 0
  /// Displays the watchdog most recently flagged anomalous; used to log when a heal actually
  /// recovers presentation (the evidence loop for the intermittent invisible-session bug).
  private var sessionPresentationAnomalousDisplays = Set<CGDirectDisplayID>()
  /// Consecutive anomalous watchdog ticks per display this session — drives the heal
  /// escalation ladder (`AreaSelectionPresentationLogic.healAction`).
  private var sessionPresentationAnomalyCounts: [CGDirectDisplayID: Int] = [:]
  /// Window recreations per display this session, capped (`maxWindowRecreationsPerSession`)
  /// so a WindowServer that keeps rejecting fresh panels cannot thrash the pool.
  private var sessionPresentationRecreationCounts: [CGDirectDisplayID: Int] = [:]
  /// Displays that already spent their single activate-and-recreate last resort.
  private var sessionPresentationLastResortUsed = Set<CGDirectDisplayID>()
  /// Max pooled-window recreations per display per session before the last-resort rung.
  private static let maxWindowRecreationsPerSession = 2
  private var manualSelectionMoveAnchors: AreaSelectionMoveAnchors?
  private var isMovingManualSelection: Bool { manualSelectionMoveAnchors != nil }

  /// Live-passthrough input source (plans/260723-2112-live-capture-passthrough): in live
  /// (backdrop-less) screenshot sessions the selection gesture is driven by this session
  /// event tap instead of the overlay's own event stream. The tap consumes all mouse
  /// events, so interaction with the apps beneath is frozen and already-visible hover
  /// UI (tooltips, hover cards) persists for capture instead of being dismissed by
  /// pointer movement. Falls back to window-event input when Accessibility trust is missing.
  private let livePassthroughEventTap = CaptureEventTapController()
  private var isLivePassthroughInputActive = false
  /// Passthrough sessions keep the overlay from becoming key: keying even a nonactivating
  /// panel resigns the key window of the app beneath, and apps such as Qt dismiss their
  /// tooltips on that (#635). Keystrokes then arrive through the tap instead. Off when Secure
  /// Event Input was on at session start — the tap gets no keystrokes then, so the overlay
  /// stays key and Esc keeps working.
  private var isLivePassthroughKeyboardActive = false
  /// Key codes whose keyDown the session consumed; only their keyUp is consumed too.
  private var livePassthroughConsumedKeyCodes: Set<UInt16> = []
  private var hasRevealedLivePassthroughDim = false
  /// Grants this background process permission to hide the system cursor (see
  /// `BackgroundCursorControl`); without it `CGDisplayHideCursor` is a no-op off the
  /// foreground app. Enabled once per session, just before the first hide below.
  private let backgroundCursorControl = BackgroundCursorControl()
  /// Per-display cursor hide/show balance. With `backgroundCursorControl` enabled the
  /// hides actually take effect from this background agent, so only the drawn crosshair
  /// proxy remains (the arrow may momentarily reappear over the Dock — see
  /// `BackgroundCursorControl`).
  private var livePassthroughCursorHider = LivePassthroughCursorHider()
  /// Restores the real cursor position on teardown without the 0.25s post-warp
  /// hardware-event suppression (see `LivePassthroughCursorRestorer`).
  private let livePassthroughCursorRestorer = LivePassthroughCursorRestorer()
  /// Hover coalescing state: latest observed point, one scheduled UI update per run-loop
  /// pass, and the last point/display that actually triggered a hit-test.
  private var pendingLivePassthroughHoverPoint: CGPoint?
  private var isLivePassthroughHoverUpdateScheduled = false
  private var lastProcessedLivePassthroughHoverPoint: CGPoint?
  /// Uptime of the last hover UI update that actually ran; drives the display-rate gate.
  private var lastLivePassthroughHoverProcessTime: TimeInterval = 0
  private var lastProcessedLivePassthroughDisplayID: CGDirectDisplayID?
  /// Uptime of the last overlay-event-driven inactive session recovery; drives the
  /// coalescing gate in `areaSelectionWindowDidRequestDisplayActivation`.
  private var lastEventDrivenSessionRecoveryTime: TimeInterval = 0
  /// Last raw pointer location (global Quartz, top-left origin) the capture event tap
  /// reported this session. On teardown the cursor is warped here before it is revealed:
  /// while the consuming tap runs, the WindowServer's tracked cursor position goes stale, so
  /// `CGDisplayShowCursor` alone would reveal the arrow at the pre-session spot (a visible
  /// "jump"). Nil until the first observed event; cleared on teardown.
  private var lastLivePassthroughPointerLocation: CGPoint?

  /// Debounced idle pool rebuild (see `scheduleIdlePoolRebuild`).
  private var idlePoolRebuildTask: Task<Void, Never>?
  /// App-lifetime observers for Space churn signals that rot pooled windows' WindowServer
  /// all-spaces membership while they sit ordered out.
  private var spaceChurnObservers: [NSObjectProtocol] = []

  /// Whether the overlay should be dismissed immediately after a selection is made.
  /// When `false`, the caller is responsible for calling `cancelSelection()` to dismiss.
  /// Prefer the `dismissesAfterSelection` start parameter over `setDismissesAfterSelection`:
  /// the parameter is applied AFTER session-start teardown, so it cannot be wiped by the
  /// replacement-cancel of a previous session (and cannot leak into the next session).
  private(set) var dismissesAfterSelection = true

  func setDismissesAfterSelection(_ value: Bool) {
    dismissesAfterSelection = value
  }

  /// Whether pressing Return during this session instantly completes with the last
  /// stored area-screenshot rect. Opt-in per session so OCR/cutout selections
  /// (which share `.screenshot` mode) are unaffected.
  private var allowsRepeatAreaCompletion = false

  // MARK: - Initialization

  override private init() {
    super.init()
    // App-lifetime observers live in init, not `prepareWindowPool()` — the pool is torn
    // down and re-prepared on Space churn (`rebuildWindowPool`), and re-registering these
    // there would duplicate them on every rebuild.
    setupScreenChangeObserver()
    setupSpaceChurnObservers()
  }

  // MARK: - Window Pool Management (Phase 1)

  /// Pre-allocate overlay windows for all screens
  /// Call this during app launch for instant selection activation
  func prepareWindowPool() {
    guard !isPoolReady else { return }

    for screen in NSScreen.screens {
      guard let displayID = screen.displayID else { continue }
      let window = AreaSelectionWindow(screen: screen, pooled: true)
      window.selectionDelegate = self
      windowPool[displayID] = window
    }

    isPoolReady = true
  }

  /// Setup observer for screen configuration changes
  private func setupScreenChangeObserver() {
    screenChangeObserver = NotificationCenter.default.addObserver(
      forName: NSApplication.didChangeScreenParametersNotification,
      object: nil,
      queue: .main
    ) { [weak self] _ in
      MainActor.assumeIsolated {
        self?.refreshWindowPool()
      }
    }
  }

  /// Observe Space churn signals for idle pool maintenance. A pooled window spends its life
  /// ordered out; while it sits hidden, Space churn (Mission Control add/remove/reorder,
  /// fullscreen-app Spaces, display sleep/wake) lets the WindowServer drop its all-spaces
  /// membership, degrading it to its "home" Space — the field failure where the overlay
  /// presents on one desktop but not another. Rebuilding the pool on every observable churn
  /// signal keeps pooled windows younger than the latest transition, so sessions usually
  /// start with clean membership and the in-session recreation heal stays the rare fallback.
  private func setupSpaceChurnObservers() {
    let workspaceCenter = NSWorkspace.shared.notificationCenter
    for name in [NSWorkspace.activeSpaceDidChangeNotification, NSWorkspace.didWakeNotification] {
      let observer = workspaceCenter.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
        MainActor.assumeIsolated {
          self?.scheduleIdlePoolRebuild()
        }
      }
      spaceChurnObservers.append(observer)
    }
  }

  /// Debounced idle pool rebuild. Skipped while a session is presenting — the session
  /// watchdog owns presentation healing mid-session.
  private func scheduleIdlePoolRebuild() {
    guard isPoolReady else { return }
    idlePoolRebuildTask?.cancel()
    idlePoolRebuildTask = Task { @MainActor [weak self] in
      // Space switches arrive in bursts during Mission Control gestures — coalesce them.
      do {
        try await Task.sleep(for: .milliseconds(500))
      } catch {
        return
      }
      guard let self, !isPresenting else { return }
      rebuildWindowPool()
    }
  }

  /// Close every pooled window and re-prepare the pool from scratch. Each fresh panel gets a
  /// new WindowServer window record with clean `.canJoinAllSpaces` membership.
  private func rebuildWindowPool() {
    for (_, window) in windowPool {
      window.close()
    }
    windowPool.removeAll()
    isPoolReady = false
    prepareWindowPool()
    DiagnosticLogger.shared.log(
      .debug,
      .capture,
      "Area selection window pool rebuilt after space churn",
      context: ["poolSize": "\(windowPool.count)"]
    )
  }

  /// Refresh window pool when screens change
  private func refreshWindowPool() {
    manualSelectionDisplayActivationSettled = false
    let currentDisplayIDs = Set(NSScreen.screens.compactMap(\.displayID))
    let pooledDisplayIDs = Set(windowPool.keys)

    // Remove windows for disconnected displays
    for displayID in pooledDisplayIDs.subtracting(currentDisplayIDs) {
      windowPool[displayID]?.close()
      windowPool.removeValue(forKey: displayID)
    }

    // Add windows for new displays. When a session is presenting, the new panel must be
    // configured and shown immediately — a hidden pooled window is a click fall-through hole
    // on its display (clicks reach the apps underneath while the session looks alive).
    for screen in NSScreen.screens {
      guard let displayID = screen.displayID,
            windowPool[displayID] == nil else { continue }
      let window = AreaSelectionWindow(screen: screen, pooled: true)
      window.selectionDelegate = self
      windowPool[displayID] = window
      if isPresenting {
        configureSessionWindow(window, for: screen, displayID: displayID)
      }
    }

    // Update frames for existing windows (screen may have moved/resized)
    for screen in NSScreen.screens {
      guard let displayID = screen.displayID,
            let window = windowPool[displayID] else { continue }
      window.setFrame(screen.frame, display: true)
      window.overlayView.updateBounds(screen.frame)
    }
  }

  /// Activate all pooled windows (show instantly)
  private func activatePooledWindows() {
    let screens = NSScreen.screens
    DiagnosticLogger.shared.log(
      .debug,
      .capture,
      "Area selection activating pooled windows",
      context: [
        "screenCount": "\(screens.count)",
        "poolSize": "\(windowPool.count)",
        "mode": "\(selectionMode)",
      ]
    )
    for screen in screens {
      guard let displayID = screen.displayID else {
        DiagnosticLogger.shared.log(
          .warning,
          .capture,
          "Area selection skipped screen with nil displayID",
          context: ["frame": "\(screen.frame)"]
        )
        continue
      }

      let window: AreaSelectionWindow
      let isPooled: Bool
      if let pooled = windowPool[displayID] {
        window = pooled
        isPooled = true
      } else {
        // Fallback: create window if not pooled
        window = AreaSelectionWindow(screen: screen, pooled: false)
        windowPool[displayID] = window
        isPooled = false
      }
      configureSessionWindow(window, for: screen, displayID: displayID)
      DiagnosticLogger.shared.log(
        .debug,
        .capture,
        "Area selection window activated",
        context: [
          "displayID": "\(displayID)",
          "frame": "\(screen.frame)",
          "selectionEnabled": "\(selectionEnabled(for: displayID))",
          "isPooled": "\(isPooled)",
        ]
      )
    }
  }

  /// Configure a window for the current session state and present it without stealing focus.
  /// Shared by `activatePooledWindows` (session start) and `refreshWindowPool` (mid-session
  /// display attach) so any window shown during a session gets identical selection state.
  private func configureSessionWindow(
    _ window: AreaSelectionWindow,
    for screen: NSScreen,
    displayID: CGDirectDisplayID
  ) {
    // Sync frame to current screen position before showing
    if window.frame != screen.frame {
      window.setFrame(screen.frame, display: true)
      window.overlayView.updateBounds(screen.frame)
      DiagnosticLogger.shared.log(
        .debug,
        .capture,
        "Area selection pooled window frame resynced",
        context: ["displayID": "\(displayID)"]
      )
    }
    window.updateSelectionMode(selectionMode)
    // Set the passthrough flag BEFORE any overlay configuration that funnels into
    // `applyActiveCursor()` (`setInteractionMode`, `setSelectionEnabled`, `resetSelection`,
    // and the final `refreshCursor()`). With the flag in place those calls skip
    // `NSCursor.set()` for passthrough sessions; without it the crosshair would be set
    // on the real cursor at session start and could leak past teardown (e.g. onto the
    // Quick Access card) now that background cursor changes stick.
    window.setLivePassthroughInputEnabled(isLivePassthroughInputActive)
    if let backdrop = selectionBackdrops[displayID] {
      window.overlayView.applyBackdrop(backdrop)
    } else {
      window.overlayView.clearBackdrop()
    }
    // Applies regardless of which branch above ran — a frozen session (e.g.
    // screenshot-and-annotate) already has its backdrop ready and never touches
    // `clearBackdrop`, so the "show magnifier by default" preference must be applied here too.
    window.overlayView.resetMagnifierZoomForNewSession()
    window.selectionDelegate = self
    window.orderFrontRegardless()
    window.overlayView.setAllowsApplicationWindowSelection(allowsApplicationWindowSelection)
    window.overlayView.setWindowSelectionSnapshot(windowSelectionSnapshot)
    window.overlayView.setRetainedMenuBarPopoverCaptures(
      applicationConfiguration?.immediateMenuBarPopoverCaptures ?? []
    )
    window.overlayView.setInteractionMode(interactionMode, resetSelection: false)
    window.overlayView.setSelectionEnabled(selectionEnabled(for: displayID))
    window.overlayView.resetSelection()
    // A window attached mid-session (display hot-plug) must match the current dim
    // state, not the hidden initial state — and its display joins the cursor
    // hide/show balance (the hider guards against double-hiding covered displays).
    window.overlayView.setLivePassthroughDimHidden(!livePassthroughShowsDim)
    if isLivePassthroughInputActive {
      livePassthroughCursorHider.hide(displayIDs: [displayID])
    }
    window.setReceivesKeyboardInput(displayID == keyboardOwnerDisplayID && !isLivePassthroughKeyboardActive)
    window.activateKeyboardInputIfNeeded()
    window.overlayView.refreshCursor()
  }

  /// Reset window interaction state without hiding.
  private func resetPooledWindows() {
    for (_, window) in windowPool {
      window.setReceivesKeyboardInput(false)
      // Clear the passthrough flag only AFTER `resetSelection()`: its `refreshCursor()`
      // funnels into `applyActiveCursor()`, which must still see the passthrough guard
      // so it skips `NSCursor.set()`. Clearing the flag first would set the crosshair on
      // the real cursor mid-teardown and leak it past the session (e.g. onto the Quick
      // Access card).
      window.overlayView.resetSelection()
      window.overlayView.clearBackdrop()
      window.setLivePassthroughInputEnabled(false)
    }
    activeWindow = nil
  }

  /// Hide all pooled windows.
  private func hidePooledWindows() {
    for (_, window) in windowPool {
      window.orderOut(nil)
    }
  }

  /// Deactivate all windows (hide, don't close)
  private func deactivatePooledWindows() {
    resetPooledWindows()
    hidePooledWindows()
  }

  // MARK: - Public API

  /// Start area selection mode (legacy - for screenshots)
  /// - Parameter completion: Called with the selected rect, or nil if cancelled
  func startSelection(completion: @escaping AreaSelectionCompletion) {
    startSelectionSession(mode: .screenshot, backdrops: [:], completion: completion)
  }

  /// Start area selection with mode
  /// - Parameters:
  ///   - mode: The selection mode (screenshot or recording)
  ///   - completion: Called with the selected rect and mode, or nil if cancelled
  func startSelection(mode: SelectionMode, completion: @escaping AreaSelectionCompletionWithMode) {
    startSelectionSession(mode: mode, backdrops: [:], completionWithMode: completion)
  }

  func startSelection(
    mode: SelectionMode,
    backdrops: [CGDirectDisplayID: AreaSelectionBackdrop],
    initialInteractionMode: AreaSelectionInteractionMode = .manualRegion,
    dismissesAfterSelection: Bool = true,
    completion: @escaping AreaSelectionResultCompletion
  ) {
    startSelection(
      mode: mode,
      backdrops: backdrops,
      applicationConfiguration: nil,
      initialInteractionMode: initialInteractionMode,
      dismissesAfterSelection: dismissesAfterSelection,
      completion: completion
    )
  }

  func startSelection(
    mode: SelectionMode,
    backdrops: [CGDirectDisplayID: AreaSelectionBackdrop],
    applicationConfiguration: AreaSelectionApplicationConfiguration?,
    initialInteractionMode: AreaSelectionInteractionMode = .manualRegion,
    dismissesAfterSelection: Bool = true,
    onDisplayActivationRequested: AreaSelectionDisplayActivationHandler? = nil,
    onTransitionRecapture: AreaSelectionTransitionRecaptureHandler? = nil,
    allowsRepeatAreaCompletion: Bool = false,
    completion: @escaping AreaSelectionResultCompletion
  ) {
    startSelectionSession(
      mode: mode,
      backdrops: backdrops,
      applicationConfiguration: applicationConfiguration,
      initialInteractionMode: initialInteractionMode,
      dismissesAfterSelection: dismissesAfterSelection,
      completionWithResult: completion,
      onDisplayActivationRequested: onDisplayActivationRequested,
      onTransitionRecapture: onTransitionRecapture,
      allowsRepeatAreaCompletion: allowsRepeatAreaCompletion
    )
  }

  private func startSelectionSession(
    mode: SelectionMode,
    backdrops: [CGDirectDisplayID: AreaSelectionBackdrop],
    applicationConfiguration: AreaSelectionApplicationConfiguration? = nil,
    initialInteractionMode: AreaSelectionInteractionMode = .manualRegion,
    dismissesAfterSelection: Bool = true,
    completion: AreaSelectionCompletion? = nil,
    completionWithMode: AreaSelectionCompletionWithMode? = nil,
    completionWithResult: AreaSelectionResultCompletion? = nil,
    onDisplayActivationRequested: AreaSelectionDisplayActivationHandler? = nil,
    onTransitionRecapture: AreaSelectionTransitionRecaptureHandler? = nil,
    allowsRepeatAreaCompletion: Bool = false
  ) {
    // Atomic replacement: a presenting session must be torn down through the normal cancel
    // path — never silently dropped. This runs BEFORE the new completion is stored (below), so
    // `cancelSelection` invokes the PREVIOUS session's completion with nil and each feature's
    // own cancel cleanup runs: selection-active flags reset, hidden windows restore, frozen
    // sessions invalidate. Without this, a replaced session stranded its caller's state (e.g.
    // CaptureViewModel.isAreaSelectionActive stuck true, blocking every later capture) and
    // leaked the previous session's observers and Quick Access suspension.
    if isPresenting {
      DiagnosticLogger.shared.log(
        .warning,
        .capture,
        "Area selection replacing a presenting session; cancelling it first",
        context: [
          "previousMode": "\(selectionMode)",
          "newMode": "\(mode)",
        ]
      )
      cancelSelection()
    }
    QuickAccessManager.shared.suspendForCapture()
    // Always clean up prior session's monitors to prevent orphaned leaks
    removeEscapeMonitors()
    stopPointerTracking()
    clearManualSelectionTracking(render: false)
    cancelWindowSelectionTask()
    cancelRetainedPopoverVisibilityRefresh()
    DiagnosticLogger.shared.log(
      .info,
      .capture,
      "Area selection session started",
      context: [
        "mode": "\(mode)",
        "backdropCount": "\(backdrops.count)",
        "applicationSelection": applicationConfiguration == nil ? "false" : "true",
      ]
    )

    selectionMode = mode
    selectionBackdrops = backdrops
    liveFallbackDisplayIDs.removeAll()
    self.applicationConfiguration = applicationConfiguration
    self.completion = completion
    self.completionWithMode = completionWithMode
    self.completionWithResult = completionWithResult
    displayActivationHandler = onDisplayActivationRequested
    transitionRecaptureHandler = onTransitionRecapture
    self.allowsRepeatAreaCompletion = allowsRepeatAreaCompletion
    requestedDisplayActivationIDs.removeAll()
    deferredBackdropDisplayIDs.removeAll()
    // Per-session recovery memory for the presentation watchdog (kept across mid-session
    // watchdog re-arms; see `cancelSessionPresentationWatchdog`).
    sessionPresentationAnomalousDisplays.removeAll()
    sessionPresentationAnomalyCounts.removeAll()
    sessionPresentationRecreationCounts.removeAll()
    sessionPresentationLastResortUsed.removeAll()
    allowsApplicationWindowSelection = applicationConfiguration != nil
    interactionMode = applicationConfiguration == nil ? .manualRegion : initialInteractionMode
    fullDisplayHighlightedDisplayID = nil
    windowSelectionSnapshot = applicationConfiguration.map { configuration in
      WindowSelectionSnapshot(
        orderedCandidates: configuration.immediateMenuBarPopoverCaptures.map { capture in
          WindowSelectionCandidate(
            target: capture.target,
            ownerName: "",
            windowLayer: 1
          )
        }
      )
    }
    selectionSessionID = UUID()
    keyboardOwnerDisplayID = resolvedKeyboardOwnerDisplayID()
    isPresenting = true
    // Applied after the replacement teardown above (which resets it to true), so the caller's
    // policy survives a session start and never leaks across sessions.
    self.dismissesAfterSelection = dismissesAfterSelection

    // Observe space changes and activation to keep selection session robust
    sessionSpaceChangeObserver = NSWorkspace.shared.notificationCenter.addObserver(
      forName: NSWorkspace.activeSpaceDidChangeNotification,
      object: nil,
      queue: .main
    ) { [weak self] _ in
      MainActor.assumeIsolated {
        self?.handleSessionSpaceOrActivationChange()
        self?.recaptureBackdropsForLuma(reason: .spaceChange)
      }
    }

    sessionAppActivationObserver = NotificationCenter.default.addObserver(
      forName: NSApplication.didBecomeActiveNotification,
      object: nil,
      queue: .main
    ) { [weak self] _ in
      MainActor.assumeIsolated {
        self?.handleSessionSpaceOrActivationChange()
        self?.recaptureBackdropsForLuma(reason: .appActivation)
      }
    }

    sessionAppSwitchObserver = NSWorkspace.shared.notificationCenter.addObserver(
      forName: NSWorkspace.didActivateApplicationNotification,
      object: nil,
      queue: .main
    ) { [weak self] _ in
      MainActor.assumeIsolated {
        self?.handleSessionSpaceOrActivationChange()
        self?.recaptureBackdropsForLuma(reason: .appActivation)
      }
    }

    // Ensure pool is ready (lazy initialization if not called at app launch)
    if !isPoolReady {
      prepareWindowPool()
    }

    // Start the event tap before windows are configured so each panel picks up the
    // correct input mode (tap-driven passthrough vs. legacy window events).
    startLivePassthroughInputIfNeeded()

    // Activate pooled windows (instant show)
    activatePooledWindows()
    scheduleRetainedMenuBarPopoverVisibilityRefresh()

    // Keep live overlay sessions non-activating so foreground-window capture still observes the app
    // that was frontmost when the capture started. Cursor rect refresh plus pointer tracking gives
    // backdrop-less sessions crosshair ownership without making Snapzy the active app. Frozen
    // sessions already render over a captured backdrop and do not need this key-window churn.
    for (_, window) in windowPool {
      window.invalidateCursorRects(for: window.overlayView)
    }
    if selectionBackdrops.isEmpty, !isLivePassthroughInputActive {
      // Passthrough sessions get pointer-follows from tap moves and need no key-window
      // churn (Esc/arrows arrive via the tap regardless of which window is key), so the
      // 60 Hz key-follows-pointer timer stays off there. It still runs for the legacy
      // window-event fallback.
      startPointerTrackingIfNeeded()
    }

    // Mirror the legacy appearance: window-selection mode always shows the dim (with a
    // cutout on the hovered window); manual region shows it from session start when the
    // selection-area-overlay preference is on, otherwise the first drag reveals it.
    updateLivePassthroughDimVisibility()

    startWindowSelectionPreparationIfNeeded()

    if selectionBackdrops.isEmpty {
      let targetDisplayID = ScreenUtility.activeDisplayID()
      if let screen = NSScreen.screens.first(where: { $0.displayID == targetDisplayID }) {
        let captureRect = CGDisplayBounds(targetDisplayID)
        let backingScale = screen.backingScaleFactor
        let sessionID = selectionSessionID
        let excludedWindowIDs = CaptureChromeWindowRegistry.shared.screenshotExcludedWindowIDs()

        Task { [weak self] in
          let backdrop = await Task.detached { () -> AreaSelectionBackdrop? in
            guard let cgImage = WindowListDisplaySnapshot.captureOnScreenWindows(
              bounds: captureRect,
              imageOption: .nominalResolution,
              excluding: excludedWindowIDs
            ) else { return nil }
            return AreaSelectionBackdrop(
              displayID: targetDisplayID,
              image: cgImage,
              scaleFactor: backingScale,
              isVisible: false,
              pixelCache: AreaSelectionBackdropPixelCache.build(from: cgImage)
            )
          }.value

          guard let self, selectionSessionID == sessionID else { return }
          guard let backdrop else {
            DiagnosticLogger.shared.log(
              .warning,
              .capture,
              "Failed to capture background backdrop for magnifier zoom in backdrop-less session"
            )
            return
          }
          applyBackdrop(backdrop, for: targetDisplayID)
        }
      }
    }

    if selectionMode == .recording {
      installPendingClickMonitor()
    }

    if keyboardOwnerDisplayID == nil || isLivePassthroughInputActive {
      // Set up session key monitoring when the overlay cannot own keyboard input directly —
      // and in passthrough sessions as a fallback: the tap is the primary Esc path and
      // consumes the event, so these monitors only ever fire if the tap is starved
      // (Secure Event Input) or disabled.
      localEscapeMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
        if self?.handleSessionKeyEvent(event) == true {
          return nil
        }
        return event
      }

      // Global monitor for when app may not be fully active.
      globalEscapeMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] event in
        guard self?.isSessionKeyEvent(event) == true else { return }
        DispatchQueue.main.async {
          _ = self?.handleSessionKeyEvent(event)
        }
      }
    }

    scheduleSessionPresentationWatchdog()
  }

  /// Bounded presentation watchdog: checks once on the next run-loop turn, then every 0.5s
  /// for the first ~3s of the session. `orderFrontRegardless()` is best-effort: WindowServer
  /// can silently refuse it (fullscreen-space transitions, transient ordering loss), leave a
  /// stale frame after a display reconfiguration, mark the window occluded, or drop the
  /// panel's all-spaces membership — states that can still report `isVisible == true` while
  /// compositing nothing. A session whose panels never present looks alive to the user while
  /// (in live-passthrough) the event tap keeps selection fully functional — invisible but
  /// pixel-correct captures. Each check verifies the full presentation state via
  /// `AreaSelectionPresentationLogic` — including the WindowServer's own on-screen window
  /// list, the ground truth the AppKit-side properties can all miss — heals what it can
  /// (frame resync + membership/order re-assert), and logs the exact failure plus the
  /// overlay's layer diagnostics so field reports can be diagnosed from the diagnostic log
  /// bundle.
  private func scheduleSessionPresentationWatchdog() {
    cancelSessionPresentationWatchdog()
    let sessionID = selectionSessionID
    sessionPresentationWatchdogTicks = 0
    DispatchQueue.main.async { [weak self] in
      MainActor.assumeIsolated {
        self?.runSessionPresentationCheck(sessionID: sessionID)
      }
    }
    let timer = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in
      MainActor.assumeIsolated {
        self?.handleSessionPresentationWatchdogTick(sessionID: sessionID)
      }
    }
    RunLoop.main.add(timer, forMode: .common)
    sessionPresentationWatchdogTimer = timer
  }

  private func cancelSessionPresentationWatchdog() {
    sessionPresentationWatchdogTimer?.invalidate()
    sessionPresentationWatchdogTimer = nil
    sessionPresentationWatchdogTicks = 0
    // Note: `sessionPresentationAnomalousDisplays` is intentionally NOT cleared here — the
    // watchdog re-arms on every mid-session space/activation change, and clearing would lose
    // the memory needed to log a post-switch recovery (the 2-desktop field scenario). The
    // set is reset at session start instead.
  }

  private func handleSessionPresentationWatchdogTick(sessionID: UUID) {
    guard isPresenting, selectionSessionID == sessionID else {
      cancelSessionPresentationWatchdog()
      return
    }
    sessionPresentationWatchdogTicks += 1
    runSessionPresentationCheck(sessionID: sessionID)
    if sessionPresentationWatchdogTicks >= 6 {
      cancelSessionPresentationWatchdog()
    }
  }

  /// Verify every pooled window's presentation state; heal and log anomalies. Safe to call
  /// repeatedly — a clean window is a no-op. The heal escalates per display via
  /// `AreaSelectionPresentationLogic.healAction`: membership loss (`offActiveSpace` /
  /// `notOnScreenPerWindowServer`) goes straight to pooled-window recreation — field
  /// evidence shows the order-out + collectionBehavior-toggle re-assert never repairs a
  /// mangled WindowServer window record — while transient states get one cheap re-assert
  /// before escalating.
  private func runSessionPresentationCheck(sessionID: UUID) {
    guard isPresenting, selectionSessionID == sessionID else { return }
    let onScreenWindowNumbers = windowServerOnScreenWindowNumbers()
    for screen in NSScreen.screens {
      guard let displayID = screen.displayID,
            let window = windowPool[displayID] else { continue }
      // A window number <= 0 means the panel has no WindowServer window yet (never ordered
      // in) — the query can't classify it, so report unknown rather than a false anomaly.
      let onScreenPerWindowServer: Bool? = {
        guard let onScreenWindowNumbers, window.windowNumber > 0 else { return nil }
        return onScreenWindowNumbers.contains(window.windowNumber)
      }()
      let state = AreaSelectionPresentationState(
        isVisible: window.isVisible,
        isOnActiveSpace: window.isOnActiveSpace,
        occlusionVisible: window.occlusionState.contains(.visible),
        alphaValue: window.alphaValue,
        windowFrame: window.frame,
        screenFrame: screen.frame,
        onScreenPerWindowServer: onScreenPerWindowServer
      )
      let issues = AreaSelectionPresentationLogic.issues(for: state)
      if issues.isEmpty {
        sessionPresentationAnomalyCounts.removeValue(forKey: displayID)
        // Evidence loop: a previously flagged display that now presents cleanly tells us the
        // heal worked (and how many ticks it took).
        if sessionPresentationAnomalousDisplays.remove(displayID) != nil {
          DiagnosticLogger.shared.log(
            .info,
            .capture,
            "Area selection window presentation recovered after heal",
            context: [
              "displayID": "\(displayID)",
              "watchdogTick": "\(sessionPresentationWatchdogTicks)",
              "windowNumber": "\(window.windowNumber)",
              "recreations": "\(sessionPresentationRecreationCounts[displayID] ?? 0)",
            ]
          )
        }
        continue
      }
      sessionPresentationAnomalousDisplays.insert(displayID)
      let consecutiveTicks = (sessionPresentationAnomalyCounts[displayID] ?? 0) + 1
      sessionPresentationAnomalyCounts[displayID] = consecutiveTicks
      let recreationCount = sessionPresentationRecreationCounts[displayID] ?? 0
      let action = AreaSelectionPresentationLogic.healAction(
        for: issues,
        consecutiveAnomalyTicks: consecutiveTicks,
        recreationCount: recreationCount,
        maxRecreations: Self.maxWindowRecreationsPerSession,
        lastResortUsed: sessionPresentationLastResortUsed.contains(displayID)
      ) ?? .reassert
      // A mid-drag session keeps its drag state across a recreation only in live passthrough
      // (the event tap drives selection from screen coordinates); for the window-event
      // fallback the drag's source window is load-bearing, so defer recreation to the next
      // tick — the drag will have ended or the user is none the wiser either way.
      let defersForActiveDrag = manualSelectionStartPoint != nil
        && !isLivePassthroughInputActive
        && action != .reassert
      let effectiveAction = defersForActiveDrag ? .reassert : action
      var context: [String: String] = [
        "issues": issues.map(\.rawValue).joined(separator: ","),
        "healAction": "\(effectiveAction)",
        "consecutiveAnomalyTicks": "\(consecutiveTicks)",
        "recreationCount": "\(recreationCount)",
        "displayID": "\(displayID)",
        "isVisible": "\(window.isVisible)",
        "isOnActiveSpace": "\(window.isOnActiveSpace)",
        "occlusionState": "\(window.occlusionState.rawValue)",
        "alphaValue": "\(window.alphaValue)",
        "appIsActive": "\(NSApp.isActive)",
        "screenFrame": "\(screen.frame)",
        "windowFrame": "\(window.frame)",
        "windowNumber": "\(window.windowNumber)",
        "onScreenPerWindowServer": onScreenPerWindowServer.map { "\($0)" } ?? "unknown",
        "watchdogTick": "\(sessionPresentationWatchdogTicks)",
      ]
      context.merge(window.overlayView.presentationDiagnostics()) { _, new in new }
      DiagnosticLogger.shared.log(
        .warning,
        .capture,
        "Area selection window presentation anomaly; healing",
        context: context
      )
      switch effectiveAction {
      case .reassert:
        // Transient heal only: re-order within the window's current space set. Deliberately
        // NOT the old order-out + collectionBehavior toggle — it cannot repair membership
        // loss (proven in the field) and it flickers healthy windows mid-space-switch.
        if issues.contains(.frameMismatch) {
          window.setFrame(screen.frame, display: true)
          window.overlayView.updateBounds(screen.frame)
        }
        window.orderFrontRegardless()
        window.activateKeyboardInputIfNeeded()
        window.overlayView.refreshCursor()
      case .recreateWindow, .activateAndRecreate:
        if effectiveAction == .activateAndRecreate {
          // Last resort, once per display per session: the inline-annotate formula (active
          // app + fresh window). Accepts the live-capture trade-offs (foreground-window
          // appearance change, retained-popover dismissal) for a session that would
          // otherwise stay invisible.
          sessionPresentationLastResortUsed.insert(displayID)
          NSApp.activate(ignoringOtherApps: true)
        }
        sessionPresentationRecreationCounts[displayID] = recreationCount + 1
        recreatePooledWindow(for: screen, displayID: displayID)
      }
    }
  }

  /// Replace a pooled window whose WindowServer record is broken. A fresh panel gets a new
  /// WindowServer window number with clean `.canJoinAllSpaces` membership established at
  /// order-in time — the only heal that repairs all-spaces membership loss. Session state is
  /// fully re-applied by `configureSessionWindow` (the same path used for mid-session display
  /// attach), and every consumer resolves windows through `windowPool` per call (event tap,
  /// hover, key routing), so the swap is transparent. Internal for testability.
  func recreatePooledWindow(for screen: NSScreen, displayID: CGDirectDisplayID) {
    let oldWindow = windowPool[displayID]
    let oldWindowNumber = oldWindow?.windowNumber ?? 0
    let replacement = AreaSelectionWindow(screen: screen, pooled: true)
    replacement.selectionDelegate = self
    windowPool[displayID] = replacement
    if activeWindow === oldWindow { activeWindow = replacement }
    if manualSelectionSourceWindow === oldWindow { manualSelectionSourceWindow = nil }
    oldWindow?.orderOut(nil)
    oldWindow?.close()
    configureSessionWindow(replacement, for: screen, displayID: displayID)
    DiagnosticLogger.shared.log(
      .info,
      .capture,
      "Area selection pooled window recreated to restore presentation",
      context: [
        "displayID": "\(displayID)",
        "oldWindowNumber": "\(oldWindowNumber)",
        "newWindowNumber": "\(replacement.windowNumber)",
        "isLivePassthroughInput": "\(isLivePassthroughInputActive)",
      ]
    )
  }

  /// WindowServer ground truth: the window numbers the compositor currently presents
  /// (CGWindowList `.optionOnScreenOnly`). AppKit window properties are app-side bookkeeping
  /// and can report a healthy state for a window the compositor never presents on the active
  /// space — the invisible-session failure this watchdog exists for. Returns nil when the
  /// query itself fails; callers must treat that as "unknown", never as an anomaly.
  private func windowServerOnScreenWindowNumbers() -> Set<Int>? {
    guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID)
      as? [[String: Any]] else { return nil }
    return Set(list.compactMap { ($0[kCGWindowNumber as String] as? NSNumber)?.intValue })
  }

  /// Menu extras may close after Snapzy's nonactivating selection panels are already visible.
  /// Check only the initially retained IDs for a short, bounded period, then stop as soon as
  /// they have all disappeared. This stays off the pointer/hover path and avoids double-rendering
  /// panels that remain alive (for example, application-defined status-item popovers).
  private func scheduleRetainedMenuBarPopoverVisibilityRefresh() {
    guard let captures = applicationConfiguration?.immediateMenuBarPopoverCaptures, !captures.isEmpty else {
      return
    }
    cancelRetainedPopoverVisibilityRefresh()
    let sessionID = selectionSessionID
    let targets = captures.map(\.target)
    var remainingVisibleWindowIDs = Set(targets.map(\.windowID))
    retainedPopoverVisibilityRefreshTask = Task { [weak self] in
      for attempt in 0 ..< 10 {
        guard let self, isPresenting, selectionSessionID == sessionID else { return }
        let sampledVisibleWindowIDs = await Task.detached(priority: .utility) {
          WindowSelectionQueryService.visibleWindowIDs(for: targets)
        }.value
        guard isPresenting, selectionSessionID == sessionID else { return }
        // Once a source has disappeared, keep its retained image visible for this session even
        // if a later WindowServer sample transiently reports that ID again.
        remainingVisibleWindowIDs.formIntersection(sampledVisibleWindowIDs)
        for (_, window) in windowPool {
          window.overlayView.setRetainedMenuBarPopoverWindowIDsStillOnScreen(remainingVisibleWindowIDs)
        }
        guard !remainingVisibleWindowIDs.isEmpty, attempt < 9 else { return }
        do {
          try await Task.sleep(for: .milliseconds(100))
        } catch {
          return
        }
      }
    }
  }

  private func resolvedKeyboardOwnerDisplayID() -> CGDirectDisplayID? {
    guard selectionMode == .screenshot else { return nil }

    if selectionBackdrops.count == 1 {
      return selectionBackdrops.keys.first
    }

    return ScreenUtility.activeDisplayID()
  }

  private func selectionEnabled(for displayID: CGDirectDisplayID) -> Bool {
    switch interactionMode {
    case .manualRegion:
      selectionBackdrops.isEmpty || selectionBackdrops[displayID] != nil || liveFallbackDisplayIDs.contains(displayID)
    case .applicationWindow:
      allowsApplicationWindowSelection
    case .fullDisplay:
      // Picking a whole display needs no backdrop, so every display stays selectable even
      // after the magnifier backdrop lands on the active one.
      true
    }
  }

  private func isSessionKeyEvent(_ event: NSEvent) -> Bool {
    event.keyCode == 53 || isApplicationToggleEvent(event) || isFullDisplayToggleEvent(event)
      || isRepeatAreaEvent(event)
  }

  private func handleSessionKeyEvent(_ event: NSEvent) -> Bool {
    if event.keyCode == 53 { // Escape key
      cancelSelection()
      return true
    }

    // Checked before repeat-area so the two can never both claim Return. They are disjoint
    // today anyway: repeat-area is screenshot-only, whole-display mode is recording-only.
    if isFullDisplayToggleEvent(event) {
      switchInteractionMode(with: .enter)
      return true
    }

    if isRepeatAreaEvent(event) {
      return completeWithLastAreaSelection()
    }

    guard isApplicationToggleEvent(event) else { return false }
    switchInteractionMode(with: .applicationToggle)
    return true
  }

  /// Return or keypad Enter toggles whole-display mode. Recording sessions only; the key is
  /// fixed (not remappable) and ignored with ⌘/⌥/⌃ held.
  private func isFullDisplayToggleEvent(_ event: NSEvent) -> Bool {
    guard selectionMode == .recording else { return false }
    guard event.keyCode == 36 || event.keyCode == 76 else { return false } // Return, keypad Enter
    return event.modifierFlags.intersection([.command, .option, .control]).isEmpty
  }

  /// Return key repeats the last area-screenshot selection instantly, reusing the
  /// normal completion pipeline. Gated on the per-session opt-in so OCR/cutout
  /// selections (same `.screenshot` mode) keep their default Return behavior.
  private func isRepeatAreaEvent(_ event: NSEvent) -> Bool {
    event.keyCode == 36 && allowsRepeatAreaCompletion // Return key
  }

  private func completeWithLastAreaSelection() -> Bool {
    guard manualSelectionStartPoint == nil,
          !windowPool.values.contains(where: \.overlayView.isManualSelectionInProgress),
          let rect = ScreenshotLastAreaStore.load() else {
      return false
    }
    let center = CGPoint(x: rect.midX, y: rect.midY)
    guard let sourceWindow = window(containing: center) ?? activeWindow else { return false }
    completeSelection(target: .rect(rect), from: sourceWindow)
    return true
  }

  private func isApplicationToggleEvent(_ event: NSEvent) -> Bool {
    guard allowsApplicationWindowSelection else { return false }
    switch selectionMode {
    case .screenshot, .scrollingCapture:
      return CaptureOverlayShortcutSettings.matchesApplicationCaptureShortcut(event)
    case .recording:
      return CaptureOverlayShortcutSettings.matchesRecordingApplicationCaptureShortcut(event)
    }
  }

  private func switchInteractionMode(with key: RecordingDisplaySelectionLogic.ModeKey) {
    let isDragging = manualSelectionStartPoint != nil
      || windowPool.values.contains(where: \.overlayView.isManualSelectionInProgress)
    guard let nextMode = RecordingDisplaySelectionLogic.nextMode(
      from: interactionMode,
      key: key,
      allowsApplicationWindow: allowsApplicationWindowSelection,
      isDragging: isDragging
    ) else {
      return
    }
    let modeName = switch nextMode {
    case .manualRegion: "manual"
    case .applicationWindow: "application"
    case .fullDisplay: "fullDisplay"
    }
    DiagnosticLogger.shared.log(
      .info,
      .capture,
      "Area selection interaction mode toggled",
      context: ["mode": modeName]
    )
    interactionMode = nextMode
    refreshPooledWindowsForInteractionModeChange()
  }

  private func refreshPooledWindowsForInteractionModeChange() {
    for (displayID, window) in windowPool {
      window.overlayView.setInteractionMode(interactionMode)
      window.overlayView.setSelectionEnabled(selectionEnabled(for: displayID))
      window.overlayView.resetSelection()
    }
    // `resetSelection()` cleared every overlay's highlight; recompute from scratch.
    fullDisplayHighlightedDisplayID = nil
    updateFullDisplayHighlight(at: NSEvent.mouseLocation)
    updateLivePassthroughDimVisibility()
  }

  /// Highlight exactly one display in `.fullDisplay` mode: the one under `screenPoint`.
  /// Clears every highlight in any other mode. Cheap when nothing changed, so the 60 Hz
  /// pointer-tracking tick can call it.
  private func updateFullDisplayHighlight(at screenPoint: CGPoint) {
    // Same edge rule as the click (`completeDisplaySelection`), so the highlighted display is
    // always the one a click selects.
    let targetDisplayID = interactionMode == .fullDisplay
      ? RecordingDisplaySelectionLogic.display(containing: screenPoint, screens: screenList())?.id
      : nil
    guard targetDisplayID != fullDisplayHighlightedDisplayID else { return }
    fullDisplayHighlightedDisplayID = targetDisplayID
    for (displayID, window) in windowPool {
      window.overlayView.setFullDisplayHighlighted(displayID == targetDisplayID)
    }
  }

  private func startWindowSelectionPreparationIfNeeded() {
    guard let applicationConfiguration else { return }
    let immediateSnapshot = windowSelectionSnapshot
    let sessionID = selectionSessionID
    windowSelectionTask = Task { [weak self] in
      let snapshot = await WindowSelectionQueryService.prepareSnapshot(
        prefetchedContentTask: applicationConfiguration.prefetchedContentTask,
        excludeOwnApplication: applicationConfiguration.excludeOwnApplication
      )
      await MainActor.run {
        guard let self, self.selectionSessionID == sessionID else { return }
        self.windowSelectionSnapshot = immediateSnapshot?.merging(snapshot) ?? snapshot
        for (_, window) in self.windowPool {
          window.overlayView.setWindowSelectionSnapshot(self.windowSelectionSnapshot)
        }
      }
    }
  }

  private func cancelWindowSelectionTask() {
    windowSelectionTask?.cancel()
    windowSelectionTask = nil
  }

  private func cancelRetainedPopoverVisibilityRefresh() {
    retainedPopoverVisibilityRefreshTask?.cancel()
    retainedPopoverVisibilityRefreshTask = nil
  }

  func applyBackdrop(_ backdrop: AreaSelectionBackdrop, for displayID: CGDirectDisplayID, animated: Bool = false) {
    let shouldDeferVisualBackdrop = manualSelectionStartPoint != nil
      && selectionBackdrops[displayID] == nil
    liveFallbackDisplayIDs.remove(displayID)
    selectionBackdrops[displayID] = backdrop
    // Adding the first backdrop flips `selectionBackdrops.isEmpty` false, which changes
    // `selectionEnabled(for:)` for EVERY display — including secondaries still awaiting their
    // own backdrop. Reconcile all pooled windows' cached selection-enabled flags so those
    // displays correctly report "disabled" and route the next click through the live-fallback
    // path instead of silently dropping the drag. Runs even if `displayID` has no pooled window.
    reconcileSelectionEnabledAcrossPooledWindows()
    guard let window = windowPool[displayID] else { return }
    if shouldDeferVisualBackdrop {
      // Avoid a visible freeze jump when a secondary display finishes snapshotting mid-drag.
      deferredBackdropDisplayIDs.insert(displayID)
    } else {
      deferredBackdropDisplayIDs.remove(displayID)
      // Animate only when caller opts in and no manual drag is active.
      window.overlayView.applyBackdrop(backdrop, animated: animated && manualSelectionStartPoint == nil)
    }
    window.overlayView.setSelectionEnabled(selectionEnabled(for: displayID))
    window.overlayView.activatePendingSelectionIfNeeded()
    window.overlayView.refreshCursor()
    renderManualSelectionIfNeeded()
  }

  func enableLiveFallbackSelection(for displayID: CGDirectDisplayID) {
    liveFallbackDisplayIDs.insert(displayID)
    guard let window = windowPool[displayID] else { return }
    window.overlayView.clearBackdrop()
    window.overlayView.setSelectionEnabled(selectionEnabled(for: displayID))
    window.overlayView.activatePendingSelectionIfNeeded()
    window.overlayView.refreshCursor()
    renderManualSelectionIfNeeded()
  }

  /// Sync every pooled window's cached `selectionEnabled` flag to the authoritative
  /// `selectionEnabled(for:)` value. The per-view flag is a duplicate of controller state, so it
  /// goes stale whenever a global change (e.g. the first `applyBackdrop` flipping
  /// `selectionBackdrops.isEmpty`) alters the gate for displays other than the one being mutated.
  /// Idempotent and cheap (a bool set per window); only called on rare state transitions, never
  /// per mouse event — so it does not affect the manual-drag latency/frame-rate budget. Windows
  /// mid-drag stay enabled because `selectionEnabled(for:)` honors `liveFallbackDisplayIDs`.
  private func reconcileSelectionEnabledAcrossPooledWindows() {
    for (displayID, window) in windowPool {
      window.overlayView.setSelectionEnabled(selectionEnabled(for: displayID))
    }
  }

  private func requestDisplayActivationIfNeeded(for window: AreaSelectionWindow) {
    guard interactionMode == .manualRegion else { return }
    guard selectionMode == .screenshot else { return }
    guard let displayID = window.displayID else { return }
    if enableLiveSelectionDuringManualDrag(for: displayID) {
      return
    }
    requestDisplayActivationIfNeeded(for: displayID)
  }

  private func requestDisplayActivationIfNeeded(for displayID: CGDirectDisplayID) {
    guard selectionBackdrops[displayID] == nil else { return }
    guard requestedDisplayActivationIDs.insert(displayID).inserted else { return }
    displayActivationHandler?(displayID)
  }

  private func handleSessionSpaceOrActivationChange() {
    guard isPresenting else { return }

    DiagnosticLogger.shared.log(
      .info,
      .capture,
      "Area selection session handling space or activation change",
      context: [
        "isPresenting": "\(isPresenting)",
        "isActive": "\(NSApp.isActive)",
        "keyboardOwnerDisplayID": keyboardOwnerDisplayID.map { "\($0)" } ?? "nil",
      ]
    )

    // Restore key focus to the keyboard owner window
    if let keyboardDisplay = keyboardOwnerDisplayID,
       let keyWindow = windowPool[keyboardDisplay] {
      if !keyWindow.isKeyWindow {
        keyWindow.makeKey()
        keyWindow.makeFirstResponder(keyWindow.overlayView)
      }
    }

    // Refresh and invalidate cursors for all windows in the pool, and ensure visibility
    for (_, window) in windowPool {
      window.orderFrontRegardless()
      window.invalidateCursorRects(for: window.overlayView)
      window.overlayView.refreshCursor()
      window.overlayView.needsDisplay = true
    }

    // Space switches are the prime suspect for a panel's lost all-spaces membership or
    // compositing (the overlay shows on one desktop Space but not another). Re-arm the
    // bounded watchdog so the seconds after each switch get the same WindowServer
    // ground-truth verification and membership re-assert heal as session start.
    scheduleSessionPresentationWatchdog()
  }

  private func recaptureBackdropsForLuma(reason: RecaptureReason = .appActivation) {
    guard isPresenting else { return }

    // For frozen sessions, we never recapture on simple app activations/switches
    // (including the initial activation of Snapzy itself) to avoid double-captures
    // and losing the focused window's state. We only recapture if the Space changes.
    if transitionRecaptureHandler != nil, reason == .appActivation {
      return
    }

    // Cancel any pending recapture to debounce rapid switches
    lumaRecapturingTask?.cancel()

    lumaRecapturingTask = Task { @MainActor in
      // Wait 300ms for space-sliding / window-order animation transitions to settle
      do {
        try await Task.sleep(nanoseconds: 300_000_000)
      } catch {
        return // Task cancelled
      }

      guard isPresenting else { return }

      // Frozen sessions re-freeze affected displays at full quality (updates both the
      // visible backdrop and the FrozenAreaCaptureSession crop source) via the handler.
      // Gate on the immutable handler — NOT selectionBackdrops visibility, which the
      // invisible luma recapture below would itself overwrite after the first transition.
      // Live / recording / backdrop-less sessions fall through to the cheap luma recapture.
      if let transitionRecaptureHandler {
        DiagnosticLogger.shared.log(
          .info,
          .capture,
          "Frozen session re-freezing displays after transition settle"
        )
        transitionRecaptureHandler()
        return
      }

      DiagnosticLogger.shared.log(
        .info,
        .capture,
        "Recapturing backdrops for live-mode luma calculations after transition settle",
        context: [
          "isPresenting": "\(isPresenting)",
          "isActive": "\(NSApp.isActive)",
        ]
      )

      for screen in NSScreen.screens {
        guard let displayID = screen.displayID else { continue }
        let captureRect = CGDisplayBounds(displayID)
        let backingScale = screen.backingScaleFactor
        let sessionID = self.selectionSessionID
        let excludedWindowIDs = CaptureChromeWindowRegistry.shared.screenshotExcludedWindowIDs()
        Task { [weak self] in
          let backdrop = await Task.detached { () -> AreaSelectionBackdrop? in
            guard let cgImage = WindowListDisplaySnapshot.captureOnScreenWindows(
              bounds: captureRect,
              imageOption: .nominalResolution,
              excluding: excludedWindowIDs
            ) else { return nil }
            return AreaSelectionBackdrop(
              displayID: displayID,
              image: cgImage,
              scaleFactor: backingScale,
              isVisible: false,
              pixelCache: AreaSelectionBackdropPixelCache.build(from: cgImage)
            )
          }.value

          guard let self, selectionSessionID == sessionID else { return }
          if let backdrop {
            applyBackdrop(backdrop, for: displayID, animated: true)
          }
        }
      }
    }
  }

  private func completeSelection(target: AreaSelectionTarget, from window: AreaSelectionWindow) {
    QuickAccessManager.shared.resumeAfterCapture()
    let rect = target.rect
    let intersectingDisplayIDs = displayIDsIntersecting(rect)
    // A display target names its display outright. Resolving it by overlap could pick a
    // neighbor, because a display frame touches its neighbors' shared edges.
    let displayID: CGDirectDisplayID? = switch target {
    case .display(let displayID, _):
      displayID
    case .window(let windowTarget):
      windowTarget.displayID
    case .rect:
      primaryDisplayID(for: rect, fallback: window.displayID)
    }
    let targetKind = switch target {
    case .rect: "region"
    case .window: "window"
    case .display: "display"
    }
    DiagnosticLogger.shared.log(
      .info,
      .capture,
      "Area selection completed",
      context: [
        "mode": "\(selectionMode)",
        "displayID": displayID.map { "\($0)" } ?? "unknown",
        "target": targetKind,
      ]
    )
    removeManualSelectionMonitor()
    removeEscapeMonitors()
    cancelWindowSelectionTask()
    resetPooledWindows()
    if dismissesAfterSelection {
      hidePooledWindows()
    }
    // Snapshot and clear the callbacks BEFORE invoking them: a completion may synchronously
    // call back into the controller (live area mode calls `cancelSelection()` to dismiss after
    // its mouse-up snapshots) — without this, that re-entrant call would fire the same
    // completion a second time with nil.
    let completion = completion
    let completionWithMode = completionWithMode
    let completionWithResult = completionWithResult
    self.completion = nil
    self.completionWithMode = nil
    self.completionWithResult = nil
    completion?(rect)
    completionWithMode?(rect, selectionMode)
    if let displayID {
      let displayIDs: Set<CGDirectDisplayID> = switch target {
      case .window, .display:
        [displayID]
      case .rect:
        intersectingDisplayIDs
      }
      completionWithResult?(
        AreaSelectionResult(
          target: target,
          displayID: displayID,
          mode: selectionMode,
          displayIDs: displayIDs.isEmpty ? [displayID] : displayIDs
        )
      )
    } else {
      completionWithResult?(nil)
    }

    resetCallbacks()
    dismissesAfterSelection = true
    forceCursorReset()
  }

  private func forceCursorReset() {
    NSCursor.arrow.set()

    // Discard cursor rects for all pooled windows before deactivating them
    for (_, window) in windowPool {
      window.discardCursorRects()
      window.invalidateCursorRects(for: window.overlayView)
    }

    // Post a synthetic mouse-moved event to force macOS to re-evaluate the cursor rects.
    // Run after a tiny delay so the window orderOut and activation transitions have fully completed.
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
      NSCursor.arrow.set()
      let mouseLocation = NSEvent.mouseLocation
      if let syntheticEvent = NSEvent.mouseEvent(
        with: .mouseMoved,
        location: mouseLocation,
        modifierFlags: [],
        timestamp: ProcessInfo.processInfo.systemUptime,
        windowNumber: 0,
        context: nil,
        eventNumber: 0,
        clickCount: 0,
        pressure: 0
      ) {
        NSApp.postEvent(syntheticEvent, atStart: false)
      }
    }
  }

  /// Cancel the current selection
  func cancelSelection() {
    QuickAccessManager.shared.resumeAfterCapture()
    DiagnosticLogger.shared.log(.info, .capture, "Area selection cancelled", context: ["mode": "\(selectionMode)"])
    clearManualSelectionTracking(render: false)
    removeEscapeMonitors()
    cancelWindowSelectionTask()
    deactivatePooledWindows()
    // Snapshot and clear before invoking — see `completeSelection` (re-entrancy safety).
    let completion = completion
    let completionWithMode = completionWithMode
    let completionWithResult = completionWithResult
    self.completion = nil
    self.completionWithMode = nil
    self.completionWithResult = nil
    completion?(nil)
    completionWithMode?(nil, selectionMode)
    completionWithResult?(nil)

    resetCallbacks()
    forceCursorReset()
  }

  /// Complete selection with the given rect
  func completeSelection(rect: CGRect, from window: AreaSelectionWindow) {
    completeSelection(target: .rect(rect), from: window)
  }

  func completeSelection(windowTarget: WindowCaptureTarget, from window: AreaSelectionWindow) {
    completeSelection(target: .window(windowTarget), from: window)
  }

  /// Complete with the whole display under `screenPoint` (a plain click, or a click in
  /// `.fullDisplay` mode). The point is where the button was released, which can be on a
  /// different display than the overlay that received the press. A point in a gap between
  /// displays falls back to the source overlay's display.
  private func screenList() -> [(id: CGDirectDisplayID, frame: CGRect)] {
    NSScreen.screens.compactMap { screen in
      screen.displayID.map { (id: $0, frame: screen.frame) }
    }
  }

  func completeDisplaySelection(at screenPoint: CGPoint, from window: AreaSelectionWindow) {
    let resolved = RecordingDisplaySelectionLogic.display(containing: screenPoint, screens: screenList())
      ?? window.displayID.map { (id: $0, frame: window.frame) }
    guard let resolved else {
      DiagnosticLogger.shared.log(
        .warning,
        .capture,
        "Display selection ignored: no display under the release point",
        context: ["screenPoint": "\(screenPoint)"]
      )
      return
    }
    completeSelection(target: .display(resolved.id, frame: resolved.frame), from: window)
  }

  private func removeEscapeMonitors() {
    if let monitor = localEscapeMonitor {
      NSEvent.removeMonitor(monitor)
      localEscapeMonitor = nil
    }
    if let monitor = globalEscapeMonitor {
      NSEvent.removeMonitor(monitor)
      globalEscapeMonitor = nil
    }
  }

  /// Start the pointer-tracking timer for non-activated live sessions so the crosshair follows the
  /// pointer across all displays before a selection begins. Idempotent — guarded on a nil timer.
  /// Added to `.common` run-loop modes so it keeps firing during window/event tracking. Once a
  /// manual selection starts, each tick re-asserts the crosshair through
  /// `reassertManualSelectionCursor()` instead — covering the stationary-hold gap between
  /// mouseDown and the first drag event that the drag monitors cannot reach.
  private func startPointerTrackingIfNeeded() {
    guard pointerTrackingTimer == nil else { return }
    let timer = Timer(timeInterval: 1.0 / 60.0, repeats: true) { [weak self] _ in
      MainActor.assumeIsolated {
        self?.handlePointerTrackingTick()
      }
    }
    RunLoop.main.add(timer, forMode: .common)
    pointerTrackingTimer = timer
  }

  /// Move key ownership to the overlay under the pointer when the pointer crosses onto a different
  /// display, so that overlay's cursor rects render the crosshair while the app stays inactive.
  private func handlePointerTrackingTick() {
    guard isPresenting else { return }
    // A manual drag owns the cursor, but the drag monitors only re-assert it on pointer
    // movement — and the WindowServer can reset the crosshair to the arrow right after
    // mouseDown (the activation handoff the click itself triggered, a backdrop recapture
    // blocking the run loop). With the button held and the pointer stationary, no drag event
    // ever fires, so the arrow would stick until the user moves. Re-assert on every tick for
    // the whole drag instead. Key ownership below must still not move mid-drag — the source
    // window owns the gesture — so the early return stays.
    if manualSelectionStartPoint != nil {
      reassertManualSelectionCursor()
      return
    }
    let location = NSEvent.mouseLocation
    updateFullDisplayHighlight(at: location)
    guard let window = window(containing: location),
          let displayID = window.displayID else { return }
    // Already the key/keyboard owner — nothing to do (also the single-display fast path).
    guard displayID != keyboardOwnerDisplayID else { return }
    promotePointerDisplayToKeyOwner(window, displayID: displayID)
  }

  /// Transfer keyboard + key-window ownership to `window`'s display. Reusing the existing
  /// `receivesKeyboardInput`/`canBecomeKey` machinery keeps a single keyboard owner at a time and,
  /// critically, keeps Escape working: `areaSelectionWindow(_:didReceiveKeyEvent:)` gates key
  /// handling on `keyboardOwnerDisplayID`, so it must track the current key overlay.
  private func promotePointerDisplayToKeyOwner(_ window: AreaSelectionWindow, displayID: CGDirectDisplayID) {
    if let previousID = keyboardOwnerDisplayID, let previousWindow = windowPool[previousID] {
      previousWindow.setReceivesKeyboardInput(false)
      previousWindow.overlayView.hideSizeIndicator()
      previousWindow.overlayView.hideMagnifier()
    }
    keyboardOwnerDisplayID = displayID
    window.setReceivesKeyboardInput(true)
    window.makeKeyAndOrderFront(nil)
    window.makeFirstResponder(window.overlayView)

    // macOS WindowServer is notoriously stubborn about applying cursor rects for newly-key
    // windows of inactive applications if the mouse was already inside the window.
    // By explicitly removing and re-adding the tracking area here, AppKit generates
    // immediate mouseEntered and cursorUpdate events for the new key window.
    window.overlayView.updateTrackingAreas()

    // Invalidate cursor rects before the next event
    window.overlayView.refreshCursor()

    DiagnosticLogger.shared.log(
      .debug,
      .capture,
      "Pointer tracking promoted key overlay",
      context: ["displayID": "\(displayID)"]
    )
  }

  private func stopPointerTracking() {
    pointerTrackingTimer?.invalidate()
    pointerTrackingTimer = nil
  }

  private func installPendingClickMonitor() {
    removePendingClickMonitor()
    pendingClickGlobalMonitor = NSEvent.addGlobalMonitorForEvents(
      matching: [.leftMouseDragged, .leftMouseUp]
    ) { [weak self] event in
      let eventType = event.type
      let screenPoint = AreaSelectionPointerEndpoint.screenPoint(from: event)
      MainActor.assumeIsolated {
        self?.forwardUndeliveredPendingClickEvent(eventType, at: screenPoint)
      }
    }
  }

  private func removePendingClickMonitor() {
    if let monitor = pendingClickGlobalMonitor {
      NSEvent.removeMonitor(monitor)
      pendingClickGlobalMonitor = nil
    }
  }

  private func forwardUndeliveredPendingClickEvent(_ eventType: NSEvent.EventType, at screenPoint: CGPoint) {
    // A committed drag belongs to the manual-selection monitors.
    guard isPresenting, manualSelectionStartPoint == nil,
          let source = windowPool.values.first(where: \.overlayView.hasPendingClick) else { return }
    switch eventType {
    case .leftMouseDragged:
      source.overlayView.handleUndeliveredMouseDragged(atScreenPoint: screenPoint)
    case .leftMouseUp:
      source.overlayView.handleUndeliveredMouseUp(atScreenPoint: screenPoint)
    default:
      break
    }
  }

  // MARK: - Live Passthrough Input

  /// Live (backdrop-less) screenshot sessions can run tap-driven with input consumed by
  /// the session event tap, which consumes every mouse event — freezing interaction with the
  /// apps beneath so already-visible hover UI (tooltips, hover cards) is never dismissed and
  /// can be captured. Frozen and
  /// recording sessions keep window-event input, and the `screenshotLivePassthrough`
  /// preference (default on) forces the legacy path when the user opts out.
  private func shouldUseLivePassthroughInput(
    mode: SelectionMode,
    backdrops: [CGDirectDisplayID: AreaSelectionBackdrop]
  ) -> Bool {
    let passthroughEnabled = UserDefaults.standard
      .object(forKey: PreferencesKeys.screenshotLivePassthrough) as? Bool ?? true
    return mode == .screenshot && backdrops.isEmpty && passthroughEnabled
  }

  /// The system Accessibility prompt is shown at most once per app run, so users who
  /// decline are never nagged on every capture — the session simply falls back.
  private static var hasPromptedLivePassthroughAccessibility = false

  /// Start the capture event tap for a live session. Without Accessibility trust (or if tap
  /// creation fails) the session falls back to legacy window-event input — nothing regresses.
  private func startLivePassthroughInputIfNeeded() {
    guard shouldUseLivePassthroughInput(mode: selectionMode, backdrops: selectionBackdrops) else { return }
    guard livePassthroughEventTap.isAvailable else {
      if !Self.hasPromptedLivePassthroughAccessibility {
        Self.hasPromptedLivePassthroughAccessibility = true
        livePassthroughEventTap.ensureAccessibilityPermission()
      }
      DiagnosticLogger.shared.log(
        .warning,
        .capture,
        "Live passthrough input unavailable (accessibility not granted); using window-event input"
      )
      return
    }
    livePassthroughEventTap.delegate = self
    guard livePassthroughEventTap.start() else { return }
    isLivePassthroughInputActive = true
    isLivePassthroughKeyboardActive = !IsSecureEventInputEnabled()
    hasRevealedLivePassthroughDim = false
    lastLivePassthroughPointerLocation = nil
    // Hide the system cursor for the session so only the drawn crosshair proxy shows
    // (see `updateCursorProxy`). `CGDisplayHideCursor` only applies to the foreground
    // app, and this agent must never activate mid-capture — so first grant this
    // background process cursor control via `SetsCursorInBackground` (idempotent, once
    // per run); the hides below then take effect. If that grant is unavailable the hide
    // silently no-ops and we fall back to the old arrow-visible baseline. `NSCursor.hide()`
    // cannot substitute: it carries the same foreground requirement and only applies over
    // our own windows, which hit-transparent panels never are. The per-display balance is
    // honored on teardown (`stopLivePassthroughInput`) so the cursor can never be left
    // hidden where a hide took effect. (The arrow may momentarily reappear over the Dock —
    // see `BackgroundCursorControl`.)
    backgroundCursorControl.enableOnce()
    livePassthroughCursorHider.hide(displayIDs: Set(NSScreen.screens.compactMap(\.displayID)))
    DiagnosticLogger.shared.log(.info, .capture, "Live passthrough input active")
  }

  /// Stop the event tap and restore the cursor (where the hide took effect). Called
  /// from the single teardown funnel (`resetCallbacks`), which every exit path
  /// (commit, cancel, Esc, right-click, session replacement) runs through. Idempotent.
  private func stopLivePassthroughInput() {
    guard isLivePassthroughInputActive else { return }
    livePassthroughEventTap.stop()
    // Before revealing the real cursor, put it where the pointer actually is. While the
    // consuming tap ran, the WindowServer's tracked cursor position went stale, so
    // `CGDisplayShowCursor` alone reveals the arrow at the pre-session spot — a visible
    // "jump". `restore(to:)` warps to the last location the tap observed with the
    // post-warp hardware-event suppression window neutralized, so the cursor neither
    // freezes nor jumps as the user keeps moving. Skipped when the pointer never moved
    // this session (nothing to correct).
    if let location = lastLivePassthroughPointerLocation {
      livePassthroughCursorRestorer.restore(to: location)
    }
    isLivePassthroughInputActive = false
    isLivePassthroughKeyboardActive = false
    livePassthroughConsumedKeyCodes.removeAll()
    hasRevealedLivePassthroughDim = false
    pendingLivePassthroughHoverPoint = nil
    lastProcessedLivePassthroughHoverPoint = nil
    lastProcessedLivePassthroughDisplayID = nil
    lastLivePassthroughPointerLocation = nil
    livePassthroughCursorHider.showAll()
  }

  /// Show the dim layer on the first consumed drag and keep it for the remainder of the
  /// session. With the selection-area-overlay preference on the dim is already visible from
  /// session start, so this only matters for the preference-off case (where the dim layer is
  /// colorless and revealing it is a visual no-op).
  private func revealLivePassthroughDimIfNeeded() {
    guard isLivePassthroughInputActive, !hasRevealedLivePassthroughDim else { return }
    hasRevealedLivePassthroughDim = true
    updateLivePassthroughDimVisibility()
  }

  private var livePassthroughShowsDim: Bool {
    LivePassthroughInputLogic.showsDim(
      interactionMode: interactionMode,
      hasRevealedDim: hasRevealedLivePassthroughDim,
      isDragging: manualSelectionStartPoint != nil,
      showsDimFromStart: UserDefaults.standard
        .object(forKey: PreferencesKeys.screenshotShowSelectionAreaOverlay) as? Bool ?? true
    )
  }

  private func updateLivePassthroughDimVisibility() {
    guard isLivePassthroughInputActive else { return }
    let showDim = livePassthroughShowsDim
    for (_, window) in windowPool {
      window.overlayView.setLivePassthroughDimHidden(!showDim)
    }
  }

  /// Route an observed-then-consumed hover position into the overlay under the pointer.
  /// Coalesced twice: only the latest point is kept, and updates are gated to the
  /// display's refresh rate — rendering hover UI faster than the screen can show is
  /// pure main-thread waste when a high-frequency mouse floods the tap (a 1kHz mouse
  /// would otherwise schedule ~1000 updates/sec). Between ticks the leading edge runs
  /// immediately, so a slowly-moving pointer sees no added latency.
  private func handleLivePassthroughHover(at screenPoint: CGPoint) {
    guard isPresenting, isLivePassthroughInputActive else { return }
    pendingLivePassthroughHoverPoint = screenPoint
    guard !isLivePassthroughHoverUpdateScheduled else { return }

    let now = ProcessInfo.processInfo.systemUptime
    let interval = Self.livePassthroughHoverMinInterval
    let elapsed = now - lastLivePassthroughHoverProcessTime
    guard elapsed < interval else {
      flushLivePassthroughHover()
      return
    }

    isLivePassthroughHoverUpdateScheduled = true
    DispatchQueue.main.asyncAfter(deadline: .now() + (interval - elapsed)) { [weak self] in
      MainActor.assumeIsolated {
        guard let self else { return }
        self.isLivePassthroughHoverUpdateScheduled = false
        self.flushLivePassthroughHover()
      }
    }
  }

  private func flushLivePassthroughHover() {
    guard let point = pendingLivePassthroughHoverPoint else { return }
    pendingLivePassthroughHoverPoint = nil
    lastLivePassthroughHoverProcessTime = ProcessInfo.processInfo.systemUptime
    processLivePassthroughHover(at: point)
  }

  /// Minimum spacing between hover UI updates. Follows the fastest display's refresh
  /// rate so pointer-following chrome (crosshair proxy, size indicator, magnifier) can
  /// land on every frame the screen can actually show — capping below the display rate
  /// reads as a trailing crosshair on high-refresh screens, where the hidden system
  /// cursor is replaced by this drawn proxy. A mouse reporting faster than the display
  /// is still coalesced down to one update per frame. Only passive hover UI is gated;
  /// the selection rect during a drag renders per event.
  private static var livePassthroughHoverMinInterval: TimeInterval {
    AreaSelectionDisplayFrameInterval.current
  }

  /// Minimum spacing between overlay-event-driven inactive session recoveries. The
  /// session observers react to real space/activation changes instantly; this is only
  /// a low-rate safety net for state changes that produce no notification, so 2Hz is
  /// plenty — the previous per-pointer-tick behavior (60-120Hz) cost multiple ms of
  /// main-thread time per mouse event (see `areaSelectionWindowDidRequestDisplayActivation`).
  private static let eventDrivenSessionRecoveryMinInterval: TimeInterval = 0.5

  private func processLivePassthroughHover(at screenPoint: CGPoint) {
    guard isPresenting, isLivePassthroughInputActive else { return }
    let pointerWindow = window(containing: screenPoint)
    let pointerDisplayID = pointerWindow?.displayID
    let displayChanged = pointerDisplayID != lastProcessedLivePassthroughDisplayID
    guard LivePassthroughInputLogic.shouldProcessHover(
      newPoint: screenPoint,
      lastProcessedPoint: lastProcessedLivePassthroughHoverPoint,
      containingDisplayChanged: displayChanged
    ) else { return }
    lastProcessedLivePassthroughHoverPoint = screenPoint
    lastProcessedLivePassthroughDisplayID = pointerDisplayID
    let signpost = PerfSignpost.CapturePassthrough.beginInterval("hoverUpdate")
    defer { PerfSignpost.CapturePassthrough.endInterval(signpost) }
    // Displays the pointer is not on get the old tracking-area `mouseExited` cleanup.
    for (_, pooledWindow) in windowPool {
      if pooledWindow == pointerWindow {
        pooledWindow.overlayView.handleLivePassthroughMouseMoved(atScreenPoint: screenPoint)
      } else {
        pooledWindow.overlayView.hideSizeIndicator()
        pooledWindow.overlayView.hideMagnifier()
        pooledWindow.overlayView.hideCursorProxy()
      }
    }
  }

  /// Route a consumed button event into the existing selection state machine.
  private func handleLivePassthroughButton(_ kind: CaptureButtonEvent, at screenPoint: CGPoint) {
    guard isPresenting, isLivePassthroughInputActive else { return }
    switch kind {
    case .leftMouseDown:
      guard let window = window(containing: screenPoint) else {
        // The tap already consumed this click — with no pooled window under the point it
        // vanishes instead of reaching the app beneath. Should not happen (every screen
        // gets a panel at session start); log it so field reports can be diagnosed.
        DiagnosticLogger.shared.log(
          .warning,
          .capture,
          "Live passthrough consumed leftMouseDown with no pooled window under the point",
          context: ["screenPoint": "\(screenPoint)"]
        )
        return
      }
      window.overlayView.handleLivePassthroughMouseDown(atScreenPoint: screenPoint)
    case .leftMouseDragged:
      revealLivePassthroughDimIfNeeded()
      switch interactionMode {
      case .manualRegion:
        if manualSelectionStartPoint != nil {
          // Already a committed drag — same path the global drag monitors use: global
          // coordinates, works across displays.
          updateManualSelection(to: screenPoint)
        } else {
          // No drag committed yet: with window/element auto-detection on, `mouseDown` may
          // have parked this as a pending click (`pendingWindowDetectionStartPoint`) instead
          // of starting a selection, so `manualSelectionStartPoint` is still nil and
          // `updateManualSelection` would silently no-op. Route to the source overlay, which
          // tracks that pending state and promotes it to a real drag once the pointer clears
          // the click/drag threshold.
          window(containing: screenPoint)?.overlayView.handleLivePassthroughMouseDragged(atScreenPoint: screenPoint)
        }
      case .applicationWindow, .fullDisplay:
        window(containing: screenPoint)?.overlayView.handleLivePassthroughMouseDragged(atScreenPoint: screenPoint)
      }
    case .leftMouseUp:
      switch interactionMode {
      case .manualRegion:
        if manualSelectionStartPoint != nil {
          endManualSelection(at: screenPoint, source: "eventTap")
        } else {
          // Mirrors the `leftMouseDragged` case above: no drag ever committed, so resolve the
          // release as a click on whatever the source overlay was hovering (a window, or with
          // element detection on, a finer AX element) instead of letting `endManualSelection`
          // no-op the release into nothing.
          window(containing: screenPoint)?.overlayView.handleLivePassthroughMouseUp(atScreenPoint: screenPoint)
        }
      case .applicationWindow, .fullDisplay:
        window(containing: screenPoint)?.overlayView.handleLivePassthroughMouseUp(atScreenPoint: screenPoint)
      }
    case .rightMouseDown:
      cancelSelection()
    case .rightMouseUp, .rightMouseDragged:
      break
    }
  }

  #if DEBUG
    /// Test-only mirror of `eventTapDidReceiveButton`, for exercising `handleLivePassthroughButton`'s
    /// dispatch without a real (Accessibility-gated) event tap running — forces
    /// `isLivePassthroughInputActive` on for the call.
    func testHandleLivePassthroughButton(_ kind: CaptureButtonEvent, at screenPoint: CGPoint) {
      isLivePassthroughInputActive = true
      handleLivePassthroughButton(kind, at: screenPoint)
    }

    /// Test-only mirror of `eventTapShouldConsumeKeyEvent` — forces passthrough input and
    /// tap-delivered keyboard on for the call.
    func testHandleLivePassthroughKey(_ event: CGEvent) -> Bool {
      isLivePassthroughInputActive = true
      isLivePassthroughKeyboardActive = true
      return handleLivePassthroughKey(event)
    }
  #endif

  /// Route a key from the tap; returns whether to consume it. While the overlay is key
  /// (Secure Event Input fallback) it handles its own keys and the tap only adds Esc.
  /// Otherwise every key the session uses — Esc, Space-drag move, the application-mode
  /// toggle, Return repeat-area, the magnifier's `C` copy — is handled as the key overlay
  /// would, and every other key is swallowed too so it cannot dismiss hover UI or fire
  /// shortcuts in the app beneath. Unhandled ⌘ chords pass through so system shortcuts
  /// keep working. A keyUp is consumed only when its keyDown was: keys pressed before the
  /// session started — the capture hotkey itself — must release normally, because a
  /// swallowed hotkey keyUp leaves the WindowServer treating the hotkey as still held, and
  /// it then drops the next press of the same shortcut (every second press did nothing).
  private func handleLivePassthroughKey(_ cgEvent: CGEvent) -> Bool {
    guard isPresenting, isLivePassthroughInputActive,
          let event = NSEvent(cgEvent: cgEvent) else { return false }
    guard isLivePassthroughKeyboardActive else {
      guard event.type == .keyDown, event.keyCode == 53 else { return false }
      cancelSelection()
      return true
    }
    if event.type == .keyDown {
      livePassthroughConsumedKeyCodes.insert(event.keyCode)
    }
    if handleManualSelectionKeyEvent(event) {
      if event.type == .keyUp {
        livePassthroughConsumedKeyCodes.remove(event.keyCode)
      }
      return true
    }
    guard event.type == .keyDown else {
      return livePassthroughConsumedKeyCodes.remove(event.keyCode) != nil
    }
    let pointerWindow = lastLivePassthroughPointerLocation
      .flatMap { window(containing: appKitScreenPoint(fromQuartzGlobalPoint: $0)) }
      ?? window(containing: NSEvent.mouseLocation)
    if pointerWindow?.overlayView.copyMagnifierColorIfActive(for: event) == true {
      return true
    }
    if handleSessionKeyEvent(event) {
      return true
    }
    guard event.modifierFlags.contains(.command) else { return true }
    livePassthroughConsumedKeyCodes.remove(event.keyCode)
    return false
  }

  /// CGEvent locations arrive in global Quartz coordinates (top-left origin); the selection
  /// machinery works in AppKit global coordinates (bottom-left) — flip once at the boundary.
  private func appKitScreenPoint(fromQuartzGlobalPoint point: CGPoint) -> CGPoint {
    let mainScreenHeight = NSScreen.screens.first(where: { $0.displayID == CGMainDisplayID() })?.frame.height
      ?? CGDisplayBounds(CGMainDisplayID()).height
    return LivePassthroughInputLogic.appKitScreenPoint(
      fromQuartzGlobalPoint: point,
      mainScreenHeight: mainScreenHeight
    )
  }

  private func resetCallbacks() {
    isPresenting = false
    dismissesAfterSelection = true
    stopPointerTracking()
    removePendingClickMonitor()
    stopLivePassthroughInput()
    cancelSessionPresentationWatchdog()
    lumaRecapturingTask?.cancel()
    lumaRecapturingTask = nil
    cancelRetainedPopoverVisibilityRefresh()
    if let observer = sessionSpaceChangeObserver {
      NSWorkspace.shared.notificationCenter.removeObserver(observer)
      sessionSpaceChangeObserver = nil
    }
    if let observer = sessionAppActivationObserver {
      NotificationCenter.default.removeObserver(observer)
      sessionAppActivationObserver = nil
    }
    if let observer = sessionAppSwitchObserver {
      NSWorkspace.shared.notificationCenter.removeObserver(observer)
      sessionAppSwitchObserver = nil
    }
    completion = nil
    completionWithMode = nil
    completionWithResult = nil
    selectionBackdrops.removeAll()
    liveFallbackDisplayIDs.removeAll()
    manualSelectionDisplayActivationSettled = false
    requestedDisplayActivationIDs.removeAll()
    deferredBackdropDisplayIDs.removeAll()
    applicationConfiguration = nil
    displayActivationHandler = nil
    transitionRecaptureHandler = nil
    allowsApplicationWindowSelection = false
    interactionMode = .manualRegion
    windowSelectionSnapshot = nil
    keyboardOwnerDisplayID = nil
    lastEventDrivenSessionRecoveryTime = 0
  }

  private func beginManualSelection(at screenPoint: CGPoint, from window: AreaSelectionWindow) {
    guard interactionMode == .manualRegion else { return }
    guard let displayID = window.displayID, selectionEnabled(for: displayID) else {
      requestDisplayActivationIfNeeded(for: window)
      return
    }

    manualSelectionStartPoint = screenPoint
    manualSelectionCurrentPoint = screenPoint
    edgeDrag = AreaEdgeSnapper.Drag(enabled: AreaEdgeSnapper.isEnabled())
    manualSelectionSourceWindow = window
    activeWindow = window
    manualSelectionMoveAnchors = nil
    manualSelectionDisplayActivationSettled = false
    installManualSelectionMonitorIfNeeded()
    requestDisplayActivationForManualSelection()
    renderManualSelectionIfNeeded()
  }

  private func updateManualSelection(to screenPoint: CGPoint) {
    guard manualSelectionStartPoint != nil else { return }
    guard applyManualSelectionPointerSample(screenPoint) else { return }

    // Model stays per-event (newest pointer sample wins, so releases/geometry are exact),
    // but the full-overlay render is coalesced to one pass per display frame. A drag event
    // can arrive from up to three sources (event tap + local monitor + global monitor),
    // each committing a CATransaction that synchronously waits on WindowServer — a
    // per-event cadence starves the main thread and reads as a trailing crosshair.
    requestDisplayActivationForManualSelection()
    renderManualSelectionCoalesced()
    reassertManualSelectionCursor()
  }

  /// Per-frame ceiling for manual-selection renders during a drag. Matches the hover
  /// gate's policy: the display cannot show more than one overlay update per frame.
  private static var manualSelectionRenderMinInterval: TimeInterval {
    AreaSelectionDisplayFrameInterval.current
  }

  private var lastManualSelectionRenderUptime: TimeInterval = 0
  private var manualSelectionRenderFlushScheduled = false

  private func renderManualSelectionCoalesced() {
    let now = ProcessInfo.processInfo.systemUptime
    if now - lastManualSelectionRenderUptime >= Self.manualSelectionRenderMinInterval {
      lastManualSelectionRenderUptime = now
      renderManualSelectionIfNeeded()
      return
    }
    guard !manualSelectionRenderFlushScheduled else { return }
    manualSelectionRenderFlushScheduled = true
    let delay = max(0, Self.manualSelectionRenderMinInterval - (now - lastManualSelectionRenderUptime))
    DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
      guard let self else { return }
      self.manualSelectionRenderFlushScheduled = false
      // The drag may have ended (or been aborted) while the flush was queued — a stale
      // pass would redraw a selection that no longer exists.
      guard self.manualSelectionStartPoint != nil else { return }
      self.lastManualSelectionRenderUptime = ProcessInfo.processInfo.systemUptime
      self.renderManualSelectionIfNeeded()
    }
  }

  @discardableResult
  private func applyManualSelectionPointerSample(_ screenPoint: CGPoint) -> Bool {
    if let anchors = manualSelectionMoveAnchors {
      let moved = AreaSelectionMoveLogic.movedSelection(pointer: screenPoint, anchors: anchors)
      guard moved.start != manualSelectionStartPoint || moved.current != manualSelectionCurrentPoint else {
        return false
      }
      manualSelectionStartPoint = moved.start
      manualSelectionCurrentPoint = moved.current
    } else {
      guard screenPoint != manualSelectionCurrentPoint else { return false }
      manualSelectionCurrentPoint = screenPoint
    }
    return true
  }

  /// Keep the crosshair asserted during a drag. The drag is driven by `NSEvent` monitors (not the
  /// overlay view's own `mouseDragged`, which the local monitor consumes), so re-assert here — the
  /// single convergence point for the local/global drag monitors and the pointer-tracking tick,
  /// which covers stationary holds between mouseDown and the first drag event. `NSCursor.set()` is
  /// process-global, so asserting via the source window's overlay view covers cross-display drags.
  private func reassertManualSelectionCursor() {
    guard manualSelectionStartPoint != nil else { return }
    (manualSelectionSourceWindow ?? activeWindow)?.overlayView.reassertCursorDuringDrag()
  }

  private func handleManualSelectionKeyEvent(_ event: NSEvent) -> Bool {
    if event.type == .flagsChanged {
      if edgeDrag.enabled, manualSelectionStartPoint != nil { renderManualSelectionIfNeeded() }
      return false
    }
    guard event.keyCode == 49 else { return false }
    guard let start = manualSelectionStartPoint, let current = manualSelectionCurrentPoint else { return false }
    switch event.type {
    case .keyDown:
      guard !isMovingManualSelection else { break }
      let selection = displayedManualSelection
      edgeDrag.beginMove(selection: selection, pointer: current)
      manualSelectionMoveAnchors = AreaSelectionMoveAnchors(originStart: start, anchor: current)
    case .keyUp:
      if isMovingManualSelection { edgeDrag.endMove(at: current) }
      manualSelectionMoveAnchors = nil
    default:
      return false
    }
    return true
  }

  /// `eventTimestamp` is only logged: it lets a field log show how far the release trailed
  /// the last drag sample. The release point always wins, since a release is the last sample of
  /// the gesture and carries its own location.
  private func endManualSelection(
    at screenPoint: CGPoint,
    eventTimestamp: TimeInterval? = nil,
    source: String
  ) {
    guard manualSelectionStartPoint != nil else { return }
    let lastDragPoint = manualSelectionCurrentPoint
    applyManualSelectionPointerSample(screenPoint)
    let selection = displayedManualSelection
    DiagnosticLogger.shared.log(
      .debug,
      .capture,
      "Manual selection release",
      context: [
        "source": source,
        "eventTimestamp": eventTimestamp.map { String(format: "%.4f", $0) } ?? "n/a",
        "handledAt": String(format: "%.4f", CACurrentMediaTime()),
        "releasePoint": "\(screenPoint)",
        "lastDragPoint": lastDragPoint.map { "\($0)" } ?? "nil",
        "committedEndpoint": selection.map { "\($0.end)" } ?? "nil",
      ]
    )
    removeManualSelectionMonitor()

    guard let rect = selection?.rect, rect.width > 5, rect.height > 5 else {
      clearManualSelectionTracking(render: true)
      restoreLivePassthroughHoverAfterAbortedSelection(at: screenPoint)
      return
    }

    let sourceWindow = manualSelectionSourceWindow
      ?? activeWindow
      ?? window(containing: screenPoint)
      ?? window(containing: rect.origin)
    guard let sourceWindow else {
      clearManualSelectionTracking(render: true)
      return
    }

    manualSelectionStartPoint = nil
    manualSelectionCurrentPoint = nil
    manualSelectionSourceWindow = nil
    completeSelection(target: .rect(rect), from: sourceWindow)
  }

  /// Render and release use the same transform. Pointer samples and display
  /// activation remain raw, so duplicates from event monitors stay idempotent.
  private var displayedManualSelection: AreaEdgeSnapper.Selection? {
    guard let start = manualSelectionStartPoint, let end = manualSelectionCurrentPoint else { return nil }
    return edgeDrag.selection(from: start, to: end, bypass: NSEvent.modifierFlags.contains(.command)) { point in
      guard let window = self.windowPool.values.first(where: { $0.frame.contains(point) }), let id = window.displayID,
            let image = self.selectionBackdrops[id]?.image else { return point }
      return AreaEdgeSnapper.point(point, image: image, frame: window.frame)
    }
  }

  private var manualSelectionRect: CGRect? {
    guard let start = manualSelectionStartPoint,
          let current = manualSelectionCurrentPoint else {
      return nil
    }
    return CGRect(
      x: min(start.x, current.x),
      y: min(start.y, current.y),
      width: abs(current.x - start.x),
      height: abs(current.y - start.y)
    )
  }

  private func installManualSelectionMonitorIfNeeded() {
    guard manualSelectionLocalMonitor == nil else { return }
    if appActivationObserver == nil {
      appActivationObserver = NotificationCenter.default.addObserver(
        forName: NSApplication.didBecomeActiveNotification,
        object: nil,
        queue: .main
      ) { [weak self] _ in
        MainActor.assumeIsolated {
          self?.reassertManualSelectionCursor()
        }
      }
    }
    manualSelectionLocalMonitor = NSEvent.addLocalMonitorForEvents(
      matching: [.leftMouseDragged, .leftMouseUp]
    ) { [weak self] event in
      var consume = false
      MainActor.assumeIsolated {
        // Passthrough drag/up belong to the event tap.
        guard let self, !self.isLivePassthroughInputActive else { return }
        consume = true
        self.handleManualSelectionMonitorEvent(event, source: "localMonitor")
      }
      return consume ? nil : event
    }

    if manualSelectionKeyLocalMonitor == nil {
      manualSelectionKeyLocalMonitor = NSEvent.addLocalMonitorForEvents(
        matching: [.keyDown, .keyUp, .flagsChanged]
      ) { [weak self] event in
        var handled = false
        MainActor.assumeIsolated {
          handled = self?.handleManualSelectionKeyEvent(event) ?? false
        }
        return handled ? nil : event
      }
    }
    if manualSelectionKeyGlobalMonitor == nil {
      manualSelectionKeyGlobalMonitor = NSEvent.addGlobalMonitorForEvents(
        matching: [.keyDown, .keyUp, .flagsChanged]
      ) { [weak self] event in
        MainActor.assumeIsolated {
          _ = self?.handleManualSelectionKeyEvent(event)
        }
      }
    }

    // Global monitor receives drag/up even while Snapzy is inactive (the first ⌘⇧4 gesture on a
    // nonactivating overlay). The handlers are idempotent — `updateManualSelection` just records
    // the current point and `endManualSelection` early-returns once the selection is torn down —
    // so it is safe for both monitors to fire for the same event when the app is active.
    guard manualSelectionGlobalMonitor == nil else { return }
    manualSelectionGlobalMonitor = NSEvent.addGlobalMonitorForEvents(
      matching: [.leftMouseDragged, .leftMouseUp]
    ) { [weak self] event in
      MainActor.assumeIsolated {
        guard let self, !self.isLivePassthroughInputActive else { return }
        self.handleManualSelectionMonitorEvent(event, source: "globalMonitor")
      }
    }
  }

  /// Drag/up from an `NSEvent` monitor, applied at the event's own location.
  private func handleManualSelectionMonitorEvent(_ event: NSEvent, source: String) {
    let screenPoint = AreaSelectionPointerEndpoint.screenPoint(from: event)
    switch event.type {
    case .leftMouseDragged:
      updateManualSelection(to: screenPoint)
    case .leftMouseUp:
      endManualSelection(at: screenPoint, eventTimestamp: event.timestamp, source: source)
    default:
      break
    }
  }

  #if DEBUG
    /// Full-overlay manual-selection render passes since the counter was last reset.
    /// Read by the drag cadence benchmark.
    var testManualSelectionRenderPassCount = 0

    /// Test-only entry point for a drag/up the manual-selection monitors would receive.
    /// Unit tests cannot post real events to the monitors.
    func testHandleManualSelectionMonitorEvent(_ event: NSEvent) {
      handleManualSelectionMonitorEvent(event, source: "test")
    }
  #endif

  private func removeManualSelectionMonitor() {
    if let monitor = manualSelectionLocalMonitor {
      NSEvent.removeMonitor(monitor)
      manualSelectionLocalMonitor = nil
    }
    if let monitor = manualSelectionGlobalMonitor {
      NSEvent.removeMonitor(monitor)
      manualSelectionGlobalMonitor = nil
    }
    if let monitor = manualSelectionKeyLocalMonitor {
      NSEvent.removeMonitor(monitor)
      manualSelectionKeyLocalMonitor = nil
    }
    if let monitor = manualSelectionKeyGlobalMonitor {
      NSEvent.removeMonitor(monitor)
      manualSelectionKeyGlobalMonitor = nil
    }
    if let observer = appActivationObserver {
      NotificationCenter.default.removeObserver(observer)
      appActivationObserver = nil
    }
    manualSelectionMoveAnchors = nil
  }

  private func clearManualSelectionTracking(render: Bool) {
    removeManualSelectionMonitor()
    manualSelectionStartPoint = nil
    manualSelectionCurrentPoint = nil
    manualSelectionSourceWindow = nil
    if render {
      applyDeferredBackdropsIfPossible()
      for (_, window) in windowPool {
        window.overlayView.resetSelection()
      }
    }
  }

  /// A tap (mouseDown+Up with no drag) aborts the selection: the per-window
  /// `resetSelection()` above cleared the drawn crosshair and coordinate indicator.
  /// Re-run the hover pipeline at the tap point so both reappear exactly as after any
  /// hover move — cursor proxy on the pointer display only, indicators hidden on the
  /// other displays. The coalescing gate is reset first so the stationary tap point
  /// (already the last processed hover point) is not dropped as a sub-pixel move.
  /// No-op outside live-passthrough sessions, where window events keep hover alive.
  private func restoreLivePassthroughHoverAfterAbortedSelection(at screenPoint: CGPoint) {
    guard isPresenting, isLivePassthroughInputActive else { return }
    lastProcessedLivePassthroughHoverPoint = nil
    processLivePassthroughHover(at: screenPoint)
  }

  private func applyDeferredBackdropsIfPossible() {
    guard manualSelectionStartPoint == nil else { return }
    for displayID in deferredBackdropDisplayIDs {
      guard let backdrop = selectionBackdrops[displayID],
            let window = windowPool[displayID] else {
        continue
      }
      window.overlayView.applyBackdrop(backdrop)
      window.overlayView.setSelectionEnabled(selectionEnabled(for: displayID))
      window.overlayView.refreshCursor()
    }
    deferredBackdropDisplayIDs.removeAll()
  }

  private func renderManualSelectionIfNeeded() {
    #if DEBUG
      testManualSelectionRenderPassCount += 1
    #endif
    let selection = displayedManualSelection
    for (_, window) in windowPool {
      window.overlayView.renderManualSelection(
        screenRect: selection?.rect,
        currentScreenPoint: selection?.end
      )
    }
  }

  private func requestDisplayActivationForManualSelection() {
    guard selectionMode == .screenshot else { return }
    guard !manualSelectionDisplayActivationSettled else { return }
    let rect = manualSelectionRect
    let currentPoint = manualSelectionCurrentPoint
    var allDisplaysSettled = true
    for screen in NSScreen.screens {
      guard let displayID = screen.displayID else { continue }
      let shouldPrepare = currentPoint.map { screen.frame.contains($0) } == true
        || rect.map { screen.frame.intersects($0) } == true
      if shouldPrepare, !enableLiveSelectionDuringManualDrag(for: displayID) {
        requestDisplayActivationIfNeeded(for: displayID)
      }
      if selectionBackdrops[displayID] == nil, !liveFallbackDisplayIDs.contains(displayID) {
        allDisplaysSettled = false
      }
    }
    manualSelectionDisplayActivationSettled = allDisplaysSettled
  }

  @discardableResult
  private func enableLiveSelectionDuringManualDrag(for displayID: CGDirectDisplayID) -> Bool {
    guard manualSelectionStartPoint != nil else { return false }
    guard selectionBackdrops[displayID] == nil else { return false }
    guard liveFallbackDisplayIDs.insert(displayID).inserted else { return true }
    guard let window = windowPool[displayID] else { return true }
    window.overlayView.clearBackdrop()
    window.overlayView.setSelectionEnabled(selectionEnabled(for: displayID))
    window.overlayView.refreshCursor()
    return true
  }

  private func displayIDsIntersecting(_ rect: CGRect) -> Set<CGDirectDisplayID> {
    Set(
      NSScreen.screens.compactMap { screen in
        guard screen.frame.intersects(rect) else { return nil }
        return screen.displayID
      }
    )
  }

  private func primaryDisplayID(for rect: CGRect, fallback: CGDirectDisplayID?) -> CGDirectDisplayID? {
    let bestMatch = NSScreen.screens
      .compactMap { screen -> (displayID: CGDirectDisplayID, area: CGFloat)? in
        guard let displayID = screen.displayID else { return nil }
        let intersection = screen.frame.intersection(rect)
        guard !intersection.isEmpty else { return nil }
        return (displayID, intersection.width * intersection.height)
      }
      .max { $0.area < $1.area }

    return bestMatch?.displayID ?? fallback
  }

  private func window(containing screenPoint: CGPoint) -> AreaSelectionWindow? {
    for screen in NSScreen.screens {
      guard screen.frame.contains(screenPoint),
            let displayID = screen.displayID,
            let window = windowPool[displayID] else {
        continue
      }
      return window
    }
    return nil
  }

  deinit {
    if let observer = screenChangeObserver {
      NotificationCenter.default.removeObserver(observer)
    }
    for observer in spaceChurnObservers {
      NSWorkspace.shared.notificationCenter.removeObserver(observer)
    }
    if let observer = sessionSpaceChangeObserver {
      NSWorkspace.shared.notificationCenter.removeObserver(observer)
    }
    if let observer = sessionAppActivationObserver {
      NotificationCenter.default.removeObserver(observer)
    }
    if let observer = sessionAppSwitchObserver {
      NSWorkspace.shared.notificationCenter.removeObserver(observer)
    }
  }
}

// MARK: - AreaSelectionWindowDelegate

extension AreaSelectionController: AreaSelectionWindowDelegate {
  func areaSelectionWindow(_ window: AreaSelectionWindow, didSelectRect rect: CGRect) {
    completeSelection(rect: rect, from: window)
  }

  func areaSelectionWindow(_ window: AreaSelectionWindow, didSelectWindow target: WindowCaptureTarget) {
    completeSelection(windowTarget: target, from: window)
  }

  func areaSelectionWindow(_ window: AreaSelectionWindow, didSelectDisplayAt screenPoint: CGPoint) {
    completeDisplaySelection(at: screenPoint, from: window)
  }

  func areaSelectionWindowDidCancel(_: AreaSelectionWindow) {
    cancelSelection()
  }

  func areaSelectionWindowDidBecomeActive(_ window: AreaSelectionWindow) {
    activeWindow = window
  }

  func areaSelectionWindow(_ window: AreaSelectionWindow, didReceiveKeyEvent event: NSEvent) -> Bool {
    guard window.displayID == keyboardOwnerDisplayID else { return false }
    if window.overlayView.copyMagnifierColorIfActive(for: event) {
      return true
    }
    return handleSessionKeyEvent(event)
  }

  func areaSelectionWindowDidRequestDisplayActivation(_ window: AreaSelectionWindow) {
    // Overlay pointer events (hover AND drag, 60-120Hz) all land here, but the
    // recovery below only matters on real space/activation changes — which the
    // session observers already deliver immediately. While the app is inactive
    // (every live session), running it per pointer tick put a WindowServer
    // window-list query (watchdog re-arm), a per-window orderFront + cursor-rect
    // invalidation + refreshCursor + needsDisplay pass, a log write, and a
    // debounced-task cancel/create on EVERY mouse event — several ms of
    // main-thread work per tick, starving the crosshair/coordinate updates that
    // share that thread. Coalesce event-driven recoveries to a low-rate safety
    // net; observer-driven recoveries stay immediate.
    if !NSApp.isActive {
      let now = ProcessInfo.processInfo.systemUptime
      if now - lastEventDrivenSessionRecoveryTime >= Self.eventDrivenSessionRecoveryMinInterval {
        lastEventDrivenSessionRecoveryTime = now
        handleSessionSpaceOrActivationChange()
        recaptureBackdropsForLuma()
      }
    }
    requestDisplayActivationIfNeeded(for: window)
  }

  func areaSelectionWindowDidRequestImmediateManualSelection(_ window: AreaSelectionWindow) {
    guard interactionMode == .manualRegion else { return }
    guard let displayID = window.displayID else { return }
    // If the backdrop has already arrived (or live-fallback is already on) the click was
    // processed normally — no need to enable fallback. Otherwise switch to live capture so
    // the pending click can be activated without waiting for the lazy snapshot.
    guard selectionBackdrops[displayID] == nil,
          !liveFallbackDisplayIDs.contains(displayID) else {
      return
    }
    DiagnosticLogger.shared.log(
      .info,
      .capture,
      "Area selection live fallback enabled by user click",
      context: ["displayID": "\(displayID)"]
    )
    enableLiveFallbackSelection(for: displayID)
  }

  func areaSelectionWindow(_ window: AreaSelectionWindow, manualSelectionBeganAt screenPoint: CGPoint) {
    beginManualSelection(at: screenPoint, from: window)
  }

  func areaSelectionWindow(_: AreaSelectionWindow, manualSelectionChangedTo screenPoint: CGPoint) {
    updateManualSelection(to: screenPoint)
  }

  func areaSelectionWindow(_: AreaSelectionWindow, manualSelectionEndedAt screenPoint: CGPoint) {
    endManualSelection(at: screenPoint, source: "overlay")
  }
}

// MARK: - CaptureEventTapDelegate

extension AreaSelectionController: CaptureEventTapDelegate {
  /// The tap's run-loop source is installed on the main run loop, so these callbacks
  /// already fire on the main thread — `assumeIsolated` is safe and avoids per-event
  /// dispatch. `screenPoint` arrives in global Quartz coordinates and is flipped to
  /// AppKit coordinates once, here at the boundary.
  nonisolated func eventTapDidObserveMouseMoved(at screenPoint: CGPoint) {
    MainActor.assumeIsolated {
      lastLivePassthroughPointerLocation = screenPoint
      handleLivePassthroughHover(at: appKitScreenPoint(fromQuartzGlobalPoint: screenPoint))
    }
  }

  nonisolated func eventTapDidReceiveButton(_ kind: CaptureButtonEvent, at screenPoint: CGPoint) {
    MainActor.assumeIsolated {
      lastLivePassthroughPointerLocation = screenPoint
      handleLivePassthroughButton(kind, at: appKitScreenPoint(fromQuartzGlobalPoint: screenPoint))
    }
  }

  nonisolated func eventTapShouldConsumeKeyEvent(_ event: CGEvent) -> Bool {
    MainActor.assumeIsolated {
      handleLivePassthroughKey(event)
    }
  }

  /// The tap ended the session itself (main-thread stall or the session time limit) and is
  /// already disabled; cancel through the normal teardown funnel so cursor and state restore.
  nonisolated func eventTapDidStop(reason: CaptureEventTapStopReason) {
    MainActor.assumeIsolated {
      guard isPresenting, isLivePassthroughInputActive else { return }
      DiagnosticLogger.shared.log(
        .warning,
        .capture,
        "Live passthrough session cancelled by event tap",
        context: ["reason": "\(reason)"]
      )
      cancelSelection()
    }
  }

  nonisolated func eventTapDidReceiveScroll(deltaY: CGFloat, hasPreciseScrollingDeltas: Bool, isCommandDown: Bool) {
    MainActor.assumeIsolated {
      guard isPresenting, isLivePassthroughInputActive,
            let quartzPoint = lastLivePassthroughPointerLocation else { return }
      let screenPoint = appKitScreenPoint(fromQuartzGlobalPoint: quartzPoint)
      window(containing: screenPoint)?.overlayView.handleLivePassthroughScroll(
        deltaY: deltaY,
        hasPreciseScrollingDeltas: hasPreciseScrollingDeltas,
        isCommandDown: isCommandDown
      )
    }
  }
}

// MARK: - AreaSelectionWindowDelegate Protocol

protocol AreaSelectionWindowDelegate: AnyObject {
  func areaSelectionWindow(_ window: AreaSelectionWindow, didSelectRect rect: CGRect)
  func areaSelectionWindow(_ window: AreaSelectionWindow, didSelectWindow target: WindowCaptureTarget)
  /// Recording only: select the whole display under `screenPoint` (AppKit global coordinates).
  func areaSelectionWindow(_ window: AreaSelectionWindow, didSelectDisplayAt screenPoint: CGPoint)
  func areaSelectionWindowDidCancel(_ window: AreaSelectionWindow)
  func areaSelectionWindowDidBecomeActive(_ window: AreaSelectionWindow)
  func areaSelectionWindow(_ window: AreaSelectionWindow, didReceiveKeyEvent event: NSEvent) -> Bool
  func areaSelectionWindowDidRequestDisplayActivation(_ window: AreaSelectionWindow)
  /// User pressed inside the overlay before the per-display backdrop snapshot arrived. The
  /// controller should enable live-fallback selection for the window's display so the click
  /// is not dropped if the user releases before the snapshot completes.
  func areaSelectionWindowDidRequestImmediateManualSelection(_ window: AreaSelectionWindow)
  func areaSelectionWindow(_ window: AreaSelectionWindow, manualSelectionBeganAt screenPoint: CGPoint)
  func areaSelectionWindow(_ window: AreaSelectionWindow, manualSelectionChangedTo screenPoint: CGPoint)
  func areaSelectionWindow(_ window: AreaSelectionWindow, manualSelectionEndedAt screenPoint: CGPoint)
}

// MARK: - AreaSelectionWindow

/// Full-screen overlay panel for area selection
/// Uses NSPanel with .nonactivatingPanel to prevent background windows from deactivating/blurring
/// Supports pooled mode for instant activation
final class AreaSelectionWindow: NSPanel {
  weak var selectionDelegate: AreaSelectionWindowDelegate?

  let overlayView: AreaSelectionOverlayView
  private let targetScreen: NSScreen
  private var receivesKeyboardInput = false

  /// Initialize window for a screen
  /// - Parameters:
  ///   - screen: The screen this window covers
  ///   - pooled: If true, window starts hidden for pool pre-allocation
  init(screen: NSScreen, pooled: Bool = false) {
    targetScreen = screen
    overlayView = AreaSelectionOverlayView(frame: CGRect(origin: .zero, size: screen.frame.size))

    super.init(
      contentRect: screen.frame,
      styleMask: [.borderless, .nonactivatingPanel],
      backing: .buffered,
      defer: false
    )

    // Configure as non-activating panel to prevent background windows from blurring
    isFloatingPanel = true
    isOpaque = false
    backgroundColor = NSColor(white: 0, alpha: 0.005)
    CaptureChromeWindowRegistry.configure(self, role: .captureOverlay)
    level = .screenSaver
    ignoresMouseEvents = false
    acceptsMouseMovedEvents = true
    isReleasedWhenClosed = false
    hasShadow = false
    hidesOnDeactivate = false
    collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
    animationBehavior = .none // Disable window animations for instant appearance
    becomesKeyOnlyIfNeeded = true

    // Lock window movement and resizing
    isMovable = false
    isMovableByWindowBackground = false
    minSize = screen.frame.size
    maxSize = screen.frame.size

    // Set up content view
    contentView = overlayView
    overlayView.delegate = self
    overlayView.keyEventHandler = { [weak self] event in
      guard let self else { return false }
      return selectionDelegate?.areaSelectionWindow(self, didReceiveKeyEvent: event) ?? false
    }

    // Hide the panel from Accessibility so VoiceOver / assistive tech ignore
    // the overlay chrome (kept as hygiene for any future AX-aware capture work).
    setAccessibilityElement(false)
    setAccessibilityHidden(true)
    setAccessibilityRole(.unknown)

    if pooled {
      // Pooled windows start hidden
      orderOut(nil)
    } else {
      // Non-pooled windows show immediately without stealing focus
      orderFrontRegardless()
    }
  }

  @available(*, unavailable)
  required init?(coder _: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  func updateSelectionMode(_ mode: SelectionMode) {
    overlayView.selectionMode = mode
  }

  /// Switch between window-event input (default) and live-passthrough input.
  /// Passthrough makes the panel hit-transparent (clear background — fully transparent
  /// pixels are not hit-testable). This is REQUIRED for hover persistence: any hittable
  /// window under the pointer steals pointer ownership from the app beneath, which
  /// synthesizes tracking-exit and dismisses its visible hover UI. Interaction freeze
  /// comes from the event tap consuming every mouse event before delivery; if the tap
  /// is ever disabled by the system, events hit this panel whose handlers are inert in
  /// passthrough mode — the apps beneath never see them either way. The system cursor
  /// is hidden (`CGDisplayHideCursor`, unlocked from this background agent by
  /// `BackgroundCursorControl`) and the crosshair is rendered by the drawn proxy layer,
  /// never by cursor rects — cursor rects would require this panel to be hittable.
  func setLivePassthroughInputEnabled(_ enabled: Bool) {
    ignoresMouseEvents = enabled
    acceptsMouseMovedEvents = !enabled
    backgroundColor = enabled ? .clear : NSColor(white: 0, alpha: 0.005)
    overlayView.setLivePassthroughInputEnabled(enabled)
  }

  override func setFrame(_ frameRect: NSRect, display displayFlag: Bool) {
    minSize = frameRect.size
    maxSize = frameRect.size
    super.setFrame(frameRect, display: displayFlag)
  }

  func setReceivesKeyboardInput(_ receivesKeyboardInput: Bool) {
    self.receivesKeyboardInput = receivesKeyboardInput
  }

  func activateKeyboardInputIfNeeded() {
    guard receivesKeyboardInput else { return }
    makeKey()
    makeFirstResponder(overlayView)
  }

  var displayID: CGDirectDisplayID? {
    targetScreen.displayID
  }

  // Non-activating: prevent stealing focus from other apps
  override var canBecomeKey: Bool {
    receivesKeyboardInput
  }

  override var canBecomeMain: Bool {
    false
  }
}

// MARK: - AreaSelectionOverlayViewDelegate

extension AreaSelectionWindow: AreaSelectionOverlayViewDelegate {
  func overlayView(_: AreaSelectionOverlayView, didSelectRect rect: CGRect) {
    // Convert from view coordinates to screen coordinates
    let screenRect = convertToScreenCoordinates(rect)
    selectionDelegate?.areaSelectionWindow(self, didSelectRect: screenRect)
  }

  func overlayView(_: AreaSelectionOverlayView, didSelectWindow target: WindowCaptureTarget) {
    selectionDelegate?.areaSelectionWindow(self, didSelectWindow: target)
  }

  func overlayView(_: AreaSelectionOverlayView, didSelectDisplayAt point: CGPoint) {
    selectionDelegate?.areaSelectionWindow(self, didSelectDisplayAt: convertToScreenPoint(point))
  }

  func overlayViewDidCancel(_: AreaSelectionOverlayView) {
    selectionDelegate?.areaSelectionWindowDidCancel(self)
  }

  func overlayViewDidRequestDisplayActivation(_: AreaSelectionOverlayView) {
    selectionDelegate?.areaSelectionWindowDidRequestDisplayActivation(self)
  }

  func overlayViewDidRequestImmediateManualSelection(_: AreaSelectionOverlayView) {
    selectionDelegate?.areaSelectionWindowDidRequestImmediateManualSelection(self)
  }

  func overlayView(_: AreaSelectionOverlayView, manualSelectionBeganAt point: CGPoint) {
    selectionDelegate?.areaSelectionWindow(self, manualSelectionBeganAt: convertToScreenPoint(point))
  }

  func overlayView(_: AreaSelectionOverlayView, manualSelectionChangedTo point: CGPoint) {
    selectionDelegate?.areaSelectionWindow(self, manualSelectionChangedTo: convertToScreenPoint(point))
  }

  func overlayView(_: AreaSelectionOverlayView, manualSelectionEndedAt point: CGPoint) {
    selectionDelegate?.areaSelectionWindow(self, manualSelectionEndedAt: convertToScreenPoint(point))
  }

  private func convertToScreenCoordinates(_ rect: CGRect) -> CGRect {
    // The rect is in window coordinates (bottom-left origin)
    // Convert to global screen coordinates (also bottom-left origin)
    let windowFrame = frame

    return CGRect(
      x: windowFrame.origin.x + rect.origin.x,
      y: windowFrame.origin.y + rect.origin.y,
      width: rect.width,
      height: rect.height
    )
  }

  private func convertToScreenPoint(_ point: CGPoint) -> CGPoint {
    CGPoint(
      x: frame.origin.x + point.x,
      y: frame.origin.y + point.y
    )
  }
}

// MARK: - AreaSelectionOverlayViewDelegate Protocol

protocol AreaSelectionOverlayViewDelegate: AnyObject {
  func overlayView(_ view: AreaSelectionOverlayView, didSelectRect rect: CGRect)
  func overlayView(_ view: AreaSelectionOverlayView, didSelectWindow target: WindowCaptureTarget)
  /// Recording only: select the whole display under `point` (view coordinates; may lie outside
  /// the view's bounds when the button was released on another display).
  func overlayView(_ view: AreaSelectionOverlayView, didSelectDisplayAt point: CGPoint)
  func overlayViewDidCancel(_ view: AreaSelectionOverlayView)
  func overlayViewDidRequestDisplayActivation(_ view: AreaSelectionOverlayView)
  /// Signals that the user pressed inside the overlay before the per-display backdrop snapshot
  /// was ready. The controller should enable live-fallback selection for the overlay's display
  /// so the click is not silently dropped.
  func overlayViewDidRequestImmediateManualSelection(_ view: AreaSelectionOverlayView)
  func overlayView(_ view: AreaSelectionOverlayView, manualSelectionBeganAt point: CGPoint)
  func overlayView(_ view: AreaSelectionOverlayView, manualSelectionChangedTo point: CGPoint)
  func overlayView(_ view: AreaSelectionOverlayView, manualSelectionEndedAt point: CGPoint)
}

// MARK: - AreaSelectionOverlayView

/// The view that handles drawing and mouse interaction
/// Uses CALayer-based rendering for 60fps crosshair movement (Phase 2 optimization)
final class AreaSelectionOverlayView: NSView {
  weak var delegate: AreaSelectionOverlayViewDelegate?
  var keyEventHandler: ((NSEvent) -> Bool)?
  var selectionMode: SelectionMode = .screenshot {
    didSet {
      needsDisplay = true
      updateModeHint()
    }
  }

  private var interactionMode: AreaSelectionInteractionMode = .manualRegion
  private var allowsApplicationWindowSelection = false

  // MARK: - Selection State

  private var isSelecting = false
  /// True while a non-empty selection rect is on screen (drag in progress with visible area).
  /// The coordinate label stays visible until this flips true, then the dimensions label
  /// owns the size indicator layers — mirroring native macOS / CleanShot X behavior.
  private var hasVisibleSelectionRect = false
  private var hasManualSelectionContentOnScreen = false
  private var pendingSelectionStartPoint: CGPoint?
  /// "Show window under cursor automatically" preference (see `PreferencesCaptureSettingsView`):
  /// while on, hovering in manual-region mode previews whatever window is under the cursor —
  /// the ⇧A toggle to `.applicationWindow` mode is no longer needed to see it.
  private var autoDetectWindowUnderCursor = false
  /// "Also detect specific elements" preference — layered on top of the one above, only
  /// meaningful (and only exposed as enabled in Preferences) once that one is also on.
  private var autoDetectElementUnderCursor = false
  /// Set on mouseDown in manual-region mode when the gesture hasn't yet been classified as a
  /// click or a drag (fall through to manual region selection). Cleared by whichever happens.
  /// Screenshot sessions park only a press on a window hovered by auto-detection (a click
  /// selects that window). Recording sessions park every press: a click selects the hovered
  /// element or window when auto-detection is on, and otherwise the whole display.
  private var pendingWindowDetectionStartPoint: CGPoint?
  /// Whether this overlay's display is the one highlighted in `.fullDisplay` mode. Set by the
  /// controller (see `AreaSelectionController.updateFullDisplayHighlight`).
  private var isFullDisplayHighlighted = false
  private let windowDetectionDragThreshold: CGFloat = 4.0
  private var currentMousePosition: CGPoint = .zero
  private var windowSelectionSnapshot: WindowSelectionSnapshot?
  private var hoveredWindowCandidate: WindowSelectionCandidate?
  private var panelTask: Task<Void, Never>?
  private var visiblePanels: [CGRect] = []
  private var hoveredPanel: CGRect?
  private var pressedPanel: CGRect?
  /// The AX element under the cursor (`SmartElementQueryService`), in AppKit global screen
  /// coordinates — same space as `hoveredWindowCandidate.target.frame`. When present it takes
  /// priority over the whole-window highlight, since it's a finer-grained target (a button, a
  /// popup, an element inside a browser page, etc.) within whatever window is hovered. Arrives
  /// asynchronously via `smartElementCancellable` — see `updateWindowHover`.
  private var hoveredSmartElementRect: CGRect?
  private var smartElementCancellable: AnyCancellable?
  private var retainedMenuBarPopoverCaptures: [CGWindowID: ImmediateMenuBarPopoverCapture] = [:]
  private var retainedMenuBarPopoverWindowIDsStillOnScreen = Set<CGWindowID>()

  // MARK: - CALayer-based Rendering (Phase 2 Optimization)

  private var snapshotLayer: CALayer!
  private var retainedMenuBarPopoverLayers: [CGWindowID: CALayer] = [:]
  var dimLayer: CALayer!
  var insideSelectionOverlayLayer: CAShapeLayer!
  private var showSelectionAreaOverlay = true
  private var backdropPixelDataArray: [UInt8]?
  private var backdropWidth = 0
  private var backdropHeight = 0
  private var backdropScale: CGFloat = 1.0
  private var insideOverlayIsDark = true
  /// Throttles the "no luma pixel data" warning to once per selection (see `updateInsideOverlayAppearance`).
  private var didLogMissingLumaData = false

  // MARK: - Magnifying Glass Zoom (Pixel-level zoom)

  private let magnifier = AreaSelectionMagnifier()
  private var currentBackdropImage: CGImage?

  private lazy var reusableDimMaskLayer: CAShapeLayer = {
    let layer = CAShapeLayer()
    layer.fillRule = .evenOdd
    return layer
  }()

  private var reusableCrosshairPath = CGMutablePath()
  private var horizontalCrosshairLayer: CAShapeLayer!
  private var verticalCrosshairLayer: CAShapeLayer!
  private var selectionBorderLayer: CAShapeLayer!
  private var crosshairIndicatorLayer: CAShapeLayer!
  /// Drawn replacement for the system cursor in live-passthrough sessions (the legacy
  /// cursor image is drawn at the pointer — pixel-parity with the window-event path's
  /// `NSCursor`; the system cursor itself stays where it is, since no public API can
  /// hide it from a background agent — see `LivePassthroughCursorHider`).
  private var cursorProxyLayer: CALayer!
  /// Source image currently assigned to `cursorProxyLayer.contents`. Assigning an
  /// NSImage forces Core Animation to re-render it into a texture, so the per-tick
  /// hover update only re-assigns when the cursor image actually changes (identity)
  /// and otherwise moves the layer via `frame` alone.
  private var cursorProxySourceImage: NSImage?
  private var sizeIndicatorBackgroundLayer: CALayer!
  private var sizeIndicatorTextLayer: CATextLayer!
  private var lastSizeIndicatorText: String?
  private var lastSizeIndicatorTextSize: CGSize = .zero
  private var modeHintBackgroundLayer: CALayer!
  private var modeHintTextLayer: CATextLayer!

  // Appearance constants
  private let dimColor = NSColor.black.withAlphaComponent(0.4)
  private let crosshairColor = NSColor.white.withAlphaComponent(0.6)
  private let selectionBorderColor = NSColor.white
  private let selectionBorderWidth: CGFloat = 2.0
  private let crosshairIndicatorSize: CGFloat = 10.0
  private let crosshairIndicatorLineWidth: CGFloat = 1.5
  private let crosshairIndicatorCenterRadius: CGFloat = 6.0
  private let overlayFont = NSFont.systemFont(ofSize: 12, weight: .medium)
  private var selectionEnabled = true
  /// Live-passthrough sessions drive the selection gesture from the capture event tap;
  /// the view's own mouse handlers stay inert (the panel gets no events anyway). The dim
  /// layer starts hidden here; the controller drives its visibility afterwards via
  /// `setLivePassthroughDimHidden(_:)`.
  private var isLivePassthroughInput = false
  /// Set once the event tap has delivered a real pointer position. While a passthrough
  /// session runs, the tap consumes every mouse move, so `NSEvent.mouseLocation` stays
  /// frozen at the session-start position — code that needs the pointer must read the
  /// tap-tracked `currentMousePosition` instead of the stale system location.
  private var hasLivePassthroughPointerPosition = false

  /// Disabled animations for instant layer updates
  private var disabledActions: [String: CAAction] {
    [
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
  }

  // MARK: - Initialization

  override init(frame: CGRect) {
    super.init(frame: frame)
    wantsLayer = true
    setupLayers()
    setupTrackingArea()
    configureAccessibilityInvisibility()
    subscribeToSmartElementHighlights()
  }

  required init?(coder: NSCoder) {
    super.init(coder: coder)
    wantsLayer = true
    setupLayers()
    setupTrackingArea()
    configureAccessibilityInvisibility()
    subscribeToSmartElementHighlights()
  }

  /// One subscription per (pooled, reused) view to the shared AX-element publisher. Every
  /// pooled view across every display receives every emission — each just renders it against
  /// its own `bounds`, which naturally shows nothing on displays the point isn't over (see
  /// `updateApplicationSelectionLayers`), the same way multiple `NSScreen`s all see the same
  /// `NSEvent.mouseLocation`.
  private func subscribeToSmartElementHighlights() {
    smartElementCancellable = SmartElementQueryService.shared.elementDetectedPublisher
      .receive(on: DispatchQueue.main)
      .sink { [weak self] rect in
        guard let self, isAutoElementDetectionActive, interactionMode == .manualRegion, !isSelecting else { return }
        hoveredSmartElementRect = rect
        updateApplicationSelectionLayers()
      }
  }

  private func configureAccessibilityInvisibility() {
    setAccessibilityElement(false)
    setAccessibilityHidden(true)
    setAccessibilityRole(.unknown)
  }

  // MARK: - Layer Setup

  private func setupLayers() {
    guard let rootLayer = layer else { return }

    CATransaction.begin()
    CATransaction.setDisableActions(true)

    snapshotLayer = CALayer()
    snapshotLayer.frame = bounds
    snapshotLayer.contentsGravity = .resize
    snapshotLayer.actions = disabledActions
    snapshotLayer.isHidden = true
    rootLayer.addSublayer(snapshotLayer)

    // Local retained popover images sit above any full-display backdrop but below the dim
    // layer, so the existing application-window cutout makes them look like live content.
    // They remain absent while the matching WindowServer window is still on screen.

    // Dim overlay layer (full screen semi-transparent)
    dimLayer = CALayer()
    dimLayer.backgroundColor = dimColor.cgColor
    dimLayer.frame = bounds
    dimLayer.actions = disabledActions
    rootLayer.addSublayer(dimLayer)

    // Inside selection dark overlay layer (when backdrop overlay is disabled)
    insideSelectionOverlayLayer = CAShapeLayer()
    insideSelectionOverlayLayer.fillColor = NSColor.black.withAlphaComponent(0.12).cgColor
    insideSelectionOverlayLayer.strokeColor = NSColor.black.withAlphaComponent(0.3).cgColor
    insideSelectionOverlayLayer.lineWidth = 4.0
    insideSelectionOverlayLayer.isHidden = true
    insideSelectionOverlayLayer.actions = disabledActions
    rootLayer.addSublayer(insideSelectionOverlayLayer)

    // Horizontal crosshair line (hidden - using compact indicator instead)
    horizontalCrosshairLayer = CAShapeLayer()
    horizontalCrosshairLayer.strokeColor = crosshairColor.cgColor
    horizontalCrosshairLayer.lineWidth = 1.0
    horizontalCrosshairLayer.isHidden = true
    horizontalCrosshairLayer.actions = disabledActions
    rootLayer.addSublayer(horizontalCrosshairLayer)

    // Vertical crosshair line (hidden - using compact indicator instead)
    verticalCrosshairLayer = CAShapeLayer()
    verticalCrosshairLayer.strokeColor = crosshairColor.cgColor
    verticalCrosshairLayer.lineWidth = 1.0
    verticalCrosshairLayer.isHidden = true
    verticalCrosshairLayer.actions = disabledActions
    rootLayer.addSublayer(verticalCrosshairLayer)

    // Selection border layer
    selectionBorderLayer = CAShapeLayer()
    selectionBorderLayer.strokeColor = selectionBorderColor.cgColor
    selectionBorderLayer.fillColor = nil
    selectionBorderLayer.lineWidth = selectionBorderWidth
    selectionBorderLayer.isHidden = true
    selectionBorderLayer.actions = disabledActions
    rootLayer.addSublayer(selectionBorderLayer)

    // Crosshair indicator at mouse position (like CleanShot X)
    crosshairIndicatorLayer = CAShapeLayer()
    crosshairIndicatorLayer.strokeColor = NSColor.white.cgColor
    crosshairIndicatorLayer.fillColor = nil
    crosshairIndicatorLayer.lineWidth = crosshairIndicatorLineWidth
    crosshairIndicatorLayer.lineCap = .round
    crosshairIndicatorLayer.actions = disabledActions
    configureShadow(
      for: crosshairIndicatorLayer,
      color: .black,
      offset: .zero,
      radius: 2,
      opacity: 0.5
    )
    rootLayer.addSublayer(crosshairIndicatorLayer)

    // Drawn cursor proxy (live passthrough only; see `updateCursorProxy`). Starts hidden;
    // positioned at the pointer on every hover/drag update.
    cursorProxyLayer = CALayer()
    cursorProxyLayer.actions = disabledActions
    cursorProxyLayer.isHidden = true
    rootLayer.addSublayer(cursorProxyLayer)

    sizeIndicatorBackgroundLayer = CALayer()
    sizeIndicatorBackgroundLayer.backgroundColor = CoordinateBubbleStyle.backgroundColor.cgColor
    sizeIndicatorBackgroundLayer.cornerRadius = CoordinateBubbleStyle.cornerRadius
    sizeIndicatorBackgroundLayer.actions = disabledActions
    sizeIndicatorBackgroundLayer.isHidden = true
    // The magnifier's own layers are added lazily, well after this one, and would otherwise
    // stack on top of (and fully hide) this indicator whenever the two overlap on screen —
    // easy to hit, since the magnifier grew considerably and now near screen edges/corners
    // (exactly where users lean on this indicator most) it can flip to the same side as this
    // label. Pin both indicator layers above the magnifier's default z-position (0).
    sizeIndicatorBackgroundLayer.zPosition = 10
    rootLayer.addSublayer(sizeIndicatorBackgroundLayer)

    sizeIndicatorTextLayer = CATextLayer()
    configureOverlayTextLayer(sizeIndicatorTextLayer)
    sizeIndicatorTextLayer.font = coordinateIndicatorFont as CTFont
    sizeIndicatorTextLayer.fontSize = coordinateIndicatorFont.pointSize
    sizeIndicatorTextLayer.foregroundColor = CoordinateBubbleStyle.textColor.cgColor
    configureShadow(
      for: sizeIndicatorTextLayer,
      color: CoordinateBubbleStyle.shadowColor,
      offset: CoordinateBubbleStyle.shadowOffset,
      radius: CoordinateBubbleStyle.shadowRadius,
      opacity: CoordinateBubbleStyle.shadowOpacity
    )
    sizeIndicatorTextLayer.zPosition = 10
    rootLayer.addSublayer(sizeIndicatorTextLayer)

    modeHintBackgroundLayer = CALayer()
    modeHintBackgroundLayer.backgroundColor = NSColor.black.withAlphaComponent(0.68).cgColor
    modeHintBackgroundLayer.cornerRadius = 8
    modeHintBackgroundLayer.actions = disabledActions
    modeHintBackgroundLayer.isHidden = true
    rootLayer.addSublayer(modeHintBackgroundLayer)

    modeHintTextLayer = CATextLayer()
    configureOverlayTextLayer(modeHintTextLayer)
    rootLayer.addSublayer(modeHintTextLayer)

    CATransaction.commit()
  }

  // MARK: - Tracking Area

  private func setupTrackingArea() {
    let trackingArea = NSTrackingArea(
      rect: bounds,
      options: [.activeAlways, .mouseMoved, .mouseEnteredAndExited, .inVisibleRect, .cursorUpdate],
      owner: self,
      userInfo: nil
    )
    addTrackingArea(trackingArea)
  }

  // MARK: - Cursor

  override func cursorUpdate(with _: NSEvent) {
    guard !isLivePassthroughInput else { return }
    applyActiveCursor()
  }

  override func mouseEntered(with event: NSEvent) {
    guard !isLivePassthroughInput else { return }
    delegate?.overlayViewDidRequestDisplayActivation(self)
    applyActiveCursor()
    let point = convert(event.locationInWindow, from: nil)
    currentMousePosition = point
    updateCoordinateIndicator(at: point)
    if selectionEnabled, interactionMode == .manualRegion, !isSelecting {
      updateCrosshairLayers()
      updateMagnifier(at: point)
    }
  }

  override func mouseExited(with _: NSEvent) {
    guard !isLivePassthroughInput else { return }
    NSCursor.arrow.set()
    if hoveredPanel != nil, !isSelecting {
      hoveredPanel = nil
      renderHighlight(localRect: nil)
    }
    hideSizeIndicator()
    hideMagnifier()
  }

  override func resetCursorRects() {
    addCursorRect(bounds, cursor: activeCursor)
  }

  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    for area in trackingAreas {
      removeTrackingArea(area)
    }
    setupTrackingArea()
  }

  private func refreshActiveCursor() {
    window?.invalidateCursorRects(for: self)
    applyActiveCursor()
  }

  func refreshCursor() {
    refreshActiveCursor()
    initializeCrosshairAtCurrentMousePosition()
    updateCoordinateIndicator(at: currentMousePosition)
  }

  /// Re-assert the crosshair while a manual drag is in progress. On a nonactivating panel the
  /// system can reset the cursor to the default arrow mid-drag (e.g. a background screen-composition
  /// capture); the panel never becomes key, so AppKit's cursor-rect machinery does not self-heal it.
  /// The selection drag monitors call this on every drag update to keep the crosshair sticky.
  func reassertCursorDuringDrag() {
    guard isManualSelectionInProgress else { return }
    applyActiveCursor()
  }

  /// Effect seam for the real-cursor set in `applyActiveCursor()` — production applies
  /// the cursor to the system, tests record it. Mirrors the injectable-effect pattern
  /// of `LivePassthroughCursorHider` / `BackgroundCursorControl`.
  var cursorSetEffect: (NSCursor) -> Void = { $0.set() }

  /// Apply the mode's cursor image to the *real* system cursor — but never during live
  /// passthrough. There the real cursor is hidden and the crosshair is drawn by
  /// `cursorProxyLayer`, so setting the real cursor is pointless; and now that
  /// `BackgroundCursorControl` makes background cursor changes stick, doing so would leak
  /// the crosshair image onto the system cursor after the session ends (e.g. onto the Quick
  /// Access card). The window-event fallback path still sets the cursor normally.
  ///
  /// Also never while the overlay is off screen: its `.activeAlways` + `.mouseMoved`
  /// tracking area keeps delivering `mouseMoved`/`cursorUpdate` to this view after the
  /// session ends and the window is ordered out (`isVisible == false`), and the passthrough
  /// flag is already cleared by `resetPooledWindows()` at that point — so without this
  /// guard every stray event re-applies the crosshair and leaks it onto whatever the
  /// pointer hovers next (observed over the Quick Access card).
  private func applyActiveCursor() {
    guard !isLivePassthroughInput else { return }
    guard window?.isVisible ?? true else { return }
    cursorSetEffect(activeCursor)
  }

  // MARK: - Public Methods

  /// Reset selection state for window pool reuse
  func resetSelection() {
    isSelecting = false
    hasVisibleSelectionRect = false
    hasManualSelectionContentOnScreen = true
    pendingSelectionStartPoint = nil
    hoveredWindowCandidate = nil
    isFullDisplayHighlighted = false

    // Initialize crosshair at current mouse position immediately
    if selectionEnabled {
      initializeCrosshairAtCurrentMousePosition()
    } else {
      currentMousePosition = .zero
    }

    // Rebuild tracking areas for current bounds (prevents stale hit-testing)
    updateTrackingAreas()

    CATransaction.begin()
    CATransaction.setDisableActions(true)

    // Keep crosshair layers hidden (using indicator instead)
    horizontalCrosshairLayer.isHidden = true
    verticalCrosshairLayer.isHidden = true
    selectionBorderLayer.isHidden = true
    crosshairIndicatorLayer.isHidden = true
    cursorProxyLayer.isHidden = true
    updateCoordinateIndicator(at: currentMousePosition)
    showSelectionAreaOverlay = UserDefaults.standard
      .object(forKey: PreferencesKeys.screenshotShowSelectionAreaOverlay) as? Bool ?? true
    magnifier.reverseZoomDirection = UserDefaults.standard
      .object(forKey: PreferencesKeys.screenshotReverseMagnifierZoomDirection) as? Bool ?? false
    autoDetectWindowUnderCursor = UserDefaults.standard
      .object(forKey: PreferencesKeys.screenshotAutoDetectWindowUnderCursor) as? Bool ?? false
    autoDetectElementUnderCursor = UserDefaults.standard
      .object(forKey: PreferencesKeys.screenshotAutoDetectElementUnderCursor) as? Bool ?? false
    pendingWindowDetectionStartPoint = nil
    // Drop any rect left over from a previous session/hover — this pooled view is about to be
    // reused, and a stale finer-grained highlight must not flash before the first real hover.
    hoveredSmartElementRect = nil
    hoveredPanel = nil
    pressedPanel = nil
    if isAutoElementDetectionActive {
      SmartElementQueryService.shared.ensureAccessibilityPermission()
    } else {
      SmartElementQueryService.shared.cancelPendingQueries()
    }
    dimLayer.backgroundColor = showSelectionAreaOverlay ? dimColor.cgColor : nil
    dimLayer.mask = nil
    dimLayer.frame = bounds
    insideSelectionOverlayLayer.isHidden = true
    insideOverlayIsDark = true
    didLogMissingLumaData = false

    CATransaction.commit()
    refreshCursor()

    // Update interaction state immediately
    if selectionEnabled {
      refreshInteractionState()
      refreshActiveCursor()
    }

    updateModeHint()
  }

  /// Switch between window-event input (default) and live-passthrough input.
  /// In passthrough mode the dim layer starts hidden — the controller drives its
  /// visibility afterwards via `setLivePassthroughDimHidden(_:)`.
  func setLivePassthroughInputEnabled(_ enabled: Bool) {
    isLivePassthroughInput = enabled
    dimLayer.isHidden = enabled
    if !enabled {
      hasLivePassthroughPointerPosition = false
      hideCursorProxy()
    }
  }

  /// Set dim layer visibility in a live-passthrough session. Driven by the controller's
  /// `updateLivePassthroughDimVisibility()` — in manual mode visible from session start when
  /// the selection-area-overlay preference is on (otherwise revealed by the first drag),
  /// always visible in window-selection mode (mirroring the legacy window-event appearance).
  /// No-op outside passthrough mode.
  func setLivePassthroughDimHidden(_ hidden: Bool) {
    guard isLivePassthroughInput else { return }
    dimLayer.isHidden = hidden
  }

  func setSelectionEnabled(_ enabled: Bool) {
    let wasSelectionEnabled = selectionEnabled
    selectionEnabled = enabled
    if enabled, !wasSelectionEnabled {
      initializeCrosshairAtCurrentMousePosition()
      refreshInteractionState()
    } else if !enabled {
      isSelecting = false
      CATransaction.begin()
      CATransaction.setDisableActions(true)
      crosshairIndicatorLayer.isHidden = true
      selectionBorderLayer.isHidden = true
      insideSelectionOverlayLayer.isHidden = true
      dimLayer.mask = nil
      CATransaction.commit()
    }
    refreshActiveCursor()
    if !enabled, selectionMode == .recording, interactionMode == .manualRegion,
       let parkedPoint = pendingWindowDetectionStartPoint {
      // A press parked while this display was still enabled (before the first backdrop
      // landed) must survive being disabled mid-press. Hand it to the same live-fallback path
      // a press on a disabled display takes; the controller re-enables this display and
      // `activatePendingSelectionIfNeeded` parks the point again.
      pendingWindowDetectionStartPoint = nil
      pendingSelectionStartPoint = parkedPoint
      delegate?.overlayViewDidRequestImmediateManualSelection(self)
    }
  }

  func activatePendingSelectionIfNeeded() {
    guard selectionEnabled, interactionMode == .manualRegion else { return }
    guard let pendingSelectionStartPoint else { return }
    self.pendingSelectionStartPoint = nil
    if selectionMode == .recording {
      // Same state a press on an enabled display parks in (see `handlePrimaryMouseDown`), so
      // a plain click on a display that had no backdrop still selects that display instead
      // of starting a manual drag that aborts under the minimum size.
      pendingWindowDetectionStartPoint = pendingSelectionStartPoint
      return
    }
    isSelecting = true
    delegate?.overlayView(self, manualSelectionBeganAt: pendingSelectionStartPoint)
    delegate?.overlayView(self, manualSelectionChangedTo: currentMousePosition)
  }

  private func cacheBackdropPixels(from cgImage: CGImage, scale: CGFloat) {
    let startedAt = Date()
    guard let cache = AreaSelectionBackdropPixelCache.build(from: cgImage) else {
      backdropWidth = 0
      backdropHeight = 0
      backdropScale = scale
      backdropPixelDataArray = nil
      DiagnosticLogger.shared.log(
        .error,
        .capture,
        "Failed to build backdrop pixel cache",
        context: ["sourceWidth": "\(cgImage.width)", "sourceHeight": "\(cgImage.height)"]
      )
      return
    }
    backdropPixelDataArray = cache.pixels
    backdropWidth = cache.width
    backdropHeight = cache.height
    backdropScale = scale

    DiagnosticLogger.shared.log(
      .debug,
      .capture,
      "cacheBackdropPixels completed",
      context: [
        "width": "\(cache.width)",
        "height": "\(cache.height)",
        "sourceWidth": "\(cgImage.width)",
        "sourceHeight": "\(cgImage.height)",
        "scale": "\(scale)",
        "cachedBytes": "\(cache.pixels.count)",
        "duration_ms": "\(Date().timeIntervalSince(startedAt) * 1000)",
      ]
    )
  }

  private func calculateAverageLuminance(for rect: CGRect) -> Double? {
    guard let pixelData = backdropPixelDataArray,
          backdropWidth > 0,
          backdropHeight > 0,
          !rect.isEmpty else {
      return nil
    }

    // Map the selection rect (view points) into backdrop pixels. Derive the scale from the ACTUAL
    // cached image dimensions vs the view bounds rather than trusting `backdropScale`: the live luma
    // backdrop is captured at `.nominalResolution` (point-sized), so a stored `backingScaleFactor`
    // (2× on Retina) overshoots and clamps the sample grid to the screen edge — which made small /
    // centered selections mis-detect the background. Deriving from real dims is correct for both
    // nominal (ratio ≈ 1) and best-resolution (ratio ≈ backingScale) images.
    let scaleX = bounds.width > 0 ? CGFloat(backdropWidth) / bounds.width : backdropScale
    let scaleY = bounds.height > 0 ? CGFloat(backdropHeight) / bounds.height : backdropScale
    let pixelRect = CGRect(
      x: rect.origin.x * scaleX,
      y: rect.origin.y * scaleY,
      width: rect.width * scaleX,
      height: rect.height * scaleY
    )

    let gridCount = 5
    var totalLuma = 0.0
    var sampleCount = 0

    for row in 0 ..< gridCount {
      for col in 0 ..< gridCount {
        let pctX = Double(col + 1) / Double(gridCount + 1)
        let pctY = Double(row + 1) / Double(gridCount + 1)

        let sampleX = Int(pixelRect.origin.x + pixelRect.width * CGFloat(pctX))
        let sampleYInCocoa = Int(pixelRect.origin.y + pixelRect.height * CGFloat(pctY))

        let x = max(0, min(backdropWidth - 1, sampleX))
        // Invert y because Cocoa origin is bottom-left, while CGImage origin is top-left
        let y = max(0, min(backdropHeight - 1, backdropHeight - 1 - sampleYInCocoa))

        let pixelOffset = (y * backdropWidth + x) * 4
        if pixelOffset + 2 < pixelData.count {
          let r = Double(pixelData[pixelOffset]) / 255.0
          let g = Double(pixelData[pixelOffset + 1]) / 255.0
          let b = Double(pixelData[pixelOffset + 2]) / 255.0
          // BT.601 luminance formula
          let luma = 0.299 * r + 0.587 * g + 0.114 * b
          totalLuma += luma
          sampleCount += 1
        }
      }
    }

    return sampleCount > 0 ? (totalLuma / Double(sampleCount)) : nil
  }

  private func updateInsideOverlayAppearance(for localRect: CGRect) {
    if let avgLuma = calculateAverageLuminance(for: localRect) {
      didLogMissingLumaData = false
      let wasDark = insideOverlayIsDark
      if insideOverlayIsDark {
        if avgLuma < 0.4 {
          insideOverlayIsDark = false
        }
      } else {
        if avgLuma > 0.6 {
          insideOverlayIsDark = true
        }
      }

      // Log only on an actual light/dark flip. This runs per drag frame (60+ fps), so logging
      // every frame would add string-building + I/O to the hot path and risk dropped frames.
      if wasDark != insideOverlayIsDark {
        DiagnosticLogger.shared.log(
          .debug,
          .capture,
          "updateInsideOverlayAppearance flipped",
          context: [
            "avgLuma": String(format: "%.3f", avgLuma),
            "isDark": "\(insideOverlayIsDark)",
          ]
        )
      }
    } else if !didLogMissingLumaData {
      // Log the missing-data case at most once per selection: while the async luma backdrop is still
      // being captured the user can already drag, and logging every frame would spam warnings.
      didLogMissingLumaData = true
      DiagnosticLogger.shared.log(
        .warning,
        .capture,
        "updateInsideOverlayAppearance failed to calculate average luma (no pixel data cached)",
        context: [
          "hasPixelData": "\(backdropPixelDataArray != nil)",
          "width": "\(backdropWidth)",
          "height": "\(backdropHeight)",
        ]
      )
    }

    CATransaction.begin()
    CATransaction.setDisableActions(true)
    if insideOverlayIsDark {
      insideSelectionOverlayLayer.fillColor = NSColor.black.withAlphaComponent(0.12).cgColor
      insideSelectionOverlayLayer.strokeColor = NSColor.black.withAlphaComponent(0.3).cgColor
    } else {
      insideSelectionOverlayLayer.fillColor = NSColor.white.withAlphaComponent(0.15).cgColor
      insideSelectionOverlayLayer.strokeColor = NSColor.white.withAlphaComponent(0.35).cgColor
    }
    CATransaction.commit()
  }

  func applyBackdrop(_ backdrop: AreaSelectionBackdrop, animated: Bool = false) {
    let shouldAnimate = animated
      && BackdropTransitionEffect.shouldCrossfade(
        isReapplication: currentBackdropImage != nil,
        isVisible: backdrop.isVisible
      )

    // Frame, scale, and visibility are never animated.
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    snapshotLayer.frame = bounds
    snapshotLayer.contentsScale = backdrop.scaleFactor
    snapshotLayer.isHidden = !backdrop.isVisible
    CATransaction.commit()

    // Contents swap: crossfade on re-apply when opted-in, hard swap otherwise.
    CATransaction.begin()
    if shouldAnimate {
      BackdropTransitionEffect.addCrossfade(to: snapshotLayer)
    } else {
      CATransaction.setDisableActions(true)
    }
    snapshotLayer.contents = backdrop.image
    CATransaction.commit()

    currentBackdropImage = backdrop.image
    if let precomputed = backdrop.pixelCache {
      backdropPixelDataArray = precomputed.pixels
      backdropWidth = precomputed.width
      backdropHeight = precomputed.height
      backdropScale = backdrop.scaleFactor
    } else {
      cacheBackdropPixels(from: backdrop.image, scale: backdrop.scaleFactor)
    }
    indexVisiblePanels(in: backdrop.image)
    if magnifier.zoom > 1.0 {
      updateMagnifier(at: currentMousePosition)
    }
    if selectionEnabled {
      updateCoordinateIndicator(at: currentMousePosition)
    }
  }

  private func indexVisiblePanels(in image: CGImage) {
    panelTask?.cancel()
    panelTask = nil
    visiblePanels = []
    hoveredPanel = nil
    guard selectionMode == .screenshot, AreaEdgeSnapper.isEnabled(), let pixels = backdropPixelDataArray else {
      return
    }
    let cache = AreaSelectionBackdropPixelCache(pixels: pixels, width: backdropWidth, height: backdropHeight)
    let size = bounds.size
    panelTask = Task { [weak self] in
      let panels = await AreaVisiblePanels.detect(in: cache, size: size, image: image)
      guard !Task.isCancelled, let self, self.bounds.size == size else { return }
      self.visiblePanels = panels
      guard self.isMouseOver, self.selectionEnabled, self.interactionMode == .manualRegion,
            !self.isSelecting, !self.hasPendingClick else { return }
      self.refreshManualHover(at: self.currentMousePosition)
    }
  }

  private func refreshManualHover(at point: CGPoint) {
    let previous = hoveredPanel
    hoveredPanel = visiblePanels.isEmpty || NSEvent.modifierFlags.contains(.command)
      ? nil : visiblePanels.first { $0.contains(point) }
    if hasAutoDetectedHoverTarget || previous != nil {
      updateApplicationSelectionLayers()
    }
    if !hasAutoDetectedHoverTarget { updateCrosshairLayers() }
  }

  func clearBackdrop() {
    panelTask?.cancel()
    panelTask = nil
    visiblePanels = []
    hoveredPanel = nil
    pressedPanel = nil
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    snapshotLayer.contents = nil
    snapshotLayer.contentsScale = 1.0
    snapshotLayer.isHidden = true
    magnifier.removeLayers()
    CATransaction.commit()

    backdropPixelDataArray = nil
    backdropWidth = 0
    backdropHeight = 0
    backdropScale = 1.0
    currentBackdropImage = nil
    magnifier.zoom = 1.0
  }

  /// Applies the magnifier's session-start preferences ("show magnifier by default", "show
  /// color picker panel", "magnifier size") to a window newly entering a selection session.
  /// Called from `configureSessionWindow` — shared by session start and mid-session display attach —
  /// rather than from `applyBackdrop`/`clearBackdrop` directly, since a frozen session (e.g.
  /// screenshot-and-annotate) already has its backdrop ready and takes the `applyBackdrop`
  /// path, which must not reset these on every reapplication.
  func resetMagnifierZoomForNewSession() {
    let showsMagnifierByDefault = UserDefaults.standard
      .object(forKey: PreferencesKeys.screenshotShowMagnifierByDefault) as? Bool ?? false
    magnifier.resetZoom(showByDefault: showsMagnifierByDefault)
    magnifier.showsColorPanel = UserDefaults.standard
      .object(forKey: PreferencesKeys.screenshotShowMagnifierColorPanel) as? Bool ?? true
    magnifier.size = MagnifierSizeOption.current()
    // Coordinates live in the panel, not the separate `updateCoordinateIndicator` bubble, once
    // the magnifier is active — see the comment there. Same behavior as screenshot-and-annotate.
    magnifier.showsCoordinatesInPanel = true
  }

  // MARK: - Magnifying Glass Zoom Implementation

  /// Coalesces magnifier updates to the display's refresh rate, mirroring the hover gate
  /// above. `magnifier.update` re-renders several layers (CATextLayer rasterization, path
  /// rebuilds, backdrop texture crop) and commits synchronously in whatever event context
  /// fired it — including the CGEventTap callback — so a per-pointer-event cadence
  /// (60–120 Hz plus coalesced monitor/tap events) starves the main thread and WindowServer.
  /// One update per frame the display can actually show is the ceiling that matters.
  private static var magnifierUpdateMinInterval: TimeInterval {
    AreaSelectionDisplayFrameInterval.current
  }

  private var lastMagnifierUpdateUptime: TimeInterval = 0
  private var pendingMagnifierPoint: CGPoint?
  private var magnifierFlushScheduled = false

  private func updateMagnifier(at point: CGPoint) {
    // The magnifier describes a point; whole-display mode picks a display.
    guard isMouseOver, interactionMode != .fullDisplay else {
      pendingMagnifierPoint = nil
      magnifier.removeLayers()
      return
    }

    #if DEBUG
    // Unit tests drive every input path synchronously and assert on layer state
    // immediately; deferred frame-rate updates would land after their assertions.
    if !testMagnifierCoalescingEnabled {
      pendingMagnifierPoint = nil
      magnifier.update(
        at: point,
        bounds: bounds,
        backdropImage: currentBackdropImage,
        contentsScale: screenScaleFactor,
        in: layer ?? CALayer()
      )
      return
    }
    #endif

    // An update for this exact point is already queued — nothing newer to show.
    if pendingMagnifierPoint == point { return }

    let now = ProcessInfo.processInfo.systemUptime
    if now - lastMagnifierUpdateUptime >= Self.magnifierUpdateMinInterval {
      lastMagnifierUpdateUptime = now
      pendingMagnifierPoint = nil
      magnifier.update(
        at: point,
        bounds: bounds,
        backdropImage: currentBackdropImage,
        contentsScale: screenScaleFactor,
        in: layer ?? CALayer()
      )
    } else {
      // Too soon: park the newest point and flush it once the frame interval elapses.
      // Overwriting (rather than ignoring) keeps the flush on its original deadline so
      // coalescing can never accumulate delay.
      pendingMagnifierPoint = point
      scheduleMagnifierFlush()
    }
  }

  private func scheduleMagnifierFlush() {
    guard !magnifierFlushScheduled else { return }
    magnifierFlushScheduled = true
    let elapsed = ProcessInfo.processInfo.systemUptime - lastMagnifierUpdateUptime
    let delay = max(0, Self.magnifierUpdateMinInterval - elapsed)
    DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
      guard let self else { return }
      self.magnifierFlushScheduled = false
      guard let point = self.pendingMagnifierPoint else { return }
      self.pendingMagnifierPoint = nil
      self.updateMagnifier(at: point)
    }
  }

  override func scrollWheel(with event: NSEvent) {
    if event.modifierFlags.contains(.command) {
      let delta = event.scrollingDeltaY != 0 ? event.scrollingDeltaY : event.deltaY
      if delta != 0 {
        applyMagnifierScroll(delta: delta, hasPreciseScrollingDeltas: event.hasPreciseScrollingDeltas)
      }
    } else {
      super.scrollWheel(with: event)
    }
  }

  /// Shared magnifier-zoom step for both input paths (window scroll events and
  /// the live-passthrough event tap). Redraws at the tracked pointer position
  /// when the zoom actually changed.
  func applyMagnifierScroll(delta: CGFloat, hasPreciseScrollingDeltas: Bool) {
    guard interactionMode != .fullDisplay else { return }
    if magnifier.handleScroll(delta: delta, hasPreciseScrollingDeltas: hasPreciseScrollingDeltas) {
      updateMagnifier(at: currentMousePosition)
    }
  }

  /// Live-passthrough input: the event tap consumes scroll-wheel events before
  /// they can become `NSEvent`s, so the controller forwards them here. Applies
  /// the same ⌘ gate as `scrollWheel(with:)`.
  func handleLivePassthroughScroll(deltaY: CGFloat, hasPreciseScrollingDeltas: Bool, isCommandDown: Bool) {
    guard isCommandDown, deltaY != 0 else { return }
    applyMagnifierScroll(delta: deltaY, hasPreciseScrollingDeltas: hasPreciseScrollingDeltas)
  }

  #if DEBUG

    var testSnapshotLayer: CALayer {
      snapshotLayer
    }

    var testBackdropPixelDataArray: [UInt8]? {
      backdropPixelDataArray
    }

    /// When false, `updateMagnifier` renders synchronously instead of coalescing
    /// to display rate. Unit tests disable this so every input path (scroll wheel,
    /// mouseMoved, test hooks) asserts against immediately-applied layer state.
    var testMagnifierCoalescingEnabled = true

    var testMagnifierZoom: CGFloat {
      get { magnifier.zoom }
      set { magnifier.zoom = newValue }
    }

    func testUpdateMagnifier(at point: CGPoint) {
      updateMagnifier(at: point)
    }

    var testMagnifierContainerLayer: CALayer? {
      magnifier.containerLayer
    }

    var testMagnifierImageLayer: CALayer? {
      magnifier.imageLayer
    }

    var testMagnifierGridLayer: CAShapeLayer? {
      magnifier.gridLayer
    }

    var testMagnifierCrosshairLayer: CAShapeLayer? {
      magnifier.crosshairLayer
    }

    var testMagnifierPanelLayer: CALayer? {
      magnifier.panelLayer
    }

    var testMagnifierColorTextLayer: CATextLayer? {
      magnifier.colorTextLayer
    }

    var testMagnifierCoordinateTextLayer: CATextLayer? {
      magnifier.coordinateTextLayer
    }

    var testMagnifierImageOuterBorderLayer: CALayer? {
      magnifier.imageOuterBorderLayer
    }

    var testMagnifierShowsColorPanel: Bool {
      get { magnifier.showsColorPanel }
      set { magnifier.showsColorPanel = newValue }
    }

    var testMagnifierShowsCoordinatesInPanel: Bool {
      get { magnifier.showsCoordinatesInPanel }
      set { magnifier.showsCoordinatesInPanel = newValue }
    }

    var testMagnifierHintPrefixTextLayer: CATextLayer? {
      magnifier.hintPrefixTextLayer
    }

    var testMagnifierHintTextLayer: CATextLayer? {
      magnifier.hintTextLayer
    }

    var testMagnifierKeyCapBackgroundLayer: CALayer? {
      magnifier.hintKeyCapBackgroundLayer
    }

    var testMagnifierTotalHeight: CGFloat {
      magnifier.totalHeight
    }

    var testMagnifierSize: MagnifierSizeOption {
      get { magnifier.size }
      set { magnifier.size = newValue }
    }

    var testMagnifierLastHexColor: String? {
      magnifier.lastHexColor
    }

    @discardableResult
    func testCopyMagnifierColor() -> Bool {
      magnifier.copyColorToClipboard()
    }

    var testReverseMagnifierZoomDirection: Bool {
      get { magnifier.reverseZoomDirection }
      set { magnifier.reverseZoomDirection = newValue }
    }

    func testScrollWheel(
      deltaY: CGFloat,
      modifierFlags: NSEvent.ModifierFlags,
      hasPreciseScrollingDeltas: Bool = false
    ) {
      if modifierFlags.contains(.command) {
        if deltaY != 0 {
          applyMagnifierScroll(delta: deltaY, hasPreciseScrollingDeltas: hasPreciseScrollingDeltas)
        }
      }
    }

    var testSizeIndicatorTextLayer: CATextLayer {
      sizeIndicatorTextLayer
    }

    var testSizeIndicatorBackgroundLayer: CALayer {
      sizeIndicatorBackgroundLayer
    }

    var testCurrentMousePosition: CGPoint {
      currentMousePosition
    }

    var testCursorProxyLayer: CALayer {
      cursorProxyLayer
    }

    var testSelectionBorderLayer: CAShapeLayer {
      selectionBorderLayer
    }

    var testHoveredWindowCandidate: WindowSelectionCandidate? {
      hoveredWindowCandidate
    }

    func testWaitForPanelDetection() async {
      await panelTask?.value
    }

    var testIsAutoWindowDetectionActive: Bool {
      isAutoWindowDetectionActive
    }
  #endif

  /// Initialize crosshair at current mouse position (called on activation)
  private func initializeCrosshairAtCurrentMousePosition() {
    // Live passthrough: the event tap consumes every mouse move, so `NSEvent.mouseLocation`
    // is frozen at the session-start position. Once the tap has delivered a real position
    // keep it — re-reading the stale system location would snap the crosshair and the
    // coordinate indicator back to where the session started (observed after a tap).
    guard !(isLivePassthroughInput && hasLivePassthroughPointerPosition) else { return }
    // Get the current mouse location in screen coordinates
    let mouseLocationInScreen = NSEvent.mouseLocation

    // Convert to window coordinates, then to view coordinates
    if let window {
      let mouseLocationInWindow = window.convertPoint(fromScreen: mouseLocationInScreen)
      currentMousePosition = convert(mouseLocationInWindow, from: nil)
    } else {
      // Fallback: use screen coordinates relative to view frame
      currentMousePosition = CGPoint(
        x: mouseLocationInScreen.x - frame.origin.x,
        y: mouseLocationInScreen.y - frame.origin.y
      )
    }
  }

  /// Current mouse location converted to view coordinates, falling back to the last
  /// tracked position when the view has no window (e.g. unit tests).
  private func currentLocalMousePoint() -> CGPoint {
    // Live passthrough: `NSEvent.mouseLocation` is stale (see
    // `initializeCrosshairAtCurrentMousePosition`); the tap-tracked position is fresh.
    if isLivePassthroughInput, hasLivePassthroughPointerPosition {
      return currentMousePosition
    }
    if let window {
      return convert(window.convertPoint(fromScreen: NSEvent.mouseLocation), from: nil)
    }
    return currentMousePosition
  }

  /// Re-evaluates the coordinate indicator after a non-mouse event (layout pass, bounds
  /// change, selection re-render). `updateCoordinateIndicator(at:)` applies its own guards
  /// (mouse-over, interaction mode, visible selection rect), so this only restores the label
  /// where it belongs on screen and keeps it hidden everywhere else — including during a
  /// drag, where the dimensions label owns the size indicator layers.
  private func refreshCoordinateIndicatorAfterPassiveUpdate() {
    updateCoordinateIndicator(at: currentLocalMousePoint())
  }

  /// Update bounds when screen configuration changes
  func updateBounds(_ newFrame: CGRect) {
    frame = CGRect(origin: .zero, size: newFrame.size)

    CATransaction.begin()
    CATransaction.setDisableActions(true)
    snapshotLayer.frame = bounds
    updateRetainedMenuBarPopoverLayers()
    dimLayer.frame = bounds
    refreshCoordinateIndicatorAfterPassiveUpdate()
    CATransaction.commit()

    // Rebuild tracking areas for new bounds
    updateTrackingAreas()
    updateModeHint()
  }

  /// Diagnostic snapshot of the layer tree for the presentation watchdog's anomaly logs —
  /// answers "would anything paint?" without exposing the private layers. The keys are
  /// merged into the watchdog's log context so a field report shows the exact rendering
  /// state at the moment the window failed to present.
  func presentationDiagnostics() -> [String: String] {
    [
      "overlayBounds": "\(bounds)",
      "overlayLayerAttached": "\(layer != nil)",
      "overlaySublayerCount": "\(layer?.sublayers?.count ?? 0)",
      "snapshotLayerHidden": "\(snapshotLayer?.isHidden ?? true)",
      "snapshotLayerHasContents": "\(snapshotLayer?.contents != nil)",
      "dimLayerHidden": "\(dimLayer?.isHidden ?? true)",
      "dimLayerFrame": "\(dimLayer?.frame ?? .zero)",
      "cursorProxyHidden": "\(cursorProxyLayer?.isHidden ?? true)",
      "selectionBorderHidden": "\(selectionBorderLayer?.isHidden ?? true)",
      "backdropImagePresent": "\(currentBackdropImage != nil)",
      "isLivePassthroughInput": "\(isLivePassthroughInput)",
      "showSelectionAreaOverlay": "\(showSelectionAreaOverlay)",
    ]
  }

  // MARK: - First Mouse

  override func acceptsFirstMouse(for _: NSEvent?) -> Bool {
    true
  }

  override var acceptsFirstResponder: Bool {
    true
  }

  override func keyDown(with event: NSEvent) {
    if keyEventHandler?(event) == true {
      return
    }
    super.keyDown(with: event)
  }

  // MARK: - Layout

  override func layout() {
    super.layout()

    CATransaction.begin()
    CATransaction.setDisableActions(true)
    snapshotLayer.frame = bounds
    updateRetainedMenuBarPopoverLayers()
    dimLayer.frame = bounds
    insideSelectionOverlayLayer.frame = bounds
    refreshCoordinateIndicatorAfterPassiveUpdate()
    CATransaction.commit()
    updateModeHint()
  }

  // MARK: - CALayer Updates (60fps performance)

  private func updateCrosshairLayers() {
    guard selectionEnabled, interactionMode == .manualRegion else {
      crosshairIndicatorLayer.isHidden = true
      hideSizeIndicator()
      return
    }

    crosshairIndicatorLayer.isHidden = true
    updateCoordinateIndicator(at: currentMousePosition)
  }

  /// Updates and returns the reusable crosshair indicator path centered at the given point
  private func createCrosshairIndicatorPath(at point: CGPoint) -> CGPath {
    let size = crosshairIndicatorSize
    reusableCrosshairPath = CGMutablePath()

    // Vertical line
    reusableCrosshairPath.move(to: CGPoint(x: point.x, y: point.y - size))
    reusableCrosshairPath.addLine(to: CGPoint(x: point.x, y: point.y + size))

    // Horizontal line
    reusableCrosshairPath.move(to: CGPoint(x: point.x - size, y: point.y))
    reusableCrosshairPath.addLine(to: CGPoint(x: point.x + size, y: point.y))

    return reusableCrosshairPath
  }

  private func updateDimLayerMask(for selectionRect: CGRect) {
    // Reuse mask layer to avoid per-frame CAShapeLayer allocation
    let path = CGMutablePath()
    path.addRect(bounds)
    path.addRect(selectionRect)
    reusableDimMaskLayer.path = path
    if dimLayer.mask !== reusableDimMaskLayer {
      dimLayer.mask = reusableDimMaskLayer
    }
  }

  private var screenScaleFactor: CGFloat {
    window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2.0
  }

  private var overlayTextAttributes: [NSAttributedString.Key: Any] {
    [
      .font: overlayFont,
      .foregroundColor: NSColor.white,
    ]
  }

  private let coordinateIndicatorFont = CoordinateBubbleStyle.font

  private var coordinateTextAttributes: [NSAttributedString.Key: Any] {
    [
      .font: coordinateIndicatorFont,
      .foregroundColor: CoordinateBubbleStyle.textColor,
    ]
  }

  private func multiLineTextSize(_ text: String, attributes: [NSAttributedString.Key: Any]) -> CGSize {
    let lines = text.components(separatedBy: "\n")
    let maxWidth = lines.map { $0.size(withAttributes: attributes).width }.max() ?? 0
    let lineHeight = "0".size(withAttributes: attributes).height
    let totalHeight = lineHeight * CGFloat(lines.count) + 2.0
    return CGSize(width: maxWidth, height: totalHeight)
  }

  private func configureShadow(
    for layer: CALayer,
    color: NSColor,
    offset: CGSize,
    radius: CGFloat,
    opacity: Float
  ) {
    layer.shadowColor = color.cgColor
    layer.shadowOffset = offset
    layer.shadowRadius = radius
    layer.shadowOpacity = opacity
  }

  private func configureOverlayTextLayer(_ textLayer: CATextLayer) {
    textLayer.actions = disabledActions
    textLayer.font = overlayFont as CTFont
    textLayer.fontSize = overlayFont.pointSize
    textLayer.foregroundColor = NSColor.white.cgColor
    textLayer.alignmentMode = .left
    textLayer.contentsScale = screenScaleFactor
    textLayer.truncationMode = .none
    textLayer.isWrapped = false
    textLayer.isHidden = true
  }

  private func updateTextLayerScales() {
    let scale = screenScaleFactor
    sizeIndicatorTextLayer.contentsScale = scale
    modeHintTextLayer.contentsScale = scale
  }

  func hideSizeIndicator() {
    sizeIndicatorBackgroundLayer.isHidden = true
    sizeIndicatorTextLayer.isHidden = true
    lastSizeIndicatorText = nil
  }

  func hideMagnifier() {
    // Drop any coalesced pending update so a deferred flush can't resurrect the
    // magnifier right after it was hidden.
    pendingMagnifierPoint = nil
    magnifier.removeLayers()
  }

  /// Copies the magnifier's currently sampled pixel color to the clipboard if the plain "C"
  /// key (no modifiers) was pressed while the magnifier is active. Returns false — and leaves
  /// the event unhandled — for any other key or when the magnifier is inactive, so normal
  /// typing (e.g. future shortcuts sharing this key) is never swallowed.
  func copyMagnifierColorIfActive(for event: NSEvent) -> Bool {
    guard event.keyCode == 8 else { return false } // kVK_ANSI_C
    guard event.modifierFlags.intersection([.command, .option, .control]).isEmpty else { return false }
    return magnifier.copyColorToClipboard()
  }

  /// Hide the drawn cursor proxy (pointer left this display, session ended, or
  /// passthrough disabled). No-op when already hidden.
  func hideCursorProxy() {
    cursorProxyLayer.isHidden = true
  }

  /// Drawn replacement for the system cursor in live-passthrough sessions. The system
  /// cursor is hidden for the session (`BackgroundCursorControl` +
  /// `LivePassthroughCursorHider`), so this proxy renders the visible cursor: the exact
  /// legacy cursor image (`activeCursor` — crosshair in manual mode, camera in window
  /// mode, arrow fallback) is drawn at the pointer with the same hotspot, giving
  /// pixel-parity with the window-event path. The position follows `currentMousePosition`,
  /// which hover and drag renders keep fresh.
  private func updateCursorProxy() {
    guard isLivePassthroughInput, isMouseOver else {
      cursorProxyLayer.isHidden = true
      return
    }
    let cursor = activeCursor
    let image = cursor.image
    let hotSpot = cursor.hotSpot
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    if image !== cursorProxySourceImage {
      cursorProxyLayer.contents = image
      cursorProxySourceImage = image
    }
    cursorProxyLayer.frame = CGRect(
      x: currentMousePosition.x - hotSpot.x,
      y: currentMousePosition.y - (image.size.height - hotSpot.y),
      width: image.size.width,
      height: image.size.height
    )
    cursorProxyLayer.isHidden = false
    CATransaction.commit()
  }

  #if DEBUG
    var testMouseLocationOverride: CGPoint?
  #endif

  private var isMouseOver: Bool {
    #if DEBUG
      if NSClassFromString("XCTestCase") != nil, self.window == nil {
        return true
      }
    #endif
    // Live passthrough: `NSEvent.mouseLocation` is frozen at the session-start position
    // (the tap consumes every move), so hit-test the tap-tracked pointer position
    // instead — otherwise the coordinate indicator and cursor proxy follow the stale
    // point, and vanish entirely once the pointer is on another display.
    if isLivePassthroughInput, hasLivePassthroughPointerPosition {
      guard let window, window.isVisible else { return false }
      let pointerOnScreen = window.convertPoint(toScreen: convert(currentMousePosition, to: nil))
      return window.frame.contains(pointerOnScreen)
    }
    #if DEBUG
      let mouseLocation = testMouseLocationOverride ?? NSEvent.mouseLocation
    #else
      let mouseLocation = NSEvent.mouseLocation
    #endif
    guard let window,
          window.isVisible,
          window.frame.contains(mouseLocation) else {
      return false
    }
    return true
  }

  private func updateSizeIndicator(for rect: CGRect, measuredSize: CGSize? = nil) {
    let displayedSize = measuredSize ?? rect.size
    let sizeText = "\(Int(displayedSize.width))\n\(Int(displayedSize.height))"
    let attributes = coordinateTextAttributes
    let textSize: CGSize
    // Assigning `CATextLayer.string` re-rasterizes the text even when unchanged, and
    // this runs per pointer tick — so measure and re-assign only on actual changes.
    let textChanged = sizeText != lastSizeIndicatorText
    if textChanged {
      textSize = multiLineTextSize(sizeText, attributes: attributes)
      lastSizeIndicatorText = sizeText
      lastSizeIndicatorTextSize = textSize
    } else {
      textSize = lastSizeIndicatorTextSize
    }

    let point = currentMousePosition
    let offset: CGFloat = 12
    var textRect = CGRect(
      x: point.x + offset,
      y: point.y - textSize.height - 4,
      width: textSize.width,
      height: textSize.height
    )

    if textRect.maxX > bounds.maxX {
      textRect.origin.x = point.x - textSize.width - offset
    }
    if textRect.minY < bounds.minY {
      textRect.origin.y = point.y + offset
    }

    updateTextLayerScales()
    sizeIndicatorBackgroundLayer.frame = textRect.insetBy(dx: -4, dy: -2)
    sizeIndicatorBackgroundLayer.isHidden = false

    if textChanged {
      sizeIndicatorTextLayer.string = sizeText
    }
    sizeIndicatorTextLayer.frame = textRect
    sizeIndicatorTextLayer.isHidden = false
  }

  private func updateCoordinateIndicator(at point: CGPoint) {
    // While the magnifier is active, its own panel shows coordinates (see
    // `AreaSelectionMagnifier.showsCoordinatesInPanel`) — matching screenshot-and-annotate,
    // which has no indicator of its own and relies on that panel exclusively. Showing this
    // indicator too would just duplicate it, so this one stands down and leaves the panel as
    // the single source once the magnifier takes over.
    guard isMouseOver, interactionMode == .manualRegion, !hasVisibleSelectionRect,
          magnifier.zoom <= 1.0 else {
      hideSizeIndicator()
      return
    }

    let localX = Int(point.x)
    let localY = Int(bounds.height - point.y)
    let text = "\(localX)\n\(localY)"

    let attributes = coordinateTextAttributes
    let textSize: CGSize
    // Same per-tick re-raster guard as `updateSizeIndicator` (shared layer + cache).
    let textChanged = text != lastSizeIndicatorText
    if textChanged {
      textSize = multiLineTextSize(text, attributes: attributes)
      lastSizeIndicatorText = text
      lastSizeIndicatorTextSize = textSize
    } else {
      textSize = lastSizeIndicatorTextSize
    }

    let offset: CGFloat = 12
    var textRect = CGRect(
      x: point.x + offset,
      y: point.y - textSize.height - 4,
      width: textSize.width,
      height: textSize.height
    )

    if textRect.maxX > bounds.maxX {
      textRect.origin.x = point.x - textSize.width - offset
    }
    if textRect.minY < bounds.minY {
      textRect.origin.y = point.y + offset
    }

    updateTextLayerScales()
    sizeIndicatorBackgroundLayer.frame = textRect.insetBy(dx: -4, dy: -2)
    sizeIndicatorBackgroundLayer.isHidden = false

    if textChanged {
      sizeIndicatorTextLayer.string = text
    }
    sizeIndicatorTextLayer.frame = textRect
    sizeIndicatorTextLayer.isHidden = false
  }

  private func updateModeHint() {
    if selectionMode == .recording {
      showModeHint(recordingModeHint)
      return
    }

    guard allowsApplicationWindowSelection else {
      modeHintBackgroundLayer.isHidden = true
      modeHintTextLayer.isHidden = true
      return
    }

    // Auto-detection already surfaces window selection via hover — the "press A" prompt would
    // be misleading now that the shortcut isn't needed to see it.
    if interactionMode == .manualRegion, isAutoWindowDetectionActive {
      modeHintBackgroundLayer.isHidden = true
      modeHintTextLayer.isHidden = true
      return
    }

    let shortcut: CaptureOverlayShortcut? = switch selectionMode {
    case .screenshot, .scrollingCapture:
      CaptureOverlayShortcutSettings.applicationCaptureShortcut
    case .recording:
      CaptureOverlayShortcutSettings.recordingApplicationCaptureShortcut
    }

    guard let shortcut, !shortcut.isIndependent else {
      modeHintBackgroundLayer.isHidden = true
      modeHintTextLayer.isHidden = true
      return
    }

    let hint = interactionMode == .manualRegion
      ? L10n.ScreenCapture.applicationModeHint(shortcut.displayString)
      : L10n.ScreenCapture.manualModeHint(shortcut.displayString)
    showModeHint(hint)
  }

  /// Recording hint, one segment per available action. The window segment is dropped when
  /// window selection is unavailable or its shortcut is independent. With auto-detection on
  /// in manual-region mode the whole hint hides, as in screenshots: a click there selects the
  /// hovered window, so "Click for full screen" would be false.
  private var recordingModeHint: String? {
    let windowShortcut: String? = if allowsApplicationWindowSelection,
                                     let shortcut = CaptureOverlayShortcutSettings.recordingApplicationCaptureShortcut,
                                     !shortcut.isIndependent {
      shortcut.displayString
    } else {
      nil
    }
    let segments: [String?]
    switch interactionMode {
    case .manualRegion:
      guard !isAutoWindowDetectionActive else { return nil }
      segments = [
        L10n.ScreenCapture.recordingClickFullScreenHint,
        L10n.ScreenCapture.recordingEnterDisplayHint,
        windowShortcut.map(L10n.ScreenCapture.recordingWindowHint),
      ]
    case .applicationWindow:
      segments = [
        windowShortcut.map(L10n.ScreenCapture.manualModeHint),
        L10n.ScreenCapture.recordingEnterDisplayHint,
      ]
    case .fullDisplay:
      segments = [
        L10n.ScreenCapture.recordingClickDisplayHint,
        L10n.ScreenCapture.recordingEnterAreaHint,
      ]
    }
    return segments.compactMap(\.self).joined(separator: " · ")
  }

  private func showModeHint(_ hint: String?) {
    guard let hint, !hint.isEmpty else {
      modeHintBackgroundLayer.isHidden = true
      modeHintTextLayer.isHidden = true
      return
    }
    let attributes = overlayTextAttributes
    let hintSize = hint.size(withAttributes: attributes)
    let padding = NSEdgeInsets(top: 6, left: 10, bottom: 6, right: 10)
    let backgroundRect = CGRect(
      x: (bounds.width - hintSize.width) / 2 - padding.left,
      y: 24,
      width: hintSize.width + padding.left + padding.right,
      height: hintSize.height + padding.top + padding.bottom
    )

    updateTextLayerScales()
    modeHintBackgroundLayer.frame = backgroundRect
    modeHintBackgroundLayer.isHidden = false
    modeHintTextLayer.string = hint
    modeHintTextLayer.frame = CGRect(
      x: backgroundRect.minX + padding.left,
      y: backgroundRect.minY + padding.bottom - 1,
      width: hintSize.width,
      height: hintSize.height
    )
    modeHintTextLayer.isHidden = false
  }

  func setAllowsApplicationWindowSelection(_ allowsApplicationWindowSelection: Bool) {
    self.allowsApplicationWindowSelection = allowsApplicationWindowSelection
    updateModeHint()
  }

  func setInteractionMode(
    _ interactionMode: AreaSelectionInteractionMode,
    resetSelection: Bool = true
  ) {
    self.interactionMode = interactionMode
    if resetSelection {
      self.resetSelection()
    } else {
      refreshInteractionState()
    }
    refreshActiveCursor()
    updateModeHint()
  }

  func renderManualSelection(screenRect: CGRect?, currentScreenPoint: CGPoint?) {
    guard interactionMode == .manualRegion else { return }

    let pointerIsOverView = isMouseOver
    guard AreaSelectionRenderGate.shouldRender(
      hasContentOnScreen: hasManualSelectionContentOnScreen,
      pointerIsOverView: pointerIsOverView,
      selectionIntersectsView: screenRect.map { !convertToLocalRect($0).intersection(bounds).isEmpty } ?? false
    ) else { return }
    defer { hasManualSelectionContentOnScreen = hasVisibleSelectionRect || pointerIsOverView }

    let localCurrentPoint: CGPoint?
    if let currentScreenPoint, let window {
      let pointInWindow = window.convertPoint(fromScreen: currentScreenPoint)
      localCurrentPoint = convert(pointInWindow, from: nil)
      currentMousePosition = localCurrentPoint ?? currentMousePosition
    } else {
      localCurrentPoint = nil
    }

    if magnifier.zoom > 1.0 {
      updateMagnifier(at: currentMousePosition)
    }

    // Keep the drawn cursor proxy glued to the pointer during drags (passthrough only;
    // no-op otherwise). Hover updates position it via `handlePrimaryMouseMoved`.
    updateCursorProxy()

    guard let screenRect, !screenRect.isEmpty else {
      // Backdrop recaptures land here while the user is only hovering. The highlight belongs to
      // the hover, so redraw it: clearing it would flash the window until the next mouse move.
      if !isSelecting, hasAutoDetectedHoverTarget {
        hasVisibleSelectionRect = false
        updateApplicationSelectionLayers()
        return
      }
      CATransaction.begin()
      CATransaction.setDisableActions(true)
      hasVisibleSelectionRect = false
      selectionBorderLayer.isHidden = true
      dimLayer.mask = nil
      insideSelectionOverlayLayer.isHidden = true
      crosshairIndicatorLayer.isHidden = true
      if selectionEnabled {
        // No drag point: fall back to the fresh mouse location so the coordinate
        // indicator survives re-renders triggered before the first mouse move
        // (e.g. an async backdrop landing right after the session starts, or the
        // mouseDown that begins a selection before the first drag movement).
        updateCoordinateIndicator(at: localCurrentPoint ?? currentLocalMousePoint())
      } else {
        hideSizeIndicator()
      }
      CATransaction.commit()
      return
    }

    let localRect = convertToLocalRect(screenRect).intersection(bounds)
    let showsCurrentPointer = localCurrentPoint.map { bounds.contains($0) } == true

    CATransaction.begin()
    CATransaction.setDisableActions(true)
    hasVisibleSelectionRect = !localRect.isEmpty
    horizontalCrosshairLayer.isHidden = true
    verticalCrosshairLayer.isHidden = true
    crosshairIndicatorLayer.isHidden = true

    if localRect.isEmpty {
      selectionBorderLayer.isHidden = true
      dimLayer.mask = nil
      insideSelectionOverlayLayer.isHidden = true
      hideSizeIndicator()
    } else {
      selectionBorderLayer.isHidden = false
      selectionBorderLayer.path = CGPath(rect: localRect, transform: nil)
      if showSelectionAreaOverlay {
        updateDimLayerMask(for: localRect)
        insideSelectionOverlayLayer.isHidden = true
      } else {
        dimLayer.mask = nil
        insideSelectionOverlayLayer.path = CGPath(rect: localRect, transform: nil)
        updateInsideOverlayAppearance(for: localRect)
        insideSelectionOverlayLayer.isHidden = false
      }
      if showsCurrentPointer {
        updateSizeIndicator(for: localRect, measuredSize: screenRect.size)
      } else {
        hideSizeIndicator()
      }
    }
    CATransaction.commit()
  }

  func setWindowSelectionSnapshot(_ windowSelectionSnapshot: WindowSelectionSnapshot?) {
    self.windowSelectionSnapshot = windowSelectionSnapshot
    if interactionMode == .applicationWindow {
      refreshInteractionState()
    }
  }

  func setRetainedMenuBarPopoverCaptures(_ captures: [ImmediateMenuBarPopoverCapture]) {
    retainedMenuBarPopoverCaptures = Dictionary(
      uniqueKeysWithValues: captures.map { ($0.target.windowID, $0) }
    )
    // Hide every retained crop until the controller has performed its post-activation
    // WindowServer liveness check.
    retainedMenuBarPopoverWindowIDsStillOnScreen = Set(retainedMenuBarPopoverCaptures.keys)
    updateRetainedMenuBarPopoverLayers()
  }

  func setRetainedMenuBarPopoverWindowIDsStillOnScreen(_ windowIDs: Set<CGWindowID>) {
    retainedMenuBarPopoverWindowIDsStillOnScreen = windowIDs
    updateRetainedMenuBarPopoverLayers()
  }

  private func updateRetainedMenuBarPopoverLayers() {
    guard let rootLayer = layer, let window, let displayID = window.screen?.displayID else { return }

    let capturesForDisplay = retainedMenuBarPopoverCaptures.values.filter {
      $0.target.displayID == displayID
    }
    let captureIDs = Set(capturesForDisplay.map(\.target.windowID))
    for windowID in retainedMenuBarPopoverLayers.keys.filter({ !captureIDs.contains($0) }) {
      retainedMenuBarPopoverLayers[windowID]?.removeFromSuperlayer()
      retainedMenuBarPopoverLayers[windowID] = nil
    }

    CATransaction.begin()
    CATransaction.setDisableActions(true)
    for capture in capturesForDisplay {
      let popoverLayer: CALayer
      if let existing = retainedMenuBarPopoverLayers[capture.target.windowID] {
        popoverLayer = existing
      } else {
        let created = CALayer()
        created.contentsGravity = .resize
        created.actions = disabledActions
        rootLayer.insertSublayer(created, above: snapshotLayer)
        retainedMenuBarPopoverLayers[capture.target.windowID] = created
        popoverLayer = created
      }
      popoverLayer.frame = convertToLocalRect(capture.target.frame).intersection(bounds)
      popoverLayer.contents = capture.image
      popoverLayer.contentsScale = capture.scaleFactor
      popoverLayer.isHidden = !WindowCaptureSelectionPolicy.shouldShowRetainedMenuBarPopover(
        isWindowStillOnScreen: retainedMenuBarPopoverWindowIDsStillOnScreen.contains(capture.target.windowID)
      )
    }
    CATransaction.commit()
  }

  private func refreshInteractionState() {
    hoveredPanel = nil
    pressedPanel = nil
    switch interactionMode {
    case .manualRegion:
      hoveredWindowCandidate = nil
      dimLayer.mask = nil
      if !isSelecting {
        selectionBorderLayer.isHidden = true
        updateCrosshairLayers()
      }
    case .applicationWindow:
      refreshWindowHover()
    case .fullDisplay:
      hoveredWindowCandidate = nil
      hideMagnifier()
      renderFullDisplayHighlight()
    }
  }

  func setFullDisplayHighlighted(_ highlighted: Bool) {
    isFullDisplayHighlighted = highlighted
    guard interactionMode == .fullDisplay else { return }
    renderFullDisplayHighlight()
  }

  /// `.fullDisplay` rendering: the highlighted display gets the selection border around its
  /// whole bounds with no dim; every other display stays fully dimmed. The magnifier and the
  /// coordinate bubble describe a point, so they stay hidden in this mode.
  private func renderFullDisplayHighlight() {
    let inset = selectionBorderWidth / 2
    renderHighlight(localRect: isFullDisplayHighlighted ? bounds.insetBy(dx: inset, dy: inset) : nil)
  }

  private func refreshWindowHover() {
    guard selectionEnabled, interactionMode == .applicationWindow else {
      hoveredWindowCandidate = nil
      updateApplicationSelectionLayers()
      return
    }
    let localPoint: CGPoint
    if let window {
      let mouseLocationInWindow = window.convertPoint(fromScreen: NSEvent.mouseLocation)
      localPoint = convert(mouseLocationInWindow, from: nil)
    } else {
      localPoint = currentMousePosition
    }
    updateWindowHover(at: localPoint)
  }

  /// AppKit global screen coordinates (bottom-left origin) to Quartz global coordinates
  /// (top-left origin, what `CGEvent.location` and `SmartElementQueryService.updateLocation`
  /// use) — a self-inverse flip against the main display's height.
  private func quartzGlobalPoint(fromAppKitScreenPoint point: CGPoint) -> CGPoint {
    let mainScreenHeight = NSScreen.screens.first(where: { $0.displayID == CGMainDisplayID() })?.frame.height
      ?? CGDisplayBounds(CGMainDisplayID()).height
    return CGPoint(x: point.x, y: mainScreenHeight - point.y)
  }

  private func updateWindowHover(at point: CGPoint) {
    currentMousePosition = point
    guard let window else {
      hoveredWindowCandidate = nil
      if interactionMode == .applicationWindow {
        updateApplicationSelectionLayers()
      }
      return
    }
    // Convert the already-live `point` the caller just measured, rather than re-reading
    // `NSEvent.mouseLocation` independently: live-passthrough capture's `CGEvent` tap consumes
    // every mouse-moved event for its own hover tracking, so `NSEvent.mouseLocation` stops
    // advancing while it's active and stays frozen at the session-start position — `point` is
    // always live because it comes from whichever source (a real mouse-moved event, or the
    // tap's own tracked position under passthrough) the caller already resolved correctly.
    #if DEBUG
      let screenPoint = testMouseLocationOverride ?? window.convertPoint(toScreen: convert(point, to: nil))
    #else
      let screenPoint = window.convertPoint(toScreen: convert(point, to: nil))
    #endif
    hoveredWindowCandidate = windowSelectionSnapshot?.hitTest(at: screenPoint)
    // Auto-detection also layers in element-level detection (a button, a popup, an element
    // inside a browser page) on top of the whole-window highlight above — kick off the
    // (debounced, backgrounded) AX query here; the result arrives later via
    // `smartElementCancellable` and re-renders once it does. Scoped to auto-detection only:
    // the explicit "A" toggle mode is for selecting a whole window on purpose.
    if isAutoElementDetectionActive, interactionMode == .manualRegion {
      // `updateLocation(_:pid:)`, not `updateMouseLocation(pid:)`: the latter internally
      // re-reads `CGEvent(source: nil)?.location`, which goes stale under live-passthrough
      // capture (see its doc comment) — `screenPoint` above is already the correct, live
      // position (it's what window-level hit-testing uses), just in AppKit's bottom-left
      // origin instead of the top-left origin `CGEvent.location` uses.
      SmartElementQueryService.shared.updateLocation(
        quartzGlobalPoint(fromAppKitScreenPoint: screenPoint),
        pid: hoveredWindowCandidate?.target.ownerPID
      )
    }
    if interactionMode == .applicationWindow {
      updateApplicationSelectionLayers()
    }
  }

  /// Prefer a specific Accessibility element (e.g. a button) to a panel.
  /// A browser may expose one large element for the entire canvas.
  private var highlightedElement: CGRect? {
    let element = isAutoElementDetectionActive ? hoveredSmartElementRect.map(convertToLocalRect) : nil
    guard let panel = hoveredPanel, interactionMode == .manualRegion else { return element }
    if let element, element.contains(currentMousePosition), panel.contains(element) { return element }
    return panel
  }

  private func updateApplicationSelectionLayers() {
    let highlight = highlightedElement ?? hoveredWindowCandidate.map { convertToLocalRect($0.target.frame) }
    renderHighlight(localRect: highlight?.intersection(bounds))
  }

  /// Draw the selection border and dim cutout around `localRect`, or clear them when `nil`.
  /// Shared by window/element highlighting and the `.fullDisplay` whole-display highlight.
  private func renderHighlight(localRect: CGRect?) {
    CATransaction.begin()
    CATransaction.setDisableActions(true)

    crosshairIndicatorLayer.isHidden = true
    horizontalCrosshairLayer.isHidden = true
    verticalCrosshairLayer.isHidden = true
    hideSizeIndicator()

    if let localRect {
      if localRect.isEmpty {
        selectionBorderLayer.isHidden = true
        dimLayer.mask = nil
        insideSelectionOverlayLayer.isHidden = true
      } else {
        selectionBorderLayer.isHidden = false
        selectionBorderLayer.path = CGPath(rect: localRect, transform: nil)
        if showSelectionAreaOverlay {
          updateDimLayerMask(for: localRect)
          insideSelectionOverlayLayer.isHidden = true
        } else {
          dimLayer.mask = nil
          insideSelectionOverlayLayer.path = CGPath(rect: localRect, transform: nil)
          updateInsideOverlayAppearance(for: localRect)
          insideSelectionOverlayLayer.isHidden = false
        }
      }
    } else {
      selectionBorderLayer.isHidden = true
      dimLayer.mask = nil
      insideSelectionOverlayLayer.isHidden = true
    }

    CATransaction.commit()
    updateModeHint()
  }

  private func convertToLocalRect(_ screenRect: CGRect) -> CGRect {
    guard let window else { return screenRect }
    return CGRect(
      x: screenRect.origin.x - window.frame.origin.x,
      y: screenRect.origin.y - window.frame.origin.y,
      width: screenRect.width,
      height: screenRect.height
    )
  }

  // MARK: - Mouse Events

  override func mouseDown(with event: NSEvent) {
    guard !isLivePassthroughInput else { return }
    handlePrimaryMouseDown(at: convert(event.locationInWindow, from: nil))
  }

  override func mouseDragged(with event: NSEvent) {
    guard !isLivePassthroughInput else { return }
    handlePrimaryMouseDragged(at: convert(event.locationInWindow, from: nil))
  }

  override func mouseUp(with event: NSEvent) {
    guard !isLivePassthroughInput else { return }
    handlePrimaryMouseUp(at: convert(event.locationInWindow, from: nil))
  }

  override func mouseMoved(with event: NSEvent) {
    guard !isLivePassthroughInput else { return }
    handlePrimaryMouseMoved(at: convert(event.locationInWindow, from: nil))
  }

  override func rightMouseDown(with _: NSEvent) {
    guard !isLivePassthroughInput else { return }
    delegate?.overlayViewDidCancel(self)
  }

  // MARK: - Live Passthrough Input

  /// Feed a pointer event from the capture event tap (live-passthrough sessions only).
  /// `screenPoint` is in AppKit global coordinates; the shared point-based handlers keep
  /// tap-driven input on the exact same code path as the window-event fallback.
  func handleLivePassthroughMouseDown(atScreenPoint screenPoint: CGPoint) {
    guard isLivePassthroughInput, let localPoint = localPoint(fromScreenPoint: screenPoint) else { return }
    hasLivePassthroughPointerPosition = true
    handlePrimaryMouseDown(at: localPoint)
  }

  func handleLivePassthroughMouseDragged(atScreenPoint screenPoint: CGPoint) {
    guard isLivePassthroughInput, let localPoint = localPoint(fromScreenPoint: screenPoint) else { return }
    hasLivePassthroughPointerPosition = true
    handlePrimaryMouseDragged(at: localPoint)
  }

  func handleLivePassthroughMouseUp(atScreenPoint screenPoint: CGPoint) {
    guard isLivePassthroughInput, let localPoint = localPoint(fromScreenPoint: screenPoint) else { return }
    hasLivePassthroughPointerPosition = true
    handlePrimaryMouseUp(at: localPoint)
  }

  func handleLivePassthroughMouseMoved(atScreenPoint screenPoint: CGPoint) {
    guard isLivePassthroughInput, let localPoint = localPoint(fromScreenPoint: screenPoint) else { return }
    hasLivePassthroughPointerPosition = true
    handlePrimaryMouseMoved(at: localPoint)
  }

  /// True while a press is parked, not yet resolved as a click or a drag.
  var hasPendingClick: Bool {
    pendingWindowDetectionStartPoint != nil
  }

  /// Feed a drag the window server delivered to another app instead of this overlay (see
  /// `AreaSelectionController.pendingClickGlobalMonitor`). Only acts on a parked press.
  func handleUndeliveredMouseDragged(atScreenPoint screenPoint: CGPoint) {
    guard !isLivePassthroughInput, hasPendingClick,
          let localPoint = localPoint(fromScreenPoint: screenPoint) else { return }
    handlePrimaryMouseDragged(at: localPoint)
  }

  /// Release counterpart of `handleUndeliveredMouseDragged(atScreenPoint:)`.
  func handleUndeliveredMouseUp(atScreenPoint screenPoint: CGPoint) {
    guard !isLivePassthroughInput, hasPendingClick,
          let localPoint = localPoint(fromScreenPoint: screenPoint) else { return }
    handlePrimaryMouseUp(at: localPoint)
  }

  private func localPoint(fromScreenPoint screenPoint: CGPoint) -> CGPoint? {
    guard let window else { return nil }
    return convert(window.convertPoint(fromScreen: screenPoint), from: nil)
  }

  // MARK: - Shared Mouse Handling

  private func handlePrimaryMouseDown(at point: CGPoint) {
    currentMousePosition = point
    if let areaWindow = window as? AreaSelectionWindow {
      DiagnosticLogger.shared.log(
        .debug,
        .capture,
        "Area selection mouseDown received",
        context: [
          "displayID": "\(areaWindow.displayID.map(String.init(describing:)) ?? "nil")",
          "selectionEnabled": "\(selectionEnabled)",
          "point": "\(point)",
          "interactionMode": "\(interactionMode)",
        ]
      )
    }
    delegate?.overlayViewDidRequestDisplayActivation(self)
    guard selectionEnabled else {
      if interactionMode == .manualRegion {
        pendingSelectionStartPoint = point
        // Backdrop snapshot is still being prepared for this display. Ask the controller to
        // enable live-fallback selection so the click isn't silently dropped if the user
        // releases before the snapshot arrives. The lazy snapshot continues in the background
        // and will replace the live view via applyBackdrop() once ready.
        delegate?.overlayViewDidRequestImmediateManualSelection(self)
      }
      return
    }
    applyActiveCursor()
    switch interactionMode {
    case .manualRegion:
      pressedPanel = hoveredPanel?.contains(point) == true && !NSEvent.modifierFlags.contains(.command)
        ? highlightedElement : nil
      if pressedPanel != nil || selectionMode == .recording
          || (isAutoWindowDetectionActive && hoveredWindowCandidate != nil) {
        // Don't commit to a manual drag yet — the gesture might turn out to be a click (on the
        // hovered window, or in recording on the whole display) instead.
        // `handlePrimaryMouseDragged` resolves it once it clears the drag threshold;
        // `handlePrimaryMouseUp` resolves it if it never does.
        pendingWindowDetectionStartPoint = point
      } else {
        isSelecting = true
        delegate?.overlayView(self, manualSelectionBeganAt: point)
      }
    case .applicationWindow:
      updateWindowHover(at: point)
    case .fullDisplay:
      // Resolved on mouseUp; there is no rectangle to start. Parked so the controller can
      // still forward a release that bypasses this overlay.
      pendingWindowDetectionStartPoint = point
    }
  }

  private func handlePrimaryMouseDragged(at point: CGPoint) {
    currentMousePosition = point
    delegate?.overlayViewDidRequestDisplayActivation(self)
    guard selectionEnabled else {
      if pendingSelectionStartPoint != nil {
        currentMousePosition = point
      }
      return
    }
    applyActiveCursor()
    switch interactionMode {
    case .manualRegion:
      if let pendingStart = pendingWindowDetectionStartPoint {
        let distance = hypot(point.x - pendingStart.x, point.y - pendingStart.y)
        guard distance >= windowDetectionDragThreshold else {
          // Still within the click/drag ambiguity window — keep tracking whatever window is
          // under the cursor so the highlight follows the (still not-yet-a-drag) pointer.
          // Recording parks every press, so without auto-detection there is no window
          // highlight to follow.
          if isAutoWindowDetectionActive {
            updateWindowHover(at: point)
            updateApplicationSelectionLayers()
          }
          return
        }
        // Crossed the threshold: this is a drag, not a click. Replay it as a manual selection
        // starting from the original mouseDown point so the drawn rect matches what the user
        // actually dragged.
        pendingWindowDetectionStartPoint = nil
        pressedPanel = nil
        hoveredPanel = nil
        isSelecting = true
        delegate?.overlayView(self, manualSelectionBeganAt: pendingStart)
        delegate?.overlayView(self, manualSelectionChangedTo: point)
        updateMagnifier(at: point)
        return
      }
      guard isSelecting else { return }
      delegate?.overlayView(self, manualSelectionChangedTo: point)
      updateMagnifier(at: point)
    case .applicationWindow:
      updateWindowHover(at: point)
    case .fullDisplay:
      // Drags are ignored; the release selects the display under the pointer.
      break
    }
  }

  private func handlePrimaryMouseUp(at point: CGPoint) {
    currentMousePosition = point
    delegate?.overlayViewDidRequestDisplayActivation(self)
    guard selectionEnabled else {
      pendingSelectionStartPoint = nil
      return
    }

    switch interactionMode {
    case .manualRegion:
      if pendingWindowDetectionStartPoint != nil {
        // Released before crossing the drag threshold: treat it as a click rather than an
        // (empty, sub-threshold) manual region. With auto-detection on, the click selects the
        // hovered element or window; otherwise (recording only) it selects the whole display.
        pendingWindowDetectionStartPoint = nil
        if let target = pressedPanel {
          pressedPanel = nil
          if target.contains(point), !NSEvent.modifierFlags.contains(.command) {
            delegate?.overlayView(self, didSelectRect: target)
          }
          return
        }
        if isAutoWindowDetectionActive {
          updateWindowHover(at: point)
        }
        let resolution = RecordingDisplaySelectionLogic.clickResolution(
          hasHoveredElement: isAutoElementDetectionActive && hoveredSmartElementRect != nil,
          hasHoveredWindow: hoveredWindowCandidate != nil,
          autoDetect: isAutoWindowDetectionActive
        )
        switch resolution {
        case .element:
          if let hoveredSmartElementRect {
            delegate?.overlayView(self, didSelectRect: convertToLocalRect(hoveredSmartElementRect))
          }
        case .window:
          if let hoveredWindowCandidate {
            delegate?.overlayView(self, didSelectWindow: hoveredWindowCandidate.target)
          }
        case .display:
          if selectionMode == .recording {
            delegate?.overlayView(self, didSelectDisplayAt: point)
          }
        }
        return
      }
      guard isSelecting else { return }
      isSelecting = false

      delegate?.overlayView(self, manualSelectionEndedAt: point)
    case .applicationWindow:
      updateWindowHover(at: point)
      if let hoveredWindowCandidate {
        delegate?.overlayView(self, didSelectWindow: hoveredWindowCandidate.target)
      }
    case .fullDisplay:
      pendingWindowDetectionStartPoint = nil
      delegate?.overlayView(self, didSelectDisplayAt: point)
    }
  }

  private func handlePrimaryMouseMoved(at point: CGPoint) {
    currentMousePosition = point
    delegate?.overlayViewDidRequestDisplayActivation(self)
    applyActiveCursor()
    updateCoordinateIndicator(at: point)
    updateCursorProxy()
    guard selectionEnabled else { return }
    switch interactionMode {
    case .manualRegion:
      if !isSelecting {
        updateMagnifier(at: point)
        if isAutoWindowDetectionActive { updateWindowHover(at: point) }
        refreshManualHover(at: point)
      }
    case .applicationWindow:
      updateWindowHover(at: point)
    case .fullDisplay:
      // The controller's pointer-tracking tick moves the highlight between displays.
      break
    }
  }

  private var activeCursor: NSCursor {
    switch interactionMode {
    case .manualRegion:
      return showSelectionAreaOverlay ? NSCursor.vectorScreenshotCrosshairLight : NSCursor
        .vectorScreenshotCrosshairHighContrast
    case .applicationWindow:
      guard selectionEnabled else { return .arrow }
      return NSCursor.applicationWindowCursor
    case .fullDisplay:
      // No region is drawn in this mode, so no crosshair.
      return .pointingHand
    }
  }

  /// Whether hovering in `.manualRegion` mode should preview the window under the cursor —
  /// the preference is meaningless unless this session actually has window-selection data to
  /// hit-test against (`allowsApplicationWindowSelection`, set from `applicationConfiguration`).
  private var isAutoWindowDetectionActive: Bool {
    autoDetectWindowUnderCursor && allowsApplicationWindowSelection
  }

  /// Whether the finer-grained AX element highlight (see `hoveredSmartElementRect`) should
  /// layer on top of the whole-window one above.
  private var isAutoElementDetectionActive: Bool {
    isAutoWindowDetectionActive && autoDetectElementUnderCursor
  }

  /// Whether auto-detection currently highlights a window or element under the cursor.
  private var hasAutoDetectedHoverTarget: Bool {
    hoveredPanel != nil || (isAutoWindowDetectionActive && hoveredWindowCandidate != nil)
      || (isAutoElementDetectionActive && hoveredSmartElementRect != nil)
  }

  var isManualSelectionInProgress: Bool {
    interactionMode == .manualRegion && isSelecting
  }
}

// MARK: - Recreated macOS Crosshair Cursors

extension NSCursor {
  static var vectorScreenshotCrosshairHighContrast: NSCursor = {
    let size = NSSize(width: 32, height: 32)
    let image = NSImage(size: size)
    image.isTemplate = false

    image.lockFocus()
    NSColor.clear.set()
    NSRect(origin: .zero, size: size).fill()

    let verticalPath = NSBezierPath()
    // Bottom segment (y: 5 to 16)
    verticalPath.move(to: NSPoint(x: 15.5, y: 5))
    verticalPath.line(to: NSPoint(x: 15.5, y: 16))
    // Top segment (y: 17 to 28)
    verticalPath.move(to: NSPoint(x: 15.5, y: 17))
    verticalPath.line(to: NSPoint(x: 15.5, y: 28))

    let horizontalPath = NSBezierPath()
    // Left segment (x: 4 to 15)
    horizontalPath.move(to: NSPoint(x: 4, y: 16.5))
    horizontalPath.line(to: NSPoint(x: 15, y: 16.5))
    // Right segment (x: 16 to 27)
    horizontalPath.move(to: NSPoint(x: 16, y: 16.5))
    horizontalPath.line(to: NSPoint(x: 27, y: 16.5))

    let circleRect = NSRect(x: 9.5, y: 10.5, width: 12.0, height: 12.0)
    let circlePath = NSBezierPath(ovalIn: circleRect)

    // Circle fill (no shadow) - black with alpha 0.15 matching native A=38
    NSColor.black.withAlphaComponent(0.15).setFill()
    circlePath.fill()

    // Configure white shadow for high contrast on dark backgrounds
    let shadow = NSShadow()
    shadow.shadowColor = NSColor.white.withAlphaComponent(0.65)
    shadow.shadowOffset = .zero
    shadow.shadowBlurRadius = 1.5

    NSGraphicsContext.current?.saveGraphicsState()
    shadow.set()

    // Draw dark core lines (width 1.0) with shadow - white 0.20, alpha 0.85 matching native (51,51,51,217)
    let lineColor = NSColor(white: 0.20, alpha: 0.85)
    lineColor.setStroke()
    verticalPath.lineWidth = 1.0
    verticalPath.stroke()
    horizontalPath.lineWidth = 1.0
    horizontalPath.stroke()

    // Circle dark stroke - black with alpha 0.32 matching native A=81
    NSColor.black.withAlphaComponent(0.32).setStroke()
    circlePath.lineWidth = 1.0
    circlePath.stroke()

    NSGraphicsContext.current?.restoreGraphicsState()

    image.unlockFocus()
    return NSCursor(image: image, hotSpot: NSPoint(x: 15, y: 15))
  }()

  static var vectorScreenshotCrosshairLight: NSCursor = {
    let size = NSSize(width: 32, height: 32)
    let image = NSImage(size: size)
    image.isTemplate = false

    image.lockFocus()
    NSColor.clear.set()
    NSRect(origin: .zero, size: size).fill()

    let verticalPath = NSBezierPath()
    // Bottom segment (y: 5 to 16)
    verticalPath.move(to: NSPoint(x: 15.5, y: 5))
    verticalPath.line(to: NSPoint(x: 15.5, y: 16))
    // Top segment (y: 17 to 28)
    verticalPath.move(to: NSPoint(x: 15.5, y: 17))
    verticalPath.line(to: NSPoint(x: 15.5, y: 28))

    let horizontalPath = NSBezierPath()
    // Left segment (x: 4 to 15)
    horizontalPath.move(to: NSPoint(x: 4, y: 16.5))
    horizontalPath.line(to: NSPoint(x: 15, y: 16.5))
    // Right segment (x: 16 to 27)
    horizontalPath.move(to: NSPoint(x: 16, y: 16.5))
    horizontalPath.line(to: NSPoint(x: 27, y: 16.5))

    let circleRect = NSRect(x: 9.5, y: 10.5, width: 12.0, height: 12.0)
    let circlePath = NSBezierPath(ovalIn: circleRect)

    let lightColor = NSColor.white

    // Circle fill (no shadow)
    lightColor.withAlphaComponent(0.15).setFill()
    circlePath.fill()

    // Configure black shadow for white lines
    let shadow = NSShadow()
    shadow.shadowColor = NSColor.black.withAlphaComponent(0.35)
    shadow.shadowOffset = NSSize(width: 0, height: -1.0)
    shadow.shadowBlurRadius = 1.0

    NSGraphicsContext.current?.saveGraphicsState()
    shadow.set()

    // Draw clean single light-colored line with shadow
    lightColor.withAlphaComponent(0.85).setStroke()
    verticalPath.lineWidth = 1.0
    verticalPath.stroke()
    horizontalPath.lineWidth = 1.0
    horizontalPath.stroke()

    // Circle stroke - white with alpha 0.30 matching native A=81 proportion
    lightColor.withAlphaComponent(0.30).setStroke()
    circlePath.lineWidth = 1.0
    circlePath.stroke()

    NSGraphicsContext.current?.restoreGraphicsState()

    image.unlockFocus()
    return NSCursor(image: image, hotSpot: NSPoint(x: 15, y: 15))
  }()

  static var applicationWindowCursor: NSCursor = {
    let pointSize: CGFloat = 16
    let baseConfig = NSImage.SymbolConfiguration(pointSize: pointSize, weight: .semibold)
    let whiteConfig = baseConfig.applying(
      NSImage.SymbolConfiguration(paletteColors: [.white])
    )
    let blackConfig = baseConfig.applying(
      NSImage.SymbolConfiguration(paletteColors: [.black])
    )

    guard
      let whiteSymbol = NSImage(systemSymbolName: "camera.fill", accessibilityDescription: nil)?
      .withSymbolConfiguration(whiteConfig),
      let blackSymbol = NSImage(systemSymbolName: "camera.fill", accessibilityDescription: nil)?
      .withSymbolConfiguration(blackConfig)
    else {
      return .pointingHand
    }

    let padding: CGFloat = 5
    let canvasSize = NSSize(
      width: whiteSymbol.size.width + padding * 2,
      height: whiteSymbol.size.height + padding * 2
    )
    let composed = NSImage(size: canvasSize)
    composed.lockFocus()

    // Stamp the black symbol at 1px offsets around the center to form a dark
    // outline halo. This guarantees contrast against both bright and dark
    // window backgrounds without relying on a soft shadow that can wash out
    // against pure white.
    let haloOffsets: [(CGFloat, CGFloat)] = [
      (-1, 0), (1, 0), (0, -1), (0, 1),
      (-1, -1), (1, -1), (-1, 1), (1, 1),
    ]
    for (dx, dy) in haloOffsets {
      blackSymbol.draw(
        at: NSPoint(x: padding + dx, y: padding + dy),
        from: .zero,
        operation: .sourceOver,
        fraction: 1.0
      )
    }

    whiteSymbol.draw(
      at: NSPoint(x: padding, y: padding),
      from: .zero,
      operation: .sourceOver,
      fraction: 1.0
    )

    composed.unlockFocus()

    return NSCursor(
      image: composed,
      hotSpot: NSPoint(x: canvasSize.width / 2, y: canvasSize.height / 2)
    )
  }()
}
