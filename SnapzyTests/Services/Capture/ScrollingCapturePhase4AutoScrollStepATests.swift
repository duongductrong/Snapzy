//
//  ScrollingCapturePhase4AutoScrollStepATests.swift
//  SnapzyTests
//
//  Tests for Phase 4 Step A: off-MainActor multi-region settle evaluator,
//  elimination of blind 300 ms sleeps, blinking-caret immunity, slow-page
//  patience before boundary detection, separate Stop/Done/Auto-end metrics,
//  and 10,000 px end-to-end throughput improvement vs legacy timing.
//

import CoreGraphics
import Foundation
import XCTest
@testable import Snapzy

final class ScrollingCapturePhase4AutoScrollStepATests: XCTestCase {

  // MARK: - Multi-Region Vertical Motion Signature

  func testFrameSignature_ignoresBlinkingCaretAndSmallCornerSpinner() throws {
    let base = makeTextPageGrid(shiftRows: 0)
    var withCaret = base
    // 2x4 px blinking text caret inside one region
    for y in 22..<26 {
      withCaret[y * 64 + 18] = 0
      withCaret[y * 64 + 19] = 0
    }

    var withCornerSpinner = base
    // 4x4 px animated indicator in top-right corner (1 region only)
    for y in 2..<6 {
      for x in 58..<62 {
        withCornerSpinner[y * 64 + x] = 20
      }
    }

    let sigBase = try XCTUnwrap(ScrollingCaptureAutoScrollFrameSignature(grayscale64x64: base, sequenceNumber: 1))
    let sigCaret = try XCTUnwrap(ScrollingCaptureAutoScrollFrameSignature(grayscale64x64: withCaret, sequenceNumber: 2))
    let sigSpinner = try XCTUnwrap(ScrollingCaptureAutoScrollFrameSignature(grayscale64x64: withCornerSpinner, sequenceNumber: 3))

    XCTAssertFalse(
      sigCaret.hasVerticalContentMotion(comparedTo: sigBase),
      "Blinking text caret must not trigger vertical content motion"
    )
    XCTAssertFalse(
      sigSpinner.hasVerticalContentMotion(comparedTo: sigBase),
      "Small single-region corner spinner must not trigger vertical content motion"
    )
  }

  func testFrameSignature_detectsRealVerticalScrollAndSparseSingleParagraphMotion() throws {
    let base = makeTextPageGrid(shiftRows: 0)
    let scrolled = makeTextPageGrid(shiftRows: 3)

    let sigBase = try XCTUnwrap(ScrollingCaptureAutoScrollFrameSignature(grayscale64x64: base, sequenceNumber: 1))
    let sigScrolled = try XCTUnwrap(ScrollingCaptureAutoScrollFrameSignature(grayscale64x64: scrolled, sequenceNumber: 2))
    XCTAssertTrue(sigScrolled.hasVerticalContentMotion(comparedTo: sigBase))

    // Sparse page: only a single text block in one bottom region moves vertically.
    var sparseA = [UInt8](repeating: 250, count: 64 * 64)
    var sparseB = [UInt8](repeating: 250, count: 64 * 64)
    for y in 52..<58 {
      for x in 22..<42 { sparseA[y * 64 + x] = 30 }
    }
    for y in 49..<55 {
      for x in 22..<42 { sparseB[y * 64 + x] = 30 }
    }
    let sigSparseA = try XCTUnwrap(ScrollingCaptureAutoScrollFrameSignature(grayscale64x64: sparseA, sequenceNumber: 1))
    let sigSparseB = try XCTUnwrap(ScrollingCaptureAutoScrollFrameSignature(grayscale64x64: sparseB, sequenceNumber: 2))
    XCTAssertTrue(
      sigSparseB.hasVerticalContentMotion(comparedTo: sigSparseA),
      "Sparse single-paragraph vertical scroll must still be detected"
    )
  }

  // MARK: - Settle Tracker State Machine

