//
//  AfterCaptureAskSaveLocationTests.swift
//  SnapzyTests
//
//  After Capture "Ask where to save" (#822): a flag on the default
//  automation's capture spec, exclusive with Save, kept across matrix edits,
//  downgrade-safe in JSON and TOML.
//

import XCTest
@testable import Snapzy

@MainActor
final class AfterCaptureAskSaveLocationTests: XCTestCase {
  private var suiteName: String!
  private var defaults: UserDefaults!

  override func setUpWithError() throws {
    try super.setUpWithError()
    suiteName = "AfterCaptureAskSaveLocationTests.\(UUID().uuidString)"
    defaults = UserDefaults(suiteName: suiteName)
  }

  override func tearDownWithError() throws {
    defaults.removePersistentDomain(forName: suiteName)
    try super.tearDownWithError()
  }

  private func simpleDefault(_ type: CaptureType = .screenshot) -> Automation {
    AutomationSystemDefault.make(for: type, matrix: AutomationSystemDefault.defaultMatrix(for: type))
  }

  // MARK: - Spec invariant

  func testSpecKeepsAskAndSaveExclusive() {
    var spec = AutomationCaptureSpec(mode: .area, saveToExportDirectory: true, askSaveLocation: true)
    XCTAssertTrue(spec.askSaveLocation)
    XCTAssertFalse(spec.saveToExportDirectory, "Ask wins when both are requested")

    spec.saveToExportDirectory = true
    XCTAssertTrue(spec.saveToExportDirectory)
    XCTAssertFalse(spec.askSaveLocation, "Turning Save on turns Ask off")

    spec.askSaveLocation = true
    XCTAssertFalse(spec.saveToExportDirectory, "Turning Ask on turns Save off")

    spec.askSaveLocation = false
    XCTAssertFalse(spec.saveToExportDirectory, "Turning Ask off never turns Save on")
  }

  // MARK: - JSON

  func testSourceJSONWritesTheKeyOnlyWhenOn() throws {
    let off = AutomationSource.capture(AutomationCaptureSpec(mode: .area, saveToExportDirectory: true))
    let offJSON = try XCTUnwrap(String(data: JSONEncoder().encode(off), encoding: .utf8))
    XCTAssertFalse(offJSON.contains("askSaveLocation"), "Existing data stays unchanged")

    let on = AutomationSource.capture(AutomationCaptureSpec(mode: .area, saveToExportDirectory: false, askSaveLocation: true))
    let decoded = try JSONDecoder().decode(AutomationSource.self, from: JSONEncoder().encode(on))
    XCTAssertEqual(decoded, on)
  }

  func testSourceJSONWithoutTheKeyDecodesAsOffAndConflictDecodesAsAsk() throws {
    let legacy = #"{"kind":"capture","mode":"area","saveToExportDirectory":true}"#
    let legacySource = try JSONDecoder().decode(AutomationSource.self, from: Data(legacy.utf8))
    XCTAssertEqual(legacySource, .capture(AutomationCaptureSpec(mode: .area, saveToExportDirectory: true)))

    let conflict = #"{"kind":"capture","mode":"area","saveToExportDirectory":true,"askSaveLocation":true}"#
    let conflictSource = try JSONDecoder().decode(AutomationSource.self, from: Data(conflict.utf8))
    guard case .capture(let spec) = conflictSource else { return XCTFail("Expected a capture source") }
    XCTAssertTrue(spec.askSaveLocation)
    XCTAssertFalse(spec.saveToExportDirectory)
  }

  // MARK: - Default automation

  func testAskKeepsASimplePipelineSimpleAndTheSaveCellOff() {
    let base = simpleDefault()
    let asked = AutomationSystemDefault.settingAskSaveLocation(true, in: base)

    XCTAssertFalse(asked.isCustomizedSystemDefault)
    XCTAssertEqual(asked.steps, base.steps, "Steps untouched")
    XCTAssertEqual(AutomationSystemDefault.lenientMatrix(asked, type: .screenshot)[.save], false)
    XCTAssertEqual(AutomationSystemDefault.project(asked, type: .screenshot)?[.save], false)
  }

