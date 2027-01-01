//
//  AnnotateQuickPropertiesBar.swift
//  Snapzy
//
//  Contextual quick properties bar for common annotation styling.
//

import SnapzyMeasureCore
import SwiftUI

private enum QuickPropertiesDensity {
  case regular
  case compact

  var rowSpacing: CGFloat {
    switch self {
    case .regular: return 12
    case .compact: return 6
    }
  }

  var groupSpacing: CGFloat {
    switch self {
    case .regular: return Spacing.sm
    case .compact: return 6
    }
  }

  var horizontalPadding: CGFloat {
    switch self {
    case .regular: return Spacing.md
    case .compact: return 10
    }
  }

  var contextChipWidth: CGFloat {
    30
  }

  var selectionInfoWidth: CGFloat {
    switch self {
    case .regular: return 108
    case .compact: return 76
    }
  }

  var selectionStyleControlWidth: CGFloat {
    switch self {
    case .regular: return 224
    case .compact: return 192
    }
  }

  var selectionToolPickerWidth: CGFloat {
    switch self {
    case .regular: return 176
    case .compact: return 148
    }
  }

  var strokeControlWidth: CGFloat {
    switch self {
    case .regular: return 184
    case .compact: return 146
    }
  }

  var textSizeControlWidth: CGFloat {
    switch self {
    case .regular: return 184
    case .compact: return 146
    }
  }

  var watermarkTextControlWidth: CGFloat {
    switch self {
    case .regular: return 210
    case .compact: return 158
    }
  }

  var watermarkStyleControlWidth: CGFloat {
    switch self {
    case .regular: return 142
    case .compact: return 124
    }
  }

  var opacityControlWidth: CGFloat {
    switch self {
    case .regular: return 220
    case .compact: return 184
    }
  }

  var rotationControlWidth: CGFloat {
    switch self {
    case .regular: return 232
    case .compact: return 196
    }
  }

  var annotationRotationControlWidth: CGFloat {
    switch self {
    case .regular: return 132
    case .compact: return 112
    }
  }

  var cornerControlWidth: CGFloat {
    switch self {
    case .regular: return 190
    case .compact: return 154
    }
  }

  var blurTypeControlWidth: CGFloat {
    let buttonCount = CGFloat(BlurType.allCases.count)
    let spacing: CGFloat = 5
    switch self {
    case .regular:
      return buttonCount * 28 + (buttonCount - 1) * spacing + 48
    case .compact:
      return buttonCount * 24 + (buttonCount - 1) * spacing + 40
    }
  }

  var toolPickerWidth: CGFloat {
    switch self {
    case .regular: return 148
    case .compact: return 124
    }
  }

  var sliderWidth: CGFloat {
    switch self {
    case .regular: return 96
    case .compact: return 56
    }
  }

  var controlButtonWidth: CGFloat {
    switch self {
    case .regular: return 28
    case .compact: return 24
    }
  }

}

struct AnnotateQuickPropertiesBar: View {
  @ObservedObject var state: AnnotateState
  var inspector = false
  var hasPrimaryButtons = false

  private let fillColors: [Color] = [.clear, .red, .orange, .yellow, .green, .blue, .purple, .white, .black]
  private let textBackgroundColors: [Color] = [.clear, .white, .black, .yellow, .blue]
  private let selectionStyleTools: [AnnotationToolType] = [.selection, .rectangle, .arrow, .text, .watermark, .highlighter]

  static func strokeColors(for tool: AnnotationToolType?) -> [Color] {
    let colors: [Color] = [.red, .orange, .yellow, .green, .blue, .purple, .white, .black]
    return tool == .spotlight ? [.clear] + colors : colors
  }

  var body: some View {
    if inspector {
      ViewThatFits(in: .vertical) {
        inspectorContent.fixedSize()
        ScrollView { inspectorContent }
      }
      // With a compact toolbar the color and width rows move into this popover.
      // Leave room for both arrowheads before falling back to scrolling.
      .frame(maxHeight: hasPrimaryButtons ? 426 : 500)
      .fixedSize(horizontal: true, vertical: true)
    } else {
      classicBar
    }
  }

  private var inspectorContent: some View {
    VStack(alignment: .leading, spacing: 10) {
      Text(state.quickPropertiesContextTitle)
        .font(.headline)
        .padding(.horizontal, QuickPropertiesDensity.regular.horizontalPadding)
      if state.showsQuickPropertiesBar {
        activePropertiesContent(density: .regular, includesCounterHint: true)
      } else {
        idlePropertiesContent(density: .regular)
      }
    }
    .padding(.vertical, 12)
  }

