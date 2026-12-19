//
//  QuickAccessEdgeBladeShape.swift
//  Snapzy
//
//  Hardware-anchored bezel silhouette for the Quick Access Edge Blade drawer
//  and docked trigger tab. Uses C1 tangent-continuous concave quadratic Bezier
//  "ears" at the top and bottom bezel junctions (90-degree rotation of MacBook
//  Dynamic Island notch geometry) so the glass surface visually grows directly
//  out of the physical left or right screen edge.
//

import SwiftUI

struct QuickAccessEdgeBladeShape: InsettableShape {
  var isLeftSide: Bool
  var earRadius: CGFloat = QuickAccessEdgePeekLayout.sidebarEarRadius
  var innerCornerRadius: CGFloat = QuickAccessEdgePeekLayout.sidebarInnerCornerRadius
  var insetAmount: CGFloat = 0

  nonisolated var animatableData: AnimatablePair<CGFloat, CGFloat> {
    get { AnimatablePair(earRadius, innerCornerRadius) }
    set {
      earRadius = newValue.first
      innerCornerRadius = newValue.second
    }
  }

  func inset(by amount: CGFloat) -> QuickAccessEdgeBladeShape {
    var copy = self
    copy.insetAmount += amount
    return copy
  }

  func path(in rawRect: CGRect) -> Path {
    // Keep the bezel side flush (0 inset) so no gap ever opens against the display edge.
    let rect = CGRect(
      x: isLeftSide ? rawRect.minX : rawRect.minX + insetAmount,
      y: rawRect.minY + insetAmount,
      width: max(1, rawRect.width - insetAmount),
      height: max(1, rawRect.height - insetAmount * 2)
    )

    let e = min(max(0, earRadius), rect.height * 0.25, rect.width * 0.35)
    let r = min(max(0, innerCornerRadius - insetAmount), (rect.height - e * 2) * 0.5, rect.width - e)

    var path = Path()

    if isLeftSide {
      // Flush along rect.minX (left screen bezel)
      path.move(to: CGPoint(x: rect.minX, y: rect.minY))

      // Top-left concave bezel ear (vertical bezel tangent -> horizontal top tangent)
      if e > 0 {
        path.addQuadCurve(
          to: CGPoint(x: rect.minX + e, y: rect.minY + e),
          control: CGPoint(x: rect.minX, y: rect.minY + e)
        )
      }

      // Top horizontal edge -> top-right convex inner corner
      path.addLine(to: CGPoint(x: rect.maxX - r, y: rect.minY + e))
      if r > 0 {
        path.addQuadCurve(
          to: CGPoint(x: rect.maxX, y: rect.minY + e + r),
          control: CGPoint(x: rect.maxX, y: rect.minY + e)
        )
      }

      // Right inner spine -> bottom-right convex inner corner
      path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY - e - r))
      if r > 0 {
        path.addQuadCurve(
          to: CGPoint(x: rect.maxX - r, y: rect.maxY - e),
          control: CGPoint(x: rect.maxX, y: rect.maxY - e)
        )
      }

      // Bottom horizontal edge -> bottom-left concave bezel ear
      path.addLine(to: CGPoint(x: rect.minX + e, y: rect.maxY - e))
      if e > 0 {
        path.addQuadCurve(
          to: CGPoint(x: rect.minX, y: rect.maxY),
          control: CGPoint(x: rect.minX, y: rect.maxY - e)
        )
      }

      path.addLine(to: CGPoint(x: rect.minX, y: rect.minY))
      path.closeSubpath()
    } else {
      // Flush along rect.maxX (right screen bezel)
      path.move(to: CGPoint(x: rect.maxX, y: rect.minY))

      // Top-right concave bezel ear (vertical bezel tangent -> horizontal top tangent)
      if e > 0 {
        path.addQuadCurve(
          to: CGPoint(x: rect.maxX - e, y: rect.minY + e),
          control: CGPoint(x: rect.maxX, y: rect.minY + e)
        )
      }

      // Top horizontal edge -> top-left convex inner corner
      path.addLine(to: CGPoint(x: rect.minX + r, y: rect.minY + e))
      if r > 0 {
        path.addQuadCurve(
          to: CGPoint(x: rect.minX, y: rect.minY + e + r),
          control: CGPoint(x: rect.minX, y: rect.minY + e)
        )
      }

      // Left inner spine -> bottom-left convex inner corner
      path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY - e - r))
      if r > 0 {
        path.addQuadCurve(
          to: CGPoint(x: rect.minX + r, y: rect.maxY - e),
          control: CGPoint(x: rect.minX, y: rect.maxY - e)
        )
      }

      // Bottom horizontal edge -> bottom-right concave bezel ear
      path.addLine(to: CGPoint(x: rect.maxX - e, y: rect.maxY - e))
      if e > 0 {
        path.addQuadCurve(
          to: CGPoint(x: rect.maxX, y: rect.maxY),
          control: CGPoint(x: rect.maxX, y: rect.maxY - e)
        )
      }

      path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
      path.closeSubpath()
    }

    return path
  }
}

