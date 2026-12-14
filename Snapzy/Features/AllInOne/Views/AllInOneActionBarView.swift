//
//  AllInOneActionBarView.swift
//  Snapzy
//
//  Unified Twin-Pod Liquid Glass Dock for All-in-One Capture Mode.
//
//  Original Snapzy spatial silhouette:
//    [ Pod 1: Scope ⌄ | Stacked Monochrome Capture Tiles ]   [ Pod 2: Inline W × H | Ratio ⌄  More ⌄ ]
//
//  When the geometry pod is hidden in Settings, More ⌄ folds into the trailing edge of Pod 1 so it
//  never floats as a lone single-button pod.
//
//  Dropdown triggers (Scope, Ratio, More) share the exact tile chrome of action tiles; the only
//  affordance is the trailing chevron, which flips while the popover is open.
//
//  Every single control — including dropdowns (Scope, Ratio, Overflow) — is a pure SwiftUI Button
//  paired with a native Liquid Glass popover (never SwiftUI.Menu / NSPopUpButton), guaranteeing
//  pixel-identical typography, icon baseline, hover physics, and concentric 20pt / 14pt glass chrome.
//

import SwiftUI

// MARK: - Shared Tile Metrics

private enum AllInOneTileMetrics {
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

// MARK: - Root Dock View

struct AllInOneActionBarView: View {
  @ObservedObject var state: AllInOneSessionState
  @ObservedObject var store: AllInOneConfigurationStore

  let onSelectScope: (AllInOneTargetScope) -> Void
  let onExecuteAction: (AllInOneActionKind) -> Void
  let onApplySize: (_ width: CGFloat, _ height: CGFloat) -> Void
  let onSelectAspectPreset: (AllInOneAspectRatioPreset) -> Void
  let onToggleAspectLock: () -> Void
  let onCenterOnDisplay: () -> Void
  let onRecallLastArea: () -> Void
  let onInteractiveFocusChanged: (Bool) -> Void
  let onOpenCustomize: () -> Void

  /// Renders cleanly inside Settings live preview without dispatching real actions.
  var isPreviewMode: Bool = false

  private var config: AllInOneConfiguration { store.configuration }
  private var primaryReturnAction: AllInOneActionKind { config.resolvedReturnAction }
  private var isTallPod: Bool { config.displayStyle.isTallPodStyle }
  private var podHeight: CGFloat {
    isTallPod ? AllInOneTileMetrics.tallPodHeight : AllInOneTileMetrics.compactPodHeight
  }
  private var podShape: RoundedRectangle {
    Radius.rect(isTallPod ? Radius.panel : Radius.card)
  }

  var body: some View {
    HStack(spacing: 10) {
      // Pod 1: Capture Action Deck
      actionDeckPod

      // Pod 2: Companion Inline Geometry, Ratio & Overflow Pod (exact same height as Pod 1)
      if config.showsPrecisionPill {
        AllInOneGeometryPodView(
          state: state,
          store: store,
          podHeight: podHeight,
          podShape: podShape,
          isTallPod: isTallPod,
          isPreviewMode: isPreviewMode,
          onExecuteAction: onExecuteAction,
          onApplySize: onApplySize,
          onSelectAspectPreset: onSelectAspectPreset,
          onToggleAspectLock: onToggleAspectLock,
          onCenterOnDisplay: onCenterOnDisplay,
          onRecallLastArea: onRecallLastArea,
          onOpenCustomize: onOpenCustomize
        )
      }
    }
    .fixedSize()
    // Single GlassEffectContainer so twin pods sample once and merge optically on macOS 26+.
    .liquidGlassGroup(spacing: 10)
    .onChange(of: state.isEditingDimensions) { _ in
      notifyInteractiveFocus()
    }
    .onChange(of: state.activePopover) { _ in
      notifyInteractiveFocus()
    }
    .accessibilityElement(children: .contain)
    .accessibilityLabel(L10n.AllInOne.hudAccessibility)
  }

  private func notifyInteractiveFocus() {
    onInteractiveFocusChanged(state.isEditingDimensions || state.hasOpenPopover)
  }

  // MARK: - Pod 1: Capture Deck

  private var actionDeckPod: some View {
    HStack(spacing: isTallPod ? 2 : 2) {
      if config.showsTargetScopeSwitcher {
        AllInOneScopeDropdownTile(
          state: state,
          displayStyle: config.displayStyle,
          isPreviewMode: isPreviewMode,
          onSelectScope: onSelectScope
        )
        AllInOneEtchedHairline(height: isTallPod ? 28 : 20)
      }

      ForEach(config.visibleEntries) { entry in
        actionControl(for: entry)
      }

      if !config.showsPrecisionPill && config.showsOverflowMenu {
        AllInOneEtchedHairline(height: isTallPod ? 28 : 20)
        AllInOneOverflowDropdownTile(
          state: state,
          store: store,
          isPreviewMode: isPreviewMode,
          onExecuteAction: onExecuteAction,
          onRecallLastArea: onRecallLastArea,
          onToggleAspectLock: onToggleAspectLock,
          onOpenCustomize: onOpenCustomize
        )
      }
    }
    .padding(.horizontal, 6)
    .frame(height: podHeight)
    .liquidGlassSurface(
      shape: podShape,
      substrate: LiquidGlassTokens.baseDarkness,
      tint: 0.04,
      layer: .backdrop,
      isInteractive: true
    )
  }

