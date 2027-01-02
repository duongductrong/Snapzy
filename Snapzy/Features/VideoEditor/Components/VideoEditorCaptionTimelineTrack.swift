//
//  VideoEditorCaptionTimelineTrack.swift
//  Snapzy
//
//  "Captions" timeline track: one block per caption piece on the structural axis
//  (a caption split by a cut shows as two blocks). Drag the body to move, an edge to
//  re-time, click to seek, double-click to edit the text. Captions live in source
//  time, which moves 1:1 with structural time inside a clip.
//
//  A long recording has hundreds of captions, so the blocks are drawn into one canvas
//  with one gesture surface and one popover instead of being views of their own.
//

import AVFoundation
import SwiftUI

struct VideoEditorCaptionTimelineTrack: View, Equatable {
  static func == (lhs: Self, rhs: Self) -> Bool {
    lhs.state === rhs.state && lhs.timelineWidth == rhs.timelineWidth
      && lhs.visibleRange == rhs.visibleRange
  }

  let state: VideoEditorState
  let timelineWidth: CGFloat
  /// Content-space range to draw (the container's snapped render range).
  let visibleRange: ClosedRange<CGFloat>
  @StateObject private var observation: VideoEditorTimelineObservation
  @State private var editingId: UUID?
  @State private var editText = ""
  @State private var drag: DragState?
  private static let coordinateSpace = "VideoEditorCaptionTimelineTrack"

  private let trackHeight: CGFloat = 40
  private let blockHeight: CGFloat = 28
  private let edgeWidth: CGFloat = 6

  private struct Piece: Identifiable, Equatable {
    let id: String
    let segment: CaptionSegment
    let x: CGFloat
    let width: CGFloat
  }

  private struct DragState {
    enum Mode { case move, start, end }
    let id: UUID
    let mode: Mode
    let original: VideoEditorCaptions
    /// Pointer x when the drag began.
    let startX: CGFloat
  }

  init(state: VideoEditorState, timelineWidth: CGFloat, visibleRange: ClosedRange<CGFloat>) {
    self.state = state
    self.timelineWidth = timelineWidth
    self.visibleRange = visibleRange
    _observation = StateObject(wrappedValue: VideoEditorTimelineObservation(state: state, surface: .captions))
  }

  var body: some View {
    let _ = observation.revision
    ZStack(alignment: .topLeading) {
      TimelineTrackLaneWell()
        .frame(height: trackHeight)
      HStack(spacing: 4) {
        Image(systemName: "captions.bubble").font(.system(size: 9))
        Text(L10n.VideoEditor.captionsSection).font(.system(size: 9, weight: .medium))
      }
      .foregroundColor(.secondary)
      .padding(.leading, 6)
      .frame(height: trackHeight)
      .allowsHitTesting(false)

      blocks(visiblePieces)
    }
    .frame(width: timelineWidth, height: trackHeight, alignment: .leading)
    .coordinateSpace(name: Self.coordinateSpace)
  }

  private var duration: TimeInterval {
    CMTimeGetSeconds(state.timelineDuration)
  }

  /// Caption pieces laid on primary clips of the structural timeline.
  private var pieces: [Piece] {
    let segments = Dictionary(
      state.captions.segments.map { ($0.id, $0) },
      uniquingKeysWith: { first, _ in first }
    )
    return VideoEditorSourceTrackLayout.pieces(
      state.captions.segments.map { ($0.id, $0.start, $0.end) },
      placements: state.placements,
      duration: duration,
      width: timelineWidth
    ).compactMap { piece in
      segments[piece.rangeID].map { Piece(id: piece.id, segment: $0, x: piece.x, width: piece.width) }
    }
  }

  private var visiblePieces: [Piece] {
    pieces.filter { $0.x + $0.width >= visibleRange.lowerBound && $0.x <= visibleRange.upperBound }
  }

  // MARK: - Blocks

  private func isSelected(_ piece: Piece) -> Bool {
    state.selectedCaptionId == piece.segment.id || state.selectedCaptionIds.contains(piece.segment.id)
  }

