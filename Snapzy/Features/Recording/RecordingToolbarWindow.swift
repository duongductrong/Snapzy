//
//  RecordingToolbarWindow.swift
//  Snapzy
//
//  Floating window container for recording toolbar and status bar
//

import AppKit
import Combine
import QuartzCore
import SwiftUI

enum RecordingToolbarMode {
  case preRecord
  case recording
}

// MARK: - Recording Output Mode

enum RecordingOutputMode: String, CaseIterable {
  case video
  case gif

  var displayName: String {
    switch self {
    case .video: L10n.RecordingToolbar.outputVideo
    case .gif: L10n.RecordingToolbar.outputGIF
    }
  }

  var iconName: String {
    switch self {
    case .video: "video"
    case .gif: "photo.on.rectangle"
    }
  }
}

enum RecordingToolbarPreferences {
  static func selectedFormat(defaults: UserDefaults = .standard) -> VideoFormat {
    guard let formatString = defaults.string(forKey: PreferencesKeys.recordingFormat),
          let format = VideoFormat(rawValue: formatString)
    else {
      return .mov
    }
    return format
  }

  static func selectedQuality(defaults: UserDefaults = .standard) -> VideoQuality {
    guard let qualityString = defaults.string(forKey: PreferencesKeys.recordingQuality),
          let quality = VideoQuality(rawValue: qualityString)
    else {
      return .high
    }
    return quality
  }

  static func selectedMaxResolution(defaults: UserDefaults = .standard) -> RecordingMaxResolution {
    guard let raw = defaults.string(forKey: PreferencesKeys.recordingMaxResolution),
          let resolution = RecordingMaxResolution(rawValue: raw)
    else {
      return .auto
    }
    return resolution
  }

  static func captureAudio(defaults: UserDefaults = .standard) -> Bool {
    defaults.object(forKey: PreferencesKeys.recordingCaptureAudio) as? Bool ?? true
  }

  static func captureMicrophone(defaults: UserDefaults = .standard) -> Bool {
    defaults.object(forKey: PreferencesKeys.recordingCaptureMicrophone) as? Bool ?? false
  }

  static func microphoneDeviceID(defaults: UserDefaults = .standard) -> String {
    RecordingMicrophoneDeviceProvider.storedDeviceID(defaults: defaults)
  }

  static func captureCamera(defaults: UserDefaults = .standard) -> Bool {
    defaults.object(forKey: PreferencesKeys.recordingCaptureCamera) as? Bool ?? false
  }

  static func cameraDeviceID(defaults: UserDefaults = .standard) -> String {
    RecordingCameraDeviceProvider.storedDeviceID(defaults: defaults)
  }

  static func cameraShape(defaults: UserDefaults = .standard) -> RecordingCameraShape {
    RecordingCameraSettingsProvider.storedShape(defaults: defaults)
  }

  static func cameraSize(defaults: UserDefaults = .standard) -> RecordingCameraSize {
    RecordingCameraSettingsProvider.storedSize(defaults: defaults)
  }

  static func cameraMirrored(defaults: UserDefaults = .standard) -> Bool {
    RecordingCameraSettingsProvider.storedMirrored(defaults: defaults)
  }

  static func outputMode(defaults: UserDefaults = .standard) -> RecordingOutputMode {
    guard let modeString = defaults.string(forKey: PreferencesKeys.recordingOutputMode),
          let mode = RecordingOutputMode(rawValue: modeString)
    else {
      return .video
    }
    return mode
  }

  static func highlightClicks(defaults: UserDefaults = .standard) -> Bool {
    defaults.object(forKey: PreferencesKeys.recordingHighlightClicks) as? Bool ?? false
  }

  static func showKeystrokes(defaults: UserDefaults = .standard) -> Bool {
    defaults.object(forKey: PreferencesKeys.recordingShowKeystrokes) as? Bool ?? false
  }

  static func studioRecording(defaults: UserDefaults = .standard) -> Bool {
    defaults.object(forKey: PreferencesKeys.recordingStudioMode) as? Bool ?? false
  }

  static func showCursor(defaults: UserDefaults = .standard) -> Bool {
    defaults.object(forKey: PreferencesKeys.recordingShowCursor) as? Bool ?? true
  }

  /// Whether the area outside the recording region is dimmed during recording.
  /// Defaults to `true` (dimmed) to preserve prior behavior when unset.
  static func dimNonSelectedArea(defaults: UserDefaults = .standard) -> Bool {
    defaults.object(forKey: PreferencesKeys.recordingDimNonSelectedArea) as? Bool ?? true
  }

