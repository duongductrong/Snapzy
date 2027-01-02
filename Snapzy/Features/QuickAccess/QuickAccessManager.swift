//
//  QuickAccessManager.swift
//  Snapzy
//
//  State management for quick access screenshot stack
//

import AppKit
import Carbon.HIToolbox
import Combine
import Foundation
import os.log
import SwiftUI

private let logger = Logger(subsystem: "Snapzy", category: "QuickAccessManager")

enum QuickAccessAnimationStyle: String, CaseIterable, Identifiable {
  case slide
  case scale

  var id: String {
    rawValue
  }

  var displayName: String {
    switch self {
    case .slide: L10n.PreferencesQuickAccess.animationStyleSlide
    case .scale: L10n.PreferencesQuickAccess.animationStyleScale
    }
  }
}

/// Manages the quick access screenshot preview stack
@MainActor
final class QuickAccessManager: ObservableObject {
  static let shared = QuickAccessManager()

  // MARK: - Published State

  @Published private(set) var items: [QuickAccessItem] = [] {
    didSet {
      refreshPanelInteractionMetrics()
      invalidateHoverIfItemGone()
      pruneDragSelection()
      syncEdgePeeks()
    }
  }

  /// Click order is also the pasteboard order, independent of stack reordering.
  @Published private(set) var dragSelection: [UUID] = []

  /// Cards brought back from the edge, oldest restore first.
  private var restoredItemIDs: [UUID] = []

  @Published var position: QuickAccessPosition = .bottomRight {
    didSet {
      UserDefaults.standard.set(position.rawValue, forKey: Keys.position)
      panelController.updatePosition(position)
      syncEdgePeeks()
    }
  }

  @Published var isEnabled: Bool = true {
    didSet {
      UserDefaults.standard.set(isEnabled, forKey: Keys.enabled)
      if !isEnabled {
        dismissAll()
      }
    }
  }

  @Published var autoDismissEnabled: Bool = true {
    didSet {
      UserDefaults.standard.set(autoDismissEnabled, forKey: Keys.autoDismissEnabled)
    }
  }

  @Published var hideCardWhenWindowOpen: Bool = true {
    didSet {
      UserDefaults.standard.set(hideCardWhenWindowOpen, forKey: Keys.hideCardWhenWindowOpen)
      refreshPanelInteractionMetrics()
      pruneDragSelection()
    }
  }

  @Published var animationStyle: QuickAccessAnimationStyle = .slide {
    didSet {
      UserDefaults.standard.set(animationStyle.rawValue, forKey: Keys.quickAccessAnimationStyle)
    }
  }

  @Published var autoDismissDelay: TimeInterval = 10 {
    didSet {
      UserDefaults.standard.set(autoDismissDelay, forKey: Keys.autoDismissDelay)
    }
  }

  @Published var overlayScale: Double = 1.0 {
    didSet {
      UserDefaults.standard.set(overlayScale, forKey: Keys.overlayScale)
      // Live-resize panel when slider changes
      if panelController.isVisible {
        panelController.updateSize(
          calculateMaxPanelSize(),
          bezelBleed: QuickAccessLayout.collapseBezelBleed,
          bottomBleed: QuickAccessLayout.collapseBottomBleed
        )
      }
      refreshPanelInteractionMetrics()
      syncEdgePeeks()
    }
  }

  @Published var dragDropEnabled: Bool = true {
    didSet {
      UserDefaults.standard.set(dragDropEnabled, forKey: Keys.dragDropEnabled)
      pruneDragSelection()
    }
  }

  @Published var twoFingerSwipeToDismissEnabled: Bool = true {
    didSet {
      UserDefaults.standard.set(twoFingerSwipeToDismissEnabled, forKey: Keys.twoFingerSwipeToDismissEnabled)
    }
  }

  @Published var swipeSensitivity: Double = 1.0 {
    didSet {
      UserDefaults.standard.set(swipeSensitivity, forKey: Keys.swipeSensitivity)
    }
  }

  @Published var pauseCountdownOnHover: Bool = true {
    didSet {
      UserDefaults.standard.set(pauseCountdownOnHover, forKey: Keys.pauseCountdownOnHover)
    }
  }

  /// When on, swiping a card toward the panel's screen edge tucks it into the
  /// edge instead of running that direction's swipe action (#591). Off by
  /// default so existing swipe-to-dismiss behavior is unchanged.
  @Published var swipeTowardEdgeCollapses: Bool = false {
    didSet {
      UserDefaults.standard.set(swipeTowardEdgeCollapses, forKey: Keys.swipeTowardEdgeCollapses)
    }
  }

  @Published private(set) var openEditorShortcut: ShortcutConfig?
  @Published var openEditorShortcutEnabled: Bool = false {
    didSet {
      UserDefaults.standard.set(openEditorShortcutEnabled, forKey: Keys.openEditorShortcutEnabled)
      if openEditorShortcutEnabled {
        installEditHotKeyIfNeeded()
      } else {
        removeEditHotKey()
      }
    }
  }

  static let defaultOpenEditorShortcut = ShortcutConfig(
    keyCode: UInt32(kVK_Return),
    modifiers: UInt32(cmdKey)
  )

  /// Card the pointer is currently over. Card action shortcuts are only live
  /// while this is non-nil, so it must be cleared on every path that ends a hover.
  ///
  /// Deliberately NOT `@Published`: only this manager reads it (shortcut
  /// targeting), and publishing it would invalidate every manager observer —
  /// including `QuickAccessStackView` and all visible cards — on every hover
  /// enter/exit, re-rendering the stack without changing anything visible.
  private(set) var hoveredItemID: UUID?

  /// Emits when a card action shortcut fires, targeted at the hovered card.
  /// `QuickAccessCardView` owns the availability rules, so it runs the action.
  let cardShortcutTrigger = PassthroughSubject<QuickAccessCardShortcutTrigger, Never>()

  // MARK: - Configuration

  let maxVisibleItems = QuickAccessStackCapacityPolicy.defaultMaxVisibleItems
  let maxCollapsedItems = QuickAccessStackCapacityPolicy.defaultMaxCollapsedItems

  // MARK: - Private

  private let panelController = QuickAccessPanelController()
  private let edgePeekController = QuickAccessEdgePeekController()
  private var screenParametersObserver: NSObjectProtocol?
  private let pinWindowManager = QuickAccessPinWindowManager.shared
  private let fileAccessManager = SandboxFileAccessManager.shared
  private let tempCaptureManager = TempCaptureManager.shared
  /// Monotonic counter stamping the exact collapse order so newly tucked cards
  /// enter at the corner head slot and push previously parked cards smoothly upward.
  private var nextCollapseSequence: UInt64 = 0
  private var dismissTimers: [UUID: QuickAccessCountdownTimer] = [:]
  /// Monotonic per-item save tokens; guards the async save-and-close thumbnail push
  /// against out-of-order arrival when the same item is saved twice quickly.
  private var thumbnailSaveGenerations: [UUID: UInt64] = [:]
  /// Tracks which item IDs are currently being edited (paused by editor)
  private var editingItemIds: Set<UUID> = []
  /// Tracks items doing async work, such as GIF conversion or cloud upload.
  private var activityHoldItemIds: Set<UUID> = []
  private let hoverShortcutRegistry = QuickAccessHoverShortcutRegistry()
  private var editHotKeyRef: EventHotKeyRef?
  private var editHotKeyHandler: EventHandlerRef?
  fileprivate let editHotKeyID = EventHotKeyID(signature: OSType(0x5A51_4145), id: 1)

  // MARK: - UserDefaults Keys (preserved for backward compatibility)

  private enum Keys {
    static let enabled = "floatingScreenshot.enabled"
    static let position = "floatingScreenshot.position"
    static let autoDismissEnabled = "floatingScreenshot.autoDismissEnabled"
    static let hideCardWhenWindowOpen = "quickAccess.hideCardWhenWindowOpen"
    static let quickAccessAnimationStyle = "quickAccess.animationStyle"
    static let autoDismissDelay = "floatingScreenshot.autoDismissDelay"
    static let overlayScale = "floatingScreenshot.overlayScale"
    static let dragDropEnabled = "floatingScreenshot.dragDropEnabled"
    static let twoFingerSwipeToDismissEnabled = "floatingScreenshot.twoFingerSwipeToDismissEnabled"
    static let swipeSensitivity = "floatingScreenshot.swipeSensitivity"
    static let pauseCountdownOnHover = "floatingScreenshot.pauseCountdownOnHover"
    static let swipeTowardEdgeCollapses = "quickAccess.swipeTowardEdgeCollapses"
    static let openEditorShortcut = "quickAccess.openEditorShortcut"
    static let openEditorShortcutEnabled = "quickAccess.openEditorShortcutEnabled"
  }

  private let explicitEmptyShortcutData = Data("null".utf8)

  // MARK: - Init

