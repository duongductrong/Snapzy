//
//  AllInOneUnifiedTileContent.swift
//  Snapzy
//
//  Display-style aware tile label shared by All-in-One pods and the recording toolbar
//

import SwiftUI

// MARK: - Unified Tile Chrome (Shared by Scope, Actions, and Ratio)

/// Single visual template guaranteeing consistent icon baseline, typography, spacing, and native
/// vibrant hover/active highlight across every button on the dock — without nesting `.glassEffect()`
/// inside the pod's own Liquid Glass surface.
struct AllInOneUnifiedTileContent: View {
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
  /// `false` when the host draws the highlight itself (split-button segments).
  var drawsPlate: Bool = true
  /// Icon & Keycap only: show the label as text in the keycap row.
  var showsLabelInKeycapRow: Bool = false

  @Environment(\.liquidGlassRenderMode) private var renderMode
  @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
  @AppStorage(PreferencesKeys.useLiquidGlass) private var isLiquidGlassEnabled = true

  private var usesNativeGlass: Bool {
    !reduceTransparency
      && LiquidGlassCapabilities.usesNativeGlass(for: renderMode, userEnabled: isLiquidGlassEnabled)
  }

  private var showsPlate: Bool {
    drawsPlate && !isDisabled && (isHovered || isActive)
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
          isHovered: drawsPlate && isHovered && !isDisabled,
          isActive: drawsPlate && isActive && !isDisabled,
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
          isHovered: drawsPlate && isHovered && !isDisabled,
          isActive: drawsPlate && isActive && !isDisabled,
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
          isHovered: drawsPlate && isHovered && !isDisabled,
          isActive: drawsPlate && isActive && !isDisabled,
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

        if showsDropdownArrow || showsLabelInKeycapRow {
          HStack(spacing: 2.5) {
            Text(compactBadge ?? label)
              .font(.system(size: 9.5, weight: .medium))
              .foregroundStyle(labelStyle)
              .lineLimit(1)
            if showsDropdownArrow {
              dropdownChevron(size: AllInOneTileMetrics.dropdownChevronSize)
            }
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
          isHovered: drawsPlate && isHovered && !isDisabled,
          isActive: drawsPlate && isActive && !isDisabled,
          usesNativeGlass: usesNativeGlass
        )
      }
      .contentShape(shape)
      .animation(.easeOut(duration: 0.12), value: showsPlate)
    }
  }
}
