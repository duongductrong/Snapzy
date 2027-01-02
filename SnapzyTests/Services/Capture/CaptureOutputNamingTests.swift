//
//  CaptureOutputNamingTests.swift
//  SnapzyTests
//
//  Unit tests for CaptureOutputNaming filename generation and sanitization.
//

import XCTest
@testable import Snapzy

final class CaptureOutputNamingTests: XCTestCase {

  // Fixed date: 2026-01-15 21:30:45.123 UTC
  private let fixedDate = Date(timeIntervalSince1970: 1_768_512_645.123)
  private var tempDirectory: URL!
  private var defaults: UserDefaults!

  override func setUp() {
    super.setUp()
    tempDirectory = FileManager.default.temporaryDirectory
      .appendingPathComponent("SnapzyTests_CaptureOutputNaming_\(UUID().uuidString)", isDirectory: true)
    try? FileManager.default.createDirectory(at: tempDirectory, withIntermediateDirectories: true)
    defaults = UserDefaultsFactory.make()
  }

  override func tearDown() {
    if let tempDirectory {
      try? FileManager.default.removeItem(at: tempDirectory)
    }
    super.tearDown()
  }

  // MARK: - resolveBaseName with custom name

  func testResolveBaseName_withCustomName_returnsSanitizedName() {
    let result = CaptureOutputNaming.resolveBaseName(
      customName: "My Screenshot",
      kind: .screenshot,
      date: fixedDate,
      defaults: defaults
    )
    XCTAssertEqual(result, "My Screenshot")
  }

  func testResolveBaseName_withNilCustomName_fallsBackToTemplate() {
    let result = CaptureOutputNaming.resolveBaseName(
      customName: nil,
      kind: .screenshot,
      date: fixedDate,
      defaults: defaults
    )
    // Default template: "Snapzy_{datetime}_{ms}"
    XCTAssertTrue(result.hasPrefix("Snapzy_"), "Expected template-based name, got: \(result)")
    XCTAssertTrue(result.contains("_"), "Expected datetime separators")
  }

  func testResolveBaseName_withEmptyCustomName_fallsBackToTemplate() {
    let result = CaptureOutputNaming.resolveBaseName(
      customName: "",
      kind: .screenshot,
      date: fixedDate,
      defaults: defaults
    )
    XCTAssertTrue(result.hasPrefix("Snapzy_"), "Expected template-based name, got: \(result)")
  }

  func testResolveBaseName_withWhitespaceOnlyCustomName_fallsBackToTemplate() {
    let result = CaptureOutputNaming.resolveBaseName(
      customName: "   ",
      kind: .screenshot,
      date: fixedDate,
      defaults: defaults
    )
    XCTAssertTrue(result.hasPrefix("Snapzy_"))
  }

  // MARK: - Template Token Expansion

  @MainActor
  func testEditedTemplateWritesPreviewedFileAndKeepsExistingCapture() async throws {
    let kind = CaptureOutputKind.screenshot
    let template = "Shots/{year}-{month}-{day}-{hour}-{minute}-{second}-screenshot"
    let displayed = CaptureTemplateFields.attributed(template)
    defaults.set(CaptureTemplateFields.template(from: displayed), forKey: kind.templatePreferenceKey)
    defaults.set(true, forKey: kind.utcKey)
    let date = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-12-25T19:55:40Z"))
    let name = CaptureOutputNaming.resolveBaseName(customName: nil, kind: kind, date: date, defaults: defaults)
    let image = try XCTUnwrap(TestImageFactory.solidColor(width: 2, height: 2))
    for suffix in ["", "_2"] {
      let result = await ScreenCaptureManager.shared.saveProcessedImage(
        image, to: tempDirectory, fileName: name, format: .png, emitCompletion: false
      )
      guard case let .success(url) = result else { return XCTFail("Save failed: \(result)") }
      let expected = tempDirectory.appendingPathComponent("Shots/2026-12-25-19-55-40-screenshot\(suffix).png")
      XCTAssertEqual(url.standardizedFileURL, expected.standardizedFileURL)
      XCTAssertTrue(FileManager.default.fileExists(atPath: expected.path))
    }
  }

