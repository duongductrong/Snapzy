//
//  PreferencesScreenMemoryPreview.swift
//  Snapzy
//
//  Interactive macOS desktop mockup for the Screen Memory Settings tab.
//  Renders inside Snapzy's `DisplayCornerFrame` over `CloudSkyBackdrop` and a
//  cached light Safari window using bundled photography, reflecting live card
//  palette, opacity, click-through lock hover-dim, inline math calculator,
//  capture overlay, and curved left/right crescent mode pill preferences with
//  zero idle CPU cost.
//

import ImageIO
import SwiftUI

enum ScreenMemoryPreviewScene: String, CaseIterable, Identifiable, Hashable {
  case floatingCards
  case captureOverlay

  var id: String { rawValue }

  var title: String {
    switch self {
    case .floatingCards: L10n.ScreenMemory.settingsPreviewCards
    case .captureOverlay: L10n.ScreenMemory.settingsPreviewCapture
    }
  }
}

struct ScreenMemorySettingsPreview: View {
  let scene: ScreenMemoryPreviewScene
  let defaultCaptureMode: ScreenMemoryDefaultCaptureMode
  let modePillSide: ScreenMemoryModePillSide
  let defaultPalette: MemoryCardPalette
  let defaultOpacity: Double
  let lockHoverDimOpacity: Double
  let twoFingerThrowEnabled: Bool
  let shakeToDismissEnabled: Bool
  let pinchToResizeEnabled: Bool
  let inlineCalculatorEnabled: Bool
  @Binding var previewLockHovered: Bool
  let onSelectPalette: (MemoryCardPalette) -> Void

  @AppStorage(PreferencesKeys.screenshotShowSelectionAreaOverlay)
  private var showSelectionAreaOverlay = true
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  @State private var previewCaptureMode: MemoryCaptureMode = .image
  @State private var previewMorphProgress: CGFloat = 1.0

  private static let canvas = CGSize(width: 600, height: 264)
  private static let menuBarHeight: CGFloat = 18
  private static let browserRect = CGRect(x: 92, y: 34, width: 422, height: 248)
  private static let selectionRect = CGRect(x: 184, y: 66, width: 220, height: 124)

  var body: some View {
    DisplayCornerFrame {
      GeometryReader { proxy in
        sceneCanvas
          .frame(width: Self.canvas.width, height: Self.canvas.height, alignment: .topLeading)
          .scaleEffect(
            max(proxy.size.width / Self.canvas.width, proxy.size.height / Self.canvas.height),
            anchor: .topLeading
          )
      }
      .aspectRatio(Self.canvas.width / Self.canvas.height, contentMode: .fit)
    }
    .onAppear {
      syncPreviewCaptureMode(animated: false)
    }
    .onChange(of: defaultCaptureMode) { _ in
      syncPreviewCaptureMode(animated: !reduceMotion)
    }
    .accessibilityHidden(true)
  }

  private func syncPreviewCaptureMode(animated: Bool) {
    let resolved: MemoryCaptureMode = {
      switch defaultCaptureMode {
      case .rememberLast: return previewCaptureMode
      case .image: return .image
      case .text: return .text
      }
    }()
    setPreviewCaptureMode(resolved, animated: animated)
  }

  private func setPreviewCaptureMode(_ mode: MemoryCaptureMode, animated: Bool) {
    previewCaptureMode = mode
    let target: CGFloat = mode == .text ? 0.0 : 1.0
    if animated && !reduceMotion {
      withAnimation(.spring(response: 0.30, dampingFraction: 0.78)) {
        previewMorphProgress = target
      }
    } else {
      previewMorphProgress = target
    }
  }

  // MARK: - Scene Composition

