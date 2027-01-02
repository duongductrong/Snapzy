//
//  VideoEditorRegionIsolation.swift
//  Snapzy
//
//  Keeps a change in one part of the editor window from costing work in every other part.
//

import Combine
import SwiftUI

/// Follows a few values of the editor state and publishes only when one of them changed.
///
/// `VideoEditorState` publishes for every edit. A view that observes it is invalidated each
/// time, and SwiftUI then revisits everything laid out around that view (about 14 ms for the
/// whole window) even when the view ends up rendering the same thing.
@MainActor
final class VideoEditorObservedValue<Value: Equatable>: ObservableObject {
  @Published private(set) var value: Value
  private var subscription: AnyCancellable?

  /// Explicit and nonisolated: avoids macOS 13-15 swift_task_deinitOnExecutor abort (#668).
  nonisolated deinit {}

  init(state: VideoEditorState, read: @escaping @MainActor (VideoEditorState) -> Value) {
    value = read(state)
    // The state publishes before it stores, so read on the next main queue turn. That also
    // merges the several fields one edit touches, and still lands in the same frame.
    subscription = state.objectWillChange
      .debounce(for: .zero, scheduler: DispatchQueue.main)
      .sink { [weak self, weak state] in
        MainActor.assumeIsolated {
          guard let self, let state else { return }
          let current = read(state)
          if current != self.value { self.value = current }
        }
      }
  }
}

/// Renders `content` from values read off the editor state, and again only when they change.
struct VideoEditorObserving<Value: Equatable, Content: View>: View {
  @StateObject private var observed: VideoEditorObservedValue<Value>
  private let content: (Value) -> Content

  init(
    _ state: VideoEditorState,
    read: @escaping @MainActor (VideoEditorState) -> Value,
    @ViewBuilder content: @escaping (Value) -> Content
  ) {
    _observed = StateObject(wrappedValue: VideoEditorObservedValue(state: state, read: read))
    self.content = content
  }

  var body: some View {
    content(observed.value)
  }
}

/// What the isolated regions host. SwiftUI's environment stops at an AppKit view, so the
/// enabled state is handed over (the appearance follows the window by itself).
struct VideoEditorHostedContent<Content: View>: View {
  let content: Content
  let isEnabled: Bool

  var body: some View {
    content.disabled(!isEnabled)
  }
}

/// Hosts a part of the window in its own hosting view, filling the space it is offered.
///
/// On any visual change SwiftUI walks and re-attaches every layer of the hosting view that
/// changed. The timeline alone has hundreds, which every playback tick and slider step paid
/// for.
struct VideoEditorHostedRegion<Content: View>: NSViewRepresentable {
  private let content: Content

  init(@ViewBuilder content: () -> Content) {
    self.content = content()
  }

  func makeNSView(context: Context) -> NSHostingView<VideoEditorHostedContent<Content>> {
    let view = NSHostingView(rootView: hosted(context))
    // The region is sized from outside, so nothing has to measure what is in it.
    view.sizingOptions = []
    return view
  }

  func updateNSView(_ view: NSHostingView<VideoEditorHostedContent<Content>>, context: Context) {
    view.rootView = hosted(context)
  }

  private func hosted(_ context: Context) -> VideoEditorHostedContent<Content> {
    VideoEditorHostedContent(content: content, isEnabled: context.environment.isEnabled)
  }

  func sizeThatFits(
    _ proposal: ProposedViewSize, nsView _: NSHostingView<VideoEditorHostedContent<Content>>, context _: Context
  ) -> CGSize? {
    proposal.replacingUnspecifiedDimensions(by: .zero)
  }

  /// Same reason as in `VideoEditorWindow.close()`: a hosting view released inside a Swift
  /// Concurrency task aborts on macOS 15.
  static func dismantleNSView(_ view: NSHostingView<VideoEditorHostedContent<Content>>, coordinator _: ()) {
    CFRunLoopPerformBlock(CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue) {
      withExtendedLifetime(view) {}
    }
    CFRunLoopWakeUp(CFRunLoopGetMain())
  }
}
