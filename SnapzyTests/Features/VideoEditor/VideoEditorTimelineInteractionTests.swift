//
//  VideoEditorTimelineInteractionTests.swift
//  SnapzyTests
//
//  The real editor window: the timeline builds its context menus on demand inside hosting views
//  of its own, and the plain-key shortcuts follow only the values that enable them.
//

import AppKit
import AVFoundation
@testable import Snapzy
import XCTest

@MainActor
final class VideoEditorTimelineInteractionTests: XCTestCase {
  private var controller: VideoEditorWindowController!
  private var state: VideoEditorState {
    controller.editorState!
  }

  private var window: NSWindow {
    controller.window!
  }

  override func setUp() async throws {
    try await super.setUp()
    let directory = FileManager.default.temporaryDirectory
    let url = try await VideoEditorProjectMediaFixtures.makeVideo(
      in: directory, name: "timeline-interaction.mov", seconds: 12
    )
    let duration = try await AVURLAsset(url: url).load(.duration).seconds
    let clips = [(0.0, 4.0), (4.0, 8.0), (8.0, duration)].map { start, end in
      TimelineClip(
        source: .primary, sourceDuration: duration, sourceStart: start, sourceEnd: end,
        slotStart: start, slotEnd: end
      )
    }
    controller = VideoEditorWindowController(url: url, sessionData: VideoEditorSessionData(
      sourceSnapshotURL: url, clips: clips
    ))
    controller.showWindow(nil)
    window.orderFrontRegardless()
    try await pause(1.5)
  }

  override func tearDown() async throws {
    controller?.window?.close()
    controller = nil
    try await super.tearDown()
  }

  func testClipContextMenuHasItsItems() async throws {
    // The strip shows a loading row, without clips or their menus, until the thumbnails are
    // extracted. That can take several seconds on a cold CI runner.
    var titles: [String] = []
    for _ in 0 ..< 300 {
      titles = contextMenuTitles(at: 6)
      if titles.contains(L10n.VideoEditor.splitAtPlayhead) { break }
      try await pause(0.1)
    }
    XCTAssertTrue(titles.contains(L10n.VideoEditor.splitAtPlayhead), "\(titles)")
    XCTAssertTrue(titles.contains(L10n.VideoEditor.removeClip), "\(titles)")
  }

  func testPlainKeysSplitAndDeleteTheSelectedClipUnlessExporting() async throws {
    state.seek(to: CMTime(seconds: 6, preferredTimescale: 600))
    state.selectClip(id: state.clips[1].id)
    try await pause(0.3)
    try press("s", keyCode: 1)
    try await pause(0.3)
    XCTAssertEqual(state.clips.count, 4)

    state.selectClip(id: state.clips[3].id)
    try await pause(0.3)
    state.isExporting = true
    try await pause(0.3)
    try press("\u{8}", keyCode: 51)
    XCTAssertEqual(state.clips.count, 4, "Shortcuts must do nothing while exporting")
    state.isExporting = false
    try await pause(0.3)
    try press("\u{8}", keyCode: 51)
    XCTAssertEqual(state.clips.count, 3)
  }

  // MARK: - Input

  private func press(_ characters: String, keyCode: UInt16) throws {
    let event = try XCTUnwrap(NSEvent.keyEvent(
      with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
      context: nil, characters: characters, charactersIgnoringModifiers: characters, isARepeat: false,
      keyCode: keyCode
    ))
    _ = window.performKeyEquivalent(with: event)
  }

  /// Titles of the menu a right-click over `time` in the clip strip opens; empty without a menu.
  private func contextMenuTitles(at time: TimeInterval) -> [String] {
    guard let point = clipPoint(time), let event = NSEvent.mouseEvent(
      with: .rightMouseDown, location: point, modifierFlags: [], timestamp: 0,
      windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1
    ) else { return [] }
    var view = window.contentView?.superview?.hitTest(point)
    while let current = view {
      if let menu = current.menu(for: event) { return menu.items.map(\.title) }
      view = current.superview
    }
    return []
  }

  /// Window point over `time` in the clip strip, right below the ruler.
  private func clipPoint(_ time: TimeInterval) -> CGPoint? {
    guard let timeline = descendants(of: window.contentView).first(where: {
      String(describing: type(of: $0)).hasPrefix("TimelineScrollingView") && $0.bounds.height > 60
    }) else { return nil }
    let x = state.timelineViewport.x(for: time) - state.timelineViewport.scrollOffset
    let y = TimelineRulerView.height + VideoTimelineView.spacing + VideoTimelineView.frameStripHeight / 2
    return timeline.convert(CGPoint(x: x, y: y), to: nil)
  }

  private func descendants(of view: NSView?) -> [NSView] {
    guard let view else { return [] }
    return [view] + view.subviews.flatMap { descendants(of: $0) }
  }

  private func pause(_ seconds: TimeInterval) async throws {
    try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
  }
}
