//
//  SnapzyConfigurationSyncCoordinatorTests.swift
//  SnapzyTests
//
//  Tests for debounced config.toml background sync orchestration.
//

import XCTest
@testable import Snapzy

@MainActor
final class SnapzyConfigurationSyncCoordinatorTests: XCTestCase {
  func testScheduleSyncDebouncesRepeatedRequests() async throws {
    let fileURL = temporaryConfigURL()
    let notificationCenter = NotificationCenter()
    var syncCount = 0
    let coordinator = makeCoordinator(
      notificationCenter: notificationCenter,
      debounceInterval: 0.01,
      sync: {
        syncCount += 1
        return SnapzyConfigurationSyncResult(
          status: .synced,
          fileURL: fileURL,
          exportedSettingsSignature: "synced"
        )
      }
    )
    defer { coordinator.stop() }

    coordinator.start()
    coordinator.scheduleSync(reason: .defaultsChanged)
    coordinator.scheduleSync(reason: .defaultsChanged)
    coordinator.scheduleSync(reason: .defaultsChanged)

    try await Task.sleep(nanoseconds: 80_000_000)

    XCTAssertEqual(syncCount, 1)
    guard case .synced = coordinator.status else {
      XCTFail("Expected synced status")
      return
    }
  }

  func testFlushPendingSyncRunsImmediatelyAndCancelsDebounce() async throws {
    let fileURL = temporaryConfigURL()
    var syncCount = 0
    let coordinator = makeCoordinator(
      debounceInterval: 0.5,
      sync: {
        syncCount += 1
        return SnapzyConfigurationSyncResult(
          status: .alreadyCurrent,
          fileURL: fileURL,
          exportedSettingsSignature: "current"
        )
      }
    )
    defer { coordinator.stop() }

    coordinator.start()
    coordinator.scheduleSync(reason: .defaultsChanged)
    try coordinator.flushPendingSync(reason: .openConfig)
    try await Task.sleep(nanoseconds: 80_000_000)

    XCTAssertEqual(syncCount, 1)
    guard case .upToDate = coordinator.status else {
      XCTFail("Expected up-to-date status")
      return
    }
  }

  func testSyncNowReportsConflictWithoutConfirmedOverwrite() async throws {
    let fileURL = temporaryConfigURL()
    var syncCount = 0
    var overwriteCount = 0
    let coordinator = makeCoordinator(
      sync: {
        syncCount += 1
        return SnapzyConfigurationSyncResult(status: .needsConfirmation, fileURL: fileURL)
      },
      confirmedSync: { _, _ in
        overwriteCount += 1
        return fileURL
      }
    )
    defer { coordinator.stop() }

    coordinator.start()
    let result = try coordinator.syncNow(reason: .manual)

    XCTAssertEqual(syncCount, 1)
    XCTAssertEqual(overwriteCount, 0)
    XCTAssertEqual(result.status, .needsConfirmation)
    XCTAssertEqual(coordinator.status, .conflict(fileURL))
  }

  func testConfirmedSyncUsesOverwriteClosure() async throws {
    let fileURL = temporaryConfigURL()
    var overwriteURL: URL?
    var overwriteSignature: String?
    let coordinator = makeCoordinator(
      confirmedSync: { url, expectedSignature in
        overwriteURL = url
        overwriteSignature = expectedSignature
        return fileURL
      }
    )
    defer { coordinator.stop() }

    coordinator.start()
    let returnedURL = try coordinator.syncCurrentSettingsAfterConfirmation(
      at: fileURL,
      expectedFileSignature: "approved"
    )

    XCTAssertEqual(returnedURL, fileURL)
    XCTAssertEqual(overwriteURL, fileURL)
    XCTAssertEqual(overwriteSignature, "approved")
    guard case .synced = coordinator.status else {
      XCTFail("Expected synced status")
      return
    }
  }

