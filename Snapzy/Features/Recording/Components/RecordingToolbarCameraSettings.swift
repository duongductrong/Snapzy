//
//  RecordingToolbarCameraSettings.swift
//  Snapzy
//
//  Shape, size and mirroring of the camera overlay, shown in the camera popover
//

import SwiftUI

/// Every change applies to the live overlay, so the popover stays open. The settings dim instead of
/// disappearing while the camera is off, which keeps the popover from resizing.
struct RecordingToolbarCameraSettings: View {
  @ObservedObject var state: RecordingToolbarState

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      Divider()
        .padding(.vertical, 5)

      settingRow(L10n.Camera.shape) {
        RecordingToolbarPopoverSegments(
          items: RecordingCameraShape.allCases,
          selection: state.cameraShape,
          onSelect: selectShape
        ) { shape in
          Image(systemName: shape.systemImage)
            .help(shape.displayName)
            .accessibilityLabel(shape.displayName)
        }
      }

      settingRow(L10n.Camera.size) {
        RecordingToolbarPopoverSegments(
          items: RecordingCameraSize.allCases,
          selection: state.cameraSize,
          onSelect: selectSize
        ) { size in
          Text(size.displayName)
        }
      }

      settingRow(L10n.Camera.mirrorCamera) {
        Toggle(L10n.Camera.mirrorCamera, isOn: Binding(get: { state.cameraMirrored }, set: setMirrored))
          .labelsHidden()
          .toggleStyle(.switch)
          .controlSize(.mini)
      }

      if state.isStudioRecordingActive {
        // Informational: Studio keeps the camera editable after recording.
        Text(L10n.Camera.studioNote)
          .font(.system(size: 10.5))
          .foregroundStyle(.secondary)
          .fixedSize(horizontal: false, vertical: true)
      }
    }
    .font(.system(size: 12))
    .padding(.horizontal, 8)
    .padding(.bottom, 4)
    .disabled(!state.captureCamera)
    .opacity(state.captureCamera ? 1 : 0.4)
  }

  /// Label and control on one line, or stacked when a translation is too long for that.
  private func settingRow(_ title: String, @ViewBuilder control: () -> some View) -> some View {
    let control = control()
    return ViewThatFits(in: .horizontal) {
      HStack {
        Text(title).lineLimit(1)
        Spacer(minLength: 8)
        control
      }
      VStack(alignment: .leading, spacing: 4) {
        Text(title)
        control
      }
    }
  }

  private func selectShape(_ shape: RecordingCameraShape) {
    state.cameraShape = shape
    UserDefaults.standard.set(shape.rawValue, forKey: PreferencesKeys.recordingCameraShape)
  }

  private func selectSize(_ size: RecordingCameraSize) {
    state.cameraSize = size
    UserDefaults.standard.set(size.rawValue, forKey: PreferencesKeys.recordingCameraSize)
  }

  private func setMirrored(_ isMirrored: Bool) {
    state.cameraMirrored = isMirrored
    UserDefaults.standard.set(isMirrored, forKey: PreferencesKeys.recordingCameraMirrored)
  }
}
