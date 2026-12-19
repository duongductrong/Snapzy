//
//  MemoryCardChromeView.swift
//  Snapzy
//
//  Minimal hover chrome for floating OCR text cards: close, palette swatch,
//  drag handle, copy, translate, and opacity popover.
//

import AppKit
import SwiftUI

struct MemoryCardChromeBarView: View {
  let palette: MemoryCardPalette
  let opacity: Double
  let isHovered: Bool
  let isTranslating: Bool
  let onClose: () -> Void
  let onSelectPalette: (MemoryCardPalette) -> Void
  let onChangeOpacity: (Double) -> Void
  let onCopy: () -> Void
  let onTranslate: () -> Void
  let onDragBegan: (NSView) -> Void
  let onDragChanged: () -> Void
  let onDragEnded: () -> Void

  @State private var showPalettePopover = false
  @State private var showOpacityPopover = false

  private var chromeVisible: Bool {
    isHovered || showPalettePopover || showOpacityPopover
  }

  var body: some View {
    HStack(spacing: 6) {
      MemoryCardCircleButton(
        systemName: "xmark",
        tooltip: L10n.ScreenMemory.actionClose,
        isVisible: chromeVisible,
        action: onClose
      )

      Button {
        showPalettePopover.toggle()
      } label: {
        ZStack {
          Circle()
            .fill(palette.swatchColor)
            .frame(width: 12, height: 12)
            .overlay(
              Circle()
                .strokeBorder(Color.white.opacity(0.75), lineWidth: 1)
            )
            .opacity(chromeVisible ? 1 : 0)
        }
        .frame(width: 24, height: 24)
        .liquidGlassSurface(
          shape: Circle(),
          isVisible: chromeVisible,
          substrate: LiquidGlassTokens.controlSubstrateHover,
          tint: 0.08,
          isInteractive: true,
          nativeGlassTint: Color.black.opacity(0.42)
        )
        .contentShape(Circle())
      }
      .buttonStyle(.plain)
      .allowsHitTesting(chromeVisible)
      .scaleEffect(chromeVisible ? 1.0 : 0.86)
      .help(L10n.ScreenMemory.actionPalette)
      .accessibilityLabel(L10n.ScreenMemory.actionPalette)
      .popover(isPresented: $showPalettePopover, arrowEdge: .bottom) {
        MemoryPalettePopoverView(selected: palette) { next in
          onSelectPalette(next)
          showPalettePopover = false
        }
      }

      MemoryCardDragSurface(
        onDragBegan: onDragBegan,
        onDragChanged: onDragChanged,
        onDragEnded: onDragEnded
      )
      .frame(minWidth: 28, maxWidth: .infinity)
      .frame(height: 28)
      .overlay {
        Capsule(style: .continuous)
          .fill(
            palette.isSolidSurface
              ? Color.black.opacity(isHovered ? 0.24 : 0.12)
              : Color.white.opacity(isHovered ? 0.30 : 0.14)
          )
          .frame(width: 28, height: 3.5)
          .allowsHitTesting(false)
      }

      MemoryCardCircleButton(
        systemName: isTranslating ? "ellipsis" : "translate",
        tooltip: L10n.ScreenMemory.actionTranslate,
        isVisible: chromeVisible || isTranslating,
        action: onTranslate
      )

      MemoryCardCircleButton(
        systemName: "doc.on.doc",
        tooltip: L10n.ScreenMemory.actionCopyText,
        isVisible: chromeVisible,
        action: onCopy
      )

      Button {
        showOpacityPopover.toggle()
      } label: {
        Image(systemName: "circle.lefthalf.filled")
          .font(.system(size: 10.5, weight: .semibold))
          .foregroundStyle(.white.opacity(chromeVisible ? 0.94 : 0))
          .frame(width: 24, height: 24)
          .liquidGlassSurface(
            shape: Circle(),
            isVisible: chromeVisible,
            substrate: LiquidGlassTokens.controlSubstrateHover,
            tint: 0.08,
            isInteractive: true,
            nativeGlassTint: Color.black.opacity(0.42)
          )
          .contentShape(Circle())
      }
      .buttonStyle(.plain)
      .allowsHitTesting(chromeVisible)
      .scaleEffect(chromeVisible ? 1.0 : 0.86)
      .help(L10n.ScreenMemory.actionOpacity)
      .accessibilityLabel(L10n.ScreenMemory.actionOpacity)
      .popover(isPresented: $showOpacityPopover, arrowEdge: .bottom) {
        VStack(alignment: .leading, spacing: 8) {
          HStack {
            Text(L10n.ScreenMemory.actionOpacity)
              .font(.system(size: 12, weight: .medium))
            Spacer()
            Text("\(Int(round(opacity * 100)))%")
              .font(.system(size: 11))
              .monospacedDigit()
              .foregroundStyle(.secondary)
          }
          Slider(
            value: Binding(get: { opacity }, set: { onChangeOpacity($0) }),
            in: MemoryCard.minOpacity ... MemoryCard.maxOpacity
          )
          .frame(width: 170)
        }
        .padding(12)
      }
    }
    .padding(.horizontal, 8)
    .animation(LiquidGlassTokens.hoverSpring, value: chromeVisible)
  }
}

private struct MemoryCardCircleButton: View {
  let systemName: String
  let tooltip: String
  let isVisible: Bool
  let action: () -> Void

  var body: some View {
    Button(action: action) {
      Image(systemName: systemName)
        .font(.system(size: 10.5, weight: .semibold))
        .foregroundStyle(.white.opacity(isVisible ? 0.94 : 0))
        .frame(width: 24, height: 24)
        .liquidGlassSurface(
          shape: Circle(),
          isVisible: isVisible,
          substrate: LiquidGlassTokens.controlSubstrateHover,
          tint: 0.08,
          isInteractive: true,
          nativeGlassTint: Color.black.opacity(0.42)
        )
        .contentShape(Circle())
    }
    .buttonStyle(.plain)
    .allowsHitTesting(isVisible)
    .scaleEffect(isVisible ? 1.0 : 0.86)
    .help(tooltip)
    .accessibilityLabel(tooltip)
  }
}

private struct MemoryPalettePopoverView: View {
  let selected: MemoryCardPalette
  let onSelect: (MemoryCardPalette) -> Void

  var body: some View {
    HStack(spacing: 8) {
      ForEach(MemoryCardPalette.allCases, id: \.self) { palette in
        let isSelected = palette == selected
        Button {
          onSelect(palette)
        } label: {
          ZStack {
            if palette == .glass {
              Circle()
                .fill(
                  LinearGradient(
                    colors: [Color(white: 0.72), Color(white: 0.36)],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                  )
                )
            } else {
              Circle().fill(palette.swatchColor)
            }

            Circle()
              .strokeBorder(
                Color.primary.opacity(palette == .paper ? 0.24 : 0.14),
                lineWidth: 0.75
              )

            if isSelected {
              Image(systemName: "checkmark")
                .font(.system(size: 8.5, weight: .bold))
                .foregroundStyle(palette == .glass ? Color.white : Color.black.opacity(0.82))
            }
          }
          .frame(width: 22, height: 22)
          .padding(2)
          .overlay(
            Circle()
              .strokeBorder(isSelected ? Color.accentColor : Color.clear, lineWidth: 1.75)
          )
          .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help(L10n.ScreenMemory.paletteName(palette))
        .accessibilityLabel(L10n.ScreenMemory.paletteName(palette))
      }
    }
    .padding(10)
  }
}