  private init() {
    loadSettings()
    hoverShortcutRegistry.onTrigger = { [weak self] action in
      self?.handleCardShortcut(action)
    }
    edgePeekController.onRestore = { [weak self] id in
      self?.restoreCollapsedItem(id: id)
    }
    edgePeekController.onCopy = { [weak self] id in
      self?.copyToClipboard(id: id)
    }
    edgePeekController.onCopyInPlace = { [weak self] id in
      self?.copyCollapsedItemInPlace(id: id)
    }
    edgePeekController.onDismiss = { [weak self] id in
      QuickAccessSound.dismiss.play()
      self?.removeItem(id: id)
    }
    edgePeekController.onDragCompleted = { [weak self] id in
      self?.dismissCard(id: id)
    }
    edgePeekController.onOpenEditor = { [weak self] id in
      self?.openEditorForCollapsedItem(id: id)
    }
    edgePeekController.onPin = { [weak self] id, frame in
      self?.pinCollapsedItem(id: id, entranceFrom: frame)
    }
    edgePeekController.onSaveOrReveal = { [weak self] id in
      self?.saveOrRevealCollapsedItem(id: id)
    }
    edgePeekController.onRestoreAll = { [weak self] in
      self?.restoreAllCollapsedItems()
    }
    edgePeekController.onDismissAll = { [weak self] in
      self?.dismissAllCollapsedItems()
    }
    // Display unplugged, resolution or Dock change: keep peek strips on the edge.
    screenParametersObserver = NotificationCenter.default.addObserver(
      forName: NSApplication.didChangeScreenParametersNotification,
      object: nil,
      queue: .main
    ) { [weak self] _ in
      MainActor.assumeIsolated {
        self?.syncEdgePeeks()
      }
    }
  }

  private func loadSettings() {
    isEnabled = UserDefaults.standard.object(forKey: Keys.enabled) as? Bool ?? true

    if let positionRaw = UserDefaults.standard.string(forKey: Keys.position),
       let savedPosition = QuickAccessPosition(rawValue: positionRaw) {
      position = savedPosition
    }

    autoDismissEnabled =
      UserDefaults.standard.object(forKey: Keys.autoDismissEnabled) as? Bool ?? true
    hideCardWhenWindowOpen =
      UserDefaults.standard.object(forKey: Keys.hideCardWhenWindowOpen) as? Bool ?? true

    if let savedAnimStyle = UserDefaults.standard.string(forKey: Keys.quickAccessAnimationStyle),
       let style = QuickAccessAnimationStyle(rawValue: savedAnimStyle) {
      animationStyle = style
    }

    autoDismissDelay =
      UserDefaults.standard.object(forKey: Keys.autoDismissDelay) as? Double ?? 10
    overlayScale =
      UserDefaults.standard.object(forKey: Keys.overlayScale) as? Double ?? 1.0
    dragDropEnabled =
      UserDefaults.standard.object(forKey: Keys.dragDropEnabled) as? Bool ?? true
    twoFingerSwipeToDismissEnabled =
      UserDefaults.standard.object(forKey: Keys.twoFingerSwipeToDismissEnabled) as? Bool ?? true
    swipeSensitivity =
      UserDefaults.standard.object(forKey: Keys.swipeSensitivity) as? Double ?? 1.0
    pauseCountdownOnHover =
      UserDefaults.standard.object(forKey: Keys.pauseCountdownOnHover) as? Bool ?? true
    swipeTowardEdgeCollapses =
      UserDefaults.standard.object(forKey: Keys.swipeTowardEdgeCollapses) as? Bool ?? false
    openEditorShortcutEnabled =
      UserDefaults.standard.object(forKey: Keys.openEditorShortcutEnabled) as? Bool ?? false
    loadOpenEditorShortcut()
    DiagnosticLogger.shared.log(
      .debug,
      .ui,
      "Quick access settings loaded",
      context: [
        "enabled": isEnabled ? "true" : "false",
        "position": position.rawValue,
        "autoDismiss": autoDismissEnabled ? "true" : "false",
        "delay": "\(autoDismissDelay)",
        "twoFingerSwipeToDismiss": twoFingerSwipeToDismissEnabled ? "true" : "false",
        "swipeSensitivity": "\(swipeSensitivity)",
      ]
    )
  }

  // MARK: - Public Methods

  /// Add a new screenshot to the quick access stack
  @discardableResult
  func addScreenshot(url: URL) async -> QuickAccessItem? {
    guard isEnabled else {
      DiagnosticLogger.shared.log(
        .debug,
        .action,
        "Quick access screenshot skipped; feature disabled",
        context: ["fileName": url.lastPathComponent]
      )
      return nil
    }
    let fileAccess = fileAccessManager.beginAccessingURL(url)
    defer { fileAccess.stop() }
    let result = await ThumbnailGenerator.generate(from: url)

    // Use placeholder if thumbnail generation failed
    let thumbnail: NSImage
    let needsRetry: Bool
    if let generated = result.thumbnail {
      thumbnail = generated
      needsRetry = false
    } else {
      logger.warning("Thumbnail failed for \(url.lastPathComponent), using placeholder")
      DiagnosticLogger.shared.log(
        .warning,
        .ui,
        "Quick access screenshot thumbnail failed; using placeholder",
        context: ["fileName": url.lastPathComponent]
      )
      thumbnail = ThumbnailGenerator.placeholderThumbnail()
      needsRetry = true
    }

    let item = QuickAccessItem(url: url, thumbnail: thumbnail)

    // Animate insertion explicitly — no implicit .animation on the stack
    withAnimation(QuickAccessAnimations.cardInsert) {
      trimOldestItemIfNeeded(logMessage: "Quick access trimmed oldest item")
      items.insert(item, at: 0)
    }
    DiagnosticLogger.shared.log(
      .info,
      .action,
      "Quick access screenshot added",
      context: ["fileName": url.lastPathComponent, "itemCount": "\(items.count)"]
    )

    // Ensure the panel window exists — heals any state where items outlived
    // the panel (e.g. a previously interrupted show/hide transition).
    showPanelIfNeeded()

    // Start auto-dismiss timer
    if autoDismissEnabled {
      startDismissTimer(for: item.id)
    }

    // Schedule background thumbnail retry if needed
    if needsRetry {
      scheduleThumbnailRetry(for: item.id, url: url)
    }

    return item
  }

  /// Add a new video recording to the quick access stack
  @discardableResult
  func addVideo(url: URL) async -> QuickAccessItem? {
    guard isEnabled else {
      DiagnosticLogger.shared.log(
        .debug,
        .action,
        "Quick access video skipped; feature disabled",
        context: ["fileName": url.lastPathComponent]
      )
      return nil
    }
    let fileAccess = fileAccessManager.beginAccessingURL(url)
    defer { fileAccess.stop() }
    let result = await ThumbnailGenerator.generate(from: url)

    // Use placeholder if thumbnail generation failed
    let thumbnail: NSImage
    let needsRetry: Bool
    if let generated = result.thumbnail {
      thumbnail = generated
      needsRetry = false
    } else {
      logger.warning("Video thumbnail failed for \(url.lastPathComponent), using placeholder")
      DiagnosticLogger.shared.log(
        .warning,
        .ui,
        "Quick access video thumbnail failed; using placeholder",
        context: ["fileName": url.lastPathComponent]
      )
      thumbnail = ThumbnailGenerator.placeholderThumbnail()
      needsRetry = true
    }

    // Use actual duration or nil (will show no badge if duration unavailable)
    let item = QuickAccessItem(url: url, thumbnail: thumbnail, duration: result.duration ?? 0)

    // Animate insertion explicitly — no implicit .animation on the stack
    withAnimation(QuickAccessAnimations.cardInsert) {
      trimOldestItemIfNeeded(logMessage: "Quick access trimmed oldest item")
      items.insert(item, at: 0)
    }

    // Ensure the panel window exists — heals any state where items outlived
    // the panel (e.g. a previously interrupted show/hide transition).
    showPanelIfNeeded()

    if autoDismissEnabled {
      startDismissTimer(for: item.id)
    }

    // Schedule background thumbnail retry if needed
    if needsRetry {
      scheduleThumbnailRetry(for: item.id, url: url)
    }
    DiagnosticLogger.shared.log(
      .info,
      .action,
      "Quick access video added",
      context: [
        "fileName": url.lastPathComponent,
        "itemCount": "\(items.count)",
        "duration": "\(result.duration ?? 0)",
      ]
    )

    return item
  }

