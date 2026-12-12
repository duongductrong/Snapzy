//
//  OCREngineFailureTests.swift
//  SnapzyTests
//
//  A broken Vision engine must be reported as a failure, never as "no text" (#842).
//

@testable import Snapzy
import XCTest

@MainActor
final class OCREngineFailureTests: XCTestCase {
  func testMatches_recognizesImageReaderAndE5RTErrorsIncludingUnderlying() {
    XCTAssertTrue(OCREngineFailure.matches(Self.engineError))
    XCTAssertTrue(OCREngineFailure.matches(NSError(
      domain: "com.apple.Vision",
      code: 9,
      userInfo: [NSLocalizedDescriptionKey: "E5RT Error: operation failed (Code: 13)"]
    )))
    XCTAssertTrue(OCREngineFailure.matches(NSError(
      domain: "com.apple.Vision",
      code: 9,
      userInfo: [NSUnderlyingErrorKey: Self.engineError]
    )))
    XCTAssertFalse(OCREngineFailure.matches(Self.profileError))
  }

  func testPersistentEngineFailure_retriesOnceThenFastThenThrowsWithoutFallbacks() async {
    let recognizer = ScriptedRecognizer([.failure(Self.engineError)])

    await assertThrows(recognizer) { error in
      guard case OCRError.engineUnavailable = error else { return XCTFail("\(error)") }
    }
    XCTAssertEqual(recognizer.fastCalls, [false, false, true], "accurate, retry, then one fast attempt")
  }

  func testPersistentEngineFailure_fallsBackToFastRecognition() async throws {
    let recognizer = ScriptedRecognizer([
      .failure(Self.engineError),
      .failure(Self.engineError),
      .success(Self.lines("Hello Snapzy", 0.9)),
    ])

    let result = try await recognize(recognizer)

    XCTAssertEqual(result.text, "Hello Snapzy")
    XCTAssertEqual(recognizer.fastCalls, [false, false, true])
  }

  func testEngineFailure_doesNotFallBackToFastForLanguagesFastCannotRead() async {
    let recognizer = ScriptedRecognizer([.failure(Self.engineError)])

    for language in ["vi", "ja", "zh-Hans"] {
      do {
        let result = try await recognize(recognizer, language: language)
        XCTFail("expected an error, got \(result.text)")
      } catch {
        guard case OCRError.engineUnavailable = error else { return XCTFail("\(language): \(error)") }
      }
    }
    XCTAssertFalse(recognizer.fastCalls.contains(true), "fast would drop diacritics or misread CJK")
  }

  func testFastRecognitionConfiguration_keepsOnlyLanguagesFastReads() throws {
    XCTAssertTrue(VisionOCRWorker.fastRecognitionLanguages.contains("en-US"))
    XCTAssertFalse(VisionOCRWorker.fastRecognitionLanguages.contains("vi-VT"))
    let configuration = try VisionOCRProfile.resolve(for: Self.request(language: "vi")).recognitionConfiguration
    XCTAssertFalse(configuration.usesFastRecognition)
    XCTAssertTrue(configuration.fastFallback.usesFastRecognition)
  }

  func testTransientEngineFailure_succeedsOnRetry() async throws {
    let recognizer = ScriptedRecognizer([.failure(Self.engineError), .success(Self.lines("Hello Snapzy", 0.9))])

    let result = try await recognize(recognizer)

    XCTAssertEqual(result.text, "Hello Snapzy")
    XCTAssertEqual(recognizer.callCount, 2)
  }

  func testEngineFailureAfterEmptyPrimary_isNotReportedAsNoText() async {
    let recognizer = ScriptedRecognizer([.success([]), .failure(Self.engineError)])

    await assertThrows(recognizer) { error in
      guard case OCRError.engineUnavailable = error else { return XCTFail("\(error)") }
    }
    XCTAssertEqual(recognizer.callCount, 3)
  }

  func testEngineFailureDuringRecovery_returnsEarlierCandidate() async throws {
    let recognizer = ScriptedRecognizer([.success(Self.lines("ab", 0.2)), .failure(Self.engineError)])

    let result = try await recognize(recognizer)

    XCTAssertEqual(result.text, "ab")
    XCTAssertEqual(recognizer.callCount, 3)
  }

  func testFirstProfileFailure_isNotHiddenByLaterEmptyResults() async {
    let recognizer = ScriptedRecognizer([.failure(Self.profileError), .success([])])

    await assertThrows(recognizer) { error in
      guard case OCRError.recognitionFailed = error else { return XCTFail("\(error)") }
    }
    XCTAssertGreaterThan(recognizer.callCount, 2, "other errors still try the fallback profiles")
  }

  func testEmptyResultsEverywhere_stillMeanNoText() async {
    await assertThrows(ScriptedRecognizer([.success([])])) { error in
      guard case OCRError.noTextFound = error else { return XCTFail("\(error)") }
    }
  }

