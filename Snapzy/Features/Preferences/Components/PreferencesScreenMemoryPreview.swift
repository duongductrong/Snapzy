//
//  PreferencesScreenMemoryPreview.swift
//  Snapzy
//
//  Compact preview for the minimal Memory Card settings tab: floating OCR text
//  card (palette + opacity) and capture mode pill side/default mode.
//

import SwiftUI

enum ScreenMemoryPreviewScene: String, CaseIterable, Identifiable {
  case floatingCard
  case captureOverlay

  var id: String {
    rawValue
  }

  var title: String {
    switch self {
    case .floatingCard:
      L10n.ScreenMemory.settingsPreviewCards
    case .captureOverlay:
      L10n.ScreenMemory.settingsPreviewCapture
    }
  }
}

struct ScreenMemorySettingsPreview: View {
  let scene: ScreenMemoryPreviewScene
  let defaultCaptureMode: ScreenMemoryDefaultCaptureMode
  let modePillSide: ScreenMemoryModePillSide
  let defaultPalette: MemoryCardPalette
  let defaultOpacity: Double

  var body: some View {
    ZStack {
      LinearGradient(
        colors: [
          Color(red: 0.10, green: 0.12, blue: 0.18),
          Color(red: 0.14, green: 0.22, blue: 0.30),
        ],
        startPoint: .topLeading,
        endPoint: .bottomTrailing
      )

      switch scene {
      case .floatingCard:
        floatingCardPreview
      case .captureOverlay:
        captureOverlayPreview
      }
    }
    .frame(height: 156)
    .clipShape(Radius.rect(Radius.card))
    .overlay(
      Radius.rect(Radius.card)
        .strokeBorder(Color.white.opacity(0.10), lineWidth: 0.75)
    )
  }

  private var floatingCardPreview: some View {
    let shape = Radius.rect(Radius.card)
    let isSolid = defaultPalette.isSolidSurface
    let ink = isSolid ? Color.black.opacity(0.86) : Color.white.opacity(0.92)
    let muted = isSolid ? Color.black.opacity(0.42) : Color.white.opacity(0.46)

    return VStack(alignment: .leading, spacing: 8) {
      HStack(spacing: 6) {
        Circle().fill(muted.opacity(0.45)).frame(width: 10, height: 10)
        Circle().fill(defaultPalette.swatchColor).frame(width: 10, height: 10)
        Spacer()
        Capsule().fill(muted.opacity(0.40)).frame(width: 22, height: 3)
        Spacer()
        Image(systemName: "translate")
          .font(.system(size: 9, weight: .semibold))
          .foregroundStyle(muted)
        Image(systemName: "doc.on.doc")
          .font(.system(size: 9, weight: .semibold))
          .foregroundStyle(muted)
      }

      VStack(alignment: .leading, spacing: 4) {
        Text(L10n.ScreenMemory.modeText)
          .font(.system(size: 11.5, weight: .semibold))
          .foregroundStyle(ink)
        Text("Editable OCR text floats here\nwhile you work.")
          .font(.system(size: 10.5))
          .foregroundStyle(ink.opacity(0.78))
          .lineSpacing(2)
      }
    }
    .padding(12)
    .frame(width: 228, alignment: .leading)
    .background {
      if isSolid {
        shape.fill(defaultPalette.backgroundColor)
      } else {
        shape.fill(.ultraThinMaterial)
          .overlay(shape.fill(Color.black.opacity(0.28)))
      }
    }
    .overlay(
      shape.strokeBorder(isSolid ? Color.black.opacity(0.10) : Color.white.opacity(0.18), lineWidth: 0.75)
    )
    .opacity(defaultOpacity)
    .shadow(color: .black.opacity(0.28), radius: 12, x: 0, y: 6)
  }

  private var captureOverlayPreview: some View {
    let isTextSelected = defaultCaptureMode != .image
    let morphProgress: CGFloat = isTextSelected ? 0 : 1
    let pillOnLeft = modePillSide == .left

    return HStack(spacing: 12) {
      if pillOnLeft {
        MemoryCursorModePillView(
          mode: isTextSelected ? .text : .image,
          morphProgress: morphProgress,
          morphVelocity: 0,
          isScrollingArmed: false,
          isLeftSide: true
        )
      }

      ZStack {
        Rectangle().fill(Color.white.opacity(0.92)).frame(width: 22, height: 1.5)
        Rectangle().fill(Color.white.opacity(0.92)).frame(width: 1.5, height: 22)
        Circle().strokeBorder(Color.white.opacity(0.90), lineWidth: 1.25).frame(width: 10, height: 10)
      }

      if !pillOnLeft {
        MemoryCursorModePillView(
          mode: isTextSelected ? .text : .image,
          morphProgress: morphProgress,
          morphVelocity: 0,
          isScrollingArmed: false,
          isLeftSide: false
        )
      }
    }
  }
}