  func testIndividualComponentsAndPreviewMatchSavedName() throws {
    let date = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-12-25T19:55:40Z"))
    let template = "{year}-{month}-{day}-{hour}-{minute}-{second}-screenshot"
    let kind = CaptureOutputKind.screenshot
    defaults.set(template, forKey: kind.templatePreferenceKey)
    defaults.set(true, forKey: kind.utcKey)
    let result = CaptureOutputNaming.resolveBaseName(customName: nil, kind: kind, date: date, defaults: defaults)
    XCTAssertEqual(result, "2026-12-25-19-55-40-screenshot")
    XCTAssertEqual(result, CaptureOutputNaming.resolveTemplateBaseName(
      "{date}-{time}-{type}", kind: kind, date: date, options: .init(useUTC: true)
    ))
    let local = CaptureOutputNaming.tokenValues(
      kind: kind, date: date, context: .empty, timeZone: try XCTUnwrap(TimeZone(secondsFromGMT: 6 * 3600))
    )
    XCTAssertEqual(local["{date}"], "2026-12-26")
    XCTAssertEqual(local["{hour}"], "01")
    XCTAssertFalse(try XCTUnwrap(local["{weekday}"]).isEmpty)
    XCTAssertFalse(try XCTUnwrap(local["{ampm}"]).isEmpty)
  }

  func testNumberIsReservedOnlyForGeneratedNamesAndOncePerCapture() {
    let kind = CaptureOutputKind.screenshot
    for output in CaptureOutputKind.allCases {
      defaults.set("{counter}-{counter}", forKey: output.templatePreferenceKey)
    }
    func generate(_ output: CaptureOutputKind, name: String? = nil) -> String {
      CaptureOutputNaming.resolveBaseName(customName: name, kind: output, defaults: defaults)
    }
    XCTAssertEqual(generate(kind, name: "Custom"), "Custom")
    XCTAssertEqual(generate(kind), "1-1")
    XCTAssertEqual(generate(.recording), "1-1")
    XCTAssertEqual(CaptureOutputNaming.resolveTemplateBaseName(
      "{counter}", kind: kind, counter: kind.nextNumber(in: defaults)
    ), "2")
    XCTAssertEqual(generate(kind), "2-2")
    defaults.set("{random}-{random}", forKey: kind.templatePreferenceKey)
    let parts = generate(kind).split(separator: "-")
    XCTAssertEqual(parts.count, 2)
    XCTAssertEqual(parts.first?.count, 6)
    XCTAssertEqual(parts.first, parts.last)
    XCTAssertEqual(kind.nextNumber(in: defaults), 3)
  }

  func testOptionalRemovalPreservesSafeFoldersAndLiteralWindowTitles() {
    let template = "../Shots/../{windowTitle}/a:b?c-{unknown}.png"
    let context = CaptureContext(appName: "Safari", windowTitle: "a/b{day}")
    XCTAssertEqual(CaptureOutputNaming.resolveTemplateBaseName(
      template, kind: .screenshot, context: context
    ), "Shots/a-b{day}/a_b_c-{unknown}")
    XCTAssertEqual(CaptureOutputNaming.resolveTemplateBaseName(
      template, kind: .screenshot, context: context, options: .init(removeInvalidCharacters: true)
    ), "Shots/a-b{day}/abc-{unknown}")
  }

  func testResolveBaseName_typeToken_screenshot() {
    defaults.set("{type}_capture", forKey: PreferencesKeys.screenshotFileNameTemplate)

    let result = CaptureOutputNaming.resolveBaseName(
      customName: nil,
      kind: .screenshot,
      date: fixedDate,
      defaults: defaults
    )
    XCTAssertEqual(result, "screenshot_capture")
  }

  func testResolveBaseName_typeToken_recording() {
    defaults.set("{type}_file", forKey: PreferencesKeys.recordingFileNameTemplate)

    let result = CaptureOutputNaming.resolveBaseName(
      customName: nil,
      kind: .recording,
      date: fixedDate,
      defaults: defaults
    )
    XCTAssertEqual(result, "recording_file")
  }

  func testResolveBaseName_datetimeToken() {
    defaults.set("Snap_{datetime}", forKey: PreferencesKeys.screenshotFileNameTemplate)

    let result = CaptureOutputNaming.resolveBaseName(
      customName: nil,
      kind: .screenshot,
      date: fixedDate,
      defaults: defaults
    )

    // datetime format: yyyy-MM-dd_HH-mm-ss
    // Verify it contains a date-like pattern
    let datePattern = #"\d{4}-\d{2}-\d{2}_\d{2}-\d{2}-\d{2}"#
    XCTAssertNotNil(
      result.range(of: datePattern, options: .regularExpression),
      "Expected datetime pattern in: \(result)"
    )
  }

