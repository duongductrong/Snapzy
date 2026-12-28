//
//  AnnotateSidebarView.swift
//  Snapzy
//
//  Left sidebar for background and styling settings
//

import AppKit
import SwiftUI

/// Control heights the Annotate sidebar is laid out at, so its corner radii stay derived rather
/// than guessed. The sidebar's buttons, selects and preset rows all land on one 26–30pt step.
enum AnnotateSidebarMetrics {
  static let control: CGFloat = 28
  static let inlineFieldHeight: CGFloat = 18
  static var controlRadius: CGFloat { Radius.control(forHeight: control) }
}

private struct AnnotateSidebarSnapshot: Equatable {
  let editorMode: AnnotateState.EditorMode
  let backgroundStyle: BackgroundStyle
  let isBlurredBackgroundEnabled: Bool
  let blurredBackgroundEffect: BlurredBackgroundEffect
  let padding: CGFloat
  let previewPadding: CGFloat?
  let shadowIntensity: CGFloat
  let previewShadowIntensity: CGFloat?
  let cornerRadius: CGFloat
  let previewCornerRadius: CGFloat?
  let imageAlignment: ImageAlignment
  let aspectRatio: AspectRatioOption
  let aspectRatioOrientation: AspectRatioOrientation
  let canvasPresets: [AnnotateCanvasPreset]
  let selectedCanvasPresetId: UUID?
  let isSelectedCanvasPresetDirty: Bool
  let defaultCanvasPresetId: UUID?
  let isCombineMode: Bool
  let combineMode: CombineImagesMode
  let combineGap: CGFloat
  let canAdjustImage: Bool
  let imageAdjustments: ImageAdjustments
  let imageFilterPresetThumbnailIDs: [ImageFilterPreset: ObjectIdentifier]

  init(state: AnnotateState) {
    editorMode = state.editorMode
    backgroundStyle = state.backgroundStyle
    isBlurredBackgroundEnabled = state.isBlurredBackgroundEnabled
    blurredBackgroundEffect = state.blurredBackgroundEffect
    padding = state.padding
    previewPadding = state.previewPadding
    shadowIntensity = state.shadowIntensity
    previewShadowIntensity = state.previewShadowIntensity
    cornerRadius = state.cornerRadius
    previewCornerRadius = state.previewCornerRadius
    imageAlignment = state.imageAlignment
    aspectRatio = state.aspectRatio
    aspectRatioOrientation = state.aspectRatioOrientation
    canvasPresets = state.canvasPresets
    selectedCanvasPresetId = state.selectedCanvasPresetId
    isSelectedCanvasPresetDirty = state.isSelectedCanvasPresetDirty
    defaultCanvasPresetId = state.defaultCanvasPresetId
    isCombineMode = state.isCombineMode
    combineMode = state.combineMode
    combineGap = state.combineGap
    canAdjustImage = state.canAdjustImage
    imageAdjustments = state.imageAdjustments
    imageFilterPresetThumbnailIDs = state.imageFilterPresetThumbnails.mapValues(ObjectIdentifier.init)
  }
}

/// Left sidebar with background customization options
struct AnnotateSidebarView: View, Equatable {
  let state: AnnotateState
  let useNewDesign: Bool
  private let snapshot: AnnotateSidebarSnapshot
  @State private var isPresetDropdownPresented = false
  @State private var selectedTab: AnnotateSidebarTab = .style

  init(state: AnnotateState, useNewDesign: Bool = false) {
    self.state = state
    self.useNewDesign = useNewDesign
    snapshot = AnnotateSidebarSnapshot(state: state)
  }

  static func == (lhs: AnnotateSidebarView, rhs: AnnotateSidebarView) -> Bool {
    lhs.state === rhs.state && lhs.useNewDesign == rhs.useNewDesign && lhs.snapshot == rhs.snapshot
  }

