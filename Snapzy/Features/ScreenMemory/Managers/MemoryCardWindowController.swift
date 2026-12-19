//
//  MemoryCardWindowController.swift
//  Snapzy
//
//  Minimal borderless always-on-top NSPanel controller for a floating editable
//  OCR text card: move by header, resize from edges, copy, translate, close.
//

import AppKit
import Combine
import Foundation
import SwiftUI

@MainActor
private final class MemoryCardViewModel: ObservableObject {
  @Published var card: MemoryCard
  @Published var isHovered = false
  @Published var isTranslating = false

  init(card: MemoryCard) {
    self.card = card
  }
}

@MainActor
final class MemoryCardWindowController {
  let cardID: UUID

  private let panel: MemoryCardPanel
  private let viewModel: MemoryCardViewModel
  private let onClose: (UUID) -> Void
  private var translationTask: Task<Void, Never>?
  private weak var dragSurface: NSView?
  private var isDragging = false
  private var dragStartMouse = NSPoint.zero
  private var dragStartOrigin = NSPoint.zero

  private let mouseLocation: () -> NSPoint
  private let displayGeometries: () -> [MemoryDisplayGeometry]

  /// Read-only access for window coordination and interaction verification.
  var window: NSWindow {
    panel
  }

  var card: MemoryCard {
    viewModel.card
  }

  init(
    card: MemoryCard,
    mouseLocation: (() -> NSPoint)? = nil,
    displayGeometries: (() -> [MemoryDisplayGeometry])? = nil,
    onClose: @escaping (UUID) -> Void
  ) {
    cardID = card.id
    viewModel = MemoryCardViewModel(card: card)
    self.onClose = onClose
    self.mouseLocation = mouseLocation ?? { NSEvent.mouseLocation }
    self.displayGeometries = displayGeometries ?? {
      MemoryCaptureOverlayController.currentDisplayGeometries()
    }
    panel = MemoryCardPanel(contentRect: card.frame)

    let root = MemoryCardWindowRootView(
      viewModel: viewModel,
      onTextChange: { [weak self] text in
        self?.viewModel.card.document.text = text
      },
      onApplyTranslation: { [weak self] translated in
        guard let self else { return }
        viewModel.card.document.text = translated
        viewModel.card.document.translatedPreview = nil
      },
      onDismissTranslation: { [weak self] in
        self?.viewModel.card.document.translatedPreview = nil
      },
      onClose: { [weak self] in
        guard let self else { return }
        self.onClose(cardID)
      },
      onSelectPalette: { [weak self] palette in
        self?.viewModel.card.palette = palette
      },
      onChangeOpacity: { [weak self] opacity in
        guard let self else { return }
        viewModel.card.opacity = opacity
        panel.alphaValue = CGFloat(viewModel.card.opacity)
      },
      onCopy: { [weak self] in
        self?.copyCurrentText()
      },
      onTranslate: { [weak self] in
        self?.translateCurrentText()
      },
      onDragBegan: { [weak self] surface in self?.beginDrag(on: surface) },
      onDragChanged: { [weak self] in self?.continueDrag() },
      onDragEnded: { [weak self] in self?.endDrag() }
    )

    let host = MemoryCardHostingView(rootView: root)
    host.onHoverChanged = { [weak self] hovered in
      self?.viewModel.isHovered = hovered
    }

    panel.contentView = host
    panel.alphaValue = CGFloat(card.opacity)
    panel.onFrameChanged = { [weak self] frame in
      guard let self, !isDragging else { return }
      var updatedCard = viewModel.card
      updatedCard.frame = frame
      let center = NSPoint(x: frame.midX, y: frame.midY)
      if let match = self.displayGeometries().first(where: { $0.frame.contains(center) }) {
        updatedCard.displayID = match.displayID
      }
      if updatedCard.frame != viewModel.card.frame || updatedCard.displayID != viewModel.card.displayID {
        viewModel.card = updatedCard
      }
    }
    panel.minSize = NSSize(width: MemoryCard.minSize.width, height: MemoryCard.minSize.height)
    CaptureChromeWindowRegistry.configureAppWindow(panel)
  }

  /// Explicit and nonisolated: see #668.
  nonisolated deinit {}

  func show() {
    panel.orderFrontRegardless()
  }

  func setHidden(_ hidden: Bool) {
    if hidden {
      panel.orderOut(nil)
    } else {
      panel.orderFrontRegardless()
    }
  }

  func applyOCRResult(text: String, isLoading: Bool) {
    viewModel.card.document.text = text
    viewModel.card.document.isOCRLoading = isLoading
  }

  func clampToDisplays(_ displays: [MemoryDisplayGeometry]) {
    let current = panel.frame
    let target = displays.first(where: { $0.displayID == viewModel.card.displayID })
      ?? displays.first(where: { $0.frame.intersects(current) })
      ?? displays.first
    guard let target else { return }
    let clamped = MemoryDisplayGeometry.clampFrame(current, inside: target.visibleFrame)
    if clamped != current {
      panel.setFrame(clamped, display: true)
      viewModel.card.frame = clamped
    }
    viewModel.card.displayID = target.displayID
  }

  func close() {
    translationTask?.cancel()
    translationTask = nil
    CaptureChromeWindowRegistry.shared.unregister(panel)
    panel.orderOut(nil)
    panel.close()
  }

  // MARK: - Header Dragging

  private func beginDrag(on surface: NSView) {
    dragSurface = surface
    isDragging = true
    dragStartMouse = mouseLocation()
    dragStartOrigin = panel.frame.origin
  }

