//
//  AppStatusBarController.swift
//  Snapzy
//
//  Manages the NSStatusItem for menu-driven capture actions and live recording status.
//

import AppKit
import Carbon
import Combine
import Sparkle
import SwiftUI

@MainActor
final class AppStatusBarController: ObservableObject {

  static let shared = AppStatusBarController()

  // MARK: - Properties

  private var statusItem: NSStatusItem?
  /// Files dropped on the icon run an automation (milestone 5).
  private let automationDropTarget = AutomationStatusItemDropTarget()
  private var cancellables = Set<AnyCancellable>()
  private let recorder = ScreenRecordingManager.shared
  private let menuBarCustomizationStore = MenuBarCustomizationStore.shared
  private let menuBarIconRenderer = MenuBarIconRenderer.shared
  private var isShowingCLIActivity = false
  private var cachedIdleStatusImage: NSImage?
  private var cachedIdleStatusStyle: MenuBarIconStyle?
  private var cachedCustomIconDate: Date?
  private lazy var recordingStopImage = makeRecordingStopImage()
  private var menu: NSMenu?
  private var didDetectCrash = false

  // Dependencies injected after setup
  private var viewModel: ScreenCaptureViewModel?
  private var updater: SPUUpdater?

  var screenCaptureViewModel: ScreenCaptureViewModel? {
    viewModel
  }

  /// Screen-space frame (AppKit bottom-left coordinates) of the live menu bar icon, when visible.
  var statusItemScreenFrame: CGRect? {
    guard let button = statusItem?.button, let window = button.window else { return nil }
    let frame = window.frame
    guard frame.width > 0, frame.height > 0 else { return nil }
    return frame
  }

  // Track if we elevated activation policy for Settings window
  private var didElevateForSettings = false
  private weak var trackedPreferencesWindow: NSWindow?
  private var trackedPreferencesExcludedWindowID: CGWindowID?
  private var pendingPreferencesWindowTrackingWorkItem: DispatchWorkItem?

  // Processing indicator (OCR, etc.)
  private var processingSpinner: NSProgressIndicator?
  private(set) var isProcessing = false

  private init() {}

  // MARK: - Public API

  /// Setup the status bar item with required dependencies
  func setup(viewModel: ScreenCaptureViewModel, updater: SPUUpdater, didCrash: Bool = false) {
    self.viewModel = viewModel
    self.updater = updater
    self.didDetectCrash = didCrash

    syncStatusItemVisibility()
    buildMenu()
    observeRecordingState()

    // Pre-allocate area selection windows for instant activation (<150ms)
    AreaSelectionController.shared.prepareWindowPool()
    DiagnosticLogger.shared.log(
      .info,
      .ui,
      "Status bar item initialized",
      context: ["previousCrashPrompt": didCrash ? "true" : "false"]
    )
  }

  func stopRecording() {
    RecordingCoordinator.shared.stopFromStatusItem()
  }

  /// Show or hide a processing spinner on the menu bar icon (e.g. during OCR).
  /// The spinner runs on Core Animation so it stays animated even when the main thread is briefly busy.
  func setProcessing(_ active: Bool) {
    guard active != isProcessing else { return }
    isProcessing = active

    guard let button = statusItem?.button else { return }

    if active {
      // Swap to a transparent placeholder of the same size to preserve layout
      if let icon = button.image {
        let placeholder = NSImage(size: icon.size)
        placeholder.isTemplate = true
        button.image = placeholder
      }

      // Create a spinning indicator sized to match the icon
      let size: CGFloat = 16
      let spinner = NSProgressIndicator()
      spinner.style = .spinning
      spinner.controlSize = .small
      spinner.isIndeterminate = true
      spinner.isDisplayedWhenStopped = false
      spinner.frame = CGRect(
        x: (button.bounds.width - size) / 2,
        y: (button.bounds.height - size) / 2,
        width: size,
        height: size
      )
      spinner.autoresizingMask = [.minXMargin, .maxXMargin, .minYMargin, .maxYMargin]
      button.addSubview(spinner)
      spinner.startAnimation(nil)
      processingSpinner = spinner

      DiagnosticLogger.shared.log(.debug, .ui, "Status bar processing indicator started")
    } else {
      processingSpinner?.stopAnimation(nil)
      processingSpinner?.removeFromSuperview()
      processingSpinner = nil

      // Restore original icon
      button.image = idleStatusImage
      DiagnosticLogger.shared.log(.debug, .ui, "Status bar processing indicator stopped")
    }
  }

  // MARK: - Private Setup

  func setMenuBarIconVisible(_ visible: Bool) {
    UserDefaults.standard.set(visible, forKey: PreferencesKeys.showMenuBarIcon)
    syncStatusItemVisibility()
  }

  var isMenuBarIconVisible: Bool {
    statusItem != nil
  }

  private func syncStatusItemVisibility() {
    let shouldShow = UserDefaults.standard.object(forKey: PreferencesKeys.showMenuBarIcon) as? Bool ?? true

    if shouldShow {
      setupStatusItem()
    } else {
      removeStatusItem()
    }
  }