  private var classicBar: some View {
    ViewThatFits(in: .horizontal) {
      barContent(density: .regular)
      barContent(density: .compact)
      barContent(density: .compact, includesCounterHint: false)
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    .clipped()
  }

  @ViewBuilder
  private func barContent(density: QuickPropertiesDensity, includesCounterHint: Bool = true) -> some View {
    // One effect container per bar, applied inside `ViewThatFits` so only the variant that is
    // actually laid out gets one: the row's glass is evaluated in a single pass rather than once
    // per control, and neighbours merge when they light up together.
    if state.showsQuickPropertiesBar {
      activePropertiesContent(density: density, includesCounterHint: includesCounterHint)
        .liquidGlassGroup(spacing: Spacing.xs)
    } else {
      idlePropertiesContent(density: density)
        .liquidGlassGroup(spacing: Spacing.xs)
    }
  }

  private func activePropertiesContent(density: QuickPropertiesDensity, includesCounterHint: Bool) -> some View {
    let arrowInspector = inspector && state.quickPropertiesSupportsArrowStyle
    let showStrokeColor = state.quickPropertiesSupportsStrokeColor && !(hasPrimaryButtons && arrowInspector)
    let showFill = state.quickPropertiesSupportsFill
    let showTextBackground = state.quickPropertiesSupportsTextBackground
    let showTextPresentation = state.quickPropertiesSupportsTextPresentation
    let showTextFontSize = state.quickPropertiesSupportsTextFontSize
    let showWatermark = state.quickPropertiesSupportsWatermark
    let showBlurType = state.quickPropertiesSupportsBlurType
    let showStrokeWidth = state.quickPropertiesSupportsStrokeWidth && !(hasPrimaryButtons && arrowInspector)
    let showCornerRadius = state.quickPropertiesSupportsCornerRadius
    let showLineStyle = state.quickPropertiesSupportsLineStyle
    let showArrowStyle = state.quickPropertiesSupportsArrowStyle
    let showTextSnap = state.quickPropertiesSupportsHighlighterTextSnapping
    let showMeasureAxis = state.quickPropertiesSupportsMeasureAxis
    let showMeasureUnit = state.quickPropertiesSupportsMeasureUnit
    let showMagnifier = state.quickPropertiesSupportsMagnifier
    let showTranslation = state.quickPropertiesSelectedAnnotationCount == 1 && state.selectedTranslation != nil
    let showAnnotationRotation = state.quickPropertiesSupportsAnnotationRotation
    let hasEditableStyleControls = showTranslation
      || showStrokeColor
      || showFill
      || showTextBackground
      || showTextFontSize
      || showWatermark
      || showBlurType
      || showStrokeWidth
      || showCornerRadius
      || showLineStyle
      || showArrowStyle
      || showAnnotationRotation
      || showMagnifier
    let showSelectionStyle = state.quickPropertiesShowsSelectionStyle && !hasEditableStyleControls
    let showSelectionInfo = state.quickPropertiesSelectedAnnotationCount > 0 && showSelectionStyle
    let hasBeforeTextPresentation = showStrokeColor || showFill
    let hasBeforeTextBackground = hasBeforeTextPresentation || showTextPresentation
    let hasBeforeTextFontSize = hasBeforeTextBackground || showTextBackground
    let hasBeforeWatermarkText = hasBeforeTextFontSize || showTextFontSize
    let hasBeforeWatermarkStyle = hasBeforeWatermarkText || showWatermark
    let hasBeforeWatermarkOpacity = hasBeforeWatermarkStyle || showWatermark
    let hasBeforeWatermarkRotation = hasBeforeWatermarkOpacity || showWatermark
    let hasBeforeBlurType = hasBeforeWatermarkRotation || showWatermark
    let hasBeforeSpotlightOpacity = hasBeforeBlurType || showBlurType
    let hasBeforeStrokeWidth = hasBeforeSpotlightOpacity || state.quickPropertiesSupportsSpotlightOpacity
    let hasBeforeCornerRadius = hasBeforeStrokeWidth || showStrokeWidth
    let hasBeforeLineStyle = hasBeforeCornerRadius || showCornerRadius
    let hasBeforeArrowStyle = hasBeforeLineStyle || showLineStyle
    let hasBeforeAnnotationRotation = hasBeforeArrowStyle || showArrowStyle
    let hasBeforeTextSnap = hasBeforeAnnotationRotation || showAnnotationRotation

    let layout = inspector
      ? AnyLayout(VStackLayout(alignment: .leading, spacing: 12))
      : AnyLayout(HStackLayout(spacing: density.rowSpacing))
    return layout {
      if !inspector {
        contextChip(density: density)
          .frame(width: density.contextChipWidth, alignment: .leading)
      }

      activePropertySlot(
        isVisible: showTranslation,
        isEnabled: state.editorMode == .annotate,
        showsLeadingDivider: false,
        width: nil
      ) {
        QuickTranslationControl(
          state: state,
          buttonWidth: density.controlButtonWidth,
          groupSpacing: density.groupSpacing
        )
      }

      activePropertySlot(
        isVisible: showSelectionInfo,
        isEnabled: true,
        showsLeadingDivider: false,
        width: density.selectionInfoWidth
      ) {
        QuickSelectionInfoControl(
          count: state.quickPropertiesSelectedAnnotationCount,
          groupSpacing: density.groupSpacing
        )
      }

      activePropertySlot(
        isVisible: showSelectionStyle,
        isEnabled: state.editorMode == .annotate,
        showsLeadingDivider: showSelectionInfo,
        width: density.selectionStyleControlWidth
      ) {
        QuickSelectionStyleControl(
          selectedTool: state.selectedTool,
          tools: selectionStyleTools,
          isEnabled: state.editorMode == .annotate,
          width: density.selectionToolPickerWidth,
          buttonWidth: density.controlButtonWidth,
          groupSpacing: density.groupSpacing
        ) { tool in
          state.activateTool(tool)
        }
      }

      activePropertySlot(
        isVisible: showStrokeColor,
        isEnabled: state.quickPropertiesSupportsStrokeColor,
        showsLeadingDivider: false,
        width: nil
      ) {
        QuickPropertiesColorPopoverControl(
          title: colorTitle,
          selectedColor: state.quickStrokeColorBinding,
          colors: Self.strokeColors(for: state.quickPropertiesTool),
          role: .annotationStroke,
          quickColorLimit: density == .regular ? 4 : 2,
          groupSpacing: density.groupSpacing
        )
      }

      activePropertySlot(
        isVisible: showFill,
        isEnabled: state.quickPropertiesSupportsFill,
        showsLeadingDivider: showStrokeColor,
        width: nil
      ) {
        QuickPropertiesColorPopoverControl(
          title: L10n.Common.fill,
          selectedColor: state.quickFillColorBinding,
          colors: fillColors,
          role: .annotationFill,
          quickColorLimit: density == .regular ? 4 : 2,
          groupSpacing: density.groupSpacing
        )
      }

      activePropertySlot(
        isVisible: showTextPresentation,
        isEnabled: state.quickPropertiesSupportsTextPresentation,
        showsLeadingDivider: hasBeforeTextPresentation,
        width: nil
      ) {
        QuickTextPresentationControl(
          buttonWidth: density.controlButtonWidth,
          groupSpacing: density.groupSpacing,
          selectedPresentation: state.quickTextPresentation,
          onSelect: state.setTextPresentation
        )
      }

      activePropertySlot(
        isVisible: showTextBackground,
        isEnabled: state.quickPropertiesSupportsTextBackground,
        showsLeadingDivider: hasBeforeTextBackground,
        width: nil
      ) {
        QuickPropertiesColorPopoverControl(
          title: L10n.Common.background,
          selectedColor: state.quickTextBackgroundBinding,
          colors: textBackgroundColors,
          role: .textBackground,
          quickColorLimit: density == .regular ? 3 : 1,
          groupSpacing: density.groupSpacing
        )
      }

      activePropertySlot(
        isVisible: showTextFontSize,
        isEnabled: state.quickPropertiesSupportsTextFontSize,
        showsLeadingDivider: hasBeforeTextFontSize,
        width: density.textSizeControlWidth
      ) {
        QuickTextFontSizeControl(
          value: state.quickTextFontSizeBinding,
          sliderWidth: density.sliderWidth,
          groupSpacing: density.groupSpacing
        )
      }

      activePropertySlot(
        isVisible: showWatermark,
        isEnabled: state.quickPropertiesSupportsWatermark,
        showsLeadingDivider: hasBeforeWatermarkText,
        width: density.watermarkTextControlWidth
      ) {
        QuickWatermarkTextControl(
          text: state.quickWatermarkTextBinding,
          groupSpacing: density.groupSpacing
        )
      }

      activePropertySlot(
        isVisible: showWatermark,
        isEnabled: state.quickPropertiesSupportsWatermark,
        showsLeadingDivider: hasBeforeWatermarkStyle,
        width: density.watermarkStyleControlWidth
      ) {
        QuickWatermarkStyleControl(
          selectedStyle: state.quickWatermarkStyleBinding,
          buttonWidth: density.controlButtonWidth,
          groupSpacing: density.groupSpacing
        )
      }

      activePropertySlot(
        isVisible: showWatermark,
        isEnabled: state.quickPropertiesSupportsWatermark,
        showsLeadingDivider: hasBeforeWatermarkOpacity,
        width: density.opacityControlWidth
      ) {
        QuickWatermarkOpacityControl(
          value: state.quickWatermarkOpacityBinding,
          sliderWidth: density.sliderWidth,
          groupSpacing: density.groupSpacing
        )
      }

      activePropertySlot(
        isVisible: showWatermark,
        isEnabled: state.quickPropertiesSupportsWatermark,
        showsLeadingDivider: hasBeforeWatermarkRotation,
        width: density.rotationControlWidth
      ) {
        QuickWatermarkRotationControl(
          value: state.quickWatermarkRotationBinding,
          sliderWidth: density.sliderWidth,
          groupSpacing: density.groupSpacing
        )
      }

      activePropertySlot(
        isVisible: showBlurType,
        isEnabled: state.quickPropertiesSupportsBlurType,
        showsLeadingDivider: hasBeforeBlurType,
        width: density.blurTypeControlWidth
      ) {
        QuickBlurTypeControl(
          selectedType: state.quickBlurTypeBinding,
          buttonWidth: density.controlButtonWidth,
          groupSpacing: density.groupSpacing
        )
      }

      activePropertySlot(
        isVisible: showBlurType,
        isEnabled: state.quickPropertiesSupportsBlurType && state.hasImage && !state.isSensitiveRedactionScanning && state.editorMode == .annotate && !state.isCropInteractionActive,
        showsLeadingDivider: true,
        width: nil
      ) {
        QuickAutoRedactControl(
          state: state,
          buttonWidth: density.controlButtonWidth,
          groupSpacing: density.groupSpacing
        )
      }

      activePropertySlot(
        isVisible: state.quickPropertiesSupportsSpotlightOpacity,
        isEnabled: state.quickPropertiesSupportsSpotlightOpacity,
        showsLeadingDivider: hasBeforeSpotlightOpacity,
        width: density.opacityControlWidth
      ) {
        QuickSpotlightOpacityControl(
          value: state.quickSpotlightOpacityBinding,
          sliderWidth: density.sliderWidth,
          groupSpacing: density.groupSpacing
        )
      }

      activePropertySlot(
        isVisible: showStrokeWidth,
        isEnabled: state.quickPropertiesSupportsStrokeWidth,
        showsLeadingDivider: hasBeforeStrokeWidth,
        width: density.strokeControlWidth
      ) {
        QuickStrokeWidthControl(
          title: state.quickStrokeWidthLabel,
          iconName: state.quickStrokeWidthIcon,
          value: state.quickStrokeWidthBinding,
          displayText: state.quickStrokeWidthDisplayText,
          sliderWidth: density.sliderWidth,
          groupSpacing: density.groupSpacing,
          onEditingChanged: { isEditing in
            state.setQuickPropertiesControlEditing(isEditing)
          }
        )
      }

      activePropertySlot(
        isVisible: showCornerRadius,
        isEnabled: state.quickPropertiesSupportsCornerRadius,
        showsLeadingDivider: hasBeforeCornerRadius,
        width: density.cornerControlWidth
      ) {
        QuickCornerRadiusControl(
          value: state.quickCornerRadiusBinding,
          sliderWidth: density.sliderWidth,
          groupSpacing: density.groupSpacing
        )
      }

      activePropertySlot(
        isVisible: showLineStyle && !arrowInspector,
        isEnabled: state.quickPropertiesSupportsLineStyle,
        showsLeadingDivider: hasBeforeLineStyle,
        width: nil
      ) {
        QuickLineStyleControl(
          selectedStyle: state.quickLineStyleBinding,
          buttonWidth: density.controlButtonWidth,
          groupSpacing: density.groupSpacing
        )
      }

      if arrowInspector {
        EditorArrowControls(state: state)
      }

      activePropertySlot(
        isVisible: showArrowStyle && !arrowInspector,
        isEnabled: state.quickPropertiesSupportsArrowStyle,
        showsLeadingDivider: hasBeforeArrowStyle,
        width: nil
      ) {
        QuickArrowStyleControl(
          selectedStyle: state.quickArrowStyleBinding,
          selectedType: state.quickArrowTypeBinding,
          bendDirection: state.quickArrowBendDirectionBinding,
          startHead: state.quickArrowStartHeadBinding,
          endHead: state.quickArrowEndHeadBinding,
          showsBendDirection: state.quickPropertiesSupportsArrowBendDirection,
          showsEndpoints: state.quickPropertiesSupportsArrowEndpoints,
          buttonWidth: density.controlButtonWidth,
          groupSpacing: density.groupSpacing
        )
      }

      activePropertySlot(
        isVisible: showAnnotationRotation,
        isEnabled: true,
        showsLeadingDivider: hasBeforeAnnotationRotation,
        width: density.annotationRotationControlWidth
      ) {
        QuickAnnotationRotationControl(
          degrees: state.quickAnnotationRotationDegrees,
          groupSpacing: density.groupSpacing,
          onCommit: state.setQuickAnnotationRotation
        )
      }

      activePropertySlot(
        isVisible: state.quickPropertiesSupportsStamp,
        isEnabled: true,
        showsLeadingDivider: showAnnotationRotation,
        width: nil
      ) {
        AnnotateStampQuickControls(
          state: state,
          sliderWidth: density.sliderWidth,
          groupSpacing: density.groupSpacing,
          vertical: inspector
        )
      }

      activePropertySlot(
        isVisible: showTextSnap,
        isEnabled: true,
        showsLeadingDivider: hasBeforeTextSnap,
        width: nil
      ) {
        QuickTextSnapControl(
          isEnabled: state.quickHighlighterTextSnappingBinding,
          buttonWidth: density.controlButtonWidth,
          groupSpacing: density.groupSpacing
        )
      }

      activePropertySlot(
        isVisible: showMeasureAxis,
        isEnabled: true,
        showsLeadingDivider: hasBeforeTextSnap || showTextSnap,
        width: nil
      ) {
        QuickMeasureAxisControl(
          axis: state.quickMeasureAxisBinding,
          buttonWidth: density.controlButtonWidth,
          groupSpacing: density.groupSpacing
        )
      }

      activePropertySlot(
        isVisible: showMeasureUnit,
        isEnabled: true,
        showsLeadingDivider: hasBeforeTextSnap || showTextSnap || showMeasureAxis,
        width: nil
      ) {
        QuickMeasureUnitControl(
          unit: state.quickMeasureUnitBinding,
          buttonWidth: density.controlButtonWidth,
          groupSpacing: density.groupSpacing
        )
      }

      activePropertySlot(
        isVisible: showMagnifier,
        isEnabled: true,
        showsLeadingDivider: hasBeforeTextSnap || showTextSnap || showMeasureAxis || showMeasureUnit,
        width: nil
      ) {
        QuickMagnifierControl(
          style: state.quickMagnifierStyle,
          buttonWidth: density.controlButtonWidth,
          groupSpacing: density.groupSpacing,
          vertical: inspector,
          update: { change in state.updateMagnifierStyle(change) }
        )
      }

      if includesCounterHint, state.quickPropertiesMode == .toolDefaults, state.selectedTool == .magnifier {
        gestureHint(L10n.AnnotateUI.magnifierGestureHint)
      }

      if includesCounterHint, state.quickPropertiesMode == .toolDefaults, state.selectedTool == .measure {
        gestureHint(L10n.AnnotateUI.measureGestureHint)
      }

      if includesCounterHint, state.quickPropertiesMode == .toolDefaults, state.selectedTool == .stamp {
        gestureHint(L10n.AnnotateStamp.gestureHint)
      }

      if includesCounterHint, state.selectedTool == .counter {
        gestureHint(L10n.AnnotateUI.counterGestureHint)
      }
    }
    .fixedSize(horizontal: true, vertical: false)
    .padding(.horizontal, density.horizontalPadding)
    .padding(.vertical, Spacing.sm)
  }

  private func gestureHint(_ text: String) -> some View {
    Text(text)
      .font(.caption)
      .foregroundStyle(.secondary)
      .fixedSize(horizontal: !inspector, vertical: true)
      .frame(maxWidth: inspector ? 260 : nil, alignment: .leading)
  }

  private func idlePropertiesContent(density: QuickPropertiesDensity) -> some View {
    HStack(spacing: density.rowSpacing) {
      idleContextChip(density: density)
        .frame(width: density.contextChipWidth, alignment: .leading)

      if state.quickPropertiesShowsSelectionStyle {
        stableSlot(isEnabled: state.editorMode == .annotate, width: density.selectionStyleControlWidth) {
          QuickSelectionStyleControl(
            selectedTool: state.selectedTool,
            tools: selectionStyleTools,
            isEnabled: state.editorMode == .annotate,
            width: density.selectionToolPickerWidth,
            buttonWidth: density.controlButtonWidth,
            groupSpacing: density.groupSpacing
          ) { tool in
            state.activateTool(tool)
          }
        }
      }
    }
    .fixedSize(horizontal: true, vertical: false)
    .padding(.horizontal, density.horizontalPadding)
    .padding(.vertical, Spacing.sm)
  }

  private func stableSlot<Content: View>(
    isEnabled: Bool,
    width: CGFloat?,
    @ViewBuilder content: () -> Content
  ) -> some View {
    content()
      .frame(width: width, alignment: .leading)
      .disabled(!isEnabled)
      .opacity(isEnabled ? 1 : 0.26)
  }

  @ViewBuilder
  private func activePropertySlot<Content: View>(
    isVisible: Bool,
    isEnabled: Bool,
    showsLeadingDivider: Bool,
    width: CGFloat?,
    @ViewBuilder content: () -> Content
  ) -> some View {
    if isVisible {
      if showsLeadingDivider && !inspector {
        QuickPropertiesDivider()
      }
      stableSlot(isEnabled: isEnabled, width: inspector ? nil : width) {
        content()
      }
    }
  }

  private var colorTitle: String {
    state.quickPropertiesTool == .text ? L10n.Common.text : L10n.Common.color
  }

  @ViewBuilder
  private func contextChip(density: QuickPropertiesDensity) -> some View {
    let icon = state.quickPropertiesTool?.icon ?? "slider.horizontal.3"
    let title = state.quickPropertiesContextTitle

    compactContextChip(
      icon: icon,
      title: title,
      isSelectedItem: state.quickPropertiesMode == .selectedItem
    )
    .help(state.selectedTool == .counter ? L10n.AnnotateUI.counterGestureHint : title)
  }

  @ViewBuilder
  private func idleContextChip(density: QuickPropertiesDensity) -> some View {
    let isSelectionTool = state.selectedTool == .selection
    let icon = isSelectionTool ? state.selectedTool.icon : "slider.horizontal.3"
    let title = isSelectionTool ? L10n.Annotate.selectionTool : L10n.AnnotateContext.defaults(L10n.AnnotateUI.annotation)

    compactContextChip(
      icon: icon,
      title: title,
      isSelectedItem: false
    )
  }

  private func compactContextChip(icon: String, title: String, isSelectedItem: Bool) -> some View {
    Image(systemName: icon)
      .font(.system(size: 11, weight: .semibold))
      .foregroundColor(.primary)
      .frame(width: 28, height: 26)
      .background(
        Circle()
          .fill(Color.accentColor.opacity(isSelectedItem ? 0.18 : 0.1))
      )
      .overlay(
        Circle()
          .stroke(Color.accentColor.opacity(0.35), lineWidth: 1)
      )
      .help(title)
      .accessibilityLabel(title)
  }
}

/// Control heights in the quick-properties bar. The bar mixes two rows: a 26pt tool row that has
/// to line up with the main toolbar, and 24pt property chips that read tighter on purpose because
/// they are much denser. Both derive their corner radius from these, via `Radius`.
enum QuickPropertiesMetrics {
  static let toolRow: CGFloat = 26
  static let chip = ControlMetrics.propertyChip
}

private struct QuickSelectionStyleControl: View {
  let selectedTool: AnnotationToolType
  let tools: [AnnotationToolType]
  let isEnabled: Bool
  let width: CGFloat
  let buttonWidth: CGFloat
  let groupSpacing: CGFloat
  let action: (AnnotationToolType) -> Void

