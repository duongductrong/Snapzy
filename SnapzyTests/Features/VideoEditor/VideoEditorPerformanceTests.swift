//
//  VideoEditorPerformanceTests.swift
//  SnapzyTests
//
//  Video editor benchmark: a real editor window over a long, heavily edited project.
//  Prints numbers, asserts almost nothing. Skipped unless SNAPZY_VE_PERF=1; run it with
//  `scripts/run-video-editor-benchmark.sh`.
//

import AppKit
import AVFoundation
import Combine
@testable import Snapzy
import SwiftUI
import XCTest

@available(macOS 14.0, *)
@MainActor
final class VideoEditorPerformanceTests: XCTestCase {
  private var controllers: [VideoEditorWindowController] = []

  private var environment: [String: String] {
    ProcessInfo.processInfo.environment
  }

  override func setUp() async throws {
    try await super.setUp()
    guard environment["SNAPZY_VE_PERF"] == "1" else {
      throw XCTSkip("Benchmark: set SNAPZY_VE_PERF=1")
    }
    try await waitForQuietSystem()
  }

  override func tearDown() async throws {
    for controller in controllers {
      controller.window?.close()
    }
    controllers.removeAll()
    try await super.tearDown()
  }

  private func emit(_ line: String) {
    VideoEditorPerformanceOutput.emit(line)
  }

  private func video(_ key: String) throws -> URL {
    guard let path = environment[key], FileManager.default.fileExists(atPath: path) else {
      throw XCTSkip("Benchmark: set \(key) to a video file")
    }
    return URL(fileURLWithPath: path)
  }

