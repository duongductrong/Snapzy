//
//  AreaSelectionDragCadenceBenchmarkTests.swift
//  SnapzyTests
//
//  Paced drag benchmark for the manual-selection hot path (#833). Starts a real live
//  screenshot session, then drives a drag through the production event-tap entry point
//  (`testHandleLivePassthroughButton`) at a fixed pointer rate, spinning the main run loop
//  between events like a real event stream would. Reports, per second of drag:
//  - full-overlay render passes,
//  - main-thread CPU time (CLOCK_THREAD_CPUTIME_ID, so blocked waits are not counted),
//  - how late each pointer event was handled versus its schedule (main-thread backlog).
//  The release must still commit the last pointer sample exactly.
//
//  Local-only (presents real overlay windows). Results are appended to
//  `<tmp>/snapzy-area-selection-perf.log` because xcodebuild drops `print` output.
//

import AppKit
@testable import Snapzy
import XCTest

final class AreaSelectionDragCadenceBenchmarkTests: XCTestCase {
  private let dragSeconds: Double = 2
  private var originalMagnifierSetting: Any?
  private var originalAutoDetectSetting: Any?

  override func setUp() {
    super.setUp()
    let defaults = UserDefaults.standard
    originalMagnifierSetting = defaults.object(forKey: PreferencesKeys.screenshotShowMagnifierByDefault)
    originalAutoDetectSetting = defaults.object(forKey: PreferencesKeys.screenshotAutoDetectWindowUnderCursor)
    defaults.set(false, forKey: PreferencesKeys.screenshotAutoDetectWindowUnderCursor)
  }

  override func tearDown() {
    AreaSelectionController.shared.cancelSelection()
    restore(originalMagnifierSetting, forKey: PreferencesKeys.screenshotShowMagnifierByDefault)
    restore(originalAutoDetectSetting, forKey: PreferencesKeys.screenshotAutoDetectWindowUnderCursor)
    NSApp.activate(ignoringOtherApps: true)
    super.tearDown()
  }

  func testDragCadence_trackpad120Hz_magnifierOff() throws {
    try runDrag(label: "trackpad120Hz magnifier=off", eventHz: 120, magnifier: false)
  }

  func testDragCadence_trackpad120Hz_magnifierOn() throws {
    try runDrag(label: "trackpad120Hz magnifier=on", eventHz: 120, magnifier: true)
  }

  func testDragCadence_mouse500Hz_magnifierOn() throws {
    try runDrag(label: "mouse500Hz magnifier=on", eventHz: 500, magnifier: true)
  }

  // MARK: - Harness

  private func runDrag(label: String, eventHz: Double, magnifier: Bool) throws {
    try skipIfRunningInCI(
      "Presents real overlay windows via the shared AreaSelectionController, which is flaky on headless CI runners"
    )
    UserDefaults.standard.set(magnifier, forKey: PreferencesKeys.screenshotShowMagnifierByDefault)
    handActivationToFinder()

    let controller = AreaSelectionController.shared
    var results: [AreaSelectionResult?] = []
    controller.startSelection(mode: .screenshot, backdrops: [:]) { results.append($0) }
    let window = try presentedWindow()
    window.setLivePassthroughInputEnabled(true)
    spinRunLoop(seconds: 0.9)

    let frame = window.frame
    let start = CGPoint(x: frame.minX + frame.width * 0.15, y: frame.minY + frame.height * 0.15)
    let span = CGSize(width: frame.width * 0.6, height: frame.height * 0.6)
    controller.testHandleLivePassthroughButton(.leftMouseDown, at: start)
    controller.testHandleLivePassthroughButton(.leftMouseDragged, at: CGPoint(x: start.x + 40, y: start.y + 30))
    spinRunLoop(seconds: 0.2)

    let ticks = Int(dragSeconds * eventHz)
    var lateness: [Double] = []
    var lastPoint = start
    controller.testManualSelectionRenderPassCount = 0
    let cpuStart = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
    let t0 = ProcessInfo.processInfo.systemUptime

    for index in 0 ..< ticks {
      let scheduled = t0 + Double(index) / eventHz
      while ProcessInfo.processInfo.systemUptime < scheduled {
        RunLoop.current.run(mode: .default, before: Date(timeIntervalSinceNow: 0.0005))
      }
      lateness.append((ProcessInfo.processInfo.systemUptime - scheduled) * 1000)
      // A back-and-forth sweep, so every sample changes the rect.
      let phase = Double(index) / Double(ticks) * 4 * .pi
      lastPoint = CGPoint(
        x: start.x + span.width * CGFloat(0.5 + 0.5 * sin(phase)),
        y: start.y + span.height * CGFloat(0.5 + 0.5 * sin(phase * 0.5))
      )
      controller.testHandleLivePassthroughButton(.leftMouseDragged, at: lastPoint)
    }
    // Let any deferred render pass land before the clock stops.
    spinRunLoop(seconds: 0.05)

    let cpuMs = Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - cpuStart) / 1_000_000
    let wall = ProcessInfo.processInfo.systemUptime - t0
    let renders = controller.testManualSelectionRenderPassCount

