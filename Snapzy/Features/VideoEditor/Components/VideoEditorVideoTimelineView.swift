//
//  VideoEditorVideoTimelineView.swift
//  Snapzy
//
//  Timeline container with time ruler, clip strip, playhead, and zoom/speed tracks
//

import AVFoundation
import Combine
import QuartzCore
import SwiftUI

/// The timeline in its own hosting view, as tall as its visible tracks.
struct VideoEditorTimelineRegion: View {
  let state: VideoEditorState

  var body: some View {
    VideoEditorObserving(state, read: { VideoTimelineView.totalHeight(for: $0) }) { height in
      VideoEditorHostedRegion {
        // Keep its GeometryReader responsive to width changes; equatable-wrapping the
        // container can freeze its initial viewport size.
        VideoTimelineView(state: state)
      }
      .frame(height: height)
    }
  }
}

/// Timeline view with time ruler, the clip sequence strip, playhead, and zoom/speed tracks
struct VideoTimelineView: View {
  let state: VideoEditorState
  @StateObject private var observation: VideoEditorTimelineObservation
  private let viewport: VideoEditorTimelineViewport
  @ObservedObject private var layout: VideoEditorTimelineContentLayout
  private let playbackState: VideoEditorPlaybackState

  static let frameStripHeight: CGFloat = 64
  private static let segmentTrackHeight: CGFloat = 40
  static let spacing: CGFloat = 6

  /// Gap kept between the playhead and the viewport edge when auto-following.
  private static let playheadFollowMargin: CGFloat = 24

  init(state: VideoEditorState) {
    self.state = state
    _observation = StateObject(wrappedValue: VideoEditorTimelineObservation(state: state, surface: .container))
    viewport = state.timelineViewport
    _layout = ObservedObject(wrappedValue: state.timelineViewport.contentLayout)
    self.playbackState = state.playbackState
  }

  private var totalHeight: CGFloat { Self.totalHeight(for: state) }

  static func totalHeight(for state: VideoEditorState) -> CGFloat {
    var height = TimelineRulerView.height + spacing + frameStripHeight
    if showsTextTrack(state) {
      height += spacing + TextTimelineLaneLayout.totalHeight(forLaneCount: state.textLaneCount)
    }
    if showsAudioTrack(state) {
      height += spacing + VideoEditorAudioTimelineTrack.totalHeight(forLaneCount: state.audioLaneCount)
    }
    if !state.privacyMasks.isEmpty { height += spacing + segmentTrackHeight }
    if state.isZoomTrackVisible { height += spacing + segmentTrackHeight }
    if state.isSpeedTrackVisible, !state.isGIF { height += spacing + segmentTrackHeight }
    if state.showsCameraTrack { height += spacing + segmentTrackHeight }
    if showsCaptionTrack(state) { height += spacing + segmentTrackHeight }
    return height
  }

  var body: some View {
    let _ = observation.revision
    let _ = bookmarkRevision
    return GeometryReader { geometry in
      let viewportWidth = geometry.size.width

      TimelineScrollHost(
        viewport: viewport,
        contentSize: CGSize(width: layout.value.contentWidth, height: totalHeight)
      ) {
        timelineContent
          .frame(width: layout.value.contentWidth, alignment: .leading)
          .simultaneousGesture(magnificationGesture)
          .overlay(alignment: .topLeading) {
            TimelineSkimmerOverlay(
              skimmerX: skimmerContentX,
              duration: state.timelineDuration,
              timelineWidth: layout.value.contentWidth,
              totalHeight: totalHeight
            )
          }
          .overlay(alignment: .topLeading) {
            VideoEditorTimelineSnapGuideView(
              snapGuide: state.timelineSnapGuide,
              duration: state.timelineDuration,
              timelineWidth: layout.value.contentWidth,
              totalHeight: totalHeight
            )
          }
          .overlay(alignment: .topLeading) {
            TimelinePlayheadView(
              playbackState: playbackState,
              duration: state.timelineDuration,
              timelineWidth: layout.value.contentWidth,
              totalHeight: totalHeight
            )
          }
      }
      .frame(width: viewportWidth, height: totalHeight, alignment: .topLeading)
      .clipped()
      .background(TimelineScrollCatcher(viewport: viewport))
      .onAppear {
        syncViewport(width: viewportWidth)
      }
      .onChange(of: viewportWidth) { newWidth in
        syncViewport(width: newWidth)
      }
      .onChange(of: state.duration) { _ in
        syncViewportDuration()
      }
      .onChange(of: state.clips) { _ in
        syncViewportDuration()
      }
      .onReceive(state.$audioClips.receive(on: DispatchQueue.main)) { _ in
        syncViewportDuration()
      }
      .onReceive(state.$timelineBookmarks) { _ in
        bookmarkRevision &+= 1
      }
      .onReceive(playbackState.$currentTime) { time in
        followPlayheadIfNeeded(viewport.x(for: CMTimeGetSeconds(time)))
      }
    }
    .frame(height: totalHeight)
  }

