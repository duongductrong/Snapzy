//
//  MemoryCursorModePillView.swift
//  Snapzy
//
//  Curved OBRY-inspired crescent mode pill next to the capture crosshair.
//  Uses a spring-driven liquid-metaball bridge in Canvas to morph cleanly between
//  Image (amber-orange) and Text (electric azure blue) modes at 120Hz.
//

import SwiftUI

struct MemoryCursorModePillView: View {
  let mode: MemoryCaptureMode
  let isScrollingArmed: Bool

  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @State private var morphProgress: CGFloat = 0

  private static let pillWidth: CGFloat = 28
  private static let pillHeight: CGFloat = 68

  private static let imageColor = Color(red: 0.99, green: 0.52, blue: 0.09)
  private static let textColor = Color(red: 0.08, green: 0.56, blue: 1.00)
  private static let scrollRingColor = Color(red: 0.17, green: 0.80, blue: 0.58)

  var body: some View {
    ZStack {
      // Curved crescent shell hugging the right side of the crosshair.
      CurvedCrescentPillShape()
        .fill(
          LinearGradient(
            colors: [
              Color(red: 0.14, green: 0.15, blue: 0.18).opacity(0.92),
              Color(red: 0.08, green: 0.09, blue: 0.11).opacity(0.96),
            ],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
          )
        )
        .overlay(
          CurvedCrescentPillShape()
            .strokeBorder(
              isScrollingArmed
                ? Self.scrollRingColor.opacity(0.88)
                : Color.white.opacity(0.24),
              lineWidth: isScrollingArmed ? 1.5 : 0.75
            )
        )
        .shadow(color: activeTint.opacity(0.32), radius: 10, x: 0, y: 2)
        .shadow(color: Color.black.opacity(0.38), radius: 6, x: 0, y: 3)

      // 120Hz Liquid-Metaball thumb bridge between top (Text) and bottom (Image) nodes.
      LiquidMetaballThumbView(
        progress: morphProgress,
        reduceMotion: reduceMotion
      )
      .clipShape(CurvedCrescentPillShape())

      // Dual mode glyphs riding along the crescent arc.
      VStack(spacing: 0) {
        Text("T")
          .font(.system(size: 11.5, weight: .bold, design: .rounded))
          .foregroundStyle(
            mode == .text
              ? Color.white
              : Color.white.opacity(0.54)
          )
          .frame(width: 20, height: 26)
          .offset(x: -1.5, y: 2)

        Spacer(minLength: 0)

        Image(systemName: isScrollingArmed ? "arrow.up.arrow.down" : "photo.fill")
          .font(.system(size: 9.5, weight: .semibold))
          .foregroundStyle(
            mode == .image
              ? Color.white
              : Color.white.opacity(0.54)
          )
          .frame(width: 20, height: 26)
          .offset(x: -1.5, y: -2)
      }
      .padding(.vertical, 4)
    }
    .frame(width: Self.pillWidth, height: Self.pillHeight)
    .onAppear {
      morphProgress = mode == .text ? 0 : 1
    }
    .onChange(of: mode) { newMode in
      let target: CGFloat = newMode == .text ? 0 : 1
      if reduceMotion {
        withAnimation(.easeOut(duration: 0.12)) {
          morphProgress = target
        }
      } else {
        withAnimation(.spring(response: 0.24, dampingFraction: 0.72)) {
          morphProgress = target
        }
      }
    }
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(mode == .text ? L10n.ScreenMemory.modeText : L10n.ScreenMemory.modeImage)
  }

  private var activeTint: Color {
    if isScrollingArmed { return Self.scrollRingColor }
    return mode == .text ? Self.textColor : Self.imageColor
  }
}

/// Gently bowed vertical capsule that visually wraps the crosshair's right flank.
private struct CurvedCrescentPillShape: InsettableShape {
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
    // Top cap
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
    // Outer (right) convex curve
    path.addQuadCurve(
      to: CGPoint(x: bottomCenter.x + capRadius, y: bottomCenter.y),
      control: CGPoint(x: r.maxX + bow, y: r.midY)
    )
    // Bottom cap
    path.addArc(
      center: bottomCenter,
      radius: capRadius,
      startAngle: .degrees(0),
      endAngle: .degrees(180),
      clockwise: false
    )
    // Inner (left) concave curve facing the crosshair
    path.addQuadCurve(
      to: CGPoint(x: topCenter.x - capRadius, y: topCenter.y),
      control: CGPoint(x: r.minX + bow * 1.15, y: r.midY)
    )
    path.closeSubpath()
    return path
  }
}