  /// Whether a thin frame marks the recording region while recording, independent of
  /// the dim preference. Defaults to `true`.
  static func showAreaBorder(defaults: UserDefaults = .standard) -> Bool {
    defaults.object(forKey: PreferencesKeys.recordingShowAreaBorder) as? Bool ?? true
  }

  /// Display style of the pre-record toolbar. Defaults to Stacked Tiles (`.iconAndLabel`).
  static func toolbarDisplayStyle(defaults: UserDefaults = .standard) -> RecordingToolbarDisplayStyle {
    guard let raw = defaults.string(forKey: PreferencesKeys.recordingToolbarDisplayStyle),
          let style = RecordingToolbarDisplayStyle(rawValue: raw)
    else {
      return .recordingToolbarDefault
    }
    return style
  }

  /// Whether the floating recording controls bar is shown during recording.
  /// Defaults to `true` (visible) to preserve prior behavior when unset.
  static func hoverBarVisible(defaults: UserDefaults = .standard) -> Bool {
    defaults.object(forKey: PreferencesKeys.recordingHoverBarVisible) as? Bool ?? true
  }

  /// Whether the elapsed recording time is shown next to the menu bar icon. Defaults to `true`.
  static func showTimeOnMenuBar(defaults: UserDefaults = .standard) -> Bool {
    defaults.object(forKey: PreferencesKeys.recordingShowTimeOnMenuBar) as? Bool ?? true
  }

  /// Whether floating All-in-One and Recording pre-record toolbars temporarily hide while
  /// moving/resizing the selection area. Defaults to `false` (stay visible and follow via GPU transform).
  static func hideAreaToolbarWhileDragging(defaults: UserDefaults = .standard) -> Bool {
    #if DEBUG || SNAPZY_DRAG_PERF_BENCH
    if let override = ProcessInfo.processInfo.environment["SNAPZY_PERF_HIDE_TOOLBAR"] {
      return override == "1" || override.lowercased() == "true"
    }
    #endif
    return defaults.bool(forKey: PreferencesKeys.hideAreaToolbarWhileDragging)
  }
}

enum RecordingToolbarPlacement {
  static let screenEdgeInset: CGFloat = 10
  static let outsideSelectionGap: CGFloat = 20
  static let insideSelectionBottomInset: CGFloat = 24

  static func frameOrigin(
    toolbarSize: CGSize,
    anchorRect rect: CGRect,
    screenFrame: CGRect
  ) -> CGPoint {
    let x = rect.midX - toolbarSize.width / 2
    let minX = screenFrame.minX + screenEdgeInset
    let maxX = screenFrame.maxX - toolbarSize.width - screenEdgeInset
    let safeX = max(minX, min(x, maxX))

    let minY = screenFrame.minY + screenEdgeInset
    let maxY = screenFrame.maxY - toolbarSize.height - screenEdgeInset
    let belowSelectionY = rect.minY - toolbarSize.height - outsideSelectionGap
    let preferredY = belowSelectionY >= minY
      ? belowSelectionY
      : rect.minY + insideSelectionBottomInset
    let safeY = max(minY, min(preferredY, maxY))

    return CGPoint(x: round(safeX), y: round(safeY))
  }
}

// MARK: - Observable State

@MainActor
final class RecordingToolbarState: ObservableObject {
  /// Explicit and nonisolated: the synthesized main-actor deinit hops through the
  /// back-deployed swift_task_deinitOnExecutor, which aborts on macOS 13-15 (#668).
  nonisolated deinit {}

  @Published var selectedFormat: VideoFormat
  @Published var selectedQuality: VideoQuality
  @Published var selectedMaxResolution: RecordingMaxResolution
  @Published var captureAudio: Bool
  @Published var captureMicrophone: Bool
  @Published var microphoneDeviceID: String
  @Published var captureCamera: Bool
  @Published var cameraDeviceID: String
  @Published var cameraShape: RecordingCameraShape
  @Published var cameraSize: RecordingCameraSize
  @Published var cameraMirrored: Bool
  @Published var captureMode: RecordingCaptureMode
  @Published var outputMode: RecordingOutputMode
  @Published var showCursor: Bool
  @Published var studioRecording: Bool
  /// Studio recording applies to video output with a visible cursor only.
  var isStudioRecordingActive: Bool { studioRecording && outputMode != .gif && showCursor }
  /// Audio tracks only apply to video output (GIF has no audio).
  var isSystemAudioCaptureActive: Bool { captureAudio && outputMode != .gif }
  var isMicrophoneCaptureActive: Bool { captureMicrophone && outputMode != .gif }
  @Published var highlightClicks: Bool
  @Published var showKeystrokes: Bool
  @Published var dimNonSelectedArea: Bool
  @Published var isPreparingToRecord: Bool = false

