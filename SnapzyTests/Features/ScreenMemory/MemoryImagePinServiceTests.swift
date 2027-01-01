import AppKit
@testable import Snapzy
import XCTest

@MainActor
final class MemoryImagePinServiceTests: XCTestCase {
  func testSuccessfulSaveProtectsOutputBeforeHistoryAndPinHandoff() async throws {
    let harness = Harness()
    let image = try makeImage()
    let origin = CGRect(x: -320, y: 140, width: 200, height: 100)

    await harness.makeService().saveAndPin(image, scale: 2, origin: origin)

    XCTAssertEqual(harness.events, ["save", "origin", "history", "pin", "reclaim"])
    XCTAssertEqual(harness.savedDirectory, harness.directory)
    XCTAssertEqual(harness.savedScale, 2)
    XCTAssertEqual(harness.savedImageSize, CGSize(width: image.width, height: image.height))
    XCTAssertEqual(harness.recordedOrigin, origin)
    XCTAssertEqual(harness.historyURLs, [harness.output])
    XCTAssertEqual(harness.pinnedURLs, [harness.output])
    XCTAssertTrue(harness.wasProtectedDuringHistory)
    XCTAssertTrue(harness.wasProtectedDuringPin)
    XCTAssertTrue(harness.lifetime.isProtected(harness.output))
    // The service's temporary ownership is released, while the pin still owns it.
    XCTAssertEqual(harness.reclaimsWhileProtected, [true])
    XCTAssertTrue(harness.errors.isEmpty)

    harness.closePin?()
    XCTAssertFalse(harness.lifetime.isProtected(harness.output))
    XCTAssertEqual(harness.reclaimedURLs, [harness.output, harness.output])
    XCTAssertEqual(harness.reclaimsWhileProtected, [true, false])
  }

  func testWriteAdmissionBlocksCacheCleanupUntilPinHandoffFinishes() async throws {
    let harness = Harness()
    harness.onSave = {
      XCTAssertNil(harness.lifetime.beginCacheCleanup())
    }
    harness.onHistory = {
      XCTAssertNil(harness.lifetime.beginCacheCleanup())
    }
    harness.onPin = {
      XCTAssertNil(harness.lifetime.beginCacheCleanup())
    }

    try await harness.makeService().saveAndPin(makeImage(), scale: 1, origin: .zero)

    let references = try XCTUnwrap(harness.lifetime.beginCacheCleanup())
    XCTAssertEqual(references, [harness.output])
    harness.lifetime.endCacheCleanup()
    harness.closePin?()
  }

  func testActiveCacheCleanupRejectsSaveBeforeAnyOutputIsPublished() async throws {
    let harness = Harness()
    XCTAssertNotNil(harness.lifetime.beginCacheCleanup())

    try await harness.makeService().saveAndPin(makeImage(), scale: 1, origin: .zero)

    XCTAssertTrue(harness.events.isEmpty)
    XCTAssertTrue(harness.historyURLs.isEmpty)
    XCTAssertTrue(harness.pinnedURLs.isEmpty)
    XCTAssertTrue(harness.reclaimedURLs.isEmpty)
    XCTAssertEqual(harness.errors.count, 1)
    harness.lifetime.endCacheCleanup()
  }

  func testSaveFailureDoesNotAddHistoryOrAttemptToPin() async throws {
    let harness = Harness()
    harness.saveResult = .failure(.saveFailed("fixture write failed"))

    try await harness.makeService().saveAndPin(makeImage(), scale: 1, origin: .zero)

    XCTAssertEqual(harness.events, ["save"])
    XCTAssertTrue(harness.historyURLs.isEmpty)
    XCTAssertTrue(harness.pinnedURLs.isEmpty)
    XCTAssertNil(harness.recordedOrigin)
    XCTAssertTrue(harness.reclaimedURLs.isEmpty)
    XCTAssertEqual(harness.errors.count, 1)
    XCTAssertNotNil(harness.lifetime.beginCacheCleanup())
    harness.lifetime.endCacheCleanup()
  }

  func testLateSuccessfulWriteAfterCancellationIsReclaimedWithoutPinning() async throws {
    let harness = Harness()
    let image = try makeImage()
    harness.onSave = {
      // Model a non-cancelable encoder returning its output after its caller cancels.
      withUnsafeCurrentTask { $0?.cancel() }
    }
    let service = harness.makeService()

    let task = Task { await service.saveAndPin(image, scale: 2, origin: .zero) }
    await task.value

    XCTAssertTrue(task.isCancelled)
    XCTAssertEqual(harness.events, ["save", "reclaim"])
    XCTAssertEqual(harness.reclaimedURLs, [harness.output])
    XCTAssertEqual(harness.reclaimsWhileProtected, [false])
    XCTAssertTrue(harness.historyURLs.isEmpty)
    XCTAssertTrue(harness.pinnedURLs.isEmpty)
    XCTAssertTrue(harness.errors.isEmpty)
    XCTAssertFalse(harness.lifetime.isProtected(harness.output))
    XCTAssertNotNil(harness.lifetime.beginCacheCleanup())
    harness.lifetime.endCacheCleanup()
  }