  func testSpentBudget_returnsUsableCandidateWithoutMoreRecovery() async throws {
    let recognizer = ScriptedRecognizer([.success(Self.lines("abcd", 0.5))])
    var now: TimeInterval = 0
    let service = OCRService(visionRecognizer: recognizer.recognizer, clock: {
      now += 10
      return now
    })

    let result = try await service.recognizeWithVision(Self.request())

    XCTAssertEqual(result.text, "abcd")
    XCTAssertEqual(recognizer.callCount, 1)
  }

  func testSlowFirstCall_doesNotSpendTheRecoveryBudget() async throws {
    let clock = FakeClock()
    let recognizer = ScriptedRecognizer([.success(Self.lines("abcd", 0.5))]) { call in
      if call == 0 { clock.advance(by: 60) }
    }
    let service = OCRService(visionRecognizer: recognizer.recognizer, clock: { clock.now })

    _ = try await service.recognizeWithVision(Self.request())

    XCTAssertGreaterThan(recognizer.callCount, 1, "a cold model load must not skip recovery")
  }

  func testImageReaderErrorOnUnnormalizedImage_isNotAnEngineFailure() {
    XCTAssertFalse(OCREngineFailure.matches(Self.engineError, imageWasNormalized: false))
  }

  func testDeliveryPolicy_holdsOnlyLateResultsOverAChangedClipboard() {
    XCTAssertTrue(OCRDeliveryPolicy.shouldHoldClipboard(elapsed: 90, changeCountAtStart: 4, currentChangeCount: 5))
    XCTAssertFalse(OCRDeliveryPolicy.shouldHoldClipboard(elapsed: 90, changeCountAtStart: 4, currentChangeCount: 4))
    XCTAssertFalse(OCRDeliveryPolicy.shouldHoldClipboard(elapsed: 0.5, changeCountAtStart: 4, currentChangeCount: 5))
  }

  func testEngineFailureNotification_tellsTheUserWhatToTry() {
    let outcome = OCRCaptureOutcome.failure(for: OCRError.engineUnavailable(Self.engineError))

    XCTAssertEqual(OCRNotificationContent.title(for: outcome), L10n.OCR.notificationFailedTitle)
    XCTAssertEqual(OCRNotificationContent.body(for: outcome), L10n.OCR.engineUnavailable)
  }

  // MARK: - Helpers

  private static let engineError = NSError(domain: "TextRecognition.CRImageReaderError", code: 1)
  private static let profileError = NSError(domain: "com.apple.Vision", code: 14)

  private static func lines(_ text: String, _ confidence: Float) -> [VisionTextObservation] {
    [VisionTextObservation(
      candidates: [VisionTextCandidate(string: text, confidence: confidence)],
      boundingBox: CGRect(x: 0.1, y: 0.4, width: 0.8, height: 0.2)
    )]
  }

  private static func request(language: String = "en") throws -> OCRRequest {
    try OCRRequest(image: OCRTestImageRenderer.renderImage(text: "Snapzy"), preferredLanguageIdentifier: language)
  }

  private func recognize(_ recognizer: ScriptedRecognizer, language: String = "en") async throws -> OCRResult {
    var tuning = OCRService.Tuning()
    tuning.engineRetryDelay = 0
    let service = OCRService(visionRecognizer: recognizer.recognizer, tuning: tuning, clock: { 0 })
    return try await service.recognizeWithVision(Self.request(language: language))
  }

  private func assertThrows(_ recognizer: ScriptedRecognizer, _ verify: (Error) -> Void) async {
    do {
      let result = try await recognize(recognizer)
      XCTFail("expected an error, got \(result.text)")
    } catch {
      verify(error)
    }
  }
}

private final nonisolated class FakeClock: @unchecked Sendable {
  private let lock = NSLock()
  private var time: TimeInterval = 0

  var now: TimeInterval {
    lock.withLock { time }
  }

  func advance(by seconds: TimeInterval) {
    lock.withLock { time += seconds }
  }
}

/// Replays scripted Vision outcomes; the last one repeats.
private final nonisolated class ScriptedRecognizer: @unchecked Sendable {
  private let lock = NSLock()
  private let script: [Result<[VisionTextObservation], Error>]
  private var calls = 0
  private var levels: [Bool] = []

  private let onCall: @Sendable (Int) -> Void

  init(_ script: [Result<[VisionTextObservation], Error>], onCall: @escaping @Sendable (Int) -> Void = { _ in }) {
    self.script = script
    self.onCall = onCall
  }

  var callCount: Int {
    lock.withLock { calls }
  }

  /// `usesFastRecognition` of each call, in order.
  var fastCalls: [Bool] {
    lock.withLock { levels }
  }

  var recognizer: OCRService.VisionRecognizer {
    { [self] _, configuration in
      onCall(callCount)
      return try lock.withLock {
        defer { calls += 1 }
        levels.append(configuration.usesFastRecognition)
        return script[min(calls, script.count - 1)]
      }.get()
    }
  }
}
