//
//  MemoryCardChromeView.swift
//  Snapzy
//
//  Minimal hover chrome for floating Screen Memory cards: palette dot popover,
//  close-to-Notes button, overflow menu with opacity slider, and circular Lock toggle.
//  Follows LiquidGlassTokens and Radius rules: Circle overlay chrome, .contentShape,
//  isVisible glass toggles (zero conditional insert/remove or animated opacity on glass).
//

import SwiftUI

struct MemoryCardChromeBarView: View {
  let card: MemoryCard
  let isHovered: Bool
  let isTranslating: Bool
  let onClose: () -> Void
  let onSelectPalette: (MemoryCardPalette) -> Void
  let onChangeOpacity: (Double) -> Void
  let onToggleLock: () -> Void
  let onDock: (MemoryCardEdge) -> Void
  let onOpenInNotes: () -> Void
  let onCopyPrimary: () -> Void
  let onCopyMarkdown: (() -> Void)?
  let onTranslate: (() -> Void)?
  let onAddChecklist: (() -> Void)?
  let onAddDivider: (() -> Void)?
  let onShare: () -> Void
  let onDeletePermanently: () -> Void

  @State private var showPalettePopover = false
  @State private var showMorePopover = false
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  private var unlockedChromeVisible: Bool {
    !card.isLocked && (isHovered || showPalettePopover || showMorePopover)
  }

  private var lockButtonVisible: Bool {
    card.isLocked || isHovered || showPalettePopover || showMorePopover
  }

  var body: some View {
    HStack(spacing: 6) {
      // Top-leading: Close to Notes + Color palette dot (kept mounted; glass visibility via isVisible)
      MemoryCardOverlayCircleButton(
        systemName: "xmark",
        tooltip: L10n.ScreenMemory.actionClose,
        isVisible: unlockedChromeVisible,
        action: onClose
      )

      if card.payload.isText {
        Button {
          showPalettePopover.toggle()
        } label: {
          ZStack {
            Circle()
              .fill(card.palette.swatchColor)
              .frame(width: 12, height: 12)
              .overlay(
                Circle()
                  .strokeBorder(Color.white.opacity(0.75), lineWidth: 1)
              )
              .opacity(unlockedChromeVisible ? 1 : 0)
          }
          .frame(width: 24, height: 24)
          .liquidGlassSurface(
            shape: Circle(),
            isVisible: unlockedChromeVisible,
            substrate: LiquidGlassTokens.controlSubstrateHover,
            tint: 0.08,
            isInteractive: true,
            nativeGlassTint: Color.black.opacity(0.42)
          )
          .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .allowsHitTesting(unlockedChromeVisible)
        .scaleEffect(unlockedChromeVisible ? 1.0 : 0.86)
        .help(L10n.ScreenMemory.actionPalette)
        .accessibilityLabel(L10n.ScreenMemory.actionPalette)
        .popover(isPresented: $showPalettePopover, arrowEdge: .bottom) {
          MemoryPalettePopoverView(
            selected: card.palette,
            onSelect: { palette in
              onSelectPalette(palette)
              showPalettePopover = false
            }
          )
        }
      }

      Spacer(minLength: 4)

      // Top-trailing: Translate shortcut (Text cards), Overflow menu, Circular Lock toggle
      if let onTranslate, card.payload.isText {
        MemoryCardOverlayCircleButton(
          systemName: isTranslating ? "ellipsis" : "translate",
          tooltip: L10n.ScreenMemory.actionTranslate,
          isVisible: unlockedChromeVisible || (isTranslating && !card.isLocked),
          action: onTranslate
        )
      }

      Button {
        showMorePopover.toggle()
      } label: {
        Image(systemName: "ellipsis")
          .font(.system(size: 11, weight: .semibold))
          .foregroundStyle(LiquidGlassTokens.inkOverlay)
          .opacity(unlockedChromeVisible ? 1 : 0)
          .frame(width: 24, height: 24)
          .liquidGlassSurface(
            shape: Circle(),
            isVisible: unlockedChromeVisible,
            substrate: LiquidGlassTokens.controlSubstrateHover,
            tint: 0.08,
            isInteractive: true,
            nativeGlassTint: Color.black.opacity(0.42)
          )
          .contentShape(Circle())
      }
      .buttonStyle(.plain)
      .allowsHitTesting(unlockedChromeVisible)
      .scaleEffect(unlockedChromeVisible ? 1.0 : 0.86)
      .help(L10n.ScreenMemory.actionOpacity)
      .accessibilityLabel(L10n.ScreenMemory.actionOpacity)
      .popover(isPresented: $showMorePopover, arrowEdge: .bottom) {
        MemoryCardMorePopoverView(
          card: card,
          onChangeOpacity: onChangeOpacity,
          onDock: { edge in
            showMorePopover = false
            onDock(edge)
          },
          onCopyPrimary: {
            showMorePopover = false
            onCopyPrimary()
          },
          onCopyMarkdown: onCopyMarkdown.map { cb in
            {
              showMorePopover = false
              cb()
            }
          },
          onAddChecklist: onAddChecklist.map { cb in
            {
              showMorePopover = false
              cb()
            }
          },
          onAddDivider: onAddDivider.map { cb in
            {
              showMorePopover = false
              cb()
            }
          },
          onOpenInNotes: {
            showMorePopover = false
            onOpenInNotes()
          },
          onShare: {
            showMorePopover = false
            onShare()
          },
          onDeletePermanently: {
            showMorePopover = false
            onDeletePermanently()
          }
        )
      }

      MemoryCardOverlayCircleButton(
        systemName: card.isLocked ? "lock.fill" : "lock.open",
        tooltip: card.isLocked ? L10n.ScreenMemory.actionUnlock : L10n.ScreenMemory.actionLock,
        isVisible: lockButtonVisible,
        isEmphasized: card.isLocked,
        action: onToggleLock
      )
    }
    .padding(.horizontal, 10)
    .padding(.top, 9)
    .animation(reduceMotion ? .easeOut(duration: 0.12) : LiquidGlassTokens.hoverSpring, value: unlockedChromeVisible)
    .animation(reduceMotion ? .easeOut(duration: 0.12) : LiquidGlassTokens.hoverSpring, value: lockButtonVisible)
  }
}

struct MemoryCardOverlayCircleButton: View {
  let systemName: String
  let tooltip: String
  let isVisible: Bool
  var isEmphasized: Bool = false
  let action: () -> Void

