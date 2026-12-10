//
//  OCRFastHelperTests.swift
//  SnapzyTests
//
//  While `.accurate` waits on a Neural Engine compile, Latin-script text is read by the
//  fast helper process instead of making the user wait tens of seconds.
//

@testable import Snapzy
import XCTest

@MainActor
final class OCRFastHelperTests: XCTestCase {
  func testAccuratePastDeadline_returnsFastHelperResult() async throws {
    let accurate = CountingRecognizer(delay: 1, text: "accurate text")
    let helper = CountingRecognizer(text: "helper text")
    let service = makeService(accurate: accurate, helper: helper)

    let start = Date()
    let result = try await service.recognizeWithVision(Self.request("en"))

    XCTAssertEqual(result.text, "helper text")
    XCTAssertLessThan(Date().timeIntervalSince(start), 0.95, "must not wait for the 1 s accurate call")
    XCTAssertEqual(helper.configurations.first?.usesFastRecognition, true)
  }

  func testWhileStalled_nextRecognitionSkipsTheDeadline() async throws {
    let monitor = VisionAccurateStallMonitor()
    let accurate = CountingRecognizer(delay: 2, text: "accurate text")
    let helper = CountingRecognizer(text: "helper text")
    let service = makeService(accurate: accurate, helper: helper, monitor: monitor)

    _ = try await service.recognizeWithVision(Self.request("en"))
    XCTAssertTrue(monitor.isStalled)
    let accurateCalls = accurate.callCount

    let result = try await service.recognizeWithVision(Self.request("en"))

    XCTAssertEqual(result.text, "helper text")
    XCTAssertEqual(accurate.callCount, accurateCalls, "no new accurate call queues behind the stalled one")
  }

  func testStallEnds_whenTheAccurateCallFinishes() async throws {
    let monitor = VisionAccurateStallMonitor()
    let service = makeService(
      accurate: CountingRecognizer(delay: 0.3, text: "accurate text"),
      helper: CountingRecognizer(text: "helper text"),
      monitor: monitor
    )

    _ = try await service.recognizeWithVision(Self.request("en"))
    XCTAssertTrue(monitor.isStalled)
    try await Task.sleep(nanoseconds: 600_000_000)

    XCTAssertFalse(monitor.isStalled)
  }

  func testLanguagesFastCannotRead_waitForAccurate() async throws {
    let accurate = CountingRecognizer(delay: 0.3, text: "Xin chào")
    let helper = CountingRecognizer(text: "Xin chao")
    let service = makeService(accurate: accurate, helper: helper)

    let result = try await service.recognizeWithVision(Self.request("vi"))

    XCTAssertEqual(result.text, "Xin chào")
    XCTAssertEqual(helper.callCount, 0, "fast would drop the diacritics")
  }

  func testHelperFailureOrEmptyResult_waitsForAccurate() async throws {
    for helper in [CountingRecognizer(error: NSError(domain: "helper", code: 1)), CountingRecognizer(text: nil)] {
      let service = makeService(accurate: CountingRecognizer(delay: 0.3, text: "accurate text"), helper: helper)

      let result = try await service.recognizeWithVision(Self.request("en"))

      XCTAssertEqual(result.text, "accurate text")
      XCTAssertEqual(helper.callCount, 1)
    }
  }

  func testFastAccurate_neverCallsTheHelper() async throws {
    let helper = CountingRecognizer(text: "helper text")
    let service = makeService(accurate: CountingRecognizer(text: "accurate text"), helper: helper)

    let result = try await service.recognizeWithVision(Self.request("en"))

    XCTAssertEqual(result.text, "accurate text")
    XCTAssertEqual(helper.callCount, 0)
  }

  /// The real embedded helper: wire format and end-to-end latency.
  func testEmbeddedHelper_readsTextOutOfProcess() async throws {
    try skipIfRunningInCI("spawns the embedded helper and runs Vision")
    try XCTSkipIf(FastTextRecognitionHelperClient.executableURL == nil, "no embedded helper in this host")

    let image = try XCTUnwrap(OCRWarmUpService.makeSampleImage())
    let configuration = VisionOCRProfile.resolve(for: OCRRequest(image: image, preferredLanguageIdentifier: "en"))
      .recognitionConfiguration.fastFallback

    let start = Date()
    let observations = try await FastTextRecognitionHelperClient.recognizeText(
      in: image,
      configuration: configuration,
      timeout: 5
    )
    let elapsed = Date().timeIntervalSince(start)

    let text = observations.compactMap { $0.candidates.first?.string }.joined(separator: " ")
    XCTAssertTrue(text.contains("Snapzy"), "recognized: \(text)")
    XCTAssertLessThan(elapsed, 3, "helper round trip took \(elapsed) s")
  }

  /// A helper that exits without reading its input must fail the call, not kill the app.
  func testHelperExitingEarly_throwsInsteadOfSIGPIPE() throws {
    let width = 3600
    let height = 2338
    let context = try XCTUnwrap(CGContext(
      data: nil,
      width: width,
      height: height,
      bitsPerComponent: 8,
      bytesPerRow: 0,
      space: CGColorSpace(name: CGColorSpace.sRGB)!,
      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ))
    let image = try XCTUnwrap(context.makeImage())
    let configuration = VisionOCRProfile.resolve(for: OCRRequest(image: image, preferredLanguageIdentifier: "en"))
      .recognitionConfiguration.fastFallback

    XCTAssertThrowsError(try FastTextRecognitionHelperClient.run(
      executableURL: URL(fileURLWithPath: "/usr/bin/false"),
      image: image,
      configuration: configuration,
      timeout: 5
    ))
  }

  // MARK: - Helpers

  private static let deadline: TimeInterval = 0.1

  private static func request(_ language: String) throws -> OCRRequest {
    try OCRRequest(image: OCRTestImageRenderer.renderImage(text: "Snapzy"), preferredLanguageIdentifier: language)
  }

  private func makeService(
    accurate: CountingRecognizer,
    helper: CountingRecognizer,
    monitor: VisionAccurateStallMonitor? = nil
  ) -> OCRService {
    var tuning = OCRService.Tuning()
    tuning.accurateDeadline = Self.deadline
    tuning.engineRetryDelay = 0
    return OCRService(
      visionRecognizer: accurate.recognizer,
      fastHelper: helper.recognizer,
      stallMonitor: monitor ?? VisionAccurateStallMonitor(),
      tuning: tuning,
      clock: { 0 }
    )
  }
}

/// Returns one line of text (or nothing, or an error) after an optional delay.
private final nonisolated class CountingRecognizer: @unchecked Sendable {
  private let lock = NSLock()
  private let delay: TimeInterval
  private let outcome: Result<[VisionTextObservation], Error>
  private var calls: [VisionRecognitionConfiguration] = []

  init(delay: TimeInterval = 0, text: String?) {
    self.delay = delay
    outcome = .success(text.map {
      [VisionTextObservation(
        candidates: [VisionTextCandidate(string: $0, confidence: 0.95)],
        boundingBox: CGRect(x: 0.1, y: 0.4, width: 0.8, height: 0.2)
      )]
    } ?? [])
  }

  init(error: Error) {
    delay = 0
    outcome = .failure(error)
  }

  var callCount: Int { lock.withLock { calls.count } }
  var configurations: [VisionRecognitionConfiguration] { lock.withLock { calls } }

  var recognizer: OCRService.VisionRecognizer {
    { [self] _, configuration in
      lock.withLock { calls.append(configuration) }
      if delay > 0 {
        try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
      }
      return try outcome.get()
    }
  }
}
