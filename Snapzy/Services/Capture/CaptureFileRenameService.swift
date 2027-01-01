//
//  CaptureFileRenameService.swift
//  Snapzy
//
//  Renames a capture file (image, video, GIF) in place and keeps everything
//  that refers to it by path in step: History rows, the Quick Access card and
//  its pin, Annotate / Video Editor session sidecars, recording metadata and
//  the pin entrance origin. Renaming in Finder breaks all of those (#948).
//

import Darwin
import Foundation
import UniformTypeIdentifiers

enum CaptureFileRenameError: LocalizedError, Equatable {
  case emptyName
  case invalidName
  case nameTooLong
  case sourceMissing
  case alreadyExists
  case openInEditor
  case busy
  case moveFailed

  var errorDescription: String? {
    switch self {
    case .emptyName: return L10n.CaptureRename.errorEmpty
    case .invalidName: return L10n.CaptureRename.errorInvalid
    case .nameTooLong: return L10n.CaptureRename.errorTooLong
    case .sourceMissing: return L10n.CaptureRename.errorMissing
    case .alreadyExists: return L10n.CaptureRename.errorExists
    case .openInEditor: return L10n.CaptureRename.errorOpenInEditor
    case .busy: return L10n.CaptureRename.errorBusy
    case .moveFailed: return L10n.CaptureRename.errorFailed
    }
  }
}

enum CaptureFileRenameService {
  /// APFS / HFS+ limit for one path component, in UTF-8 bytes.
  nonisolated static let maxFileNameBytes = 255

  /// The part of the name the user edits: the extension is always kept.
  nonisolated static func editableName(for url: URL) -> String {
    url.deletingPathExtension().lastPathComponent
  }

  /// Where `url` ends up when renamed to `proposedName`, in the same folder and
  /// with the same extension. A typed copy of the current extension is dropped.
  nonisolated static func destinationURL(renaming url: URL, to proposedName: String) throws -> URL {
    // The prefilled stem can itself end in the extension or a space.
    if proposedName == editableName(for: url) { return url }

    let fileExtension = url.pathExtension
    var name = proposedName.trimmingCharacters(in: .whitespacesAndNewlines)
    if !fileExtension.isEmpty, name.lowercased().hasSuffix("." + fileExtension.lowercased()) {
      name = String(name.dropLast(fileExtension.count + 1))
        .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    guard !name.isEmpty else { throw CaptureFileRenameError.emptyName }
    let hasControlCharacter = name.unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) }
    guard !name.hasPrefix("."), !name.contains("/"), !name.contains(":"), !hasControlCharacter else {
      throw CaptureFileRenameError.invalidName
    }