  /// Present a history record as a Quick Access card and return the session item.
  /// This intentionally restores through Quick Access even for manually opened
  /// history records, so editors get the same item-scoped save/session behavior
  /// as fresh captures.
  func restoreHistoryItem(_ record: CaptureHistoryRecord) async -> QuickAccessItem? {
    let url = record.fileURL

    if let existingItem = item(matching: url) {
      showPanelIfNeeded()
      DiagnosticLogger.shared.log(
        .info,
        .history,
        "History restore reused quick access item",
        context: [
          "fileName": record.fileName,
          "type": record.captureType.rawValue,
          "itemId": existingItem.id.uuidString,
        ]
      )
      return existingItem
    }

    let fileAccess = fileAccessManager.beginAccessingURL(url)
    defer { fileAccess.stop() }

    guard FileManager.default.fileExists(atPath: url.path) else {
      DiagnosticLogger.shared.log(
        .warning,
        .history,
        "History restore skipped; file missing",
        context: ["fileName": record.fileName, "type": record.captureType.rawValue]
      )
      return nil
    }

    let result = await ThumbnailGenerator.generate(from: url)
    let thumbnail: NSImage
    let needsRetry: Bool
    if let generated = result.thumbnail {
      thumbnail = generated
      needsRetry = false
    } else {
      thumbnail = ThumbnailGenerator.placeholderThumbnail()
      needsRetry = true
      DiagnosticLogger.shared.log(
        .warning,
        .ui,
        "History restore thumbnail failed; using placeholder",
        context: ["fileName": record.fileName, "type": record.captureType.rawValue]
      )
    }

    let item = switch record.captureType {
    case .screenshot:
      QuickAccessItem(
        id: UUID(),
        url: url,
        thumbnail: thumbnail,
        capturedAt: record.capturedAt,
        itemType: .screenshot,
        duration: nil
      )
    case .video, .gif:
      QuickAccessItem(
        id: UUID(),
        url: url,
        thumbnail: thumbnail,
        capturedAt: record.capturedAt,
        itemType: .video,
        duration: record.duration ?? result.duration ?? 0
      )
    }

    insertRestoredHistoryItem(item, needsRetry: needsRetry, retryURL: url)
    DiagnosticLogger.shared.log(
      .info,
      .history,
      "History restored into quick access",
      context: [
        "fileName": record.fileName,
        "type": record.captureType.rawValue,
        "itemId": item.id.uuidString,
      ]
    )
    return item
  }

  // MARK: - Quick Access drag selection

  func toggleDragSelection(id: UUID) {
    guard dragDropEnabled, let item = items.first(where: { $0.id == id }),
          item.isShownInPanel(hideCardWhenWindowOpen: hideCardWhenWindowOpen) else { return }

    if let index = dragSelection.firstIndex(of: id) {
      dragSelection.remove(at: index)
      if !pauseCountdownOnHover || hoveredItemID != id { resumeCountdown(for: id) }
    } else {
      dragSelection.append(id)
      pauseCountdown(for: id)
    }
  }

  private func pruneDragSelection() {
    guard !dragSelection.isEmpty else { return }
    let removed = dragSelection.filter { id in
      !dragDropEnabled || !items.contains {
        $0.id == id && $0.isShownInPanel(hideCardWhenWindowOpen: hideCardWhenWindowOpen)
      }
    }
    guard !removed.isEmpty else { return }
    dragSelection.removeAll { removed.contains($0) }
    for id in removed { resumeCountdown(for: id) }
  }

  func dragFiles(startingAt id: UUID) -> [QuickAccessDragFile] {
    let ids = dragSelection.contains(id) ? dragSelection : [id]
    return ids.compactMap { id in
      guard let item = items.first(where: { $0.id == id }),
            item.isShownInPanel(hideCardWhenWindowOpen: hideCardWhenWindowOpen) else { return nil }
      return QuickAccessDragFile(id: id, url: item.url, thumbnail: item.thumbnail)
    }
  }

  /// Drops the oldest active (uncollapsed) card when the active 5-card panel is
  /// full. Collapsed Edge Peek cards live in their own separate capacity pool so
  /// parking captures never shrinks active capture slots.
  private func trimOldestItemIfNeeded(logMessage: String) {
    guard let evictID = QuickAccessStackCapacityPolicy.activeItemIDToEvictBeforeInsert(
      in: items,
      selectedIDs: Set(dragSelection),
      maxVisibleItems: maxVisibleItems
    ) else { return }
    evictItemPreservingFile(
      id: evictID,
      logMessage: logMessage,
      limitKey: "maxVisibleItems",
      limitValue: maxVisibleItems
    )
  }

  private func trimOldestCollapsedItemIfNeeded(collapsingID: UUID) {
    guard let evictID = QuickAccessStackCapacityPolicy.collapsedItemIDToEvictBeforeCollapse(
      in: items,
      collapsingID: collapsingID,
      maxCollapsedItems: maxCollapsedItems
    ) else { return }
    evictItemPreservingFile(
      id: evictID,
      logMessage: "Quick access trimmed oldest collapsed item",
      limitKey: "maxCollapsedItems",
      limitValue: maxCollapsedItems
    )
  }

  private func evictItemPreservingFile(
    id: UUID,
    logMessage: String,
    limitKey: String,
    limitValue: Int
  ) {
    guard let oldest = items.first(where: { $0.id == id }) else { return }
    cancelDismissTimer(for: oldest.id)
    pinWindowManager.close(id: oldest.id)
    activityHoldItemIds.remove(oldest.id)
    // An open editor still owns its session; it saves back on close.
    if !editingItemIds.contains(oldest.id) {
      AnnotateManager.shared.clearSessionData(for: oldest.id)
      VideoEditorManager.shared.clearSessionData(for: oldest.id)
      VideoEditorManager.shared.clearSessionData(for: oldest.url)
    }
    items.removeAll { $0.id == oldest.id }
    DiagnosticLogger.shared.log(
      .debug,
      .ui,
      logMessage,
      context: [limitKey: "\(limitValue)"]
    )
  }

  /// Remove an item (screenshot or video) from the stack
  func removeItem(id: UUID) {
    guard let item = items.first(where: { $0.id == id }) else {
      cancelDismissTimer(for: id)
      editingItemIds.remove(id)
      activityHoldItemIds.remove(id)
      DiagnosticLogger.shared.log(
        .debug,
        .action,
        "Quick access remove requested for missing item",
        context: ["itemId": id.uuidString]
      )
      return
    }

    let url = item.url
    let isTempFile = tempCaptureManager.isTempFile(url)

    cancelDismissTimer(for: id)
    pinWindowManager.close(id: id)
    editingItemIds.remove(id)
    activityHoldItemIds.remove(id)
    // Clear annotation session cache for this item
    AnnotateManager.shared.clearSessionData(for: id)
    VideoEditorManager.shared.clearSessionData(for: id)
    VideoEditorManager.shared.clearSessionData(for: url)
    // Fast animation (0.15s) for immediate perceived response
    withAnimation(.spring(response: 0.15, dampingFraction: 0.8)) {
      items.removeAll { $0.id == id }
    }

    if items.isEmpty {
      hidePanel()
    }

    scheduleDismissCleanup(for: url, isTempFile: isTempFile)
  }

  /// Remove a screenshot from the stack (backward compatible alias)
  func removeScreenshot(id: UUID) {
    removeItem(id: id)
  }

  private func scheduleDismissCleanup(for url: URL, isTempFile: Bool) {
    guard isTempFile else {
      DiagnosticLogger.shared.log(
        .info,
        .action,
        "Quick access item dismissed; saved file retained",
        context: ["fileName": url.lastPathComponent]
      )
      return
    }

    // Let SwiftUI commit the card removal before checking history or touching disk.
    Task { @MainActor in
      await Task.yield()

      // Auto-delete temp files on dismiss (unsaved captures).
      // Skip deletion if history is enabled and the file has a history record —
      // the retention service will clean it up when the record ages out.
      let historyEnabled = UserDefaults.standard.snapzyHistoryEnabled
      let historyReference: Bool? = historyEnabled
        ? CaptureHistoryStore.shared.referencesFile(atPath: url.path)
        : false

      if historyReference != false {
        DiagnosticLogger.shared.log(
          .info,
          .action,
          historyReference == true
            ? "Quick access item dismissed; temp file preserved for history"
            : "Quick access item dismissed; temp file preserved because history lookup failed",
          context: ["fileName": url.lastPathComponent]
        )
      } else if ClipboardHelper.isReferencedByGeneralPasteboard(url) {
        // The capture was auto-copied to the clipboard and nothing has been
        // copied since: receivers resolve the file URL at paste time, so
        // deleting it now would break the paste (#234). Leave reclamation to
        // launch-time orphan cleanup.
        DiagnosticLogger.shared.log(
          .info,
          .action,
          "Quick access item dismissed; temp file preserved while referenced by pasteboard",
          context: ["fileName": url.lastPathComponent]
        )
      } else {
        DiagnosticLogger.shared.log(
          .info,
          .action,
          "Quick access item dismissed; temp file auto-delete requested",
          context: ["fileName": url.lastPathComponent]
        )
        AnnotationSessionStore.shared.deleteSession(for: url)
        VideoEditorSessionStore.shared.deleteSession(for: url)
        tempCaptureManager.deleteTempFile(at: url)
      }
    }
  }

