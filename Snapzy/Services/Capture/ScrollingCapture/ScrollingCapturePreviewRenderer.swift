//
//  ScrollingCapturePreviewRenderer.swift
//  Snapzy
//
//  Layer-backed preview surface for scrolling capture frames.
//

import AppKit
import QuartzCore
import SwiftUI

enum ScrollingCapturePreviewScaling {
  case fit
}

struct ScrollingCapturePreviewRenderer: NSViewRepresentable {
  let image: CGImage
  let scaling: ScrollingCapturePreviewScaling
  var traceSession: Int = 0
  var traceRevision: Int = 0

  func makeNSView(context: Context) -> ScrollingCapturePreviewImageView {
    let view = ScrollingCapturePreviewImageView()
    view.update(
      image: image,
      scaling: scaling,
      traceSession: traceSession,
      traceRevision: traceRevision
    )
    return view
  }

  func updateNSView(_ nsView: ScrollingCapturePreviewImageView, context: Context) {
    nsView.update(
      image: image,
      scaling: scaling,
      traceSession: traceSession,
      traceRevision: traceRevision
    )
  }
}

final class ScrollingCapturePreviewImageView: NSView {
  /// Explicit nonisolated deinit avoids back-deployed main-actor executor abort on macOS 13–15 (#668).
  nonisolated deinit {}

  private let contentLayer = CALayer()
  private var currentImage: CGImage?
  private var currentImageSize: CGSize = .zero
  private var currentScaling: ScrollingCapturePreviewScaling = .fit

  override init(frame frameRect: NSRect) {
    super.init(frame: frameRect)

    wantsLayer = true
    layer = CALayer()
    layer?.masksToBounds = true
    layer?.backgroundColor = NSColor.clear.cgColor

    contentLayer.contentsGravity = .resize
    contentLayer.masksToBounds = true
    contentLayer.minificationFilter = .trilinear
    contentLayer.magnificationFilter = .trilinear
    contentLayer.actions = [
      "contents": NSNull(),
      "bounds": NSNull(),
      "position": NSNull(),
      "frame": NSNull(),
      "contentsScale": NSNull()
    ]
    layer?.addSublayer(contentLayer)
    updateContentsScale()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  override func layout() {
    super.layout()
    updateContentFrame()
  }

  override func viewDidChangeBackingProperties() {
    super.viewDidChangeBackingProperties()
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    defer { CATransaction.commit() }
    updateContentsScale()
    updateContentFrame()
  }

  func update(
    image: CGImage,
    scaling: ScrollingCapturePreviewScaling,
    traceSession: Int = 0,
    traceRevision: Int = 0
  ) {
    if currentImage === image, currentScaling == scaling {
      return
    }
    let interval = ScrollingCaptureSignpost.begin(
      "Update preview layer",
      session: traceSession,
      revision: traceRevision
    )
    defer { ScrollingCaptureSignpost.end(interval) }

    CATransaction.begin()
    CATransaction.setDisableActions(true)
    defer { CATransaction.commit() }

    currentImage = image
    currentImageSize = CGSize(width: image.width, height: image.height)
    currentScaling = scaling
    contentLayer.contents = image
    updateContentsScale()
    updateContentFrame()
  }

  private func updateContentFrame() {
    let bounds = self.bounds
    let targetFrame: CGRect
    if bounds.width <= 0 || bounds.height <= 0 {
      targetFrame = .zero
    } else if currentImageSize.width <= 0 || currentImageSize.height <= 0 {
      targetFrame = bounds
    } else {
      let widthScale = bounds.width / currentImageSize.width
      let heightScale = bounds.height / currentImageSize.height
      let scale: CGFloat

      switch currentScaling {
      case .fit:
        scale = min(widthScale, heightScale)
      }

      let scaledSize = CGSize(
        width: currentImageSize.width * scale,
        height: currentImageSize.height * scale
      )

      let originX = (bounds.width - scaledSize.width) / 2
      let originY: CGFloat
      switch currentScaling {
      case .fit:
        originY = (bounds.height - scaledSize.height) / 2
      }
      targetFrame = CGRect(origin: CGPoint(x: originX, y: originY), size: scaledSize)
    }

    guard contentLayer.frame != targetFrame else { return }
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    contentLayer.frame = targetFrame
    CATransaction.commit()
  }

  private func updateContentsScale() {
    let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
    if layer?.contentsScale != scale {
      layer?.contentsScale = scale
    }
    if contentLayer.contentsScale != scale {
      contentLayer.contentsScale = scale
    }
  }
}
