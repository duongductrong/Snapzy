//
//  QuickAccessEdgeShelfView.swift
//  Snapzy
//
//  Bezel-molded Edge Blade drawer showing all parked Quick Access screenshots
//  and videos. Uses `QuickAccessEdgeBladeShape` (flush 0pt with the physical
//  screen bezel + concave Bezier ears), an inner tactile grip spine, dual
//  Spotlight Stage + 2-Up Contact Sheet / Full Stream modes, scrubbable inline
//  video playback, keyboard navigation, and direct drag-to-app.
//

import AppKit
import AVFoundation
import AVKit
import Combine
import ImageIO
import SwiftUI

enum QuickAccessEdgeShelfFilter: Equatable {
  case all
  case screenshots
  case videos
}

enum QuickAccessEdgeShelfLayoutMode: Equatable {
  /// Full-width cards stacked vertically (default for 1-3 captures).
  case stream
  /// Featured Spotlight Stage at the top + 2-column Contact Sheet grid below
  /// (default for 4+ captures so up to 16 items stay visible without hunting).
  case spotlightGrid
}

/// Isolated 120Hz presentation state observed ONLY by the outer GPU composite stage
/// (`QuickAccessEdgeShelfStageHostView`), so animating or scrubbing open/close never
/// invalidates or re-evaluates `QuickAccessEdgeShelfView`, `ScrollView`, or any card.
@MainActor
final class QuickAccessEdgeShelfPresentationModel: ObservableObject {
  @Published var progress: CGFloat = 0
  @Published var pillCanvasRect = CGRect(x: 0, y: 0, width: 44, height: 42)
  @Published var bladeCanvasRect = CGRect(x: 0, y: 0, width: 332, height: 640)
  @Published var canvasSize = CGSize(width: 350, height: 800)
  @Published var isLeftSide: Bool

  init(isLeftSide: Bool) {
    self.isLeftSide = isLeftSide
  }

  nonisolated deinit {}
}

@MainActor
final class QuickAccessEdgeShelfModel: ObservableObject {
  @Published var items: [QuickAccessItem] {
    didSet {
      ensureValidSelection()
      if !hasCustomLayoutChoice {
        layoutMode = Self.recommendedLayoutMode(forCount: filteredItems.count)
      }
    }
  }

  @Published var isLeftSide: Bool
  @Published var dragDropEnabled: Bool
  @Published var filter: QuickAccessEdgeShelfFilter = .all {
    didSet {
      ensureValidSelection()
      if !hasCustomLayoutChoice {
        layoutMode = Self.recommendedLayoutMode(forCount: filteredItems.count)
      }
    }
  }

  @Published var layoutMode: QuickAccessEdgeShelfLayoutMode
  @Published var selectedItemID: UUID?
  /// How many cards "Restore (N)" brings back; fewer than parked when slots run out.
  @Published var restoreAllCount = 0
  let stopPlaybackSignal = PassthroughSubject<Void, Never>()
  var onLayoutModeChanged: (() -> Void)?
  var onInteractiveGripScrub: ((CGFloat) -> Void)?
  var onInteractiveGripEnd: ((CGFloat, CGFloat) -> Void)?
  private var hasCustomLayoutChoice = false

  init(
    items: [QuickAccessItem],
    isLeftSide: Bool,
    dragDropEnabled: Bool
  ) {
    self.items = items
    self.isLeftSide = isLeftSide
    self.dragDropEnabled = dragDropEnabled
    layoutMode = Self.recommendedLayoutMode(forCount: items.count)
    selectedItemID = items.first?.id
  }

  static func recommendedLayoutMode(forCount count: Int) -> QuickAccessEdgeShelfLayoutMode {
    count >= 4 ? .spotlightGrid : .stream
  }

  var hasScreenshots: Bool {
    items.contains { !$0.isVideo }
  }

  var hasVideos: Bool {
    items.contains(where: \.isVideo)
  }

  var hasMixedMedia: Bool {
    hasScreenshots && hasVideos
  }

  var screenshotCount: Int {
    items.filter { !$0.isVideo }.count
  }

  var videoCount: Int {
    items.filter(\.isVideo).count
  }

  var filteredItems: [QuickAccessItem] {
    guard hasMixedMedia else {
      return items
    }
    switch filter {
    case .all:
      return items
    case .screenshots:
      return items.filter { !$0.isVideo }
    case .videos:
      return items.filter(\.isVideo)
    }
  }

  var selectedItem: QuickAccessItem? {
    let list = filteredItems
    if let selectedItemID, let match = list.first(where: { $0.id == selectedItemID }) {
      return match
    }
    return list.first
  }

  func select(_ id: UUID) {
    selectedItemID = id
  }

  func setUserLayoutMode(_ mode: QuickAccessEdgeShelfLayoutMode) {
    hasCustomLayoutChoice = true
    layoutMode = mode
  }

  func toggleLayoutMode() {
    setUserLayoutMode(layoutMode == .spotlightGrid ? .stream : .spotlightGrid)
    onLayoutModeChanged?()
  }

  func moveSelection(by offset: Int) {
    let list = filteredItems
    guard !list.isEmpty else { return }
    let currentIndex = selectedItemID.flatMap { id in list.firstIndex(where: { $0.id == id }) } ?? 0
    let nextIndex = min(max(0, currentIndex + offset), list.count - 1)
    selectedItemID = list[nextIndex].id
  }

  private func ensureValidSelection() {
    let list = filteredItems
    guard !list.isEmpty else {
      selectedItemID = nil
      return
    }
    if let selectedItemID, list.contains(where: { $0.id == selectedItemID }) {
      return
    }
    selectedItemID = list.first?.id
  }

  nonisolated deinit {}
}

// MARK: - Single-Active Scrubbable Inline Video Playback Coordinator

/// Playback position on its own object: it changes 30 times a second, and only the
/// scrubber should re-render for it, not the whole drawer.
@MainActor
final class QuickAccessEdgeShelfPlaybackClock: ObservableObject {
  @Published var progress: Double = 0

  nonisolated deinit {}
}

@MainActor
final class QuickAccessEdgeShelfVideoController: ObservableObject {
  @Published private(set) var playingItemID: UUID?
  @Published private(set) var isPaused = false
  let clock = QuickAccessEdgeShelfPlaybackClock()
  private var durationSeconds: Double = 0
  @Published var isMuted = false {
    didSet {
      player?.isMuted = isMuted
    }
  }

