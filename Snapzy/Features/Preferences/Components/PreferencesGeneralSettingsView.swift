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
  @Environment(\.openWindow) private var openWindow
  @ObservedObject private var themeManager = ThemeManager.shared

  @State private var startAtLogin = LoginItemManager.isEnabled
  private let fileAccessManager = SandboxFileAccessManager.shared

  private var updater: SPUUpdater {
    UpdaterManager.shared.updater
  }

  var body: some View {
    Form {
      Section(L10n.PreferencesGeneral.startupSection) {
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

        SettingRow(title: L10n.PreferencesGeneral.playSoundsTitle, description: L10n.PreferencesGeneral.playSoundsDescription) {
          Toggle("", isOn: $playSounds)
            .labelsHidden()
        }

        SettingRow(title: L10n.PreferencesGeneral.menuBarIconTitle, description: L10n.PreferencesGeneral.menuBarIconDescription) {
          Toggle("", isOn: $showMenuBarIcon)
            .labelsHidden()
            .onChange(of: showMenuBarIcon) { newValue in
              AppStatusBarController.shared.setMenuBarIconVisible(newValue)
            }
        }
      }

      Section(L10n.PreferencesGeneral.appearanceSection) {
        PreferencesLanguageSettingRow()

        SettingRow(
          title: L10n.PreferencesGeneral.themeTitle,
          description: L10n.PreferencesGeneral.themeDescription,
          alignment: .top
        ) {
          AppearanceModePicker(selection: $themeManager.preferredAppearance)
            .fixedSize(horizontal: true, vertical: false)
        }

        SettingRow(title: L10n.PreferencesGeneral.liquidGlassTitle, description: L10n.PreferencesGeneral.liquidGlassDescription) {
          Toggle("", isOn: $useLiquidGlass)
            .labelsHidden()
            .onChange(of: useLiquidGlass) { _ in
              SnapzyConfigurationSyncCoordinator.shared.scheduleSync(reason: .explicitChange)
            }
        }
      }

      Section(L10n.PreferencesGeneral.storageSection) {
        SettingRow(title: L10n.PreferencesGeneral.saveLocationTitle, description: exportLocationDisplay, descriptionStyle: .subtitle) {
          Button(L10n.PreferencesGeneral.chooseButton) {
            chooseExportLocation()
          }
          .buttonStyle(.bordered)
          .controlSize(.regular)
        }
      }

      Section(L10n.PreferencesGeneral.updatesSection) {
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

      Section(L10n.PreferencesGeneral.helpSection) {
        SettingRow(title: L10n.PreferencesGeneral.restartOnboardingTitle, description: L10n.PreferencesGeneral.restartOnboardingDescription) {
          Button(L10n.PreferencesGeneral.restartButton) {
            restartOnboarding()
          }
          .buttonStyle(.bordered)
          .controlSize(.regular)
        }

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
      }
    }
    .formStyle(.grouped)
    .task {
      // The cached value can be stale if the login item changed in System Settings.
      startAtLogin = await LoginItemManager.refreshedStatus()
    }
    .onAppear {
      startAtLogin = LoginItemManager.isEnabled
      initializeExportLocation()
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

#Preview {
  GeneralSettingsView()
    .frame(width: 600, height: 500)
}
