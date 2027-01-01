//
//  RecordingToolbarOutputModeToggle.swift
//  Snapzy
//
//  Split Record button: the main segment records as the current output type, the chevron
//  segment switches between Video and GIF
//

import SwiftUI

/// One control for "record" and "record as what". The main segment carries the output type as its
/// label, so the type needs no tile of its own; right-clicking anywhere also switches it.
struct ToolbarRecordSplitButton: View {
  @ObservedObject var state: RecordingToolbarState
  let onRecord: () -> Void

  private enum Segment { case record, outputMode }

  private static let chevronWidth: CGFloat = 18
  private static let innerCornerRadius = Radius.ornament

  @State private var hoveredSegment: Segment?
  @State private var showPopover = false
  @Environment(\.recordingToolbarDisplayStyle) private var style

  var body: some View {
    HStack(spacing: 1) {
      recordSegment
      outputModeSegment
    }
    .fixedSize()
    .contextMenu {
      Picker(L10n.RecordingToolbar.outputModeAccessibilityPrefix, selection: outputModeBinding) {
        ForEach(RecordingOutputMode.allCases, id: \.self) { mode in
          Label(mode.displayName, systemImage: mode.iconName).tag(mode)
        }
      }
      .pickerStyle(.inline)
      .disabled(state.isPreparingToRecord)
    }
  }

  // MARK: Segments

  private var recordSegment: some View {
    let isHighlighted = hoveredSegment == .record && !state.isPreparingToRecord
    return Button {
      guard !state.isPreparingToRecord else { return }
      onRecord()
    } label: {
      // The window is sized once, so reserve the widest mode's width (hidden siblings)
      // to keep Video ↔ GIF switches from clipping the toolbar.
      ZStack {
        ForEach(RecordingOutputMode.allCases, id: \.self) { mode in
          recordLabel(mode, isHighlighted: false).hidden()
        }
        recordLabel(state.outputMode, isHighlighted: isHighlighted)
      }
      .opacity(state.isPreparingToRecord ? 0.65 : 1)
      // The plate also declares the hit shape, so the padded area stays clickable.
      .recordingToolbarHoverPlate(shape: recordShape, isVisible: isHighlighted)
    }
    .buttonStyle(.plain)
    .disabled(state.isPreparingToRecord)
    .onHover { setHover(.record, $0) }
    .help(L10n.RecordingToolbar.startRecordingAs(state.outputMode.displayName))
    .accessibilityLabel(L10n.RecordingToolbar.startRecordingAs(state.outputMode.displayName))
    .accessibilityHint(L10n.RecordingToolbar.startRecordingHint)
  }

  private var outputModeSegment: some View {
    let isHighlighted = hoveredSegment == .outputMode || showPopover
    return Button {
      showPopover.toggle()
    } label: {
      Image(systemName: "chevron.down")
        .font(.system(size: 9, weight: .bold))
        .foregroundStyle(isHighlighted ? .primary : .secondary)
        .rotationEffect(.degrees(showPopover ? 180 : 0))
        .animation(LiquidGlassTokens.hoverSpring, value: showPopover)
        .frame(width: Self.chevronWidth, height: segmentHeight)
        .recordingToolbarHoverPlate(
          shape: outputModeShape,
          isVisible: isHighlighted,
          isActive: showPopover
        )
    }
    .buttonStyle(.plain)
    .disabled(state.isPreparingToRecord)
    .onHover { setHover(.outputMode, $0) }
    .popover(isPresented: $showPopover, arrowEdge: .bottom) {
      OutputModePopoverContent(selection: state.outputMode) { mode in
        outputModeBinding.wrappedValue = mode
        showPopover = false
      }
    }
    .help(outputModeDescription)
    .accessibilityLabel(outputModeDescription)
    .accessibilityHint(L10n.RecordingToolbar.outputModeHint)
  }

  @ViewBuilder
  private func recordLabel(_ mode: RecordingOutputMode, isHighlighted: Bool) -> some View {
    if style.usesClassicRecordingToolbar {
      HStack(spacing: 5) {
        Image(systemName: "record.circle")
          .font(.system(size: ToolbarConstants.iconSize, weight: .medium))
        Text(mode.displayName)
          .font(.system(size: 13, weight: .regular))
      }
      .foregroundColor(.primary)
      .padding(.horizontal, 10)
      .frame(height: segmentHeight)
    } else {
      ToolbarIconButtonLabel(
        systemName: "record.circle",
        title: mode.displayName,
        drawsPlate: false,
        // Icon & Keycap: the type is a label, not a shortcut, so it must not look like a keycap.
        showsLabelInKeycapRow: true,
        isHovered: isHighlighted
      )
    }
  }