  private(set) var player: AVPlayer?
  private var endObserver: NSObjectProtocol?
  private var timeObserverToken: Any?
  private weak var observedPlayer: AVPlayer?

  func togglePlayback(for item: QuickAccessItem) {
    if playingItemID == item.id, let player {
      if isPaused {
        player.play()
        isPaused = false
      } else {
        player.pause()
        isPaused = true
      }
    } else {
      play(item: item)
    }
  }

  func play(item: QuickAccessItem) {
    stop()
    let playerItem = AVPlayerItem(url: item.url)
    let avPlayer = AVPlayer(playerItem: playerItem)
    avPlayer.isMuted = isMuted
    avPlayer.actionAtItemEnd = .none

    durationSeconds = max(item.duration ?? 0, 0)
    clock.progress = 0
    isPaused = false

    let interval = CMTime(seconds: 1.0 / 30.0, preferredTimescale: 600)
    observedPlayer = avPlayer
    timeObserverToken = avPlayer.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [
      weak self,
      weak avPlayer
    ] time in
      MainActor.assumeIsolated {
        guard let self, let avPlayer else { return }
        let current = time.seconds.isFinite ? max(0, time.seconds) : 0
        let itemDuration = avPlayer.currentItem?.duration.seconds ?? 0
        let total = (itemDuration.isFinite && itemDuration > 0.05) ? itemDuration : max(self.durationSeconds, 0.1)
        self.durationSeconds = total
        self.clock.progress = min(1, max(0, current / total))
      }
    }

    endObserver = NotificationCenter.default.addObserver(
      forName: .AVPlayerItemDidPlayToEndTime,
      object: playerItem,
      queue: .main
    ) { [weak avPlayer] _ in
      avPlayer?.seek(to: .zero)
      avPlayer?.play()
    }

    player = avPlayer
    playingItemID = item.id
    avPlayer.play()
  }

  func seek(to normalizedProgress: Double) {
    guard let player else { return }
    let clamped = min(1, max(0, normalizedProgress))
    let total = max(durationSeconds, player.currentItem?.duration.seconds ?? 0)
    guard total.isFinite, total > 0 else { return }
    let target = CMTime(seconds: total * clamped, preferredTimescale: 600)
    clock.progress = clamped
    player.seek(to: target, toleranceBefore: .zero, toleranceAfter: .zero)
  }

  func stop() {
    if let timeObserverToken, let observedPlayer {
      observedPlayer.removeTimeObserver(timeObserverToken)
    }
    timeObserverToken = nil
    observedPlayer = nil
    if let endObserver {
      NotificationCenter.default.removeObserver(endObserver)
      self.endObserver = nil
    }
    player?.pause()
    player?.replaceCurrentItem(with: nil)
    player = nil
    playingItemID = nil
    isPaused = false
    clock.progress = 0
  }

  func pruneIfMissing(in items: [QuickAccessItem]) {
    guard let playingItemID else { return }
    if !items.contains(where: { $0.id == playingItemID }) {
      stop()
    }
  }

  nonisolated deinit {}
}

// MARK: - High-DPI Preview Loader

enum QuickAccessEdgeShelfPreviewLoader {
  private nonisolated(unsafe) static let cache: NSCache<NSString, NSImage> = {
    let cache = NSCache<NSString, NSImage>()
    cache.countLimit = 40
    return cache
  }()

  private static let timeFormatter: DateFormatter = {
    let formatter = DateFormatter()
    formatter.dateStyle = .none
    formatter.timeStyle = .short
    return formatter
  }()

  static func formattedCaptureTime(_ date: Date) -> String {
    timeFormatter.string(from: date)
  }

  static func cachedImage(for item: QuickAccessItem) -> NSImage? {
    cache.object(forKey: cacheKey(for: item))
  }

  @MainActor
  static func loadHighResPreview(for item: QuickAccessItem) async -> NSImage? {
    let key = cacheKey(for: item)
    if let cached = cache.object(forKey: key) {
      return cached
    }

    let url = item.url
    let isVideo = item.isPlayableVideo
    let access = SandboxFileAccessManager.shared.beginAccessingURL(url)
    defer { access.stop() }

    let cgImage = await Task.detached(priority: .userInitiated) { () -> CGImage? in
      if isVideo {
        let asset = AVURLAsset(url: url)
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 600, height: 600)
        let time = CMTime(seconds: 0.05, preferredTimescale: 600)
        return try? generator.copyCGImage(at: time, actualTime: nil)
      } else {
        let sourceOptions: [CFString: Any] = [kCGImageSourceShouldCache: false]
        guard let source = CGImageSourceCreateWithURL(url as CFURL, sourceOptions as CFDictionary) else {
          return nil
        }
        let thumbOptions: [CFString: Any] = [
          kCGImageSourceCreateThumbnailFromImageAlways: true,
          kCGImageSourceCreateThumbnailWithTransform: true,
          kCGImageSourceShouldCacheImmediately: true,
          kCGImageSourceThumbnailMaxPixelSize: 600,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, thumbOptions as CFDictionary)
      }
    }.value

    guard let cgImage else {
      return nil
    }
    let loaded = NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
    cache.setObject(loaded, forKey: key)
    return loaded
  }

  private static func cacheKey(for item: QuickAccessItem) -> NSString {
    "\(item.id.uuidString)-\(item.thumbnailVersion.uuidString)" as NSString
  }
}

// MARK: - Outer 120Hz GPU Stage Host (Zero Inner Content Re-Evaluation)

struct QuickAccessEdgeShelfStageHostView: View {
  @ObservedObject var presentation: QuickAccessEdgeShelfPresentationModel
  @ObservedObject private var themeManager = ThemeManager.shared
  let shelfContent: QuickAccessEdgeShelfView

  @Environment(\.colorScheme) private var colorScheme

