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
//  pixel-identical typography, icon baseline, hover physics, and concentric glass chrome.
//
//  Liquid Glass architecture (macOS 27 / 26 / 13–15):
//    • macOS 26+ (native): Single `GlassEffectContainer(spacing: 0)` batches both pods in one GPU
//      pass. Each pod applies non-interactive `.glassEffect(.regular, in: podShape)` so it natively
//      tracks System Settings → Appearance → Liquid Glass (Clear ↔ Tinted slider on macOS 27 and
//      Clear / Tinted on macOS 26), Dark/Light appearance, and Reduce Transparency. Child controls
//      never nest `.glassEffect()` inside a glass pod; they use SwiftUI hierarchical foreground
//      styles (`.primary` / `.secondary` / `.tertiary`) and `.quaternary` highlight plates so every
//      glyph, icon, divider, and hover fill inherits native `vibrantColorMatrix` adaptation.
//    • macOS 13–15 (or Liquid Glass turned off in Snapzy Settings): Behind-window `NSVisualEffectView`
//      (`.hudWindow`) with adaptive hairline and per-pod drop shadow (or `.regularMaterial` in the
//      Preferences live preview so it never punches through to the desktop).
//    • Reduce Transparency (all OS versions): High-contrast solid `.windowBackgroundColor` pod with
//      semantic separator border and crisp drop shadow.
//

