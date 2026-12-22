//
//  VideoEditorZoomTimelineTrack.swift
//  Snapzy
//
//  Timeline track displaying zoom segments with interactive blocks
//

import AVFoundation
import SwiftUI

/// Timeline track for zoom segments - all gestures handled at track level
struct ZoomTimelineTrack: View, Equatable {
  static func == (lhs: Self, rhs: Self) -> Bool {
    lhs.state === rhs.state && lhs.timelineWidth == rhs.timelineWidth && lhs.visibleRange == rhs.visibleRange
  }

  let state: VideoEditorState
  @StateObject private var observation: VideoEditorTimelineObservation
  let timelineWidth: CGFloat
  var visibleRange: ClosedRange<CGFloat>?

  init(state: VideoEditorState, timelineWidth: CGFloat, visibleRange: ClosedRange<CGFloat>? = nil) {
    self.state = state
    self.timelineWidth = timelineWidth
    self.visibleRange = visibleRange
    _observation = StateObject(wrappedValue: VideoEditorTimelineObservation(state: state, surface: .zoom))
  }

  private let trackHeight: CGFloat = 40
  private let blockHeight: CGFloat = 32
  /// Floor for the "click to add" ghost only; real blocks draw at true width.
  private let minPlaceholderWidth: CGFloat = 12
  private let dragModelUpdateInterval: TimeInterval = 1.0 / 30.0

  // MARK: - Drag State (Track-Level)

  @State private var dragMode: DragMode = .none
  @State private var dragSegmentId: UUID?
  @State private var dragInitialStartTime: TimeInterval = 0
  @State private var dragInitialEndTime: TimeInterval = 0
  /// Pointer-to-anchor offset captured at drag begin, so the grabbed start, end
  /// or body stays under the pointer instead of jumping to it.
  @State private var dragGrabTimelineOffset: TimeInterval = 0
  /// Room the dragged block may occupy. Zooms may overlap, so this is the whole track.
  @State private var dragGaps: [ClosedRange<TimeInterval>] = []
  @State private var dragPreviewSegment: ZoomSegment?
  @State private var lastDragModelUpdateTime: TimeInterval = 0

  // MARK: - Hover State (Placeholder Preview)

  @State private var isHovering: Bool = false
  @State private var hoverLocation: CGPoint = .zero
  @State private var activeCursor: NSCursor?
  @State private var resolvedHover: HoverState = .none

  private enum DragMode {
    case none
    case position // Dragging entire segment
    case startEdge // Dragging left edge
    case endEdge // Dragging right edge
  }

  private enum SegmentEdge: Equatable {
    case start
    case end
  }

  private struct HoverState: Equatable {
    let segmentId: UUID?
    let edge: SegmentEdge?

    static let none = HoverState(segmentId: nil, edge: nil)
  }

  private typealias SegmentLayout = TimelineSegmentBlockGeometry

  // MARK: - Computed Properties

  /// The track's drawing axis: sequence time, matching the ruler and playhead.
  private var videoDuration: TimeInterval {
    CMTimeGetSeconds(state.timelineDuration)
  }

  /// Structural timeline time under a pointer x. The effect track uses this same
  /// coordinate for drawing, hit testing, and mutation.
  private func sequenceTime(atX x: CGFloat) -> TimeInterval? {
    guard videoDuration > 0, timelineWidth > 0 else { return nil }
    return (x / timelineWidth) * videoDuration
  }

  // MARK: - Hover Computed Properties

  private var hoverSequenceTime: TimeInterval? {
    sequenceTime(atX: hoverLocation.x)
  }

  private var hoverState: HoverState {
    isHovering && dragMode == .none ? resolvedHover : .none
  }

  private var isHoveringOverSegment: Bool {
    resolvedHover.segmentId != nil
  }

  private var shouldShowPlaceholder: Bool {
    guard isHovering, dragMode == .none, !isHoveringOverSegment,
          let hoverSequence = hoverSequenceTime
    else { return false }
    // Do not offer a block over an inactive trim slot, but inserted video is a valid
    // host because effects are independent from clip identity.
    return state.isPlayableMaterial(atSequence: hoverSequence)
  }

  private var placeholderWidth: CGFloat {
    guard videoDuration > 0 else { return minPlaceholderWidth }
    let logicalWidth = (ZoomSegment.defaultDuration / videoDuration) * timelineWidth
    return min(timelineWidth, max(minPlaceholderWidth, logicalWidth))
  }