    let fileName = fileExtension.isEmpty ? name : "\(name).\(fileExtension)"
    guard fileName.utf8.count <= maxFileNameBytes else { throw CaptureFileRenameError.nameTooLong }
    return url.deletingLastPathComponent().appendingPathComponent(fileName, isDirectory: false)
  }

  /// Renames the file on disk in one step without ever replacing another file.
  /// A case-only change (`shot.png` → `Shot.png`) on a case-insensitive volume
  /// resolves to the same file, so it is allowed.
  nonisolated static func moveFile(at source: URL, to destination: URL) throws {
    guard FileManager.default.fileExists(atPath: source.path) else {
      throw CaptureFileRenameError.sourceMissing
    }
    let isSameFile = refersToSameFile(source, destination)
    do {
      try ScreenshotMarker.moveIntoPlace(source, at: destination, overwriting: isSameFile)
    } catch let error as POSIXError where error.code == .EEXIST {
      throw CaptureFileRenameError.alreadyExists
    } catch {
      DiagnosticLogger.shared.logError(
        .fileAccess,
        error,
        "Capture rename failed",
        context: ["fileName": source.lastPathComponent]
      )
      throw CaptureFileRenameError.moveFailed
    }
  }

  /// Renames `url` and moves every path-keyed reference to the new name.
  /// - Returns: the renamed file's URL (the same URL when the name is unchanged).
  @MainActor
  @discardableResult
  static func rename(_ url: URL, to proposedName: String) throws -> URL {
    try rename(url, to: proposedName, quickAccess: QuickAccessManager.shared)
  }

  @MainActor
  @discardableResult
  static func rename(
    _ url: URL,
    to proposedName: String,
    quickAccess: QuickAccessManaging?
  ) throws -> URL {
    let destination = try destinationURL(renaming: url, to: proposedName)
    guard destination.path != url.path else { return url }

    let fileAccess = SandboxFileAccessManager.shared.beginAccessingURL(url)
    let directoryAccess = SandboxFileAccessManager.shared.beginAccessingURL(url.deletingLastPathComponent())
    defer {
      fileAccess.stop()
      directoryAccess.stop()
    }

    // Before the move: a folder-watch automation must not treat it as a new file.
    AutomationFileOriginTracker.shared.markWritten([destination])
    try moveFile(at: url, to: destination)
    followMove(from: url, to: destination, quickAccess: quickAccess)

    DiagnosticLogger.shared.log(
      .info,
      .fileAccess,
      "Capture file renamed",
      context: ["from": url.lastPathComponent, "to": destination.lastPathComponent]
    )
    return destination
  }

  /// Points what is keyed by the capture's path at its new location. Shared by
  /// rename and "Ask where to save"; each step is a no-op when nothing refers
  /// to `oldURL` yet.
  @MainActor
  static func followMove(from oldURL: URL, to newURL: URL, quickAccess: QuickAccessManaging?) {
    CaptureHistoryStore.shared.updateFilePath(from: oldURL.path, to: newURL.path)
    _ = AnnotationSessionStore.shared.moveSession(from: oldURL, to: newURL)
    _ = VideoEditorSessionStore.shared.moveSession(from: oldURL, to: newURL)
    if let origin = CaptureOriginStore.shared.origin(for: oldURL) {
      CaptureOriginStore.shared.record(url: newURL, screenRect: origin)
    }
    if isMovie(oldURL) {
      do {
        try RecordingMetadataStore.moveAssociation(from: oldURL, to: newURL)
      } catch {
        DiagnosticLogger.shared.logError(
          .fileAccess,
          error,
          "Recording metadata association move failed",
          context: ["fileName": newURL.lastPathComponent]
        )
      }
    }
    VideoEditorManager.shared.sourceFileDidMove(from: oldURL, to: newURL)
    quickAccess?.replaceItemURL(oldURL, with: newURL)
    recopyIfOnPasteboard(from: oldURL, to: newURL)
  }

  /// A copied capture is pasted by file URL: point the clipboard at the new
  /// name, which also keeps temp cleanup from deleting the renamed file.
  @MainActor
  private static func recopyIfOnPasteboard(from oldURL: URL, to newURL: URL) {
    guard ClipboardHelper.isReferencedByGeneralPasteboard(oldURL) else { return }
    if UTType(filenameExtension: newURL.pathExtension)?.conforms(to: .gif) == false,
       UTType(filenameExtension: newURL.pathExtension)?.conforms(to: .image) == true {
      ClipboardHelper.copyImage(from: newURL)
    } else {
      ClipboardHelper.copyMediaFile(from: newURL)
    }
  }

  private nonisolated static func isMovie(_ url: URL) -> Bool {
    UTType(filenameExtension: url.pathExtension)?.conforms(to: .movie) == true
  }

  /// Only a case (or Unicode normalization) change of the same name, not a hard link.
  private nonisolated static func refersToSameFile(_ lhs: URL, _ rhs: URL) -> Bool {
    guard lhs.path.compare(rhs.path, options: [.caseInsensitive]) == .orderedSame else { return false }
    let key: Set<URLResourceKey> = [.fileResourceIdentifierKey]
    guard let lhsID = try? lhs.resourceValues(forKeys: key).fileResourceIdentifier,
          let rhsID = try? rhs.resourceValues(forKeys: key).fileResourceIdentifier else {
      return false
    }
    return lhsID.isEqual(rhsID)
  }
}
