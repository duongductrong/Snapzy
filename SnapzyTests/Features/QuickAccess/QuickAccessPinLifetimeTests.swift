import AppKit
@testable import Snapzy
import XCTest

/// These exercise real pin controllers and close animations, rather than manually
/// releasing the lifetime registry. Fixtures never reuse an existing capture URL.
@MainActor
final class QuickAccessPinLifetimeTests: XCTestCase {
  func testClosingPinPreservesBackingFileWhileQuickAccessCardStillReferencesIt() async throws {
    try requireNoExistingPins()
    let quickAccess = QuickAccessManager.shared
    try XCTSkipUnless(quickAccess.items.isEmpty, "Do not disturb another capture's Quick Access card")
    let fixture = try makeFixture(managed: true)
    defer { try? FileManager.default.removeItem(at: fixture.directory) }
    // A failed/unknown DB lookup would preserve the file for another reason,
    // masking a regression in the Quick Access reference check.
    try XCTSkipUnless(CaptureHistoryStore.shared.referencesFile(atPath: fixture.item.url.path) == false)
    XCTAssertFalse(ClipboardHelper.isReferencedByGeneralPasteboard(fixture.item.url))

    let defaults = UserDefaults.standard
    let keys = ["floatingScreenshot.enabled", "floatingScreenshot.autoDismissEnabled", PreferencesKeys.historyEnabled]
    let savedDefaults = keys.map { ($0, defaults.object(forKey: $0)) }
    let wasEnabled = quickAccess.isEnabled
    let wasAutoDismissEnabled = quickAccess.autoDismissEnabled
    let originalMotion = SnapzyMotionPreferences.reduceMotionOverride
    defer {
      quickAccess.isEnabled = wasEnabled
      quickAccess.autoDismissEnabled = wasAutoDismissEnabled
      SnapzyMotionPreferences.reduceMotionOverride = originalMotion
      for (key, value) in savedDefaults {
        if let value {
          defaults.set(value, forKey: key)
        } else {
          defaults.removeObject(forKey: key)
        }
      }
    }
    quickAccess.isEnabled = true
    quickAccess.autoDismissEnabled = false
    defaults.set(false, forKey: PreferencesKeys.historyEnabled)
    SnapzyMotionPreferences.reduceMotionOverride = true

    // addScreenshot registers only the card: it neither records History nor
    // invokes the after-capture clipboard actions, so no pasteboard is changed.
    let added = await quickAccess.addScreenshot(url: fixture.item.url)
    let item = try XCTUnwrap(added)
    defer { quickAccess.removeItem(id: item.id) }
    XCTAssertTrue(quickAccess.referencesCaptureFile(item.url))
    let closed = expectation(description: "Unpinned window actually closed")
    var closeCount = 0
    let window = try show(item, onClose: {
      closeCount += 1
      XCTAssertFalse(CaptureFileLifetime.shared.isProtected(item.url))
      XCTAssertTrue(quickAccess.referencesCaptureFile(item.url))
      XCTAssertTrue(FileManager.default.fileExists(atPath: item.url.path))
      closed.fulfill()
    }, onUserClose: { _ in })
    defer { window.close() }
    XCTAssertTrue(CaptureFileLifetime.shared.isProtected(item.url))

    QuickAccessPinWindowManager.shared.close(id: item.id)
    await fulfillment(of: [closed], timeout: 3)
    XCTAssertEqual(closeCount, 1)
    TempCaptureManager.shared.deleteIfUnreferenced(item.url)
    XCTAssertTrue(FileManager.default.fileExists(atPath: item.url.path))
    XCTAssertTrue(quickAccess.items.contains { $0.id == item.id })
    XCTAssertEqual(CaptureHistoryStore.shared.referencesFile(atPath: item.url.path), false)
    XCTAssertFalse(ClipboardHelper.isReferencedByGeneralPasteboard(item.url))
  }

