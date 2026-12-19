//
//  MemoryCursorModePillView.swift
//  Snapzy
//
//  The mode selection follows the same bowed track as the capture pill.
//

import SwiftUI

struct MemoryCursorModePillView: View {
  let mode: MemoryCaptureMode
  let morphProgress: CGFloat
  let morphVelocity: CGFloat
  let isScrollingArmed: Bool
  let isLeftSide: Bool

  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  static let pillWidth: CGFloat = 28
  static let pillHeight: CGFloat = 68

  private static let textRGB: (r: Double, g: Double, b: Double) = (0.08, 0.56, 1.00)
  private static let imageRGB: (r: Double, g: Double, b: Double) = (0.99, 0.52, 0.09)
  private static let scrollRingColor = Color(red: 0.17, green: 0.80, blue: 0.58)

  var body: some View {
    let t = min(max(morphProgress, 0), 1)
    let crescent = CurvedCrescentPillShape(hugsRightCrosshair: isLeftSide)
    let glyphShiftX: CGFloat = isLeftSide ? 0.5 : -0.5
    let accent = blendedAccentColor(t: t)
    let stretch = reduceMotion ? 0 : min(abs(morphVelocity) / 7.5, 1) * sin(t * .pi)

    ZStack {
      // Frosted dark Liquid Glass crescent shell matching Snapzy's capture chrome.
      crescent
        .fill(
          LinearGradient(
            colors: [
              Color(red: 0.13, green: 0.14, blue: 0.17).opacity(0.86),
              Color(red: 0.07, green: 0.08, blue: 0.10).opacity(0.92),
            ],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
          )
        )
        .overlay(
          crescent
            .strokeBorder(
              isScrollingArmed
                ? LinearGradient(
                  colors: [Self.scrollRingColor.opacity(0.92), Self.scrollRingColor.opacity(0.55)],
                  startPoint: .topLeading,
                  endPoint: .bottomTrailing
                )
                : LinearGradient(
                  colors: [LiquidGlassTokens.specularTopColor, LiquidGlassTokens.specularBottomColor],
                  startPoint: .topLeading,
                  endPoint: .bottomTrailing
                ),
              lineWidth: isScrollingArmed ? 1.35 : LiquidGlassTokens.specularLineWidth + 0.35
            )
        )
        .shadow(color: (isScrollingArmed ? Self.scrollRingColor : accent).opacity(0.28), radius: 8, x: 0, y: 2)
        .shadow(color: Color.black.opacity(0.36), radius: 5, x: 0, y: 2)

      CurvedCrescentPillShape(hugsRightCrosshair: isLeftSide, selection: t, stretch: stretch)
        .inset(by: 2.5)
        .fill(LinearGradient(
          colors: [accent, accent.opacity(0.88)],
          startPoint: .topLeading, endPoint: .bottomTrailing
        ))

      // Continuously interpolated glyphs (zero binary jump on mode switch).
      VStack(spacing: 0) {
        Text("T")
          .font(.system(size: 11.5, weight: .bold, design: .rounded))
          .foregroundStyle(Color.white.opacity(0.46 + 0.54 * Double(1 - t)))
          .scaleEffect(0.90 + 0.12 * (1 - t))
          .frame(width: 20, height: 26)
          .offset(x: glyphShiftX, y: 2)

        Spacer(minLength: 0)

        Image(systemName: isScrollingArmed ? "arrow.up.arrow.down" : "photo.fill")
          .font(.system(size: 9.5, weight: .semibold))
          .foregroundStyle(Color.white.opacity(0.46 + 0.54 * Double(t)))
          .scaleEffect(0.90 + 0.12 * t)
          .frame(width: 20, height: 26)
          .offset(x: glyphShiftX, y: -2)
      }
      .padding(.vertical, 4)
    }
    .frame(width: Self.pillWidth, height: Self.pillHeight)
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(mode == .text ? L10n.ScreenMemory.modeText : L10n.ScreenMemory.modeImage)
  }

