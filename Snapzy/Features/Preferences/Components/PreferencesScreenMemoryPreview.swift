//
//  PreferencesScreenMemoryPreview.swift
//  Snapzy
//
//  Hyper-realistic live macOS desktop mockup for the Screen Memory Settings tab.
//  Renders inside Snapzy's `DisplayCornerFrame` over `CloudSkyBackdrop` and a
//  cached Retina workspace window, reflecting live card palette, opacity,
//  click-through lock hover-dim, inline math calculator, capture overlay, and
//  curved left/right crescent mode pill preferences with zero idle CPU cost.
//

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
  private static let workspaceRect = CGRect(x: 96, y: 34, width: 418, height: 248)
  private static let selectionRect = CGRect(x: 186, y: 58, width: 224, height: 126)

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

      MockWorkspaceWindowSnapshot(size: Self.workspaceRect.size)
        .frame(width: Self.workspaceRect.width, height: Self.workspaceRect.height)
        .offset(x: Self.workspaceRect.minX, y: Self.workspaceRect.minY)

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
      // Companion floating Image Memory Card (right side, layered slightly behind)
      previewImageCard
        .frame(width: 194, height: 132)
        .opacity(defaultOpacity)
        .offset(x: 344, y: 74)
        .animation(reduceMotion ? .none : LiquidGlassTokens.hoverSpring, value: defaultOpacity)

      // Foreground floating Text Memory Card (left-center, live interactive)
      previewTextCard
        .frame(width: 236, height: 174)
        .opacity(cardOpacity)
        .offset(x: 72, y: 44)
        .animation(reduceMotion ? .none : LiquidGlassTokens.hoverSpring, value: cardOpacity)
        .animation(reduceMotion ? .none : LiquidGlassTokens.hoverSpring, value: defaultPalette)

      // Simulated pointer hovering over locked card to preview click-through dim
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
        // Minimal floating hover chrome bar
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

        Text("Release Checklist")
          .font(.system(size: 14, weight: .bold))
          .tracking(-0.25)
          .foregroundStyle(primaryInk)

        previewChecklistItem("Archive arm64 build", checked: true, primaryInk: primaryInk, mutedInk: mutedInk)
        previewChecklistItem("Verify Screen Memory", checked: false, primaryInk: primaryInk, mutedInk: mutedInk)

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
                Color(red: 0.16, green: 0.18, blue: 0.24).opacity(0.76),
                Color(red: 0.09, green: 0.11, blue: 0.15).opacity(0.84),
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
    .shadow(color: Color.black.opacity(0.36), radius: 14, x: 0, y: 8)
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
      // Realistic captured telemetry chart UI crop
      VStack(alignment: .leading, spacing: 6) {
        HStack {
          HStack(spacing: 4) {
            Circle().fill(Color(red: 0.17, green: 0.82, blue: 0.56)).frame(width: 6, height: 6)
            Text("Frame Pace")
              .font(.system(size: 9, weight: .semibold))
              .foregroundStyle(.white.opacity(0.88))
          }
          Spacer()
          Text("120 Hz")
            .font(.system(size: 9, weight: .bold, design: .rounded).monospacedDigit())
            .foregroundStyle(Color(red: 0.42, green: 0.88, blue: 0.68))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(Capsule(style: .continuous).fill(Color(red: 0.17, green: 0.82, blue: 0.56).opacity(0.18)))
        }

        Text("8.3 ms")
          .font(.system(size: 16, weight: .bold, design: .rounded).monospacedDigit())
          .foregroundStyle(.white)

        SparklineChartView()
          .frame(height: 36)

        Spacer(minLength: 0)
      }
      .padding(11)
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
      .background(
        LinearGradient(
          colors: [
            Color(red: 0.11, green: 0.13, blue: 0.19),
            Color(red: 0.08, green: 0.09, blue: 0.14),
          ],
          startPoint: .topLeading,
          endPoint: .bottomTrailing
        )
      )

      // Bottom Liquid Glass hover bar pill matching MemoryImageCardView
      HStack(spacing: 10) {
        ForEach(["doc.on.doc", "text.viewfinder", "pencil.tip", "note.text"], id: \.self) { symbol in
          Image(systemName: symbol)
            .font(.system(size: 8.5, weight: .semibold))
            .foregroundStyle(.white.opacity(0.90))
        }
      }
      .padding(.horizontal, 11)
      .padding(.vertical, 5)
      .background(
        Capsule(style: .continuous)
          .fill(Color.black.opacity(0.56))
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
          colors: [LiquidGlassTokens.specularTopColor, LiquidGlassTokens.specularBottomColor],
          startPoint: .topLeading,
          endPoint: .bottomTrailing
        ),
        lineWidth: 0.85
      )
    )
    .compositingGroup()
    .shadow(color: Color.black.opacity(0.36), radius: 14, x: 0, y: 8)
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

      // Exact AreaSelectionOverlayView 2pt white border (and darkened interior if backdrop dim is off)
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

      // CoordinateBubbleStyle two-line size readout placed opposite the mode pill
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

      // Native vector crosshair reticle at selection corner
      previewCrosshair
        .position(cursorPoint)

      // Real interactive curved liquid-metaball crescent pill hugging the chosen side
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

      // Snapzy bottom mode hint pill matching MemoryCaptureOverlayCanvasView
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

  // MARK: - Bottom Spec Scrim Line (Matching PreferencesCapturePreview)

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
        LinearGradient(colors: [.clear, .black.opacity(0.38)], startPoint: .top, endPoint: .bottom)
          .frame(height: 36)
      }
      .opacity(scene == .floatingCards ? 1 : 0)
      .allowsHitTesting(false)
  }
}