  // MARK: Shape

  private var segmentHeight: CGFloat {
    style.isTallPodStyle ? AllInOneTileMetrics.tallTileHeight : AllInOneTileMetrics.compactControlHeight
  }

  /// Pill ends for the text styles, the tile radius for the tall ones.
  private var outerCornerRadius: CGFloat {
    style.isTallPodStyle ? Radius.control(forHeight: segmentHeight) : segmentHeight / 2
  }

  private var recordShape: UnevenRoundedRectangle {
    segmentShape(leading: outerCornerRadius, trailing: Self.innerCornerRadius)
  }

  private var outputModeShape: UnevenRoundedRectangle {
    segmentShape(leading: Self.innerCornerRadius, trailing: outerCornerRadius)
  }

  private func segmentShape(leading: CGFloat, trailing: CGFloat) -> UnevenRoundedRectangle {
    UnevenRoundedRectangle(
      topLeadingRadius: leading,
      bottomLeadingRadius: leading,
      bottomTrailingRadius: trailing,
      topTrailingRadius: trailing,
      style: .continuous
    )
  }

  // MARK: State

  private var outputModeDescription: String {
    "\(L10n.RecordingToolbar.outputModeAccessibilityPrefix): \(state.outputMode.displayName)"
  }

  private var outputModeBinding: Binding<RecordingOutputMode> {
    Binding(
      get: { state.outputMode },
      set: { mode in
        state.outputMode = mode
        UserDefaults.standard.set(mode.rawValue, forKey: PreferencesKeys.recordingOutputMode)
      }
    )
  }

  private func setHover(_ segment: Segment, _ hovering: Bool) {
    withAnimation(LiquidGlassTokens.hoverSpring) {
      if hovering {
        hoveredSegment = segment
      } else if hoveredSegment == segment {
        hoveredSegment = nil
      }
    }
  }
}

// MARK: - Popover Content

private struct OutputModePopoverContent: View {
  let selection: RecordingOutputMode
  let onSelect: (RecordingOutputMode) -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: 4) {
      ForEach(RecordingOutputMode.allCases, id: \.self) { mode in
        OutputModeRow(
          mode: mode,
          isSelected: selection == mode
        ) {
          onSelect(mode)
        }
      }
    }
    .padding(8)
    .frame(width: 160)
  }
}

// MARK: - Output Mode Row

private struct OutputModeRow: View {
  let mode: RecordingOutputMode
  let isSelected: Bool
  let action: () -> Void

  @State private var isHovered = false

  var body: some View {
    Button(action: action) {
      HStack(spacing: 8) {
        Image(systemName: mode.iconName)
          .font(.system(size: 12))
          .foregroundColor(isSelected ? selectedInk : .secondary)
          .frame(width: 16)

        Text(mode.displayName)
          .font(.system(size: 12, weight: isSelected ? .semibold : .regular))
          .foregroundColor(isSelected ? selectedInk : .primary)

        Spacer()

        if isSelected {
          Image(systemName: "checkmark")
            .font(.system(size: 10, weight: .bold))
            .foregroundColor(selectedInk)
        }
      }
      .padding(.horizontal, 8)
      .padding(.vertical, 6)
      .liquidGlassChrome(
        shape: Capsule(style: .continuous),
        isVisible: isHovered || isSelected,
        isActive: isSelected,
        glassTint: isSelected ? .accentColor : nil
      )
    }
    .buttonStyle(.plain)
    .onHover { hovering in
      withAnimation(LiquidGlassTokens.hoverSpring) { isHovered = hovering }
    }
  }

  /// The selected row's surface carries the accent tint, so accent-coloured glyphs would sit on
  /// accent glass and the neutral label would go dark on it in Light theme.
  private var selectedInk: Color { LiquidGlassTokens.inkOnAccent }
}

#Preview {
  VStack(spacing: 12) {
    ForEach(RecordingToolbarDisplayStyle.allCases, id: \.self) { style in
      ToolbarRecordSplitButton(state: RecordingToolbarState(), onRecord: {})
        .environment(\.recordingToolbarDisplayStyle, style)
    }
  }
  .padding(10)
  .background(.ultraThinMaterial)
  .clipShape(Radius.rect(Radius.card))
}
