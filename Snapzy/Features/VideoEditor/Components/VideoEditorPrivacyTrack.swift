//
//  VideoEditorPrivacyTrack.swift
//  Snapzy
//

import AVFoundation
import SwiftUI

/// The inspector lists every mask, including coincident ones. Its selection
/// brings a block to the front of this compact, single-row track.
struct VideoEditorPrivacyTrack: View {
  let state: VideoEditorState
  let width: CGFloat
  @State private var draft: VideoEditorPrivacyMask?

  private struct Inputs: Equatable {
    let masks: [VideoEditorPrivacyMask]
    let selected: UUID?
    let length: Double
    let extent: Double
  }

  var body: some View {
    VideoEditorObserving(state, read: { state in
      Inputs(masks: state.privacyMasks, selected: state.selectedPrivacyMaskID,
             length: state.timelineDuration.seconds, extent: TimelineSequence.duration(state.clips))
    }) { inputs in
      ZStack(alignment: .leading) {
        TimelineTrackLaneWell()
        if inputs.length > 0 {
          ForEach(inputs.masks) { original in
            let mask = draft?.id == original.id ? draft ?? original : original
            let blockWidth = max(4, width * mask.duration / inputs.length)
            let selected = original.id == inputs.selected
            TimelineSegmentChrome(
              height: 28, baseColor: selected ? ZoomColors.primary : Color.indigo.opacity(0.75),
              isDragging: draft?.id == original.id, cornerRadius: Radius.tile
            )
            .overlay {
              if blockWidth > 44 {
                let symbol = mask.motion == nil ? mask.style.symbol : "viewfinder"
                Label(mask.style.title, systemImage: mask.firstTrackingLoss == nil ? symbol : "exclamationmark.triangle.fill")
                  .font(.system(size: 10, weight: .medium)).lineLimit(1)
                  .foregroundStyle(.white).padding(.horizontal, 8)
              }
            }
            .overlay {
              if selected && blockWidth >= 24 {
                HStack {
                  Capsule().frame(width: 2, height: 12)
                  Spacer()
                  Capsule().frame(width: 2, height: 12)
                }.padding(.horizontal, 4).foregroundStyle(.white)
              }
            }
            .frame(width: blockWidth, height: 28)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
              .onChanged { value in
                if draft == nil { state.pause() }
                draft = positioned(original, drag: value, width: blockWidth, inputs: inputs)
              }
              .onEnded { value in
                let result = positioned(original, drag: value, width: blockWidth, inputs: inputs)
                draft = nil
                state.updatePrivacyMask(result)
                state.selectPrivacyMask(result)
              })
            .contextMenu {
              Button(L10n.Common.delete, role: .destructive) { state.removePrivacyMask(id: mask.id) }
            }
            .accessibilityLabel(mask.style.title)
            .offset(x: width * mask.startTime / inputs.length)
            .zIndex(draft?.id == original.id ? 2 : (selected ? 1 : 0))
          }
        }
      }
      .frame(width: width, height: 40)
      .clipped()
      .environment(\.layoutDirection, .leftToRight)
    }
  }

  private func positioned(
    _ mask: VideoEditorPrivacyMask, drag: DragGesture.Value, width blockWidth: CGFloat, inputs: Inputs
  ) -> VideoEditorPrivacyMask {
    let delta = drag.translation.width / max(width, 1) * inputs.length
    let minimum = VideoEditorPrivacyMask.minimumDuration
    var updated = mask
    if blockWidth >= 24 && drag.startLocation.x < 8 {
      updated.startTime = max(0, min(mask.endTime - minimum, mask.startTime + delta))
      updated.duration = mask.endTime - updated.startTime
    } else if blockWidth >= 24 && drag.startLocation.x > blockWidth - 8 {
      updated.duration = max(minimum, min(inputs.extent - mask.startTime, mask.duration + delta))
    } else {
      updated.startTime = max(0, min(inputs.extent - mask.duration, mask.startTime + delta))
    }
    return updated
  }
}