  var body: some View {
    QuickPropertiesGroup(title: L10n.Common.style, spacing: groupSpacing) {
      QuickToolPicker(
        selectedTool: selectedTool,
        tools: tools,
        isEnabled: isEnabled,
        width: width,
        buttonWidth: buttonWidth,
        action: action
      )
    }
  }
}

private struct QuickToolPicker: View {
  let selectedTool: AnnotationToolType
  let tools: [AnnotationToolType]
  let isEnabled: Bool
  let width: CGFloat
  let buttonWidth: CGFloat
  let action: (AnnotationToolType) -> Void

  var body: some View {
    HStack(spacing: 5) {
      ForEach(tools, id: \.self) { tool in
        Button {
          action(tool)
        } label: {
          Image(systemName: tool.icon)
            .font(.system(size: 12, weight: .semibold))
            .foregroundColor(selectedTool == tool ? LiquidGlassTokens.inkPrimary : .secondary)
            .frame(width: buttonWidth, height: QuickPropertiesMetrics.toolRow)
            .liquidGlassControl(
              isActive: selectedTool == tool,
              cornerRadius: Radius.control(forHeight: QuickPropertiesMetrics.toolRow),
              activeGlassTint: nil
            )
        }
        .buttonStyle(.plain)
        .disabled(!isEnabled)
        .opacity(isEnabled ? 1 : 0.4)
        .help(tool.displayName)
      }
    }
    .frame(width: width, alignment: .leading)
  }
}

private struct QuickPropertiesColorPopoverControl: View {
  let title: String
  @Binding var selectedColor: Color
  let colors: [Color]
  let role: AnnotateColorPaletteRole
  let quickColorLimit: Int
  let groupSpacing: CGFloat

  @ObservedObject private var paletteStore = AnnotateColorPaletteStore.shared
  @State private var showsPopover = false

