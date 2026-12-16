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
      let calibration = corpus()
      let results = calibration.map { test in autoreleasepool { run(test) } }
      printReport(results)
      let holdout = holdoutCorpus()
      let holdoutResults = holdout.map { test in autoreleasepool { run(test) } }
      printHoldoutReport(holdoutResults)
      let abPassed = runABComparison(calibration: calibration, holdout: holdout)
      let replayPassed = ScrollAccuracyReplay.run()
      passed = detectorsPassed
        && results.allSatisfy(\.passed)
        && holdoutResults.allSatisfy(\.passed)
        && abPassed
        && replayPassed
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

  /// Independent holdout evaluation corpus (unseen dimensions, chrome heights,
  /// repeat periods, and decelerating trajectories separate from calibration cases).
  private static func holdoutCorpus() -> [ScrollAccuracyBenchmarkCase] {
    [
      ScrollAccuracyBenchmarkCase(
        name: "holdout-code-sticky-chrome",
        width: 520,
        viewportHeight: 680,
        contentHeight: 1_600,
        headerHeight: 60,
        footerHeight: 44,
        offsets: [0, 96, 192, 288, 384, 480, 576, 672, 768, 864],
        minimumOverallAccuracy: 0.995
      ),
      ScrollAccuracyBenchmarkCase(
        name: "holdout-fast-steady-tall",
        width: 960,
        viewportHeight: 720,
        contentHeight: 2_200,
        headerHeight: 0,
        footerHeight: 0,
        offsets: [0, 160, 320, 480, 640, 800, 960, 1_120, 1_280],
        minimumOverallAccuracy: 1
      ),
      ScrollAccuracyBenchmarkCase(
        name: "holdout-decelerating-flick",
        width: 600,
        viewportHeight: 540,
        contentHeight: 1_400,
        headerHeight: 0,
        footerHeight: 0,
        offsets: [0, 150, 290, 410, 505, 575, 625, 660, 682],
        minimumOverallAccuracy: 1,
        expectedDeltas: [nil, 142, 148, 115, 92, 74, 47, 36, 23]
      ),
      ScrollAccuracyBenchmarkCase(
        name: "holdout-repeated-period64-known",
        width: 360,
        viewportHeight: 480,
        contentHeight: 1_200,
        headerHeight: 0,
        footerHeight: 0,
        offsets: [0, 96, 192, 288, 384],
        minimumOverallAccuracy: 0.995,
        pattern: .repeatedBands,
        repeatPeriod: 64,
        verifyEncodedRows: true
      ),
      ScrollAccuracyBenchmarkCase(
        name: "holdout-repeated-period64-intermediate",
        width: 360,
        viewportHeight: 480,
        contentHeight: 1_200,
        headerHeight: 0,
        footerHeight: 0,
        offsets: [0, 14, 96],
        minimumOverallAccuracy: 0.995,
        pattern: .repeatedBands,
        repeatPeriod: 64,
        frameExpectations: [.append, .ignore, .append],
        expectedDeltas: [nil, 96, 96],
        verifyEncodedRows: true
      ),
      ScrollAccuracyBenchmarkCase(
        name: "holdout-repeated-period64-skipped",
        width: 360,
        viewportHeight: 480,
        contentHeight: 1_200,
        headerHeight: 0,
        footerHeight: 0,
        offsets: [0, 288],
        minimumOverallAccuracy: 0.995,
        pattern: .repeatedBands,
        repeatPeriod: 64,
        frameExpectations: [.append, .ignore],
        expectedDeltas: [nil, 96],
        verifyEncodedRows: true
      ),
      ScrollAccuracyBenchmarkCase(
        name: "holdout-settled-12of96-tail",
        width: 360,
        viewportHeight: 480,
        contentHeight: 800,
        headerHeight: 0,
        footerHeight: 0,
        offsets: [0, 96, 192, 204],
        minimumOverallAccuracy: 0.995,
        pattern: .repeatedBands,
        repeatPeriod: 64,
        expectedDeltas: [nil, 96, 96, 96],
        verifyEncodedRows: true,
        allowsSettledPartialStep: true
      ),
      ScrollAccuracyBenchmarkCase(
        name: "holdout-small-16px-1x",
        width: 320,
        viewportHeight: 160,
        contentHeight: 400,
        headerHeight: 0,
        footerHeight: 0,
        offsets: [0, 16, 32, 48, 64, 80, 96, 112, 128],
        minimumOverallAccuracy: 0.999
      )
    ]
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

  private static func printHoldoutReport(_ results: [ScrollAccuracyBenchmarkResult]) {
    print("Holdout Evaluation Corpus: \(results.filter(\.passed).count)/\(results.count) passed")
    for result in results {
      print("  \(result.name) height=\(result.outputHeight)/\(result.expectedHeight) exact=\(percent(result.metrics.exactAccuracy)) seamMAE=\(number(result.metrics.maxSeamError)) \(result.passed ? "pass" : "fail")")
    }
  }

  /// Runs legacy always-Vision vs P3 conditional-Vision step-by-step on every case,
  /// comparing each decision, offset, output row, and final RGBA against ground truth,
  /// and reporting Vision fallback rate, false stops, and fast vs recovery branch p95.
  private static func runABComparison(
    calibration: [ScrollAccuracyBenchmarkCase],
    holdout: [ScrollAccuracyBenchmarkCase]
  ) -> Bool {
    let allCases = calibration + holdout
    let clock = ProcessInfo.processInfo

    var totalSteps = 0
    var visionInvokedSteps = 0
    var fastPathSteps = 0
    var normalCaseSteps = 0
    var normalCaseVisionSteps = 0
    var decisionMismatches = 0
    var wrongSeams = 0
    var wrongStops = 0
    var legacyFailures = 0
    var fastTimesMs: [Double] = []
    var recoveryTimesMs: [Double] = []

    func outcomeTag(_ outcome: ScrollingCaptureStitchOutcome) -> String {
      switch outcome {
      case .initialized: return "init"
      case .appended(let d): return "appended(\(d))"
      case .ignoredNoMovement: return "no-movement"
      case .ignoredAlignmentFailed: return "align-failed"
      case .reachedHeightLimit: return "height-limit"
      }
    }

    for benchmark in allCases {
      autoreleasepool {
        let frames = benchmark.offsets.compactMap { ScrollAccuracyFixture.frame(for: benchmark, offset: $0) }
        guard let first = frames.first, frames.count == benchmark.offsets.count else {
          wrongStops += 1
          return
        }
        let legacy = ScrollingCaptureStitcher(useConditionalVision: false)
        let candidate = ScrollingCaptureStitcher(useConditionalVision: true)
        guard legacy.start(with: first) != nil, candidate.start(with: first) != nil else {
          wrongStops += 1
          return
        }

        let expectations = benchmark.frameExpectations
        let isNormalCase = benchmark.pattern == .uniqueRows
          && !benchmark.allowsSettledPartialStep
          && benchmark.expectedDeltas == nil
          && benchmark.offsets.count >= 4
          && (benchmark.offsets[1] - benchmark.offsets[0]) >= 20
        var lastAcceptedOffset = benchmark.offsets[0]

        for index in 1..<frames.count {
          let actualDelta = benchmark.offsets[index] - lastAcceptedOffset
          let expectedDelta: Int? = benchmark.expectedDeltas?[index] ?? actualDelta
          let expectation = expectations?[index] ?? .append

          let legacyUpdate = legacy.append(
            frames[index],
            maxOutputHeight: 32_768,
            expectedSignedDeltaPixels: expectedDelta,
            renderMergedImage: false,
            allowsSettledPartialStep: benchmark.allowsSettledPartialStep
          )
          let t0 = clock.systemUptime
          let newUpdate = candidate.append(
            frames[index],
            maxOutputHeight: 32_768,
            expectedSignedDeltaPixels: expectedDelta,
            renderMergedImage: false,
            allowsSettledPartialStep: benchmark.allowsSettledPartialStep
          )
          let elapsedMs = (clock.systemUptime - t0) * 1_000

          totalSteps += 1
          if isNormalCase { normalCaseSteps += 1 }
          guard let legacyUpdate, let newUpdate else {
            wrongStops += 1
            continue
          }

          let didVision = newUpdate.alignmentDebug?.didInvokeVision ?? true
          if didVision {
            visionInvokedSteps += 1
            if isNormalCase { normalCaseVisionSteps += 1 }
            recoveryTimesMs.append(elapsedMs)
          } else {
            fastPathSteps += 1
            fastTimesMs.append(elapsedMs)
          }

          if outcomeTag(legacyUpdate.outcome) != outcomeTag(newUpdate.outcome)
            || legacyUpdate.outputHeight != newUpdate.outputHeight
          {
            decisionMismatches += 1
          }

          if case .appended(let delta) = newUpdate.outcome {
            lastAcceptedOffset = benchmark.offsets[index]
            if expectation == .ignore || delta != actualDelta {
              wrongSeams += 1
            }
          } else if case .append = expectation, !benchmark.allowIgnoredFrames {
            wrongStops += 1
          }
        }

        guard let finalIndex = benchmark.offsets.indices.last(where: { expectations?[$0] != .ignore }),
              let expectedImg = ScrollAccuracyFixture.expectedImage(for: benchmark, finalOffset: benchmark.offsets[finalIndex]),
              let expectedRGBA = ScrollAccuracyRGBA(cgImage: expectedImg),
              let legacyMerged = legacy.mergedImage(),
              let legacyRGBA = ScrollAccuracyRGBA(cgImage: legacyMerged),
              let newMerged = candidate.mergedImage(),
              let newRGBA = ScrollAccuracyRGBA(cgImage: newMerged)
        else {
          wrongStops += 1
          return
        }

        if legacyRGBA.pixels != expectedRGBA.pixels {
          legacyFailures += 1
        }
        if newRGBA.pixels != expectedRGBA.pixels {
          wrongSeams += 1
        }
      }
    }

    func quantile(_ values: [Double], _ q: Double) -> Double {
      guard !values.isEmpty else { return 0 }
      let sorted = values.sorted()
      return sorted[max(0, min(sorted.count - 1, Int(ceil(q * Double(sorted.count))) - 1))]
    }

    let overallVisionRate = totalSteps > 0 ? Double(visionInvokedSteps) / Double(totalSteps) : 0
    let normalVisionRate = normalCaseSteps > 0 ? Double(normalCaseVisionSteps) / Double(normalCaseSteps) : 0
    let passed = wrongSeams == 0 && wrongStops == 0 && decisionMismatches == 0 && fastPathSteps > 0
    print(
      "Conditional Vision A/B (\(allCases.count) cases, \(totalSteps) steps): "
        + "mismatches=\(decisionMismatches) legacyErrors=\(legacyFailures) wrongSeams=\(wrongSeams) wrongStops=\(wrongStops) "
        + "visionRate=\(percent(overallVisionRate)) (normal=\(percent(normalVisionRate)), fastSteps=\(fastPathSteps)/\(totalSteps)) "
        + "fastP50/P95=\(number(quantile(fastTimesMs, 0.5)))/\(number(quantile(fastTimesMs, 0.95)))ms "
        + "recoveryP50/P95=\(number(quantile(recoveryTimesMs, 0.5)))/\(number(quantile(recoveryTimesMs, 0.95)))ms "
        + "\(passed ? "pass" : "fail")"
    )
    return passed
  }
}