  var body: some View {
    VStack(spacing: 0) {
      if useNewDesign && visibleTab == .adjust {
        HStack {
          Button {
            selectedTab = .style
          } label: {
            Label(L10n.Common.style, systemImage: "chevron.left")
          }
          Spacer()
          Text(L10n.AnnotateAdjust.section).fontWeight(.semibold)
          Spacer()
          Button(L10n.AnnotateAdjust.reset) { state.resetImageAdjustments() }
            .disabled(!AnnotateImageAdjustmentsSection.canReset(snapshot.imageAdjustments))
        }
        .buttonStyle(.link)
        .padding(.horizontal, 16)
        .padding(.top, 13)
      } else if !useNewDesign && snapshot.canAdjustImage {
        tabBar
          .padding(.horizontal, Spacing.md)
          .padding(.top, Spacing.md)
          .padding(.bottom, Spacing.xs)
      }

      ScrollView(.vertical, showsIndicators: true) {
        VStack(alignment: .leading, spacing: useNewDesign ? 16 : Spacing.md) {
          switch visibleTab {
          case .style:
            styleTabContent
          case .adjust:
            AnnotateImageAdjustmentsSection(
              state: state,
              adjustments: snapshot.imageAdjustments,
              thumbnails: state.imageFilterPresetThumbnails,
              useNewDesign: useNewDesign
            )
          }

          Spacer(minLength: Spacing.lg)
        }
        .padding(.horizontal, useNewDesign ? 16 : Spacing.md)
        .padding(.vertical, useNewDesign ? 10 : Spacing.md)
      }
      // Each tab keeps its own scroll position instead of inheriting the other's offset.
      .id(visibleTab)

      if visibleTab == .adjust && !useNewDesign {
        AnnotateImageAdjustmentsResetBar(state: state, adjustments: snapshot.imageAdjustments)
          .padding(.horizontal, Spacing.md)
          .padding(.vertical, Spacing.sm)
      }
    }
    .frame(maxHeight: .infinity)
    .background(useNewDesign ? Color.editorChrome : Color.clear)
  }

  /// Adjust is only offered when the image can be adjusted (not in combine layouts).
  private var visibleTab: AnnotateSidebarTab {
    snapshot.canAdjustImage ? selectedTab : .style
  }

  private var tabBar: some View {
    AnnotateSidebarTabBar(selection: $selectedTab)
  }

  @ViewBuilder
  private var styleTabContent: some View {
    if useNewDesign {
      editorStyleHeader
      EditorGradientGallery(state: state, selection: snapshot.backgroundStyle)
      SidebarWallpaperSection(state: state, editorSelection: snapshot.backgroundStyle)
      SidebarBlurredSection(state: state, useNewDesign: true)
      EditorPlainColors(state: state, selection: snapshot.backgroundStyle)
      EditorCanvasControls(state: state, effects: state.canvasEffectsSnapshot, isCombineMode: snapshot.isCombineMode)
    } else {
      presetControlsSection
      gradientSection
      wallpaperSection
      blurredSection
      colorSection
      Divider().background(Color(nsColor: .separatorColor))
      slidersSection
      if !state.isCombineMode {
        ratioSection
        alignmentSection
      }
    }

    // Mockup section (shown when mockup mode is active)
    if state.editorMode == .mockup {
      Divider().background(Color(nsColor: .separatorColor))
      MockupControlsSection(state: state)
    }

    if state.isCombineMode {
      AnnotateCombineControlsView(state: state)
    }
  }

  // MARK: - Preset Controls

  private var editorStyleHeader: some View {
    VStack(spacing: 8) {
      HStack(spacing: 6) {
        presetDropdownButton
        Button(action: handleCreatePreset) {
          Image(systemName: "plus").frame(width: 21, height: 24)
        }
        .help(L10n.AnnotateUI.addNewPreset)
        .accessibilityLabel(L10n.AnnotateUI.addNewPreset)
        if snapshot.canAdjustImage {
          Button {
            selectedTab = .adjust
          } label: {
            Image(systemName: "slider.horizontal.3").frame(width: 21, height: 24)
          }
          .help(L10n.AnnotateAdjust.section)
          .accessibilityLabel(L10n.AnnotateAdjust.section)
        }
      }
      .foregroundStyle(.secondary)
      if state.canUpdateSelectedCanvasPreset { updatePresetButton }
      Button {
        state.backgroundStyle = .none
      } label: {
        Text(L10n.Common.none)
          .font(.system(size: 12, weight: .semibold))
          .frame(maxWidth: .infinity, minHeight: 32)
          .background(.primary.opacity(0.025), in: Radius.rect(Radius.controlM))
          .overlay {
            Radius.rect(Radius.controlM)
              .stroke(
                snapshot.backgroundStyle == .none ? Color.accentColor : Color.secondary.opacity(0.25),
                lineWidth: snapshot.backgroundStyle == .none ? 2.5 : 1
              )
          }
          .contentShape(Rectangle())
      }
      .help(L10n.EditorLayout.removeBackground)
      .accessibilityAddTraits(snapshot.backgroundStyle == .none ? .isSelected : [])
    }
    .buttonStyle(.plain)
  }

