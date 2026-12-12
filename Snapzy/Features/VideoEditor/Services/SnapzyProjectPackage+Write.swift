//
//  SnapzyProjectPackage+Write.swift
//  Snapzy
//
//  Staged, verified, atomic package write.
//

import AppKit
import CoreMedia
import CryptoKit
import Foundation
import UniformTypeIdentifiers

nonisolated extension SnapzyProjectPackage {
  // MARK: - Private Atomic Write Implementation

  static func writePackageInternal(
    sessionData: VideoEditorSessionData,
    playheadSeconds: Double,
    existingPackageURL: URL?,
    studioCameraSidecarURL: URL?,
    studioCursorImagesSidecarURL: URL?,
    referencedFontNames: [String: String],
    to destinationURL: URL
  ) throws -> LoadedProject {
    let fm = FileManager.default
    guard isProjectURL(destinationURL) else {
      throw SnapzyProjectPackageError.invalidPackageURL(destinationURL)
    }

    let primarySourceURL = sessionData.sourceSnapshotURL
    guard fm.fileExists(atPath: primarySourceURL.path) else {
      throw SnapzyProjectPackageError.primaryMediaMissing(primarySourceURL)
    }

    let parentDirectory = destinationURL.deletingLastPathComponent()
    try fm.createDirectory(at: parentDirectory, withIntermediateDirectories: true)

    let fallbackPkgURL: URL? = if let existingPackageURL, fm.fileExists(atPath: existingPackageURL.path) {
      existingPackageURL
    } else if fm.fileExists(atPath: destinationURL.path) {
      destinationURL
    } else {
      nil
    }
    let previousManifest = fallbackPkgURL.flatMap { try? readManifest(from: $0) }
    let previousCreatedAt = previousManifest?.createdAt ?? Date()
    let now = Date()

    let stagingDirectory = parentDirectory.appendingPathComponent(
      // Keeps the `.snapzy` extension so the staged package can be fully verified by `loadCore`.
      ".\(destinationURL.deletingPathExtension().lastPathComponent).tmp-\(UUID().uuidString).\(fileExtension)",
      isDirectory: true
    )
    var didCommit = false
    defer {
      if !didCommit {
        try? fm.removeItem(at: stagingDirectory)
      }
    }

    let stagingMediaDir = stagingDirectory.appendingPathComponent(mediaDirectoryName, isDirectory: true)
    try fm.createDirectory(at: stagingMediaDir, withIntermediateDirectories: true)

    // 1. Copy primary media (uses APFS clonefile automatically on same volume)
    let primaryExt = sanitizedExtension(for: primarySourceURL, fallback: "mov")
    let primaryRelPath = "\(mediaDirectoryName)/primary.\(primaryExt)"
    let stagingPrimaryURL = stagingDirectory.appendingPathComponent(primaryRelPath, isDirectory: false)
    try fm.copyItem(at: primarySourceURL, to: stagingPrimaryURL)

    var copiedMediaByCanonicalPath: [String: String] = [
      canonicalPath(for: primarySourceURL): primaryRelPath,
    ]

    // 2. Copy all secondary TimelineClip `.file` media
    var secondaryClipRelativePaths: [UUID: String] = [:]
    var packagedClips: [TimelineClip] = []
    packagedClips.reserveCapacity(sessionData.clips.count)
    var mediaSlotCounter = 1

    /// Copies one external media file into `Media/` (once per canonical source path) and
    /// returns its package-relative path. Falls back to the previous package's copy when the
    /// live URL is gone (e.g. its original was deleted after the last save).
    func packageMedia(
      _ rawURL: URL,
      previousRelativePath: String?,
      prefix: String,
      missing: (URL) -> SnapzyProjectPackageError
    ) throws -> String {
      let sourceURL: URL
      if rawURL.isFileURL, fm.fileExists(atPath: rawURL.path) {
        sourceURL = rawURL
      } else if let fallbackPkgURL,
                let previousRelativePath,
                let prevURL = try? resolveRelativePath(previousRelativePath, inside: fallbackPkgURL),
                fm.fileExists(atPath: prevURL.path) {
        sourceURL = prevURL
      } else {
        throw missing(rawURL)
      }
      let canon = canonicalPath(for: sourceURL)
      if let existingRel = copiedMediaByCanonicalPath[canon] {
        return existingRel
      }
      let candidateRel = String(
        format: "%@/%@-%02d-%@-%@.%@",
        mediaDirectoryName,
        prefix,
        mediaSlotCounter,
        shortHash(for: canon),
        sanitizedFileStem(for: sourceURL, fallback: prefix),
        sanitizedExtension(for: sourceURL, fallback: prefix == "audio" ? "m4a" : "mov")
      )
      mediaSlotCounter += 1
      try fm.copyItem(at: sourceURL, to: stagingDirectory.appendingPathComponent(candidateRel, isDirectory: false))
      copiedMediaByCanonicalPath[canon] = candidateRel
      return candidateRel
    }

    for clip in sessionData.clips {
      guard case .file(let rawClipSourceURL) = clip.source else {
        packagedClips.append(clip)
        continue
      }
      let relPath = try packageMedia(
        rawClipSourceURL,
        previousRelativePath: previousManifest?.secondaryClipRelativePaths[clip.id],
        prefix: "clip",
        missing: SnapzyProjectPackageError.secondaryMediaMissing
      )
      secondaryClipRelativePaths[clip.id] = relPath
      packagedClips.append(clip.withSource(.file(url: destinationURL.appendingPathComponent(relPath, isDirectory: false))))
    }

    // 2b. Copy imported / detached audio clip `.file` media (shares copies with video clips).
    var audioClipRelativePaths: [UUID: String] = [:]
    var packagedAudioClips: [AudioTimelineClip]?
    if let audioClips = sessionData.audioClips {
      packagedAudioClips = try audioClips.map { clip in
        guard case .file(let rawAudioURL) = clip.source else { return clip }
        let relPath = try packageMedia(
          rawAudioURL,
          previousRelativePath: previousManifest?.audioClipRelativePaths[clip.id],
          prefix: "audio",
          missing: SnapzyProjectPackageError.audioMediaMissing
        )
        audioClipRelativePaths[clip.id] = relPath
        return clip.withSource(.file(url: destinationURL.appendingPathComponent(relPath, isDirectory: false)))
      }
    }

    // 3. Write RecordingMetadata & optional Studio sidecars
    var recordingMetadataRelPath: String?
    var cameraSidecarRelPath: String?
    var cursorImagesRelPath: String?
    if var metadata = sessionData.recordingMetadata {
      if metadata.audioSourceURL != nil {
        metadata.audioSourceURL = destinationURL.appendingPathComponent(primaryRelPath, isDirectory: false)
      }
      let metaRel = "\(mediaDirectoryName)/\(recordingMetadataFileName)"
      let metaURL = stagingDirectory.appendingPathComponent(metaRel, isDirectory: false)
      let metaEncoder = JSONEncoder()
      metaEncoder.outputFormatting = [.prettyPrinted, .sortedKeys]
      try metaEncoder.encode(metadata).write(to: metaURL, options: .atomic)
      recordingMetadataRelPath = metaRel

      if let camURL = studioCameraSidecarURL,
         let camName = metadata.cameraSource?.fileName,
         isSafeSinglePathComponent(camName),
         fm.fileExists(atPath: camURL.path) {
        let sidecarsDir = stagingMediaDir
          .appendingPathComponent("Sidecars", isDirectory: true)
          .appendingPathComponent("CameraSources", isDirectory: true)
        try fm.createDirectory(at: sidecarsDir, withIntermediateDirectories: true)
        let rel = "\(mediaDirectoryName)/Sidecars/CameraSources/\(camName)"
        if copyBoundedSidecarFile(from: camURL, to: stagingDirectory.appendingPathComponent(rel)) {
          cameraSidecarRelPath = rel
        }
      } else if let fallbackPkgURL,
                let prevRel = previousManifest?.cameraSidecarRelativePath,
                let prevURL = try? resolveRelativePath(prevRel, inside: fallbackPkgURL),
                fm.fileExists(atPath: prevURL.path) {
        let destSidecar = stagingDirectory.appendingPathComponent(prevRel)
        try fm.createDirectory(at: destSidecar.deletingLastPathComponent(), withIntermediateDirectories: true)
        if copyBoundedSidecarFile(from: prevURL, to: destSidecar) {
          cameraSidecarRelPath = prevRel
        }
      }

      if let cursorDir = studioCursorImagesSidecarURL,
         let folderName = metadata.cursorCapture?.imagesFolderName,
         isSafeSinglePathComponent(folderName),
         fm.fileExists(atPath: cursorDir.path) {
        let sidecarsDir = stagingMediaDir
          .appendingPathComponent("Sidecars", isDirectory: true)
          .appendingPathComponent("CursorImages", isDirectory: true)
        try fm.createDirectory(at: sidecarsDir, withIntermediateDirectories: true)
        let rel = "\(mediaDirectoryName)/Sidecars/CursorImages/\(folderName)"
        if (try? fm.copyItem(at: cursorDir, to: stagingDirectory.appendingPathComponent(rel))) != nil {
          cursorImagesRelPath = rel
        }
      } else if let fallbackPkgURL,
                let prevRel = previousManifest?.cursorImagesRelativePath,
                let prevURL = try? resolveRelativePath(prevRel, inside: fallbackPkgURL),
                fm.fileExists(atPath: prevURL.path) {
        let destSidecar = stagingDirectory.appendingPathComponent(prevRel)
        try fm.createDirectory(at: destSidecar.deletingLastPathComponent(), withIntermediateDirectories: true)
        if (try? fm.copyItem(at: prevURL, to: destSidecar)) != nil {
          cursorImagesRelPath = prevRel
        }
      }
    }

    // 5. Copy custom wallpaper / blurred background image if applicable
    var backgroundImageRelPath: String?
    var packagedBackgroundStyle = sessionData.backgroundStyle
    let resolveBackgroundURL: (URL) -> URL? = { bgURL in
      if bgURL.isFileURL, fm.fileExists(atPath: bgURL.path) {
        return bgURL
      }
      if let fallbackPkgURL,
         let prevRel = previousManifest?.backgroundImageRelativePath,
         let prevURL = try? resolveRelativePath(prevRel, inside: fallbackPkgURL),
         fm.fileExists(atPath: prevURL.path) {
        return prevURL
      }
      return nil
    }
    switch sessionData.backgroundStyle {
    case .wallpaper(let bgURL):
      if let resolvedBg = resolveBackgroundURL(bgURL) {
        let ext = sanitizedExtension(for: resolvedBg, fallback: "jpg")
        let rel = "\(mediaDirectoryName)/background.\(ext)"
        try fm.copyItem(at: resolvedBg, to: stagingDirectory.appendingPathComponent(rel, isDirectory: false))
        backgroundImageRelPath = rel
        packagedBackgroundStyle = .wallpaper(destinationURL.appendingPathComponent(rel, isDirectory: false))
      }
    case .blurred(let bgURL):
      if let resolvedBg = resolveBackgroundURL(bgURL) {
        let ext = sanitizedExtension(for: resolvedBg, fallback: "jpg")
        let rel = "\(mediaDirectoryName)/background.\(ext)"
        try fm.copyItem(at: resolvedBg, to: stagingDirectory.appendingPathComponent(rel, isDirectory: false))
        backgroundImageRelPath = rel
        packagedBackgroundStyle = .blurred(destinationURL.appendingPathComponent(rel, isDirectory: false))
      }
    default:
      break
    }

    // 6. Merge font reference display names (never copying font binaries into `.snapzy`)
    var mergedFontNames = previousManifest?.referencedFontDisplayNames ?? [:]
    for (k, v) in referencedFontNames {
      mergedFontNames[k] = v
    }

    // 7. Build clean packaged SessionData -> PersistedVideoEditorEditState
    var packagedSession = sessionData
    packagedSession.clips = packagedClips
    packagedSession.audioClips = packagedAudioClips
    packagedSession.backgroundStyle = packagedBackgroundStyle
    let persistedEditState = PersistedVideoEditorEditState(sessionData: packagedSession)

    let appVersion = (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "1.0"
    let manifest = SnapzyProjectManifest(
      schemaVersion: SnapzyProjectManifest.currentSchemaVersion,
      createdAt: previousCreatedAt,
      updatedAt: now,
      appVersion: appVersion,
      primaryMediaRelativePath: primaryRelPath,
      recordingMetadataRelativePath: recordingMetadataRelPath,
      secondaryClipRelativePaths: secondaryClipRelativePaths,
      audioClipRelativePaths: audioClipRelativePaths,
      referencedFontDisplayNames: mergedFontNames.isEmpty ? nil : mergedFontNames,
      backgroundImageRelativePath: backgroundImageRelPath,
      cameraSidecarRelativePath: cameraSidecarRelPath,
      cursorImagesRelativePath: cursorImagesRelPath,
      playheadSeconds: playheadSeconds,
      editState: persistedEditState
    )

    // 8. Write & flush manifest.json, then round-trip validate BEFORE replacing destination!
    let stagingManifestURL = stagingDirectory.appendingPathComponent(manifestFileName, isDirectory: false)
    let encoder = JSONEncoder()
    encoder.dateEncodingStrategy = .iso8601
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    let manifestData = try encoder.encode(manifest)
    try manifestData.write(to: stagingManifestURL, options: .atomic)

    let verifiedData = try readBoundedFileData(from: stagingManifestURL, maxBytes: maxManifestBytes)
    try validateUniqueIDsInManifestJSON(verifiedData)
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    let verifiedManifest = try decoder.decode(SnapzyProjectManifest.self, from: verifiedData)
    guard verifiedManifest.schemaVersion == SnapzyProjectManifest.currentSchemaVersion,
          fm.fileExists(atPath: stagingPrimaryURL.path)
    else {
      throw SnapzyProjectPackageError.manifestCorrupted("Post-write staging verification failed")
    }

    // 8b. Verify the whole staged package (media, audio, background remaps) loads before it can
    // replace anything, so a broken write never costs the user their previous package.
    _ = try loadCore(from: stagingDirectory, restoreSidecars: false)

    // 9. Mark directory as a macOS package before atomic swap
    var stagingResourceURL = stagingDirectory
    var pkgValues = URLResourceValues()
    pkgValues.isPackage = true
    try? stagingResourceURL.setResourceValues(pkgValues)

    do {
      if fm.fileExists(atPath: destinationURL.path) {
        _ = try fm.replaceItemAt(destinationURL, withItemAt: stagingDirectory)
      } else {
        try fm.moveItem(at: stagingDirectory, to: destinationURL)
      }
      didCommit = true
    } catch {
      throw SnapzyProjectPackageError.atomicReplaceFailed(error.localizedDescription)
    }

    // 10. Assert package bit & asynchronously refresh Finder icon without blocking or deadlocking main thread
    applyPackageIcon(to: destinationURL)

    do {
      return try loadCore(from: destinationURL)
    } catch {
      throw SnapzyProjectPackageError.savedButReloadFailed(error.localizedDescription)
    }
  }
}