  func testPermissionRequiredStatusIsExposed() async throws {
    let fileURL = temporaryConfigURL()
    let coordinator = makeCoordinator(
      sync: {
        SnapzyConfigurationSyncResult(status: .permissionRequired, fileURL: fileURL)
      }
    )
    defer { coordinator.stop() }

    coordinator.start()
    let result = try coordinator.syncNow(reason: .manual)

    XCTAssertEqual(result.status, .permissionRequired)
    XCTAssertEqual(coordinator.status, .needsPermission)
  }

  func testDefaultsChangeWithUnchangedExportSignatureDoesNotScheduleFollowUpSync() async throws {
    let fileURL = temporaryConfigURL()
    let notificationCenter = NotificationCenter()
    var syncCount = 0
    let coordinator = makeCoordinator(
      notificationCenter: notificationCenter,
      debounceInterval: 0.01,
      sync: {
        syncCount += 1
        return SnapzyConfigurationSyncResult(
          status: .synced,
          fileURL: fileURL,
          exportedSettingsSignature: "same-settings"
        )
      },
      currentSettingsSignature: { "same-settings" }
    )
    defer { coordinator.stop() }

    coordinator.start()
    try coordinator.syncNow(reason: .manual)
    notificationCenter.post(name: UserDefaults.didChangeNotification, object: nil)
    try await Task.sleep(nanoseconds: 80_000_000)

    XCTAssertEqual(syncCount, 1)
  }

  func testDefaultsChangeSignatureIsComputedOnceAfterDebounceNotPerRequest() async throws {
    let fileURL = temporaryConfigURL()
    var signatureCount = 0
    let coordinator = makeCoordinator(
      debounceInterval: 0.05,
      sync: {
        SnapzyConfigurationSyncResult(
          status: .synced,
          fileURL: fileURL,
          exportedSettingsSignature: "old"
        )
      },
      currentSettingsSignature: {
        signatureCount += 1
        return "new"
      }
    )
    defer { coordinator.stop() }

    coordinator.start()
    try coordinator.syncNow(reason: .manual)
    XCTAssertEqual(signatureCount, 0)

    coordinator.scheduleSync(reason: .defaultsChanged)
    coordinator.scheduleSync(reason: .defaultsChanged)
    coordinator.scheduleSync(reason: .defaultsChanged)
    XCTAssertEqual(signatureCount, 0)

    try await Task.sleep(nanoseconds: 150_000_000)
    XCTAssertEqual(signatureCount, 1)
  }

  func testManualSyncStatusWinsOverOlderInFlightBackgroundSync() async throws {
    let fileURL = temporaryConfigURL()
    let backgroundStarted = expectation(description: "background sync started")
    var resumeBackground: CheckedContinuation<Void, Never>?
    var manualSyncCount = 0
    let coordinator = makeCoordinator(
      sync: {
        manualSyncCount += 1
        return SnapzyConfigurationSyncResult(
          status: .synced,
          fileURL: fileURL,
          exportedSettingsSignature: "manual"
        )
      },
      backgroundSync: {
        backgroundStarted.fulfill()
        await withCheckedContinuation { continuation in
          resumeBackground = continuation
        }
        return SnapzyConfigurationSyncResult(
          status: .needsConfirmation,
          fileURL: fileURL,
          exportedSettingsSignature: "background"
        )
      },
      currentSettingsSignature: { "manual" }
    )
    defer { coordinator.stop() }

    coordinator.start()
    let backgroundTask = Task { @MainActor in
      try await coordinator.syncNowInBackground(reason: .defaultsChanged)
    }
    await fulfillment(of: [backgroundStarted], timeout: 1.0)

    let result = try coordinator.syncNow(reason: .openConfig)
    XCTAssertEqual(result.status, .synced)
    XCTAssertEqual(manualSyncCount, 1)

    resumeBackground?.resume()
    _ = try await backgroundTask.value

    guard case .synced = coordinator.status else {
      XCTFail("Expected newer manual sync status to remain visible")
      return
    }
  }