  private var presetControlsSection: some View {
    VStack(alignment: .leading, spacing: Spacing.sm) {
      SidebarSectionHeader(title: L10n.AnnotateUI.presets)

      HStack(spacing: Spacing.xs) {
        noneButton
        presetDropdownButton
      }

      if state.canUpdateSelectedCanvasPreset {
        updatePresetButton
      }
    }
  }

  private var noneButton: some View {
    Button {
      state.resetCanvasEffectsToNone()
    } label: {
      Text(L10n.Common.none)
        .font(Typography.labelSmall)
        .foregroundColor(SidebarColors.labelPrimary)
        .frame(minWidth: 50)
        .padding(.horizontal, Spacing.sm)
        .padding(.vertical, 7)
        .frame(height: AnnotateSidebarMetrics.control)
        .background(
          Capsule(style: .continuous)
            .fill(state.isNoneCanvasEffectsActive ? Color.accentColor.opacity(0.25) : SidebarColors.itemDefault)
        )
        .overlay(
          Capsule(style: .continuous)
            .stroke(
              state.isNoneCanvasEffectsActive ? Color.accentColor : Color.clear,
              lineWidth: Size.strokeSelected
            )
        )
    }
    .buttonStyle(.plain)
    .help(L10n.AnnotateUI.resetCanvasEffectsHelp)
  }

  private var presetDropdownButton: some View {
    Button {
      isPresetDropdownPresented.toggle()
    } label: {
      HStack(spacing: Spacing.xs) {
        Text(state.selectedCanvasPreset?.name ?? (useNewDesign ? L10n.EditorLayout.presets : L10n.AnnotateUI.selectPreset))
          .font(Typography.labelSmall)
          .foregroundColor(SidebarColors.labelPrimary)
          .lineLimit(1)
          .truncationMode(.tail)

        Spacer(minLength: Spacing.xs)

        Image(systemName: "chevron.down")
          .font(.system(size: 10, weight: .semibold))
          .foregroundColor(SidebarColors.labelSecondary)
          .rotationEffect(.degrees(isPresetDropdownPresented ? 180 : 0))
      }
      .padding(.horizontal, Spacing.sm)
      .padding(.vertical, 7)
      .frame(height: AnnotateSidebarMetrics.control)
      .background(
        Capsule(style: .continuous)
          .fill(SidebarColors.itemDefault)
      )
      .overlay(
        Capsule(style: .continuous)
          .stroke(
            state.selectedCanvasPresetId != nil ? Color.accentColor.opacity(0.7) : Color.clear,
            lineWidth: Size.strokeDefault
          )
      )
    }
    .buttonStyle(.plain)
    .frame(maxWidth: .infinity)
    .help(L10n.AnnotateUI.applySavedStylePreset)
    .popover(isPresented: $isPresetDropdownPresented, arrowEdge: .bottom) {
      presetDropdownContent
    }
  }