  // MARK: - Action Tile

  @ViewBuilder
  private func actionControl(for entry: AllInOneActionEntry) -> some View {
    let unsupportedReason = entry.kind.unsupportedReason(
      for: state.scope,
      spansMultipleDisplays: state.spansMultipleDisplays
    )
    let isDisabled = unsupportedReason != nil
    let isPrimary = entry.kind == primaryReturnAction
    let badgeText: String? = isPrimary ? "↩" : entry.accelerator
    let tooltipText: String = {
      if let unsupportedReason {
        return unsupportedReason
      }
      var base = entry.kind.title
      if let badgeText {
        base += " (\(badgeText))"
      }
      if entry.kind.isRecordingAction && state.spansMultipleDisplays {
        base += " — \(L10n.AllInOne.unsupportedMultiDisplayRecord)"
      }
      return base
    }()

    AllInOneActionTile(
      kind: entry.kind,
      displayStyle: config.displayStyle,
      keycap: badgeText,
      isDisabled: isDisabled,
      tooltip: tooltipText
    ) {
      state.dismissTransientUI()
      onExecuteAction(entry.kind)
    }
  }
}

// MARK: - Unified Tile Chrome (Shared by Scope, Actions, and Ratio)

/// Single visual template guaranteeing 100% consistent icon baseline, typography, spacing,
/// and concentric Liquid Glass hover/active chrome across every button on the dock.
private struct AllInOneUnifiedTileContent: View {
  let systemName: String
  let label: String
  let displayStyle: AllInOneDisplayStyle
  var keycap: String? = nil
  var compactBadge: String? = nil
  var showsDropdownArrow: Bool = false
  var isHovered: Bool = false
  var isActive: Bool = false
  var isDisabled: Bool = false
  var hoverIconTint: Color? = nil

  private var iconColor: Color {
    if isDisabled { return .primary.opacity(0.28) }
    if isActive { return .accentColor }
    if isHovered, let hoverIconTint { return hoverIconTint }
    return .primary.opacity(isHovered ? 1.0 : 0.88)
  }

  private var labelColor: Color {
    if isDisabled { return .primary.opacity(0.26) }
    return .primary.opacity(isHovered || isActive ? 0.98 : 0.68)
  }

  private var showsGlass: Bool {
    !isDisabled && (isHovered || isActive)
  }

  /// Down chevron that flips up while the dropdown's popover is open.
  private func dropdownChevron(size: CGFloat) -> some View {
    Image(systemName: "chevron.down")
      .font(.system(size: size, weight: .bold))
      .foregroundColor(labelColor.opacity(isHovered || isActive ? 0.9 : 0.62))
      .rotationEffect(.degrees(isActive && !isDisabled ? 180 : 0))
      .animation(LiquidGlassTokens.hoverSpring, value: isActive)
  }

