//
//  AppToastManager.swift
//  Snapzy
//
//  Global lightweight toast presenter for non-blocking user feedback.
//

import AppKit
import Combine
import SwiftUI

enum AppToastStyle: Equatable {
  case info
  case success
  case warning
  case error

  var iconName: String {
    switch self {
    case .info: return "info.circle.fill"
    case .success: return "checkmark.circle.fill"
    case .warning: return "exclamationmark.triangle.fill"
    case .error: return "xmark.octagon.fill"
    }
  }

  /// Solid system color behind the white glyph, as in system HUDs and Graph's toasts.
  var tint: Color {
    switch self {
    case .info: return Color(nsColor: .systemBlue)
    case .success: return Color(nsColor: .systemGreen)
    case .warning: return Color(nsColor: .systemOrange)
    case .error: return Color(nsColor: .systemRed)
    }
  }
}

enum AppToastPosition: Equatable {
  case topCenter
  case bottomCenter
}

enum AppToastIconMode: Equatable {
  case symbol
  case spinner
}

enum AppToastVariant: Equatable {
  case regular
  case compact

  var iconSize: CGFloat {
    switch self {
    case .regular: return 15
    case .compact: return 13
    }
  }

  var textFontSize: CGFloat {
    switch self {
    case .regular: return 13
    case .compact: return 12
    }
  }

  var textWeight: Font.Weight { .medium }

  var measurementWeight: NSFont.Weight { .medium }

  var horizontalPadding: CGFloat {
    switch self {
    case .regular: return 14
    case .compact: return 11
    }
  }

  var verticalPadding: CGFloat {
    switch self {
    case .regular: return 9
    case .compact: return 7
    }
  }

  var contentSpacing: CGFloat {
    switch self {
    case .regular: return 8
    case .compact: return 6
    }
  }

  var minWidth: CGFloat {
    switch self {
    case .regular: return 90
    case .compact: return 64
    }
  }

  var minHeight: CGFloat {
    switch self {
    case .regular: return 36
    case .compact: return 30
    }
  }

  /// Corner radius once the message wraps (a card); a single line is a capsule.
  var wrappedCornerRadius: CGFloat {
    switch self {
    case .regular: return Radius.card
    case .compact: return Radius.controlL
    }
  }

  var lineLimit: Int {
    switch self {
    case .regular: return 3
    case .compact: return 2
    }
  }
}

struct AppToastHandle {
  fileprivate let id: UUID
}

private struct AppToastPresentation: Equatable {
  let message: String
  let style: AppToastStyle
  let variant: AppToastVariant
  let iconMode: AppToastIconMode
  /// Half the toast's height (a capsule) for one line; a fixed radius once the message wraps.
  let cornerRadius: CGFloat
}

@MainActor
private final class AppToastViewModel: ObservableObject {
  @Published private(set) var presentation: AppToastPresentation
  /// Drives the entrance/exit; the view animates every change of it.
  @Published var isShown = false
  @Published var position: AppToastPosition = .bottomCenter

  init(presentation: AppToastPresentation) {
    self.presentation = presentation
  }

  func update(_ presentation: AppToastPresentation, animated: Bool) {
    if animated {
      withAnimation(.spring(response: 0.3, dampingFraction: 0.86)) {
        self.presentation = presentation
      }
    } else {
      var transaction = Transaction()
      transaction.disablesAnimations = true
      withTransaction(transaction) {
        self.presentation = presentation
      }
    }
  }
}

@MainActor
final class AppToastManager {
  static let shared = AppToastManager()

  /// Transparent margin around the toast inside its window, so the glass's own shadow and the
  /// entrance slide are not cut square by the window edge. The window ignores the mouse, so the
  /// margin never takes a click.
  fileprivate static let windowMargin: CGFloat = 24
  /// Gap between the toast and the screen's visible edge.
  private static let edgeGap: CGFloat = 36

  private var panel: NSPanel?
  private var viewModel: AppToastViewModel?
  private var dismissTask: Task<Void, Never>?
  private var orderOutTask: Task<Void, Never>?
  private var activePresentationID = UUID()
  /// Set while a toast's entrance waits for its hidden state to render; a dismiss clears it so
  /// the pending entrance cannot bring a dismissed toast back.
  private var pendingEntranceID: UUID?
  private var activePosition: AppToastPosition = .bottomCenter

  private init() {}

