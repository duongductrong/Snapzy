//
//  PostCaptureAskSaveLocationTests.swift
//  SnapzyTests
//
//  After Capture "Ask where to save" (#822): the Save panel runs before the
//  default automation, which then sees the final path; cancel or a failed
//  move keeps the temp file. Handler tests use a fake panel and a temp store
//  rooted in a test folder; the `moveTempCapture` test uses a uniquely named
//  subfolder of the real captures folder (that is what `isTempFile` checks)
//  and removes it.
//

import AppKit
import XCTest
@testable import Snapzy

@MainActor
private final class FakeSaveAsPrompter: CaptureSaveAsPrompting {
  var destination: URL?
  var folder: URL?
  private(set) var destinationRequests: [URL] = []
  private(set) var folderRequests: [Int] = []
  private(set) var rememberedDirectories: [(directory: URL, type: CaptureType)] = []

  nonisolated deinit {}

  func chooseDestination(for url: URL, type: CaptureType) async -> URL? {
    destinationRequests.append(url)
    return destination
  }

  func chooseFolder(forCount count: Int, type: CaptureType) async -> URL? {
    folderRequests.append(count)
    return folder
  }

  func rememberDirectory(_ directory: URL, for type: CaptureType) {
    rememberedDirectories.append((directory, type))
  }
}

@MainActor
private final class FolderTempCaptures: TempCaptureMoving {
  let root: URL
  var failMoves = false

  init(root: URL) { self.root = root }

  nonisolated deinit {}

  func isTempFile(_ url: URL) -> Bool {
    url.standardizedFileURL.path.hasPrefix(root.standardizedFileURL.path + "/")
  }

  func moveTempCapture(_ tempURL: URL, to destinationURL: URL, replacingExisting: Bool) throws {
    if failMoves { throw CocoaError(.fileWriteNoPermission) }
    if replacingExisting, FileManager.default.fileExists(atPath: destinationURL.path) {
      try FileManager.default.removeItem(at: destinationURL)
    }
    try FileManager.default.moveItem(at: tempURL, to: destinationURL)
  }
}

@MainActor
final class PostCaptureAskSaveLocationTests: XCTestCase {
  private var directory: URL!
  private var tempRoot: URL!
  private var chosenFolder: URL!
  private var defaults: UserDefaults!
  private var prompter: FakeSaveAsPrompter!
  private var tempCaptures: FolderTempCaptures!
  private var quickAccess: FakeQuickAccessManager!

