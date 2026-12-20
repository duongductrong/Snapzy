//
//  AnnotateInteractiveTextBenchmarkTests.swift
//  SnapzyTests
//
//  Performance & main-thread responsiveness benchmarks for Interactive OCR
//  background warm-up (Mức 2) and 120Hz canvas pointer hot-paths.
//

import AppKit
import Combine
import CoreGraphics
import XCTest
@testable import Snapzy

final class AnnotateInteractiveTextBenchmarkTests: XCTestCase {

  // MARK: - Helpers

  /// Renders a realistic high-DPI Retina screenshot filled with dense UI & code text.
  private func makeDenseRetinaTextScreenshot(
    pointSize: CGSize,
    scale: CGFloat = 2.0,
    lineCount: Int = 36
  ) -> NSImage {
    let pixelWidth = Int(pointSize.width * scale)
    let pixelHeight = Int(pointSize.height * scale)
    let rep = NSBitmapImageRep(
      bitmapDataPlanes: nil,
      pixelsWide: pixelWidth,
      pixelsHigh: pixelHeight,
      bitsPerSample: 8,
      samplesPerPixel: 4,
      hasAlpha: true,
      isPlanar: false,
      colorSpaceName: .deviceRGB,
      bytesPerRow: 0,
      bitsPerPixel: 0
    )!
    rep.size = pointSize

    NSGraphicsContext.saveGraphicsState()
    let context = NSGraphicsContext(bitmapImageRep: rep)!
    NSGraphicsContext.current = context
    NSColor.white.setFill()
    NSRect(origin: .zero, size: pointSize).fill()

    let font = NSFont.monospacedSystemFont(ofSize: 13, weight: .regular)
    let attrs: [NSAttributedString.Key: Any] = [
      .font: font,
      .foregroundColor: NSColor.black,
    ]
    let lineStep = max(20, (pointSize.height - 80) / CGFloat(max(lineCount, 1)))
    for i in 0..<lineCount {
      let y = pointSize.height - 48 - CGFloat(i) * lineStep
      guard y > 24 else { break }
      let line = String(
        format: "%02d  func processInteractiveText(line: Int, scale: CGFloat) -> String { return \"Snapzy OCR benchmark line %d\" }",
        i + 1, i + 1
      )
      (line as NSString).draw(at: NSPoint(x: 36, y: y), withAttributes: attrs)
    }
    NSGraphicsContext.restoreGraphicsState()

    let image = NSImage(size: pointSize)
    image.addRepresentation(rep)
    return image
  }

  /// Measures main-thread runloop scheduling stalls using a 120Hz (8.33 ms) timer on `.main`.
  private final class MainThreadHeartbeatMonitor {
    private let intervalNs: UInt64
    private var timer: DispatchSourceTimer?
    private var lastTickNs: UInt64 = 0
    private(set) var stallsMs: [Double] = []

    init(intervalMs: Double = 8.333) {
      self.intervalNs = UInt64(intervalMs * 1_000_000)
    }

    func start() {
      stallsMs.removeAll(keepingCapacity: true)
      lastTickNs = DispatchTime.now().uptimeNanoseconds
      let timer = DispatchSource.makeTimerSource(flags: .strict, queue: .main)
      timer.schedule(
        deadline: .now() + .nanoseconds(Int(intervalNs)),
        repeating: .nanoseconds(Int(intervalNs)),
        leeway: .microseconds(500)
      )
      timer.setEventHandler { [weak self] in
        guard let self else { return }
        let now = DispatchTime.now().uptimeNanoseconds
        let elapsedNs = now &- self.lastTickNs
        self.lastTickNs = now
        let overshootNs = elapsedNs > self.intervalNs ? (elapsedNs - self.intervalNs) : 0
        self.stallsMs.append(Double(overshootNs) / 1_000_000.0)
      }
      self.timer = timer
      timer.resume()
    }

    func stop() {
      timer?.cancel()
      timer = nil
    }

