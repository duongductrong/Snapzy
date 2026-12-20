import Foundation

/// Render beside the destination so a failed or cancelled encode never touches it.
@MainActor
struct StagedMediaExport {
  let destination: URL
  let renderURL: URL

  init(destination: URL) {
    self.destination = destination
    renderURL = destination.deletingLastPathComponent()
      .appendingPathComponent(Self.siblingName(prefix: ".render", extension: destination.pathExtension))
  }

  func discard() {
    try? FileManager.default.removeItem(at: renderURL)
  }

  func publish(persistSession: (@MainActor () async throws -> Void)? = nil) async throws {
    let fm = FileManager.default
    try Task.checkCancellation()
    let values = try renderURL.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
    guard values.isRegularFile == true, (values.fileSize ?? 0) > 0 else {
      throw CocoaError(.fileReadCorruptFile)
    }
    guard let persistSession else {
      if fm.fileExists(atPath: destination.path) {
        _ = try fm.replaceItemAt(destination, withItemAt: renderURL)
      } else {
        try fm.moveItem(at: renderURL, to: destination)
      }
      return
    }

    // The session signature must be read from the published file. Keep the
    // previous bytes on this volume until the manifest has committed too.
    let backupName = Self.siblingName(prefix: ".original", extension: destination.pathExtension)
    let backup = destination.deletingLastPathComponent().appendingPathComponent(backupName)
    let hadBackup: Bool
    if fm.fileExists(atPath: destination.path) {
      _ = try fm.replaceItemAt(
        destination,
        withItemAt: renderURL,
        backupItemName: backupName,
        options: .withoutDeletingBackupItem
      )
      hadBackup = fm.fileExists(atPath: backup.path)
    } else {
      try fm.moveItem(at: renderURL, to: destination)
      hadBackup = false
    }
    do {
      try await persistSession()
    } catch {
      if hadBackup {
        // Never discard the backup when restoration itself fails.
        do {
          _ = try fm.replaceItemAt(destination, withItemAt: backup, options: .usingNewMetadataOnly)
        } catch let restoreError {
          DiagnosticLogger.shared.logError(
            .export,
            restoreError,
            "Failed to restore original media after session persist failure; backup preserved",
            context: [
              "destination": destination.lastPathComponent,
              "backup": backupName,
              "persistError": error.localizedDescription,
            ]
          )
          throw restoreError
        }
      } else {
        try? fm.removeItem(at: destination)
      }
      throw error
    }
    if hadBackup {
      try? fm.removeItem(at: backup)
    }
  }

  private static func siblingName(prefix: String, extension pathExtension: String) -> String {
    let stem = "\(prefix)-\(UUID().uuidString)"
    return pathExtension.isEmpty ? stem : "\(stem).\(pathExtension)"
  }
}
