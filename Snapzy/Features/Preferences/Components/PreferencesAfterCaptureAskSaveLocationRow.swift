//
//  PreferencesAfterCaptureAskSaveLocationRow.swift
//  Snapzy
//
//  After Capture "Ask Where to Save" row (#822), under Save. Turning it on
//  while Save is on hands a conflict to the matrix, which asks first.
//

import SwiftUI

struct AfterCaptureAskSaveLocationRow: View {
  @ObservedObject private var manager = PreferencesManager.shared
  @ObservedObject private var automations = AutomationStore.shared
  @Binding var pendingConflict: AfterCaptureSaveConflict?

  var body: some View {
    HStack(spacing: 12) {
      Image(systemName: "folder.badge.questionmark")
        .font(.title2)
        .foregroundColor(.secondary)
        .frame(width: 28)

      VStack(alignment: .leading, spacing: 2) {
        Text(L10n.AfterCapture.askSaveLocationAction)
          .fontWeight(.medium)
        Text(L10n.AfterCapture.askSaveLocationDescription)
          .font(.caption)
          .foregroundColor(.secondary)
      }
      .fixedSize(horizontal: false, vertical: true)

      Spacer()

      HStack(spacing: 16) {
        ForEach(CaptureType.allCases, id: \.self) { type in
          Toggle("", isOn: askBinding(type: type))
            .labelsHidden()
            .accessibilityLabel(
              L10n.AfterCapture.accessibilityLabel(L10n.AfterCapture.askSaveLocationAction, captureKind: type.displayName)
            )
            .frame(width: 70)
        }
      }
    }
    .padding(.vertical, 4)
  }

  private func askBinding(type: CaptureType) -> Binding<Bool> {
    Binding(
      get: { automations.isAskSaveLocationEnabled(for: type) },
      set: { enabled in
        if enabled, manager.isActionEnabled(.save, for: type) {
          pendingConflict = .turnOnAsk(type)
          return
        }
        automations.setAskSaveLocation(enabled, for: type)
      }
    )
  }
}
