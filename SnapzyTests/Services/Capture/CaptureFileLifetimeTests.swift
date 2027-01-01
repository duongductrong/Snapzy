import Foundation
@testable import Snapzy
import XCTest

@MainActor
final class CaptureFileLifetimeTests: XCTestCase {
  func testCacheCleanupWaitsForEveryPendingWrite() {
    let lifetime = CaptureFileLifetime()

    XCTAssertTrue(lifetime.beginWrite())
    XCTAssertTrue(lifetime.beginWrite())
    XCTAssertNil(lifetime.beginCacheCleanup())

    lifetime.endWrite()
    XCTAssertNil(lifetime.beginCacheCleanup())

    lifetime.endWrite()
    XCTAssertEqual(lifetime.beginCacheCleanup(), [])
    lifetime.endCacheCleanup()
  }

  func testCacheCleanupBlocksNewWritesAndPinsUntilItEnds() {
    let lifetime = CaptureFileLifetime()
    let url = captureURL("new.png")

    XCTAssertNotNil(lifetime.beginCacheCleanup())
    XCTAssertFalse(lifetime.beginWrite())
    XCTAssertFalse(lifetime.retain(url))
    XCTAssertFalse(lifetime.isProtected(url))
    XCTAssertNil(lifetime.beginCacheCleanup())

    lifetime.endCacheCleanup()
    XCTAssertTrue(lifetime.beginWrite())
    XCTAssertTrue(lifetime.retain(url))
    lifetime.endWrite()
    lifetime.release(url)
  }

  func testPinReferenceProtectsFileUntilItsLastOwnerReleasesIt() {
    let lifetime = CaptureFileLifetime()
    let url = captureURL("shared.png")

    XCTAssertTrue(lifetime.retain(url))
    XCTAssertTrue(lifetime.retain(url))
    lifetime.release(url)
    XCTAssertTrue(lifetime.isProtected(url))

    lifetime.release(url)
    XCTAssertFalse(lifetime.isProtected(url))
    // Duplicate close notifications must not affect a different file's owner.
    let other = captureURL("other.png")
    XCTAssertTrue(lifetime.retain(other))
    lifetime.release(url)
    XCTAssertTrue(lifetime.isProtected(other))
    lifetime.release(other)
  }

  func testEquivalentStandardizedURLsShareTheSameReference() {
    let lifetime = CaptureFileLifetime()
    let url = captureURL("image.png")
    let equivalent = captureURL("nested/../image.png")

    XCTAssertTrue(lifetime.retain(equivalent))
    XCTAssertTrue(lifetime.isProtected(url))
    lifetime.release(url)
    XCTAssertFalse(lifetime.isProtected(equivalent))
  }

  func testCacheCleanupSnapshotKeepsExistingPinProtected() throws {
    let lifetime = CaptureFileLifetime()
    let url = captureURL("open.png")
    XCTAssertTrue(lifetime.retain(url))

    let references = try XCTUnwrap(lifetime.beginCacheCleanup())
    XCTAssertEqual(references, [url])
    // A closing pin may release while the cleanup worker uses its snapshot.
    // Conservatively keeping the snapshot prevents deleting a displayed image.
    lifetime.release(url)
    XCTAssertTrue(CaptureFileLifetime.protects(url, references: references))
    XCTAssertFalse(lifetime.retain(captureURL("late.png")))
    lifetime.endCacheCleanup()
  }

  func testCleanupProtectsAncestorDirectoryContainingPinnedFile() {
    let root = captureURL("", isDirectory: true)
    let folder = root.appendingPathComponent("nested", isDirectory: true)
    let pinned = folder.appendingPathComponent("open.png")
    let references: Set<URL> = [pinned]

    XCTAssertTrue(CaptureFileLifetime.protects(pinned, references: references))
    XCTAssertTrue(CaptureFileLifetime.protects(folder, references: references))
    XCTAssertTrue(CaptureFileLifetime.protects(root, references: references))
    XCTAssertFalse(CaptureFileLifetime.protects(folder.appendingPathComponent("other.png"), references: references))
  }

  func testCleanupDoesNotProtectSiblingWithTheSamePathPrefix() {
    let candidate = captureURL("nested", isDirectory: true)
    let sibling = captureURL("nested-other/open.png")

    XCTAssertFalse(CaptureFileLifetime.protects(candidate, references: [sibling]))
    XCTAssertFalse(CaptureFileLifetime.protects(captureURL("other.png"), references: [sibling]))
  }

  func testPendingDeletionRunsOnceOnlyAfterLastOwnerReleasesFile() {
    let lifetime = CaptureFileLifetime()
    let url = captureURL("closing.png")
    XCTAssertTrue(lifetime.retain(url))
    XCTAssertTrue(lifetime.retain(url))
    var deletionCount = 0

    lifetime.whenUnprotected(url) {
      XCTAssertFalse(lifetime.isProtected(url))
      deletionCount += 1
    }
    XCTAssertEqual(deletionCount, 0)

    lifetime.release(url)
    XCTAssertTrue(lifetime.isProtected(url))
    XCTAssertEqual(deletionCount, 0)

    lifetime.release(url)
    XCTAssertEqual(deletionCount, 1)
    lifetime.release(url)
    XCTAssertEqual(deletionCount, 1)
  }

  func testDeletionRunsImmediatelyWhenFileHasNoOwner() {
    let lifetime = CaptureFileLifetime()
    let url = captureURL("unowned.png")
    var didDelete = false

    lifetime.whenUnprotected(url) { didDelete = true }

    XCTAssertTrue(didDelete)
  }

  func testReleasingOneFileDoesNotRunAnotherFilesPendingDeletion() {
    let lifetime = CaptureFileLifetime()
    let first = captureURL("first.png")
    let second = captureURL("second.png")
    XCTAssertTrue(lifetime.retain(first))
    XCTAssertTrue(lifetime.retain(second))
    var deleted: [URL] = []
    lifetime.whenUnprotected(first) { deleted.append(first) }
    lifetime.whenUnprotected(second) { deleted.append(second) }

    lifetime.release(first)
    XCTAssertEqual(deleted, [first])
    XCTAssertTrue(lifetime.isProtected(second))

    lifetime.release(second)
    XCTAssertEqual(deleted, [first, second])
  }

  private func captureURL(_ name: String, isDirectory: Bool = false) -> URL {
    URL(fileURLWithPath: "/SnapzyTests/CaptureFileLifetime", isDirectory: true)
      .appendingPathComponent(name, isDirectory: isDirectory)
  }
}
