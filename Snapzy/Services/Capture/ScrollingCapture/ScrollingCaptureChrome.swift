//
//  ScrollingCaptureChrome.swift
//  Snapzy
//
//  Shared panel surface and button style for the scrolling capture HUD and preview rail.
//

import SwiftUI

// MARK: - Metrics

enum ScrollingCaptureChromeMetrics {
  /// Transparent margin around each panel's glass. Native Liquid Glass draws its own soft edge
  /// and elevation outside the shape, which would otherwise be cut square at the window bounds.
  /// Kept under the HUD's 16pt gap so the margin never covers the capture region.
  static let windowInset: CGFloat = 16
}

// MARK: - Panel Surface

/// Native Liquid Glass on macOS 26+, matching the All-in-One dock. Older systems, Reduce
/// Transparency and the Liquid Glass opt-out use the recording toolbar's `.hudWindow` material
/// with a light hairline. Neither path adds a drop shadow.
private struct ScrollingCaptureChromeModifier<S: InsettableShape>: ViewModifier {
  let shape: S

  @Environment(\.colorScheme) private var colorScheme
  @Environment(\.liquidGlassRenderMode) private var renderMode
  @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
  @AppStorage(PreferencesKeys.useLiquidGlass) private var isLiquidGlassEnabled = true

  private var usesNativeGlass: Bool {
    !reduceTransparency
      && LiquidGlassCapabilities.usesNativeGlass(for: renderMode, userEnabled: isLiquidGlassEnabled)
  }

  @ViewBuilder
  func body(content: Content) -> some View {
    if #available(macOS 26.0, *), usesNativeGlass {
      content
        .glassEffect(.regular, in: shape)
        // Same depth as the All-in-One pods: darkens what the glass samples, so labels stay
        // legible over busy pages. `Glass.tint` barely affects neutral colors.
        .background { shape.fill(Color.black.opacity(colorScheme == .dark ? 0.45 : 0.12)) }
    } else {
      content
        .background {
          LiquidGlassVibrancyBackdrop(material: .hudWindow, blending: .behindWindow)
            .clipShape(shape)
        }
        .overlay {
          shape
            .strokeBorder(
              Color.white.opacity(colorScheme == .dark ? 0.16 : 0.50),
              lineWidth: LiquidGlassTokens.specularLineWidth
            )
            .allowsHitTesting(false)
        }
    }
  }
}

extension View {
  /// Glass panel surface plus the transparent window margin around it.
  func scrollingCaptureChrome<S: InsettableShape>(shape: S) -> some View {
    modifier(ScrollingCaptureChromeModifier(shape: shape))
      .padding(ScrollingCaptureChromeMetrics.windowInset)
  }
}

// MARK: - HUD Button

/// Capsule button concentric with the HUD's glass capsule. The primary action uses a flat accent
/// fill and the others a vibrant hover plate, so glass is never stacked on glass.
struct ScrollingCaptureHUDButtonStyle: ButtonStyle {
  var isPrimary: Bool = false
  var isActive: Bool = false

  func makeBody(configuration: Configuration) -> some View {
    ScrollingCaptureHUDButtonLabel(
      configuration: configuration,
      isPrimary: isPrimary,
      isActive: isActive
    )
  }
}

private struct ScrollingCaptureHUDButtonLabel: View {
  let configuration: ButtonStyleConfiguration
  let isPrimary: Bool
  let isActive: Bool

  @Environment(\.isEnabled) private var isEnabled
  @State private var isHovered = false

  private var showsHover: Bool { isHovered && isEnabled }

  var body: some View {
    configuration.label
      .font(.system(size: 13, weight: isPrimary ? .semibold : .medium))
      .foregroundStyle(isPrimary ? LiquidGlassTokens.inkOnAccent : Color.primary)
      .padding(.horizontal, 14)
      .frame(height: ToolbarConstants.iconButtonSize)
      .background {
        if isPrimary {
          ToolbarConstants.textButtonShape
            .fill(Color.accentColor)
            .brightness(showsHover ? 0.06 : 0)
        }
      }
      .recordingToolbarHoverPlate(
        shape: ToolbarConstants.textButtonShape,
        isVisible: showsHover && !isPrimary,
        isActive: isActive
      )
      .opacity(isEnabled ? (configuration.isPressed ? 0.6 : 1) : 0.4)
      .onHover { isHovered = $0 }
      .animation(LiquidGlassTokens.hoverSpring, value: showsHover)
      .animation(ToolbarConstants.pressAnimation, value: configuration.isPressed)
  }
}
