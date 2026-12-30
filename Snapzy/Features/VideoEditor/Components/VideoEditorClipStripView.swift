//
//  VideoEditorClipStripView.swift
//  Snapzy
//
//  The timeline's content lane: one rounded block per clip in the sequence.
//  Clips can be selected, dragged freely along the timeline (creating or closing
//  black-screen gaps), dragged past neighbours to reorder, trimmed non-destructively
//  from either yellow edge handle, and deleted.
//

import AppKit
import AVFoundation
import Combine
import QuartzCore
import SwiftUI

struct VideoEditorClipStripView: View, Equatable {
  static func == (lhs: Self, rhs: Self) -> Bool {
    lhs.state === rhs.state && lhs.thumbnailCache === rhs.thumbnailCache
      && lhs.timelineWidth == rhs.timelineWidth && lhs.trackHeight == rhs.trackHeight
      && lhs.visibleRange == rhs.visibleRange
  }

  let state: VideoEditorState
  @StateObject private var observation: VideoEditorTimelineObservation
  @StateObject private var autoScroller = VideoEditorClipDragAutoScroller()
  @ObservedObject var thumbnailCache: VideoEditorClipThumbnailCache

  let timelineWidth: CGFloat
  let trackHeight: CGFloat
  let visibleRange: ClosedRange<CGFloat>?

  private static let selectionGold = Color(red: 1.0, green: 0.78, blue: 0.16)

  init(
    state: VideoEditorState,
    thumbnailCache: VideoEditorClipThumbnailCache,
    timelineWidth: CGFloat,
    trackHeight: CGFloat,
    visibleRange: ClosedRange<CGFloat>? = nil
  ) {
    self.state = state
    _observation = StateObject(wrappedValue: VideoEditorTimelineObservation(state: state, surface: .clips))
    _thumbnailCache = ObservedObject(wrappedValue: thumbnailCache)
    self.timelineWidth = timelineWidth
    self.trackHeight = trackHeight
    self.visibleRange = visibleRange
  }

  /// Visual separation between neighbouring clips. Purely cosmetic — the blocks still
  /// occupy their exact time spans, the gap is taken out of each block's width.
  private static let clipGap: CGFloat = 3
  private static let handleWidth: CGFloat = 12
  /// Small extra trim-handle reach extending inward into the clip. Never extends
  /// outward past the edge, and stays narrow enough not to steal clip-body drags.
  private static let handleReach: CGFloat = 4
  /// Pointer travel before a press turns from "select & seek" into "move / reorder".
  private static let dragThreshold: CGFloat = 5
  private static let coordinateSpace = "VideoEditorClipStrip"

  @State private var drag: DragSession?
  @State private var isHoveringHandle = false
  @State private var hoveredBodyClipId: UUID?
  @State private var hoveredGapClipIndex: Int?
  @State private var transitionPopoverClipId: UUID?

  /// One in-flight pointer gesture on a clip body or trim handle.
  private struct DragSession: Equatable {
    static func == (lhs: Self, rhs: Self) -> Bool {
      lhs.clipId == rhs.clipId
        && lhs.fromIndex == rhs.fromIndex
        && lhs.isMoving == rhs.isMoving
        && lhs.isReordering == rhs.isReordering
        && lhs.isTrimming == rhs.isTrimming
        && lhs.didBeginTrimMutation == rhs.didBeginTrimMutation
        && lhs.targetIndex == rhs.targetIndex
        && abs(lhs.visualOffsetX - rhs.visualOffsetX) < 0.25
        && abs(lhs.resolvedStart - rhs.resolvedStart) < 0.0001
    }

    let clipId: UUID
    let fromIndex: Int
    var visualOffsetX: CGFloat = 0
    /// Stays false until the pointer passes `dragThreshold`, keeping a plain click
    /// behaving as select-and-seek rather than a zero-distance move.
    var isMoving = false
    /// True when the clip has been dragged past a neighbour's midpoint to swap order.
    var isReordering = false
    /// Set by an edge-handle trim drag so body gestures leave the session alone.
    var isTrimming = false
    var didBeginTrimMutation = false
    var targetIndex: Int
    /// Anchored active start / duration / scale when the drag began (keeps math jitter-free).
    var anchorActiveStart: TimeInterval = 0
    var anchorActiveEnd: TimeInterval = 0
    var anchorDuration: TimeInterval = 0
    var anchorPixelsPerSecond: CGFloat = 1
    var anchorPlacements: [TimelineSequence.Placement] = []
    /// Snap targets captured once on drag start so high-frequency pointer ticks avoid reallocating.
    var anchorSnapCandidates: [VideoEditorTimelineSnapper.SnapTarget] = []
    /// Target timeline start where the clip will land on drop when not reordering.
    var resolvedStart: TimeInterval = 0
    /// In/out points as they stood when a trim drag began.
    var anchorStart: TimeInterval = 0
    var anchorEnd: TimeInterval = 0
    /// Allowed non-destructive source bounds for the active trim gesture.
    var minAllowedSourceStart: TimeInterval = 0
    var maxAllowedSourceEnd: TimeInterval = 0
    /// Pointer x in the strip's stable coordinate space when the gesture began.
    var anchorX: CGFloat = 0
  }

  private var axisDuration: TimeInterval {
    max(0.0001, CMTimeGetSeconds(state.timelineDuration))
  }

  private var pixelsPerSecond: CGFloat {
    timelineWidth / CGFloat(axisDuration)
  }

  private func x(for time: TimeInterval) -> CGFloat {
    CGFloat(time / axisDuration) * timelineWidth
  }

  // MARK: - Body

  var body: some View {
    let _ = observation.revision
    return ZStack(alignment: .leading) {
      TimelineTrackLaneWell()
        .contentShape(Rectangle())
        .gesture(emptyLaneScrubGesture)
        .contextMenu {
          if state.hasRemovableVideoGaps {
            Button {
              state.closeAllGaps()
            } label: {
              Label(L10n.VideoEditor.closeAllGaps, systemImage: "arrow.left.and.right")
            }
          }
        }

      if state.isExtractingFrames, state.frameThumbnails.isEmpty {
        loadingRow
      } else {
        ForEach(renderedGaps) { gap in
          videoGapOverlay(gap)
        }

        ForEach(renderedPlacements) { placement in
          clipBlock(placement)
        }

        ForEach(renderedSeams) { seam in
          transitionSeamButton(seam)
            .allowsHitTesting(drag?.isMoving != true)
        }

        if let session = drag, session.isReordering, session.targetIndex != session.fromIndex {
          reorderDropIndicator(for: session)
        }
      }

      // Sticky V1 NLE track badge
      TimelineStickyBadge(viewport: state.timelineViewport, maxX: timelineWidth - 40) { videoTrackBadge }
        .frame(width: timelineWidth, height: 20)
        .offset(y: -trackHeight / 2 + 14)
        .zIndex(7)
        .allowsHitTesting(false)
    }
    .frame(width: timelineWidth, height: trackHeight, alignment: .leading)
    .coordinateSpace(name: Self.coordinateSpace)
    .onAppear { preloadInsertedThumbnails() }
    .onChange(of: state.clips) { _ in preloadInsertedThumbnails() }
    // A trim holds speed-preview rebuilds until it ends; if the strip goes away
    // mid-gesture, `onEnded` never fires, so clean up here.
    .onDisappear {
      autoScroller.stop()
      if drag?.didBeginTrimMutation == true {
        state.endClipTrim()
      }
      if drag != nil {
        state.timelineSnapGuide.clear()
        drag = nil
      }
      isHoveringHandle = false
      hoveredBodyClipId = nil
      NSCursor.arrow.set()
    }
  }

  private var renderedPlacements: [TimelineSequence.Placement] {
    guard let visibleRange else { return state.placements }
    return state.placements.filter { placement in
      placement.clip.id == drag?.clipId || placement.clip.id == state.selectedClipId
        || (x(for: placement.activeEnd) >= visibleRange.lowerBound
          && x(for: placement.activeStart) <= visibleRange.upperBound)
    }
  }

