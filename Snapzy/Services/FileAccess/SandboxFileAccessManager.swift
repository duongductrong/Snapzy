//
//  SandboxFileAccessManager.swift
//  Snapzy
//
//  Handles export directory persistence and security-scoped access for sandbox mode.
//

import AppKit
import Foundation
import os.log

private let logger = Logger(subsystem: "Snapzy", category: "SandboxFileAccess")

@MainActor
final class SandboxFileAccessManager {
  static let shared = SandboxFileAccessManager()

  private let defaults: UserDefaults
  private let isSandboxedOverride: Bool?
  private let exportLocationResetHandler: ((URL) -> Void)?
  private var didPromptForMissingExportPermissionThisSession = false
  private var didAttemptLegacyMigrationThisSession = false
  /// Last stored export path already checked against the Trash (see `ensureExportLocationInitialized`).
  private var verifiedOutsideTrashPath: String?

  private convenience init() {
    self.init(defaults: .standard)
  }

  /// - Parameters:
  ///   - isSandboxed: overrides the runtime sandbox check (tests).
  ///   - onExportLocationReset: replaces the default "folder reset" toast (tests).
  init(
    defaults: UserDefaults,
    isSandboxed: Bool? = nil,
    onExportLocationReset: ((URL) -> Void)? = nil
  ) {
    self.defaults = defaults
    self.isSandboxedOverride = isSandboxed
    self.exportLocationResetHandler = onExportLocationReset
  }

  /// Explicit and nonisolated: the synthesized main-actor deinit hops through the
  /// back-deployed swift_task_deinitOnExecutor, which aborts on macOS 13-15 (#668).
  /// Matters now that tests create and release instances (the singleton never deallocates).
  nonisolated deinit {}

  // MARK: - Trash detection

  /// True when `url` lives in a Trash folder (`~/.Trash`, `/Volumes/X/.Trashes/<uid>`).
  /// Path components are checked first because `getRelationship` can throw without
  /// Trash access; it is only a secondary signal.
  nonisolated static func isInsideTrash(_ url: URL, fileManager: FileManager = .default) -> Bool {
    let candidates = [url.standardizedFileURL, url.standardizedFileURL.resolvingSymlinksInPath()]
    for candidate in candidates {
      let components = candidate.pathComponents
      if components.contains(".Trash") || components.contains(".Trashes") {
        return true
      }
    }

    var relationship: FileManager.URLRelationship = .other
    if (try? fileManager.getRelationship(
      &relationship,
      of: .trashDirectory,
      in: .userDomainMask,
      toItemAt: url.standardizedFileURL
    )) != nil {
      return relationship == .contains || relationship == .same
    }
    return false
  }

  struct ScopedAccess: Sendable {
    let url: URL
    private let accessURL: URL
    private let didStartAccessing: Bool

    init(url: URL, accessURL: URL, didStartAccessing: Bool) {
      self.url = url
      self.accessURL = accessURL
      self.didStartAccessing = didStartAccessing
    }

    nonisolated func stop() {
      if didStartAccessing {
        accessURL.stopAccessingSecurityScopedResource()
      }
    }
  }