  var body: some View {
    switch displayStyle {
    case .iconAndLabel:
      let shape = Radius.controlRect(forHeight: AllInOneTileMetrics.tallTileHeight)
      VStack(spacing: 4) {
        Image(systemName: systemName)
          .symbolRenderingMode(.monochrome)
          .font(.system(size: AllInOneTileMetrics.tallIconSize, weight: .regular))
          .foregroundColor(iconColor)
          .frame(height: AllInOneTileMetrics.tallIconFrameHeight)

        HStack(spacing: 2.5) {
          Text(label)
            .font(.system(size: AllInOneTileMetrics.tallLabelSize, weight: .medium))
            .foregroundColor(labelColor)
            .lineLimit(1)

          if showsDropdownArrow {
            dropdownChevron(size: AllInOneTileMetrics.dropdownChevronSize)
          }
        }
      }
      .padding(.horizontal, 8)
      .frame(
        minWidth: AllInOneTileMetrics.tallTileMinWidth,
        minHeight: AllInOneTileMetrics.tallTileHeight,
        maxHeight: AllInOneTileMetrics.tallTileHeight
      )
      .liquidGlassChrome(shape: shape, isVisible: showsGlass, isActive: isActive)
      .contentShape(shape)
      .animation(LiquidGlassTokens.hoverSpring, value: showsGlass)

    case .compactPill:
      let shape = Capsule(style: .continuous)
      HStack(spacing: 5) {
        Image(systemName: systemName)
          .symbolRenderingMode(.monochrome)
          .font(.system(size: 13.5, weight: .medium))
          .foregroundColor(iconColor)
        Text(compactBadge ?? label)
          .font(.system(size: 12, weight: .medium))
          .foregroundColor(labelColor)
          .lineLimit(1)
        if showsDropdownArrow {
          dropdownChevron(size: 8.5)
        }
      }
      .padding(.horizontal, 10)
      .frame(height: AllInOneTileMetrics.compactControlHeight)
      .liquidGlassChrome(shape: shape, isVisible: showsGlass, isActive: isActive)
      .contentShape(shape)
      .animation(LiquidGlassTokens.hoverSpring, value: showsGlass)

    case .iconOnly:
      let shape = Radius.controlRect(forHeight: AllInOneTileMetrics.compactControlHeight)
      HStack(spacing: 3) {
        Image(systemName: systemName)
          .symbolRenderingMode(.monochrome)
          .font(.system(size: 14.5, weight: .regular))
          .foregroundColor(iconColor)
        if let compactBadge {
          Text(verbatim: compactBadge)
            .font(.system(size: 10.5, weight: .semibold, design: .rounded))
            .foregroundColor(labelColor)
        }
        if showsDropdownArrow {
          dropdownChevron(size: 8.5)
        }
      }
      .padding(.horizontal, showsDropdownArrow || compactBadge != nil ? 8 : 0)
      .frame(
        minWidth: AllInOneTileMetrics.compactControlHeight,
        minHeight: AllInOneTileMetrics.compactControlHeight,
        maxHeight: AllInOneTileMetrics.compactControlHeight
      )
      .liquidGlassChrome(shape: shape, isVisible: showsGlass, isActive: isActive)
      .contentShape(shape)
      .animation(LiquidGlassTokens.hoverSpring, value: showsGlass)

    case .iconAndKeycap:
      let shape = Radius.controlRect(forHeight: AllInOneTileMetrics.tallTileHeight)
      VStack(spacing: 4) {
        Image(systemName: systemName)
          .symbolRenderingMode(.monochrome)
          .font(.system(size: 16, weight: .regular))
          .foregroundColor(iconColor)
          .frame(height: AllInOneTileMetrics.tallIconFrameHeight)

        if showsDropdownArrow {
          HStack(spacing: 2.5) {
            Text(compactBadge ?? label)
              .font(.system(size: 9.5, weight: .medium))
              .foregroundColor(labelColor)
              .lineLimit(1)
            dropdownChevron(size: AllInOneTileMetrics.dropdownChevronSize)
          }
          .frame(height: 15)
        } else {
          Text(verbatim: keycap ?? "·")
            .font(.system(size: 9.5, weight: .semibold, design: .rounded))
            .foregroundColor(.primary.opacity(isDisabled ? 0.25 : (isHovered ? 0.92 : 0.56)))
            .padding(.horizontal, 5)
            .frame(height: 15)
            .background {
              Capsule(style: .continuous)
                .fill(Color.primary.opacity(isHovered ? 0.14 : 0.08))
            }
        }
      }
      .padding(.horizontal, 8)
      .frame(
        minWidth: 50,
        minHeight: AllInOneTileMetrics.tallTileHeight,
        maxHeight: AllInOneTileMetrics.tallTileHeight
      )
      .liquidGlassChrome(shape: shape, isVisible: showsGlass, isActive: isActive)
      .contentShape(shape)
      .animation(LiquidGlassTokens.hoverSpring, value: showsGlass)
    }
  }
}

// MARK: - Scope Dropdown Tile (Pure Button + Native Liquid Glass Popover)

private struct AllInOneScopeDropdownTile: View {
  @ObservedObject var state: AllInOneSessionState
  let displayStyle: AllInOneDisplayStyle
  let isPreviewMode: Bool
  let onSelectScope: (AllInOneTargetScope) -> Void

  @State private var isHovered = false

  private var isPopoverOpen: Binding<Bool> {
    Binding(
      get: { state.activePopover == .scope },
      set: { isOpen in
        if isOpen {
          state.togglePopover(.scope)
        } else if state.activePopover == .scope {
          state.activePopover = nil
        }
      }
    )
  }

