//
//  TempCaptureManager.swift
//  Snapzy
//
//  Manages temporary capture files for the "Auto-save" toggle.
//  When auto-save is OFF, captures are stored in a temp directory.
//  Users can manually save via Quick Access Card or dismiss to delete.
//

import Foundation
import os.log

private let logger = Logger(subsystem: "Snapzy", category: "TempCaptureManager")

struct RecordingSavePlan {
  let finalDirectory: URL
  let processingDirectory: URL
  let autoSaveEnabled: Bool
}

/// Manages lifecycle of temporary capture files when auto-save is disabled
@MainActor
final class TempCaptureManager {
  static let shared = TempCaptureManager()

  private let preferences: PreferencesProviding
  private let fileAccess: SandboxFileAccessing
  private let defaults: UserDefaults
  private let referencedHistoryPathsProvider: () -> Set<String>?

  /// Temp directory for unsaved captures (Application Support/Snapzy/Captures/).
  /// Uses Application Support instead of /tmp/ so macOS won't purge files
  /// during drag-and-drop — same pattern as CleanShot X.
  let tempCaptureDirectory: URL

  init(
    preferences: PreferencesProviding? = nil,
    fileAccess: SandboxFileAccessing? = nil,
    defaults: UserDefaults = .standard,
    tempCaptureDirectory: URL? = nil,
    referencedHistoryPaths: (() -> Set<String>?)? = nil
  ) {
    self.preferences = preferences ?? PreferencesManager.shared
    self.fileAccess = fileAccess ?? SandboxFileAccessManager.shared
    self.defaults = defaults
    self.referencedHistoryPathsProvider = referencedHistoryPaths ?? {
      CaptureHistoryStore.shared.referencedFilePaths()
    }
    let directory = tempCaptureDirectory ?? Self.tempCaptureRootDirectory()
    try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    self.tempCaptureDirectory = directory
  }

  /// Explicit and nonisolated: the synthesized main-actor deinit hops through the
  /// back-deployed swift_task_deinitOnExecutor, which aborts on macOS 13-15 (#668).
  nonisolated deinit {}

  /// Per-session writer processing space for recordings. AVAssetWriter can create
  /// sidecar processing files beside the output URL, so recordings always write here first.
  private let recordingProcessingDirectory: URL = {
    let root = TempCaptureManager.tempCaptureRootDirectory()
      .appendingPathComponent("RecordingProcessing", isDirectory: true)
    try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    return root
  }()

  // MARK: - Public API

  /// Resolve save directory based on auto-save toggle state.
  /// Returns temp directory if auto-save is OFF, export directory if ON.
  /// - Parameter saveOverride: an automation's own Save choice; `nil` uses the
  ///   after-capture Save preference.
  func resolveSaveDirectory(
    for captureType: CaptureType,
    exportDirectory: URL,
    saveOverride: Bool? = nil
  ) -> URL {
    let autoSaveEnabled = saveOverride ?? preferences.isActionEnabled(.save, for: captureType)
    let typeLabel = captureType == .screenshot ? "screenshot" : "recording"

    if autoSaveEnabled {
      logger.info("Auto-save ON for \(typeLabel), using export directory")
      DiagnosticLogger.shared.log(
        .info,
        .capture,
        "Temp capture resolved to export directory",
        context: ["captureType": typeLabel, "autoSave": "true"]
      )
      return exportDirectory
    }

    // Auto-save OFF: use temp directory
    logger.info("Auto-save OFF for \(typeLabel), using temp directory")
    DiagnosticLogger.shared.log(
      .info,
      .capture,
      "Temp capture resolved to temp directory",
      context: ["captureType": typeLabel, "autoSave": "false"]
    )
    return tempCaptureDirectory
  }