    var maxStallMs: Double { stallsMs.max() ?? 0 }

    func percentile(_ p: Double) -> Double {
      guard !stallsMs.isEmpty else { return 0 }
      let sorted = stallsMs.sorted()
      let index = min(sorted.count - 1, max(0, Int(Double(sorted.count - 1) * p)))
      return sorted[index]
    }
  }

  private func makeSyntheticLayout(lineCount: Int, charsPerLine: Int) -> AnnotateInteractiveTextLayout {
    let sampleWord = "SnapzyOCR "
    let text = String(repeating: sampleWord, count: max(1, charsPerLine / sampleWord.count))
    let chars = Array(text)
    let charWidth: CGFloat = 8
    let lineHeight: CGFloat = 16
    let lineSpacing: CGFloat = 22

    var lines: [AnnotateSelectableTextLine] = []
    lines.reserveCapacity(lineCount)
    for row in 0..<lineCount {
      let y = CGFloat(lineCount - row) * lineSpacing
      let rects = (0..<chars.count).map { col in
        CGRect(x: 20 + CGFloat(col) * charWidth, y: y, width: charWidth, height: lineHeight)
      }
      let bounds = CGRect(
        x: 20,
        y: y,
        width: CGFloat(chars.count) * charWidth,
        height: lineHeight
      )
      lines.append(AnnotateSelectableTextLine(text: text, bounds: bounds, characterRects: rects))
    }
    return AnnotateInteractiveTextLayout(lines: lines)
  }

  // MARK: - 1. Main-Thread Responsiveness During Real Vision Warm-Up

  /// Primes macOS's per-bundle Vision E5RT Neural Engine cache once (takes ~55 s only
  /// on the very first run on a fresh OS build/debug bundle, < 0.5 s once cached) so
  /// steady-state latency measurements reflect real user sessions.
  private func primeVisionEngineCacheIfNeeded() async {
    let tiny = makeDenseRetinaTextScreenshot(pointSize: CGSize(width: 240, height: 80), scale: 1.0, lineCount: 2)
    guard let cg = AnnotateExporter.bestCGImage(from: tiny) else { return }
    _ = try? await AnnotateInteractiveTextDetector.detect(
      in: cg,
      imagePointSize: tiny.size,
      preferredLanguageIdentifier: AppLanguageManager.shared.activeOCRLanguageIdentifier,
      qos: .userInitiated
    )
  }

  private func recordBenchmarkLine(_ line: String) {
    print(line)
    let attachment = XCTAttachment(string: line)
    attachment.lifetime = .keepAlways
    add(attachment)
    if let path = ProcessInfo.processInfo.environment["SNAPZY_BENCH_LOG"] {
      let entry = line + "\n"
      if FileManager.default.fileExists(atPath: path),
         let handle = FileHandle(forWritingAtPath: path) {
        handle.seekToEndOfFile()
        handle.write(Data(entry.utf8))
        try? handle.close()
      } else {
        try? entry.write(toFile: path, atomically: true, encoding: .utf8)
      }
    }
  }