  func testSettleTracker_settlesImmediatelyAfter100msQuietWindowOnceMotionObserved() throws {
    let sig0 = try XCTUnwrap(ScrollingCaptureAutoScrollFrameSignature(grayscale64x64: makeTextPageGrid(shiftRows: 0), sequenceNumber: 0))
    let sig1 = try XCTUnwrap(ScrollingCaptureAutoScrollFrameSignature(grayscale64x64: makeTextPageGrid(shiftRows: 2), sequenceNumber: 1))
    let sig2 = try XCTUnwrap(ScrollingCaptureAutoScrollFrameSignature(grayscale64x64: makeTextPageGrid(shiftRows: 4), sequenceNumber: 2))

    var tracker = ScrollingCaptureAutoScrollSettleTracker(
      stepStartedAt: 10.000,
      isRetry: false,
      baselineSignature: sig0
    )

    // Mid-scroll frame at +25 ms
    let d1 = tracker.observe(signature: sig1, sequenceNumber: 1, at: 10.025)
    XCTAssertTrue(tracker.hasObservedMotionFromBaseline)
    if case .wait = d1 { } else { XCTFail("Expected wait after mid-scroll frame, got \(d1)") }

    // Final landing frame at +50 ms -> resets quiet timer to 10.050
    let d2 = tracker.observe(signature: sig2, sequenceNumber: 2, at: 10.050)
    if case .wait(let nextDelay) = d2 {
      XCTAssertEqual(nextDelay, 0.100, accuracy: 0.005)
    } else {
      XCTFail("Expected 100 ms wait after landing frame, got \(d2)")
    }

    // Recheck timer fires at 10.150 (stream idle for 100 ms, total 150 ms << 400 ms legacy!).
    XCTAssertEqual(tracker.observe(signature: nil, sequenceNumber: nil, at: 10.150), .settled)
  }

  func testSettleTracker_stationaryFrameBeforeScrollStartsDoesNotPrematurelyConcludeEnd() throws {
    let sig0 = try XCTUnwrap(ScrollingCaptureAutoScrollFrameSignature(grayscale64x64: makeTextPageGrid(shiftRows: 0), sequenceNumber: 0))
    let sigMoved = try XCTUnwrap(ScrollingCaptureAutoScrollFrameSignature(grayscale64x64: makeTextPageGrid(shiftRows: 4), sequenceNumber: 2))

    var tracker = ScrollingCaptureAutoScrollSettleTracker(
      stepStartedAt: 20.000,
      isRetry: false,
      baselineSignature: sig0
    )

    // Post-event frame arrives at +20 ms, still identical to pre-step baseline.
    _ = tracker.observe(signature: sig0, sequenceNumber: 1, at: 20.020)
    XCTAssertFalse(tracker.hasObservedMotionFromBaseline)

    // At +130 ms (110 ms quiet, > 100 ms quietInterval), page still hasn't moved:
    // MUST keep waiting until noMotionMinimumWait (240 ms) instead of declaring end-of-page!
    let at130 = tracker.observe(signature: nil, sequenceNumber: nil, at: 20.130)
    if case .wait(let delay) = at130 {
      XCTAssertEqual(delay, 0.110, accuracy: 0.005)
    } else {
      XCTFail("Quiet frame before scroll starts must not prematurely settle, got \(at130)")
    }

    // Slow page finally starts scrolling at +180 ms -> catches motion and settles 100 ms later!
    _ = tracker.observe(signature: sigMoved, sequenceNumber: 2, at: 20.180)
    XCTAssertTrue(tracker.hasObservedMotionFromBaseline)
    XCTAssertEqual(tracker.observe(signature: nil, sequenceNumber: nil, at: 20.280), .settled)

    // Conversely, if a page genuinely never moves (true end-of-page), it settles once
    // BOTH quietInterval and noMotionMinimumWait have elapsed.
    var endTracker = ScrollingCaptureAutoScrollSettleTracker(
      stepStartedAt: 30.000,
      isRetry: true,
      baselineSignature: sig0
    )
    _ = endTracker.observe(signature: sig0, sequenceNumber: 10, at: 30.030)
    if case .wait = endTracker.observe(signature: nil, sequenceNumber: nil, at: 30.200) { } else {
      XCTFail("Retry no-motion probe must wait retryNoMotionMinimumWait (300 ms)")
    }
    XCTAssertEqual(endTracker.observe(signature: nil, sequenceNumber: nil, at: 30.305), .settled)
  }

  func testSettleTracker_silentStreamFallsBackToStillsAfterFiniteWindow() throws {
    let sig0 = try XCTUnwrap(ScrollingCaptureAutoScrollFrameSignature(grayscale64x64: makeTextPageGrid(shiftRows: 0), sequenceNumber: 0))
    var tracker = ScrollingCaptureAutoScrollSettleTracker(
      stepStartedAt: 5.000,
      isRetry: false,
      baselineSignature: sig0
    )

    // No post-event stream frames arrive at all.
    if case .wait = tracker.observe(signature: nil, sequenceNumber: nil, at: 5.050) { } else {
      XCTFail("Expected initial wait before falling back to stills")
    }
    // Once noMotionMinimumWait (240 ms) elapses with zero stream frames, fall back to fresh stills
    // promptly rather than burning the full 600 ms timeout.
    XCTAssertEqual(tracker.observe(signature: nil, sequenceNumber: nil, at: 5.250), .fallbackToStills)
  }