import AppKit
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
  var onEditingDimensionsChanged: ((Bool) -> Void)? = nil
  let onOpenCustomize: () -> Void

  /// Renders cleanly inside Settings live preview without dispatching real actions.
  var isPreviewMode: Bool = false

  @Environment(\.liquidGlassRenderMode) private var renderMode
  @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
  @AppStorage(PreferencesKeys.useLiquidGlass) private var isLiquidGlassEnabled = true

  private var usesNativeGlass: Bool {
    !reduceTransparency
      && LiquidGlassCapabilities.usesNativeGlass(for: renderMode, userEnabled: isLiquidGlassEnabled)
  }

  private var config: AllInOneConfiguration { store.configuration }
  private var primaryReturnAction: AllInOneActionKind { config.resolvedReturnAction }
  private var isTallPod: Bool { config.displayStyle.isTallPodStyle }
  private var podHeight: CGFloat {
    isTallPod ? AllInOneTileMetrics.tallPodHeight : AllInOneTileMetrics.compactPodHeight
  }
  /// Concentric with inner tile geometry: 20pt outer radius pairs cleanly with 14pt tall tiles
  /// (`20 - 6 = 14`) and keeps 44pt compact pods pill-soft like native macOS 26/27 floating bars.
  private var podShape: RoundedRectangle {
    Radius.rect(Radius.panel)
  }

  var body: some View {
    dockPods
      .fixedSize()
      .modifier(AllInOnePodGlassGroupModifier(enabled: usesNativeGlass))
      .onChange(of: state.isEditingDimensions) { isEditing in
        onEditingDimensionsChanged?(isEditing)
        notifyInteractiveFocus()
      }
      .onChange(of: state.activePopover) { _ in
        notifyInteractiveFocus()
      }
      .accessibilityElement(children: .contain)
      .accessibilityLabel(L10n.AllInOne.hudAccessibility)
  }

  private var dockPods: some View {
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
  }

  private func notifyInteractiveFocus() {
    onInteractiveFocusChanged(state.isEditingDimensions || state.hasOpenPopover)
  }

  // MARK: - Pod 1: Capture Deck

  private var actionDeckPod: some View {
    HStack(spacing: 2) {
      if config.showsTargetScopeSwitcher {
        AllInOneScopeDropdownTile(
          state: state,
          displayStyle: config.displayStyle,
          isPreviewMode: isPreviewMode,
          onSelectScope: onSelectScope
        )
        AllInOneEtchedHairline(height: isTallPod ? 28 : 20, usesNativeGlass: usesNativeGlass)
      }

      ForEach(config.visibleEntries) { entry in
        actionControl(for: entry)
      }

      if !config.showsPrecisionPill && config.showsOverflowMenu {
        AllInOneEtchedHairline(height: isTallPod ? 28 : 20, usesNativeGlass: usesNativeGlass)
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
    .modifier(AllInOnePodSurfaceModifier(shape: podShape, isPreviewMode: isPreviewMode))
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

/// Single visual template guaranteeing consistent icon baseline, typography, spacing, and native
/// vibrant hover/active highlight across every button on the dock — without nesting `.glassEffect()`
/// inside the pod's own Liquid Glass surface.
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

  @Environment(\.liquidGlassRenderMode) private var renderMode
  @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
  @AppStorage(PreferencesKeys.useLiquidGlass) private var isLiquidGlassEnabled = true

  private var usesNativeGlass: Bool {
    !reduceTransparency
      && LiquidGlassCapabilities.usesNativeGlass(for: renderMode, userEnabled: isLiquidGlassEnabled)
  }

  private var showsPlate: Bool {
    !isDisabled && (isHovered || isActive)
  }

  /// Hierarchical foreground style preserves macOS 26/27 `vibrantColorMatrix` on glass pods.
  private var iconStyle: AnyShapeStyle {
    if isDisabled { return AnyShapeStyle(.tertiary) }
    if isHovered, let hoverIconTint { return AnyShapeStyle(hoverIconTint) }
    return AnyShapeStyle(.primary)
  }

  private var labelStyle: AnyShapeStyle {
    if isDisabled { return AnyShapeStyle(.tertiary) }
    return (isHovered || isActive) ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary)
  }

  private var chevronStyle: AnyShapeStyle {
    if isDisabled { return AnyShapeStyle(.tertiary) }
    return (isHovered || isActive) ? AnyShapeStyle(.primary) : AnyShapeStyle(.tertiary)
  }

  /// Down chevron that flips up while the dropdown's popover is open.
  private func dropdownChevron(size: CGFloat) -> some View {
    Image(systemName: "chevron.down")
      .font(.system(size: size, weight: .bold))
      .foregroundStyle(chevronStyle)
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
          .foregroundStyle(iconStyle)
          .frame(height: AllInOneTileMetrics.tallIconFrameHeight)

        HStack(spacing: 2.5) {
          Text(label)
            .font(.system(size: AllInOneTileMetrics.tallLabelSize, weight: .medium))
            .foregroundStyle(labelStyle)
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
      .background {
        AllInOneTilePlate(
          shape: shape,
          isHovered: isHovered && !isDisabled,
          isActive: isActive && !isDisabled,
          usesNativeGlass: usesNativeGlass
        )
      }
      .contentShape(shape)
      .animation(.easeOut(duration: 0.12), value: showsPlate)

    case .compactPill:
      let shape = Capsule(style: .continuous)
      HStack(spacing: 5) {
        Image(systemName: systemName)
          .symbolRenderingMode(.monochrome)
          .font(.system(size: 13.5, weight: .medium))
          .foregroundStyle(iconStyle)
        Text(compactBadge ?? label)
          .font(.system(size: 12, weight: .medium))
          .foregroundStyle(labelStyle)
          .lineLimit(1)
        if showsDropdownArrow {
          dropdownChevron(size: 8.5)
        }
      }
      .padding(.horizontal, 10)
      .frame(height: AllInOneTileMetrics.compactControlHeight)
      .background {
        AllInOneTilePlate(
          shape: shape,
          isHovered: isHovered && !isDisabled,
          isActive: isActive && !isDisabled,
          usesNativeGlass: usesNativeGlass
        )
      }
      .contentShape(shape)
      .animation(.easeOut(duration: 0.12), value: showsPlate)

    case .iconOnly:
      let shape = Radius.controlRect(forHeight: AllInOneTileMetrics.compactControlHeight)
      HStack(spacing: 3) {
        Image(systemName: systemName)
          .symbolRenderingMode(.monochrome)
          .font(.system(size: 14.5, weight: .regular))
          .foregroundStyle(iconStyle)
        if let compactBadge {
          Text(verbatim: compactBadge)
            .font(.system(size: 10.5, weight: .semibold, design: .rounded))
            .foregroundStyle(labelStyle)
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
      .background {
        AllInOneTilePlate(
          shape: shape,
          isHovered: isHovered && !isDisabled,
          isActive: isActive && !isDisabled,
          usesNativeGlass: usesNativeGlass
        )
      }
      .contentShape(shape)
      .animation(.easeOut(duration: 0.12), value: showsPlate)

    case .iconAndKeycap:
      let shape = Radius.controlRect(forHeight: AllInOneTileMetrics.tallTileHeight)
      VStack(spacing: 4) {
        Image(systemName: systemName)
          .symbolRenderingMode(.monochrome)
          .font(.system(size: 16, weight: .regular))
          .foregroundStyle(iconStyle)
          .frame(height: AllInOneTileMetrics.tallIconFrameHeight)

        if showsDropdownArrow {
          HStack(spacing: 2.5) {
            Text(compactBadge ?? label)
              .font(.system(size: 9.5, weight: .medium))
              .foregroundStyle(labelStyle)
              .lineLimit(1)
            dropdownChevron(size: AllInOneTileMetrics.dropdownChevronSize)
          }
          .frame(height: 15)
        } else {
          Text(verbatim: keycap ?? "·")
            .font(.system(size: 9.5, weight: .semibold, design: .rounded))
            .foregroundStyle(isDisabled ? AnyShapeStyle(.tertiary) : (isHovered ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary)))
            .padding(.horizontal, 5)
            .frame(height: 15)
            .background {
              AllInOneVibrantFill(
                shape: Capsule(style: .continuous),
                usesNativeGlass: usesNativeGlass,
                emphasized: isHovered && !isDisabled
              )
            }
        }
      }
      .padding(.horizontal, 8)
      .frame(
        minWidth: 50,
        minHeight: AllInOneTileMetrics.tallTileHeight,
        maxHeight: AllInOneTileMetrics.tallTileHeight
      )
      .background {
        AllInOneTilePlate(
          shape: shape,
          isHovered: isHovered && !isDisabled,
          isActive: isActive && !isDisabled,
          usesNativeGlass: usesNativeGlass
        )
      }
      .contentShape(shape)
      .animation(.easeOut(duration: 0.12), value: showsPlate)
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

  @Environment(\.liquidGlassRenderMode) private var renderMode
  @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
  @AppStorage(PreferencesKeys.useLiquidGlass) private var isLiquidGlassEnabled = true

  private var usesNativeGlass: Bool {
    !reduceTransparency
      && LiquidGlassCapabilities.usesNativeGlass(for: renderMode, userEnabled: isLiquidGlassEnabled)
  }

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
      AllInOneEtchedHairline(height: isTallPod ? 28 : 20, usesNativeGlass: usesNativeGlass)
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
    .modifier(AllInOnePodSurfaceModifier(shape: podShape, isPreviewMode: isPreviewMode))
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
          .foregroundStyle(.tertiary)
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
              .foregroundStyle(.secondary)
              .lineLimit(1)
              .frame(maxWidth: 112, alignment: .leading)
          }
          Text(verbatim: "\(dims.width) × \(dims.height)")
            .font(.system(size: 12, weight: .medium, design: .monospaced))
            .monospacedDigit()
            .foregroundStyle(.primary)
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
          .foregroundStyle(isUnitHovered ? .primary : .secondary)
          .frame(width: AllInOneTileMetrics.dimensionUnitWidth, height: 20)
          .background {
            AllInOneTilePlate(
              shape: Capsule(style: .continuous),
              isHovered: isUnitHovered,
              isActive: false,
              usesNativeGlass: usesNativeGlass
            )
          }
          .contentShape(Capsule(style: .continuous))
          .animation(.easeOut(duration: 0.12), value: isUnitHovered)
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
          .foregroundStyle(.primary)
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
            .foregroundStyle(.primary)
            .frame(width: wellWidth, height: wellHeight)
            .contentShape(wellShape)
        }
        .buttonStyle(.plain)
        .help(field == .width ? L10n.AllInOne.exactWidthLabel : L10n.AllInOne.exactHeightLabel)
      }
    }
    .frame(width: wellWidth, height: wellHeight)
    .background {
      AllInOneVibrantFill(
        shape: wellShape,
        usesNativeGlass: usesNativeGlass,
        emphasized: isFocused || isHovered.wrappedValue
      )
    }
    .overlay {
      if isFocused {
        wellShape.strokeBorder(Color.accentColor.opacity(0.8), lineWidth: 1.25)
      } else if !usesNativeGlass {
        wellShape.strokeBorder(
          Color.primary.opacity(isEditing ? 0.14 : (isHovered.wrappedValue ? 0.16 : 0.08)),
          lineWidth: 0.5
        )
      }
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
      .foregroundStyle(.secondary)
      .padding(.horizontal, 8)
      .padding(.top, 2)
      .padding(.bottom, 2)
  }
}

