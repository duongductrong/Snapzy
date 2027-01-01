//
//  GeneralSettingsView.swift
//  Snapzy
//
//  General preferences tab with startup, appearance, storage, updates, and help
//

import SwiftUI
import Sparkle

struct GeneralSettingsView: View {
  @AppStorage(PreferencesKeys.playSounds) private var playSounds = true
  @AppStorage(PreferencesKeys.showMenuBarIcon) private var showMenuBarIcon = true
  @AppStorage(PreferencesKeys.exportLocation) private var exportLocation = ""
  @AppStorage(PreferencesKeys.useLiquidGlass) private var useLiquidGlass = true
  @AppStorage(PreferencesKeys.useNewDesign) private var useNewDesign = false
  @Environment(\.openWindow) private var openWindow
  @ObservedObject private var themeManager = ThemeManager.shared

  @State private var startAtLogin = LoginItemManager.isEnabled
  private let fileAccessManager = SandboxFileAccessManager.shared

  @Environment(\.usesWorkspaceLayout) private var modern
  @AppStorage(PreferencesKeys.updateChannel) private var channel = UpdateChannel.stable.rawValue

  private var updater: SPUUpdater {
    UpdaterManager.shared.updater
  }

  var body: some View {
    Group {
      if modern {
        ScrollView {
          VStack(alignment: .leading, spacing: 20) {
            appearance
            startup
            otherSections
          }
          .padding(.vertical, 22)
          .padding(.horizontal, 28)
        }
        .toggleStyle(.switch)
        .controlSize(.small)
        .font(.system(size: 13))
      } else {
        Form {
          startup
          appearance
          otherSections
        }
        .formStyle(.grouped)
      }
    }
    .task {
      // The cached value can be stale if the login item changed in System Settings.
      startAtLogin = await LoginItemManager.refreshedStatus()
    }
    .onAppear {
      startAtLogin = LoginItemManager.isEnabled
      initializeExportLocation()
    }
  }

  @ViewBuilder
  private func section<Rows: View>(_ title: String, @ViewBuilder rows: @escaping () -> Rows) -> some View {
    if modern {
      WorkspaceSection(title, content: rows)
    } else {
      Section(title, content: rows)
    }
  }

  @ViewBuilder
  private var otherSections: some View {
    section(L10n.PreferencesGeneral.storageSection) {
      HStack(spacing: 10) {
        if modern {
          Image(systemName: "folder").font(.title3).foregroundStyle(.secondary)
        }
        SettingRow(title: L10n.PreferencesGeneral.saveLocationTitle, description: exportLocationDisplay, descriptionStyle: .subtitle) {
          Button(L10n.PreferencesGeneral.chooseButton) {
            chooseExportLocation()
          }
          .buttonStyle(.bordered)
          .controlSize(.regular)
        }
      }
      .padding(.vertical, modern ? 9 : 0)
    }

    section(L10n.PreferencesGeneral.updatesSection) {
      if modern {
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? ""
        let release = channel == UpdateChannel.beta.rawValue
          ? L10n.PreferencesAbout.updateChannelBeta : L10n.PreferencesAbout.updateChannelStable
        SettingRow(title: L10n.SettingsLayout.installed, description: "\(version) · \(release)", descriptionStyle: .subtitle) {
          Button(L10n.SettingsLayout.about + "…") {
            PreferencesNavigationState.shared.select(.about)
          }
          .controlSize(.regular)
        }
        .padding(.vertical, 9)
      } else {
        PreferencesUpdateToggles(updater: updater)
        SettingRow(title: L10n.PreferencesGeneral.lastCheckedTitle, description: nil) {
          if let lastCheck = updater.lastUpdateCheckDate {
            Text(lastCheck, style: .relative)
              .font(.caption)
              .foregroundColor(.secondary)
          } else {
            Text(L10n.PreferencesGeneral.never)
              .font(.caption)
              .foregroundColor(.secondary)
          }
        }
      }
    }

    section(L10n.PreferencesGeneral.helpSection) {
      SettingRow(title: L10n.PreferencesGeneral.restartOnboardingTitle, description: L10n.PreferencesGeneral.restartOnboardingDescription) {
        Button(L10n.PreferencesGeneral.restartButton) {
          restartOnboarding()
        }
        .buttonStyle(.bordered)
        .controlSize(.regular)
      }
      .padding(.vertical, modern ? 8 : 0)
      if modern { Divider() }
      SettingRow(
        title: L10n.PreferencesGeneral.reportIssueTitle,
        description: L10n.PreferencesGeneral.reportIssueDescription(bugReportDisplayAddress)
      ) {
        Button(L10n.PreferencesGeneral.openReportPageButton) {
          openBugReportPage()
        }
        .buttonStyle(.bordered)
        .controlSize(.regular)
      }
      .padding(.vertical, modern ? 8 : 0)
    }
  }