  /// Resolve final and processing directories for recording output.
  /// The final video is moved into `finalDirectory` after the writer completes,
  /// while AVAssetWriter and any transient sidecars stay in `processingDirectory`.
  /// - Parameter saveOverride: an automation's own Save choice; `nil` uses the preference.
  func makeRecordingSavePlan(exportDirectory: URL, saveOverride: Bool? = nil) throws -> RecordingSavePlan {
    let autoSaveEnabled = saveOverride ?? preferences.isActionEnabled(.save, for: .recording)
    let finalDirectory = autoSaveEnabled ? exportDirectory : tempCaptureDirectory
    let processingDirectory = try createRecordingProcessingDirectory()

    DiagnosticLogger.shared.log(
      .info,
      .recording,
      "Recording save plan resolved",
      context: [
        "autoSave": autoSaveEnabled ? "true" : "false",
        "finalDirectory": finalDirectory.lastPathComponent,
        "processingDirectory": processingDirectory.lastPathComponent,
      ]
    )

    return RecordingSavePlan(
      finalDirectory: finalDirectory,
      processingDirectory: processingDirectory,
      autoSaveEnabled: autoSaveEnabled
    )
  }

  /// Build a stable fallback URL in the temp capture root if final export move fails.
  func makeRecoveredRecordingURL(for sourceURL: URL) -> URL {
    let fileExtension = sourceURL.pathExtension.isEmpty ? "mov" : sourceURL.pathExtension
    let baseName = sourceURL.deletingPathExtension().lastPathComponent
    return CaptureOutputNaming.makeUniqueFileURL(
      in: tempCaptureDirectory,
      baseName: baseName,
      fileExtension: fileExtension
    )
  }

  /// Delete a recording processing session directory and all transient sidecars within it.
  func deleteRecordingProcessingDirectory(_ directory: URL) {
    guard isRecordingProcessingSessionDirectory(directory) else {
      DiagnosticLogger.shared.log(
        .warning,
        .recording,
        "Recording processing directory cleanup skipped; path outside processing root",
        context: ["directory": directory.lastPathComponent]
      )
      return
    }

    guard FileManager.default.fileExists(atPath: directory.path) else { return }

    do {
      try FileManager.default.removeItem(at: directory)
      DiagnosticLogger.shared.log(
        .debug,
        .recording,
        "Recording processing directory cleaned",
        context: ["directory": directory.lastPathComponent]
      )
    } catch {
      DiagnosticLogger.shared.logError(
        .recording,
        error,
        "Recording processing directory cleanup failed",
        context: ["directory": directory.lastPathComponent]
      )
    }
  }

  /// Move a temp file to the permanent export location.
  /// Returns the new URL on success, nil on failure.
  func saveToExportLocation(tempURL: URL) -> URL? {
    guard isTempFile(tempURL) else {
      logger.warning("saveToExportLocation called on non-temp file: \(tempURL.lastPathComponent)")
      DiagnosticLogger.shared.log(
        .warning,
        .fileAccess,
        "Temp capture save skipped; source is not a temp file",
        context: ["fileName": tempURL.lastPathComponent]
      )
      return nil
    }

    let exportDir = fileAccess.resolvedExportDirectoryURL()
    let exportAccess = fileAccess.beginAccessingURL(exportDir)
    defer { exportAccess.stop() }

    guard let relativePath = relativeTempPath(for: tempURL) else {
      DiagnosticLogger.shared.log(
        .warning,
        .fileAccess,
        "Temp capture save skipped; source has no relative temp path",
        context: ["fileName": tempURL.lastPathComponent]
      )
      return nil
    }

    let destinationURL = exportAccess.url.appendingPathComponent(relativePath)

    do {
      try moveTempCapture(tempURL, to: destinationURL)
      logger.info("Saved temp file to export: \(destinationURL.lastPathComponent)")
      DiagnosticLogger.shared.log(
        .info,
        .fileAccess,
        "Temp capture saved to export",
        context: ["fileName": destinationURL.lastPathComponent]
      )
      return destinationURL
    } catch {
      logger.error("Failed to save temp file: \(error.localizedDescription)")
      DiagnosticLogger.shared.logError(
        .fileAccess,
        error,
        "Temp capture save to export failed",
        context: ["fileName": tempURL.lastPathComponent]
      )
      return nil
    }
  }