  /// A toast is a Snapzy app window: captures leave it out by window ID (the
  /// scrolling-capture hint was once stitched into the top of a captured page),
  /// and recorders see it only when an "Include Snapzy" pref is on.
  static func makeToastPanel(contentRect: NSRect) -> NSPanel {
    let panel = NSPanel(
      contentRect: contentRect,
      styleMask: [.borderless, .nonactivatingPanel],
      backing: .buffered,
      defer: false
    )
    panel.level = .statusBar
    panel.isOpaque = false
    panel.backgroundColor = .clear
    panel.hasShadow = true
    panel.hidesOnDeactivate = false
    panel.ignoresMouseEvents = true
    CaptureChromeWindowRegistry.configureAppWindow(panel)
    panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
    return panel
  }

  @discardableResult
  func show(
    message: String,
    style: AppToastStyle = .error,
    position: AppToastPosition = .bottomCenter,
    duration: TimeInterval? = 2.5,
    variant: AppToastVariant = .regular,
    iconMode: AppToastIconMode = .symbol
  ) -> AppToastHandle? {
    let handle = AppToastHandle(id: UUID())
    guard present(
      message: message,
      style: style,
      position: position,
      duration: duration,
      variant: variant,
      iconMode: iconMode,
      presentationID: handle.id
    ) else {
      return nil
    }
    return handle
  }

  func update(
    _ handle: AppToastHandle,
    message: String,
    style: AppToastStyle,
    position: AppToastPosition? = nil,
    duration: TimeInterval? = 2.5,
    variant: AppToastVariant? = nil,
    iconMode: AppToastIconMode = .symbol
  ) {
    guard handle.id == activePresentationID else { return }
    let resolvedVariant = variant ?? viewModel?.presentation.variant ?? .regular
    let resolvedPosition = position ?? activePosition
    _ = present(
      message: message,
      style: style,
      position: resolvedPosition,
      duration: duration,
      variant: resolvedVariant,
      iconMode: iconMode,
      presentationID: handle.id
    )
  }

  func dismiss(_ handle: AppToastHandle) {
    guard handle.id == activePresentationID else { return }
    dismissTask?.cancel()
    dismissTask = nil
    dismissIfNeeded(presentationID: handle.id)
  }

  private func present(
    message: String,
    style: AppToastStyle,
    position: AppToastPosition,
    duration: TimeInterval?,
    variant: AppToastVariant,
    iconMode: AppToastIconMode,
    presentationID: UUID
  ) -> Bool {
    let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return false }
    guard let layout = layoutForToast(message: trimmed, position: position, variant: variant) else { return false }

    dismissTask?.cancel()
    dismissTask = nil
    orderOutTask?.cancel()
    orderOutTask = nil
    activePresentationID = presentationID
    activePosition = position

    let presentation = AppToastPresentation(
      message: trimmed,
      style: style,
      variant: variant,
      iconMode: iconMode,
      cornerRadius: layout.cornerRadius
    )
    let viewModel = resolveViewModel(for: presentation)
    let panel = resolvePanel(frame: layout.frame, viewModel: viewModel)

    if panel.isVisible {
      // Already up (or fading out): morph into the new message, and come back if it was leaving.
      pendingEntranceID = nil
      // Animate through the animator proxy, never `setFrame(_:display:animate: true)`:
      // that one runs a nested run loop inside the caller, and when the caller is
      // mid-update of another SwiftUI window (deleting from the History panel while
      // a toast is up) the nested display cycles send that window's hosting view
      // into an update-constraints loop that AppKit aborts with an exception.
      NSAnimationContext.runAnimationGroup { context in
        context.duration = 0.2
        context.allowsImplicitAnimation = true
        panel.animator().setFrame(layout.frame, display: true)
      }
      viewModel.position = position
      viewModel.update(presentation, animated: true)
      viewModel.isShown = true
    } else {
      // The panel is reused across toasts; pick up "Include Snapzy" pref changes.
      CaptureChromeWindowRegistry.configureAppWindow(panel)
      panel.setFrame(layout.frame, display: false)
      viewModel.position = position
      viewModel.update(presentation, animated: false)
      viewModel.isShown = false
      panel.orderFrontRegardless()
      // Let the hidden state render once, so the entrance animates from it.
      pendingEntranceID = presentationID
      DispatchQueue.main.async { [weak self, weak viewModel] in
        guard let self, self.pendingEntranceID == presentationID else { return }
        self.pendingEntranceID = nil
        viewModel?.isShown = true
      }
    }

