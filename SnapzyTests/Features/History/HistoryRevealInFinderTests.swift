//
//  HistoryRevealInFinderTests.swift
//  SnapzyTests
//
//  Regression tests for Issue #1046: Open in Finder from History must dismiss
//  the unpinned floating History panel even when Finder is already the active
//  app (so resignKey / didActivateApplicationNotification never fires), without
//  stealing focus back or dismissing when pinned or when the file is missing.
//

import Foundation
@testable import Snapzy
import XCTest

@MainActor
final class HistoryRevealInFinderTests: XCTestCase {
  private var tempDir: URL!
  private var defaultsSuiteName: String!

  override func setUpWithError() throws {
    try super.setUpWithError()
    tempDir = FileManager.default.temporaryDirectory
      .appendingPathComponent("HistoryRevealInFinderTests_\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)

    defaultsSuiteName = "SnapzyTests.HistoryRevealInFinder.\(UUID().uuidString)"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: defaultsSuiteName))
    defaults.removePersistentDomain(forName: defaultsSuiteName)
    defaults.set(true, forKey: PreferencesKeys.historyEnabled)
    CaptureHistoryStore.shared.userDefaults = defaults
    CaptureHistoryStore.shared.removeAll()
    CaptureHistoryStore.shared.refreshRecords()
    HistoryFloatingManager.shared.hide()
  }

  override func tearDownWithError() throws {
    HistoryFloatingManager.shared.hide()
    CaptureHistoryStore.shared.removeAll()
    CaptureHistoryStore.shared.refreshRecords()
    CaptureHistoryStore.shared.userDefaults = .standard
    if let defaultsSuiteName {
      UserDefaults.standard.removePersistentDomain(forName: defaultsSuiteName)
    }
    if let tempDir {
      try? FileManager.default.removeItem(at: tempDir)
    }
    try super.tearDownWithError()
  }

  func testRevealInFinderDismissesUnpinnedHistoryWithoutResignKey() throws {
    let fileURL = try makeTempFile(named: "capture.png")
    let record = makeRecord(for: fileURL)

    HistoryFloatingManager.shared.showExpanded()
    XCTAssertTrue(HistoryFloatingManager.shared.isVisible)
    XCTAssertTrue(HistoryFloatingManager.shared.isPresenting)
    XCTAssertFalse(HistoryFloatingManager.shared.isPinned)

    var revealedURLs: [URL]?
    let didReveal = HistoryWindowController.shared.revealInFinder(
      [record],
      reveal: { urls in
        FileRevealer.reveal(urls, activateViewer: { revealedURLs = $0 })
      }
    )

    XCTAssertTrue(didReveal)
    XCTAssertEqual(revealedURLs, [fileURL])
    XCTAssertFalse(
      HistoryFloatingManager.shared.isPresenting,
      "Unpinned History panel must be dismissed after revealing a file even without a resignKey notification"
    )
  }

  func testRevealInFinderRevealsBeforeDismissingAndReturnsTrue() throws {
    let fileURL = try makeTempFile(named: "ordered.png")
    let record = makeRecord(for: fileURL)
    var events: [String] = []

    let didReveal = HistoryWindowController.shared.revealInFinder(
      [record],
      reveal: { urls in
        events.append("reveal:\(urls.map(\.lastPathComponent).joined(separator: ","))")
        return true
      },
      isPinned: { false },
      dismiss: {
        events.append("dismiss")
      }
    )

    XCTAssertTrue(didReveal)
    XCTAssertEqual(events, ["reveal:ordered.png", "dismiss"])
  }

  func testRevealInFinderKeepsHistoryOpenWhenPinned() throws {
    let fileURL = try makeTempFile(named: "pinned.png")
    let record = makeRecord(for: fileURL)

    HistoryFloatingManager.shared.showExpanded()
    HistoryFloatingManager.shared.togglePin()
    XCTAssertTrue(HistoryFloatingManager.shared.isPresenting)
    XCTAssertTrue(HistoryFloatingManager.shared.isPinned)

    var revealedURLs: [URL]?
    let didReveal = HistoryWindowController.shared.revealInFinder(
      [record],
      reveal: { urls in
        FileRevealer.reveal(urls, activateViewer: { revealedURLs = $0 })
      }
    )

    XCTAssertTrue(didReveal)
    XCTAssertEqual(revealedURLs, [fileURL])
    XCTAssertTrue(HistoryFloatingManager.shared.isPresenting, "Pinned History panel must stay open after revealing a file")
    XCTAssertTrue(HistoryFloatingManager.shared.isPinned)
  }

  func testRevealInFinderDoesNotDismissWhenFileIsMissing() throws {
    let missingURL = tempDir.appendingPathComponent("missing.png")
    let record = makeRecord(for: missingURL)

    HistoryFloatingManager.shared.showExpanded()
    XCTAssertTrue(HistoryFloatingManager.shared.isPresenting)

    var viewerActivated = false
    let didReveal = HistoryWindowController.shared.revealInFinder(
      [record],
      reveal: { urls in
        FileRevealer.reveal(urls, activateViewer: { _ in viewerActivated = true })
      }
    )

    XCTAssertFalse(didReveal)
    XCTAssertFalse(viewerActivated)
    XCTAssertTrue(HistoryFloatingManager.shared.isPresenting)
  }

  func testRevealInFinderFiltersMissingFilesAndDismissesWhenAnyFileExists() throws {
    let existingURL = try makeTempFile(named: "exists.png")
    let missingURL = tempDir.appendingPathComponent("gone.png")
    let records = [makeRecord(for: existingURL), makeRecord(for: missingURL)]

    var revealedURLs: [URL]?
    var dismissCalled = false
    let didReveal = HistoryWindowController.shared.revealInFinder(
      records,
      reveal: { urls in
        FileRevealer.reveal(urls, activateViewer: { revealedURLs = $0 })
      },
      isPinned: { false },
      dismiss: { dismissCalled = true }
    )

    XCTAssertTrue(didReveal)
    XCTAssertEqual(revealedURLs, [existingURL])
    XCTAssertTrue(dismissCalled)
  }

  func testRevealLinkedProjectDismissesWhenUnpinnedAndStaysOpenWhenPinned() throws {
    let videoURL = try makeTempFile(named: "recording.mov")
    let projectURL = tempDir.appendingPathComponent("recording.snapzy", isDirectory: true)
    try FileManager.default.createDirectory(at: projectURL, withIntermediateDirectories: true)
    try Data("{}".utf8).write(to: projectURL.appendingPathComponent("manifest.json"))

    let record = CaptureHistoryRecord(
      id: UUID(),
      filePath: videoURL.path,
      fileName: videoURL.lastPathComponent,
      captureType: .video,
      fileSize: 42,
      capturedAt: Date(),
      width: 1280,
      height: 720,
      duration: 5,
      thumbnailPath: nil,
      isDeleted: false,
      projectPath: projectURL.path
    )

    var unpinnedEvents: [String] = []
    HistoryWindowController.shared.revealLinkedProject(
      record,
      reveal: { urls in
        unpinnedEvents.append("reveal:\(urls.map(\.lastPathComponent).joined(separator: ","))")
        return true
      },
      isPinned: { false },
      dismiss: {
        unpinnedEvents.append("dismiss")
      }
    )
    XCTAssertEqual(unpinnedEvents, ["reveal:recording.snapzy", "dismiss"])

    var pinnedEvents: [String] = []
    HistoryWindowController.shared.revealLinkedProject(
      record,
      reveal: { urls in
        pinnedEvents.append("reveal:\(urls.map(\.lastPathComponent).joined(separator: ","))")
        return true
      },
      isPinned: { true },
      dismiss: {
        pinnedEvents.append("dismiss")
      }
    )
    XCTAssertEqual(pinnedEvents, ["reveal:recording.snapzy"])
  }

  // MARK: - Helpers

  private func makeTempFile(named name: String) throws -> URL {
    let url = tempDir.appendingPathComponent(name)
    try Data("test".utf8).write(to: url)
    return url
  }

  private func makeRecord(for url: URL) -> CaptureHistoryRecord {
    CaptureHistoryRecord(
      id: UUID(),
      filePath: url.path,
      fileName: url.lastPathComponent,
      captureType: .screenshot,
      fileSize: 4,
      capturedAt: Date(),
      width: 64,
      height: 64,
      duration: nil,
      thumbnailPath: nil,
      isDeleted: false
    )
  }
}
