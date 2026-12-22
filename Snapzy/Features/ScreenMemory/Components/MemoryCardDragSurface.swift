//
//  MemoryCardDragSurface.swift
//  Snapzy
//
//  Native mouse ownership for the blank middle of a text card's header.
//  Keeping this surface separate from controls and the editor avoids relying
//  on NSHostingView's flipped coordinates or SwiftUI's internal hit targets.
//

import AppKit
import SwiftUI

struct MemoryCardDragSurface: NSViewRepresentable {
  let onDragBegan: (NSView) -> Void
  let onDragChanged: () -> Void
  let onDragEnded: () -> Void

  func makeNSView(context _: Context) -> MemoryCardDragSurfaceView {
    let view = MemoryCardDragSurfaceView()
    updateCallbacks(on: view)
    return view
  }

  func updateNSView(_ view: MemoryCardDragSurfaceView, context _: Context) {
    updateCallbacks(on: view)
  }

  private func updateCallbacks(on view: MemoryCardDragSurfaceView) {
    view.onDragBegan = onDragBegan
    view.onDragChanged = onDragChanged
    view.onDragEnded = onDragEnded
  }
}

@MainActor
final class MemoryCardDragSurfaceView: NSView {
  var onDragBegan: ((NSView) -> Void)?
  var onDragChanged: (() -> Void)?
  var onDragEnded: (() -> Void)?
  private var isTrackingDrag = false

  override var mouseDownCanMoveWindow: Bool {
    false
  }

  override func acceptsFirstMouse(for _: NSEvent?) -> Bool {
    true
  }

  override func resetCursorRects() {
    super.resetCursorRects()
    addCursorRect(bounds, cursor: .openHand)
  }

  override func mouseDown(with _: NSEvent) {
    // A new press always starts from the current frame, even if a previous
    // mouse-up was lost when the window was hidden or its screen disconnected.
    isTrackingDrag = true
    onDragBegan?(self)
  }

  override func mouseDragged(with _: NSEvent) {
    guard isTrackingDrag else { return }
    onDragChanged?()
  }

  override func mouseUp(with _: NSEvent) {
    guard isTrackingDrag else { return }
    isTrackingDrag = false
    onDragChanged?()
    onDragEnded?()
  }
}