  var onCaptureModeChanged: ((RecordingCaptureMode) -> Void)?

  init() {
    self.selectedFormat = RecordingToolbarPreferences.selectedFormat()
    self.selectedQuality = RecordingToolbarPreferences.selectedQuality()
    self.selectedMaxResolution = RecordingToolbarPreferences.selectedMaxResolution()
    self.captureAudio = RecordingToolbarPreferences.captureAudio()
    self.captureMicrophone = RecordingToolbarPreferences.captureMicrophone()
    self.microphoneDeviceID = RecordingToolbarPreferences.microphoneDeviceID()
    self.captureCamera = RecordingToolbarPreferences.captureCamera()
    self.cameraDeviceID = RecordingToolbarPreferences.cameraDeviceID()
    self.cameraShape = RecordingToolbarPreferences.cameraShape()
    self.cameraSize = RecordingToolbarPreferences.cameraSize()
    self.cameraMirrored = RecordingToolbarPreferences.cameraMirrored()
    self.captureMode = .area
    self.outputMode = RecordingToolbarPreferences.outputMode()
    self.showCursor = RecordingToolbarPreferences.showCursor()
    self.studioRecording = RecordingToolbarPreferences.studioRecording()
    self.highlightClicks = RecordingToolbarPreferences.highlightClicks()
    self.showKeystrokes = RecordingToolbarPreferences.showKeystrokes()
    self.dimNonSelectedArea = RecordingToolbarPreferences.dimNonSelectedArea()
  }
}

// MARK: - Toolbar Window

@MainActor
final class RecordingToolbarWindow: NSWindow {
  private var anchorRect: CGRect
  private var mode: RecordingToolbarMode = .preRecord
  private var hostingView: NSHostingView<AnyView>?
  private var effectView: NSVisualEffectView?
  private var preRecordBarContainer: NSView?
  private var cachedContentSize: CGSize?
  private var isHiddenForLiveDrag = false
  private var isGPUFollowingDrag = false
  private var dragBaseLocalOrigin: CGPoint = .zero
  private var lastDragTransformOffset: CGPoint = .zero
  private var cachedDragScreens: [(frame: CGRect, visibleFrame: CGRect)] = []

  /// Visible pre-record bar frame in global screen coordinates (used when transitioning to
  /// the compact recording status bar and in tests).
  var preRecordBarFrameInScreen: CGRect {
    guard mode == .preRecord, let container = preRecordBarContainer, let size = cachedContentSize else {
      return frame
    }
    let localOrigin = isGPUFollowingDrag
      ? CGPoint(
        x: dragBaseLocalOrigin.x + lastDragTransformOffset.x,
        y: dragBaseLocalOrigin.y + lastDragTransformOffset.y
      )
      : container.frame.origin
    return CGRect(
      x: frame.minX + localOrigin.x,
      y: frame.minY + localOrigin.y,
      width: size.width,
      height: size.height
    )
  }

  // Callbacks
  var onRecord: (() -> Void)?
  var onCapture: (() -> Void)?
  var onCancel: (() -> Void)?
  var onDelete: (() -> Void)?
  var onRestart: (() -> Void)?
  var onStop: (() -> Void)?

  /// Called when annotate button layout position is determined
  var onAnnotateButtonOffsetChanged: ((CGFloat) -> Void)?

  /// Center X offset of the annotate button relative to this window's left edge
  private(set) var annotateButtonCenterXOffset: CGFloat = 0

  // Observable state for SwiftUI
  let state = RecordingToolbarState()
  let annotationState = RecordingAnnotationState()

  /// Expose state properties for external access (read/write)
  var selectedFormat: VideoFormat {
    get { state.selectedFormat }
    set { state.selectedFormat = newValue }
  }

  var selectedQuality: VideoQuality {
    get { state.selectedQuality }
    set { state.selectedQuality = newValue }
  }

  var selectedMaxResolution: RecordingMaxResolution {
    get { state.selectedMaxResolution }
    set { state.selectedMaxResolution = newValue }
  }

