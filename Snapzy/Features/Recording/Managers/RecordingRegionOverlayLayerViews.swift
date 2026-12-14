//
//  RecordingRegionOverlayLayerViews.swift
//  Snapzy
//
//  Layer-backed pieces of the recording region overlay. Moving or resizing the region only
//  changes layer frames, so nothing is rasterized per drag event (#900).
//

import AppKit
import QuartzCore

/// What the shape layers show, in the overlay view's coordinates.
struct RecordingRegionOverlayChromeState: Equatable {
  var showsDim: Bool
  /// Clear cut-out in the dim; already clamped to the view's bounds.
  var holeRect: CGRect?
  /// Selection border; already clamped to the view's bounds.
  var borderRect: CGRect?
  var showsHandles: Bool
}

/// Dim fill with the highlight hole, the selection border and the resize handles. Every piece
/// is a solid-color `CALayer`, so a move or resize only changes frames: nothing is
/// rasterized per frame, neither in Snapzy nor in the render server. Shape-layer paths were
/// measured to move the per-frame rasterization into WindowServer instead (#900).
final class RecordingRegionOverlayChromeView: NSView {

  static let dimColor = NSColor.black.withAlphaComponent(0.4)
  static let borderColor = NSColor.white
  static let borderWidth: CGFloat = 1.5
  static let cornerHandleLength: CGFloat = 20.0
  static let edgeHandleLength: CGFloat = 24.0
  static let handleThickness: CGFloat = 3.0
  private static let handleBarCount = 12

  /// Four strips tiling the bounds around the hole (one covers everything without a hole).
  let dimLayers: [CALayer] = (0..<4).map { _ in CALayer() }
  let borderLayer = CALayer()
  let handleShadowLayers: [CALayer] = (0..<handleBarCount).map { _ in CALayer() }
  let handleLayers: [CALayer] = (0..<handleBarCount).map { _ in CALayer() }

  private var appliedState: RecordingRegionOverlayChromeState?
  private var appliedBounds: CGRect = .null

  override init(frame frameRect: NSRect) {
    super.init(frame: frameRect)
    wantsLayer = true
    layerContentsRedrawPolicy = .never
    autoresizingMask = [.width, .height]
    configureLayers()
  }

  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  override var wantsUpdateLayer: Bool { true }
  override func updateLayer() {}
  override var isOpaque: Bool { false }
  // Hit-testing and cursors stay with the overlay view underneath.
  override func hitTest(_ point: NSPoint) -> NSView? { nil }

  private var allLayers: [CALayer] {
    dimLayers + [borderLayer] + handleShadowLayers + handleLayers
  }

  private func configureLayers() {
    guard let layer else { return }
    let noActions: [String: CAAction] = [
      "position": NSNull(), "bounds": NSNull(), "frame": NSNull(), "hidden": NSNull(),
      "contentsScale": NSNull(), "backgroundColor": NSNull(), "borderWidth": NSNull(),
    ]

    let dimColor = Self.dimColor.cgColor
    dimLayers.forEach { $0.backgroundColor = dimColor }

    borderLayer.borderColor = Self.borderColor.cgColor
    borderLayer.borderWidth = Self.borderWidth

    let shadowColor = NSColor.black.withAlphaComponent(0.5).cgColor
    handleShadowLayers.forEach { $0.backgroundColor = shadowColor }
    let barColor = NSColor.white.cgColor
    handleLayers.forEach { $0.backgroundColor = barColor }

    // Dim below border; all shadows below all bars, as the old drawing order produced.
    for sublayer in allLayers {
      sublayer.actions = noActions
      sublayer.isHidden = true
      layer.addSublayer(sublayer)
    }
    updateContentsScale()
  }

  override func viewDidChangeBackingProperties() {
    super.viewDidChangeBackingProperties()
    updateContentsScale()
  }

  private func updateContentsScale() {
    let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
    withoutAnimation {
      allLayers.forEach { $0.contentsScale = scale }
    }
  }