  var defaultExportDirectory: URL {
    if let desktop = FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask).first {
      return desktop.appendingPathComponent("Snapzy", isDirectory: true)
    }
    return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Snapzy", isDirectory: true)
  }

  func ensureExportLocationInitialized() {
    let storedPath = defaults.string(forKey: PreferencesKeys.exportLocation) ?? ""
    if storedPath.isEmpty {
      defaults.set(defaultExportDirectory.path, forKey: PreferencesKeys.exportLocation)
      DiagnosticLogger.shared.log(
        .info,
        .fileAccess,
        "Default export location initialized",
        context: ["directory": defaultExportDirectory.lastPathComponent]
      )
    } else if storedPath != verifiedOutsideTrashPath {
      // `isInsideTrash` asks the file system for the volume's Trash
      // (`getRelationship`), which blocked the main thread for 1.2 s on a loaded
      // Mac. Every capture and every TOML sync reads the export path, so check a
      // stored path once. The answer only depends on the path string: a folder
      // moved to the Trash leaves the stored path pointing at nothing.
      if Self.isInsideTrash(URL(fileURLWithPath: storedPath, isDirectory: true)) {
        // Heals installs where a stale bookmark already persisted a Trash path.
        resetExportLocationToDefault(reason: "persisted path is inside the Trash")
      } else {
        verifiedOutsideTrashPath = storedPath
      }
    }

    if !isRunningSandboxed {
      // Unsandboxed: the path is the source of truth. A leftover bookmark follows the
      // folder inode (e.g. into the Trash) and would override the path.
      if defaults.data(forKey: PreferencesKeys.exportLocationBookmark) != nil {
        defaults.removeObject(forKey: PreferencesKeys.exportLocationBookmark)
      }
      return
    }
    migrateLegacyPathBookmarkIfPossible()
  }

  /// Resets the export folder to the default and tells the user. Never persists a Trash path.
  private func resetExportLocationToDefault(reason: String) {
    let directory = defaultExportDirectory
    defaults.set(directory.path, forKey: PreferencesKeys.exportLocation)
    defaults.removeObject(forKey: PreferencesKeys.exportLocationBookmark)
    didPromptForMissingExportPermissionThisSession = false
    DiagnosticLogger.shared.log(
      .warning,
      .fileAccess,
      "Export directory reset to default",
      context: ["reason": reason, "directory": directory.lastPathComponent]
    )

    if let exportLocationResetHandler {
      exportLocationResetHandler(directory)
    } else {
      AppToastManager.shared.show(
        message: L10n.FileAccess.exportFolderResetToast,
        style: .warning,
        position: .bottomCenter,
        duration: 5
      )
    }
  }

  var exportLocationPath: String {
    ensureExportLocationInitialized()
    return defaults.string(forKey: PreferencesKeys.exportLocation) ?? defaultExportDirectory.path
  }

  var exportLocationURL: URL {
    URL(fileURLWithPath: exportLocationPath, isDirectory: true)
  }

  var hasPersistedExportPermission: Bool {
    ensureExportLocationInitialized()
    guard isRunningSandboxed else {
      return true
    }

    guard let bookmarkURL = resolveExportBookmarkURL(removeInvalidBookmark: true) else {
      return false
    }

    let didStart = bookmarkURL.startAccessingSecurityScopedResource()
    if didStart {
      bookmarkURL.stopAccessingSecurityScopedResource()
      return true
    }

    // A failed startAccessing means the persisted scope is unusable.
    // Require user to re-grant via folder picker.
    return false
  }

  func resolvedExportDirectoryURL() -> URL {
    guard isRunningSandboxed else {
      return exportLocationURL
    }
    if let bookmarkURL = resolveExportBookmarkURL(removeInvalidBookmark: true) {
      return bookmarkURL
    }
    return exportLocationURL
  }

  @discardableResult
  func setExportDirectory(_ url: URL) -> Bool {
    let normalizedURL = url.standardizedFileURL

    guard !Self.isInsideTrash(normalizedURL) else {
      DiagnosticLogger.shared.log(
        .warning,
        .fileAccess,
        "Export directory rejected; folder is inside the Trash",
        context: ["directory": normalizedURL.lastPathComponent]
      )
      return false
    }

    guard isRunningSandboxed else {
      // Unsandboxed: persist the path only. A bookmark would track the folder inode
      // and override this path if the folder is moved or trashed.
      defaults.set(normalizedURL.path, forKey: PreferencesKeys.exportLocation)
      defaults.removeObject(forKey: PreferencesKeys.exportLocationBookmark)
      didPromptForMissingExportPermissionThisSession = false
      DiagnosticLogger.shared.log(
        .info,
        .fileAccess,
        "Export directory saved",
        context: ["directory": normalizedURL.lastPathComponent]
      )
      return true
    }

    do {
      let bookmarkData = try normalizedURL.bookmarkData(
        options: .withSecurityScope,
        includingResourceValuesForKeys: nil,
        relativeTo: nil
      )
      defaults.set(normalizedURL.path, forKey: PreferencesKeys.exportLocation)
      defaults.set(bookmarkData, forKey: PreferencesKeys.exportLocationBookmark)
      didPromptForMissingExportPermissionThisSession = false
      DiagnosticLogger.shared.log(
        .info,
        .fileAccess,
        "Export directory bookmark saved",
        context: ["directory": normalizedURL.lastPathComponent]
      )
      return true
    } catch {
      DiagnosticLogger.shared.logError(
        .fileAccess,
        error,
        "Export directory bookmark save failed",
        context: ["directory": normalizedURL.lastPathComponent]
      )
      return false
    }
  }

  @discardableResult
  func chooseExportDirectory(
    message: String = L10n.FileAccess.chooseCapturesFolderMessage,
    prompt: String = L10n.FileAccess.grantAccessPrompt,
    directoryURL: URL? = nil
  ) -> URL? {
    ensureExportLocationInitialized()

    let panel = NSOpenPanel()
    panel.canChooseDirectories = true
    panel.canChooseFiles = false
    panel.canCreateDirectories = true
    panel.allowsMultipleSelection = false
    panel.message = message
    panel.prompt = prompt
    panel.directoryURL = directoryURL ?? defaultExportDirectory

    DiagnosticLogger.shared.log(.info, .fileAccess, "Export directory picker opened")
    if panel.runModal() == .OK, let selectedURL = panel.url {
      guard setExportDirectory(selectedURL) else {
        showBookmarkSaveFailedAlert()
        return nil
      }
      DiagnosticLogger.shared.log(
        .info,
        .fileAccess,
        "Export directory picker accepted",
        context: ["directory": selectedURL.standardizedFileURL.lastPathComponent]
      )
      return selectedURL.standardizedFileURL
    }
    DiagnosticLogger.shared.log(.debug, .fileAccess, "Export directory picker cancelled")
    return nil
  }

  func ensureExportDirectoryForOperation(promptMessage: String) -> URL? {
    ensureExportLocationInitialized()

    guard isRunningSandboxed else {
      return resolvedExportDirectoryURL()
    }

    if hasPersistedExportPermission {
      DiagnosticLogger.shared.log(.debug, .fileAccess, "Export directory permission already available")
      return resolvedExportDirectoryURL()
    }

    // If user dismissed runtime picker once in this app session, avoid re-prompt loops.
    guard !didPromptForMissingExportPermissionThisSession else {
      DiagnosticLogger.shared.log(.warning, .fileAccess, "Export directory permission prompt suppressed for session")
      return nil
    }
    didPromptForMissingExportPermissionThisSession = true

    DiagnosticLogger.shared.log(.warning, .fileAccess, "Export directory permission missing; prompting user")
    return chooseExportDirectory(
      message: promptMessage,
      prompt: L10n.FileAccess.chooseFolderPrompt,
      directoryURL: resolvedExportDirectoryURL()
    )
  }

  func beginAccessingURL(_ targetURL: URL) -> ScopedAccess {
    let scopeURL = resolveURLForScopedAccess(targetURL)
    var accessURL = scopeURL
    var didStartAccessing = scopeURL.startAccessingSecurityScopedResource()

    // Fallback to target URL if bookmark-scope start failed.
    if !didStartAccessing && scopeURL.standardizedFileURL != targetURL.standardizedFileURL {
      didStartAccessing = targetURL.startAccessingSecurityScopedResource()
      if didStartAccessing {
        accessURL = targetURL
      }
    }

    if !didStartAccessing && isRunningSandboxed {
      logger.error(
        "Failed to start security-scoped access for target: \(targetURL.path, privacy: .public)"
      )
      DiagnosticLogger.shared.log(
        .error,
        .fileAccess,
        "Failed to start security-scoped file access",
        context: ["fileName": targetURL.lastPathComponent]
      )
    }

    return ScopedAccess(url: targetURL, accessURL: accessURL, didStartAccessing: didStartAccessing)
  }

  func withScopedAccess<T>(to targetURL: URL, _ operation: () throws -> T) rethrows -> T {
    let access = beginAccessingURL(targetURL)
    defer { access.stop() }
    return try operation()
  }

  private func resolveURLForScopedAccess(_ targetURL: URL) -> URL {
    guard let exportBookmarkURL = resolveExportBookmarkURL(removeInvalidBookmark: true) else {
      return targetURL
    }

    let targetPath = targetURL.standardizedFileURL.resolvingSymlinksInPath().path
    let bookmarkPath = exportBookmarkURL.standardizedFileURL.resolvingSymlinksInPath().path

    if targetPath == bookmarkPath || targetPath.hasPrefix(bookmarkPath + "/") {
      return exportBookmarkURL
    }
    return targetURL
  }

  private func resolveExportBookmarkURL(removeInvalidBookmark: Bool) -> URL? {
    // Bookmarks are only meaningful (and trusted) inside the sandbox.
    guard isRunningSandboxed,
      let bookmarkData = defaults.data(forKey: PreferencesKeys.exportLocationBookmark)
    else {
      return nil
    }

    var isStale = false
    do {
      let url = try URL(
        resolvingBookmarkData: bookmarkData,
        options: [.withSecurityScope],
        relativeTo: nil,
        bookmarkDataIsStale: &isStale
      ).standardizedFileURL

      // The bookmark follows the folder inode, so a deleted folder resolves into the Trash.
      if Self.isInsideTrash(url) {
        resetExportLocationToDefault(reason: "bookmark resolved inside the Trash")
        return nil
      }

      if isStale {
        _ = setExportDirectory(url)
        DiagnosticLogger.shared.log(
          .warning,
          .fileAccess,
          "Export directory bookmark was stale and refreshed",
          context: ["directory": url.lastPathComponent]
        )
      }

      return url
    } catch {
      if removeInvalidBookmark {
        defaults.removeObject(forKey: PreferencesKeys.exportLocationBookmark)
      }
      DiagnosticLogger.shared.logError(
        .fileAccess,
        error,
        "Export directory bookmark resolve failed",
        context: ["removedInvalidBookmark": removeInvalidBookmark ? "true" : "false"]
      )
      return nil
    }
  }

  private func migrateLegacyPathBookmarkIfPossible() {
    if didAttemptLegacyMigrationThisSession {
      return
    }
    didAttemptLegacyMigrationThisSession = true

    if defaults.data(forKey: PreferencesKeys.exportLocationBookmark) != nil {
      return
    }

    let legacyPath = defaults.string(forKey: PreferencesKeys.exportLocation) ?? ""
    if legacyPath.isEmpty {
      return
    }

    let legacyURL = URL(fileURLWithPath: legacyPath, isDirectory: true).standardizedFileURL
    if FileManager.default.fileExists(atPath: legacyURL.path) {
      let didMigrate = setExportDirectory(legacyURL)
      DiagnosticLogger.shared.log(
        didMigrate ? .info : .warning,
        .fileAccess,
        "Legacy export path bookmark migration attempted",
        context: [
          "directory": legacyURL.lastPathComponent,
          "success": didMigrate ? "true" : "false",
        ]
      )
    }
  }

  private func showBookmarkSaveFailedAlert() {
    DiagnosticLogger.shared.log(.warning, .fileAccess, "Export bookmark save failure alert shown")
    let alert = NSAlert()
    alert.messageText = L10n.FileAccess.bookmarkSaveFailedTitle
    alert.informativeText = L10n.FileAccess.bookmarkSaveFailedMessage
    alert.alertStyle = .warning
    alert.addButton(withTitle: L10n.Common.ok)
    alert.runModal()
  }

  private var isRunningSandboxed: Bool {
    isSandboxedOverride ?? (ProcessInfo.processInfo.environment["APP_SANDBOX_CONTAINER_ID"] != nil)
  }
}
