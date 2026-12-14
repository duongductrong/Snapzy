//
//  AllInOneDragPerfHarness.swift
//  Snapzy
//
//  DEBUG-only, opt-in autopilot that frames an All-in-One area and drives scripted move and
//  resize drags through the real overlay delegate path at a fixed event rate, so before/after
//  measurements of issue #900 are repeatable without touching the mouse.
//
//  Enable with `SNAPZY_ALLINONE_PERF=1`. Optional:
//    SNAPZY_ALLINONE_PERF_OUT=/path/report.json   (also writes report.json.txt and report.json.phase)
//    SNAPZY_ALLINONE_PERF_SECONDS=<n>              seconds per drag phase (default 8)
//    SNAPZY_ALLINONE_PERF_EVENT_HZ=<n>             synthetic drag events per second (default 120)
//  The app exits when the script completes. Driven by `scripts/run-all-in-one-drag-perf-probe.sh`.
//

#if DEBUG
import AppKit
import Combine
import QuartzCore

@MainActor
final class AllInOneDragPerfHarness: NSObject {
  static var isRequested: Bool {
    ProcessInfo.processInfo.environment["SNAPZY_ALLINONE_PERF"] == "1"
  }

  private static var current: AllInOneDragPerfHarness?

  static func startIfRequested() {
    guard isRequested, current == nil else { return }
    let harness = AllInOneDragPerfHarness()
    current = harness
    harness.run()
  }

  private struct Phase: Codable {
    var name: String
    var seconds: Double
    var eventsSent: Int
    var hudStatePublishes: Int
    var counters: [String: Int]
    var processCpuPercent: Double
    var mainThreadBusyPercent: Double
    var frames: Int
    var expectedFrameMs: Double
    var avgFps: Double
    var p95FrameMs: Double
    var hitches: Int
  }

  private enum Gesture {
    case idle
    case move
    case resize
  }

  private let controller = AllInOneCaptureController.shared
  private let env = ProcessInfo.processInfo.environment
  private var phases: [Phase] = []
  private var link: AnyObject?
  private var lastTimestamp: CFTimeInterval?
  private var intervals: [Double] = []
  private var expectedIntervals: [Double] = []
  private var publishCount = 0
  private var publishObservation: AnyCancellable?
  private var eventCount = 0
  private var activeDrag: (Gesture, CGRect, RecordingRegionOverlayWindow, CFTimeInterval)?
  private let mainThread = pthread_mach_thread_np(pthread_self())

  private var outputPath: String? { env["SNAPZY_ALLINONE_PERF_OUT"] }
  private var phaseSeconds: Double { Double(env["SNAPZY_ALLINONE_PERF_SECONDS"] ?? "") ?? 8 }
  private var eventHz: Double { max(10, Double(env["SNAPZY_ALLINONE_PERF_EVENT_HZ"] ?? "") ?? 120) }

  private func run() {
    Task { @MainActor in
      try? await Task.sleep(for: .seconds(3))
      guard let screen = NSScreen.main else { return finish() }
      // Matches the 735 × 420 pt selection from issue #900, centered on the main display.
      let size = CGSize(width: 735, height: 420)
      let start = CGRect(
        x: (screen.frame.midX - size.width / 2).rounded(),
        y: (screen.frame.midY - size.height / 2).rounded(),
        width: size.width,
        height: size.height
      )
      controller.perfHarnessEnterFraming(rect: start)
      guard let state = controller.perfHarnessSessionState else { return finish() }
      publishObservation = state.objectWillChange.sink { [weak self] _ in self?.publishCount += 1 }
      startLink(screen: screen)
      try? await Task.sleep(for: .seconds(1.5))

      await measure("idle", gesture: .idle, start: start, seconds: 3)
      await measure("move", gesture: .move, start: start, seconds: phaseSeconds)
      try? await Task.sleep(for: .seconds(1))
      await measure("resize", gesture: .resize, start: start, seconds: phaseSeconds)
      finish()
    }
  }

  private func measure(_ name: String, gesture: Gesture, start: CGRect, seconds: Double) async {
    writePhaseMarker("\(name)-start")
    AllInOnePerfProbe.reset()
    AllInOnePerfProbe.isEnabled = true
    intervals.removeAll(keepingCapacity: true)
    expectedIntervals.removeAll(keepingCapacity: true)
    lastTimestamp = nil
    publishCount = 0
    let cpuStart = Self.processCPUTime()
    let mainStart = threadCPUTime(mainThread)
    let wallStart = CACurrentMediaTime()

    eventCount = 0
    if gesture != .idle, let overlay = controller.perfHarnessPrimaryOverlay {
      activeDrag = (gesture, start, overlay, wallStart)
      let timer = Timer(
        timeInterval: 1 / eventHz,
        target: self,
        selector: #selector(sendNextEvent),
        userInfo: nil,
        repeats: true
      )
      RunLoop.main.add(timer, forMode: .common)
      try? await Task.sleep(for: .seconds(seconds))
      timer.invalidate()
      activeDrag = nil
      if gesture == .move {
        controller.overlayDidFinishMoving(overlay)
      } else {
        controller.overlayDidFinishResizing(overlay)
      }
    } else {
      try? await Task.sleep(for: .seconds(seconds))
    }

    let wall = CACurrentMediaTime() - wallStart
    let cpu = Self.processCPUTime() - cpuStart
    let mainBusy = threadCPUTime(mainThread) - mainStart
    AllInOnePerfProbe.isEnabled = false
    phases.append(summarize(
      name: name,
      seconds: wall,
      events: eventCount,
      cpu: cpu,
      mainBusy: mainBusy
    ))
    writePhaseMarker("\(name)-end")
  }