  var body: some View {
    QuickPropertiesGroup(title: title, spacing: groupSpacing) {
      HStack(spacing: 5) {
        Button {
          showsPopover.toggle()
        } label: {
          HStack(spacing: 5) {
            QuickPropertiesColorSwatch(
              color: selectedColor,
              isSelected: false,
              size: 16
            )
            Image(systemName: "chevron.down")
              .font(.system(size: 8, weight: .bold))
              .foregroundColor(.secondary)
          }
          .frame(width: 42, height: QuickPropertiesMetrics.toolRow)
          .liquidGlassControl(
            isActive: false,
            cornerRadius: Radius.control(forHeight: QuickPropertiesMetrics.toolRow)
          )
        }
        .buttonStyle(.plain)
        .help(title)
        .popover(isPresented: $showsPopover, arrowEdge: .bottom) {
          QuickPropertiesColorPopover(
            title: title,
            selectedColor: $selectedColor,
            colors: colors,
            role: role
          ) {
            showsPopover = false
          }
        }

        ForEach(Array(paletteStore.favoriteColors(for: role).prefix(quickColorLimit)), id: \.self) { color in
          Button {
            selectedColor = color
          } label: {
            QuickPropertiesColorSwatch(
              color: color,
              isSelected: AnnotateColorPaletteStore.colorsMatch(selectedColor, color),
              size: 16
            )
            .frame(width: 22, height: 26)
          }
          .buttonStyle(.plain)
          .help(L10n.Common.favorite)
          .annotateColorDraggable(color, sourceFavoriteRole: role)
        }
      }
    }
  }
}

struct QuickPropertiesColorPopover: View {
  let title: String
  @Binding var selectedColor: Color
  let colors: [Color]
  let role: AnnotateColorPaletteRole
  let dismiss: () -> Void

  @ObservedObject private var paletteStore = AnnotateColorPaletteStore.shared
  @State private var draftCustomColor = Color.red
  @State private var activeDraftTarget: ColorDraftTarget?
  @State private var originalSelectedColor: Color?
  @State private var showsFavoriteSelectionPopover = false

  private enum ColorDraftTarget {
    case customPalette
    case favorite
  }

  private let columns = Array(
    repeating: GridItem(.fixed(24), spacing: 8),
    count: 5
  )

  var body: some View {
    VStack(alignment: .leading, spacing: Spacing.sm) {
      Text(title)
        .font(Typography.labelMedium)
        .foregroundColor(SidebarColors.labelSecondary)
        .lineLimit(1)

      let favorites = favoriteColors
      if !favorites.isEmpty {
        Text(L10n.Common.favorite)
          .font(Typography.labelSmall)
          .foregroundColor(SidebarColors.labelSecondary)

        LazyVGrid(columns: columns, alignment: .leading, spacing: 8) {
          ForEach(favorites, id: \.self) { color in
            favoriteColorButton(color)
          }

          if canAddFavorite {
            favoriteDropSlot
          }
        }
      } else {
        Text(L10n.Common.favorite)
          .font(Typography.labelSmall)
          .foregroundColor(SidebarColors.labelSecondary)

        favoriteEmptyDropTarget
      }

      Divider()

      Text(L10n.Common.colors)
        .font(Typography.labelSmall)
        .foregroundColor(SidebarColors.labelSecondary)

      LazyVGrid(columns: columns, alignment: .leading, spacing: 8) {
        ForEach(colors, id: \.self) { color in
          paletteColorButton(color, overlayAction: nil, overlayHelp: "")
        }

        ForEach(paletteStore.customColors, id: \.self) { color in
          paletteColorButton(
            color,
            overlayAction: {
              paletteStore.removeColor(color)
            },
            overlayHelp: L10n.Common.deleteAction
          )
        }

        if activeDraftTarget == .customPalette {
          draftCustomColorButton
        }

        if activeDraftTarget != .customPalette {
          Button {
            beginCustomColorDraft()
          } label: {
            AnnotateAddColorSwatch(size: 22)
          }
          .buttonStyle(.plain)
          .help(L10n.Common.custom)
          .accessibilityLabel(L10n.Common.custom)
        }
      }

      if activeDraftTarget == .customPalette {
        colorPickerPanel
          .padding(.top, 2)
      }
    }
    .padding(12)
    .frame(width: 196, alignment: .leading)
    .onAppear {
      syncDraftColor(with: selectedColor)
    }
    .onChange(of: selectedColor) { color in
      syncDraftColor(with: color)
    }
    .onChange(of: favoriteColors.count) { count in
      if count >= AnnotateColorPaletteStore.maximumFavoriteColorCount {
        closeFavoriteSelectionPopover()
      }
    }
    .onDisappear {
      showsFavoriteSelectionPopover = false
      cancelCustomColorDraftIfNeeded(keepFavoriteSelectionPopoverOpen: false)
    }
  }

  private var favoriteColors: [Color] {
    paletteStore.favoriteColors(for: role)
  }

  private var canAddFavorite: Bool {
    favoriteColors.count < AnnotateColorPaletteStore.maximumFavoriteColorCount
  }

  private var favoriteVaultColors: [Color] {
    guard canAddFavorite else { return [] }

    return (colors + paletteStore.customColors).reduce(into: [Color]()) { result, color in
      guard !AnnotateColorPaletteStore.isClear(color),
            !paletteStore.isFavorite(color, for: role),
            !result.contains(where: { AnnotateColorPaletteStore.colorsMatch($0, color) })
      else {
        return
      }

      result.append(color)
    }
  }

  private var favoriteDropSlot: some View {
    QuickPropertiesFavoriteDropSlot(
      onTap: showFavoriteSelectionPopover
    ) { payload in
      handleFavoriteDrop(payload)
    }
    .popover(isPresented: $showsFavoriteSelectionPopover, arrowEdge: .trailing) {
      favoriteSelectionPopover
    }
  }

  private var favoriteEmptyDropTarget: some View {
    QuickPropertiesFavoriteEmptyDropTarget(
      onTap: showFavoriteSelectionPopover
    ) { payload in
      handleFavoriteDrop(payload)
    }
    .popover(isPresented: $showsFavoriteSelectionPopover, arrowEdge: .trailing) {
      favoriteSelectionPopover
    }
  }

  private var favoriteSelectionPopover: some View {
    VStack(alignment: .leading, spacing: Spacing.sm) {
      Text(L10n.Common.colors)
        .font(Typography.labelSmall)
        .foregroundColor(SidebarColors.labelSecondary)

      LazyVGrid(columns: columns, alignment: .leading, spacing: 8) {
        ForEach(favoriteVaultColors, id: \.self) { color in
          favoriteVaultColorButton(color)
        }

        if activeDraftTarget == .favorite {
          draftFavoriteColorButton
        }

        if activeDraftTarget != .favorite && canAddFavorite {
          Button {
            beginFavoriteColorDraft()
          } label: {
            AnnotateAddColorSwatch(size: 22)
          }
          .buttonStyle(.plain)
          .help(L10n.Common.custom)
          .accessibilityLabel(L10n.Common.custom)
        }
      }

      if activeDraftTarget == .favorite {
        colorPickerPanel
          .padding(.top, 2)
      }
    }
    .padding(12)
    .frame(width: 196, alignment: .leading)
    .onDisappear {
      if activeDraftTarget == .favorite {
        cancelColorDraft(keepFavoriteSelectionPopoverOpen: false)
      }
    }
  }

  private var draftFavoriteColorButton: some View {
    QuickPropertiesColorSwatch(
      color: draftCustomColor,
      isSelected: true,
      size: 22
    )
    .contentShape(Circle())
    .onTapGesture {
      selectedColor = draftCustomColor
    }
    .frame(width: 24, height: 24)
    .help(L10n.Common.custom)
  }

  private var draftCustomColorButton: some View {
    QuickPropertiesColorSwatch(
      color: draftCustomColor,
      isSelected: AnnotateColorPaletteStore.colorsMatch(selectedColor, draftCustomColor),
      size: 22
    )
    .contentShape(Circle())
    .onTapGesture {
      selectedColor = draftCustomColor
    }
    .frame(width: 24, height: 24)
    .help(L10n.Common.custom)
  }

  private var colorPickerPanel: some View {
    AnnotateCustomColorPickerPanel(
      selectedColor: $selectedColor,
      draftColor: $draftCustomColor,
      onCancel: {
        cancelColorDraft()
      },
      onApply: applyColorDraft
    )
  }

  private func favoriteVaultColorButton(_ color: Color) -> some View {
    QuickPropertiesPaletteColorButton(
      color: color,
      title: AnnotateColorPaletteStore.isClear(color) ? L10n.Common.none : title,
      isSelected: AnnotateColorPaletteStore.colorsMatch(selectedColor, color),
      sourceFavoriteRole: nil,
      overlayAction: nil,
      overlayHelp: "",
      onSelect: {
        addVaultColorToFavorites(color)
      }
    )
  }

  private func favoriteColorButton(_ color: Color) -> some View {
    QuickPropertiesPaletteColorButton(
      color: color,
      title: AnnotateColorPaletteStore.isClear(color) ? L10n.Common.none : title,
      isSelected: AnnotateColorPaletteStore.colorsMatch(selectedColor, color),
      sourceFavoriteRole: role,
      overlayAction: {
        paletteStore.removeFavorite(color, for: role)
      },
      overlayHelp: L10n.Common.deleteAction,
      onDropPayload: { payload in
        handleFavoriteDrop(payload, targetColor: color)
      },
      onSelect: {
        selectColorAndDismiss(color)
      }
    )
  }

