//
//  MemoryTextCardView.swift
//  Snapzy
//
//  Structured editable Text Memory Card view and shared `MemoryTextCardEditorView`
//  reused verbatim by Snapzy Notes. Supports live checklists, numbered lists,
//  wavy dividers, pure-Swift inline calculator pills, OCR reading sweep, and
//  1-click Snapzy Translation.
//

import AppKit
import SwiftUI

struct MemoryTextCardView: View {
  let card: MemoryCard
  let isHovered: Bool
  let isShakeArmed: Bool
  let isTranslating: Bool
  let onDocumentChange: (MemoryTextDocument) -> Void
  let onScrollOverflowChanged: (Bool) -> Void
  let onClose: () -> Void
  let onSelectPalette: (MemoryCardPalette) -> Void
  let onChangeOpacity: (Double) -> Void
  let onToggleLock: () -> Void
  let onOpenInNotes: () -> Void
  let onCopyPlainText: () -> Void
  let onCopyMarkdown: () -> Void
  let onTranslate: () -> Void
  let onShare: () -> Void
  let onDeletePermanently: () -> Void

  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  private var document: MemoryTextDocument {
    if case .text(let doc) = card.payload { return doc }
    return .empty
  }

  var body: some View {
    let shape = Radius.rect(Radius.card)

    VStack(spacing: 0) {
      // Dedicated top header & drag handle strip (never overlapped by NSTextView).
      MemoryCardChromeBarView(
        card: card,
        isHovered: isHovered,
        isTranslating: isTranslating,
        onClose: onClose,
        onSelectPalette: onSelectPalette,
        onChangeOpacity: onChangeOpacity,
        onToggleLock: onToggleLock,
        onOpenInNotes: onOpenInNotes,
        onCopyPrimary: onCopyPlainText,
        onCopyMarkdown: onCopyMarkdown,
        onTranslate: onTranslate,
        onAddChecklist: {
          var next = document
          next.blocks.append(MemoryTextBlock(kind: .checklist(isChecked: false), text: ""))
          onDocumentChange(next)
        },
        onAddDivider: {
          var next = document
          next.blocks.append(MemoryTextBlock(kind: .divider, text: ""))
          next.blocks.append(MemoryTextBlock(kind: .paragraph, text: ""))
          onDocumentChange(next)
        },
        onShare: onShare,
        onDeletePermanently: onDeletePermanently
      )
      .frame(height: 36)
      .contentShape(Rectangle())

      // Main structured editor body
      MemoryTextCardEditorView(
        document: document,
        palette: card.palette,
        isLocked: card.isLocked,
        topContentPadding: 8,
        onDocumentChange: onDocumentChange,
        onScrollOverflowChanged: onScrollOverflowChanged
      )
    }
    .background {
      if card.palette.isSolidSurface {
        shape.fill(card.palette.backgroundColor)
      }
    }
    // Wrap content directly with liquidGlassSurface (macOS 26 .glassEffect wraps content cleanly).
    .liquidGlassSurface(
      shape: shape,
      isVisible: !card.palette.isSolidSurface,
      substrate: LiquidGlassTokens.baseDarkness,
      tint: 0.06,
      layer: .backdrop,
      withRimLighting: true
    )
    .clipShape(shape)
    .overlay(
      shape
        .strokeBorder(
          isShakeArmed
            ? Color.red.opacity(0.88)
            : (card.palette.isSolidSurface ? card.palette.hairlineColor : Color.clear),
          lineWidth: isShakeArmed ? 2.0 : 0.75
        )
    )
    .animation(reduceMotion ? .easeOut(duration: 0.14) : LiquidGlassTokens.hoverSpring, value: isShakeArmed)
  }
}

// MARK: - Shared Structured Block Editor (Floating Text Card + Snapzy Notes)

struct MemoryTextCardEditorView: View {
  let document: MemoryTextDocument
  let palette: MemoryCardPalette
  var isLocked: Bool = false
  var topContentPadding: CGFloat = 14
  var useAdaptiveNotesInk: Bool = false
  let onDocumentChange: (MemoryTextDocument) -> Void
  var onScrollOverflowChanged: ((Bool) -> Void)? = nil

