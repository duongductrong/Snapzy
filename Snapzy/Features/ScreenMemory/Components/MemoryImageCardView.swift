//
//  MemoryImageCardView.swift
//  Snapzy
//
//  Borderless floating Image Memory Card with continuous Radius.card corners,
//  internal zoom/pan mode, NSDraggingSource PNG drag-out chip, and hover Liquid
//  Glass action bar (Copy, Extract Text, Open in Annotate, Zoom Toggle).
//

import AppKit
import SwiftUI

struct MemoryImageCardView: View {
  let card: MemoryCard
  let image: NSImage?
  let imageFileURL: URL?
  let isHovered: Bool
  let isShakeArmed: Bool
  let onUpdateImageContent: (MemoryImageContent) -> Void
  let onClose: () -> Void
  let onChangeOpacity: (Double) -> Void
  let onToggleLock: () -> Void
  let onDock: (MemoryCardEdge) -> Void
  let onOpenInNotes: () -> Void
  let onCopyImage: () -> Void
  let onExtractText: () -> Void
  let onOpenInAnnotate: () -> Void
  let onShare: () -> Void
  let onDeletePermanently: () -> Void

  @State private var dragStartOffset: CGSize = .zero
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  private var content: MemoryImageContent {
    if case .image(let img) = card.payload { return img }
    return MemoryImageContent(imageFileName: "", pixelWidth: 1, pixelHeight: 1, scaleFactor: 1)
  }

  private var showHoverControls: Bool {
    isHovered && !card.isLocked
  }

  var body: some View {
    let shape = Radius.rect(Radius.card)

    ZStack {
      // Image canvas (supports internal 1x...8x zoom & pan when isImageZoomMode is active)
      GeometryReader { geo in
        Group {
          if let image {
            Image(nsImage: image)
              .resizable()
              .aspectRatio(contentMode: .fill)
              .frame(width: geo.size.width, height: geo.size.height)
              .scaleEffect(content.isImageZoomMode ? content.imageZoomScale : 1.0)
              .offset(content.isImageZoomMode ? content.imagePanOffset : .zero)
          } else {
            Rectangle()
              .fill(Color.black.opacity(0.65))
              .overlay(
                Image(systemName: "photo")
                  .font(.system(size: 26, weight: .light))
                  .foregroundStyle(Color.white.opacity(0.4))
              )
          }
        }
        .clipped()
        .contentShape(Rectangle())
        .gesture(
          DragGesture(minimumDistance: 2)
            .onChanged { value in
              guard content.isImageZoomMode, !card.isLocked else { return }
              var updated = content
              let maxPanX = max(0, (geo.size.width * (updated.imageZoomScale - 1)) * 0.5)
              let maxPanY = max(0, (geo.size.height * (updated.imageZoomScale - 1)) * 0.5)
              updated.imagePanOffset = CGSize(
                width: min(max(dragStartOffset.width + value.translation.width, -maxPanX), maxPanX),
                height: min(max(dragStartOffset.height + value.translation.height, -maxPanY), maxPanY)
              )
              onUpdateImageContent(updated)
            }
            .onEnded { _ in
              dragStartOffset = content.imagePanOffset
            }
        )
        .onTapGesture(count: 2) {
          guard !card.isLocked else { return }
          var updated = content
          if updated.isImageZoomMode {
            updated.isImageZoomMode = false
            updated.imageZoomScale = 1.0
            updated.imagePanOffset = .zero
            dragStartOffset = .zero
          } else {
            updated.isImageZoomMode = true
            updated.imageZoomScale = 2.0
            updated.imagePanOffset = .zero
            dragStartOffset = .zero
          }
          onUpdateImageContent(updated)
        }
      }

      // Top chrome bar
      VStack {
        MemoryCardChromeBarView(
          card: card,
          isHovered: isHovered,
          isTranslating: false,
          onClose: onClose,
          onSelectPalette: { _ in },
          onChangeOpacity: onChangeOpacity,
          onToggleLock: onToggleLock,
          onDock: onDock,
          onOpenInNotes: onOpenInNotes,
          onCopyPrimary: onCopyImage,
          onCopyMarkdown: nil,
          onTranslate: nil,
          onAddChecklist: nil,
          onAddDivider: nil,
          onShare: onShare,
          onDeletePermanently: onDeletePermanently
        )

        Spacer(minLength: 0)

        // Bottom Liquid Glass hover bar (always mounted, glass visibility via isVisible)
        HStack(spacing: 6) {
          if let imageFileURL, let image {
            MemoryImageDragOutChip(fileURL: imageFileURL, previewImage: image, isVisible: showHoverControls)
              .frame(width: 60, height: 26)
              .allowsHitTesting(showHoverControls)
          }

          HStack(spacing: 4) {
            MemoryImageBarIconButton(
              systemName: "doc.on.doc",
              tooltip: L10n.ScreenMemory.actionCopyImage,
              isVisible: showHoverControls,
              action: onCopyImage
            )

            MemoryImageBarIconButton(
              systemName: "text.viewfinder",
              tooltip: L10n.ScreenMemory.actionExtractText,
              isVisible: showHoverControls,
              action: onExtractText
            )

            MemoryImageBarIconButton(
              systemName: "pencil.tip.crop.circle",
              tooltip: L10n.ScreenMemory.actionAnnotate,
              isVisible: showHoverControls,
              action: onOpenInAnnotate
            )

            MemoryImageBarIconButton(
              systemName: content.isImageZoomMode ? "minus.magnifyingglass" : "plus.magnifyingglass",
              tooltip: content.isImageZoomMode ? L10n.ScreenMemory.actionResetZoom : L10n.ScreenMemory.actionZoomMode,
              isVisible: showHoverControls,
              isActive: content.isImageZoomMode,
              action: {
                var updated = content
                if updated.isImageZoomMode {
                  updated.isImageZoomMode = false
                  updated.imageZoomScale = 1.0
                  updated.imagePanOffset = .zero
                  dragStartOffset = .zero
                } else {
                  updated.isImageZoomMode = true
                  updated.imageZoomScale = max(updated.imageZoomScale, 2.0)
                }
                onUpdateImageContent(updated)
              }
            )
          }
          .padding(.horizontal, 6)
          .padding(.vertical, 3)
          .liquidGlassSurface(
            shape: Capsule(style: .continuous),
            isVisible: showHoverControls,
            substrate: LiquidGlassTokens.baseDarkness,
            tint: 0.08,
            layer: .backdrop,
            isInteractive: true,
            nativeGlassTint: Color.black.opacity(0.46)
          )
          .contentShape(Capsule(style: .continuous))
          .allowsHitTesting(showHoverControls)
          .scaleEffect(showHoverControls ? 1.0 : 0.90)
        }
        .padding(.horizontal, 10)
        .padding(.bottom, 10)
        .animation(reduceMotion ? .easeOut(duration: 0.14) : LiquidGlassTokens.hoverSpring, value: showHoverControls)
      }
    }
    .clipShape(shape)
    .overlay(
      shape
        .strokeBorder(
          isShakeArmed ? Color.red.opacity(0.90) : Color.white.opacity(0.14),
          lineWidth: isShakeArmed ? 2.2 : 0.75
        )
    )
    .onAppear {
      dragStartOffset = content.imagePanOffset
    }
  }
}