  override func setUp() async throws {
    try await super.setUp()
    directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("PostCaptureAskSaveLocationTests-\(UUID().uuidString)", isDirectory: true)
    tempRoot = directory.appendingPathComponent("Temp", isDirectory: true)
    chosenFolder = directory.appendingPathComponent("Receipts", isDirectory: true)
    try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: chosenFolder, withIntermediateDirectories: true)
    defaults = UserDefaultsFactory.make()
    prompter = FakeSaveAsPrompter()
    tempCaptures = FolderTempCaptures(root: tempRoot)
    quickAccess = FakeQuickAccessManager()
  }

  override func tearDown() async throws {
    try? FileManager.default.removeItem(at: directory)
    try await super.tearDown()
  }

  private func makeHandler(ask: Bool) -> PostCaptureActionHandler {
    let preferences = PreferencesManager(defaults: defaults)
    return PostCaptureActionHandler(
      preferences: preferences,
      quickAccess: quickAccess,
      fileAccess: SandboxFileAccessManager.shared,
      screenshotPresetAutoApplier: ScreenshotPresetAutoApplier(presetStore: AnnotateCanvasPresetStore(defaults: defaults)),
      defaultAutomation: { type in
        // Quick Access only: no clipboard writes from tests.
        let matrix: [AfterCaptureAction: Bool] = [.save: false, .copyFile: false, .showQuickAccess: true, .openAnnotate: false]
        let automation = AutomationSystemDefault.make(for: type, matrix: matrix)
        return AutomationSystemDefault.settingAskSaveLocation(ask, in: automation)
      },
      saveAsPrompter: prompter,
      tempCaptures: tempCaptures
    )
  }

  private func makeTempScreenshot(_ name: String = "Snapzy_shot.png") throws -> URL {
    let url = tempRoot.appendingPathComponent(name)
    let image = try XCTUnwrap(TestImageFactory.solidColor(width: 4, height: 4))
    try XCTUnwrap(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])).write(to: url)
    return url
  }

  func testCopyPathKeepsExplicitDestinationsAndStagesOnlyForTheSavePanel() throws {
    let staged = tempRoot.appendingPathComponent("Staged", isDirectory: true)
    let prompt = makeHandler(ask: true)
    let direct = makeHandler(ask: false)
    XCTAssertEqual(prompt.directoryForCopyingPath(staged), staged)
    XCTAssertEqual(direct.directoryForCopyingPath(staged), SandboxFileAccessManager.shared.resolvedExportDirectoryURL())
    XCTAssertEqual(direct.directoryForCopyingPath(chosenFolder), chosenFolder)
    XCTAssertEqual(prompt.directoryForCopyingPath(chosenFolder), chosenFolder)
  }

  func testCopyPathUsesOnlyTheFinalPathAfterThePipeline() async throws {
    let temp = try makeTempScreenshot()
    let destination = chosenFolder.appendingPathComponent("Résumé #1 50%.png")
    prompter.destination = destination
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    board.setString("previous", forType: .string)
    let handler = makeHandler(ask: true)
    var calls = 0
    await handler.handleScreenshotCapture(url: temp) { url in
      calls += 1
      XCTAssertEqual(self.quickAccess.addedScreenshots, [destination])
      XCTAssertEqual(url, destination)
      XCTAssertTrue(ClipboardHelper.copyFilePath(url, to: board))
    }
    XCTAssertEqual(calls, 1)
    XCTAssertEqual(board.string(forType: .string), destination.path)
    XCTAssertEqual(board.pasteboardItems?.first?.types, [.string])
    XCTAssertEqual(board.pasteboardItems?.count, 1)
  }

  func testCopyPathSkipsCancelledOrFailedMovesAndInvalidURLs() async throws {
    let temp = try makeTempScreenshot()
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    board.setString("previous", forType: .string)
    let handler = makeHandler(ask: true)
    await handler.handleScreenshotCapture(url: temp) { _ in XCTFail("Save cancelled") }
    prompter.destination = chosenFolder.appendingPathComponent("capture.png")
    tempCaptures.failMoves = true
    await handler.handleScreenshotCapture(url: temp) { _ in XCTFail("Move failed") }
    XCTAssertFalse(ClipboardHelper.copyFilePath(chosenFolder, to: board))
    XCTAssertFalse(ClipboardHelper.copyFilePath(try XCTUnwrap(prompter.destination), to: board))
    let link = try XCTUnwrap(URL(string: "https://example.com/capture.png"))
    XCTAssertFalse(ClipboardHelper.copyFilePath(link, to: board))
    XCTAssertEqual(board.string(forType: .string), "previous")
  }

  func testConfirmMovesBeforeTheDefaultAutomationRuns() async throws {
    let temp = try makeTempScreenshot()
    let destination = chosenFolder.appendingPathComponent("receipt-coffee.png")
    prompter.destination = destination

    await makeHandler(ask: true).handleScreenshotCapture(url: temp)

    XCTAssertEqual(prompter.destinationRequests, [temp])
    XCTAssertTrue(FileManager.default.fileExists(atPath: destination.path))
    XCTAssertFalse(FileManager.default.fileExists(atPath: temp.path))
    XCTAssertEqual(quickAccess.addedScreenshots, [destination], "Steps run on the final path")
    XCTAssertEqual(prompter.rememberedDirectories.map(\.directory), [chosenFolder])
    XCTAssertEqual(prompter.rememberedDirectories.map(\.type), [.screenshot])
  }

  func testConfirmReplacesAnExistingFileTheUserChose() async throws {
    let temp = try makeTempScreenshot()
    let destination = chosenFolder.appendingPathComponent("same.png")
    try Data([1]).write(to: destination)
    prompter.destination = destination

    await makeHandler(ask: true).handleScreenshotCapture(url: temp)

    XCTAssertGreaterThan(try Data(contentsOf: destination).count, 1, "Replaced by the capture")
    XCTAssertEqual(quickAccess.addedScreenshots, [destination])
  }

  func testCancelKeepsTheTempCaptureAndRunsThePipeline() async throws {
    let temp = try makeTempScreenshot()
    prompter.destination = nil

    await makeHandler(ask: true).handleScreenshotCapture(url: temp)

    XCTAssertTrue(FileManager.default.fileExists(atPath: temp.path))
    XCTAssertEqual(quickAccess.addedScreenshots, [temp], "Never lost: the card shows the temp file")
    XCTAssertTrue(prompter.rememberedDirectories.isEmpty)
  }

  func testFailedMoveKeepsTheTempCapture() async throws {
    let temp = try makeTempScreenshot()
    prompter.destination = chosenFolder.appendingPathComponent("x.png")
    tempCaptures.failMoves = true

    await makeHandler(ask: true).handleScreenshotCapture(url: temp)

    XCTAssertTrue(FileManager.default.fileExists(atPath: temp.path))
    XCTAssertEqual(quickAccess.addedScreenshots, [temp])
    XCTAssertTrue(prompter.rememberedDirectories.isEmpty, "Failed destination is not remembered")
  }

  func testMissingTempFileNeverPrompts() async throws {
    let missing = tempRoot.appendingPathComponent("missing.png")

    await makeHandler(ask: true).handleScreenshotCapture(url: missing)

    XCTAssertTrue(prompter.destinationRequests.isEmpty)
  }

  func testAskOffNeverPrompts() async throws {
    let temp = try makeTempScreenshot()

    await makeHandler(ask: false).handleScreenshotCapture(url: temp)

    XCTAssertTrue(prompter.destinationRequests.isEmpty)
    XCTAssertEqual(quickAccess.addedScreenshots, [temp])
  }

  func testFileOutsideTempNeverPrompts() async throws {
    let saved = chosenFolder.appendingPathComponent("already-saved.png")
    try FileManager.default.moveItem(at: try makeTempScreenshot(), to: saved)

    await makeHandler(ask: true).handleScreenshotCapture(url: saved)

    XCTAssertTrue(prompter.destinationRequests.isEmpty)
  }

  func testDestinationInsideTempKeepsTheCaptureWithoutMoving() async throws {
    let temp = try makeTempScreenshot()
    prompter.destination = tempRoot.appendingPathComponent("renamed.png")

    await makeHandler(ask: true).handleScreenshotCapture(url: temp)

    XCTAssertTrue(FileManager.default.fileExists(atPath: temp.path), "Temp is not a save location")
    XCTAssertFalse(FileManager.default.fileExists(atPath: tempRoot.appendingPathComponent("renamed.png").path))
    XCTAssertEqual(quickAccess.addedScreenshots, [temp])
    XCTAssertTrue(prompter.rememberedDirectories.isEmpty, "Temp destination is not remembered")
  }

  func testSamePathKeepsTheCapture() async throws {
    let temp = try makeTempScreenshot()
    prompter.destination = temp

    await makeHandler(ask: true).handleScreenshotCapture(url: temp)

    XCTAssertTrue(FileManager.default.fileExists(atPath: temp.path))
    XCTAssertEqual(quickAccess.addedScreenshots, [temp])
  }

  func testBatchAsksOneFolderAndKeepsNames() async throws {
    let first = try makeTempScreenshot("Snapzy_display1.png")
    let second = try makeTempScreenshot("Snapzy_display2.png")
    try Data([1]).write(to: chosenFolder.appendingPathComponent("Snapzy_display1.png"))
    prompter.folder = chosenFolder

    await makeHandler(ask: true).handleScreenshotCaptures(urls: [first, second])

    XCTAssertEqual(prompter.folderRequests, [2])
    XCTAssertTrue(prompter.destinationRequests.isEmpty)
    let expected = [
      chosenFolder.appendingPathComponent("Snapzy_display1_2.png"),  // never overwrites in a batch
      chosenFolder.appendingPathComponent("Snapzy_display2.png"),
    ]
    XCTAssertEqual(quickAccess.addedScreenshots, expected)
    XCTAssertTrue(expected.allSatisfy { FileManager.default.fileExists(atPath: $0.path) })
  }

  func testVideoWithExistingCardUpdatesTheCardURL() async throws {
    let temp = tempRoot.appendingPathComponent("Snapzy_Recording.gif")
    try Data([0x47, 0x49, 0x46]).write(to: temp)
    let destination = chosenFolder.appendingPathComponent("demo.gif")
    prompter.destination = destination

    await makeHandler(ask: true).handleVideoCapture(url: temp, skipQuickAccess: true)

    XCTAssertEqual(quickAccess.replacedURLs.map(\.old), [temp])
    XCTAssertEqual(quickAccess.replacedURLs.map(\.new), [destination])
    XCTAssertTrue(quickAccess.addedVideos.isEmpty, "skipQuickAccess: no second card")
    XCTAssertTrue(FileManager.default.fileExists(atPath: destination.path))
  }
}