/// Open stroke path tracing only the concave bezel ears and inner spine while
/// omitting the bezel seam line itself, so the blade looks physically fused to
/// the screen frame without an artificial vertical border along the bezel.
struct QuickAccessEdgeBladeRimShape: Shape {
  var isLeftSide: Bool
  var earRadius: CGFloat = QuickAccessEdgePeekLayout.sidebarEarRadius
  var innerCornerRadius: CGFloat = QuickAccessEdgePeekLayout.sidebarInnerCornerRadius

  nonisolated var animatableData: AnimatablePair<CGFloat, CGFloat> {
    get { AnimatablePair(earRadius, innerCornerRadius) }
    set {
      earRadius = newValue.first
      innerCornerRadius = newValue.second
    }
  }

  func path(in rect: CGRect) -> Path {
    let e = min(max(0, earRadius), rect.height * 0.25, rect.width * 0.35)
    let r = min(max(0, innerCornerRadius), (rect.height - e * 2) * 0.5, rect.width - e)
    let inset: CGFloat = 0.5
    var path = Path()

    if isLeftSide {
      let maxX = rect.maxX - inset
      path.move(to: CGPoint(x: rect.minX, y: rect.minY))
      if e > 0 {
        path.addQuadCurve(
          to: CGPoint(x: rect.minX + e, y: rect.minY + e + inset),
          control: CGPoint(x: rect.minX, y: rect.minY + e + inset)
        )
      }
      path.addLine(to: CGPoint(x: maxX - r, y: rect.minY + e + inset))
      if r > 0 {
        path.addQuadCurve(
          to: CGPoint(x: maxX, y: rect.minY + e + r),
          control: CGPoint(x: maxX, y: rect.minY + e + inset)
        )
      }
      path.addLine(to: CGPoint(x: maxX, y: rect.maxY - e - r))
      if r > 0 {
        path.addQuadCurve(
          to: CGPoint(x: maxX - r, y: rect.maxY - e - inset),
          control: CGPoint(x: maxX, y: rect.maxY - e - inset)
        )
      }
      path.addLine(to: CGPoint(x: rect.minX + e, y: rect.maxY - e - inset))
      if e > 0 {
        path.addQuadCurve(
          to: CGPoint(x: rect.minX, y: rect.maxY),
          control: CGPoint(x: rect.minX, y: rect.maxY - e - inset)
        )
      }
    } else {
      let minX = rect.minX + inset
      path.move(to: CGPoint(x: rect.maxX, y: rect.minY))
      if e > 0 {
        path.addQuadCurve(
          to: CGPoint(x: rect.maxX - e, y: rect.minY + e + inset),
          control: CGPoint(x: rect.maxX, y: rect.minY + e + inset)
        )
      }
      path.addLine(to: CGPoint(x: minX + r, y: rect.minY + e + inset))
      if r > 0 {
        path.addQuadCurve(
          to: CGPoint(x: minX, y: rect.minY + e + r),
          control: CGPoint(x: minX, y: rect.minY + e + inset)
        )
      }
      path.addLine(to: CGPoint(x: minX, y: rect.maxY - e - r))
      if r > 0 {
        path.addQuadCurve(
          to: CGPoint(x: minX + r, y: rect.maxY - e - inset),
          control: CGPoint(x: minX, y: rect.maxY - e - inset)
        )
      }
      path.addLine(to: CGPoint(x: rect.maxX - e, y: rect.maxY - e - inset))
      if e > 0 {
        path.addQuadCurve(
          to: CGPoint(x: rect.maxX, y: rect.maxY),
          control: CGPoint(x: rect.maxX, y: rect.maxY - e - inset)
        )
      }
    }

    return path
  }
}

// MARK: - Neutral Smoked Bezel Glass Surface

/// Smoked behind-window glass tailored for non-convex bezel-molded shapes.
/// Uses `NSVisualEffectView(.hudWindow)` with an opaque-enough neutral obsidian
/// (dark) or frosted alabaster (light) scrim clipped strictly to `QuickAccessEdgeBladeShape`.
/// Avoids macOS 26 `.glassEffect(..., in:)` on non-convex ear geometry, which
/// otherwise leaks a rectangular backdrop outside the concave ears and refracts
/// bright desktop wallpapers at full saturation.
struct QuickAccessEdgeBladeGlassSurface: View {
  let isLeftSide: Bool
  var earRadius: CGFloat = QuickAccessEdgePeekLayout.sidebarEarRadius
  var innerCornerRadius: CGFloat = QuickAccessEdgePeekLayout.sidebarInnerCornerRadius

  @Environment(\.colorScheme) private var colorScheme

  private var bladeShape: QuickAccessEdgeBladeShape {
    QuickAccessEdgeBladeShape(
      isLeftSide: isLeftSide,
      earRadius: earRadius,
      innerCornerRadius: innerCornerRadius
    )
  }

