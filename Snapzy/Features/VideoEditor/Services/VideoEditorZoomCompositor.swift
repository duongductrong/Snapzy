//
//  VideoEditorZoomCompositor.swift
//  Snapzy
//
//  Applies zoom effects to video during export using AVVideoComposition
//

import AVFoundation
import CoreImage
import CoreVideo
import SwiftUI

/// Compositor that applies zoom effects during video export
nonisolated class ZoomCompositor {
  // MARK: - Properties

  private let zooms: [ZoomSegment]
  private let autoFocusPaths: [UUID: [AutoFocusCameraSample]]
  private let renderSize: CGSize
  private let frameDuration: CMTime
  private let transitionDuration: TimeInterval

  // Background properties
  private let backgroundStyle: BackgroundStyle
  private let backgroundPadding: CGFloat
  private let cornerRadius: CGFloat
  private let studioRecipe: VideoEditorStudioRecipe
  private let motionBlur: VideoEditorMotionBlurSettings
  let textOverlays: [VideoEditorTextOverlay]
  let privacyMasks: [VideoEditorPrivacyMask]
  private let exportTransitions: [VideoEditorExportTransition]
  private let blackRanges: [Range<TimeInterval>]
  let paddedRenderSize: CGSize

  // MARK: - Initialization

  init(
    zooms: [ZoomSegment],
    autoFocusPaths: [UUID: [AutoFocusCameraSample]] = [:],
    renderSize: CGSize,
    frameDuration: CMTime = CMTime(value: 1, timescale: 30),
    transitionDuration: TimeInterval = ZoomCalculator.defaultTransitionDuration,
    backgroundStyle: BackgroundStyle = .none,
    backgroundPadding: CGFloat = 0,
    cornerRadius: CGFloat = 0,
    studioRecipe: VideoEditorStudioRecipe = .empty,
    motionBlur: VideoEditorMotionBlurSettings = .disabled,
    textOverlays: [VideoEditorTextOverlay] = [],
    privacyMasks: [VideoEditorPrivacyMask] = [],
    exportTransitions: [VideoEditorExportTransition] = [],
    blackRanges: [Range<TimeInterval>] = []
  ) {
    self.zooms = zooms.filter(\.isEnabled)
    self.autoFocusPaths = autoFocusPaths
    self.renderSize = renderSize
    self.frameDuration = frameDuration
    self.transitionDuration = ZoomCalculator.clampTransitionDuration(transitionDuration)
    self.backgroundStyle = backgroundStyle
    self.backgroundPadding = backgroundPadding
    self.cornerRadius = cornerRadius
    self.studioRecipe = studioRecipe
    self.motionBlur = motionBlur
    self.privacyMasks = privacyMasks
    self.textOverlays = textOverlays
      .filter(\.isEnabled)
      .sorted { lhs, rhs in
        if lhs.trackIndex != rhs.trackIndex {
          return lhs.trackIndex < rhs.trackIndex
        }
        return lhs.startTime < rhs.startTime
      }
    self.exportTransitions = exportTransitions
    self.blackRanges = blackRanges

    // Calculate padded render size
    if backgroundStyle != .none, backgroundPadding > 0 {
      paddedRenderSize = CGSize(
        width: renderSize.width + (backgroundPadding * 2),
        height: renderSize.height + (backgroundPadding * 2)
      )
    } else {
      paddedRenderSize = renderSize
    }
  }

  // MARK: - Video Composition Creation

  /// Create a video composition that applies zoom effects.
  /// - Parameters:
  ///   - screenTrackID: The screen-recording track. Required whenever the asset carries
  ///     more than one video track (e.g. a camera sidecar), so the compositor never
  ///     mistakes an auxiliary track for the screen. `nil` keeps the legacy
  ///     single-track behaviour (first video track).
  ///   - auxiliaryTrackIDs: Extra video tracks Studio layers read, keyed by role.
  func createVideoComposition(
    for asset: AVAsset,
    timeRange: CMTimeRange,
    screenTrackID: CMPersistentTrackID? = nil,
    secondaryVideoTrackID: CMPersistentTrackID? = nil,
    auxiliaryTrackIDs: [VideoEditorStudioAuxiliaryTrack: CMPersistentTrackID] = [:]
  ) async throws -> AVMutableVideoComposition {
    print("🎬 [ZoomCompositor] Creating video composition")
    print("🎬 [ZoomCompositor] Render size: \(renderSize)")
    print("🎬 [ZoomCompositor] Time range: \(CMTimeGetSeconds(timeRange.start))s - \(CMTimeGetSeconds(timeRange.end))s")
    print("🎬 [ZoomCompositor] Zooms to apply: \(zooms.count)")

    let videoComposition = AVMutableVideoComposition()
    videoComposition.renderSize = renderSize
    videoComposition.frameDuration = frameDuration

    let videoTracks = try await asset.loadTracks(withMediaType: .video)
    let resolvedScreenTrackID = try Self.resolveScreenTrackID(
      explicit: screenTrackID,
      available: videoTracks.map(\.trackID),
      auxiliary: Array(auxiliaryTrackIDs.values)
    )
    print("🎬 [ZoomCompositor] Video track ID: \(resolvedScreenTrackID)")

    // Create instruction covering the entire time range
    let frameDurationSeconds = CMTimeGetSeconds(frameDuration)
    let resolvedFrameDuration = frameDurationSeconds.isFinite && frameDurationSeconds > 0
      ? frameDurationSeconds
      : (1.0 / 30.0)
    let instruction = ZoomVideoCompositionInstruction(
      timeRange: timeRange,
      zooms: zooms,
      autoFocusPaths: autoFocusPaths,
      trackID: resolvedScreenTrackID,
      secondaryVideoTrackID: secondaryVideoTrackID,
      renderSize: renderSize,
      transitionDuration: transitionDuration,
      backgroundStyle: backgroundStyle,
      backgroundPadding: backgroundPadding,
      cornerRadius: cornerRadius,
      paddedRenderSize: paddedRenderSize,
      studioRecipe: studioRecipe,
      auxiliaryTrackIDs: auxiliaryTrackIDs,
      motionBlur: motionBlur,
      frameDurationSeconds: resolvedFrameDuration,
      textOverlays: textOverlays,
      privacyMasks: privacyMasks,
      exportTransitions: exportTransitions,
      blackRanges: blackRanges
    )
    print("🎬 [ZoomCompositor] Created instruction with trackID: \(resolvedScreenTrackID)")

    videoComposition.instructions = [instruction]
    videoComposition.customVideoCompositorClass = ZoomVideoCompositorClass.self
    print("🎬 [ZoomCompositor] Set custom compositor class: ZoomVideoCompositorClass")

    return videoComposition
  }

  /// Picks the screen track. With auxiliary tracks present the caller must name the
  /// screen track explicitly; "first video track" is only safe for single-track assets.
  nonisolated static func resolveScreenTrackID(
    explicit: CMPersistentTrackID?,
    available: [CMPersistentTrackID],
    auxiliary: [CMPersistentTrackID]
  ) throws -> CMPersistentTrackID {
    if let explicit {
      guard available.contains(explicit), !auxiliary.contains(explicit) else {
        DiagnosticLogger.shared.log(.error, .export, "Zoom compositor screen track missing", context: [
          "expectedTrackID": "\(explicit)",
          "availableTrackCount": "\(available.count)",
        ])
        throw ZoomCompositorError.trackMismatch(expected: explicit, available: available)
      }
      return explicit
    }
    guard auxiliary.isEmpty else {
      throw ZoomCompositorError.trackMismatch(expected: kCMPersistentTrackID_Invalid, available: available)
    }
    guard let first = available.first else {
      print("❌ [ZoomCompositor] ERROR: No video track found")
      DiagnosticLogger.shared.log(.error, .export, "Zoom compositor failed; source video track missing")
      throw ZoomCompositorError.noVideoTrack
    }
    return first
  }

  // MARK: - Errors

  enum ZoomCompositorError: Error, LocalizedError {
    case noVideoTrack
    case compositionFailed
    case trackMismatch(expected: CMPersistentTrackID, available: [CMPersistentTrackID])

    var errorDescription: String? {
      switch self {
      case .noVideoTrack:
        L10n.ZoomCompositor.noVideoTrack
      case .compositionFailed:
        L10n.ZoomCompositor.compositionFailed
      case .trackMismatch(let expected, let available):
        L10n.ZoomCompositor.trackMismatch(
          String(expected),
          available.map(String.init(describing:)).joined(separator: ", ")
        )
      }
    }
  }
}