  var body: some View {
    let p = presentation.progress.isFinite ? presentation.progress : 0
    let clamped = min(1, max(0, p))
    let bladeRect = presentation.bladeCanvasRect
    let pillRect = presentation.pillCanvasRect
    let isLeft = presentation.isLeftSide

    // Pure distortion-free bezel retraction + subtle optical taper anchored at the
    // trigger pill's Y coordinate. Never squashes card aspect ratios or `CABackdropLayer`;
    // the physical screen edge acts as the hardware aperture at 120Hz on the Render Server.
    let travelDistance = bladeRect.width + 18
    let overShift = 4 * CGFloat(tanh(Double(max(0, p - 1) * 3)))
    let hiddenShift = (1 - clamped) * travelDistance
    let slideOffset: CGFloat = p > 1
      ? (isLeft ? overShift : -overShift)
      : (isLeft ? -hiddenShift : hiddenShift)

    let scale = 0.92 + 0.08 * clamped
    let anchorY = bladeRect.height > 1
      ? min(0.95, max(0.05, (pillRect.midY - bladeRect.minY) / bladeRect.height))
      : 0.2
    let bezelAnchor = UnitPoint(x: isLeft ? 0.0 : 1.0, y: anchorY)
    let stageOpacity = Double(min(1, max(0, (clamped - 0.02) / 0.32)))

    ZStack(alignment: .topLeading) {
      HStack(alignment: .top, spacing: 0) {
        if !isLeft {
          ambientPenumbra(leadingToTrailing: true, height: bladeRect.height)
        }

        shelfContent
          .frame(width: bladeRect.width, height: bladeRect.height)

        if isLeft {
          ambientPenumbra(leadingToTrailing: false, height: bladeRect.height)
        }
      }
      .frame(height: bladeRect.height, alignment: .top)
      .scaleEffect(scale, anchor: bezelAnchor)
      .opacity(stageOpacity)
      .offset(
        x: (isLeft ? bladeRect.minX : (bladeRect.minX - 12)) + slideOffset,
        y: bladeRect.minY
      )
    }
    .frame(
      width: presentation.canvasSize.width,
      height: presentation.canvasSize.height,
      alignment: .topLeading
    )
    .edgeBladeFocusRingDisabled()
    .preferredColorScheme(themeManager.systemAppearance)
  }

  private func ambientPenumbra(leadingToTrailing: Bool, height: CGFloat) -> some View {
    let edgeOpacity = colorScheme == .dark ? 0.26 : 0.10
    return LinearGradient(
      colors: leadingToTrailing
        ? [.clear, Color.black.opacity(edgeOpacity * 0.35), Color.black.opacity(edgeOpacity)]
        : [Color.black.opacity(edgeOpacity), Color.black.opacity(edgeOpacity * 0.35), .clear],
      startPoint: .leading,
      endPoint: .trailing
    )
    .padding(.vertical, QuickAccessEdgePeekLayout.sidebarEarRadius + 6)
    .frame(width: 12, height: max(0, height))
    .allowsHitTesting(false)
  }
}

// MARK: - Bezel-Molded Edge Blade View

struct QuickAccessEdgeShelfView: View {
  @ObservedObject var model: QuickAccessEdgeShelfModel
  @StateObject private var videoController = QuickAccessEdgeShelfVideoController()
  @State private var isGripHovered = false
  @State private var isGripScrubbing = false

  let onCollapseSidebar: () -> Void
  let onRestoreItem: (UUID) -> Void
  let onCopyItem: (UUID) -> Void
  let onOpenEditor: (UUID) -> Void
  let onPinItem: (UUID) -> Void
  let onSaveOrRevealItem: (UUID) -> Void
  let onDismissItem: (UUID) -> Void
  let onDragCompleted: (UUID) -> Void
  let onRestoreAll: () -> Void
  let onDismissAll: () -> Void

  @Environment(\.colorScheme) private var colorScheme

  private let gripWidth: CGFloat = 14
  private let earRadius: CGFloat = QuickAccessEdgePeekLayout.sidebarEarRadius

  /// Smooth, critically-damped 120Hz Render-Server springs (zero body re-evaluation).
  static func expandSpring(initialVelocity: Double = 0) -> Animation {
    .interpolatingSpring(
      mass: 0.78,
      stiffness: 480,
      damping: 39,
      initialVelocity: max(-8, min(18, initialVelocity))
    )
  }

  static func collapseSpring(initialVelocity: Double = 0) -> Animation {
    .interpolatingSpring(
      mass: 0.76,
      stiffness: 520,
      damping: 42,
      initialVelocity: max(-18, min(8, initialVelocity))
    )
  }

  static let layoutHeightSpring = Animation.interpolatingSpring(
    mass: 0.80,
    stiffness: 480,
    damping: 40
  )

  private var contentCardWidth: CGFloat {
    QuickAccessEdgePeekLayout.sidebarWidth
      - gripWidth
      - QuickAccessEdgePeekLayout.sidebarContentPadding * 2
  }

  var body: some View {
    let shape = QuickAccessEdgeBladeShape(
      isLeftSide: model.isLeftSide,
      earRadius: earRadius,
      innerCornerRadius: QuickAccessEdgePeekLayout.sidebarInnerCornerRadius
    )

    return HStack(spacing: 0) {
      if !model.isLeftSide {
        innerGripSpine
      }

      mainColumn

      if model.isLeftSide {
        innerGripSpine
      }
    }
    .padding(.vertical, earRadius)
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background(
      QuickAccessEdgeBladeGlassSurface(
        isLeftSide: model.isLeftSide,
        earRadius: earRadius,
        innerCornerRadius: QuickAccessEdgePeekLayout.sidebarInnerCornerRadius
      )
    )
    .clipShape(shape)
    .contentShape(shape)
    .compositingGroup()
    .onChange(of: model.items) { updated in
      videoController.pruneIfMissing(in: updated)
      if !model.hasMixedMedia, model.filter != .all {
        model.filter = .all
      }
    }
    .onChange(of: model.selectedItemID) { newID in
      if let playingID = videoController.playingItemID, playingID != newID, model.layoutMode == .spotlightGrid {
        videoController.stop()
      }
    }
    .onReceive(model.stopPlaybackSignal) {
      videoController.stop()
    }
    .onDisappear {
      videoController.stop()
    }
  }

  // MARK: - Inner Tactile Bezel Grip Spine (Zero-Delay Click or Realtime Drag)