  var captureAudio: Bool {
    get { state.captureAudio }
    set { state.captureAudio = newValue }
  }

  var captureMicrophone: Bool {
    get { state.captureMicrophone }
    set { state.captureMicrophone = newValue }
  }

  var microphoneDeviceID: String {
    get { state.microphoneDeviceID }
    set { state.microphoneDeviceID = newValue }
  }

  var captureCamera: Bool {
    get { state.captureCamera }
    set { state.captureCamera = newValue }
  }

  var cameraDeviceID: String {
    get { state.cameraDeviceID }
    set { state.cameraDeviceID = newValue }
  }

  var cameraShape: RecordingCameraShape {
    get { state.cameraShape }
    set { state.cameraShape = newValue }
  }

  var cameraSize: RecordingCameraSize {
    get { state.cameraSize }
    set { state.cameraSize = newValue }
  }

  var cameraMirrored: Bool {
    get { state.cameraMirrored }
    set { state.cameraMirrored = newValue }
  }

  var captureMode: RecordingCaptureMode {
    get { state.captureMode }
    set { state.captureMode = newValue }
  }

  var outputMode: RecordingOutputMode {
    get { state.outputMode }
    set { state.outputMode = newValue }
  }

  /// Callback for capture mode changes
  var onCaptureModeChanged: ((RecordingCaptureMode) -> Void)? {
    get { state.onCaptureModeChanged }
    set { state.onCaptureModeChanged = newValue }
  }

  init(anchorRect: CGRect) {
    self.anchorRect = anchorRect

    super.init(
      contentRect: .zero,
      styleMask: [.borderless],
      backing: .buffered,
      defer: false
    )

    configureWindow()
    showPreRecordToolbar()
  }

  deinit {
    NotificationCenter.default.removeObserver(self)
  }

  override func close() {
    // A closed bar may outlive its session in a suspended start task. Stop observing so a later
    // preference write cannot order it back on screen.
    NotificationCenter.default.removeObserver(self)
    super.close()
  }

  private func configureWindow() {
    isOpaque = false
    backgroundColor = .clear
    CaptureChromeWindowRegistry.configure(self, role: .recordingControls)
    // Keep the toolbar above the region overlay and other app windows.
    applyCaptureWindowLevel(offset: CaptureWindowLevel.controlOffset)
    collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
    hasShadow = true
    isReleasedWhenClosed = false

    // Apply theme appearance at window level (mirrors AnnotateWindow.applyTheme)
    appearance = ThemeManager.shared.nsAppearance
  }

  override func orderFrontRegardless() {
    applyCaptureWindowLevel(offset: CaptureWindowLevel.controlOffset)
    super.orderFrontRegardless()
  }

  func showPreRecordToolbar() {
    mode = .preRecord
    isHiddenForLiveDrag = false
    isGPUFollowingDrag = false
    cachedDragScreens = []
    alphaValue = 1
    isMovableByWindowBackground = false
    hasShadow = false

    let view = RecordingToolbarView(
      state: state,
      // Read once: the window measures its fitting size when the content is set.
      displayStyle: RecordingToolbarPreferences.toolbarDisplayStyle(),
      onRecord: { [weak self] in self?.onRecord?() },
      onCapture: { [weak self] in self?.onCapture?() },
      onCancel: { [weak self] in self?.onCancel?() }
    )

    setPreRecordCanvasContent(AnyView(view))
    repositionPreRecordCommitted()
    orderFrontRegardless()
  }