  private var presetDropdownContent: some View {
    VStack(alignment: .leading, spacing: 0) {
      if useNewDesign {
        Button {
          isPresetDropdownPresented = false
          state.resetCanvasEffectsToNone()
        } label: {
          Label(L10n.EditorLayout.resetStyle, systemImage: "arrow.counterclockwise")
            .font(Typography.labelSmall)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(Spacing.sm)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
      }
      Button {
        isPresetDropdownPresented = false
        handleCreatePreset()
      } label: {
        HStack(spacing: Spacing.xs) {
          Image(systemName: "plus")
            .font(.system(size: 11, weight: .semibold))
          Text(L10n.AnnotateUI.addNewPreset)
            .lineLimit(1)
          Spacer(minLength: Spacing.xs)
        }
        .font(Typography.labelSmall)
        .foregroundColor(state.isCanvasPresetLimitReached ? SidebarColors.labelSecondary : SidebarColors.labelPrimary)
        .padding(.horizontal, Spacing.sm)
        .padding(.vertical, 7)
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .disabled(state.isCanvasPresetLimitReached)

      Divider()
        .padding(.vertical, 4)

      if state.canvasPresets.isEmpty {
        Text(L10n.AnnotateUI.noPresetsYet)
          .font(Typography.labelSmall)
          .foregroundColor(SidebarColors.labelSecondary)
          .padding(.horizontal, Spacing.sm)
          .padding(.vertical, 7)
      } else {
        ForEach(state.canvasPresets) { preset in
          presetDropdownRow(preset)
        }
      }
    }
    .padding(.vertical, 4)
    .frame(width: 240)
  }

  private func presetDropdownRow(_ preset: AnnotateCanvasPreset) -> some View {
    HStack(spacing: Spacing.xs) {
      Button {
        state.applyCanvasPreset(preset)
        isPresetDropdownPresented = false
      } label: {
        HStack(spacing: Spacing.xs) {
          Image(systemName: state.selectedCanvasPresetId == preset.id ? "checkmark" : "circle")
            .font(.system(size: 10, weight: .semibold))
            .foregroundColor(state.selectedCanvasPresetId == preset.id ? .accentColor : SidebarColors.labelSecondary.opacity(0.7))

          Text(preset.name)
            .font(Typography.labelSmall)
            .foregroundColor(SidebarColors.labelPrimary)
            .lineLimit(1)
            .truncationMode(.tail)

          Spacer(minLength: Spacing.xs)
        }
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)

      Button {
        state.toggleDefaultCanvasPreset(id: preset.id)
      } label: {
        Image(systemName: state.isDefaultCanvasPreset(preset) ? "star.fill" : "star")
          .font(.system(size: 11, weight: .semibold))
          .foregroundColor(state.isDefaultCanvasPreset(preset) ? .accentColor : SidebarColors.labelSecondary)
          .frame(width: 18, height: 18)
      }
      .buttonStyle(.plain)
      .help(
        state.isDefaultCanvasPreset(preset)
          ? L10n.AnnotateUI.clearDefaultPresetHelp
          : L10n.AnnotateUI.setDefaultPresetHelp
      )

      Button {
        handleDeletePreset(preset)
      } label: {
        Image(systemName: "trash")
          .font(.system(size: 11, weight: .semibold))
          .foregroundColor(SidebarColors.labelSecondary)
          .frame(width: 18, height: 18)
      }
      .buttonStyle(.plain)
      .help(L10n.AnnotateUI.deletePresetHelp)
    }
    .padding(.horizontal, Spacing.sm)
    .padding(.vertical, 6)
  }

  private var updatePresetButton: some View {
    Button {
      handleUpdatePreset()
    } label: {
      HStack(spacing: Spacing.xs) {
        Image(systemName: "arrow.triangle.2.circlepath")
          .font(.system(size: 11, weight: .semibold))
        Text(L10n.AnnotateUI.updatePreset)
          .font(Typography.labelSmall)
          .lineLimit(1)
        Spacer(minLength: Spacing.xs)
      }
      .foregroundColor(SidebarColors.labelPrimary)
      .padding(.horizontal, Spacing.sm)
      .padding(.vertical, 7)
      .frame(height: AnnotateSidebarMetrics.control)
      .background(
        Capsule(style: .continuous)
          .fill(SidebarColors.itemDefault)
      )
      .overlay(
        Capsule(style: .continuous)
          .stroke(Color.orange.opacity(0.5), lineWidth: Size.strokeDefault)
      )
    }
    .buttonStyle(.plain)
    .help(L10n.AnnotateUI.updateSelectedPresetHelp)
  }

  private func handleCreatePreset() {
    if state.isCanvasPresetLimitReached {
      showPresetLimitAlert()
      return
    }

    guard let name = promptForPresetName(
      title: L10n.AnnotateUI.savePresetTitle,
      message: L10n.AnnotateUI.savePresetMessage,
      defaultValue: state.nextSuggestedCanvasPresetName
    ) else {
      return
    }

    switch state.saveCurrentCanvasAsPreset(name: name) {
    case .success:
      return
    case .limitReached:
      showPresetLimitAlert()
    case .invalidName:
      return
    case .unavailablePayload:
      showPresetUnavailableAlert()
    case .missingSelection:
      return
    }
  }

  private func handleUpdatePreset() {
    guard let preset = state.selectedCanvasPreset else { return }

    let alert = NSAlert()
    alert.messageText = L10n.AnnotateUI.updatePresetTitle
    alert.informativeText = L10n.AnnotateUI.updatePresetMessage(preset.name)
    alert.alertStyle = .warning
    alert.addButton(withTitle: L10n.AnnotateUI.updatePreset)
    alert.addButton(withTitle: L10n.Common.cancel)

    guard alert.runModal() == .alertFirstButtonReturn else {
      return
    }

    switch state.updateSelectedCanvasPreset() {
    case .success:
      return
    case .unavailablePayload:
      showPresetUnavailableAlert()
    case .missingSelection, .invalidName, .limitReached:
      return
    }
  }

  private func handleDeletePreset(_ preset: AnnotateCanvasPreset) {
    let alert = NSAlert()
    alert.messageText = L10n.AnnotateUI.deletePresetTitle
    alert.informativeText = L10n.AnnotateUI.deletePresetMessage(preset.name)
    alert.alertStyle = .warning
    alert.addButton(withTitle: L10n.Common.deleteAction)
    alert.addButton(withTitle: L10n.Common.cancel)

    if alert.runModal() == .alertFirstButtonReturn {
      _ = state.deleteCanvasPreset(id: preset.id)
    }
  }

  private func promptForPresetName(
    title: String,
    message: String,
    defaultValue: String
  ) -> String? {
    let alert = NSAlert()
    alert.messageText = title
    alert.informativeText = message
    alert.alertStyle = .informational
    alert.addButton(withTitle: L10n.Common.save)
    alert.addButton(withTitle: L10n.Common.cancel)

    let textField = NSTextField(frame: NSRect(x: 0, y: 0, width: 240, height: 24))
    textField.stringValue = defaultValue
    textField.placeholderString = L10n.AnnotateUI.presetNamePlaceholder
    alert.accessoryView = textField

    let response = alert.runModal()
    guard response == .alertFirstButtonReturn else {
      return nil
    }

    let value = textField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
    return value.isEmpty ? nil : value
  }

  private func showPresetLimitAlert() {
    let alert = NSAlert()
    alert.messageText = L10n.AnnotateUI.presetLimitReachedTitle
    alert.informativeText = L10n.AnnotateUI.presetLimitReachedMessage
    alert.alertStyle = .warning
    alert.addButton(withTitle: L10n.Common.ok)
    alert.runModal()
  }

  private func showPresetUnavailableAlert() {
    let alert = NSAlert()
    alert.messageText = L10n.AnnotateUI.unableToSavePresetTitle
    alert.informativeText = L10n.AnnotateUI.unableToSavePresetMessage
    alert.alertStyle = .warning
    alert.addButton(withTitle: L10n.Common.ok)
    alert.runModal()
  }

  // MARK: - Sections

  private var gradientSection: some View {
    VStack(alignment: .leading, spacing: Spacing.sm) {
      SidebarSectionHeader(title: L10n.Common.gradients)

      LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: GridConfig.gap), count: GridConfig.backgroundColumns), spacing: GridConfig.gap) {
        ForEach(GradientPreset.allCases) { preset in
          GradientPresetButton(
            preset: preset,
            isSelected: state.backgroundStyle == .gradient(preset)
          ) {
            if state.padding <= 0 {
              state.padding = 24
            }

            state.backgroundStyle = .gradient(preset)
          }
        }
      }
    }
  }

  private var wallpaperSection: some View {
    SidebarWallpaperSection(state: state)
  }

  private var blurredSection: some View {
    SidebarBlurredSection(state: state)
  }

  private var colorSection: some View {
    VStack(alignment: .leading, spacing: Spacing.sm) {
      SidebarSectionHeader(title: L10n.Common.colors)
      CompactColorSwatchGrid(selectedColor: colorBinding)
    }
  }

  private var colorBinding: Binding<Color?> {
    Binding(
      get: {
        if case let .solidColor(color) = state.backgroundStyle {
          return color
        }
        return nil
      },
      set: { newColor in
        if let color = newColor {
          state.backgroundStyle = .solidColor(color)
        }
      }
    )
  }

  private var slidersSection: some View {
    VStack(alignment: .leading, spacing: Spacing.sm) {
      CompactSliderRow(
        label: L10n.Common.padding,
        value: Binding(
          get: { state.padding },
          set: { newValue in
            state.padding = newValue
            // Auto-apply white background when padding increases from 0
            if newValue > 0, state.backgroundStyle == .none {
              state.backgroundStyle = .solidColor(.white)
            }
          }
        ),
        range: 0 ... 300,
        onDragging: { isDragging, value in
          state.previewPadding = isDragging ? value : nil
        }
      )
      CompactSliderRow(
        label: L10n.Common.shadow,
        value: Binding(
          get: { state.shadowIntensity },
          set: { state.shadowIntensity = $0 }
        ),
        range: 0 ... 1,
        onDragging: { isDragging, value in
          state.previewShadowIntensity = isDragging ? value : nil
        }
      )
      CompactSliderRow(
        label: L10n.Common.corners,
        value: Binding(
          get: { state.cornerRadius },
          set: { state.cornerRadius = $0 }
        ),
        range: 0 ... 60,
        onDragging: { isDragging, value in
          state.previewCornerRadius = isDragging ? value : nil
        }
      )
    }
  }

  private var alignmentSection: some View {
    VStack(alignment: .leading, spacing: Spacing.sm) {
      SidebarSectionHeader(title: L10n.AnnotateUI.alignment)
      AlignmentGrid(selected: Binding(
        get: { state.imageAlignment },
        set: { state.imageAlignment = $0 }
      ), onAlignmentChange: { newAlignment in
        print("DEBUG [Alignment]: Callback fired with newAlignment = \(newAlignment)")
        print("DEBUG [Alignment]: Current padding = \(state.padding), backgroundStyle = \(state.backgroundStyle)")

        // Auto-apply padding when alignment changes from center
        if state.padding < 24, newAlignment != .center {
          state.padding = 24
          print("DEBUG [Alignment]: Set padding to 24")
          // Also apply background if none
          if state.backgroundStyle == .none {
            state.backgroundStyle = .solidColor(.white)
            print("DEBUG [Alignment]: Set background to white")
          }
        }

        print("DEBUG [Alignment]: After - padding = \(state.padding), alignment = \(state.imageAlignment)")
      })
    }
  }

  private var ratioSection: some View {
    VStack(alignment: .leading, spacing: Spacing.sm) {
      HStack(spacing: Spacing.sm) {
        SidebarSectionHeader(title: L10n.AnnotateUI.backgroundRatio)
        Spacer(minLength: 0)
        aspectRatioOrientationPicker
      }
      .frame(maxWidth: .infinity)

      LazyVGrid(
        columns: Array(repeating: GridItem(.flexible(), spacing: GridConfig.gap), count: 3),
        spacing: GridConfig.gap
      ) {
        ForEach(AspectRatioOption.allCases) { option in
          AspectRatioOptionButton(
            option: option,
            isSelected: state.aspectRatio == option,
            orientation: state.aspectRatioOrientation
          ) {
            state.aspectRatio = option
          }
        }
      }
    }
  }

  private var aspectRatioOrientationPicker: some View {
    Picker("", selection: Binding(
      get: { state.aspectRatioOrientation },
      set: { state.aspectRatioOrientation = $0 }
    )) {
      ForEach(AspectRatioOrientation.allCases) { orientation in
        Image(systemName: orientation.systemImageName)
          .tag(orientation)
      }
    }
    .pickerStyle(.segmented)
    .labelsHidden()
    .controlSize(.mini)
    .fixedSize(horizontal: true, vertical: false)
    .help(L10n.AnnotateUI.toggleAspectRatioOrientation)
  }
}