// MARK: - Custom Video Composition Instruction

nonisolated class ZoomVideoCompositionInstruction: NSObject, AVVideoCompositionInstructionProtocol {
  let timeRange: CMTimeRange
  let zooms: [ZoomSegment]
  let autoFocusPaths: [UUID: [AutoFocusCameraSample]]
  let trackID: CMPersistentTrackID
  let secondaryVideoTrackID: CMPersistentTrackID?
  let renderSize: CGSize
  let transitionDuration: TimeInterval
  let backgroundStyle: BackgroundStyle
  let hasBackground: Bool
  let backgroundPadding: CGFloat
  let cornerRadius: CGFloat
  let paddedRenderSize: CGSize
  let studioRecipe: VideoEditorStudioRecipe
  /// Auxiliary video tracks (camera sidecar, ...) Studio layers read. Never used as a
  /// stand-in for the screen track.
  let auxiliaryTrackIDs: [VideoEditorStudioAuxiliaryTrack: CMPersistentTrackID]
  let motionBlur: VideoEditorMotionBlurSettings
  let frameDurationSeconds: TimeInterval
  let textOverlays: [VideoEditorTextOverlay]
  let privacyMasks: [VideoEditorPrivacyMask]
  let exportTransitions: [VideoEditorExportTransition]
  /// Output times without video: gaps between clips and audio past the last frame. A track
  /// holds its last frame there, so these cannot be told from the source frames.
  let blackRanges: [Range<TimeInterval>]

  var enablePostProcessing: Bool {
    true
  }

  var containsTweening: Bool {
    true
  }

  var requiredSourceTrackIDs: [NSValue]? {
    // Must return NSNumber (which is a subclass of NSValue) for track IDs
    // AVFoundation calls intValue on these objects. Screen track(s) first.
    var ids: [CMPersistentTrackID] = [trackID]
    if let secondaryVideoTrackID, secondaryVideoTrackID != trackID {
      ids.append(secondaryVideoTrackID)
    }
    let auxiliary = auxiliaryTrackIDs
      .sorted { $0.key.rawValue < $1.key.rawValue }
      .map(\.value)
      .filter { !ids.contains($0) }
    return (ids + auxiliary).map { NSNumber(value: $0) }
  }

  /// Layers draw something, so the compositor must not pass frames through untouched.
  var hasStudioLayers: Bool {
    studioRecipe.hasActiveLayers
  }

  var hasTextOverlays: Bool {
    !textOverlays.isEmpty
  }

  var hasTransitions: Bool {
    !exportTransitions.isEmpty
  }

  var passthroughTrackID: CMPersistentTrackID {
    kCMPersistentTrackID_Invalid
  }

  init(
    timeRange: CMTimeRange,
    zooms: [ZoomSegment],
    autoFocusPaths: [UUID: [AutoFocusCameraSample]],
    trackID: CMPersistentTrackID,
    secondaryVideoTrackID: CMPersistentTrackID? = nil,
    renderSize: CGSize,
    transitionDuration: TimeInterval,
    backgroundStyle: BackgroundStyle = .none,
    backgroundPadding: CGFloat = 0,
    cornerRadius: CGFloat = 0,
    paddedRenderSize: CGSize? = nil,
    studioRecipe: VideoEditorStudioRecipe = .empty,
    auxiliaryTrackIDs: [VideoEditorStudioAuxiliaryTrack: CMPersistentTrackID] = [:],
    motionBlur: VideoEditorMotionBlurSettings = .disabled,
    frameDurationSeconds: TimeInterval = 1.0 / 30.0,
    textOverlays: [VideoEditorTextOverlay] = [],
    privacyMasks: [VideoEditorPrivacyMask] = [],
    exportTransitions: [VideoEditorExportTransition] = [],
    blackRanges: [Range<TimeInterval>] = []
  ) {
    self.timeRange = timeRange
    self.zooms = zooms
    self.autoFocusPaths = autoFocusPaths
    self.trackID = trackID
    self.secondaryVideoTrackID = secondaryVideoTrackID
    self.renderSize = renderSize
    self.transitionDuration = transitionDuration
    self.backgroundStyle = backgroundStyle
    switch backgroundStyle {
    case .none:
      hasBackground = false
    default:
      hasBackground = backgroundPadding > 0
    }
    self.backgroundPadding = backgroundPadding
    self.cornerRadius = cornerRadius
    self.paddedRenderSize = paddedRenderSize ?? renderSize
    self.studioRecipe = studioRecipe
    self.auxiliaryTrackIDs = auxiliaryTrackIDs
    self.motionBlur = motionBlur
    self.frameDurationSeconds = frameDurationSeconds
    self.textOverlays = textOverlays
    self.privacyMasks = privacyMasks
    self.exportTransitions = exportTransitions
    self.blackRanges = blackRanges
    super.init()
  }
}