  var body: some View {
    Button {
      guard !isPreviewMode else { return }
      state.togglePopover(.scope)
    } label: {
      AllInOneUnifiedTileContent(
        systemName: state.scope.systemImage,
        label: state.scope.title,
        displayStyle: displayStyle,
        showsDropdownArrow: true,
        isHovered: isHovered,
        isActive: state.activePopover == .scope
      )
    }
    .buttonStyle(AllInOneSpringPressButtonStyle())
    .onHover { isHovered = $0 }
    .help(L10n.AllInOne.scopeDropdownTooltip(state.scope.title))
    .accessibilityLabel(L10n.AllInOne.scopeMenuTitle)
    .accessibilityValue(state.scope.title)
    .accessibilityHint(state.scope.tooltip)
    .popover(isPresented: isPopoverOpen, arrowEdge: .bottom) {
      AllInOneScopePopoverContent(
        currentScope: state.scope,
        onSelect: { scope in
          state.activePopover = nil
          onSelectScope(scope)
        }
      )
    }
  }
}

private struct AllInOneScopePopoverContent: View {
  let currentScope: AllInOneTargetScope
  let onSelect: (AllInOneTargetScope) -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: 3) {
      AllInOnePopoverSectionHeader(title: L10n.AllInOne.scopeMenuTitle)

      ForEach(AllInOneTargetScope.allCases) { scope in
        AllInOnePopoverRow(
          systemName: scope.systemImage,
          title: scope.title,
          trailingKey: shortcutHint(for: scope),
          isSelected: scope == currentScope
        ) {
          onSelect(scope)
        }
      }
    }
    .padding(8)
    .frame(width: 176)
  }

  private func shortcutHint(for scope: AllInOneTargetScope) -> String? {
    switch scope {
    case .area: nil
    case .window: "A"
    case .fullscreen: "F"
    }
  }
}

// MARK: - Action Tile

private struct AllInOneActionTile: View {
  let kind: AllInOneActionKind
  let displayStyle: AllInOneDisplayStyle
  let keycap: String?
  let isDisabled: Bool
  let tooltip: String
  let action: () -> Void

  @State private var isHovered = false

  var body: some View {
    Button(action: action) {
      AllInOneUnifiedTileContent(
        systemName: kind.systemImage,
        label: kind.shortLabel,
        displayStyle: displayStyle,
        keycap: keycap,
        showsDropdownArrow: false,
        isHovered: isHovered,
        isActive: false,
        isDisabled: isDisabled,
        hoverIconTint: kind == .recordVideo ? Color(nsColor: .systemRed) : nil
      )
    }
    .buttonStyle(AllInOneSpringPressButtonStyle())
    .disabled(isDisabled)
    .onHover { hovering in
      isHovered = hovering && !isDisabled
    }
    .help(tooltip)
    .accessibilityLabel(kind.title)
  }
}

// MARK: - Pod 2: Inline Geometry, Aspect Ratio & Overflow Pod

private struct AllInOneGeometryPodView: View {
  @ObservedObject var state: AllInOneSessionState
  @ObservedObject var store: AllInOneConfigurationStore

  let podHeight: CGFloat
  let podShape: RoundedRectangle
  let isTallPod: Bool
  let isPreviewMode: Bool

  let onExecuteAction: (AllInOneActionKind) -> Void
  let onApplySize: (_ width: CGFloat, _ height: CGFloat) -> Void
  let onSelectAspectPreset: (AllInOneAspectRatioPreset) -> Void
  let onToggleAspectLock: () -> Void
  let onCenterOnDisplay: () -> Void
  let onRecallLastArea: () -> Void
  let onOpenCustomize: () -> Void

  @State private var widthDraft: String = ""
  @State private var heightDraft: String = ""
  @State private var isWidthHovered = false
  @State private var isHeightHovered = false
  @State private var isUnitHovered = false
  @State private var isRatioHovered = false
  @FocusState private var focusedField: AllInOneDimensionField?

  private var unit: AllInOneDimensionUnit { store.configuration.dimensionUnit }
  private var isLocked: Bool { state.lockedAspectRatio != nil }
  private var dims: (width: Int, height: Int) { state.displayDimensions(unit: unit) }

  /// Current ratio value ("Free", "16:9", …) — tells the user what is applied, not just what the button is.
  private var ratioValueTitle: String {
    if isLocked, state.activeAspectPreset != .free {
      return state.activeAspectPreset.label
    }
    return AllInOneAspectRatioPreset.free.label
  }

  private var isRatioPopoverOpen: Binding<Bool> {
    Binding(
      get: { state.activePopover == .ratio },
      set: { isOpen in
        if isOpen {
          state.togglePopover(.ratio)
        } else if state.activePopover == .ratio {
          state.activePopover = nil
        }
      }
    )
  }

