//
//  CaptureHistoryRecord.swift
//  Snapzy
//
//  GRDB model for persisted capture history entries
//

import Foundation
import GRDB

/// Type of capture stored in history
enum CaptureHistoryType: String, Codable, Equatable, CaseIterable {
  case screenshot
  case video
  case gif

  var systemIconName: String {
    switch self {
    case .screenshot:
      return "photo"
    case .video:
      return "film"
    case .gif:
      return "photo.stack"
    }
  }
}

/// Result of resolving a soft-linked `.snapzy` project package for a history record.
nonisolated struct ResolvedHistoryProjectLink: Equatable, Sendable {
  let url: URL
  let didRelocate: Bool
  let refreshedBookmarkData: Data?
}

/// Record of a capture (screenshot, video, or GIF) persisted locally in history
struct CaptureHistoryRecord: Identifiable, Codable, Equatable, FetchableRecord, PersistableRecord {
  let id: UUID
  var filePath: String
  var fileName: String
  let captureType: CaptureHistoryType
  var fileSize: Int64
  let capturedAt: Date
  var width: Int?
  var height: Int?
  var duration: TimeInterval?
  var thumbnailPath: String?
  var isDeleted: Bool
  /// Optional soft link to the most recently saved `.snapzy` project package derived from this capture.
  /// Kept nullable so existing history databases migrate cleanly with zero impact on legacy records.
  var projectPath: String? = nil
  /// Optional macOS URL bookmark tracking renames/moves of the linked `.snapzy` package in Finder.
  var projectBookmarkData: Data? = nil

  /// Human-readable file size
  var formattedFileSize: String {
    HistoryFormatterCache.fileSize.string(fromByteCount: fileSize)
  }

  /// Formatted capture date
  var formattedDate: String {
    HistoryFormatterCache.recordDate.string(from: capturedAt)
  }

  /// Formatted duration string for display (e.g., "01:30s", "1:01:01s")
  var formattedDuration: String? {
    guard let duration = duration, duration.isFinite, duration >= 0 else {
      return nil
    }
    let totalSeconds = Int(duration)
    let hours = totalSeconds / 3600
    let mins = (totalSeconds % 3600) / 60
    let secs = totalSeconds % 60
    if hours > 0 {
      return String(format: "%d:%02d:%02ds", hours, mins, secs)
    }
    return String(format: "%02d:%02ds", mins, secs)
  }

  /// Local thumbnail URL in App Support, if the thumbnail file exists
  var thumbnailURL: URL? {
    guard let thumbnailPath = thumbnailPath else { return nil }
    let url = URL(fileURLWithPath: thumbnailPath)
    return FileManager.default.fileExists(atPath: url.path) ? url : nil
  }

  /// File URL from stored path
  var fileURL: URL {
    URL(fileURLWithPath: filePath)
  }

  /// Whether the underlying file still exists on disk
  var fileExists: Bool {
    FileManager.default.fileExists(atPath: filePath)
  }

  /// Whether this record has a soft-linked `.snapzy` project reference.
  var hasLinkedProject: Bool {
    (projectPath?.isEmpty == false) || projectBookmarkData != nil
  }

  /// Stored `.snapzy` project URL before bookmark relocation resolution.
  var storedProjectURL: URL? {
    guard let projectPath, !projectPath.isEmpty else { return nil }
    return URL(fileURLWithPath: projectPath)
  }

  /// User-facing filename for the linked `.snapzy` project, if any.
  var linkedProjectDisplayName: String? {
    storedProjectURL?.lastPathComponent
  }

  /// Resolve the linked `.snapzy` project package, following Finder renames/moves via bookmark data.
  func resolveLinkedProject() -> ResolvedHistoryProjectLink? {
    Self.resolveLinkedProject(
      projectPath: projectPath,
      projectBookmarkData: projectBookmarkData
    )
  }

  /// Create a macOS URL bookmark for tracking moves and renames of a `.snapzy` package.
  nonisolated static func makeProjectBookmarkData(for packageURL: URL) -> Data? {
    let normalized = SnapzyProjectPackage.normalizedPackageURL(packageURL)
    return try? normalized.bookmarkData(
      options: [],
      includingResourceValuesForKeys: nil,
      relativeTo: nil
    )
  }

  /// Off-main-safe resolver for a history record's linked `.snapzy` project.
  nonisolated static func resolveLinkedProject(
    projectPath: String?,
    projectBookmarkData: Data?
  ) -> ResolvedHistoryProjectLink? {
    let normalizedStoredPath: String? = projectPath.flatMap { path in
      guard !path.isEmpty else { return nil }
      return SnapzyProjectPackage.normalizedPackageURL(URL(fileURLWithPath: path))
        .resolvingSymlinksInPath().path
    }

    if let bookmarkData = projectBookmarkData {
      var isStale = false
      if let resolved = try? URL(
        resolvingBookmarkData: bookmarkData,
        options: [.withoutUI, .withoutMounting],
        relativeTo: nil,
        bookmarkDataIsStale: &isStale
      ) {
        let candidate = SnapzyProjectPackage.normalizedPackageURL(resolved)
        if isProjectPackageAvailable(at: candidate) {
          let resolvedCanonicalPath = candidate.resolvingSymlinksInPath().path
          let didRelocate = (normalizedStoredPath != resolvedCanonicalPath) || isStale
          let refreshed = didRelocate ? makeProjectBookmarkData(for: candidate) : nil
          return ResolvedHistoryProjectLink(
            url: candidate,
            didRelocate: didRelocate,
            refreshedBookmarkData: refreshed
          )
        }
      }
    }

    if let projectPath, !projectPath.isEmpty {
      let candidate = URL(fileURLWithPath: projectPath).standardizedFileURL
      if isProjectPackageAvailable(at: candidate) {
        let needsBookmark = (projectBookmarkData == nil)
        let refreshed = needsBookmark ? makeProjectBookmarkData(for: candidate) : nil
        return ResolvedHistoryProjectLink(
          url: candidate,
          didRelocate: needsBookmark,
          refreshedBookmarkData: refreshed
        )
      }
    }

    return nil
  }

  private nonisolated static func isProjectPackageAvailable(at url: URL) -> Bool {
    guard SnapzyProjectPackage.isProjectURL(url),
          FileManager.default.fileExists(atPath: url.path),
          !isInsideTrash(url)
    else {
      return false
    }
    return true
  }

  private nonisolated static func isInsideTrash(_ url: URL) -> Bool {
    var relationship: FileManager.URLRelationship = .other
    if (try? FileManager.default.getRelationship(
      &relationship,
      of: .trashDirectory,
      in: .userDomainMask,
      toItemAt: url
    )) != nil, relationship == .contains {
      return true
    }

    let components = url.standardizedFileURL.resolvingSymlinksInPath().pathComponents
    return components.contains(".Trash") || components.contains(".Trashes")
  }
}