  @State private var showingTranslatedPreview = true
  @AppStorage(PreferencesKeys.screenMemoryInlineCalculatorEnabled) private var inlineCalculatorEnabled = true
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  private var primaryInk: Color {
    useAdaptiveNotesInk ? LiquidGlassTokens.inkPrimary : palette.inkColor
  }

  private var mutedInk: Color {
    useAdaptiveNotesInk ? LiquidGlassTokens.inkBody : palette.mutedInkColor
  }

  private var hairlineInk: Color {
    useAdaptiveNotesInk ? LiquidGlassTokens.inkFaint : palette.hairlineColor
  }

  private var editorStyle: MemoryNoteEditorStyle {
    let isDarkSurface = useAdaptiveNotesInk || !palette.isSolidSurface
    if isDarkSurface {
      return MemoryNoteEditorStyle(
        primaryInk: NSColor.white.withAlphaComponent(0.92),
        mutedInk: NSColor.white.withAlphaComponent(0.56),
        hairlineInk: NSColor.white.withAlphaComponent(0.20),
        accentInk: .controlAccentColor,
        isDarkSurface: true
      )
    }
    return MemoryNoteEditorStyle(
      primaryInk: NSColor.black.withAlphaComponent(0.88),
      mutedInk: NSColor.black.withAlphaComponent(0.46),
      hairlineInk: NSColor.black.withAlphaComponent(palette == .paper ? 0.14 : 0.18),
      accentInk: .controlAccentColor,
      isDarkSurface: false
    )
  }

  var body: some View {
    VStack(spacing: 0) {
      if let translated = document.translatedPreview, !translated.isEmpty {
        translationBanner(translated: translated)
          .padding(.top, topContentPadding)
          .padding(.horizontal, 16)
          .padding(.bottom, 6)
      }

      if let translated = document.translatedPreview,
         !translated.isEmpty,
         showingTranslatedPreview,
         !document.isOCRLoading {
        GeometryReader { outerGeo in
          ScrollView(.vertical, showsIndicators: false) {
            Text(translated)
              .font(.system(size: 13.5, weight: .regular))
              .foregroundStyle(primaryInk)
              .textSelection(.enabled)
              .frame(maxWidth: .infinity, alignment: .leading)
              .padding(.horizontal, 18)
              .padding(.top, 8)
              .padding(.bottom, 18)
              .background(
                GeometryReader { contentGeo in
                  Color.clear
                    .onAppear {
                      onScrollOverflowChanged?(contentGeo.size.height > outerGeo.size.height + 6)
                    }
                    .onChange(of: contentGeo.size.height) { newHeight in
                      onScrollOverflowChanged?(newHeight > outerGeo.size.height + 6)
                    }
                    .onChange(of: outerGeo.size.height) { newOuter in
                      onScrollOverflowChanged?(contentGeo.size.height > newOuter + 6)
                    }
                }
              )
          }
        }
      } else {
        // Keep the native NSTextView mounted across OCR loading so text crossfades in
        // smoothly without tearing down or rebuilding AppKit scroll/text views.
        ZStack(alignment: .topLeading) {
          MemoryNativeNoteEditor(
            document: document,
            style: editorStyle,
            isLocked: isLocked || document.isOCRLoading,
            inlineCalculatorEnabled: inlineCalculatorEnabled,
            topContentPadding: document.translatedPreview == nil ? topContentPadding : 8,
            reduceMotion: reduceMotion,
            onDocumentChange: onDocumentChange,
            onScrollOverflowChanged: onScrollOverflowChanged
          )
          .frame(maxWidth: .infinity, maxHeight: .infinity)
          .opacity(document.isOCRLoading ? 0 : 1)
          .allowsHitTesting(!document.isOCRLoading)

          if document.isOCRLoading {
            MemoryOCRReadingSkeletonView(inkColor: primaryInk)
              .padding(.top, topContentPadding)
              .padding(.horizontal, 18)
              .padding(.bottom, 16)
              .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
              .transition(.opacity)
              .allowsHitTesting(false)
          }
        }
        .animation(reduceMotion ? .none : .easeOut(duration: 0.18), value: document.isOCRLoading)
      }
    }
  }

