//
//  LoginItemManager.swift
//  Snapzy
//
//  Wrapper for SMAppService to manage launch at login
//

import Foundation
import ServiceManagement

/// Manages the app's login item status using SMAppService
struct LoginItemManager {
  /// `SMAppService.status` is a synchronous XPC round trip to smd that took
  /// 1.2-1.6 s under load. The TOML config sync reads it on the main thread after
  /// every capture (the last-area rect is a UserDefaults write), which froze clicks
  /// on the Quick Access card. Cache it: launch and the settings page refresh it
  /// off the main thread, and `setEnabled` stores the value it just set.
  nonisolated private static let cacheLock = NSLock()
  nonisolated(unsafe) private static var cachedIsEnabled: Bool?

  nonisolated private static func storeCached(_ value: Bool) {
    cacheLock.lock()
    cachedIsEnabled = value
    cacheLock.unlock()
  }

  nonisolated private static func readCached() -> Bool? {
    cacheLock.lock()
    defer { cacheLock.unlock() }
    return cachedIsEnabled
  }

  /// Ask smd for the real status off the main thread, update the cache and return it.
  @discardableResult
  nonisolated static func refreshedStatus() async -> Bool {
    await Task.detached(priority: .utility) {
      let value = SMAppService.mainApp.status == .enabled
      storeCached(value)
      return value
    }.value
  }

  /// Enable or disable launch at login
  static func setEnabled(_ enabled: Bool) {
    do {
      if enabled {
        try SMAppService.mainApp.register()
      } else {
        try SMAppService.mainApp.unregister()
      }
      storeCached(enabled)
      DiagnosticLogger.shared.log(
        .info,
        .preferences,
        "Launch at login preference updated",
        context: ["enabled": enabled ? "true" : "false"]
      )
      SnapzyConfigurationSyncCoordinator.shared.scheduleSync(reason: .explicitChange)
    } catch {
      // The status after a failed register/unregister is unknown: re-read it off main.
      Task { await refreshedStatus() }
      DiagnosticLogger.shared.logError(
        .preferences,
        error,
        "Launch at login preference update failed",
        context: ["enabled": enabled ? "true" : "false"]
      )
    }
  }

  /// Check if launch at login is currently enabled (cached; see `refreshedStatus`).
  nonisolated static var isEnabled: Bool {
    if let cached = readCached() {
      return cached
    }
    let value = SMAppService.mainApp.status == .enabled
    storeCached(value)
    return value
  }
}