  private var renderedGaps: [VideoEditorState.VideoTimelineGap] {
    let gaps = state.removableVideoGaps
    guard let visibleRange else { return gaps }
    return gaps.filter { gap in
      gap.clipIndex == hoveredGapClipIndex
        || (x(for: gap.end) >= visibleRange.lowerBound
          && x(for: gap.start) <= visibleRange.upperBound)
    }
  }

  private var renderedSeams: [VideoEditorState.AbuttingClipSeam] {
    let seams = state.abuttingClipSeams
    guard let visibleRange else { return seams }
    let pps = pixelsPerSecond
    return seams.filter { seam in
      if seam.incomingClipId == transitionPopoverClipId {
        return true
      }
      let seamX = x(for: seam.cutTime)
      let halfSpan = max(12, CGFloat(seam.effectiveDuration) * pps / 2)
      return seamX + halfSpan >= visibleRange.lowerBound
        && seamX - halfSpan <= visibleRange.upperBound
    }
  }

  private var loadingRow: some View {
    HStack {
      Spacer()
      ProgressView().scaleEffect(0.8)
      Text(L10n.VideoEditorTimeline.extractingFrames)
        .font(.caption)
        .foregroundColor(.secondary)
      Spacer()
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
  }

  private var videoTrackBadge: some View {
    HStack(spacing: 3) {
      Image(systemName: "film")
        .font(.system(size: 8, weight: .bold))
        .foregroundColor(.white.opacity(0.82))
      Text("V1")
        .font(.system(size: 8.5, weight: .bold, design: .rounded).monospacedDigit())
        .lineLimit(1)
        .foregroundColor(.white.opacity(0.92))
    }
    .padding(.horizontal, 6)
    .padding(.vertical, 3)
    .background(Color.black.opacity(0.62), in: Capsule(style: .continuous))
    .overlay(
      Capsule(style: .continuous)
        .strokeBorder(Color.white.opacity(0.18), lineWidth: 0.5)
    )
  }

  /// Bright insertion bar shown only when dragging past another clip's midpoint to reorder.
  private func reorderDropIndicator(for session: DragSession) -> some View {
    let indicatorTime: TimeInterval = {
      let placements = session.anchorPlacements
      guard !placements.isEmpty else { return 0 }
      let clampedTarget = min(max(0, session.targetIndex), placements.count - 1)
      if clampedTarget == 0, session.targetIndex <= session.fromIndex {
        return placements[0].activeStart
      }
      if session.targetIndex > session.fromIndex {
        return placements[clampedTarget].activeEnd
      }
      return placements[clampedTarget].activeStart
    }()
    let rawIndicatorX = max(1.5, min(timelineWidth - 1.5, x(for: indicatorTime)))
    let viewportWidth = state.timelineViewport.viewportWidth
    let visibleLeadingX = state.timelineViewport.scrollOffset
    let indicatorX: CGFloat = if viewportWidth > 0, timelineWidth > viewportWidth + 1 {
      max(visibleLeadingX + 2, min(visibleLeadingX + viewportWidth - 2, rawIndicatorX))
    } else {
      rawIndicatorX
    }
    return Capsule(style: .continuous)
      .fill(Self.selectionGold)
      .frame(width: 3, height: trackHeight)
      .shadow(color: Self.selectionGold.opacity(0.65), radius: 4)
      .offset(x: indicatorX - 1.5)
      .zIndex(6)
      .allowsHitTesting(false)
  }

  // MARK: - Clip Block

  @ViewBuilder
  private func clipBlock(_ placement: TimelineSequence.Placement) -> some View {
    let clip = placement.clip
    let isSelected = state.selectedClipId == clip.id
    let isMoving = drag?.clipId == clip.id && drag?.isMoving == true

    // Render only the active trimmed span so trimming removes frames cleanly
    // without leaving a dimmed ghost tail behind.
    let rawWidth = x(for: placement.activeEnd) - x(for: placement.activeStart)
    let width = max(12, rawWidth - Self.clipGap)
    let offsetX = x(for: placement.activeStart) + Self.clipGap / 2
    let renderedOffsetX = offsetX + (isMoving ? (drag?.visualOffsetX ?? 0) : 0)

    let handleLayout = isSelected
      ? VideoEditorClipDragResolver.trimHandleLayout(
        forClipWidth: width,
        leadingSpace: max(0, offsetX),
        trailingSpace: max(0, timelineWidth - (offsetX + width)),
        defaultHandleWidth: Self.handleWidth,
        defaultReach: Self.handleReach
      )
      : nil
    let outerLeading = handleLayout?.leading.outwardOffset ?? 0
    let outerTrailing = handleLayout?.trailing.outwardOffset ?? 0
    let outerWidth = width + outerLeading + outerTrailing
    let frameOffsetX = renderedOffsetX - outerLeading

    ZStack(alignment: .leading) {
      thumbnails(for: clip, blockWidth: width, placementStart: renderedOffsetX)
        .offset(x: outerLeading)
        .accessibilityHidden(true)

      if !clip.isPrimary {
        insertedClipChrome(clip, width: width)
          .offset(x: outerLeading)
      }

      if clip.isAudioDetached, width > 44 {
        VStack {
          HStack {
            Spacer(minLength: 0)
            Image(systemName: "speaker.slash")
              .font(.system(size: 8.5, weight: .bold))
              .foregroundColor(.white.opacity(0.92))
              .padding(.horizontal, 4)
              .padding(.vertical, 2)
              .background(Color.black.opacity(0.62), in: Capsule())
              .padding(.trailing, isSelected ? Self.handleWidth + 4 : 6)
              .padding(.top, 4)
          }
          Spacer(minLength: 0)
        }
        .allowsHitTesting(false)
      }

      if width > (isSelected ? 82 : 60) {
        let isTrimmingThis = drag?.clipId == clip.id && drag?.isTrimming == true
        VStack {
          Spacer(minLength: 0)
          HStack {
            Spacer(minLength: 0)
            Text(formatClipDuration(clip.duration))
              .font(.system(size: 9, weight: .semibold).monospacedDigit())
              .lineLimit(1)
              .foregroundColor(isTrimmingThis ? .black : .white.opacity(0.92))
              .padding(.horizontal, 6)
              .padding(.vertical, 2)
              .background(
                isTrimmingThis ? Self.selectionGold : Color.black.opacity(0.58),
                in: Capsule()
              )
              .padding(.trailing, isSelected ? Self.handleWidth + 4 : 6)
              .padding(.bottom, 4)
          }
        }
        .allowsHitTesting(false)
      }

      Radius.rect(Radius.tile)
        .strokeBorder(
          isSelected ? Self.selectionGold : Color.white.opacity(0.20),
          lineWidth: isSelected ? 2.5 : 1.0
        )
        .allowsHitTesting(false)
    }
    .frame(width: outerWidth, height: trackHeight, alignment: .leading)
    .contentShape(Rectangle())
    .onHover { hovering in
      if hovering {
        hoveredBodyClipId = clip.id
        if drag == nil, !isHoveringHandle {
          NSCursor.openHand.set()
        }
      } else {
        if hoveredBodyClipId == clip.id {
          hoveredBodyClipId = nil
        }
        if drag == nil, !isHoveringHandle {
          NSCursor.arrow.set()
        }
      }
    }
    .overlay(alignment: .leading) {
      if let handleLayout {
        trimHandle(placement: placement, layout: handleLayout.leading, isLeading: true)
      }
    }
    .overlay(alignment: .trailing) {
      if let handleLayout {
        trimHandle(placement: placement, layout: handleLayout.trailing, isLeading: false)
      }
    }
    .clipShape(Radius.rect(Radius.tile))
    .opacity(isMoving ? 0.88 : 1)
    .background {
      if isMoving {
        Radius.rect(Radius.tile)
          .fill(Color.black.opacity(0.45))
          .shadow(color: .black.opacity(0.5), radius: 8)
          .allowsHitTesting(false)
      }
    }
    .offset(x: frameOffsetX)
    .zIndex(isMoving ? 5 : (isSelected ? 1 : 0))
    .gesture(bodyGesture(placement))
    .contextMenu { TimelineSegmentMenu { contextMenu(placement) } }
    .accessibilityLabel(tooltip(for: clip))
    .accessibilityIdentifier("video-editor.clip-item.\(clip.id.uuidString)")
    .help(tooltip(for: clip))
  }

  private func formatClipDuration(_ seconds: TimeInterval) -> String {
    let clamped = max(0, seconds)
    let mins = Int(clamped) / 60
    let secs = clamped - Double(mins * 60)
    return String(format: "%d:%04.1f", mins, secs)
  }

  /// Tint + filename so an inserted video reads differently from the recording.
  private func insertedClipChrome(_ clip: TimelineClip, width: CGFloat) -> some View {
    ZStack(alignment: .bottomLeading) {
      Color(red: 0.35, green: 0.65, blue: 0.95).opacity(0.18)

      if width > 54 {
        Text(clip.freezeFrame == nil ? (clip.url?.lastPathComponent ?? "") : L10n.VideoEffects.freeze)
          .font(.system(size: 9, weight: .medium))
          .foregroundColor(.white.opacity(0.9))
          .lineLimit(1)
          .truncationMode(.middle)
          .padding(.horizontal, 4)
          .padding(.vertical, 2)
          .background(.black.opacity(0.45), in: Radius.rect(Radius.ornament))
          .padding(.leading, 16)
          .padding(.bottom, 4)
      }
    }
    .allowsHitTesting(false)
  }

  // MARK: - Thumbnails

  /// Frames for a clip's active source window.
  ///
  /// Scales using `clip.duration` so trimming crops away individual frames cleanly
  /// instead of squishing the thumbnail strip horizontally.
  @ViewBuilder
  private func thumbnails(for clip: TimelineClip, blockWidth: CGFloat, placementStart: CGFloat) -> some View {
    let images = images(for: clip)

    if images.isEmpty {
      LinearGradient(
        colors: [Color.white.opacity(0.10), Color.white.opacity(0.04)],
        startPoint: .top,
        endPoint: .bottom
      )
    } else {
      let scale = clip.duration > 0 ? blockWidth / CGFloat(clip.duration) : 0
      let fullWidth = max(blockWidth, scale * CGFloat(clip.sourceDuration))
      let cellWidth = fullWidth / CGFloat(images.count)

      let sourceOffset = scale * CGFloat(clip.sourceStart)
      let localLower = max(0, (visibleRange?.lowerBound ?? placementStart) - placementStart)
      let localUpper = min(blockWidth, (visibleRange?.upperBound ?? (placementStart + blockWidth)) - placementStart)
      let first = max(
        0,
        min(images.count, Int(floor((sourceOffset + localLower) / max(CGFloat.leastNonzeroMagnitude, cellWidth))))
      )
      let last = max(
        first,
        min(
          images.count,
          Int(ceil((sourceOffset + max(localLower, localUpper)) / max(CGFloat.leastNonzeroMagnitude, cellWidth)))
        )
      )
      // One canvas, not a view per frame: a pinch or trim lays all of them out again.
      let origin = max(0, CGFloat(first) * cellWidth - sourceOffset)
      let end = min(blockWidth, CGFloat(last) * cellWidth - sourceOffset)
      Canvas { context, size in
        for index in first ..< last {
          let cell = CGRect(
            x: CGFloat(index) * cellWidth - sourceOffset - origin, y: 0, width: cellWidth, height: size.height
          )
          let image = images[index]
          guard image.size.width > 0, image.size.height > 0 else { continue }
          let fill = max(cell.width / image.size.width, cell.height / image.size.height)
          let drawn = CGSize(width: image.size.width * fill, height: image.size.height * fill)
          var cellContext = context
          cellContext.clip(to: Path(cell))
          cellContext.draw(Image(nsImage: image).interpolation(.high).antialiased(true), in: CGRect(
            x: cell.midX - drawn.width / 2, y: cell.midY - drawn.height / 2, width: drawn.width, height: drawn.height
          ))
          if index < images.count - 1 {
            context.fill(
              Path(CGRect(x: cell.maxX - 0.5, y: 0, width: 0.5, height: size.height)),
              with: .color(.black.opacity(0.26))
            )
          }
        }
      }
      .frame(width: max(0, end - origin), height: trackHeight)
      .offset(x: origin)
      .frame(width: blockWidth, alignment: .leading)
      .clipped()
    }
  }

  private func images(for clip: TimelineClip) -> [NSImage] {
    let frames = switch clip.source {
    case .primary:
      state.frameThumbnails
    case .file(let url):
      thumbnailCache.strip(for: url)
    }
    guard let frame = clip.freezeFrame, frame.isValid, !frames.isEmpty else { return frames }
    let index = Int((frame.time / frame.mediaDuration * Double(frames.count - 1)).rounded())
    return [frames[index]]
  }

  private func preloadInsertedThumbnails() {
    for clip in state.clips {
      if case .file(let url) = clip.source {
        thumbnailCache.ensureLoaded(for: url)
      }
    }
  }

  // MARK: - Trim Handles

  /// Yellow chevron handles matching the editor's trim affordance. Dragging one moves
  /// the clip's in/out point within its backing asset so trimmed frames can be restored
  /// non-destructively into any available gap space.
  private func trimHandle(
    placement: TimelineSequence.Placement,
    layout: VideoEditorClipDragResolver.TrimHandleEdgeLayout,
    isLeading: Bool
  ) -> some View {
    // Plain rectangle clipped by the clip block's outer `Radius.tile` shape so outer corners
    // match the frame seamlessly while the inner edge meets the top/bottom rails flush.
    let visual = Rectangle()
      .fill(Self.selectionGold)
      .frame(width: layout.handleWidth, height: trackHeight)
      .overlay {
        if layout.handleWidth >= 7 {
          Image(systemName: isLeading ? "chevron.compact.left" : "chevron.compact.right")
            .font(.system(size: layout.handleWidth >= 10 ? 14 : 11, weight: .bold))
            .foregroundColor(.black.opacity(0.65))
        }
      }

    return HStack(spacing: 0) {
      if isLeading {
        visual
        if layout.inwardReach > 0 {
          Color.clear.frame(width: layout.inwardReach)
        }
      } else {
        if layout.inwardReach > 0 {
          Color.clear.frame(width: layout.inwardReach)
        }
        visual
      }
    }
    .frame(height: trackHeight)
    .contentShape(Rectangle())
    .highPriorityGesture(trimGesture(placement: placement, isLeading: isLeading))
    .onHover { hovering in
      isHoveringHandle = hovering
      if hovering {
        NSCursor.resizeLeftRight.set()
      } else if drag == nil {
        if hoveredBodyClipId != nil {
          NSCursor.openHand.set()
        } else {
          NSCursor.arrow.set()
        }
      }
    }
    .accessibilityLabel(isLeading ? L10n.VideoEditor.clipTrimStartHint : L10n.VideoEditor.clipTrimEndHint)
    .help(isLeading ? L10n.VideoEditor.clipTrimStartHint : L10n.VideoEditor.clipTrimEndHint)
  }

  private func trimGesture(placement: TimelineSequence.Placement, isLeading: Bool) -> some Gesture {
    // Use minimumDistance: 0 so pressing a trim handle never falls through to the
    // clip body gesture and jumps the playhead; mutation begins once travel >= 2 pt.
    // `TimelineScrollHost` moves with `scrollOffset`, so auto-scrolling never lags by a frame.
    DragGesture(minimumDistance: 0, coordinateSpace: .named(Self.coordinateSpace))
      .onChanged { value in
        let clip = placement.clip
        let viewport = state.timelineViewport
        let contentX = value.location.x
        let viewportX = contentX - viewport.scrollOffset
        if drag == nil {
          let extraRightRoom: TimeInterval = (placement.index + 1 < state.clips.count)
            ? max(0, state.clips[placement.index + 1].leadingGap)
            : max(0, clip.sourceDuration - clip.slotEnd)
          let minAllowedSourceStart = max(0, clip.slotStart - clip.leadingGap)
          let maxAllowedSourceEnd = min(clip.sourceDuration, clip.slotEnd + extraRightRoom)
          let allowedMinTimeline: TimeInterval = isLeading
            ? placement.activeStart - (clip.sourceStart - minAllowedSourceStart)
            : placement.activeStart + TimelineClip.minDuration
          let allowedMaxTimeline: TimeInterval = isLeading
            ? placement.activeEnd - TimelineClip.minDuration
            : placement.activeEnd + (maxAllowedSourceEnd - clip.sourceEnd)
          let filteredCandidates = state
            .timelineSnapCandidates(excludingClipId: clip.id)
            .filter { $0.time >= allowedMinTimeline - 0.001 && $0.time <= allowedMaxTimeline + 0.001 }
          drag = DragSession(
            clipId: clip.id,
            fromIndex: placement.index,
            isTrimming: true,
            targetIndex: placement.index,
            anchorActiveStart: placement.activeStart,
            anchorActiveEnd: placement.activeEnd,
            anchorDuration: clip.duration,
            anchorPixelsPerSecond: max(pixelsPerSecond, 0.0001),
            anchorSnapCandidates: filteredCandidates,
            anchorStart: clip.sourceStart,
            anchorEnd: clip.sourceEnd,
            minAllowedSourceStart: minAllowedSourceStart,
            maxAllowedSourceEnd: maxAllowedSourceEnd,
            anchorX: contentX
          )
          autoScroller.beginDrag(viewportX: viewportX)
          NSCursor.resizeLeftRight.set()
        }
        guard var session = drag,
              session.clipId == clip.id,
              session.isTrimming
        else { return }

        if !session.didBeginTrimMutation {
          guard abs(contentX - session.anchorX) >= 2 else { return }
          state.beginClipTrim(id: clip.id)
          session.didBeginTrimMutation = true
          drag = session
        }

        let canScroll = applyTrimDrag(
          clipId: clip.id,
          isLeading: isLeading,
          contentX: contentX,
          session: session
        )
        autoScroller.update(
          viewportX: viewportX,
          viewport: viewport,
          canScrollLeft: canScroll.left,
          canScrollRight: canScroll.right
        ) { liveContentX in
          guard let liveSession = drag,
                liveSession.clipId == clip.id,
                liveSession.isTrimming,
                liveSession.didBeginTrimMutation,
                state.clips.contains(where: { $0.id == clip.id })
          else {
            return (false, false)
          }
          return applyTrimDrag(
            clipId: clip.id,
            isLeading: isLeading,
            contentX: liveContentX,
            session: liveSession
          )
        }
      }
      .onEnded { _ in
        autoScroller.stop()
        if drag?.didBeginTrimMutation == true {
          state.endClipTrim()
        }
        state.timelineSnapGuide.clear()
        drag = nil
        if isHoveringHandle {
          NSCursor.resizeLeftRight.set()
        } else if hoveredBodyClipId != nil {
          NSCursor.openHand.set()
        } else {
          NSCursor.arrow.set()
        }
      }
  }

  /// Applies a trim drag update at `contentX` and reports whether the trimmed edge
  /// still has room to move further left or right (gating edge auto-scroll).
  private func applyTrimDrag(
    clipId: UUID,
    isLeading: Bool,
    contentX: CGFloat,
    session: DragSession
  ) -> (left: Bool, right: Bool) {
    let pps = session.anchorPixelsPerSecond
    let delta = TimeInterval((contentX - session.anchorX) / pps)
    let bypassSnap = !state.isSnappingEnabled || VideoEditorTimelineSnapGuideState.isBypassKeyPressed

    if isLeading {
      let maxStart = max(session.minAllowedSourceStart, session.anchorEnd - TimelineClip.minDuration)
      let rawSourceStart = min(max(session.anchorStart + delta, session.minAllowedSourceStart), maxStart)
      let sequenceEdge = session.anchorActiveStart + (rawSourceStart - session.anchorStart)
      let snapped = VideoEditorTimelineSnapper.snap(
        time: sequenceEdge,
        candidates: session.anchorSnapCandidates,
        pixelsPerSecond: pps,
        isDisabled: bypassSnap
      )
      state.timelineSnapGuide.update(snapped.target)
      let snappedSourceStart = min(
        max(session.anchorStart + (snapped.time - session.anchorActiveStart), session.minAllowedSourceStart),
        maxStart
      )
      state.updateClip(id: clipId, sourceStart: snappedSourceStart)
      return (
        left: snappedSourceStart > session.minAllowedSourceStart + 0.0001,
        right: snappedSourceStart < maxStart - 0.0001
      )
    } else {
      let minEnd = min(session.maxAllowedSourceEnd, session.anchorStart + TimelineClip.minDuration)
      let rawSourceEnd = min(max(session.anchorEnd + delta, minEnd), session.maxAllowedSourceEnd)
      let sequenceEdge = session.anchorActiveEnd + (rawSourceEnd - session.anchorEnd)
      let snapped = VideoEditorTimelineSnapper.snap(
        time: sequenceEdge,
        candidates: session.anchorSnapCandidates,
        pixelsPerSecond: pps,
        isDisabled: bypassSnap
      )
      state.timelineSnapGuide.update(snapped.target)
      let snappedSourceEnd = min(
        max(session.anchorEnd + (snapped.time - session.anchorActiveEnd), minEnd),
        session.maxAllowedSourceEnd
      )
      state.updateClip(id: clipId, sourceEnd: snappedSourceEnd)
      return (
        left: snappedSourceEnd > minEnd + 0.0001,
        right: snappedSourceEnd < session.maxAllowedSourceEnd - 0.0001
      )
    }
  }

  // MARK: - Select / Move / Reorder / Empty-Lane Scrub

  private func scrubTo(_ contentX: CGFloat) {
    let seconds = TimeInterval(contentX / max(pixelsPerSecond, 0.0001))
    state.scrub(to: CMTime(seconds: seconds, preferredTimescale: 600))
  }

  /// Clicking or dragging on empty video lane space (gaps between clips or above a
  /// longer audio track) scrubs the playhead smoothly instead of being dead space.
  private var emptyLaneScrubGesture: some Gesture {
    DragGesture(minimumDistance: 0, coordinateSpace: .named(Self.coordinateSpace))
      .onChanged { value in
        if !state.playbackState.isScrubbing {
          state.startScrubbing()
        }
        scrubTo(value.location.x)
      }
      .onEnded { value in
        scrubTo(value.location.x)
        state.endScrubbing()
      }
  }

  private func bodyGesture(_ placement: TimelineSequence.Placement) -> some Gesture {
    // `TimelineScrollHost` moves with `scrollOffset`, so edge auto-scroll never disagrees
    // with the pointer location by one frame.
    DragGesture(minimumDistance: 0, coordinateSpace: .named(Self.coordinateSpace))
      .onChanged { value in
        let viewport = state.timelineViewport
        let contentX = value.location.x
        let viewportX = contentX - viewport.scrollOffset
        if drag == nil {
          drag = DragSession(
            clipId: placement.clip.id,
            fromIndex: placement.index,
            targetIndex: placement.index,
            anchorActiveStart: placement.activeStart,
            anchorActiveEnd: placement.activeEnd,
            anchorDuration: placement.clip.duration,
            anchorPixelsPerSecond: max(pixelsPerSecond, 0.0001),
            anchorPlacements: state.placements,
            anchorSnapCandidates: state.timelineSnapCandidates(excludingClipId: placement.clip.id),
            resolvedStart: placement.activeStart,
            anchorX: contentX
          )
          autoScroller.beginDrag(viewportX: viewportX)
          // Select on press, not on release, so activation is deterministic.
          state.selectClip(id: placement.clip.id)
        }
        guard var session = drag, session.clipId == placement.clip.id, !session.isTrimming else { return }

        if !session.isMoving {
          guard abs(contentX - session.anchorX) > Self.dragThreshold else { return }
          session.isMoving = true
          NSCursor.closedHand.set()
        }

        applyBodyDrag(contentX: contentX, session: &session)

        let clipId = placement.clip.id
        let canMoveLeft = session.fromIndex > 0 || session.anchorActiveStart > 0.001
        autoScroller.update(
          viewportX: viewportX,
          viewport: viewport,
          canScrollLeft: canMoveLeft,
          canScrollRight: true
        ) { liveContentX in
          guard var liveSession = drag,
                liveSession.clipId == clipId,
                liveSession.isMoving,
                !liveSession.isTrimming,
                state.clips.count == liveSession.anchorPlacements.count,
                state.clips.contains(where: { $0.id == clipId })
          else {
            return (false, false)
          }
          applyBodyDrag(contentX: liveContentX, session: &liveSession)
          let canContinueLeft = liveSession.fromIndex > 0 || liveSession.anchorActiveStart > 0.001
          return (canContinueLeft, true)
        }
      }
      .onEnded { value in
        autoScroller.stop()
        let endedSession = drag
        drag = nil
        state.timelineSnapGuide.clear()
        if isHoveringHandle {
          NSCursor.resizeLeftRight.set()
        } else if hoveredBodyClipId != nil {
          NSCursor.openHand.set()
        } else {
          NSCursor.arrow.set()
        }

        // A click on macOS can finish a zero-distance drag without `onChanged`.
        state.selectClip(id: placement.clip.id)

        let endContentX = value.location.x
        guard let session = endedSession, session.clipId == placement.clip.id, !session.isTrimming else {
          guard endedSession == nil else { return }
          let seconds = TimeInterval(endContentX / max(pixelsPerSecond, 0.0001))
          state.seek(to: CMTime(seconds: seconds, preferredTimescale: 600))
          return
        }

        if session.isReordering, session.targetIndex != session.fromIndex {
          state.moveClip(id: placement.clip.id, toIndex: session.targetIndex)
        } else if session.isMoving, abs(session.resolvedStart - session.anchorActiveStart) > 0.001 {
          state.moveClipOnTimeline(id: placement.clip.id, toActiveStart: session.resolvedStart)
        } else if !session.isMoving {
          // A plain click parks the playhead where you clicked.
          let seconds = TimeInterval(endContentX / max(pixelsPerSecond, 0.0001))
          state.seek(to: CMTime(seconds: seconds, preferredTimescale: 600))
        }
      }
  }

  private func applyBodyDrag(contentX: CGFloat, session: inout DragSession) {
    let pps = session.anchorPixelsPerSecond
    let deltaSeconds = TimeInterval((contentX - session.anchorX) / pps)
    let bypassSnap = !state.isSnappingEnabled || VideoEditorTimelineSnapGuideState.isBypassKeyPressed
    let resolution = VideoEditorClipDragResolver.resolve(
      fromIndex: session.fromIndex,
      anchorActiveStart: session.anchorActiveStart,
      anchorActiveEnd: session.anchorActiveEnd,
      deltaSeconds: deltaSeconds,
      placements: session.anchorPlacements,
      pixelsPerSecond: pps,
      snapCandidates: session.anchorSnapCandidates,
      isSnappingDisabled: bypassSnap
    )

    session.isReordering = resolution.isReordering
    session.targetIndex = resolution.targetIndex
    session.resolvedStart = resolution.resolvedStart
    session.visualOffsetX = resolution.visualOffsetX

    if let snapTarget = resolution.snapTarget {
      state.timelineSnapGuide.update(snapTarget)
    } else {
      state.timelineSnapGuide.clear()
    }

    if drag != session {
      drag = session
    }
  }

  // MARK: - Gap Overlays & Transition Seam Controls

  @ViewBuilder
  private func videoGapOverlay(_ gap: VideoEditorState.VideoTimelineGap) -> some View {
    let startX = x(for: gap.start)
    let endX = x(for: gap.end)
    let width = max(0, endX - startX)
    if width >= 14 {
      let isHovered = hoveredGapClipIndex == gap.clipIndex
      ZStack {
        Radius.rect(Radius.tile)
          .fill(Color.white.opacity(isHovered ? 0.08 : 0.03))
          .overlay(
            Radius.rect(Radius.tile)
              .strokeBorder(
                style: StrokeStyle(lineWidth: 1, dash: [4, 3])
              )
              .foregroundColor(Color.white.opacity(isHovered ? 0.35 : 0.14))
          )

        if width >= 30 {
          Button {
            state.closeGap(beforeClipIndex: gap.clipIndex)
          } label: {
            HStack(spacing: 3) {
              Image(systemName: "arrow.left.and.right")
                .font(.system(size: 8.5, weight: .bold))
              if width >= 84 {
                Text(L10n.VideoEditor.closeGap)
                  .font(.system(size: 9, weight: .semibold))
              }
            }
            .foregroundColor(.white.opacity(isHovered ? 0.96 : 0.72))
            .padding(.horizontal, width >= 84 ? 7 : 5)
            .padding(.vertical, 3)
            .background(
              Color.black.opacity(isHovered ? 0.75 : 0.48),
              in: Capsule(style: .continuous)
            )
            .overlay(
              Capsule(style: .continuous)
                .strokeBorder(Color.white.opacity(isHovered ? 0.35 : 0.14), lineWidth: 0.5)
            )
          }
          .buttonStyle(.plain)
          .opacity(isHovered || width >= 92 ? 1.0 : 0.65)
          .accessibilityLabel(L10n.VideoEditor.closeGap)
          .accessibilityIdentifier("video-editor.close-gap.\(gap.clipIndex)")
          .help(L10n.VideoEditor.closeGapHint(String(format: "%.1fs", gap.duration)))
        }
      }
      .frame(width: max(14, width - 2), height: trackHeight - 6)
      .offset(x: startX + 1)
      .onHover { hovering in
        if hovering {
          hoveredGapClipIndex = gap.clipIndex
        } else if hoveredGapClipIndex == gap.clipIndex {
          hoveredGapClipIndex = nil
        }
      }
      .contextMenu {
        Button {
          state.closeGap(beforeClipIndex: gap.clipIndex)
        } label: {
          Label(L10n.VideoEditor.closeThisGap, systemImage: "arrow.left.and.right")
        }

        if state.removableVideoGaps.count > 1 {
          Button {
            state.closeAllGaps()
          } label: {
            Label(L10n.VideoEditor.closeAllGaps, systemImage: "arrow.left.and.right")
          }
        }
      }
      .zIndex(0.5)
    }
  }

  @ViewBuilder
  private func transitionSeamButton(_ seam: VideoEditorState.AbuttingClipSeam) -> some View {
    let seamX = x(for: seam.cutTime)
    let isActive = seam.transition?.isActive == true
    let activeStyle = seam.transition?.style ?? .none
    let isPresented = Binding<Bool>(
      get: { transitionPopoverClipId == seam.incomingClipId },
      set: { showing in
        transitionPopoverClipId = showing ? seam.incomingClipId : nil
      }
    )

    return Button {
      transitionPopoverClipId = seam.incomingClipId
    } label: {
      Image(systemName: isActive ? activeStyle.systemImage : "diamond")
        .font(.system(size: isActive ? 9 : 8, weight: .bold))
        .foregroundColor(isActive ? .white : .white.opacity(0.78))
        .frame(width: 18, height: 18)
        .background(
          Circle()
            .fill(
              isActive
                ? (activeStyle == .crossfade ? Color.cyan.opacity(0.92) : Color.indigo.opacity(0.92))
                : Color.black.opacity(0.68)
            )
        )
        .overlay(
          Circle()
            .strokeBorder(Color.white.opacity(isActive ? 0.85 : 0.3), lineWidth: 1)
        )
        .shadow(color: .black.opacity(0.45), radius: 2, y: 1)
    }
    .buttonStyle(.plain)
    .background {
      if isActive, seam.effectiveDuration > 0.01 {
        let spanW = max(18, CGFloat(seam.effectiveDuration) * pixelsPerSecond)
        Radius.rect(Radius.ornament)
          .fill(
            (activeStyle == .crossfade ? Color.cyan : Color.indigo).opacity(0.28)
          )
          .overlay(
            Radius.rect(Radius.ornament)
              .strokeBorder(
                (activeStyle == .crossfade ? Color.cyan : Color.indigo).opacity(0.75),
                lineWidth: 1
              )
          )
          .frame(width: spanW, height: trackHeight - 10)
          .allowsHitTesting(false)
      }
    }
    .frame(width: 18, height: trackHeight)
    .accessibilityLabel(
      isActive
        ? L10n.VideoEditor.namedTransition(activeStyle.displayName)
        : L10n.VideoEditor.addTransition
    )
    .accessibilityIdentifier("video-editor.transition-seam.\(seam.incomingClipIndex)")
    .help(
      isActive
        ? L10n.VideoEditor.transitionActiveHint(
          activeStyle.displayName,
          String(format: "%.1fs", seam.effectiveDuration)
        )
        : L10n.VideoEditor.addTransitionHint
    )
    .popover(isPresented: isPresented, arrowEdge: .top) {
      transitionPopoverContent(for: seam)
    }
    .offset(x: seamX - 9)
    .zIndex(4)
  }

  private func transitionPopoverContent(for seam: VideoEditorState.AbuttingClipSeam) -> some View {
    let liveTransition = state.clips
      .first(where: { $0.id == seam.incomingClipId })?
      .leadingTransition
    let currentStyle = liveTransition?.style ?? .none
    let currentDuration = liveTransition?.duration ?? TimelineClipTransition.defaultDuration

    return VStack(alignment: .leading, spacing: 10) {
      HStack {
        Text(L10n.VideoEditor.clipTransition)
          .font(.system(size: 12, weight: .semibold))
          .foregroundColor(.primary)
        Spacer()
        Button {
          transitionPopoverClipId = nil
        } label: {
          Image(systemName: "xmark")
            .font(.system(size: 9.5, weight: .bold))
            .foregroundColor(.secondary)
            .frame(width: 20, height: 20)
            .background(Color.primary.opacity(0.08), in: Circle())
        }
        .buttonStyle(.plain)
        .keyboardShortcut(.cancelAction)
        .accessibilityLabel(L10n.VideoEditor.closeTransitionPopover)
        .help(L10n.Common.close)
      }

      HStack(spacing: 6) {
        ForEach(TimelineClipTransition.Style.allCases, id: \.self) { style in
          let selected = currentStyle == style
          Button {
            state.setClipTransition(
              clipId: seam.incomingClipId,
              style: style,
              duration: currentDuration
            )
          } label: {
            VStack(spacing: 4) {
              Image(systemName: style.systemImage)
                .font(.system(size: 13, weight: .semibold))
              Text(style.displayName)
                .font(.system(size: 10, weight: .medium))
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            }
            .foregroundColor(selected ? .white : .primary)
            .frame(width: 72, height: 44)
            .background(
              Radius.rect(Radius.tile)
                .fill(selected ? Color.accentColor : Color.primary.opacity(0.08))
            )
          }
          .buttonStyle(.plain)
          .accessibilityLabel(L10n.VideoEditor.transitionOptionAccessibility(style.displayName))
        }
      }

      if currentStyle != .none {
        VStack(alignment: .leading, spacing: 5) {
          Text(L10n.Common.duration)
            .font(.system(size: 10.5, weight: .medium))
            .foregroundColor(.secondary)

          HStack(spacing: 5) {
            ForEach(TimelineClipTransition.presetDurations, id: \.self) { preset in
              let isPicked = abs(currentDuration - preset) < 0.05
              Button {
                state.setClipTransition(
                  clipId: seam.incomingClipId,
                  style: currentStyle,
                  duration: preset
                )
              } label: {
                Text(String(format: "%.1fs", preset))
                  .font(.system(size: 10.5, weight: .semibold).monospacedDigit())
                  .foregroundColor(isPicked ? .white : .primary)
                  .padding(.horizontal, 9)
                  .padding(.vertical, 4)
                  .background(
                    Capsule(style: .continuous)
                      .fill(isPicked ? Color.accentColor : Color.primary.opacity(0.08))
                  )
              }
              .buttonStyle(.plain)
            }
          }
        }
      }
    }
    .padding(12)
    .onExitCommand {
      transitionPopoverClipId = nil
    }
  }

  // MARK: - Context Menu

  @ViewBuilder
  private func contextMenu(_ placement: TimelineSequence.Placement) -> some View {
    if placement.clip.freezeFrame != nil {
      Button {
        state.selectClip(id: placement.clip.id)
        if !state.isLeftSidebarVisible || state.leftSidebarPanel != .effects {
          state.selectLeftSidebarPanel(.effects)
        }
      } label: {
        Label(L10n.VideoEffects.freeze, systemImage: "pause.rectangle")
      }
    }
    Button {
      state.selectClip(id: placement.clip.id)
      state.splitAtPlayhead()
    } label: {
      Label(L10n.VideoEditor.splitAtPlayhead, systemImage: "scissors")
    }
    .disabled(!state.canSplitAtPlayhead)

    Button {
      let clipId = placement.clip.id
      Task { @MainActor in
        _ = await state.detachAudio(fromClipId: clipId)
      }
    } label: {
      Label(
        placement.clip.isAudioDetached ? L10n.VideoEditor.audioDetached : L10n.VideoEditor.detachAudio,
        systemImage: "waveform"
      )
    }
    .disabled(!state.canDetachAudio(forClipId: placement.clip.id))

    if placement.index > 0,
       let seam = state.abuttingClipSeams.first(where: { $0.incomingClipId == placement.clip.id }) {
      Menu {
        ForEach(TimelineClipTransition.Style.allCases, id: \.self) { style in
          Button {
            state.setClipTransition(
              clipId: seam.incomingClipId,
              style: style,
              duration: seam.transition?.duration ?? TimelineClipTransition.defaultDuration
            )
          } label: {
            Label(style.displayName, systemImage: style.systemImage)
          }
        }
      } label: {
        Label(L10n.VideoEditor.leadingTransition, systemImage: "square.split.2x1")
      }
    }

    if state.hasRemovableVideoGaps {
      Divider()

      if let gapBefore = state.removableVideoGaps.first(where: { $0.clipIndex == placement.index }) {
        Button {
          state.closeGap(beforeClipIndex: gapBefore.clipIndex)
        } label: {
          Label(L10n.VideoEditor.closeGapBeforeClip, systemImage: "arrow.left.and.right")
        }
      }

      Button {
        state.closeAllGaps()
      } label: {
        Label(L10n.VideoEditor.closeAllGaps, systemImage: "arrow.left.and.right")
      }
    }

    Divider()

    Button {
      state.moveClip(id: placement.clip.id, by: -1)
    } label: {
      Label(L10n.VideoEditor.moveClipLeft, systemImage: "arrow.left")
    }
    .disabled(placement.index == 0)

    Button {
      state.moveClip(id: placement.clip.id, by: 1)
    } label: {
      Label(L10n.VideoEditor.moveClipRight, systemImage: "arrow.right")
    }
    .disabled(placement.index >= state.clips.count - 1)

    Divider()

    Button(role: .destructive) {
      state.removeClip(id: placement.clip.id)
    } label: {
      Label(L10n.VideoEditor.removeClip, systemImage: "trash")
    }
    .disabled(state.clips.count <= 1)
  }

  private func tooltip(for clip: TimelineClip) -> String {
    clip.url?.lastPathComponent ?? L10n.VideoEditor.clipPrimaryLabel
  }
}

/// Pure, allocation-free clip body drag resolution separating free gap positioning
/// from clip reordering so clips move smoothly across abutting seams and unequal-length
/// clips can always be swapped in either direction.
nonisolated enum VideoEditorClipDragResolver {
  struct TrimHandleEdgeLayout: Equatable, Sendable {
    let handleWidth: CGFloat
    let inwardReach: CGFloat
    let outwardOffset: CGFloat

    /// How many points of the clip's interior `[0, clipWidth]` this handle occupies.
    var inwardFootprint: CGFloat {
      max(0, handleWidth - outwardOffset) + inwardReach
    }
  }

  struct TrimHandlePairLayout: Equatable, Sendable {
    let leading: TrimHandleEdgeLayout
    let trailing: TrimHandleEdgeLayout
  }

  /// Preferred grabbable body span kept between leading and trailing trim handles.
  static let minGrabbableBodyWidth: CGFloat = 12

  /// Computes leading and trailing trim handle geometries for a selected clip.
  ///
  /// - Clips >= 48 pt use standard inward handles (`12 pt` + `4 pt` reach, zero outward bleed).
  /// - Clips 36...47 pt keep `12 pt` inward handles without extra reach (`0` bleed).
  /// - Narrow clips (< 36 pt, e.g., clips trimmed down to `0.1 s` even at max 20× zoom) keep
  ///   handles always accessible by shifting them outward into available strip space so the user
  ///   can always extend the clip back out while leaving a grabbable body center for drag/swap.
  static func trimHandleLayout(
    forClipWidth clipWidth: CGFloat,
    leadingSpace: CGFloat,
    trailingSpace: CGFloat,
    defaultHandleWidth: CGFloat = 12,
    defaultReach: CGFloat = 4
  ) -> TrimHandlePairLayout {
    if clipWidth >= 48 {
      let edge = TrimHandleEdgeLayout(
        handleWidth: defaultHandleWidth,
        inwardReach: defaultReach,
        outwardOffset: 0
      )
      return TrimHandlePairLayout(leading: edge, trailing: edge)
    }

    if clipWidth >= 36 {
      let edge = TrimHandleEdgeLayout(
        handleWidth: defaultHandleWidth,
        inwardReach: 0,
        outwardOffset: 0
      )
      return TrimHandlePairLayout(leading: edge, trailing: edge)
    }

    let desiredBody = min(minGrabbableBodyWidth, max(8, clipWidth - 4))
    let inwardBudget = max(2, floor((clipWidth - desiredBody) / 2))
    let targetHandleWidth: CGFloat = clipWidth >= 32 ? defaultHandleWidth : min(defaultHandleWidth, 9)
    let neededOutward = max(0, targetHandleWidth - inwardBudget)

    func edge(availableOutwardSpace: CGFloat) -> TrimHandleEdgeLayout {
      let outward = min(neededOutward, max(0, availableOutwardSpace))
      let width = min(targetHandleWidth, max(4, inwardBudget + outward))
      return TrimHandleEdgeLayout(handleWidth: width, inwardReach: 0, outwardOffset: outward)
    }

    return TrimHandlePairLayout(
      leading: edge(availableOutwardSpace: leadingSpace),
      trailing: edge(availableOutwardSpace: trailingSpace)
    )
  }

  struct Resolution: Equatable, Sendable {
    let isReordering: Bool
    let targetIndex: Int
    let resolvedStart: TimeInterval
    let visualOffsetX: CGFloat
    let snapTarget: VideoEditorTimelineSnapper.SnapTarget?
  }

  static func resolve(
    fromIndex: Int,
    anchorActiveStart: TimeInterval,
    anchorActiveEnd: TimeInterval,
    deltaSeconds: TimeInterval,
    placements: [TimelineSequence.Placement],
    pixelsPerSecond: CGFloat,
    snapCandidates: [VideoEditorTimelineSnapper.SnapTarget],
    isSnappingDisabled: Bool
  ) -> Resolution {
    let duration = max(0, anchorActiveEnd - anchorActiveStart)
    let unclampedStart = anchorActiveStart + deltaSeconds
    let unclampedEnd = anchorActiveEnd + deltaSeconds

    let candidateIndex = reorderTargetIndex(
      unclampedStart: unclampedStart,
      unclampedEnd: unclampedEnd,
      deltaSeconds: deltaSeconds,
      fromIndex: fromIndex,
      in: placements
    )

    if candidateIndex != fromIndex {
      let visualStart = max(0, unclampedStart)
      return Resolution(
        isReordering: true,
        targetIndex: candidateIndex,
        resolvedStart: visualStart,
        visualOffsetX: CGFloat(visualStart - anchorActiveStart) * pixelsPerSecond,
        snapTarget: nil
      )
    }

    let minStart: TimeInterval = (fromIndex > 0 && placements.indices.contains(fromIndex - 1))
      ? placements[fromIndex - 1].activeEnd
      : 0
    let nextStart: TimeInterval? = (fromIndex + 1 < placements.count)
      ? placements[fromIndex + 1].activeStart
      : nil
    let maxFreeStart: TimeInterval? = nextStart.map { max(minStart, $0 - duration) }

    // Fast path: pushing directly into an abutting neighbour (no gap to close) skips
    // snap-target scanning completely and glides smoothly toward reorder.
    let hasLeftGap = fromIndex > 0 && anchorActiveStart > minStart + 0.001
    let hasRightGap = maxFreeStart.map { $0 > anchorActiveStart + 0.001 } ?? false
    if !hasLeftGap, fromIndex > 0, unclampedStart < minStart {
      let visualStart = max(0, unclampedStart)
      return Resolution(
        isReordering: false,
        targetIndex: fromIndex,
        resolvedStart: minStart,
        visualOffsetX: CGFloat(visualStart - anchorActiveStart) * pixelsPerSecond,
        snapTarget: nil
      )
    }
    if !hasRightGap, let maxFreeStart, unclampedStart > maxFreeStart {
      let visualStart = max(0, unclampedStart)
      return Resolution(
        isReordering: false,
        targetIndex: fromIndex,
        resolvedStart: maxFreeStart,
        visualOffsetX: CGFloat(visualStart - anchorActiveStart) * pixelsPerSecond,
        snapTarget: nil
      )
    }

    let rawStart = max(0, unclampedStart)
    let snapped = VideoEditorTimelineSnapper.snapRange(
      start: rawStart,
      duration: duration,
      candidates: snapCandidates,
      pixelsPerSecond: pixelsPerSecond,
      isDisabled: isSnappingDisabled
    )

    var clampedStart = max(minStart, snapped.start)
    if let maxFreeStart {
      clampedStart = min(clampedStart, maxFreeStart)
    }

    // Preserve magnetic detent when closing a real gap against a neighbour,
    // then break smoothly over the neighbour once past the snap radius.
    let snappedToLeftNeighbor = hasLeftGap && abs(snapped.start - minStart) < 0.001
    let snappedToRightNeighbor = hasRightGap && (maxFreeStart.map { abs(snapped.start - $0) < 0.001 } ?? false)

    let isPushingLeftIntoNeighbor = fromIndex > 0 && unclampedStart < minStart && !snappedToLeftNeighbor
    let isPushingRightIntoNeighbor = (maxFreeStart.map { unclampedStart > $0 } ?? false) && !snappedToRightNeighbor

    if isPushingLeftIntoNeighbor || isPushingRightIntoNeighbor {
      let visualStart = max(0, unclampedStart)
      return Resolution(
        isReordering: false,
        targetIndex: fromIndex,
        resolvedStart: clampedStart,
        visualOffsetX: CGFloat(visualStart - anchorActiveStart) * pixelsPerSecond,
        snapTarget: nil
      )
    }

    let snapTarget = abs(clampedStart - snapped.start) < 0.001 ? snapped.target : nil
    return Resolution(
      isReordering: false,
      targetIndex: fromIndex,
      resolvedStart: clampedStart,
      visualOffsetX: CGFloat(clampedStart - anchorActiveStart) * pixelsPerSecond,
      snapTarget: snapTarget
    )
  }

  /// Target reorder index when the dragged clip's leading edge (dragging left) or
  /// trailing edge (dragging right) crosses a neighbour's midpoint.
  static func reorderTargetIndex(
    unclampedStart: TimeInterval,
    unclampedEnd: TimeInterval,
    deltaSeconds: TimeInterval,
    fromIndex: Int,
    in placements: [TimelineSequence.Placement]
  ) -> Int {
    guard placements.count > 1, placements.indices.contains(fromIndex) else {
      return min(max(0, fromIndex), max(0, placements.count - 1))
    }
    var target = fromIndex
    if deltaSeconds < 0 {
      for idx in stride(from: fromIndex - 1, through: 0, by: -1) {
        let mid = (placements[idx].activeStart + placements[idx].activeEnd) / 2
        if unclampedStart < mid {
          target = idx
        } else {
          break
        }
      }
    } else if deltaSeconds > 0 {
      for idx in (fromIndex + 1) ..< placements.count {
        let mid = (placements[idx].activeStart + placements[idx].activeEnd) / 2
        if unclampedEnd > mid {
          target = idx
        } else {
          break
        }
      }
    }
    return target
  }

  /// Edge hot-zone width in points near the viewport's leading/trailing edges.
  static let autoScrollEdgeZone: CGFloat = 36
  /// Minimum and maximum auto-scroll speeds in content points per second.
  static let autoScrollMinSpeed: CGFloat = 180
  static let autoScrollMaxSpeed: CGFloat = 1_200

  /// Computes the horizontal scroll offset delta for one auto-scroll tick while dragging
  /// near the viewport's leading or trailing edge on a zoomed-in timeline.
  static func edgeAutoScrollDelta(
    viewportX: CGFloat,
    viewportWidth: CGFloat,
    scrollOffset: CGFloat,
    contentWidth: CGFloat,
    dragDirectionX: CGFloat,
    dt: TimeInterval,
    canScrollLeft: Bool = true,
    canScrollRight: Bool = true
  ) -> CGFloat {
    guard dt > 0, dt.isFinite,
          viewportX.isFinite, viewportWidth.isFinite,
          scrollOffset.isFinite, contentWidth.isFinite, dragDirectionX.isFinite,
          viewportWidth > 0, contentWidth > viewportWidth + 0.5
    else {
      return 0
    }

    let clampedDt = CGFloat(min(dt, 0.05))
    let maxOffset = contentWidth - viewportWidth
    let clampedOffset = max(0, min(scrollOffset, maxOffset))
    let edgeZone = min(autoScrollEdgeZone, viewportWidth * 0.25)
    guard edgeZone > 0 else { return 0 }

    if canScrollLeft, viewportX < edgeZone, clampedOffset > 0.001, dragDirectionX < 0 || viewportX <= 0 {
      let depth = min(1, max(0, (edgeZone - viewportX) / edgeZone))
      let speed = autoScrollMinSpeed + depth * depth * (autoScrollMaxSpeed - autoScrollMinSpeed)
      return -min(clampedOffset, speed * clampedDt)
    }

    let trailingDist = viewportWidth - viewportX
    if canScrollRight, trailingDist < edgeZone, clampedOffset < maxOffset - 0.001, dragDirectionX > 0 || trailingDist <= 0 {
      let depth = min(1, max(0, (edgeZone - trailingDist) / edgeZone))
      let speed = autoScrollMinSpeed + depth * depth * (autoScrollMaxSpeed - autoScrollMinSpeed)
      return min(maxOffset - clampedOffset, speed * clampedDt)
    }

    return 0
  }
}

/// Runs a 60 Hz `.common`-mode timer only while a clip drag/trim hovers inside a zoomed
/// timeline's leading or trailing edge zone, stopping automatically at boundaries or release.
@MainActor
private final class VideoEditorClipDragAutoScroller: ObservableObject {
  private var timer: Timer?
  private var lastTickTime: CFTimeInterval = 0
  private var anchorViewportX: CGFloat = 0
  private var lastViewportX: CGFloat = 0
  private var viewportX: CGFloat = 0
  private var travelDirectionX: CGFloat = 0
  private var canScrollLeft = true
  private var canScrollRight = true
  private weak var viewport: VideoEditorTimelineViewport?
  private var onScroll: ((CGFloat) -> (left: Bool, right: Bool))?