    guard let duration else { return true }

    dismissTask = Task { [weak self] in
      let delay = max(0.8, duration)
      try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
      guard !Task.isCancelled else { return }
      self?.dismissIfNeeded(presentationID: presentationID)
    }
    return true
  }

  private func resolveViewModel(for presentation: AppToastPresentation) -> AppToastViewModel {
    if let viewModel {
      return viewModel
    }

    let newViewModel = AppToastViewModel(presentation: presentation)
    viewModel = newViewModel
    return newViewModel
  }

  private func resolvePanel(frame: CGRect, viewModel: AppToastViewModel) -> NSPanel {
    if let panel { return panel }
    let newPanel = Self.makeToastPanel(contentRect: frame)
    // Depth comes from the glass (or the fallback's own shadow); a window shadow would box it.
    newPanel.hasShadow = false
    newPanel.animationBehavior = .none
    let hostingView = NSHostingView(rootView: AppToastView(viewModel: viewModel))
    // The manager sizes the window from its own text measurement; SwiftUI must not resize it.
    hostingView.sizingOptions = []
    newPanel.contentView = hostingView
    panel = newPanel
    return newPanel
  }

  private func dismissIfNeeded(presentationID: UUID) {
    guard presentationID == activePresentationID else { return }
    guard let panel, panel.isVisible, let viewModel else { return }

    pendingEntranceID = nil
    viewModel.isShown = false
    orderOutTask?.cancel()
    orderOutTask = Task { [weak self, weak panel] in
      try? await Task.sleep(nanoseconds: UInt64(AppToastView.exitDuration * 1_000_000_000) + 40_000_000)
      // A toast presented during the exit reuses this panel and must stay up.
      guard !Task.isCancelled, presentationID == self?.activePresentationID,
            self?.viewModel?.isShown == false else { return }
      panel?.orderOut(nil)
    }
  }

  private func layoutForToast(
    message: String,
    position: AppToastPosition,
    variant: AppToastVariant
  ) -> (frame: CGRect, cornerRadius: CGFloat)? {
    guard let screen = targetScreen() else { return nil }
    let visibleFrame = screen.visibleFrame
    let maxWidth = min(560, visibleFrame.width - 32)
    let measured = measuredToastSize(for: message, maxWidth: maxWidth, variant: variant)
    let size = measured.size

    let x = visibleFrame.midX - size.width / 2
    let y: CGFloat
    switch position {
    case .topCenter:
      y = visibleFrame.maxY - size.height - Self.edgeGap
    case .bottomCenter:
      y = visibleFrame.minY + Self.edgeGap
    }

    let toastRect = CGRect(x: x, y: y, width: size.width, height: size.height)
    let margin = Self.windowMargin
    let cornerRadius = measured.isWrapped ? variant.wrappedCornerRadius : size.height / 2
    return (toastRect.insetBy(dx: -margin, dy: -margin), cornerRadius)
  }

  private func measuredToastSize(
    for message: String,
    maxWidth: CGFloat,
    variant: AppToastVariant
  ) -> (size: CGSize, isWrapped: Bool) {
    let font = NSFont.systemFont(ofSize: variant.textFontSize, weight: variant.measurementWeight)
    let horizontalChrome = (variant.horizontalPadding * 2) + variant.iconSize + variant.contentSpacing
    let maxTextWidth = max(120, maxWidth - horizontalChrome)
    let attributed = NSAttributedString(string: message, attributes: [.font: font])
    let textBounds = attributed.boundingRect(
      with: NSSize(width: maxTextWidth, height: CGFloat.greatestFiniteMagnitude),
      options: [.usesLineFragmentOrigin, .usesFontLeading]
    )
    let lineHeight = ceil(font.ascender - font.descender + font.leading)
    let maxTextHeight = lineHeight * CGFloat(variant.lineLimit)
    let textHeight = min(ceil(textBounds.height), maxTextHeight)
    let isWrapped = textBounds.height > lineHeight * 1.5

    let width = min(maxWidth, max(variant.minWidth, ceil(textBounds.width + 2) + horizontalChrome))
    let height = max(variant.minHeight, textHeight + (variant.verticalPadding * 2))
    return (CGSize(width: width, height: height), isWrapped)
  }

  private func targetScreen() -> NSScreen? {
    let mouseLocation = NSEvent.mouseLocation
    if let hovered = NSScreen.screens.first(where: { $0.frame.contains(mouseLocation) }) {
      return hovered
    }
    return NSScreen.main ?? NSScreen.screens.first
  }
}