  private var sceneCanvas: some View {
    ZStack(alignment: .topLeading) {
      CloudSkyBackdrop()

      MockBrowserWindowSnapshot(size: Self.browserRect.size)
        .frame(width: Self.browserRect.width, height: Self.browserRect.height)
        .offset(x: Self.browserRect.minX, y: Self.browserRect.minY)

      menuBar

      if scene == .floatingCards {
        floatingCardsLayer
          .transition(.opacity)
      } else {
        captureOverlayLayer
          .transition(.opacity)
      }

      specLine
    }
    .animation(reduceMotion ? .easeOut(duration: 0.14) : LiquidGlassTokens.settleSpring, value: scene)
    .environment(\.colorScheme, .dark)
  }

  // MARK: - macOS Menu Bar

  private var menuBar: some View {
    HStack(spacing: 11) {
      Spacer(minLength: 0)
      Image(systemName: "rectangle.stack.fill")
        .font(.system(size: 9.5, weight: .semibold))
        .foregroundStyle(.white.opacity(0.92))
      Image(systemName: "wifi")
      Image(systemName: "battery.75percent")
      Text(Date(), format: .dateTime.weekday(.abbreviated).hour().minute())
        .padding(.trailing, 12)
    }
    .font(.system(size: 10, weight: .medium))
    .foregroundStyle(.white)
    .frame(width: Self.canvas.width, height: Self.menuBarHeight)
    .background(Color.white.opacity(0.12))
  }

  // MARK: - Scene A: Floating Memory Cards

  private var floatingCardsLayer: some View {
    let cardOpacity = previewLockHovered
      ? min(lockHoverDimOpacity, defaultOpacity)
      : defaultOpacity

    return ZStack(alignment: .topLeading) {
      // Companion floating Image Memory Card (real cropped photograph snipped from the page)
      previewImageCard
        .frame(width: 188, height: 128)
        .opacity(defaultOpacity)
        .offset(x: 348, y: 76)
        .animation(reduceMotion ? .none : LiquidGlassTokens.hoverSpring, value: defaultOpacity)

      // Foreground floating Text Memory Card (left-center, live interactive)
      previewTextCard
        .frame(width: 236, height: 174)
        .opacity(cardOpacity)
        .offset(x: 72, y: 44)
        .animation(reduceMotion ? .none : LiquidGlassTokens.hoverSpring, value: cardOpacity)
        .animation(reduceMotion ? .none : LiquidGlassTokens.hoverSpring, value: defaultPalette)

      if previewLockHovered {
        previewArrowPointer
          .offset(x: 196, y: 140)
          .transition(.opacity.combined(with: .scale(scale: 0.85)))
          .allowsHitTesting(false)
      }
    }
  }