  func testFlushPendingSyncRunsWhenBackgroundSyncIsInFlight() async throws {
    let fileURL = temporaryConfigURL()
    let backgroundStarted = expectation(description: "background sync started")
    var resumeBackground: CheckedContinuation<Void, Never>?
    var flushSyncCount = 0
    let coordinator = makeCoordinator(
      sync: {
        flushSyncCount += 1
        return SnapzyConfigurationSyncResult(
          status: .synced,
          fileURL: fileURL,
          exportedSettingsSignature: "flush"
        )
      },
      backgroundSync: {
        backgroundStarted.fulfill()
        await withCheckedContinuation { continuation in
          resumeBackground = continuation
        }
        return SnapzyConfigurationSyncResult(
          status: .synced,
          fileURL: fileURL,
          exportedSettingsSignature: "background"
        )
      },
      currentSettingsSignature: { "flush" }
    )
    defer { coordinator.stop() }

    coordinator.start()
    let backgroundTask = Task { @MainActor in
      try await coordinator.syncNowInBackground(reason: .defaultsChanged)
    }
    await fulfillment(of: [backgroundStarted], timeout: 1.0)

    let result = try coordinator.flushPendingSync(reason: .appTerminate)
    XCTAssertEqual(result?.status, .synced)
    XCTAssertEqual(flushSyncCount, 1)

    resumeBackground?.resume()
    _ = try await backgroundTask.value
  }

  func testFailedSyncSkipsUnrelatedDefaultsChangesUntilSettingsChange() async throws {
    enum WriteError: Error { case readOnlyTarget }
    final class SignatureBox { var value = "v1" }

    let notificationCenter = NotificationCenter()
    var syncCount = 0
    let signature = SignatureBox()
    let coordinator = makeCoordinator(
      notificationCenter: notificationCenter,
      debounceInterval: 0.01,
      sync: {
        syncCount += 1
        throw WriteError.readOnlyTarget
      },
      currentSettingsSignature: { signature.value }
    )
    defer { coordinator.stop() }

    coordinator.start()
    XCTAssertThrowsError(try coordinator.syncNow(reason: .manual))
    XCTAssertEqual(syncCount, 1)

    notificationCenter.post(name: UserDefaults.didChangeNotification, object: nil)
    try await Task.sleep(nanoseconds: 80_000_000)
    XCTAssertEqual(syncCount, 1)
    guard case .failed = coordinator.status else {
      XCTFail("Expected failed status to remain visible after unrelated defaults change, got \(coordinator.status)")
      return
    }

    signature.value = "v2"
    notificationCenter.post(name: UserDefaults.didChangeNotification, object: nil)
    try await Task.sleep(nanoseconds: 80_000_000)
    XCTAssertEqual(syncCount, 2)
  }

  func testFailedBackgroundSyncStillRunsFollowUpWhenSettingsChangeInFlight() async throws {
    enum WriteError: Error { case transient }
    final class SignatureBox { var value = "v1" }

    let fileURL = temporaryConfigURL()
    let started = expectation(description: "first sync started")
    var resumeFirst: CheckedContinuation<Void, Never>?
    var attempts = 0
    let signature = SignatureBox()
    let coordinator = makeCoordinator(
      debounceInterval: 0.01,
      backgroundSync: {
        attempts += 1
        if attempts == 1 {
          started.fulfill()
          await withCheckedContinuation { resumeFirst = $0 }
          throw WriteError.transient
        }
        return SnapzyConfigurationSyncResult(
          status: .synced,
          fileURL: fileURL,
          exportedSettingsSignature: signature.value
        )
      },
      currentSettingsSignature: { signature.value }
    )
    defer { coordinator.stop() }

    coordinator.start()
    let firstTask = Task { @MainActor in
      try? await coordinator.syncNowInBackground(reason: .defaultsChanged)
    }
    await fulfillment(of: [started], timeout: 1.0)

    // Settings change while the first write is in flight and about to fail.
    signature.value = "v2"
    coordinator.scheduleSync(reason: .defaultsChanged)
    resumeFirst?.resume()
    _ = await firstTask.value

    try await Task.sleep(nanoseconds: 80_000_000)
    XCTAssertEqual(attempts, 2)
    guard case .synced = coordinator.status else {
      XCTFail("Expected follow-up sync for v2 to succeed, got \(coordinator.status)")
      return
    }
  }

