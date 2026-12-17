//
//  PreferencesScreenMemorySettingsView.swift
//  Snapzy
//
//  Dedicated Screen Memory settings tab following Snapzy's grouped Form
//  design system with an interactive desktop mockup preview.
//

import SwiftUI

struct ScreenMemorySettingsView: View {
  @AppStorage(PreferencesKeys.screenMemoryDefaultCaptureMode)
  private var defaultCaptureModeRaw = ScreenMemoryDefaultCaptureMode.rememberLast.rawValue
  @AppStorage(PreferencesKeys.screenMemoryModePillSide)
  private var modePillSideRaw = ScreenMemoryModePillSide.left.rawValue
  @AppStorage(PreferencesKeys.screenMemoryPlaySounds)
  private var playSounds = true
  @AppStorage(PreferencesKeys.screenMemoryDefaultPalette)
  private var defaultPaletteRaw = MemoryCardPalette.mint.rawValue
  @AppStorage(PreferencesKeys.screenMemoryDefaultOpacity)
  private var defaultOpacity = ScreenMemoryPreferences.defaultOpacityValue
  @AppStorage(PreferencesKeys.screenMemoryLockHoverDimOpacity)
  private var lockHoverDimOpacity = ScreenMemoryPreferences.defaultLockHoverDimOpacityValue
  @AppStorage(PreferencesKeys.screenMemoryTwoFingerThrowEnabled)
  private var twoFingerThrowEnabled = true
  @AppStorage(PreferencesKeys.screenMemoryShakeToDismissEnabled)
  private var shakeToDismissEnabled = true
  @AppStorage(PreferencesKeys.screenMemoryPinchToResizeEnabled)
  private var pinchToResizeEnabled = true
  @AppStorage(PreferencesKeys.screenMemoryInlineCalculatorEnabled)
  private var inlineCalculatorEnabled = true
  @AppStorage(PreferencesKeys.screenMemoryMaxLibraryImages)
  private var maxLibraryImages = ScreenMemoryPreferences.defaultMaxLibraryImagesValue

