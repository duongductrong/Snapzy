//
//  OCRRecognitionTests.swift
//  SnapzyTests
//
//  Regression coverage for language-aware Vision OCR routing.
//

@testable import Snapzy
import Vision
import XCTest

@MainActor
final class OCRRecognitionTests: XCTestCase {
  func testVisionOCRProfile_routesReadmeSupportedLanguages() throws {
    let cases: [(language: String, primaryVisionLanguage: String?, profileID: String)] = [
      ("en", nil, "default-interface"),
      ("vi", "vi-VT", "vietnamese-interface"),
      ("zh-Hans", "zh-Hans", "simplified-chinese-interface"),
      ("zh-Hant", "zh-Hant", "traditional-chinese-interface"),
      ("es", "es-ES", "spanish-interface"),
      ("ja", "ja-JP", "japanese-interface"),
      ("ko", "ko-KR", "korean-interface"),
      ("ru", "ru-RU", "russian-interface"),
      ("fr", "fr-FR", "french-interface"),
      ("de", "de-DE", "german-interface"),
    ]

    for testCase in cases {
      let profile = try VisionOCRProfile.resolve(
        for: OCRRequest(
          image: OCRTestImageRenderer.renderImage(text: "Snapzy OCR"),
          preferredLanguageIdentifier: testCase.language
        )
      )

      XCTAssertEqual(profile.id, testCase.profileID, testCase.language)
      XCTAssertEqual(profile.recognitionLanguages.first, testCase.primaryVisionLanguage, testCase.language)
      XCTAssertEqual(profile.automaticallyDetectsLanguage, testCase.primaryVisionLanguage == nil, testCase.language)
      XCTAssertTrue(profile.usesLanguageCorrection, testCase.language)
    }
  }

  func testVietnameseOCR_preservesDiacriticsForShortIssuePhrase() async throws {
    try XCTSkipIf(!supportedVisionLanguages().contains("vi-VT"), "Vision Vietnamese OCR unavailable")

    let result = try await OCRService.shared.recognizeWithVision(
      OCRRequest(
        image: OCRTestImageRenderer.renderImage(text: "Tài sản"),
        preferredLanguageIdentifier: "vi",
        contentType: .interfaceText
      )
    )

    XCTAssertTrue(result.text.contains("Tài sản"), result.text)
    XCTAssertFalse(result.text.contains("Tai san"), result.text)
    XCTAssertEqual(result.profileID, "vietnamese-interface")
  }

  func testVietnameseOCR_preservesDiverseDiacriticsForCommonPhrases() async throws {
    try XCTSkipIf(!supportedVisionLanguages().contains("vi-VT"), "Vision Vietnamese OCR unavailable")

    let phrases = [
      "Tài sản cố định",
      "Số dư tài khoản",
      "Đường dẫn đã sao chép",
      "Ưu đãi đặc biệt",
      "Chỉnh sửa thủ công",
      "Cộng hòa xã hội",
    ]

    for phrase in phrases {
      let result = try await OCRService.shared.recognizeWithVision(
        OCRRequest(
          image: OCRTestImageRenderer.renderImage(text: phrase),
          preferredLanguageIdentifier: "vi",
          contentType: .interfaceText
        )
      )

      XCTAssertTrue(
        normalizedForDiacriticRegression(result.text).contains(normalizedForDiacriticRegression(phrase)),
        "expected \(phrase), got \(result.text)"
      )
    }
  }

  func testVietnameseOCR_reflowsSameRowWordFragments() async throws {
    try XCTSkipIf(!supportedVisionLanguages().contains("vi-VT"), "Vision Vietnamese OCR unavailable")

    let result = try await OCRService.shared.recognizeWithVision(
      OCRRequest(
        image: OCRTestImageRenderer.renderImage(textChunks: ["Ưu đãi", "đặc", "biệt"], horizontalGap: 100),
        preferredLanguageIdentifier: "vi",
        contentType: .interfaceText
      )
    )

    XCTAssertTrue(
      OCRBenchmarkMetrics.normalized(result.text).contains("Ưu đãi đặc biệt"),
      "expected same-row fragments to reflow, got \(result.text)"
    )
  }