  @MainActor
  func testMainThreadResponsivenessDuringBackgroundWarmUp() async {
    await primeVisionEngineCacheIfNeeded()

    let suiteName = "AnnotateInteractiveTextBenchmark.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suiteName)!
    defer { defaults.removePersistentDomain(forName: suiteName) }

    // Realistic 1440×900 @2x (2880×1800 px) dense text screenshot
    let denseImage = makeDenseRetinaTextScreenshot(pointSize: CGSize(width: 1440, height: 900), scale: 2.0, lineCount: 36)

    // Baseline: loadImage with Auto-Select Text OFF
    defaults.set(false, forKey: PreferencesKeys.annotateAutoSelectTextEnabled)
    let stateOff = AnnotateState(defaults: defaults, appliesDefaultCanvasPresetOnNewImages: false)
    let offStart = DispatchTime.now().uptimeNanoseconds
    stateOff.loadImage(denseImage, url: nil)
    let loadOffMs = Double(DispatchTime.now().uptimeNanoseconds - offStart) / 1_000_000.0

    // Measure: loadImage + real background .utility Vision warm-up with Auto-Select Text ON
    defaults.set(true, forKey: PreferencesKeys.annotateAutoSelectTextEnabled)
    let stateOn = AnnotateState(defaults: defaults, appliesDefaultCanvasPresetOnNewImages: false)
    // Use short debounce so benchmark measures actual Vision execution without idle sleep inflating wall time
    stateOn.interactiveTextWarmUpDebounceNanoseconds = 50_000_000

    let readyExpectation = expectation(description: "Background warm-up finished")
    var swiftUIPublishesDuringWarmUp = 0
    var cancellables = Set<AnyCancellable>()
    var loadFinished = false

    stateOn.objectWillChange
      .sink {
        if loadFinished {
          swiftUIPublishesDuringWarmUp += 1
        }
      }
      .store(in: &cancellables)

    stateOn.interactiveTextLayoutDidChangeSubject
      .sink {
        readyExpectation.fulfill()
      }
      .store(in: &cancellables)

    let monitor = MainThreadHeartbeatMonitor(intervalMs: 8.333)
    monitor.start()

    let onStart = DispatchTime.now().uptimeNanoseconds
    stateOn.loadImage(denseImage, url: nil)
    let loadOnMs = Double(DispatchTime.now().uptimeNanoseconds - onStart) / 1_000_000.0
    loadFinished = true

    await fulfillment(of: [readyExpectation], timeout: 15.0)
    let totalWarmUpMs = Double(DispatchTime.now().uptimeNanoseconds - onStart) / 1_000_000.0
    monitor.stop()

    let lineCount = stateOn.interactiveTextLayout?.lines.count ?? 0
    let charCount = stateOn.interactiveTextLayout?.lines.reduce(0) { $0 + $1.characterCount } ?? 0

    recordBenchmarkLine(String(
      format: "[BENCH][WarmUp 2880x1800] loadImage(OFF)=%.2fms | loadImage(ON)=%.2fms | warmUpWall=%.1fms | lines=%d chars=%d | mainTicks=%d p50Stall=%.2fms p95Stall=%.2fms maxStall=%.2fms | swiftUIPublishes=%d",
      loadOffMs, loadOnMs, totalWarmUpMs, lineCount, charCount,
      monitor.stallsMs.count, monitor.percentile(0.50), monitor.percentile(0.95), monitor.maxStallMs,
      swiftUIPublishesDuringWarmUp
    ))

    // Assertions:
    // 1. Warm-up actually detected dense text on the screenshot.
    XCTAssertGreaterThan(lineCount, 10, "Expected Vision warm-up to detect text lines")
    // 2. Completing background warm-up triggers ZERO @Published SwiftUI view tree invalidations.
    XCTAssertEqual(swiftUIPublishesDuringWarmUp, 0, "Background warm-up must not trigger SwiftUI re-renders")
    // 3. loadImage stays fast on MainActor (no synchronous Vision work).
    XCTAssertLessThan(loadOnMs, 30.0, "loadImage with warm-up scheduling took too long on MainActor")
    // 4. Main-thread 95th percentile heartbeat stall stays well below one 60Hz frame (16.67ms).
    XCTAssertLessThan(monitor.percentile(0.95), 16.67, "Main thread p95 stall exceeded one 60Hz frame during warm-up")
  }

  // MARK: - 2. Rapid Image Updates (Debounce + Cancellation Under Burst)

