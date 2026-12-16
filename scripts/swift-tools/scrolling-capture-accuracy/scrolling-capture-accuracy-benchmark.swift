//
//  scrolling-capture-accuracy-benchmark.swift
//  Snapzy
//
//  Run from repository root:
//  ./scripts/run-scrolling-capture-accuracy-benchmark.sh
//

import Darwin
import Foundation

@main
private enum ScrollingCaptureAccuracyBenchmark {
  static func main() {
    let arguments = Set(CommandLine.arguments.dropFirst())
    guard arguments.isSubset(of: ["--strict", "--timing"]) else {
      print("Usage: run-scrolling-capture-accuracy-benchmark.sh [--strict] [--timing]")
      exit(64)
    }
    let strict = arguments.contains("--strict")
    let timing = arguments.contains("--timing")
    var passed = true
    if strict || !timing {
      let detectorsPassed = checkAccuracyDetectors()
      print("Same-height skip and duplicate detection: \(detectorsPassed ? "pass" : "fail")")
      let results = corpus().map { test in autoreleasepool { run(test) } }
      printReport(results)
      let replayPassed = ScrollAccuracyReplay.run()
      passed = detectorsPassed && results.allSatisfy(\.passed) && replayPassed
    }
    if timing, !ScrollAccuracyTiming.run() { exit(1) }
    if strict && !passed { exit(1) }
  }

  private static func corpus() -> [ScrollAccuracyBenchmarkCase] {
    [
      ScrollAccuracyBenchmarkCase(
        name: "clean-regular-delta",
        width: 280,
        viewportHeight: 360,
        contentHeight: 960,
        headerHeight: 0,
        footerHeight: 0,
        offsets: [0, 72, 144, 216, 288, 360, 432, 504],
        minimumOverallAccuracy: 0.999
      ),
      ScrollAccuracyBenchmarkCase(
        name: "clean-variable-delta",
        width: 320,
        viewportHeight: 420,
        contentHeight: 1_160,
        headerHeight: 0,
        footerHeight: 0,
        offsets: [0, 48, 112, 184, 260, 340, 420, 512],
        minimumOverallAccuracy: 0.90,
        allowIgnoredFrames: true
      ),
      ScrollAccuracyBenchmarkCase(
        name: "sticky-header-footer",
        width: 340,
        viewportHeight: 430,
        contentHeight: 1_080,
        headerHeight: 48,
        footerHeight: 36,
        offsets: [0, 64, 128, 192, 256, 320, 384, 448],
        minimumOverallAccuracy: 0.995
      ),
      ScrollAccuracyBenchmarkCase(
        name: "small-steady-delta",
        width: 260,
        viewportHeight: 340,
        contentHeight: 800,
        headerHeight: 0,
        footerHeight: 0,
        offsets: [0, 24, 48, 72, 96, 120, 144, 168, 192],
        minimumOverallAccuracy: 0.999
      ),
      ScrollAccuracyBenchmarkCase(
        name: "repeated-content-known-step",
        width: 280,
        viewportHeight: 360,
        contentHeight: 1_200,
        headerHeight: 0,
        footerHeight: 0,
        offsets: [0, 80, 160, 240, 320],
        minimumOverallAccuracy: 0.995,
        pattern: .repeatedBands,
        verifyEncodedRows: true
      ),
      ScrollAccuracyBenchmarkCase(
        name: "repeated-content-with-intermediate-frame",
        width: 280,
        viewportHeight: 360,
        contentHeight: 1_200,
        headerHeight: 0,
        footerHeight: 0,
        offsets: [0, 12, 80],
        minimumOverallAccuracy: 0.995,
        pattern: .repeatedBands,
        frameExpectations: [.append, .ignore, .append],
        expectedDeltas: [nil, 80, 80],
        verifyEncodedRows: true
      ),
      ScrollAccuracyBenchmarkCase(
        name: "skipped-band-regression",
        width: 280,
        viewportHeight: 360,
        contentHeight: 1_200,
        headerHeight: 0,
        footerHeight: 0,
        offsets: [0, 240],
        minimumOverallAccuracy: 0.995,
        pattern: .repeatedBands,
        frameExpectations: [.append, .ignore],
        expectedDeltas: [nil, 80],
        verifyEncodedRows: true
      ),
      ScrollAccuracyBenchmarkCase(
        name: "duplicate-section-regression",
        width: 280,
        viewportHeight: 360,
        contentHeight: 1_200,
        headerHeight: 0,
        footerHeight: 0,
        offsets: [0, 12],
        minimumOverallAccuracy: 0.995,
        pattern: .repeatedBands,
        frameExpectations: [.append, .ignore],
        expectedDeltas: [nil, 80],
        verifyEncodedRows: true
      ),
      ScrollAccuracyBenchmarkCase(
        name: "settled-final-clamped-wheel-step",
        width: 280,
        viewportHeight: 360,
        contentHeight: 532,
        headerHeight: 0,
        footerHeight: 0,
        offsets: [0, 80, 160, 172],
        minimumOverallAccuracy: 0.995,
        pattern: .repeatedBands,
        expectedDeltas: [nil, 80, 80, 80],
        verifyEncodedRows: true,
        allowsSettledPartialStep: true
      ),
      ScrollAccuracyBenchmarkCase(
        name: "settled-frame-still-rejects-skipped-band",
        width: 280,
        viewportHeight: 360,
        contentHeight: 1_200,
        headerHeight: 0,
        footerHeight: 0,
        offsets: [0, 240],
        minimumOverallAccuracy: 0.995,
        pattern: .repeatedBands,
        frameExpectations: [.append, .ignore],
        expectedDeltas: [nil, 80],
        verifyEncodedRows: true,
        allowsSettledPartialStep: true
      ),
      ScrollAccuracyBenchmarkCase(
        name: "final-small-step-at-boundary",
        width: 280,
        viewportHeight: 360,
        contentHeight: 620,
        headerHeight: 0,
        footerHeight: 0,
        offsets: [0, 80, 160, 220],
        minimumOverallAccuracy: 0.995,
        pattern: .repeatedBands,
        verifyEncodedRows: true
      )
    ] + motionCases()
  }

