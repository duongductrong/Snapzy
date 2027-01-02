//
//  HistoryDeleteWhileToastVisibleTests.swift
//  SnapzyTests
//
//  Regression: deleting from the floating History panel while a toast is up
//  (e.g. right after "Renamed to …") crashed with an AppKit update-constraints
//  exception. The delete toast morphed the visible one with a synchronous
//  `setFrame(_:display:animate: true)`, whose nested run loop re-entered the
//  panel's pending SwiftUI update. A crash here takes the test host down.
//

import AppKit
import XCTest
@testable import Snapzy

@MainActor
final class HistoryDeleteWhileToastVisibleTests: XCTestCase {
  private var directory: URL!
  private var defaultsSuiteName: String!

  override func setUp() {
    super.setUp()
    defaultsSuiteName = "SnapzyTests.HistoryDeleteWhileToastVisible.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: defaultsSuiteName)!
    defaults.set(true, forKey: PreferencesKeys.historyEnabled)
    CaptureHistoryStore.shared.userDefaults = defaults
    CaptureHistoryStore.shared.removeAll()

    directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("SnapzyTests_HistoryDeleteToast_\(UUID().uuidString)", isDirectory: true)
    try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
  }

  override func tearDown() {
    HistoryFloatingManager.shared.hide()
    spin(0.4)
    CaptureHistoryStore.shared.removeAll()
    CaptureHistoryStore.shared.userDefaults = .standard
    UserDefaults.standard.removePersistentDomain(forName: defaultsSuiteName)
    try? FileManager.default.removeItem(at: directory)
    super.tearDown()
  }

  func testDeletingFromTheExpandedPanelWhileAToastIsVisibleDoesNotCrash() throws {
    var lastURL: URL?
    for index in 0..<6 {
      let url = directory.appendingPathComponent("capture-\(index).png")
      try makePNG(at: url)
      CaptureHistoryStore.shared.add(makeRecord(for: url, capturedAt: Date().addingTimeInterval(Double(index))))
      lastURL = url
    }
    CaptureHistoryStore.shared.refreshRecords()
    HistoryFloatingManager.shared.showExpanded()
    spin(1.2)

    AppToastManager.shared.show(message: "Renamed to “client.png”", style: .success)
    spin(0.8)

    let url = try XCTUnwrap(lastURL)
    let record = try XCTUnwrap(CaptureHistoryStore.shared.record(forFilePath: url.path))
    let deleted = HistoryWindowController.shared.deleteRecords([record], asksConfirmation: false)
    spin(2.0)

    XCTAssertEqual(deleted, 1)
    XCTAssertNil(CaptureHistoryStore.shared.record(forFilePath: url.path))
  }

  // MARK: - Helpers

  private func spin(_ seconds: TimeInterval) {
    RunLoop.main.run(until: Date().addingTimeInterval(seconds))
  }

  private func makePNG(at url: URL) throws {
    let bitmap = try XCTUnwrap(NSBitmapImageRep(
      bitmapDataPlanes: nil, pixelsWide: 64, pixelsHigh: 48, bitsPerSample: 8, samplesPerPixel: 4,
      hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
    ))
    let data = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
    try data.write(to: url)
  }

  private func makeRecord(for url: URL, capturedAt: Date) -> CaptureHistoryRecord {
    CaptureHistoryRecord(
      id: UUID(),
      filePath: url.path,
      fileName: url.lastPathComponent,
      captureType: .screenshot,
      fileSize: 100,
      capturedAt: capturedAt,
      width: 64,
      height: 48,
      duration: nil,
      thumbnailPath: nil,
      isDeleted: false
    )
  }
}
