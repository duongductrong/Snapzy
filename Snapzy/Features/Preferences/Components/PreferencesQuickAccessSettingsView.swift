//
//  QuickAccessSettingsView.swift
//  Snapzy
//
//  Quick Access (floating overlay) settings tab
//

import SwiftUI

extension QuickAccessPinZoomMode {
  var title: String {
    switch self {
    case .windowFollowsImage: L10n.PreferencesQuickAccess.pinZoomModeWindow
    case .fixedViewport: L10n.PreferencesQuickAccess.pinZoomModeFixed
    }
  }
}

struct QuickAccessSettingsView: View {
  @ObservedObject private var manager = QuickAccessManager.shared
  @ObservedObject private var trackpadSwipeModeStore = QuickAccessTrackpadSwipeModeStore.shared
  @ObservedObject private var pinZoomModeStore = QuickAccessPinZoomModeStore.shared
  @AppStorage(PreferencesKeys.quickAccessPlaySounds) private var playSounds = true
  @AppStorage(PreferencesKeys.quickAccessOpenInFinderAfterSave) private var openInFinderAfterSave = true

  @State private var positionIsLeft: Bool = false

  @Environment(\.usesWorkspaceLayout) private var modern
  @State private var pane: QuickAccessPane = .actions
  @State private var showPreview = false

  var body: some View {
    VStack(spacing: 0) {
      if modern {
        WorkspacePaneBar(selection: $pane, title: \.title) {
          Button {
            showPreview.toggle()
          } label: {
            Label(showPreview ? L10n.SettingsLayout.closePreview : L10n.SettingsLayout.preview,
                  systemImage: showPreview ? "eye.slash" : "eye")
          }
        }
      }
      Form {
        if !modern || pane == .actions {
          QuickAccessActionCustomizationView(manager: manager, showPreview: !modern || showPreview)
          if !modern { QuickAccessOptimizePresetsSection() }
          pinning
          if modern { QuickAccessOptimizePresetsSection() }
        } else if showPreview {
          Section {
            HStack {
              Spacer()
              QuickAccessSettingsPreviewCard(
                scale: CGFloat(manager.overlayScale), actionStore: .shared,
                swipeActionStore: .shared, isReordering: false
              )
              Spacer()
            }
          }
        }
        if !modern || pane == .appearance { appearance }
        if !modern || pane == .behaviour { behaviour }
        if modern && pane == .swipe {
          Section(L10n.SettingsLayout.qaSwipe) { swipeSettings }
        }
        if !modern || pane == .swipe { swipeActions }
      }
      .formStyle(.grouped)
    }
    .onReceive(PreferencesNavigationState.shared.$revealRequest) { request in
      if modern, let target = request?.pane.flatMap(QuickAccessPane.init(rawValue:)) { pane = target }
    }
    .onAppear {
      positionIsLeft = manager.position.isLeftSide
    }
  }

  private var pinning: some View {
    Section(L10n.PreferencesQuickAccess.pinZoomSection) {
      if modern {
        SettingRow(title: L10n.SettingsLayout.windowBehaviour, description: nil) {
          let picker = Picker(L10n.SettingsLayout.windowBehaviour, selection: Binding(
            get: { pinZoomModeStore.mode }, set: selectPinMode
          )) {
            ForEach(QuickAccessPinZoomMode.allCases) { mode in
              Text(mode.title).tag(mode)
            }
          }.labelsHidden()
          ViewThatFits {
            picker.pickerStyle(.segmented).fixedSize()
            picker.pickerStyle(.menu)
          }
        }
      }
      if !modern || showPreview {
        PinZoomModeComparisonPreview(
          selectedMode: pinZoomModeStore.mode, onSelect: selectPinMode
        )
      }
    }
  }

  private func selectPinMode(_ mode: QuickAccessPinZoomMode) {
    pinZoomModeStore.setMode(mode)
    QuickAccessPinWindowManager.shared.setPinZoomMode(mode)
  }

  @ViewBuilder
  private var appearance: some View {
    Section(L10n.PreferencesQuickAccess.positionSection) {
      SettingRow(title: L10n.PreferencesQuickAccess.screenEdgeTitle, description: L10n.PreferencesQuickAccess.screenEdgeDescription) {
        Picker("", selection: $positionIsLeft) {
          Text(L10n.PreferencesQuickAccess.left).tag(true)
          Text(L10n.PreferencesQuickAccess.right).tag(false)
        }
        .labelsHidden()
        .pickerStyle(.menu)
        .onChange(of: positionIsLeft) { newValue in
          manager.setPosition(newValue ? .bottomLeft : .bottomRight)
        }
      }
    }

    Section(L10n.PreferencesQuickAccess.appearanceSection) {
      SettingRow(title: L10n.PreferencesQuickAccess.overlaySizeTitle, description: L10n.PreferencesQuickAccess.overlaySizeDescription) {
        HStack(spacing: 8) {
          Text(verbatim: "S")
            .font(.caption)
            .foregroundColor(.secondary)
          Slider(value: $manager.overlayScale.stepped(by: 0.25, in: 0.75...1.5), in: 0.75...1.5)
            .frame(width: 100)
          Text(verbatim: "L")
            .font(.caption)
            .foregroundColor(.secondary)
        }
      }
    }
  }