  private func paletteColorButton(
    _ color: Color,
    overlayAction: (() -> Void)?,
    overlayHelp: String
  ) -> some View {
    QuickPropertiesPaletteColorButton(
      color: color,
      title: AnnotateColorPaletteStore.isClear(color) ? L10n.Common.none : title,
      isSelected: AnnotateColorPaletteStore.colorsMatch(selectedColor, color),
      sourceFavoriteRole: nil,
      overlayAction: overlayAction,
      overlayHelp: overlayHelp,
      onSelect: {
        selectColorAndDismiss(color)
      }
    )
  }

  private func handleFavoriteDrop(_ payload: AnnotateColorDragPayload) {
    guard canAcceptFavoriteDrop(payload) else { return }

    paletteStore.acceptFavoriteDrop(
      payload,
      for: role
    )
    if !canAddFavorite {
      closeFavoriteSelectionPopover()
    }
  }

  private func handleFavoriteDrop(
    _ payload: AnnotateColorDragPayload,
    targetColor: Color
  ) {
    guard canAcceptFavoriteDrop(payload) else { return }

    paletteStore.acceptFavoriteDrop(
      payload,
      for: role,
      targetColor: targetColor
    )
    if !canAddFavorite {
      closeFavoriteSelectionPopover()
    }
  }

  private func canAcceptFavoriteDrop(_ payload: AnnotateColorDragPayload) -> Bool {
    paletteStore.isFavorite(payload.color, for: role) || canAddFavorite
  }

  private func syncDraftColor(with color: Color) {
    guard !AnnotateColorPaletteStore.isClear(color) else { return }
    draftCustomColor = color
  }

  private func selectColorAndDismiss(_ color: Color) {
    originalSelectedColor = nil
    activeDraftTarget = nil
    showsFavoriteSelectionPopover = false
    selectedColor = color
    dismiss()
  }

  private func beginCustomColorDraft() {
    showsFavoriteSelectionPopover = false
    beginColorDraft(target: .customPalette)
  }

  private func showFavoriteSelectionPopover() {
    guard canAddFavorite else {
      closeFavoriteSelectionPopover()
      return
    }

    if activeDraftTarget == .customPalette {
      cancelColorDraft()
    }

    showsFavoriteSelectionPopover = true
  }

  private func beginFavoriteColorDraft() {
    guard canAddFavorite else {
      closeFavoriteSelectionPopover()
      return
    }

    beginColorDraft(target: .favorite)
  }

  private func beginColorDraft(target: ColorDraftTarget) {
    if activeDraftTarget != nil {
      cancelColorDraft()
    }

    originalSelectedColor = selectedColor
    syncDraftColor(with: selectedColor)
    selectedColor = draftCustomColor
    activeDraftTarget = target
  }

  private func applyColorDraft() {
    guard !AnnotateColorPaletteStore.isClear(draftCustomColor) else { return }

    let target = activeDraftTarget

    switch target {
    case .customPalette:
      paletteStore.addColor(draftCustomColor)
    case .favorite:
      guard canAddFavorite else {
        cancelColorDraft(keepFavoriteSelectionPopoverOpen: false)
        return
      }

      paletteStore.addColor(draftCustomColor)
      paletteStore.addFavorite(draftCustomColor, for: role)
    case nil:
      return
    }

    selectedColor = draftCustomColor
    originalSelectedColor = nil
    activeDraftTarget = nil
    if target == .favorite {
      showsFavoriteSelectionPopover = false
    }
  }

  private func cancelColorDraft(keepFavoriteSelectionPopoverOpen: Bool = true) {
    let target = activeDraftTarget
    let shouldKeepFavoriteSelectionPopover = target == .favorite && keepFavoriteSelectionPopoverOpen

    guard let originalSelectedColor else {
      activeDraftTarget = nil
      if target == .favorite {
        showsFavoriteSelectionPopover = shouldKeepFavoriteSelectionPopover
      }
      return
    }

    selectedColor = originalSelectedColor
    draftCustomColor = originalSelectedColor
    self.originalSelectedColor = nil
    activeDraftTarget = nil
    if target == .favorite {
      showsFavoriteSelectionPopover = shouldKeepFavoriteSelectionPopover
    }
  }

  private func cancelCustomColorDraftIfNeeded(keepFavoriteSelectionPopoverOpen: Bool = true) {
    guard activeDraftTarget != nil else { return }
    cancelColorDraft(keepFavoriteSelectionPopoverOpen: keepFavoriteSelectionPopoverOpen)
  }

  private func closeFavoriteSelectionPopover() {
    showsFavoriteSelectionPopover = false
    if activeDraftTarget == .favorite {
      cancelColorDraft(keepFavoriteSelectionPopoverOpen: false)
    }
  }

  private func addVaultColorToFavorites(_ color: Color) {
    guard canAddFavorite else {
      closeFavoriteSelectionPopover()
      return
    }

    originalSelectedColor = nil
    activeDraftTarget = nil
    paletteStore.addFavorite(color, for: role)
    selectedColor = color
    showsFavoriteSelectionPopover = false
  }
}

private struct QuickPropertiesPaletteColorButton: View {
  let color: Color
  let title: String
  let isSelected: Bool
  let sourceFavoriteRole: AnnotateColorPaletteRole?
  let overlayAction: (() -> Void)?
  let overlayHelp: String
  var onDropPayload: ((AnnotateColorDragPayload) -> Void)? = nil
  let onSelect: () -> Void

  var body: some View {
    if let onDropPayload {
      content
        .onDrop(of: AnnotateColorDragPayload.supportedContentTypes, isTargeted: $isDropTargeted) { providers in
          AnnotateColorDragPayload.load(from: providers) { payload in
            guard let payload else { return }
            onDropPayload(payload)
          }
        }
    } else {
      content
    }
  }

  @State private var isDropTargeted = false

  private var content: some View {
    ZStack(alignment: .topTrailing) {
      QuickPropertiesColorSwatch(
        color: color,
        isSelected: isSelected,
        size: 22
      )
      .contentShape(Circle())
      .onTapGesture(perform: onSelect)
      .help(title)
      .annotateColorDraggable(color, sourceFavoriteRole: sourceFavoriteRole)

      if let overlayAction {
        Button(action: overlayAction) {
          Image(systemName: "xmark.circle.fill")
            .font(.system(size: 11, weight: .semibold))
            .symbolRenderingMode(.palette)
            .foregroundStyle(Color.white, Color.secondary.opacity(0.9))
            .background(
              Circle()
                .fill(SidebarColors.itemDefault)
                .frame(width: 8, height: 8)
            )
        }
        .buttonStyle(.plain)
        .offset(x: 5, y: -5)
        .help(overlayHelp)
      }

      if isDropTargeted {
        Circle()
          .stroke(Color.accentColor.opacity(0.75), lineWidth: 2)
          .frame(width: 28, height: 28)
      }
    }
    .frame(width: 24, height: 24)
  }
}

private struct QuickPropertiesFavoriteEmptyDropTarget: View {
  let onTap: () -> Void
  let onDropPayload: (AnnotateColorDragPayload) -> Void

  @State private var isTargeted = false

  var body: some View {
    HStack(spacing: 6) {
      Image(systemName: isTargeted ? "arrow.down" : "plus")
        .font(.system(size: 10, weight: .semibold))
        .foregroundColor(isTargeted ? .accentColor : .secondary)
        .frame(width: 24, height: 24)
        .background(Circle().fill(isTargeted ? Color.accentColor.opacity(0.1) : SidebarColors.itemDefault.opacity(0.55)))
        .overlay(
          Circle()
            .stroke(
              isTargeted ? Color.accentColor.opacity(0.65) : Color.secondary.opacity(0.35),
              style: StrokeStyle(lineWidth: 1, dash: [3, 2])
            )
        )

      Text(L10n.Common.dragColorsHere)
        .font(Typography.labelSmall)
        .lineLimit(1)
    }
    .foregroundColor(isTargeted ? .accentColor : SidebarColors.labelSecondary)
    .frame(maxWidth: .infinity, minHeight: 38, alignment: .leading)
    .contentShape(Rectangle())
    .help(L10n.Common.custom)
    .accessibilityLabel(L10n.Common.custom)
    .onTapGesture(perform: onTap)
    .accessibilityAddTraits(.isButton)
    .onDrop(of: AnnotateColorDragPayload.supportedContentTypes, isTargeted: $isTargeted) { providers in
      AnnotateColorDragPayload.load(from: providers) { payload in
        guard let payload else { return }
        onDropPayload(payload)
      }
    }
  }
}

private struct QuickPropertiesFavoriteDropSlot: View {
  let onTap: () -> Void
  let onDropPayload: (AnnotateColorDragPayload) -> Void

  @State private var isTargeted = false