  private var startup: some View {
    section(L10n.PreferencesGeneral.startupSection) {
      SettingRow(title: L10n.PreferencesGeneral.startAtLoginTitle, description: L10n.PreferencesGeneral.startAtLoginDescription) {
        // Only a user toggle writes to SMAppService: the `.task` refresh below sets
        // `startAtLogin` from the real status and must not register/unregister.
        Toggle("", isOn: Binding(
          get: { startAtLogin },
          set: { newValue in
            startAtLogin = newValue
            LoginItemManager.setEnabled(newValue)
          }
        ))
          .labelsHidden()
      }
      .padding(.vertical, modern ? 8 : 0)
      if modern { Divider() }
      SettingRow(title: L10n.PreferencesGeneral.playSoundsTitle, description: L10n.PreferencesGeneral.playSoundsDescription) {
        Toggle("", isOn: $playSounds)
          .labelsHidden()
      }
      .padding(.vertical, modern ? 8 : 0)
      if modern { Divider() }
      SettingRow(title: L10n.PreferencesGeneral.menuBarIconTitle, description: L10n.PreferencesGeneral.menuBarIconDescription) {
        Toggle("", isOn: $showMenuBarIcon)
          .labelsHidden()
          .onChange(of: showMenuBarIcon) { newValue in
            AppStatusBarController.shared.setMenuBarIconVisible(newValue)
          }
      }
      .padding(.vertical, modern ? 8 : 0)
    }
  }

  private var appearance: some View {
    section(L10n.PreferencesGeneral.appearanceSection) {
      if modern {
        designRow.padding(.vertical, 9)
        Divider()
      }
      PreferencesLanguageSettingRow()
        .padding(.vertical, modern ? 8 : 0)
      if modern { Divider() }

      SettingRow(
        title: L10n.PreferencesGeneral.themeTitle,
        description: L10n.PreferencesGeneral.themeDescription,
        alignment: modern ? .center : .top
      ) {
        AppearanceModePicker(selection: $themeManager.preferredAppearance)
          .fixedSize(horizontal: modern, vertical: false)
      }
      .padding(.vertical, modern ? 7 : 0)

      if modern { Divider() } else { designRow }

      SettingRow(title: L10n.PreferencesGeneral.liquidGlassTitle, description: L10n.PreferencesGeneral.liquidGlassDescription) {
        Toggle("", isOn: $useLiquidGlass)
          .labelsHidden()
          .onChange(of: useLiquidGlass) { _ in
            SnapzyConfigurationSyncCoordinator.shared.scheduleSync(reason: .explicitChange)
          }
      }
      .padding(.vertical, modern ? 8 : 0)
    }
  }

  private var designRow: some View {
    SettingRow(title: L10n.SettingsLayout.title, description: L10n.SettingsLayout.overview, descriptionStyle: modern ? .subtitle : .hint) {
      Toggle(L10n.SettingsLayout.title, isOn: $useNewDesign)
        .labelsHidden()
    }
  }

  // MARK: - Helpers

  private var exportLocationDisplay: String {
    if exportLocation.isEmpty {
      return L10n.PreferencesGeneral.defaultSaveLocation
    }

    let folderName = URL(fileURLWithPath: exportLocation).lastPathComponent
    if fileAccessManager.hasPersistedExportPermission {
      return folderName
    }

    return L10n.PreferencesGeneral.accessNotGranted(folderName)
  }

  private func initializeExportLocation() {
    fileAccessManager.ensureExportLocationInitialized()
    exportLocation = fileAccessManager.exportLocationPath
  }

  private func chooseExportLocation() {
    if let url = fileAccessManager.chooseExportDirectory(
      message: L10n.PreferencesGeneral.chooseSaveLocationMessage,
      prompt: L10n.PreferencesGeneral.saveHereButton,
      directoryURL: fileAccessManager.resolvedExportDirectoryURL()
    ) {
      exportLocation = url.path
    }
  }

  // MARK: - Onboarding

  private func restartOnboarding() {
    OnboardingFlowView.resetOnboarding()
    NSApp.keyWindow?.close()
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
      NotificationCenter.default.post(name: .showOnboarding, object: nil)
    }
  }

  // MARK: - Help

  private var bugReportDisplayAddress: String {
    CrashReportService.bugReportURL.absoluteString.replacingOccurrences(of: "https://", with: "")
  }

  private func openBugReportPage() {
    NSWorkspace.shared.open(CrashReportService.bugReportURL)
  }
}

struct PreferencesUpdateToggles: View {
  let updater: SPUUpdater

  var body: some View {
    SettingRow(title: L10n.PreferencesGeneral.checkAutomaticallyTitle, description: L10n.PreferencesGeneral.checkAutomaticallyDescription) {
      Toggle("", isOn: Binding(
        get: { updater.automaticallyChecksForUpdates },
        set: {
          updater.automaticallyChecksForUpdates = $0
          SnapzyConfigurationSyncCoordinator.shared.scheduleSync(reason: .explicitChange)
        }
      ))
      .labelsHidden()
    }

    SettingRow(title: L10n.PreferencesGeneral.downloadAutomaticallyTitle, description: L10n.PreferencesGeneral.downloadAutomaticallyDescription) {
      Toggle("", isOn: Binding(
        get: { updater.automaticallyDownloadsUpdates },
        set: {
          updater.automaticallyDownloadsUpdates = $0
          SnapzyConfigurationSyncCoordinator.shared.scheduleSync(reason: .explicitChange)
        }
      ))
      .labelsHidden()
    }
  }
}

#Preview {
  GeneralSettingsView()
    .frame(width: 600, height: 500)
}