  private func blocks(_ visible: [Piece]) -> some View {
    let origin = visibleRange.lowerBound
    let selected = Set(visible.filter(isSelected).map(\.id))
    let draggedId = drag?.id
    return Canvas { context, _ in
      for piece in visible {
        Self.draw(
          piece,
          in: CGRect(x: piece.x - origin, y: 0, width: piece.width, height: blockHeight),
          isSelected: selected.contains(piece.id),
          isDragging: piece.segment.id == draggedId,
          context: context
        )
      }
    }
    .frame(width: max(0, visibleRange.upperBound - visibleRange.lowerBound), height: blockHeight)
    .contentShape(CaptionBlocksShape(spans: visible.map { ($0.x - origin, $0.width) }))
    .gesture(dragGesture)
    .simultaneousGesture(SpatialTapGesture(count: 2, coordinateSpace: .named(Self.coordinateSpace)).onEnded { tap in
      if let piece = piece(at: tap.location.x) { beginEditing(piece.segment) }
    })
    .simultaneousGesture(SpatialTapGesture(coordinateSpace: .named(Self.coordinateSpace)).onEnded { tap in
      if let piece = piece(at: tap.location.x) { select(piece) }
    })
    .accessibilityChildren {
      // One element over each drawn block, so VoiceOver points at and presses the right one.
      ZStack(alignment: .topLeading) {
        ForEach(visible) { piece in
          Text(piece.segment.text)
            .frame(width: piece.width, height: blockHeight)
            .offset(x: piece.x - origin)
            .accessibilityAddTraits(selected.contains(piece.id) ? [.isButton, .isSelected] : .isButton)
            .accessibilityAction { select(piece) }
        }
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
    .overlay(alignment: .topLeading) { editor }
    .offset(x: origin, y: (trackHeight - blockHeight) / 2)
  }

  private func select(_ piece: Piece) {
    state.selectCaption(id: piece.segment.id)
    state.seek(to: CMTime(seconds: piece.x / timelineWidth * duration + 0.001, preferredTimescale: 600))
  }

  /// The block under the pointer; the later one where two overlap, as drawn.
  private func piece(at x: CGFloat) -> Piece? {
    pieces.last { $0.x <= x && x <= $0.x + $0.width }
  }

  /// Same look as `TimelineSegmentChrome`.
  private static func draw(
    _ piece: Piece, in rect: CGRect, isSelected: Bool, isDragging: Bool, context: GraphicsContext
  ) {
    var context = context
    context.clip(to: Path(rect))
    let shape = Radius.rect(Radius.tile)
    let path = shape.path(in: rect)
    let border = shape.inset(by: 0.5).path(in: rect)
    context.fill(path, with: .color(Color(red: 0.447, green: 0.357, blue: 0.953)))
    context.fill(Path(rect), with: .linearGradient(
      Gradient(stops: [
        .init(color: .white.opacity(0.12), location: 0),
        .init(color: .white.opacity(0), location: 0.5),
        .init(color: .black.opacity(0.10), location: 1),
      ]),
      startPoint: rect.origin,
      endPoint: CGPoint(x: rect.minX, y: rect.maxY)
    ))
    context.stroke(border, with: .color(.white.opacity(0.16)), lineWidth: 1)
    if isSelected { context.fill(path, with: .color(.white.opacity(0.12))) }
    if isDragging { context.fill(path, with: .color(.black.opacity(0.14))) }
    if isSelected { context.stroke(border, with: .color(.white), lineWidth: 1) }

    let textWidth = rect.width - 12
    guard textWidth > 4 else { return }
    let text = context.resolve(
      Text(piece.segment.text).font(.system(size: 10, weight: .medium)).foregroundColor(.white)
    )
    // One line high, so longer text is cut off with an ellipsis.
    let lineHeight = text.measure(in: CGSize(width: CGFloat.infinity, height: rect.height)).height
    context.draw(text, in: CGRect(
      x: rect.minX + 6, y: rect.midY - lineHeight / 2, width: textWidth, height: lineHeight
    ))
  }

  /// Anchors the text popover to the block being edited.
  @ViewBuilder
  private var editor: some View {
    if let editingId, let piece = pieces.first(where: { $0.segment.id == editingId }) {
      Color.clear
        .frame(width: piece.width, height: blockHeight)
        .allowsHitTesting(false)
        .popover(isPresented: Binding(
          get: { self.editingId == piece.segment.id },
          set: {
            if !$0 {
              endEditing()
            }
          }
        )) {
          TextField("", text: $editText, axis: .vertical)
            .textFieldStyle(.roundedBorder)
            .lineLimit(1 ... 4)
            .frame(width: 280)
            .padding(10)
            .onSubmit { endEditing() }
            .onDisappear { endEditing() }
        }
        .id(piece.id)
        .offset(x: piece.x - visibleRange.lowerBound)
    }
  }

  private var dragGesture: some Gesture {
    DragGesture(minimumDistance: 3, coordinateSpace: .named(Self.coordinateSpace))
      .onChanged { value in
        if drag == nil {
          guard let piece = piece(at: value.startLocation.x) else { return }
          let local = value.startLocation.x - piece.x
          let mode: DragState.Mode = local < edgeWidth ? .start : (local > piece.width - edgeWidth ? .end : .move)
          drag = DragState(
            id: piece.segment.id, mode: mode, original: state.captions, startX: value.startLocation.x
          )
          state.selectCaption(id: piece.segment.id)
        }
        guard let drag, let original = drag.original.segments.first(where: { $0.id == drag.id }) else { return }
        let delta = (value.location.x - drag.startX) / timelineWidth * duration
        let range: ClosedRange<TimeInterval>
        switch drag.mode {
        case .move:
          let start = max(0, original.start + delta)
          range = start ... start + (original.end - original.start)
        case .start:
          range = min(original.start + delta, original.end - 0.2) ... original.end
        case .end:
          range = original.start ... max(original.end + delta, original.start + 0.2)
        }
        state.updateCaptionRange(id: drag.id, range: range, recordUndo: false)
      }
      .onEnded { _ in
        if let drag {
          state.commitCaptions(from: drag.original)
        }
        drag = nil
      }
  }

  private func beginEditing(_ segment: CaptionSegment) {
    state.selectCaption(id: segment.id)
    editText = segment.text
    editingId = segment.id
    state.beginTextFieldEditing(token: "caption-popover")
  }

  private func endEditing() {
    state.endTextFieldEditing(token: "caption-popover")
    if let id = editingId {
      state.updateCaptionText(id: id, text: editText.trimmingCharacters(in: .whitespacesAndNewlines))
    }
    editingId = nil
  }
}

/// The area the caption blocks cover, so the lane between them keeps its own behavior.
private struct CaptionBlocksShape: Shape {
  let spans: [(x: CGFloat, width: CGFloat)]

  func path(in rect: CGRect) -> Path {
    Path { path in
      for span in spans {
        path.addRect(CGRect(x: rect.minX + span.x, y: rect.minY, width: span.width, height: rect.height))
      }
    }
  }
}
