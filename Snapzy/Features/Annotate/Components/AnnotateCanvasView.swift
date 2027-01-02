//
//  AnnotateCanvasView.swift
//  Snapzy
//
//  Canvas view displaying the image with annotations
//

import SwiftUI
import UniformTypeIdentifiers

private struct AnnotateViewportMetrics: Equatable {
  let containerSize: CGSize
  let baseCanvasSize: CGSize
  let fitScale: CGFloat
}

/// Observes only `AnnotateLiveCanvasModel` so per-frame auto-expand growth
/// re-evaluates the scaled canvas content without rebuilding the toolbar,
/// quick properties bar, sidebar, bottom bar, or AI dock.
private struct AnnotateLiveCanvasObserver<Content: View>: View {
  @ObservedObject var model: AnnotateLiveCanvasModel
  @ViewBuilder let content: (CGRect?) -> Content

  var body: some View {
    content(model.liveCanvasBounds)
  }
}

struct AnnotateDroppedImage {
  let image: NSImage
  let data: Data?
}

enum AnnotateImageDropLoader {
  @discardableResult
  static func load(
    from provider: NSItemProvider,
    completion: @escaping (AnnotateDroppedImage?) -> Void
  ) -> Bool {
    if provider.canLoadObject(ofClass: NSImage.self) {
      provider.loadObject(ofClass: NSImage.self) { object, _ in
        guard let image = object as? NSImage else {
          completion(nil)
          return
        }
        completion(AnnotateDroppedImage(image: image, data: image.tiffRepresentation))
      }
      return true
    }

    guard provider.hasItemConformingToTypeIdentifier(UTType.image.identifier) else {
      return false
    }

    provider.loadFileRepresentation(forTypeIdentifier: UTType.image.identifier) { url, error in
      guard error == nil, let url else {
        completion(nil)
        return
      }

      defer { try? FileManager.default.removeItem(at: url) }
      guard let data = try? Data(contentsOf: url),
            let image = NSImage(data: data) else {
        completion(nil)
        return
      }
      completion(AnnotateDroppedImage(image: image, data: data))
    }
    return true
  }
}

/// Canvas view for displaying and annotating the image
struct AnnotateCanvasView: View {
  @ObservedObject var state: AnnotateState
  let eventRouter: AnnotateWindowEventRouter
  @FocusState private var isCanvasFocused: Bool
  @State private var isDragOver = false
  @State private var showDropError = false
  @State private var dropErrorMessage = ""
  @StateObject private var canvasInteractionBridge = CanvasInteractionBridge()

  /// Supported image types for drag-drop
  static let supportedImageTypes: [UTType] = [
    .png, .jpeg, .gif, .tiff, .bmp, .heic, .snapzyAVIF
  ]

  /// Check if any mockup transforms have been applied
  private var hasMockupTransforms: Bool {
    state.mockupRotationX != 0 ||
    state.mockupRotationY != 0 ||
    state.mockupRotationZ != 0
  }

  /// Whether to show mockup transforms (only in mockup or preview mode)
  private var shouldShowMockupTransforms: Bool {
    (state.editorMode == .mockup || state.editorMode == .preview) && hasMockupTransforms
  }

