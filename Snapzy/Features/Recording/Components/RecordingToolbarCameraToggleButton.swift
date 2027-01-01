//
//  RecordingToolbarCameraToggleButton.swift
//  Snapzy
//
//  Camera tile and popover for the recording toolbar.
//

import AVFoundation
import SwiftUI

struct RecordingToolbarCameraToggleButton: View {
  @ObservedObject var state: RecordingToolbarState
  @State private var isHovered = false
  @State private var showPopover = false
  @State private var showPermissionDeniedAlert = false

  private var systemName: String {
    state.captureCamera ? "video.fill" : "video.slash.fill"
  }

  private var tooltipText: String {
    guard state.captureCamera else { return L10n.Camera.off }
    return state.isStudioRecordingActive ? "\(L10n.Camera.on)\n\(L10n.Camera.studioNote)" : L10n.Camera.on
  }

  var body: some View {
    Button {
      showPopover.toggle()
    } label: {
      ToolbarIconButtonLabel(
        systemName: systemName,
        title: L10n.RecordingToolbar.tileCamera,
        showsDropdownArrow: true,
        isActive: showPopover,
        isHovered: isHovered || showPopover
      )
    }
    .buttonStyle(.plain)
    .popover(isPresented: $showPopover, arrowEdge: .bottom) {
      RecordingToolbarDevicePopover(
        title: L10n.RecordingToolbar.tileCamera,
        isOn: state.captureCamera,
        selectedDeviceID: state.cameraDeviceID,
        loadDevices: { Self.deviceItems() },
        onToggle: { $0 ? turnOnLastCamera() : selectNoCamera() },
        onSelect: selectCameraDevice,
        settings: { RecordingToolbarCameraSettings(state: state) }
      )
    }
    .onHover { isHovered = $0 }
    .help(tooltipText)
    .accessibilityLabel(L10n.Camera.options)
    .accessibilityHint(L10n.Camera.chooseInput)
    .alert(L10n.Camera.accessRequiredTitle, isPresented: $showPermissionDeniedAlert) {
      Button(L10n.Common.openSystemSettings) {
        openCameraSettings()
      }
      Button(L10n.Common.cancel, role: .cancel) {}
    } message: {
      Text(L10n.Camera.preferencesMessage)
    }
  }

  private static func deviceItems() -> [RecordingToolbarDeviceItem] {
    let captureDevices = RecordingCameraDeviceProvider.captureDevices()
    return RecordingCameraDeviceProvider.availableDevices().map { device in
      RecordingToolbarDeviceItem(
        id: device.id,
        title: device.isSystemDefault ? device.displayName : device.name,
        subtitle: device.isContinuityCamera ? L10n.Camera.continuity : nil,
        systemImage: RecordingCaptureDeviceIcon.camera(captureDevices.first { $0.uniqueID == device.id })
      )
    }
  }

  /// Turns the remembered camera back on, or the system default when it is no longer connected.
  private func turnOnLastCamera() {
    let isConnected = RecordingCameraDeviceProvider.availableDevices().contains { $0.id == state.cameraDeviceID }
    selectCameraDevice(isConnected ? state.cameraDeviceID : RecordingCameraDevice.systemDefaultID)
  }

  private func selectNoCamera() {
    state.captureCamera = false
    UserDefaults.standard.set(false, forKey: PreferencesKeys.recordingCaptureCamera)
  }

  private func selectCameraDevice(_ deviceID: String) {
    let status = AVCaptureDevice.authorizationStatus(for: .video)

    switch status {
    case .notDetermined:
      Task {
        let granted = await AVCaptureDevice.requestAccess(for: .video)
        await MainActor.run {
          if granted {
            enableCamera(deviceID)
          } else {
            presentPermissionDeniedAlert()
          }
        }
      }
    case .authorized:
      enableCamera(deviceID)
    case .denied, .restricted:
      presentPermissionDeniedAlert()
    @unknown default:
      presentPermissionDeniedAlert()
    }
  }

  private func enableCamera(_ deviceID: String) {
    state.cameraDeviceID = deviceID
    state.captureCamera = true
    UserDefaults.standard.set(deviceID, forKey: PreferencesKeys.recordingCameraDeviceID)
    UserDefaults.standard.set(true, forKey: PreferencesKeys.recordingCaptureCamera)
  }

  /// The alert cannot present from under an open popover, so close that first.
  private func presentPermissionDeniedAlert() {
    showPopover = false
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { showPermissionDeniedAlert = true }
  }

  private func openCameraSettings() {
    if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Camera") {
      NSWorkspace.shared.open(url)
    }
  }
}

#Preview {
  HStack(spacing: 4) {
    RecordingToolbarCameraToggleButton(state: RecordingToolbarState())
  }
  .padding(10)
  .background(.ultraThinMaterial)
  .clipShape(Radius.rect(Radius.card))
}