// MARK: - Compact Components

struct AspectRatioOptionButton: View {
  let option: AspectRatioOption
  let isSelected: Bool
  let orientation: AspectRatioOrientation
  let action: () -> Void

  @State private var isHovering = false

  var body: some View {
    Button(action: action) {
      Text(displayName)
        .font(Typography.labelSmall)
        .fontWeight(isSelected ? .semibold : .medium)
        .foregroundColor(isSelected ? .accentColor : SidebarColors.labelPrimary)
        .lineLimit(1)
        .minimumScaleFactor(0.8)
        .frame(maxWidth: .infinity, minHeight: 30)
        .background(
          Capsule(style: .continuous)
            .fill(backgroundColor)
        )
        .overlay(
          Capsule(style: .continuous)
            .stroke(isSelected ? Color.accentColor : Color.clear, lineWidth: Size.strokeSelected)
        )
    }
    .buttonStyle(.plain)
    .onHover { isHovering = $0 }
  }

  private var backgroundColor: Color {
    if isSelected {
      return SidebarColors.itemSelected
    } else if isHovering {
      return SidebarColors.itemHover
    }
    return SidebarColors.itemDefault
  }

  private var displayName: String {
    option.effectiveDisplayName(orientation: orientation)
  }
}

struct CompactColorSwatchGrid: View {
  @Binding var selectedColor: Color?
  @ObservedObject private var paletteStore = AnnotateColorPaletteStore.shared
  @State private var draftCustomColor = Color.red

