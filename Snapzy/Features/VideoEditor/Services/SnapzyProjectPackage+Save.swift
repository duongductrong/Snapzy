//
//  SnapzyProjectPackage+Save.swift
//  Snapzy
//
//  Main-actor snapshot capture and the public save entry points.
//

import AppKit
import CoreMedia
import CryptoKit
import Foundation
import UniformTypeIdentifiers

nonisolated extension SnapzyProjectPackage {
  // MARK: - Snapshot Capture on MainActor + Off-Main Async Save

  @MainActor
  static func makeSaveSnapshot(
    state: VideoEditorState,
    existingSourceSnapshotURL: URL?,
    existingPackageURL: URL?,
    to destinationURL: URL
  ) throws -> SaveInputSnapshot {
    let normalizedTarget = normalizedPackageURL(destinationURL)
    if state.sessionRestoreFailed,
       let existingPackageURL,
       normalizedPackageURL(existingPackageURL) == normalizedTarget {
      throw SnapzyProjectPackageError.restoreFailedSaveBlocked
    }

    let sourceSnapshotURL = existingSourceSnapshotURL ?? state.editingSourceURL
    var sessionData = VideoEditorSessionData.snapshot(
      from: state,
      sourceSnapshotURL: sourceSnapshotURL
    )
    if !state.isGIF, sessionData.clips.isEmpty {
      let dur = CMTimeGetSeconds(state.duration)
      if dur.isFinite, dur >= TimelineClip.minDuration {
        sessionData.clips = [TimelineClip(source: .primary, sourceDuration: dur)]
      }
    }

    let playhead = CMTimeGetSeconds(state.currentTime)
    var studioCameraURL: URL?
    var studioCursorDirURL: URL?
    if let camName = sessionData.recordingMetadata?.cameraSource?.fileName,
       let camURL = try? RecordingMetadataStore.sidecarURL(named: camName, kind: .camera),
       FileManager.default.fileExists(atPath: camURL.path) {
      studioCameraURL = camURL
    }
    if let cursorFolder = sessionData.recordingMetadata?.cursorCapture?.imagesFolderName,
       let cursorURL = try? RecordingMetadataStore.sidecarURL(named: cursorFolder, kind: .cursorImages),
       FileManager.default.fileExists(atPath: cursorURL.path) {
      studioCursorDirURL = cursorURL
    }

    let fontNames = registeredFontDisplayNamesStorage
    return SaveInputSnapshot(
      sessionData: sessionData,
      playheadSeconds: playhead.isFinite ? min(max(0, playhead), SnapzyProjectManifest.maxPlayheadSeconds) : 0,
      existingPackageURL: existingPackageURL,
      studioCameraSidecarURL: studioCameraURL,
      studioCursorImagesSidecarURL: studioCursorDirURL,
      referencedFontNames: fontNames,
      destinationURL: normalizedTarget
    )
  }

  /// Security-scoped access to every external file a save reads: target folder, primary,
  /// previous package, secondary video clips, audio clips and a custom background image.
  @MainActor
  static func beginMediaAccesses(for snapshot: SaveInputSnapshot) -> [SandboxFileAccessManager.ScopedAccess] {
    let session = snapshot.sessionData
    var urls: [URL] = [snapshot.destinationURL.deletingLastPathComponent(), session.sourceSnapshotURL]
    if let existingPkg = snapshot.existingPackageURL {
      urls.append(existingPkg)
    }
    urls += session.clips.compactMap(\.url)
    urls += (session.audioClips ?? []).compactMap(\.fileURL)
    switch session.backgroundStyle {
    case .wallpaper(let url), .blurred(let url):
      urls.append(url)
    default:
      break
    }
    return urls.map { SandboxFileAccessManager.shared.beginAccessingURL($0) }
  }

  /// Off-main-thread async project save used by interactive UI (`⌘S` / `⇧⌘S`) so copying large
  /// video files never blocks `@MainActor`.
  @MainActor
  static func saveAsync(
    state: VideoEditorState,
    existingSourceSnapshotURL: URL? = nil,
    existingPackageURL: URL? = nil,
    to destinationURL: URL
  ) async throws -> LoadedProject {
    let snapshot = try makeSaveSnapshot(
      state: state,
      existingSourceSnapshotURL: existingSourceSnapshotURL,
      existingPackageURL: existingPackageURL,
      to: destinationURL
    )

    let accesses = beginMediaAccesses(for: snapshot)
    defer { accesses.forEach { $0.stop() } }

    let loaded = try await Task.detached(priority: .userInitiated) {
      try writePackageInternal(
        sessionData: snapshot.sessionData,
        playheadSeconds: snapshot.playheadSeconds,
        existingPackageURL: snapshot.existingPackageURL,
        studioCameraSidecarURL: snapshot.studioCameraSidecarURL,
        studioCursorImagesSidecarURL: snapshot.studioCursorImagesSidecarURL,
        referencedFontNames: snapshot.referencedFontNames,
        to: snapshot.destinationURL
      )
    }.value

    if let names = loaded.manifest.referencedFontDisplayNames, !names.isEmpty {
      registerReferencedFontNames(names)
    }
    return loaded
  }

  /// Synchronous convenience wrapper for unit tests and CLI/scripted flows.
  @MainActor
  @discardableResult
  static func save(
    state: VideoEditorState,
    existingSourceSnapshotURL: URL? = nil,
    existingPackageURL: URL? = nil,
    to destinationURL: URL
  ) throws -> LoadedProject {
    let snapshot = try makeSaveSnapshot(
      state: state,
      existingSourceSnapshotURL: existingSourceSnapshotURL,
      existingPackageURL: existingPackageURL,
      to: destinationURL
    )

    let accesses = beginMediaAccesses(for: snapshot)
    defer { accesses.forEach { $0.stop() } }

    let loaded = try writePackageInternal(
      sessionData: snapshot.sessionData,
      playheadSeconds: snapshot.playheadSeconds,
      existingPackageURL: snapshot.existingPackageURL,
      studioCameraSidecarURL: snapshot.studioCameraSidecarURL,
      studioCursorImagesSidecarURL: snapshot.studioCursorImagesSidecarURL,
      referencedFontNames: snapshot.referencedFontNames,
      to: snapshot.destinationURL
    )
    if let names = loaded.manifest.referencedFontDisplayNames, !names.isEmpty {
      registerReferencedFontNames(names)
    }
    return loaded
  }

  // MARK: - Save (Direct from VideoEditorSessionData)

  @discardableResult
  static func save(
    sessionData: VideoEditorSessionData,
    playheadSeconds: Double = 0,
    existingPackageURL: URL? = nil,
    referencedFontNames: [String: String] = [:],
    to destinationURL: URL
  ) throws -> LoadedProject {
    let normalizedTarget = normalizedPackageURL(destinationURL)
    var studioCameraURL: URL?
    var studioCursorDirURL: URL?
    var fontNames = referencedFontNames
    if !Thread.isMainThread {
      DiagnosticLogger.shared.log(
        .warning,
        .editor,
        "save(sessionData:) called off the main thread; Studio sidecars and font names are skipped"
      )
    }
    if Thread.isMainThread {
      MainActor.assumeIsolated {
        if let camName = sessionData.recordingMetadata?.cameraSource?.fileName,
           let camURL = try? RecordingMetadataStore.sidecarURL(named: camName, kind: .camera),
           FileManager.default.fileExists(atPath: camURL.path) {
          studioCameraURL = camURL
        }
        if let cursorFolder = sessionData.recordingMetadata?.cursorCapture?.imagesFolderName,
           let cursorURL = try? RecordingMetadataStore.sidecarURL(named: cursorFolder, kind: .cursorImages),
           FileManager.default.fileExists(atPath: cursorURL.path) {
          studioCursorDirURL = cursorURL
        }
        for (k, v) in registeredFontDisplayNamesStorage where fontNames[k] == nil {
          fontNames[k] = v
        }
      }
    }

    return try writePackageInternal(
      sessionData: sessionData,
      playheadSeconds: playheadSeconds,
      existingPackageURL: existingPackageURL,
      studioCameraSidecarURL: studioCameraURL,
      studioCursorImagesSidecarURL: studioCursorDirURL,
      referencedFontNames: fontNames,
      to: normalizedTarget
    )
  }
}