  /// Issue #867: each sync writes the applied signature to defaults, which posts
  /// `didChangeNotification`. When the export differs run to run, that write
  /// must not schedule another sync, or the app syncs every ~2s forever.
  func testOwnBookkeepingWriteDoesNotRetriggerSyncWhenExportVaries() async throws {
    let fileURL = temporaryConfigURL()
    let notificationCenter = NotificationCenter()
    var syncCount = 0
    var exportRun = 0
    var snapshotReads = 0
    let coordinator = makeCoordinator(
      notificationCenter: notificationCenter,
      debounceInterval: 0.01,
      sync: {
        syncCount += 1
        exportRun += 1
        // What `markCurrentFileApplied` does after writing config.toml.
        notificationCenter.post(name: UserDefaults.didChangeNotification, object: nil)
        return SnapzyConfigurationSyncResult(
          status: .synced,
          fileURL: fileURL,
          exportedSettingsSignature: "export-\(exportRun)"
        )
      },
      currentSettingsSignature: {
        exportRun += 1
        return "export-\(exportRun)"
      },
      defaultsSnapshot: {
        snapshotReads += 1
        return ["capture.format": "png"] as NSDictionary
      }
    )
    defer { coordinator.stop() }

    coordinator.start()
    coordinator.scheduleSync(reason: .defaultsChanged)
    // One read in `beginSync`, one when the self-triggered debounce is skipped.
    try await waitUntil { snapshotReads >= 2 && coordinator.status == .idle }
    // Room for a loop to show itself: each turn takes one 10 ms debounce.
    try await Task.sleep(nanoseconds: 150_000_000)

    XCTAssertEqual(syncCount, 1, "The sync's own defaults write re-triggered it")
    XCTAssertEqual(coordinator.status, .idle)
  }

  func testStoredDefaultsChangeAfterSyncStillSyncs() async throws {
    let fileURL = temporaryConfigURL()
    let notificationCenter = NotificationCenter()
    var syncCount = 0
    var storedDefaults: NSDictionary = ["capture.format": "png"]
    let coordinator = makeCoordinator(
      notificationCenter: notificationCenter,
      debounceInterval: 0.01,
      sync: {
        syncCount += 1
        return SnapzyConfigurationSyncResult(
          status: .synced,
          fileURL: fileURL,
          exportedSettingsSignature: "sync-\(syncCount)"
        )
      },
      currentSettingsSignature: { "changed" },
      defaultsSnapshot: { storedDefaults }
    )
    defer { coordinator.stop() }

    coordinator.start()
    try coordinator.syncNow(reason: .manual)
    storedDefaults = ["capture.format": "jpeg"]
    notificationCenter.post(name: UserDefaults.didChangeNotification, object: nil)

    try await waitUntil { syncCount == 2 }
  }

  /// A setting changed while a sync runs must not be skipped: the snapshot is
  /// read before the export, so it still differs afterwards.
  func testDefaultsChangedDuringBackgroundSyncStillSyncsAgain() async throws {
    let fileURL = temporaryConfigURL()
    let notificationCenter = NotificationCenter()
    var syncCount = 0
    var storedDefaults: NSDictionary = ["capture.format": "png"]
    let coordinator = makeCoordinator(
      notificationCenter: notificationCenter,
      debounceInterval: 0.01,
      backgroundSync: {
        syncCount += 1
        if syncCount == 1 {
          storedDefaults = ["capture.format": "jpeg"]
          notificationCenter.post(name: UserDefaults.didChangeNotification, object: nil)
        }
        return SnapzyConfigurationSyncResult(
          status: .synced,
          fileURL: fileURL,
          exportedSettingsSignature: "sync-\(syncCount)"
        )
      },
      currentSettingsSignature: { "changed" },
      defaultsSnapshot: { storedDefaults }
    )
    defer { coordinator.stop() }

    coordinator.start()
    coordinator.scheduleSync(reason: .defaultsChanged)

    try await waitUntil { syncCount == 2 }
  }

