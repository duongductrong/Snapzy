//
//  SnapzyConfigurationService.swift
//  Snapzy
//
//  Facade for exporting and importing Snapzy TOML configuration files.
//

import Foundation

@MainActor
final class SnapzyConfigurationService {
  static let shared = SnapzyConfigurationService()
  nonisolated private static let managedConfigFileQueue = DispatchQueue(
    label: "com.trongduong.snapzy.configuration.managed-file",
    qos: .utility
  )

  private let defaults = UserDefaults.standard
  private var nextManagedConfigOperationID = 0
  private var latestManagedConfigOperationID = 0

  private init() {}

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

  private struct ManagedConfigFileSyncOutcome: Sendable {
    let result: SnapzyConfigurationSyncResult
    let sourceToMarkApplied: String?
  }

  var suggestedConfigURL: URL {
    SnapzyConfigurationPaths.suggestedConfigURL
  }

  var suggestedConfigDirectoryURL: URL {
    SnapzyConfigurationPaths.suggestedConfigDirectoryURL
  }

  var suggestedConfigParentDirectoryURL: URL {
    suggestedConfigDirectoryURL.deletingLastPathComponent()
  }

  var suggestedConfigRootDirectoryURL: URL {
    SnapzyConfigurationPaths.userHomeDirectory
  }

  var resolvedConfigFileURL: URL {
    if let fileURL = resolveBookmarkURL(forKey: PreferencesKeys.configurationFileBookmark) {
      return fileURL
    }
    if let directoryURL = resolveBookmarkURL(forKey: PreferencesKeys.configurationDirectoryBookmark) {
      return configFileURL(inDirectory: directoryURL)
    }
    return suggestedConfigURL
  }

  var hasPersistedConfigPermission: Bool {
    guard let accessURL = resolvedConfigAccessURL(for: resolvedConfigFileURL) else {
      return false
    }

    let didStart = accessURL.startAccessingSecurityScopedResource()
    if didStart {
      accessURL.stopAccessingSecurityScopedResource()
    }
    return didStart
  }

  var needsUserSelectedConfigAccess: Bool {
    isRunningSandboxed && !hasPersistedConfigPermission
  }

  func exportTOML() -> String {
    SnapzyConfigurationExporter.exportTOML()
  }

  static func syncDecision(
    fileSource: String,
    currentSource: String,
    defaults: UserDefaults = .standard
  ) -> SnapzyConfigurationSyncDecision {
    if fileSource == currentSource {
      return .alreadyCurrent
    }

    if SnapzyConfigurationAutoImporter.isCurrentFileApplied(fileSource, defaults: defaults) {
      return .syncAutomatically
    }

    return .askBeforeReplacing
  }

  func export(to url: URL) throws {
    let toml = exportTOML()
    let shouldMarkApplied = isSuggestedConfigFile(url)
    let operationID = shouldMarkApplied ? beginManagedConfigOperation() : nil
    try Self.managedConfigFileQueue.sync {
      try SnapzyConfigurationFileWriter.write(toml, to: url)
    }

    if shouldMarkApplied, let operationID {
      markCurrentFileAppliedIfLatest(toml, operationID: operationID)
    }
  }

  func importTOML(_ source: String) -> SnapzyConfigurationImportResult {
    SnapzyConfigurationImporter.importTOML(source)
  }

  func `import`(from url: URL) throws -> SnapzyConfigurationImportResult {
    let source = try String(contentsOf: url, encoding: .utf8)
    return importTOML(source)
  }

  func importBackupReplacingManagedConfig(
    from url: URL,
    managedConfigURL: URL? = nil
  ) throws -> SnapzyConfigurationImportResult {
    let source = try String(contentsOf: url, encoding: .utf8)
    let validationIssues = SnapzyConfigurationImporter.validateTOML(source)

    guard !validationIssues.contains(where: { $0.severity == .error }) else {
      return SnapzyConfigurationImportResult(appliedChangeCount: 0, issues: validationIssues)
    }

    let operationID = beginManagedConfigOperation()
    try replaceManagedConfig(with: source, at: managedConfigURL)
    let result = importTOML(source)
    if !result.hasErrors {
      markCurrentFileAppliedIfLatest(source, operationID: operationID)
    }
    return result
  }

