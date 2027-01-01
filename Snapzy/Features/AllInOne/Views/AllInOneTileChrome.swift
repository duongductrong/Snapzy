//
//  AllInOneTileChrome.swift
//  Snapzy
//
//  Shared tile metrics and highlight plates for glass HUD tiles (All-in-One, recording toolbar)
//

import SwiftUI

// MARK: - Shared Tile Metrics

enum AllInOneTileMetrics {
  static let tallPodHeight: CGFloat = 58
  static let compactPodHeight: CGFloat = 44
  static let tallTileHeight: CGFloat = 46
  static let compactControlHeight: CGFloat = 32
  static let tallTileMinWidth: CGFloat = 56
  static let dimensionWellWidth: CGFloat = 50
  static let dimensionWellHeight: CGFloat = 28
  static let dimensionUnitWidth: CGFloat = 24
  static let tallIconSize: CGFloat = 16.5
  static let tallIconFrameHeight: CGFloat = 19
  static let tallLabelSize: CGFloat = 10.5
  static let dropdownChevronSize: CGFloat = 8
}

// MARK: - Plates

/// Lightweight highlight plate for controls sitting *inside* a Liquid Glass pod. Uses `.quaternary`
/// on native glass so Core Animation applies `vibrantColorMatrix` with zero nested `SDFLayer`s.
struct AllInOneTilePlate<S: InsettableShape>: View {
  let shape: S
  let isHovered: Bool
  let isActive: Bool
  let usesNativeGlass: Bool

  @Environment(\.colorScheme) private var colorScheme

  var body: some View {
    // Open dropdowns reuse the neutral hover plate (native gray/white), never the accent tint.
    if isActive || isHovered {
      if usesNativeGlass {
        shape.fill(.quaternary)
      } else {
        shape
          .fill(Color.primary.opacity(colorScheme == .dark ? 0.12 : 0.08))
          .overlay {
            shape.strokeBorder(
              Color.primary.opacity(colorScheme == .dark ? 0.14 : 0.10),
              lineWidth: LiquidGlassTokens.specularLineWidth
            )
          }
      }
    }
  }
}

/// Subtle recessed fill for inline dimension wells, keycap plates, and unselected preset chips.
struct AllInOneVibrantFill<S: Shape>: View {
  let shape: S
  let usesNativeGlass: Bool
  let emphasized: Bool

  @Environment(\.colorScheme) private var colorScheme

  var body: some View {
    if usesNativeGlass {
      if #available(macOS 14.0, *) {
        if emphasized {
          shape.fill(.quaternary)
        } else {
          shape.fill(.quinary)
        }
      } else {
        shape.fill(.quaternary)
      }
    } else {
      shape.fill(
        Color.primary.opacity(
          emphasized
            ? (colorScheme == .dark ? 0.14 : 0.10)
            : (colorScheme == .dark ? 0.08 : 0.06)
        )
      )
    }
  }
}