  func testOCR_recognizesReadmeSupportedLanguageSamples() async throws {
    let cases: [(language: String, visionLanguage: String, text: String)] = [
      ("en", "en-US", "Copy text"),
      ("vi", "vi-VT", "Chính xác"),
      ("zh-Hans", "zh-Hans", "复制文本"),
      ("zh-Hant", "zh-Hant", "複製文字"),
      ("es", "es-ES", "Texto rápido"),
      ("ja", "ja-JP", "設定画面"),
      ("ko", "ko-KR", "설정 화면"),
      ("ru", "ru-RU", "Точные заметки"),
      ("fr", "fr-FR", "Texte précis"),
      ("de", "de-DE", "Überschriften"),
    ]
    let supportedLanguages = try supportedVisionLanguages()

    for testCase in cases {
      try XCTSkipIf(
        !supportedLanguages.contains(testCase.visionLanguage),
        "Vision OCR language \(testCase.visionLanguage) unavailable"
      )

      let result = try await OCRService.shared.recognizeWithVision(
        OCRRequest(
          image: OCRTestImageRenderer.renderImage(text: testCase.text),
          preferredLanguageIdentifier: testCase.language,
          contentType: .interfaceText
        )
      )

      XCTAssertTrue(
        OCRBenchmarkMetrics.normalized(result.text).contains(testCase.text),
        "\(testCase.language): expected \(testCase.text), got \(result.text)"
      )
    }
  }

  func testDense4KScreenshot_keepsEveryMeasurementInReadingOrder() async throws {
    guard #available(macOS 15, *) else { throw XCTSkip("Requires the Swift Vision request") }
    try XCTSkipUnless(supportedVisionLanguages().contains("zh-Hans"), "Vision Simplified Chinese OCR unavailable")

    // Reproduce #847 with a different value in each row so duplicates cannot hide missing lines.
    let measurements = (1...32).map { "\(120 + 7 * $0)ms" }
    let rows = measurements.enumerated().map { index, value in
      "第 \(index + 1) 项压测指标：macOS 27.2.1 APFS 快照与 Apple Vision 端侧模型在高分辨率 4K 画面下延迟对比 "
        + "Latency=\(value), CER=0.\(index + 1)%"
    }
    let request = try OCRRequest(
      image: OCRTestImageRenderer.render4KDocument(rows: rows),
      preferredLanguageIdentifier: "en"
    )
    let result = try await OCRService(fastHelper: nil).recognizeWithVision(request)
    XCTAssertTrue(result.text.contains("快照"), "A numbers-only fallback must not hide lost Chinese text")
    var remaining = result.text.filter { !$0.isWhitespace }[...]
    for value in measurements {
      let match = try XCTUnwrap(remaining.range(of: value), "Missing or misplaced measurement \(value)")
      remaining = remaining[match.upperBound...]
    }
  }

  func testMixed4KScreenshot_keepsHangulWithChineseSystemPreference() async throws {
    guard #available(macOS 15, *) else { throw XCTSkip("Requires the Swift Vision request") }
    let supported = try supportedVisionLanguages()
    try XCTSkipUnless(supported.isSuperset(of: ["zh-Hans", "zh-Hant", "ja-JP", "ko-KR"]))

    let rows = [
      "简体中文 屏幕截图 account A102", "繁體中文 螢幕截圖 account B203",
      "日本語 スクリーンショット account C304", "한국어 스크린샷 테스트 account D405", "English Test account E506"
    ]
    let request = try OCRRequest(
      image: OCRTestImageRenderer.render4KDocument(rows: rows),
      preferredLanguageIdentifier: "en"
    )
    let service = OCRService(systemLanguages: ["zh-Hans", "en-US"])
    let result = try await service.recognizeWithVision(request)
    for sample in ["简体中文", "繁體中文", "日本語", "한국어", "English"] {
      XCTAssertTrue(result.text.contains(sample), "Missing text for \(sample)")
    }
  }

  func testSimplifiedChineseOCR_recognizesVerticalStreetSignText() async throws {
    try XCTSkipIf(!supportedVisionLanguages().contains("zh-Hans"), "Vision Simplified Chinese OCR unavailable")

    let result = try await OCRService.shared.recognizeWithVision(
      OCRRequest(
        image: OCRTestImageRenderer.renderVerticalCJKImage(text: "龙沄路"),
        preferredLanguageIdentifier: "zh-Hans",
        contentType: .interfaceText
      )
    )

    XCTAssertTrue(
      normalizedForCJKRegression(result.text).contains("龙沄路"),
      "expected vertical Chinese text to be recognized in reading order, got \(result.text)"
    )
  }

  private func supportedVisionLanguages() throws -> Set<String> {
    try Set(VNRecognizeTextRequest().supportedRecognitionLanguages())
  }

  private func normalizedForDiacriticRegression(_ text: String) -> String {
    OCRBenchmarkMetrics.normalized(text).filter { !$0.isWhitespace }
  }

  private func normalizedForCJKRegression(_ text: String) -> String {
    OCRBenchmarkMetrics.normalized(text).filter { !$0.isWhitespace }
  }
}