  var body: some View {
    HStack(spacing: 6) {
      dimensionSection
      AllInOneEtchedHairline(height: isTallPod ? 28 : 20)
      HStack(spacing: 2) {
        ratioDropdownTile
        if store.configuration.showsOverflowMenu {
          AllInOneOverflowDropdownTile(
            state: state,
            store: store,
            isPreviewMode: isPreviewMode,
            onExecuteAction: onExecuteAction,
            onRecallLastArea: onRecallLastArea,
            onToggleAspectLock: onToggleAspectLock,
            onOpenCustomize: onOpenCustomize
          )
        }
      }
    }
    .padding(.leading, isTallPod ? 10 : 8)
    .padding(.trailing, 6)
    .frame(height: podHeight)
    .liquidGlassSurface(
      shape: podShape,
      substrate: LiquidGlassTokens.baseDarkness,
      tint: 0.04,
      layer: .backdrop,
      isInteractive: true
    )
    .onChange(of: state.editingDimensionField) { newField in
      if let newField {
        syncDraftsFromState()
        DispatchQueue.main.async {
          focusedField = newField
        }
      } else {
        focusedField = nil
      }
    }
    .onChange(of: focusedField) { newFocus in
      if newFocus == nil && state.editingDimensionField != nil {
        commitAndEndEditing()
      }
    }
    .accessibilityElement(children: .contain)
    .accessibilityLabel(L10n.AllInOne.precisionPillAccessibility)
  }

  // MARK: - Inline W × H Wells + Unit Chip

  private var dimensionSection: some View {
    HStack(spacing: 4) {
      if state.isEditableArea {
        dimensionWell(
          field: .width,
          displayValue: "\(dims.width)",
          draft: $widthDraft,
          isHovered: $isWidthHovered
        )
        Text(verbatim: "×")
          .font(.system(size: 11, weight: .medium))
          .foregroundColor(.primary.opacity(0.42))
        dimensionWell(
          field: .height,
          displayValue: "\(dims.height)",
          draft: $heightDraft,
          isHovered: $isHeightHovered
        )
      } else {
        VStack(alignment: .leading, spacing: 1) {
          if isTallPod, let title = state.target.windowTarget?.title, !title.isEmpty {
            Text(title)
              .font(.system(size: 9.5, weight: .medium))
              .foregroundColor(.primary.opacity(0.58))
              .lineLimit(1)
              .frame(maxWidth: 112, alignment: .leading)
          }
          Text(verbatim: "\(dims.width) × \(dims.height)")
            .font(.system(size: 12, weight: .medium, design: .monospaced))
            .monospacedDigit()
            .foregroundColor(.primary.opacity(0.9))
        }
        .padding(.horizontal, 4)
      }

      Button {
        guard !isPreviewMode else { return }
        let next: AllInOneDimensionUnit = unit == .points ? .pixels : .points
        store.setDimensionUnit(next)
        if state.isEditingDimensions {
          syncDraftsFromState()
        }
      } label: {
        Text(verbatim: unit.suffix)
          .font(.system(size: 9.5, weight: .semibold, design: .rounded))
          .foregroundColor(.primary.opacity(isUnitHovered ? 0.92 : 0.48))
          .frame(width: AllInOneTileMetrics.dimensionUnitWidth, height: 20)
          .liquidGlassChrome(shape: Capsule(style: .continuous), isVisible: isUnitHovered)
          .contentShape(Capsule(style: .continuous))
      }
      .buttonStyle(.plain)
      .onHover { isUnitHovered = $0 }
      .help(L10n.AllInOne.unitLabel)
    }
  }

  @ViewBuilder
  private func dimensionWell(
    field: AllInOneDimensionField,
    displayValue: String,
    draft: Binding<String>,
    isHovered: Binding<Bool>
  ) -> some View {
    let wellWidth = AllInOneTileMetrics.dimensionWellWidth
    let wellHeight = AllInOneTileMetrics.dimensionWellHeight
    let wellShape = Radius.controlRect(forHeight: wellHeight)
    let isEditing = state.isEditingDimensions && !isPreviewMode
    let isFocused = isEditing && focusedField == field

    ZStack {
      if isEditing {
        // Keep the full 50×28 well clickable so tapping top/bottom padding still focuses the field.
        Color.clear
          .contentShape(wellShape)
          .onTapGesture {
            focusedField = field
          }

        TextField("", text: draft)
          .textFieldStyle(.plain)
          .modifier(AllInOneFocusEffectDisabledModifier())
          .font(.system(size: 12, weight: .medium, design: .monospaced))
          .monospacedDigit()
          .multilineTextAlignment(.center)
          .foregroundColor(.primary)
          .focused($focusedField, equals: field)
          .onSubmit(commitAndEndEditing)
          .frame(width: wellWidth - 4)
      } else {
        Button {
          guard !isPreviewMode else { return }
          state.activePopover = nil
          syncDraftsFromState()
          state.editingDimensionField = field
        } label: {
          Text(verbatim: displayValue)
            .font(.system(size: 12, weight: .medium, design: .monospaced))
            .monospacedDigit()
            .foregroundColor(.primary.opacity(isHovered.wrappedValue ? 1.0 : 0.9))
            .frame(width: wellWidth, height: wellHeight)
            .contentShape(wellShape)
        }
        .buttonStyle(.plain)
        .help(field == .width ? L10n.AllInOne.exactWidthLabel : L10n.AllInOne.exactHeightLabel)
      }
    }
    .frame(width: wellWidth, height: wellHeight)
    .background {
      wellShape.fill(
        Color.primary.opacity(
          isFocused ? 0.14 : (isEditing ? 0.08 : (isHovered.wrappedValue ? 0.12 : 0.07))
        )
      )
    }
    .overlay {
      wellShape.strokeBorder(
        isFocused
          ? Color.accentColor.opacity(0.75)
          : Color.primary.opacity(isEditing ? 0.14 : (isHovered.wrappedValue ? 0.16 : 0.07)),
        lineWidth: isFocused ? 1.2 : 0.5
      )
    }
    .contentShape(wellShape)
    .onHover { isHovered.wrappedValue = $0 }
  }