  private func continueDrag() {
    guard isDragging else { return }
    let current = mouseLocation()
    let origin = NSPoint(
      x: dragStartOrigin.x + (current.x - dragStartMouse.x),
      y: dragStartOrigin.y + (current.y - dragStartMouse.y)
    )
    panel.setFrameOrigin(origin)
  }

  private func endDrag() {
    guard isDragging else { return }
    defer { isDragging = false }
    let displays = displayGeometries()
    let frame = panel.frame
    let center = NSPoint(x: frame.midX, y: frame.midY)
    let target = displays.first(where: { $0.frame.contains(center) })
      ?? displays.min { lhs, rhs in
        func distance(to display: MemoryDisplayGeometry) -> CGFloat {
          let x = min(max(center.x, display.visibleFrame.minX), display.visibleFrame.maxX)
          let y = min(max(center.y, display.visibleFrame.minY), display.visibleFrame.maxY)
          let dx = center.x - x
          let dy = center.y - y
          return dx * dx + dy * dy
        }
        return distance(to: lhs) < distance(to: rhs)
      }

    // Use the actual native drag surface, not header geometry inferred from
    // flipped hosting coordinates. Cards may straddle a seam as long as their
    // handle remains reachable; seeing only a close button is not enough.
    let handleFrame = dragSurface.map { panel.convertToScreen($0.convert($0.bounds, to: nil)) }
    dragSurface = nil
    let hasReachableHeader = handleFrame.map { handle in
      displays.contains { display in
        let visible = handle.intersection(display.visibleFrame)
        return !visible.isNull
          && visible.width >= min(handle.width, 44)
          && visible.height >= min(handle.height, 24)
      }
    } ?? false
    if !hasReachableHeader, let target {
      panel.setFrame(MemoryDisplayGeometry.clampFrame(frame, inside: target.visibleFrame), display: true)
    }
    var updatedCard = viewModel.card
    updatedCard.frame = panel.frame
    if let target { updatedCard.displayID = target.displayID }
    viewModel.card = updatedCard
  }

  // MARK: - Actions

  private func copyCurrentText() {
    let text = viewModel.card.document.text
    let pasteboard = NSPasteboard.general
    pasteboard.clearContents()
    pasteboard.setString(text, forType: .string)
    AppToastManager.shared.show(message: L10n.ScreenMemory.toastCopied, style: .info)
  }

  private func translateCurrentText() {
    let sourceText = viewModel.card.document.text.trimmingCharacters(in: .whitespacesAndNewlines)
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
        viewModel.card.document.translatedPreview = translatedText
      } catch is CancellationError {
        return
      } catch {
        AppToastManager.shared.show(message: error.localizedDescription, style: .warning)
      }
    }
  }
}

private struct MemoryCardWindowRootView: View {
  @ObservedObject var viewModel: MemoryCardViewModel
  let onTextChange: (String) -> Void
  let onApplyTranslation: (String) -> Void
  let onDismissTranslation: () -> Void
  let onClose: () -> Void
  let onSelectPalette: (MemoryCardPalette) -> Void
  let onChangeOpacity: (Double) -> Void
  let onCopy: () -> Void
  let onTranslate: () -> Void
  let onDragBegan: (NSView) -> Void
  let onDragChanged: () -> Void
  let onDragEnded: () -> Void

  var body: some View {
    MemoryTextCardView(
      card: viewModel.card,
      isHovered: viewModel.isHovered,
      isTranslating: viewModel.isTranslating,
      onTextChange: onTextChange,
      onApplyTranslation: onApplyTranslation,
      onDismissTranslation: onDismissTranslation,
      onClose: onClose,
      onSelectPalette: onSelectPalette,
      onChangeOpacity: onChangeOpacity,
      onCopy: onCopy,
      onTranslate: onTranslate,
      onDragBegan: onDragBegan,
      onDragChanged: onDragChanged,
      onDragEnded: onDragEnded
    )
    .ignoresSafeArea()
  }
}

@MainActor
private final class MemoryCardPanel: NSPanel {
  var onFrameChanged: ((CGRect) -> Void)?

  init(contentRect: CGRect) {
    super.init(
      contentRect: contentRect,
      styleMask: [.borderless, .resizable, .nonactivatingPanel],
      backing: .buffered,
      defer: false
    )
    isFloatingPanel = true
    level = .floating
    backgroundColor = .clear
    isOpaque = false
    hasShadow = true
    hidesOnDeactivate = false
    isMovable = true
    isMovableByWindowBackground = false
    collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
    NotificationCenter.default.addObserver(
      self,
      selector: #selector(handleFrameChanged),
      name: NSWindow.didResizeNotification,
      object: self
    )
    NotificationCenter.default.addObserver(
      self,
      selector: #selector(handleFrameChanged),
      name: NSWindow.didMoveNotification,
      object: self
    )
  }

  deinit {
    NotificationCenter.default.removeObserver(self)
  }

  override var canBecomeKey: Bool {
    true
  }

  override var canBecomeMain: Bool {
    false
  }

  @objc private func handleFrameChanged() {
    onFrameChanged?(frame)
  }
}

@MainActor
private final class MemoryCardHostingView<Content: View>: NSHostingView<Content> {
  var onHoverChanged: ((Bool) -> Void)?

  private var trackingArea: NSTrackingArea?

  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    if let trackingArea {
      removeTrackingArea(trackingArea)
    }
    let area = NSTrackingArea(
      rect: bounds,
      options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
      owner: self,
      userInfo: nil
    )
    addTrackingArea(area)
    trackingArea = area
  }

  override func mouseEntered(with event: NSEvent) {
    super.mouseEntered(with: event)
    onHoverChanged?(true)
  }

  override func mouseExited(with event: NSEvent) {
    super.mouseExited(with: event)
    onHoverChanged?(false)
  }
}