/// `TempCaptureManager.moveTempCapture`, extracted from `saveToExportLocation`.
@MainActor
final class TempCaptureManagerMoveTests: XCTestCase {
  func testMoveRefusesToOverwriteUnlessAsked() throws {
    let manager = TempCaptureManager(defaults: UserDefaultsFactory.make())
    let folder = manager.tempCaptureDirectory.appendingPathComponent("MoveTests-\(UUID().uuidString)", isDirectory: true)
    let destinationFolder = FileManager.default.temporaryDirectory
      .appendingPathComponent("TempCaptureManagerMoveTests-\(UUID().uuidString)", isDirectory: true)
    defer {
      try? FileManager.default.removeItem(at: folder)
      try? FileManager.default.removeItem(at: destinationFolder)
    }
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let source = folder.appendingPathComponent("a.png")
    try Data([1, 2]).write(to: source)
    ScreenshotMarker.mark(at: source)
    let destination = destinationFolder.appendingPathComponent("nested/a.png")
    try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data([9]).write(to: destination)

    XCTAssertThrowsError(try manager.moveTempCapture(source, to: destination))
    try manager.moveTempCapture(source, to: destination, replacingExisting: true)

    XCTAssertEqual(try Data(contentsOf: destination), Data([1, 2]))
    XCTAssertNotNil(ScreenshotMarker.read(at: destination), "Replace keeps new capture's metadata")
    XCTAssertFalse(FileManager.default.fileExists(atPath: source.path))
    XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path), "Emptied temp folder pruned")
  }
}

