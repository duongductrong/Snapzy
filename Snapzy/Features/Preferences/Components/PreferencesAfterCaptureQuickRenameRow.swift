//
//  PreferencesAfterCaptureQuickRenameRow.swift
//  Snapzy
//
//  After Capture "Quick Rename" row, under Ask Where to Save. Global (not per
//  capture type): it only changes how Ask Where to Save asks, so it is
//  disabled while Ask Where to Save is off for every capture type.
//

import SwiftUI

struct AfterCaptureQuickRenameRow: View {
  @ObservedObject private var automations = AutomationStore.shared
  @AppStorage(CaptureSaveAsPrompter.quickRenameKey) private var quickRename = false

  var body: some View {
    HStack(spacing: 12) {
      Image(systemName: "character.cursor.ibeam")
        .font(.title2)
        .foregroundColor(.secondary)
        .frame(width: 28)

      VStack(alignment: .leading, spacing: 2) {
        Text(L10n.AfterCapture.quickRenameAction)
          .fontWeight(.medium)
        Text(L10n.AfterCapture.quickRenameDescription)
          .font(.caption)
          .foregroundColor(.secondary)
      }

      Spacer()

      Toggle("", isOn: $quickRename)
        .labelsHidden()
        .accessibilityLabel(L10n.AfterCapture.quickRenameAction)
        .frame(width: 156)
    }
    .padding(.vertical, 4)
    .disabled(!isAskEnabled)
    .opacity(isAskEnabled ? 1 : 0.5)
  }

  private var isAskEnabled: Bool {
    CaptureType.allCases.contains { automations.isAskSaveLocationEnabled(for: $0) }
  }
}