  private var behaviour: some View {
    Section(L10n.PreferencesQuickAccess.behaviorsSection) {
      SettingRow(title: L10n.PreferencesQuickAccess.floatingOverlayTitle, description: L10n.PreferencesQuickAccess.floatingOverlayDescription) {
        Toggle("", isOn: $manager.isEnabled)
          .labelsHidden()
      }

      SettingRow(title: L10n.PreferencesQuickAccess.autoCloseTitle, description: autoCloseDescription, descriptionStyle: .subtitle) {
        Toggle("", isOn: $manager.autoDismissEnabled)
          .labelsHidden()
      }

      SettingRow(title: L10n.PreferencesQuickAccess.hideCardWhenWindowOpenTitle, description: L10n.PreferencesQuickAccess.hideCardWhenWindowOpenDescription) {
        Toggle("", isOn: $manager.hideCardWhenWindowOpen)
          .labelsHidden()
      }

      SettingRow(title: L10n.PreferencesQuickAccess.animationStyleTitle, description: L10n.PreferencesQuickAccess.animationStyleDescription) {
        Picker("", selection: $manager.animationStyle) {
          ForEach(QuickAccessAnimationStyle.allCases) { style in
            Text(style.displayName).tag(style)
          }
        }
        .labelsHidden()
        .pickerStyle(.menu)
        .fixedSize()
        .frame(width: 150, alignment: .trailing)
      }

      SettingRow(title: L10n.PreferencesQuickAccess.soundEffectsTitle, description: L10n.PreferencesQuickAccess.soundEffectsDescription) {
        Toggle("", isOn: $playSounds)
          .labelsHidden()
      }

      if manager.autoDismissEnabled {
        HStack(spacing: 12) {
          Image(systemName: "clock")
            .font(.title2)
            .foregroundColor(.secondary)
            .frame(width: 28)

          Text(L10n.PreferencesQuickAccess.closeAfter)
            .fontWeight(.medium)

          Spacer()

          Slider(value: $manager.autoDismissDelay.stepped(by: 1, in: 3...30), in: 3...30)
            .frame(width: 120)

          Text("\(Int(manager.autoDismissDelay))s")
            .frame(width: 35)
            .monospacedDigit()
            .foregroundColor(.secondary)
        }
        .padding(.vertical, 4)
      }

      if manager.autoDismissEnabled {
        SettingRow(title: L10n.PreferencesQuickAccess.pauseOnHoverTitle, description: L10n.PreferencesQuickAccess.pauseOnHoverDescription) {
          Toggle("", isOn: $manager.pauseCountdownOnHover)
            .labelsHidden()
        }
      }

      SettingRow(title: L10n.PreferencesQuickAccess.dragAndDropTitle, description: L10n.PreferencesQuickAccess.dragAndDropDescription) {
        Toggle("", isOn: $manager.dragDropEnabled)
          .labelsHidden()
      }

      SettingRow(title: L10n.PreferencesQuickAccess.openInFinderAfterSaveTitle, description: L10n.PreferencesQuickAccess.openInFinderAfterSaveDescription) {
        Toggle("", isOn: $openInFinderAfterSave)
          .labelsHidden()
      }
      if !modern { swipeSettings }
    }
  }

  @ViewBuilder
  private var swipeSettings: some View {
    SettingRow(title: L10n.PreferencesQuickAccess.twoFingerSwipeTitle, description: L10n.PreferencesQuickAccess.twoFingerSwipeDescription) {
      Toggle("", isOn: $manager.twoFingerSwipeToDismissEnabled)
        .labelsHidden()
    }

    SettingRow(title: L10n.PreferencesQuickAccess.swipeTowardEdgeCollapsesTitle, description: L10n.PreferencesQuickAccess.swipeTowardEdgeCollapsesDescription) {
      Toggle("", isOn: $manager.swipeTowardEdgeCollapses)
        .labelsHidden()
    }

    if manager.twoFingerSwipeToDismissEnabled {
      SettingRow(title: L10n.PreferencesQuickAccess.swipeSensitivityTitle, description: L10n.PreferencesQuickAccess.swipeSensitivityDescription) {
        HStack(spacing: 8) {
          Slider(value: $manager.swipeSensitivity.stepped(by: 0.25, in: 0.5...3.0), in: 0.5...3.0)
            .frame(width: 100)
          Text("\(Int(manager.swipeSensitivity * 100))%")
            .frame(width: 42)
            .monospacedDigit()
            .foregroundColor(.secondary)
        }
      }
    }
  }

  @ViewBuilder
  private var swipeActions: some View {
    if manager.twoFingerSwipeToDismissEnabled {
      Section(L10n.PreferencesQuickAccess.swipeActionsSection) {
        SettingRow(
          title: L10n.PreferencesQuickAccess.trackpadSwipeModeTitle,
          description: L10n.PreferencesQuickAccess.trackpadSwipeModeDescription
        ) {
          Picker("", selection: Binding(
            get: { trackpadSwipeModeStore.mode },
            set: { trackpadSwipeModeStore.setMode($0) }
          )) {
            ForEach(QuickAccessTrackpadSwipeMode.allCases) { mode in
              Text(mode.displayName).tag(mode)
            }
          }
          .labelsHidden()
          .pickerStyle(.menu)
          .fixedSize()
          .frame(width: 200, alignment: .trailing)
        }

        Text(L10n.PreferencesQuickAccess.swipeActionsDescription)
          .font(.caption)
          .foregroundColor(.secondary)
          .padding(.vertical, 2)
      }
    }
  }

  // MARK: - Helpers

  private var autoCloseDescription: String {
    if manager.autoDismissEnabled {
      return L10n.PreferencesQuickAccess.closesAfter(Int(manager.autoDismissDelay))
    }
    return L10n.PreferencesQuickAccess.keepOpenUntilDismissed
  }
}

#Preview {
  QuickAccessSettingsView()
    .frame(width: 600, height: 450)
}