  func testProgrammaticCloseProtectsManagedFileUntilWindowActuallyCloses() throws {
    try requireNoExistingPins()
    let originalMotion = SnapzyMotionPreferences.reduceMotionOverride
    defer { SnapzyMotionPreferences.reduceMotionOverride = originalMotion }

    for reduceMotion in [false, true] {
      SnapzyMotionPreferences.reduceMotionOverride = reduceMotion
      let fixture = try makeFixture(managed: true)
      defer { try? FileManager.default.removeItem(at: fixture.directory) }
      var closeCount = 0
      var userCloseCount = 0
      let closed = expectation(description: "Pin finished closing; reduceMotion=\(reduceMotion)")
      var pin: QuickAccessPinWindow?
      let window = try show(fixture.item, onClose: {
        closeCount += 1
        XCTAssertFalse(pin?.isVisible ?? true)
        XCTAssertFalse(CaptureFileLifetime.shared.isProtected(fixture.item.url))
        closed.fulfill()
      }, onUserClose: { _ in userCloseCount += 1 })
      pin = window
      defer { window.close() }
      XCTAssertTrue(CaptureFileLifetime.shared.isProtected(fixture.item.url))
      let observer = observeProtectedWillClose(window, url: fixture.item.url)
      defer { NotificationCenter.default.removeObserver(observer) }

      QuickAccessPinWindowManager.shared.close(id: fixture.item.id)
      // While an exit animation is still displaying the pin, its file remains owned.
      if closeCount == 0 {
        XCTAssertTrue(CaptureFileLifetime.shared.isProtected(fixture.item.url))
      }
      wait(for: [closed], timeout: 3)
      NotificationCenter.default.removeObserver(observer)
      window.close()
      QuickAccessPinWindowManager.shared.close(id: fixture.item.id)
      XCTAssertEqual(closeCount, 1, "Final close callback must be idempotent")
      XCTAssertEqual(userCloseCount, 0, "Programmatic close must not impersonate a user action")
    }
  }

