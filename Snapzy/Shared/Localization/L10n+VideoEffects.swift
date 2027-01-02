//
//  L10n+VideoEffects.swift
//  Snapzy
//

import Foundation

extension L10n {
  nonisolated enum VideoEffects {
    static let title = string(
      "video-editor.effects.title",
      defaultValue: "Effects",
      comment: "Sidebar for timed video effects"
    )
    static let mask = string(
      "video-editor.effects.mask",
      defaultValue: "Hide an area",
      comment: "Video area hidden for part of the timeline"
    )
    static let pixelate = string(
      "video-editor.effects.pixelate",
      defaultValue: "Pixelate",
      comment: "Add a mosaic to part of the video"
    )
    static let blur = string(
      "video-editor.effects.blur",
      defaultValue: "Blur",
      comment: "Apply a soft blur to part of the video"
    )
    static let draw = string(
      "video-editor.effects.draw",
      defaultValue: "Drag on the video to mark the area.",
      comment: "Instruction when drawing a timed video mask"
    )
    static let help = string(
      "video-editor.effects.help",
      defaultValue: "Choose an effect, then drag on the video. Check the result before sharing.",
      comment: "Instruction for choosing and editing a timed effect"
    )
    static let strength = string(
      "video-editor.effects.strength",
      defaultValue: "Strength",
      comment: "Strength of a blur or pixelation effect"
    )
    static let start = string(
      "video-editor.effects.start",
      defaultValue: "Start",
      comment: "Start time of a video effect"
    )
    static let seconds = string(
      "video-editor.effects.seconds",
      defaultValue: "s",
      comment: "Compact unit for seconds after a time field"
    )
    static let freeze = string(
      "video-editor.effects.freeze",
      defaultValue: "Freeze frame",
      comment: "Hold a video frame for a chosen duration"
    )
    static let insert = string(
      "video-editor.effects.insert",
      defaultValue: "Insert at playhead",
      comment: "Insert a still at the timeline playhead"
    )
    static let freezeHint = string(
      "video-editor.effects.freeze-hint",
      defaultValue: "Hold the current frame in silence, then resume the video.",
      comment: "Explain how a freeze frame changes playback"
    )
    static let freezeError = string(
      "video-editor.effects.freeze-error",
      defaultValue: "Choose a frame inside a video clip.",
      comment: "No decodable video frame available at the chosen time"
    )
  }
}