  // MARK: - Aspect Ratio Dropdown Tile (Pure Button + Native Popover)

  private var ratioDropdownTile: some View {
    Button {
      guard !isPreviewMode else { return }
      state.togglePopover(.ratio)
    } label: {
      AllInOneUnifiedTileContent(
        systemName: isLocked ? "lock.rectangle" : "aspectratio",
        label: ratioValueTitle,
        displayStyle: store.configuration.displayStyle,
        compactBadge: ratioValueTitle,
        showsDropdownArrow: true,
        isHovered: isRatioHovered,
        isActive: state.activePopover == .ratio
      )
    }
    .buttonStyle(AllInOneSpringPressButtonStyle())
    .onHover { isRatioHovered = $0 }
    .help(L10n.AllInOne.ratioDropdownTooltip(ratioValueTitle))
    .accessibilityLabel(L10n.AllInOne.aspectRatioLabel)
    .accessibilityValue(ratioValueTitle)
    .popover(isPresented: isRatioPopoverOpen, arrowEdge: .bottom) {
      AllInOneRatioPopoverContent(
        state: state,
        store: store,
        onSelectAspectPreset: { preset in
          onSelectAspectPreset(preset)
          state.activePopover = nil
        },
        onToggleAspectLock: {
          onToggleAspectLock()
          state.activePopover = nil
        },
        onCenterOnDisplay: {
          onCenterOnDisplay()
          state.activePopover = nil
        },
        onRecallLastArea: {
          onRecallLastArea()
          state.activePopover = nil
        }
      )
    }
  }

  // MARK: - Dimension Commit Helpers

  private func syncDraftsFromState() {
    let current = state.displayDimensions(unit: unit)
    widthDraft = "\(current.width)"
    heightDraft = "\(current.height)"
  }

  private func commitAndEndEditing() {
    defer { state.editingDimensionField = nil }
    guard let parsedW = Double(widthDraft.trimmingCharacters(in: .whitespacesAndNewlines)),
          let parsedH = Double(heightDraft.trimmingCharacters(in: .whitespacesAndNewlines)),
          parsedW > 0, parsedH > 0
    else {
      return
    }
    let divisor: CGFloat = unit == .pixels ? max(state.displayScaleFactor, 1) : 1
    let pointsW = CGFloat(parsedW) / divisor
    let pointsH = CGFloat(parsedH) / divisor
    onApplySize(pointsW, pointsH)
  }
}

private struct AllInOneRatioPopoverContent: View {
  @ObservedObject var state: AllInOneSessionState
  @ObservedObject var store: AllInOneConfigurationStore

  let onSelectAspectPreset: (AllInOneAspectRatioPreset) -> Void
  let onToggleAspectLock: () -> Void
  let onCenterOnDisplay: () -> Void
  let onRecallLastArea: () -> Void

  private var isLocked: Bool { state.lockedAspectRatio != nil }

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      // Aspect ratio preset chips
      VStack(alignment: .leading, spacing: 6) {
        AllInOnePopoverSectionHeader(title: L10n.AllInOne.aspectRatioLabel)

        LazyVGrid(columns: [GridItem(.adaptive(minimum: 52), spacing: 5)], spacing: 5) {
          ForEach(AllInOneAspectRatioPreset.allCases) { preset in
            let isSelected = (preset == .free && !isLocked)
              || (isLocked && state.activeAspectPreset == preset)
            AllInOnePopoverPresetChip(
              title: preset.label,
              isSelected: isSelected,
              isDisabled: !state.isEditableArea
            ) {
              onSelectAspectPreset(preset)
            }
          }
        }
      }

      Divider()

      VStack(alignment: .leading, spacing: 3) {
        if state.isEditableArea {
          AllInOnePopoverRow(
            systemName: isLocked ? "lock.open" : "lock",
            title: isLocked ? L10n.AllInOne.unlockAspectRatio : L10n.AllInOne.lockAspectRatio,
            isSelected: false,
            action: onToggleAspectLock
          )
          AllInOnePopoverRow(
            systemName: "align.horizontal.center",
            title: L10n.AllInOne.centerOnDisplay,
            isSelected: false,
            action: onCenterOnDisplay
          )
        }

        if state.hasLastAreaToRecall {
          AllInOnePopoverRow(
            systemName: "clock.arrow.circlepath",
            title: L10n.AllInOne.recallLastArea,
            isSelected: false,
            action: onRecallLastArea
          )
        }
      }