  private let colors: [Color] = [
    .red, .orange, .yellow, .green, .blue, .purple, .pink, .gray, .white, .black,
  ]

  var body: some View {
    VStack(alignment: .leading, spacing: Spacing.sm) {
      LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: GridConfig.gap), count: GridConfig.colorColumns), spacing: GridConfig.gap) {
        ForEach(colors, id: \.self) { color in
          Button {
            selectedColor = color
          } label: {
            Circle()
              .fill(color)
              .colorSwatchStyle(isSelected: AnnotateColorPaletteStore.colorsMatch(selectedColor, color))
          }
          .buttonStyle(.plain)
        }

        ForEach(paletteStore.customColors, id: \.self) { color in
          AnnotateColorSwatchButton(
            color: color,
            isSelected: AnnotateColorPaletteStore.colorsMatch(selectedColor, color),
            size: nil,
            onDelete: {
              paletteStore.removeColor(color)
            }
          ) {
            selectedColor = color
          }
        }

        AnnotateCustomColorPickerControl(
          selectedColor: customColorBinding,
          draftColor: $draftCustomColor,
          swatchSize: nil
        )
      }
    }
  }

  private var customColorBinding: Binding<Color> {
    Binding(
      get: { selectedColor ?? draftCustomColor },
      set: { color in
        draftCustomColor = color
        selectedColor = color
      }
    )
  }
}