// MARK: - Custom Video Compositor

nonisolated class ZoomVideoCompositorClass: NSObject, AVVideoCompositing {
  private let minimumRenderableZoomLevel: CGFloat = 1.0001
  private var cachedBlackFrame: CVPixelBuffer?

  private func blackFrame(size: CGSize) -> CVPixelBuffer? {
    let width = Int(size.width.rounded())
    let height = Int(size.height.rounded())
    if let cachedBlackFrame, CVPixelBufferGetWidth(cachedBlackFrame) == width,
       CVPixelBufferGetHeight(cachedBlackFrame) == height {
      return cachedBlackFrame
    }
    var buffer: CVPixelBuffer?
    CVPixelBufferCreate(
      nil, width, height, kCVPixelFormatType_32BGRA,
      requiredPixelBufferAttributesForRenderContext as CFDictionary, &buffer
    )
    guard let buffer else { return nil }
    ciContext.render(
      CIImage(color: .black).cropped(to: CGRect(x: 0, y: 0, width: width, height: height)),
      to: buffer
    )
    cachedBlackFrame = buffer
    return buffer
  }

  /// Required properties
  var sourcePixelBufferAttributes: [String: any Sendable]? {
    [
      kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
      kCVPixelBufferMetalCompatibilityKey as String: true,
    ]
  }

  var requiredPixelBufferAttributesForRenderContext: [String: any Sendable] {
    [
      kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
      kCVPixelBufferMetalCompatibilityKey as String: true,
    ]
  }

  var supportsWideColorSourceFrames: Bool {
    false
  }

  var supportsHDRSourceFrames: Bool {
    false
  }

  private var renderContext: AVVideoCompositionRenderContext?
  private let ciContext = CIContext(options: [.useSoftwareRenderer: false])
  private let queue = DispatchQueue(label: "com.trongduong.snapzy.zoomcompositor")

  // Wallpaper cache to avoid loading from disk on every frame
  private var cachedWallpaperURL: URL?
  private var cachedWallpaperSize: CGSize?
  private var cachedScaledWallpaper: CIImage?

  // Blurred wallpaper cache
  private var cachedBlurredURL: URL?
  private var cachedBlurredSize: CGSize?
  private var cachedBlurredWallpaper: CIImage?

  private struct CornerMaskKey: Equatable {
    let cornerRadius: CGFloat
    let roundedRect: CGRect
    let canvasSize: CGSize
  }

  private var cachedCornerMask: (key: CornerMaskKey, image: CIImage)?

  /// Precomputed CoreText layouts + byte-budgeted LRU cache of rasterized text overlay pills so
  /// export evaluates `VideoEditorCaptionLayout.make` once per overlay and bounds RGBA memory.
  private var cachedTextOverlayLayouts: [
    VideoEditorTextOverlayRenderer.LayoutCacheKey: (layout: VideoEditorCaptionLayout, generation: UInt64)
  ] = [:]
  private var cachedTextOverlayImages: [
    VideoEditorTextOverlayRenderer.CacheKey: (image: CIImage, byteCost: Int, generation: UInt64)
  ] = [:]
  private var cachedTextOverlayTotalBytes: Int = 0
  private var textOverlayCacheGeneration: UInt64 = 0
  private let maxCachedTextOverlayImages = 64
  private let maxCachedTextOverlayBytes = VideoEditorCaptionImageCache.defaultMaxBytes

  // MARK: - AVVideoCompositing Protocol

  func renderContextChanged(_ newRenderContext: AVVideoCompositionRenderContext) {
    queue.sync {
      renderContext = newRenderContext
      // Clear wallpaper & text overlay caches if size changed to ensure correct scaling
      if cachedWallpaperSize != newRenderContext.size {
        cachedScaledWallpaper = nil
        cachedBlurredWallpaper = nil
        cachedCornerMask = nil
        cachedTextOverlayLayouts.removeAll()
        cachedTextOverlayImages.removeAll()
        cachedTextOverlayTotalBytes = 0
      }
      print("🎥 [Compositor] Render context changed - size: \(newRenderContext.size)")
    }
  }

  func startRequest(_ request: AVAsynchronousVideoCompositionRequest) {
    queue.async { [weak self] in
      self?.processRequest(request)
    }
  }

  func cancelAllPendingVideoCompositionRequests() {
    // Drain in-flight work on the serial queue so every queued request finishes
    // before CoreMedia tears down the render context.
    queue.sync {}
  }

  /// Renders a passthrough source frame into an exclusively owned output buffer from
  /// `renderContext` so downstream CoreMedia/VideoToolbox output conformance never
  /// shares or races on the upstream decoder's `CVPixelBuffer` attachments.
  private func finishPassthrough(
    _ sourceBuffer: CVPixelBuffer,
    for request: AVAsynchronousVideoCompositionRequest
  ) {
    if let outputBuffer = renderContext?.newPixelBuffer(),
       CVPixelBufferGetWidth(outputBuffer) == CVPixelBufferGetWidth(sourceBuffer),
       CVPixelBufferGetHeight(outputBuffer) == CVPixelBufferGetHeight(sourceBuffer) {
      let sourceImage = CIImage(cvPixelBuffer: sourceBuffer)
      ciContext.render(sourceImage, to: outputBuffer)
      request.finish(withComposedVideoFrame: outputBuffer)
      return
    }
    request.finish(withComposedVideoFrame: sourceBuffer)
  }

  // MARK: - Frame Processing

  private var frameCount = 0

  private func processRequest(_ request: AVAsynchronousVideoCompositionRequest) {
    frameCount += 1
    let currentTime = CMTimeGetSeconds(request.compositionTime)

    guard let instruction = request.videoCompositionInstruction as? ZoomVideoCompositionInstruction else {
      print("❌ [Compositor] Frame \(frameCount): Invalid instruction type")
      DiagnosticLogger.shared.log(
        .error,
        .export,
        "Zoom compositor request failed; invalid instruction type",
        context: ["frame": "\(frameCount)"]
      )
      request.finish(with: ZoomCompositor.ZoomCompositorError.compositionFailed)
      return
    }

    let activeTransition = instruction.exportTransitions.first { $0.contains(currentTime) }
    var sourceBuffer: CVPixelBuffer?
    var crossfadeIncomingBuffer: CVPixelBuffer?

    let isBlack = instruction.blackRanges.contains { $0.contains(currentTime) }
    if isBlack {
      sourceBuffer = blackFrame(size: instruction.renderSize)
    } else if let activeTransition, activeTransition.style == .crossfade {
      let outgoing = request.sourceFrame(byTrackID: activeTransition.outgoingTrackID)
      let incoming = request.sourceFrame(byTrackID: activeTransition.incomingTrackID)
      if let outgoing, let incoming {
        sourceBuffer = outgoing
        crossfadeIncomingBuffer = incoming
      } else {
        sourceBuffer = outgoing ?? incoming
      }
    } else {
      sourceBuffer = request.sourceFrame(byTrackID: instruction.trackID)
      if sourceBuffer == nil, let secondaryID = instruction.secondaryVideoTrackID {
        sourceBuffer = request.sourceFrame(byTrackID: secondaryID)
      }
    }

    let needsMask = instruction.privacyMasks.contains { $0.contains(currentTime) }
    guard let sourceBuffer else {
      let availableTrackIDs = request.sourceTrackIDs.map(\.int32Value)
      let auxiliaryIDs = Set(instruction.auxiliaryTrackIDs.values)
      if let firstTrackID = availableTrackIDs.first(where: { !auxiliaryIDs.contains($0) }),
         let fallbackBuffer = request.sourceFrame(byTrackID: firstTrackID) {
        print("🔄 [Compositor] Frame \(frameCount): Using fallback trackID \(firstTrackID)")
        // A track mismatch must never publish an unfiltered sensitive frame.
        if needsMask {
          request.finish(with: ZoomCompositor.ZoomCompositorError.compositionFailed)
        } else {
          finishPassthrough(fallbackBuffer, for: request)
        }
        return
      }

      // Empty video time range (black-screen gap before/between clips or audio extending
      // past the final video frame): render a clean opaque black frame (plus any active text overlays).
      if availableTrackIDs.isEmpty || availableTrackIDs.allSatisfy({ auxiliaryIDs.contains($0) }),
         let outputBuffer = renderContext?.newPixelBuffer() {
        let canvasRect = CGRect(origin: .zero, size: instruction.paddedRenderSize)
        var blackImage = CIImage(color: .black).cropped(to: canvasRect)
        if instruction.hasTextOverlays {
          blackImage = compositeTextOverlays(
            blackImage,
            outputTime: currentTime,
            instruction: instruction
          )
        }
        ciContext.render(blackImage, to: outputBuffer)
        request.finish(withComposedVideoFrame: outputBuffer)
        return
      }

      print("❌ [Compositor] Frame \(frameCount): No source frame for trackID \(instruction.trackID)")
      print("❌ [Compositor] Available track IDs: \(availableTrackIDs)")
      DiagnosticLogger.shared.log(
        .error,
        .export,
        "Zoom compositor source frame missing",
        context: [
          "frame": "\(frameCount)",
          "expectedTrackID": "\(instruction.trackID)",
          "availableTrackCount": "\(availableTrackIDs.count)",
        ]
      )

      request.finish(with: ZoomCompositor.ZoomCompositorError.trackMismatch(
        expected: instruction.trackID,
        available: availableTrackIDs
      ))
      return
    }

    if frameCount == 1 || frameCount % 30 == 0 {
      print("🎥 [Compositor] Processing frame \(frameCount) at time \(String(format: "%.2f", currentTime))s")
    }

    let cameraState = VideoEditorAutoFocusEngine.resolvedCameraState(
      at: currentTime,
      segments: instruction.zooms,
      autoFocusPaths: instruction.autoFocusPaths,
      transitionDuration: instruction.transitionDuration
    )
    let zoomLevel = cameraState.zoomLevel
    let zoomCenter = cameraState.center
    let sourceSize = CGSize(
      width: CVPixelBufferGetWidth(sourceBuffer),
      height: CVPixelBufferGetHeight(sourceBuffer)
    )
    let shutterPlan = VideoEditorMotionBlurEngine.shutterPlan(
      at: currentTime,
      frameDuration: instruction.frameDurationSeconds,
      frameSize: sourceSize,
      segments: instruction.zooms,
      autoFocusPaths: instruction.autoFocusPaths,
      transitionDuration: instruction.transitionDuration,
      settings: instruction.motionBlur
    )
    let needsCanvasFit = abs(sourceSize.width - instruction.renderSize.width) > 0.5
      || abs(sourceSize.height - instruction.renderSize.height) > 0.5
    let hasActiveTextAtTime = instruction.hasTextOverlays
      && instruction.textOverlays.contains { $0.contains(time: currentTime) }

    // If no zoom, no active shutter motion blur, no background, no Studio layer,
    // no active transition, and no active text overlay, pass through original frame.
    if zoomLevel <= minimumRenderableZoomLevel,
       !isBlack,
       !shutterPlan.isActive,
       !instruction.hasBackground,
       !needsCanvasFit,
       !instruction.hasStudioLayers,
       !hasActiveTextAtTime,
       !needsMask,
       activeTransition == nil {
      finishPassthrough(sourceBuffer, for: request)
      return
    }

    // Apply transitions, zoom, true shutter-angle motion blur, background, Studio & text layers
    guard let outputBuffer = applyEffects(
      to: sourceBuffer,
      crossfadeIncomingBuffer: crossfadeIncomingBuffer,
      activeTransition: activeTransition,
      zoomLevel: zoomLevel,
      center: zoomCenter,
      shutterPlan: shutterPlan,
      instruction: instruction,
      outputTime: currentTime,
      auxiliaryFrames: auxiliaryFrames(for: instruction, request: request)
    ) else {
      guard !needsMask else {
        request.finish(with: ZoomCompositor.ZoomCompositorError.compositionFailed)
        return
      }
      print("❌ [Compositor] Frame \(frameCount): applyEffects returned nil, passing through")
      if frameCount == 1 || frameCount % 30 == 0 {
        DiagnosticLogger.shared.log(
          .warning,
          .export,
          "Zoom compositor effects failed; passed through source frame",
          context: ["frame": "\(frameCount)"]
        )
      }
      finishPassthrough(sourceBuffer, for: request)
      return
    }

    request.finish(withComposedVideoFrame: outputBuffer)
  }

  private func applyEffects(
    to sourceBuffer: CVPixelBuffer,
    crossfadeIncomingBuffer: CVPixelBuffer?,
    activeTransition: VideoEditorExportTransition?,
    zoomLevel: CGFloat,
    center: CGPoint,
    shutterPlan: VideoEditorMotionBlurEngine.ShutterPlan,
    instruction: ZoomVideoCompositionInstruction,
    outputTime: TimeInterval,
    auxiliaryFrames: [VideoEditorStudioAuxiliaryTrack: CVPixelBuffer]
  ) -> CVPixelBuffer? {
    // Create CIImage from source buffer
    var processedImage = CIImage(cvPixelBuffer: sourceBuffer)
    let sourceExtent = processedImage.extent

    // Blend dual-track Crossfade transition or apply Dip-to-Black curve on video frames.
    if let activeTransition {
      switch activeTransition.style {
      case .crossfade:
        if let incomingBuffer = crossfadeIncomingBuffer {
          let progress = activeTransition.progress(at: outputTime)
          var incomingImage = CIImage(cvPixelBuffer: incomingBuffer)
          if incomingImage.extent.size != sourceExtent.size,
             incomingImage.extent.width > 0,
             incomingImage.extent.height > 0 {
            let sx = sourceExtent.width / incomingImage.extent.width
            let sy = sourceExtent.height / incomingImage.extent.height
            incomingImage = incomingImage
              .transformed(by: CGAffineTransform(
                translationX: -incomingImage.extent.origin.x,
                y: -incomingImage.extent.origin.y
              ))
              .transformed(by: CGAffineTransform(scaleX: sx, y: sy))
              .transformed(by: CGAffineTransform(translationX: sourceExtent.origin.x, y: sourceExtent.origin.y))
          }
          if let alphaFilter = CIFilter(name: "CIColorMatrix") {
            alphaFilter.setValue(incomingImage, forKey: kCIInputImageKey)
            alphaFilter.setValue(CIVector(x: 0, y: 0, z: 0, w: CGFloat(progress)), forKey: "inputAVector")
            if let fadedIncoming = alphaFilter.outputImage {
              processedImage = fadedIncoming.composited(over: processedImage).cropped(to: sourceExtent)
            }
          }
        }
      case .dipToBlack:
        let dipAlpha = activeTransition.dipBlackAlpha(at: outputTime)
        if dipAlpha > 0.001 {
          let blackOverlay = CIImage(color: CIColor(red: 0, green: 0, blue: 0, alpha: CGFloat(dipAlpha)))
            .cropped(to: sourceExtent)
          processedImage = blackOverlay.composited(over: processedImage).cropped(to: sourceExtent)
        }
      case .none:
        break
      }
    }

    // Filter both sides of a dissolve together, before a zoom can move the
    // underlying pixels. Coordinates never include the background padding.
    processedImage = VideoEditorPrivacyRenderer.render(processedImage, masks: instruction.privacyMasks, at: outputTime)

    // Studio source-space layers (cursor, clicks) ride along with the screen into zoom.
    processedImage = compositeSourceSpaceLayers(
      processedImage,
      outputTime: outputTime,
      instruction: instruction,
      auxiliaryFrames: auxiliaryFrames
    )

    // True physical shutter-angle motion blur renders zoom + temporal sub-frame accumulation in one GPU pass.
    if shutterPlan.isActive {
      processedImage = VideoEditorMotionBlurEngine.renderZoomedWithShutterMotionBlur(
        sourceImage: processedImage,
        shutterPlan: shutterPlan
      )
    } else if zoomLevel > minimumRenderableZoomLevel {
      let cropRect = ZoomCalculator.calculateCropRect(
        center: center,
        zoomLevel: zoomLevel,
        frameSize: CGSize(width: sourceExtent.width, height: sourceExtent.height)
      )
      let croppedImage = processedImage.cropped(to: cropRect)
      let scaleX = sourceExtent.width / cropRect.width
      let scaleY = sourceExtent.height / cropRect.height
      processedImage = croppedImage
        .transformed(by: CGAffineTransform(translationX: -cropRect.origin.x, y: -cropRect.origin.y))
        .transformed(by: CGAffineTransform(scaleX: scaleX, y: scaleY))
    }

    let fittedRect = VideoEditorExportLayout.aspectFitRect(
      sourceSize: processedImage.extent.size,
      in: instruction.renderSize
    )
    let needsCanvasFit = abs(fittedRect.origin.x) > 0.5
      || abs(fittedRect.origin.y) > 0.5
      || abs(fittedRect.width - processedImage.extent.width) > 0.5
      || abs(fittedRect.height - processedImage.extent.height) > 0.5

    if needsCanvasFit || instruction.cornerRadius > 0 {
      processedImage = placeImageOnCanvas(
        processedImage,
        canvasSize: instruction.renderSize,
        fittedRect: fittedRect
      )
    }

    // Apply background if needed
    if instruction.hasBackground {
      // Apply corner radius to video frame if specified
      if instruction.cornerRadius > 0 {
        processedImage = applyCornerRadius(
          to: processedImage,
          cornerRadius: instruction.cornerRadius,
          roundedRect: fittedRect,
          canvasSize: instruction.renderSize
        )
      }

      // Position video in center with padding
      let translatedVideo = processedImage.transformed(
        by: CGAffineTransform(translationX: instruction.backgroundPadding, y: instruction.backgroundPadding)
      )

      // Create background
      let background = createBackgroundImage(
        style: instruction.backgroundStyle,
        size: instruction.paddedRenderSize
      )

      // Composite video over background
      processedImage = translatedVideo.composited(over: background)
    }

    // Studio canvas-space layers (camera, captions) are never zoomed.
    let padding = instruction.hasBackground ? instruction.backgroundPadding : 0
    processedImage = compositeCanvasSpaceLayers(
      processedImage,
      outputTime: outputTime,
      instruction: instruction,
      auxiliaryFrames: auxiliaryFrames,
      videoRect: fittedRect.offsetBy(dx: padding, dy: padding)
    )

    // Timeline Text / Title overlays (canvas-space, cached pills, GPU-composited).
    if instruction.hasTextOverlays {
      processedImage = compositeTextOverlays(
        processedImage,
        outputTime: outputTime,
        instruction: instruction
      )
    }

    // Create output buffer
    guard let renderContext else { return nil }
    guard let outputBuffer = renderContext.newPixelBuffer() else { return nil }

    // Render to output buffer
    ciContext.render(processedImage, to: outputBuffer)

    return outputBuffer
  }

  // MARK: - Studio Layer Hooks

  /// Draws `.source` layers on the untouched source frame, before the zoom crop.
  private func compositeSourceSpaceLayers(
    _ image: CIImage,
    outputTime: TimeInterval,
    instruction: ZoomVideoCompositionInstruction,
    auxiliaryFrames: [VideoEditorStudioAuxiliaryTrack: CVPixelBuffer]
  ) -> CIImage {
    guard instruction.hasStudioLayers else { return image }
    return instruction.studioRecipe
      .composite(
        image,
        space: .source,
        outputTime: outputTime,
        auxiliaryFrames: auxiliaryFrames,
        frameDuration: instruction.frameDurationSeconds
      )
      .cropped(to: image.extent)
  }

  /// Draws `.canvas` layers on the final canvas, after background and padding.
  private func compositeCanvasSpaceLayers(
    _ image: CIImage,
    outputTime: TimeInterval,
    instruction: ZoomVideoCompositionInstruction,
    auxiliaryFrames: [VideoEditorStudioAuxiliaryTrack: CVPixelBuffer],
    videoRect: CGRect
  ) -> CIImage {
    guard instruction.hasStudioLayers else { return image }
    let canvasRect = CGRect(origin: .zero, size: instruction.paddedRenderSize)
    let base = image.extent.isInfinite ? image.cropped(to: canvasRect) : image
    return instruction.studioRecipe
      .composite(base, space: .canvas, outputTime: outputTime, auxiliaryFrames: auxiliaryFrames, videoRect: videoRect)
      .cropped(to: canvasRect)
  }

  /// Composites active timeline Text / Title overlays over the final canvas using
  /// precomputed CoreText layouts, single-pass `motionState` evaluation, and single-entry
  /// LRU eviction so animated overlays never thrash the cache.
  private func compositeTextOverlays(
    _ image: CIImage,
    outputTime: TimeInterval,
    instruction: ZoomVideoCompositionInstruction
  ) -> CIImage {
    let canvasSize = instruction.paddedRenderSize
    let canvasRect = CGRect(origin: .zero, size: canvasSize)
    var current = image.extent.isInfinite ? image.cropped(to: canvasRect) : image
    guard canvasSize.width > 16, canvasSize.height > 16 else { return current }

    for overlay in instruction.textOverlays where overlay.contains(time: outputTime) {
      let motion = overlay.motionState(at: outputTime)
      guard motion.opacity > 0.002 else { continue }

      let trimmed = overlay.text.trimmingCharacters(in: .whitespacesAndNewlines)
      guard !trimmed.isEmpty else { continue }

      let layoutKey = VideoEditorTextOverlayRenderer.LayoutCacheKey(overlay: overlay, canvasSize: canvasSize)
      let layout: VideoEditorCaptionLayout
      if var cachedLayout = cachedTextOverlayLayouts[layoutKey] {
        textOverlayCacheGeneration &+= 1
        cachedLayout.generation = textOverlayCacheGeneration
        cachedTextOverlayLayouts[layoutKey] = cachedLayout
        layout = cachedLayout.layout
      } else {
        guard let built = VideoEditorCaptionLayout.make(
          text: trimmed,
          settings: overlay.style,
          videoSize: canvasSize
        ) else { continue }
        if cachedTextOverlayLayouts.count >= maxCachedTextOverlayImages,
           let oldestLayoutKey = cachedTextOverlayLayouts
           .min(by: { $0.value.generation < $1.value.generation })?.key {
          cachedTextOverlayLayouts.removeValue(forKey: oldestLayoutKey)
        }
        textOverlayCacheGeneration &+= 1
        cachedTextOverlayLayouts[layoutKey] = (built, textOverlayCacheGeneration)
        layout = built
      }

      let key = VideoEditorTextOverlayRenderer.CacheKey(
        layoutKey: layoutKey,
        overlay: overlay,
        layout: layout,
        motion: motion,
        outputTime: outputTime
      )
      let pill: CIImage?
      if var cached = cachedTextOverlayImages[key] {
        textOverlayCacheGeneration &+= 1
        cached.generation = textOverlayCacheGeneration
        cachedTextOverlayImages[key] = cached
        pill = cached.image
      } else {
        let rendered = VideoEditorTextOverlayRenderer.renderPillImage(
          for: overlay,
          layout: layout,
          motion: motion,
          outputTime: outputTime
        )
        if let rendered {
          let w = max(1, Int(ceil(max(1, rendered.extent.width))))
          let h = max(1, Int(ceil(max(1, rendered.extent.height))))
          let cost = max(1, w * h * 4)
          if cost <= maxCachedTextOverlayBytes {
            if let prior = cachedTextOverlayImages.removeValue(forKey: key) {
              cachedTextOverlayTotalBytes = max(0, cachedTextOverlayTotalBytes - prior.byteCost)
            }
            textOverlayCacheGeneration &+= 1
            cachedTextOverlayImages[key] = (rendered, cost, textOverlayCacheGeneration)
            cachedTextOverlayTotalBytes += cost
            while cachedTextOverlayImages.count > maxCachedTextOverlayImages
              || (cachedTextOverlayTotalBytes > maxCachedTextOverlayBytes && cachedTextOverlayImages.count > 1) {
              guard let oldest = cachedTextOverlayImages
                .min(by: { $0.value.generation < $1.value.generation })
              else { break }
              cachedTextOverlayImages.removeValue(forKey: oldest.key)
              cachedTextOverlayTotalBytes = max(0, cachedTextOverlayTotalBytes - oldest.value.byteCost)
            }
          }
        }
        pill = rendered
      }
      if let pill {
        current = VideoEditorTextOverlayRenderer.composite(
          pillImage: pill,
          onto: current,
          overlay: overlay,
          canvasSize: canvasSize,
          motion: motion
        )
      }
    }

    return current.cropped(to: canvasRect)
  }

  /// Auxiliary frames only for tracks the active layers actually need.
  private func auxiliaryFrames(
    for instruction: ZoomVideoCompositionInstruction,
    request: AVAsynchronousVideoCompositionRequest
  ) -> [VideoEditorStudioAuxiliaryTrack: CVPixelBuffer] {
    guard instruction.hasStudioLayers else { return [:] }
    var frames: [VideoEditorStudioAuxiliaryTrack: CVPixelBuffer] = [:]
    for role in instruction.studioRecipe.requiredAuxiliaryTracks {
      guard let trackID = instruction.auxiliaryTrackIDs[role],
            let frame = request.sourceFrame(byTrackID: trackID) else { continue }
      frames[role] = frame
    }
    return frames
  }

  /// Apply corner radius mask to a CIImage
  private func applyCornerRadius(
    to image: CIImage,
    cornerRadius: CGFloat,
    roundedRect: CGRect,
    canvasSize: CGSize
  ) -> CIImage {
    let extent = CGRect(origin: .zero, size: canvasSize)
    guard let maskImage = cornerMask(
      cornerRadius: cornerRadius, roundedRect: roundedRect, canvasSize: canvasSize
    ) else {
      return image
    }

    // Use CIBlendWithAlphaMask to apply the rounded corner mask
    guard let blendFilter = CIFilter(name: "CIBlendWithAlphaMask") else {
      return image
    }

    // Create transparent background for masking
    let transparentBackground = CIImage(color: .clear).cropped(to: extent)

    blendFilter.setValue(image, forKey: kCIInputImageKey)
    blendFilter.setValue(transparentBackground, forKey: kCIInputBackgroundImageKey)
    blendFilter.setValue(maskImage, forKey: kCIInputMaskImageKey)

    return blendFilter.outputImage ?? image
  }

  /// The white rounded rectangle, drawn once and reused for every frame of the same size.
  /// Core Image keeps each bitmap it is given, so a new one per frame added gigabytes.
  private func cornerMask(cornerRadius: CGFloat, roundedRect: CGRect, canvasSize: CGSize) -> CIImage? {
    let key = CornerMaskKey(cornerRadius: cornerRadius, roundedRect: roundedRect, canvasSize: canvasSize)
    if let cachedCornerMask, cachedCornerMask.key == key { return cachedCornerMask.image }

    guard let cgContext = CGContext(
      data: nil,
      width: Int(canvasSize.width),
      height: Int(canvasSize.height),
      bitsPerComponent: 8,
      bytesPerRow: Int(canvasSize.width) * 4,
      space: CGColorSpaceCreateDeviceRGB(),
      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ) else {
      return nil
    }

    // Scale corner radius to the displayed video frame, not the whole canvas.
    let scaleFactor = min(roundedRect.width, roundedRect.height) / min(canvasSize.width, canvasSize.height)
    // Clamp corner radius to prevent visual artifacts (max = half of smaller dimension)
    let radius = min(cornerRadius * scaleFactor, min(roundedRect.width, roundedRect.height) / 2)

    cgContext.setFillColor(CGColor.white)
    cgContext.addPath(CGPath(roundedRect: roundedRect, cornerWidth: radius, cornerHeight: radius, transform: nil))
    cgContext.fillPath()

    guard let mask = cgContext.makeImage() else { return nil }
    let image = CIImage(cgImage: mask)
    cachedCornerMask = (key, image)
    return image
  }

  private func placeImageOnCanvas(_ image: CIImage, canvasSize: CGSize, fittedRect: CGRect) -> CIImage {
    let normalized = image.transformed(
      by: CGAffineTransform(translationX: -image.extent.origin.x, y: -image.extent.origin.y)
    )
    let scale = min(
      fittedRect.width / max(image.extent.width, 1),
      fittedRect.height / max(image.extent.height, 1)
    )
    let transformed = normalized
      .transformed(by: CGAffineTransform(scaleX: scale, y: scale))
      .transformed(by: CGAffineTransform(translationX: fittedRect.origin.x, y: fittedRect.origin.y))

    let canvasRect = CGRect(origin: .zero, size: canvasSize)
    let clearCanvas = CIImage(color: .clear).cropped(to: canvasRect)
    return transformed.composited(over: clearCanvas).cropped(to: canvasRect)
  }

  private func createBackgroundImage(style: BackgroundStyle, size: CGSize) -> CIImage {
    let rect = CGRect(origin: .zero, size: size)

    switch style {
    case .none:
      return CIImage(color: .clear).cropped(to: rect)

    case .gradient(let preset):
      // Create gradient using CILinearGradient filter
      guard let filter = CIFilter(name: "CILinearGradient") else {
        return CIImage(color: .black).cropped(to: rect)
      }
      filter.setValue(CIVector(x: 0, y: size.height), forKey: "inputPoint0")
      filter.setValue(CIVector(x: size.width, y: 0), forKey: "inputPoint1")

      // Convert SwiftUI colors to CIColor
      let color0 = CIColor(color: NSColor(preset.colors[0])) ?? CIColor.black
      let color1 = CIColor(color: NSColor(preset.colors[1])) ?? CIColor.white
      filter.setValue(color0, forKey: "inputColor0")
      filter.setValue(color1, forKey: "inputColor1")

      return filter.outputImage?.cropped(to: rect) ?? CIImage(color: .black).cropped(to: rect)

    case .solidColor(let color):
      let ciColor = CIColor(color: NSColor(color)) ?? CIColor.white
      return CIImage(color: ciColor).cropped(to: rect)

    case .wallpaper(let url):
      // Check if we have a cached version for this URL and size
      if let cached = cachedScaledWallpaper,
         cachedWallpaperURL == url,
         cachedWallpaperSize == size {
        return cached
      }

      // Load and cache the wallpaper
      guard let image = loadWallpaperImage(from: url) else {
        return CIImage(color: .black).cropped(to: rect)
      }
      let scaled = scaleToFill(image: image, targetSize: size)

      // Store in cache
      cachedWallpaperURL = url
      cachedWallpaperSize = size
      cachedScaledWallpaper = scaled

      return scaled

    case .blurred(let url):
      // Check if we have a cached version for this URL and size
      if let cached = cachedBlurredWallpaper,
         cachedBlurredURL == url,
         cachedBlurredSize == size {
        return cached
      }

      // Load and cache the blurred wallpaper
      guard let image = loadWallpaperImage(from: url) else {
        return CIImage(color: .black).cropped(to: rect)
      }
      let scaled = scaleToFill(image: image, targetSize: size)
      let lazyBlur = scaled.applyingGaussianBlur(sigma: 20).cropped(to: rect)
      // Materialize once: a cached lazy CIImage re-runs the blur on every exported frame.
      let blurred = ciContext.createCGImage(lazyBlur, from: rect)
        .map { CIImage(cgImage: $0).transformed(by: CGAffineTransform(translationX: rect.minX, y: rect.minY)) }
        ?? lazyBlur

      // Store in cache
      cachedBlurredURL = url
      cachedBlurredSize = size
      cachedBlurredWallpaper = blurred

      return blurred
    }
  }

  private func loadWallpaperImage(from url: URL) -> CIImage? {
    let didStartAccessing = url.startAccessingSecurityScopedResource()
    defer {
      if didStartAccessing {
        url.stopAccessingSecurityScopedResource()
      }
    }
    return CIImage(contentsOf: url)
  }

  private func scaleToFill(image: CIImage, targetSize: CGSize) -> CIImage {
    let scaleX = targetSize.width / image.extent.width
    let scaleY = targetSize.height / image.extent.height
    let scale = max(scaleX, scaleY)
    let scaled = image.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
    let offsetX = (scaled.extent.width - targetSize.width) / 2
    let offsetY = (scaled.extent.height - targetSize.height) / 2
    return scaled.cropped(to: CGRect(x: offsetX, y: offsetY, width: targetSize.width, height: targetSize.height))
      .transformed(by: CGAffineTransform(translationX: -offsetX, y: -offsetY))
  }

  private func applyZoom(
    to sourceBuffer: CVPixelBuffer,
    zoomLevel: CGFloat,
    center: CGPoint,
    renderSize _: CGSize
  ) -> CVPixelBuffer? {
    // Create CIImage from source buffer
    let sourceImage = CIImage(cvPixelBuffer: sourceBuffer)
    let sourceExtent = sourceImage.extent

    // Calculate crop rect
    let cropRect = ZoomCalculator.calculateCropRect(
      center: center,
      zoomLevel: zoomLevel,
      frameSize: CGSize(width: sourceExtent.width, height: sourceExtent.height)
    )

    // Crop the image
    let croppedImage = sourceImage.cropped(to: cropRect)

    // Scale back to original size
    let scaleX = sourceExtent.width / cropRect.width
    let scaleY = sourceExtent.height / cropRect.height
    let scaledImage = croppedImage
      .transformed(by: CGAffineTransform(translationX: -cropRect.origin.x, y: -cropRect.origin.y))
      .transformed(by: CGAffineTransform(scaleX: scaleX, y: scaleY))

    // Create output buffer
    guard let renderContext else { return nil }
    guard let outputBuffer = renderContext.newPixelBuffer() else { return nil }

    // Render to output buffer
    ciContext.render(scaledImage, to: outputBuffer)

    return outputBuffer
  }
}