  /// Remove card from UI only — does NOT delete the underlying file.
  /// Used after drag-to-app so the receiving app can still read the file.
  /// Orphaned temp files get cleaned up on next launch via cleanupOrphanedFiles().
  func dismissCard(id: UUID) {
    let itemURL = items.first(where: { $0.id == id })?.url
    DiagnosticLogger.shared.log(
      .debug,
      .action,
      "Quick access card dismissed without deleting file",
      context: ["itemId": id.uuidString]
    )
    cancelDismissTimer(for: id)
    pinWindowManager.close(id: id)
    editingItemIds.remove(id)
    activityHoldItemIds.remove(id)
    // Clear annotation session cache for this item
    AnnotateManager.shared.clearSessionData(for: id)
    VideoEditorManager.shared.clearSessionData(for: id)
    if let itemURL {
      VideoEditorManager.shared.clearSessionData(for: itemURL)
    }
    withAnimation(.spring(response: 0.15, dampingFraction: 0.8)) {
      items.removeAll { $0.id == id }
    }
    if items.isEmpty {
      hidePanel()
    }
  }

  /// Toggle pin state for an item. Pinned items bypass auto-dismiss.
  /// - Parameter entranceFrom: Screen rect of the card the gesture came from, so the pinned window
  ///   can grow out of it instead of appearing in place.
  func togglePin(id: UUID, entranceFrom: NSRect? = nil) {
    guard let index = items.firstIndex(where: { $0.id == id }) else {
      DiagnosticLogger.shared.log(
        .warning,
        .action,
        "Quick access toggle pin missed item",
        context: ["itemId": id.uuidString]
      )
      return
    }

    setPinState(id: id, isPinned: !items[index].isPinned, closePinWindow: true, entranceFrom: entranceFrom)
  }

  /// Pin a screenshot item without toggling it back off.
  func pinScreenshot(id: UUID) {
    setPinState(id: id, isPinned: true, closePinWindow: false)
  }

  /// Pin a saved screenshot URL, creating a transient pin window if no Quick Access item owns it.
  @discardableResult
  func pinScreenshot(url: URL) async -> QuickAccessItem? {
    if let existingItem = item(matching: url) {
      pinScreenshot(id: existingItem.id)
      return item(matching: url) ?? existingItem
    }

    let fileAccess = fileAccessManager.beginAccessingURL(url)
    defer { fileAccess.stop() }

    guard FileManager.default.fileExists(atPath: url.path) else {
      DiagnosticLogger.shared.log(
        .warning,
        .action,
        "Quick access direct pin skipped; file missing",
        context: ["fileName": url.lastPathComponent]
      )
      return nil
    }

    let result = await ThumbnailGenerator.generate(from: url)
    let thumbnail = result.thumbnail ?? ThumbnailGenerator.placeholderThumbnail()
    let item = QuickAccessItem(url: url, thumbnail: thumbnail)
    let didShowWindow = pinWindowManager.show(item: item) { closedId in
      DiagnosticLogger.shared.log(
        .debug,
        .action,
        "Transient pinned screenshot closed",
        context: ["itemId": closedId.uuidString]
      )
    }

    guard didShowWindow else { return nil }

    DiagnosticLogger.shared.log(
      .info,
      .action,
      "Screenshot URL pinned directly",
      context: ["fileName": url.lastPathComponent, "itemId": item.id.uuidString]
    )
    return item
  }

  /// Memory owns this managed capture. Notify it only when the transient window
  /// actually closes, including programmatic close and the end of exit animation.
  func pinManagedScreenshot(url: URL, onClose: @escaping () -> Void) async -> Bool {
    let result = await ThumbnailGenerator.generate(from: url)
    guard !Task.isCancelled, FileManager.default.fileExists(atPath: url.path) else { return false }
    let item = QuickAccessItem(
      url: url, thumbnail: result.thumbnail ?? ThumbnailGenerator.placeholderThumbnail()
    )
    return pinWindowManager.show(item: item, onClose: onClose, onUserClose: { _ in })
  }

  func setWindowOpen(id: UUID, isOpen: Bool) {
    if let index = items.firstIndex(where: { $0.id == id }) {
      PerfSignpost.event("setWindowOpenCommit")
      // No inline withAnimation here: QuickAccessStackView's
      // `.animation(value: visibleItems.count)` is the single driver for the
      // hide/reappear spring. Wrapping this mutation too would compound two springs.
      items[index].isWindowOpen = isOpen

      if !isOpen {
        // An editor window just closed and the card reappeared: self-heal the
        // hover monitors in case the runloop stall got the global event tap killed.
        panelController.reinstallMouseMonitors()
      }
    }
  }

  // MARK: - Edge Peek (#591)

  /// Tuck a card into the screen edge. It stays an active item: its countdown
  /// is held and it comes back with `restoreCollapsedItem(id:)`.
  func collapseItem(id: UUID) {
    guard items.contains(where: { $0.id == id && !$0.isCollapsed }) else { return }

    dismissTimers[id]?.pause()
    if hoveredItemID == id {
      clearHoveredItem()
    }
    nextCollapseSequence &+= 1
    let assignedSequence = nextCollapseSequence

    // No inline withAnimation here: `QuickAccessStackView`'s single 120Hz spring
    // on `visibleItems.count` drives sibling reflow cleanly without compounding
    // two springs over an already bezel-tucked card.
    trimOldestCollapsedItemIfNeeded(collapsingID: id)
    if let index = items.firstIndex(where: { $0.id == id }) {
      var updated = items[index]
      updated.collapsedSequence = assignedSequence
      updated.isCollapsed = true
      items[index] = updated
    }
    DiagnosticLogger.shared.log(
      .info,
      .action,
      "Quick access card collapsed to edge",
      context: ["itemId": id.uuidString]
    )
  }

  private func noteRestored(_ ids: [UUID]) {
    restoredItemIDs.removeAll { id in ids.contains(id) || !items.contains { $0.id == id } }
    restoredItemIDs.append(contentsOf: ids)
  }

  /// Bring a collapsed card back into the stack. If the active stack already has
  /// `maxVisibleItems` cards, automatically tucks the oldest active card onto the
  /// edge so no capture is evicted or clipped.
  func restoreCollapsedItem(id: UUID) {
    guard items.contains(where: { $0.id == id && $0.isCollapsed }) else { return }

    let displacedActiveID = QuickAccessStackCapacityPolicy.activeItemIDToAutoCollapseOnRestore(
      in: items,
      restoringID: id,
      restoredIDs: restoredItemIDs,
      selectedIDs: Set(dragSelection),
      maxVisibleItems: maxVisibleItems
    )
    noteRestored([id])
    var displacedSequence: UInt64?
    if let displacedActiveID {
      dismissTimers[displacedActiveID]?.pause()
      if hoveredItemID == displacedActiveID {
        clearHoveredItem()
      }
      nextCollapseSequence &+= 1
      displacedSequence = nextCollapseSequence
    }

    withAnimation(QuickAccessAnimations.cardInsert) {
      var updatedItems = items
      if let displacedActiveID,
         let displacedIndex = updatedItems.firstIndex(where: { $0.id == displacedActiveID }) {
        updatedItems[displacedIndex].collapsedSequence = displacedSequence
        updatedItems[displacedIndex].isCollapsed = true
      }
      if let restoreIndex = updatedItems.firstIndex(where: { $0.id == id }) {
        updatedItems[restoreIndex].collapsedSequence = nil
        updatedItems[restoreIndex].isCollapsed = false
      }
      items = updatedItems
    }
    // The panel outlives collapsed-only stacks, but heal a dismissed one anyway.
    if !panelController.isVisible || panelController.isDismissing {
      showPanel()
    }
    if !isItemCountdownHeld(id) {
      dismissTimers[id]?.resume()
    }
    DiagnosticLogger.shared.log(
      .info,
      .action,
      "Quick access card restored from edge",
      context: ["itemId": id.uuidString]
    )
  }

  /// Restore parked cards into the free active-stack slots (newest parked first).
  /// With a full stack, swaps in the newest one so the click always does something.
  func restoreAllCollapsedItems() {
    let idsToRestore = QuickAccessStackCapacityPolicy.itemIDsToRestoreAll(
      in: items,
      maxVisibleItems: maxVisibleItems
    )
    guard !idsToRestore.isEmpty else { return }
    guard items.filter({ !$0.isCollapsed }).count < maxVisibleItems else {
      restoreCollapsedItem(id: idsToRestore[0])
      return
    }
    noteRestored(idsToRestore)

    withAnimation(QuickAccessAnimations.cardInsert) {
      var updatedItems = items
      for id in idsToRestore {
        if let idx = updatedItems.firstIndex(where: { $0.id == id }) {
          updatedItems[idx].collapsedSequence = nil
          updatedItems[idx].isCollapsed = false
        }
      }
      items = updatedItems
    }
    if !panelController.isVisible || panelController.isDismissing {
      showPanel()
    }
    for id in idsToRestore where !isItemCountdownHeld(id) {
      dismissTimers[id]?.resume()
    }
  }