  func restoreDefaultsReplacingManagedConfig() throws -> SnapzyConfigurationImportResult {
    let source = SnapzyConfigurationDefaultDocument.toml()
    let validationIssues = SnapzyConfigurationImporter.validateTOML(source)

    guard !validationIssues.contains(where: { $0.severity == .error }) else {
      return SnapzyConfigurationImportResult(appliedChangeCount: 0, issues: validationIssues)
    }

    let operationID = beginManagedConfigOperation()
    try replaceManagedConfig(with: source)

    let result = importTOML(source)
    if !result.hasErrors {
      AutomationStore.shared.restoreAfterCaptureDefaults()
      CloudManager.shared.clearConfiguration()
      markCurrentFileAppliedIfLatest(source, operationID: operationID)
    }
    return result
  }

  func prepareManagedConfigForOpening(at url: URL? = nil) throws -> SnapzyConfigurationSyncResult {
    try syncManagedConfigIfSafe(at: url)
  }

  func syncManagedConfigIfSafe(at url: URL? = nil) throws -> SnapzyConfigurationSyncResult {
    if url == nil && needsUserSelectedConfigAccess {
      return SnapzyConfigurationSyncResult(status: .permissionRequired, fileURL: resolvedConfigFileURL)
    }

    let operationID = beginManagedConfigOperation()
    let currentSource = exportTOML()
    let access = beginAccessingConfigFile(url)
    defer { access.stop() }

    let lastAppliedSignature = defaults.string(forKey: PreferencesKeys.configurationLastAppliedSignature)
    let outcome = try Self.managedConfigFileQueue.sync {
      try Self.syncManagedConfigFile(
        currentSource: currentSource,
        fileURL: access.url,
        lastAppliedSignature: lastAppliedSignature
      )
    }
    if let source = outcome.sourceToMarkApplied {
      markCurrentFileAppliedIfLatest(source, operationID: operationID)
    }
    return outcome.result
  }

  func syncManagedConfigIfSafeInBackground(at url: URL? = nil) async throws -> SnapzyConfigurationSyncResult {
    if url == nil && needsUserSelectedConfigAccess {
      return SnapzyConfigurationSyncResult(status: .permissionRequired, fileURL: resolvedConfigFileURL)
    }

    let operationID = beginManagedConfigOperation()
    let currentSource = exportTOML()
    let lastAppliedSignature = defaults.string(forKey: PreferencesKeys.configurationLastAppliedSignature)
    let access = beginAccessingConfigFile(url)
    defer { access.stop() }

    let fileURL = access.url
    let outcome = try await Task.detached(priority: .utility) {
      try Self.managedConfigFileQueue.sync {
        try Self.syncManagedConfigFile(
          currentSource: currentSource,
          fileURL: fileURL,
          lastAppliedSignature: lastAppliedSignature
        )
      }
    }.value

    if let source = outcome.sourceToMarkApplied {
      markCurrentFileAppliedIfLatest(source, operationID: operationID)
    }
    return outcome.result
  }

  @discardableResult
  func syncManagedConfigToCurrentSettings(at url: URL? = nil) throws -> URL {
    let operationID = beginManagedConfigOperation()
    let source = exportTOML()
    let targetURL = try replaceManagedConfig(with: source, at: url)
    markCurrentFileAppliedIfLatest(source, operationID: operationID)
    return targetURL
  }

