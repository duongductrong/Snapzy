import AppKit
import Combine
import SwiftUI
import XCTest
@testable import Snapzy

@MainActor
final class HistoryCompactCarouselTests: XCTestCase {
  // At this width four 196 pt cards fit and the fifth starts beyond the viewport.
  private let viewportWidth: CGFloat = 876
  private let fifthCardRevealRange: ClosedRange<CGFloat> = 212...220

  func testRevealUsesNewSelectionAtBothEdgesOnTheSameUpdate() {
    let records = makeRecords(count: 8)
    let fixture = Fixture(records: records, selectedID: records[3].id)
    let window = mountCarousel(fixture)
    defer { window.close() }

    assertOffset(in: 0...0, fixture: fixture, window: window)

    fixture.reveal(records[4].id)
    assertOffset(in: fifthCardRevealRange, fixture: fixture, window: window)

    fixture.reveal(records[7].id)
    assertOffset(in: 882...882, fixture: fixture, window: window)

    fixture.reveal(records[0].id)
    assertOffset(in: 0...0, fixture: fixture, window: window)
  }

  func testRevealUsesRecordsInsertedInTheSameUpdate() {
    let records = makeRecords(count: 8)
    let fixture = Fixture(records: records, selectedID: records[2].id)
    let window = mountCarousel(fixture)
    defer { window.close() }

    assertOffset(in: 0...0, fixture: fixture, window: window)

    let insertedRecord = makeRecord()
    fixture.reveal(records[3].id, updatingRecords: [insertedRecord] + records)

    assertOffset(in: fifthCardRevealRange, fixture: fixture, window: window)
  }

  func testShrinkingToANonScrollableRowClampsTheExistingOffset() {
    let records = makeRecords(count: 8)
    let fixture = Fixture(records: records, selectedID: records[3].id)
    let window = mountCarousel(fixture)
    defer { window.close() }

    assertOffset(in: 0...0, fixture: fixture, window: window)
    fixture.reveal(records[4].id)
    assertOffset(in: fifthCardRevealRange, fixture: fixture, window: window)

    fixture.inputs = .init(records: Array(records.prefix(3)), selectedID: records[0].id)

    assertOffset(in: 0...0, fixture: fixture, window: window)
  }

  private func mountCarousel(_ fixture: Fixture) -> NSWindow {
    let window = NSWindow(
      contentRect: NSRect(x: -10_000, y: -10_000, width: viewportWidth, height: 224),
      styleMask: [.borderless],
      backing: .buffered,
      defer: false
    )
    window.isReleasedWhenClosed = false
    window.contentView = NSHostingView(
      rootView: HostedCarousel(fixture: fixture)
        .frame(width: viewportWidth, height: 224)
    )
    return window
  }

  private func assertOffset(
    in expected: ClosedRange<CGFloat>,
    fixture: Fixture,
    window: NSWindow,
    file: StaticString = #filePath,
    line: UInt = #line
  ) {
    let deadline = Date(timeIntervalSinceNow: 0.5)
    repeat {
      window.layoutIfNeeded()
      window.contentView?.layoutSubtreeIfNeeded()
      if expected.contains(fixture.offset) { return }
      RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.01))
    } while Date() < deadline

    XCTAssertTrue(
      expected.contains(fixture.offset),
      "Expected carousel offset in \(expected), got \(fixture.offset)",
      file: file,
      line: line
    )
  }

  private func makeRecords(count: Int) -> [CaptureHistoryRecord] {
    (0..<count).map { _ in makeRecord() }
  }

  private func makeRecord() -> CaptureHistoryRecord {
    let id = UUID()
    let fileName = "\(id.uuidString).png"
    return CaptureHistoryRecord(
      id: id,
      filePath: FileManager.default.temporaryDirectory.appendingPathComponent(fileName).path,
      fileName: fileName,
      captureType: .screenshot,
      fileSize: 0,
      capturedAt: Date(timeIntervalSince1970: 1_700_000_000),
      width: nil,
      height: nil,
      duration: nil,
      thumbnailPath: nil,
      isDeleted: false
    )
  }

  @MainActor
  private final class Fixture: ObservableObject {
    struct Inputs {
      var records: [CaptureHistoryRecord]
      var selectedID: UUID
      var revealRequest: HistoryCompactRevealRequest?
    }

    @Published var inputs: Inputs
    @Published var offset: CGFloat = -1  // The initial clamp confirms the carousel has mounted.

    init(records: [CaptureHistoryRecord], selectedID: UUID) {
      inputs = Inputs(records: records, selectedID: selectedID)
    }

    func reveal(_ id: UUID, updatingRecords records: [CaptureHistoryRecord]? = nil) {
      inputs = Inputs(
        records: records ?? inputs.records,
        selectedID: id,
        revealRequest: HistoryCompactRevealRequest(recordID: id, animated: false)
      )
    }
  }

  private struct HostedCarousel: View {
    @ObservedObject var fixture: Fixture

    var body: some View {
      HistoryCompactCarouselView(
        records: fixture.inputs.records,
        selectedId: fixture.inputs.selectedID,
        revealRequest: fixture.inputs.revealRequest,
        scrollOffset: $fixture.offset,
        onSelect: { _ in }
      )
    }
  }
}
