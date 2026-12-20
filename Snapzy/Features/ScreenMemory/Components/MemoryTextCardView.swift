//
//  MemoryTextCardView.swift
//  Snapzy
//
//  Minimal floating editable OCR text card with inline Snapzy Translation.
//

import AppKit
import SwiftUI

struct MemoryTextCardView: View {
  let card: MemoryCard
  let isHovered: Bool
  let isTranslating: Bool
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

  @State private var showingTranslatedPreview = true
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  private var editorStyle: MemoryNoteEditorStyle {
    if !card.palette.isSolidSurface {
      return MemoryNoteEditorStyle(
        primaryInk: NSColor.white.withAlphaComponent(0.92),
        mutedInk: NSColor.white.withAlphaComponent(0.56),
        isDarkSurface: true
      )
    }
    return MemoryNoteEditorStyle(
      primaryInk: NSColor.black.withAlphaComponent(0.88),
      mutedInk: NSColor.black.withAlphaComponent(0.46),
      isDarkSurface: false
    )
  }

  var body: some View {
    let shape = Radius.rect(Radius.card)

    VStack(spacing: 0) {
      MemoryCardChromeBarView(
        palette: card.palette,
        opacity: card.opacity,
        isHovered: isHovered,
        isTranslating: isTranslating,
        onClose: onClose,
        onSelectPalette: onSelectPalette,
        onChangeOpacity: onChangeOpacity,
        onCopy: onCopy,
        onTranslate: onTranslate,
        onDragBegan: onDragBegan,
        onDragChanged: onDragChanged,
        onDragEnded: onDragEnded
      )
      .frame(height: 36)
      .contentShape(Rectangle())

      if let translated = card.document.translatedPreview, !translated.isEmpty {
        translationBanner(translated: translated)
          .padding(.horizontal, 14)
          .padding(.bottom, 6)
      }

      if let translated = card.document.translatedPreview,
         !translated.isEmpty,
         showingTranslatedPreview {
        ScrollView {
          Text(translated)
            .font(.system(size: 13.5, weight: .regular))
            .foregroundStyle(card.palette.inkColor)
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 16)
            .padding(.top, 6)
            .padding(.bottom, 16)
        }
      } else {
        ZStack(alignment: .topLeading) {
          MemoryNativeNoteEditor(
            text: card.document.text,
            style: editorStyle,
            isEditable: !card.document.isOCRLoading,
            topContentPadding: card.document.translatedPreview == nil ? 8 : 4,
            onTextChange: onTextChange
          )
          .frame(maxWidth: .infinity, maxHeight: .infinity)
          .opacity(card.document.isOCRLoading ? 0 : 1)
          .allowsHitTesting(!card.document.isOCRLoading)

          if card.document.isOCRLoading {
            MemoryOCRLoadingView(inkColor: card.palette.inkColor)
              .padding(.top, 8)
              .padding(.horizontal, 16)
              .padding(.bottom, 16)
              .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
              .transition(.opacity)
              .allowsHitTesting(false)
          }
        }
        .animation(reduceMotion ? .none : .easeOut(duration: 0.18), value: card.document.isOCRLoading)
      }
    }
    .background {
      if card.palette.isSolidSurface {
        shape.fill(card.palette.backgroundColor)
      }
    }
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
      shape.strokeBorder(
        card.palette.isSolidSurface ? card.palette.hairlineColor : Color.clear,
        lineWidth: 0.75
      )
    )
  }

  private func translationBanner(translated: String) -> some View {
    HStack(spacing: 6) {
      Button {
        showingTranslatedPreview.toggle()
      } label: {
        HStack(spacing: 4) {
          Image(systemName: "translate")
            .font(.system(size: 10, weight: .semibold))
          Text(showingTranslatedPreview ? L10n.ScreenMemory.actionShowTranslated : L10n.ScreenMemory.actionShowOriginal)
            .font(.system(size: 11, weight: .semibold))
        }
        .foregroundStyle(card.palette.inkColor)
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(Capsule(style: .continuous).fill(card.palette.hairlineColor))
        .contentShape(Capsule(style: .continuous))
      }
      .buttonStyle(.plain)

      Spacer(minLength: 4)

      if showingTranslatedPreview {
        Button {
          onApplyTranslation(translated)
        } label: {
          Text(L10n.ScreenMemory.actionApplyTranslation)
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(LiquidGlassTokens.inkOnAccent)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(Capsule(style: .continuous).fill(Color.accentColor))
            .contentShape(Capsule(style: .continuous))
        }
        .buttonStyle(.plain)
      }

      Button(action: onDismissTranslation) {
        Image(systemName: "xmark")
          .font(.system(size: 9.5, weight: .bold))
          .foregroundStyle(card.palette.mutedInkColor)
          .frame(width: 20, height: 20)
          .contentShape(Circle())
      }
      .buttonStyle(.plain)
      .accessibilityLabel(L10n.ScreenMemory.actionClose)
    }
  }
}

private struct MemoryOCRLoadingView: View {
  let inkColor: Color
  @State private var pulse = false
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      HStack(spacing: 6) {
        ProgressView()
          .controlSize(.small)
        Text(L10n.ScreenMemory.ocrReading)
          .font(.system(size: 12, weight: .medium))
          .foregroundStyle(inkColor.opacity(0.76))
      }

      ForEach([0.88, 0.72, 0.54], id: \.self) { ratio in
        GeometryReader { geo in
          Capsule(style: .continuous)
            .fill(inkColor.opacity(pulse ? 0.16 : 0.08))
            .frame(width: geo.size.width * ratio, height: 10)
        }
        .frame(height: 10)
      }
    }
    .onAppear {
      guard !reduceMotion else { return }
      withAnimation(.easeInOut(duration: 0.75).repeatForever(autoreverses: true)) {
        pulse = true
      }
    }
  }
}
