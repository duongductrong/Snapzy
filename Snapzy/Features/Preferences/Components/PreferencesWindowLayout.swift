//
//  PreferencesWindowLayout.swift
//  Snapzy
//

import SwiftUI

/// Make room for the grouped sidebar when switching an existing window to New Design.
/// The split view owns the title and toolbar in both the Settings scene and the menu-bar window.
struct PreferencesWindowLayout: NSViewRepresentable {
  func makeNSView(context: Context) -> Placement { Placement() }
  func updateNSView(_ view: Placement, context: Context) {}

  final class Placement: NSView {
    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      guard window != nil else { return }
      DispatchQueue.main.async { [weak self] in self?.resizeIfNeeded() }
    }

    private func resizeIfNeeded() {
      guard let window, !window.styleMask.contains(.fullScreen),
            let visible = window.screen?.visibleFrame else { return }
      let desired = PreferencesWindowController.workspaceSize
      let frame = window.frame
      let width = min(visible.width, max(frame.width, desired.width))
      let height = min(visible.height, max(frame.height, desired.height))
      guard frame.width < width || frame.height < height else { return }
      let origin = NSPoint(
        x: max(visible.minX, min(frame.midX - width / 2, visible.maxX - width)),
        y: max(visible.minY, min(frame.midY - height / 2, visible.maxY - height))
      )
      window.setFrame(NSRect(origin: origin, size: CGSize(width: width, height: height)), display: true)
    }
  }
}
