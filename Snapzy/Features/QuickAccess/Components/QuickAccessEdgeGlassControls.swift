//
//  QuickAccessEdgeGlassControls.swift
//  Snapzy
//
//  Liquid Glass action controls for the Edge Peek drawer. Related actions share one
//  glass pod and light up with a plain veil on hover: glass is never nested in glass
//  (docs/LIQUID_GLASS.md), and a pod costs one sampling pass instead of one per button.
//

import SwiftUI

/// What a control sits on.
enum QuickAccessEdgeGlassBackdrop {
  /// The drawer's own surface. Ink follows the app appearance.
  case drawer
  /// A capture, which can be any color. The glass is pinned dark and the ink white.
  case capture

  var ink: Color {
    self == .drawer ? LiquidGlassTokens.inkBody : LiquidGlassTokens.inkOverlay
  }

  var hoverInk: Color {
    self == .drawer ? LiquidGlassTokens.inkPrimary : LiquidGlassTokens.inkOverlay
  }

  var veil: Color {
    self == .drawer ? LiquidGlassTokens.veilFill : .white
  }

  var emphasis: LiquidGlassChromeEmphasis {
    self == .drawer ? .standard : .overlay
  }
}

extension View {
  /// Wraps a row of `QuickAccessEdgePodButton`s in one glass capsule.
  func quickAccessEdgePod(on backdrop: QuickAccessEdgeGlassBackdrop) -> some View {
    padding(2)
      .liquidGlassSurface(
        shape: Capsule(style: .continuous),
        substrate: backdrop.emphasis.restingSubstrate,
        tint: backdrop.emphasis.restingTint,
        highlight: .none,
        withRimLighting: true,
        nativeGlassTint: backdrop.emphasis.glassTint(isActive: false)
      )
  }

  /// Hover reveal for glass over a capture. Scale only: fading a glass surface cuts it
  /// off from what it samples and it flashes opaque (docs/LIQUID_GLASS.md, Rule 2).
  func quickAccessEdgeGlassReveal(anchor: UnitPoint) -> some View {
    transition(.scale(scale: 0.86, anchor: anchor))
  }
}

/// One icon action inside a pod.
struct QuickAccessEdgePodButton: View {
  let symbol: String
  let helpText: String
  var backdrop: QuickAccessEdgeGlassBackdrop = .drawer
  let action: () -> Void

  var body: some View {
    Button(action: action) {
      QuickAccessEdgePodIcon(symbol: symbol, backdrop: backdrop)
    }
    .buttonStyle(QuickAccessEdgePressStyle())
    .help(helpText)
    .accessibilityLabel(helpText)
  }
}

/// Pod icon with its hover veil; also labels the drawer's overflow menu.
struct QuickAccessEdgePodIcon: View {
  let symbol: String
  var backdrop: QuickAccessEdgeGlassBackdrop = .drawer

  @State private var isHovered = false

  var body: some View {
    Image(systemName: symbol)
      .font(.system(size: 11, weight: .semibold))
      .foregroundStyle(isHovered ? backdrop.hoverInk : backdrop.ink)
      .frame(width: 26, height: 24)
      .background(Capsule(style: .continuous).fill(backdrop.veil.opacity(isHovered ? 0.16 : 0)))
      .contentShape(Capsule(style: .continuous))
      .onHover { hovering in
        withAnimation(LiquidGlassTokens.hoverSpring) { isHovered = hovering }
      }
  }
}

/// A lone round action floating over a capture (close, mute, play).
struct QuickAccessEdgeGlassCircleButton: View {
  let symbol: String
  let helpText: String
  var size: CGFloat = 24
  let action: () -> Void

  var body: some View {
    Button(action: action) {
      Image(systemName: symbol)
        .font(.system(size: size * 0.4, weight: .bold))
        .foregroundStyle(LiquidGlassTokens.inkOverlay)
        .frame(width: size, height: size)
        .liquidGlassControl(isActive: false, in: Circle(), emphasis: .overlay, showsRestingSurface: true)
    }
    .buttonStyle(QuickAccessEdgePressStyle())
    .help(helpText)
    .accessibilityLabel(helpText)
  }
}

struct QuickAccessEdgePressStyle: ButtonStyle {
  func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .scaleEffect(configuration.isPressed ? 0.92 : 1)
      .animation(LiquidGlassTokens.pressSpring, value: configuration.isPressed)
  }
}