  private var placeholderX: CGFloat {
    // Center placeholder on mouse position
    let centeredX = hoverLocation.x - (placeholderWidth / 2)
    // Clamp to track bounds
    return max(0, min(centeredX, timelineWidth - placeholderWidth))
  }

  // MARK: - Body

  var body: some View {
    let _ = observation.revision
    let hover = hoverState

    ZStack(alignment: .leading) {
      // Track background (recessed lane)
      TimelineTrackLaneWell()
        .frame(height: trackHeight)

      // Track label
      HStack {
        Image(systemName: "plus.magnifyingglass")
          .font(.system(size: 9))
          .foregroundColor(.secondary)
        Text(L10n.VideoEditor.zooms)
          .font(.system(size: 9, weight: .medium))
          .foregroundColor(.secondary)
        Spacer()
      }
      .padding(.leading, 6)
      .allowsHitTesting(false)

      // Zoom blocks (visual only - gestures handled at track level).
      // Blocks stay on the structural effect track. Playback/export later projects
      // their ranges over active clip material and collapses trim gaps.
      ForEach(visibleSegments) { segment in
        let displaySegment = dragPreviewSegment?.id == segment.id ? dragPreviewSegment ?? segment : segment
        if let span = displaySpan(for: displaySegment), let layout = layout(for: span) {
          ZoomBlockVisual(
            segment: displaySegment,
            isSelected: state.selectedZoomId == segment.id,
            isDragging: dragSegmentId == segment.id,
            isHovered: hover.segmentId == segment.id,
            isEdgeHovered: hover.segmentId == segment.id && hover.edge != nil,
            blockX: layout.drawStartX,
            blockWidth: layout.drawWidth
          )
          .equatable()
        }
      }

      // Placeholder preview for adding new zoom
      if shouldShowPlaceholder {
        ZoomPlaceholderView(
          width: placeholderWidth,
          xPosition: placeholderX
        )
      }
    }
    .accessibilityIdentifier("video-editor.zoom-track")
    .frame(height: trackHeight)
    .clipShape(Radius.rect(Radius.tile))
    .contentShape(Rectangle())
    // The track owns the drag. Giving it priority prevents the tap/context
    // recognizers from competing for the same mouse sequence and leaving the
    // terminal event to the window responder chain.
    .highPriorityGesture(unifiedDragGesture)
    .onTapGesture(count: 2) { location in
      handleDoubleTap(at: location)
    }
    .onTapGesture { location in
      handleTap(at: location)
    }
    .onContinuousHover { phase in
      switch phase {
      case .active(let location):
        isHovering = true
        hoverLocation = location
        updateHover(at: location)
      case .ended:
        isHovering = false
        resolvedHover = .none
        clearCursor()
      }
    }
    .onChange(of: observation.revision) { _ in
      if isHovering {
        updateHover(at: hoverLocation)
      }
    }
    .contextMenu {
      trackContextMenu
    }
    .onDisappear {
      endDrag()
      clearCursor()
    }
  }

  // MARK: - Cursor

  private func updateHover(at location: CGPoint) {
    guard dragMode == .none else { return }
    if let (segment, layout) = interactionSegment(atX: location.x) {
      let zone = layout.zone(atX: location.x)
      let edge: SegmentEdge? = zone == .startEdge ? .start : (zone == .endEdge ? .end : nil)
      let hover = HoverState(segmentId: segment.id, edge: edge)
      if hover != resolvedHover {
        resolvedHover = hover
      }
      setCursor(edge != nil ? .resizeLeftRight : .pointingHand)
    } else {
      if resolvedHover != .none {
        resolvedHover = .none
      }
      setCursor(.crosshair)
    }
  }

  private func setCursor(_ cursor: NSCursor) {
    guard activeCursor !== cursor else { return }
    activeCursor = cursor
    // `push`/`pop` use one process-global stack. SwiftUI can recreate or
    // overlap hover responders during a drag, which makes that stack
    // unbalanced. Setting the current cursor is idempotent and has no stack
    // ownership to leak across view updates.
    cursor.set()
  }

  private func clearCursor() {
    guard activeCursor != nil else { return }
    activeCursor = nil
    NSCursor.arrow.set()
  }

  // MARK: - Unified Drag Gesture

  private var unifiedDragGesture: some Gesture {
    DragGesture(minimumDistance: 3)
      .onChanged { value in
        if dragMode == .none {
          // Determine what we're dragging based on start location
          beginDrag(at: value.startLocation)
        }
        continueDrag(at: value.location)
      }
      .onEnded { value in
        continueDrag(at: value.location)
        endDrag()
      }
  }