  private var innerGripSpine: some View {
    ZStack {
      Color.clear

      Capsule(style: .continuous)
        .fill(Color.primary.opacity(isGripHovered ? 0.62 : 0.26))
        .frame(width: 3.5, height: isGripHovered ? 54 : 38)
    }
    .frame(width: gripWidth)
    .frame(maxHeight: .infinity)
    .contentShape(Rectangle())
    .gesture(
      DragGesture(minimumDistance: 0, coordinateSpace: .global)
        .onChanged { value in
          let dx = value.translation.width
          let dy = value.translation.height
          if !isGripScrubbing {
            guard abs(dx) >= 4, abs(dx) > abs(dy) else { return }
            isGripScrubbing = true
          }
          let outward = model.isLeftSide ? -dx : dx
          model.onInteractiveGripScrub?(outward)
        }
        .onEnded { value in
          let wasScrubbing = isGripScrubbing
          isGripScrubbing = false
          if !wasScrubbing,
             abs(value.translation.width) < 4,
             abs(value.translation.height) < 8 {
            videoController.stop()
            onCollapseSidebar()
            return
          }
          let outward = model.isLeftSide ? -value.translation.width : value.translation.width
          let predictedOutward = model.isLeftSide
            ? -value.predictedEndTranslation.width
            : value.predictedEndTranslation.width
          let velocityEstimate = (predictedOutward - outward) * 4.0
          model.onInteractiveGripEnd?(outward, velocityEstimate)
        }
    )
    .onHover { hovering in
      withAnimation(.easeOut(duration: 0.12)) {
        isGripHovered = hovering
      }
    }
    .help(L10n.PreferencesHistory.collapsePanel)
    .accessibilityElement()
    .accessibilityLabel(L10n.PreferencesHistory.collapsePanel)
    .accessibilityAddTraits(.isButton)
  }

  // MARK: - Main Blade Body

