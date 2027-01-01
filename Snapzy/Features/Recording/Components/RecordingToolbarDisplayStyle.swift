//
//  RecordingToolbarDisplayStyle.swift
//  Snapzy
//
//  Display style plumbing for the pre-record toolbar (⌘⇧5). Reuses the All-in-One HUD styles
//  (Stacked Tiles, Compact Pills, Icons Only, Icon & Keycap) so both bars read as one system.
//

import SwiftUI

/// Same four styles, same localized titles, as the All-in-One HUD.
typealias RecordingToolbarDisplayStyle = AllInOneDisplayStyle

extension AllInOneDisplayStyle {
  /// Pre-record toolbar default: Stacked Tiles. Single source for preferences, settings,
  /// configuration defaults and the environment.
  static let recordingToolbarDefault: AllInOneDisplayStyle = .iconAndLabel

  /// `.iconOnly` keeps the classic 32pt recording toolbar controls (text Options/Record pills);
  /// the other styles render All-in-One tiles.
  var usesClassicRecordingToolbar: Bool { self == .iconOnly }

  /// Divider height that sits comfortably between the tiles of this style.
  var recordingToolbarDividerHeight: CGFloat {
    isTallPodStyle ? 30 : ToolbarConstants.dividerHeight
  }
}

private struct RecordingToolbarDisplayStyleKey: EnvironmentKey {
  static let defaultValue: RecordingToolbarDisplayStyle = .recordingToolbarDefault
}

extension EnvironmentValues {
  var recordingToolbarDisplayStyle: RecordingToolbarDisplayStyle {
    get { self[RecordingToolbarDisplayStyleKey.self] }
    set { self[RecordingToolbarDisplayStyleKey.self] = newValue }
  }
}

/// Keycaps shown by the Icon & Keycap style. Only controls with a real pre-record binding get one;
/// the rest fall back to the tile's `·` placeholder.
enum RecordingToolbarKeycaps {
  static let cancel = "esc"

  static var applicationCapture: String? {
    CaptureOverlayShortcutSettings.recordingApplicationCaptureShortcut?.displayString
  }
}