  private func beginDrag(at location: CGPoint) {
    PerfSignpost.VideoEditor.event("SegmentDragBegin")
    guard let (segment, segmentLayout) = interactionSegment(atX: location.x) else {
      dragMode = .none
      return
    }

    dragSegmentId = segment.id
    dragInitialStartTime = segment.startTime
    dragInitialEndTime = segment.endTime
    dragPreviewSegment = segment
    lastDragModelUpdateTime = 0
    dragGaps = [0 ... max(0, videoDuration)]

    switch segmentLayout.zone(atX: location.x) {
    case .startEdge: dragMode = .startEdge
    case .endEdge: dragMode = .endEdge
    default: dragMode = .position
    }
    // Anchor the grab directly on the effect track. No clip/source conversion is
    // involved, so crossing a seam remains a continuous 1:1 drag.
    dragGrabTimelineOffset = VideoEditorTimelineSegmentDragResolver.grabOffset(
      mode: resolverMode,
      pointerTime: sequenceTime(atX: location.x) ?? segment.startTime,
      initial: segment.startTime ... segment.endTime
    )

    // Select the segment being dragged
    state.selectZoom(id: segment.id)
    state.beginZoomEdit(id: segment.id)
  }

  private func continueDrag(at location: CGPoint) {
    let interval = PerfSignpost.VideoEditor.beginInterval("SegmentPointerUpdate")
    defer { PerfSignpost.VideoEditor.endInterval(interval) }
    guard let segmentId = dragSegmentId,
          let segment = state.zoomSegments.first(where: { $0.id == segmentId })
    else {
      return
    }

    guard let pointerSequence = sequenceTime(atX: location.x) else { return }

    let previewSegment = previewSegment(from: segment, anchorTimeline: pointerSequence)
    dragPreviewSegment = previewSegment
    commitDragPreviewIfNeeded(previewSegment)
  }

  private var resolverMode: VideoEditorTimelineSegmentDragResolver.Mode {
    switch dragMode {
    case .startEdge: .startEdge
    case .endEdge: .endEdge
    case .position, .none: .move
    }
  }

  private func previewSegment(from segment: ZoomSegment, anchorTimeline: TimeInterval) -> ZoomSegment {
    guard dragMode != .none else {
      state.timelineSnapGuide.clear()
      return segment
    }
    let initial = dragInitialStartTime ... dragInitialEndTime
    let pixelsPerSecond = videoDuration > 0 ? timelineWidth / CGFloat(videoDuration) : 0
    let candidates = state.timelineSnapCandidates(excludingZoomId: segment.id)
    let bypassSnap = !state.isSnappingEnabled || VideoEditorTimelineSnapGuideState.isBypassKeyPressed
    let rawAnchor = anchorTimeline - dragGrabTimelineOffset

    let snappedAnchor: TimeInterval
    let snapTarget: VideoEditorTimelineSnapper.SnapTarget?
    if dragMode == .position {
      let snapped = VideoEditorTimelineSnapper.snapRange(
        start: rawAnchor,
        duration: initial.upperBound - initial.lowerBound,
        candidates: candidates,
        pixelsPerSecond: pixelsPerSecond,
        isDisabled: bypassSnap
      )
      snapTarget = snapped.target
      snappedAnchor = snapped.start
    } else {
      let snapped = VideoEditorTimelineSnapper.snap(
        time: rawAnchor,
        candidates: candidates,
        pixelsPerSecond: pixelsPerSecond,
        isDisabled: bypassSnap
      )
      snapTarget = snapped.target
      snappedAnchor = snapped.time
    }

    let range = VideoEditorTimelineSegmentDragResolver.resolve(
      mode: resolverMode,
      time: snappedAnchor,
      initial: initial,
      minDuration: ZoomSegment.minDuration,
      gaps: dragGaps
    )
    // Only show the guide when the snap survived clamping.
    let resolvedAnchor = dragMode == .endEdge ? range.upperBound : range.lowerBound
    state.timelineSnapGuide.update(abs(resolvedAnchor - snappedAnchor) < 1e-6 ? snapTarget : nil)
    var preview = segment
    preview.startTime = range.lowerBound
    preview.duration = range.upperBound - range.lowerBound
    return preview
  }