  var body: some View {
    Image(systemName: isTargeted ? "arrow.down" : "plus")
      .font(.system(size: 9, weight: .semibold))
      .foregroundColor(isTargeted ? .accentColor : .secondary)
      .frame(width: 22, height: 22)
      .background(Circle().fill(SidebarColors.itemDefault.opacity(0.55)))
      .overlay(
        Circle()
          .stroke(
            isTargeted ? Color.accentColor.opacity(0.65) : Color.secondary.opacity(0.35),
            style: StrokeStyle(lineWidth: 1, dash: [3, 2])
          )
      )
      .frame(width: 24, height: 24)
      .help(L10n.Common.custom)
      .contentShape(Circle())
      .onTapGesture(perform: onTap)
      .accessibilityLabel(L10n.Common.custom)
      .accessibilityAddTraits(.isButton)
      .onDrop(of: AnnotateColorDragPayload.supportedContentTypes, isTargeted: $isTargeted) { providers in
        AnnotateColorDragPayload.load(from: providers) { payload in
          guard let payload else { return }
          onDropPayload(payload)
        }
      }
  }
}

private struct QuickPropertiesColorSwatch: View {
  let color: Color
  let isSelected: Bool
  let size: CGFloat

  var body: some View {
    ZStack {
      Circle()
        .fill(AnnotateColorPaletteStore.isClear(color) ? Color.clear : color)
        .frame(width: size, height: size)
        .overlay(
          Circle()
            .strokeBorder(
              isSelected ? Color.accentColor : Color.secondary.opacity(0.35),
              lineWidth: isSelected ? 2 : 1
            )
        )

      if AnnotateColorPaletteStore.isClear(color) {
        Circle()
          .stroke(Color.secondary.opacity(0.35), lineWidth: 1)
          .frame(width: size, height: size)
        Image(systemName: "slash.circle")
          .font(.system(size: max(9, size * 0.5), weight: .semibold))
          .foregroundColor(.secondary)
      }
    }
  }
}

struct QuickPropertiesGroup<Content: View>: View {
  let title: String
  let spacing: CGFloat
  let content: Content

  init(title: String, @ViewBuilder content: () -> Content) {
    self.title = title
    spacing = Spacing.sm
    self.content = content()
  }

  init(title: String, spacing: CGFloat, @ViewBuilder content: () -> Content) {
    self.title = title
    self.spacing = spacing
    self.content = content()
  }

  var body: some View {
    HStack(spacing: spacing) {
      Text(title)
        .font(Typography.labelSmall)
        .foregroundColor(SidebarColors.labelSecondary)
        .lineLimit(1)
        .minimumScaleFactor(0.82)
        .fixedSize(horizontal: true, vertical: false)
      content
    }
  }
}

private struct QuickSelectionInfoControl: View {
  let count: Int
  let groupSpacing: CGFloat

  var body: some View {
    QuickPropertiesGroup(title: L10n.Annotate.selectionTool, spacing: groupSpacing) {
      HStack(spacing: 5) {
        Image(systemName: "square.stack.3d.up")
          .font(.system(size: 11, weight: .semibold))
          .foregroundColor(.secondary)

        Text("\(count)")
          .font(Typography.labelSmall)
          .foregroundColor(SidebarColors.labelSecondary)
          .lineLimit(1)
          .monospacedDigit()
      }
      .frame(height: 24)
    }
  }
}

struct QuickStrokeWidthControl: View {
  let title: String
  let iconName: String
  @Binding var value: CGFloat
  let displayText: String
  let sliderWidth: CGFloat
  let groupSpacing: CGFloat
  let onEditingChanged: (Bool) -> Void

  var body: some View {
    QuickPropertiesGroup(title: title, spacing: groupSpacing) {
      HStack(spacing: 6) {
        Image(systemName: iconName)
          .font(.system(size: 10))
          .foregroundColor(.secondary)

        Slider(
          value: $value.stepped(by: 1, in: AnnotationProperties.controlValueRange),
          in: AnnotationProperties.controlValueRange,
          onEditingChanged: onEditingChanged
        )
        .frame(width: sliderWidth)
        .controlSize(.small)

        Text(displayText)
          .font(Typography.labelSmall)
          .foregroundColor(SidebarColors.labelSecondary)
          .lineLimit(1)
          .monospacedDigit()
          .frame(width: 28, alignment: .trailing)
      }
    }
  }
}

private struct QuickTextFontSizeControl: View {
  @Binding var value: CGFloat
  let sliderWidth: CGFloat
  let groupSpacing: CGFloat

  var body: some View {
    QuickPropertiesGroup(title: L10n.Common.size, spacing: groupSpacing) {
      HStack(spacing: 6) {
        Image(systemName: "textformat.size")
          .font(.system(size: 10))
          .foregroundColor(.secondary)

        Slider(value: $value.stepped(by: 1, in: 12 ... 72), in: 12 ... 72)
          .frame(width: sliderWidth)
          .controlSize(.small)

        Text("\(Int(value))pt")
          .font(Typography.labelSmall)
          .foregroundColor(SidebarColors.labelSecondary)
          .lineLimit(1)
          .monospacedDigit()
          .frame(width: 34, alignment: .trailing)
      }
    }
  }
}

private struct QuickTextPresentationControl: View {
  let buttonWidth: CGFloat
  let groupSpacing: CGFloat
  let selectedPresentation: TextPresentation
  let onSelect: (TextPresentation) -> Void

  var body: some View {
    QuickPropertiesGroup(title: L10n.AnnotateUI.textStyle, spacing: groupSpacing) {
      HStack(spacing: 5) {
        ForEach(TextPresentation.allCases) { presentation in
          Button {
            onSelect(presentation)
          } label: {
            Image(systemName: presentation.icon)
              .font(.system(size: 12, weight: .semibold))
              .foregroundColor(selectedPresentation == presentation ? LiquidGlassTokens.inkPrimary : .secondary)
              .frame(width: buttonWidth, height: QuickPropertiesMetrics.chip)
              .liquidGlassControl(
                isActive: selectedPresentation == presentation,
                activeGlassTint: nil
              )
          }
          .buttonStyle(.plain)
          .help(presentation.helpText)
        }
      }
    }
  }
}

/// Highlighter text-snapping toggle. Uses the app's shared snapping glyph so it
/// reads the same as the crop toolbar's edge-snapping toggle.
private struct QuickTextSnapControl: View {
  @Binding var isEnabled: Bool
  let buttonWidth: CGFloat
  let groupSpacing: CGFloat

  var body: some View {
    QuickPropertiesGroup(title: L10n.AnnotateUI.textSnap, spacing: groupSpacing) {
      Button {
        isEnabled.toggle()
      } label: {
        Image(systemName: CropToolbarSymbols.snapToEdges)
          .font(.system(size: 12, weight: .semibold))
          .foregroundColor(isEnabled ? LiquidGlassTokens.inkPrimary : .secondary)
          .frame(width: buttonWidth, height: QuickPropertiesMetrics.chip)
          .liquidGlassControl(isActive: isEnabled, activeGlassTint: nil)
      }
      .buttonStyle(.plain)
      .help(L10n.AnnotateUI.highlighterTextSnappingDescription)
      .accessibilityLabel(L10n.AnnotateUI.highlighterTextSnapping)
      .accessibilityValue(isEnabled ? L10n.Common.on : L10n.Common.off)
    }
  }
}

/// Which directions a Measure click spans.
private struct QuickMeasureAxisControl: View {
  @Binding var axis: MeasureAxis
  let buttonWidth: CGFloat
  let groupSpacing: CGFloat

  var body: some View {
    QuickPropertiesGroup(title: L10n.AnnotateUI.measureAxis, spacing: groupSpacing) {
      ForEach(MeasureAxis.allCases, id: \.self) { option in
        Button {
          axis = option
        } label: {
          Image(systemName: Self.symbol(for: option))
            .font(.system(size: 12, weight: .semibold))
            .foregroundColor(axis == option ? LiquidGlassTokens.inkPrimary : .secondary)
            .frame(width: buttonWidth, height: QuickPropertiesMetrics.chip)
            .liquidGlassControl(isActive: axis == option, activeGlassTint: nil)
        }
        .buttonStyle(.plain)
        .help(Self.title(for: option))
        .accessibilityLabel(Self.title(for: option))
      }
    }
  }

  private static func symbol(for axis: MeasureAxis) -> String {
    switch axis {
    case .both: return "plus"
    case .horizontal: return "arrow.left.and.right"
    case .vertical: return "arrow.up.and.down"
    }
  }

  private static func title(for axis: MeasureAxis) -> String {
    switch axis {
    case .both: return L10n.AnnotateUI.measureAxisBoth
    case .horizontal: return L10n.AnnotateUI.measureAxisHorizontal
    case .vertical: return L10n.AnnotateUI.measureAxisVertical
    }
  }
}

/// Points or source pixels for Measure labels.
private struct QuickMeasureUnitControl: View {
  @Binding var unit: MeasureUnit
  let buttonWidth: CGFloat
  let groupSpacing: CGFloat

  var body: some View {
    QuickPropertiesGroup(title: L10n.AnnotateUI.measureUnit, spacing: groupSpacing) {
      ForEach(MeasureUnit.allCases, id: \.self) { option in
        Button {
          unit = option
        } label: {
          Text(option.suffix)
            .font(.system(size: 11, weight: .semibold, design: .monospaced))
            .foregroundColor(unit == option ? LiquidGlassTokens.inkPrimary : .secondary)
            .frame(width: buttonWidth, height: QuickPropertiesMetrics.chip)
            .liquidGlassControl(isActive: unit == option, activeGlassTint: nil)
        }
        .buttonStyle(.plain)
        .help(option == .points ? L10n.AnnotateUI.measureUnitPoints : L10n.AnnotateUI.measureUnitPixels)
        .accessibilityLabel(option == .points ? L10n.AnnotateUI.measureUnitPoints : L10n.AnnotateUI.measureUnitPixels)
      }
    }
  }
}

/// Zoom, lens shape, shadow and connector for magnifiers.
private struct QuickMagnifierControl: View {
  let style: MagnifierStyle
  let buttonWidth: CGFloat
  let groupSpacing: CGFloat
  let vertical: Bool
  let update: ((inout MagnifierStyle) -> Void) -> Void