// MARK: - View

private struct AppToastView: View {
  static let exitDuration: TimeInterval = 0.18

  @ObservedObject var viewModel: AppToastViewModel
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    let presentation = viewModel.presentation
    let variant = presentation.variant
    let shape = RoundedRectangle(cornerRadius: presentation.cornerRadius, style: .continuous)

    HStack(alignment: .center, spacing: variant.contentSpacing) {
      AppToastIconView(presentation: presentation)

      Text(presentation.message)
        .font(.system(size: variant.textFontSize, weight: variant.textWeight))
        .foregroundStyle(.primary)
        .lineLimit(variant.lineLimit)
        .multilineTextAlignment(.leading)
    }
    .padding(.horizontal, variant.horizontalPadding)
    .padding(.vertical, variant.verticalPadding)
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .modifier(AppToastSurface(shape: shape))
    .padding(AppToastManager.windowMargin)
    .opacity(viewModel.isShown ? 1 : 0)
    .scaleEffect(viewModel.isShown || reduceMotion ? 1 : 0.96, anchor: anchor)
    .offset(y: viewModel.isShown || reduceMotion ? 0 : hiddenOffset)
    .animation(
      viewModel.isShown
        ? .spring(response: 0.36, dampingFraction: 0.82)
        : .easeIn(duration: Self.exitDuration),
      value: viewModel.isShown
    )
    .accessibilityElement(children: .combine)
  }

  /// The toast slides in from the screen edge it is anchored to.
  private var hiddenOffset: CGFloat {
    viewModel.position == .bottomCenter ? 10 : -10
  }

  private var anchor: UnitPoint {
    viewModel.position == .bottomCenter ? .bottom : .top
  }
}

/// Liquid Glass on macOS 26+ (when the Liquid Glass preference is on), behind-window vibrancy
/// on macOS 13–15, and a solid plate under Reduce Transparency.
private struct AppToastSurface: ViewModifier {
  let shape: RoundedRectangle

  @Environment(\.liquidGlassRenderMode) private var renderMode
  @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
  @AppStorage(PreferencesKeys.useLiquidGlass) private var isLiquidGlassEnabled = true

  private var usesNativeGlass: Bool {
    LiquidGlassCapabilities.usesNativeGlass(for: renderMode, userEnabled: isLiquidGlassEnabled)
  }

  @ViewBuilder
  func body(content: Content) -> some View {
    if reduceTransparency {
      content.background {
        shape
          .fill(Color(nsColor: .windowBackgroundColor))
          .overlay(shape.strokeBorder(Color.primary.opacity(0.14), lineWidth: 0.5))
          .shadow(color: .black.opacity(0.2), radius: 10, y: 4)
      }
    } else if #available(macOS 26.0, *), usesNativeGlass {
      content.glassEffect(.regular, in: shape)
    } else {
      content.background {
        ZStack {
          // Only the shadow of this fill shows: the vibrancy view above covers the rest.
          shape
            .fill(Color.black.opacity(0.25))
            .shadow(color: .black.opacity(0.2), radius: 10, y: 4)
          LiquidGlassVibrancyBackdrop(material: .popover, blending: .behindWindow)
            .clipShape(shape)
          shape.strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.5)
        }
      }
    }
  }
}

private struct AppToastIconView: View {
  let presentation: AppToastPresentation

  var body: some View {
    let size = presentation.variant.iconSize

    ZStack {
      switch presentation.iconMode {
      case .symbol:
        symbol
          .font(.system(size: size, weight: .semibold))
          .transition(.scale(scale: 0.7).combined(with: .opacity))
      case .spinner:
        ProgressView()
          .progressViewStyle(.circular)
          .controlSize(.small)
          .scaleEffect(size / 16)
          .transition(.scale(scale: 0.7).combined(with: .opacity))
      }
    }
    .frame(width: size, height: size)
  }

  @ViewBuilder
  private var symbol: some View {
    let image = Image(systemName: presentation.style.iconName)
      .symbolRenderingMode(.palette)
      .foregroundStyle(.white, presentation.style.tint)
    if #available(macOS 14.0, *) {
      image.contentTransition(.symbolEffect(.replace))
    } else {
      image
    }
  }
}
