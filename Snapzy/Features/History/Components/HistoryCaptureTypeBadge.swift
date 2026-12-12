//
//  HistoryCaptureTypeBadge.swift
//  Snapzy
//
//  Bottom-trailing badge on Capture History cards. Shows the capture type glyph and,
//  when the record is soft-linked to a saved `.snapzy` package, grows into a single
//  liquid-glass capsule led by the project document icon instead of stacking a second pill.
//  Uses the same overlay glass chrome as `HistoryCardRemoveButton` so both corners match.
//

import AppKit
import SwiftUI

struct HistoryCaptureTypeBadge: View {
  let systemIconName: String
  let linkedProjectName: String?
  var height: CGFloat = 30

  private var isLinked: Bool { linkedProjectName != nil }
  private var glyphSize: CGFloat { height * 0.38 }
  private var labelSize: CGFloat { max(10, height * 0.37) }

  var body: some View {
    HStack(spacing: 0) {
      if isLinked {
        projectSegment
        Rectangle()
          .fill(LiquidGlassTokens.inkOverlay.opacity(0.22))
          .frame(width: 1, height: height * 0.46)
      }

      Image(systemName: systemIconName)
        .font(.system(size: glyphSize, weight: .semibold))
        .frame(width: height, height: height)
    }
    .foregroundColor(LiquidGlassTokens.inkOverlay)
    .frame(height: height)
    .liquidGlassControl(
      isActive: false,
      in: Capsule(style: .continuous),
      emphasis: .overlay,
      showsRestingSurface: true
    )
    .fixedSize()
    .animation(.easeOut(duration: 0.2), value: isLinked)
    .help(linkedProjectName.map(L10n.VideoEditor.projectLinkedBadgeTooltip) ?? "")
    .accessibilityElement(children: .ignore)
    .accessibilityHidden(!isLinked)
    .accessibilityLabel(linkedProjectName.map(L10n.VideoEditor.projectLinkedBadgeTooltip) ?? "")
  }

  private var projectSegment: some View {
    HStack(spacing: 4) {
      projectIcon
      Text(L10n.VideoEditor.projectLinkedBadgeLabel)
        .font(.system(size: labelSize, weight: .semibold))
        .lineLimit(1)
    }
    .padding(.leading, height * 0.2)
    .padding(.trailing, height * 0.26)
    .transition(.opacity.combined(with: .scale(scale: 0.9, anchor: .trailing)))
  }

  /// The `.snapzy` document icon (same artwork Finder shows for project packages),
  /// falling back to an SF Symbol if the bundled `.icns` is missing.
  @ViewBuilder
  private var projectIcon: some View {
    let iconSide = height * 0.72
    if let image = Self.projectDocumentIcon {
      Image(nsImage: image)
        .resizable()
        .interpolation(.high)
        .aspectRatio(contentMode: .fit)
        .frame(width: iconSide, height: iconSide)
        .shadow(color: .black.opacity(0.25), radius: 1, y: 0.5)
    } else {
      Image(systemName: "doc.fill")
        .font(.system(size: glyphSize, weight: .semibold))
    }
  }

  private static let projectDocumentIcon: NSImage? = {
    if let url = Bundle.main.url(forResource: "SnapzyProjectIcon", withExtension: "icns") {
      return NSImage(contentsOf: url)
    }
    return NSImage(named: "SnapzyProjectIcon")
  }()
}