struct CompactSliderRow: View {
  let label: String
  @Binding var value: CGFloat
  let range: ClosedRange<CGFloat>
  var onDragging: ((Bool, CGFloat) -> Void)? = nil

  @State private var localValue: CGFloat = 0
  @State private var isDragging: Bool = false
  @State private var textValue: String = ""
  @FocusState private var isTextFieldFocused: Bool

  var body: some View {
    VStack(alignment: .leading, spacing: 2) {
      HStack {
        Text(label)
          .font(Typography.labelSmall)
          .foregroundColor(SidebarColors.labelSecondary)
        Spacer()
        TextField("", text: $textValue)
          .font(Typography.labelSmall)
          .foregroundColor(SidebarColors.labelSecondary.opacity(0.9))
          .multilineTextAlignment(.trailing)
          .textFieldStyle(.plain)
          .frame(width: 36)
          .padding(.horizontal, Spacing.xs)
          .padding(.vertical, 2)
          .background(
            Radius.rect(Radius.control(forHeight: AnnotateSidebarMetrics.inlineFieldHeight))
              .fill(SidebarColors.itemDefault)
          )
          .focused($isTextFieldFocused)
          .onAppear {
            textValue = String(format: "%.0f", value)
          }
          .onChange(of: localValue) { newValue in
            if !isTextFieldFocused {
              textValue = String(format: "%.0f", newValue)
            }
          }
          .onChange(of: isTextFieldFocused) { focused in
            if !focused {
              applyTextValue()
            }
          }
          .onSubmit {
            applyTextValue()
            isTextFieldFocused = false
          }
      }
      Slider(
        value: $localValue,
        in: range,
        onEditingChanged: { editing in
          isDragging = editing
          if !editing {
            // Sync to binding only when drag ends
            value = localValue
            onDragging?(false, localValue)
          } else {
            // Drag started
            onDragging?(true, localValue)
          }
        }
      )
      .controlSize(.small)
    }
    .onAppear { localValue = value }
    .onChange(of: localValue) { newValue in
      // Update preview in real-time during drag
      if isDragging {
        onDragging?(true, newValue)
      }
    }
    .onChange(of: value) { newValue in
      // External changes sync to local (e.g., preset selection)
      if !isDragging { localValue = newValue }
    }
  }

  private func applyTextValue() {
    if let newValue = Double(textValue) {
      let clampedValue = min(max(CGFloat(newValue), range.lowerBound), range.upperBound)
      localValue = clampedValue
      value = clampedValue
      textValue = String(format: "%.0f", clampedValue)
    } else {
      textValue = String(format: "%.0f", localValue)
    }
  }
}