  func apply(_ state: RecordingRegionOverlayChromeState) {
    guard state != appliedState || bounds != appliedBounds else { return }
    appliedState = state
    appliedBounds = bounds

    withoutAnimation {
      let dimRects = state.showsDim ? Self.dimRects(in: bounds, hole: state.holeRect) : []
      place(dimLayers, at: dimRects)

      if let border = state.borderRect {
        // A layer border sits inside its bounds; the old stroke was centered on the edge.
        let outset = Self.borderWidth / 2
        borderLayer.frame = border.insetBy(dx: -outset, dy: -outset)
        borderLayer.isHidden = false
      } else {
        borderLayer.isHidden = true
      }

      let bars = state.showsHandles ? state.borderRect.map(Self.handleBarRects(for:)) ?? [] : []
      place(handleLayers, at: bars)
      place(handleShadowLayers, at: bars.map { $0.offsetBy(dx: 0, dy: -1) })
    }
  }

  private func place(_ layers: [CALayer], at rects: [CGRect]) {
    for (index, layer) in layers.enumerated() {
      if index < rects.count, !rects[index].isEmpty {
        layer.frame = rects[index]
        layer.isHidden = false
      } else {
        layer.isHidden = true
      }
    }
  }

  private func withoutAnimation(_ body: () -> Void) {
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    body()
    CATransaction.commit()
  }

  /// Strips covering `bounds` minus `hole`: full-width bottom and top, then left and right
  /// beside the hole. Without a hole, a single strip covers the bounds.
  static func dimRects(in bounds: CGRect, hole: CGRect?) -> [CGRect] {
    guard let hole, !hole.isEmpty else { return [bounds] }
    return [
      CGRect(x: bounds.minX, y: bounds.minY, width: bounds.width, height: hole.minY - bounds.minY),
      CGRect(x: bounds.minX, y: hole.maxY, width: bounds.width, height: bounds.maxY - hole.maxY),
      CGRect(x: bounds.minX, y: hole.minY, width: hole.minX - bounds.minX, height: hole.height),
      CGRect(x: hole.maxX, y: hole.minY, width: bounds.maxX - hole.maxX, height: hole.height),
    ]
  }

  /// L-shaped corner bars and short edge bars, centered on the selection outline.
  static func handleBarRects(for rect: CGRect) -> [CGRect] {
    let length = cornerHandleLength
    let thickness = handleThickness
    let half = thickness / 2
    let edgeHalf = edgeHandleLength / 2

    return [
      // Top-left: bar right along the top edge, bar down along the left edge.
      CGRect(x: rect.minX - half, y: rect.maxY - half, width: length, height: thickness),
      CGRect(x: rect.minX - half, y: rect.maxY - length + half, width: thickness, height: length),
      // Top-right.
      CGRect(x: rect.maxX - length + half, y: rect.maxY - half, width: length, height: thickness),
      CGRect(x: rect.maxX - half, y: rect.maxY - length + half, width: thickness, height: length),
      // Bottom-left.
      CGRect(x: rect.minX - half, y: rect.minY - half, width: length, height: thickness),
      CGRect(x: rect.minX - half, y: rect.minY - half, width: thickness, height: length),
      // Bottom-right.
      CGRect(x: rect.maxX - length + half, y: rect.minY - half, width: length, height: thickness),
      CGRect(x: rect.maxX - half, y: rect.minY - half, width: thickness, height: length),
      // Edge bars: top, bottom, left, right.
      CGRect(x: rect.midX - edgeHalf, y: rect.maxY - half, width: edgeHandleLength, height: thickness),
      CGRect(x: rect.midX - edgeHalf, y: rect.minY - half, width: edgeHandleLength, height: thickness),
      CGRect(x: rect.minX - half, y: rect.midY - edgeHalf, width: thickness, height: edgeHandleLength),
      CGRect(x: rect.maxX - half, y: rect.midY - edgeHalf, width: thickness, height: edgeHandleLength),
    ]
  }
}

/// Transparent view for the overlay's occasional drawn content (guidance card, new-selection
/// size label, recording frame). The overlay hides it when there is nothing to draw, so a
/// plain move or resize composites no full-screen bitmap.
final class RecordingRegionOverlayDecorationView: NSView {

  var drawHandler: ((NSRect) -> Void)?

  override init(frame frameRect: NSRect) {
    super.init(frame: frameRect)
    wantsLayer = true
    layerContentsRedrawPolicy = .onSetNeedsDisplay
    autoresizingMask = [.width, .height]
    isHidden = true
  }

  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  override var isOpaque: Bool { false }
  override func hitTest(_ point: NSPoint) -> NSView? { nil }

  override func draw(_ dirtyRect: NSRect) {
    drawHandler?(dirtyRect)
  }
}