  func testEscapeSeparatesUserIntentFromFinalCloseAndDefersSharedFileDeletion() throws {
    try requireNoExistingPins()
    let originalMotion = SnapzyMotionPreferences.reduceMotionOverride
    SnapzyMotionPreferences.reduceMotionOverride = false
    defer { SnapzyMotionPreferences.reduceMotionOverride = originalMotion }
    let fixture = try makeFixture(managed: true)
    defer { try? FileManager.default.removeItem(at: fixture.directory) }
    let lifetime = CaptureFileLifetime.shared
    var firstCloseCount = 0
    var secondCloseCount = 0
    var userIDs: [UUID] = []
    let firstClosed = expectation(description: "Escape pin completed its exit")
    let secondClosed = expectation(description: "Last shared-file pin completed its exit")
    let first = try show(fixture.item, onClose: {
      firstCloseCount += 1
      firstClosed.fulfill()
    }, onUserClose: { userIDs.append($0) })
    defer { first.close() }
    // Different pin IDs deliberately share one managed image.
    let secondItem = QuickAccessItem(url: fixture.item.url, thumbnail: fixture.item.thumbnail)
    let second = try show(secondItem, onClose: {
      secondCloseCount += 1
      secondClosed.fulfill()
    }, onUserClose: { userIDs.append($0) })
    defer { second.close() }

    var deletionCount = 0
    lifetime.whenUnprotected(fixture.item.url) {
      XCTAssertFalse(first.isVisible)
      XCTAssertFalse(second.isVisible)
      XCTAssertFalse(lifetime.isProtected(fixture.item.url))
      deletionCount += 1
      try? FileManager.default.removeItem(at: fixture.item.url)
    }
    XCTAssertEqual(deletionCount, 0)
    XCTAssertTrue(FileManager.default.fileExists(atPath: fixture.item.url.path))

    // This is the callback installed on the actual panel for the Escape key.
    // It follows the same controller path as the SwiftUI close button.
    try XCTUnwrap(first.onEscapeRequested)()
    XCTAssertEqual(userIDs, [fixture.item.id])
    wait(for: [firstClosed], timeout: 3)
    XCTAssertEqual(firstCloseCount, 1)
    XCTAssertEqual(secondCloseCount, 0)
    XCTAssertTrue(lifetime.isProtected(fixture.item.url), "The other pin must retain its reference")
    XCTAssertEqual(deletionCount, 0)
    XCTAssertTrue(FileManager.default.fileExists(atPath: fixture.item.url.path))

    QuickAccessPinWindowManager.shared.close(id: secondItem.id)
    if secondCloseCount == 0 {
      XCTAssertTrue(lifetime.isProtected(fixture.item.url))
      XCTAssertEqual(deletionCount, 0)
    }
    wait(for: [secondClosed], timeout: 3)
    first.close()
    second.close()
    XCTAssertEqual(firstCloseCount, 1)
    XCTAssertEqual(secondCloseCount, 1)
    XCTAssertEqual(deletionCount, 1)
    XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.item.url.path))
    XCTAssertEqual(userIDs, [fixture.item.id])
  }

  func testCloseAllReleasesManagedPinsButNeverDeletesExternalImages() throws {
    try requireNoExistingPins()
    let originalMotion = SnapzyMotionPreferences.reduceMotionOverride
    defer { SnapzyMotionPreferences.reduceMotionOverride = originalMotion }

    for reduceMotion in [false, true] {
      SnapzyMotionPreferences.reduceMotionOverride = reduceMotion
      let managed = try makeFixture(managed: true)
      let external = try makeFixture(managed: false)
      defer {
        try? FileManager.default.removeItem(at: managed.directory)
        try? FileManager.default.removeItem(at: external.directory)
      }
      var managedCount = 0
      var externalCount = 0
      var userCloseCount = 0
      let managedClosed = expectation(description: "closeAll managed; reduceMotion=\(reduceMotion)")
      let externalClosed = expectation(description: "closeAll external; reduceMotion=\(reduceMotion)")
      let managedPin = try show(managed.item, onClose: {
        managedCount += 1
        XCTAssertFalse(CaptureFileLifetime.shared.isProtected(managed.item.url))
        managedClosed.fulfill()
      }, onUserClose: { _ in userCloseCount += 1 })
      defer { managedPin.close() }
      let externalPin = try show(external.item, onClose: {
        externalCount += 1
        XCTAssertTrue(FileManager.default.fileExists(atPath: external.item.url.path))
        externalClosed.fulfill()
      }, onUserClose: { _ in userCloseCount += 1 })
      defer { externalPin.close() }
      XCTAssertTrue(CaptureFileLifetime.shared.isProtected(managed.item.url))
      XCTAssertFalse(CaptureFileLifetime.shared.isProtected(external.item.url))
      let observer = observeProtectedWillClose(managedPin, url: managed.item.url)
      defer { NotificationCenter.default.removeObserver(observer) }

      QuickAccessPinWindowManager.shared.closeAll()
      if managedCount == 0 {
        XCTAssertTrue(CaptureFileLifetime.shared.isProtected(managed.item.url))
      }
      wait(for: [managedClosed, externalClosed], timeout: 3)
      NotificationCenter.default.removeObserver(observer)
      QuickAccessPinWindowManager.shared.closeAll()
      managedPin.close()
      externalPin.close()
      XCTAssertEqual(managedCount, 1)
      XCTAssertEqual(externalCount, 1)
      XCTAssertEqual(userCloseCount, 0)
      XCTAssertTrue(FileManager.default.fileExists(atPath: external.item.url.path))
    }
  }

  private func requireNoExistingPins() throws {
    _ = NSApplication.shared
    // closeAll must never close a window left open by another test or a user.
    try XCTSkipIf(NSApp.windows.contains { $0 is QuickAccessPinWindow && $0.isVisible })
    try XCTSkipIf(NSScreen.screens.isEmpty, "Real AppKit pin layout requires a display")
  }

  private func show(
    _ item: QuickAccessItem,
    onClose: @escaping () -> Void,
    onUserClose: @escaping (UUID) -> Void
  ) throws -> QuickAccessPinWindow {
    let previous = Set(NSApp.windows.map(ObjectIdentifier.init))
    let screen = try XCTUnwrap(NSScreen.main ?? NSScreen.screens.first)
    let entrance = CGRect(x: screen.visibleFrame.midX - 25, y: screen.visibleFrame.midY - 15, width: 50, height: 30)
    XCTAssertTrue(QuickAccessPinWindowManager.shared.show(
      item: item,
      entranceFrom: entrance,
      onClose: onClose,
      onUserClose: onUserClose
    ))
    return try XCTUnwrap(NSApp.windows.compactMap { $0 as? QuickAccessPinWindow }.first {
      !previous.contains(ObjectIdentifier($0))
    })
  }

  private func observeProtectedWillClose(_ window: NSWindow, url: URL) -> NSObjectProtocol {
    NotificationCenter.default.addObserver(
      forName: NSWindow.willCloseNotification,
      object: window,
      queue: .main
    ) { _ in
      MainActor.assumeIsolated {
        XCTAssertTrue(
          CaptureFileLifetime.shared.isProtected(url),
          "The actual window must still own its file when AppKit begins closing it"
        )
      }
    }
  }

  private func makeFixture(managed: Bool) throws -> (directory: URL, item: QuickAccessItem) {
    let root = managed ? TempCaptureManager.shared.tempCaptureDirectory : FileManager.default.temporaryDirectory
    let directory = root.appendingPathComponent("SnapzyPinLifetimeTests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    do {
      let url = directory.appendingPathComponent("fixture.png")
      let bitmap = try XCTUnwrap(NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: 16,
        pixelsHigh: 16,
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .deviceRGB,
        bytesPerRow: 0,
        bitsPerPixel: 0
      ))
      bitmap.bitmapData?.initialize(repeating: 255, count: bitmap.bytesPerRow * bitmap.pixelsHigh)
      try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(to: url, options: .atomic)
      let thumbnail = try XCTUnwrap(NSImage(contentsOf: url))
      return (directory, QuickAccessItem(url: url, thumbnail: thumbnail))
    } catch {
      try? FileManager.default.removeItem(at: directory)
      throw error
    }
  }
}
