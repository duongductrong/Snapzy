//
//  QuickAccessThumbnailMainThreadStallBenchmarkTests.swift
//  SnapzyTests
//
//  Main-thread stall benchmark for Quick Access thumbnail generation (#832). Writes a
//  screenshot-sized PNG, awaits `ThumbnailGenerator.generate(from:)` from the main actor
//  (as QuickAccessManager does) and measures the longest gap between 1 ms main-queue
//  heartbeats. That gap is how long a selection drag started right after a capture would
//  have its pointer events held back.
//
//  Results go to `<tmp>/snapzy-area-selection-perf.log` (see `PerfLog`).
//

import AppKit
import ImageIO
@testable import Snapzy
import UniformTypeIdentifiers
import XCTest

final class QuickAccessThumbnailMainThreadStallBenchmarkTests: XCTestCase {
  private var tempDirectory: URL!

  override func setUpWithError() throws {
    try super.setUpWithError()
    tempDirectory = FileManager.default.temporaryDirectory
      .appendingPathComponent("thumbnail-stall-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: tempDirectory, withIntermediateDirectories: true)
  }

  override func tearDownWithError() throws {
    try? FileManager.default.removeItem(at: tempDirectory)
    try super.tearDownWithError()
  }

  func testMainThreadStall_retinaLaptopCapture() async throws {
    try await measureStall(label: "2940x1912", width: 2940, height: 1912)
  }

  func testMainThreadStall_5KCapture() async throws {
    try await measureStall(label: "5120x2880", width: 5120, height: 2880)
  }

  /// Exercise the default copy → preview order, including the pasteboard write (#536).
  @MainActor
  func testMainThreadStall_5KAutoCopyAndPreview() async throws {
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    try await measureStall(label: "5120x2880-auto-copy", width: 5120, height: 2880, autoCopyTo: board)
  }

  // MARK: - Harness

  private func measureStall(
    label: String, width: Int, height: Int, autoCopyTo board: NSPasteboard? = nil
  ) async throws {
    let url = tempDirectory.appendingPathComponent("\(label).png")
    try writeScreenshotLikePNG(to: url, width: width, height: height)
    let fileMB = Double((try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0) / 1_048_576

    var stalls: [Double] = []
    var walls: [Double] = []
    for _ in 0 ..< 5 {
      let heartbeat = MainThreadHeartbeat()
      heartbeat.start()
      let t0 = ProcessInfo.processInfo.systemUptime
      var tiff: Data?
      if let board {
        tiff = await ClipboardHelper.copyImageOffMain(from: url, to: board, content: .imageAndFile)
        XCTAssertNotNil(tiff)
      }
      let result = await ThumbnailGenerator.generate(from: url, previewTIFF: tiff)
      walls.append((ProcessInfo.processInfo.systemUptime - t0) * 1000)
      stalls.append(heartbeat.stop())

      let thumbnail = try XCTUnwrap(result.thumbnail, "thumbnail must be generated")
      XCTAssertLessThanOrEqual(max(thumbnail.size.width, thumbnail.size.height), 200.5)
      XCTAssertGreaterThan(thumbnail.size.width, 0)
    }

    PerfLog.emit(String(
      format: "[THUMB] %@ png=%.1fMB longestMainStall %@ | wall %@",
      label, fileMB, PerfLog.describe(stalls), PerfLog.describe(walls)
    ))
  }

  /// Gradient plus noisy bands: compresses like a busy screenshot rather than a flat fill.
  private func writeScreenshotLikePNG(to url: URL, width: Int, height: Int) throws {
    let bytesPerRow = width * 4
    var pixels = [UInt8](repeating: 0, count: bytesPerRow * height)
    var seed: UInt32 = 0x9E37_79B9
    for y in 0 ..< height {
      let noisy = (y / 24) % 3 == 0
      for x in 0 ..< width {
        let offset = y * bytesPerRow + x * 4
        var r = UInt8(truncatingIfNeeded: x * 255 / width)
        var g = UInt8(truncatingIfNeeded: y * 255 / height)
        var b: UInt8 = 180
        if noisy {
          seed = seed &* 1_664_525 &+ 1_013_904_223
          r ^= UInt8(truncatingIfNeeded: seed >> 24)
          g ^= UInt8(truncatingIfNeeded: seed >> 16)
          b ^= UInt8(truncatingIfNeeded: seed >> 8)
        }
        pixels[offset] = r
        pixels[offset + 1] = g
        pixels[offset + 2] = b
        pixels[offset + 3] = 255
      }
    }
    let provider = try XCTUnwrap(CGDataProvider(data: Data(pixels) as CFData))
    let image = try XCTUnwrap(CGImage(
      width: width,
      height: height,
      bitsPerComponent: 8,
      bitsPerPixel: 32,
      bytesPerRow: bytesPerRow,
      space: CGColorSpaceCreateDeviceRGB(),
      bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
      provider: provider,
      decode: nil,
      shouldInterpolate: false,
      intent: .defaultIntent
    ))
    let destination = try XCTUnwrap(
      CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)
    )
    CGImageDestinationAddImage(destination, image, nil)
    XCTAssertTrue(CGImageDestinationFinalize(destination))
  }
}

/// Records the longest gap between 1 ms timer fires on the main queue.
private final class MainThreadHeartbeat {
  private var timer: DispatchSourceTimer?
  private var last: TimeInterval = 0
  private var longest: TimeInterval = 0

  func start() {
    last = ProcessInfo.processInfo.systemUptime
    longest = 0
    let timer = DispatchSource.makeTimerSource(queue: .main)
    timer.schedule(deadline: .now(), repeating: .milliseconds(1), leeway: .microseconds(100))
    timer.setEventHandler { [weak self] in
      MainActor.assumeIsolated {
        guard let self else { return }
        let now = ProcessInfo.processInfo.systemUptime
        self.longest = max(self.longest, now - self.last)
        self.last = now
      }
    }
    timer.resume()
    self.timer = timer
  }

  /// Stops the heartbeat and returns the longest gap in milliseconds, counting the
  /// gap up to now so a stall at the very end is not missed.
  func stop() -> Double {
    timer?.cancel()
    timer = nil
    let now = ProcessInfo.processInfo.systemUptime
    return max(longest, now - last) * 1000
  }
}