  func testResolveBaseName_msToken() {
    defaults.set("file_{ms}", forKey: PreferencesKeys.screenshotFileNameTemplate)

    let result = CaptureOutputNaming.resolveBaseName(
      customName: nil,
      kind: .screenshot,
      date: fixedDate,
      defaults: defaults
    )

    // ms token should be 3 digits
    let msPattern = #"file_\d{3}"#
    XCTAssertNotNil(
      result.range(of: msPattern, options: .regularExpression),
      "Expected ms pattern in: \(result)"
    )
  }

  func testResolveBaseName_timestampToken() {
    defaults.set("ts_{timestamp}", forKey: PreferencesKeys.screenshotFileNameTemplate)

    let result = CaptureOutputNaming.resolveBaseName(
      customName: nil,
      kind: .screenshot,
      date: fixedDate,
      defaults: defaults
    )

    let expected = "ts_\(Int(fixedDate.timeIntervalSince1970))"
    XCTAssertEqual(result, expected)
  }

  func testResolveBaseName_yearMonthDayTokens() {
    defaults.set("{year}/{month}/{day}/shot", forKey: PreferencesKeys.screenshotFileNameTemplate)
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = .current
    let localDate = calendar.date(from: DateComponents(
      year: 2026,
      month: 1,
      day: 15,
      hour: 14,
      minute: 30,
      second: 45
    ))!

    let result = CaptureOutputNaming.resolveBaseName(
      customName: nil,
      kind: .screenshot,
      date: localDate,
      defaults: defaults
    )

    XCTAssertEqual(result, "2026/01/15/shot")
  }

  func testResolveBaseName_yearShortTokens() {
    defaults.set("{year}/{yearShort}/{year_short}/{yy}/shot", forKey: PreferencesKeys.screenshotFileNameTemplate)
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = .current
    let localDate = calendar.date(from: DateComponents(
      year: 2026,
      month: 1,
      day: 15,
      hour: 14,
      minute: 30,
      second: 45
    ))!

    let result = CaptureOutputNaming.resolveBaseName(
      customName: nil,
      kind: .screenshot,
      date: localDate,
      defaults: defaults
    )

    XCTAssertEqual(result, "2026/26/26/26/shot")
  }

  func testResolveBaseName_monthNameTokens() {
    defaults.set(
      "{year}/{monthName}/{monthShort}/{month_name}/{month_short}/shot",
      forKey: PreferencesKeys.screenshotFileNameTemplate
    )
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = .current
    let localDate = calendar.date(from: DateComponents(
      year: 2026,
      month: 1,
      day: 15,
      hour: 14,
      minute: 30,
      second: 45
    ))!
    let monthName = CaptureOutputNaming.resolveBaseName(
      customName: Self.format(localDate, style: "MMMM"),
      kind: .screenshot,
      date: localDate,
      defaults: defaults
    )
    let monthShort = CaptureOutputNaming.resolveBaseName(
      customName: Self.format(localDate, style: "MMM"),
      kind: .screenshot,
      date: localDate,
      defaults: defaults
    )

    let result = CaptureOutputNaming.resolveBaseName(
      customName: nil,
      kind: .screenshot,
      date: localDate,
      defaults: defaults
    )

    XCTAssertEqual(result, "2026/\(monthName)/\(monthShort)/\(monthName)/\(monthShort)/shot")
  }

  func testResolveBaseName_templateWithSlash_returnsRelativeSubpath() {
    defaults.set("{type}/{timestamp}/shot_{ms}", forKey: PreferencesKeys.screenshotFileNameTemplate)

    let result = CaptureOutputNaming.resolveBaseName(
      customName: nil,
      kind: .screenshot,
      date: fixedDate,
      defaults: defaults
    )

    XCTAssertEqual(result, "screenshot/\(Int(fixedDate.timeIntervalSince1970))/shot_123")
  }

  func testResolveTemplateBaseName_returnsPreviewSubpath() {
    let result = CaptureOutputNaming.resolveTemplateBaseName(
      "Shots/{timestamp}/Snapzy_{ms}",
      kind: .screenshot,
      date: fixedDate
    )

    XCTAssertEqual(result, "Shots/\(Int(fixedDate.timeIntervalSince1970))/Snapzy_123")
  }

  /// Mirror of the production formatter in `CaptureOutputNaming`: Gregorian
  /// calendar so the year is Gregorian, locale left to the system so expected
  /// month names track what production emits on the machine running the tests.
  private static func format(_ date: Date, style: String) -> String {
    let formatter = DateFormatter()
    formatter.calendar = Calendar(identifier: .gregorian)
    formatter.dateFormat = style
    return formatter.string(from: date)
  }