  func testCancellationDuringHistoryDoesNotOpenPinAndReleasesTemporaryOwnership() async throws {
    let harness = Harness()
    let image = try makeImage()
    harness.onHistory = { withUnsafeCurrentTask { $0?.cancel() } }
    let service = harness.makeService()

    let task = Task { await service.saveAndPin(image, scale: 1, origin: .zero) }
    await task.value

    XCTAssertEqual(harness.events, ["save", "origin", "history", "reclaim"])
    XCTAssertTrue(harness.wasProtectedDuringHistory)
    XCTAssertTrue(harness.pinnedURLs.isEmpty)
    XCTAssertEqual(harness.reclaimsWhileProtected, [false])
    XCTAssertTrue(harness.errors.isEmpty)
    XCTAssertFalse(harness.lifetime.isProtected(harness.output))
  }

  func testPinFailureReclaimsOutputAndReleasesWriteAdmission() async throws {
    let harness = Harness()
    harness.pinSucceeds = false

    try await harness.makeService().saveAndPin(makeImage(), scale: 1, origin: .zero)

    XCTAssertEqual(harness.historyURLs, [harness.output])
    XCTAssertEqual(harness.pinnedURLs, [harness.output])
    XCTAssertEqual(harness.reclaimedURLs, [harness.output])
    XCTAssertEqual(harness.reclaimsWhileProtected, [false])
    XCTAssertEqual(harness.errors.count, 1)
    XCTAssertFalse(harness.lifetime.isProtected(harness.output))
    XCTAssertNotNil(harness.lifetime.beginCacheCleanup())
    harness.lifetime.endCacheCleanup()
  }

  func testAlreadyCancelledRequestDoesNotStartSaving() async throws {
    let harness = Harness()
    let image = try makeImage()
    let service = harness.makeService()

    let task = Task {
      withUnsafeCurrentTask { $0?.cancel() }
      await service.saveAndPin(image, scale: 1, origin: .zero)
    }
    await task.value

    XCTAssertTrue(harness.events.isEmpty)
    XCTAssertTrue(harness.errors.isEmpty)
    XCTAssertNotNil(harness.lifetime.beginCacheCleanup())
    harness.lifetime.endCacheCleanup()
  }

  private func makeImage() throws -> CGImage {
    let context = try XCTUnwrap(CGContext(
      data: nil,
      width: 4,
      height: 2,
      bitsPerComponent: 8,
      bytesPerRow: 0,
      space: CGColorSpaceCreateDeviceRGB(),
      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ))
    return try XCTUnwrap(context.makeImage())
  }

  @MainActor
  private final class Harness {
    /// Explicit and nonisolated: see #668 (macOS 13–15 isolated-deinit abort).
    nonisolated deinit {}

    let lifetime = CaptureFileLifetime()
    let directory = URL(fileURLWithPath: "/SnapzyTests/MemoryImagePin", isDirectory: true)
    let output = URL(fileURLWithPath: "/SnapzyTests/MemoryImagePin/fixture.png")
    var events: [String] = []
    var savedDirectory: URL?
    var savedScale: CGFloat?
    var savedImageSize: CGSize?
    var recordedOrigin: CGRect?
    var historyURLs: [URL] = []
    var pinnedURLs: [URL] = []
    var reclaimedURLs: [URL] = []
    var reclaimsWhileProtected: [Bool] = []
    var errors: [String] = []
    var wasProtectedDuringHistory = false
    var wasProtectedDuringPin = false
    var saveResult: CaptureResult?
    var pinSucceeds = true
    var closePin: (() -> Void)?
    var onSave: (() -> Void)?
    var onHistory: (() -> Void)?
    var onPin: (() -> Void)?

    func makeService() -> MemoryImagePinService {
      MemoryImagePinService(
        lifetime: lifetime,
        directory: { self.directory },
        save: { image, directory, scale in
          self.events.append("save")
          self.savedDirectory = directory
          self.savedScale = scale
          self.savedImageSize = CGSize(width: image.width, height: image.height)
          self.onSave?()
          return self.saveResult ?? .success(self.output)
        },
        addHistory: { url in
          self.events.append("history")
          self.historyURLs.append(url)
          self.wasProtectedDuringHistory = self.lifetime.isProtected(url)
          self.onHistory?()
        },
        pin: { url, onClose in
          self.events.append("pin")
          self.pinnedURLs.append(url)
          self.wasProtectedDuringPin = self.lifetime.isProtected(url)
          self.onPin?()
          guard self.pinSucceeds else { return false }
          // A successful pin owns its reference until the actual window closes.
          XCTAssertTrue(self.lifetime.retain(url))
          self.closePin = { [weak self] in
            guard let self else { return }
            closePin = nil
            lifetime.release(url)
            onClose()
          }
          return true
        },
        reclaim: { url in
          self.events.append("reclaim")
          self.reclaimedURLs.append(url)
          self.reclaimsWhileProtected.append(self.lifetime.isProtected(url))
        },
        recordOrigin: { url, origin in
          XCTAssertEqual(url, self.output)
          self.events.append("origin")
          self.recordedOrigin = origin
        },
        showError: { self.errors.append($0) }
      )
    }
  }
}