  private func commitDragPreviewIfNeeded(_ segment: ZoomSegment, force: Bool = false) {
    let now = ProcessInfo.processInfo.systemUptime
    guard force || now - lastDragModelUpdateTime >= dragModelUpdateInterval else { return }

    state.updateZoom(
      id: segment.id,
      startTime: segment.startTime,
      duration: segment.duration
    )
    lastDragModelUpdateTime = now
  }

  private func endDrag() {
    guard let id = dragSegmentId else { return }
    PerfSignpost.VideoEditor.event("SegmentDragEnd")
    if let dragPreviewSegment {
      commitDragPreviewIfNeeded(dragPreviewSegment, force: true)
    }

    state.endZoomEdit(id: id)
    state.timelineSnapGuide.clear()
    dragMode = .none
    dragSegmentId = nil
    dragPreviewSegment = nil
    dragGaps = []
    lastDragModelUpdateTime = 0
    if isHovering {
      updateHover(at: hoverLocation)
    }
  }

  // MARK: - Tap Handling

  private func handleTap(at location: CGPoint) {
    if let (segment, _) = interactionSegment(atX: location.x) {
      // Tapped on existing segment - activate it for editing (select + sidebar).
      state.openZoomConfiguration(id: segment.id)
      return
    }
    // Tapped on empty area - add new zoom centered at tap position. Inserted clips
    // are valid hosts; inactive trim slots remain ignored for direct add gestures.
    guard let tappedSequence = sequenceTime(atX: location.x),
          state.isPlayableMaterial(atSequence: tappedSequence)
    else { return }
    state.addZoom(at: tappedSequence)
  }

  private func handleDoubleTap(at location: CGPoint) {
    guard let (segment, _) = interactionSegment(atX: location.x) else { return }
    state.openZoomConfiguration(id: segment.id)
  }

  // MARK: - Context Menu

  @ViewBuilder
  private var trackContextMenu: some View {
    Button {
      // Add at hover position if hovering, otherwise at playhead
      let addTime = hoverSequenceTime ?? CMTimeGetSeconds(state.currentTime)
      state.addZoom(at: addTime)
    } label: {
      Label(
        isHovering ? L10n.VideoEditor.addZoomHere : L10n.VideoEditor.addZoomAtPlayhead,
        systemImage: "plus.magnifyingglass"
      )
    }

    if state.hasMouseTrackingData {
      Button {
        state.requestSmartAutoZoom(style: state.smartAutoZoomStyle)
      } label: {
        Label(L10n.VideoEditor.smartAutoZoomGenerate, systemImage: "viewfinder")
      }
      .disabled(state.isGeneratingSmartAutoZoom)
    }

    if state.selectedZoomId != nil {
      Divider()

      Button {
        if let id = state.selectedZoomId {
          state.toggleZoomEnabled(id: id)
        }
      } label: {
        if let segment = state.selectedZoomSegment {
          Label(
            segment.isEnabled ? L10n.VideoEditor.disableZoom : L10n.VideoEditor.enableZoom,
            systemImage: segment.isEnabled ? "eye.slash" : "eye"
          )
        }
      }

      Button(role: .destructive) {
        if let id = state.selectedZoomId {
          state.removeZoom(id: id)
        }
      } label: {
        Label(L10n.VideoEditor.deleteZoom, systemImage: "trash")
      }
    }

    if !state.zoomSegments.isEmpty {
      Divider()

      Button(role: .destructive) {
        state.zoomSegments.removeAll()
        state.selectedZoomId = nil
      } label: {
        Label(L10n.VideoEditor.removeAllZooms, systemImage: "trash.fill")
      }
    }
  }

  private func addZoomAtPlayhead() {
    let currentTime = CMTimeGetSeconds(state.currentTime)
    state.addZoom(at: currentTime)
  }

  // MARK: - Layout & Hit Testing

  /// True-time span of a segment on the independent structural timeline. Trimmed
  /// slots remain visible in this editing axis, so reorder does not alter the span.
  private func displaySpan(for segment: ZoomSegment) -> ClosedRange<TimeInterval>? {
    guard videoDuration > 0 else { return nil }
    let start = max(0, min(segment.startTime, videoDuration))
    let end = min(videoDuration, max(start, segment.endTime))
    guard end - start > 0.0001 else { return nil }
    return start ... end
  }

  /// Block geometry drawn at the segment's true duration.
  private func layout(for span: ClosedRange<TimeInterval>) -> SegmentLayout? {
    TimelineSegmentBlockGeometry(span: span, timelineDuration: videoDuration, trackWidth: timelineWidth)
  }