  // MARK: - Sanitization

  func testSanitize_slashCreatesSubpathAndInvalidFilenameCharactersUseUnderscore() {
    let result = CaptureOutputNaming.resolveBaseName(
      customName: "file/with\\bad:chars?test",
      kind: .screenshot,
      date: fixedDate,
      defaults: defaults
    )
    XCTAssertEqual(result, "file/with_bad_chars_test")
    XCTAssertTrue(result.contains("/"))
    XCTAssertFalse(result.contains("\\"))
    XCTAssertFalse(result.contains(":"))
    XCTAssertFalse(result.contains("?"))
  }

  func testSanitize_pathTraversalComponents_areDropped() {
    let result = CaptureOutputNaming.resolveBaseName(
      customName: "../Shots//./2026:May/final.png",
      kind: .screenshot,
      date: fixedDate,
      defaults: defaults
    )
    XCTAssertEqual(result, "Shots/2026_May/final")
    XCTAssertFalse(result.contains(".."))
  }

  func testSanitize_consecutiveUnderscores_collapsed() {
    let result = CaptureOutputNaming.resolveBaseName(
      customName: "file___name",
      kind: .screenshot,
      date: fixedDate,
      defaults: defaults
    )
    XCTAssertFalse(result.contains("___"))
    XCTAssertTrue(result.contains("_"))
  }

  func testSanitize_knownExtension_stripped() {
    let result = CaptureOutputNaming.resolveBaseName(
      customName: "myfile.png",
      kind: .screenshot,
      date: fixedDate,
      defaults: defaults
    )
    XCTAssertEqual(result, "myfile")
  }

  func testSanitize_knownExtension_jpegStripped() {
    let result = CaptureOutputNaming.resolveBaseName(
      customName: "capture.jpeg",
      kind: .screenshot,
      date: fixedDate,
      defaults: defaults
    )
    XCTAssertEqual(result, "capture")
  }

  func testSanitize_knownExtension_strippedFromLeafOnly() {
    let result = CaptureOutputNaming.resolveBaseName(
      customName: "Screenshots.png/capture.jpeg",
      kind: .screenshot,
      date: fixedDate,
      defaults: defaults
    )
    XCTAssertEqual(result, "Screenshots.png/capture")
  }

  func testSanitize_unknownExtension_preserved() {
    let result = CaptureOutputNaming.resolveBaseName(
      customName: "document.pdf",
      kind: .screenshot,
      date: fixedDate,
      defaults: defaults
    )
    XCTAssertEqual(result, "document.pdf")
  }

  func testSanitize_trimmingDotsAndSpaces() {
    let result = CaptureOutputNaming.resolveBaseName(
      customName: "  .file. ",
      kind: .screenshot,
      date: fixedDate,
      defaults: defaults
    )
    XCTAssertEqual(result, "file")
  }

  // MARK: - makeUniqueFileURL

  func testMakeUniqueFileURL_noCollision_returnsBaseURL() {
    let result = CaptureOutputNaming.makeUniqueFileURL(
      in: tempDirectory,
      baseName: "test_capture",
      fileExtension: "png"
    )
    XCTAssertEqual(result.lastPathComponent, "test_capture.png")
  }

  func testMakeUniqueFileURL_withCollision_appendsSuffix() throws {
    // Create first file
    let firstFile = tempDirectory.appendingPathComponent("test_capture.png")
    try Data("test".utf8).write(to: firstFile)

    let result = CaptureOutputNaming.makeUniqueFileURL(
      in: tempDirectory,
      baseName: "test_capture",
      fileExtension: "png"
    )
    XCTAssertEqual(result.lastPathComponent, "test_capture_2.png")
  }

  func testMakeUniqueFileURL_withMultipleCollisions_incrementsSuffix() throws {
    // Create first two files
    try Data("test".utf8).write(to: tempDirectory.appendingPathComponent("shot.png"))
    try Data("test".utf8).write(to: tempDirectory.appendingPathComponent("shot_2.png"))

    let result = CaptureOutputNaming.makeUniqueFileURL(
      in: tempDirectory,
      baseName: "shot",
      fileExtension: "png"
    )
    XCTAssertEqual(result.lastPathComponent, "shot_3.png")
  }

  func testMakeUniqueFileURL_withNestedBaseName_returnsSubfolderURL() {
    let result = CaptureOutputNaming.makeUniqueFileURL(
      in: tempDirectory,
      baseName: "Shots/May/shot",
      fileExtension: "png"
    )

    let expected = tempDirectory
      .appendingPathComponent("Shots/May/shot.png")
    XCTAssertEqual(result.path, expected.path)
  }