  var body: some View {
    GeometryReader { geometry in
      ZStack {
        // Background
//        Color(nsColor: .textBackgroundColor)

        if state.hasImage {
          // Centered, scaled canvas
          canvasContent(in: geometry.size)
            .frame(width: geometry.size.width, height: geometry.size.height)
        } else {
          // Drop zone when no image loaded
          AnnotateDropZoneView(isDragOver: $isDragOver)
            .onAppear {
              state.updateViewportMetrics(containerSize: geometry.size, baseCanvasSize: .zero, fitScale: 1.0)
            }
            .onChange(of: geometry.size) { newSize in
              state.updateViewportMetrics(containerSize: newSize, baseCanvasSize: .zero, fitScale: 1.0)
            }
        }
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
    .onReceive(eventRouter.publisher(for: .annotateScrollZoom)) { notification in
      guard state.hasImage,
            let delta = notification.userInfo?["delta"] as? CGFloat else { return }
      let step = delta * 0.1
      withAnimation(.easeOut(duration: 0.15)) {
        state.zoomLevel = state.clampedZoom(state.zoomLevel + step)
      }
    }
    .onReceive(eventRouter.publisher(for: .annotateMagnifyZoom)) { notification in
      guard state.hasImage,
            let magnification = notification.userInfo?["magnification"] as? CGFloat else { return }
      withAnimation(.easeOut(duration: 0.1)) {
        state.zoomLevel = state.clampedZoom(state.zoomLevel + magnification)
      }
    }
    .onReceive(eventRouter.publisher(for: .annotateZoomIn)) { _ in
      guard state.hasImage else { return }
      withAnimation(.easeOut(duration: 0.15)) {
        state.zoomLevel = state.clampedZoom(state.zoomLevel + 0.25)
      }
    }
    .onReceive(eventRouter.publisher(for: .annotateZoomOut)) { _ in
      guard state.hasImage else { return }
      withAnimation(.easeOut(duration: 0.15)) {
        state.zoomLevel = state.clampedZoom(state.zoomLevel - 0.25)
      }
    }
    .onReceive(eventRouter.publisher(for: .annotateZoomReset)) { _ in
      guard state.hasImage else { return }
      withAnimation(.easeOut(duration: 0.15)) {
        state.zoomLevel = 1.0
      }
    }
    .onReceive(eventRouter.publisher(for: .annotateSpaceDown)) { _ in
      guard state.hasImage,
            state.canPanInteractively,
            state.editingTextAnnotationId == nil else { return }
      state.isSpacePanning = true
    }
    .onReceive(eventRouter.publisher(for: .annotateSpaceUp)) { _ in
      state.isSpacePanning = false
    }
    .onReceive(eventRouter.publisher(for: .annotatePanDrag)) { notification in
      guard state.isSpacePanning || state.isCanvasPanningMode,
            let dx = notification.userInfo?["deltaX"] as? CGFloat,
            let dy = notification.userInfo?["deltaY"] as? CGFloat else { return }
      state.pan(by: CGSize(width: dx, height: dy))
    }
    .onReceive(eventRouter.publisher(for: .annotatePanScroll)) { notification in
      guard state.hasImage,
            state.canPanInteractively,
            state.editingTextAnnotationId == nil,
            let dx = notification.userInfo?["deltaX"] as? CGFloat,
            let dy = notification.userInfo?["deltaY"] as? CGFloat else { return }
      state.pan(by: CGSize(width: dx, height: dy))
    }
    .onChange(of: state.zoomLevel) { _ in
      state.resetPanIfNeeded()
    }
    .onChange(of: state.importWarningMessage) { message in
      guard let message else { return }
      showError(message)
      state.consumeImportWarningMessage()
    }
    .onDrop(
      of: [.fileURL, .image],
      delegate: AnnotateCanvasDropDelegate(
        state: state,
        bridge: canvasInteractionBridge,
        isDragOver: $isDragOver,
        performDrop: { providers, target in handleDrop(providers: providers, target: target) }
      )
    )
    .focusable()
    .modifier(FocusEffectDisabledModifier())
    .focused($isCanvasFocused)
    .background(
      KeyEventHandlerView { char in
        handleToolShortcutChar(char)
      }
    )
    .onAppear {
      isCanvasFocused = true
    }
    .overlay(alignment: .bottom) {
      if showDropError {
        dropErrorBanner
      }
    }
  }

  /// Error banner for invalid file drops
  private var dropErrorBanner: some View {
    Text(dropErrorMessage)
      .font(.callout)
      .foregroundColor(.white)
      .padding(.horizontal, 16)
      .padding(.vertical, 10)
      .background(Color.red.opacity(0.9))
      .cornerRadius(Radius.card)
      .padding(.bottom, 20)
      .transition(.move(edge: .bottom).combined(with: .opacity))
      .animation(.easeInOut(duration: 0.3), value: showDropError)
  }

  /// Show error message temporarily
  private func showError(_ message: String) {
    Task { @MainActor in
      dropErrorMessage = message
      withAnimation {
        showDropError = true
      }
      try? await Task.sleep(nanoseconds: 2_500_000_000) // 2.5 seconds
      withAnimation {
        showDropError = false
      }
    }
  }

  private func canvasContent(in containerSize: CGSize) -> some View {
    ZStack {
      AnnotateLiveCanvasObserver(model: state.liveCanvasModel) { liveCanvasBounds in
        scaledCanvasGroup(in: containerSize, liveCanvasBounds: liveCanvasBounds)
      }

      // Keep AppKit input aligned with the transformed visual footprint. SwiftUI
      // scales the canvas layer but leaves the representable's hit frame at its
      // fit size, which otherwise makes portions of a zoomed tall capture inert.
      // Native text input is registered with the bridge and receives priority
      // within its transformed bounds. Perspective mockups have non-rectangular
      // projected bounds, so the rectangular proxy yields to their existing interaction
      // path rather than accepting clicks in visually empty corners.
      if !shouldShowMockupTransforms {
        CanvasInteractionProxy(bridge: canvasInteractionBridge)
          .frame(width: containerSize.width, height: containerSize.height)
      }
    }
    .contentShape(Rectangle())
    .overlay(alignment: .bottom) {
      // Status pill floats above the AI dock; both stay outside the zoom/pan transform.
      VStack(spacing: 10) {
        AnnotateAgentNoticePill(agent: state.agent, state: state)
        AnnotateAutoTranslatePill(state: state)
        AnnotateAIDockView(state: state, maxWidth: containerSize.width - 32)
      }
      .padding(.bottom, 16)
    }
    .contextMenu {
      Button {
        state.toggleInteractiveTextSelection()
      } label: {
        Label(L10n.AnnotateUI.selectText, systemImage: "text.viewfinder")
      }
      .disabled(!state.canUseInteractiveTextSelection)

      Button {
        state.extractText()
      } label: {
        Label(L10n.AnnotateUI.extractText, systemImage: "doc.text.viewfinder")
      }
      .disabled(!state.canExtractText)

      Divider()

      AnnotateImageTransformMenuItems(state: state)
    }
  }

  private func scaledCanvasGroup(in containerSize: CGSize, liveCanvasBounds: CGRect?) -> some View {
    let margin: CGFloat = 40
    let availableWidth = max(containerSize.width - margin * 2, 1)
    let availableHeight = max(containerSize.height - margin * 2, 1)

    // Use effective values for smooth preview during slider drag
    let currentPadding = state.effectivePadding

    // Calculate alignment space needed for non-center alignments
    // This expands the background to allow image movement
    let alignmentSpace: CGFloat = state.imageAlignment != .center ? 40 : 0

    let imageBounds = state.sourceImageBounds
    let combineBounds = state.effectiveContentBounds
    let cropBounds = state.cropRect?.standardized

    let fitBounds: CGRect
    if state.isCropActive && !state.isCombineMode {
      fitBounds = imageBounds
    } else {
      // Applied crop and/or auto-expanded canvas. Fixed during a gesture even while
      // the canvas grows (see liveCanvasBounds).
      fitBounds = state.canvasFitBounds
    }

    // Scale is tied to the currently fitted image/crop, not to the live crop rect.
    // This keeps crop dimensions predictable while users drag handles outward.
    let fitLogicalCanvasSize = state.isCombineMode
      ? CGSize(width: fitBounds.width + currentPadding * 2, height: fitBounds.height + currentPadding * 2)
      : state.aspectRatio.canvasSize(
        for: fitBounds.size,
        padding: currentPadding,
        alignmentSpace: alignmentSpace,
        orientation: state.aspectRatioOrientation
      )
    let scaleX = availableWidth / fitLogicalCanvasSize.width
    let scaleY = availableHeight / fitLogicalCanvasSize.height
    let scale = min(scaleX, scaleY, 1.0)

    let foregroundBounds: CGRect
    if state.isCombineMode {
      foregroundBounds = combineBounds
    } else if cropBounds != nil, state.isCropActive {
      foregroundBounds = cropWorkspaceBounds(
        for: imageBounds,
        availableSize: CGSize(width: availableWidth, height: availableHeight),
        scale: scale
      )
    } else {
      foregroundBounds = state.appliedCanvasRect ?? imageBounds
    }

    let logicalCanvasSize = state.isCombineMode
      ? CGSize(width: foregroundBounds.width + currentPadding * 2, height: foregroundBounds.height + currentPadding * 2)
      : state.aspectRatio.canvasSize(
        for: foregroundBounds.size,
        padding: currentPadding,
        alignmentSpace: alignmentSpace,
        orientation: state.aspectRatioOrientation
      )

    // Background = logical canvas * scale (includes padding + alignment space)
    let bgWidth = logicalCanvasSize.width * scale
    let bgHeight = logicalCanvasSize.height * scale
    let viewportMetrics = AnnotateViewportMetrics(
      containerSize: containerSize,
      baseCanvasSize: CGSize(width: bgWidth, height: bgHeight),
      fitScale: scale
    )
    let isLiveExpanding = liveCanvasBounds != nil

    let foregroundWidth = foregroundBounds.width * scale
    let foregroundHeight = foregroundBounds.height * scale
    let foregroundDisplaySize = CGSize(width: foregroundWidth, height: foregroundHeight)
    let offset = state.isCombineMode ? .zero : state.imageOffset(
      for: CGSize(width: bgWidth, height: bgHeight),
      imageDisplaySize: foregroundDisplaySize,
      displayPadding: currentPadding * scale
    )

    // While a gesture grows the canvas, keep the pre-gesture (fit) area where it was on
    // screen so the canvas extends toward the pointer instead of re-centring.
    let canvasGrowthAnchorOffset: CGPoint
    if state.isCombineMode {
      canvasGrowthAnchorOffset = displayOffset(for: foregroundBounds, in: fitBounds, scale: scale)
    } else if isLiveExpanding, !state.isCropActive {
      let fitBackgroundSize = state.aspectRatio.canvasSize(
        for: fitBounds.size,
        padding: currentPadding,
        alignmentSpace: alignmentSpace,
        orientation: state.aspectRatioOrientation
      )
      let fitOffset = state.imageOffset(
        for: CGSize(width: fitBackgroundSize.width * scale, height: fitBackgroundSize.height * scale),
        imageDisplaySize: CGSize(width: fitBounds.width * scale, height: fitBounds.height * scale),
        displayPadding: currentPadding * scale
      )
      let grownOffset = displayOffset(for: foregroundBounds, in: fitBounds, scale: scale)
      canvasGrowthAnchorOffset = CGPoint(
        x: fitOffset.x - offset.x + grownOffset.x,
        y: fitOffset.y - offset.y + grownOffset.y
      )
    } else {
      canvasGrowthAnchorOffset = .zero
    }

    return ZStack {
      // Background layer (scaled canvas with padding) - NOT transformed
      backgroundLayer(width: bgWidth, height: bgHeight)

      // GROUP: Image + Annotations (transformed together in mockup mode)
      Group {
        sourceImageLayer(visibleBounds: foregroundBounds, scale: scale)

        CanvasDrawingView(
          state: state,
          displayScale: scale,
          canvasBounds: foregroundBounds,
          interactionBridge: canvasInteractionBridge
        )
        .frame(width: foregroundWidth, height: foregroundHeight)

        // Text editing overlay (when editing a text annotation)
        if state.editingTextAnnotationId != nil {
          TextEditOverlay(
            state: state,
            scale: scale,
            canvasBounds: foregroundBounds,
            interactionBridge: canvasInteractionBridge
          )
          .frame(width: foregroundWidth, height: foregroundHeight)
          .clipped()
        }
      }
      .offset(x: offset.x, y: offset.y)
      .modifier(MockupTransformModifier(state: state, isEnabled: shouldShowMockupTransforms))

      // Crop overlay - ONLY shown during active crop editing (NOT when crop is just applied)
      // This prevents CropSolidMask from covering the gradient/wallpaper background
      if state.selectedTool == .crop && state.isCropActive {
        CropOverlayView(
          state: state,
          scale: scale,
          canvasBounds: foregroundBounds
        )
        .frame(width: foregroundWidth, height: foregroundHeight)
        .offset(x: offset.x, y: offset.y)
      }

      // Cut out overlay - strip highlight + size badge while the tool is active.
      if state.selectedTool == .cutOut && state.isCutOutActive {
        CutOutOverlayView(
          state: state,
          scale: scale,
          canvasBounds: foregroundBounds
        )
        .frame(width: foregroundWidth, height: foregroundHeight)
        .offset(x: offset.x, y: offset.y)
      }

      // Translate Area marquee while picking the area to translate.
      if state.isTranslateAreaSelecting {
        AnnotateTranslateAreaSelectionView(
          state: state,
          scale: scale,
          canvasBounds: foregroundBounds
        )
        .frame(width: foregroundWidth, height: foregroundHeight)
        .clipped()
        .offset(x: offset.x, y: offset.y)
        .transition(.opacity.animation(.easeOut(duration: 0.15)))
      }

      // AI prompt: reading veil, target marks and the agent cursor.
      AnnotateAgentOverlayView(
        agent: state.agent,
        scale: scale,
        canvasBounds: foregroundBounds,
        cornerRadius: state.effectiveCornerRadius
      )
      .frame(width: foregroundWidth, height: foregroundHeight)
      .clipped()
      .offset(x: offset.x, y: offset.y)

      // Auto Translate loading overlay (reading → translating → resolving).
      if state.isAutoTranslateRunning {
        AnnotateAutoTranslateOverlayView(
          state: state,
          scale: scale,
          canvasBounds: foregroundBounds,
          cornerRadius: state.effectiveCornerRadius
        )
        .frame(width: foregroundWidth, height: foregroundHeight)
        .clipped()
        .offset(x: offset.x, y: offset.y)
        .transition(.opacity.animation(.easeOut(duration: 0.18)))
      }
    }
    .modifier(CombineCanvasClipModifier(
      isEnabled: state.isCombineMode,
      cornerRadius: state.effectiveCornerRadius * scale
    ))
    // While a drag grows the canvas, keep the pre-gesture area where it was on
    // screen: the canvas extends toward the pointer instead of re-centring.
    .offset(x: canvasGrowthAnchorOffset.x, y: canvasGrowthAnchorOffset.y)
    .scaleEffect(state.zoomLevel)
    .offset(x: state.panOffset.width, y: state.panOffset.height)
    // AppKit conversion exposes the layout transform, not a Core Animation
    // presentation transform. Apply zoom atomically so a pointer cannot be
    // mapped through a completed transform while pixels are mid-animation.
    .animation(nil, value: state.zoomLevel)
    .onAppear {
      state.updateViewportMetrics(
        containerSize: viewportMetrics.containerSize,
        baseCanvasSize: viewportMetrics.baseCanvasSize,
        fitScale: viewportMetrics.fitScale
      )
    }
    .onChange(of: viewportMetrics) { newMetrics in
      guard !isLiveExpanding else { return }
      state.updateViewportMetrics(
        containerSize: newMetrics.containerSize,
        baseCanvasSize: newMetrics.baseCanvasSize,
        fitScale: newMetrics.fitScale
      )
    }
    .onChange(of: isLiveExpanding) { expanding in
      guard !expanding else { return }
      state.updateViewportMetrics(
        containerSize: viewportMetrics.containerSize,
        baseCanvasSize: viewportMetrics.baseCanvasSize,
        fitScale: viewportMetrics.fitScale
      )
    }
  }

  private func cropWorkspaceBounds(for imageBounds: CGRect, availableSize: CGSize, scale: CGFloat) -> CGRect {
    let normalizedScale = max(scale, 0.0001)
    let minimumZoom = max(AnnotateState.minimumZoomLevel, 0.0001)
    let visibleWidthAtMinimumZoom = availableSize.width / (normalizedScale * minimumZoom)
    let visibleHeightAtMinimumZoom = availableSize.height / (normalizedScale * minimumZoom)
    let workspaceWidth = max(imageBounds.width * 3, visibleWidthAtMinimumZoom)
    let workspaceHeight = max(imageBounds.height * 3, visibleHeightAtMinimumZoom)

    return CGRect(
      x: imageBounds.midX - workspaceWidth / 2,
      y: imageBounds.midY - workspaceHeight / 2,
      width: workspaceWidth,
      height: workspaceHeight
    ).standardized
  }

  // MARK: - Background Layer

  @ViewBuilder
  private func backgroundLayer(width: CGFloat, height: CGFloat) -> some View {
    let currentShadowIntensity = state.effectiveShadowIntensity

    switch state.backgroundStyle {
    case .none:
      EmptyView()

    case .gradient(let preset):
      Rectangle()
        .fill(LinearGradient(
          colors: preset.colors,
          startPoint: .topLeading,
          endPoint: .bottomTrailing
        ))
        .frame(width: width, height: height)
        .shadow(
          color: currentShadowIntensity > 0 ? .black.opacity(currentShadowIntensity) : .clear,
          radius: currentShadowIntensity > 0 ? 20 : 0,
          x: 0,
          y: currentShadowIntensity > 0 ? 10 : 0
        )

    case .wallpaper(let url):
      // Check if this is a preset wallpaper
      if url.scheme == "preset", let presetName = url.host,
         let preset = WallpaperPreset(rawValue: presetName) {
        Rectangle()
          .fill(preset.gradient)
          .frame(width: width, height: height)
          .shadow(
            color: currentShadowIntensity > 0 ? .black.opacity(currentShadowIntensity) : .clear,
            radius: currentShadowIntensity > 0 ? 20 : 0,
            x: 0,
            y: currentShadowIntensity > 0 ? 10 : 0
          )
      } else {
        wallpaperLayer(url: url, width: width, height: height)
      }

    case .blurred(let url):
      if url.scheme == "preset" {
        EmptyView()
      } else {
        wallpaperLayer(url: url, width: width, height: height, forceBlurred: true)
      }

    case .solidColor(let color):
      solidColorLayer(color, width: width, height: height)
        .shadow(
          color: currentShadowIntensity > 0 ? .black.opacity(currentShadowIntensity) : .clear,
          radius: currentShadowIntensity > 0 ? 20 : 0,
          x: 0,
          y: currentShadowIntensity > 0 ? 10 : 0
        )
    }
  }

  @ViewBuilder
  private func wallpaperLayer(
    url: URL,
    width: CGFloat,
    height: CGFloat,
    forceBlurred: Bool = false
  ) -> some View {
    let shouldBlur = forceBlurred || state.isBlurredBackgroundEffectActive

    if shouldBlur, let nsImage = state.cachedBlurredBackgroundImage(for: url) {
      blurredImageLayer(nsImage, width: width, height: height, appliesLiveEffect: false)
    } else if shouldBlur, let nsImage = state.cachedBackgroundImage(for: url) {
      blurredImageLayer(nsImage, width: width, height: height, appliesLiveEffect: true)
    } else if let nsImage = state.cachedBackgroundImage(for: url) {
      Image(nsImage: nsImage)
        .resizable()
        .aspectRatio(contentMode: .fill)
        .frame(width: width, height: height)
        .clipped()
    }
  }

  private func solidColorLayer(
    _ color: Color,
    width: CGFloat,
    height: CGFloat
  ) -> some View {
    let effect = state.isBlurredBackgroundEffectActive ? state.blurredBackgroundEffect : nil
    return Rectangle()
      .fill(color)
      .frame(width: width, height: height)
      .brightness(effect?.brightness ?? 0)
      .overlay((effect?.tintColor ?? .clear).opacity(effect?.tintOpacity ?? 0))
  }

  @ViewBuilder
  private func blurredImageLayer(
    _ nsImage: NSImage,
    width: CGFloat,
    height: CGFloat,
    appliesLiveEffect: Bool
  ) -> some View {
    let effect = state.blurredBackgroundEffect

    if appliesLiveEffect {
      Image(nsImage: nsImage)
        .resizable()
        .aspectRatio(contentMode: .fill)
        .frame(width: width, height: height)
        .blur(radius: effect.blurRadius)
        .saturation(effect.saturation)
        .brightness(effect.brightness)
        .overlay(effect.tintColor.opacity(effect.tintOpacity))
        .clipped()
        .drawingGroup() // Rasterize live blur/color filter chain to Metal texture
    } else {
      Image(nsImage: nsImage)
        .resizable()
        .aspectRatio(contentMode: .fill)
        .frame(width: width, height: height)
        .overlay(effect.tintColor.opacity(effect.tintOpacity))
        .clipped()
    }
  }

  // MARK: - Image Layer

  @ViewBuilder
  private func sourceImageLayer(visibleBounds: CGRect, scale: CGFloat) -> some View {
    let currentCornerRadius = state.effectiveCornerRadius
    let currentShadowIntensity = state.effectiveShadowIntensity
    let imageBounds = state.sourceImageBounds
    let imageOffset = displayOffset(for: imageBounds, in: visibleBounds, scale: scale)

    if let sourceImage = state.effectiveSourceImage {
      let showsShadow = state.backgroundStyle != .none && currentShadowIntensity > 0
      Image(nsImage: sourceImage)
        .resizable()
        .interpolation(.high)
        .aspectRatio(contentMode: .fit)
        .frame(width: imageBounds.width * scale, height: imageBounds.height * scale)
        .offset(x: imageOffset.x, y: imageOffset.y)
        .frame(width: visibleBounds.width * scale, height: visibleBounds.height * scale)
        .clipped()
        .clipShape(RoundedRectangle(cornerRadius: currentCornerRadius, style: .continuous))
        .shadow(
          color: showsShadow ? .black.opacity(currentShadowIntensity) : .clear,
          radius: showsShadow ? AnnotateCanvasDefaults.shadowRadius : 0,
          x: showsShadow ? AnnotateCanvasDefaults.shadowOffsetX : 0,
          y: showsShadow ? AnnotateCanvasDefaults.shadowOffsetY : 0
        )
    }
  }

  private func displayOffset(for contentBounds: CGRect, in visibleBounds: CGRect, scale: CGFloat) -> CGPoint {
    return CGPoint(
      x: (contentBounds.midX - visibleBounds.midX) * scale,
      y: (visibleBounds.midY - contentBounds.midY) * scale
    )
  }

  // MARK: - Drag and Drop

  // MARK: - Keyboard Shortcuts

  /// Handle tool switching keyboard shortcuts (macOS 13+ compatible)
  private func handleToolShortcutChar(_ char: Character) {
    // Skip if no image loaded
    guard state.hasImage else { return }

    let lowered = Character(String(char).lowercased())

    // Crop mode owns `A` (auto-crop to content) even if the user bound it to a
    // tool — mirrors the keyDown path in AnnotateCanvasDrawingView.
    if state.isCropInteractionActive, lowered == "a" {
      Task { @MainActor in
        await state.autoCropToContent()
      }
      return
    }

    // Look up tool for this key
    guard let tool = AnnotateShortcutManager.shared.tool(for: lowered) else { return }

    if tool == .crop {
      state.beginCropInteraction()
    } else if tool == .cutOut {
      state.beginCutOutInteraction()
    } else {
      // Commit any active text edit before switching
      if state.editingTextAnnotationId != nil {
        state.commitTextEditing()
      }

      // Deselect active annotation when switching tools
      state.selectedAnnotationId = nil
      state.activateTool(tool)
    }
  }

  /// Handle dropped image files. With a combine `target` (Auto Stitch) the first image
  /// goes there and later ones chain after it along the same edge, in drop order.
  private func handleDrop(providers: [NSItemProvider], target: CombineDropTarget?) -> Bool {
    let batch = AnnotateDropBatch()
    var acceptedIndexes = IndexSet()
    for (index, provider) in providers.enumerated() {
      batch.pending += 1
      let didAccept = AnnotateImageDropLoader.load(from: provider) { droppedImage in
        Task { @MainActor in
          batch.finish(index: index, image: droppedImage)
        }
      }
      if didAccept {
        acceptedIndexes.insert(index)
        // Without a positional target keep the original one-image-per-drop behaviour.
        if target == nil { break }
      } else {
        batch.pending -= 1
      }
    }

    guard !acceptedIndexes.isEmpty else {
      showError("Unsupported file type")
      return false
    }
    QuickAccessFileDrag.current?.reportAccepted(acceptedIndexes)

    batch.onComplete = { images, didFail in
      let placement = AnnotateDropPlacement(target: target)
      for droppedImage in images {
        let hadImage = state.hasImage
        let layerID = state.importImage(
          droppedImage.image,
          sourceData: droppedImage.data,
          at: hadImage ? placement.next : nil
        )
        if hadImage, layerID == nil {
          showError("Failed to import image")
        }
        placement.advance(after: layerID)
      }
      if didFail {
        showError("Failed to load image data")
      }
    }
    return true
  }

  /// Validate file is a supported image format
  static func isValidImageFile(url: URL) -> Bool {
    guard let type = UTType(filenameExtension: url.pathExtension) else {
      return false
    }
    return supportedImageTypes.contains { type.conforms(to: $0) }
  }
}

/// Collects asynchronously loaded drop images and hands them over in provider order once
/// every load has finished, so a multi-file drop keeps the order the files were dragged in.
@MainActor
private final class AnnotateDropBatch {
  var pending = 0
  var onComplete: (([AnnotateDroppedImage], Bool) -> Void)? {
    didSet { completeIfReady() }
  }
  private var loaded: [Int: AnnotateDroppedImage] = [:]
  private var didFail = false

  func finish(index: Int, image: AnnotateDroppedImage?) {
    if let image {
      loaded[index] = image
    } else {
      didFail = true
    }
    pending -= 1
    completeIfReady()
  }

  private func completeIfReady() {
    guard pending == 0, let onComplete else { return }
    self.onComplete = nil
    onComplete(loaded.keys.sorted().compactMap { loaded[$0] }, didFail)
  }
}

/// Chains a multi-image drop: the first image lands on the drop target, each later one
/// lands on the same side of the previous image, so the batch extends outward.
@MainActor
private final class AnnotateDropPlacement {
  private(set) var next: CombineDropTarget?

  init(target: CombineDropTarget?) {
    next = target
  }

  func advance(after layerID: UUID?) {
    guard let layerID, let current = next else { return }
    switch current {
    case .stitch(_, let edge):
      next = .stitch(anchor: layerID, edge: edge)
    case .overlay(let point):
      next = .overlay(at: CGPoint(x: point.x + 24, y: point.y - 24))
    }
  }
}

/// Drop handling for the editor canvas. While an image hovers it publishes where the drop
/// would land so the canvas can preview it.
private struct AnnotateCanvasDropDelegate: DropDelegate {
  let state: AnnotateState
  let bridge: CanvasInteractionBridge
  @Binding var isDragOver: Bool
  let performDrop: ([NSItemProvider], CombineDropTarget?) -> Bool

  private static let acceptedTypes: [UTType] = [.fileURL, .image]

  func validateDrop(info: DropInfo) -> Bool {
    info.hasItemsConforming(to: Self.acceptedTypes)
  }

  func dropEntered(info _: DropInfo) {
    isDragOver = true
    state.beginExternalCombineDrop(at: currentCanvasPoint())
  }

  func dropUpdated(info _: DropInfo) -> DropProposal? {
    state.updateExternalCombineDrop(at: currentCanvasPoint())
    return DropProposal(operation: .copy)
  }

  func dropExited(info _: DropInfo) {
    isDragOver = false
    state.endExternalCombineDrop()
  }

  func performDrop(info: DropInfo) -> Bool {
    isDragOver = false
    let target = currentCanvasPoint().flatMap { state.resolveCombineDrop(at: $0) }
    state.endExternalCombineDrop()
    return performDrop(info.itemProviders(for: Self.acceptedTypes), target)
  }

  /// DropInfo.location is in SwiftUI space; the canvas maps the live cursor through its
  /// own AppKit transform instead, which already includes zoom, pan and fit scale.
  private func currentCanvasPoint() -> CGPoint? {
    guard state.supportsPositionalCombineDrop else { return nil }
    return bridge.drawingCanvas?.canvasPoint(forScreenLocation: NSEvent.mouseLocation)
  }
}

private struct CombineCanvasClipModifier: ViewModifier {
  let isEnabled: Bool
  let cornerRadius: CGFloat

  @ViewBuilder
  func body(content: Content) -> some View {
    if isEnabled {
      content.clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
    } else {
      content
    }
  }
}



// MARK: - Focus Effect Disabled Modifier (macOS 13 compat)

/// Wraps `.focusEffectDisabled()` which is only available on macOS 14+
private struct FocusEffectDisabledModifier: ViewModifier {
  func body(content: Content) -> some View {
    if #available(macOS 14.0, *) {
      content.focusEffectDisabled()
    } else {
      content
    }
  }
}

// MARK: - Key Event Handler (macOS 13 compat, replaces .onKeyPress)

/// NSViewRepresentable that intercepts keyboard events via AppKit for macOS 13 compatibility
struct KeyEventHandlerView: NSViewRepresentable {
  let onKey: (Character) -> Void

