//
//  L10n+AreaSnapping.swift
//  Snapzy
//

import Foundation

extension L10n {
  nonisolated enum AreaSnapping {
    static let title = string(
      "preferences-capture.edge-snap.title",
      defaultValue: "Snap to visible edges",
      comment: "Align a dragged selection with nearby edges"
    )
    static let hint = string(
      "preferences-capture.edge-snap.hint",
      defaultValue: "Click a highlighted panel or drag. Hold ⌘ to select freely.",
      comment: "Keyboard override for edge snapping"
    )
  }
}