  private var mainColumn: some View {
    VStack(spacing: 0) {
      headerBar

      ScrollViewReader { proxy in
        ScrollView(.vertical, showsIndicators: false) {
          VStack(spacing: 10) {
            if model.layoutMode == .spotlightGrid, model.filteredItems.count >= 2 {
              spotlightAndContactGridContent
            } else {
              streamContent
            }
          }
          .padding(.horizontal, QuickAccessEdgePeekLayout.sidebarContentPadding)
          .padding(.top, 4)
          .padding(.bottom, QuickAccessEdgePeekLayout.sidebarContentPadding)
        }
        .onChange(of: model.selectedItemID) { targetID in
          guard let targetID, model.layoutMode == .stream else { return }
          withAnimation(.easeOut(duration: 0.16)) {
            proxy.scrollTo(targetID, anchor: .center)
          }
        }
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
  }

  // MARK: - Header Rail

  private var headerBar: some View {
    HStack(spacing: 6) {
      if model.hasMixedMedia {
        filterBar
      } else {
        HStack(spacing: 6) {
          Image(systemName: model.hasVideos ? "film.stack" : "rectangle.stack")
            .font(.system(size: 11.5, weight: .semibold))
            .foregroundStyle(.secondary)

          Text("\(model.items.count)")
            .font(.system(size: 12, weight: .bold, design: .rounded))
            .monospacedDigit()
            .foregroundStyle(LiquidGlassTokens.inkBody)
        }
        .padding(.horizontal, 9)
        .frame(height: 24)
        .background(
          Capsule(style: .continuous)
            .fill(Color.primary.opacity(colorScheme == .dark ? 0.10 : 0.07))
        )
      }

      Spacer(minLength: 4)

      HStack(spacing: 4) {
        if model.filteredItems.count >= 2 {
          layoutToggle
        }

        headerIconButton(
          systemName: "arrow.uturn.backward",
          helpText: L10n.Common.restore,
          action: onRestoreAll
        )

        if model.items.count > 1 {
          Menu {
            Button {
              onRestoreAll()
            } label: {
              Label("\(L10n.Common.restore) (\(model.restoreAllCount))", systemImage: "rectangle.stack")
            }

            Divider()

            Button(role: .destructive) {
              videoController.stop()
              onDismissAll()
            } label: {
              Label("\(L10n.Common.close) (\(model.items.count))", systemImage: "xmark.circle")
            }
          } label: {
            Image(systemName: "ellipsis")
              .font(.system(size: 10.5, weight: .semibold))
              .frame(width: 25, height: 25)
              .foregroundStyle(LiquidGlassTokens.inkBody)
              .background(neutralControlCircle(isActive: false))
          }
          .menuStyle(.borderlessButton)
          .menuIndicator(.hidden)
          .fixedSize()
        }

        headerIconButton(
          systemName: model.isLeftSide ? "chevron.compact.left" : "chevron.compact.right",
          helpText: L10n.PreferencesHistory.collapsePanel,
          action: {
            videoController.stop()
            onCollapseSidebar()
          }
        )
      }
    }
    .padding(.horizontal, QuickAccessEdgePeekLayout.sidebarContentPadding)
    .frame(height: QuickAccessEdgePeekLayout.sidebarHeaderHeight)
  }

  private var layoutToggle: some View {
    QuickAccessEdgeBladeIconButton(
      systemName: model.layoutMode == .spotlightGrid ? "rectangle.grid.1x2" : "square.grid.2x2",
      helpText: L10n.Common.preview
    ) {
      withAnimation(.spring(response: 0.24, dampingFraction: 0.88)) {
        model.toggleLayoutMode()
      }
    }
  }

  private var filterBar: some View {
    HStack(spacing: 4) {
      filterPill(
        title: L10n.PreferencesHistory.defaultFilterAll,
        symbol: nil,
        count: model.items.count,
        filter: .all
      )
      filterPill(
        title: nil,
        symbol: "photo",
        count: model.screenshotCount,
        helpText: L10n.PreferencesHistory.defaultFilterScreenshots,
        filter: .screenshots
      )
      filterPill(
        title: nil,
        symbol: "video",
        count: model.videoCount,
        helpText: L10n.PreferencesHistory.defaultFilterVideos,
        filter: .videos
      )
    }
  }

  private func filterPill(
    title: String?,
    symbol: String?,
    count: Int,
    helpText: String? = nil,
    filter: QuickAccessEdgeShelfFilter
  ) -> some View {
    let isSelected = model.filter == filter
    return Button {
      withAnimation(.spring(response: 0.22, dampingFraction: 0.88)) {
        model.filter = filter
      }
    } label: {
      HStack(spacing: 3.5) {
        if let symbol {
          Image(systemName: symbol)
            .font(.system(size: 10, weight: .semibold))
        }
        if let title {
          Text(title)
            .font(.system(size: 10.5, weight: .semibold))
        }
        Text("\(count)")
          .font(.system(size: 9.5, weight: .bold, design: .rounded))
          .monospacedDigit()
          .opacity(isSelected ? 0.9 : 0.65)
      }
      .foregroundStyle(
        isSelected
          ? (colorScheme == .dark ? Color.white : Color.black.opacity(0.88))
          : LiquidGlassTokens.inkBody
      )
      .padding(.horizontal, 8)
      .frame(height: 23)
      .background(
        Capsule(style: .continuous)
          .fill(
            colorScheme == .dark
              ? Color.white.opacity(isSelected ? 0.22 : 0.08)
              : Color.black.opacity(isSelected ? 0.14 : 0.05)
          )
          .overlay(
            Capsule(style: .continuous)
              .strokeBorder(
                colorScheme == .dark
                  ? Color.white.opacity(isSelected ? 0.30 : 0.12)
                  : Color.black.opacity(isSelected ? 0.18 : 0.08),
                lineWidth: 0.75
              )
          )
      )
    }
    .buttonStyle(.plain)
    .help(helpText ?? title ?? "")
  }

  private func headerIconButton(
    systemName: String,
    helpText: String,
    action: @escaping () -> Void
  ) -> some View {
    QuickAccessEdgeBladeIconButton(
      systemName: systemName,
      helpText: helpText,
      action: action
    )
  }

  private func neutralControlCircle(isActive: Bool) -> some View {
    Circle()
      .fill(
        colorScheme == .dark
          ? Color.white.opacity(isActive ? 0.22 : 0.09)
          : Color.black.opacity(isActive ? 0.14 : 0.06)
      )
      .overlay(
        Circle()
          .strokeBorder(
            colorScheme == .dark
              ? Color.white.opacity(0.14)
              : Color.black.opacity(0.09),
            lineWidth: 0.75
          )
      )
  }

  // MARK: - Mode 1: Spotlight Stage + 2-Column Contact Sheet

  @ViewBuilder
  private var spotlightAndContactGridContent: some View {
    let list = model.filteredItems
    if let spotlight = model.selectedItem {
      let rank = (list.firstIndex(where: { $0.id == spotlight.id }) ?? 0) + 1

      QuickAccessEdgeShelfCardView(
        item: spotlight,
        rank: rank,
        cardWidth: contentCardWidth,
        isSelected: true,
        alwaysShowActionDock: true,
        dragDropEnabled: model.dragDropEnabled,
        videoController: videoController,
        onSelect: { model.select(spotlight.id) },
        onRestore: { onRestoreItem(spotlight.id) },
        onCopy: { onCopyItem(spotlight.id) },
        onOpenEditor: {
          videoController.stop()
          onOpenEditor(spotlight.id)
        },
        onPin: { onPinItem(spotlight.id) },
        onSaveOrReveal: { onSaveOrRevealItem(spotlight.id) },
        onDismiss: { onDismissItem(spotlight.id) },
        onDragCompleted: { onDragCompleted(spotlight.id) }
      )
      .id("spotlight-\(spotlight.id.uuidString)")
      .transition(.opacity.combined(with: .scale(scale: 0.98)))
    }

    let columns = [
      GridItem(.flexible(), spacing: 8),
      GridItem(.flexible(), spacing: 8),
    ]
    let tileWidth = max(96, floor((contentCardWidth - 8) / 2))

    LazyVGrid(columns: columns, spacing: 8) {
      ForEach(Array(list.enumerated()), id: \.element.id) { index, item in
        QuickAccessEdgeShelfContactTileView(
          item: item,
          rank: index + 1,
          tileWidth: tileWidth,
          isSelected: model.selectedItem?.id == item.id,
          isPlaying: videoController.playingItemID == item.id && !videoController.isPaused,
          dragDropEnabled: model.dragDropEnabled,
          onSelect: {
            withAnimation(.spring(response: 0.24, dampingFraction: 0.86)) {
              model.select(item.id)
            }
          },
          onRestore: { onRestoreItem(item.id) },
          onCopy: { onCopyItem(item.id) },
          onOpenEditor: {
            videoController.stop()
            onOpenEditor(item.id)
          },
          onPin: { onPinItem(item.id) },
          onSaveOrReveal: { onSaveOrRevealItem(item.id) },
          onDismiss: { onDismissItem(item.id) },
          onDragCompleted: { onDragCompleted(item.id) }
        )
      }
    }
  }

  // MARK: - Mode 2: Full Stream

  private var streamContent: some View {
    let list = model.filteredItems
    return LazyVStack(spacing: QuickAccessEdgePeekLayout.sidebarCardSpacing) {
      ForEach(Array(list.enumerated()), id: \.element.id) { index, item in
        QuickAccessEdgeShelfCardView(
          item: item,
          rank: index + 1,
          cardWidth: contentCardWidth,
          isSelected: model.selectedItem?.id == item.id,
          alwaysShowActionDock: false,
          dragDropEnabled: model.dragDropEnabled,
          videoController: videoController,
          onSelect: { model.select(item.id) },
          onRestore: { onRestoreItem(item.id) },
          onCopy: { onCopyItem(item.id) },
          onOpenEditor: {
            videoController.stop()
            onOpenEditor(item.id)
          },
          onPin: { onPinItem(item.id) },
          onSaveOrReveal: { onSaveOrRevealItem(item.id) },
          onDismiss: { onDismissItem(item.id) },
          onDragCompleted: { onDragCompleted(item.id) }
        )
        .id(item.id)
      }
    }
  }
}

private struct QuickAccessEdgeBladeIconButton: View {
  let systemName: String
  let helpText: String
  let action: () -> Void

  @State private var isHovered = false
  @Environment(\.colorScheme) private var colorScheme

  var body: some View {
    Button(action: action) {
      Image(systemName: systemName)
        .font(.system(size: 10.5, weight: .semibold))
        .frame(width: 25, height: 25)
        .foregroundStyle(LiquidGlassTokens.inkBody)
        .background(
          Circle()
            .fill(
              colorScheme == .dark
                ? Color.white.opacity(isHovered ? 0.18 : 0.09)
                : Color.black.opacity(isHovered ? 0.12 : 0.055)
            )
            .overlay(
              Circle()
                .strokeBorder(
                  colorScheme == .dark
                    ? Color.white.opacity(isHovered ? 0.24 : 0.14)
                    : Color.black.opacity(isHovered ? 0.14 : 0.08),
                  lineWidth: 0.75
                )
            )
        )
    }
    .buttonStyle(.plain)
    .onHover { hovering in
      isHovered = hovering
    }
    .help(helpText)
  }
}

// MARK: - Full-Width Stage / Stream Card (with Scrubbable Inline Video)

private struct QuickAccessEdgeShelfCardView: View {
  let item: QuickAccessItem
  let rank: Int
  let cardWidth: CGFloat
  let isSelected: Bool
  let alwaysShowActionDock: Bool
  let dragDropEnabled: Bool
  @ObservedObject var videoController: QuickAccessEdgeShelfVideoController

  let onSelect: () -> Void
  let onRestore: () -> Void
  let onCopy: () -> Void
  let onOpenEditor: () -> Void
  let onPin: () -> Void
  let onSaveOrReveal: () -> Void
  let onDismiss: () -> Void
  let onDragCompleted: () -> Void

  @State private var highResImage: NSImage?
  @State private var isHovered = false
  @State private var isDragging = false
  @State private var didJustCopy = false
  @State private var isScrubberHovered = false

  private let cornerRadius: CGFloat = 12

  private var displayImage: NSImage {
    highResImage ?? QuickAccessEdgeShelfPreviewLoader.cachedImage(for: item) ?? item.thumbnail
  }

  private var isActiveVideoSession: Bool {
    item.isVideo && videoController.playingItemID == item.id
  }

  private var isTempFile: Bool {
    TempCaptureManager.shared.isTempFile(item.url)
  }

  private var cardHeight: CGFloat {
    let size = displayImage.size
    guard size.width > 1, size.height > 1 else {
      return 156
    }
    let aspect = size.width / size.height
    let naturalHeight = cardWidth / aspect
    let maxAllowed: CGFloat = alwaysShowActionDock ? 196 : 186
    return min(maxAllowed, max(122, round(naturalHeight)))
  }

  var body: some View {
    let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)

    ZStack {
      mediaSurface
      overlayChrome
    }
    .frame(width: cardWidth, height: cardHeight)
    .clipShape(shape)
    .background(shape.fill(Color.black.opacity(0.18)))
    .overlay(
      shape.strokeBorder(
        isSelected && !alwaysShowActionDock
          ? Color.white.opacity(0.48)
          : Color.white.opacity(isHovered ? 0.30 : 0.14),
        lineWidth: isSelected && !alwaysShowActionDock ? 1.4 : 1
      )
    )
    .scaleEffect(isHovered && !alwaysShowActionDock ? 1.01 : 1.0)
    .opacity(isDragging ? 0.6 : 1.0)
    .contentShape(shape)
    .onTapGesture(count: 2) {
      onOpenEditor()
    }
    .simultaneousGesture(
      TapGesture(count: 1).onEnded {
        onSelect()
      }
    )
    .background {
      // The drag monitor sees every drag in its bounds, so scrubbing must unmount it.
      if dragDropEnabled, isDragging || (isHovered && !isScrubberHovered) {
        QuickAccessDraggableView(
          files: { [QuickAccessDragFile(id: item.id, url: item.url, thumbnail: displayImage)] },
          dismissDirection: 1,
          dragDropEnabled: true,
          twoFingerSwipeToDismissEnabled: false,
          swipeMode: .natural,
          onDragStarted: { isDragging = true },
          onDragEnded: { droppedIDs in
            isDragging = false
            if !droppedIDs.isEmpty {
              onDragCompleted()
            }
          },
          onSwipeChanged: { _ in },
          onSwipeEnded: { _, _ in },
          swipeSensitivity: 1.0,
          dragOnly: true,
          reservedScrollAxis: .vertical
        )
      }
    }
    .onHover { hovering in
      withAnimation(QuickAccessAnimations.hoverOverlay) {
        isHovered = hovering
      }
    }
    .contextMenu {
      cardContextMenuItems
    }
    .task(id: item.thumbnailVersion) {
      if let cached = QuickAccessEdgeShelfPreviewLoader.cachedImage(for: item) {
        highResImage = cached
        return
      }
      // Yield 200ms on uncached decode so 120Hz drawer open/close runs with zero disk/CPU contention.
      try? await Task.sleep(nanoseconds: 200_000_000)
      guard !Task.isCancelled else { return }
      highResImage = await QuickAccessEdgeShelfPreviewLoader.loadHighResPreview(for: item)
    }
  }

  @ViewBuilder
  private var mediaSurface: some View {
    if isActiveVideoSession, let player = videoController.player {
      QuickAccessInlineAVPlayerView(player: player)
        .frame(width: cardWidth, height: cardHeight)
        .onTapGesture {
          videoController.togglePlayback(for: item)
        }
    } else {
      Image(nsImage: displayImage)
        .resizable()
        .aspectRatio(contentMode: .fill)
        .frame(width: cardWidth, height: cardHeight)
        .clipped()
        .allowsHitTesting(false)
    }
  }

  private var overlayChrome: some View {
    let showsControls = alwaysShowActionDock || isHovered

    return ZStack {
      // Top metadata badge (#rank + capture time) & Mute / Dismiss controls
      HStack(spacing: 5) {
        if isActiveVideoSession {
          Button {
            videoController.isMuted.toggle()
          } label: {
            Image(systemName: videoController.isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill")
              .font(.system(size: 9.5, weight: .semibold))
              .foregroundStyle(.white)
              .frame(width: 22, height: 22)
              .background(Circle().fill(Color.black.opacity(0.6)))
          }
          .buttonStyle(.plain)
        } else {
          HStack(spacing: 4) {
            Text("#\(rank)")
              .font(.system(size: 9.5, weight: .bold, design: .monospaced))
              .foregroundStyle(Color.white.opacity(0.95))

            Text(QuickAccessEdgeShelfPreviewLoader.formattedCaptureTime(item.capturedAt))
              .font(.system(size: 9.5, weight: .medium, design: .monospaced))
              .foregroundStyle(Color.white.opacity(0.74))
          }
          .padding(.horizontal, 6.5)
          .padding(.vertical, 2.5)
          .background(
            Capsule(style: .continuous)
              .fill(Color.black.opacity(0.54))
              .overlay(Capsule().strokeBorder(Color.white.opacity(0.14), lineWidth: 0.6))
          )
          .allowsHitTesting(false)
        }

        Spacer()

        if showsControls {
          Button(action: onDismiss) {
            Image(systemName: "xmark")
              .font(.system(size: 9, weight: .bold))
              .foregroundStyle(.white)
              .frame(width: 22, height: 22)
              .background(
                Circle()
                  .fill(Color.black.opacity(0.58))
                  .overlay(Circle().strokeBorder(Color.white.opacity(0.18), lineWidth: 0.75))
              )
          }
          .buttonStyle(.plain)
          .help(L10n.Common.close)
        }
      }
      .padding(7)
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)

      // Center play button for videos when not playing
      if item.isPlayableVideo, !isActiveVideoSession || videoController.isPaused {
        Button {
          videoController.togglePlayback(for: item)
        } label: {
          Image(systemName: "play.fill")
            .font(.system(size: 13, weight: .bold))
            .foregroundStyle(.white)
            .offset(x: 1)
            .frame(width: 34, height: 34)
            .background(
              Circle()
                .fill(Color.black.opacity(0.62))
                .overlay(Circle().strokeBorder(Color.white.opacity(0.26), lineWidth: 0.8))
            )
        }
        .buttonStyle(.plain)
      }

      // Resting video duration badge
      if let duration = item.formattedDuration, !showsControls, !isActiveVideoSession {
        HStack(spacing: 3) {
          Image(systemName: "video.fill")
            .font(.system(size: 8.5, weight: .bold))
          Text(duration)
            .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 6)
        .padding(.vertical, 2.5)
        .background(Capsule().fill(Color.black.opacity(0.66)))
        .padding(7)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
        .allowsHitTesting(false)
      }

      // Bottom scrubbable video bar + quick-action dock
      if showsControls || isActiveVideoSession {
        VStack(spacing: 5) {
          Spacer()

          if isActiveVideoSession {
            QuickAccessEdgeShelfScrubberBar(clock: videoController.clock, onSeek: videoController.seek)
              .onHover { isScrubberHovered = $0 }
              .onDisappear { isScrubberHovered = false }
              .padding(.horizontal, 9)
          }

          if showsControls {
            HStack(spacing: 6) {
              cardActionButton(
                symbol: "arrow.uturn.backward",
                helpText: L10n.Common.restore,
                action: onRestore
              )

              cardActionButton(
                symbol: didJustCopy ? "checkmark" : "doc.on.doc",
                helpText: L10n.Common.copy,
                action: triggerCopyFeedback
              )

              cardActionButton(
                symbol: item.isVideo ? "slider.horizontal.3" : "pencil.and.outline",
                helpText: item.isVideo ? L10n.QuickAccess.editVideo : L10n.AnnotateUI.modeAnnotate,
                action: onOpenEditor
              )

              if item.isPlayableVideo {
                cardActionButton(
                  symbol: (isActiveVideoSession && !videoController.isPaused) ? "pause.fill" : "play.fill",
                  helpText: L10n.Common.preview,
                  action: { videoController.togglePlayback(for: item) }
                )
              } else if !item.isVideo {
                cardActionButton(
                  symbol: "pin",
                  helpText: L10n.PreferencesQuickAccess.pinToScreenAction,
                  action: onPin
                )
              }

              Spacer(minLength: 0)

              if let duration = item.formattedDuration {
                Text(duration)
                  .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                  .foregroundStyle(Color.white.opacity(0.9))
              }

              cardActionButton(
                symbol: isTempFile ? "square.and.arrow.down" : "folder",
                helpText: isTempFile ? L10n.Common.save : L10n.Common.openInFinder,
                action: onSaveOrReveal
              )
            }
            .padding(.horizontal, 8)
            .padding(.bottom, 7)
            .padding(.top, isActiveVideoSession ? 1 : 6)
          }
        }
        .background(
          VStack {
            Spacer()
            LinearGradient(
              colors: [Color.black.opacity(0.0), Color.black.opacity(0.72)],
              startPoint: .top,
              endPoint: .bottom
            )
            .frame(height: isActiveVideoSession ? 64 : 46)
          }
          .allowsHitTesting(false)
        )
      }
    }
  }

  @ViewBuilder
  private var cardContextMenuItems: some View {
    Button(action: onRestore) {
      Label(L10n.Common.restore, systemImage: "arrow.uturn.backward")
    }
    Button(action: triggerCopyFeedback) {
      Label(L10n.Common.copy, systemImage: "doc.on.doc")
    }
    Button(action: onOpenEditor) {
      Label(
        item.isVideo ? L10n.QuickAccess.editVideo : L10n.AnnotateUI.modeAnnotate,
        systemImage: item.isVideo ? "slider.horizontal.3" : "pencil.and.outline"
      )
    }
    if !item.isVideo {
      Button(action: onPin) {
        Label(L10n.PreferencesQuickAccess.pinToScreenAction, systemImage: "pin")
      }
    }
    Button(action: onSaveOrReveal) {
      Label(
        isTempFile ? L10n.Common.save : L10n.Common.openInFinder,
        systemImage: isTempFile ? "square.and.arrow.down" : "folder"
      )
    }
    Divider()
    Button(role: .destructive, action: onDismiss) {
      Label(L10n.Common.close, systemImage: "xmark")
    }
  }

  private func cardActionButton(
    symbol: String,
    helpText: String,
    action: @escaping () -> Void
  ) -> some View {
    Button(action: action) {
      Image(systemName: symbol)
        .font(.system(size: 10, weight: .semibold))
        .foregroundStyle(.white)
        .frame(width: 24, height: 24)
        .background(
          Circle()
            .fill(Color.black.opacity(0.52))
            .overlay(Circle().strokeBorder(Color.white.opacity(0.20), lineWidth: 0.75))
        )
    }
    .buttonStyle(.plain)
    .help(helpText)
  }

  private func triggerCopyFeedback() {
    onCopy()
    withAnimation(.easeOut(duration: 0.14)) {
      didJustCopy = true
    }
    Task { @MainActor in
      try? await Task.sleep(nanoseconds: 900_000_000)
      withAnimation(.easeOut(duration: 0.2)) {
        didJustCopy = false
      }
    }
  }
}

private struct QuickAccessEdgeShelfScrubberBar: View {
  @ObservedObject var clock: QuickAccessEdgeShelfPlaybackClock
  let onSeek: (Double) -> Void