  func testMakeUniqueFileURL_withNestedCollision_appendsSuffixToLeaf() throws {
    let nestedDirectory = tempDirectory
      .appendingPathComponent("Shots/May", isDirectory: true)
    try FileManager.default.createDirectory(at: nestedDirectory, withIntermediateDirectories: true)
    try Data("test".utf8).write(to: nestedDirectory.appendingPathComponent("shot.png"))
    try Data("test".utf8).write(to: nestedDirectory.appendingPathComponent("shot_2.png"))

    let result = CaptureOutputNaming.makeUniqueFileURL(
      in: tempDirectory,
      baseName: "Shots/May/shot",
      fileExtension: "png"
    )

    XCTAssertEqual(result.lastPathComponent, "shot_3.png")
    XCTAssertEqual(result.deletingLastPathComponent().lastPathComponent, "May")
  }

  @MainActor
  func testSaveProcessedImage_withNestedFileName_createsParentDirectory() async throws {
    let image = try XCTUnwrap(TestImageFactory.solidColor(width: 2, height: 2))
    let baseName = CaptureOutputNaming.resolveBaseName(
      customName: "Runtime/Subfolder/shot",
      kind: .screenshot,
      date: fixedDate,
      defaults: defaults
    )

    let result = await ScreenCaptureManager.shared.saveProcessedImage(
      image,
      to: tempDirectory,
      fileName: baseName,
      format: .png
    )

    guard case .success(let url) = result else {
      XCTFail("Expected nested screenshot save to succeed, got \(result)")
      return
    }

    let expectedURL = tempDirectory.appendingPathComponent("Runtime/Subfolder/shot.png")
    XCTAssertEqual(url.path, expectedURL.path)
    XCTAssertTrue(FileManager.default.fileExists(atPath: expectedURL.path))
  }

  @MainActor
  func testSaveProcessedImage_withCustomFileName_marksFileAsScreenCapture() async throws {
    let image = try XCTUnwrap(TestImageFactory.solidColor(width: 2, height: 2))
    let result = await ScreenCaptureManager.shared.saveProcessedImage(
      image,
      to: tempDirectory,
      fileName: "Project Notes",
      format: .png,
      emitCompletion: false
    )
    guard case .success(let url) = result else {
      return XCTFail("Expected screenshot save to succeed, got \(result)")
    }

    let data = try XCTUnwrap(ScreenshotMarker.read(at: url), "Missing marker on \(url.lastPathComponent)")
    let value = try PropertyListSerialization.propertyList(from: data, format: nil)
    XCTAssertEqual(CFGetTypeID(value as AnyObject), CFBooleanGetTypeID())
    XCTAssertEqual(value as? Bool, true)
    let leftovers = try FileManager.default.contentsOfDirectory(atPath: tempDirectory.path).filter { $0.hasPrefix(".snapzy-") }
    XCTAssertEqual(leftovers, [], "The hidden temporary file must be renamed into place")
  }

  @MainActor
  func testSaveProcessedImage_whenNameIsTaken_neverOverwrites() async throws {
    let image = try XCTUnwrap(TestImageFactory.solidColor(width: 2, height: 2))
    let existing = tempDirectory.appendingPathComponent("Taken.png")
    try Data("keep".utf8).write(to: existing)

    let result = await ScreenCaptureManager.shared.saveProcessedImage(
      image,
      to: tempDirectory,
      fileName: "Taken",
      format: .png,
      emitCompletion: false
    )
    guard case .success(let url) = result else {
      return XCTFail("Expected screenshot save to succeed, got \(result)")
    }

    XCTAssertNotEqual(url.standardizedFileURL, existing.standardizedFileURL)
    XCTAssertEqual(try Data(contentsOf: existing), Data("keep".utf8))
    XCTAssertNotNil(ScreenshotMarker.read(at: url))
  }

  // MARK: - resolvedTemplate

  func testResolvedTemplate_withSavedValue_returnsSavedValue() {
    defaults.set("Custom_{date}", forKey: PreferencesKeys.screenshotFileNameTemplate)

    let result = CaptureOutputNaming.resolvedTemplate(for: .screenshot, defaults: defaults)
    XCTAssertEqual(result, "Custom_{date}")
  }

  func testResolvedTemplate_withEmptyValue_returnsDefault() {
    defaults.set("", forKey: PreferencesKeys.screenshotFileNameTemplate)

    let result = CaptureOutputNaming.resolvedTemplate(for: .screenshot, defaults: defaults)
    XCTAssertEqual(result, CaptureOutputKind.screenshot.defaultTemplate)
  }