  // MARK: - Content

  private var timelineContent: some View {
    let contentWidth = layout.value.contentWidth

    return VStack(spacing: Self.spacing) {
      // Time ruler — measuring-tape ticks, labels, skimmer hover, and bookmark markers
      ZStack(alignment: .topLeading) {
        TimelineRulerView(duration: state.timelineDuration, timelineWidth: contentWidth, visibleRange: renderRange)
          .contentShape(Rectangle())
          .onContinuousHover { phase in
            switch phase {
            case .active(let location):
              skimmerContentX = max(0, min(contentWidth, location.x))
            case .ended:
              skimmerContentX = nil
            }
          }
          .gesture(scrubGesture(timelineWidth: contentWidth))

        ForEach(state.timelineBookmarks, id: \.self) { markerTime in
          let axisSeconds = max(0.0001, CMTimeGetSeconds(state.timelineDuration))
          let markerX = CGFloat(min(1, max(0, markerTime / axisSeconds))) * contentWidth
          Image(systemName: "bookmark.fill")
            .font(.system(size: 9, weight: .bold))
            .foregroundColor(.orange)
            .shadow(color: .black.opacity(0.45), radius: 1.5, y: 0.5)
            .offset(x: markerX - 4, y: 2)
            .onTapGesture {
              state.seek(to: CMTime(seconds: markerTime, preferredTimescale: 600))
            }
            .contextMenu {
              Button(role: .destructive) {
                state.removeBookmark(at: markerTime)
              } label: {
                Label(L10n.VideoEditor.removeBookmark, systemImage: "trash")
              }
            }
            .help(L10n.VideoEditor.jumpToBookmarkHint)
        }
      }

      // Text / Title overlay track — sits directly above video like a pro NLE layer.
      if Self.showsTextTrack(state) {
        VideoEditorTextTimelineTrack(
          state: state,
          timelineWidth: contentWidth,
          visibleRange: renderRange
        )
        .equatable()
      }

      // Clip sequence: one block per clip, selectable, draggable, trimmable.
      //
      // The blocks own the pointer: a drag reorders once the sequence has
      // multiple clips, and scrubs the playhead while it is still a single
      // clip. A plain click inside a block selects and moves the playhead, and
      // the ruler above remains the always-available scrub surface.
      if state.isGIF {
        VideoTimelineFrameStrip(
          thumbnails: state.frameThumbnails,
          isLoading: state.isExtractingFrames
        )
        .frame(height: Self.frameStripHeight)
        .contentShape(Rectangle())
        .gesture(scrubGesture(timelineWidth: contentWidth))
      } else {
        VideoEditorClipStripView(
          state: state,
          thumbnailCache: state.clipThumbnailCache,
          timelineWidth: contentWidth,
          trackHeight: Self.frameStripHeight,
          visibleRange: renderRange
        )
        .equatable()
        .frame(height: Self.frameStripHeight)
      }

      // Multi-Track Audio waveform lanes — shown for videos.
      if Self.showsAudioTrack(state) {
        VideoEditorAudioTimelineTrack(
          state: state,
          waveformCache: state.audioWaveformCache,
          timelineWidth: contentWidth,
          visibleRange: renderRange
        )
        .equatable()
      }

      if !state.privacyMasks.isEmpty {
        VideoEditorPrivacyTrack(state: state, width: contentWidth)
      }

      // Zoom timeline track
      if state.isZoomTrackVisible {
        ZoomTimelineTrack(state: state, timelineWidth: contentWidth, visibleRange: renderRange).equatable()
      }

      // Speed (timelapse) timeline track — video only; GIF export does not apply timeline edits.
      if state.isSpeedTrackVisible, !state.isGIF {
        SpeedTimelineTrack(state: state, timelineWidth: contentWidth, visibleRange: renderRange).equatable()
      }

      // Camera track (hidden stretches) — Studio recordings with a camera sidecar.
      if state.showsCameraTrack {
        VideoEditorCameraTimelineTrack(state: state, timelineWidth: contentWidth).equatable()
      }

      // Captions track — shown once the video has captions.
      if Self.showsCaptionTrack(state) {
        VideoEditorCaptionTimelineTrack(state: state, timelineWidth: contentWidth, visibleRange: renderRange)
          .equatable()
      }
    }
  }