  private var previewTextCard: some View {
    let shape = Radius.rect(Radius.card)
    let isGlass = !defaultPalette.isSolidSurface
    let primaryInk = isGlass ? Color.white.opacity(0.94) : defaultPalette.inkColor
    let mutedInk = isGlass ? Color.white.opacity(0.56) : defaultPalette.mutedInkColor
    let hairlineInk = isGlass ? Color.white.opacity(0.18) : defaultPalette.hairlineColor

    return ZStack(alignment: .top) {
      VStack(alignment: .leading, spacing: 6) {
        HStack(spacing: 6) {
          chromeBadge(symbol: "xmark", isGlass: isGlass, ink: primaryInk)

          Button {
            let all = MemoryCardPalette.allCases
            if let idx = all.firstIndex(of: defaultPalette) {
              onSelectPalette(all[(idx + 1) % all.count])
            }
          } label: {
            Circle()
              .fill(defaultPalette.swatchColor)
              .overlay(Circle().strokeBorder(Color.white.opacity(0.65), lineWidth: 1))
              .frame(width: 11, height: 11)
              .frame(width: 19, height: 19)
              .background(Circle().fill(isGlass ? Color.white.opacity(0.14) : Color.black.opacity(0.08)))
              .contentShape(Circle())
          }
          .buttonStyle(.plain)

          Spacer(minLength: 4)

          Button {
            withAnimation(reduceMotion ? .easeOut(duration: 0.14) : LiquidGlassTokens.hoverSpring) {
              previewLockHovered.toggle()
            }
          } label: {
            Image(systemName: previewLockHovered ? "lock.fill" : "lock.open")
              .font(.system(size: 8.5, weight: .bold))
              .foregroundStyle(previewLockHovered ? Color.white : primaryInk.opacity(0.85))
              .frame(width: 19, height: 19)
              .background(
                Circle().fill(
                  previewLockHovered
                    ? Color.accentColor
                    : (isGlass ? Color.white.opacity(0.14) : Color.black.opacity(0.08))
                )
              )
              .contentShape(Circle())
          }
          .buttonStyle(.plain)
          .help(L10n.ScreenMemory.settingsPreviewLockHint)
        }
        .padding(.bottom, 2)

        Text("Weekend Trip")
          .font(.system(size: 14, weight: .bold))
          .tracking(-0.25)
          .foregroundStyle(primaryInk)

        previewChecklistItem("Book cabin near South Lake", checked: true, primaryInk: primaryInk, mutedInk: mutedInk)
        previewChecklistItem("Pack lens & tripod", checked: false, primaryInk: primaryInk, mutedInk: mutedInk)

        MemoryWavyDividerShape()
          .stroke(hairlineInk, style: StrokeStyle(lineWidth: 1.25, lineCap: .round, lineJoin: .round))
          .frame(height: 6)
          .padding(.vertical, 2)

        HStack(alignment: .center, spacing: 6) {
          Text("86% of 250 =")
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(primaryInk)

          if inlineCalculatorEnabled {
            Text("215")
              .font(.system(size: 10, weight: .semibold).monospacedDigit())
              .foregroundStyle(.white)
              .padding(.horizontal, 7)
              .padding(.vertical, 2)
              .background(
                Capsule(style: .continuous)
                  .fill(Color(red: 0.08, green: 0.56, blue: 1.00))
              )
              .transition(.scale(scale: 0.82).combined(with: .opacity))
          }

          Spacer(minLength: 0)
        }
        .animation(reduceMotion ? .none : LiquidGlassTokens.hoverSpring, value: inlineCalculatorEnabled)

        Spacer(minLength: 0)
      }
      .padding(.horizontal, 13)
      .padding(.vertical, 10)
    }
    .background {
      if isGlass {
        ZStack {
          shape.fill(
            LinearGradient(
              colors: [
                Color(red: 0.14, green: 0.16, blue: 0.21).opacity(0.78),
                Color(red: 0.08, green: 0.09, blue: 0.13).opacity(0.86),
              ],
              startPoint: .topLeading,
              endPoint: .bottomTrailing
            )
          )
          shape.fill(
            LinearGradient(
              colors: [Color.white.opacity(0.12), Color.clear],
              startPoint: .top,
              endPoint: .center
            )
          )
        }
      } else {
        ZStack {
          shape.fill(defaultPalette.backgroundColor)
          shape.fill(
            LinearGradient(
              colors: [Color.white.opacity(0.14), Color.clear],
              startPoint: .top,
              endPoint: .center
            )
          )
        }
      }
    }
    .clipShape(shape)
    .overlay(
      shape.strokeBorder(
        isGlass
          ? LinearGradient(
              colors: [LiquidGlassTokens.specularTopColor, LiquidGlassTokens.specularBottomColor],
              startPoint: .topLeading,
              endPoint: .bottomTrailing
            )
          : LinearGradient(
              colors: [Color.white.opacity(0.32), defaultPalette.hairlineColor],
              startPoint: .topLeading,
              endPoint: .bottomTrailing
            ),
        lineWidth: 0.85
      )
    )
    .compositingGroup()
    .shadow(color: Color.black.opacity(0.28), radius: 14, x: 0, y: 8)
  }

  private func chromeBadge(symbol: String, isGlass: Bool, ink: Color) -> some View {
    Image(systemName: symbol)
      .font(.system(size: 8.5, weight: .bold))
      .foregroundStyle(ink.opacity(0.82))
      .frame(width: 19, height: 19)
      .background(Circle().fill(isGlass ? Color.white.opacity(0.14) : Color.black.opacity(0.08)))
  }