  /// Segments with somewhere true to sit — the drawable set.
  private var visibleSegments: [ZoomSegment] {
    state.zoomSegments.filter { segment in
      guard let span = displaySpan(for: segment), let layout = layout(for: span) else { return false }
      if segment.id == dragSegmentId || segment.id == state.selectedZoomId {
        return true
      }
      guard let visibleRange else { return true }
      return layout.hitEndX >= visibleRange.lowerBound && layout.hitStartX <= visibleRange.upperBound
    }
  }

  /// Hit test under a pointer x. The true span answers first so what a block
  /// covers in time is what it activates; the grab area around short blocks is
  /// the fallback, resolved by nearest centre. Dead segments never answer.
  private func interactionSegment(atX x: CGFloat) -> (segment: ZoomSegment, layout: SegmentLayout)? {
    var trueWinner: (segment: ZoomSegment, layout: SegmentLayout)?
    var hitWinner: (segment: ZoomSegment, layout: SegmentLayout)?
    func preferred(_ candidate: (segment: ZoomSegment, layout: SegmentLayout),
                   over winner: (segment: ZoomSegment, layout: SegmentLayout)?) -> Bool {
      guard let winner else { return true }
      if winner.segment.id == state.selectedZoomId {
        return false
      }
      if candidate.segment.id == state.selectedZoomId {
        return true
      }
      // Iteration follows authored order; equal distance replaces with later index.
      return abs(candidate.layout.centerX - x) <= abs(winner.layout.centerX - x)
    }
    for segment in state.zoomSegments {
      guard let span = displaySpan(for: segment), let layout = layout(for: span) else { continue }
      let candidate = (segment, layout)
      if layout.containsTrueSpan(x: x), preferred(candidate, over: trueWinner) {
        trueWinner = candidate
      }
      if layout.contains(x: x), preferred(candidate, over: hitWinner) {
        hitWinner = candidate
      }
    }
    return trueWinner ?? hitWinner
  }
}

// MARK: - Zoom Block Visual (No Gestures)

/// Visual-only zoom block - all interactions handled by parent track
private struct ZoomBlockVisual: View, Equatable {
  let segment: ZoomSegment
  let isSelected: Bool
  let isDragging: Bool
  let isHovered: Bool
  let isEdgeHovered: Bool
  let blockX: CGFloat
  let blockWidth: CGFloat

  private let handleWidth: CGFloat = 8
  private let blockHeight: CGFloat = 32
  /// Below this width the block is a plain bar: no icon, no grips.
  private let iconContentThreshold: CGFloat = 22
  /// Minimum block width that fits icon + zoom level without clipping.
  private let compactContentThreshold: CGFloat = 64
  /// Minimum block width that fits icon + zoom level + type (duration while dragging).
  private let extendedContentThreshold: CGFloat = 110
  /// Minimum block width that also fits a trailing duration readout.
  private let durationContentThreshold: CGFloat = 160

  private var showsHandles: Bool {
    blockWidth >= handleWidth * 2 + 6
  }

  var body: some View {
    ZStack(alignment: .leading) {
      chrome
        // Only colour/opacity animate. Geometry must track the pointer exactly,
        // so nothing here may scale or tween the frame.
        .animation(.easeOut(duration: 0.12), value: isHovered)
        .animation(.easeOut(duration: 0.12), value: isDragging)

      blockContent

      if showsHandles {
        handleIndicator()
          .accessibilityIdentifier("video-editor.zoom-item.\(segment.id.uuidString).start-handle")
          .offset(x: 0)

        handleIndicator()
          .accessibilityIdentifier("video-editor.zoom-item.\(segment.id.uuidString).end-handle")
          .offset(x: blockWidth - handleWidth)
      }
    }
    .frame(width: blockWidth, height: blockHeight)
    .offset(x: blockX)
    .opacity(segment.isEnabled ? 1.0 : 0.5)
    .transaction { $0.animation = nil }
    .accessibilityIdentifier("video-editor.zoom-item.\(segment.id.uuidString)")
    .allowsHitTesting(false) // Parent handles all gestures
  }

  private var chrome: some View {
    TimelineSegmentChrome(
      height: blockHeight,
      baseColor: blockFillColor,
      isHovered: isHovered && !isDragging && !isSelected,
      isSelected: isSelected,
      isDragging: isDragging,
      borderColor: stateBorderColor,
      borderStyle: StrokeStyle(lineWidth: isSelected ? 1.5 : 1),
      cornerRadius: Radius.tile
    )
    .shadow(
      color: Color.black.opacity(isSelected || isDragging ? 0.35 : 0.22),
      radius: isSelected || isDragging ? 3 : 2,
      y: 1
    )
  }