  var body: some View {
    GeometryReader { geo in
      let trackWidth = max(1, geo.size.width)
      let filledWidth = trackWidth * CGFloat(clock.progress)

      ZStack(alignment: .leading) {
        Capsule()
          .fill(Color.white.opacity(0.28))
          .frame(height: 3.5)

        Capsule()
          .fill(Color.white)
          .frame(width: max(3.5, filledWidth), height: 3.5)
      }
      .frame(maxHeight: .infinity)
      .contentShape(Rectangle())
      .gesture(
        DragGesture(minimumDistance: 0)
          .onChanged { value in
            onSeek(Double(value.location.x / trackWidth))
          }
      )
    }
    .frame(height: 12)
  }
}

// MARK: - 2-Column Contact Sheet Tile

private struct QuickAccessEdgeShelfContactTileView: View {
  let item: QuickAccessItem
  let rank: Int
  let tileWidth: CGFloat
  let isSelected: Bool
  let isPlaying: Bool
  let dragDropEnabled: Bool

  let onSelect: () -> Void
  let onRestore: () -> Void
  let onCopy: () -> Void
  let onOpenEditor: () -> Void
  let onPin: () -> Void
  let onSaveOrReveal: () -> Void
  let onDismiss: () -> Void
  let onDragCompleted: () -> Void

