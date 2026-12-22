//
//  MemoryCursorModePillView.swift
//  Snapzy
//
//  Gently bowed vertical Liquid Glass mode pill hugging the crosshair
//  during Screen Memory capture.
//

import SwiftUI

struct MemoryCursorModePillView: View {
  let mode: MemoryCaptureMode
  let morphProgress: CGFloat
  let morphVelocity: CGFloat
  let isScrollingArmed: Bool
  let isLeftSide: Bool

  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  static let pillWidth: CGFloat = 32
  static let pillHeight: CGFloat = 66

  private static let outerHalfWidth: CGFloat = 14
  private static let trackInset: CGFloat = 3
  private static let bowMagnitude: CGFloat = 1.9
  private static let thumbDiameter: CGFloat = (outerHalfWidth - trackInset) * 2 // 22pt
  private static let scrollRingColor = Color(nsColor: .systemMint)

  var body: some View {
    let t = min(max(morphProgress, 0), 1)
    let stretch = reduceMotion ? 0 : min(abs(morphVelocity) / 8.0, 1) * sin(t * .pi)
    let shellShape = CurvedCrescentPillShape(
      hugsRightCrosshair: isLeftSide,
      outerHalfWidth: Self.outerHalfWidth,
      bowMagnitude: Self.bowMagnitude
    )
    let thumbShape = CurvedCrescentPillShape(
      hugsRightCrosshair: isLeftSide,
      outerHalfWidth: Self.outerHalfWidth,
      bowMagnitude: Self.bowMagnitude,
      selection: t,
      stretch: stretch
    ).inset(by: Self.trackInset)

    let span = Self.pillHeight * 0.5 - Self.outerHalfWidth
    let topSlotY = Self.outerHalfWidth
    let bottomSlotY = Self.pillHeight - Self.outerHalfWidth
    let side: CGFloat = isLeftSide ? 1 : -1
    let endOffsetX = CurvedCrescentPillShape.centerOffsetX(
      y: topSlotY,
      midY: Self.pillHeight * 0.5,
      span: span,
      bow: side * Self.bowMagnitude
    )

    ZStack {
      // Concentric curved Liquid Glass thumb lens following the exact same centerline
      thumbShape
        .fill(
          LinearGradient(
            colors: [
              Color.white.opacity(0.28),
              Color.white.opacity(0.15),
            ],
            startPoint: .top,
            endPoint: .bottom
          )
        )
        .overlay(
          thumbShape
            .strokeBorder(
              LinearGradient(
                colors: [
                  Color.white.opacity(0.42),
                  Color.white.opacity(0.10),
                ],
                startPoint: .top,
                endPoint: .bottom
              ),
              lineWidth: LiquidGlassTokens.specularLineWidth
            )
        )
        .shadow(color: .black.opacity(0.24), radius: 2, x: 0, y: 1)

      // Optically balanced SF Symbols aligned to the curved centerline
      VStack(spacing: 0) {
        Image(systemName: "textformat")
          .font(.system(size: 11, weight: .semibold))
          .foregroundStyle(Color.white.opacity(0.42 + 0.58 * Double(1 - t)))
          .scaleEffect(0.94 + 0.06 * (1 - t))
          .frame(width: Self.thumbDiameter, height: Self.thumbDiameter)
          .offset(x: endOffsetX, y: topSlotY - Self.thumbDiameter * 0.5 - Self.trackInset)

        Spacer(minLength: 0)

        Image(systemName: isScrollingArmed ? "arrow.up.arrow.down" : "photo")
          .font(.system(size: 10.5, weight: .medium))
          .foregroundStyle(Color.white.opacity(0.42 + 0.58 * Double(t)))
          .scaleEffect(0.94 + 0.06 * t)
          .frame(width: Self.thumbDiameter, height: Self.thumbDiameter)
          .offset(x: endOffsetX, y: bottomSlotY + Self.thumbDiameter * 0.5 + Self.trackInset - Self.pillHeight)
      }
      .padding(Self.trackInset)
    }
    .frame(width: Self.pillWidth, height: Self.pillHeight)
    .liquidGlassSurface(
      shape: shellShape,
      substrate: LiquidGlassTokens.controlSubstrateHover,
      dim: 0.14,
      tint: 0.04,
      highlight: .custom(top: 0.28, bottom: 0.08),
      glassTint: Color(red: 0.09, green: 0.10, blue: 0.13).opacity(0.78),
      nativeGlassTint: Color.black.opacity(0.36),
      nativeVariant: .clear
    )
    .overlay {
      if isScrollingArmed {
        shellShape
          .strokeBorder(Self.scrollRingColor.opacity(0.88), lineWidth: 1.25)
      }
    }
    .shadow(color: .black.opacity(0.26), radius: 4.5, x: 0, y: 1.5)
    .shadow(color: .black.opacity(0.12), radius: 1.5, x: 0, y: 0.5)
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(mode == .text ? L10n.ScreenMemory.modeText : L10n.ScreenMemory.modeImage)
  }
}