  @ObservedObject private var store = ScreenMemoryStore.shared
  @ObservedObject private var navigationState = PreferencesNavigationState.shared
  @State private var previewScene: ScreenMemoryPreviewScene = .floatingCards
  @State private var previewLockHovered = false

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
    Form {
      // MARK: - Interactive Desktop Mockup

      Section {
        VStack(spacing: 12) {
          ScreenMemorySettingsPreview(
            scene: previewScene,
            defaultCaptureMode: defaultCaptureMode,
            modePillSide: modePillSide,
            defaultPalette: defaultPalette,
            defaultOpacity: defaultOpacity,
            lockHoverDimOpacity: lockHoverDimOpacity,
            twoFingerThrowEnabled: twoFingerThrowEnabled,
            shakeToDismissEnabled: shakeToDismissEnabled,
            pinchToResizeEnabled: pinchToResizeEnabled,
            inlineCalculatorEnabled: inlineCalculatorEnabled,
            previewLockHovered: $previewLockHovered,
            onSelectPalette: { palette in
              defaultPaletteRaw = palette.rawValue
            }
          )

          HStack {
            Spacer()
            Picker("", selection: $previewScene) {
              ForEach(ScreenMemoryPreviewScene.allCases) { scene in
                Text(scene.title).tag(scene)
              }
            }
            .labelsHidden()
            .pickerStyle(.segmented)
            .frame(maxWidth: 320)
            Spacer()
          }
        }
        .padding(.vertical, 4)
      }

      // MARK: - Capture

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
          title: L10n.ScreenMemory.settingsPlaySoundsTitle,
          description: L10n.ScreenMemory.settingsPlaySoundsDescription
        ) {
          Toggle("", isOn: $playSounds)
            .labelsHidden()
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

      // MARK: - Floating Cards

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
              value: $defaultOpacity.stepped(by: 0.05, in: MemoryCard.minOpacity...MemoryCard.maxOpacity),
              in: MemoryCard.minOpacity...MemoryCard.maxOpacity
            )
            .frame(width: 120)
            Text("\(Int(round(defaultOpacity * 100)))%")
              .frame(width: 40, alignment: .trailing)
              .monospacedDigit()
              .foregroundColor(.secondary)
          }
        }
        .onChange(of: defaultOpacity) { _ in
          previewScene = .floatingCards
          previewLockHovered = false
        }

        SettingRow(
          title: L10n.ScreenMemory.settingsLockHoverOpacityTitle,
          description: L10n.ScreenMemory.settingsLockHoverOpacityDescription
        ) {
          HStack(spacing: 8) {
            Slider(
              value: $lockHoverDimOpacity.stepped(
                by: 0.05,
                in: ScreenMemoryPreferences.minLockHoverDimOpacity...ScreenMemoryPreferences.maxLockHoverDimOpacity
              ),
              in: ScreenMemoryPreferences.minLockHoverDimOpacity...ScreenMemoryPreferences.maxLockHoverDimOpacity
            )
            .frame(width: 120)
            Text("\(Int(round(lockHoverDimOpacity * 100)))%")
              .frame(width: 40, alignment: .trailing)
              .monospacedDigit()
              .foregroundColor(.secondary)
          }
        }
        .onChange(of: lockHoverDimOpacity) { _ in
          previewScene = .floatingCards
          previewLockHovered = true
        }
      }

      // MARK: - Gestures & Editor

      Section(L10n.ScreenMemory.settingsSectionGestures) {
        SettingRow(
          title: L10n.ScreenMemory.settingsThrowTitle,
          description: L10n.ScreenMemory.settingsThrowDescription
        ) {
          Toggle("", isOn: $twoFingerThrowEnabled)
            .labelsHidden()
        }

        SettingRow(
          title: L10n.ScreenMemory.settingsShakeTitle,
          description: L10n.ScreenMemory.settingsShakeDescription
        ) {
          Toggle("", isOn: $shakeToDismissEnabled)
            .labelsHidden()
        }

        SettingRow(
          title: L10n.ScreenMemory.settingsPinchTitle,
          description: L10n.ScreenMemory.settingsPinchDescription
        ) {
          Toggle("", isOn: $pinchToResizeEnabled)
            .labelsHidden()
        }

        SettingRow(
          title: L10n.ScreenMemory.settingsCalcTitle,
          description: L10n.ScreenMemory.settingsCalcDescription
        ) {
          Toggle("", isOn: $inlineCalculatorEnabled)
            .labelsHidden()
        }
        .onChange(of: inlineCalculatorEnabled) { _ in
          previewScene = .floatingCards
          previewLockHovered = false
        }
      }

      // MARK: - Snapzy Notes & Storage

      Section(L10n.ScreenMemory.settingsSectionNotes) {
        SettingRow(
          title: L10n.ScreenMemory.settingsMaxImagesTitle,
          description: L10n.ScreenMemory.settingsMaxImagesDescription
        ) {
          Picker("", selection: $maxLibraryImages) {
            ForEach(ScreenMemoryPreferences.maxLibraryImageOptions, id: \.self) { count in
              Text(L10n.ScreenMemory.settingsMaxImagesCount(count)).tag(count)
            }
          }
          .labelsHidden()
          .pickerStyle(.menu)
          .fixedSize()
          .frame(width: 150, alignment: .trailing)
        }
        .onChange(of: maxLibraryImages) { _ in
          store.applyLibraryImageCap()
        }

        SettingRow(
          title: L10n.ScreenMemory.settingsOpenNotesTitle,
          description: L10n.ScreenMemory.settingsOpenNotesSummary(
            store.textNoteCount,
            store.unpinnedArchivedImageCount
          ),
          descriptionStyle: .subtitle
        ) {
          Button(L10n.ScreenMemory.settingsOpenNotesButton) {
            ScreenMemoryCoordinator.shared.openNotesWindow()
          }
        }

        SettingRow(
          title: L10n.ScreenMemory.settingsClearImagesTitle,
          description: L10n.ScreenMemory.settingsClearImagesDescription
        ) {
          let archivedCount = store.unpinnedArchivedImageCount
          Button(
            archivedCount > 0
              ? L10n.ScreenMemory.settingsClearImagesButton(archivedCount)
              : L10n.ScreenMemory.settingsClearImagesEmpty,
            role: archivedCount > 0 ? .destructive : nil
          ) {
            _ = store.clearArchivedUnpinnedImages()
          }
          .disabled(archivedCount == 0)
        }
      }
    }
    .formStyle(.grouped)
  }

  private func paletteSwatchButton(_ palette: MemoryCardPalette) -> some View {
    let isSelected = defaultPalette == palette
    return Button {
      defaultPaletteRaw = palette.rawValue
      previewScene = .floatingCards
      previewLockHovered = false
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