  /// Present the recording status bar.
  /// - Parameter visible: initial visibility. When `false`, the bar's content/state/callbacks stay
  ///   wired but the window is not displayed (hover bar hidden — stop/pause/annotate remain reachable
  ///   from the menu bar and global shortcuts). Visibility also tracks the preference live so toggling
  ///   it mid-recording stays in sync with the menu bar stop control.
  func showRecordingStatusBar(recorder: ScreenRecordingManager, visible: Bool = true) {
    let wasPreRecord = (mode == .preRecord)
    let carriedBarFrame = wasPreRecord ? preRecordBarFrameInScreen : frame

    mode = .recording
    isHiddenForLiveDrag = false
    isGPUFollowingDrag = false
    cachedDragScreens = []
    preRecordBarContainer = nil
    alphaValue = 1
    annotateButtonCenterXOffset = 0
    hasShadow = true

    let view = RecordingStatusBarView(
      recorder: recorder,
      audioLevelMeter: recorder.audioLevelMeter,
      annotationState: annotationState,
      state: state,
      onDelete: { [weak self] in self?.onDelete?() },
      onRestart: { [weak self] in self?.onRestart?() },
      onStop: { [weak self] in self?.onStop?() },
      onAnnotateButtonLayout: { [weak self] centerX in
        // The reporter converts the actual trigger frame into the hosting content view, whose
        // origin is the same as this borderless window's content origin.
        self?.annotateButtonCenterXOffset = centerX
        self?.onAnnotateButtonOffsetChanged?(centerX)
      }
    )

    setCompactContent(AnyView(view))
    if wasPreRecord, visible, let size = cachedContentSize {
      // Transition cleanly from the full-screen pre-record canvas to a compact movable bar at
      // the persisted location or centered on the pre-record bar's settled position.
      if let origin = persistedOrigin() {
        setFrameOrigin(clampOriginToVisibleScreens(origin, size: size))
      } else if !carriedBarFrame.isEmpty {
        let centeredOrigin = CGPoint(
          x: round(carriedBarFrame.midX - size.width / 2),
          y: round(carriedBarFrame.minY)
        )
        setFrameOrigin(clampOriginToVisibleScreens(centeredOrigin, size: size))
      } else {
        positionCompactBelowRect(anchorRect)
      }
    }
    applyRecordingBarVisibility(visible)

    // Track live preference toggles during recording so the on-screen bar and the menu bar stop
    // control never disagree (both derive from `recording.hoverBarVisible`).
    NotificationCenter.default.removeObserver(self, name: UserDefaults.didChangeNotification, object: nil)
    NotificationCenter.default.addObserver(
      self,
      selector: #selector(hoverBarVisibilityPreferenceChanged),
      name: UserDefaults.didChangeNotification,
      object: nil
    )
  }

  // MARK: - Visibility

  @objc private func hoverBarVisibilityPreferenceChanged() {
    guard mode == .recording else { return }
    applyRecordingBarVisibility(RecordingToolbarPreferences.hoverBarVisible())
  }

  /// Show or hide the recording bar without rebuilding content. Idempotent so repeated
  /// `UserDefaults.didChangeNotification` ticks don't reposition an already-visible bar.
  private func applyRecordingBarVisibility(_ visible: Bool) {
    guard visible else {
      NotificationCenter.default.removeObserver(self, name: NSWindow.didMoveNotification, object: self)
      orderOut(nil)
      return
    }

    // Enable dragging in recording mode. Must run before the already-visible early
    // return below: the status-bar transition usually arrives here with this window
    // still on screen from the pre-record toolbar, so the guard would otherwise skip
    // it and the bar could never be dragged.
    isMovableByWindowBackground = true

    guard !isVisible else {
      // Window carried over from the pre-record toolbar: skip repositioning, but
      // still arm drag persistence for the visible bar.
      registerMovePersistenceObserver()
      return
    }

    // Restore a previously dragged position (clamped on-screen), else anchor below the selection.
    if let origin = persistedOrigin(), let size = cachedContentSize {
      setFrameOrigin(clampOriginToVisibleScreens(origin, size: size))
      orderFrontRegardless()
    } else {
      positionCompactBelowRect(anchorRect)
      orderFrontRegardless()
    }

    // Persist future drags. Added after the initial placement so restore doesn't re-save.
    registerMovePersistenceObserver()
  }

  /// Idempotently (re)registers the move observer that persists drag positions.
  private func registerMovePersistenceObserver() {
    NotificationCenter.default.removeObserver(self, name: NSWindow.didMoveNotification, object: self)
    NotificationCenter.default.addObserver(
      self,
      selector: #selector(recordingToolbarDidMove(_:)),
      name: NSWindow.didMoveNotification,
      object: self
    )
  }

  // MARK: - Drag Position Persistence

  private var pendingOriginSaveWorkItem: DispatchWorkItem?

  private func persistedOrigin() -> CGPoint? {
    // We are the only writer (always via NSStringFromPoint), so any present, non-empty value is
    // valid — including a legitimate {0, 0}. Absent key => unset.
    guard let stored = UserDefaults.standard.string(forKey: PreferencesKeys.recordingHoverBarFrameOrigin),
          !stored.isEmpty
    else {
      return nil
    }
    return NSPointFromString(stored)
  }

