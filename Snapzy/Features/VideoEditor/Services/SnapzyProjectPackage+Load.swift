//
//  SnapzyProjectPackage+Load.swift
//  Snapzy
//
//  Manifest reading and package rehydration (remaps every media URL into the package).
//

import AppKit
import CoreMedia
import CryptoKit
import Foundation
import UniformTypeIdentifiers

nonisolated extension SnapzyProjectPackage {
  // MARK: - Load / Rehydrate (Sync & Off-Main Async)

  static func readManifest(from packageURL: URL) throws -> SnapzyProjectManifest {
    let normalizedURL = packageURL.standardizedFileURL
    guard isProjectURL(normalizedURL) else {
      throw SnapzyProjectPackageError.invalidPackageURL(normalizedURL)
    }
    let manifestURL = normalizedURL.appendingPathComponent(manifestFileName, isDirectory: false)
    guard FileManager.default.fileExists(atPath: manifestURL.path) else {
      throw SnapzyProjectPackageError.manifestMissing(normalizedURL)
    }
    let data = try readBoundedFileData(from: manifestURL, maxBytes: maxManifestBytes)
    try validateUniqueIDsInManifestJSON(data)

    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    do {
      return try decoder.decode(SnapzyProjectManifest.self, from: data)
    } catch {
      throw SnapzyProjectPackageError.manifestCorrupted(error.localizedDescription)
    }
  }

  /// Off-main-thread async project loader used by `VideoEditorManager.openProject` and rename flows.
  @MainActor
  static func loadAsync(from packageURL: URL) async throws -> LoadedProject {
    let normalizedURL = packageURL.standardizedFileURL
    let scopedAccess = SandboxFileAccessManager.shared.beginAccessingURL(normalizedURL)
    defer { scopedAccess.stop() }

    let loaded = try await Task.detached(priority: .userInitiated) {
      try loadCore(from: normalizedURL)
    }.value

    if let names = loaded.manifest.referencedFontDisplayNames, !names.isEmpty {
      registerReferencedFontNames(names)
    }
    return loaded
  }

  static func load(from packageURL: URL) throws -> LoadedProject {
    let normalizedURL = packageURL.standardizedFileURL
    var scopedAccess: SandboxFileAccessManager.ScopedAccess?
    if Thread.isMainThread {
      scopedAccess = MainActor.assumeIsolated {
        SandboxFileAccessManager.shared.beginAccessingURL(normalizedURL)
      }
    }
    defer { scopedAccess?.stop() }

    let loaded = try loadCore(from: normalizedURL)
    if let names = loaded.manifest.referencedFontDisplayNames, !names.isEmpty {
      if Thread.isMainThread {
        MainActor.assumeIsolated {
          registerReferencedFontNames(names)
        }
      } else {
        Task { @MainActor in
          registerReferencedFontNames(names)
        }
      }
    }
    return loaded
  }

  /// - Parameter restoreSidecars: `false` when only verifying a staged package, so Studio sidecars
  ///   are not copied into Application Support from a temporary location.
  static func loadCore(from normalizedURL: URL, restoreSidecars: Bool = true) throws -> LoadedProject {
    let manifest = try readManifest(from: normalizedURL)
    guard manifest.schemaVersion >= 1 else {
      throw SnapzyProjectPackageError.manifestCorrupted("Invalid schemaVersion \(manifest.schemaVersion)")
    }
    guard manifest.schemaVersion <= SnapzyProjectManifest.currentSchemaVersion else {
      throw SnapzyProjectPackageError.unsupportedSchemaVersion(manifest.schemaVersion)
    }

    let fm = FileManager.default

    // 1. Primary media validation & resolution
    let primaryMediaURL = try resolveRelativePath(manifest.primaryMediaRelativePath, inside: normalizedURL)
    guard fm.fileExists(atPath: primaryMediaURL.path) else {
      throw SnapzyProjectPackageError.primaryMediaMissing(primaryMediaURL)
    }

    // 2. Rehydrate RecordingMetadata (bounded <= maxMetadataBytes + unique track ID check) + optional Studio sidecars.
    // Note: Font binaries are intentionally never installed from packages; missing fonts fall back to System Font.
    var recordingMetadata: RecordingMetadata?
    if let metaRelPath = manifest.recordingMetadataRelativePath {
      let metaURL = try resolveRelativePath(metaRelPath, inside: normalizedURL)
      if fm.fileExists(atPath: metaURL.path) {
        let metaData = try readBoundedFileData(from: metaURL, maxBytes: maxMetadataBytes)
        try validateUniqueIDsInRecordingMetadataJSON(metaData)
        let decodedMeta: RecordingMetadata
        do {
          decodedMeta = try JSONDecoder().decode(RecordingMetadata.self, from: metaData)
        } catch {
          throw SnapzyProjectPackageError.manifestCorrupted(error.localizedDescription)
        }
        var updatedMeta = decodedMeta
        if updatedMeta.audioSourceURL != nil {
          updatedMeta.audioSourceURL = primaryMediaURL
        }
        if restoreSidecars {
          restoreStudioSidecarsIfNeeded(manifest: manifest, metadata: updatedMeta, packageURL: normalizedURL)
        }
        recordingMetadata = updatedMeta
      }
    }

    // 3. Reconstruct base sessionData from persisted editState
    var sessionData = manifest.editState.sessionData(
      sourceSnapshotURL: primaryMediaURL,
      recordingMetadata: recordingMetadata
    )

    // 4. Remap all secondary TimelineClip `.file` URLs into `<packageURL>/Media/...`
    var remappedClips: [TimelineClip] = []
    remappedClips.reserveCapacity(sessionData.clips.count)
    for clip in sessionData.clips {
      switch clip.source {
      case .primary:
        remappedClips.append(clip)
      case .file:
        guard let relPath = manifest.secondaryClipRelativePaths[clip.id] else {
          throw SnapzyProjectPackageError.invalidPackageLayout(
            "Unmapped external clip \(clip.id.uuidString) is not allowed outside package boundary"
          )
        }
        let resolvedClipURL = try resolveRelativePath(relPath, inside: normalizedURL)
        guard fm.fileExists(atPath: resolvedClipURL.path) else {
          throw SnapzyProjectPackageError.secondaryMediaMissing(resolvedClipURL)
        }
        remappedClips.append(clip.withSource(.file(url: resolvedClipURL)))
      }
    }
    sessionData.clips = remappedClips

    // 4b. Remap audio clip `.file` URLs the same way; an unmapped, non-file or missing source is
    // rejected so an untrusted manifest can never point playback outside the package.
    if let audioClips = sessionData.audioClips {
      sessionData.audioClips = try audioClips.map { clip in
        guard case .file = clip.source else { return clip }
        guard let relPath = manifest.audioClipRelativePaths[clip.id] else {
          throw SnapzyProjectPackageError.invalidPackageLayout(
            "Unmapped external audio clip \(clip.id.uuidString) is not allowed outside package boundary"
          )
        }
        let resolvedAudioURL = try resolveRelativePath(relPath, inside: normalizedURL)
        guard fm.fileExists(atPath: resolvedAudioURL.path) else {
          throw SnapzyProjectPackageError.audioMediaMissing(resolvedAudioURL)
        }
        return clip.withSource(.file(url: resolvedAudioURL))
      }
    }

    // 5. Remap custom wallpaper / blurred background URL if embedded in package; never allow
    // an unmapped external file URL from an untrusted manifest to escape the package boundary.
    if let bgRelPath = manifest.backgroundImageRelativePath {
      let bgURL = try resolveRelativePath(bgRelPath, inside: normalizedURL)
      if fm.fileExists(atPath: bgURL.path) {
        switch sessionData.backgroundStyle {
        case .wallpaper:
          sessionData.backgroundStyle = .wallpaper(bgURL)
        case .blurred:
          sessionData.backgroundStyle = .blurred(bgURL)
        default:
          break
        }
      } else {
        switch sessionData.backgroundStyle {
        case .wallpaper, .blurred:
          sessionData.backgroundStyle = .none
        default:
          break
        }
      }
    } else {
      switch sessionData.backgroundStyle {
      case .wallpaper, .blurred:
        sessionData.backgroundStyle = .none
      default:
        break
      }
    }

    return LoadedProject(
      packageURL: normalizedURL,
      manifest: manifest,
      sessionData: sessionData,
      playheadSeconds: manifest.playheadSeconds
    )
  }
}
