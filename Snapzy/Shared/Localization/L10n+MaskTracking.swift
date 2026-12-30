//
//  L10n+MaskTracking.swift
//  Snapzy
//

import Foundation

extension L10n {
  nonisolated enum MaskTracking {
    static let track = string(
      "video-editor.tracking.track",
      defaultValue: "Track object",
      comment: "Button to follow the selected area for the duration of the video effect"
    )
    static let stop = string(
      "video-editor.tracking.stop",
      defaultValue: "Remove tracking",
      comment: "Remove tracking and keep a static mask at the current position"
    )
    static let progress = string(
      "video-editor.tracking.progress",
      defaultValue: "Tracking object",
      comment: "Title of the progress dialog while tracking an object in a video"
    )
    static let local = string(
      "video-editor.tracking.local",
      defaultValue: "Analyzing on this Mac",
      comment: "Status below the tracking progress ring"
    )
    static let help = string(
      "video-editor.tracking.help",
      defaultValue: "Follow this area from the current frame in both directions.",
      comment: "Help beside the object tracking button"
    )
    static let review = string(
      "video-editor.tracking.review",
      defaultValue: "Tracking active. Check the entire interval before sharing.",
      comment: "Confirmation for a tracked mask"
    )
    static let lost = string(
      "video-editor.tracking.lost",
      defaultValue: "Object lost. The effect covers the full frame wherever tracking is uncertain.",
      comment: "Warn that the blur or pixelation covers the full frame while the target is lost"
    )
    static let inspect = string(
      "video-editor.tracking.inspect",
      defaultValue: "Show first gap",
      comment: "Jump to the first frame with unreliable tracking"
    )
    static let failed = string(
      "video-editor.tracking.failed",
      defaultValue: "Couldn’t start tracking. Pause on a clear frame and select the object again.",
      comment: "The original mask remains untouched if analysis cannot start"
    )
  }
}