  /// Use the same accelerating and decelerating path with four independent
  /// streams of input hints. Frame offsets always describe actual page travel.
  private static func motionCases() -> [ScrollAccuracyBenchmarkCase] {
    let offsets = [0, 32, 84, 182, 358, 562, 698, 770, 806]
    let priors: [(String, [Int?])] = [
      ("absent", Array(repeating: nil, count: offsets.count)),
      ("noisy", [nil, 27, 61, 89, 194, 181, 128, 79, 33]),
      ("scaled-2x", [nil, 64, 104, 196, 352, 408, 272, 144, 72]),
      ("wrong-fixed", [nil, 80, 80, 80, 80, 80, 80, 80, 80])
    ]
    return priors.map { name, hints in
      ScrollAccuracyBenchmarkCase(
        name: "variable-speed-prior-" + name,
        width: 480,
        viewportHeight: 640,
        contentHeight: 1_446,
        headerHeight: 0,
        footerHeight: 0,
        offsets: offsets,
        minimumOverallAccuracy: 1,
        expectedDeltas: hints
      )
    }
  }

  private static func run(_ benchmark: ScrollAccuracyBenchmarkCase) -> ScrollAccuracyBenchmarkResult {
    let stitcher = ScrollingCaptureStitcher()
    let frames = benchmark.offsets.compactMap { ScrollAccuracyFixture.frame(for: benchmark, offset: $0) }
    guard let first = frames.first, frames.count == benchmark.offsets.count else {
      return emptyFailure(for: benchmark)
    }

    guard stitcher.start(with: first) != nil else { return emptyFailure(for: benchmark) }
    var appendedCount = 0
    var failedCount = 0
    var wrongAppendCount = 0
    var confidenceTotal = 0.0
    var confidenceCount = 0
    var lastAcceptedOffset = benchmark.offsets[0]
    let expectations = benchmark.frameExpectations

    for index in 1..<frames.count {
      let actualDelta = benchmark.offsets[index] - lastAcceptedOffset
      let expectedDelta: Int?
      if let hints = benchmark.expectedDeltas {
        expectedDelta = hints[index]
      } else {
        expectedDelta = actualDelta
      }
      let expectation = expectations?[index] ?? .append
      guard let update = stitcher.append(
        frames[index],
        maxOutputHeight: 32_768,
        expectedSignedDeltaPixels: expectedDelta,
        renderMergedImage: false,
        allowsSettledPartialStep: benchmark.allowsSettledPartialStep
      ) else {
        return emptyFailure(for: benchmark)
      }

      if case .appended(let delta) = update.outcome {
        appendedCount += 1
        lastAcceptedOffset = benchmark.offsets[index]
        if expectation == .ignore || delta != actualDelta {
          wrongAppendCount += 1
        }
      } else if case .append = expectation {
        failedCount += 1
      }
      if let confidence = update.alignmentDebug?.confidence {
        confidenceTotal += confidence
        confidenceCount += 1
      }
    }

    guard let finalIndex = benchmark.offsets.indices.last(where: { expectations?[$0] != .ignore })
    else { return emptyFailure(for: benchmark) }
    let expectedFinalOffset = benchmark.offsets[finalIndex]

    guard
      let merged = stitcher.mergedImage(),
      let expected = ScrollAccuracyFixture.expectedImage(for: benchmark, finalOffset: expectedFinalOffset),
      let outputRaster = ScrollAccuracyRGBA(cgImage: merged),
      let expectedRaster = ScrollAccuracyRGBA(cgImage: expected)
    else {
      return emptyFailure(for: benchmark)
    }

    let seams = stitcher.benchmarkSeamRows
    let metrics = scrollAccuracyCompare(
      output: outputRaster,
      expected: expectedRaster,
      seamRows: seams
    )
    let encodedRowsOK = !benchmark.verifyEncodedRows || encodedRowsAreExact(
      outputRaster, header: benchmark.headerHeight, footer: benchmark.footerHeight
    )
    let averageConfidence = confidenceCount > 0 ? confidenceTotal / Double(confidenceCount) : 0
    let passed = metrics.overallAccuracy >= benchmark.minimumOverallAccuracy
      && wrongAppendCount == 0
      && encodedRowsOK
      && (benchmark.allowIgnoredFrames || failedCount == 0)
      && outputRaster.height == expectedRaster.height
      && (appendedCount == 0 || !seams.isEmpty)
      && metrics.maxSeamError == 0
      && outputRaster.pixels == expectedRaster.pixels

    return ScrollAccuracyBenchmarkResult(
      name: benchmark.name,
      frameCount: frames.count,
      appendedCount: appendedCount,
      failedCount: failedCount,
      outputHeight: outputRaster.height,
      expectedHeight: expectedRaster.height,
      metrics: metrics,
      averageConfidence: averageConfidence,
      seamCount: seams.count,
      wrongAppendCount: wrongAppendCount,
      passed: passed
    )
  }

  private static func printReport(_ results: [ScrollAccuracyBenchmarkResult]) {
    print("Scroll Capture Accuracy Benchmark: \(results.filter(\.passed).count)/\(results.count) passed")
    print("| Case | Frames | Appended | Missed | Wrong | Height | Seams | Exact | Overall | MAE | Seam MAE | Confidence | Status |")
    print("| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | --- |")

    for result in results {
      let fields = [
        result.name, String(result.frameCount), String(result.appendedCount), String(result.failedCount),
        String(result.wrongAppendCount), "\(result.outputHeight)/\(result.expectedHeight)", String(result.seamCount),
        percent(result.metrics.exactAccuracy), percent(result.metrics.overallAccuracy),
        number(result.metrics.meanAbsoluteError), number(result.metrics.maxSeamError),
        percent(result.averageConfidence), result.passed ? "pass" : "fail"
      ]
      print("| " + fields.joined(separator: " | ") + " |")
    }
  }
}