// MARK: - Rasterized Mock macOS Workspace Window (Zero Per-Frame Cost)

private struct MockWorkspaceWindowSnapshot: View {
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
    MockWorkspaceWindow()
      .frame(width: size.width, height: size.height)
      .shadow(color: .black.opacity(0.42), radius: 16, x: 0, y: 10)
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

private struct MockWorkspaceWindow: View {
  var body: some View {
    let shape = Radius.rect(Radius.card)
    HStack(spacing: 0) {
      // Unfocused dark macOS sidebar
      VStack(alignment: .leading, spacing: 5) {
        HStack(spacing: 5) {
          Circle().fill(Color.white.opacity(0.22)).frame(width: 8, height: 8)
          Circle().fill(Color.white.opacity(0.22)).frame(width: 8, height: 8)
          Circle().fill(Color.white.opacity(0.22)).frame(width: 8, height: 8)
        }
        .padding(.bottom, 10)

        sidebarEntry("ScreenMemory", symbol: "folder.fill", selected: false)
        sidebarEntry("Coordinator.swift", symbol: "swift", selected: true)
        sidebarEntry("ThrowPhysics.swift", symbol: "swift", selected: false)
        sidebarEntry("NotesView.swift", symbol: "swift", selected: false)
        sidebarEntry("Settings.xcstrings", symbol: "globe", selected: false)

        Spacer(minLength: 0)
      }
      .padding(10)
      .frame(width: 112)
      .frame(maxHeight: .infinity, alignment: .top)
      .background(Color(red: 0.11, green: 0.12, blue: 0.15))

      Rectangle().fill(Color.black.opacity(0.45)).frame(width: 0.5)

      // Dark code editor surface
      VStack(alignment: .leading, spacing: 0) {
        HStack(spacing: 6) {
          Text("Coordinator.swift")
            .font(.system(size: 8.5, weight: .semibold))
            .foregroundStyle(.white.opacity(0.82))
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(Radius.rect(Radius.controlXS).fill(Color.white.opacity(0.08)))
          Spacer()
          Image(systemName: "play.fill")
            .font(.system(size: 8))
            .foregroundStyle(.white.opacity(0.42))
        }
        .padding(.horizontal, 10)
        .frame(height: 26)
        .background(Color(red: 0.13, green: 0.14, blue: 0.18))

        Rectangle().fill(Color.black.opacity(0.45)).frame(height: 0.5)

        VStack(alignment: .leading, spacing: 6) {
          codeLine(1, keyword: "func", rest: " startCapture(mode: CaptureMode) {")
          codeLine(2, keyword: "  let", rest: " card = store.spawnFloatingCard()")
          codeLine(3, keyword: "  let", rest: " target = physics.settleFrame(card)")
          codeLine(4, keyword: "  displayLink", rest: ".drive(response: 0.28, damping: 0.78)")
          codeLine(5, keyword: "  if", rest: " prefs.inlineCalculatorEnabled {")
          codeLine(6, keyword: "    evaluate", rest: "(block.text, format: .compact)")
          codeLine(7, keyword: "  }", rest: "")
          codeLine(8, keyword: "}", rest: "")
        }
        .padding(12)

        Spacer(minLength: 0)
      }
      .background(Color(red: 0.09, green: 0.10, blue: 0.13))
    }
    .clipShape(shape)
    .overlay(
      shape.strokeBorder(Color.white.opacity(0.14), lineWidth: 0.75)
    )
    .environment(\.colorScheme, .dark)
  }