  private func previewChecklistItem(
    _ title: String,
    checked: Bool,
    primaryInk: Color,
    mutedInk: Color
  ) -> some View {
    HStack(spacing: 7) {
      ZStack {
        if checked {
          Circle().fill(Color(red: 0.14, green: 0.72, blue: 0.42))
          Image(systemName: "checkmark")
            .font(.system(size: 7.5, weight: .bold))
            .foregroundStyle(.white)
        } else {
          Circle().strokeBorder(mutedInk.opacity(0.82), lineWidth: 1.2)
        }
      }
      .frame(width: 13, height: 13)

      Text(title)
        .font(.system(size: 11, weight: .regular))
        .strikethrough(checked, color: mutedInk)
        .foregroundStyle(checked ? mutedInk : primaryInk)
        .lineLimit(1)
    }
  }

  private var previewImageCard: some View {
    let shape = Radius.rect(Radius.card)
    return ZStack(alignment: .bottom) {
      PreviewPhotoSurface()
        .frame(maxWidth: .infinity, maxHeight: .infinity)

      // Subtle bottom Liquid Glass hover bar pill matching MemoryImageCardView
      HStack(spacing: 10) {
        ForEach(["doc.on.doc", "text.viewfinder", "pencil.tip", "note.text"], id: \.self) { symbol in
          Image(systemName: symbol)
            .font(.system(size: 8.5, weight: .semibold))
            .foregroundStyle(.white.opacity(0.92))
        }
      }
      .padding(.horizontal, 11)
      .padding(.vertical, 5)
      .background(
        Capsule(style: .continuous)
          .fill(Color.black.opacity(0.46))
          .overlay(
            Capsule(style: .continuous)
              .strokeBorder(LiquidGlassTokens.specularTopColor, lineWidth: 0.6)
          )
      )
      .padding(.bottom, 8)
    }
    .clipShape(shape)
    .overlay(
      shape.strokeBorder(
        LinearGradient(
          colors: [Color.white.opacity(0.42), Color.black.opacity(0.14)],
          startPoint: .topLeading,
          endPoint: .bottomTrailing
        ),
        lineWidth: 0.85
      )
    )
    .compositingGroup()
    .shadow(color: Color.black.opacity(0.30), radius: 14, x: 0, y: 8)
  }

  // MARK: - Scene B: Snapzy Capture Overlay + Interactive Crescent Mode Pill