/// Animatable Canvas rendering a liquid-metaball orb that stretches an elastic
/// liquid waist mid-flight between Text (top, blue) and Image (bottom, orange).
private struct LiquidMetaballThumbView: View, Animatable {
  var progress: CGFloat
  let reduceMotion: Bool

  var animatableData: CGFloat {
    get { progress }
    set { progress = newValue }
  }

  var body: some View {
    Canvas { context, size in
      let t = min(max(progress, 0), 1)
      let topY: CGFloat = 16.5
      let bottomY: CGFloat = size.height - 16.5
      let midX = size.width * 0.5 + 0.5

      // Blend hue cleanly from electric blue (t=0) to amber-orange (t=1).
      let r = 0.08 + (0.99 - 0.08) * t
      let g = 0.56 + (0.52 - 0.56) * t
      let b = 1.00 + (0.09 - 1.00) * t
      let fillColor = Color(red: r, green: g, blue: b)

      let activeY = topY + (bottomY - topY) * t
      let bowOffset = sin(t * .pi) * 2.2
      let activeCenter = CGPoint(x: midX + bowOffset - 1.5, y: activeY)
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

      // Mid-transition stretch factor peaks at t = 0.5 (liquid droplet splitting & coalescing).
      let stretch = sin(t * .pi)
      let trailT = t < 0.5 ? max(0, t - 0.22 * stretch) : min(1, t + 0.22 * stretch)
      let trailY = topY + (bottomY - topY) * trailT
      let trailCenter = CGPoint(x: midX + sin(trailT * .pi) * 2.2 - 1.5, y: trailY)
      let trailRadius = mainRadius * (0.42 + 0.34 * stretch)

      var blob = Path()
      blob.addEllipse(in: CGRect(
        x: activeCenter.x - mainRadius,
        y: activeCenter.y - mainRadius,
        width: mainRadius * 2,
        height: mainRadius * 2
      ))

      if stretch > 0.04 {
        blob.addEllipse(in: CGRect(
          x: trailCenter.x - trailRadius,
          y: trailCenter.y - trailRadius,
          width: trailRadius * 2,
          height: trailRadius * 2
        ))

        // Smooth hourglass Bezier liquid bridge between primary and trailing droplet.
        let upper = activeCenter.y < trailCenter.y ? activeCenter : trailCenter
        let lower = activeCenter.y < trailCenter.y ? trailCenter : activeCenter
        let upperR = activeCenter.y < trailCenter.y ? mainRadius : trailRadius
        let lowerR = activeCenter.y < trailCenter.y ? trailRadius : mainRadius
        let waistY = (upper.y + lower.y) * 0.5
        let waistHalf = max(3.2, min(upperR, lowerR) * (0.68 - 0.22 * stretch))

        var bridge = Path()
        bridge.move(to: CGPoint(x: upper.x - upperR * 0.85, y: upper.y))
        bridge.addQuadCurve(
          to: CGPoint(x: lower.x - lowerR * 0.85, y: lower.y),
          control: CGPoint(x: (upper.x + lower.x) * 0.5 - waistHalf, y: waistY)
        )
        bridge.addLine(to: CGPoint(x: lower.x + lowerR * 0.85, y: lower.y))
        bridge.addQuadCurve(
          to: CGPoint(x: upper.x + upperR * 0.85, y: upper.y),
          control: CGPoint(x: (upper.x + lower.x) * 0.5 + waistHalf, y: waistY)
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

      // Subtle inner top specular glint on the liquid orb.
      let glintRect = CGRect(
        x: activeCenter.x - mainRadius * 0.52,
        y: activeCenter.y - mainRadius * 0.72,
        width: mainRadius * 1.04,
        height: mainRadius * 0.55
      )
      context.fill(
        Path(ellipseIn: glintRect),
        with: .color(Color.white.opacity(0.28))
      )
    }
  }
}