  /// Fraction of all cores in use over `seconds`.
  private func systemLoad(over seconds: TimeInterval) async throws -> Double {
    func ticks() -> (busy: Double, total: Double) {
      var info = host_cpu_load_info()
      var count = mach_msg_type_number_t(MemoryLayout<host_cpu_load_info>.size / MemoryLayout<integer_t>.size)
      _ = withUnsafeMutablePointer(to: &info) {
        $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
          host_statistics(mach_host_self(), HOST_CPU_LOAD_INFO, $0, &count)
        }
      }
      let (user, system, idle, nice) = info.cpu_ticks
      let busy = Double(user) + Double(system) + Double(nice)
      return (busy, busy + Double(idle))
    }
    let before = ticks()
    try await sleep(seconds)
    let after = ticks()
    return (after.busy - before.busy) / max(1, after.total - before.total)
  }

  /// The build that ran just before (and Spotlight indexing it) skews every number.
  private func waitForQuietSystem() async throws {
    var load = 1.0
    for _ in 0 ..< 45 {
      load = try await systemLoad(over: 2)
      if load < 0.25 { break }
    }
    emit(String(format: "system load before start: %.0f%%", load * 100))
  }

  // MARK: - Project

  private struct Recipe {
    var clips = 1
    var zooms = 0
    var captions = 0
    var texts = 0
    var cursor = false
    var background = false
    var motionBlur = false
    var speeds = 0

    static let plain = Recipe()
    static let heavy = Recipe(
      clips: 40, zooms: 40, captions: 400, texts: 20, cursor: true, background: true, motionBlur: false
    )
  }

  /// Everything is packed in repeating 30 s blocks so any part of the timeline is equally busy.
  /// `spacing`: seconds between two edits of one kind.
  private func session(url: URL, duration: TimeInterval, recipe: Recipe, clipSpacing: TimeInterval = 7.3)
    -> VideoEditorSessionData {
    var clips: [TimelineClip] = []
    var start: TimeInterval = 0
    for index in 0 ..< recipe.clips {
      let end = index == recipe.clips - 1 ? duration : min(duration, start + clipSpacing)
      clips.append(TimelineClip(
        source: .primary, sourceDuration: duration, sourceStart: start, sourceEnd: end,
        slotStart: start, slotEnd: end
      ))
      start = end
    }
    let zooms = (0 ..< recipe.zooms).map { index in
      ZoomSegment(
        startTime: 1 + Double(index) * 7.3, duration: 4, zoomLevel: 2,
        zoomCenter: CGPoint(x: index.isMultiple(of: 2) ? 0.3 : 0.7, y: 0.4),
        zoomType: recipe.cursor && index.isMultiple(of: 2) ? .auto : .manual
      )
    }
    let captions = (0 ..< recipe.captions).map { index in
      CaptionSegment(
        sourceRange: Double(index) * 2.9 ... (Double(index) * 2.9 + 2.6),
        text: "Caption number \(index) with a few more words in it"
      )
    }
    let texts = (0 ..< recipe.texts).map { index in
      VideoEditorTextOverlay(
        text: "Title \(index)", startTime: 2 + Double(index) * 9, duration: 5,
        normalizedY: 0.2, animation: .pop, trackIndex: index % 2
      )
    }
    let speeds = (0 ..< recipe.speeds).map { index in
      SpeedSegment(startTime: 4 + Double(index) * 11, duration: 3, rate: 2)
    }
    var metadata: RecordingMetadata?
    if recipe.cursor {
      let samples = stride(from: 0.0, to: min(duration, 1200), by: 1.0 / 30).map { time in
        RecordedMouseSample(
          time: time, normalizedX: 0.5 + 0.35 * cos(time * 0.9), normalizedY: 0.5 + 0.3 * sin(time * 1.3),
          isInsideCapture: true
        )
      }
      let clicks = stride(from: 1.0, to: min(duration, 1200), by: 2.5).flatMap { time in
        [
          RecordedClick(time: time, button: .left, phase: .down, normalizedX: 0.5, normalizedY: 0.5),
          RecordedClick(time: time + 0.1, button: .left, phase: .up, normalizedX: 0.5, normalizedY: 0.5),
        ]
      }
      metadata = RecordingMetadata(
        captureSize: CGSize(width: 1920, height: 1080), samplesPerSecond: 30, mouseSamples: samples,
        cursorCapture: RecordingCursorCapture(clicks: clicks), isCursorBaked: false
      )
    }
    return VideoEditorSessionData(
      sourceSnapshotURL: url,
      recordingMetadata: metadata,
      clips: clips,
      zoomSegments: zooms,
      speedSegments: speeds,
      backgroundStyle: recipe.background ? .gradient(.bluePurple) : .none,
      backgroundPadding: recipe.background ? 40 : 0,
      backgroundShadowIntensity: recipe.background ? 0.5 : 0,
      backgroundCornerRadius: recipe.background ? 16 : 0,
      captions: recipe.captions > 0 ? VideoEditorCaptions(segments: captions) : nil,
      motionBlurSettings: recipe.motionBlur ? VideoEditorMotionBlurSettings() : .disabled,
      textOverlays: texts
    )
  }

  private func openEditor(
    _ url: URL,
    recipe: Recipe,
    clipSpacing: TimeInterval = 7.3,
    settle: TimeInterval = 2.5
  ) async throws -> (state: VideoEditorState, window: NSWindow) {
    let duration = try await AVURLAsset(url: url).load(.duration).seconds
    let data = session(url: url, duration: duration, recipe: recipe, clipSpacing: clipSpacing)
    let controller = VideoEditorWindowController(url: url, sessionData: data)
    controllers.append(controller)
    let window = try XCTUnwrap(controller.window)
    let state = try XCTUnwrap(controller.editorState)
    controller.showWindow(nil)
    window.level = .floating
    window.orderFrontRegardless()
    try await sleep(settle)
    try await waitUntilLoaded()
    XCTAssertEqual(state.clips.count, recipe.clips)
    XCTAssertEqual(state.zoomSegments.count, recipe.zooms)
    state.player.volume = 0
    return (state, window)
  }

  private func sleep(_ seconds: TimeInterval) async throws {
    try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
  }

  /// Thumbnails and waveforms load in the background after opening; wait for the CPU to settle.
  private func waitUntilLoaded() async throws {
    let started = CACurrentMediaTime()
    var quiet = 0
    while quiet < 2, CACurrentMediaTime() - started < 30 {
      let cpu = SpikeMetrics.processCPUTime()
      try await sleep(0.3)
      quiet = SpikeMetrics.processCPUTime() - cpu < 0.06 ? quiet + 1 : 0
    }
  }

  // MARK: - Measuring

  /// Runs `body` and reports what it did to the main thread and the screen.
  private func measure(
    _ name: String,
    state: VideoEditorState,
    window: NSWindow,
    body: () async throws -> String?
  ) async throws {
    let recorder = MainThreadSpanRecorder()
    let sampler = DisplaySampler(state: state, window: window)
    try await sleep(0.3)
    let cpu = SpikeMetrics.processCPUTime()
    let machine = SpikeMetrics.machineTicks()
    let started = CACurrentMediaTime()
    let profiler = profile(name)
    recorder.start()
    sampler.start()
    let note = try await body()
    sampler.stop()
    recorder.stop()
    let wall = CACurrentMediaTime() - started
    let cpuUsed = (SpikeMetrics.processCPUTime() - cpu) / wall * 100
    let ticks = SpikeMetrics.machineTicks()
    let machineUsed = Double(ticks.busy - machine.busy) / Double(max(1, ticks.total - machine.total)) * 100

    let spans = recorder.spans.sorted()
    func percentile(_ p: Double) -> Double {
      spans.isEmpty ? 0 : spans[min(spans.count - 1, Int(Double(spans.count) * p))]
    }
    let busy = spans.reduce(0, +) / (wall * 1000) * 100
    let fields = [
      name.padding(toLength: 34, withPad: " ", startingAt: 0),
      String(format: "busy=%5.1f%%", busy),
      String(format: "p95=%5.1f", percentile(0.95)),
      String(format: "p99=%5.1f", percentile(0.99)),
      String(format: "max=%6.1f", spans.last ?? 0),
      "over16=\(spans.filter { $0 > 16.7 }.count)",
      "over33=\(spans.filter { $0 > 33.3 }.count)",
      String(format: "video=%4.1ffps", Double(sampler.videoFrames) / wall),
      String(format: "camera=%4.1ffps", Double(sampler.cameraUpdates) / wall),
      String(format: "refresh=%5.1f", Double(sampler.refreshes) / wall),
      String(format: "freeze=%5.0fms/%d", sampler.longestFreeze, sampler.freezes),
      String(format: "cpu=%5.1f%%", cpuUsed),
      String(format: "machine=%4.1f%%", machineUsed),
      sampler.occludedRefreshes > 0 ? "OCCLUDED=\(sampler.occludedRefreshes)" : "",
      note ?? "",
    ]
    emit(fields.filter { !$0.isEmpty }.joined(separator: " "))
    profiler?.waitUntilExit()
  }

  /// With SNAPZY_VE_PERF_SAMPLES set, also writes a call tree of the scenario there. Sampling
  /// slows the app, so never compare numbers from such a run.
  private func profile(_ name: String) -> Process? {
    guard let folder = environment["SNAPZY_VE_PERF_SAMPLES"] else { return nil }
    let file = name.replacingOccurrences(of: " ", with: "-").replacingOccurrences(of: ":", with: "")
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/sample")
    process.arguments = ["\(ProcessInfo.processInfo.processIdentifier)", "2", "-file", "\(folder)/\(file).txt"]
    process.standardOutput = FileHandle.nullDevice
    process.standardError = FileHandle.nullDevice
    try? process.run()
    return process
  }

  /// Calls `step` at `hertz` on the main thread, the way pointer events arrive.
  private func drive(seconds: TimeInterval, hertz: Double, step: @escaping @MainActor (Double) -> Void) async -> Int {
    await withCheckedContinuation { continuation in
      let started = CACurrentMediaTime()
      var events = 0
      let timer = Timer(timeInterval: 1 / hertz, repeats: true) { timer in
        MainActor.assumeIsolated {
          let progress = (CACurrentMediaTime() - started) / seconds
          guard progress < 1 else {
            timer.invalidate()
            continuation.resume(returning: events)
            return
          }
          events += 1
          step(progress)
        }
      }
      RunLoop.main.add(timer, forMode: .common)
    }
  }

  private func time(_ seconds: TimeInterval) -> CMTime {
    CMTime(seconds: seconds, preferredTimescale: 600)
  }

  /// Plays from `start` for `seconds` and notes how far behind real time playback fell.
  private func play(_ state: VideoEditorState, from _: TimeInterval, seconds: TimeInterval) async throws -> String {
    let before = state.playbackState.currentTime.seconds
    state.play()
    try await sleep(seconds)
    let advanced = state.playbackState.currentTime.seconds - before
    state.pause()
    return String(format: "advanced=%.2f/%.2fs", advanced, seconds)
  }

  private func seek(_ state: VideoEditorState, to seconds: TimeInterval) async throws {
    state.seek(to: time(seconds))
    try await sleep(0.6)
  }

  private func scrollCatcher(in view: NSView?) -> TimelineScrollEventCatcherView? {
    guard let view else { return nil }
    if let catcher = view as? TimelineScrollEventCatcherView { return catcher }
    for sub in view.subviews {
      if let found = scrollCatcher(in: sub) { return found }
    }
    return nil
  }

  // MARK: - Scenarios

  /// A known 50 ms block has to show up as one, or the other numbers mean nothing.
  func test00_control() async throws {
    let recorder = MainThreadSpanRecorder()
    recorder.start()
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { usleep(50_000) }
    try await sleep(0.6)
    recorder.stop()
    let longest = recorder.spans.max() ?? 0
    emit(String(format: "control: 50 ms block measured as %.1f ms", longest))
    XCTAssertEqual(longest, 50, accuracy: 12)
  }

  func test10_playback() async throws {
    let url = try video("SNAPZY_VE_PERF_4K")
    let recipes: [(String, Recipe)] = [
      ("play plain", .plain),
      ("play 1 clip + zooms", Recipe(zooms: 40)),
      ("play 1 clip + zooms + bg", Recipe(zooms: 40, background: true)),
      ("play 1 clip + zooms + blur", Recipe(zooms: 40, motionBlur: true)),
      ("play 1 clip + cursor", Recipe(cursor: true)),
      ("play 1 clip + captions + text", Recipe(captions: 400, texts: 20)),
      ("play 40 clips", Recipe(clips: 40)),
      ("play speed segments", Recipe(speeds: 10)),
      ("play heavy", .heavy),
    ]
    for (name, recipe) in recipes {
      let (state, window) = try await openEditor(url, recipe: recipe)
      try await seek(state, to: 0.5)
      try await measure(name, state: state, window: window) {
        try await self.play(state, from: 0.5, seconds: 6)
      }
      if name == "play heavy" {
        state.timelineViewport.setZoom(20, keepingTimeAtViewportX: 0.5, anchorViewportX: 0)
        try await seek(state, to: 0.5)
        try await measure("play heavy, timeline 20x", state: state, window: window) {
          try await self.play(state, from: 0.5, seconds: 6)
        }
        // Playhead close to the right edge: every tick auto-scrolls.
        let edge = state.timelineViewport.visibleDuration - 2
        try await seek(state, to: edge)
        try await measure("play heavy, auto-follow", state: state, window: window) {
          try await self.play(state, from: edge, seconds: 6)
        }
      }
      window.close()
      controllers.removeAll()
      try await sleep(0.5)
    }
  }

  func test20_timeline() async throws {
    let url = try video("SNAPZY_VE_PERF_4K")
    let (state, window) = try await openEditor(url, recipe: .heavy, settle: 5)
    try await measure("idle", state: state, window: window) {
      try await self.sleep(3)
      return nil
    }

    let catcher = try XCTUnwrap(scrollCatcher(in: window.contentView))
    let location = catcher.convert(NSPoint(x: catcher.bounds.midX, y: catcher.bounds.midY), to: nil)
    for zoom in [4.0, 20.0] {
      state.timelineViewport.setZoom(zoom, keepingTimeAtViewportX: 0, anchorViewportX: 0)
      try await sleep(1.5)
      try await measure("scroll timeline \(Int(zoom))x", state: state, window: window) {
        let events = await self.drive(seconds: 3, hertz: 120) { progress in
          _ = catcher.handleScroll(PerformanceScrollEvent(
            window: window, location: location, deltaX: progress < 0.5 ? -12 : 12
          ))
        }
        return "events=\(events)/360"
      }
    }
    state.timelineViewport.fit()
    try await sleep(1)
    try await measure("pinch timeline 1x-20x", state: state, window: window) {
      let events = await self.drive(seconds: 3, hertz: 60) { progress in
        state.timelineViewport.setZoom(
          1 + 19 * (0.5 - abs(progress - 0.5)) * 2, keepingTimeAtViewportX: 20, anchorViewportX: 300
        )
      }
      return "events=\(events)/180"
    }
    state.timelineViewport.fit()
    try await sleep(1)

    try await measure("scrub", state: state, window: window) {
      state.startScrubbing()
      let events = await self.drive(seconds: 3, hertz: 120) { progress in
        state.scrub(to: self.time(10 + 200 * progress))
      }
      state.endScrubbing()
      return "events=\(events)/360"
    }
    try await sleep(0.5)

    let zoom = try XCTUnwrap(state.zoomSegments.first)
    try await measure("drag zoom block", state: state, window: window) {
      state.beginZoomEdit(id: zoom.id)
      let events = await self.drive(seconds: 2, hertz: 120) { progress in
        state.updateZoom(id: zoom.id, startTime: 1 + progress)
      }
      state.endZoomEdit(id: zoom.id)
      return "events=\(events)/240"
    }
    let clip = state.clips[3]
    try await measure("trim clip", state: state, window: window) {
      state.beginClipTrim(id: clip.id)
      let events = await self.drive(seconds: 2, hertz: 120) { progress in
        state.updateClip(id: clip.id, sourceEnd: clip.sourceEnd - 3 * progress)
      }
      state.endClipTrim()
      return "events=\(events)/240"
    }
    state.undo()
    try await sleep(0.5)
  }

  func test30_sidebar() async throws {
    let url = try video("SNAPZY_VE_PERF_4K")
    let (state, window) = try await openEditor(url, recipe: .heavy, settle: 5)
    try await seek(state, to: 3)
    state.isLeftSidebarVisible = true
    state.leftSidebarPanel = .background
    try await sleep(1)
    try await measure("slider: padding", state: state, window: window) {
      let events = await self.drive(seconds: 2, hertz: 120) { state.backgroundPadding = 100 * $0 }
      return "events=\(events)/240"
    }
    try await measure("slider: corner radius", state: state, window: window) {
      let events = await self.drive(seconds: 2, hertz: 120) { state.backgroundCornerRadius = 40 * $0 }
      return "events=\(events)/240"
    }
    try await measure("slider: shadow", state: state, window: window) {
      let events = await self.drive(seconds: 2, hertz: 120) { state.backgroundShadowIntensity = $0 }
      return "events=\(events)/240"
    }
    let zoom = state.zoomSegments[0]
    state.selectZoom(id: zoom.id)
    state.leftSidebarPanel = .zoom
    try await sleep(1)
    try await measure("slider: zoom level", state: state, window: window) {
      let events = await self.drive(seconds: 2, hertz: 120) { state.updateZoom(id: zoom.id, zoomLevel: 1.5 + 2 * $0) }
      return "events=\(events)/240"
    }
    state.leftSidebarPanel = .cursor
    try await sleep(1)
    try await measure("slider: cursor scale", state: state, window: window) {
      let base = state.cursorSettings
      let events = await self.drive(seconds: 2, hertz: 120) { progress in
        var settings = base
        settings.scale = 1 + 2 * progress
        state.setCursorSettings(settings, recordUndo: false)
      }
      return "events=\(events)/240"
    }
    let text = state.textOverlays[0]
    state.selectTextOverlay(id: text.id)
    state.leftSidebarPanel = .text
    try await sleep(1)
    try await measure("slider: text size", state: state, window: window) {
      let events = await self.drive(seconds: 2, hertz: 120) { progress in
        state.updateTextOverlay(id: text.id, recordUndo: false) { $0.fontSize = 20 + 80 * progress }
      }
      return "events=\(events)/240"
    }
    try await measure("drag text on canvas", state: state, window: window) {
      let events = await self.drive(seconds: 2, hertz: 120) { progress in
        state.updateTextOverlay(id: text.id, recordUndo: false) { $0.normalizedX = 0.2 + 0.6 * progress }
      }
      return "events=\(events)/240"
    }
    state.leftSidebarPanel = .captions
    try await sleep(1)
    try await measure("slider: caption size", state: state, window: window) {
      let events = await self.drive(seconds: 2, hertz: 120) { progress in
        state.captions.settings.fontSize = 0.03 + 0.05 * progress
      }
      return "events=\(events)/240"
    }
    let panels: [VideoEditorLeftSidebarPanel] = [.background, .zoom, .text, .cursor, .captions]
    try await measure("switch sidebar panels", state: state, window: window) {
      for index in 0 ..< 10 {
        state.leftSidebarPanel = panels[index % panels.count]
        try await self.sleep(0.3)
      }
      return "switches=10"
    }
  }

  /// What one state change costs the main thread, by what it touches. "nothing" publishes
  /// without changing a value, so it shows the price every other change also pays.
  func test35_changeCost() async throws {
    let (state, window) = try await openEditor(video("SNAPZY_VE_PERF_4K"), recipe: .heavy)
    func cost(_ name: String, _ change: (Int) -> Void) async throws {
      try await sleep(0.3)
      let recorder = MainThreadSpanRecorder()
      recorder.start()
      let cpu = SpikeMetrics.processCPUTime()
      let process = profile(name.replacingOccurrences(of: ",", with: ""))
      let count = process == nil ? 25 : 55
      for step in 0 ..< count {
        change(step)
        try await sleep(0.04)
      }
      recorder.stop()
      process?.waitUntilExit()
      emit(String(
        format: "change: %@ busy=%.1f ms, CPU=%.1f ms per change", name.padding(
          toLength: 34,
          withPad: " ",
          startingAt: 0
        ),
        recorder.spans.reduce(0, +) / Double(count), (SpikeMetrics.processCPUTime() - cpu) / Double(count) * 1000
      ))
    }
    _ = window
    try await cost("idle (no change)") { _ in }
    for panel in [nil, VideoEditorLeftSidebarPanel.background, .zoom, .text, .cursor, .captions] {
      if let panel {
        if !state.isLeftSidebarVisible || state.leftSidebarPanel != panel { state.selectLeftSidebarPanel(panel) }
      }
      let label = panel.map { "\($0)" } ?? "no sidebar"
      try await cost("nothing, \(label)") { _ in state.objectWillChange.send() }
      try await cost("shadow, \(label)") { state.backgroundShadowIntensity = 0.3 + 0.01 * CGFloat($0) }
    }
  }

  func test40_addItems() async throws {
    let url = try video("SNAPZY_VE_PERF_4K")
    let (state, window) = try await openEditor(url, recipe: .heavy, settle: 5)
    func repeated(_ name: String, _ action: @escaping @MainActor (Int) -> Void) async throws {
      try await measure(name, state: state, window: window) {
        for index in 0 ..< 10 {
          action(index)
          try await self.sleep(0.2)
        }
        return "actions=10"
      }
    }
    /// Typed helper: Xcode 26 gives up type-checking this arithmetic inside the closures.
    func seconds(_ index: Int, from start: TimeInterval, every step: TimeInterval = 6) -> TimeInterval {
      start + TimeInterval(index) * step
    }
    try await repeated("add zoom") { index in _ = state.addZoom(at: seconds(index, from: 400)) }
    try await repeated("split clip") { index in _ = state.splitClip(atTimeline: seconds(index, from: 400)) }
    try await repeated("add text") { index in _ = state.addTextOverlay(at: seconds(index, from: 400)) }
    try await repeated("undo") { _ in state.undo() }
    try await repeated("seek") { index in state.seek(to: self.time(seconds(index, from: 30, every: 20))) }
    try await repeated("add speed") { index in
      let start = seconds(index, from: 500)
      _ = state.addSpeed(range: start ... (start + 3), rate: 2)
    }
  }

  /// Opens and closes the real window; memory has to come back and the objects have to go.
  /// XCTest keeps one autorelease pool for a whole test while the app drains one per event, so
  /// these two run the editor synchronously inside their own pool. Otherwise AppKit's
  /// autoreleased window (and the editor behind it) looks leaked.
  func test50_memory() throws {
    let url = try video("SNAPZY_VE_PERF_4K")
    let data = session(url: url, duration: 1200, recipe: .heavy)
    emit(String(format: "memory start %.0f MB", VideoEditorPerformanceOutput.footprintMB()))
    for cycle in 1 ... 4 {
      weak var weakState: VideoEditorState?
      weak var weakWindow: NSWindow?
      var peak = 0.0
      try autoreleasepool {
        let controller = VideoEditorWindowController(url: url, sessionData: data)
        let state = try XCTUnwrap(controller.editorState)
        weakState = state
        weakWindow = controller.window
        controller.showWindow(nil)
        controller.window?.orderFrontRegardless()
        spin(6)
        state.player.volume = 0
        for panel in VideoEditorLeftSidebarPanel.allCases {
          state.selectLeftSidebarPanel(panel)
          spin(0.2)
        }
        state.play()
        for _ in 0 ..< 10 {
          spin(0.3)
          peak = max(peak, VideoEditorPerformanceOutput.footprintMB())
        }
        state.pause()
        controller.window?.close()
        spin(0.5)
      }
      autoreleasepool { spin(3) }
      emit(String(
        format: "memory cycle %d: peak=%.0f MB, closed=%.0f MB, leaked state=%d window=%d",
        cycle, peak, VideoEditorPerformanceOutput.footprintMB(),
        weakState == nil ? 0 : 1, weakWindow == nil ? 0 : 1
      ))
      if environment["SNAPZY_VE_PERF_HOLD"] == "1", let state = weakState {
        print("LEAK-HOLD state=\(Unmanaged.passUnretained(state).toOpaque())")
        spin(60)
      }
    }
  }

  /// Closing while thumbnails and the waveform are still loading must stop that work.
  func test51_closeWhileLoading() throws {
    let url = try video("SNAPZY_VE_PERF_LONG")
    let data = session(url: url, duration: 3600, recipe: .plain)
    weak var weakState: VideoEditorState?
    try autoreleasepool {
      let controller = VideoEditorWindowController(url: url, sessionData: data)
      weakState = try XCTUnwrap(controller.editorState)
      controller.showWindow(nil)
      spin(0.6)
      controller.window?.close()
      spin(0.05)
    }
    let closed = CACurrentMediaTime()
    let cpu = SpikeMetrics.processCPUTime()
    while weakState != nil, CACurrentMediaTime() - closed < 30 {
      autoreleasepool { spin(0.05) }
    }
    let released = CACurrentMediaTime() - closed
    autoreleasepool { spin(max(0, 5 - released)) }
    emit(String(
      format: "close while loading: state released after %.2f s, CPU after close %.2f s",
      released, SpikeMetrics.processCPUTime() - cpu
    ))
  }

  private func spin(_ seconds: TimeInterval) {
    let end = Date().addingTimeInterval(seconds)
    while Date() < end {
      RunLoop.main.run(mode: .default, before: min(end, Date().addingTimeInterval(0.02)))
    }
  }

  func test52_longMedia() async throws {
    let url = try video("SNAPZY_VE_PERF_LONG")
    var peak = VideoEditorPerformanceOutput.footprintMB()
    let base = peak
    let sampler = Task { @MainActor in
      while !Task.isCancelled {
        peak = max(peak, VideoEditorPerformanceOutput.footprintMB())
        try? await Task.sleep(nanoseconds: 20_000_000)
      }
    }
    var started = CACurrentMediaTime()
    let waveform = await VideoEditorAudioWaveformCache.extractWaveform(for: url)
    emit(String(
      format: "waveform 60 min: %.2f s, buckets=%d, memory +%.0f MB",
      CACurrentMediaTime() - started, waveform.samples.count, peak - base
    ))
    try await sleep(1)
    peak = VideoEditorPerformanceOutput.footprintMB()
    let thumbnailBase = peak
    let state = VideoEditorState(url: url)
    await state.loadMetadata()
    started = CACurrentMediaTime()
    await state.extractFrames()
    emit(String(
      format: "thumbnails 60 min: %.2f s, frames=%d, memory +%.0f MB",
      CACurrentMediaTime() - started, state.frameThumbnails.count, peak - thumbnailBase
    ))
    sampler.cancel()
    state.cancelPendingPerformanceWork()
  }

  // MARK: - Export

  private func exportState(_ url: URL, recipe: Recipe, seconds: TimeInterval) async throws -> VideoEditorState {
    let duration = try await AVURLAsset(url: url).load(.duration).seconds
    var data = session(url: url, duration: duration, recipe: recipe)
    // Keep only the first `seconds` of the timeline.
    data.clips = recipe.clips == 1
      ? [TimelineClip(
        source: .primary,
        sourceDuration: duration,
        sourceStart: 0,
        sourceEnd: seconds,
        slotStart: 0,
        slotEnd: seconds
      )]
      : Array(data.clips.prefix(max(1, Int(seconds / 7.3))))
    let state = VideoEditorState(url: url, sessionData: data)
    await state.loadMetadata()
    return state
  }

  func test60_export() async throws {
    let url = try video("SNAPZY_VE_PERF_4K")
    let recipes: [(String, Recipe)] = [
      ("export zooms", Recipe(zooms: 3)),
      ("export background", Recipe(background: true)),
      ("export blur", Recipe(zooms: 3, motionBlur: true)),
      ("export heavy", Recipe(clips: 40, zooms: 40, captions: 400, texts: 20, cursor: true, background: true)),
    ]
    for (name, recipe) in recipes {
      let state = try await exportState(url, recipe: recipe, seconds: 8)
      let output = FileManager.default.temporaryDirectory.appendingPathComponent("ve-perf-\(UUID().uuidString).mov")
      defer { try? FileManager.default.removeItem(at: output) }
      let base = VideoEditorPerformanceOutput.footprintMB()
      var peak = base
      let sampler = Task { @MainActor in
        while !Task.isCancelled {
          peak = max(peak, VideoEditorPerformanceOutput.footprintMB())
          try? await Task.sleep(nanoseconds: 20_000_000)
        }
      }
      let cpu = SpikeMetrics.processCPUTime()
      let started = CACurrentMediaTime()
      try await VideoEditorExporter.exportTrimmed(state: state, to: output) { _ in }
      let wall = CACurrentMediaTime() - started
      sampler.cancel()
      let exported = AVURLAsset(url: output)
      let seconds = try await exported.load(.duration).seconds
      let fps = try await exported.loadTracks(withMediaType: .video).first?.load(.nominalFrameRate) ?? 0
      emit(String(
        format: "%@: %.1f s for %.1f s of video, %.1f frames/s, CPU %.1f s, memory +%.0f MB",
        name, wall, seconds, seconds * Double(fps) / wall, SpikeMetrics.processCPUTime() - cpu, peak - base
      ))
      state.cancelPendingPerformanceWork()
    }
  }

  // MARK: - Reference pictures

  /// Exports a short project that uses every kind of layer, and snapshots the preview at the
  /// same times, so a rendering change can be compared picture by picture.
  func test70_referencePictures() async throws {
    guard let folder = environment["SNAPZY_VE_PERF_PICTURES"] else { throw XCTSkip("Set SNAPZY_VE_PERF_PICTURES") }
    let directory = URL(fileURLWithPath: folder)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let url = try video("SNAPZY_VE_PERF_REFERENCE")
    let times: [TimeInterval] = [0.5, 1.2, 1.5, 2.6, 4.7, 5.5, 7.2, 7.4, 8.4, 9.5, 12]

    for motionBlur in [false, true] {
      let duration = try await AVURLAsset(url: url).load(.duration).seconds
      let recipe = Recipe(
        clips: 3, zooms: 3, captions: 6, texts: 2, cursor: true, background: true, motionBlur: motionBlur
      )
      var data = session(url: url, duration: duration, recipe: recipe)
      data.clips[1].leadingTransition = TimelineClipTransition(style: .crossfade, duration: 0.6)
      let last = data.clips[2]
      let end = min(duration, 18)
      data.clips[2] = TimelineClip(
        source: .primary, sourceDuration: duration, sourceStart: last.sourceStart, sourceEnd: end,
        slotStart: last.sourceStart, slotEnd: end,
        leadingTransition: TimelineClipTransition(style: .dipToBlack, duration: 0.6)
      )
      let tag = motionBlur ? "blur" : "sharp"

      let controller = VideoEditorWindowController(url: url, sessionData: data)
      controllers.append(controller)
      let window = try XCTUnwrap(controller.window)
      let state = try XCTUnwrap(controller.editorState)
      controller.showWindow(nil)
      window.level = .floating
      window.orderFrontRegardless()
      try await sleep(5)
      for time in times {
        try await seek(state, to: time)
        try await sleep(0.4)
        let image = try XCTUnwrap(OwnWindowSnapshot.image(of: window))
        try write(image, to: directory.appendingPathComponent(String(format: "preview-%@-%05.2f.png", tag, time)))
      }

      let output = directory.appendingPathComponent("export-\(tag).mov")
      try? FileManager.default.removeItem(at: output)
      try await VideoEditorExporter.exportTrimmed(state: state, to: output) { _ in }
      let generator = AVAssetImageGenerator(asset: AVURLAsset(url: output))
      generator.requestedTimeToleranceBefore = .zero
      generator.requestedTimeToleranceAfter = .zero
      for time in times {
        let (image, _) = try await generator.image(at: self.time(time))
        try write(image, to: directory.appendingPathComponent(String(format: "export-%@-%05.2f.png", tag, time)))
      }
      window.close()
      controllers.removeAll()
      try await sleep(0.5)
    }
  }

  private func write(_ image: CGImage, to url: URL) throws {
    let data = try XCTUnwrap(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))
    try data.write(to: url)
  }
}