  func testMatrixEditsKeepAskUntilSaveTurnsOn() {
    let asked = AutomationSystemDefault.settingAskSaveLocation(true, in: simpleDefault())

    let annotate = AutomationSystemDefault.setting(.openAnnotate, to: true, in: asked, type: .screenshot)
    XCTAssertEqual(annotate.captureSpec?.askSaveLocation, true, "Other cells keep Ask")

    let saved = AutomationSystemDefault.setting(.save, to: true, in: annotate, type: .screenshot)
    XCTAssertEqual(saved.captureSpec?.askSaveLocation, false)
    XCTAssertEqual(saved.captureSpec?.saveToExportDirectory, true)
  }

  func testSaveOnACustomPipelineTurnsAskOff() {
    var custom = AutomationSystemDefault.settingAskSaveLocation(true, in: simpleDefault())
    custom.steps.append(AutomationStep(.notify))
    XCTAssertTrue(custom.isCustomizedSystemDefault)

    let saved = AutomationSystemDefault.setting(.save, to: true, in: custom, type: .screenshot)
    XCTAssertEqual(saved.captureSpec?.askSaveLocation, false)
    XCTAssertEqual(saved.captureSpec?.saveToExportDirectory, true)
  }

  func testResetToSimpleKeepsAsk() {
    let store = AutomationStore(defaults: defaults)
    store.setAskSaveLocation(true, for: .recording)
    var custom = store.defaultAutomation(for: .recording)
    custom.steps.append(AutomationStep(.notify))
    store.replaceSystemDefaults([custom])

    store.resetDefaultAutomation(for: .recording)

    XCTAssertTrue(store.isAskSaveLocationEnabled(for: .recording))
    XCTAssertFalse(store.defaultAutomation(for: .recording).isCustomizedSystemDefault)
  }

  // MARK: - Store and matrix mirror

  func testStoreTurnsSaveOffInTheMirrorAndSaveTurnsAskOff() {
    let preferences = PreferencesManager(defaults: defaults)
    let store = AutomationStore(defaults: defaults, matrix: { preferences.storedMatrix(for: $0) })
    store.onSystemDefaultChanged = { preferences.adoptDefaultAutomationMatrix($1, for: $0) }
    preferences.defaultAutomationWriter = { store.setDefaultMatrixAction($0, for: $1, enabled: $2) }
    XCTAssertTrue(preferences.isActionEnabled(.save, for: .screenshot))

    store.setAskSaveLocation(true, for: .screenshot)

    XCTAssertTrue(store.isAskSaveLocationEnabled(for: .screenshot))
    XCTAssertFalse(store.isAskSaveLocationEnabled(for: .recording), "Per capture type")
    XCTAssertFalse(preferences.isActionEnabled(.save, for: .screenshot), "Temp-vs-export readers see Save off")
    // Downgrade path: the legacy key holds Save off, so an older build saves to temp.
    XCTAssertFalse(PreferencesManager(defaults: defaults).isActionEnabled(.save, for: .screenshot))
    XCTAssertTrue(AutomationStore(defaults: defaults).isAskSaveLocationEnabled(for: .screenshot), "Persisted")

    preferences.setAction(.save, for: .screenshot, enabled: true)

    XCTAssertFalse(store.isAskSaveLocationEnabled(for: .screenshot))
    XCTAssertTrue(preferences.isActionEnabled(.save, for: .screenshot))
  }

  func testTurningAskOffLeavesSaveOff() {
    let store = AutomationStore(defaults: defaults)
    store.setAskSaveLocation(true, for: .screenshot)
    store.setAskSaveLocation(false, for: .screenshot)

    XCTAssertFalse(store.isAskSaveLocationEnabled(for: .screenshot))
    XCTAssertEqual(store.defaultAutomation(for: .screenshot).captureSpec?.saveToExportDirectory, false)
  }