private struct MemoryImageBarIconButton: View {
  let systemName: String
  let tooltip: String
  let isVisible: Bool
  var isActive: Bool = false
  let action: () -> Void

  @State private var isHovered = false

  var body: some View {
    Button(action: action) {
      Image(systemName: systemName)
        .font(.system(size: 11.5, weight: .semibold))
        .foregroundStyle(isActive ? Color.accentColor : LiquidGlassTokens.inkOverlay)
        .opacity(isVisible ? 1 : 0)
        .frame(width: 24, height: 22)
        .background(
          Circle()
            .fill(isHovered ? Color.white.opacity(0.16) : .clear)
        )
        .contentShape(Circle())
    }
    .buttonStyle(.plain)
    .onHover { hovering in
      isHovered = hovering
    }
    .help(tooltip)
    .accessibilityLabel(tooltip)
  }
}

// MARK: - AppKit NSDraggingSource Drag-Out Chip

private struct MemoryImageDragOutChip: NSViewRepresentable {
  let fileURL: URL
  let previewImage: NSImage
  let isVisible: Bool

  func makeNSView(context: Context) -> MemoryImageDragOutNSView {
    MemoryImageDragOutNSView(fileURL: fileURL, previewImage: previewImage)
  }

  func updateNSView(_ nsView: MemoryImageDragOutNSView, context: Context) {
    nsView.fileURL = fileURL
    nsView.previewImage = previewImage
    nsView.setChipVisible(isVisible)
  }
}

@MainActor
final class MemoryImageDragOutNSView: NSView, NSDraggingSource {
  var fileURL: URL
  var previewImage: NSImage

  private let pillLayer = CALayer()
  private let labelField = NSTextField(labelWithString: L10n.ScreenMemory.dragHint)
  private var mouseDownOrigin: NSPoint?

  init(fileURL: URL, previewImage: NSImage) {
    self.fileURL = fileURL
    self.previewImage = previewImage
    super.init(frame: .zero)

    wantsLayer = true
    pillLayer.backgroundColor = NSColor.black.withAlphaComponent(0.55).cgColor
    pillLayer.borderColor = NSColor.white.withAlphaComponent(0.22).cgColor
    pillLayer.borderWidth = 0.75
    layer?.addSublayer(pillLayer)

    labelField.font = NSFont.systemFont(ofSize: 10.5, weight: .semibold)
    labelField.textColor = .white
    labelField.alignment = .center
    addSubview(labelField)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  // Explicit and nonisolated: see #668.
  deinit {}

  override func layout() {
    super.layout()
    pillLayer.frame = bounds
    pillLayer.cornerRadius = bounds.height * 0.5
    let textHeight = labelField.intrinsicContentSize.height
    labelField.frame = NSRect(
      x: 4,
      y: round((bounds.height - textHeight) * 0.5),
      width: max(0, bounds.width - 8),
      height: textHeight
    )
  }

  func setChipVisible(_ visible: Bool) {
    isHidden = !visible
  }

  override func mouseDown(with event: NSEvent) {
    mouseDownOrigin = convert(event.locationInWindow, from: nil)
  }

  override func mouseDragged(with event: NSEvent) {
    guard let origin = mouseDownOrigin else { return }
    let current = convert(event.locationInWindow, from: nil)
    guard hypot(current.x - origin.x, current.y - origin.y) >= 4 else { return }
    mouseDownOrigin = nil

    let item = NSDraggingItem(pasteboardWriter: fileURL as NSURL)
    let thumbSize = NSSize(width: 84, height: 64)
    item.setDraggingFrame(NSRect(origin: NSPoint(x: current.x - 42, y: current.y - 32), size: thumbSize), contents: previewImage)
    beginDraggingSession(with: [item], event: event, source: self)
  }

  func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
    context == .outsideApplication ? .copy : [.copy, .move]
  }
}
