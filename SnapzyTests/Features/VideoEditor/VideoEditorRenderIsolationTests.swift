//
//  VideoEditorRenderIsolationTests.swift
//  SnapzyTests
//
//  What keeps editing smooth: views follow only the values they draw, scrolling renders
//  no track again, and closing stops background decoding.
//

import AVFoundation
import Combine
@testable import Snapzy
import SwiftUI
import XCTest

@MainActor
final class VideoEditorRenderIsolationTests: XCTestCase {
  func testObservedValuePublishesOnlyWhenItsOwnValueChanges() {
    let state = VideoEditorState(url: URL(fileURLWithPath: "/tmp/\(UUID().uuidString).mov"))
    let observed = VideoEditorObservedValue(state: state) { $0.backgroundPadding }
    var published: [CGFloat] = []
    let subscription = observed.$value.dropFirst().sink { published.append($0) }

    state.isLeftSidebarVisible.toggle()
    state.backgroundShadowIntensity = 0.31
    drainMainQueue()
    XCTAssertEqual(published, [])

    state.backgroundPadding = 12
    state.backgroundPadding = 34
    drainMainQueue()
    XCTAssertEqual(published, [34])
    XCTAssertEqual(observed.value, 34)
    subscription.cancel()
  }

  func testScrollingInsideTheRenderRangeLeavesTheTracksAlone() {
    let viewport = VideoEditorTimelineViewport()
    viewport.viewportWidth = 1000
    viewport.durationSeconds = 600
    viewport.setZoom(10, keepingTimeAtViewportX: 0, anchorViewportX: 0)
    var renders = 0
    let subscription = viewport.contentLayout.$value.dropFirst().sink { _ in renders += 1 }

    // The range covers three to four viewports and moves on in whole viewports.
    viewport.scrollOffset = 10
    renders = 0
    for offset in stride(from: CGFloat(20), through: 900, by: 10) {
      viewport.scrollOffset = offset
    }
    XCTAssertEqual(renders, 0)

    viewport.scrollOffset = 2500
    XCTAssertEqual(renders, 1)
    XCTAssertEqual(viewport.contentLayout.value.renderRange, viewport.renderRange)

    viewport.setZoom(12, keepingTimeAtViewportX: 0, anchorViewportX: 0)
    XCTAssertEqual(viewport.contentLayout.value.contentWidth, viewport.contentWidth)
    XCTAssertEqual(viewport.contentLayout.value.renderRange, viewport.renderRange)
    subscription.cancel()
  }

  func testClosedWaveformCacheDecodesNothing() async throws {
    let url = try makeToneFile(seconds: 2)

    let cancelled = VideoEditorLoadingToken()
    cancelled.cancel()
    let stopped = await VideoEditorAudioWaveformCache.extractWaveform(for: url, token: cancelled)
    XCTAssertTrue(stopped.isEmpty)
    let complete = await VideoEditorAudioWaveformCache.extractWaveform(for: url)
    XCTAssertFalse(complete.isEmpty)

    let cache = VideoEditorAudioWaveformCache()
    cache.ensureLoaded(for: url)
    cache.close()
    cache.ensureLoaded(for: url)
    try await Task.sleep(nanoseconds: 400_000_000)
    XCTAssertNil(cache.waveform(for: url))
  }

  private func drainMainQueue() {
    let drained = expectation(description: "main queue drained")
    DispatchQueue.main.async {
      DispatchQueue.main.async { drained.fulfill() }
    }
    wait(for: [drained], timeout: 2)
  }

  private func makeToneFile(seconds: Double) throws -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("snapzy-waveform-tone.caf")
    let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 8000, channels: 1))
    let frames = AVAudioFrameCount(seconds * 8000)
    let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames))
    buffer.frameLength = frames
    let samples = try XCTUnwrap(buffer.floatChannelData)[0]
    for index in 0 ..< Int(frames) {
      samples[index] = sinf(Float(index) * 0.2) * 0.5
    }
    try AVAudioFile(forWriting: url, settings: format.settings).write(from: buffer)
    return url
  }

  /// SwiftUI's environment stops at the hosting views, so `.disabled()` around a region (an
  /// export or an AI run) only locks it because the state is handed over.
  func testDisablingARegionReachesWhatItHosts() {
    var seen: [Bool] = []
    func region(isLocked: Bool) -> some View {
      VideoEditorHostedRegion {
        TimelineScrollHost(viewport: VideoEditorTimelineViewport(), contentSize: CGSize(width: 50, height: 50)) {
          EnabledProbe { seen.append($0) }
        }
      }
      .disabled(isLocked)
      .frame(width: 100, height: 100)
    }
    let window = NSWindow(
      contentRect: CGRect(x: 0, y: 0, width: 100, height: 100), styleMask: .borderless, backing: .buffered, defer: false
    )
    window.isReleasedWhenClosed = false
    defer { window.close() }
    for isLocked in [false, true, false] {
      if let view = window.contentView as? NSHostingView<AnyView> {
        view.rootView = AnyView(region(isLocked: isLocked))
      } else {
        window.contentView = NSHostingView(rootView: AnyView(region(isLocked: isLocked)))
      }
      window.contentView?.layoutSubtreeIfNeeded()
      RunLoop.main.run(until: Date().addingTimeInterval(0.2))
      window.contentView?.layoutSubtreeIfNeeded()
      XCTAssertEqual(seen.last, !isLocked)
    }
  }
}

private struct EnabledProbe: View {
  @Environment(\.isEnabled) private var isEnabled
  let report: (Bool) -> Void

  var body: some View {
    let _ = report(isEnabled)
    Color.clear
  }
}