/// Popover row styled to sit directly on macOS 26/27's native Liquid Glass popover (or macOS 13–15
/// vibrancy popover) without stacking nested `.glassEffect()` layers.
private struct AllInOnePopoverRow: View {
  let systemName: String
  let title: String
  var trailingKey: String? = nil
  var isSelected: Bool = false
  var isDisabled: Bool = false
  let action: () -> Void

  @State private var isHovered = false
  @Environment(\.liquidGlassRenderMode) private var renderMode
  @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
  @AppStorage(PreferencesKeys.useLiquidGlass) private var isLiquidGlassEnabled = true

  private var usesNativeGlass: Bool {
    !reduceTransparency
      && LiquidGlassCapabilities.usesNativeGlass(for: renderMode, userEnabled: isLiquidGlassEnabled)
  }

  private var selectedInk: Color { LiquidGlassTokens.inkOnAccent }

  var body: some View {
    let shape = Capsule(style: .continuous)
    let showsHighlight = !isDisabled && (isHovered || isSelected)
    Button(action: action) {
      HStack(spacing: 8) {
        Image(systemName: systemName)
          .symbolRenderingMode(.monochrome)
          .font(.system(size: 12.5, weight: .medium))
          .foregroundStyle(
            isDisabled
              ? AnyShapeStyle(.tertiary)
              : (isSelected ? AnyShapeStyle(selectedInk) : AnyShapeStyle(.secondary))
          )
          .frame(width: 16)

        Text(title)
          .font(.system(size: 12, weight: isSelected ? .semibold : .regular))
          .foregroundStyle(
            isDisabled
              ? AnyShapeStyle(.tertiary)
              : (isSelected ? AnyShapeStyle(selectedInk) : AnyShapeStyle(.primary))
          )
          .lineLimit(1)

        Spacer(minLength: 8)

        if let trailingKey {
          Text(verbatim: trailingKey)
            .font(.system(size: 10, weight: .semibold, design: .rounded))
            .foregroundStyle(isSelected ? AnyShapeStyle(selectedInk.opacity(0.88)) : AnyShapeStyle(.secondary))
            .padding(.horizontal, 5)
            .padding(.vertical, 1)
            .background {
              if isSelected {
                Capsule(style: .continuous).fill(selectedInk.opacity(0.18))
              } else {
                AllInOneVibrantFill(
                  shape: Capsule(style: .continuous),
                  usesNativeGlass: usesNativeGlass,
                  emphasized: false
                )
              }
            }
        }

        if isSelected {
          Image(systemName: "checkmark")
            .font(.system(size: 10, weight: .bold))
            .foregroundStyle(selectedInk)
        }
      }
      .padding(.horizontal, 8)
      .padding(.vertical, 6)
      .background {
        if isSelected && !isDisabled {
          shape.fill(Color.accentColor)
        } else {
          AllInOneTilePlate(
            shape: shape,
            isHovered: isHovered && !isDisabled,
            isActive: false,
            usesNativeGlass: usesNativeGlass
          )
        }
      }
      .contentShape(shape)
      .animation(.easeOut(duration: 0.12), value: showsHighlight)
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
  @Environment(\.liquidGlassRenderMode) private var renderMode
  @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
  @AppStorage(PreferencesKeys.useLiquidGlass) private var isLiquidGlassEnabled = true

  private var usesNativeGlass: Bool {
    !reduceTransparency
      && LiquidGlassCapabilities.usesNativeGlass(for: renderMode, userEnabled: isLiquidGlassEnabled)
  }

  var body: some View {
    let shape = Capsule(style: .continuous)
    let showsHighlight = !isDisabled && (isSelected || isHovered)
    Button(action: action) {
      Text(title)
        .font(.system(size: 11, weight: isSelected ? .semibold : .medium, design: .rounded))
        .foregroundStyle(
          isDisabled
            ? AnyShapeStyle(.tertiary)
            : (isSelected ? AnyShapeStyle(LiquidGlassTokens.inkOnAccent) : AnyShapeStyle(.primary))
        )
        .frame(maxWidth: .infinity)
        .frame(height: 24)
        .background {
          if isSelected && !isDisabled {
            shape.fill(Color.accentColor)
          } else {
            AllInOneVibrantFill(
              shape: shape,
              usesNativeGlass: usesNativeGlass,
              emphasized: isHovered && !isDisabled
            )
          }
        }
        .contentShape(shape)
        .animation(.easeOut(duration: 0.12), value: showsHighlight)
    }
    .buttonStyle(.plain)
    .disabled(isDisabled)
    .onHover { isHovered = $0 && !isDisabled }
  }
}

// MARK: - Native Pod Surface, Vibrant Plates & Etched Hairline

/// Batches both pods inside one `GlassEffectContainer(spacing: 0)` on macOS 26+ so the GPU samples
/// once without distorting the 10pt gap between pods.
private struct AllInOnePodGlassGroupModifier: ViewModifier {
  let enabled: Bool

  @ViewBuilder
  func body(content: Content) -> some View {
    if #available(macOS 26.0, *), enabled {
      GlassEffectContainer(spacing: 0) {
        content
      }
    } else {
      content
    }
  }
}

/// Native macOS 26/27 Liquid Glass pod surface (`.glassEffect(.regular)` — responds automatically to
/// System Settings → Appearance → Liquid Glass Clear ↔ Tinted slider on macOS 27 and Clear / Tinted
/// on macOS 26), behind-window vibrancy on macOS 13–15, `.regularMaterial` in Settings preview, and
/// a solid high-contrast plate under Reduce Transparency.
private struct AllInOnePodSurfaceModifier<S: InsettableShape>: ViewModifier {
  let shape: S
  let isPreviewMode: Bool

