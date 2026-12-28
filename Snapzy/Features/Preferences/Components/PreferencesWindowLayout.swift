//
//  PreferencesWindowLayout.swift
//  Snapzy
//

import SwiftUI

/// Both the SwiftUI Settings scene and the menu-bar NSWindow use the same view.
/// Keep the native title available to VoiceOver and the Window menu. SwiftUI's
/// navigationTitle would also draw it over the workspace's own heading.
struct PreferencesWindowLayout: NSViewRepresentable {
  let title: String

  func makeNSView(context: Context) -> Placement { Placement() }

  func updateNSView(_ view: Placement, context: Context) {
    view.request(title)
  }

  final class Placement: NSView {
    private var title = ""
    private var previousTitle: NSWindow.TitleVisibility?
    private var previousTransparent = false

    override func viewWillMove(toWindow newWindow: NSWindow?) {
      if let window, window !== newWindow, let previousTitle {
        window.titleVisibility = previousTitle
        window.titlebarAppearsTransparent = previousTransparent
        self.previousTitle = nil
      }
      super.viewWillMove(toWindow: newWindow)
    }

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      request(title)
    }

    func request(_ value: String) {
      title = value
      guard let window,
            previousTitle == nil || window.title != value || window.titleVisibility != .hidden else { return }
      DispatchQueue.main.async { [weak self] in self?.apply() }
    }

    private func apply() {
      guard let window else { return }
      if window.title != title { window.title = title }
      let firstPlacement = previousTitle == nil
      if firstPlacement {
        previousTitle = window.titleVisibility
        previousTransparent = window.titlebarAppearsTransparent
      }
      window.titleVisibility = .hidden
      guard firstPlacement else { return }
      window.titlebarAppearsTransparent = true
      guard !window.styleMask.contains(.fullScreen), let visible = window.screen?.visibleFrame else { return }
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
