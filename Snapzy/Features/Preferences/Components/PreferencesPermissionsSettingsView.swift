//
//  PermissionsSettingsView.swift
//  Snapzy
//
//  Permissions status tab showing system permission states and settings links
//

import AppKit
import AVFoundation
import SwiftUI

struct PermissionsSettingsView: View {
  @Environment(\.usesWorkspaceLayout) private var modern
  @ObservedObject private var screenCaptureManager = ScreenCaptureManager.shared
  @ObservedObject private var identityManager = AppIdentityManager.shared
  @State private var microphoneGranted = false
  @State private var accessibilityGranted = false
  @State private var saveFolderGranted = false
  @State private var isChecking = false
  @State private var hasAppeared = false

  private let fileAccessManager = SandboxFileAccessManager.shared

  // System Settings URLs
  private let screenRecordingURL =
    "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture"
  private let microphoneURL =
    "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone"
  private let accessibilityURL =
    "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"
  private let filesAndFoldersURL =
    "x-apple.systempreferences:com.apple.preference.security?Privacy_FilesAndFolders"

  var body: some View {
    Form {
      if modern {
        Section(L10n.SettingsLayout.requiredRights) { requiredPermissions }
        Section(L10n.SettingsLayout.optionalRights) { optionalPermissions }
        Section {
          status
        } footer: {
          Text(L10n.SettingsLayout.permissionsNote).font(.callout).foregroundStyle(.secondary)
        }
      } else {
        Section(L10n.Preferences.permissionsTab) {
          Text(L10n.PreferencesPermissions.intro)
            .font(.caption)
            .foregroundColor(.secondary)
          requiredPermissions
          optionalPermissions
          status
        }
      }
    }
    .formStyle(.grouped)
    .onAppear {
      hasAppeared = true
      checkAllPermissions()
    }
    .onDisappear {
      hasAppeared = false
    }
    .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
      guard hasAppeared else { return }
      checkAllPermissions()
    }
  }

  // MARK: - Permission Row Component

  @ViewBuilder
  private var requiredPermissions: some View {
    permissionRow(
      icon: "rectangle.inset.filled.and.person.filled",
      name: L10n.Onboarding.screenRecording,
      description: screenRecordingDescription,
      statusLabel: screenRecordingStatusLabel,
      statusIcon: screenRecordingStatusIcon,
      statusColor: screenRecordingStatusColor,
      isRequired: true,
      settingsURL: screenRecordingURL
    )

    permissionRow(
      icon: "folder.fill",
      name: L10n.Onboarding.saveFolder,
      description: modern ? L10n.SettingsLayout.savePermission : L10n.Onboarding.requiredForCaptures,
      statusLabel: saveFolderGranted ? L10n.PermissionRow.granted : L10n.Common.notGranted,
      statusIcon: saveFolderGranted ? "checkmark.circle.fill" : "xmark.circle.fill",
      statusColor: saveFolderGranted ? .green : .orange,
      isRequired: true,
      settingsURL: filesAndFoldersURL
    )
  }

  @ViewBuilder
  private var optionalPermissions: some View {
    permissionRow(
      icon: "mic.fill",
      name: L10n.Onboarding.microphone,
      description: L10n.Onboarding.optionalForVoiceRecording,
      statusLabel: microphoneGranted ? L10n.PermissionRow.granted : L10n.Common.notGranted,
      statusIcon: microphoneGranted ? "checkmark.circle.fill" : "xmark.circle.fill",
      statusColor: microphoneGranted ? .green : .orange,
      isRequired: false,
      settingsURL: microphoneURL
    )

    permissionRow(
      icon: "hand.raised.fill",
      name: L10n.Onboarding.accessibility,
      description: L10n.Onboarding.optionalForGlobalShortcuts,
      statusLabel: accessibilityGranted ? L10n.PermissionRow.granted : L10n.Common.notGranted,
      statusIcon: accessibilityGranted ? "checkmark.circle.fill" : "xmark.circle.fill",
      statusColor: accessibilityGranted ? .green : .orange,
      isRequired: false,
      settingsURL: accessibilityURL
    )
  }

  @ViewBuilder
  private var status: some View {
    if !identityManager.health.isHealthy {
      VStack(alignment: .leading, spacing: 6) {
        Text(L10n.Onboarding.buildIdentityNeedsAttention)
          .font(.caption)
          .fontWeight(.semibold)
          .foregroundColor(.orange)

        ForEach(identityManager.health.issues, id: \.self) { issue in
          Text("• \(issue.description)")
            .font(.caption)
            .foregroundColor(.secondary)
        }
      }
      .padding(.vertical, 4)
    }

    HStack {
      Spacer()
      Button {
        checkAllPermissions()
      } label: {
        HStack(spacing: 4) {
          if isChecking {
            ProgressView()
              .controlSize(.small)
          } else {
            Image(systemName: "arrow.clockwise")
          }
          Text(L10n.Onboarding.refreshStatus)
        }
      }
      .controlSize(.regular)
      .disabled(isChecking)
    }
    .padding(.top, 4)
  }

  private func permissionRow(
    icon: String,
    name: String,
    description: String,
    statusLabel: String,
    statusIcon: String,
    statusColor: Color,
    isRequired: Bool,
    settingsURL: String
  ) -> some View {
    HStack(spacing: 12) {
      Image(systemName: icon)
        .font(.title2)
        .foregroundColor(.secondary)
        .frame(width: 28)

      VStack(alignment: .leading, spacing: 2) {
        HStack(spacing: 6) {
          Text(name)
            .fontWeight(.medium)
          if isRequired && !modern {
            Text(L10n.PermissionRow.required)
              .font(.caption)
              .foregroundStyle(.secondary)
          }
        }
        Text(description)
          .font(.caption)
          .foregroundColor(.secondary)
      }

      Spacer()

      // Quiet tinted pill: status stays scannable without outweighing the row title.
      HStack(spacing: 4) {
        Image(systemName: statusIcon)
          .font(.system(size: 10, weight: .semibold))
        Text(statusLabel)
          .font(.system(size: 11, weight: .medium))
      }
      .foregroundStyle(statusColor)
      .lineLimit(1)
      .padding(.horizontal, 8)
      .padding(.vertical, 3)
      .background(Capsule(style: .continuous).fill(statusColor.opacity(0.14)))

      Button(L10n.Common.openSettings) {
        openSystemSettings(settingsURL)
      }
      .controlSize(modern ? .regular : .small)
    }
    .workspaceAnchor(name)
  }

  // MARK: - Permission Checking

  private func checkAllPermissions() {
    isChecking = true

    checkMicrophonePermission()
    checkAccessibilityPermission()
    checkSaveFolderPermission()

    Task {
      await checkScreenRecordingPermission()
      await MainActor.run {
        isChecking = false
      }
    }
  }

  private func checkScreenRecordingPermission() async {
    AppIdentityManager.shared.refresh(force: true)
    await screenCaptureManager.checkPermission()
  }

  private func checkMicrophonePermission() {
    let status = AVCaptureDevice.authorizationStatus(for: .audio)
    microphoneGranted = (status == .authorized)
  }

  private func checkAccessibilityPermission() {
    accessibilityGranted = AXIsProcessTrusted()
  }

  private func checkSaveFolderPermission() {
    fileAccessManager.ensureExportLocationInitialized()
    saveFolderGranted = fileAccessManager.hasPersistedExportPermission
  }

  private var screenRecordingDescription: String {
    switch screenCaptureManager.permissionStatus {
    case .granted:
      return modern ? L10n.SettingsLayout.screenPermission : L10n.Onboarding.requiredForCaptures
    case .notGranted:
      return modern ? L10n.SettingsLayout.screenPermission : L10n.Onboarding.requiredForCaptures
    case .grantedButUnavailableDueToAppIdentity:
      return L10n.Onboarding.screenRecordingIdentityBlocked
    }
  }

  private var screenRecordingStatusLabel: String {
    switch screenCaptureManager.permissionStatus {
    case .granted:
      return L10n.PermissionRow.granted
    case .notGranted:
      return L10n.Common.notGranted
    case .grantedButUnavailableDueToAppIdentity:
      return L10n.Onboarding.unavailable
    }
  }

  private var screenRecordingStatusIcon: String {
    switch screenCaptureManager.permissionStatus {
    case .granted:
      return "checkmark.circle.fill"
    case .notGranted:
      return "xmark.circle.fill"
    case .grantedButUnavailableDueToAppIdentity:
      return "exclamationmark.triangle.fill"
    }
  }

  private var screenRecordingStatusColor: Color {
    switch screenCaptureManager.permissionStatus {
    case .granted:
      return .green
    case .notGranted, .grantedButUnavailableDueToAppIdentity:
      return .orange
    }
  }

  // MARK: - System Settings Navigation

  private func openSystemSettings(_ urlString: String) {
    if let url = URL(string: urlString) {
      NSWorkspace.shared.open(url)
    }
  }
}

#Preview {
  PermissionsSettingsView()
    .frame(width: 600, height: 400)
}
