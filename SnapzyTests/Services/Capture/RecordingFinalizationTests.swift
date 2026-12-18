import Foundation
import XCTest
@testable import Snapzy

@MainActor
final class RecordingFinalizationTests: XCTestCase {
  func testMissingWriterDoesNotReportSuccess() async {
    let session = RecordingSession()
    let completed = await session.finishWriting()
    XCTAssertFalse(completed)
  }

  func testFailedInputDoesNotWaitForTheOtherCallback() {
    let progress = RecordingAudioCompatibilityExporter.MixProgress(inputCount: 2)
    progress.fail(CocoaError(.fileWriteOutOfSpace))
    XCTAssertThrowsError(try progress.waitForCompletion(stallTimeout: 1)) {
      XCTAssertEqual(($0 as? CocoaError)?.code, .fileWriteOutOfSpace)
    }
  }

  func testStalledAndCompletedInputs() throws {
    let stalled = RecordingAudioCompatibilityExporter.MixProgress(inputCount: 2)
    stalled.finishedInput()
    XCTAssertThrowsError(try stalled.waitForCompletion(stallTimeout: 0.01))
    let done = RecordingAudioCompatibilityExporter.MixProgress(inputCount: 2)
    done.finishedInput()
    done.finishedInput()
    try done.waitForCompletion(stallTimeout: 0.01)
  }

  func testCorruptAndOversizedIndexesAreNotEmptyStores() throws {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: url) }
    try RecordingMetadataStore.validateIndex(at: url)
    try Data("{".utf8).write(to: url)
    XCTAssertThrowsError(try RecordingMetadataStore.validateIndex(at: url))
    try Data(repeating: 32, count: 16_777_217).write(to: url)
    XCTAssertThrowsError(try RecordingMetadataStore.validateIndex(at: url)) {
      XCTAssertEqual(($0 as? CocoaError)?.code, .fileReadTooLarge)
    }
  }
}
