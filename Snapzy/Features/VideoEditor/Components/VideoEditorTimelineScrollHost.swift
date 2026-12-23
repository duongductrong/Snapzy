//
//  VideoEditorTimelineScrollHost.swift
//  Snapzy
//
//  Scrolls the timeline by moving one AppKit view. Offsetting the tracks in SwiftUI makes it
//  place every clip, caption and waveform again on each scroll step.
//

import AppKit
import Combine
import SwiftUI

/// The timeline's tracks, clipped to the viewport and moved to its scroll position.
///
/// The view moves in the same call that changes `scrollOffset`, so a pointer location read
/// inside `content` always matches it.
struct TimelineScrollHost<Content: View>: NSViewRepresentable {
  private let viewport: VideoEditorTimelineViewport
  private let contentSize: CGSize
  private let content: Content

  init(viewport: VideoEditorTimelineViewport, contentSize: CGSize, @ViewBuilder content: () -> Content) {
    self.viewport = viewport
    self.contentSize = contentSize
    self.content = content()
  }

  func makeNSView(context: Context) -> TimelineScrollingView<Content> {
    TimelineScrollingView(content: hosted(context), sizingOptions: [], viewport: viewport) { -$0 }
  }

  func updateNSView(_ view: TimelineScrollingView<Content>, context: Context) {
    view.update(content: hosted(context), size: contentSize) { -$0 }
  }

  private func hosted(_ context: Context) -> VideoEditorHostedContent<Content> {
    VideoEditorHostedContent(content: content, isEnabled: context.environment.isEnabled)
  }

  func sizeThatFits(_ proposal: ProposedViewSize, nsView _: TimelineScrollingView<Content>, context _: Context)
    -> CGSize? {
    proposal.replacingUnspecifiedDimensions(by: .zero)
  }

  static func dismantleNSView(_ view: TimelineScrollingView<Content>, coordinator _: ()) {
    view.dismantle()
  }
}

/// A track badge that stays at the visible leading edge while its track scrolls underneath.
/// Fills the width it is given; only the badge itself takes the pointer.
struct TimelineStickyBadge<Content: View>: NSViewRepresentable {
  private let viewport: VideoEditorTimelineViewport
  private let maxX: CGFloat
  private let content: Content

  /// - Parameter maxX: Furthest the badge may go, so it never leaves the end of its track.
  init(viewport: VideoEditorTimelineViewport, maxX: CGFloat, @ViewBuilder content: () -> Content) {
    self.viewport = viewport
    self.maxX = maxX
    self.content = content()
  }

  private var position: (CGFloat) -> CGFloat {
    let limit = max(4, maxX)
    return { min($0 + 4, limit) }
  }

  func makeNSView(context: Context) -> TimelineScrollingView<Content> {
    TimelineScrollingView(
      content: hosted(context), sizingOptions: [.intrinsicContentSize], viewport: viewport, position: position
    )
  }

  func updateNSView(_ view: TimelineScrollingView<Content>, context: Context) {
    view.update(content: hosted(context), size: nil, position: position)
  }

  private func hosted(_ context: Context) -> VideoEditorHostedContent<Content> {
    VideoEditorHostedContent(content: content, isEnabled: context.environment.isEnabled)
  }

  func sizeThatFits(_ proposal: ProposedViewSize, nsView _: TimelineScrollingView<Content>, context _: Context)
    -> CGSize? {
    proposal.replacingUnspecifiedDimensions(by: .zero)
  }

  static func dismantleNSView(_ view: TimelineScrollingView<Content>, coordinator _: ()) {
    view.dismantle()
  }
}

/// Keeps a hosting view at a horizontal position derived from the scroll offset.
@MainActor
final class TimelineScrollingView<Content: View>: NSView {
  private let hostingView: NSHostingView<VideoEditorHostedContent<Content>>
  private var position: (CGFloat) -> CGFloat
  private var scrollOffset: CGFloat = 0
  private var subscription: AnyCancellable?

  /// Explicit and nonisolated: avoids macOS 13-15 swift_task_deinitOnExecutor abort (#668).
  nonisolated deinit {}

  init(
    content: VideoEditorHostedContent<Content>,
    sizingOptions: NSHostingSizingOptions,
    viewport: VideoEditorTimelineViewport,
    position: @escaping (CGFloat) -> CGFloat
  ) {
    hostingView = NSHostingView(rootView: content)
    hostingView.sizingOptions = sizingOptions
    self.position = position
    super.init(frame: .zero)
    addSubview(hostingView)
    // Emits the current offset right away, then each new one before it is stored.
    subscription = viewport.$scrollOffset.sink { [weak self] offset in
      MainActor.assumeIsolated {
        self?.scrollOffset = offset
        self?.moveContent()
      }
    }
  }

  @available(*, unavailable)
  required init?(coder _: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  override var isFlipped: Bool {
    true
  }

  /// Only the content takes the pointer, never the empty space around it.
  override func hitTest(_ point: NSPoint) -> NSView? {
    let hit = super.hitTest(point)
    return hit === self ? nil : hit
  }

  /// - Parameter size: Size of the content; `nil` uses its own size, centered vertically.
  func update(content: VideoEditorHostedContent<Content>, size: CGSize?, position: @escaping (CGFloat) -> CGFloat) {
    self.position = position
    hostingView.rootView = content
    let target = size ?? hostingView.fittingSize
    if hostingView.frame.size != target { hostingView.setFrameSize(target) }
    centersVertically = size == nil
    moveContent()
  }

  private var centersVertically = false

  override func layout() {
    super.layout()
    moveContent()
  }

  private func moveContent() {
    let scale = window?.backingScaleFactor ?? 2
    let x = (position(scrollOffset) * scale).rounded() / scale
    let y = centersVertically ? ((bounds.height - hostingView.frame.height) / 2 * scale).rounded() / scale : 0
    let origin = CGPoint(x: x, y: y)
    if hostingView.frame.origin != origin { hostingView.setFrameOrigin(origin) }
  }

  /// See `VideoEditorHostedRegion.dismantleNSView`.
  func dismantle() {
    subscription = nil
    let hosted = hostingView
    CFRunLoopPerformBlock(CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue) {
      withExtendedLifetime(hosted) {}
    }
    CFRunLoopWakeUp(CFRunLoopGetMain())
  }
}
