//
//  AllInOneToolbarPlacement.swift
//  Snapzy
//
//  Pure placement math for the unified Twin-Pod Liquid Glass All-in-One Dock.
//

import CoreGraphics
import Foundation

nonisolated enum AllInOneToolbarPlacement {
  static let screenEdgeInset: CGFloat = 12
  static let dockBelowGap: CGFloat = 16
  static let dockAboveGap: CGFloat = 14
  static let dockInsideBottomInset: CGFloat = 24

  /// Places the unified Liquid Glass dock centered below the selection.
  /// Falls back to cleanly above the selection when the Dock/bottom edge clips it,
  /// and tucks neatly inside the bottom edge for fullscreen or tall selections.
  static func actionBarOrigin(
    barSize: CGSize,
    anchorRect rect: CGRect,
    screenFrame: CGRect
  ) -> CGPoint {
    let minX = screenFrame.minX + screenEdgeInset
    let maxX = max(minX, screenFrame.maxX - barSize.width - screenEdgeInset)
    let centeredX = rect.midX - barSize.width / 2
    let safeX = max(minX, min(centeredX, maxX))

    let minY = screenFrame.minY + screenEdgeInset
    let maxY = max(minY, screenFrame.maxY - barSize.height - screenEdgeInset)

    // 1. Prefer cleanly below selection
    let belowY = rect.minY - barSize.height - dockBelowGap
    if belowY >= minY {
      return CGPoint(x: round(safeX), y: round(belowY))
    }

    // 2. Try cleanly above selection
    let aboveY = rect.maxY + dockAboveGap
    if aboveY <= maxY {
      return CGPoint(x: round(safeX), y: round(aboveY))
    }

    // 3. Tuck gracefully inside bottom edge of selection (fullscreen or tall window)
    let insideBottomY = rect.minY + dockInsideBottomInset
    let safeY = max(minY, min(insideBottomY, maxY))
    return CGPoint(x: round(safeX), y: round(safeY))
  }
}