  private func blendedAccentColor(t: CGFloat) -> Color {
    let r = Self.textRGB.r + (Self.imageRGB.r - Self.textRGB.r) * Double(t)
    let g = Self.textRGB.g + (Self.imageRGB.g - Self.textRGB.g) * Double(t)
    let b = Self.textRGB.b + (Self.imageRGB.b - Self.textRGB.b) * Double(t)
    return Color(red: r, green: g, blue: b)
  }
}

/// Gently bowed vertical capsule. When `hugsRightCrosshair == true` (default left placement),
/// the inner right edge is concave to cradle the crosshair and the outer left edge bows outward.
private struct CurvedCrescentPillShape: InsettableShape {
  let hugsRightCrosshair: Bool
  // nil draws the complete shell. The selection travels from Text (0) to Image (1).
  var selection: CGFloat?
  var stretch: CGFloat = 0
  var insetAmount: CGFloat = 0

  func inset(by amount: CGFloat) -> Self {
    var copy = self
    copy.insetAmount += amount
    return copy
  }

  func path(in rect: CGRect) -> Path {
    let cap = min(rect.width * 0.48, rect.height * 0.25)
    let halfWidth = cap - insetAmount
    let span = rect.height / 2 - cap
    guard halfWidth > 0, span > 0 else { return Path() }

    // Both outlines sample one quadratic centerline so their gap stays even
    // on either side of the crosshair, including during a direction change.
    let side: CGFloat = hugsRightCrosshair ? 1 : -1
    let bow = side * 2.46
    func centerX(_ y: CGFloat) -> CGFloat {
      let u = (y - rect.midY) / span
      return rect.midX - side * 1.02 + bow * u * u
    }

    var top = rect.minY + insetAmount
    var bottom = rect.maxY - insetAmount
    var upperRadius = halfWidth
    var lowerRadius = halfWidth
    if let t = selection {
      let travel = rect.height / 2 - insetAmount + 1
      top += travel * t - Spacing.xs * stretch
      bottom -= travel * (1 - t) - Spacing.xs * stretch
      // Round the outside end to match the shell. The end facing the other
      // option has softer, flatter corners so it reads as a selected segment.
      let difference = max(0, halfWidth - Radius.controlXS)
      upperRadius -= difference * t
      lowerRadius -= difference * (1 - t)
    }

    let y0 = top + upperRadius
    let y1 = bottom - lowerRadius
    let x0 = centerX(y0)
    let x1 = centerX(y1)
    let midY = (y0 + y1) / 2
    let controlX = 2 * centerX(midY) - (x0 + x1) / 2

    var path = Path()
    /// Follow the side tangent into each cap to avoid a kink where the curve ends.
    func addCap(x: CGFloat, y: CGFloat, radius: CGFloat, direction: CGFloat) {
      let edge = y - direction * radius
      let handle = radius * 0.55228475
      let slope = 2 * bow * (y - rect.midY) / (span * span)
      let tangentX = x - direction * handle * slope
      let tangentY = y - direction * handle
      let flat = halfWidth - radius
      path.addCurve(
        to: CGPoint(x: x - direction * flat, y: edge),
        control1: CGPoint(x: tangentX - direction * halfWidth, y: tangentY),
        control2: CGPoint(x: x - direction * (flat + handle), y: edge)
      )
      path.addLine(to: CGPoint(x: x + direction * flat, y: edge))
      path.addCurve(
        to: CGPoint(x: x + direction * halfWidth, y: y),
        control1: CGPoint(x: x + direction * (flat + handle), y: edge),
        control2: CGPoint(x: tangentX + direction * halfWidth, y: tangentY)
      )
    }
    path.move(to: CGPoint(x: x0 - halfWidth, y: y0))
    addCap(x: x0, y: y0, radius: upperRadius, direction: 1)
    path.addQuadCurve(
      to: CGPoint(x: x1 + halfWidth, y: y1),
      control: CGPoint(x: controlX + halfWidth, y: midY)
    )
    addCap(x: x1, y: y1, radius: lowerRadius, direction: -1)
    path.addQuadCurve(
      to: CGPoint(x: x0 - halfWidth, y: y0),
      control: CGPoint(x: controlX - halfWidth, y: midY)
    )
    path.closeSubpath()
    return path
  }
}