  func testResolvedTemplate_withMissingKey_returnsDefault() {
    defaults.removeObject(forKey: PreferencesKeys.screenshotFileNameTemplate)

    let result = CaptureOutputNaming.resolvedTemplate(for: .screenshot, defaults: defaults)
    XCTAssertEqual(result, CaptureOutputKind.screenshot.defaultTemplate)
  }

  func testFreshProfileUsesOneTemplateWithTheActualCaptureType() {
    CaptureOutputNaming.migrateTemplateMode(in: defaults)
    XCTAssertFalse(CaptureOutputNaming.usesSeparateRecordingTemplate(defaults: defaults))
    XCTAssertEqual(CaptureOutputNaming.resolvedTemplate(for: .recording, defaults: defaults),
                   CaptureOutputKind.screenshot.defaultTemplate)
    defaults.set("{date}-{time}-{type}", forKey: PreferencesKeys.screenshotFileNameTemplate)
    defaults.set(true, forKey: CaptureOutputKind.screenshot.utcKey)
    CaptureOutputNaming.migrateTemplateMode(in: defaults)
    for kind in CaptureOutputKind.allCases {
      let name = CaptureOutputNaming.resolveBaseName(customName: nil, kind: kind, date: fixedDate, defaults: defaults)
      XCTAssertEqual(name, "2026-01-15-21-30-45-\(kind.typeTokenValue)")
    }
  }

  func testUpgradePreservesImplicitRecordingDefaultWhenOnlyScreenshotsWereCustomized() {
    defaults.set("Images/{date}-screenshot", forKey: PreferencesKeys.screenshotFileNameTemplate)
    CaptureOutputNaming.migrateTemplateMode(in: defaults)
    XCTAssertTrue(CaptureOutputNaming.usesSeparateRecordingTemplate(defaults: defaults))
    XCTAssertEqual(
      CaptureOutputNaming.resolvedTemplate(for: .recording, defaults: defaults),
      CaptureOutputKind.recording.defaultTemplate
    )

    defaults.set(false, forKey: PreferencesKeys.separateRecordingFileName)
    CaptureOutputNaming.migrateTemplateMode(in: defaults)
    XCTAssertEqual(
      CaptureOutputNaming.resolvedTemplate(for: .recording, defaults: defaults),
      "Images/{date}-screenshot"
    )
  }

  func testOnlyTemplateSeparatorsCanIntroduceSubfolders() {
    let context = CaptureContext(appName: "Tools/Images", windowTitle: "Folder/Tab {type}")
    let result = CaptureOutputNaming.resolveTemplateBaseName(
      "{type}/{appName}-{windowTitle}", kind: .recording, context: context
    )
    XCTAssertEqual(result, "recording/Tools-Images-Folder-Tab {type}")
    XCTAssertEqual(
      CaptureOutputNaming.tokenValues(kind: .recording, date: fixedDate, context: context)["{appName}"],
      "Tools/Images"
    )
  }

  func testDisabledOverrideFollowsSharedEditsAndRestoresRecordingOptions() {
    defaults.set("Shared?:{type}", forKey: PreferencesKeys.screenshotFileNameTemplate)
    defaults.set("Movie?:{type}", forKey: PreferencesKeys.recordingFileNameTemplate)
    defaults.set(true, forKey: CaptureOutputKind.screenshot.removeInvalidKey)
    func recording() -> String {
      CaptureOutputNaming.resolveBaseName(customName: nil, kind: .recording, defaults: defaults)
    }
    XCTAssertTrue(CaptureOutputNaming.usesSeparateRecordingTemplate(defaults: defaults))
    XCTAssertEqual(recording(), "Movie_recording")
    defaults.set(false, forKey: PreferencesKeys.separateRecordingFileName)
    XCTAssertEqual(recording(), "Sharedrecording")
    defaults.set("New-{type}", forKey: PreferencesKeys.screenshotFileNameTemplate)
    XCTAssertEqual(recording(), "New-recording")
    defaults.set(true, forKey: PreferencesKeys.separateRecordingFileName)
    XCTAssertEqual(recording(), "Movie_recording")
    XCTAssertEqual(CaptureOutputNaming.resolveBaseName(customName: nil, kind: .screenshot, defaults: defaults),
                   "New-screenshot")
  }

