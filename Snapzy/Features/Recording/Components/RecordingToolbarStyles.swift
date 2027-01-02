//
//  RecordingToolbarStyles.swift
//  Snapzy
//
//  Design constants and button styles for the recording toolbar
//  Styled to match Apple's native macOS recording toolbar aesthetic
//

import SwiftUI

// MARK: - Toolbar Constants

enum ToolbarConstants {
  static let iconButtonSize: CGFloat = 32
  static let iconSize: CGFloat = 15
  /// Derived, not chosen: at 32pt the previous 6pt corner was the squarest control in the app
  /// (ratio 0.19) while the record/stop pills beside it were fully rounded. See `Radius`.
  static let buttonCornerRadius = Radius.control(forHeight: iconButtonSize)
  static let toolbarCornerRadius = Radius.card
  static let dividerHeight: CGFloat = 20
  static let itemSpacing: CGFloat = 4
  static let groupSpacing: CGFloat = 2
  static let horizontalPadding: CGFloat = 10
  static let verticalPadding: CGFloat = 6
  static let hoverAnimation: Animation = .easeInOut(duration: 0.15)
  static let pressAnimation: Animation = .easeInOut(duration: 0.1)

  /// Shared hit/glass shape for the icon-only toolbar controls, so chrome and hit target never
  /// drift. Labelled controls use `textButtonShape`.
  static var buttonShape: RoundedRectangle {
    Radius.rect(buttonCornerRadius)
  }

  /// Labelled toolbar actions (`Options`, `Record`, `Stop`) are text buttons, so they take the
  /// app's pill shape; the pill derives its radius from the control's height by construction.
  static var textButtonShape: Capsule {
    Capsule(style: .continuous)
  }
}

// MARK: - Native Toolbar Button Style (for icon buttons)

struct NativeToolbarButtonStyle: ButtonStyle {
  var isActive: Bool = false

  func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .opacity(configuration.isPressed ? 0.6 : 1.0)
      .animation(ToolbarConstants.pressAnimation, value: configuration.isPressed)
  }
}

// MARK: - Record Button Style (native text style, no colored background)

struct RecordButtonStyle: ButtonStyle {
  @State private var isHovered = false

  func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .font(.system(size: 13, weight: .regular))
      .foregroundColor(.primary)
      .padding(.horizontal, 12)
      .padding(.vertical, 6)
      .liquidGlassChrome(
        shape: ToolbarConstants.textButtonShape,
        isVisible: configuration.isPressed,
        isActive: configuration.isPressed
      )
      .animation(LiquidGlassTokens.pressSpring, value: configuration.isPressed)
  }
}

// MARK: - Options Button Style (text with chevron, native look)

struct OptionsButtonStyle: ButtonStyle {
  func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .font(.system(size: 13, weight: .regular))
      .foregroundColor(.primary)
      .padding(.horizontal, 12)
      .padding(.vertical, 6)
      .liquidGlassChrome(
        shape: ToolbarConstants.textButtonShape,
        isVisible: configuration.isPressed,
        isActive: configuration.isPressed
      )
      .animation(LiquidGlassTokens.pressSpring, value: configuration.isPressed)
  }
}

// MARK: - Recording Toolbar Divider

struct RecordingToolbarDivider: View {
  @Environment(\.recordingToolbarDisplayStyle) private var style

  var body: some View {
    Rectangle()
      .fill(Color.primary.opacity(0.15))
      .frame(width: 1, height: style.recordingToolbarDividerHeight)
      .padding(.horizontal, 4)
  }
}

/// Label for every icon control in the pre-record toolbar. In the classic `.iconOnly` style it is
/// the 32pt icon square; with a `title` and another display style it renders an All-in-One tile.
struct ToolbarIconButtonLabel: View {
  let systemName: String
  var iconSize: CGFloat = ToolbarConstants.iconSize
  /// Short tile label; `nil` keeps the classic icon in every style.
  var title: String? = nil
  var keycap: String? = nil
  var showsDropdownArrow: Bool = false
  /// `false` dims the classic icon (unselected capture mode).
  var isSelected: Bool = true
  /// Selected mode or open dropdown: tiles keep their highlight plate.
  var isActive: Bool = false
  /// Tiles only: `false` when the host draws the highlight itself.
  var drawsPlate: Bool = true
  /// Icon & Keycap only: show the title as text in the keycap row.
  var showsLabelInKeycapRow: Bool = false
  let isHovered: Bool

