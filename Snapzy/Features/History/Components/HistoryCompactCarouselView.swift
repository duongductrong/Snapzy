//
//  HistoryCompactCarouselView.swift
//  Snapzy
//
//  Draggable compact carousel with trackpad gesture support
//

import AppKit
import QuartzCore
import SwiftUI

struct HistoryCompactRevealRequest: Equatable {
  let id = UUID()
  let recordID: UUID
  let animated: Bool
}

struct HistoryCompactCarouselView: View {
  let records: [CaptureHistoryRecord]
  let selectedId: UUID?
  let revealRequest: HistoryCompactRevealRequest?
  @Binding var scrollOffset: CGFloat
  let onSelect: (CaptureHistoryRecord) -> Void

  @State private var dragTranslation: CGFloat = 0
  @State private var isHoveringZone = false
  @State private var isDraggingContent = false
  @State private var handledRevealID: UUID?
  @State private var keyboardScroll: KeyboardScroll?
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @AppStorage(PreferencesKeys.historyBackgroundStyle) private var backgroundStyle: HistoryBackgroundStyle = .defaultStyle

  private static let cardWidth: CGFloat = 196
  private static let cardSpacing: CGFloat = 26
  private static let horizontalPadding: CGFloat = 4

  var body: some View {
    GeometryReader { geometry in
      let layout = Layout(
        viewportWidth: geometry.size.width,
        cardCount: records.count,
        request: revealRequest,
        targetIndex: revealRequest.flatMap { request in records.firstIndex { $0.id == request.recordID } },
        reduceMotion: reduceMotion,
        isDragging: isDraggingContent
      )
      let cards = cardRow(layout: layout)

      // Only the row's translation needs to update at animation-frame frequency.
      TimelineView(.animation(paused: keyboardScroll == nil)) { _ in
        let offset = layout.clamped(displayedScrollOffset - dragTranslation)
        cards.offset(x: layout.isScrollable ? -offset : layout.centeredOffset)
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
      .contentShape(Rectangle())
      .simultaneousGesture(carouselDragGesture(layout: layout))
      .background(
        HistoryCompactTrackpadScrollObserver(isEnabled: layout.isScrollable) { delta in
          setScrollOffset(layout.clamped(displayedScrollOffset - delta))
        }
      )
      .clipped()
      .onAppear {
        updateLayout(layout)
        updateCursor(isScrollable: layout.isScrollable)
      }
      .onChange(of: layout) { newLayout in updateLayout(newLayout) }
      .onChange(of: layout.isScrollable) { scrollable in updateCursor(isScrollable: scrollable) }
      .onDisappear {
        keyboardScroll = nil
        isDraggingContent = false
        isHoveringZone = false
        dragTranslation = 0
        NSCursor.arrow.set()
      }
      .onHover { hovering in
        isHoveringZone = hovering
        updateCursor(isScrollable: layout.isScrollable)
      }
      .task(id: keyboardScroll) {
        guard let keyboardScroll else { return }
        let remaining = keyboardScroll.endTime - CACurrentMediaTime()
        try? await Task.sleep(for: .seconds(max(remaining, 0)))
        guard !Task.isCancelled, self.keyboardScroll == keyboardScroll else { return }
        self.keyboardScroll = nil
      }
    }
  }

  private func cardRow(layout: Layout) -> some View {
    LazyHStack(spacing: Self.cardSpacing) {
      ForEach(records) { record in
        HistoryCardView(
          record: record,
          isSelected: selectedId == record.id,
          onTap: {
            if keyboardScroll != nil {
              setScrollOffset(displayedScrollOffset)
            }
            onSelect(record)
          },
          reservedScrollAxis: layout.isScrollable ? .horizontal : nil,
          backgroundStyle: backgroundStyle
        )
        .equatable()
        .frame(width: Self.cardWidth)
        .contextMenu {
          HistoryContextMenu(record: record)
        }
      }
    }
    .padding(.horizontal, Self.horizontalPadding)
    .padding(.vertical, 6)
  }

  private var displayedScrollOffset: CGFloat {
    keyboardScroll?.offset(at: CACurrentMediaTime()) ?? scrollOffset
  }

  private func setScrollOffset(_ offset: CGFloat) {
    keyboardScroll = nil
    if scrollOffset != offset {
      scrollOffset = offset
    }
  }

  private func carouselDragGesture(layout: Layout) -> some Gesture {
    DragGesture(minimumDistance: 6)
      .onChanged { value in
        guard layout.isScrollable else { return }
        if keyboardScroll != nil {
          setScrollOffset(layout.clamped(displayedScrollOffset))
        }
        dragTranslation = value.translation.width
        isDraggingContent = true
        updateCursor(isScrollable: true)
      }
      .onEnded { value in
        if layout.isScrollable {
          setScrollOffset(layout.clamped(displayedScrollOffset - value.translation.width))
        }
        dragTranslation = 0
        isDraggingContent = false
        updateCursor(isScrollable: layout.isScrollable)
      }
  }

  private func updateLayout(_ layout: Layout) {
    guard layout.viewportWidth > 0 else { return }
    // While a pointer drag owns the row, keep the latest reveal pending until release.
    if layout.isDragging {
      setScrollOffset(layout.clamped(scrollOffset))
      return
    }

    let needsReveal = handledRevealID != layout.request?.id || keyboardScroll != nil
    handledRevealID = layout.request?.id
    guard needsReveal, let request = layout.request, let targetIndex = layout.targetIndex else {
      let offset = layout.request == nil ? scrollOffset : displayedScrollOffset
      setScrollOffset(layout.clamped(offset))
      return
    }

    let now = CACurrentMediaTime()
    let current = layout.clamped(keyboardScroll?.offset(at: now) ?? scrollOffset)
    let target = layout.offsetToReveal(cardAt: targetIndex, from: current)
    guard request.animated, !layout.reduceMotion, abs(target - current) > 0.5 else {
      setScrollOffset(target)
      return
    }

    keyboardScroll = KeyboardScroll(start: current, target: target, startTime: now)
    scrollOffset = target
  }

  private func updateCursor(isScrollable: Bool) {
    guard isScrollable else {
      NSCursor.arrow.set()
      return
    }

    if isDraggingContent {
      NSCursor.closedHand.set()
    } else if isHoveringZone {
      NSCursor.openHand.set()
    } else {
      NSCursor.arrow.set()
    }
  }
}

private extension HistoryCompactCarouselView {
  struct Layout: Equatable {
    let viewportWidth: CGFloat
    let cardCount: Int
    let request: HistoryCompactRevealRequest?
    let targetIndex: Int?
    let reduceMotion: Bool
    let isDragging: Bool