  @discardableResult
  func syncManagedConfigToCurrentSettingsIfUnchanged(
    at url: URL? = nil,
    expectedFileSignature: String?
  ) throws -> URL {
    let operationID = beginManagedConfigOperation()
    let source = exportTOML()
    let targetURL = url ?? resolvedConfigFileURL
    let access = beginAccessingConfigFile(targetURL)
    defer { access.stop() }

    try Self.managedConfigFileQueue.sync {
      let fileManager = FileManager.default

      if let expectedFileSignature {
        guard fileManager.fileExists(atPath: targetURL.path) else {
          throw SnapzyConfigurationSyncError.fileChangedSinceConfirmation
        }
        let currentFileSource = try String(contentsOf: targetURL, encoding: .utf8)
        let currentFileSignature = SnapzyConfigurationAutoImporter.contentSignature(for: currentFileSource)
        guard currentFileSignature == expectedFileSignature else {
          throw SnapzyConfigurationSyncError.fileChangedSinceConfirmation
        }
      }

      try SnapzyConfigurationFileWriter.write(source, to: targetURL)
    }

    markCurrentFileAppliedIfLatest(source, operationID: operationID)
    return targetURL
  }

  @discardableResult
  func replaceManagedConfig(with source: String, at url: URL? = nil) throws -> URL {
    let targetURL = url ?? resolvedConfigFileURL
    let access = beginAccessingConfigFile(targetURL)
    defer { access.stop() }

    try Self.managedConfigFileQueue.sync {
      try SnapzyConfigurationFileWriter.write(source, to: targetURL)
    }
    return targetURL
  }

  @discardableResult
  func ensureSuggestedConfigExists() throws -> URL {
    try ensureConfigExists(at: resolvedConfigFileURL)
  }

  @discardableResult
  func ensureConfigExists(at url: URL) throws -> URL {
    let access = beginAccessingConfigFile(url)
    defer { access.stop() }

    let toml = exportTOML()
    let shouldMarkApplied = isSuggestedConfigFile(url)
    var didCreateFile = false
    try Self.managedConfigFileQueue.sync {
      let fileManager = FileManager.default

      if !fileManager.fileExists(atPath: url.path) {
        try SnapzyConfigurationFileWriter.write(toml, to: url)
        didCreateFile = true
      }
    }
    if didCreateFile && shouldMarkApplied {
      let operationID = beginManagedConfigOperation()
      markCurrentFileAppliedIfLatest(toml, operationID: operationID)
    }

    return url
  }

  func configFileURL(inDirectory directoryURL: URL) -> URL {
    directoryURL
      .standardizedFileURL
      .appendingPathComponent("config.toml")
  }

  func isSuggestedConfigDirectory(_ url: URL) -> Bool {
    normalizedPath(url) == normalizedPath(suggestedConfigDirectoryURL)
  }

  func isSuggestedConfigParentDirectory(_ url: URL) -> Bool {
    normalizedPath(url) == normalizedPath(suggestedConfigParentDirectoryURL)
  }

  func isSuggestedConfigRootDirectory(_ url: URL) -> Bool {
    normalizedPath(url) == normalizedPath(suggestedConfigRootDirectoryURL)
  }

  func isSuggestedConfigFile(_ url: URL) -> Bool {
    normalizedPath(url) == normalizedPath(suggestedConfigURL)
  }

  func rememberConfigFileAccess(_ url: URL) throws {
    try rememberAccess(to: url, key: PreferencesKeys.configurationFileBookmark)
  }

  func rememberConfigDirectoryAccess(_ url: URL) throws {
    try rememberAccess(to: url, key: PreferencesKeys.configurationDirectoryBookmark)
  }

  func beginAccessingConfigFile(_ targetURL: URL? = nil) -> ScopedAccess {
    let fileURL = targetURL?.standardizedFileURL ?? resolvedConfigFileURL
    let accessURL = resolvedConfigAccessURL(for: fileURL) ?? fileURL
    let didStart = accessURL.startAccessingSecurityScopedResource()
    return ScopedAccess(url: fileURL, accessURL: accessURL, didStartAccessing: didStart)
  }

  private func rememberAccess(to url: URL, key: String) throws {
    let bookmarkData = try url.standardizedFileURL.bookmarkData(
      options: .withSecurityScope,
      includingResourceValuesForKeys: nil,
      relativeTo: nil
    )
    defaults.set(bookmarkData, forKey: key)
  }