  private var captureOverlayLayer: some View {
    let selection = Self.selectionRect
    let cursorPoint = CGPoint(x: selection.maxX, y: selection.maxY)
    let pillIsLeft = modePillSide == .left
    let pillCenterX = pillIsLeft
      ? cursorPoint.x - MemoryCursorModePillView.pillWidth * 0.5 - 12
      : cursorPoint.x + MemoryCursorModePillView.pillWidth * 0.5 + 12

    return ZStack(alignment: .topLeading) {
      if showSelectionAreaOverlay {
        PreviewDimOutsideShape(hole: selection)
          .fill(Color.black.opacity(0.4), style: FillStyle(eoFill: true))
      }

      ZStack {
        if !showSelectionAreaOverlay {
          Rectangle()
            .fill(Color.black.opacity(0.12))
            .overlay(Rectangle().stroke(Color.black.opacity(0.30), lineWidth: 4))
        }
        Rectangle()
          .stroke(Color.white, lineWidth: 2)
      }
      .frame(width: selection.width, height: selection.height)
      .offset(x: selection.minX, y: selection.minY)

      VStack(alignment: .leading, spacing: 0) {
        Text("\(Int(selection.width))")
        Text("\(Int(selection.height))")
      }
      .font(.system(size: 11, weight: .regular).monospacedDigit())
      .foregroundStyle(Color(white: 0.14))
      .shadow(color: .white.opacity(0.85), radius: 1.0, x: 0, y: 0.6)
      .position(
        x: pillIsLeft ? cursorPoint.x + 22 : cursorPoint.x - 22,
        y: cursorPoint.y + 16
      )

      previewCrosshair
        .position(cursorPoint)

      Button {
        let next: MemoryCaptureMode = previewCaptureMode == .image ? .text : .image
        setPreviewCaptureMode(next, animated: true)
      } label: {
        AnimatablePreviewModePill(
          mode: previewCaptureMode,
          progress: previewMorphProgress,
          isLeftSide: pillIsLeft
        )
        .scaleEffect(0.86)
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .help(L10n.ScreenMemory.settingsPreviewPillHint)
      .position(x: pillCenterX, y: cursorPoint.y)
      .animation(reduceMotion ? .none : LiquidGlassTokens.hoverSpring, value: modePillSide)

      let activeLabel = previewCaptureMode == .text ? L10n.ScreenMemory.modeText : L10n.ScreenMemory.modeImage
      Text("\(activeLabel)  ·  \(L10n.ScreenMemory.overlayHint)")
        .font(.system(size: 9, weight: .medium))
        .foregroundStyle(.white.opacity(0.95))
        .padding(.horizontal, 9)
        .padding(.vertical, 4)
        .background(
          Radius.rect(Radius.controlXS)
            .fill(Color.black.opacity(0.68))
        )
        .frame(width: Self.canvas.width)
        .position(x: Self.canvas.width * 0.5, y: Self.canvas.height - 26)
        .allowsHitTesting(false)
    }
  }

  private var previewCrosshair: some View {
    ZStack {
      Group {
        Rectangle().frame(width: 21, height: 2.5)
        Rectangle().frame(width: 2.5, height: 21)
      }
      .foregroundStyle(Color.black.opacity(0.65))

      Group {
        Rectangle().frame(width: 19, height: 1)
        Rectangle().frame(width: 1, height: 19)
      }
      .foregroundStyle(Color.white)

      Circle()
        .fill(Color.white)
        .overlay(Circle().strokeBorder(Color.black.opacity(0.55), lineWidth: 0.5))
        .frame(width: 3.5, height: 3.5)
    }
  }

  private var previewArrowPointer: some View {
    Image(systemName: "cursorarrow")
      .font(.system(size: 16, weight: .semibold))
      .foregroundStyle(.white)
      .shadow(color: .black.opacity(0.55), radius: 2, x: 0, y: 1)
  }

  // MARK: - Bottom Spec Scrim Line

  private var specValues: [String] {
    var parts: [String] = []
    if scene == .floatingCards {
      parts.append(L10n.ScreenMemory.paletteName(defaultPalette))
      parts.append("\(Int(round(defaultOpacity * 100)))%")
      if previewLockHovered {
        parts.append(L10n.ScreenMemory.settingsSpecLock(Int(round(lockHoverDimOpacity * 100))))
      }
      if twoFingerThrowEnabled { parts.append(L10n.ScreenMemory.settingsSpecThrow) }
      if shakeToDismissEnabled { parts.append(L10n.ScreenMemory.settingsSpecShake) }
      if pinchToResizeEnabled { parts.append(L10n.ScreenMemory.settingsSpecPinch) }
    } else {
      parts.append(modePillSide == .left ? L10n.ScreenMemory.settingsPillSideLeft : L10n.ScreenMemory.settingsPillSideRight)
      parts.append(previewCaptureMode == .text ? L10n.ScreenMemory.modeText : L10n.ScreenMemory.modeImage)
    }
    return parts
  }

  private var specLine: some View {
    Text(specValues.joined(separator: "  ·  "))
      .font(.system(size: 10, weight: .semibold, design: .rounded))
      .monospacedDigit()
      .foregroundStyle(.white)
      .padding(.leading, 14)
      .padding(.bottom, 9)
      .frame(width: Self.canvas.width, height: Self.canvas.height, alignment: .bottomLeading)
      .background(alignment: .bottom) {
        LinearGradient(colors: [.clear, .black.opacity(0.35)], startPoint: .top, endPoint: .bottom)
          .frame(height: 36)
      }
      .opacity(scene == .floatingCards ? 1 : 0)
      .allowsHitTesting(false)
  }
}

// MARK: - Bundled Reference Photograph (Decoded Once at Thumbnail Resolution)

private struct PreviewPhotoSurface: View {
  private static let thumbnail: CGImage? = {
    let url = [
      Bundle.main.url(forResource: "default-tahoe-light", withExtension: "jpg", subdirectory: "Wallpapers"),
      Bundle.main.url(forResource: "default-tahoe-light", withExtension: "jpg", subdirectory: "Resources/Wallpapers"),
      Bundle.main.url(forResource: "default-tahoe-light", withExtension: "jpg"),
    ]
    .compactMap { $0 }
    .first

    guard let url,
          let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary)
    else { return nil }

