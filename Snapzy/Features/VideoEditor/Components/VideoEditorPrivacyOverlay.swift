//
//  VideoEditorPrivacyOverlay.swift
//  Snapzy
//

import CoreMedia
import SwiftUI

/// Work in the visible video rectangle, excluding the background and padding.
/// Invert the same zoom and translation that the preview applies to the source.
nonisolated struct VideoMaskGeometry {
  let size: CGSize
  let zoom: CGFloat
  let offset: CGSize

  private var width: CGFloat { max(1, size.width * zoom) }
  private var height: CGFloat { max(1, size.height * zoom) }
  private var left: CGFloat { (size.width - width) * 0.5 + offset.width }
  private var top: CGFloat { (size.height - height) * 0.5 + offset.height }

  func sourcePoint(_ point: CGPoint) -> CGPoint {
    CGPoint(x: max(0, min(1, (point.x - left) / width)), y: max(0, min(1, (point.y - top) / height)))
  }

  func displayRect(_ rect: CGRect) -> CGRect {
    CGRect(x: left + rect.minX * width, y: top + rect.minY * height,
           width: rect.width * width, height: rect.height * height)
  }

  func translated(_ rect: CGRect, by delta: CGSize) -> CGRect {
    CGRect(
      x: min(max(0, rect.minX + delta.width / width), 1 - rect.width),
      y: min(max(0, rect.minY + delta.height / height), 1 - rect.height),
      width: rect.width, height: rect.height
    )
  }

  func selection(from start: CGPoint, to end: CGPoint) -> CGRect {
    let a = sourcePoint(start)
    let b = sourcePoint(end)
    return CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y))
  }

  func usable(_ rect: CGRect) -> Bool {
    rect.width * width >= 4 && rect.height * height >= 4
  }
}

struct VideoEditorPrivacyOverlay: View {
  @ObservedObject var state: VideoEditorState
  @ObservedObject var playback: VideoEditorPlaybackState
  let geometry: VideoMaskGeometry
  @State private var draft: CGRect?
  @Namespace private var surface

  var body: some View {
    ZStack {
      if let style = state.drawingPrivacyMask, !playback.isPlaying {
        Color.clear
          .contentShape(Rectangle())
          .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .named(surface))
            .onChanged { value in
              draft = geometry.selection(from: value.startLocation, to: value.location)
            }
            .onEnded { value in
              draft = nil
              let rect = geometry.selection(from: value.startLocation, to: value.location)
              if geometry.usable(rect) { state.addPrivacyMask(style, rect: rect) }
            })
        if let draft {
          let frame = geometry.displayRect(draft)
          Rectangle()
            .fill(Color.accentColor.opacity(0.2))
            .overlay(Rectangle().strokeBorder(Color.white, style: StrokeStyle(lineWidth: 1.5, dash: [5, 3])))
            .frame(width: frame.width, height: frame.height)
            .position(x: frame.midX, y: frame.midY)
            .allowsHitTesting(false)
        }
      } else if let mask = state.selectedPrivacyMask, !playback.isPlaying, mask.contains(playback.currentTime.seconds),
                let motion = mask.motion {
        let position = motion.position(at: playback.currentTime.seconds)
        let frame = geometry.displayRect(position ?? VideoEditorMaskMotion.unit)
        Rectangle()
          .strokeBorder(position == nil ? Color.orange : Color.accentColor, lineWidth: 2)
          .frame(width: frame.width, height: frame.height)
          .position(x: frame.midX, y: frame.midY)
          .allowsHitTesting(false)
      } else if let mask = state.selectedPrivacyMask, !playback.isPlaying, mask.contains(playback.currentTime.seconds) {
        let frame = geometry.displayRect(draft ?? mask.rect)
        Rectangle()
          .strokeBorder(Color.accentColor, lineWidth: 2)
          .background(Color.accentColor.opacity(draft == nil ? 0.02 : 0.2))
          .frame(width: frame.width, height: frame.height)
          .contentShape(Rectangle())
          .position(x: frame.midX, y: frame.midY)
          .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .named(surface))
            .onChanged { draft = geometry.translated(mask.rect, by: $0.translation) }
            .onEnded { value in
              finish(mask, rect: geometry.translated(mask.rect, by: value.translation))
            })
        ForEach(0..<4, id: \.self) { corner in
          let handle = point(in: frame, at: corner)
          let anchor = point(in: geometry.displayRect(mask.rect), at: 3 - corner)
          Circle().fill(.white)
            .overlay(Circle().strokeBorder(Color.accentColor, lineWidth: 1.5))
            .frame(width: 10, height: 10)
            .padding(4)
            .contentShape(Rectangle())
            .position(handle)
            .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .named(surface))
              .onChanged { draft = geometry.selection(from: anchor, to: $0.location) }
              .onEnded { value in
                finish(mask, rect: geometry.selection(from: anchor, to: value.location))
              })
        }
      }
    }
    .frame(width: geometry.size.width, height: geometry.size.height)
    .coordinateSpace(name: surface)
    .clipped()
    .environment(\.layoutDirection, .leftToRight)
    .onChange(of: state.selectedPrivacyMaskID) { _ in draft = nil }
    .onChange(of: state.drawingPrivacyMask) { _ in draft = nil }
  }

  private func point(in frame: CGRect, at index: Int) -> CGPoint {
    CGPoint(x: index.isMultiple(of: 2) ? frame.minX : frame.maxX, y: index < 2 ? frame.minY : frame.maxY)
  }

  private func finish(_ mask: VideoEditorPrivacyMask, rect: CGRect) {
    draft = nil
    guard geometry.usable(rect) else { return }
    var updated = mask
    updated.rect = rect
    state.updatePrivacyMask(updated)
  }
}