  /// Moves a temp capture to `destinationURL` (export folder, or a folder the
  /// user picked in the after-capture Save panel): creates the folder, moves
  /// the file and its recording metadata sidecar, prunes emptied temp folders.
  /// `replacingExisting` replaces a file already at the destination (the Save
  /// panel already asked) in one step, so a failure leaves that file intact;
  /// otherwise an existing file makes it throw.
  func moveTempCapture(_ tempURL: URL, to destinationURL: URL, replacingExisting: Bool = false) throws {
    let fileManager = FileManager.default
    try fileManager.createDirectory(
      at: destinationURL.deletingLastPathComponent(),
      withIntermediateDirectories: true
    )
    if replacingExisting, fileManager.fileExists(atPath: destinationURL.path) {
      _ = try fileManager.replaceItemAt(
        destinationURL,
        withItemAt: tempURL,
        options: .usingNewMetadataOnly
      )
    } else {
      try fileManager.moveItem(at: tempURL, to: destinationURL)
    }
    moveRecordingMetadataIfNeeded(from: tempURL, to: destinationURL)
    pruneEmptyTempDirectories(startingAt: tempURL.deletingLastPathComponent())
  }

  /// Delete a temp file
  func deleteTempFile(at url: URL) {
    guard isTempFile(url) else { return }
    if CaptureFileLifetime.shared.isProtected(url) {
      CaptureFileLifetime.shared.whenUnprotected(url) { [weak self] in
        self?.deleteTempFile(at: url)
      }
      return
    }

    do {
      try FileManager.default.removeItem(at: url)
      // Also clean up recording metadata if exists
      try? RecordingMetadataStore.delete(for: url)
      pruneEmptyTempDirectories(startingAt: url.deletingLastPathComponent())
      logger.debug("Deleted temp file: \(url.lastPathComponent)")
      DiagnosticLogger.shared.log(
        .info,
        .fileAccess,
        "Temp capture deleted",
        context: ["fileName": url.lastPathComponent]
      )
    } catch {
      logger.error("Failed to delete temp file: \(error.localizedDescription)")
      DiagnosticLogger.shared.logError(
        .fileAccess,
        error,
        "Temp capture delete failed",
        context: ["fileName": url.lastPathComponent]
      )
    }
  }

  /// Closing the last pin can make a file eligible after History evicted it.
  /// Saved external images and files with an uncertain History lookup are preserved.
  func deleteIfUnreferenced(_ url: URL) {
    guard isTempFile(url), !CaptureFileLifetime.shared.isProtected(url),
          !QuickAccessManager.shared.referencesCaptureFile(url),
          !ClipboardHelper.isReferencedByGeneralPasteboard(url),
          CaptureHistoryStore.shared.referencesFile(atPath: url.path) == false,
          FileManager.default.fileExists(atPath: url.path) else { return }
    AnnotationSessionStore.shared.deleteSession(for: url)
    deleteTempFile(at: url)
  }

  /// Check if a URL is in the temp capture directory
  func isTempFile(_ url: URL) -> Bool {
    let tempPath = tempCaptureDirectory.standardizedFileURL.path
    let filePath = url.standardizedFileURL.path
    return filePath == tempPath || filePath.hasPrefix(tempPath + "/")
  }