    let options: [CFString: Any] = [
      kCGImageSourceCreateThumbnailFromImageAlways: true,
      kCGImageSourceThumbnailMaxPixelSize: 560,
      kCGImageSourceCreateThumbnailWithTransform: true,
      kCGImageSourceShouldCacheImmediately: true,
    ]
    return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
  }()

  var body: some View {
    Color(red: 0.78, green: 0.85, blue: 0.92)
      .overlay {
        if let image = Self.thumbnail {
          GeometryReader { proxy in
            let scale = max(
              proxy.size.width / CGFloat(image.width),
              proxy.size.height / CGFloat(image.height)
            )
            Image(decorative: image, scale: 1)
              .resizable()
              .interpolation(.high)
              .frame(width: CGFloat(image.width) * scale, height: CGFloat(image.height) * scale)
              .frame(width: proxy.size.width, height: proxy.size.height)
          }
        } else {
          LinearGradient(
            colors: [
              Color(red: 0.64, green: 0.80, blue: 0.94),
              Color(red: 0.86, green: 0.91, blue: 0.95),
              Color(red: 0.30, green: 0.45, blue: 0.60),
            ],
            startPoint: .top,
            endPoint: .bottom
          )
        }
      }
      .clipped()
      .allowsHitTesting(false)
  }
}

// MARK: - Rasterized Light macOS Safari Window (Matching Snapzy Preview Language)

private struct MockBrowserWindowSnapshot: View {
  let size: CGSize

  private static let bleed: CGFloat = 28
  @MainActor private static var cache: [String: CGImage] = [:]

  var body: some View {
    Color.clear
      .overlay {
        if let image = Self.image(size: size) {
          Image(decorative: image, scale: 2)
            .resizable()
            .frame(width: size.width + Self.bleed * 2, height: size.height + Self.bleed * 2)
        } else {
          Self.window(size: size)
        }
      }
  }

  private static func window(size: CGSize) -> some View {
    MockSafariWindow()
      .frame(width: size.width, height: size.height)
      .shadow(color: .black.opacity(0.32), radius: 14, x: 0, y: 8)
  }

  @MainActor
  private static func image(size: CGSize) -> CGImage? {
    let key = "\(Int(size.width))x\(Int(size.height))"
    if let cached = cache[key] { return cached }
    let renderer = ImageRenderer(content: window(size: size).padding(bleed))
    renderer.scale = 2
    guard let image = renderer.cgImage else { return nil }
    cache[key] = image
    return image
  }
}

private struct MockSafariWindow: View {
  private static let ink = Color(white: 0.13)
  private static let secondaryInk = Color(white: 0.48)