  @Environment(\.colorScheme) private var colorScheme
  @Environment(\.liquidGlassRenderMode) private var renderMode
  @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
  @AppStorage(PreferencesKeys.useLiquidGlass) private var isLiquidGlassEnabled = true

  private var usesNativeGlass: Bool {
    !reduceTransparency
      && LiquidGlassCapabilities.usesNativeGlass(for: renderMode, userEnabled: isLiquidGlassEnabled)
  }

  private var isDark: Bool { colorScheme == .dark }

  /// Static backing under the native glass so the pod reads as dark as the recording toolbar's
  /// `.hudWindow` material. `Glass.tint` is an accent blend and barely darkens neutral colors, so
  /// the depth comes from what the glass samples instead.
  private var podHUDBacking: Color {
    Color.black.opacity(isDark ? 0.45 : 0.12)
  }

  @ViewBuilder
  func body(content: Content) -> some View {
    if reduceTransparency {
      content.background {
        shape
          .fill(Color(nsColor: .windowBackgroundColor))
          .overlay(
            shape.strokeBorder(
              Color(nsColor: .separatorColor),
              lineWidth: LiquidGlassTokens.specularLineWidth
            )
          )
          .shadow(
            color: isPreviewMode ? .clear : Color.black.opacity(isDark ? 0.34 : 0.18),
            radius: 10,
            x: 0,
            y: 4
          )
      }
    } else if #available(macOS 26.0, *), usesNativeGlass {
      // Non-interactive container glass: tracks Appearance → Liquid Glass natively without
      // container-wide lensing or custom substrate/outline layers that fight Clear/Tinted modes.
      // The dark backing sits *behind* the glass, outside the label layer, and never changes with
      // hover, so tile labels are not re-composited and do not blink.
      content
        .glassEffect(.regular, in: shape)
        .background { shape.fill(podHUDBacking) }
    } else if isPreviewMode {
      // Settings preview sits inside a regular window over a mock sky; avoid `.behindWindow`
      // `NSVisualEffectView` which would punch through to the real desktop behind Preferences.
      content.background {
        ZStack {
          shape.fill(.regularMaterial)
          shape.strokeBorder(
            LinearGradient(
              colors: isDark
                ? [LiquidGlassTokens.specularTopColor, LiquidGlassTokens.specularBottomColor]
                : [Color.black.opacity(0.14), Color.black.opacity(0.06)],
              startPoint: .topLeading,
              endPoint: .bottomTrailing
            ),
            lineWidth: LiquidGlassTokens.specularLineWidth
          )
        }
        .shadow(color: Color.black.opacity(isDark ? 0.28 : 0.14), radius: 8, x: 0, y: 3)
      }
    } else {
      // macOS 13–15 (or user disabled Liquid Glass): the same plain behind-window `.hudWindow`
      // material as the recording toolbar, plus per-pod elevation shadow and hairline.
      content.background {
        ZStack {
          // Only the outer shadow is visible; the vibrancy view above covers the interior.
          shape
            .fill(Color.black.opacity(isDark ? 0.28 : 0.16))
            .shadow(
              color: Color.black.opacity(isDark ? 0.36 : 0.20),
              radius: 12,
              x: 0,
              y: 5
            )
          LiquidGlassVibrancyBackdrop(material: .hudWindow, blending: .behindWindow)
            .clipShape(shape)
          shape.strokeBorder(
            LinearGradient(
              colors: isDark
                ? [LiquidGlassTokens.specularTopColor, LiquidGlassTokens.specularBottomColor]
                : [Color.black.opacity(0.14), Color.black.opacity(0.06)],
              startPoint: .topLeading,
              endPoint: .bottomTrailing
            ),
            lineWidth: LiquidGlassTokens.specularLineWidth
          )
        }
      }
    }
  }
}

/// Lightweight highlight plate for controls sitting *inside* a Liquid Glass pod. Uses `.quaternary`
/// on native glass so Core Animation applies `vibrantColorMatrix` with zero nested `SDFLayer`s.
private struct AllInOneTilePlate<S: InsettableShape>: View {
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
private struct AllInOneVibrantFill<S: Shape>: View {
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

private struct AllInOneEtchedHairline: View {
  var height: CGFloat = 24
  var usesNativeGlass: Bool = false

  var body: some View {
    Group {
      if usesNativeGlass {
        Capsule(style: .continuous)
          .fill(.quaternary)
      } else {
        Rectangle()
          .fill(
            LinearGradient(
              colors: [.clear, Color.primary.opacity(0.16), .clear],
              startPoint: .top,
              endPoint: .bottom
            )
          )
      }
    }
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