    var contentWidth: CGFloat {
      guard cardCount > 0 else { return 0 }
      return CGFloat(cardCount) * cardWidth + CGFloat(cardCount - 1) * cardSpacing + 2 * horizontalPadding
    }

    var maxScrollOffset: CGFloat {
      max(contentWidth - viewportWidth, 0)
    }

    var centeredOffset: CGFloat {
      max((viewportWidth - contentWidth) / 2, 0)
    }

    var isScrollable: Bool {
      maxScrollOffset > 1
    }

    func clamped(_ offset: CGFloat) -> CGFloat {
      isScrollable ? min(max(offset, 0), maxScrollOffset) : 0
    }

    func offsetToReveal(cardAt index: Int, from offset: CGFloat) -> CGFloat {
      // Include the existing padding to give the selected card's scaled border room.
      let leading = CGFloat(index) * (cardWidth + cardSpacing)
      let trailing = leading + cardWidth + 2 * horizontalPadding
      if leading < offset { return clamped(leading) }
      if trailing > offset + viewportWidth { return clamped(trailing - viewportWidth) }
      return offset
    }
  }

  struct KeyboardScroll: Equatable {
    let start: CGFloat
    let target: CGFloat
    let startTime: CFTimeInterval

    private static let duration: CFTimeInterval = 0.18

    var endTime: CFTimeInterval { startTime + Self.duration }

    func offset(at time: CFTimeInterval) -> CGFloat {
      let remaining = CGFloat(1 - min(max((time - startTime) / Self.duration, 0), 1))
      return target + (start - target) * remaining * remaining * remaining
    }
  }
}

private struct HistoryCompactTrackpadScrollObserver: NSViewRepresentable {
  let isEnabled: Bool
  let onScroll: (CGFloat) -> Void

  func makeNSView(context: Context) -> HistoryCompactTrackpadScrollView {
    let view = HistoryCompactTrackpadScrollView()
    view.isEnabled = isEnabled
    view.onScroll = onScroll
    return view
  }

  func updateNSView(_ nsView: HistoryCompactTrackpadScrollView, context: Context) {
    nsView.isEnabled = isEnabled
    nsView.onScroll = onScroll
  }

  static func dismantleNSView(_ nsView: HistoryCompactTrackpadScrollView, coordinator: ()) {
    nsView.cleanup()
  }
}

private final class HistoryCompactTrackpadScrollView: NSView {
  var isEnabled = false
  var onScroll: ((CGFloat) -> Void)?

  private var monitor: Any?

  override init(frame frameRect: NSRect) {
    super.init(frame: frameRect)
    installMonitorIfNeeded()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  func cleanup() {
    if let monitor {
      NSEvent.removeMonitor(monitor)
      self.monitor = nil
    }
  }

  private func installMonitorIfNeeded() {
    guard monitor == nil else { return }

    monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
      guard let self else { return event }
      return self.handleScrollEvent(event) ? nil : event
    }
  }

  private func handleScrollEvent(_ event: NSEvent) -> Bool {
    guard isEnabled, let window, event.window === window else { return false }
    guard !event.modifierFlags.contains(.command) else { return false }

    let location = convert(event.locationInWindow, from: nil)
    guard bounds.contains(location) else { return false }

    let multiplier: CGFloat = event.hasPreciseScrollingDeltas ? 1 : 18
    let dominantDelta = abs(event.scrollingDeltaX) > 0.5
      ? CGFloat(event.scrollingDeltaX)
      : CGFloat(event.scrollingDeltaY)
    let delta = dominantDelta * multiplier

    guard abs(delta) > 0.5 else { return false }
    onScroll?(delta)
    return true
  }
}
