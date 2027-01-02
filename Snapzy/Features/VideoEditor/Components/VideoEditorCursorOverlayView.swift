//
//  VideoEditorCursorOverlayView.swift
//  Snapzy
//
//  Preview of the Studio cursor layer. Lives in the source-space host (inside the zoom
//  transform) and redraws from the same resolver the export uses on every playback
//  time tick; `size` is the displayed video rect.
//

import AVFoundation
import SwiftUI

struct VideoEditorCursorOverlayView: View {
  let state: VideoEditorState
  @StateObject private var observed: VideoEditorObservedValue<Inputs>
  @ObservedObject private var playbackState: VideoEditorPlaybackState
  let size: CGSize

  /// What the layer draws from besides the playhead. The Canvas redraws whenever this view
  /// does, so edits that don't touch the cursor must not reach it.
  @MainActor
  private struct Inputs: Equatable {
    let settings: VideoEditorCursorSettings
    let motionBlur: VideoEditorMotionBlurSettings
    let clips: [TimelineClip]
    let hasResolver: Bool
    let captureSize: CGSize?
    let sampleCount: Int

    init(state: VideoEditorState) {
      settings = state.cursorSettings
      motionBlur = state.motionBlurSettings
      clips = state.clips
      hasResolver = state.cursorResolver != nil
      captureSize = state.recordingMetadata?.captureSize
      sampleCount = state.recordingMetadata?.mouseSamples.count ?? 0
    }
  }

  init(state: VideoEditorState, size: CGSize) {
    self.state = state
    _observed = StateObject(wrappedValue: VideoEditorObservedValue(state: state, read: Inputs.init))
    _playbackState = ObservedObject(wrappedValue: state.playbackState)
    self.size = size
  }

  var body: some View {
    let _ = observed.value
    if let resolver = state.cursorResolver, let metadata = state.recordingMetadata,
       metadata.captureSize.width > 0 {
      let sequenceTime = CMTimeGetSeconds(playbackState.currentTime)
      Canvas { context, canvasSize in
        guard let sourceTime = state.cursorSourceTime(atSequence: sequenceTime),
              let frame = resolver.resolve(sourceTime: sourceTime)
        else { return }
        draw(frame, sourceTime: sourceTime, resolver: resolver, in: &context, size: canvasSize,
             pointsPerSourcePoint: canvasSize.width / metadata.captureSize.width)
      }
      .frame(width: size.width, height: size.height)
      .onReceive(playbackState.$currentTime) { time in
        updateClickSound(at: CMTimeGetSeconds(time))
      }
      .onReceive(playbackState.$isPlaying) { _ in
        updateClickSound(at: CMTimeGetSeconds(playbackState.currentTime))
      }
      .onAppear { prepareClickSoundIfEnabled() }
      .onChange(of: state.cursorSettings.clickSound) { _ in prepareClickSoundIfEnabled() }
      .onDisappear { state.clickSoundPlayer.reset() }
    }
  }

  /// Off the Play path: one main-queue turn after the overlay appears or the setting
  /// turns on, never inside the tick that starts playback.
  private func prepareClickSoundIfEnabled() {
    guard state.cursorSettings.clickSound,
          state.recordingMetadata?.cursorCapture?.clicks.isEmpty == false
    else { return }
    let player = state.clickSoundPlayer
    DispatchQueue.main.async { player.prepare() }
  }

  private func updateClickSound(at sequenceTime: TimeInterval) {
    let settings = state.cursorSettings
    state.clickSoundPlayer.update(
      enabled: settings.clickSound && !state.isMuted,
      clickSourceTimes: (state.recordingMetadata?.cursorCapture?.clicks ?? [])
        .filter { $0.phase == .down }.map(\.time),
      placements: state.placements,
      sequenceTime: sequenceTime,
      rate: state.player.rate,
      isPlaying: playbackState.isPlaying,
      volume: Float(settings.clickSoundVolume)
    )
  }

  private func draw(
    _ frame: VideoEditorCursorFrame,
    sourceTime: TimeInterval,
    resolver: VideoEditorCursorResolver,
    in context: inout GraphicsContext,
    size: CGSize,
    pointsPerSourcePoint scale: CGFloat
  ) {
    let settings = resolver.settings
    let color = settings.clickColor
    func ring(at point: CGPoint, radius: CGFloat, alpha: CGFloat) {
      let center = CGPoint(x: point.x * size.width, y: point.y * size.height)
      let rect = CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)
      let width = max(VideoEditorCursorLayer.ringWidth * scale, 0.5)
      context.stroke(
        Path(ellipseIn: rect.insetBy(dx: width / 2, dy: width / 2)),
        with: .color(Color(.sRGB, red: color.red, green: color.green, blue: color.blue, opacity: alpha)),
        lineWidth: width
      )
    }
    for pulse in frame.pulses {
      ring(at: pulse.point, radius: (0.2 + 0.8 * pulse.progress) * VideoEditorCursorLayer.rippleDiameter / 2 * scale,
           alpha: color.alpha * (1 - pulse.progress))
    }
    for point in frame.held {
      ring(at: point, radius: VideoEditorCursorLayer.holdDiameter / 2 * scale, alpha: color.alpha)
    }

    guard frame.opacity > 0, let sprite = state.cursorSprites.sprite(for: frame.imageID) else { return }
    let spriteScale = settings.scale * scale
    let cursorImage = Image(decorative: sprite.cgImage, scale: 1)

    func cursorRect(at normalized: CGPoint) -> CGRect {
      CGRect(
        x: normalized.x * size.width - sprite.hotspot.x * spriteScale,
        y: normalized.y * size.height - sprite.hotspot.y * spriteScale,
        width: sprite.pointSize.width * spriteScale,
        height: sprite.pointSize.height * spriteScale
      )
    }

    // Analytical temporal sub-frame cursor shutter accumulation along the real curved mouse path.
    if playbackState.isPlaying {
      let shutterTaps = VideoEditorMotionBlurEngine.cursorShutterTaps(
        at: sourceTime,
        frameDuration: 1.0 / 30.0,
        frameSize: size,
        resolver: resolver,
        settings: state.motionBlurSettings
      )
      if shutterTaps.count >= 2 {
        let totalWeight = shutterTaps.reduce(CGFloat(0)) { $0 + max(0, $1.weight) }
        if totalWeight > 0 {
          for tap in shutterTaps {
            let normalizedWeight = max(0, tap.weight) / totalWeight
            context.opacity = Double(frame.opacity * normalizedWeight)
            context.draw(cursorImage, in: cursorRect(at: tap.position))
          }
          return
        }
      }
    }

    context.opacity = frame.opacity
    context.draw(cursorImage, in: cursorRect(at: frame.position))
  }
}
