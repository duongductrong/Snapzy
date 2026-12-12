//
//  VideoEditorFontSecurityTests.swift
//  SnapzyTests
//
//  Font supply safety: no bundled fonts, catalog pinning rules, content validation,
//  redirect and license refusal on download, launch-time SHA-256 re-verification,
//  orphan directories never loaded, invalid imports rejected, and caption style sync.
//

import Foundation
@testable import Snapzy
import XCTest

@MainActor
final class VideoEditorFontSecurityTests: XCTestCase {
  private var root: URL!
  private var registeredIds: [String] = []

  override func setUp() {
    super.setUp()
    MockOFLFontURLProtocol.reset()
    root = FileManager.default.temporaryDirectory
      .appendingPathComponent("SnapzyTests_FontSecurity_\(UUID().uuidString)", isDirectory: true)
    try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
  }

  override func tearDown() {
    for registeredId in registeredIds {
      VideoEditorFontResolver.unregisterFamily(registeredId)
      VideoEditorOFLFontInstaller.clearIntegrityFailure(registeredId)
    }
    registeredIds = []
    MockOFLFontURLProtocol.reset()
    try? FileManager.default.removeItem(at: root)
    super.tearDown()
  }

  private func makeManager() -> VideoEditorFontManager {
    VideoEditorFontManager(storageRootURL: root, urlSessionConfiguration: MockOFLFontURLProtocol.sessionConfiguration())
  }

  private func newId(_ prefix: String = "test-ofl") -> String {
    let id = "\(prefix)-\(UUID().uuidString.prefix(8).lowercased())"
    registeredIds.append(id)
    return id
  }

  // MARK: - No bundled fonts

  func testAppBundleShipsNoFontFilesAndNoAppFontsPath() throws {
    let bundleURL = Bundle.main.bundleURL
    XCTAssertEqual(bundleURL.pathExtension, "app", "Tests must run hosted in the app bundle")
    let fontExtensions: Set<String> = ["ttf", "otf", "ttc", "woff", "woff2", "dfont"]
    let enumerator = try XCTUnwrap(FileManager.default.enumerator(at: bundleURL, includingPropertiesForKeys: nil))
    let bundledFonts = enumerator.compactMap { $0 as? URL }
      .filter { fontExtensions.contains($0.pathExtension.lowercased()) }
    XCTAssertEqual(bundledFonts.map(\.lastPathComponent), [], "Snapzy must not bundle font files")
    XCTAssertNil(Bundle.main.object(forInfoDictionaryKey: "ATSApplicationFontsPath"))
  }

  // MARK: - Catalog pinning rules

  func testCatalogEntriesArePinnedSafeAndUnique() throws {
    let catalog = VideoEditorFontManager.curatedCatalog
    XCTAssertEqual(Set(catalog.map(\.id)).count, catalog.count, "Duplicate catalog ids")
    XCTAssertTrue(VideoEditorFontManager.pinnedGoogleFontsBaseURL
      .contains("/\(VideoEditorFontManager.pinnedGoogleFontsCommit)/"))
    XCTAssertTrue(L10n.VideoEditor.fontSourceAttribution
      .contains(String(VideoEditorFontManager.pinnedGoogleFontsCommit.prefix(8))))
    let idPattern = try NSRegularExpression(pattern: "^[a-z0-9]+(-[a-z0-9]+)*$")
    for family in catalog {
      let range = NSRange(family.id.startIndex..., in: family.id)
      XCTAssertNotNil(idPattern.firstMatch(in: family.id, range: range), family.id)
      XCTAssertFalse(family.id.hasPrefix("custom-") || family.id.hasPrefix("installed:") || family.id == "system")
      for asset in family.files + [family.licenseAsset] {
        let url = try XCTUnwrap(asset.downloadURL)
        XCTAssertTrue(VideoEditorOFLFontInstaller.isAllowedSource(url), url.absoluteString)
        XCTAssertTrue(url.absoluteString.hasPrefix(VideoEditorFontManager.pinnedGoogleFontsBaseURL))
        XCTAssertEqual(url.lastPathComponent, asset.fileName, "Stored name must equal the upstream file name")
        XCTAssertFalse(asset.fileName.contains("/") || asset.fileName.contains(".."))
        XCTAssertEqual(asset.sha256.count, 64)
        XCTAssertEqual(asset.sha256, asset.sha256.lowercased())
      }
      XCTAssertEqual(family.licenseAsset.fileName, "OFL.txt")
      XCTAssertTrue(family.files.allSatisfy { ["ttf", "otf"].contains(($0.fileName as NSString).pathExtension) })
    }
  }

  // MARK: - Content validation