  @ViewBuilder
  private func translationBanner(translated: String) -> some View {
    HStack(spacing: 6) {
      Button {
        withAnimation(LiquidGlassTokens.settleSpring) {
          showingTranslatedPreview.toggle()
        }
      } label: {
        HStack(spacing: 4) {
          Image(systemName: "translate")
            .font(.system(size: 10, weight: .semibold))
          Text(showingTranslatedPreview ? L10n.ScreenMemory.actionShowTranslated : L10n.ScreenMemory.actionShowOriginal)
            .font(.system(size: 11, weight: .semibold))
        }
        .foregroundStyle(primaryInk)
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(
          Capsule(style: .continuous)
            .fill(hairlineInk)
        )
        .contentShape(Capsule(style: .continuous))
      }
      .buttonStyle(.plain)

      Spacer(minLength: 4)

      if showingTranslatedPreview {
        Button {
          var next = MemoryTextDocument.parse(fromOCRText: translated)
          next.translatedPreview = nil
          onDocumentChange(next)
        } label: {
          Text(L10n.ScreenMemory.actionApplyTranslation)
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(LiquidGlassTokens.inkOnAccent)
            .padding(.horizontal, 9)
            .padding(.vertical, 4)
            .background(
              Capsule(style: .continuous)
                .fill(Color.accentColor)
            )
            .contentShape(Capsule(style: .continuous))
        }
        .buttonStyle(.plain)
      }

      Button {
        var next = document
        next.translatedPreview = nil
        onDocumentChange(next)
      } label: {
        Image(systemName: "xmark")
          .font(.system(size: 9.5, weight: .bold))
          .foregroundStyle(mutedInk)
          .frame(width: 20, height: 20)
          .contentShape(Circle())
      }
      .buttonStyle(.plain)
    }
  }
}

// MARK: - Continuous Sine-Wave Divider (Matching Reference Video)

struct MemoryWavyDividerShape: Shape {
  func path(in rect: CGRect) -> Path {
    var path = Path()
    let midY = rect.midY
    let amplitude = min(2.2, rect.height * 0.35)
    let wavelength: CGFloat = 14
    let step: CGFloat = 2

    path.move(to: CGPoint(x: rect.minX, y: midY))
    var x = rect.minX
    while x <= rect.maxX {
      let angle = ((x - rect.minX) / wavelength) * (.pi * 2)
      let y = midY + sin(angle) * amplitude
      path.addLine(to: CGPoint(x: x, y: y))
      x += step
    }
    return path
  }
}

// MARK: - OCR Reading-Sweep Loading Skeleton (Zero Spinner)

private struct MemoryOCRReadingSkeletonView: View {
  let inkColor: Color
  @State private var isPulsing = false
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      Text(L10n.ScreenMemory.ocrReading)
        .font(.system(size: 12, weight: .semibold))
        .foregroundStyle(inkColor.opacity(0.62))

      skeletonLine(widthFactor: 0.72, height: 13)
      skeletonLine(widthFactor: 0.94, height: 10)
      skeletonLine(widthFactor: 0.86, height: 10)
      skeletonLine(widthFactor: 0.58, height: 10)
    }
    .opacity(reduceMotion ? 1.0 : (isPulsing ? 0.52 : 1.0))
    .onAppear {
      guard !reduceMotion else { return }
      withAnimation(.easeInOut(duration: 0.85).repeatForever(autoreverses: true)) {
        isPulsing = true
      }
    }
  }

  private func skeletonLine(widthFactor: CGFloat, height: CGFloat) -> some View {
    GeometryReader { geo in
      Capsule(style: .continuous)
        .fill(inkColor.opacity(0.14))
        .frame(width: geo.size.width * widthFactor, height: height)
    }
    .frame(height: height)
  }
}