/// Gently bowed vertical capsule with uniform thickness and symmetric concentric caps.
/// When `hugsRightCrosshair == true`, the inner right edge gently curves around the crosshair.
private struct CurvedCrescentPillShape: InsettableShape {
  let hugsRightCrosshair: Bool
  let outerHalfWidth: CGFloat
  let bowMagnitude: CGFloat
  /// When non-nil, renders a concentric curved thumb traveling along the centerline (0 = top, 1 = bottom).
  var selection: CGFloat? = nil
  var stretch: CGFloat = 0
  var insetAmount: CGFloat = 0

  func inset(by amount: CGFloat) -> Self {
    var copy = self
    copy.insetAmount += amount
    return copy
  }

  static func centerOffsetX(y: CGFloat, midY: CGFloat, span: CGFloat, bow: CGFloat) -> CGFloat {
    let u = (y - midY) / span
    return bow * (u * u - 0.5)
  }

  func path(in rect: CGRect) -> Path {
    let halfWidth = outerHalfWidth - insetAmount
    let span = rect.height * 0.5 - outerHalfWidth
    guard halfWidth > 0, span > 0 else { return Path() }

    let side: CGFloat = hugsRightCrosshair ? 1 : -1
    let bow = side * bowMagnitude
    func centerX(_ y: CGFloat) -> CGFloat {
      rect.midX + Self.centerOffsetX(y: y, midY: rect.midY, span: span, bow: bow)
    }

    var y0 = rect.minY + outerHalfWidth
    var y1 = rect.maxY - outerHalfWidth
    var effectiveHalfWidth = halfWidth

    if let t = selection {
      let travel = y1 - y0
      let center = y0 + travel * t
      let stretchHalf = stretch * 4.5
      effectiveHalfWidth = max(halfWidth - stretch * 0.7, 1)
      let minY = y0
      let maxY = y1
      y0 = max(minY, center - stretchHalf)
      y1 = min(maxY, center + stretchHalf)
    }

    let x0 = centerX(y0)
    let x1 = centerX(y1)
    let midY = (y0 + y1) * 0.5
    let controlX = 2 * centerX(midY) - (x0 + x1) * 0.5

    var path = Path()
    /// Follow the quadratic centerline tangent into each semicircular cap to avoid kinks.
    func addCap(x: CGFloat, y: CGFloat, radius: CGFloat, direction: CGFloat) {
      let edge = y - direction * radius
      let handle = radius * 0.55228475
      let slope = 2 * bow * (y - rect.midY) / (span * span)
      let tangentX = x - direction * handle * slope
      let tangentY = y - direction * handle
      path.addCurve(
        to: CGPoint(x: x, y: edge),
        control1: CGPoint(x: tangentX - direction * radius, y: tangentY),
        control2: CGPoint(x: x - direction * handle, y: edge)
      )
      path.addCurve(
        to: CGPoint(x: x + direction * radius, y: y),
        control1: CGPoint(x: x + direction * handle, y: edge),
        control2: CGPoint(x: tangentX + direction * radius, y: tangentY)
      )
    }

    path.move(to: CGPoint(x: x0 - effectiveHalfWidth, y: y0))
    addCap(x: x0, y: y0, radius: effectiveHalfWidth, direction: 1)
    path.addQuadCurve(
      to: CGPoint(x: x1 + effectiveHalfWidth, y: y1),
      control: CGPoint(x: controlX + effectiveHalfWidth, y: midY)
    )
    addCap(x: x1, y: y1, radius: effectiveHalfWidth, direction: -1)
    path.addQuadCurve(
      to: CGPoint(x: x0 - effectiveHalfWidth, y: y0),
      control: CGPoint(x: controlX - effectiveHalfWidth, y: midY)
    )
    path.closeSubpath()
    return path
  }
}