  func testValidatorAcceptsRealFontsAndRejectsDisguisedOrBrokenFiles() throws {
    let ttf = try VideoEditorFontFixtures.systemTrueTypeData()
    XCTAssertNoThrow(try VideoEditorFontFileValidator.validateFont(ttf, fileName: "Real.ttf"))

    let png = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A] + Array(repeating: 0, count: 64))
    XCTAssertThrowsError(try VideoEditorFontFileValidator.validateFont(png, fileName: "Fake.ttf")) {
      XCTAssertEqual($0 as? VideoEditorFontFileValidator.ValidationError, .unsupportedContainer(fileName: "Fake.ttf"))
    }
    XCTAssertThrowsError(try VideoEditorFontFileValidator.validateFont(Data("wOF2xxxxxxxx".utf8), fileName: "Web.ttf"))
    XCTAssertThrowsError(try VideoEditorFontFileValidator.validateFont(ttf, fileName: "Real.ttc")) {
      XCTAssertEqual($0 as? VideoEditorFontFileValidator.ValidationError, .extensionMismatch(fileName: "Real.ttc"))
    }
    let truncated = Data(Array("OTTO".utf8) + Array(repeating: 0xFF, count: 32))
    XCTAssertThrowsError(try VideoEditorFontFileValidator.validateFont(truncated, fileName: "Broken.otf")) {
      XCTAssertEqual($0 as? VideoEditorFontFileValidator.ValidationError, .unparsable(fileName: "Broken.otf"))
    }

    XCTAssertTrue(VideoEditorFontFileValidator.isOFL11License(Data(VideoEditorFontFixtures.oflLicenseText.utf8)))
    XCTAssertTrue(VideoEditorFontFileValidator
      .isOFL11License(Data("SIL OPEN FONT LICENSE\nVersion 1.1 - 26 February 2007".utf8)))
    XCTAssertFalse(VideoEditorFontFileValidator.isOFL11License(Data("Apache License, Version 2.0".utf8)))
    XCTAssertFalse(VideoEditorFontFileValidator.isOFL11License(Data("SIL Open Font License, Version 1.0".utf8)))
  }

  // MARK: - Download refusals

  func testDownloadRefusesRedirectOffPinnedHost() async throws {
    let fontData = try VideoEditorFontFixtures.systemTrueTypeData()
    let license = Data(VideoEditorFontFixtures.oflLicenseText.utf8)
    let family = VideoEditorFontFixtures.family(id: newId(), fontData: fontData, licenseData: license)
    MockOFLFontURLProtocol.redirector = { _ in URL(string: "https://evil.example.com/font.ttf") }
    MockOFLFontURLProtocol.serve { _ in fontData }

    let manager = makeManager()
    do {
      try await manager.downloadCatalogFont(family)
      XCTFail("Expected disallowedHost")
    } catch let error as VideoEditorFontDownloadError {
      XCTAssertEqual(error, .disallowedHost("evil.example.com"))
    }
    XCTAssertFalse(MockOFLFontURLProtocol.recordedURLs.contains { $0.host == "evil.example.com" })
    XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent(family.id).path))
  }

  func testDownloadRejectsNonOFLLicenseAndNonFontBytesEvenWhenHashesMatch() async throws {
    let fontData = try VideoEditorFontFixtures.systemTrueTypeData()
    let apache = Data("Apache License, Version 2.0".utf8)
    let manager = makeManager()

    let wrongLicense = VideoEditorFontFixtures.family(id: newId(), fontData: fontData, licenseData: apache)
    MockOFLFontURLProtocol.serve { $0.lastPathComponent == "OFL.txt" ? apache : fontData }
    do {
      try await manager.downloadCatalogFont(wrongLicense)
      XCTFail("Expected licenseNotOFL")
    } catch let error as VideoEditorFontFileValidator.ValidationError {
      XCTAssertEqual(error, .licenseNotOFL(fileName: "OFL.txt"))
    }
    XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent(wrongLicense.id).path))

    let license = Data(VideoEditorFontFixtures.oflLicenseText.utf8)
    let script = Data("#!/bin/sh\necho pwned\n".utf8)
    let notAFont = VideoEditorFontFixtures.family(id: newId(), fontData: script, licenseData: license)
    MockOFLFontURLProtocol.serve { $0.lastPathComponent == "OFL.txt" ? license : script }
    do {
      try await manager.downloadCatalogFont(notAFont)
      XCTFail("Expected unsupportedContainer")
    } catch let error as VideoEditorFontFileValidator.ValidationError {
      XCTAssertEqual(error, .unsupportedContainer(fileName: "TestFamily-Regular.ttf"))
    }
    XCTAssertFalse(VideoEditorFontResolver.isFamilyRegistered(notAFont.id))
  }

  // MARK: - Launch-time integrity

  func testLaunchVerificationRegistersIntactFamilyAndRemovesTamperedOne() async throws {
    let fontData = try VideoEditorFontFixtures.systemTrueTypeData()
    let license = Data(VideoEditorFontFixtures.oflLicenseText.utf8)
    let family = VideoEditorFontFixtures.family(id: newId(), fontData: fontData, licenseData: license)
    MockOFLFontURLProtocol.serve { $0.lastPathComponent == "OFL.txt" ? license : fontData }
    try await makeManager().downloadCatalogFont(family)

    VideoEditorFontResolver.unregisterFamily(family.id)
    XCTAssertEqual(VideoEditorOFLFontInstaller.registerVerifiedCatalogFonts(under: root, catalog: [family]), [])
    XCTAssertTrue(VideoEditorFontResolver.isFamilyRegistered(family.id))

    // Flip one byte in the stored font, as corruption or tampering would.
    let fontURL = root.appendingPathComponent(family.id).appendingPathComponent("TestFamily-Regular.ttf")
    var bytes = try Data(contentsOf: fontURL)
    bytes[bytes.count / 2] ^= 0xFF
    try bytes.write(to: fontURL)
    VideoEditorFontResolver.unregisterFamily(family.id)

    XCTAssertEqual(
      VideoEditorOFLFontInstaller.registerVerifiedCatalogFonts(under: root, catalog: [family]),
      [family.id]
    )
    XCTAssertFalse(VideoEditorFontResolver.isFamilyRegistered(family.id))
    XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent(family.id).path))
    XCTAssertTrue(VideoEditorOFLFontInstaller.integrityFailures().contains(family.id))
  }

  func testUnknownDirectoriesInFontStorageAreNeverRegistered() throws {
    let orphanId = newId("orphan")
    let dir = root.appendingPathComponent(orphanId, isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    try VideoEditorFontFixtures.systemTrueTypeData().write(to: dir.appendingPathComponent("Dropped.ttf"))

    let manager = makeManager()
    XCTAssertFalse(VideoEditorFontResolver.isFamilyRegistered(orphanId))
    XCTAssertFalse(manager.isFontAvailable(orphanId))
  }

  // MARK: - Local import

  func testImportRejectsFileThatIsNotAFontAndLeavesNothingBehind() async throws {
    let source = root.appendingPathComponent("Source", isDirectory: true)
    try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
    let fake = source.appendingPathComponent("Totally Real.ttf")
    try Data([0x89, 0x50, 0x4E, 0x47] + Array(repeating: 0, count: 128)).write(to: fake)

    let manager = makeManager()
    let imported = await manager.importFontFilesAsync(from: [fake])
    XCTAssertNil(imported)
    XCTAssertNotNil(manager.lastErrorMessage)
    let leftovers = try FileManager.default.contentsOfDirectory(atPath: root.path).filter { $0.hasPrefix("custom-") }
    XCTAssertEqual(leftovers, [])
  }

  // MARK: - Caption style sync

  func testCaptionSettingsWeightBoldItalicStayInSync() {
    var s = VideoEditorCaptionSettings()
    s.apply(preset: .velvetSerif)
    XCTAssertTrue(s.resolvedItalic)
    s.setItalic(false)
    XCTAssertFalse(s.resolvedItalic)
    XCTAssertFalse(s.fontFamily.isIntrinsicItalic)

    // (weight, bold, italic) -> expected (resolvedWeight, isBold, resolvedItalic)
    let cases: [(Int, Bool?, Bool, Int, Bool, Bool)] = [
      (400, nil, false, 400, false, false),
      (600, nil, true, 600, false, true),
      (700, nil, false, 700, true, false),
      (900, nil, true, 900, true, true),
      (600, true, false, 700, true, false),
      (900, false, false, 500, false, false),
      (400, true, true, 700, true, true),
      (800, false, true, 500, false, true),
    ]
    for (weight, bold, italic, expectedWeight, expectedBold, expectedItalic) in cases {
      var settings = VideoEditorCaptionSettings()
      settings.setFontWeight(weight)
      if let bold { settings.setBold(bold) }
      settings.setItalic(italic)
      let label = "weight \(weight) bold \(String(describing: bold)) italic \(italic)"
      XCTAssertEqual(settings.resolvedWeight, expectedWeight, label)
      XCTAssertEqual(settings.isBold, expectedBold, label)
      XCTAssertEqual(settings.resolvedItalic, expectedItalic, label)
      XCTAssertEqual(settings.fontFamily.isIntrinsicItalic, expectedItalic, label)
    }
  }
}