  var body: some View {
    let shape = Radius.rect(Radius.card)
    VStack(spacing: 0) {
      // Quiet macOS Safari toolbar
      HStack(spacing: 8) {
        HStack(spacing: 5) {
          Circle().fill(Color(red: 1, green: 0.37, blue: 0.34)).frame(width: 8, height: 8)
          Circle().fill(Color(red: 1, green: 0.74, blue: 0.18)).frame(width: 8, height: 8)
          Circle().fill(Color(red: 0.16, green: 0.79, blue: 0.25)).frame(width: 8, height: 8)
        }

        HStack(spacing: 6) {
          Image(systemName: "chevron.left")
          Image(systemName: "chevron.right")
        }
        .font(.system(size: 8.5, weight: .semibold))
        .foregroundStyle(Color.black.opacity(0.34))

        Spacer(minLength: 4)

        HStack(spacing: 4) {
          Image(systemName: "lock.fill")
            .font(.system(size: 7))
            .foregroundStyle(Color.black.opacity(0.42))
          Text("visitlaketahoe.com/guide")
            .font(.system(size: 8.5, weight: .medium))
            .foregroundStyle(Color.black.opacity(0.68))
        }
        .padding(.horizontal, 16)
        .frame(height: 18)
        .background(
          Radius.rect(Radius.controlXS)
            .fill(Color.black.opacity(0.055))
        )

        Spacer(minLength: 4)

        Image(systemName: "square.and.arrow.up")
          .font(.system(size: 9))
          .foregroundStyle(Color.black.opacity(0.42))
      }
      .padding(.horizontal, 11)
      .frame(height: 30)
      .background(Color(white: 0.965))

      Rectangle()
        .fill(Color.black.opacity(0.08))
        .frame(height: 0.5)

      // Clean editorial travel article with real Tahoe hero photograph
      HStack(alignment: .top, spacing: 14) {
        VStack(alignment: .leading, spacing: 6) {
          Text("SIERRA NEVADA")
            .font(.system(size: 7, weight: .semibold))
            .tracking(0.8)
            .foregroundStyle(Self.secondaryInk)

          Text("Emerald Bay Trail")
            .font(.system(size: 15, weight: .bold))
            .foregroundStyle(Self.ink)

          Text("Morning light settles across the ridge before 8:00 AM. Follow the south loop past Vikingsholm for clear shoreline views.")
            .font(.system(size: 9))
            .lineSpacing(2.5)
            .foregroundStyle(Color(white: 0.28))
            .fixedSize(horizontal: false, vertical: true)

          HStack(spacing: 12) {
            metaColumn(label: "Distance", value: "4.8 km")
            metaColumn(label: "Elevation", value: "145 m")
            metaColumn(label: "Best time", value: "07:30")
          }
          .padding(.top, 4)

          Spacer(minLength: 0)
        }
        .frame(width: 172, alignment: .leading)

        PreviewPhotoSurface()
          .frame(maxWidth: .infinity)
          .frame(height: 136)
          .clipShape(Radius.rect(Radius.tile))
          .overlay(
            Radius.rect(Radius.tile)
              .strokeBorder(Color.black.opacity(0.08), lineWidth: 0.5)
          )
      }
      .padding(16)
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
      .background(Color.white)
    }
    .clipShape(shape)
    .overlay(
      shape.strokeBorder(Color.black.opacity(0.12), lineWidth: 0.5)
    )
    .environment(\.colorScheme, .light)
  }

  private func metaColumn(label: String, value: String) -> some View {
    VStack(alignment: .leading, spacing: 1.5) {
      Text(label)
        .font(.system(size: 7.5))
        .foregroundStyle(Self.secondaryInk)
      Text(value)
        .font(.system(size: 9, weight: .semibold).monospacedDigit())
        .foregroundStyle(Self.ink)
    }
  }
}

private struct PreviewDimOutsideShape: Shape {
  var hole: CGRect

  func path(in rect: CGRect) -> Path {
    var path = Path(rect)
    if hole.width > 0, hole.height > 0 {
      path.addRect(hole)
    }
    return path
  }
}

private struct AnimatablePreviewModePill: View, Animatable {
  let mode: MemoryCaptureMode
  var progress: CGFloat
  let isLeftSide: Bool

  var animatableData: CGFloat {
    get { progress }
    set { progress = newValue }
  }

  var body: some View {
    let archVelocity = sin(min(max(progress, 0), 1) * .pi) * (mode == .image ? 6.5 : -6.5)
    MemoryCursorModePillView(
      mode: mode,
      morphProgress: progress,
      morphVelocity: archVelocity,
      isScrollingArmed: false,
      isLeftSide: isLeftSide
    )
  }
}