  /// Dismiss all currently parked Edge Peek items without touching active stack cards.
  func dismissAllCollapsedItems() {
    let collapsedIDs = items.filter(\.isCollapsed).map(\.id)
    guard !collapsedIDs.isEmpty else { return }
    QuickAccessSound.dismiss.play()
    for id in collapsedIDs {
      removeItem(id: id)
    }
  }

  private func openEditorForCollapsedItem(id: UUID) {
    guard let index = items.firstIndex(where: { $0.id == id }) else { return }
    // Uncollapse before opening so closing the editor brings the card back cleanly.
    restoreCollapsedItem(id: id)
    let currentItem = items.first(where: { $0.id == id }) ?? items[index]
    if currentItem.isVideo {
      VideoEditorManager.shared.openEditor(for: currentItem)
    } else {
      AnnotateManager.shared.openAnnotation(for: currentItem)
    }
  }

  private func pinCollapsedItem(id: UUID, entranceFrom: NSRect?) {
    guard let item = items.first(where: { $0.id == id }), !item.isVideo else { return }
    restoreCollapsedItem(id: id)
    if !item.isPinned {
      togglePin(id: id, entranceFrom: entranceFrom)
    }
  }

  /// Copies a parked item to the clipboard while keeping it parked in the
  /// expanded sidebar panel so multiple parked captures can be copied in sequence.
  private func copyCollapsedItemInPlace(id: UUID) {
    guard let item = items.first(where: { $0.id == id }) else { return }
    pauseCountdownForActivity(id)
    Task { @MainActor in
      defer { self.resumeCountdownForActivity(id) }
      guard self.items.contains(where: { $0.id == id }) else { return }
      await QuickAccessActionPerformer.shared.copy(item)
      QuickAccessSound.copy.play()
    }
  }

  private func saveOrRevealCollapsedItem(id: UUID) {
    guard let item = items.first(where: { $0.id == id }) else { return }
    if tempCaptureManager.isTempFile(item.url) {
      QuickAccessSound.save.play()
      saveItem(id: id)
    } else {
      openInFinder(id: id)
    }
  }

  private func syncEdgePeeks() {
    guard items.contains(where: \.isCollapsed) || !edgePeekController.collapsedIDs.isEmpty else { return }
    edgePeekController.sync(
      items: items,
      position: position,
      scale: CGFloat(overlayScale),
      screen: panelController.anchoredScreen
    )
  }

  private func setPinState(id: UUID, isPinned: Bool, closePinWindow: Bool, entranceFrom: NSRect? = nil) {
    guard let index = items.firstIndex(where: { $0.id == id }) else {
      if closePinWindow {
        pinWindowManager.close(id: id)
      }
      return
    }

    guard !items[index].isVideo else {
      items[index].isPinned = false
      pinWindowManager.close(id: id)
      return
    }

    items[index].isPinned = isPinned

    if isPinned {
      let didShowWindow = pinWindowManager
        .show(item: items[index], entranceFrom: entranceFrom) { [weak self] closedId in
          self?.handlePinWindowClosed(id: closedId)
        }

      guard didShowWindow else {
        items[index].isPinned = false
        return
      }

      cancelDismissTimer(for: id)
      setWindowOpen(id: id, isOpen: true)

      DiagnosticLogger.shared.log(
        .info,
        .action,
        "Quick access item pinned",
        context: ["itemId": id.uuidString]
      )
    } else {
      if closePinWindow {
        pinWindowManager.close(id: id)
      }
      if autoDismissEnabled {
        startDismissTimer(for: id)
      }
      DiagnosticLogger.shared.log(
        .info,
        .action,
        "Quick access item unpinned",
        context: ["itemId": id.uuidString]
      )
    }
  }

  private func handlePinWindowClosed(id: UUID) {
    guard let index = items.firstIndex(where: { $0.id == id }) else { return }
    items[index].isPinned = false
    if autoDismissEnabled {
      startDismissTimer(for: id)
    }
    DiagnosticLogger.shared.log(
      .info,
      .action,
      "Pin window closed, item unpinned",
      context: ["itemId": id.uuidString]
    )
  }

  /// Update processing state for an item (used during GIF conversion)
  func updateProcessingState(id: UUID, state: QuickAccessProcessingState) {
    guard let index = items.firstIndex(where: { $0.id == id }) else {
      DiagnosticLogger.shared.log(
        .warning,
        .action,
        "Quick access processing state update missed item",
        context: ["itemId": id.uuidString, "state": "\(state)"]
      )
      return
    }
    items[index].processingState = state
    DiagnosticLogger.shared.log(
      .debug,
      .action,
      "Quick access processing state changed",
      context: ["itemId": id.uuidString, "state": "\(state)"]
    )
    if state == .idle {
      resumeCountdownForActivity(id)
    } else {
      pauseCountdownForActivity(id)
    }
  }

  func replaceItemURL(_ oldURL: URL, with newURL: URL) {
    guard let existing = item(matching: oldURL) else { return }
    updateItemURL(id: existing.id, newURL: newURL)
  }

  /// Replace item URL and thumbnail after processing (e.g. GIF conversion)
  func updateItemURL(id: UUID, newURL: URL, newThumbnail: NSImage? = nil) {
    guard let index = items.firstIndex(where: { $0.id == id }) else {
      DiagnosticLogger.shared.log(
        .warning,
        .action,
        "Quick access item URL update missed item",
        context: ["itemId": id.uuidString, "fileName": newURL.lastPathComponent]
      )
      return
    }
    let existing = items[index]
    items[index] = existing.replacingURL(newURL, thumbnail: newThumbnail)
    pinWindowManager.update(item: items[index])
    DiagnosticLogger.shared.log(
      .info,
      .action,
      "Quick access item URL updated",
      context: ["itemId": id.uuidString, "fileName": newURL.lastPathComponent]
    )
  }

  /// Update thumbnail directly from an already-rendered image (synchronous, instant)
  /// Used after annotation save — avoids the slow ThumbnailGenerator pipeline.
  /// Preserves existing isCloudStale — callers should use markCloudStale(id:) if needed.
  func updateItemThumbnail(id: UUID, image: NSImage) {
    guard let index = items.firstIndex(where: { $0.id == id }) else { return }
    let existing = items[index]
    let maxSize: CGFloat = 200
    let thumbnail = scaleThumbnail(image, maxSize: maxSize)
    items[index] = existing.replacingThumbnail(thumbnail)
    pinWindowManager.update(item: items[index], imageOverride: image)
    logger.info("Thumbnail updated directly for item \(id)")
  }

  /// Update thumbnail directly with an already-scaled thumbnail and an optional full-resolution image.
  /// Skips lockFocus scaling on the main thread.
  /// - `fullResImage`: when non-nil, also pushed to the pin window as `imageOverride`
  ///   (pin sizing derives from it, so never pass a downscaled thumb here).
  /// - `generation`: stale-write guard from `nextThumbnailGeneration(for:)`; a late
  ///   off-main render with an older generation is dropped so last-save-wins holds.
  func updateItemThumbnail(id: UUID, thumbnail: NSImage, fullResImage: NSImage?, generation: UInt64? = nil) {
    if let generation {
      guard generation >= thumbnailSaveGenerations[id, default: 0] else { return }
    }
    guard let index = items.firstIndex(where: { $0.id == id }) else { return }
    let existing = items[index]
    items[index] = existing.replacingThumbnail(thumbnail)
    if let fullResImage {
      pinWindowManager.update(item: items[index], imageOverride: fullResImage)
    }
    logger.info("Thumbnail updated directly with pre-scaled image for item \(id)")
  }

  /// Monotonic per-item token for the save-and-close async thumbnail push.
  /// Call on main when the save starts; pass the token to the async `updateItemThumbnail`
  /// so a slower earlier render can never overwrite a newer one.
  func nextThumbnailGeneration(for id: UUID) -> UInt64 {
    let next = thumbnailSaveGenerations[id, default: 0] + 1
    thumbnailSaveGenerations[id] = next
    return next
  }

  /// Scale image to thumbnail size using CGContext (thread-safe, runs on any queue)
  nonisolated static func cgScaleThumbnail(_ image: NSImage, maxSize: CGFloat) -> NSImage {
    let originalSize = image.size
    guard originalSize.width > 0, originalSize.height > 0 else { return image }

    let scale = min(maxSize / max(originalSize.width, originalSize.height), 1.0)
    if scale >= 1.0 {
      return image
    }

    let newSize = CGSize(
      width: originalSize.width * scale,
      height: originalSize.height * scale
    )

    var rect = CGRect(origin: .zero, size: originalSize)
    guard let cgImage = image.cgImage(forProposedRect: &rect, context: nil, hints: nil) else { return image }
    let width = Int(newSize.width)
    let height = Int(newSize.height)

    guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
          let context = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
          ) else { return image }

    context.interpolationQuality = .high
    context.draw(cgImage, in: CGRect(origin: .zero, size: newSize))

