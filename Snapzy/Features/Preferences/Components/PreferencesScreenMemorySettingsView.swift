//
//  PreferencesScreenMemorySettingsView.swift
//  Snapzy
//
//  Minimal Screen Memory settings tab: capture mode, pill side, shortcut,
//  default card palette, and default opacity.
//

import SwiftUI

struct ScreenMemorySettingsView: View {
  @Environment(\.usesWorkspaceLayout) private var modern
  @AppStorage(PreferencesKeys.screenMemoryDefaultCaptureMode)
  private var defaultCaptureModeRaw = ScreenMemoryDefaultCaptureMode.rememberLast.rawValue
  @AppStorage(PreferencesKeys.screenMemoryModePillSide)
  private var modePillSideRaw = ScreenMemoryModePillSide.left.rawValue
  @AppStorage(PreferencesKeys.screenMemoryDefaultPalette)
  private var defaultPaletteRaw = MemoryCardPalette.mint.rawValue
  @AppStorage(PreferencesKeys.screenMemoryDefaultOpacity)
  private var defaultOpacity = ScreenMemoryPreferences.defaultOpacityValue

  @ObservedObject private var navigationState = PreferencesNavigationState.shared
  @State private var previewScene: ScreenMemoryPreviewScene = .floatingCard

  private var defaultCaptureMode: ScreenMemoryDefaultCaptureMode {
    ScreenMemoryDefaultCaptureMode(rawValue: defaultCaptureModeRaw) ?? .rememberLast
  }

  private var modePillSide: ScreenMemoryModePillSide {
    ScreenMemoryModePillSide(rawValue: modePillSideRaw) ?? .left
  }

  private var defaultPalette: MemoryCardPalette {
    MemoryCardPalette(rawValue: defaultPaletteRaw) ?? .mint
  }

  private var captureShortcutDisplay: String {
    KeyboardShortcutManager.shared.shortcut(for: .screenMemory)?.displayString ?? "—"
  }

  var body: some View {
    VStack(spacing: 0) {
      if modern {
        WorkspacePaneBar(selection: $previewScene, title: \.title) { EmptyView() }
      }
      Form {
        if !modern {
          Section {
            VStack(spacing: 12) {
              preview

              HStack {
                Spacer()
                Picker("", selection: $previewScene) {
                  ForEach(ScreenMemoryPreviewScene.allCases) { scene in
                    Text(scene.title).tag(scene)
                  }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .frame(maxWidth: 280)
                Spacer()
              }
            }
            .padding(.vertical, 4)
          }
        }
        Section(L10n.ScreenMemory.settingsSectionCapture) {
          SettingRow(
            title: L10n.ScreenMemory.settingsDefaultModeTitle,
            description: L10n.ScreenMemory.settingsDefaultModeDescription
          ) {
            Picker("", selection: $defaultCaptureModeRaw) {
              Text(L10n.ScreenMemory.settingsDefaultModeRemember)
                .tag(ScreenMemoryDefaultCaptureMode.rememberLast.rawValue)
              Text(L10n.ScreenMemory.modeImage)
                .tag(ScreenMemoryDefaultCaptureMode.image.rawValue)
              Text(L10n.ScreenMemory.modeText)
                .tag(ScreenMemoryDefaultCaptureMode.text.rawValue)
            }
            .labelsHidden()
            .pickerStyle(.menu)
            .fixedSize()
            .frame(width: 170, alignment: .trailing)
          }
          .onChange(of: defaultCaptureModeRaw) { _ in
            previewScene = .captureOverlay
          }

          SettingRow(
            title: L10n.ScreenMemory.settingsPillSideTitle,
            description: L10n.ScreenMemory.settingsPillSideDescription
          ) {
            Picker("", selection: $modePillSideRaw) {
              Text(L10n.ScreenMemory.settingsPillSideLeft)
                .tag(ScreenMemoryModePillSide.left.rawValue)
              Text(L10n.ScreenMemory.settingsPillSideRight)
                .tag(ScreenMemoryModePillSide.right.rawValue)
            }
            .labelsHidden()
            .pickerStyle(.menu)
            .fixedSize()
            .frame(width: 170, alignment: .trailing)
          }
          .onChange(of: modePillSideRaw) { _ in
            previewScene = .captureOverlay
          }

          SettingRow(
            title: L10n.ScreenMemory.settingsShortcutTitle,
            description: L10n.ScreenMemory.settingsShortcutDescription
          ) {
            HStack(spacing: 8) {
              Text(captureShortcutDisplay)
                .font(.system(size: 11.5, weight: .medium, design: .rounded))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(
                  Radius.rect(Radius.controlXS)
                    .fill(Color.primary.opacity(0.06))
                )
                .overlay(
                  Radius.rect(Radius.controlXS)
                    .strokeBorder(Color.primary.opacity(0.10), lineWidth: 0.5)
                )

              Button(L10n.ScreenMemory.settingsShortcutCustomize) {
                navigationState.select(.shortcuts)
              }
            }
          }
        }

        Section(L10n.ScreenMemory.settingsSectionCards) {
          SettingRow(
            title: L10n.ScreenMemory.settingsDefaultPaletteTitle,
            description: L10n.ScreenMemory.settingsDefaultPaletteDescription
          ) {
            HStack(spacing: 7) {
              ForEach(MemoryCardPalette.allCases, id: \.self) { palette in
                paletteSwatchButton(palette)
              }
            }
          }

          SettingRow(
            title: L10n.ScreenMemory.settingsDefaultOpacityTitle,
            description: L10n.ScreenMemory.settingsDefaultOpacityDescription
          ) {
            HStack(spacing: 8) {
              Slider(
                value: $defaultOpacity.stepped(by: 0.05, in: MemoryCard.minOpacity ... MemoryCard.maxOpacity),
                in: MemoryCard.minOpacity ... MemoryCard.maxOpacity
              )
              .frame(width: 120)
              Text("\(Int(round(defaultOpacity * 100)))%")
                .frame(width: 40, alignment: .trailing)
                .monospacedDigit()
                .foregroundColor(.secondary)
            }
          }
          .onChange(of: defaultOpacity) { _ in
            previewScene = .floatingCard
          }
        }
        if modern {
          Section { preview }
        }
      }
      .formStyle(.grouped)
    }
  }

  private var preview: some View {
    ScreenMemorySettingsPreview(
      scene: previewScene,
      defaultCaptureMode: defaultCaptureMode,
      modePillSide: modePillSide,
      defaultPalette: defaultPalette,
      defaultOpacity: defaultOpacity,
      onSelectPalette: { palette in
        defaultPaletteRaw = palette.rawValue
      }
    )
  }

  private func paletteSwatchButton(_ palette: MemoryCardPalette) -> some View {
    let isSelected = defaultPalette == palette
    return Button {
      defaultPaletteRaw = palette.rawValue
      previewScene = .floatingCard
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
          Circle()
            .fill(palette.swatchColor)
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
      .frame(width: 20, height: 20)
      .padding(2)
      .overlay(
        Circle()
          .strokeBorder(isSelected ? Color.accentColor : Color.clear, lineWidth: 1.75)
      )
      .contentShape(Circle())
    }
    .buttonStyle(.plain)
    .help(L10n.ScreenMemory.paletteName(palette))
  }
}