  private var stateBorderColor: Color {
    if isSelected {
      return .white
    }
    if isEdgeHovered {
      return Color.white.opacity(0.55)
    }
    return .clear
  }

  @ViewBuilder
  private var blockContent: some View {
    if blockWidth >= compactContentThreshold {
      HStack(spacing: 4) {
        Image(systemName: segment.isAutoMode ? "scope" : "plus.magnifyingglass")
          .font(.system(size: 9.5, weight: .semibold))
          .opacity(0.92)

        Text(segment.formattedZoomLevel)
          .font(.system(size: 10, weight: .semibold))
          .monospacedDigit()
          .lineLimit(1)
          .minimumScaleFactor(0.75)

        if blockWidth >= extendedContentThreshold {
          // Mid-size blocks swap the type for the live duration while resizing.
          Text(isDragging && blockWidth < durationContentThreshold
            ? segment.formattedDuration : segment.zoomType.displayName)
            .font(.system(size: 9, weight: .medium))
            .monospacedDigit()
            .opacity(0.76)
            .lineLimit(1)
        }

        Spacer(minLength: 0)

        if blockWidth >= durationContentThreshold {
          Text(segment.formattedDuration)
            .font(.system(size: 9, weight: .medium))
            .monospacedDigit()
            .opacity(0.6)
            .lineLimit(1)
        }
      }
      .padding(.horizontal, handleWidth + 4)
      .foregroundColor(.white)
    } else if blockWidth >= iconContentThreshold {
      HStack {
        Spacer(minLength: 0)
        Image(systemName: segment.isAutoMode ? "scope" : "plus.magnifyingglass")
          .font(.system(size: 9.5, weight: .semibold))
          .foregroundColor(.white)
        Spacer(minLength: 0)
      }
      .padding(.horizontal, min(handleWidth + 2, max(0, (blockWidth - 12) / 2)))
    }
  }

  private func handleIndicator() -> some View {
    TimelineSegmentHandleIndicator(
      height: blockHeight,
      gripOpacity: gripOpacity
    )
    .frame(width: handleWidth, height: blockHeight)
  }

  private var gripOpacity: Double {
    if isEdgeHovered {
      return 0.85
    }
    if isSelected {
      return 0.8
    }
    if isHovered {
      return 0.55
    }
    return 0.38
  }

  private var blockFillColor: Color {
    if !segment.isEnabled {
      return ZoomColors.disabled
    }
    return ZoomColors.primary
  }
}

// MARK: - Zoom Placeholder View

/// Ghost placeholder showing where new zoom will be added on click
private struct ZoomPlaceholderView: View {
  let width: CGFloat
  let xPosition: CGFloat

  private let blockHeight: CGFloat = 32
  /// Minimum placeholder width that fits icon + label without clipping.
  private let labelThreshold: CGFloat = 92

  var body: some View {
    Radius.rect(Radius.tile)
      .fill(ZoomColors.primary.opacity(0.16))
      .overlay(
        Radius.rect(Radius.tile)
          .strokeBorder(
            ZoomColors.primary.opacity(0.5),
            style: StrokeStyle(lineWidth: 1.5, dash: [6, 4])
          )
      )
      .overlay {
        if width >= labelThreshold {
          HStack(spacing: 4) {
            Image(systemName: "plus.magnifyingglass")
              .font(.system(size: 10, weight: .medium))
            Text(L10n.VideoEditor.clickToAdd)
              .font(.system(size: 9, weight: .medium))
              .lineLimit(1)
              .minimumScaleFactor(0.8)
          }
          .foregroundColor(ZoomColors.primary.opacity(0.85))
        } else {
          Image(systemName: "plus.magnifyingglass")
            .font(.system(size: 11, weight: .medium))
            .foregroundColor(ZoomColors.primary.opacity(0.85))
        }
      }
      .frame(width: width, height: blockHeight)
      .offset(x: xPosition)
      .allowsHitTesting(false)
      .transition(.opacity.animation(.easeOut(duration: 0.15)))
  }
}

// MARK: - Preview

#Preview {
  ZoomTimelineTrack(
    state: VideoEditorState(url: URL(fileURLWithPath: "/tmp/test.mov")),
    timelineWidth: 400
  )
  .padding()
  .background(Color(NSColor.windowBackgroundColor))
}