      Divider()

      HStack {
        Text(L10n.AllInOne.unitLabel)
          .font(.system(size: 11.5, weight: .medium))
          .foregroundColor(.secondary)
        Spacer()
        Picker("", selection: Binding(
          get: { store.configuration.dimensionUnit },
          set: { store.setDimensionUnit($0) }
        )) {
          Text(verbatim: "pt").tag(AllInOneDimensionUnit.points)
          Text(verbatim: "px").tag(AllInOneDimensionUnit.pixels)
        }
        .labelsHidden()
        .pickerStyle(.segmented)
        .frame(width: 82)
      }
    }
    .padding(10)
    .frame(width: 228)
  }
}

// MARK: - Overflow Dropdown Tile (Pure Button + Native Popover)

/// "More" dropdown tile shared by Pod 2 (beside Ratio) and Pod 1's trailing edge when Pod 2 is hidden.
private struct AllInOneOverflowDropdownTile: View {
  @ObservedObject var state: AllInOneSessionState
  @ObservedObject var store: AllInOneConfigurationStore
  let isPreviewMode: Bool

  let onExecuteAction: (AllInOneActionKind) -> Void
  let onRecallLastArea: () -> Void
  let onToggleAspectLock: () -> Void
  let onOpenCustomize: () -> Void

  @State private var isHovered = false

  private var isPopoverOpen: Binding<Bool> {
    Binding(
      get: { state.activePopover == .overflow },
      set: { isOpen in
        if isOpen {
          state.togglePopover(.overflow)
        } else if state.activePopover == .overflow {
          state.activePopover = nil
        }
      }
    )
  }

  var body: some View {
    let isActive = state.activePopover == .overflow
    Button {
      guard !isPreviewMode else { return }
      state.togglePopover(.overflow)
    } label: {
      AllInOneUnifiedTileContent(
        systemName: "ellipsis",
        label: L10n.AllInOne.moreShort,
        displayStyle: store.configuration.displayStyle,
        showsDropdownArrow: true,
        isHovered: isHovered,
        isActive: isActive
      )
    }
    .buttonStyle(AllInOneSpringPressButtonStyle())
    .onHover { isHovered = $0 }
    .help(L10n.AllInOne.moreActionsTooltip)
    .accessibilityLabel(L10n.AllInOne.moreActionsTooltip)
    .popover(isPresented: isPopoverOpen, arrowEdge: .bottom) {
      AllInOneOverflowPopoverContent(
        state: state,
        store: store,
        onExecuteAction: { action in
          state.activePopover = nil
          onExecuteAction(action)
        },
        onRecallLastArea: {
          state.activePopover = nil
          onRecallLastArea()
        },
        onToggleAspectLock: {
          state.activePopover = nil
          onToggleAspectLock()
        },
        onOpenCustomize: {
          state.activePopover = nil
          onOpenCustomize()
        }
      )
    }
  }
}

private struct AllInOneOverflowPopoverContent: View {
  @ObservedObject var state: AllInOneSessionState
  @ObservedObject var store: AllInOneConfigurationStore

  let onExecuteAction: (AllInOneActionKind) -> Void
  let onRecallLastArea: () -> Void
  let onToggleAspectLock: () -> Void
  let onOpenCustomize: () -> Void

  var body: some View {
    let hidden = store.configuration.hiddenEntries

    VStack(alignment: .leading, spacing: 3) {
      if !hidden.isEmpty {
        ForEach(hidden) { entry in
          let unsupported = entry.kind.unsupportedReason(
            for: state.scope,
            spansMultipleDisplays: state.spansMultipleDisplays
          )
          AllInOnePopoverRow(
            systemName: entry.kind.systemImage,
            title: entry.kind.title,
            trailingKey: entry.accelerator,
            isSelected: false,
            isDisabled: unsupported != nil
          ) {
            onExecuteAction(entry.kind)
          }
          .help(unsupported ?? entry.kind.title)
        }
        Divider()
          .padding(.vertical, 3)
      }

      if state.hasLastAreaToRecall {
        AllInOnePopoverRow(
          systemName: "clock.arrow.circlepath",
          title: L10n.AllInOne.recallLastArea,
          isSelected: false,
          action: onRecallLastArea
        )
      }

      if state.isEditableArea {
        let isLocked = state.lockedAspectRatio != nil
        AllInOnePopoverRow(
          systemName: isLocked ? "lock.open" : "lock",
          title: isLocked ? L10n.AllInOne.unlockAspectRatio : L10n.AllInOne.lockAspectRatio,
          isSelected: false,
          action: onToggleAspectLock
        )
      }

      if state.hasLastAreaToRecall || state.isEditableArea {
        Divider()
          .padding(.vertical, 3)
      }

      AllInOnePopoverRow(
        systemName: "slider.horizontal.3",
        title: L10n.AllInOne.customizeAction,
        isSelected: false,
        action: onOpenCustomize
      )
    }
    .padding(8)
    .frame(width: 224)
  }
}