  func makeNSView(context: Context) -> KeyEventNSView {
    KeyEventNSView(onKey: onKey)
  }

  func updateNSView(_ nsView: KeyEventNSView, context: Context) {
    nsView.onKey = onKey
  }
}

final class KeyEventNSView: NSView {
  var onKey: (Character) -> Void
  private var windowObserver: NSObjectProtocol?

  init(onKey: @escaping (Character) -> Void) {
    self.onKey = onKey
    super.init(frame: .zero)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  override var acceptsFirstResponder: Bool { true }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    // Remove old observer
    if let obs = windowObserver {
      NotificationCenter.default.removeObserver(obs)
      windowObserver = nil
    }

    guard let window = window else { return }

    // Grab first responder on initial attach
    DispatchQueue.main.async { [weak self] in
      self?.window?.makeFirstResponder(self)
    }

    // Watch for first responder changes — reclaim when focus goes
    // to a generic view (not DrawingCanvasNSView or text editor)
    windowObserver = NotificationCenter.default.addObserver(
      forName: NSWindow.didUpdateNotification,
      object: window,
      queue: .main
    ) { [weak self] _ in
      self?.reclaimFirstResponderIfNeeded()
    }
  }

  /// Reclaim first responder if no important view holds it
  private func reclaimFirstResponderIfNeeded() {
    guard let window = window else { return }
    let current = window.firstResponder

    // Already the first responder — nothing to do
    if current === self { return }

    // DrawingCanvasNSView has focus — it handles shortcuts too, leave it
    if current is DrawingCanvasNSView { return }

    // A text view has focus (e.g. TextEditor) — leave it for typing
    if current is NSTextView { return }

    // Generic view has focus (e.g. clicked empty area) — reclaim
    window.makeFirstResponder(self)
  }

  override func keyDown(with event: NSEvent) {
    // Bare keys only — ⌘ combos are handled by AnnotateWindow.performKeyEquivalent.
    guard !event.modifierFlags.contains(.command),
          let chars = event.charactersIgnoringModifiers, let char = chars.first else {
      super.keyDown(with: event)
      return
    }
    onKey(char)
  }

  deinit {
    if let obs = windowObserver {
      NotificationCenter.default.removeObserver(obs)
    }
  }
}