  private static func showsTextTrack(_ state: VideoEditorState) -> Bool {
    !state.isGIF && !state.textOverlays.isEmpty
  }

  private static func showsAudioTrack(_ state: VideoEditorState) -> Bool {
    !state.isGIF
  }

  private static func showsCaptionTrack(_ state: VideoEditorState) -> Bool {
    !state.isGIF && !state.captions.isEmpty
  }

  /// One viewport of overscan on either side, snapped to whole viewports (see
  /// `VideoEditorTimelineViewport.renderRange`).
  private var renderRange: ClosedRange<CGFloat> {
    layout.value.renderRange
  }

  // MARK: - Viewport Sync

  private func syncViewport(width: CGFloat) {
    viewport.setGeometry(
      viewportWidth: width,
      durationSeconds: max(0, CMTimeGetSeconds(state.timelineDuration))
    )
  }

  private func syncViewportDuration() {
    syncViewport(width: viewport.viewportWidth)
  }

  // MARK: - Playhead Follow

  private func followPlayheadIfNeeded(_ contentX: CGFloat) {
    guard playbackState.isPlaying, !playbackState.isScrubbing, !viewport.isAutoScrolling else { return }
    guard let target = viewport.targetScrollToKeepVisible(
      contentX: contentX,
      margin: Self.playheadFollowMargin
    ) else { return }
    viewport.setScrollOffset(target)
  }

  // MARK: - Pinch Zoom

  /// Pinch zooms around the playhead so the moment being edited stays put.
  private var magnificationGesture: some Gesture {
    MagnificationGesture()
      .onChanged { value in
        if pinchBaselineZoom == nil {
          pinchBaselineZoom = viewport.zoomLevel
          pinchAnchorTime = CMTimeGetSeconds(playbackState.currentTime)
        }
        guard let baseline = pinchBaselineZoom else { return }
        viewport.setZoom(
          baseline * value,
          keepingTimeAtViewportX: pinchAnchorTime ?? 0,
          anchorViewportX: anchorViewportX(for: pinchAnchorTime ?? 0)
        )
      }
      .onEnded { _ in
        pinchBaselineZoom = nil
        pinchAnchorTime = nil
      }
  }

  @State private var pinchBaselineZoom: CGFloat?
  @State private var pinchAnchorTime: TimeInterval?
  @State private var bookmarkRevision: UInt64 = 0
  @State private var skimmerContentX: CGFloat?

  private func anchorViewportX(for time: TimeInterval) -> CGFloat {
    let x = viewport.x(for: time) - viewport.scrollOffset
    return max(0, min(x, max(0, viewport.viewportWidth)))
  }

  // MARK: - Scrub Gesture

  private func scrubGesture(timelineWidth: CGFloat) -> some Gesture {
    DragGesture(minimumDistance: 0)
      .onChanged { value in
        if !state.playbackState.isScrubbing {
          state.startScrubbing()
        }
        let axisSeconds = max(0.0001, CMTimeGetSeconds(state.timelineDuration))
        let progress = max(0, min(value.location.x / timelineWidth, 1))
        let newTime = CMTime(
          seconds: progress * axisSeconds,
          preferredTimescale: 600
        )
        state.scrub(to: newTime)
      }
      .onEnded { _ in
        state.endScrubbing()
      }
  }
}

/// Final Cut Pro style hover skimmer line + floating timecode pill on the ruler.
private struct TimelineSkimmerOverlay: View {
  let skimmerX: CGFloat?
  let duration: CMTime
  let timelineWidth: CGFloat
  let totalHeight: CGFloat

  var body: some View {
    if let x = skimmerX, timelineWidth > 0 {
      let durationSeconds = max(0, CMTimeGetSeconds(duration))
      let hoveredSeconds = max(0, min(durationSeconds, Double(x / timelineWidth) * durationSeconds))
      ZStack(alignment: .topLeading) {
        Rectangle()
          .fill(Color.primary.opacity(0.32))
          .frame(width: 1, height: totalHeight)
          .offset(x: x)

        Text(Self.formatTimecode(hoveredSeconds))
          .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
          .lineLimit(1)
          .foregroundColor(.white)
          .padding(.horizontal, 6)
          .padding(.vertical, 2)
          .background(
            Capsule(style: .continuous)
              .fill(Color.black.opacity(0.78))
          )
          .overlay(
            Capsule(style: .continuous)
              .strokeBorder(Color.white.opacity(0.18), lineWidth: 0.5)
          )
          .offset(x: min(max(4, x - 24), max(4, timelineWidth - 56)), y: 2)
      }
      .allowsHitTesting(false)
    }
  }

