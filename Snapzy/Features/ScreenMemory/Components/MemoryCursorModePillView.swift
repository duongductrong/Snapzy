//
//  MemoryCursorModePillView.swift
//  Snapzy
//
//  Curved crescent Image/Text mode pill hugging the LEFT flank of Snapzy's
//  native vector capture crosshair. Driven directly by a 120Hz CADisplayLink
//  spring (`morphProgress` + `morphVelocity`) for interruptible mercury-smooth
//  liquid-metaball transitions aligned with Snapzy's Liquid Glass tokens.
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
    let glyphShiftX: CGFloat = isLeftSide ? 1.5 : -1.5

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
        .shadow(color: blendedAccentColor(t: t).opacity(0.28), radius: 8, x: 0, y: 2)
        .shadow(color: Color.black.opacity(0.36), radius: 5, x: 0, y: 2)

      // 120Hz velocity-driven liquid-metaball orb flowing along the curved arc.
      LiquidMetaballThumbCanvas(
        progress: t,
        velocity: morphVelocity,
        hugsRightCrosshair: isLeftSide,
        reduceMotion: reduceMotion
      )
      .clipShape(crescent)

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
    if isScrollingArmed { return Self.scrollRingColor }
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
  var insetAmount: CGFloat = 0

  func inset(by amount: CGFloat) -> Self {
    var copy = self
    copy.insetAmount += amount
    return copy
  }

  func path(in rect: CGRect) -> Path {
    let r = rect.insetBy(dx: insetAmount, dy: insetAmount)
    let w = max(r.width, 4)
    let h = max(r.height, 8)
    let capRadius = min(w * 0.48, h * 0.25)
    let bow: CGFloat = 3.2

    var path = Path()
    if hugsRightCrosshair {
      // Pill sits on the LEFT of the crosshair: outer left convex, inner right concave.
      let topCenter = CGPoint(x: r.midX + bow * 0.45, y: r.minY + capRadius)
      let bottomCenter = CGPoint(x: r.midX + bow * 0.45, y: r.maxY - capRadius)

      path.move(to: CGPoint(x: topCenter.x - capRadius, y: topCenter.y))
      path.addArc(
        center: topCenter,
        radius: capRadius,
        startAngle: .degrees(180),
        endAngle: .degrees(0),
        clockwise: false
      )
      // Inner right concave curve cradling the crosshair
      path.addQuadCurve(
        to: CGPoint(x: bottomCenter.x + capRadius, y: bottomCenter.y),
        control: CGPoint(x: r.maxX - bow * 1.15, y: r.midY)
      )
      path.addArc(
        center: bottomCenter,
        radius: capRadius,
        startAngle: .degrees(0),
        endAngle: .degrees(180),
        clockwise: false
      )
      // Outer left convex curve
      path.addQuadCurve(
        to: CGPoint(x: topCenter.x - capRadius, y: topCenter.y),
        control: CGPoint(x: r.minX - bow, y: r.midY)
      )
      path.closeSubpath()
    } else {
      // Mirrored fallback near the display's far-left edge.
      let topCenter = CGPoint(x: r.midX - bow * 0.45, y: r.minY + capRadius)
      let bottomCenter = CGPoint(x: r.midX - bow * 0.45, y: r.maxY - capRadius)

      path.move(to: CGPoint(x: topCenter.x - capRadius, y: topCenter.y))
      path.addArc(
        center: topCenter,
        radius: capRadius,
        startAngle: .degrees(180),
        endAngle: .degrees(0),
        clockwise: false
      )
      path.addQuadCurve(
        to: CGPoint(x: bottomCenter.x + capRadius, y: bottomCenter.y),
        control: CGPoint(x: r.maxX + bow, y: r.midY)
      )
      path.addArc(
        center: bottomCenter,
        radius: capRadius,
        startAngle: .degrees(0),
        endAngle: .degrees(180),
        clockwise: false
      )
      path.addQuadCurve(
        to: CGPoint(x: topCenter.x - capRadius, y: topCenter.y),
        control: CGPoint(x: r.minX + bow * 1.15, y: r.midY)
      )
      path.closeSubpath()
    }
    return path
  }
}

/// Velocity-coupled 120Hz liquid-metaball orb rendered in SwiftUI Canvas.
private struct LiquidMetaballThumbCanvas: View {
  let progress: CGFloat
  let velocity: CGFloat
  let hugsRightCrosshair: Bool
  let reduceMotion: Bool