  // MARK: - TOML

  func testAutomationsCodecRoundTripsAskOnACustomDefault() throws {
    var custom = AutomationSystemDefault.settingAskSaveLocation(true, in: simpleDefault(.recording))
    custom.steps.append(AutomationStep(.notify))

    var writer = SimpleTOMLWriter()
    SnapzyConfigurationAutomationsCodec.write([custom], to: &writer)
    XCTAssertTrue(writer.output.contains("ask_save_location = true"))
    let result = SnapzyConfigurationAutomationsCodec.parse(try SimpleTOMLParser.parse(writer.output), storedAutomation: { _ in nil })

    let imported = try XCTUnwrap(result.automations?.first)
    XCTAssertEqual(imported.captureSpec?.askSaveLocation, true)
    XCTAssertEqual(imported.captureSpec?.saveToExportDirectory, false)
  }

  func testAutomationsCodecExplicitSaveWithoutAskKeyTurnsAskOff() throws {
    var custom = AutomationSystemDefault.settingAskSaveLocation(true, in: simpleDefault())
    custom.steps.append(AutomationStep(.notify))
    var writer = SimpleTOMLWriter()
    SnapzyConfigurationAutomationsCodec.write([custom], to: &writer)
    let edited = writer.output
      .replacingOccurrences(of: "ask_save_location = true\n", with: "")
      .replacingOccurrences(of: "save_to_export = false", with: "save_to_export = true")

    let result = SnapzyConfigurationAutomationsCodec.parse(try SimpleTOMLParser.parse(edited), storedAutomation: { _ in nil })

    let imported = try XCTUnwrap(result.automations?.first)
    XCTAssertEqual(imported.captureSpec?.saveToExportDirectory, true, "Edited key wins over the data field")
    XCTAssertEqual(imported.captureSpec?.askSaveLocation, false)
  }

  func testAutomationsCodecDeletedAskKeyTurnsAskOff() throws {
    var custom = AutomationSystemDefault.settingAskSaveLocation(true, in: simpleDefault())
    custom.steps.append(AutomationStep(.notify))
    var writer = SimpleTOMLWriter()
    SnapzyConfigurationAutomationsCodec.write([custom], to: &writer)
    let edited = writer.output.replacingOccurrences(of: "ask_save_location = true\n", with: "")

    let result = SnapzyConfigurationAutomationsCodec.parse(try SimpleTOMLParser.parse(edited), storedAutomation: { _ in nil })

    let imported = try XCTUnwrap(result.automations?.first)
    XCTAssertEqual(imported.captureSpec?.askSaveLocation, false, "Deleting the line turns Ask off despite `data`")
    XCTAssertEqual(imported.captureSpec?.saveToExportDirectory, false)
  }

  func testImporterReportsANonBooleanAskOnce() {
    let source = """
    schema_version = 1

    [capture.after.screenshot]
    ask_save_as = "yes"
    """

    let issues = SnapzyConfigurationImporter.validateTOML(source, defaults: defaults)

    XCTAssertEqual(issues.filter { $0.message.contains("ask_save_as") }.count, 1, "\(issues.map(\.message))")
  }

  func testImporterWarnsWhenSaveAndAskAreBothOn() {
    let source = """
    schema_version = 1

    [capture.after.screenshot]
    save = true
    ask_save_as = true
    """

    let issues = SnapzyConfigurationImporter.validateTOML(source, defaults: defaults)

    XCTAssertTrue(
      issues.contains { $0.message.contains("ask_save_as") && $0.message.contains("capture.after.screenshot") },
      "\(issues.map(\.message))"
    )
  }

  func testDefaultDocumentListsAskOff() {
    XCTAssertTrue(SnapzyConfigurationDefaultDocument.toml().contains("ask_save_as = false"))
  }
}