  @Environment(\.recordingToolbarDisplayStyle) private var style

  /// Unselected mode 0.5, selected mode 1.0, plain controls 0.85 → 1.0 on hover.
  private var classicIconOpacity: Double {
    guard isSelected else { return 0.5 }
    return isActive || isHovered ? 1.0 : 0.85
  }

  var body: some View {
    if let title, !style.usesClassicRecordingToolbar {
      AllInOneUnifiedTileContent(
        systemName: systemName,
        label: title,
        displayStyle: style,
        keycap: keycap,
        showsDropdownArrow: showsDropdownArrow,
        isHovered: isHovered,
        isActive: isActive,
        drawsPlate: drawsPlate,
        showsLabelInKeycapRow: showsLabelInKeycapRow
      )
      // The window sizes to its fitting size; keep labels from truncating to an ellipsis.
      .fixedSize()
    } else {
      Image(systemName: systemName)
        .font(.system(size: iconSize, weight: .medium))
        .foregroundColor(.primary.opacity(classicIconOpacity))
        .frame(
          width: ToolbarConstants.iconButtonSize,
          height: ToolbarConstants.iconButtonSize
        )
        .recordingToolbarHoverPlate(shape: ToolbarConstants.buttonShape, isVisible: isHovered)
        .animation(LiquidGlassTokens.hoverSpring, value: isHovered)
    }
  }
}

// MARK: - Hover Plate

private struct RecordingToolbarHoverPlateModifier<S: InsettableShape>: ViewModifier {
  let shape: S
  let isVisible: Bool
  let isActive: Bool

  @Environment(\.liquidGlassRenderMode) private var renderMode
  @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
  @AppStorage(PreferencesKeys.useLiquidGlass) private var isLiquidGlassEnabled = true

  func body(content: Content) -> some View {
    content
      .background {
        AllInOneTilePlate(
          shape: shape,
          isHovered: isVisible,
          isActive: isActive,
          usesNativeGlass: !reduceTransparency
            && LiquidGlassCapabilities.usesNativeGlass(for: renderMode, userEnabled: isLiquidGlassEnabled)
        )
      }
      .contentShape(shape)
  }
}

extension View {
  /// Hover/active highlight for pre-record toolbar controls. A plain plate instead of a per-control
  /// `.glassEffect`: toggling `Glass.identity` ↔ `.regular` on hover re-composites the label inside
  /// the glass layer, which blinks text and can leave controls (notably AppKit-hosted `Menu`
  /// labels) blank until the next hover. Same fix as the All-in-One HUD tiles.
  func recordingToolbarHoverPlate<S: InsettableShape>(
    shape: S,
    isVisible: Bool,
    isActive: Bool = false
  ) -> some View {
    modifier(RecordingToolbarHoverPlateModifier(shape: shape, isVisible: isVisible, isActive: isActive))
  }
}

// MARK: - Stop Button Style (native monochrome, no red pill)

struct StopButtonStyle: ButtonStyle {
  func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .font(.system(size: 13, weight: .regular))
      .foregroundColor(.primary)
      .padding(.horizontal, 12)
      .padding(.vertical, 6)
      .liquidGlassChrome(
        shape: ToolbarConstants.textButtonShape,
        isVisible: configuration.isPressed,
        isActive: configuration.isPressed
      )
      .animation(LiquidGlassTokens.pressSpring, value: configuration.isPressed)
  }
}

// MARK: - Previews

#Preview("Record Button") {
  HStack {
    Button(L10n.RecordingToolbar.options) {}
      .buttonStyle(OptionsButtonStyle())
    Button(L10n.RecordingToolbar.record) {}
      .buttonStyle(RecordButtonStyle())
  }
  .padding()
  .background(.ultraThinMaterial)
  .clipShape(Radius.rect(ToolbarConstants.toolbarCornerRadius))
}

#Preview("Toolbar Divider") {
  HStack {
    Text(L10n.PreferencesQuickAccess.left)
    RecordingToolbarDivider()
    Text(L10n.PreferencesQuickAccess.right)
  }
  .padding()
}