  @objc private func sendNextEvent() {
    guard let (gesture, start, overlay, wallStart) = activeDrag else { return }
    eventCount += 1
    let t = CACurrentMediaTime() - wallStart
    // One revolution every 2 s: a brisk, continuous hand-drag.
    let angle = t * .pi
    switch gesture {
    case .idle:
      return
    case .move:
      let rect = start.offsetBy(dx: (cos(angle) * 160).rounded(), dy: (sin(angle) * 110).rounded())
      controller.overlay(overlay, didMoveRegionTo: rect)
    case .resize:
      var rect = start
      rect.size.width = (start.width + sin(angle) * 150).rounded()
      rect.size.height = (start.height + sin(angle * 0.7) * 80).rounded()
      controller.overlay(overlay, didResizeRegionTo: rect)
    }
  }

  private func summarize(name: String, seconds: Double, events: Int, cpu: Double, mainBusy: Double) -> Phase {
    let expected = expectedIntervals.sorted().dropFirst(expectedIntervals.count / 2).first ?? (1.0 / 60.0)
    let sorted = intervals.sorted()
    let total = intervals.reduce(0, +)
    let p95 = sorted.isEmpty ? 0 : sorted[min(sorted.count - 1, Int(Double(sorted.count) * 0.95))]
    return Phase(
      name: name,
      seconds: seconds,
      eventsSent: events,
      hudStatePublishes: publishCount,
      counters: AllInOnePerfProbe.counts,
      processCpuPercent: seconds > 0 ? cpu / seconds * 100 : 0,
      mainThreadBusyPercent: seconds > 0 ? mainBusy / seconds * 100 : 0,
      frames: intervals.count,
      expectedFrameMs: expected * 1000,
      avgFps: total > 0 ? Double(intervals.count) / total : 0,
      p95FrameMs: p95 * 1000,
      // A hitch is any frame interval that ran past 1.5× the display's refresh interval.
      hitches: intervals.filter { $0 > expected * 1.5 }.count
    )
  }

  // MARK: - Frame Pacing

  private func startLink(screen: NSScreen) {
    guard #available(macOS 14.0, *) else { return }
    let link = screen.displayLink(target: self, selector: #selector(tick(_:)))
    link.add(to: .main, forMode: .common)
    self.link = link
  }

  @available(macOS 14.0, *)
  @objc private func tick(_ link: CADisplayLink) {
    if let lastTimestamp {
      intervals.append(link.timestamp - lastTimestamp)
      expectedIntervals.append(link.targetTimestamp - link.timestamp)
    }
    lastTimestamp = link.timestamp
  }

  // MARK: - CPU Time

  private static func processCPUTime() -> Double {
    var usage = rusage()
    getrusage(RUSAGE_SELF, &usage)
    func seconds(_ tv: timeval) -> Double { Double(tv.tv_sec) + Double(tv.tv_usec) / 1_000_000 }
    return seconds(usage.ru_utime) + seconds(usage.ru_stime)
  }

  private func threadCPUTime(_ thread: mach_port_t) -> Double {
    var info = thread_basic_info()
    var count = mach_msg_type_number_t(MemoryLayout<thread_basic_info>.size / MemoryLayout<integer_t>.size)
    let result = withUnsafeMutablePointer(to: &info) {
      $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
        thread_info(thread, thread_flavor_t(THREAD_BASIC_INFO), $0, &count)
      }
    }
    guard result == KERN_SUCCESS else { return 0 }
    func seconds(_ tv: time_value_t) -> Double { Double(tv.seconds) + Double(tv.microseconds) / 1_000_000 }
    return seconds(info.user_time) + seconds(info.system_time)
  }

  // MARK: - Report

  private func writePhaseMarker(_ marker: String) {
    guard let outputPath else { return }
    try? marker.write(toFile: outputPath + ".phase", atomically: true, encoding: .utf8)
  }

  private func finish() {
    if #available(macOS 14.0, *) { (link as? CADisplayLink)?.invalidate() }
    link = nil
    publishObservation = nil
    controller.cancel()

    var lines = [
      "phase    secs  events  hudPublishes  procCPU%  mainBusy%  frames  avgFps  p95ms  hitches",
    ]
    for p in phases {
      lines.append(
        p.name.padding(toLength: 7, withPad: " ", startingAt: 0)
          + String(
            format: "%6.1f  %6d  %12d  %8.1f  %9.1f  %6d  %6.1f  %5.1f  %7d",
            p.seconds, p.eventsSent, p.hudStatePublishes, p.processCpuPercent,
            p.mainThreadBusyPercent, p.frames, p.avgFps, p.p95FrameMs, p.hitches
          )
      )
      let counters = p.counters.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }
      lines.append("         counters: " + (counters.isEmpty ? "-" : counters.joined(separator: " ")))
    }
    let table = lines.joined(separator: "\n")
    print("[AllInOnePerf]\n" + table)

    if let outputPath {
      let encoder = JSONEncoder()
      encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
      if let data = try? encoder.encode(phases) {
        try? data.write(to: URL(fileURLWithPath: outputPath))
      }
      try? table.write(toFile: outputPath + ".txt", atomically: true, encoding: .utf8)
      writePhaseMarker("done")
    }
    exit(0)
  }
}
#endif