  private func beginManagedConfigOperation() -> Int {
    nextManagedConfigOperationID += 1
    latestManagedConfigOperationID = nextManagedConfigOperationID
    return nextManagedConfigOperationID
  }

  private func markCurrentFileAppliedIfLatest(_ source: String, operationID: Int) {
    guard operationID == latestManagedConfigOperationID else { return }
    SnapzyConfigurationAutoImporter.markCurrentFileApplied(source, defaults: defaults)
  }

  private func resolvedConfigAccessURL(for targetURL: URL) -> URL? {
    if let fileURL = resolveBookmarkURL(forKey: PreferencesKeys.configurationFileBookmark),
       normalizedPath(fileURL) == normalizedPath(targetURL) {
      return fileURL
    }

    if let directoryURL = resolveBookmarkURL(forKey: PreferencesKeys.configurationDirectoryBookmark) {
      let targetPath = normalizedPath(targetURL)
      let directoryPath = normalizedPath(directoryURL)
      if targetPath == directoryPath || targetPath.hasPrefix(directoryPath + "/") {
        return directoryURL
      }
    }

    return nil
  }

  private func resolveBookmarkURL(forKey key: String, removeInvalidBookmark: Bool = true) -> URL? {
    guard let bookmarkData = defaults.data(forKey: key) else {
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

      if isStale {
        try? rememberAccess(to: url, key: key)
      }

      return url
    } catch {
      if removeInvalidBookmark {
        defaults.removeObject(forKey: key)
      }
      return nil
    }
  }

  nonisolated private static func syncManagedConfigFile(
    currentSource: String,
    fileURL: URL,
    lastAppliedSignature: String?
  ) throws -> ManagedConfigFileSyncOutcome {
    let fileManager = FileManager.default

    let currentSignature = SnapzyConfigurationAutoImporter.contentSignature(for: currentSource)
    guard fileManager.fileExists(atPath: fileURL.path) else {
      try SnapzyConfigurationFileWriter.write(currentSource, to: fileURL)
      return ManagedConfigFileSyncOutcome(
        result: SnapzyConfigurationSyncResult(
          status: .synced,
          fileURL: fileURL,
          observedFileSignature: nil,
          exportedSettingsSignature: currentSignature
        ),
        sourceToMarkApplied: currentSource
      )
    }

    let fileSource = try String(contentsOf: fileURL, encoding: .utf8)
    let fileSignature = SnapzyConfigurationAutoImporter.contentSignature(for: fileSource)
    if fileSource == currentSource {
      return ManagedConfigFileSyncOutcome(
        result: SnapzyConfigurationSyncResult(
          status: .alreadyCurrent,
          fileURL: fileURL,
          observedFileSignature: fileSignature,
          exportedSettingsSignature: currentSignature
        ),
        sourceToMarkApplied: fileSource
      )
    }

    if lastAppliedSignature == fileSignature {
      try SnapzyConfigurationFileWriter.write(currentSource, to: fileURL)
      return ManagedConfigFileSyncOutcome(
        result: SnapzyConfigurationSyncResult(
          status: .synced,
          fileURL: fileURL,
          observedFileSignature: fileSignature,
          exportedSettingsSignature: currentSignature
        ),
        sourceToMarkApplied: currentSource
      )
    }

    return ManagedConfigFileSyncOutcome(
      result: SnapzyConfigurationSyncResult(
        status: .needsConfirmation,
        fileURL: fileURL,
        observedFileSignature: fileSignature,
        exportedSettingsSignature: currentSignature
      ),
      sourceToMarkApplied: nil
    )
  }

  private func normalizedPath(_ url: URL) -> String {
    url.standardizedFileURL.resolvingSymlinksInPath().path
  }

  private var isRunningSandboxed: Bool {
    ProcessInfo.processInfo.environment["APP_SANDBOX_CONTAINER_ID"] != nil
  }
}
