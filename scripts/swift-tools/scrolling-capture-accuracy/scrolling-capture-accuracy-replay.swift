//
// Deterministic callback traces for the production frame ring and stitcher.
// The single-worker driver models coalescing. It does not run the app coordinator.
//

import Foundation

enum ScrollAccuracyReplay {
  private struct Trace {
    let name: String
    // Index zero is the locked viewport. Travel is a synthetic cumulative wheel
    // estimate, independent of the exact offsets used to render and verify pixels.
    let offsets: [Int]
    let travel: [Int]
    let deliveryLagMs: [Int?] // nil drops a frame, while wheel input still accumulates
    let workMs: Int
    let expectedCommits: [Int]
    let expectedEndMs: Int
  }

  private struct Clock {
    private(set) var nowMs = 0

    mutating func advance(to instant: Int) {
      precondition(instant >= nowMs)
      nowMs = instant
    }
  }

  static func run() -> Bool {
    let traces = [
      Trace(
        name: "jitter-33-34ms", offsets: [0, 40, 80, 120, 160, 200, 240],
        travel: [0, 42, 85, 123, 165, 200, 242], deliveryLagMs: [0, 1, 6, 1, 3, 4, 2],
        workMs: 20, expectedCommits: [1, 2, 3, 4, 5, 6], expectedEndMs: 222
      ),
      Trace(
        name: "dropped-and-late", offsets: [0, 32, 64, 96, 128, 160, 192],
        travel: [0, 34, 68, 100, 133, 164, 198], deliveryLagMs: [0, 1, nil, 3, 44, 2, 1],
        workMs: 20, expectedCommits: [1, 3, 5, 6], expectedEndMs: 221
      ),
      Trace(
        name: "slow-fast-slow", offsets: [0, 24, 56, 152, 280, 320, 344],
        travel: [0, 29, 61, 148, 266, 310, 338], deliveryLagMs: [0, 2, 1, 2, 1, 2, 1],
        workMs: 20, expectedCommits: [1, 2, 3, 4, 5, 6], expectedEndMs: 221
      ),
      // Ten arrivals while busy evict frame 1 from the ring. Its commit must
      // still finish and flush the last viewport after >280 ms of input silence.
      Trace(
        name: "burst-in-flight", offsets: [0, 32, 40, 48, 56, 64, 72, 80, 88, 96, 104, 112],
        travel: [0, 34, 43, 52, 61, 69, 77, 85, 93, 101, 109, 117],
        deliveryLagMs: [0, 1, 2, 3, 4, 5, 4, 3, 2, 1, 2, 3],
        workMs: 700, expectedCommits: [1, 11], expectedEndMs: 1_434
      ),
    ]
    print("Frame replay (synthetic clock, one worker)")
    return traces.map(replay).allSatisfy { $0 }
  }

  private static func replay(_ trace: Trace) -> Bool {
    let page = ScrollAccuracyBenchmarkCase(
      name: trace.name, width: 280, viewportHeight: 360, contentHeight: 960,
      headerHeight: 0, footerHeight: 0, offsets: trace.offsets, minimumOverallAccuracy: 1
    )
    var clock = Clock()
    let ring = ScrollingCaptureFrameRing(capacity: 8)
    let stitcher = ScrollingCaptureStitcher()
    var commits = [Int]()
    var inFlight: (frame: ScrollingCaptureFrame, dueMs: Int)?

    func startIfIdle() {
      if inFlight == nil, let frame = ring.latestFrame(after: ring.lastCommittedSequenceNumber) {
        inFlight = (frame, clock.nowMs + trace.workMs)
      }
    }

    func finishWork(through deadline: Int) -> Bool {
      while let job = inFlight, job.dueMs <= deadline {
        clock.advance(to: job.dueMs)
        let previous = commits.last ?? 0
        let index = job.frame.sequenceNumber
        guard index > previous, let update = stitcher.append(
          job.frame.image, maxOutputHeight: 32_768,
          expectedSignedDeltaPixels: trace.travel[index] - trace.travel[previous],
          renderMergedImage: false
        ), case .appended(let delta) = update.outcome,
           delta == trace.offsets[index] - trace.offsets[previous] else { return false }
        commits.append(index)
        ring.markCommitted(sequenceNumber: index)
        inFlight = nil
        startIfIdle()
      }
      return true
    }

    func consumeTrace() -> Bool {
      guard let first = ScrollAccuracyFixture.frame(for: page, offset: 0),
            stitcher.start(with: first) != nil else { return false }
      let arrivals = trace.offsets.indices.dropFirst().compactMap { i in
        trace.deliveryLagMs[i].map { (index: i, dueMs: i * 100 / 3 + $0) }
      }.sorted { $0.dueMs < $1.dueMs }

      for arrival in arrivals {
        guard finishWork(through: arrival.dueMs) else { return false }
        clock.advance(to: arrival.dueMs)
        let index = arrival.index
        let capturedAt = Double(index * 100 / 3) / 1_000
        if let latest = ring.latest, capturedAt <= latest.capturedAt { continue }
        guard let image = ScrollAccuracyFixture.frame(for: page, offset: trace.offsets[index]) else { return false }
        ring.append(ScrollingCaptureFrame(
          sequenceNumber: index, image: image, capturedAt: capturedAt, motionScore: nil
        ))
        guard ring.frames.count <= 8 else { return false }
        startIfIdle()
      }
      guard finishWork(through: .max), commits == trace.expectedCommits, clock.nowMs == trace.expectedEndMs,
            let image = stitcher.mergedImage(), let actual = ScrollAccuracyRGBA(cgImage: image),
            let reference = ScrollAccuracyFixture.expectedImage(for: page),
            let expected = ScrollAccuracyRGBA(cgImage: reference) else { return false }
      return actual.height == expected.height && actual.pixels == expected.pixels
    }

    let passed = consumeTrace()
    print("  \(trace.name) commits=\(commits) end=\(clock.nowMs)ms \(passed ? "pass" : "fail")")
    return passed
  }
}