  /// Explicit and nonisolated: avoids macOS 13-15 swift_task_deinitOnExecutor abort (#668).
  nonisolated deinit {}

  func beginDrag(viewportX: CGFloat) {
    stop()
    anchorViewportX = viewportX
    lastViewportX = viewportX
    self.viewportX = viewportX
    travelDirectionX = 0
  }

  func update(
    viewportX: CGFloat,
    viewport: VideoEditorTimelineViewport,
    canScrollLeft: Bool,
    canScrollRight: Bool,
    onScroll: @escaping (CGFloat) -> (left: Bool, right: Bool)
  ) {
    let stepX = viewportX - lastViewportX
    if abs(stepX) >= 0.5 {
      travelDirectionX = stepX
      lastViewportX = viewportX
    } else if travelDirectionX == 0, abs(viewportX - anchorViewportX) >= 0.5 {
      travelDirectionX = viewportX - anchorViewportX
    }

    if self.viewport !== viewport {
      self.viewport?.isAutoScrolling = false
    }
    self.viewportX = viewportX
    self.canScrollLeft = canScrollLeft
    self.canScrollRight = canScrollRight
    self.viewport = viewport
    self.onScroll = onScroll

    let probe = VideoEditorClipDragResolver.edgeAutoScrollDelta(
      viewportX: viewportX,
      viewportWidth: viewport.viewportWidth,
      scrollOffset: viewport.scrollOffset,
      contentWidth: viewport.contentWidth,
      dragDirectionX: travelDirectionX,
      dt: 1.0 / 60.0,
      canScrollLeft: canScrollLeft,
      canScrollRight: canScrollRight
    )
    if abs(probe) > 0.001 {
      startIfNeeded()
    } else {
      stop()
    }
  }