  @MainActor
  func testRapidImageSwapsCancelStaleWarmUpsWithoutMainThreadFreeze() async {
    await primeVisionEngineCacheIfNeeded()

    let suiteName = "AnnotateInteractiveTextBurst.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suiteName)!
    defer { defaults.removePersistentDomain(forName: suiteName) }

    let state = AnnotateState(defaults: defaults, appliesDefaultCanvasPresetOnNewImages: false)
    state.interactiveTextWarmUpDebounceNanoseconds = 80_000_000

    // Pre-create 15 distinct images simulating rapid inline selection resize/move
    let images = (0..<15).map { idx in
      makeDenseRetinaTextScreenshot(
        pointSize: CGSize(width: 800 + CGFloat(idx * 10), height: 500),
        scale: 2.0,
        lineCount: 16
      )
    }

    var completions = 0
    let finalReady = expectation(description: "Only final settled image completes warm-up")
    let cancellable = state.interactiveTextLayoutDidChangeSubject.sink {
      completions += 1
      finalReady.fulfill()
    }
    defer { cancellable.cancel() }

    let monitor = MainThreadHeartbeatMonitor(intervalMs: 8.333)
    monitor.start()

    var cancelledFlags: [InteractiveTextCancellationFlag] = []
    let burstStart = DispatchTime.now().uptimeNanoseconds
    for (idx, image) in images.enumerated() {
      if idx == 0 {
        state.loadImage(image, url: nil)
      } else {
        state.replaceSourceImagePreservingAnnotations(image)
      }
      if let flag = state.interactiveTextWarmUpCancelFlag, idx < images.count - 1 {
        cancelledFlags.append(flag)
      }
      try? await Task.sleep(nanoseconds: 12_000_000) // 12ms between resizes (< 80ms debounce)
    }
    let burstDurationMs = Double(DispatchTime.now().uptimeNanoseconds - burstStart) / 1_000_000.0

    await fulfillment(of: [finalReady], timeout: 15.0)
    monitor.stop()

    recordBenchmarkLine(String(
      format: "[BENCH][RapidBurst x15] burstDuration=%.1fms | warmUpCompletions=%d | cancelledFlags=%d/%d | p95Stall=%.2fms maxStall=%.2fms",
      burstDurationMs, completions,
      cancelledFlags.filter(\.isCancelled).count, cancelledFlags.count,
      monitor.percentile(0.95), monitor.maxStallMs
    ))

    XCTAssertEqual(completions, 1, "Debounce + cancellation must avoid redundant Vision runs during rapid resizes")
    XCTAssertTrue(cancelledFlags.allSatisfy(\.isCancelled), "Every superseded warm-up flag must be cancelled")
    XCTAssertLessThan(monitor.percentile(0.95), 16.67, "Main thread p95 stall exceeded one 60Hz frame during burst")
  }

  // MARK: - 3. 120Hz Canvas Pointer Hot-Path Micro-Benchmarks

