//
//  CaptureQuickRenameTests.swift
//  SnapzyTests
//
//  After Capture "Quick Rename": with it on, Ask Where to Save shows a name
//  prompt instead of the Save panel and saves in the last-used folder,
//  never overwriting an existing file.
//

import AppKit
import XCTest
@testable import Snapzy

@MainActor
final class CaptureQuickRenameTests: XCTestCase {
  private var folder: URL!
  private var defaults: UserDefaults!

  override func setUp() async throws {
    folder = FileManager.default.temporaryDirectory
      .appendingPathComponent("QuickRenameTests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defaults = UserDefaultsFactory.make()
    defaults.set(true, forKey: CaptureSaveAsPrompter.quickRenameKey)
    defaults.set(folder.path, forKey: CaptureSaveAsPrompter.lastDirectoryKey(.screenshot))
  }

  override func tearDown() async throws {
    try? FileManager.default.removeItem(at: folder)
  }

  private func prompter(
    answer: CaptureQuickRenameResult,
    savePanel: (@MainActor (NSSavePanel) async -> URL?)? = nil
  ) -> CaptureSaveAsPrompter {
    CaptureSaveAsPrompter(
      fileAccess: SandboxFileAccessManager.shared,
      defaults: defaults,
      present: savePanel ?? { _ in
        XCTFail("Save panel not expected")
        return nil
      },
      presentQuickRename: { _, _ in answer }
    )
  }

  private var capture: URL { URL(fileURLWithPath: "/tmp/Snapzy 2026-12-16 at 10.00.00.png") }

  func testTypedNameSavesInLastFolder() async {
    let result = await prompter(answer: .save(baseName: "login bug")).chooseDestination(for: capture, type: .screenshot)
    XCTAssertEqual(result?.standardizedFileURL, folder.appendingPathComponent("login bug.png").standardizedFileURL)
  }

  func testTakenNameGetsSuffixInsteadOfOverwriting() async throws {
    try Data().write(to: folder.appendingPathComponent("login bug.png"))
    let result = await prompter(answer: .save(baseName: "login bug")).chooseDestination(for: capture, type: .screenshot)
    XCTAssertEqual(result?.lastPathComponent, "login bug_2.png")
  }

  func testEscapeKeepsGeneratedName() async {
    let result = await prompter(answer: .keepGeneratedName).chooseDestination(for: capture, type: .screenshot)
    XCTAssertEqual(result?.lastPathComponent, capture.lastPathComponent)
  }

  func testChooseFolderOpensSavePanelWithTypedName() async {
    var shownName: String?
    let chosen = folder.appendingPathComponent("elsewhere.png")
    let result = await prompter(answer: .chooseFolder(baseName: "draft"), savePanel: { panel in
      shownName = panel.nameFieldStringValue
      return chosen
    }).chooseDestination(for: capture, type: .screenshot)
    XCTAssertEqual(shownName, "draft.png")
    XCTAssertEqual(result, chosen)
  }

  func testOffUsesSavePanel() async {
    defaults.set(false, forKey: CaptureSaveAsPrompter.quickRenameKey)
    var shown = false
    let prompter = CaptureSaveAsPrompter(
      fileAccess: SandboxFileAccessManager.shared,
      defaults: defaults,
      present: { _ in shown = true; return nil },
      presentQuickRename: { _, _ in
        XCTFail("Quick Rename not expected")
        return .keepGeneratedName
      }
    )
    _ = await prompter.chooseDestination(for: capture, type: .screenshot)
    XCTAssertTrue(shown)
  }

  func testSanitizedBaseName() {
    XCTAssertEqual(CaptureSaveAsPrompter.sanitizedBaseName("shot.PNG", fileExtension: "png"), "shot")
    XCTAssertEqual(CaptureSaveAsPrompter.sanitizedBaseName(" a/b:c ", fileExtension: "png"), "a-b-c")
    XCTAssertEqual(CaptureSaveAsPrompter.sanitizedBaseName(".hidden", fileExtension: "png"), "hidden")
    XCTAssertEqual(CaptureSaveAsPrompter.sanitizedBaseName("   ", fileExtension: "png"), "Untitled")
  }
}