@MainActor
private final class PanelRecorder {
  var presented: [String] = []
  var pending: [CheckedContinuation<URL?, Never>] = []

  nonisolated deinit {}
}

/// The prompter runs one panel at a time: a second capture's panel waits.
@MainActor
final class CaptureSaveAsPrompterQueueTests: XCTestCase {
  func testSecondPanelWaitsForTheFirst() async throws {
    let panels = PanelRecorder()
    let prompter = CaptureSaveAsPrompter(
      fileAccess: SandboxFileAccessManager.shared,
      defaults: UserDefaultsFactory.make(),
      present: { panel in
        panels.presented.append(panel.nameFieldStringValue)
        return await withCheckedContinuation { panels.pending.append($0) }
      }
    )
    let folder = FileManager.default.temporaryDirectory
    let first = Task { await prompter.chooseDestination(for: folder.appendingPathComponent("one.png"), type: .screenshot) }
    let second = Task { await prompter.chooseDestination(for: folder.appendingPathComponent("two.png"), type: .screenshot) }

    for _ in 0..<50 where panels.pending.isEmpty { await Task.yield() }
    for _ in 0..<50 { await Task.yield() }
    XCTAssertEqual(panels.presented, ["one.png"], "Second panel not shown while the first is open")

    panels.pending.removeFirst().resume(returning: folder.appendingPathComponent("chosen-one.png"))
    for _ in 0..<50 where panels.pending.isEmpty { await Task.yield() }
    XCTAssertEqual(panels.presented, ["one.png", "two.png"])
    panels.pending.removeFirst().resume(returning: nil)

    let firstResult = await first.value
    let secondResult = await second.value
    XCTAssertEqual(firstResult?.lastPathComponent, "chosen-one.png")
    XCTAssertNil(secondResult)
  }
}
