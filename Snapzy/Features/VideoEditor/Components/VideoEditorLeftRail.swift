//
//  VideoEditorLeftRail.swift
//  Snapzy
//
//  Collapsed left rail for the video editor: icon entries that expand the left
//  sidebar with the matching configuration panel.
//

import Combine
import SwiftUI

/// Vertical icon rail on the leading edge of the editor workspace. Inactive
/// entries render in secondary gray; the active entry is tinted with the
/// accent (primary) color.
struct VideoEditorLeftRail: View {
  let state: VideoEditorState
  /// The open panel; the rail follows nothing else.
  @State private var openPanel: VideoEditorLeftSidebarPanel?

  init(state: VideoEditorState) {
    self.state = state
    _openPanel = State(initialValue: state.isLeftSidebarVisible ? state.leftSidebarPanel : nil)
  }

  private enum Metrics {
    static let railWidth: CGFloat = 44
    static let buttonSize: CGFloat = 32
    static let buttonSpacing: CGFloat = 4
    static let topPadding: CGFloat = 10
    static let iconSize: CGFloat = 15
  }

  var body: some View {
    VStack(spacing: Metrics.buttonSpacing) {
      ForEach(VideoEditorLeftSidebarPanel.allCases.filter { $0 != .effects || !state.isGIF }, id: \.self) { panel in
        VideoEditorRailButton(
          panel: panel,
          isSelected: openPanel == panel
        ) {
          state.selectLeftSidebarPanel(panel)
        }
      }

      Spacer(minLength: 0)
    }
    .padding(.top, Metrics.topPadding)
    .frame(width: Metrics.railWidth)
    .frame(maxHeight: .infinity, alignment: .top)
    .onReceive(
      state.$isLeftSidebarVisible.combineLatest(state.$leftSidebarPanel)
        .map { isVisible, panel in isVisible ? panel : nil }
        .removeDuplicates()
    ) { openPanel = $0 }
  }
}

/// Single rail entry. Inactive glyphs sit in secondary gray; the selected glyph
/// takes the primary color over a soft accent surface.
struct VideoEditorRailButton: View {
  let panel: VideoEditorLeftSidebarPanel
  let isSelected: Bool
  let action: () -> Void

  @State private var isHovering = false

  var body: some View {
    Button(action: action) {
      Image(systemName: icon)
        .font(.system(size: 15, weight: .medium))
        .foregroundColor(iconColor)
        .frame(width: 32, height: 32)
        .background(surface)
        .clipShape(Radius.controlRect(forHeight: 32))
        .contentShape(Radius.controlRect(forHeight: 32))
    }
    .buttonStyle(.plain)
    .onHover { hovering in
      withAnimation(LiquidGlassTokens.hoverSpring) { isHovering = hovering }
    }
    .animation(LiquidGlassTokens.hoverSpring, value: isSelected)
    .accessibilityLabel(tooltip)
    .help(tooltip)
  }

  private var icon: String {
    switch panel {
    case .background: return "paintpalette"
    case .zoom: return "plus.magnifyingglass"
    case .text: return "textformat"
    case .cursor: return "cursorarrow.rays"
    case .camera: return "person.crop.square"
    case .captions: return "captions.bubble"
    case .effects: return "wand.and.stars"
    }
  }

  private var tooltip: String {
    switch panel {
    case .background: return L10n.Common.background
    case .zoom: return L10n.VideoEditor.zoomSettings
    case .text: return L10n.VideoEditor.textAndTitlesHint
    case .cursor: return L10n.VideoEditor.cursorSection
    case .camera: return L10n.VideoEditor.cameraSection
    case .captions: return L10n.VideoEditor.captionsSection
    case .effects: return L10n.VideoEffects.title
    }
  }

  private var iconColor: Color {
    isSelected ? ZoomColors.primary : SidebarColors.labelSecondary
  }

  private var surface: Color {
    if isSelected { return ZoomColors.primary.opacity(0.15) }
    if isHovering { return SidebarColors.itemHover.opacity(0.35) }
    return .clear
  }
}