  @State private var isButtonHovered = false

  var body: some View {
    Button(action: action) {
      Image(systemName: systemName)
        .font(.system(size: 10.5, weight: .semibold))
        .foregroundStyle(isEmphasized ? LiquidGlassTokens.inkOnAccent : LiquidGlassTokens.inkOverlay)
        .opacity(isVisible ? 1 : 0)
        .frame(width: 24, height: 24)
        .liquidGlassSurface(
          shape: Circle(),
          isVisible: isVisible,
          substrate: isButtonHovered
            ? LiquidGlassTokens.controlSubstratePressed
            : LiquidGlassTokens.controlSubstrateHover,
          tint: isButtonHovered ? 0.14 : 0.08,
          isInteractive: true,
          glassTint: isEmphasized ? Color.accentColor : nil,
          nativeGlassTint: isEmphasized
            ? Color.accentColor
            : Color.black.opacity(isButtonHovered ? 0.56 : 0.44)
        )
        .contentShape(Circle())
    }
    .buttonStyle(.plain)
    .allowsHitTesting(isVisible)
    .scaleEffect(isVisible ? 1.0 : 0.86)
    .onHover { hovering in
      isButtonHovered = hovering
    }
    .help(tooltip)
    .accessibilityLabel(tooltip)
  }
}

struct MemoryPalettePopoverView: View {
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
                    colors: [Color.white.opacity(0.65), Color.gray.opacity(0.35)],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                  )
                )
            } else {
              Circle()
                .fill(palette.swatchColor)
            }

            if isSelected {
              Circle()
                .strokeBorder(Color.accentColor, lineWidth: 2)
                .padding(-3)
            } else {
              Circle()
                .strokeBorder(Color.primary.opacity(0.18), lineWidth: 0.75)
            }
          }
          .frame(width: 20, height: 20)
          .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help(L10n.ScreenMemory.paletteName(palette))
        .accessibilityLabel(L10n.ScreenMemory.paletteName(palette))
      }
    }
    .padding(12)
  }
}

