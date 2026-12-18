import Foundation

/// Render beside the destination so a failed or cancelled encode never touches it.
@MainActor
struct StagedMediaExport {
  let destination: URL
  let renderURL: URL

  init(destination: URL) {
    self.destination = destination
    renderURL = destination.deletingLastPathComponent()
      .appendingPathComponent(".render-\(UUID().uuidString)")
      .appendingPathExtension(destination.pathExtension)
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
    let backupName = ".original-\(UUID().uuidString).\(destination.pathExtension)"
    let backup = destination.deletingLastPathComponent().appendingPathComponent(backupName)
    _ = try fm.replaceItemAt(destination, withItemAt: renderURL, backupItemName: backupName,
                             options: .withoutDeletingBackupItem)
    do {
      try await persistSession()
    } catch {
      // Never discard the backup when restoration itself fails.
      _ = try fm.replaceItemAt(destination, withItemAt: backup, options: .usingNewMetadataOnly)
      throw error
    }
    try? fm.removeItem(at: backup)
  }
}