    guard let scaledCgImage = context.makeImage() else { return image }
    return NSImage(cgImage: scaledCgImage, size: newSize)
  }

  /// Scale image to thumbnail size (synchronous, no file I/O)
  private func scaleThumbnail(_ image: NSImage, maxSize: CGFloat) -> NSImage {
    PerfSignpost.measure("scaleThumbnailInner") {
      let originalSize = image.size
      guard originalSize.width > 0, originalSize.height > 0 else { return image }

      let scale: CGFloat = if originalSize.width > originalSize.height {
        min(maxSize / originalSize.width, 1.0)
      } else {
        min(maxSize / originalSize.height, 1.0)
      }
      if scale >= 1.0 {
        return image
      }

      let newSize = CGSize(
        width: originalSize.width * scale,
        height: originalSize.height * scale
      )
      let thumbnail = NSImage(size: newSize)
      thumbnail.lockFocus()
      NSGraphicsContext.current?.imageInterpolation = .high
      image.draw(
        in: NSRect(origin: .zero, size: newSize),
        from: NSRect(origin: .zero, size: originalSize),
        operation: .copy,
        fraction: 1.0
      )
      thumbnail.unlockFocus()
      return thumbnail
    }
  }

  /// Refresh thumbnail for an item after its image was updated on disk (e.g. annotation saved)
  func refreshItemThumbnail(id: UUID) async {
    guard let index = items.firstIndex(where: { $0.id == id }) else {
      DiagnosticLogger.shared.log(
        .debug,
        .ui,
        "Quick access thumbnail refresh skipped; item missing",
        context: ["itemId": id.uuidString]
      )
      return
    }
    let url = items[index].url
    let fileAccess = fileAccessManager.beginAccessingURL(url)
    defer { fileAccess.stop() }
    let result = await ThumbnailGenerator.generate(from: url)
    guard let newThumbnail = result.thumbnail else {
      logger.warning("Thumbnail refresh failed for \(url.lastPathComponent)")
      DiagnosticLogger.shared.log(
        .warning,
        .ui,
        "Quick access thumbnail refresh failed",
        context: ["fileName": url.lastPathComponent]
      )
      return
    }
    // Re-check index (item may have been removed during async thumbnail generation)
    guard let freshIndex = items.firstIndex(where: { $0.id == id }) else { return }
    let existing = items[freshIndex]
    items[freshIndex] = existing.replacingThumbnail(newThumbnail)
    pinWindowManager.update(item: items[freshIndex])
    logger.info("Thumbnail refreshed for \(url.lastPathComponent)")
    DiagnosticLogger.shared.log(
      .debug,
      .ui,
      "Quick access thumbnail refreshed",
      context: ["fileName": url.lastPathComponent]
    )
  }

  // MARK: - Card Action Shortcuts

  /// Single writer for hover state. Card action shortcuts shadow the frontmost
  /// app's keyboard while registered, so hover-exit must always reach here.
  func setHoveredItem(id: UUID, hovering: Bool) {
    if hovering {
      guard items.contains(where: { $0.id == id }) else { return }
      hoveredItemID = id
    } else {
      guard hoveredItemID == id else { return }
      hoveredItemID = nil
    }
    hoverShortcutRegistry.setHoverActive(hoveredItemID != nil)
  }

  func clearHoveredItem() {
    guard hoveredItemID != nil else { return }
    hoveredItemID = nil
    hoverShortcutRegistry.setHoverActive(false)
  }

  /// A card can vanish under the pointer (countdown, delete, editor open) without
  /// SwiftUI reporting hover-exit, which would leave the bindings registered.
  private func invalidateHoverIfItemGone() {
    guard let hoveredItemID else { return }
    guard !items.contains(where: { $0.id == hoveredItemID }) else { return }
    clearHoveredItem()
  }

  private func handleCardShortcut(_ action: QuickAccessActionKind) {
    guard let hoveredItemID, items.contains(where: { $0.id == hoveredItemID }) else { return }
    guard QuickAccessActionConfigurationStore.shared.isEnabled(action) else { return }

    cardShortcutTrigger.send(
      QuickAccessCardShortcutTrigger(itemID: hoveredItemID, action: action)
    )
    DiagnosticLogger.shared.log(
      .info,
      .action,
      "Quick access card action triggered via shortcut",
      context: ["itemId": hoveredItemID.uuidString, "action": action.rawValue]
    )
  }

  /// Immediately hides the Edge Blade sidebar panel if open so an incoming
  /// screenshot, recording, or screen tool starts with an unobstructed display.
  func dismissEdgeSidebarImmediatelyIfNeeded() {
    edgePeekController.collapseSidebarImmediately()
  }

  func suspendForCapture() {
    dismissEdgeSidebarImmediatelyIfNeeded()
    clearHoveredItem()
    panelController.suspendMouseMonitors()
    pinWindowManager.suspendAllMouseMonitors()
  }

  func resumeAfterCapture() {
    panelController.resumeMouseMonitors()
    pinWindowManager.resumeAllMouseMonitors()
  }

  /// Dismiss all screenshots
  func dismissAll() {
    let count = items.count
    for item in items {
      cancelDismissTimer(for: item.id)
      // Clear annotation session cache
      AnnotateManager.shared.clearSessionData(for: item.id)
      VideoEditorManager.shared.clearSessionData(for: item.id)
      VideoEditorManager.shared.clearSessionData(for: item.url)
    }
    pinWindowManager.closeAll()
    items.removeAll()
    editingItemIds.removeAll()
    activityHoldItemIds.removeAll()
    hidePanel()
    DiagnosticLogger.shared.log(
      .info,
      .action,
      "Quick access dismissed all items",
      context: ["itemCount": "\(count)"]
    )
  }

  /// Copy item to clipboard (cloud link if available, otherwise image or video file URL)
  func copyToClipboard(id: UUID) {
    guard let item = items.first(where: { $0.id == id }) else {
      DiagnosticLogger.shared.log(
        .warning,
        .clipboard,
        "Quick access clipboard copy missed item",
        context: ["itemId": id.uuidString]
      )
      return
    }

    // Milestone 6: the write goes through the automation copy steps
    // (`QuickAccessActionPerformer`); the cloud link wins once uploaded.
    // It must finish before the card goes: removing a card deletes its temp
    // file, which a pending image read would then miss.
    let url = item.url
    // Keep the card (and its temp file) alive while the copy runs.
    pauseCountdownForActivity(id)
    Task { @MainActor in
      defer { self.resumeCountdownForActivity(id) }
      guard self.items.contains(where: { $0.id == id }) else { return }
      await QuickAccessActionPerformer.shared.copy(item)
      DiagnosticLogger.shared.log(
        .info,
        .clipboard,
        item.cloudURL != nil ? "Quick access copied cloud link to clipboard"
          : (item.isVideo ? "Quick access copied video file to clipboard" : "Quick access copied image to clipboard"),
        context: ["fileName": url.lastPathComponent]
      )
      // Remove the card without deleting the temp file (same as drag-to-app):
      // the receiving app reads it at paste time. Orphans are cleaned on launch.
      self.dismissCard(id: id)
      QuickAccessSound.copy.play()
    }
  }

  /// Delete item from disk and remove from stack
  func deleteItem(id: UUID) {
    guard let item = items.first(where: { $0.id == id }) else {
      DiagnosticLogger.shared.log(
        .warning,
        .action,
        "Quick access delete missed item",
        context: ["itemId": id.uuidString]
      )
      return
    }

    let url = item.url
    let isTempFile = tempCaptureManager.isTempFile(url)
    DiagnosticLogger.shared.log(
      .info,
      .action,
      "Quick access delete requested",
      context: ["fileName": url.lastPathComponent, "temp": isTempFile ? "true" : "false"]
    )

    // Remove matching history record up-front so:
    //  - Temp files: removeItem's history-preservation check now sees no record,
    //    so the temp file is actually deleted (matches the user's explicit intent).
    //  - Saved files: history is cleared before the file is trashed, avoiding a
    //    "file missing" ghost entry in the history panel.
    CaptureHistoryStore.shared.removeByFilePath(url.path)
    AnnotationSessionStore.shared.deleteSession(for: url)
    VideoEditorSessionStore.shared.deleteSession(for: url)
    VideoEditorManager.shared.clearSessionData(for: id)
    VideoEditorManager.shared.clearSessionData(for: url)

    removeItem(id: id)

    // removeItem already handles temp file deletion,
    // for non-temp files we need to trash them
    if !isTempFile {
      Task { @MainActor in
        let fileAccess = fileAccessManager.beginAccessingURL(url)
        let directoryAccess = fileAccessManager.beginAccessingURL(url.deletingLastPathComponent())
        defer { fileAccess.stop() }
        defer { directoryAccess.stop() }

        do {
          try FileManager.default.trashItem(at: url, resultingItemURL: nil)
          if item.isVideo {
            try? RecordingMetadataStore.delete(for: url)
          }
        } catch {
          logger.error("Failed to delete item \(url.lastPathComponent): \(error.localizedDescription)")
          DiagnosticLogger.shared.logError(
            .fileAccess,
            error,
            "Quick access delete failed",
            context: ["fileName": url.lastPathComponent]
          )
        }
      }
    }
  }

  /// Open screenshot in Finder
  func openInFinder(id: UUID) {
    guard let item = items.first(where: { $0.id == id }) else {
      DiagnosticLogger.shared.log(
        .warning,
        .action,
        "Quick access reveal in Finder missed item",
        context: ["itemId": id.uuidString]
      )
      return
    }

    // Capture URL before removal
    let url = item.url

    // Remove immediately - animation starts now
    removeScreenshot(id: id)

    // Async Finder reveal
    DiagnosticLogger.shared.log(
      .info,
      .action,
      "Quick access reveal in Finder requested",
      context: ["fileName": url.lastPathComponent]
    )
    Task { @MainActor in
      FileRevealer.reveal([url])
    }
  }

  func saveItem(id: UUID) {
    guard let item = items.first(where: { $0.id == id }) else {
      DiagnosticLogger.shared.log(
        .warning,
        .action,
        "Quick access save missed item",
        context: ["itemId": id.uuidString]
      )
      return
    }
    let tempURL = item.url
    let cachedSessionData = AnnotateManager.shared.getSessionData(for: id)
    let cachedVideoSessionData = VideoEditorManager.shared.getSessionData(for: id)
    DiagnosticLogger.shared.log(
      .info,
      .action,
      "Quick access manual save requested",
      context: ["fileName": tempURL.lastPathComponent]
    )

    // Remove card immediately (don't trigger temp file deletion since we're saving)
    cancelDismissTimer(for: id)
    pinWindowManager.close(id: id)
    editingItemIds.remove(id)
    activityHoldItemIds.remove(id)
    withAnimation(.spring(response: 0.15, dampingFraction: 0.8)) {
      items.removeAll { $0.id == id }
    }
    if items.isEmpty {
      hidePanel()
    }

    // Move file from temp to export location
    Task { @MainActor in
      if let savedURL = tempCaptureManager.saveToExportLocation(tempURL: tempURL) {
        // Update history records by original file path. QuickAccess item IDs are
        // independent from persisted history record IDs.
        CaptureHistoryStore.shared.updateFilePath(
          from: tempURL.path,
          to: savedURL.path
        )
        if !AnnotationSessionStore.shared.moveSession(from: tempURL, to: savedURL),
           let cachedSessionData,
           AnnotationSessionStore.shared.shouldPersist(for: savedURL) {
          AnnotationSessionStore.shared.persist(cachedSessionData, for: savedURL)
        }
        if !VideoEditorSessionStore.shared.moveSession(from: tempURL, to: savedURL),
           let cachedVideoSessionData {
          VideoEditorSessionStore.shared.persist(cachedVideoSessionData, for: savedURL)
        }

        let captureType: CaptureType = item.isVideo ? .recording : .screenshot
        PostCaptureActionHandler.shared.copyEditedCaptureToClipboardIfEnabled(
          for: captureType,
          url: savedURL
        )

        if UserDefaults.standard.object(forKey: PreferencesKeys.quickAccessOpenInFinderAfterSave) as? Bool ?? true {
          let fileAccess = fileAccessManager.beginAccessingURL(savedURL)
          defer { fileAccess.stop() }
          NSWorkspace.shared.selectFile(savedURL.path, inFileViewerRootedAtPath: "")
        }
        DiagnosticLogger.shared.log(
          .info,
          .action,
          "Quick access manual save completed",
          context: ["fileName": savedURL.lastPathComponent]
        )
      } else {
        DiagnosticLogger.shared.log(
          .error,
          .fileAccess,
          "Quick access manual save failed",
          context: ["fileName": tempURL.lastPathComponent]
        )
      }
      AnnotateManager.shared.clearSessionData(for: id)
      VideoEditorManager.shared.clearSessionData(for: id)
      VideoEditorManager.shared.clearSessionData(for: tempURL)
    }
  }

  /// Update position setting
  func setPosition(_ newPosition: QuickAccessPosition) {
    position = newPosition
    DiagnosticLogger.shared.log(
      .info,
      .preferences,
      "Quick access position changed",
      context: ["position": newPosition.rawValue]
    )
  }

  // MARK: - Private Methods

  private func showPanel() {
    let stackView = QuickAccessStackView(manager: self)
    let size = calculateMaxPanelSize()
    panelController.show(
      stackView,
      size: size,
      itemCount: visiblePanelItemCount,
      scale: CGFloat(overlayScale),
      bezelBleed: QuickAccessLayout.collapseBezelBleed,
      bottomBleed: QuickAccessLayout.collapseBottomBleed
    )
    installEditHotKeyIfNeeded()
    DiagnosticLogger.shared.log(
      .debug,
      .ui,
      "Quick access panel shown",
      context: ["itemCount": "\(items.count)"]
    )
  }

  /// Ensure a panel exists for the capture that just landed, on the display that
  /// capture happened on. A panel already sliding out is not reusable — it would
  /// finish closing and swallow the new card — so that case gets a fresh show.
  private func showPanelIfNeeded() {
    defer { syncEdgePeeks() }
    guard panelController.isVisible, !panelController.isDismissing else {
      showPanel()
      return
    }
    panelController.moveToActiveScreenIfNeeded()
  }

  private func hidePanel() {
    clearHoveredItem()
    removeEditHotKey()
    panelController.hide()
  }

  @discardableResult
  func openEditorForNewestItem() -> Bool {
    guard isEnabled, panelController.isVisible, !panelController.isDismissing,
          let item = items.first(where: { !$0.isCollapsed }) else { return false }
    if item.isVideo {
      VideoEditorManager.shared.openEditor(for: item)
    } else {
      AnnotateManager.shared.openAnnotation(for: item)
    }
    DiagnosticLogger.shared.log(
      .info,
      .action,
      "Quick access editor opened via keyboard shortcut",
      context: ["itemId": item.id.uuidString, "isVideo": item.isVideo ? "true" : "false"]
    )
    return true
  }

  private func installEditHotKeyIfNeeded() {
    guard isEnabled, panelController.isVisible, !panelController.isDismissing,
          openEditorShortcutEnabled, editHotKeyRef == nil, let shortcut = openEditorShortcut else { return }

    if shortcut.modifiers & ShortcutConfig.functionCarbonModifier != 0 {
      KeyboardShortcutManager.shared.quickAccessFnBinding = (shortcut, { [weak self] in
        self?.openEditorForNewestItem()
      })
      return
    }

    if editHotKeyHandler == nil {
      var spec = EventTypeSpec(
        eventClass: OSType(kEventClassKeyboard),
        eventKind: OSType(kEventHotKeyPressed)
      )
      let callback: EventHandlerUPP = { _, event, userData in
        guard let userData, let event else { return OSStatus(eventNotHandledErr) }
        var hotKeyID = EventHotKeyID()
        GetEventParameter(
          event,
          EventParamName(kEventParamDirectObject),
          EventParamType(typeEventHotKeyID),
          nil,
          MemoryLayout<EventHotKeyID>.size,
          nil,
          &hotKeyID
        )
        let manager = Unmanaged<QuickAccessManager>.fromOpaque(userData).takeUnretainedValue()
        guard hotKeyID.signature == manager.editHotKeyID.signature else {
          return OSStatus(eventNotHandledErr)
        }
        DispatchQueue.main.async {
          MainActor.assumeIsolated { _ = manager.openEditorForNewestItem() }
        }
        return noErr
      }
      InstallEventHandler(
        GetApplicationEventTarget(),
        callback,
        1,
        &spec,
        Unmanaged.passUnretained(self).toOpaque(),
        &editHotKeyHandler
      )
    }

    RegisterEventHotKey(
      shortcut.keyCode,
      shortcut.modifiers,
      editHotKeyID,
      GetApplicationEventTarget(),
      0,
      &editHotKeyRef
    )
  }

  private func removeEditHotKey() {
    KeyboardShortcutManager.shared.quickAccessFnBinding = nil
    if let editHotKeyRef {
      UnregisterEventHotKey(editHotKeyRef)
      self.editHotKeyRef = nil
    }
  }

  func setOpenEditorShortcut(_ config: ShortcutConfig?) {
    openEditorShortcut = config
    if let config, let data = try? JSONEncoder().encode(config) {
      UserDefaults.standard.set(data, forKey: Keys.openEditorShortcut)
    } else {
      UserDefaults.standard.set(explicitEmptyShortcutData, forKey: Keys.openEditorShortcut)
    }
    if editHotKeyRef != nil || openEditorShortcutEnabled {
      removeEditHotKey()
      installEditHotKeyIfNeeded()
    }
  }

  private func loadOpenEditorShortcut() {
    guard let data = UserDefaults.standard.data(forKey: Keys.openEditorShortcut) else {
      openEditorShortcut = Self.defaultOpenEditorShortcut
      return
    }
    if data == explicitEmptyShortcutData {
      openEditorShortcut = nil
      return
    }
    openEditorShortcut =
      (try? JSONDecoder().decode(ShortcutConfig.self, from: data)) ?? Self.defaultOpenEditorShortcut
  }

  private var visiblePanelItemCount: Int {
    let actuallyVisibleItems = items.filter {
      $0.isShownInPanel(hideCardWhenWindowOpen: hideCardWhenWindowOpen)
    }
    return min(actuallyVisibleItems.count, maxVisibleItems)
  }

  private func refreshPanelInteractionMetrics() {
    panelController.updateInteractionMetrics(
      itemCount: visiblePanelItemCount,
      scale: CGFloat(overlayScale)
    )
  }

  func referencesCaptureFile(_ url: URL) -> Bool {
    item(matching: url) != nil
  }

  private func item(matching url: URL) -> QuickAccessItem? {
    let standardizedURL = url.standardizedFileURL
    return items.first { $0.url.standardizedFileURL == standardizedURL }
  }

  private func insertRestoredHistoryItem(
    _ item: QuickAccessItem,
    needsRetry: Bool,
    retryURL: URL
  ) {
    withAnimation(QuickAccessAnimations.cardInsert) {
      trimOldestItemIfNeeded(logMessage: "Quick access trimmed oldest item for history restore")
      items.insert(item, at: 0)
    }

    showPanelIfNeeded()

    if autoDismissEnabled {
      startDismissTimer(for: item.id)
    }

    if needsRetry {
      scheduleThumbnailRetry(for: item.id, url: retryURL)
    }
  }

  /// Fixed max-size panel — never resizes, prevents SwiftUI re-layout jitter
  private func calculateMaxPanelSize() -> CGSize {
    let itemCount = maxVisibleItems
    let scale = CGFloat(overlayScale)
    let cardW = QuickAccessLayout.scaledCardWidth(scale)
    let cardH = QuickAccessLayout.scaledCardHeight(scale)
    let height =
      CGFloat(itemCount) * cardH
        + CGFloat(itemCount - 1) * QuickAccessLayout.cardSpacing
        + QuickAccessLayout.containerPadding * 2
    let width = cardW + QuickAccessLayout.containerPadding * 2
    return CGSize(width: width, height: height)
  }

  private func startDismissTimer(for id: UUID) {
    guard let index = items.firstIndex(where: { $0.id == id }), !items[index].isPinned else { return }
    let delay = autoDismissDelay
    let timer = QuickAccessCountdownTimer(duration: delay) { [weak self] in
      self?.removeScreenshot(id: id)
    }
    dismissTimers[id] = timer
    timer.start()

    if isItemCountdownHeld(id) {
      timer.pause()
    }
  }

  private func cancelDismissTimer(for id: UUID) {
    dismissTimers[id]?.cancel()
    dismissTimers.removeValue(forKey: id)
  }

  // MARK: - Pause / Resume Countdown

  /// Pause countdown for a single item (used by hover)
  func pauseCountdown(for id: UUID) {
    dismissTimers[id]?.pause()
  }

  /// Resume countdown for a single item (used by hover un-hover)
  func resumeCountdown(for id: UUID) {
    // Don't resume if an editor, upload, or conversion still owns the countdown.
    guard !isItemCountdownHeld(id) else { return }
    dismissTimers[id]?.resume()
  }

  /// Pause countdown while an async activity is running for an item.
  func pauseCountdownForActivity(_ id: UUID) {
    activityHoldItemIds.insert(id)
    dismissTimers[id]?.pause()
  }

  /// Resume countdown after an async activity finishes, unless another hold remains.
  func resumeCountdownForActivity(_ id: UUID) {
    activityHoldItemIds.remove(id)
    guard !isItemCountdownHeld(id) else { return }
    dismissTimers[id]?.resume()
  }

  func isItemCountdownHeld(_ id: UUID) -> Bool {
    dragSelection.contains(id) || activityHoldItemIds.contains(id)
      || isItemPausedByEditing(id) || isItemCollapsed(id)
  }

  private func isItemCollapsed(_ id: UUID) -> Bool {
    items.first(where: { $0.id == id })?.isCollapsed == true
  }

  /// Check if an item should remain paused because of an active editing session.
  /// True if the item itself is being edited, OR if it's newer (above) than any edited item.
  private func isItemPausedByEditing(_ id: UUID) -> Bool {
    guard !editingItemIds.isEmpty else { return false }
    if editingItemIds.contains(id) {
      return true
    }
    guard let itemIndex = items.firstIndex(where: { $0.id == id }) else { return false }
    for editId in editingItemIds {
      if let editIndex = items.firstIndex(where: { $0.id == editId }), itemIndex < editIndex {
        return true
      }
    }
    return false
  }

  /// Pause countdown for an item being edited + all items captured after it (newer/above)
  func pauseCountdownForEditingItem(_ id: UUID) {
    editingItemIds.insert(id)
    guard let editIndex = items.firstIndex(where: { $0.id == id }) else { return }
    DiagnosticLogger.shared.log(
      .debug,
      .action,
      "Quick access countdown paused for editing",
      context: ["itemId": id.uuidString, "affectedCount": "\(editIndex + 1)"]
    )

    // Pause the edited item + items at lower indices (captured after, newer)
    for i in 0 ... editIndex {
      dismissTimers[items[i].id]?.pause()
    }
  }

  /// Resume countdown for an item done editing + all items captured after it (newer/above)
  func resumeCountdownForEditingItem(_ id: UUID) {
    editingItemIds.remove(id)
    DiagnosticLogger.shared.log(
      .debug,
      .action,
      "Quick access countdown resumed after editing",
      context: ["itemId": id.uuidString]
    )

    if let editIndex = items.firstIndex(where: { $0.id == id }) {
      // Item still exists — restart it + items at lower indices (newer) with a fresh countdown
      for i in 0 ... editIndex {
        let itemId = items[i].id
        guard !isItemCountdownHeld(itemId) else { continue }
        dismissTimers[itemId]?.restart(duration: autoDismissDelay)
      }
    } else {
      // Edited item was already removed (swiped/dismissed during editing).
      // Resume all remaining items that aren't held by another editor.
      for item in items {
        guard !isItemCountdownHeld(item.id) else { continue }
        dismissTimers[item.id]?.resume()
      }
    }
  }

  /// Retry thumbnail generation in background and update item if successful
  private func scheduleThumbnailRetry(for id: UUID, url: URL) {
    Task { @MainActor in
      // Wait 500ms then retry
      try? await Task.sleep(nanoseconds: 500_000_000)
      guard !Task.isCancelled else { return }
      guard items.contains(where: { $0.id == id }) else { return }

      let fileAccess = fileAccessManager.beginAccessingURL(url)
      defer { fileAccess.stop() }

      let result = await ThumbnailGenerator.generate(from: url)
      guard let newThumbnail = result.thumbnail else {
        logger.error("Thumbnail retry also failed for \(url.lastPathComponent)")
        DiagnosticLogger.shared.log(
          .error,
          .ui,
          "Quick access thumbnail retry failed",
          context: ["fileName": url.lastPathComponent]
        )
        return
      }

      if let index = items.firstIndex(where: { $0.id == id }) {
        let existing = items[index]
        items[index] = existing.replacingThumbnail(newThumbnail)
        logger.info("Thumbnail retry succeeded for \(url.lastPathComponent)")
        DiagnosticLogger.shared.log(
          .debug,
          .ui,
          "Quick access thumbnail retry succeeded",
          context: ["fileName": url.lastPathComponent]
        )
      }
    }
  }

  /// Set cloud URL and key for an item after successful upload
  func setCloudURL(id: UUID, url: URL, key: String) {
    guard let index = items.firstIndex(where: { $0.id == id }) else {
      DiagnosticLogger.shared.log(
        .warning,
        .cloud,
        "Quick access cloud URL update missed item",
        context: ["itemId": id.uuidString]
      )
      return
    }
    items[index].cloudURL = url
    items[index].cloudKey = key
    items[index].isCloudStale = false
    DiagnosticLogger.shared.log(
      .info,
      .cloud,
      "Quick access cloud URL attached",
      context: ["itemId": id.uuidString, "fileName": items[index].url.lastPathComponent]
    )
  }

  /// Mark an item's cloud state as stale (local differs from cloud)
  func markCloudStale(id: UUID) {
    guard let index = items.firstIndex(where: { $0.id == id }) else {
      DiagnosticLogger.shared.log(
        .warning,
        .cloud,
        "Quick access cloud stale mark missed item",
        context: ["itemId": id.uuidString]
      )
      return
    }
    guard items[index].cloudURL != nil else { return }
    items[index].isCloudStale = true
    DiagnosticLogger.shared.log(
      .debug,
      .cloud,
      "Quick access cloud state marked stale",
      context: ["itemId": id.uuidString, "fileName": items[index].url.lastPathComponent]
    )
  }
}