  @objc private func recordingToolbarDidMove(_: Notification) {
    guard mode == .recording, isVisible else { return }
    // `didMoveNotification` fires continuously through a drag; debounce so we persist once at rest.
    pendingOriginSaveWorkItem?.cancel()
    let origin = frame.origin
    let workItem = DispatchWorkItem {
      UserDefaults.standard.set(NSStringFromPoint(origin), forKey: PreferencesKeys.recordingHoverBarFrameOrigin)
    }
    pendingOriginSaveWorkItem = workItem
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.2, execute: workItem)
  }

  /// Keep the given origin on a real screen. Picks the screen that contains the origin (or overlaps
  /// the window most, else the first) and clamps within *that* screen's visible frame — avoids the
  /// dead zones that a bounding-box union produces on non-aligned multi-monitor layouts.
  private func clampOriginToVisibleScreens(_ origin: CGPoint, size: CGSize) -> CGPoint {
    let screens = NSScreen.screens
    guard !screens.isEmpty else { return origin }

    let windowRect = CGRect(origin: origin, size: size)
    let target = screens.first(where: { $0.visibleFrame.contains(origin) })
      ?? screens.max(by: { overlapArea($0.visibleFrame, windowRect) < overlapArea($1.visibleFrame, windowRect) })
      ?? screens[0]

    return Self.clampedOrigin(origin, size: size, within: target.visibleFrame)
  }

  private func overlapArea(_ a: CGRect, _ b: CGRect) -> CGFloat {
    let intersection = a.intersection(b)
    return intersection.isNull ? 0 : intersection.width * intersection.height
  }

  /// Pure clamp of a window origin so a `size`-sized window stays fully inside `bounds`.
  /// Returns `origin` unchanged when `bounds` is null. Extracted for deterministic testing.
  nonisolated static func clampedOrigin(_ origin: CGPoint, size: CGSize, within bounds: CGRect) -> CGPoint {
    guard !bounds.isNull else { return origin }
    let maxX = max(bounds.minX, bounds.maxX - size.width)
    let maxY = max(bounds.minY, bounds.maxY - size.height)
    return CGPoint(
      x: min(max(origin.x, bounds.minX), maxX),
      y: min(max(origin.y, bounds.minY), maxY)
    )
  }

  private func buildEffectView(
    for view: AnyView,
    includeMaskImage: Bool
  ) -> (effect: NSVisualEffectView, hosting: NSHostingView<AnyView>, fittingSize: CGSize) {
    let themedView = view.preferredColorScheme(ThemeManager.shared.systemAppearance)
    let hosting = NSHostingView(rootView: AnyView(themedView))
    hosting.translatesAutoresizingMaskIntoConstraints = false

    // NSVisualEffectView provides native wallpaper-tinted material backing,
    // matching AnnotateWindow's adaptive background behavior.
    let effect = NSVisualEffectView()
    effect.material = .hudWindow
    effect.state = .active
    effect.blendingMode = .behindWindow
    effect.wantsLayer = true
    effect.layer?.cornerRadius = ToolbarConstants.toolbarCornerRadius
    effect.layer?.cornerCurve = .continuous
    effect.layer?.masksToBounds = true
    if includeMaskImage {
      // Behind-window material ignores the layer mask when the window server derives the shadow,
      // leaving square shadow corners around the rounded bar (obvious on light backgrounds).
      // A rounded mask image shapes the material's alpha, so the shadow follows the corners.
      effect.maskImage = Self.roundedMaskImage(cornerRadius: ToolbarConstants.toolbarCornerRadius)
    }

    // Make hosting view transparent so material shows through
    hosting.layer?.backgroundColor = .clear

    effect.addSubview(hosting)
    NSLayoutConstraint.activate([
      hosting.topAnchor.constraint(equalTo: effect.topAnchor),
      hosting.bottomAnchor.constraint(equalTo: effect.bottomAnchor),
      hosting.leadingAnchor.constraint(equalTo: effect.leadingAnchor),
      hosting.trailingAnchor.constraint(equalTo: effect.trailingAnchor),
    ])

    let fittingSize = hosting.fittingSize
    effect.frame = CGRect(origin: .zero, size: fittingSize)
    return (effect, hosting, fittingSize)
  }

  /// Hosts the pre-record toolbar inside a full-screen transparent pass-through canvas so live
  /// drags move the bar at 120 Hz via GPU `layer.transform` with zero per-frame `setFrameOrigin`
  /// WindowServer fence IPCs.
  private func setPreRecordCanvasContent(_ view: AnyView) {
    let (effect, hosting, fittingSize) = buildEffectView(for: view, includeMaskImage: false)

    let container = NSView(frame: CGRect(origin: .zero, size: fittingSize))
    container.wantsLayer = true
    if let layer = container.layer {
      layer.masksToBounds = false
      layer.shadowColor = NSColor.black.cgColor
      layer.shadowOpacity = 0.28
      layer.shadowRadius = 12
      layer.shadowOffset = CGSize(width: 0, height: -4)
      let r = ToolbarConstants.toolbarCornerRadius
      layer.shadowPath = CGPath(
        roundedRect: CGRect(origin: .zero, size: fittingSize),
        cornerWidth: r,
        cornerHeight: r,
        transform: nil
      )
    }
    container.addSubview(effect)

    let canvas = RecordingToolbarCanvasView(frame: .zero)
    canvas.barContainer = container
    canvas.addSubview(container)

    contentView = canvas
    preRecordBarContainer = container
    hostingView = hosting
    effectView = effect
    cachedContentSize = fittingSize
  }

  private func setCompactContent(_ view: AnyView) {
    let (effect, hosting, fittingSize) = buildEffectView(for: view, includeMaskImage: true)

    contentView = effect
    hostingView = hosting
    effectView = effect

    setContentSize(fittingSize)
    cachedContentSize = fittingSize
    invalidateShadow()
    // The first pass runs before the new content has drawn; recompute once it has.
    DispatchQueue.main.async { [weak self] in self?.invalidateShadow() }
  }

  /// Stretchable rounded-rect alpha mask for the toolbar material (only the corners are drawn).
  private static func roundedMaskImage(cornerRadius: CGFloat) -> NSImage {
    let edge = cornerRadius * 2 + 1
    let image = NSImage(size: NSSize(width: edge, height: edge), flipped: false) { rect in
      NSColor.black.setFill()
      NSBezierPath(roundedRect: rect, xRadius: cornerRadius, yRadius: cornerRadius).fill()
      return true
    }
    image.capInsets = NSEdgeInsets(
      top: cornerRadius, left: cornerRadius, bottom: cornerRadius, right: cornerRadius
    )
    image.resizingMode = .stretch
    return image
  }

  private func resolvedScreenBounds(for rect: CGRect) -> (frame: CGRect, visibleFrame: CGRect) {
    let screens = cachedDragScreens.isEmpty
      ? NSScreen.screens.map { ($0.frame, $0.visibleFrame) }
      : cachedDragScreens
    var bestArea: CGFloat = -1
    var best: (frame: CGRect, visibleFrame: CGRect)?
    for screen in screens {
      let hit = screen.frame.intersection(rect)
      guard !hit.isNull, !hit.isEmpty else { continue }
      let area = hit.width * hit.height
      if area > bestArea {
        bestArea = area
        best = screen
      }
    }
    if let best { return best }
    let active = ScreenUtility.activeScreen()
    return (active.frame, active.visibleFrame)
  }

  private func positionCompactBelowRect(_ rect: CGRect) {
    guard let size = cachedContentSize ?? contentView?.fittingSize else { return }
    let bounds = resolvedScreenBounds(for: rect)
    let origin = RecordingToolbarPlacement.frameOrigin(
      toolbarSize: size,
      anchorRect: rect,
      screenFrame: bounds.visibleFrame
    )
    guard frame.origin != origin else { return }
    setFrameOrigin(origin)
  }

  private func repositionPreRecordCommitted() {
    guard mode == .preRecord, let container = preRecordBarContainer, let size = cachedContentSize else {
      return
    }
    let bounds = resolvedScreenBounds(for: anchorRect)
    if frame != bounds.frame {
      setFrame(bounds.frame, display: false)
    }
    let globalOrigin = RecordingToolbarPlacement.frameOrigin(
      toolbarSize: size,
      anchorRect: anchorRect,
      screenFrame: bounds.visibleFrame
    )
    let localOrigin = CGPoint(
      x: globalOrigin.x - bounds.frame.minX,
      y: globalOrigin.y - bounds.frame.minY
    )
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    container.layer?.transform = CATransform3DIdentity
    if container.frame.origin != localOrigin {
      container.frame.origin = localOrigin
    }
    CATransaction.commit()
    dragBaseLocalOrigin = localOrigin
    lastDragTransformOffset = .zero
  }

  private func repositionPreRecordDuringGPUDrag() {
    guard mode == .preRecord, let container = preRecordBarContainer, let size = cachedContentSize else {
      return
    }
    let bounds = resolvedScreenBounds(for: anchorRect)
    let globalOrigin = RecordingToolbarPlacement.frameOrigin(
      toolbarSize: size,
      anchorRect: anchorRect,
      screenFrame: bounds.visibleFrame
    )
    let localOrigin = CGPoint(
      x: globalOrigin.x - bounds.frame.minX,
      y: globalOrigin.y - bounds.frame.minY
    )

    if frame != bounds.frame {
      CATransaction.begin()
      CATransaction.setDisableActions(true)
      container.layer?.transform = CATransform3DIdentity
      setFrame(bounds.frame, display: false)
      container.frame.origin = localOrigin
      CATransaction.commit()
      dragBaseLocalOrigin = localOrigin
      lastDragTransformOffset = .zero
      return
    }

    let offset = CGPoint(
      x: localOrigin.x - dragBaseLocalOrigin.x,
      y: localOrigin.y - dragBaseLocalOrigin.y
    )
    guard offset != lastDragTransformOffset else { return }
    lastDragTransformOffset = offset
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    container.layer?.transform = CATransform3DMakeTranslation(offset.x, offset.y, 0)
    CATransaction.commit()
  }

  override var canBecomeKey: Bool {
    true
  }

  func updateAnchorRect(_ rect: CGRect) {
    anchorRect = rect
    guard mode == .preRecord, !isHiddenForLiveDrag else { return }
    if isGPUFollowingDrag {
      repositionPreRecordDuringGPUDrag()
    } else {
      repositionPreRecordCommitted()
    }
  }

  /// Starts a live move/resize gesture in pre-record mode:
  /// - `hideToolbar == false` (default): keeps the toolbar visible and follows the selection at
  ///   120 Hz via GPU `layer.transform` inside the fixed full-screen canvas.
  /// - `hideToolbar == true`: hides the floating toolbar until mouse-up.
  func beginLiveDrag(hideToolbar: Bool) {
    guard mode == .preRecord else { return }
    cachedDragScreens = NSScreen.screens.map { ($0.frame, $0.visibleFrame) }
    if hideToolbar {
      if isGPUFollowingDrag {
        isGPUFollowingDrag = false
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        preRecordBarContainer?.layer?.transform = CATransform3DIdentity
        CATransaction.commit()
        lastDragTransformOffset = .zero
      }
      guard !isHiddenForLiveDrag else { return }
      isHiddenForLiveDrag = true
      orderOut(nil)
      return
    }
    guard !isGPUFollowingDrag else { return }
    isGPUFollowingDrag = true
    dragBaseLocalOrigin = preRecordBarContainer?.frame.origin ?? .zero
    lastDragTransformOffset = .zero
  }

  /// Finishes a live move/resize gesture in pre-record mode, committing the settled frame or
  /// smoothly fading the toolbar back in.
  func endLiveDrag() {
    cachedDragScreens = []
    guard mode == .preRecord else { return }
    if isHiddenForLiveDrag {
      isHiddenForLiveDrag = false
      repositionPreRecordCommitted()
      if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
        alphaValue = 1
        orderFrontRegardless()
        return
      }
      alphaValue = 0
      orderFrontRegardless()
      NSAnimationContext.runAnimationGroup { ctx in
        ctx.duration = 0.10
        ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
        animator().alphaValue = 1
      }
      return
    }
    if isGPUFollowingDrag {
      isGPUFollowingDrag = false
      repositionPreRecordCommitted()
    }
  }
}

/// Transparent full-screen pass-through canvas hosting the pre-record toolbar container.
/// Clicks outside the toolbar pill pass straight through to the selection overlay beneath.
private final class RecordingToolbarCanvasView: NSView {
  weak var barContainer: NSView?

  override init(frame frameRect: NSRect) {
    super.init(frame: frameRect)
    wantsLayer = true
    layer?.backgroundColor = NSColor.clear.cgColor
    autoresizingMask = [.width, .height]
  }

  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  override var isOpaque: Bool { false }

  override func hitTest(_ point: NSPoint) -> NSView? {
    guard let barContainer, !barContainer.isHidden else { return nil }
    let localPoint = convert(point, from: superview)
    guard barContainer.frame.contains(localPoint) else { return nil }
    return barContainer.hitTest(localPoint)
  }
}