  private var rimShape: QuickAccessEdgeBladeRimShape {
    QuickAccessEdgeBladeRimShape(
      isLeftSide: isLeftSide,
      earRadius: earRadius,
      innerCornerRadius: innerCornerRadius
    )
  }

  var body: some View {
    let isDark = colorScheme == .dark

    ZStack {
      LiquidGlassVibrancyBackdrop(
        material: isDark ? .hudWindow : .menu,
        blending: .behindWindow
      )

      LinearGradient(
        colors: isDark
          ? [
            Color(red: 0.08, green: 0.085, blue: 0.10).opacity(0.74),
            Color(red: 0.065, green: 0.07, blue: 0.085).opacity(0.68),
            Color(red: 0.06, green: 0.065, blue: 0.08).opacity(0.76),
          ]
          : [
            Color(white: 0.97).opacity(0.82),
            Color(white: 0.95).opacity(0.78),
            Color(white: 0.94).opacity(0.84),
          ],
        startPoint: .top,
        endPoint: .bottom
      )

      LinearGradient(
        colors: [
          Color.white.opacity(isDark ? 0.055 : 0.32),
          Color.clear,
        ],
        startPoint: isLeftSide ? .topTrailing : .topLeading,
        endPoint: isLeftSide ? .bottomLeading : .bottomTrailing
      )
    }
    .clipShape(bladeShape)
    .overlay(
      rimShape.stroke(
        LinearGradient(
          colors: isDark
            ? [
              Color.white.opacity(0.24),
              Color.white.opacity(0.09),
              Color.white.opacity(0.18),
            ]
            : [
              Color.black.opacity(0.14),
              Color.black.opacity(0.07),
              Color.black.opacity(0.12),
            ],
          startPoint: isLeftSide ? .trailing : .leading,
          endPoint: isLeftSide ? .leading : .trailing
        ),
        lineWidth: 1
      )
    )
  }
}

extension View {
  @ViewBuilder
  func edgeBladeFocusRingDisabled() -> some View {
    if #available(macOS 14.0, *) {
      focusEffectDisabled()
    } else {
      self
    }
  }
}

// MARK: - 120Hz Dynamic Island Bezel Morph Geometry

/// Pure geometry mapping AppKit screen rects into top-down SwiftUI canvas space
/// and interpolating the bezel-anchored Dynamic Island morph (`progress` 0 -> 1,
/// with subtle elastic breathing > 1 while keeping the 0pt bezel seam locked).
enum QuickAccessNotchMorphGeometry {
  static func canvasRect(
    forScreenRect screenRect: CGRect,
    inCanvasScreenFrame canvasFrame: CGRect,
    isLeftSide: Bool
  ) -> CGRect {
    let width = max(1, screenRect.width)
    let height = max(1, screenRect.height)
    let topY = canvasFrame.maxY - screenRect.maxY
    let minX = isLeftSide ? 0 : (canvasFrame.width - width)
    return CGRect(x: minX, y: topY, width: width, height: height)
  }

  static func interpolatedShellRect(
    from start: CGRect,
    to end: CGRect,
    progress: CGFloat,
    canvasSize: CGSize,
    isLeftSide: Bool
  ) -> CGRect {
    let p = progress.isFinite ? progress : 0
    // Allow organic micro-elasticity past 1.0, damped tightly so it never clips the shadow gutter.
    let effectiveP: CGFloat = if p > 1 {
      1 + 0.045 * CGFloat(tanh(Double((p - 1) * 4)))
    } else if p < 0 {
      0.12 * CGFloat(tanh(Double(p * 3)))
    } else {
      p
    }

    let rawWidth = start.width + (end.width - start.width) * effectiveP
    let maxWidth = max(end.width, canvasSize.width - 4)
    let width = min(maxWidth, max(18, rawWidth))

    // Vertical expansion leads slightly faster on open and lags slightly on close,
    // creating the signature liquid "unrolling along the bezel" Dynamic Island feel.
    let clamped = min(1, max(0, p))
    let verticalCurve = 1 - pow(1 - clamped, 1.28)
    let verticalP = p > 1 ? effectiveP : verticalCurve

    let rawMinY = start.minY + (end.minY - start.minY) * verticalP
    let rawMaxY = start.maxY + (end.maxY - start.maxY) * verticalP
    let minY = max(2, rawMinY)
    let maxY = min(max(minY + 28, canvasSize.height - 2), max(minY + 28, rawMaxY))
    let height = max(28, maxY - minY)

    let minX = isLeftSide ? 0 : (canvasSize.width - width)
    return CGRect(x: minX, y: minY, width: width, height: height)
  }

  static func interpolatedEarRadius(progress: CGFloat) -> CGFloat {
    let t = min(1, max(0, progress))
    return 6 + (QuickAccessEdgePeekLayout.sidebarEarRadius - 6) * t
  }

  static func interpolatedInnerCornerRadius(progress: CGFloat) -> CGFloat {
    let t = min(1, max(0, progress))
    return 10 + (QuickAccessEdgePeekLayout.sidebarInnerCornerRadius - 10) * t
  }
}