  var body: some View {
    let layout = vertical
      ? AnyLayout(VStackLayout(alignment: .leading, spacing: 10))
      : AnyLayout(HStackLayout(spacing: groupSpacing * 2))
    layout {
      QuickPropertiesGroup(title: L10n.AnnotateUI.magnifierZoom, spacing: groupSpacing) {
        Menu {
          ForEach(MagnifierGeometry.zoomPresets, id: \.self) { zoom in
            Button {
              update { $0.zoom = zoom }
            } label: {
              if abs(style.zoom - zoom) < 0.01 {
                Label(Self.zoomText(zoom), systemImage: "checkmark")
              } else {
                Text(Self.zoomText(zoom))
              }
            }
          }
        } label: {
          Text(Self.zoomText(style.zoom))
            .font(.system(size: 11, weight: .semibold, design: .monospaced))
            .foregroundColor(LiquidGlassTokens.inkPrimary)
            .frame(minWidth: buttonWidth * 1.4, minHeight: QuickPropertiesMetrics.chip)
            .liquidGlassControl(isActive: false, activeGlassTint: nil)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help(L10n.AnnotateUI.magnifierZoom)
        .accessibilityLabel(L10n.AnnotateUI.magnifierZoom)
      }

      QuickPropertiesGroup(title: L10n.AnnotateUI.magnifierShape, spacing: groupSpacing) {
        ForEach(MagnifierShape.allCases, id: \.self) { shape in
          chip(
            symbol: shape == .circle ? "circle" : "app",
            title: shape == .circle ? L10n.AnnotateUI.magnifierShapeCircle : L10n.AnnotateUI.magnifierShapeRoundedRect,
            isActive: style.shape == shape
          ) {
            update { $0.shape = shape }
          }
        }
      }

      HStack(spacing: groupSpacing) {
        chip(symbol: "shadow", title: L10n.AnnotateUI.magnifierShadow, isActive: style.showsShadow) {
          update { $0.showsShadow.toggle() }
        }
        chip(symbol: "line.diagonal", title: L10n.AnnotateUI.magnifierConnector, isActive: style.showsConnector) {
          update { $0.showsConnector.toggle() }
        }
      }
    }
  }

  private func chip(symbol: String, title: String, isActive: Bool, action: @escaping () -> Void) -> some View {
    Button(action: action) {
      Image(systemName: symbol)
        .font(.system(size: 12, weight: .semibold))
        .foregroundColor(isActive ? LiquidGlassTokens.inkPrimary : .secondary)
        .frame(width: buttonWidth, height: QuickPropertiesMetrics.chip)
        .liquidGlassControl(isActive: isActive, activeGlassTint: nil)
    }
    .buttonStyle(.plain)
    .help(title)
    .accessibilityLabel(title)
    .accessibilityAddTraits(isActive ? .isSelected : [])
  }

  private static func zoomText(_ zoom: CGFloat) -> String {
    let value = zoom.rounded() == zoom ? String(Int(zoom)) : String(format: "%.1f", Double(zoom))
    return "\(value)×"
  }
}

private struct QuickWatermarkTextControl: View {
  @Binding var text: String
  let groupSpacing: CGFloat

  var body: some View {
    QuickPropertiesGroup(title: L10n.Common.text, spacing: groupSpacing) {
      TextField("", text: $text)
        .textFieldStyle(.plain)
        .font(Typography.labelSmall)
        .foregroundColor(SidebarColors.labelPrimary)
        .lineLimit(1)
        .padding(.horizontal, 8)
        .frame(height: QuickPropertiesMetrics.chip)
        .liquidGlassControl(isActive: false)
    }
  }
}

private struct QuickWatermarkStyleControl: View {
  @Binding var selectedStyle: WatermarkStyle
  let buttonWidth: CGFloat
  let groupSpacing: CGFloat

  var body: some View {
    QuickPropertiesGroup(title: L10n.Common.style, spacing: groupSpacing) {
      HStack(spacing: 5) {
        ForEach(WatermarkStyle.allCases) { style in
          Button {
            selectedStyle = style
          } label: {
            Image(systemName: style.icon)
              .font(.system(size: 12, weight: .semibold))
              .foregroundColor(selectedStyle == style ? LiquidGlassTokens.inkPrimary : .secondary)
              .frame(width: buttonWidth, height: QuickPropertiesMetrics.chip)
              .liquidGlassControl(isActive: selectedStyle == style, activeGlassTint: nil)
          }
          .buttonStyle(.plain)
          .help(style.displayName)
        }
      }
    }
  }
}

private struct QuickWatermarkOpacityControl: View {
  @Binding var value: CGFloat
  let sliderWidth: CGFloat
  let groupSpacing: CGFloat

  var body: some View {
    QuickPropertiesGroup(title: L10n.AnnotateUI.watermarkOpacity, spacing: groupSpacing) {
      HStack(spacing: 6) {
        Image(systemName: "circle.lefthalf.filled")
          .font(.system(size: 10))
          .foregroundColor(.secondary)

        Slider(value: $value.stepped(by: 0.01, in: 0.05 ... 0.65), in: 0.05 ... 0.65)
          .frame(width: sliderWidth)
          .controlSize(.small)

        Text("\(Int((value * 100).rounded()))%")
          .font(Typography.labelSmall)
          .foregroundColor(SidebarColors.labelSecondary)
          .lineLimit(1)
          .monospacedDigit()
          .frame(width: 38, alignment: .trailing)
      }
    }
  }
}

private struct QuickSpotlightOpacityControl: View {
  @Binding var value: CGFloat
  let sliderWidth: CGFloat
  let groupSpacing: CGFloat

  var body: some View {
    QuickPropertiesGroup(title: L10n.AnnotateUI.spotlightOpacity, spacing: groupSpacing) {
      HStack(spacing: 6) {
        Image(systemName: "circle.lefthalf.filled")
          .font(.system(size: 10))
          .foregroundColor(.secondary)

        Slider(value: $value.stepped(by: 0.01, in: 0.1 ... 0.9), in: 0.1 ... 0.9)
          .frame(width: sliderWidth)
          .controlSize(.small)

        Text("\(Int((value * 100).rounded()))%")
          .font(Typography.labelSmall)
          .foregroundColor(SidebarColors.labelSecondary)
          .lineLimit(1)
          .monospacedDigit()
          .frame(width: 38, alignment: .trailing)
      }
    }
  }
}

private struct QuickWatermarkRotationControl: View {
  @Binding var value: CGFloat
  let sliderWidth: CGFloat
  let groupSpacing: CGFloat

  var body: some View {
    QuickPropertiesGroup(title: L10n.Common.rotation, spacing: groupSpacing) {
      HStack(spacing: 6) {
        Image(systemName: "rotate.right")
          .font(.system(size: 10))
          .foregroundColor(.secondary)

        Slider(value: $value.stepped(by: 1, in: -45 ... 45), in: -45 ... 45)
          .frame(width: sliderWidth)
          .controlSize(.small)

        Text("\(Int(value.rounded()))deg")
          .font(Typography.labelSmall)
          .foregroundColor(SidebarColors.labelSecondary)
          .lineLimit(1)
          .monospacedDigit()
          .frame(width: 44, alignment: .trailing)
      }
    }
  }
}

/// Angle field for rotatable annotations. Empty (showing "—") when the
/// selected items have different angles; commits on Return or focus loss.
private struct QuickAnnotationRotationControl: View {
  let degrees: CGFloat?
  let groupSpacing: CGFloat
  let onCommit: (CGFloat) -> Void

  @State private var draft = ""
  @FocusState private var isFocused: Bool

  var body: some View {
    QuickPropertiesGroup(title: L10n.Common.rotation, spacing: groupSpacing) {
      HStack(spacing: 4) {
        Image(systemName: "rotate.right")
          .font(.system(size: 10))
          .foregroundColor(.secondary)

        TextField("—", text: $draft)
          .textFieldStyle(.plain)
          .font(Typography.labelSmall)
          .monospacedDigit()
          .multilineTextAlignment(.trailing)
          .foregroundColor(SidebarColors.labelPrimary)
          .frame(width: 36)
          .focused($isFocused)
          .onSubmit(commit)

        Text("°")
          .font(Typography.labelSmall)
          .foregroundColor(SidebarColors.labelSecondary)
      }
      .padding(.horizontal, 8)
      .frame(height: QuickPropertiesMetrics.chip)
      .liquidGlassControl(isActive: isFocused)
    }
    .onAppear(perform: syncDraft)
    .onChange(of: degrees) { _ in
      if !isFocused { syncDraft() }
    }
    .onChange(of: isFocused) { focused in
      if !focused { commit() }
    }
  }

  private func syncDraft() {
    draft = degrees.map { "\(Int($0))" } ?? ""
  }