  func testPersistentDefaultsSnapshotIgnoresSyncBookkeepingKeys() throws {
    let suiteName = "snapzy-config-sync-snapshot-\(UUID().uuidString)"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
    defer { defaults.removePersistentDomain(forName: suiteName) }
    defaults.set("png", forKey: "capture.format")
    defaults.set("signature-a", forKey: PreferencesKeys.configurationLastAppliedSignature)

    let before = try XCTUnwrap(
      SnapzyConfigurationSyncCoordinator.persistentDefaultsSnapshot(defaults: defaults, domainName: suiteName)
    )
    defaults.set("signature-b", forKey: PreferencesKeys.configurationLastAppliedSignature)
    defaults.set(["x": 100, "y": 200, "width": 800, "height": 600], forKey: PreferencesKeys.screenshotLastAreaRect)
    defaults.set(["x": 120, "y": 240, "width": 700, "height": 500], forKey: PreferencesKeys.recordingLastAreaRect)
    defaults.set("{500, 300}", forKey: PreferencesKeys.recordingHoverBarFrameOrigin)
    defaults.set("/Users/test/Receipts", forKey: CaptureSaveAsPrompter.lastDirectoryKey(.screenshot))
    defaults.set("/Users/test/Recordings", forKey: CaptureSaveAsPrompter.lastDirectoryKey(.recording))
    let afterBookkeeping = try XCTUnwrap(
      SnapzyConfigurationSyncCoordinator.persistentDefaultsSnapshot(defaults: defaults, domainName: suiteName)
    )
    defaults.set("jpeg", forKey: "capture.format")
    let afterSetting = try XCTUnwrap(
      SnapzyConfigurationSyncCoordinator.persistentDefaultsSnapshot(defaults: defaults, domainName: suiteName)
    )

    XCTAssertEqual(before, afterBookkeeping)
    XCTAssertNotEqual(before, afterSetting)
  }

  private func makeCoordinator(
    notificationCenter: NotificationCenter = NotificationCenter(),
    debounceInterval: TimeInterval = 0.01,
    sync: @escaping @MainActor () throws -> SnapzyConfigurationSyncResult = {
      SnapzyConfigurationSyncResult(status: .alreadyCurrent, fileURL: URL(fileURLWithPath: "/tmp/config.toml"))
    },
    backgroundSync: (@MainActor () async throws -> SnapzyConfigurationSyncResult)? = nil,
    confirmedSync: @escaping @MainActor (URL?, String?) throws -> URL = { url, _ in
      url ?? URL(fileURLWithPath: "/tmp/config.toml")
    },
    currentSettingsSignature: @escaping @MainActor () -> String = { "" },
    defaultsSnapshot: @escaping @MainActor () -> NSDictionary? = { nil }
  ) -> SnapzyConfigurationSyncCoordinator {
    SnapzyConfigurationSyncCoordinator(
      notificationCenter: notificationCenter,
      debounceInterval: debounceInterval,
      syncManagedConfigIfSafe: sync,
      syncManagedConfigIfSafeInBackground: backgroundSync,
      syncCurrentSettingsAfterConfirmation: confirmedSync,
      currentSettingsSignature: currentSettingsSignature,
      defaultsSnapshot: defaultsSnapshot
    )
  }

  /// Polls `condition` on the main actor; fails the test after `timeout`.
  private func waitUntil(
    timeout: TimeInterval = 2,
    file: StaticString = #filePath,
    line: UInt = #line,
    _ condition: @MainActor () -> Bool
  ) async throws {
    let deadline = Date().addingTimeInterval(timeout)
    while !condition() {
      guard Date() < deadline else {
        XCTFail("Timed out waiting for condition", file: file, line: line)
        return
      }
      try await Task.sleep(nanoseconds: 10_000_000)
    }
  }

  private func temporaryConfigURL() -> URL {
    FileManager.default.temporaryDirectory
      .appendingPathComponent("snapzy-config-sync-\(UUID().uuidString).toml")
  }
}
