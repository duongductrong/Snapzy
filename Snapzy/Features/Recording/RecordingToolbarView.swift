//
//  RecordingToolbarView.swift
//  Snapzy
//
//  Pre-record toolbar with options menu and record/cancel buttons
//  Styled to match Apple's native macOS recording toolbar aesthetic
//
//  Layout: [✕] | [📷] | [□ □] | [🎥 🎙 🔊] | [Options▾] [Record]
//

import SwiftUI

struct RecordingToolbarView: View {
  @ObservedObject var state: RecordingToolbarState
  var displayStyle: RecordingToolbarDisplayStyle = .recordingToolbarDefault
  let onRecord: () -> Void
  let onCapture: () -> Void
  let onCancel: () -> Void

  var body: some View {
    HStack(spacing: ToolbarConstants.itemSpacing) {
      // Close button
      ToolbarIconButton(
        systemName: "xmark",
        action: onCancel,
        accessibilityLabel: L10n.RecordingToolbar.cancelRecording,
        title: L10n.RecordingToolbar.tileClose,
        keycap: RecordingToolbarKeycaps.cancel
      )

      RecordingToolbarDivider()

      // Capture screenshot button
      ToolbarIconButton(
        systemName: "camera",
        action: onCapture,
        accessibilityLabel: L10n.RecordingToolbar.captureScreenshot,
        title: L10n.RecordingToolbar.tileScreenshot
      )

      RecordingToolbarDivider()

      // Capture mode toggle (fullscreen / area)
      ToolbarCaptureAreaToggle(state: state)

      RecordingToolbarDivider()

      // Audio quick controls
      HStack(spacing: ToolbarConstants.groupSpacing) {
        RecordingToolbarCameraToggleButton(state: state)
        ToolbarMicToggleButton(state: state)
        ToolbarSystemAudioToggleButton(state: state)
      }

      RecordingToolbarDivider()

      // Options menu (text button with chevron)
      ToolbarOptionsMenu(state: state)

      // Record button group: [Record <badge>] [▼]
      HStack(spacing: displayStyle.usesClassicRecordingToolbar ? 1 : ToolbarConstants.groupSpacing) {
        RecordButtonWithBadge(state: state, onRecord: onRecord)

        ToolbarOutputModeDropdown(state: state)
      }
      .fixedSize()
    }
    .padding(.horizontal, ToolbarConstants.horizontalPadding)
    .padding(.vertical, ToolbarConstants.verticalPadding)
    .environment(\.recordingToolbarDisplayStyle, displayStyle)
    // No `GlassEffectContainer` here: the bar's material is the window's `NSVisualEffectView`, and
    // controls highlight with plates, so there is no glass to batch. A container around plain
    // content re-composites the whole bar whenever a control's state changes.
    .accessibilityElement(children: .contain)
    .accessibilityLabel(L10n.RecordingToolbar.toolbarAccessibility)
  }
}

#Preview {
  RecordingToolbarView(
    state: RecordingToolbarState(),
    onRecord: {},
    onCapture: {},
    onCancel: {}
  )
  .padding()
}