  /// Cleanup all orphaned temp files (call on app launch).
  /// Skips files that have an active history record — the retention service
  /// will delete them when the history record ages out.
  func cleanupOrphanedFiles() {
    // Fail closed before touching disk: an unavailable DB or failed read must
    // never be treated as a confirmed miss.
    guard let referencedHistoryPaths = referencedHistoryPathsProvider() else {
      logger.warning("Skipping startup temp capture cleanup; history lookup unavailable")
      DiagnosticLogger.shared.log(
        .warning,
        .lifecycle,
        "Temp capture startup cleanup skipped; history lookup unavailable"
      )
      return
    }

    let fm = FileManager.default

    guard let enumerator = fm.enumerator(
      at: tempCaptureDirectory,
      includingPropertiesForKeys: [.isRegularFileKey, .contentModificationDateKey, .creationDateKey],
      options: [.skipsHiddenFiles]
    ) else {
      DiagnosticLogger.shared.log(.warning, .fileAccess, "Temp capture startup cleanup failed to list directory")
      return
    }

    let normalizedReferencedPaths = Set(
      referencedHistoryPaths.map { URL(fileURLWithPath: $0).standardizedFileURL.path }
    )
    let historyEnabled = defaults.snapzyHistoryEnabled
    var count = 0
    var skipped = 0
    var preservedForRetention = 0
    var directoriesToPrune: [URL] = []

    for case let fileURL as URL in enumerator {
      if CaptureFileLifetime.shared.isProtected(fileURL) { continue }
      guard
        let values = try? fileURL.resourceValues(forKeys: [.isRegularFileKey]),
        values.isRegularFile == true
      else {
        continue
      }

      // Skip files referenced by active history records (normalize to handle
      // symlinked prefixes like /var vs /private/var returned by enumerator).
      if normalizedReferencedPaths.contains(fileURL.standardizedFileURL.path) {
        skipped += 1
        continue
      }

      // Keep recent temp captures alive while history is enabled, even if the
      // startup lookup cannot reconcile them yet. Retention and explicit cache
      // clearing remain the mechanisms that actually delete these files.
      if shouldPreserveForHistoryRetention(fileURL, historyEnabled: historyEnabled) {
        preservedForRetention += 1
        continue
      }

      do {
        try fm.removeItem(at: fileURL)
        try? RecordingMetadataStore.delete(for: fileURL)
        directoriesToPrune.append(fileURL.deletingLastPathComponent())
        count += 1
      } catch {
        logger.error("Failed to cleanup orphan: \(fileURL.lastPathComponent)")
        DiagnosticLogger.shared.logError(
          .fileAccess,
          error,
          "Temp capture startup cleanup failed to delete orphan",
          context: ["fileName": fileURL.lastPathComponent]
        )
      }
    }

    for directory in directoriesToPrune {
      pruneEmptyTempDirectories(startingAt: directory)
    }

    if count > 0 {
      logger.info("Cleaned up \(count) orphaned temp capture file(s)")
      DiagnosticLogger.shared.log(
        .info,
        .lifecycle,
        "Temp capture startup cleanup removed orphaned files",
        context: ["fileCount": "\(count)"]
      )
    }
    if skipped > 0 {
      logger.info("Preserved \(skipped) temp file(s) with active history records")
      DiagnosticLogger.shared.log(
        .info,
        .lifecycle,
        "Temp capture startup cleanup preserved files with history records",
        context: ["fileCount": "\(skipped)"]
      )
    }
    if preservedForRetention > 0 {
      logger.info("Preserved \(preservedForRetention) recent temp file(s) within history retention window")
      DiagnosticLogger.shared.log(
        .info,
        .lifecycle,
        "Temp capture startup cleanup preserved recent files within history retention window",
        context: ["fileCount": "\(preservedForRetention)"]
      )
    }
  }

  // MARK: - Private

  nonisolated static func tempCaptureRootDirectory() -> URL {
    guard let appSupport = FileManager.default.urls(
      for: .applicationSupportDirectory, in: .userDomainMask
    ).first else {
      return FileManager.default.temporaryDirectory
        .appendingPathComponent("Snapzy_Captures", isDirectory: true)
    }

    return appSupport
      .appendingPathComponent("Snapzy", isDirectory: true)
      .appendingPathComponent("Captures", isDirectory: true)
  }

