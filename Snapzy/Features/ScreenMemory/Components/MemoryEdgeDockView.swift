//
//  MemoryEdgeDockView.swift
//  Snapzy
//
//  Bezel-flush physical edge slivers for Screen Memory cards parked along the
//  outer left or right screen edges. Hovering a sliver expands it smoothly from
//  16pt to 78pt while neighboring slivers ripple apart at 120Hz.
//

import AppKit
import Combine
import SwiftUI

@MainActor
final class MemoryEdgeDockState: ObservableObject {
  @Published var cards: [MemoryCard] = []
  @Published var hoveredCardID: UUID? = nil
  @Published var scrollOffset: CGFloat = 0

  init() {}

  // Explicit and nonisolated: see #668.
  nonisolated deinit {}
}

struct MemoryEdgeDockView: View {
  let edge: MemoryCardEdge
  @ObservedObject var state: MemoryEdgeDockState
  let store: ScreenMemoryStore
  let onPopOut: (UUID, CGRect) -> Void

  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    GeometryReader { geo in
      let cardIDs = state.cards.map(\.id)
      let frames = MemoryDockLayout.sliverFrames(
        cardIDs: cardIDs,
        edge: edge,
        containerSize: geo.size,
        hoveredID: state.hoveredCardID,
        scrollOffset: state.scrollOffset
      )
      let cardsByID = Dictionary(state.cards.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })

      ZStack(alignment: .topLeading) {
        ForEach(frames, id: \.id) { sliver in
          if let card = cardsByID[sliver.id] {
            MemoryEdgeSliverItemView(
              card: card,
              edge: edge,
              sliver: sliver,
              store: store,
              onTap: {
                onPopOut(card.id, sliver.frame)
              }
            )
            .frame(width: sliver.frame.width, height: sliver.frame.height)
            .offset(x: sliver.frame.minX, y: sliver.frame.minY)
            .zIndex(sliver.zIndex)
            // Never apply implicit .opacity transition to views containing Liquid Glass (Rule 2).
            .transition(.scale(scale: 0.92, anchor: edge == .left ? .leading : .trailing))
            .onHover { hovering in
              if hovering {
                if state.hoveredCardID != card.id {
                  state.hoveredCardID = card.id
                  MemorySound.hapticAlignment()
                }
              } else if state.hoveredCardID == card.id {
                state.hoveredCardID = nil
              }
            }
          }
        }
      }
      .frame(width: geo.size.width, height: geo.size.height, alignment: .topLeading)
      .animation(
        reduceMotion ? .easeOut(duration: 0.12) : LiquidGlassTokens.hoverSpring,
        value: state.hoveredCardID
      )
      .animation(
        reduceMotion ? .easeOut(duration: 0.12) : LiquidGlassTokens.settleSpring,
        value: cardIDs
      )
    }
  }
}

private struct MemoryEdgeSliverItemView: View {
  let card: MemoryCard
  let edge: MemoryCardEdge
  let sliver: MemoryDockLayout.SliverFrame
  let store: ScreenMemoryStore
  let onTap: () -> Void

  @State private var loadedImage: NSImage?

  var body: some View {
    let shape = MemoryEdgeSliverShape(edge: edge, innerRadius: Radius.card)

    Button(action: onTap) {
      sliverContent(shape: shape)
        .frame(width: sliver.frame.width, height: sliver.frame.height)
        .clipShape(shape)
        .contentShape(shape)
        .shadow(
          color: Color.black.opacity(sliver.isHovered ? 0.34 : 0.22),
          radius: sliver.isHovered ? 12 : 5,
          x: edge == .left ? 2 : -2,
          y: 2
        )
    }
    .buttonStyle(.plain)
    .accessibilityLabel(card.displayTitle)
    .onAppear {
      loadThumbnailIfNeeded()
    }
  }

