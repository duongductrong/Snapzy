//
//  scrolling-capture-accuracy-timing.swift
//  Snapzy
//

import Foundation

/// A fixed journey through a 31,000-pixel page. Fixture generation and reporting
/// are outside the measured intervals. This does not time stream or UI latency.
enum ScrollAccuracyTiming {
  static func run() -> Bool {
    let step = 200
    let test = ScrollAccuracyBenchmarkCase(
      name: "unique-rows", width: 1_440, viewportHeight: 1_000, contentHeight: 31_000,
      headerHeight: 0, footerHeight: 0, offsets: Array(stride(from: 0, through: 30_000, by: step)),
      minimumOverallAccuracy: 1
    )
    let stitcher = ScrollingCaptureStitcher()
    guard let base = ScrollAccuracyFixture.frame(for: test, offset: 0),
          stitcher.start(with: base) != nil else { return false }

    print("stage,first_height_px,last_height_px,count,p50_ms,p95_ms,p99_ms,max_ms")
    let clock = ProcessInfo.processInfo
    var appends = [Double]()
    var previews = [Double]()
    var visionInvokedCount = 0
    var recoveryTimes = [Double]()
    for offset in test.offsets.dropFirst() {
      let valid = autoreleasepool {
        guard let frame = ScrollAccuracyFixture.frame(for: test, offset: offset) else { return false }
        let start = clock.systemUptime
        let update = stitcher.append(
          frame, maxOutputHeight: 32_768, expectedSignedDeltaPixels: step, renderMergedImage: false
        )
        let stitched = clock.systemUptime
        let preview = stitcher.previewImage(maxPixelWidth: 440, maxPixelHeight: 840)
        let finished = clock.systemUptime
        guard case .appended(let delta) = update?.outcome, delta == step,
              update?.outputHeight == test.viewportHeight + offset, preview != nil else { return false }
        let appendMs = (stitched - start) * 1_000
        appends.append(appendMs)
        previews.append((finished - stitched) * 1_000)
        if update?.alignmentDebug?.didInvokeVision == true {
          visionInvokedCount += 1
          recoveryTimes.append(appendMs)
        }
        return true
      }
      guard valid else {
        print("Timing failed at offset \(offset)")
        return false
      }
    }

    let mergeStart = clock.systemUptime
    let merged = autoreleasepool { stitcher.mergedImage() }
    let mergeMs = (clock.systemUptime - mergeStart) * 1_000
    guard let merged, merged.width == test.width, merged.height == test.contentHeight else {
      print("Timing failed during final mergedImage()")
      return false
    }

    for (stage, samples) in [("append", appends), ("preview", previews)] {
      func report(_ label: String, _ range: Range<Int>) {
        let sorted = samples[range].sorted()
        let first = test.viewportHeight + (range.lowerBound + 1) * step
        let last = test.viewportHeight + range.upperBound * step
        let times = [0.5, 0.95, 0.99, 1.0].map { quantile in
          number(sorted[Int(ceil(quantile * Double(sorted.count))) - 1])
        }
        print("\(label),\(first),\(last),\(sorted.count),\(times.joined(separator: ","))")
      }

      report(stage + "_first", 0..<1)
      report(stage + "_warm", 1..<samples.count)
      for start in stride(from: 0, to: samples.count, by: 30) {
        report(stage, start..<min(start + 30, samples.count))
      }
    }
    let formattedMerge = number(mergeMs)
    print("merged_final,\(test.contentHeight),\(test.contentHeight),1,\(formattedMerge),\(formattedMerge),\(formattedMerge),\(formattedMerge)")
    if !recoveryTimes.isEmpty {
      let sorted = recoveryTimes.sorted()
      let times = [0.5, 0.95, 0.99, 1.0].map { quantile in
        number(sorted[Int(ceil(quantile * Double(sorted.count))) - 1])
      }
      print("vision_recovery,\(test.viewportHeight + step),\(test.contentHeight),\(visionInvokedCount),\(times.joined(separator: ","))")
    }
    return true
  }
}