  private func sidebarEntry(_ name: String, symbol: String, selected: Bool) -> some View {
    HStack(spacing: 5) {
      Image(systemName: symbol)
        .font(.system(size: 8))
        .foregroundStyle(selected ? Color(red: 0.48, green: 0.78, blue: 1.0) : Color.white.opacity(0.42))
      Text(name)
        .font(.system(size: 8.5, weight: selected ? .semibold : .regular))
        .foregroundStyle(Color.white.opacity(selected ? 0.90 : 0.54))
        .lineLimit(1)
      Spacer(minLength: 0)
    }
    .padding(.horizontal, 6)
    .frame(height: 17)
    .background(
      Radius.rect(Radius.ornament)
        .fill(selected ? Color.white.opacity(0.10) : Color.clear)
    )
  }

  private func codeLine(_ number: Int, keyword: String, rest: String) -> some View {
    HStack(spacing: 8) {
      Text("\(number)")
        .font(.system(size: 8.5, design: .monospaced))
        .foregroundStyle(.white.opacity(0.24))
        .frame(width: 12, alignment: .trailing)
      HStack(spacing: 0) {
        Text(keyword)
          .foregroundStyle(Color(red: 0.78, green: 0.56, blue: 0.98))
        Text(rest)
          .foregroundStyle(.white.opacity(0.76))
      }
      .font(.system(size: 8.5, design: .monospaced))
      .lineLimit(1)
    }
  }
}

private struct SparklineChartView: View {
  private let points: [CGFloat] = [0.62, 0.58, 0.64, 0.72, 0.69, 0.78, 0.75, 0.86, 0.82, 0.91]

  var body: some View {
    GeometryReader { geo in
      let w = geo.size.width
      let h = geo.size.height
      let step = w / CGFloat(max(points.count - 1, 1))

      let linePath = Path { path in
        for (idx, value) in points.enumerated() {
          let pt = CGPoint(x: CGFloat(idx) * step, y: h * (1 - value))
          if idx == 0 {
            path.move(to: pt)
          } else {
            let prev = CGPoint(x: CGFloat(idx - 1) * step, y: h * (1 - points[idx - 1]))
            let midX = (prev.x + pt.x) * 0.5
            path.addCurve(to: pt, control1: CGPoint(x: midX, y: prev.y), control2: CGPoint(x: midX, y: pt.y))
          }
        }
      }

      ZStack {
        Path { fill in
          fill.addPath(linePath)
          fill.addLine(to: CGPoint(x: w, y: h))
          fill.addLine(to: CGPoint(x: 0, y: h))
          fill.closeSubpath()
        }
        .fill(
          LinearGradient(
            colors: [Color(red: 0.17, green: 0.82, blue: 0.56).opacity(0.32), .clear],
            startPoint: .top,
            endPoint: .bottom
          )
        )

        linePath
          .stroke(
            Color(red: 0.30, green: 0.88, blue: 0.64),
            style: StrokeStyle(lineWidth: 1.6, lineCap: .round, lineJoin: .round)
          )
      }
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
    // Derive synthetic mid-flight velocity from the sine arch so the metaball stretches cleanly during transition.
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