  @ViewBuilder
  private func sliverContent(shape: MemoryEdgeSliverShape) -> some View {
    switch card.payload {
    case .image:
      if let image = resolvedImage {
        Image(nsImage: image)
          .resizable()
          .aspectRatio(contentMode: .fill)
          .frame(width: sliver.frame.width, height: sliver.frame.height)
          .clipped()
          .overlay(
            shape.strokeBorder(Color.white.opacity(0.24), lineWidth: 0.75)
          )
      } else {
        shape
          .fill(Color.black.opacity(0.68))
          .overlay(
            shape.strokeBorder(Color.white.opacity(0.20), lineWidth: 0.75)
          )
      }

    case .text(let document):
      ZStack(alignment: edge == .left ? .trailing : .leading) {
        if sliver.isHovered {
          VStack(alignment: .leading, spacing: 3) {
            Text(document.title)
              .font(.system(size: 10.5, weight: .bold))
              .foregroundStyle(card.palette.inkColor)
              .lineLimit(2)

            if !document.previewSnippet.isEmpty {
              Text(document.previewSnippet)
                .font(.system(size: 9.5, weight: .regular))
                .foregroundStyle(card.palette.mutedInkColor)
                .lineLimit(3)
            }
          }
          .padding(.horizontal, 8)
          .padding(.vertical, 8)
          .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        } else {
          Color.clear
        }
      }
      .background {
        if card.palette.isSolidSurface {
          shape
            .fill(card.palette.backgroundColor)
            .overlay(shape.strokeBorder(card.palette.hairlineColor, lineWidth: 0.85))
        }
      }
      // Wrap content directly with liquidGlassSurface when using .glass palette.
      .liquidGlassSurface(
        shape: shape,
        isVisible: !card.palette.isSolidSurface,
        substrate: LiquidGlassTokens.baseDarkness,
        tint: 0.08,
        layer: .backdrop,
        withRimLighting: true
      )
    }
  }

  private var resolvedImage: NSImage? {
    if let loadedImage { return loadedImage }
    if case .image(let content) = card.payload {
      return store.cachedImage(for: content.imageFileName)
    }
    return nil
  }

  private func loadThumbnailIfNeeded() {
    guard case .image(let content) = card.payload else { return }
    if let cached = store.cachedImage(for: content.imageFileName) {
      loadedImage = cached
      return
    }
    store.loadImageAsync(for: content.imageFileName) { image in
      loadedImage = image
    }
  }
}

/// Bezel-flush rectangle: straight 0pt outer corners anchored physically to the
/// screen edge, and continuous `innerRadius` corners facing into the workspace.
struct MemoryEdgeSliverShape: InsettableShape {
  let edge: MemoryCardEdge
  let innerRadius: CGFloat
  var insetAmount: CGFloat = 0

  func inset(by amount: CGFloat) -> Self {
    var copy = self
    copy.insetAmount += amount
    return copy
  }

  func path(in rect: CGRect) -> Path {
    let r = rect.insetBy(dx: insetAmount, dy: insetAmount)
    let cr = min(innerRadius, min(r.width * 0.75, r.height * 0.4))
    var path = Path()

    switch edge {
    case .left:
      path.move(to: CGPoint(x: r.minX, y: r.minY))
      path.addLine(to: CGPoint(x: r.maxX - cr, y: r.minY))
      path.addQuadCurve(
        to: CGPoint(x: r.maxX, y: r.minY + cr),
        control: CGPoint(x: r.maxX, y: r.minY)
      )
      path.addLine(to: CGPoint(x: r.maxX, y: r.maxY - cr))
      path.addQuadCurve(
        to: CGPoint(x: r.maxX - cr, y: r.maxY),
        control: CGPoint(x: r.maxX, y: r.maxY)
      )
      path.addLine(to: CGPoint(x: r.minX, y: r.maxY))
      path.closeSubpath()

    case .right:
      path.move(to: CGPoint(x: r.maxX, y: r.minY))
      path.addLine(to: CGPoint(x: r.minX + cr, y: r.minY))
      path.addQuadCurve(
        to: CGPoint(x: r.minX, y: r.minY + cr),
        control: CGPoint(x: r.minX, y: r.minY)
      )
      path.addLine(to: CGPoint(x: r.minX, y: r.maxY - cr))
      path.addQuadCurve(
        to: CGPoint(x: r.minX + cr, y: r.maxY),
        control: CGPoint(x: r.minX, y: r.maxY)
      )
      path.addLine(to: CGPoint(x: r.maxX, y: r.maxY))
      path.closeSubpath()
    }

    return path
  }
}