  @State private var highResImage: NSImage?
  @State private var isHovered = false
  @State private var isDragging = false

  private let tileHeight: CGFloat = 86
  private let cornerRadius: CGFloat = 9

  private var displayImage: NSImage {
    highResImage ?? QuickAccessEdgeShelfPreviewLoader.cachedImage(for: item) ?? item.thumbnail
  }

  private var isTempFile: Bool {
    TempCaptureManager.shared.isTempFile(item.url)
  }

  var body: some View {
    let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)

    ZStack {
      Image(nsImage: displayImage)
        .resizable()
        .aspectRatio(contentMode: .fill)
        .frame(width: tileWidth, height: tileHeight)
        .clipped()
        .allowsHitTesting(false)

      // Subtle rank + video / hover badges
      ZStack {
        Text("#\(rank)")
          .font(.system(size: 9, weight: .bold, design: .monospaced))
          .foregroundStyle(.white)
          .padding(.horizontal, 5)
          .padding(.vertical, 1.5)
          .background(Capsule().fill(Color.black.opacity(0.56)))
          .padding(5)
          .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
          .allowsHitTesting(false)

        if isHovered {
          Button(action: onDismiss) {
            Image(systemName: "xmark")
              .font(.system(size: 8.5, weight: .bold))
              .foregroundStyle(.white)
              .frame(width: 18, height: 18)
              .background(Circle().fill(Color.black.opacity(0.62)))
          }
          .buttonStyle(.plain)
          .padding(5)
          .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
        }

        if item.isVideo {
          HStack(spacing: 2.5) {
            Image(systemName: isPlaying ? "waveform" : "play.fill")
              .font(.system(size: 8, weight: .bold))
            if let duration = item.formattedDuration {
              Text(duration)
                .font(.system(size: 8.5, weight: .semibold, design: .monospaced))
            }
          }
          .foregroundStyle(.white)
          .padding(.horizontal, 5)
          .padding(.vertical, 2)
          .background(Capsule().fill(Color.black.opacity(0.66)))
          .padding(5)
          .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
          .allowsHitTesting(false)
        }
      }
    }
    .frame(width: tileWidth, height: tileHeight)
    .clipShape(shape)
    .overlay(
      shape.strokeBorder(
        isSelected
          ? Color.white.opacity(0.92)
          : Color.white.opacity(isHovered ? 0.34 : 0.14),
        lineWidth: isSelected ? 1.8 : 1
      )
    )
    .scaleEffect(isHovered ? 1.02 : 1.0)
    .opacity(isDragging ? 0.6 : 1.0)
    .contentShape(shape)
    .onTapGesture(count: 2) {
      onOpenEditor()
    }
    .simultaneousGesture(
      TapGesture(count: 1).onEnded {
        onSelect()
      }
    )
    .background {
      if dragDropEnabled, isHovered || isDragging {
        QuickAccessDraggableView(
          files: { [QuickAccessDragFile(id: item.id, url: item.url, thumbnail: displayImage)] },
          dismissDirection: 1,
          dragDropEnabled: true,
          twoFingerSwipeToDismissEnabled: false,
          swipeMode: .natural,
          onDragStarted: { isDragging = true },
          onDragEnded: { droppedIDs in
            isDragging = false
            if !droppedIDs.isEmpty {
              onDragCompleted()
            }
          },
          onSwipeChanged: { _ in },
          onSwipeEnded: { _, _ in },
          swipeSensitivity: 1.0,
          dragOnly: true,
          reservedScrollAxis: .vertical
        )
      }
    }
    .onHover { hovering in
      withAnimation(.easeOut(duration: 0.14)) {
        isHovered = hovering
      }
    }
    .contextMenu {
      Button(action: onRestore) {
        Label(L10n.Common.restore, systemImage: "arrow.uturn.backward")
      }
      Button(action: onCopy) {
        Label(L10n.Common.copy, systemImage: "doc.on.doc")
      }
      Button(action: onOpenEditor) {
        Label(
          item.isVideo ? L10n.QuickAccess.editVideo : L10n.AnnotateUI.modeAnnotate,
          systemImage: item.isVideo ? "slider.horizontal.3" : "pencil.and.outline"
        )
      }
      if !item.isVideo {
        Button(action: onPin) {
          Label(L10n.PreferencesQuickAccess.pinToScreenAction, systemImage: "pin")
        }
      }
      Button(action: onSaveOrReveal) {
        Label(
          isTempFile ? L10n.Common.save : L10n.Common.openInFinder,
          systemImage: isTempFile ? "square.and.arrow.down" : "folder"
        )
      }
      Divider()
      Button(role: .destructive, action: onDismiss) {
        Label(L10n.Common.close, systemImage: "xmark")
      }
    }
    .task(id: item.thumbnailVersion) {
      if let cached = QuickAccessEdgeShelfPreviewLoader.cachedImage(for: item) {
        highResImage = cached
        return
      }
      // Yield 200ms on uncached decode so 120Hz drawer open/close runs with zero disk/CPU contention.
      try? await Task.sleep(nanoseconds: 200_000_000)
      guard !Task.isCancelled else { return }
      highResImage = await QuickAccessEdgeShelfPreviewLoader.loadHighResPreview(for: item)
    }
  }
}

// MARK: - Lightweight AppKit AVPlayerView Wrapper

private struct QuickAccessInlineAVPlayerView: NSViewRepresentable {
  let player: AVPlayer

  func makeNSView(context _: Context) -> AVPlayerView {
    let view = AVPlayerView()
    view.controlsStyle = .none
    view.videoGravity = .resizeAspectFill
    view.player = player
    return view
  }

  func updateNSView(_ nsView: AVPlayerView, context _: Context) {
    if nsView.player !== player {
      nsView.player = player
    }
  }
}