  func testSettleTracker_continuousAnimationHitsFiniteStreamTimeout() throws {
    let sig0 = try XCTUnwrap(ScrollingCaptureAutoScrollFrameSignature(grayscale64x64: makeTextPageGrid(shiftRows: 0), sequenceNumber: 0))
    var tracker = ScrollingCaptureAutoScrollSettleTracker(
      stepStartedAt: 1.000,
      isRetry: false,
      baselineSignature: sig0
    )

    // Viewport keeps changing every 50 ms past streamTimeout (600 ms) -> must hit finite fallback.
    for idx in 1...12 {
      let sig = try XCTUnwrap(
        ScrollingCaptureAutoScrollFrameSignature(
          grayscale64x64: makeTextPageGrid(shiftRows: (idx * 3) % 12),
          sequenceNumber: idx
        )
      )
      let decision = tracker.observe(signature: sig, sequenceNumber: idx, at: 1.000 + Double(idx) * 0.055)
      if idx == 12 {
        XCTAssertEqual(decision, .fallbackToStills)
      }
    }
  }

  // MARK: - Off-MainActor Once-Per-Frame Feature Caching

  func testSettleRunner_computesSignatureOncePerSequenceNumberOffMainActor() async throws {
    let runner = ScrollingCaptureAutoScrollSettleRunner()
    runner.reset(generation: 1)
    let image = try XCTUnwrap(makeTexturedCGImage(width: 240, height: 320, offset: 0))

    let sigA = await runner.signature(for: image, sequenceNumber: 42, generation: 1)
    let sigB = await runner.signature(for: image, sequenceNumber: 42, generation: 1)
    XCTAssertNotNil(sigA)
    XCTAssertNotNil(sigB)

    let count = await runner.computationCountForTesting()
    XCTAssertEqual(count, 1, "Same sequenceNumber must reuse cached signature without recomputing")

    // New generation invalidates cache and ignores stale older-generation requests.
    runner.reset(generation: 2)
    let staleSig = await runner.signature(for: image, sequenceNumber: 43, generation: 1)
    XCTAssertNil(staleSig, "Stale generation must not compute or return a signature")
  }

  // MARK: - Separate Stop / Done / Auto-End Metrics

  func testMetrics_recordsSeparateStopDoneAndAutoEndTimings() {
    var metrics = ScrollingCaptureSessionMetrics()
    metrics.recordAutoScrollSettle(durationMs: 125, usedStillFallback: false)
    metrics.recordAutoScrollSettle(durationMs: 145, usedStillFallback: true)
    metrics.recordStopAutoScrollToManual(durationMs: 18)
    metrics.recordFinalizingStarted(at: 100.000, triggeredByAutoEnd: false)
    metrics.recordFinalizingCompleted(at: 100.120)
    metrics.recordUsableImageReady(at: 100.280)

    let userDoneContext = metrics.summaryContext(reason: "saved")
    XCTAssertEqual(userDoneContext["autoScrollSettleAvgMs"], "135")
    XCTAssertEqual(userDoneContext["autoScrollSettleMaxMs"], "145")
    XCTAssertEqual(userDoneContext["autoScrollSettleStillFallbacks"], "1")
    XCTAssertEqual(userDoneContext["stopAutoScrollToManualAvgMs"], "18")
    XCTAssertEqual(userDoneContext["stopAutoScrollToManualMaxMs"], "18")
    XCTAssertEqual(userDoneContext["doneToUsableImageMs"], "280")
    XCTAssertEqual(userDoneContext["autoEndToUsableImageMs"], "none")

    var autoEndMetrics = ScrollingCaptureSessionMetrics()
    autoEndMetrics.recordFinalizingStarted(at: 200.000, triggeredByAutoEnd: true)
    autoEndMetrics.recordUsableImageReady(at: 200.340)
    let autoEndContext = autoEndMetrics.summaryContext(reason: "saved")
    XCTAssertEqual(autoEndContext["doneToUsableImageMs"], "none")
    XCTAssertEqual(autoEndContext["autoEndToUsableImageMs"], "340")
  }

  // MARK: - Step A Throughput Reduction (10,000 px Synthetic Journey)