  func testPointerHotPathLatencyAtScale() {
    let configs: [(label: String, lines: Int, charsPerLine: Int)] = [
      ("Typical (50L/2.5K)", 50, 50),
      ("Dense Code (200L/10K)", 200, 50),
      ("Scrolling (500L/25K)", 500, 50),
    ]
    let iterations = 1_000

    for config in configs {
      let layout = makeSyntheticLayout(lineCount: config.lines, charsPerLine: config.charsPerLine)
      let fullBounds = CGRect(x: 0, y: 0, width: 1000, height: CGFloat(config.lines + 2) * 22)
      let croppedBounds = CGRect(x: 40, y: 200, width: 320, height: 600)
      let probePoint = CGPoint(x: 180, y: CGFloat(config.lines / 2) * 22 + 8)
      let selection = AnnotateTextSelection(
        anchor: AnnotateTextCursorPosition(lineIndex: config.lines / 4, characterIndex: 5),
        focus: AnnotateTextCursorPosition(lineIndex: min(config.lines - 1, config.lines / 4 + 25), characterIndex: 35)
      )

      // 1. mouseMoved hover hit-test (uncropped visibleBounds)
      let t0 = DispatchTime.now().uptimeNanoseconds
      var hits = 0
      for _ in 0..<iterations {
        if layout.containsText(at: probePoint, visibleBounds: fullBounds, tolerance: 4) {
          hits += 1
        }
      }
      let hoverUncroppedUs = Double(DispatchTime.now().uptimeNanoseconds - t0) / 1_000.0 / Double(iterations)

      // 2. mouseMoved hover hit-test (cropped visibleBounds)
      let t1 = DispatchTime.now().uptimeNanoseconds
      for _ in 0..<iterations {
        _ = layout.containsText(at: probePoint, visibleBounds: croppedBounds, tolerance: 4)
      }
      let hoverCroppedUs = Double(DispatchTime.now().uptimeNanoseconds - t1) / 1_000.0 / Double(iterations)

      // 3. mouseDragged nearestPosition + highlightRects
      let t2 = DispatchTime.now().uptimeNanoseconds
      var rectCount = 0
      for _ in 0..<iterations {
        _ = layout.nearestPosition(to: probePoint, visibleBounds: fullBounds, maxDistance: nil)
        rectCount += layout.highlightRects(for: selection, visibleBounds: fullBounds).count
      }
      let dragUpdateUs = Double(DispatchTime.now().uptimeNanoseconds - t2) / 1_000.0 / Double(iterations)

      // 4. Cmd+C selectedText extraction
      let t3 = DispatchTime.now().uptimeNanoseconds
      var copiedLen = 0
      for _ in 0..<100 {
        copiedLen += layout.selectedText(for: selection, visibleBounds: fullBounds).count
      }
      let copyUs = Double(DispatchTime.now().uptimeNanoseconds - t3) / 1_000.0 / 100.0

      recordBenchmarkLine(String(
        format: "[BENCH][HotPath %@] hoverUncropped=%.2fµs | hoverCropped=%.2fµs | drag+rects=%.2fµs | copy=%.2fµs (hits=%d rects=%d chars=%d)",
        config.label, hoverUncroppedUs, hoverCroppedUs, dragUpdateUs, copyUs, hits, rectCount, copiedLen
      ))

      XCTAssertEqual(hits, iterations)
      // Must stay well under 1 ms (1000 µs) even at 25,000 characters so 120Hz (8333 µs) never drops frames.
      XCTAssertLessThan(hoverUncroppedUs, 500.0)
      XCTAssertLessThan(hoverCroppedUs, 500.0)
      XCTAssertLessThan(dragUpdateUs, 1_000.0)
    }
  }

  // MARK: - 4. Pixel Budget Guard (>16 MP Giant Scrolling Captures)

  @MainActor
  func testOversizedScrollingCaptureSkipsPassiveWarmUp() async {
    let suiteName = "AnnotateInteractiveTextPixelCap.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suiteName)!
    defer { defaults.removePersistentDomain(forName: suiteName) }

    // 4000 × 5000 = 20 MP (> 16 MP passive warm-up cap)
    let rep = NSBitmapImageRep(
      bitmapDataPlanes: nil,
      pixelsWide: 4000,
      pixelsHigh: 5000,
      bitsPerSample: 8,
      samplesPerPixel: 4,
      hasAlpha: true,
      isPlanar: false,
      colorSpaceName: .deviceRGB,
      bytesPerRow: 0,
      bitsPerPixel: 0
    )!
    rep.size = CGSize(width: 2000, height: 2500)
    let giantImage = NSImage(size: rep.size)
    giantImage.addRepresentation(rep)

    let state = AnnotateState(defaults: defaults, appliesDefaultCanvasPresetOnNewImages: false)
    state.interactiveTextWarmUpDebounceNanoseconds = 10_000_000
    state.loadImage(giantImage, url: nil)

    try? await Task.sleep(nanoseconds: 120_000_000)
    XCTAssertNil(state.interactiveTextLayout, "Giant >16MP images must skip automatic background warm-up")
    XCTAssertNil(state.interactiveTextWarmUpTask, "Warm-up task should finish and clean up cleanly after skipping")
  }
}