  func stop() {
    timer?.invalidate()
    timer = nil
    lastTickTime = 0
    viewport?.isAutoScrolling = false
    onScroll = nil
    viewport = nil
  }

  private func startIfNeeded() {
    guard timer == nil else { return }
    viewport?.isAutoScrolling = true
    lastTickTime = CACurrentMediaTime()
    let scheduled = Timer(timeInterval: 1.0 / 60.0, repeats: true) { [weak self] timer in
      MainActor.assumeIsolated {
        guard let self else {
          timer.invalidate()
          return
        }
        self.tick()
      }
    }
    RunLoop.main.add(scheduled, forMode: .common)
    timer = scheduled
  }

  private func tick() {
    guard NSApp?.isActive == true,
          let viewport,
          let onScroll
    else {
      stop()
      return
    }
    let now = CACurrentMediaTime()
    let dt = max(0, now - lastTickTime)
    lastTickTime = now
    guard dt > 0 else { return }

    let delta = VideoEditorClipDragResolver.edgeAutoScrollDelta(
      viewportX: viewportX,
      viewportWidth: viewport.viewportWidth,
      scrollOffset: viewport.scrollOffset,
      contentWidth: viewport.contentWidth,
      dragDirectionX: travelDirectionX,
      dt: dt,
      canScrollLeft: canScrollLeft,
      canScrollRight: canScrollRight
    )
    guard abs(delta) > 0.001 else {
      stop()
      return
    }
    let before = viewport.scrollOffset
    viewport.setScrollOffset(before + delta)
    guard abs(viewport.scrollOffset - before) > 0.001 else {
      stop()
      return
    }
    let liveContentX = viewport.scrollOffset + viewportX
    let allowed = onScroll(liveContentX)
    canScrollLeft = allowed.left
    canScrollRight = allowed.right
    if (delta < 0 && !allowed.left) || (delta > 0 && !allowed.right) {
      stop()
    }
  }
}
