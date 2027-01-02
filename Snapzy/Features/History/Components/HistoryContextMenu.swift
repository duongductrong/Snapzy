//
//  HistoryContextMenu.swift
//  Snapzy
//
//  Context menu for history items
//

import SwiftUI

struct HistoryContextMenu: View {
  let record: CaptureHistoryRecord
  @ObservedObject private var manager = HistoryFloatingManager.shared

  private var hasLinkedVideoProject: Bool {
    record.captureType == .video && record.hasLinkedProject
  }

  var body: some View {
    if hasLinkedVideoProject {
      Button(L10n.VideoEditor.projectContextOpenProject) {
        HistoryWindowController.shared.openItem(record, preferLinkedProject: true)
      }

      Button(L10n.VideoEditor.projectContextEditOriginalVideo) {
        HistoryWindowController.shared.openItem(record, preferLinkedProject: false)
      }
      .disabled(!record.fileExists)

      Button(L10n.VideoEditor.projectContextRevealProject) {
        HistoryWindowController.shared.revealLinkedProject(record)
      }

      Button(L10n.VideoEditor.projectContextUnlinkProject) {
        CaptureHistoryStore.shared.updateProjectLink(id: record.id, projectURL: nil)
      }

      Divider()
    }

    Button(L10n.Common.openInFinder) {
      HistoryWindowController.shared.revealInFinder([record])
    }
    .disabled(!record.fileExists)

    Button(L10n.Common.copy) {
      HistoryWindowController.shared.copyToClipboard([record])
    }
    .disabled(!record.fileExists)

    Button(L10n.CaptureRename.menuItem) {
      // After the menu closes, so the dialog is not opened mid menu tracking.
      // As a modal interaction, so the floating panel stays open (and gets focus
      // back) while the dialog takes key focus.
      DispatchQueue.main.async {
        _ = HistoryFloatingManager.shared.performModalInteraction {
          CaptureFileRenamePrompt.run(for: record.fileURL)
        }
      }
    }
    .disabled(!record.fileExists)

    if !hasLinkedVideoProject {
      Button(L10n.Common.edit) {
        HistoryWindowController.shared.openItem(record)
      }
    }

    if CloudManager.shared.isConfigured {
      Button {
        manager.uploadToCloud(record)
      } label: {
        Label(uploadMenuTitle, systemImage: uploadMenuIcon)
      }
      .disabled(manager.cloudUploadState(for: record) != nil)
    }

    let automations = AutomationStore.shared.automations(
      for: .history,
      fileKind: AutomationTriggerActions.fileKind(of: record)
    )
    if !automations.isEmpty {
      let fileExists = FileManager.default.fileExists(atPath: record.fileURL.path)
      Menu {
        ForEach(automations) { automation in
          Button {
            AutomationTriggerActions.runFromHistory(automation.id, record: record)
          } label: {
            Label(automation.displayName, systemImage: automation.symbol ?? "bolt")
          }
          .disabled(!fileExists)
        }
      } label: {
        Label(L10n.Automations.runAutomationMenu, systemImage: "bolt")
      }
    }

    Divider()

    Button(L10n.Common.delete) {
      HistoryWindowController.shared.deleteRecords([record], asksConfirmation: false)
    }
  }

  private var uploadMenuTitle: String {
    switch manager.cloudUploadState(for: record) {
    case .uploading:
      return L10n.PreferencesHistory.uploadingToCloud
    case .completed:
      return L10n.PreferencesHistory.uploadedToCloud
    case nil:
      return L10n.PreferencesHistory.uploadToCloud
    }
  }

  private var uploadMenuIcon: String {
    switch manager.cloudUploadState(for: record) {
    case .uploading:
      return "icloud.and.arrow.up"
    case .completed:
      return "checkmark.icloud"
    case nil:
      return "icloud.and.arrow.up"
    }
  }
}

struct HistoryCloudUploadOverlayView: View {
  let state: HistoryCloudUploadState
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    ZStack {
      Rectangle()
        .fill(Color.black.opacity(0.52))

      VStack(spacing: 8) {
        icon

        Text(title)
          .font(.system(size: 11, weight: .semibold))
          .foregroundColor(.white)
          .lineLimit(1)
          .minimumScaleFactor(0.85)
      }
      .padding(.horizontal, 10)
    }
    .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.96)))
  }

  @ViewBuilder
  private var icon: some View {
    switch state {
    case .uploading:
      ProgressView()
        .progressViewStyle(.circular)
        .controlSize(.small)
        .tint(.white)
    case .completed:
      Image(systemName: "checkmark.circle.fill")
        .font(.system(size: 26, weight: .semibold))
        .foregroundStyle(.white, Color.green)
    }
  }

  private var title: String {
    switch state {
    case .uploading:
      return L10n.PreferencesHistory.uploadingToCloud
    case .completed:
      return L10n.PreferencesHistory.uploadedToCloud
    }
  }
}