private struct MemoryCardMorePopoverView: View {
  let card: MemoryCard
  let onChangeOpacity: (Double) -> Void
  let onDock: (MemoryCardEdge) -> Void
  let onCopyPrimary: () -> Void
  let onCopyMarkdown: (() -> Void)?
  let onAddChecklist: (() -> Void)?
  let onAddDivider: (() -> Void)?
  let onOpenInNotes: () -> Void
  let onShare: () -> Void
  let onDeletePermanently: () -> Void

  @State private var opacityDraft: Double = 1.0

  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      // Opacity slider (25% - 100%)
      VStack(alignment: .leading, spacing: 4) {
        HStack {
          Text(L10n.ScreenMemory.actionOpacity)
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(.secondary)
          Spacer()
          Text("\(Int(round(opacityDraft * 100)))%")
            .font(.system(size: 11, weight: .medium).monospacedDigit())
            .foregroundStyle(.secondary)
        }
        Slider(
          value: $opacityDraft,
          in: MemoryCard.minOpacity...MemoryCard.maxOpacity
        )
        .controlSize(.small)
        .onChange(of: opacityDraft) { value in
          onChangeOpacity(value)
        }
      }
      .padding(.horizontal, 6)
      .padding(.vertical, 4)

      Divider()

      MemoryPopoverActionRow(
        icon: "doc.on.doc",
        title: card.payload.isText ? L10n.ScreenMemory.actionCopyText : L10n.ScreenMemory.actionCopyImage,
        action: onCopyPrimary
      )

      if let onCopyMarkdown {
        MemoryPopoverActionRow(
          icon: "text.badge.checkmark",
          title: L10n.ScreenMemory.actionCopyMarkdown,
          action: onCopyMarkdown
        )
      }

      if let onAddChecklist {
        MemoryPopoverActionRow(
          icon: "checklist",
          title: L10n.ScreenMemory.actionAddChecklist,
          action: onAddChecklist
        )
      }

      if let onAddDivider {
        MemoryPopoverActionRow(
          icon: "waveform.path",
          title: L10n.ScreenMemory.actionAddDivider,
          action: onAddDivider
        )
      }

      Divider()

      MemoryPopoverActionRow(
        icon: "sidebar.left",
        title: L10n.ScreenMemory.actionDockLeft,
        action: { onDock(.left) }
      )

      MemoryPopoverActionRow(
        icon: "sidebar.right",
        title: L10n.ScreenMemory.actionDockRight,
        action: { onDock(.right) }
      )

      MemoryPopoverActionRow(
        icon: "note.text",
        title: L10n.ScreenMemory.actionOpenInNotes,
        action: onOpenInNotes
      )

      MemoryPopoverActionRow(
        icon: "square.and.arrow.up",
        title: L10n.ScreenMemory.actionShare,
        action: onShare
      )

      Divider()

      MemoryPopoverActionRow(
        icon: "trash",
        title: L10n.ScreenMemory.actionDelete,
        isDestructive: true,
        action: onDeletePermanently
      )
    }
    .padding(8)
    .frame(width: 214)
    .onAppear {
      opacityDraft = card.opacity
    }
  }
}

private struct MemoryPopoverActionRow: View {
  let icon: String
  let title: String
  var isDestructive: Bool = false
  let action: () -> Void

  @State private var isHovered = false

  var body: some View {
    Button(action: action) {
      HStack(spacing: 8) {
        Image(systemName: icon)
          .font(.system(size: 12, weight: .medium))
          .frame(width: 16)
        Text(title)
          .font(.system(size: 12.5, weight: .regular))
        Spacer()
      }
      .foregroundStyle(isDestructive ? Color.red : Color.primary)
      .padding(.horizontal, 8)
      .padding(.vertical, 5)
      .background(
        Radius.controlRect(forHeight: 26)
          .fill(isHovered ? Color.primary.opacity(0.08) : .clear)
      )
      .contentShape(Radius.controlRect(forHeight: 26))
    }
    .buttonStyle(.plain)
    .onHover { hovering in
      isHovered = hovering
    }
  }
}