  private func commit() {
    let trimmed = draft
      .replacingOccurrences(of: "°", with: "")
      .trimmingCharacters(in: .whitespaces)
    guard let value = Double(trimmed), value.isFinite else {
      syncDraft()
      return
    }
    // `degrees` only refreshes on the next render, so show the committed
    // (wrapped) angle right away; Return keeps focus in the field.
    let angle = AnnotationProperties.normalizedRotationDegrees(CGFloat(value.rounded()))
    onCommit(angle)
    draft = "\(Int(angle))"
  }
}

private struct QuickCornerRadiusControl: View {
  @Binding var value: CGFloat
  let sliderWidth: CGFloat
  let groupSpacing: CGFloat

  var body: some View {
    QuickPropertiesGroup(title: L10n.Common.corners, spacing: groupSpacing) {
      HStack(spacing: 6) {
        Image(systemName: "roundedbottom.horizontal")
          .font(.system(size: 10))
          .foregroundColor(.secondary)

        Slider(value: $value.stepped(by: 1, in: 0 ... 60), in: 0 ... 60)
          .frame(width: sliderWidth)
          .controlSize(.small)

        Text("\(Int(value))")
          .font(Typography.labelSmall)
          .foregroundColor(SidebarColors.labelSecondary)
          .lineLimit(1)
          .monospacedDigit()
          .frame(width: 22, alignment: .trailing)
      }
    }
  }
}

private struct QuickBlurTypeControl: View {
  @Binding var selectedType: BlurType
  let buttonWidth: CGFloat
  let groupSpacing: CGFloat

  var body: some View {
    QuickPropertiesGroup(title: L10n.AnnotateUI.blurType, spacing: groupSpacing) {
      HStack(spacing: 5) {
        ForEach(BlurType.allCases) { blurType in
          Button {
            selectedType = blurType
          } label: {
            Image(systemName: blurType.icon)
              .font(.system(size: 12, weight: .semibold))
              .foregroundColor(selectedType == blurType ? LiquidGlassTokens.inkPrimary : .secondary)
              .frame(width: buttonWidth, height: QuickPropertiesMetrics.chip)
              .liquidGlassControl(isActive: selectedType == blurType, activeGlassTint: nil)
          }
          .buttonStyle(.plain)
          .help(blurType.displayName)
        }
      }
    }
  }
}

private struct QuickAutoRedactControl: View {
  @ObservedObject var state: AnnotateState
  let buttonWidth: CGFloat
  let groupSpacing: CGFloat

  private var isDisabled: Bool {
    !state.hasImage || state.isSensitiveRedactionScanning || state.editorMode != .annotate || state.isCropInteractionActive
  }

  var body: some View {
    QuickPropertiesGroup(title: L10n.AnnotateUI.autoRedact, spacing: groupSpacing) {
      redactButton(
        icon: state.isSensitiveRedactionScanning ? "hourglass" : "shield.lefthalf.filled",
        tint: state.isSensitiveRedactionScanning ? .accentColor : .secondary,
        help: state.isSensitiveRedactionScanning
          ? L10n.AnnotateUI.autoRedactionScanning
          : L10n.AnnotateUI.autoRedactSensitiveData
      ) {
        state.autoRedactSensitiveData()
      }

      ForEach(AnnotateVisualRedactionTarget.allCases, id: \.self) { target in
        redactButton(icon: target.quickPropertiesIcon, tint: .secondary, help: L10n.AnnotateUI.autoRedact(target)) {
          state.autoRedactVisual(target)
        }
      }
    }
  }

  private func redactButton(
    icon: String,
    tint: Color,
    help: String,
    action: @escaping () -> Void
  ) -> some View {
    Button(action: action) {
      Image(systemName: icon)
        .font(.system(size: 12, weight: .semibold))
        .foregroundColor(tint)
        .frame(width: buttonWidth, height: QuickPropertiesMetrics.chip)
        .liquidGlassControl(isActive: false)
    }
    .buttonStyle(.plain)
    .disabled(isDisabled)
    .opacity(isDisabled ? 0.4 : 1)
    .help(help)
    .accessibilityLabel(help)
  }
}

extension AnnotateVisualRedactionTarget {
  var quickPropertiesIcon: String {
    switch self {
    case .faces: return "face.dashed"
    case .people: return "figure.stand"
    }
  }
}

private struct QuickArrowStyleControl: View {
  @Binding var selectedStyle: ArrowStyle
  @Binding var selectedType: ArrowType
  @Binding var bendDirection: ArrowBendDirection
  @Binding var startHead: ArrowEndpointStyle
  @Binding var endHead: ArrowEndpointStyle
  let showsBendDirection: Bool
  let showsEndpoints: Bool
  let buttonWidth: CGFloat
  let groupSpacing: CGFloat

  var body: some View {
    HStack(spacing: groupSpacing) {
      QuickPropertiesGroup(title: L10n.Common.style, spacing: groupSpacing) {
        HStack(spacing: 5) {
          ForEach(ArrowStyle.allCases) { style in
            Button {
              selectedStyle = style
            } label: {
              Image(systemName: style.icon)
                .font(.system(size: 12, weight: .semibold))
                .foregroundColor(selectedStyle == style ? LiquidGlassTokens.inkPrimary : .secondary)
                .frame(width: buttonWidth, height: QuickPropertiesMetrics.chip)
                .liquidGlassControl(isActive: selectedStyle == style, activeGlassTint: nil)
            }
            .buttonStyle(.plain)
            .help(style.displayName)
          }

          if showsBendDirection {
            Rectangle()
              .fill(Color(nsColor: .separatorColor))
              .frame(width: 1, height: 18)
              .padding(.horizontal, 1)

            Button {
              bendDirection = bendDirection.toggled
            } label: {
              Image(systemName: bendDirection.icon)
                .font(.system(size: 12, weight: .semibold))
                .foregroundColor(bendDirection == .alternate ? LiquidGlassTokens.inkPrimary : .secondary)
                .frame(width: buttonWidth, height: QuickPropertiesMetrics.chip)
                .liquidGlassControl(isActive: bendDirection == .alternate, activeGlassTint: nil)
            }
            .buttonStyle(.plain)
            .help("\(L10n.AnnotateUI.flipArrowBend): \(bendDirection.displayName)")
            .accessibilityLabel(L10n.AnnotateUI.flipArrowBend)
          }
        }
      }

      Rectangle()
        .fill(Color(nsColor: .separatorColor))
        .frame(width: 1, height: 22)
        .padding(.horizontal, 2)

      QuickPropertiesGroup(title: L10n.Common.display, spacing: groupSpacing) {
        HStack(spacing: 5) {
          ForEach(ArrowType.allCases) { type in
            Button {
              selectedType = type
            } label: {
              Image(systemName: type.icon)
                .font(.system(size: 12, weight: .semibold))
                .foregroundColor(selectedType == type ? LiquidGlassTokens.inkPrimary : .secondary)
                .frame(width: buttonWidth, height: QuickPropertiesMetrics.chip)
                .liquidGlassControl(isActive: selectedType == type, activeGlassTint: nil)
            }
            .buttonStyle(.plain)
            .help(type.displayName)
          }
        }
      }

      if showsEndpoints {
        Rectangle()
          .fill(Color(nsColor: .separatorColor))
          .frame(width: 1, height: 22)
          .padding(.horizontal, 2)

        endpointPicker(title: L10n.AnnotateUI.arrowStartHead, selection: $startHead)
        endpointPicker(title: L10n.AnnotateUI.arrowEndHead, selection: $endHead)
      }
    }
  }

  private func endpointPicker(title: String, selection: Binding<ArrowEndpointStyle>) -> some View {
    QuickPropertiesGroup(title: title, spacing: groupSpacing) {
      HStack(spacing: 5) {
        ForEach(ArrowEndpointStyle.allCases) { head in
          Button {
            selection.wrappedValue = head
          } label: {
            Image(systemName: head.icon)
              .font(.system(size: 12, weight: .semibold))
              .foregroundColor(selection.wrappedValue == head ? LiquidGlassTokens.inkPrimary : .secondary)
              .frame(width: buttonWidth, height: QuickPropertiesMetrics.chip)
              .liquidGlassControl(isActive: selection.wrappedValue == head, activeGlassTint: nil)
          }
          .buttonStyle(.plain)
          .help(head.displayName)
        }
      }
    }
  }
}

private struct QuickLineStyleControl: View {
  @Binding var selectedStyle: LineDashStyle
  let buttonWidth: CGFloat
  let groupSpacing: CGFloat

  var body: some View {
    QuickPropertiesGroup(title: L10n.AnnotateUI.lineStyle, spacing: groupSpacing) {
      HStack(spacing: 5) {
        ForEach(LineDashStyle.allCases) { style in
          Button {
            selectedStyle = style
          } label: {
            LineStyleIcon(style: style)
              .foregroundColor(selectedStyle == style ? LiquidGlassTokens.inkPrimary : .secondary)
              .frame(width: buttonWidth, height: QuickPropertiesMetrics.chip)
              .liquidGlassControl(isActive: selectedStyle == style, activeGlassTint: nil)
          }
          .buttonStyle(.plain)
          .help(style.displayName)
        }
      }
    }
  }
}

private struct QuickPropertiesDivider: View {
  var body: some View {
    Rectangle()
      .fill(Color(nsColor: .separatorColor))
      .frame(width: 1, height: 24)
  }
}