  private func relativeTempPath(for url: URL) -> String? {
    let tempPath = tempCaptureDirectory.standardizedFileURL.path
    let filePath = url.standardizedFileURL.path

    guard filePath.hasPrefix(tempPath + "/") else { return nil }

    let relativePath = String(filePath.dropFirst(tempPath.count + 1))
    return relativePath.isEmpty ? nil : relativePath
  }

  private func pruneEmptyTempDirectories(startingAt directory: URL) {
    let rootPath = tempCaptureDirectory.standardizedFileURL.path
    var current = directory.standardizedFileURL

    while current.path.hasPrefix(rootPath + "/") {
      guard
        let contents = try? FileManager.default.contentsOfDirectory(
          at: current,
          includingPropertiesForKeys: nil
        ),
        contents.isEmpty
      else {
        break
      }

      try? FileManager.default.removeItem(at: current)
      current.deleteLastPathComponent()
    }
  }

  private func createRecordingProcessingDirectory() throws -> URL {
    try FileManager.default.createDirectory(at: recordingProcessingDirectory, withIntermediateDirectories: true)
    let sessionDirectory = recordingProcessingDirectory
      .appendingPathComponent(UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: sessionDirectory, withIntermediateDirectories: true)
    return sessionDirectory
  }

  private func isRecordingProcessingSessionDirectory(_ directory: URL) -> Bool {
    let rootPath = recordingProcessingDirectory.standardizedFileURL.resolvingSymlinksInPath().path
    let directoryPath = directory.standardizedFileURL.resolvingSymlinksInPath().path
    return directoryPath.hasPrefix(rootPath + "/")
  }

  /// Move associated recording metadata sidecar when saving a video
  private func moveRecordingMetadataIfNeeded(from sourceURL: URL, to destinationURL: URL) {
    // RecordingMetadataStore keeps metadata in App Support and maps it by file bookmark/path.
    // Re-save using destination URL so association follows the moved video.
    if let metadata = RecordingMetadataStore.load(for: sourceURL) {
      do {
        try RecordingMetadataStore.save(metadata, for: destinationURL)
        try RecordingMetadataStore.delete(for: sourceURL)
        DiagnosticLogger.shared.log(
          .debug,
          .recording,
          "Recording metadata moved with temp capture",
          context: ["fileName": destinationURL.lastPathComponent]
        )
      } catch {
        DiagnosticLogger.shared.logError(
          .recording,
          error,
          "Recording metadata move failed for temp capture",
          context: ["fileName": destinationURL.lastPathComponent]
        )
      }
    }
  }

  private func shouldPreserveForHistoryRetention(_ fileURL: URL, historyEnabled: Bool) -> Bool {
    guard historyEnabled else { return false }
    guard
      let values = try? fileURL.resourceValues(
        forKeys: [.isRegularFileKey, .contentModificationDateKey, .creationDateKey]
      ),
      values.isRegularFile == true
    else {
      return false
    }

    let retentionDays = defaults.integer(forKey: PreferencesKeys.historyRetentionDays)
    if retentionDays == 0 {
      return true
    }

    let referenceDate = values.contentModificationDate ?? values.creationDate ?? .distantPast
    let cutoff = Date().addingTimeInterval(-TimeInterval(retentionDays * 24 * 60 * 60))
    return referenceDate >= cutoff
  }
}

/// What the after-capture "Ask where to save" step needs from the temp store
/// (a seam for tests, which must not touch the real captures folder).
@MainActor
protocol TempCaptureMoving: AnyObject {
  func isTempFile(_ url: URL) -> Bool
  func moveTempCapture(_ tempURL: URL, to destinationURL: URL, replacingExisting: Bool) throws
}

extension TempCaptureManager: TempCaptureMoving {}
