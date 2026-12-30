//
//  VisionOCRRoutingTests.swift
//  SnapzyTests
//

@testable import Snapzy
import XCTest

/// Exercise routing without loading Vision models or depending on the host's language settings.
@MainActor
final class VisionOCRRoutingTests: XCTestCase {
  func testEnglishInterface_keepsAutomaticDetectionAndAddsDistinctSystemLanguages() throws {
    let request = try makeRequest("en-GB")
    let profile = VisionOCRProfile.resolve(
      for: request, systemLanguages: ["zh-TW", "en-US", "ko-KR", "zh-Hant-HK", "ja", "zh", "zh-Hans"]
    )

    XCTAssertEqual(profile.recognitionLanguages, ["en-US", "zh-Hant", "ko-KR", "ja-JP", "zh-Hans"])
    XCTAssertTrue(profile.automaticallyDetectsLanguage)
    let automatic = VisionOCRProfile.resolve(for: request, systemLanguages: ["de-CH", "kok-IN", "en"])
    XCTAssertTrue(automatic.recognitionLanguages.isEmpty)
    XCTAssertTrue(automatic.automaticallyDetectsLanguage)
  }

  func testSystemLanguages_doNotOverrideExplicitProfilesOrCode() throws {
    let preferences = ["ko-KR", "zh-Hans"]
    let japanese = try VisionOCRProfile.resolve(for: makeRequest("ja"), systemLanguages: preferences)
    let code = try VisionOCRProfile.resolve(for: makeRequest("en", .code), systemLanguages: preferences)

    XCTAssertEqual(japanese.recognitionLanguages, ["ja-JP", "en-US"])
    XCTAssertFalse(japanese.automaticallyDetectsLanguage)
    XCTAssertEqual(code.recognitionLanguages, ["en-US"])
    XCTAssertFalse(code.usesLanguageCorrection)
  }

  func testSwiftRequest_onlyForAccurateRecognitionAt4KOrLarger() throws {
    let configuration = try VisionOCRProfile.resolve(for: makeRequest("en")).recognitionConfiguration

    XCTAssertTrue(configuration.prefersSwiftRequest(width: 3840, height: 2160))
    XCTAssertTrue(configuration.prefersSwiftRequest(width: 2160, height: 3840))
    XCTAssertTrue(configuration.prefersSwiftRequest(width: 5120, height: 2880))
    XCTAssertFalse(configuration.prefersSwiftRequest(width: 2560, height: 1440))
    XCTAssertFalse(configuration.fastFallback.prefersSwiftRequest(width: 3840, height: 2160))
  }

  private func makeRequest(_ language: String, _ type: OCRContentType = .interfaceText) throws -> OCRRequest {
    let image = try XCTUnwrap(TestImageFactory.solidColor(width: 8, height: 8))
    return OCRRequest(image: image, preferredLanguageIdentifier: language, contentType: type)
  }
}