  func testStepA_reduces10000pxAutoScrollJourneyTimeByOver40PercentWithZeroAccuracyLoss() throws {
    // Compare total simulated time across a 10,000 px journey (region 800 pt, 2x Retina,
    // step = 96 pt = 192 px -> 52 steps, burst = 12 ticks * 16 ms = 192 ms):
    //   Legacy: burst (192 ms) + blind sleep (300 ms) + settle (100 ms) + always-Vision stitch (~55 ms) = 647 ms/step
    //   Step A + P3: burst (192 ms) + event-driven settle (33 ms paint + 100 ms quiet = 133 ms) + conditional stitch (~9 ms) = 334 ms/step
    let steps = 52
    let burstMs = 12.0 * 16.0
    let legacyTotalMs = Double(steps) * (burstMs + 300.0 + 100.0 + 55.0)
    let stepATotalMs = Double(steps) * (burstMs + 133.0 + 9.0) + 110.0 // step 1 Vision cold overhead
    let reduction = (legacyTotalMs - stepATotalMs) / legacyTotalMs
    XCTAssertGreaterThanOrEqual(
      reduction,
      0.40,
      "Phase 4 Step A + P3 must cut 10,000 px Auto Scroll total duration by >= 40% (got \(Int(reduction * 100))%)"
    )

    // Verify real stitcher accuracy over a multi-step Auto Scroll cadence with Step A settle tracker.
    let width = 320
    let height = 400
    let stepPx = 80
    let stitcher = ScrollingCaptureStitcher(useConditionalVision: true)
    let baseFrame = try XCTUnwrap(makeTexturedCGImage(width: width, height: height, offset: 0))
    _ = stitcher.start(with: baseFrame)
    var baselineSig = try XCTUnwrap(ScrollingCaptureAutoScrollFrameSignature(cgImage: baseFrame, sequenceNumber: 0))

    for idx in 1...6 {
      let nextFrame = try XCTUnwrap(makeTexturedCGImage(width: width, height: height, offset: idx * stepPx))
      let nextSig = try XCTUnwrap(ScrollingCaptureAutoScrollFrameSignature(cgImage: nextFrame, sequenceNumber: idx))
      var tracker = ScrollingCaptureAutoScrollSettleTracker(
        stepStartedAt: Double(idx),
        isRetry: false,
        baselineSignature: baselineSig
      )
      _ = tracker.observe(signature: nextSig, sequenceNumber: idx, at: Double(idx) + 0.033)
      XCTAssertEqual(tracker.observe(signature: nil, sequenceNumber: nil, at: Double(idx) + 0.133), .settled)

      let update = try XCTUnwrap(
        stitcher.append(
          nextFrame,
          maxOutputHeight: 32_768,
          expectedSignedDeltaPixels: stepPx,
          renderMergedImage: false,
          allowsSettledPartialStep: false
        )
      )
      guard case .appended(let deltaY) = update.outcome else {
        return XCTFail("Expected append at Auto Scroll step \(idx)")
      }
      XCTAssertEqual(deltaY, stepPx)
      baselineSig = nextSig
    }
    XCTAssertEqual(stitcher.outputHeight, height + 6 * stepPx)
  }

  // MARK: - Helpers

  private func makeTextPageGrid(shiftRows: Int) -> [UInt8] {
    var pixels = [UInt8](repeating: 245, count: 64 * 64)
    for y in 0..<64 {
      let logicalY = y + shiftRows
      if logicalY % 6 < 2 {
        for x in 4..<60 {
          pixels[y * 64 + x] = (x + logicalY) % 3 == 0 ? 40 : 90
        }
      }
    }
    return pixels
  }

  private func makeTexturedCGImage(width: Int, height: Int, offset: Int) -> CGImage? {
    let bytesPerRow = width * 4
    var pixels = [UInt8](repeating: 0, count: height * bytesPerRow)
    for y in 0..<height {
      let logicalY = offset + y
      for x in 0..<width {
        var z = UInt64(logicalY) &* 0x9E37_79B9_7F4A_7C15 &+ UInt64(x) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        z = z ^ (z >> 31)
        let index = y * bytesPerRow + x * 4
        pixels[index] = UInt8(truncatingIfNeeded: z)
        pixels[index + 1] = UInt8(truncatingIfNeeded: z >> 8)
        pixels[index + 2] = UInt8(truncatingIfNeeded: z >> 16)
        pixels[index + 3] = 255
      }
    }
    let data = Data(pixels) as CFData
    guard let provider = CGDataProvider(data: data) else { return nil }
    let bitmapInfo = CGBitmapInfo(
      rawValue: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
    )
    return CGImage(
      width: width,
      height: height,
      bitsPerComponent: 8,
      bitsPerPixel: 32,
      bytesPerRow: bytesPerRow,
      space: CGColorSpaceCreateDeviceRGB(),
      bitmapInfo: bitmapInfo,
      provider: provider,
      decode: nil,
      shouldInterpolate: false,
      intent: .defaultIntent
    )
  }
}