  var body: some View {
    Canvas { context, size in
      let t = min(max(progress, 0), 1)
      let topY: CGFloat = 16.5
      let bottomY: CGFloat = size.height - 16.5
      let arcSign: CGFloat = hugsRightCrosshair ? -1.0 : 1.0
      let baseX = size.width * 0.5 + (hugsRightCrosshair ? 1.0 : -1.0)

      // Smooth perceptual color ramp: electric azure (t=0, Text) <-> amber-orange (t=1, Image).
      let r = 0.08 + (0.99 - 0.08) * t
      let g = 0.56 + (0.52 - 0.56) * t
      let b = 1.00 + (0.09 - 1.00) * t
      let fillColor = Color(red: r, green: g, blue: b)

      func arcPoint(at u: CGFloat) -> CGPoint {
        let clamped = min(max(u, 0), 1)
        let y = topY + (bottomY - topY) * clamped
        let bow = sin(clamped * .pi) * 2.2 * arcSign
        return CGPoint(x: baseX + bow, y: y)
      }

      let activeCenter = arcPoint(at: t)
      let mainRadius: CGFloat = 10.6

      if reduceMotion {
        let circle = Path(ellipseIn: CGRect(
          x: activeCenter.x - mainRadius,
          y: activeCenter.y - mainRadius,
          width: mainRadius * 2,
          height: mainRadius * 2
        ))
        context.fill(circle, with: .color(fillColor))
        return
      }

      // Couple droplet elongation to real spring velocity + midpoint arc factor.
      let speedNorm = min(abs(velocity) / 7.5, 1.0)
      let midStretch = sin(t * .pi)
      let stretch = max(midStretch * 0.85, speedNorm)

      let trailDirection: CGFloat = velocity >= 0 ? -1.0 : 1.0
      let trailDelta = min(0.28, 0.24 * stretch)
      let trailT = min(max(t + trailDirection * trailDelta, 0), 1)
      let trailCenter = arcPoint(at: trailT)
      let trailRadius = mainRadius * (0.44 + 0.36 * stretch)

      var blob = Path()
      blob.addEllipse(in: CGRect(
        x: activeCenter.x - mainRadius,
        y: activeCenter.y - mainRadius,
        width: mainRadius * 2,
        height: mainRadius * 2
      ))

      let separation = hypot(activeCenter.x - trailCenter.x, activeCenter.y - trailCenter.y)
      if separation > 1.2 {
        blob.addEllipse(in: CGRect(
          x: trailCenter.x - trailRadius,
          y: trailCenter.y - trailRadius,
          width: trailRadius * 2,
          height: trailRadius * 2
        ))

        // Smooth tangential metaball liquid waist connecting leading and trailing droplets.
        let upper = activeCenter.y < trailCenter.y ? activeCenter : trailCenter
        let lower = activeCenter.y < trailCenter.y ? trailCenter : activeCenter
        let upperR = activeCenter.y < trailCenter.y ? mainRadius : trailRadius
        let lowerR = activeCenter.y < trailCenter.y ? trailRadius : mainRadius
        let waistY = (upper.y + lower.y) * 0.5
        let waistX = (upper.x + lower.x) * 0.5
        let waistHalf = max(3.6, min(upperR, lowerR) * (0.72 - 0.20 * stretch))

        var bridge = Path()
        bridge.move(to: CGPoint(x: upper.x - upperR * 0.88, y: upper.y))
        bridge.addQuadCurve(
          to: CGPoint(x: lower.x - lowerR * 0.88, y: lower.y),
          control: CGPoint(x: waistX - waistHalf, y: waistY)
        )
        bridge.addLine(to: CGPoint(x: lower.x + lowerR * 0.88, y: lower.y))
        bridge.addQuadCurve(
          to: CGPoint(x: upper.x + upperR * 0.88, y: upper.y),
          control: CGPoint(x: waistX + waistHalf, y: waistY)
        )
        bridge.closeSubpath()
        blob.addPath(bridge)
      }

      context.fill(
        blob,
        with: .linearGradient(
          Gradient(colors: [fillColor.opacity(0.98), fillColor.opacity(0.84)]),
          startPoint: CGPoint(x: activeCenter.x - mainRadius, y: activeCenter.y - mainRadius),
          endPoint: CGPoint(x: activeCenter.x + mainRadius, y: activeCenter.y + mainRadius)
        )
      )

      // Subtle inner top specular glint on the active liquid droplet.
      let glintRect = CGRect(
        x: activeCenter.x - mainRadius * 0.50,
        y: activeCenter.y - mainRadius * 0.72,
        width: mainRadius * 1.00,
        height: mainRadius * 0.52
      )
      context.fill(
        Path(ellipseIn: glintRect),
        with: .color(Color.white.opacity(0.28))
      )
    }
  }
}
