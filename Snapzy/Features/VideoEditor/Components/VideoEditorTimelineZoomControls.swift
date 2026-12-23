//
//  VideoEditorTimelineZoomControls.swift
//  Snapzy
//
//  Compact zoom in/out/fit cluster beside the playback status badges.
//

import SwiftUI

/// Zoom controls for the track timeline: zoom out, zoom level (tap to fit),
/// zoom in. Pinch and keyboard shortcuts mirror the same viewport state.
///
/// Sized to match the status badges in the controls bar so the row reads as
/// one set of instrument chips.
struct TimelineZoomControls: View {
  let viewport: VideoEditorTimelineViewport
  /// Zoom only: scrolling changes nothing here.
  @ObservedObject private var layout: VideoEditorTimelineContentLayout
  /// Time the zoom anchors on (typically the playhead). Read on tap, not passed as a
  /// value, so the playhead moving doesn't re-render this cluster.
  let anchorTime: () -> TimeInterval

  init(viewport: VideoEditorTimelineViewport, anchorTime: @escaping () -> TimeInterval) {
    self.viewport = viewport
    self.anchorTime = anchorTime
    _layout = ObservedObject(wrappedValue: viewport.contentLayout)
  }

  private let badgeIconSize: CGFloat = 11
  private let badgeFontSize: CGFloat = 11
  private let badgeContentHeight: CGFloat = 13

  private var zoomPercentText: String {
    if viewport.isFit {
      return L10n.VideoEditorTimeline.fit
    }
    return "\(Int((viewport.zoomLevel * 100).rounded()))%"
  }

  var body: some View {
    let _ = layout.value
    HStack(spacing: 2) {
      controlButton(systemName: "minus", label: L10n.VideoEditorTimeline.zoomOut) {
        viewport.zoomOut(anchorTime: anchorTime())
      }
      .disabled(!viewport.canZoomOut)
      .help(L10n.VideoEditorTimeline.zoomOut)

      Button {
        viewport.fit()
      } label: {
        Text(zoomPercentText)
          .font(.system(size: badgeFontSize, weight: .medium).monospacedDigit())
          .foregroundColor(viewport.isFit ? .secondary : .primary)
          .lineLimit(1)
          .fixedSize(horizontal: true, vertical: false)
          .padding(.horizontal, 2)
          .frame(height: badgeContentHeight)
          .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .accessibilityLabel(L10n.VideoEditorTimeline.fit)
      .help(L10n.VideoEditorTimeline.fit)

      controlButton(systemName: "plus", label: L10n.VideoEditorTimeline.zoomIn) {
        viewport.zoomIn(anchorTime: anchorTime())
      }
      .disabled(!viewport.canZoomIn)
      .help(L10n.VideoEditorTimeline.zoomIn)
    }
    .padding(.horizontal, 10)
    .padding(.vertical, 6)
    .liquidGlassChrome(
      shape: Capsule(style: .continuous),
      isVisible: true,
      isActive: false
    )
  }

  private func controlButton(
    systemName: String,
    label: String,
    action: @escaping () -> Void
  ) -> some View {
    Button(action: action) {
      Image(systemName: systemName)
        .font(.system(size: badgeIconSize, weight: .medium))
        .foregroundColor(.secondary)
        .frame(width: badgeContentHeight, height: badgeContentHeight)
        .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityLabel(label)
  }
}