  private func setupStatusItem() {
    guard statusItem == nil else {
      renderStatusItem()
      return
    }

    statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    // macOS persists a ⌘-drag removal per item; the Snapzy preference is the source of truth.
    statusItem?.isVisible = true

    if let button = statusItem?.button {
      button.imagePosition = .imageLeading
      button.target = self
      button.action = #selector(statusBarButtonClicked(_:))
      button.sendAction(on: [.leftMouseUp, .rightMouseUp])
      renderStatusItem()
      automationDropTarget.attach(to: button)
    }

    // Occlusion is only known once the status bar window is on screen (see issue #587).
    DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
      // The status bar window may only exist once the item is on screen.
      if let self, let button = self.statusItem?.button {
        self.automationDropTarget.attach(to: button)
      }
      self?.observeStatusItemOcclusion()
      self?.logStatusItemVisibilityIfChanged(trigger: "setup")
    }
  }

  // MARK: - Hidden Status Item Detection

  /// True when the icon is enabled but macOS is not drawing it, e.g. it was pushed behind the
  /// notch or under the active app's menus on a crowded menu bar (issue #587).
  var isMenuBarIconObscured: Bool {
    guard let statusItem else { return false }
    guard statusItem.isVisible, let window = statusItem.button?.window else { return true }
    let screen = window.screen
    return Self.isStatusItemObscured(
      itemFrame: window.frame,
      screenFrame: screen?.frame,
      notchGap: screen.flatMap { Self.notchGap(of: $0) },
      isOcclusionVisible: window.occlusionState.contains(.visible)
    )
  }

  /// Pure decision for whether a status item window is actually visible to the user.
  /// Extracted for deterministic testing; AppKit reports `isVisible == true` for hidden items.
  nonisolated static func isStatusItemObscured(
    itemFrame: CGRect,
    screenFrame: CGRect?,
    notchGap: ClosedRange<CGFloat>?,
    isOcclusionVisible: Bool
  ) -> Bool {
    guard isOcclusionVisible, let screenFrame else { return true }
    if itemFrame.minX < screenFrame.minX || itemFrame.maxX > screenFrame.maxX {
      return true
    }
    if let notchGap, itemFrame.minX < notchGap.upperBound, itemFrame.maxX > notchGap.lowerBound {
      return true
    }
    return false
  }

  /// Horizontal span covered by the camera housing, or nil on screens without a notch.
  private static func notchGap(of screen: NSScreen) -> ClosedRange<CGFloat>? {
    guard let left = screen.auxiliaryTopLeftArea,
          let right = screen.auxiliaryTopRightArea,
          left.maxX < right.minX else { return nil }
    return left.maxX...right.minX
  }

  private var statusItemOcclusionObserver: NSObjectProtocol?
  private var lastLoggedStatusItemObscured: Bool?
  private var didWarnStatusItemObscured = false

  private func observeStatusItemOcclusion() {
    removeStatusItemOcclusionObserver()
    guard let window = statusItem?.button?.window else { return }
    statusItemOcclusionObserver = NotificationCenter.default.addObserver(
      forName: NSWindow.didChangeOcclusionStateNotification,
      object: window,
      queue: .main
    ) { [weak self] _ in
      MainActor.assumeIsolated {
        self?.logStatusItemVisibilityIfChanged(trigger: "occlusionChange")
      }
    }
  }

  private func removeStatusItemOcclusionObserver() {
    if let statusItemOcclusionObserver {
      NotificationCenter.default.removeObserver(statusItemOcclusionObserver)
    }
    statusItemOcclusionObserver = nil
    lastLoggedStatusItemObscured = nil
    didWarnStatusItemObscured = false
  }

  private func logStatusItemVisibilityIfChanged(trigger: String) {
    guard let statusItem else { return }
    let obscured = isMenuBarIconObscured
    guard obscured != lastLoggedStatusItemObscured else { return }
    lastLoggedStatusItemObscured = obscured

    let window = statusItem.button?.window
    let context = [
      "trigger": trigger,
      "isVisible": statusItem.isVisible ? "true" : "false",
      "frame": window.map { NSStringFromRect($0.frame) } ?? "none",
      "occlusionVisible": (window?.occlusionState.contains(.visible) ?? false) ? "true" : "false",
      "hasNotch": (window?.screen.flatMap { Self.notchGap(of: $0) } != nil) ? "true" : "false",
    ]
    if obscured {
      // An auto-hiding menu bar flips occlusion on every reveal, so warn once per item.
      DiagnosticLogger.shared.log(
        didWarnStatusItemObscured ? .debug : .warning,
        .ui,
        "Menu bar icon is enabled but hidden by the system",
        context: context
      )
      didWarnStatusItemObscured = true
    } else {
      DiagnosticLogger.shared.log(.debug, .ui, "Menu bar icon is visible", context: context)
    }
  }

  private func removeStatusItem() {
    guard let statusItem else { return }
    removeStatusItemOcclusionObserver()
    processingSpinner?.stopAnimation(nil)
    processingSpinner?.removeFromSuperview()
    processingSpinner = nil
    isProcessing = false
    NSStatusBar.system.removeStatusItem(statusItem)
    self.statusItem = nil
  }

  @objc private func statusBarButtonClicked(_ sender: NSStatusBarButton) {
    guard let event = NSApp.currentEvent else { return }
    switch event.type {
    case .leftMouseUp:
      // With the hover bar hidden during recording, a left-click stops immediately
      // (macOS ⌘⇧5 parity). Right-click still opens the full menu.
      if isMenuBarActingAsStopControl {
        DiagnosticLogger.shared.log(.debug, .ui, "Status bar direct stop (hover bar hidden)")
        stopRecording()
        return
      }
      DiagnosticLogger.shared.log(.debug, .ui, "Status bar menu opened", context: ["event": "leftMouseUp"])
      showMenu()
    case .rightMouseUp:
      DiagnosticLogger.shared.log(.debug, .ui, "Status bar menu opened", context: ["event": "rightMouseUp"])
      showMenu()
    default:
      break
    }
  }

  /// The settings preview also works when the status item is hidden or obscured by the notch.
  func tryStatusMenu() {
    if isStatusItemVisibleToUser {
      showMenu()
    } else {
      makeStatusMenu().popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
    }
  }

  private func showMenu() {
    guard let button = statusItem?.button else { return }
    buildMenu()  // Rebuild to update state
    statusItem?.menu = menu
    button.performClick(nil)
    statusItem?.menu = nil  // Reset to allow custom click handling
  }

  // MARK: - Recording UI Preferences

  /// Whether the floating recording controls bar is shown during recording.
  /// When hidden, the menu bar becomes the primary stop control (macOS ⌘⇧5 parity).
  /// Shared source of truth with `RecordingCoordinator` via `RecordingToolbarPreferences`.
  private var isHoverBarVisible: Bool {
    RecordingToolbarPreferences.hoverBarVisible()
  }

  /// Whether the elapsed recording time is shown next to the menu bar icon. Defaults to `true`.
  private var showsRecordingTimeOnMenuBar: Bool {
    RecordingToolbarPreferences.showTimeOnMenuBar()
  }

  /// True while the menu bar item acts as the direct stop control
  /// (recording/paused AND the hover bar is hidden).
  private var isMenuBarActingAsStopControl: Bool {
    (recorder.state == .recording || recorder.state == .paused) && !isHoverBarVisible
  }

  // MARK: - State Observation

  private func observeRecordingState() {
    recorder.$state
      .receive(on: RunLoop.main)
      .sink { [weak self] _ in
        self?.renderStatusItem()
        self?.syncTrackedPreferencesWindowExclusion()
      }
      .store(in: &cancellables)

    recorder.$elapsedSeconds
      .receive(on: RunLoop.main)
      .sink { [weak self] _ in
        self?.renderStatusItem()
      }
      .store(in: &cancellables)

    // Re-render when recording UI preferences change (e.g. toggled in Settings mid-recording).
    NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification)
      .receive(on: RunLoop.main)
      .sink { [weak self] _ in
        self?.scheduleRenderStatusItem()
      }
      .store(in: &cancellables)
  }

  private var isStatusItemRenderScheduled = false

  /// Coalesce bursts of UserDefaults changes (e.g. slider drags) into one
  /// status-item render per runloop (see issue #335).
  private func scheduleRenderStatusItem() {
    guard !isStatusItemRenderScheduled else { return }
    isStatusItemRenderScheduled = true
    DispatchQueue.main.async { [weak self] in
      guard let self else { return }
      isStatusItemRenderScheduled = false
      renderStatusItem()
    }
  }

  /// Tints the menu bar icon while the `snapzy` command is capturing, so a
  /// capture started by another app is never invisible.
  func setCLIActivity(_ active: Bool) {
    guard isShowingCLIActivity != active else { return }
    isShowingCLIActivity = active
    // Tint only: re-rendering would replace a running OCR spinner's image.
    statusItem?.button?.contentTintColor = active ? .controlAccentColor : nil
  }

  /// False when the icon is turned off or macOS hides it (notch, crowded menu bar).
  var isStatusItemVisibleToUser: Bool {
    statusItem != nil && !isMenuBarIconObscured
  }

  private func renderStatusItem() {
    guard let button = statusItem?.button else { return }
    // When the hover bar is hidden during recording, the menu bar item becomes the stop
    // control and shows a distinct stop glyph (macOS ⌘⇧5 parity). Otherwise use the app icon.
    button.image = isMenuBarActingAsStopControl ? (recordingStopImage ?? idleStatusImage) : idleStatusImage
    button.contentTintColor = isShowingCLIActivity ? .controlAccentColor : nil
    button.attributedTitle = statusItemAttributedTitle(for: recorder.state)
    button.toolTip = statusItemTooltip(for: recorder.state)
  }

  /// Pure decision for the menu bar title text. Empty when the time display is off or there is
  /// nothing to show. Extracted for deterministic testing of the optional-time gating.
  nonisolated static func menuBarTitleString(
    for state: RecordingState,
    duration: String,
    showTime: Bool
  ) -> String {
    guard showTime else { return "" }
    switch state {
    case .recording:
      return duration
    case .paused:
      return "|| \(duration)"
    case .idle, .preparing, .stopping:
      return ""
    }
  }

  private func statusItemAttributedTitle(for state: RecordingState) -> NSAttributedString {
    let title = Self.menuBarTitleString(
      for: state,
      duration: recorder.formattedDuration,
      showTime: showsRecordingTimeOnMenuBar
    )

    guard !title.isEmpty else {
      return NSAttributedString(string: "")
    }

    let menuBarFont = NSFont.menuBarFont(ofSize: 0)
    let monospacedDigitsFont = NSFont.monospacedDigitSystemFont(
      ofSize: menuBarFont.pointSize,
      weight: .regular
    )

    return NSAttributedString(
      string: title,
      attributes: [
        .font: monospacedDigitsFont,
        .foregroundColor: NSColor.labelColor,
      ]
    )
  }

  private func statusItemTooltip(for state: RecordingState) -> String {
    // When the menu bar is the stop control, tell the user a click stops the recording.
    if isMenuBarActingAsStopControl {
      return L10n.RecordingToolbar.clickToStop(recorder.formattedDuration)
    }
    switch state {
    case .recording:
      return "\(L10n.RecordingToolbar.recordingInProgress) (\(recorder.formattedDuration))"
    case .paused:
      return "\(L10n.RecordingToolbar.recordingPaused) (\(recorder.formattedDuration))"
    case .preparing:
      return "Snapzy"
    case .stopping:
      return "Snapzy"
    case .idle:
      return "Snapzy"
    }
  }

  /// Idle menu bar icon for the configured style. Cached per style + custom
  /// icon file date; recomputed when the user changes icon preferences.
  private var idleStatusImage: NSImage? {
    let style = menuBarCustomizationStore.iconStyle
    let customDate = style == .custom ? menuBarIconRenderer.customIconModificationDate : nil

    if let cachedIdleStatusImage,
       cachedIdleStatusStyle == style,
       cachedCustomIconDate == customDate {
      return cachedIdleStatusImage
    }

    let image = menuBarIconRenderer.statusImage(for: style)
    cachedIdleStatusImage = image
    cachedIdleStatusStyle = style
    cachedCustomIconDate = customDate
    return image
  }

  /// Distinct "stop" glyph shown on the menu bar item while recording with the hover bar hidden.
  /// Signals that a click stops the recording (macOS ⌘⇧5 parity).
  private func makeRecordingStopImage() -> NSImage? {
    let config = NSImage.SymbolConfiguration(pointSize: 15, weight: .regular)
    // Actionable a11y cue matching the icon's behavior (a click stops the recording).
    let image = NSImage(
      systemSymbolName: "stop.circle.fill",
      accessibilityDescription: L10n.RecordingToolbar.stopRecordingHint
    )?.withSymbolConfiguration(config)
    image?.isTemplate = true
    return image
  }

  // MARK: - Menu Building

  private func buildMenu() {
    menu = makeStatusMenu()
  }

  /// A fresh menu for both the status item and the live Settings preview. Building a
  /// preview must never replace the menu AppKit is currently tracking.
  func makeStatusMenu() -> NSMenu {
    let menu = NSMenu()
    menu.autoenablesItems = false

    guard let viewModel = viewModel else {
      DiagnosticLogger.shared.log(.warning, .ui, "Status bar menu requested before view model setup")
      return menu
    }
    let shortcutManager = KeyboardShortcutManager.shared

    // Recording status indicator (when recording)
    if recorder.state == .recording || recorder.state == .paused {
      let stopItem = NSMenuItem(
        title: L10n.Menu.stopRecording(recorder.formattedDuration),
        action: #selector(stopRecordingAction),
        keyEquivalent: ""
      )
      stopItem.target = self
      stopItem.image = MenuBarItemImage.symbol("stop.fill")
      stopItem.isEnabled = true
      menu.addItem(stopItem)

      let pauseResumeItem = NSMenuItem(
        title: recorder.isPaused ? L10n.RecordingToolbar.resumeRecording : L10n.RecordingToolbar.pauseRecording,
        action: #selector(togglePauseRecordingAction),
        keyEquivalent: ""
      )
      pauseResumeItem.target = self
      pauseResumeItem.image = MenuBarItemImage.symbol(recorder.isPaused ? "play.fill" : "pause.fill")
      pauseResumeItem.isEnabled = recorder.state == .recording || recorder.state == .paused
      menu.addItem(pauseResumeItem)

      menu.addItem(NSMenuItem.separator())
    }

    let modern = UserDefaults.standard.bool(forKey: PreferencesKeys.useNewDesign)
    let moreTools = addCommandGroups(
      to: menu, modern: modern, viewModel: viewModel, shortcutManager: shortcutManager
    )

    // Permission (if not granted)
    if !viewModel.hasPermission {
      let permissionItem = NSMenuItem(
        title: L10n.Menu.grantPermission,
        action: #selector(grantPermissionAction),
        keyEquivalent: ""
      )
      permissionItem.target = self
      permissionItem.image = MenuBarItemImage.symbol("lock.shield")
      permissionItem.isEnabled = true
      menu.addItem(permissionItem)
      menu.addItem(NSMenuItem.separator())
    }

    // What's New
    if let campaign = FeatureIntroManager.shared.getPendingCampaign() {
      let whatsNewItem = NSMenuItem(
        title: campaign.menuTitle ?? "What's New",
        action: #selector(showPendingFeatureIntroAction),
        keyEquivalent: ""
      )
      whatsNewItem.target = self
      whatsNewItem.image = MenuBarItemImage.symbol("sparkles")
      whatsNewItem.isEnabled = true
      (moreTools ?? menu).addItem(whatsNewItem)
    }

    // Check for Updates (hideable, fixed position)
    if !menuBarCustomizationStore.isHidden(.checkForUpdates) {
      (moreTools ?? menu).addItem(makeMenuItem(for: .checkForUpdates, viewModel: viewModel, shortcutManager: shortcutManager))
    }

    let designItem = NSMenuItem(
      title: L10n.SettingsLayout.title,
      action: #selector(toggleDesign),
      keyEquivalent: ""
    )
    designItem.target = self
    designItem.isEnabled = true
    designItem.state = modern ? .on : .off
    designItem.toolTip = L10n.SettingsLayout.overview
    menu.addItem(designItem)

    // Preferences
    let prefsItem = NSMenuItem(
      title: L10n.Menu.preferences,
      action: #selector(openPreferencesAction),
      keyEquivalent: ","
    )
    prefsItem.keyEquivalentModifierMask = .command
    prefsItem.target = self
    prefsItem.image = MenuBarItemImage.symbol("gear")
    prefsItem.isEnabled = true
    menu.addItem(prefsItem)

    // Replay onboarding — keep this as the last action before the final separator/Quit item.
    let replayOnboardingItem = NSMenuItem(
      title: L10n.PreferencesGeneral.restartOnboardingTitle,
      action: #selector(replayOnboardingAction),
      keyEquivalent: ""
    )
    replayOnboardingItem.target = self
    replayOnboardingItem.image = MenuBarItemImage.symbol("arrow.counterclockwise.circle")
    replayOnboardingItem.isEnabled = true
    (moreTools ?? menu).addItem(replayOnboardingItem)

    menu.addItem(NSMenuItem.separator())

    // Quit
    let quitItem = NSMenuItem(
      title: L10n.Menu.quitSnapzy,
      action: #selector(quitAction),
      keyEquivalent: "q"
    )
    quitItem.keyEquivalentModifierMask = .command
    quitItem.target = self
    quitItem.image = MenuBarItemImage.symbol("power")
    quitItem.isEnabled = true
    menu.addItem(quitItem)

    if modern && !menuBarCustomizationStore.showItemIcons {
      removeMenuIcons(from: menu)
    } else {
      MenuBarItemImage.enableIcons(in: menu)
    }
    return menu
  }

  private func removeMenuIcons(from menu: NSMenu) {
    for item in menu.items {
      item.image = nil
      if let child = item.submenu { removeMenuIcons(from: child) }
    }
  }

  /// Returns the submenu for secondary application commands, or nil for the full list.
  private func addCommandGroups(
    to menu: NSMenu,
    modern: Bool,
    viewModel: ScreenCaptureViewModel,
    shortcutManager: KeyboardShortcutManager
  ) -> NSMenu? {
    let store = menuBarCustomizationStore
    func commands(_ kinds: [MenuBarItemKind]) -> [NSMenuItem] {
      kinds.filter { $0 != .automations || !AutomationStore.shared.automations(for: .menuBar).isEmpty }
        .map { makeMenuItem(for: $0, viewModel: viewModel, shortcutManager: shortcutManager) }
    }
    func append(_ items: [NSMenuItem]) {
      guard !items.isEmpty else { return }
      items.forEach { menu.addItem($0) }
      menu.addItem(.separator())
    }
    func more(_ title: String, icon: String, items: [NSMenuItem]) -> NSMenuItem {
      let parent = NSMenuItem(title: title, action: nil, keyEquivalent: "")
      parent.image = MenuBarItemImage.symbol(icon)
      let child = NSMenu(title: title)
      child.autoenablesItems = false
      items.forEach { child.addItem($0) }
      parent.submenu = child
      return parent
    }
    guard modern else {
      for group in MenuBarItemGroup.allCases {
        append(commands(store.orderedVisibleItems(for: group)))
      }
      return nil
    }

    let layout = store.layout
    var captures = commands(layout.primary)
    if !layout.overflow.isEmpty {
      captures.append(more(L10n.SettingsLayout.moreCaptures, icon: "ellipsis.circle", items: commands(layout.overflow)))
    }
    let extra = store.orderedVisibleItems(for: .capture).filter { !MenuBarLayout.captures.contains($0) }
    append(captures + commands(extra))
    let recording = store.orderedVisibleItems(for: .recording)
    let tools = store.orderedVisibleItems(for: .tools)
    if layout.mode == .full {
      append(commands(recording))
      append(commands(tools))
      return nil
    }

    append(commands(recording.filter { $0 == .recordScreen }))
    let isPrimary: (MenuBarItemKind) -> Bool = { $0 == .openAnnotate || $0 == .openHistory }
    let secondary = recording.filter { $0 != .recordScreen } + tools.filter { !isPrimary($0) }
    let moreTools = more(L10n.SettingsLayout.moreTools, icon: "wrench.and.screwdriver", items: commands(secondary))
    if !secondary.isEmpty { moreTools.submenu?.addItem(.separator()) }
    append(commands(tools.filter(isPrimary)) + [moreTools])
    return moreTools.submenu
  }

  // MARK: - Menu Item Factory

  /// Builds a configured menu entry for a customizable item. Titles, icons,
  /// actions, shortcuts, and enabled states are identical to the original
  /// fixed menu regardless of user ordering or visibility.
  private func makeMenuItem(
    for kind: MenuBarItemKind,
    viewModel: ScreenCaptureViewModel,
    shortcutManager: KeyboardShortcutManager
  ) -> NSMenuItem {
    switch kind {
    case .allInOne:
      let item = NSMenuItem(
        title: L10n.AllInOne.captureTitle,
        action: #selector(captureAllInOneAction),
        keyEquivalent: ""
      )
      applyConfiguredShortcut(item, for: .allInOne, using: shortcutManager)
      item.target = self
      item.image = MenuBarItemImage.symbol("viewfinder")
      item.isEnabled = viewModel.hasPermission
      return item

    case .captureArea:
      let item = NSMenuItem(
        title: L10n.Actions.captureArea,
        action: #selector(captureAreaAction),
        keyEquivalent: ""
      )
      applyConfiguredShortcut(item, for: .area, using: shortcutManager)
      item.target = self
      item.image = MenuBarItemImage.symbol("crop")
      item.isEnabled = viewModel.hasPermission
      return item

    case .captureAreaAnnotate:
      let item = NSMenuItem(
        title: L10n.Actions.captureAreaAnnotate,
        action: #selector(captureAreaAnnotateAction),
        keyEquivalent: ""
      )
      applyConfiguredShortcut(item, for: .areaAnnotate, using: shortcutManager)
      item.target = self
      item.image = MenuBarItemImage.symbol("pencil.and.scribble")
      item.isEnabled = viewModel.hasPermission
      return item

    case .captureApplication:
      let item = NSMenuItem(
        title: L10n.PreferencesShortcuts.applicationCaptureTitle,
        action: #selector(captureApplicationAction),
        keyEquivalent: ""
      )
      configureOverlayMenuItem(
        item,
        base: L10n.PreferencesShortcuts.applicationCaptureTitle,
        shortcut: CaptureOverlayShortcutSettings.applicationCaptureShortcut,
        parentKind: .area,
        using: shortcutManager
      )
      item.target = self
      item.image = MenuBarItemImage.symbol("macwindow")
      item.isEnabled = viewModel.hasPermission
      return item

    case .captureFullscreen:
      let item = NSMenuItem(
        title: L10n.Actions.captureFullscreen,
        action: #selector(captureFullscreenAction),
        keyEquivalent: ""
      )
      applyConfiguredShortcut(item, for: .fullscreen, using: shortcutManager)
      item.target = self
      item.image = MenuBarItemImage.symbol("rectangle.dashed")
      item.isEnabled = viewModel.hasPermission
      return item

    case .captureDelayed:
      let item = NSMenuItem(
        title: L10n.Menu.delayedCapture(CaptureDelayOption.current().seconds),
        action: #selector(captureDelayedAction),
        keyEquivalent: ""
      )
      applyConfiguredShortcut(item, for: .delayedCapture, using: shortcutManager)
      item.target = self
      item.image = MenuBarItemImage.symbol("timer")
      item.isEnabled = viewModel.hasPermission
      return item

    case .captureDelayedFullscreen:
      let item = NSMenuItem(
        title: L10n.Menu.delayedFullscreenCapture(CaptureDelayOption.current().seconds),
        action: #selector(captureDelayedFullscreenAction),
        keyEquivalent: ""
      )
      applyConfiguredShortcut(item, for: .delayedFullscreen, using: shortcutManager)
      item.target = self
      item.image = MenuBarItemImage.symbol("display")
      item.isEnabled = viewModel.hasPermission
      return item

    case .captureActiveWindow:
      let item = NSMenuItem(
        title: L10n.Actions.captureActiveWindow,
        action: #selector(captureActiveWindowAction),
        keyEquivalent: ""
      )
      applyConfiguredShortcut(item, for: .activeWindow, using: shortcutManager)
      item.target = self
      item.image = MenuBarItemImage.symbol("macwindow.on.rectangle")
      item.isEnabled = viewModel.hasPermission
      return item

    case .scrollingCapture:
      let item = NSMenuItem(
        title: L10n.Actions.scrollingCapture,
        action: #selector(captureScrollingAction),
        keyEquivalent: ""
      )
      applyConfiguredShortcut(item, for: .scrollingCapture, using: shortcutManager)
      item.target = self
      item.image = MenuBarItemImage.symbol("arrow.up.and.down")
      item.isEnabled = viewModel.hasPermission && !ScrollingCaptureCoordinator.shared.isActive
      return item

    case .captureOCR:
      let item = NSMenuItem(
        title: L10n.Actions.captureTextOCR,
        action: #selector(captureOCRAction),
        keyEquivalent: ""
      )
      applyConfiguredShortcut(item, for: .ocr, using: shortcutManager)
      item.target = self
      item.image = MenuBarItemImage.symbol("text.viewfinder")
      item.isEnabled = viewModel.hasPermission
      return item

    case .captureTranslate:
      let item = NSMenuItem(
        title: L10n.Translate.actionTitle,
        action: #selector(captureTranslateAction),
        keyEquivalent: ""
      )
      applyConfiguredShortcut(item, for: .translate, using: shortcutManager)
      item.target = self
      item.image = MenuBarItemImage.symbol("translate")
      item.isEnabled = viewModel.hasPermission
      return item

    case .captureSmartElement:
      let item = NSMenuItem(
        title: L10n.Actions.captureSmartElement,
        action: #selector(captureSmartElementAction),
        keyEquivalent: ""
      )
      applyConfiguredShortcut(item, for: .smartElement, using: shortcutManager)
      item.target = self
      item.image = MenuBarItemImage.symbol("dot.viewfinder")
      item.isEnabled = viewModel.hasPermission
      return item

    case .captureObjectCutout:
      let item = NSMenuItem(
        title: GlobalShortcutKind.objectCutout.displayName,
        action: #selector(captureObjectCutoutAction),
        keyEquivalent: ""
      )
      applyConfiguredShortcut(item, for: .objectCutout, using: shortcutManager)
      item.target = self
      item.image = MenuBarItemImage.symbol("person.crop.rectangle")
      if #available(macOS 14.0, *) {
        item.isEnabled = viewModel.hasPermission
      } else {
        item.isEnabled = false
      }
      return item

    case .recordScreen:
      let item = NSMenuItem(
        title: L10n.Menu.recordScreen,
        action: #selector(recordScreenAction),
        keyEquivalent: ""
      )
      applyConfiguredShortcut(item, for: .recording, using: shortcutManager)
      item.target = self
      item.image = MenuBarItemImage.symbol("record.circle")
      item.isEnabled = viewModel.hasPermission && !recorder.isActive
      return item

    case .recordApplication:
      let item = NSMenuItem(
        title: L10n.PreferencesShortcuts.applicationRecordingTitle,
        action: #selector(recordApplicationAction),
        keyEquivalent: ""
      )
      configureOverlayMenuItem(
        item,
        base: L10n.PreferencesShortcuts.applicationRecordingTitle,
        shortcut: CaptureOverlayShortcutSettings.recordingApplicationCaptureShortcut,
        parentKind: .recording,
        using: shortcutManager
      )
      item.target = self
      item.image = MenuBarItemImage.symbol("square.on.square")
      item.isEnabled = viewModel.hasPermission && !recorder.isActive
      return item

    case .openAnnotate:
      let item = NSMenuItem(
        title: L10n.Actions.openAnnotate,
        action: #selector(openAnnotateAction),
        keyEquivalent: ""
      )
      applyConfiguredShortcut(item, for: .annotate, using: shortcutManager)
      item.target = self
      item.image = MenuBarItemImage.symbol("pencil.and.outline")
      item.isEnabled = true
      return item

    case .combineImages:
      let item = NSMenuItem(
        title: L10n.Combine.open,
        action: #selector(openCombineImagesAction),
        keyEquivalent: ""
      )
      item.target = self
      item.image = MenuBarItemImage.symbol("rectangle.3.group")
      item.isEnabled = true
      return item

    case .pickColor:
      let item = NSMenuItem(
        title: L10n.Actions.pickColor,
        action: #selector(pickColorAction),
        keyEquivalent: ""
      )
      applyConfiguredShortcut(item, for: .pickColor, using: shortcutManager)
      item.target = self
      item.image = MenuBarItemImage.symbol("eyedropper")
      item.isEnabled = viewModel.hasPermission
      return item

    case .measureScreen:
      let item = NSMenuItem(
        title: L10n.Actions.measureScreen,
        action: #selector(measureScreenAction),
        keyEquivalent: ""
      )
      applyConfiguredShortcut(item, for: .measureScreen, using: shortcutManager)
      item.target = self
      item.image = MenuBarItemImage.symbol("ruler")
      item.isEnabled = viewModel.hasPermission
      return item

    case .editVideo:
      let item = NSMenuItem(
        title: L10n.Menu.editVideo,
        action: #selector(editVideoAction),
        keyEquivalent: ""
      )
      applyConfiguredShortcut(item, for: .videoEditor, using: shortcutManager)
      item.target = self
      item.image = MenuBarItemImage.symbol("film")
      item.isEnabled = true
      return item

    case .cloudUploads:
      let item = NSMenuItem(
        title: L10n.Actions.cloudUploads,
        action: #selector(openCloudUploadsAction),
        keyEquivalent: ""
      )
      applyConfiguredShortcut(item, for: .cloudUploads, using: shortcutManager)
      item.target = self
      item.image = MenuBarItemImage.symbol("icloud.and.arrow.up")
      item.isEnabled = CloudManager.shared.isConfigured
      return item

    case .openHistory:
      let item = NSMenuItem(
        title: L10n.Actions.openHistory,
        action: #selector(openHistoryAction),
        keyEquivalent: ""
      )
      applyConfiguredShortcut(item, for: .history, using: shortcutManager)
      item.target = self
      item.image = MenuBarItemImage.symbol("clock.arrow.circlepath")
      item.isEnabled = true
      return item

    case .shortcutList:
      let item = NSMenuItem(
        title: L10n.Menu.keyboardShortcuts,
        action: #selector(showShortcutListAction),
        keyEquivalent: ""
      )
      applyConfiguredShortcut(item, for: .shortcutList, using: shortcutManager)
      item.target = self
      item.image = MenuBarItemImage.symbol("list.bullet.rectangle")
      item.isEnabled = true
      return item

    case .checkForUpdates:
      let item = NSMenuItem(
        title: L10n.Menu.checkForUpdates,
        action: #selector(checkForUpdatesAction),
        keyEquivalent: ""
      )
      item.target = self
      item.image = MenuBarItemImage.symbol("arrow.triangle.2.circlepath")
      item.isEnabled = true
      return item

    case .screenMemory:
      return makeScreenMemoryMenuItem(viewModel: viewModel, shortcutManager: shortcutManager)

    case .automations:
      return makeAutomationsMenuItem(viewModel: viewModel)
    }
  }

  /// "Automations" submenu: automations marked for the menu bar, then "Manage Automations…".
  private func makeAutomationsMenuItem(viewModel: ScreenCaptureViewModel) -> NSMenuItem {
    let item = NSMenuItem(title: L10n.Automations.menuTitle, action: nil, keyEquivalent: "")
    item.image = MenuBarItemImage.symbol("bolt")
    item.isEnabled = true

    let submenu = NSMenu()
    submenu.autoenablesItems = false
    for automation in AutomationStore.shared.automations(for: .menuBar) {
      let entry = NSMenuItem(
        title: automation.displayName,
        action: #selector(runAutomationMenuAction(_:)),
        keyEquivalent: ""
      )
      if KeyboardShortcutManager.shared.isEnabled,
         let hotkey = automation.hotkey, let keyEquivalent = hotkey.menuKeyEquivalent {
        entry.keyEquivalent = keyEquivalent
        entry.keyEquivalentModifierMask = hotkey.menuModifierFlags
      }
      entry.representedObject = automation.id
      entry.target = self
      entry.image = MenuBarItemImage.symbol(automation.symbol ?? automation.captureSpec?.mode.symbol ?? "bolt")
      entry.isEnabled = viewModel.hasPermission
      submenu.addItem(entry)
    }
    submenu.addItem(NSMenuItem.separator())
    let manage = NSMenuItem(
      title: L10n.Automations.manageAutomations,
      action: #selector(openAutomationsSettingsAction),
      keyEquivalent: ""
    )
    manage.target = self
    manage.image = MenuBarItemImage.symbol("gearshape")
    manage.isEnabled = true
    submenu.addItem(manage)
    item.submenu = submenu
    return item
  }

  /// "Screen Memory" submenu: capture OCR text card or Quick Access pin, scrolling capture, and visibility toggle.
  private func makeScreenMemoryMenuItem(
    viewModel: ScreenCaptureViewModel,
    shortcutManager: KeyboardShortcutManager
  ) -> NSMenuItem {
    let item = NSMenuItem(title: L10n.ScreenMemory.title, action: nil, keyEquivalent: "")
    item.image = MenuBarItemImage.symbol("rectangle.stack")
    item.isEnabled = true

    let submenu = NSMenu()
    submenu.autoenablesItems = false

    let captureItem = NSMenuItem(
      title: L10n.ScreenMemory.menuCapture,
      action: #selector(screenMemoryCaptureAction),
      keyEquivalent: ""
    )
    applyConfiguredShortcut(captureItem, for: .screenMemory, using: shortcutManager)
    captureItem.target = self
    captureItem.image = MenuBarItemImage.symbol("viewfinder")
    captureItem.isEnabled = viewModel.hasPermission
    submenu.addItem(captureItem)

    let scrollingItem = NSMenuItem(
      title: L10n.ScreenMemory.menuScrolling,
      action: #selector(screenMemoryScrollingAction),
      keyEquivalent: ""
    )
    scrollingItem.target = self
    scrollingItem.image = MenuBarItemImage.symbol("arrow.up.and.down")
    scrollingItem.isEnabled = viewModel.hasPermission && !ScrollingCaptureCoordinator.shared.isActive
    submenu.addItem(scrollingItem)

    if ScreenMemoryCoordinator.shared.hasActiveCards {
      submenu.addItem(NSMenuItem.separator())
      let isHidden = ScreenMemoryCoordinator.shared.areCardsHidden
      let toggleItem = NSMenuItem(
        title: isHidden ? L10n.ScreenMemory.menuShowAll : L10n.ScreenMemory.menuHideAll,
        action: #selector(screenMemoryToggleVisibilityAction),
        keyEquivalent: ""
      )
      toggleItem.target = self
      toggleItem.image = MenuBarItemImage.symbol(isHidden ? "eye" : "eye.slash")
      toggleItem.isEnabled = true
      submenu.addItem(toggleItem)
    }

    item.submenu = submenu
    return item
  }

  @objc private func screenMemoryCaptureAction() {
    logMenuAction("screenMemoryCapture")
    DispatchQueue.main.async { [weak self] in
      self?.viewModel?.startScreenMemoryCapture()
    }
  }

  @objc private func screenMemoryScrollingAction() {
    logMenuAction("screenMemoryScrolling")
    DispatchQueue.main.async { [weak self] in
      self?.viewModel?.startScreenMemoryCapture(scrolling: true)
    }
  }

  @objc private func screenMemoryToggleVisibilityAction() {
    logMenuAction("screenMemoryToggleVisibility")
    ScreenMemoryCoordinator.shared.toggleCardsVisibility()
  }

  @objc private func runAutomationMenuAction(_ sender: NSMenuItem) {
    guard let id = sender.representedObject as? UUID else { return }
    // Start after menu tracking ends so the capture overlay doesn't fight the menu.
    DispatchQueue.main.async {
      Task { @MainActor in
        _ = await AutomationLauncher.shared.launch(.id(id), invocation: .menuBar)
      }
    }
  }

  @objc private func openAutomationsSettingsAction() {
    openPreferencesWindow(tab: .automations)
  }

  // MARK: - Menu Actions

  @objc private func stopRecordingAction() {
    logMenuAction("stopRecording", context: ["state": "\(recorder.state)"])
    stopRecording()
  }

  @objc private func togglePauseRecordingAction() {
    logMenuAction("togglePauseRecording", context: ["state": "\(recorder.state)"])
    recorder.togglePause()
  }

  @objc private func captureAllInOneAction() {
    logMenuAction("captureAllInOne")
    viewModel?.startAllInOneCapture()
  }

  @objc private func captureAreaAction() {
    logMenuAction("captureArea")
    viewModel?.captureArea()
  }

  @objc private func captureAreaAnnotateAction() {
    logMenuAction("captureAreaAnnotate")
    viewModel?.captureAreaAnnotate()
  }

  @objc private func captureApplicationAction() {
    logMenuAction("captureApplication")
    viewModel?.captureApplication()
  }

  @objc private func captureFullscreenAction() {
    logMenuAction("captureFullscreen")
    viewModel?.captureFullscreen()
  }

  @objc private func captureDelayedAction() {
    logMenuAction("captureDelayed")
    viewModel?.captureDelayed()
  }

  @objc private func captureDelayedFullscreenAction() {
    logMenuAction("captureDelayedFullscreen")
    viewModel?.captureDelayedFullscreen()
  }

  @objc private func captureActiveWindowAction() {
    logMenuAction("captureActiveWindow")
    viewModel?.captureActiveWindow()
  }

  @objc private func captureScrollingAction() {
    logMenuAction("captureScrolling")
    viewModel?.captureScrolling()
  }

  @objc private func captureOCRAction() {
    logMenuAction("captureOCR")
    viewModel?.captureOCR()
  }

  @objc private func captureTranslateAction() {
    logMenuAction("captureTranslate")
    viewModel?.captureTranslate()
  }

  @objc private func captureSmartElementAction() {
    logMenuAction("captureSmartElement")
    SmartElementCaptureController.shared.startCapture()
  }

  @objc private func captureObjectCutoutAction() {
    logMenuAction("captureObjectCutout")
    viewModel?.captureObjectCutout()
  }

  @objc private func recordScreenAction() {
    logMenuAction("recordScreen")
    viewModel?.startRecordingFlow()
  }

  @objc private func recordApplicationAction() {
    logMenuAction("recordApplication")
    viewModel?.startApplicationRecordingFlow()
  }

  @objc private func openAnnotateAction() {
    logMenuAction("openAnnotate")
    AnnotateManager.shared.openEmptyAnnotation()
  }

  @objc private func openCombineImagesAction() {
    logMenuAction("openCombineImages")
    CombineImagesCoordinator.shared.presentPicker()
  }

  @objc private func pickColorAction() {
    logMenuAction("pickColor")
    viewModel?.pickColor()
  }

  @objc private func measureScreenAction() {
    logMenuAction("measureScreen")
    viewModel?.measureScreen()
  }

  @objc private func editVideoAction() {
    logMenuAction("editVideo")
    VideoEditorManager.shared.openEmptyEditor()
  }

  @objc private func openCloudUploadsAction() {
    logMenuAction(
      "openCloudUploads",
      context: ["cloudConfigured": CloudManager.shared.isConfigured ? "true" : "false"]
    )
    let didShow = CloudUploadHistoryWindowController.shared.toggleWindow()
    DiagnosticLogger.shared.log(
      .debug,
      .cloud,
      "Cloud uploads window toggled",
      context: ["shown": didShow ? "true" : "false"]
    )
    if didShow {
      NSApp.activate(ignoringOtherApps: true)
    }
  }

  @objc private func openHistoryAction() {
    logMenuAction("openHistory")
    HistoryFloatingManager.shared.toggle()
  }

  @objc private func showShortcutListAction() {
    logMenuAction("showShortcutList")
    ShortcutOverlayManager.shared.toggle()
  }

  @objc private func grantPermissionAction() {
    logMenuAction("grantPermission")
    viewModel?.requestPermission()
  }

  @objc private func checkForUpdatesAction() {
    logMenuAction("checkForUpdates")
    UpdaterManager.shared.checkForUpdates()
  }

  @objc private func showPendingFeatureIntroAction() {
    logMenuAction("showPendingFeatureIntro")
    if let campaign = FeatureIntroManager.shared.getPendingCampaign() {
      FeatureIntroManager.shared.showCampaign(campaign)
    }
  }

  @objc private func reportProblemAction() {
    logMenuAction("reportProblem")
    CrashReportService.presentAlert()
    didDetectCrash = false
  }

  @objc private func toggleDesign() {
    let defaults = UserDefaults.standard
    let key = PreferencesKeys.useNewDesign
    defaults.set(!defaults.bool(forKey: key), forKey: key)
  }

  @objc private func openPreferencesAction() {
    logMenuAction("openPreferences")
    openPreferencesWindow()
  }

  @objc private func replayOnboardingAction() {
    logMenuAction("replayOnboarding")
    OnboardingFlowView.resetOnboarding()
    SnapzyOnboardingWindowController.shared.close()
    PreferencesWindowController.shared.close()

    // Let the status-bar menu finish dismissing before presenting the onboarding window.
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
      NotificationCenter.default.post(name: .showOnboarding, object: nil)
    }
  }

  func openCaptureAllInOnePreferences() {
    let entry = PreferencesSearchEntry(
      .capture,
      section: L10n.AllInOne.title,
      title: L10n.AllInOne.title,
      anchored: false
    ).inPane("allInOne")
    PreferencesNavigationState.shared.reveal(entry)
    presentPreferencesWindow(tab: .capture)
  }

  func openPreferencesWindow(tab: PreferencesTab? = nil) {
    if let tab {
      PreferencesNavigationState.shared.select(tab)
    }
    DiagnosticLogger.shared.log(
      .info,
      .preferences,
      "Preferences window requested",
      context: ["tab": tab.map { "\($0)" } ?? "current"]
    )
    presentPreferencesWindow(tab: tab)
  }

  private func presentPreferencesWindow(tab: PreferencesTab? = nil) {
    // Elevate to regular app so Snapzy appears in top-left menu bar
    if !didElevateForSettings {
      NSApp.setActivationPolicy(.regular)
      didElevateForSettings = true
      DiagnosticLogger.shared.log(.debug, .ui, "Activation policy elevated for preferences window")

      // Observe when Settings window closes to revert policy
      NotificationCenter.default.addObserver(
        self,
        selector: #selector(windowDidClose(_:)),
        name: NSWindow.willCloseNotification,
        object: nil
      )
    }

    PreferencesWindowController.shared.show(tab: tab)

    if let window = PreferencesWindowController.shared.window {
      trackedPreferencesWindow = window
      syncTrackedPreferencesWindowExclusion()
    }
  }

  // MARK: - Settings Scene Trigger

  /// The app menu can lag behind the activation policy transition, so the
  /// Settings menu item lookup retries a few times before falling back.
  private static let settingsTriggerMaxAttempts = 5
  private static let settingsTriggerRetryDelay: TimeInterval = 0.1

  /// Physical key that macOS binds to the "Settings…" app menu item.
  private static let settingsShortcutKeyCode = UInt16(kVK_ANSI_Comma)

  private func attemptToTriggerSettings(remainingAttempts: Int) {
    if let mainMenu = NSApp.mainMenu,
       let settingsItem = Self.findSettingsMenuItem(
         in: mainMenu,
         shortcutCharacter: Self.settingsShortcutCharacter()
       ),
       let parentMenu = settingsItem.menu,
       let itemIndex = parentMenu.items.firstIndex(of: settingsItem) {
      parentMenu.performActionForItem(at: itemIndex)
      return
    }

    if remainingAttempts > 1 {
      DispatchQueue.main.asyncAfter(deadline: .now() + Self.settingsTriggerRetryDelay) { [weak self] in
        self?.attemptToTriggerSettings(remainingAttempts: remainingAttempts - 1)
      }
    } else {
      DiagnosticLogger.shared.log(
        .warning,
        .preferences,
        "Settings menu item not found; falling back to responder-chain action"
      )
      NSApp.sendAction(Selector(("showSettingsWindow:")), to: nil, from: nil)
    }
  }

  /// Finds the "Settings…" menu item created by the SwiftUI `Settings` scene.
  ///
  /// The scene item uses a private action (`menuAction:`), so when no standard
  /// action selector matches, it is identified by its shortcut: Command plus
  /// the character the physical comma key produces on the active keyboard
  /// layout. AppKit mirrors the item's key equivalent to that character
  /// ("," on U.S., "ö" on Turkish Q), which is why matching must be
  /// layout-aware (issue #311). The shortcut match is scoped to the
  /// application menu to avoid colliding with unrelated items.
  static func findSettingsMenuItem(in mainMenu: NSMenu, shortcutCharacter: String) -> NSMenuItem? {
    if let actionMatch = findMenuItem(in: mainMenu, where: { item in
      item.action == Selector(("showSettingsWindow:"))
        || item.action == Selector(("showPreferencesWindow:"))
    }) {
      return actionMatch
    }

    guard let appMenu = mainMenu.items.first?.submenu else { return nil }
    return appMenu.items.first { item in
      item.keyEquivalentModifierMask.contains(.command)
        && !item.keyEquivalent.isEmpty
        && (item.keyEquivalent == shortcutCharacter || item.keyEquivalent == ",")
    }
  }

  private static func findMenuItem(in menu: NSMenu, where predicate: (NSMenuItem) -> Bool) -> NSMenuItem? {
    for item in menu.items {
      if predicate(item) { return item }
      if let submenu = item.submenu, let found = findMenuItem(in: submenu, where: predicate) {
        return found
      }
    }
    return nil
  }

  /// Character produced by the physical comma key on the active keyboard
  /// layout; falls back to "," when the layout cannot be translated.
  private static func settingsShortcutCharacter() -> String {
    guard let inputSource = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(),
          let layoutDataRef = TISGetInputSourceProperty(inputSource, kTISPropertyUnicodeKeyLayoutData)
    else { return "," }

    let layoutData = Unmanaged<CFData>.fromOpaque(layoutDataRef).takeUnretainedValue() as Data
    let translated = layoutData.withUnsafeBytes { buffer -> String? in
      guard let baseAddress = buffer.baseAddress else { return nil }
      let keyboardLayout = UnsafePointer<UCKeyboardLayout>(OpaquePointer(baseAddress))
      var deadKeyState: UInt32 = 0
      var chars = [UniChar](repeating: 0, count: 4)
      var length = 0
      let status = UCKeyTranslate(
        keyboardLayout,
        settingsShortcutKeyCode,
        UInt16(kUCKeyActionDown),
        0,
        UInt32(LMGetKbdType()),
        OptionBits(kUCKeyTranslateNoDeadKeysBit),
        &deadKeyState,
        chars.count,
        &length,
        &chars
      )
      guard status == noErr, length > 0 else { return nil }
      return String(utf16CodeUnits: chars, count: length)
    }

    return translated ?? ","
  }

  @objc private func windowDidClose(_ notification: Notification) {
    let closingWindow = notification.object as? NSWindow
    if let window = closingWindow, trackedPreferencesWindow === window {
      DiagnosticLogger.shared.log(.debug, .preferences, "Tracked preferences window closed")
      trackedPreferencesWindow = nil
      removeTrackedPreferencesWindowExclusion()
    }

    // Check if any visible windows remain (excluding status bar popover and the closing window)
    let visibleWindows = NSApp.windows.filter { window in
      window.isVisible &&
      window !== closingWindow &&
      window.className != "NSStatusBarWindow" &&
      window.level == .normal
    }

    // If no visible windows, revert to accessory (menu bar only) mode
    if visibleWindows.isEmpty && didElevateForSettings {
      NSApp.setActivationPolicy(.accessory)
      didElevateForSettings = false
      DiagnosticLogger.shared.log(.debug, .ui, "Activation policy restored after preferences closed")
      NotificationCenter.default.removeObserver(
        self,
        name: NSWindow.willCloseNotification,
        object: nil
      )
    }
  }

  @objc private func quitAction() {
    logMenuAction("quit")
    NSApp.terminate(nil)
  }

  private func logMenuAction(_ action: String, context: [String: String]? = nil) {
    DiagnosticLogger.shared.log(
      .info,
      .action,
      "Menu action invoked",
      context: {
        var values = context ?? [:]
        values["action"] = action
        return values
      }()
    )
  }

  private func applyConfiguredShortcut(
    _ item: NSMenuItem,
    for kind: GlobalShortcutKind,
    using manager: KeyboardShortcutManager
  ) {
    guard manager.isEnabled, manager.isShortcutEnabled(for: kind) else {
      item.keyEquivalent = ""
      item.keyEquivalentModifierMask = []
      return
    }

    let config = manager.shortcut(for: kind)
    guard let config, let keyEquivalent = config.menuKeyEquivalent else {
      item.keyEquivalent = ""
      item.keyEquivalentModifierMask = []
      return
    }

    item.keyEquivalent = keyEquivalent
    item.keyEquivalentModifierMask = config.menuModifierFlags
  }

  private func configureOverlayMenuItem(
    _ item: NSMenuItem,
    base: String,
    shortcut: CaptureOverlayShortcut?,
    parentKind: GlobalShortcutKind,
    using manager: KeyboardShortcutManager
  ) {
    guard manager.isEnabled, let shortcut else {
      item.title = base
      item.keyEquivalent = ""
      item.keyEquivalentModifierMask = []
      return
    }

    if shortcut.isIndependent {
      item.title = base
      guard let config = shortcut.independentShortcutConfig,
            let keyEquivalent = config.menuKeyEquivalent else {
        item.keyEquivalent = ""
        item.keyEquivalentModifierMask = []
        return
      }

      item.keyEquivalent = keyEquivalent
      item.keyEquivalentModifierMask = config.menuModifierFlags
      return
    }

    let childDisplay = CaptureOverlayShortcut.inlineDisplay(parts: shortcut.displayParts)
    guard manager.isShortcutEnabled(for: parentKind),
          let parentConfig = manager.shortcut(for: parentKind),
          let parentKeyEquivalent = parentConfig.menuKeyEquivalent else {
      item.title = base
      item.keyEquivalent = ""
      item.keyEquivalentModifierMask = []
      return
    }

    item.title = "\(base) \(childDisplay)"
    item.keyEquivalent = parentKeyEquivalent
    item.keyEquivalentModifierMask = parentConfig.menuModifierFlags
  }

  private func schedulePreferencesWindowTracking(excludingWindowNumbers existingWindowNumbers: Set<Int>) {
    pendingPreferencesWindowTrackingWorkItem?.cancel()
    DiagnosticLogger.shared.log(
      .debug,
      .preferences,
      "Preferences window tracking scheduled",
      context: ["existingWindows": "\(existingWindowNumbers.count)"]
    )

    let workItem = DispatchWorkItem { [weak self] in
      self?.trackPreferencesWindow(excludingWindowNumbers: existingWindowNumbers, remainingAttempts: 12)
    }
    pendingPreferencesWindowTrackingWorkItem = workItem
    DispatchQueue.main.async(execute: workItem)
  }

  private func trackPreferencesWindow(excludingWindowNumbers existingWindowNumbers: Set<Int>, remainingAttempts: Int) {
    pendingPreferencesWindowTrackingWorkItem = nil

    if let trackedPreferencesWindow, trackedPreferencesWindow.isVisible {
      syncTrackedPreferencesWindowExclusion()
      return
    }

    if let candidate = NSApp.windows.first(where: {
      $0.isVisible &&
      $0.level == .normal &&
      $0.className != "NSStatusBarWindow" &&
      !existingWindowNumbers.contains($0.windowNumber)
    }) {
      trackedPreferencesWindow = candidate
      DiagnosticLogger.shared.log(
        .debug,
        .preferences,
        "Preferences window tracked",
        context: ["windowNumber": "\(candidate.windowNumber)"]
      )
      syncTrackedPreferencesWindowExclusion()
      return
    }

    guard remainingAttempts > 1 else {
      DiagnosticLogger.shared.log(.warning, .preferences, "Preferences window tracking timed out")
      return
    }

    let workItem = DispatchWorkItem { [weak self] in
      self?.trackPreferencesWindow(
        excludingWindowNumbers: existingWindowNumbers,
        remainingAttempts: remainingAttempts - 1
      )
    }
    pendingPreferencesWindowTrackingWorkItem = workItem
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.05, execute: workItem)
  }

  private func syncTrackedPreferencesWindowExclusion() {
    guard let trackedPreferencesWindow, trackedPreferencesWindow.isVisible else {
      removeTrackedPreferencesWindowExclusion()
      return
    }

    let windowID = CGWindowID(trackedPreferencesWindow.windowNumber)

    guard recorder.isActive else {
      removeTrackedPreferencesWindowExclusion()
      return
    }

    guard trackedPreferencesExcludedWindowID != windowID else { return }

    let previousWindowID = trackedPreferencesExcludedWindowID
    trackedPreferencesExcludedWindowID = windowID
    DiagnosticLogger.shared.log(
      .debug,
      .recording,
      "Preferences window added to runtime recording exclusion",
      context: ["windowID": "\(windowID)"]
    )

    Task { @MainActor [weak self] in
      guard let self else { return }
      if let previousWindowID, previousWindowID != windowID {
        await self.recorder.removeRuntimeExcludedWindow(windowID: previousWindowID)
      }
      await self.recorder.addRuntimeExcludedWindow(windowID: windowID)
    }
  }

  private func removeTrackedPreferencesWindowExclusion() {
    guard let windowID = trackedPreferencesExcludedWindowID else { return }
    trackedPreferencesExcludedWindowID = nil
    DiagnosticLogger.shared.log(
      .debug,
      .recording,
      "Preferences window removed from runtime recording exclusion",
      context: ["windowID": "\(windowID)"]
    )

    Task { @MainActor [weak self] in
      guard let self else { return }
      await self.recorder.removeRuntimeExcludedWindow(windowID: windowID)
    }
  }

  #if DEBUG
    var didElevateForSettingsForTesting: Bool {
      get { didElevateForSettings }
      set { didElevateForSettings = newValue }
    }

    var trackedPreferencesWindowForTesting: NSWindow? {
      get { trackedPreferencesWindow }
      set { trackedPreferencesWindow = newValue }
    }

    func simulateWindowDidClose(notification: Notification) {
      windowDidClose(notification)
    }

    var isHoverBarVisibleForTesting: Bool { isHoverBarVisible }
    var showsRecordingTimeOnMenuBarForTesting: Bool { showsRecordingTimeOnMenuBar }
  #endif
}