  private static func formatTimecode(_ seconds: TimeInterval) -> String {
    let tenths = Int((max(0, seconds) * 10).rounded())
    let mins = tenths / 600
    let secs = (tenths % 600) / 10
    let dec = tenths % 10
    return String(format: "%02d:%02d.%d", mins, secs, dec)
  }
}

/// The playhead: an arrow cap seated in the ruler with a line hanging from its apex.
///
/// A Core Animation layer moved on every playback tick. As a SwiftUI view, each tick made
/// SwiftUI walk every layer of the timeline to move this one.
private struct TimelinePlayheadView: NSViewRepresentable {
  let playbackState: VideoEditorPlaybackState
  let duration: CMTime
  let timelineWidth: CGFloat
  let totalHeight: CGFloat

  func makeNSView(context _: Context) -> TimelinePlayheadLayerView {
    TimelinePlayheadLayerView(playbackState: playbackState)
  }

  func updateNSView(_ view: TimelinePlayheadLayerView, context _: Context) {
    view.update(durationSeconds: CMTimeGetSeconds(duration), timelineWidth: timelineWidth, height: totalHeight)
  }
}

@MainActor
private final class TimelinePlayheadLayerView: NSView {
  private static let arrowSize = CGSize(width: 11, height: 7)
  private static let lineWidth: CGFloat = 2

  private let marker = CAShapeLayer()
  private let playbackState: VideoEditorPlaybackState
  private var subscription: AnyCancellable?
  private var durationSeconds: Double = 0
  private var timelineWidth: CGFloat = 0
  private var height: CGFloat = 0

  /// Explicit and nonisolated: avoids macOS 13-15 swift_task_deinitOnExecutor abort (#668).
  nonisolated deinit {}

  init(playbackState: VideoEditorPlaybackState) {
    self.playbackState = playbackState
    super.init(frame: .zero)
    wantsLayer = true
    layerContentsRedrawPolicy = .never
    marker.anchorPoint = .zero
    marker.shadowColor = NSColor.black.cgColor
    marker.shadowOpacity = 0.3
    marker.shadowRadius = 1.5
    marker.shadowOffset = CGSize(width: 0, height: 0.5)
    layer?.addSublayer(marker)
    applyColor()
    subscription = playbackState.$currentTime.sink { [weak self] time in
      MainActor.assumeIsolated { self?.move(to: CMTimeGetSeconds(time)) }
    }
  }

  @available(*, unavailable)
  required init?(coder _: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  override var isFlipped: Bool { true }

  override func hitTest(_: NSPoint) -> NSView? { nil }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    applyColor()
  }

  func update(durationSeconds: Double, timelineWidth: CGFloat, height: CGFloat) {
    self.durationSeconds = durationSeconds
    self.timelineWidth = timelineWidth
    if self.height != height {
      self.height = height
      let path = Self.path(height: height)
      withoutAnimation {
        marker.path = path
        marker.shadowPath = path
      }
    }
    move(to: CMTimeGetSeconds(playbackState.currentTime))
  }

  private func move(to seconds: Double) {
    let progress = durationSeconds > 0 && seconds.isFinite ? seconds / durationSeconds : 0
    let scale = window?.backingScaleFactor ?? 2
    // On whole pixels, so the line stays crisp.
    let x = ((CGFloat(progress) * timelineWidth - Self.arrowSize.width / 2) * scale).rounded() / scale
    guard marker.position.x != x else { return }
    withoutAnimation { marker.position = CGPoint(x: x, y: 0) }
  }

  private func applyColor() {
    effectiveAppearance.performAsCurrentDrawingAppearance {
      let color = NSColor.systemRed.cgColor
      withoutAnimation { marker.fillColor = color }
    }
  }

  private func withoutAnimation(_ change: () -> Void) {
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    change()
    CATransaction.commit()
  }

  private static func path(height: CGFloat) -> CGPath {
    let path = CGMutablePath()
    path.move(to: .zero)
    path.addLine(to: CGPoint(x: arrowSize.width, y: 0))
    path.addLine(to: CGPoint(x: arrowSize.width / 2, y: arrowSize.height))
    path.closeSubpath()
    path.addRect(CGRect(
      x: (arrowSize.width - lineWidth) / 2, y: arrowSize.height,
      width: lineWidth, height: max(0, height - arrowSize.height)
    ))
    return path
  }
}
