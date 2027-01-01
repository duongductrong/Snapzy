//
//  ToolbarCaptureAreaToggle.swift
//  Snapzy
//
//  Toggle button for switching between area selection and fullscreen capture
//  Styled to match Apple's native macOS recording toolbar
//

import SwiftUI

enum RecordingCaptureMode: String {
  case area
  case fullscreen
  case application
}

struct ToolbarCaptureAreaToggle: View {
  @ObservedObject var state: RecordingToolbarState
  @State private var hoveredMode: RecordingCaptureMode?

  /// Toolbar order: full screen, area, application window.
  private static let modes: [RecordingCaptureMode] = [.fullscreen, .area, .application]

  var body: some View {
    HStack(spacing: ToolbarConstants.groupSpacing) {
      ForEach(Self.modes, id: \.self) { mode in
        let isSelected = state.captureMode == mode
        Button {
          state.captureMode = mode
          state.onCaptureModeChanged?(mode)
        } label: {
          ToolbarIconButtonLabel(
            systemName: mode.toolbarSystemName,
            title: mode.toolbarTileTitle,
            keycap: mode == .application ? RecordingToolbarKeycaps.applicationCapture : nil,
            isSelected: isSelected,
            isActive: isSelected,
            isHovered: hoveredMode == mode
          )
        }
        .buttonStyle(.plain)
        .onHover { hovering in
          if hovering {
            hoveredMode = mode
          } else if hoveredMode == mode {
            hoveredMode = nil
          }
        }
        .help(mode.toolbarHelp)
        .accessibilityLabel(mode.toolbarAccessibilityLabel)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
      }
    }
  }
}

private extension RecordingCaptureMode {
  var toolbarSystemName: String {
    switch self {
    case .fullscreen: "rectangle.inset.filled"
    case .area: "rectangle.dashed"
    case .application: "square.on.square"
    }
  }

  var toolbarTileTitle: String {
    switch self {
    case .fullscreen: L10n.RecordingToolbar.tileFullscreen
    case .area: L10n.RecordingToolbar.tileArea
    case .application: L10n.RecordingToolbar.tileWindow
    }
  }

  var toolbarHelp: String {
    switch self {
    case .fullscreen: L10n.RecordingToolbar.fullscreenCapture
    case .area: L10n.RecordingToolbar.areaSelection
    case .application: L10n.PreferencesShortcuts.applicationRecordingTitle
    }
  }

  var toolbarAccessibilityLabel: String {
    switch self {
    case .fullscreen: L10n.RecordingToolbar.fullscreenCapture
    case .area: L10n.RecordingToolbar.areaSelectionCapture
    case .application: L10n.PreferencesShortcuts.applicationRecordingTitle
    }
  }
}

#Preview {
  HStack(spacing: 4) {
    ToolbarCaptureAreaToggle(state: RecordingToolbarState())
  }
  .padding(10)
  .background(.ultraThinMaterial)
  .clipShape(Radius.rect(Radius.card))
}