  func testLegacyEqualTemplatesShareUnlessOptionsDiffer() {
    for kind in CaptureOutputKind.allCases {
      defaults.set("Same", forKey: kind.templatePreferenceKey)
    }
    XCTAssertFalse(CaptureOutputNaming.usesSeparateRecordingTemplate(defaults: defaults))
    defaults.set(true, forKey: CaptureOutputKind.recording.utcKey)
    XCTAssertTrue(CaptureOutputNaming.usesSeparateRecordingTemplate(defaults: defaults))
  }

  // MARK: - CaptureOutputKind Properties

  func testCaptureOutputKind_defaultTemplates() {
    XCTAssertEqual(CaptureOutputKind.screenshot.defaultTemplate, "Snapzy_{datetime}_{ms}")
    XCTAssertEqual(CaptureOutputKind.recording.defaultTemplate, "Snapzy_Recording_{datetime}")
  }

  func testCaptureOutputKind_typeTokenValues() {
    XCTAssertEqual(CaptureOutputKind.screenshot.typeTokenValue, "screenshot")
    XCTAssertEqual(CaptureOutputKind.recording.typeTokenValue, "recording")
  }

  // MARK: - Fallback Name

  func testResolveBaseName_invalidTemplate_usesFallbackName() {
    // Template that resolves to empty after sanitization
    defaults.set("...", forKey: PreferencesKeys.screenshotFileNameTemplate)

    let result = CaptureOutputNaming.resolveBaseName(
      customName: nil,
      kind: .screenshot,
      date: fixedDate,
      defaults: defaults
    )

    // Fallback format: "Snapzy_{yyyy-MM-dd_HH-mm-ss-SSS}" — also pin the Gregorian
    // year so the fallback path (which routes through `format`) is covered too.
    XCTAssertTrue(result.hasPrefix("Snapzy_2026"), "Expected fallback name with Gregorian year 2026, got: \(result)")
  }

  // MARK: - App Name Tokens

  func testResolveBaseName_appNameTokens() {
    defaults.set("App_{appName}", forKey: PreferencesKeys.screenshotFileNameTemplate)
    let context = CaptureContext(appName: "Safari", windowTitle: nil)

    let result = CaptureOutputNaming.resolveBaseName(
      customName: nil,
      kind: .screenshot,
      date: fixedDate,
      context: context,
      defaults: defaults
    )
    XCTAssertEqual(result, "App_Safari")
  }

  func testResolveBaseName_appNameTokens_aliases() {
    defaults.set("App_{app_name}", forKey: PreferencesKeys.screenshotFileNameTemplate)
    let context = CaptureContext(appName: "Finder", windowTitle: nil)

    let result = CaptureOutputNaming.resolveBaseName(
      customName: nil,
      kind: .screenshot,
      date: fixedDate,
      context: context,
      defaults: defaults
    )
    XCTAssertEqual(result, "App_Finder")
  }

  func testResolveBaseName_appNameTokens_missing() {
    defaults.set("App_{appName}", forKey: PreferencesKeys.screenshotFileNameTemplate)
    let context = CaptureContext(appName: nil, windowTitle: nil)

    let result = CaptureOutputNaming.resolveBaseName(
      customName: nil,
      kind: .screenshot,
      date: fixedDate,
      context: context,
      defaults: defaults
    )
    // When appName is missing, it should resolve to empty string
    // Resulting in App_
    XCTAssertEqual(result, "App_")
  }

  // MARK: - Locale / Gregorian Calendar

  /// Regression test for the system-calendar locale bug: a `DateFormatter` that
  /// adopts the user's locale renders the Buddhist year under a Thai (`th_TH`)
  /// locale (e.g. 2569 for the Gregorian year 2026). Snapzy must always emit the
  /// Gregorian year in filenames regardless of the user's system calendar.
  ///
  /// Note: the process locale cannot be swapped at runtime (`Locale.current` is
  /// cached for the XCTest host process), so this test cannot deterministically
  /// fail pre-fix on a Gregorian CI runner. Instead it (1) proves the Buddhist
  /// calendar actually shifts the year for the reference date, and (2) pins the
  /// Gregorian contract for Snapzy's output. It WILL fail on a Buddhist-locale
  /// machine if the Gregorian calendar override on the internal formatter is
  /// reverted.
  func testYearToken_alwaysGregorian_notBuddhistCalendarYear() {
    var gregorian = Calendar(identifier: .gregorian)
    gregorian.timeZone = TimeZone(secondsFromGMT: 0)!
    let date = gregorian.date(from: DateComponents(year: 2026, month: 1, day: 15))!

    // Premise guard (not a regression guard): under a Thai (Buddhist) locale the
    // bare `yyyy` year differs from the Gregorian year for this date. This only
    // protects the test's assumption against future Foundation locale-data drift;
    // it cannot detect a fix regression on its own (see the note above).
    let buddhist = DateFormatter()
    buddhist.locale = Locale(identifier: "th_TH")
    buddhist.dateFormat = "yyyy"
    let buddhistYear = buddhist.string(from: date)
    let gregorianYear = String(gregorian.component(.year, from: date))
    XCTAssertNotEqual(
      buddhistYear, gregorianYear,
      "Precondition: th_TH must render a Buddhist year (\(buddhistYear)) that differs " +
      "from the Gregorian year (\(gregorianYear)) for this date."
    )

    defaults.set("{year}", forKey: PreferencesKeys.screenshotFileNameTemplate)

    let result = CaptureOutputNaming.resolveBaseName(
      customName: nil,
      kind: .screenshot,
      date: date,
      defaults: defaults
    )

    XCTAssertEqual(
      result, "2026",
      "Filename year must be Gregorian (2026), not the Buddhist year (\(buddhistYear))."
    )
  }

