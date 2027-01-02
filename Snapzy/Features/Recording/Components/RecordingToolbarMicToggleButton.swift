//
//  ToolbarMicToggleButton.swift
//  Snapzy
//
//  Microphone tile and popover for the recording toolbar
//

import AVFoundation
import SwiftUI

struct ToolbarMicToggleButton: View {
  @ObservedObject var state: RecordingToolbarState
  @State private var isHovered = false
  @State private var showPopover = false
  @State private var showPermissionDeniedAlert = false

  private var systemName: String {
    state.captureMicrophone ? "mic.fill" : "mic.slash.fill"
  }

  private var accessibilityLabel: String {
    L10n.Microphone.options
  }

  private var tooltipText: String {
    state.captureMicrophone ? L10n.Microphone.on : L10n.Microphone.off
  }

  var body: some View {
    Button {
      showPopover.toggle()
    } label: {
      ToolbarIconButtonLabel(
        systemName: systemName,
        title: L10n.RecordingToolbar.tileMicrophone,
        showsDropdownArrow: true,
        isActive: showPopover,
        isHovered: isHovered || showPopover
      )
    }
    .buttonStyle(.plain)
    .popover(isPresented: $showPopover, arrowEdge: .bottom) {
      RecordingToolbarDevicePopover(
        title: L10n.RecordingToolbar.microphoneInput,
        isOn: state.captureMicrophone,
        selectedDeviceID: state.microphoneDeviceID,
        loadDevices: { Self.deviceItems() },
        onToggle: { $0 ? turnOnLastMicrophone() : selectNoMicrophone() },
        onSelect: selectMicrophoneDevice,
        settings: { EmptyView() }
      )
    }
    .onHover { isHovered = $0 }
    .help(tooltipText)
    .accessibilityLabel(accessibilityLabel)
    .accessibilityHint(L10n.Microphone.chooseInput)
    .alert(L10n.Microphone.accessRequiredTitle, isPresented: $showPermissionDeniedAlert) {
      Button(L10n.Common.openSystemSettings) {
        openMicrophoneSettings()
      }
      Button(L10n.Common.cancel, role: .cancel) {}
    } message: {
      Text(L10n.Microphone.preferencesMessage)
    }
  }

  private static func deviceItems() -> [RecordingToolbarDeviceItem] {
    let captureDevices = RecordingMicrophoneDeviceProvider.captureDevices()
    return RecordingMicrophoneDeviceProvider.availableDevices().map { device in
      RecordingToolbarDeviceItem(
        id: device.id,
        title: device.displayName,
        systemImage: RecordingCaptureDeviceIcon.microphone(captureDevices.first { $0.uniqueID == device.id })
      )
    }
  }

  /// Turns the remembered microphone back on, or the system default when it is no longer connected.
  private func turnOnLastMicrophone() {
    let isConnected = RecordingMicrophoneDeviceProvider.availableDevices()
      .contains { $0.id == state.microphoneDeviceID }
    selectMicrophoneDevice(isConnected ? state.microphoneDeviceID : RecordingMicrophoneDevice.systemDefaultID)
  }

  private func selectNoMicrophone() {
    state.captureMicrophone = false
  }

  private func selectMicrophoneDevice(_ deviceID: String) {
    let status = AVCaptureDevice.authorizationStatus(for: .audio)

    switch status {
    case .notDetermined:
      Task {
        let granted = await AVCaptureDevice.requestAccess(for: .audio)
        await MainActor.run {
          if granted {
            enableMicrophone(deviceID)
          } else {
            presentPermissionDeniedAlert()
          }
        }
      }
    case .authorized:
      enableMicrophone(deviceID)
    case .denied, .restricted:
      presentPermissionDeniedAlert()
    @unknown default:
      enableMicrophone(deviceID)
    }
  }

  private func enableMicrophone(_ deviceID: String) {
    state.microphoneDeviceID = deviceID
    state.captureMicrophone = true
    UserDefaults.standard.set(deviceID, forKey: PreferencesKeys.recordingMicrophoneDeviceID)
  }

  /// The alert cannot present from under an open popover, so close that first.
  private func presentPermissionDeniedAlert() {
    showPopover = false
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { showPermissionDeniedAlert = true }
  }

  private func openMicrophoneSettings() {
    if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone") {
      NSWorkspace.shared.open(url)
    }
  }
}

#Preview {
  HStack(spacing: 4) {
    ToolbarMicToggleButton(state: RecordingToolbarState())
  }
  .padding(10)
  .background(.ultraThinMaterial)
  .clipShape(Radius.rect(Radius.card))
}