    controller.testHandleLivePassthroughButton(.leftMouseUp, at: lastPoint)
    spinRunLoop(seconds: 0.1)

    let fps = NSScreen.screens.map(\.maximumFramesPerSecond)
    PerfLog.emit(String(
      format: "[DRAG] %@ events=%d renders=%d (%.0f/s) mainCPU=%.0fms (%.0fms/s) lateness %@ displaysHz=%@",
      label, ticks, renders, Double(renders) / wall, cpuMs, cpuMs / wall,
      PerfLog.describe(lateness), fps.map(String.init).joined(separator: ",")
    ))

    XCTAssertEqual(results.count, 1, "the release must complete the selection once")
    if let result = results.first ?? nil, case .rect(let rect) = result.target {
      XCTAssertEqual(rect.maxX, max(start.x, lastPoint.x), accuracy: 1.5)
      XCTAssertEqual(rect.maxY, max(start.y, lastPoint.y), accuracy: 1.5)
    } else {
      XCTFail("expected a committed rect")
    }
  }

  private func presentedWindow() throws -> AreaSelectionWindow {
    let mirror = Mirror(reflecting: AreaSelectionController.shared)
    guard let pool = mirror.children.first(where: { $0.label == "windowPool" })?.value
      as? [CGDirectDisplayID: AreaSelectionWindow],
      let window = pool.values.first(where: { $0.frame.width > 600 && $0.frame.height > 400 })
    else {
      AreaSelectionController.shared.cancelSelection()
      throw XCTSkip("no pooled AreaSelectionWindow large enough (headless host with no screens)")
    }
    return window
  }

  /// Production live sessions run with Snapzy inactive (menu-bar agent), so hand activation
  /// to Finder first. Best effort: the measured path does not depend on it.
  private func handActivationToFinder() {
    guard NSApp.isActive,
          let finder = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first
    else { return }
    let deadline = Date().addingTimeInterval(4)
    while NSApp.isActive, Date() < deadline {
      finder.activate()
      spinRunLoop(seconds: 0.25)
    }
  }

  private func spinRunLoop(seconds: TimeInterval) {
    let deadline = Date().addingTimeInterval(seconds)
    while Date() < deadline {
      RunLoop.current.run(until: Date().addingTimeInterval(0.01))
    }
  }

  private func restore(_ value: Any?, forKey key: String) {
    if let value {
      UserDefaults.standard.set(value, forKey: key)
    } else {
      UserDefaults.standard.removeObject(forKey: key)
    }
  }
}

/// Shared sink for the local performance benchmarks in this folder.
enum PerfLog {
  static let url = FileManager.default.temporaryDirectory
    .appendingPathComponent("snapzy-area-selection-perf.log")

  static func emit(_ line: String) {
    print(line)
    let data = Data((line + "\n").utf8)
    if let handle = try? FileHandle(forWritingTo: url) {
      handle.seekToEndOfFile()
      handle.write(data)
      try? handle.close()
    } else {
      try? data.write(to: url)
    }
  }

  static func describe(_ samples: [Double]) -> String {
    guard !samples.isEmpty else { return "n=0" }
    let sorted = samples.sorted()
    let median = sorted[sorted.count / 2]
    let p95 = sorted[Int(Double(sorted.count - 1) * 0.95)]
    return String(format: "p50=%.2fms p95=%.2fms max=%.2fms", median, p95, sorted.last ?? 0)
  }
}