  /// End-to-end guard over the default screenshot template: the generated name
  /// must start with the Gregorian year, never a Buddhist-calendar year, even on
  /// systems whose calendar is non-Gregorian.
  ///
  /// Same runtime-locale caveat as `testYearToken_alwaysGregorian_notBuddhistCalendarYear`:
  /// this cannot deterministically fail pre-fix on a Gregorian CI runner (the
  /// process locale is cached), but it pins the Gregorian contract and will fail
  /// on a Buddhist-locale machine if the Gregorian calendar override is reverted.
  func testDefaultTemplate_startsGregorianYear_notBuddhistYear() {
    var gregorian = Calendar(identifier: .gregorian)
    gregorian.timeZone = TimeZone(secondsFromGMT: 0)!
    let date = gregorian.date(from: DateComponents(year: 2026, month: 1, day: 15))!

    // Reference: Buddhist year for this date.
    let buddhist = DateFormatter()
    buddhist.locale = Locale(identifier: "th_TH")
    buddhist.dateFormat = "yyyy"
    let buddhistYear = buddhist.string(from: date)

    // Default template: "Snapzy_{datetime}_{ms}"
    let result = CaptureOutputNaming.resolveBaseName(
      customName: nil,
      kind: .screenshot,
      date: date,
      defaults: defaults
    )

    XCTAssertTrue(result.hasPrefix("Snapzy_2026-"), "Default name must start with Gregorian year, got: \(result)")
    XCTAssertFalse(
      result.hasPrefix("Snapzy_\(buddhistYear)-"),
      "Default name must not use the Buddhist year \(buddhistYear), got: \(result)"
    )
  }

  /// Pins the narrower contract of the calendar-only fix: a Gregorian calendar
  /// keeps the year Gregorian under non-Gregorian system calendars while the
  /// locale stays untouched, so `{monthName}`/`{monthShort}` remain localized.
  ///
  /// The production formatter is private and adopts the process locale, which
  /// XCTest cannot swap at runtime, so this test rebuilds the production
  /// configuration (`DateFormatter` + `Calendar(identifier: .gregorian)`) with
  /// an explicit `th_TH` locale — the harshest case, where the bare formatter
  /// emits the Buddhist year — and asserts both halves of the contract.
  func testGregorianCalendarOverride_keepsLocalizedMonthNames() {
    var gregorian = Calendar(identifier: .gregorian)
    gregorian.timeZone = TimeZone(secondsFromGMT: 0)!
    let date = gregorian.date(from: DateComponents(year: 2026, month: 1, day: 15))!

    // Premise: without the calendar override a th_TH formatter emits the
    // Buddhist year, not the Gregorian one.
    let bare = DateFormatter()
    bare.locale = Locale(identifier: "th_TH")
    bare.dateFormat = "yyyy"
    let bareYear = bare.string(from: date)
    XCTAssertNotEqual(
      bareYear, "2026",
      "Precondition: th_TH must render the Buddhist year (\(bareYear)), not the Gregorian year."
    )

    // Production configuration with an explicit th_TH locale: Gregorian year
    // plus the localized (Thai) month name.
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "th_TH")
    formatter.calendar = Calendar(identifier: .gregorian)
    formatter.dateFormat = "yyyy MMMM"
    XCTAssertEqual(
      formatter.string(from: date), "2026 มกราคม",
      "Gregorian calendar + th_TH locale must yield the Gregorian year with the localized month name."
    )
  }
}