// MARK: - Shared Liquid Glass Popover Primitives

private struct AllInOnePopoverSectionHeader: View {
  let title: String

  var body: some View {
    Text(title)
      .font(.system(size: 11, weight: .semibold))
      .foregroundColor(.secondary)
      .padding(.horizontal, 8)
      .padding(.top, 2)
      .padding(.bottom, 2)
  }
}

private struct AllInOnePopoverRow: View {
  let systemName: String
  let title: String
  var trailingKey: String? = nil
  var isSelected: Bool = false
  var isDisabled: Bool = false
  let action: () -> Void

  @State private var isHovered = false

  private var selectedInk: Color { LiquidGlassTokens.inkOnAccent }

  var body: some View {
    let showsChrome = !isDisabled && (isHovered || isSelected)
    Button(action: action) {
      HStack(spacing: 8) {
        Image(systemName: systemName)
          .symbolRenderingMode(.monochrome)
          .font(.system(size: 12.5, weight: .medium))
          .foregroundColor(
            isDisabled
              ? .primary.opacity(0.28)
              : (isSelected ? selectedInk : .secondary)
          )
          .frame(width: 16)

        Text(title)
          .font(.system(size: 12, weight: isSelected ? .semibold : .regular))
          .foregroundColor(
            isDisabled
              ? .primary.opacity(0.32)
              : (isSelected ? selectedInk : .primary)
          )
          .lineLimit(1)

        Spacer(minLength: 8)

        if let trailingKey {
          Text(verbatim: trailingKey)
            .font(.system(size: 10, weight: .semibold, design: .rounded))
            .foregroundColor(isSelected ? selectedInk.opacity(0.85) : .secondary)
            .padding(.horizontal, 5)
            .padding(.vertical, 1)
            .background {
              Capsule(style: .continuous)
                .fill(isSelected ? selectedInk.opacity(0.16) : Color.primary.opacity(0.08))
            }
        }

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
        isVisible: showsChrome,
        isActive: isSelected,
        glassTint: isSelected ? .accentColor : nil
      )
      .contentShape(Capsule(style: .continuous))
      .animation(LiquidGlassTokens.hoverSpring, value: showsChrome)
    }
    .buttonStyle(.plain)
    .disabled(isDisabled)
    .onHover { hovering in
      isHovered = hovering && !isDisabled
    }
  }
}

private struct AllInOnePopoverPresetChip: View {
  let title: String
  let isSelected: Bool
  let isDisabled: Bool
  let action: () -> Void

  @State private var isHovered = false

  var body: some View {
    let shape = Capsule(style: .continuous)
    let showsChrome = !isDisabled && (isSelected || isHovered)
    Button(action: action) {
      Text(title)
        .font(.system(size: 11, weight: isSelected ? .semibold : .medium, design: .rounded))
        .foregroundColor(
          isDisabled
            ? .primary.opacity(0.3)
            : (isSelected ? LiquidGlassTokens.inkOnAccent : .primary.opacity(0.88))
        )
        .frame(maxWidth: .infinity)
        .frame(height: 24)
        .background {
          shape.fill(Color.primary.opacity(showsChrome ? 0 : 0.06))
        }
        .liquidGlassChrome(
          shape: shape,
          isVisible: showsChrome,
          isActive: isSelected,
          glassTint: isSelected ? .accentColor : nil
        )
        .contentShape(shape)
        .animation(LiquidGlassTokens.hoverSpring, value: showsChrome)
    }
    .buttonStyle(.plain)
    .disabled(isDisabled)
    .onHover { isHovered = $0 && !isDisabled }
  }
}

// MARK: - Etched Hairline & Spring Press

private struct AllInOneEtchedHairline: View {
  var height: CGFloat = 24

  var body: some View {
    Rectangle()
      .fill(
        LinearGradient(
          colors: [.clear, Color.primary.opacity(0.16), .clear],
          startPoint: .top,
          endPoint: .bottom
        )
      )
      .frame(width: 1, height: height)
      .padding(.horizontal, 2)
  }
}

private struct AllInOneSpringPressButtonStyle: ButtonStyle {
  func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .scaleEffect(configuration.isPressed ? 0.96 : 1.0)
      .animation(LiquidGlassTokens.pressSpring, value: configuration.isPressed)
  }
}

private struct AllInOneFocusEffectDisabledModifier: ViewModifier {
  func body(content: Content) -> some View {
    if #available(macOS 14.0, *) {
      content.focusEffectDisabled()
    } else {
      content
    }
  }
}
