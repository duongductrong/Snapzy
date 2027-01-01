//
//  RecordingMetadata.swift
//  Snapzy
//
//  Internal metadata for recordings that need editor-only context.
//

import CoreGraphics
import Foundation
import os.log

private let recordingMetadataLogger = Logger(subsystem: "Snapzy", category: "RecordingMetadata")

nonisolated struct RecordedMouseSample: Codable, Equatable {
  var time: TimeInterval
  var normalizedX: CGFloat
  var normalizedY: CGFloat
  var isInsideCapture: Bool

  var normalizedPoint: CGPoint {
    CGPoint(x: normalizedX, y: normalizedY)
  }
}

nonisolated enum RecordingCoordinateSpace: String, Codable {
  case bottomLeftNormalized
  case topLeftNormalized
}

nonisolated enum RecordingAudioSourceTrackRole: String, Codable, Equatable {
  case systemAudio
  case microphone

  static func roles(capturesSystemAudio: Bool, capturesMicrophone: Bool) -> [RecordingAudioSourceTrackRole] {
    var roles: [RecordingAudioSourceTrackRole] = []
    if capturesSystemAudio {
      roles.append(.systemAudio)
    }
    if capturesMicrophone {
      roles.append(.microphone)
    }
    return roles
  }
}

nonisolated struct RecordingAudioSourceTrack: Codable, Equatable {
  var trackID: Int
  var role: RecordingAudioSourceTrackRole
}

nonisolated struct RecordingMetadata: Codable, Equatable {
  /// v6 adds Studio recording fields (`cursorCapture`, `isCursorBaked`, `cameraSource`).
  static let currentVersion = 6

  var version: Int
  var coordinateSpace: RecordingCoordinateSpace
  var captureSize: CGSize
  var samplesPerSecond: Int
  var mouseSamples: [RecordedMouseSample]
  var audioSourceURL: URL?
  var audioSourceTrackRoles: [RecordingAudioSourceTrackRole]
  var audioSourceTracks: [RecordingAudioSourceTrack]
  /// Cursor data of a Studio recording; `nil` when the cursor was not captured apart.
  var cursorCapture: RecordingCursorCapture?
  /// True when the cursor is drawn into the video pixels (every ≤v5 recording and any
  /// non-Studio recording). Only Studio recordings set it to false.
  var isCursorBaked: Bool
  /// Camera recorded as a sidecar movie; `nil` when the camera is baked or absent.
  var cameraSource: RecordingCameraSource?
  /// Studio recordings whose shared file was flattened (cursor burned in) keep the
  /// cursor-less original here (`StudioSources` sidecar). The editor opens this one.
  var studioSourceFileName: String?

  init(
    version: Int = RecordingMetadata.currentVersion,
    coordinateSpace: RecordingCoordinateSpace = .topLeftNormalized,
    captureSize: CGSize,
    samplesPerSecond: Int,
    mouseSamples: [RecordedMouseSample],
    audioSourceURL: URL? = nil,
    audioSourceTrackRoles: [RecordingAudioSourceTrackRole] = [],
    audioSourceTracks: [RecordingAudioSourceTrack] = [],
    cursorCapture: RecordingCursorCapture? = nil,
    isCursorBaked: Bool = true,
    cameraSource: RecordingCameraSource? = nil,
    studioSourceFileName: String? = nil
  ) {
    self.version = version
    self.coordinateSpace = coordinateSpace
    self.captureSize = captureSize
    self.samplesPerSecond = samplesPerSecond
    self.mouseSamples = mouseSamples
    self.audioSourceURL = audioSourceURL
    self.audioSourceTrackRoles = audioSourceTrackRoles
    self.audioSourceTracks = audioSourceTracks
    self.cursorCapture = cursorCapture
    self.isCursorBaked = isCursorBaked
    self.cameraSource = cameraSource
    self.studioSourceFileName = studioSourceFileName
  }

  private enum CodingKeys: String, CodingKey {
    case version
    case coordinateSpace
    case captureSize
    case samplesPerSecond
    case mouseSamples
    case audioSourceURL
    case audioSourceTrackRoles
    case audioSourceTracks
    case cursorCapture
    case isCursorBaked
    case cameraSource
    case studioSourceFileName
  }

  init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    let decodedVersion = try container.decodeIfPresent(Int.self, forKey: .version) ?? 1
    let decodedCoordinateSpace = try container.decodeIfPresent(
      RecordingCoordinateSpace.self,
      forKey: .coordinateSpace
    )

    version = decodedVersion
    coordinateSpace = decodedCoordinateSpace ?? (
      decodedVersion >= 2
        ? .topLeftNormalized
        : .bottomLeftNormalized
    )
    captureSize = try container.decode(CGSize.self, forKey: .captureSize)
    samplesPerSecond = try container.decode(Int.self, forKey: .samplesPerSecond)
    mouseSamples = try container.decode([RecordedMouseSample].self, forKey: .mouseSamples)
    audioSourceURL = try container.decodeIfPresent(URL.self, forKey: .audioSourceURL)
    audioSourceTrackRoles = try container.decodeIfPresent(
      [RecordingAudioSourceTrackRole].self,
      forKey: .audioSourceTrackRoles
    ) ?? []
    audioSourceTracks = try container.decodeIfPresent(
      [RecordingAudioSourceTrack].self,
      forKey: .audioSourceTracks
    ) ?? []
    cursorCapture = try container.decodeIfPresent(RecordingCursorCapture.self, forKey: .cursorCapture)
    // Absent for every ≤v5 file and for non-Studio v6 recordings: the cursor is baked.
    isCursorBaked = try container.decodeIfPresent(Bool.self, forKey: .isCursorBaked) ?? true
    cameraSource = try container.decodeIfPresent(RecordingCameraSource.self, forKey: .cameraSource)
    studioSourceFileName = try container.decodeIfPresent(String.self, forKey: .studioSourceFileName)
  }

  func encode(to encoder: Encoder) throws {
    var container = encoder.container(keyedBy: CodingKeys.self)
    try container.encode(version, forKey: .version)
    try container.encode(coordinateSpace, forKey: .coordinateSpace)
    try container.encode(captureSize, forKey: .captureSize)
    try container.encode(samplesPerSecond, forKey: .samplesPerSecond)
    try container.encode(mouseSamples, forKey: .mouseSamples)
    try container.encodeIfPresent(audioSourceURL, forKey: .audioSourceURL)
    if !audioSourceTrackRoles.isEmpty {
      try container.encode(audioSourceTrackRoles, forKey: .audioSourceTrackRoles)
    }
    if !audioSourceTracks.isEmpty {
      try container.encode(audioSourceTracks, forKey: .audioSourceTracks)
    }
    try container.encodeIfPresent(cursorCapture, forKey: .cursorCapture)
    if !isCursorBaked {
      try container.encode(isCursorBaked, forKey: .isCursorBaked)
    }
    try container.encodeIfPresent(cameraSource, forKey: .cameraSource)
    try container.encodeIfPresent(studioSourceFileName, forKey: .studioSourceFileName)
  }
}

@MainActor
enum RecordingMetadataStore {
  enum StoreError: LocalizedError, Equatable {
    case indexTooLarge(bytes: Int, limit: Int)

    var errorDescription: String? {
      switch self {
      case .indexTooLarge(let bytes, let limit):
        return "Recording metadata index exceeds size limit (\(bytes) bytes > \(limit) bytes)."
      }
    }
  }

  #if DEBUG
  static var testAppSupportDirectoryOverride: URL?
  static var testMaxIndexFileBytesOverride: Int?
  #endif

  private struct StoreLocation {
    let entriesURL: URL
    let indexURL: URL
    let rootURL: URL

    func sidecarURL(for kind: RecordingSidecarKind) -> URL {
      rootURL.appendingPathComponent(kind.folderName, isDirectory: true)
    }
  }

  private struct MetadataIndex: Codable {
    var entries: [MetadataIndexEntry] = []
  }

  private struct MetadataIndexEntry: Codable, Equatable {
    var id: UUID
    var lastKnownPath: String
    var bookmarkData: Data
    var staleSince: Date?
  }

  private enum CleanupDisposition {
    case keep(MetadataIndexEntry)
    case delete
  }

  private static let appSupportFolderName = "Snapzy"
  private static let capturesFolderName = "Captures"
  private static let storeFolderName = "RecordingMetadata"
  private static let entriesFolderName = "Entries"
  private static let indexFileName = "index.json"
  private static let metadataFileExtension = "json"
  private static let legacySidecarExtension = "snapzy-recording.json"
  private static let orphanGracePeriod: TimeInterval = 24 * 60 * 60

  private enum StoreLayout {
    case unified
    case legacy

    var pathComponents: [String] {
      switch self {
      case .unified:
        return [RecordingMetadataStore.capturesFolderName, RecordingMetadataStore.storeFolderName]
      case .legacy:
        return [RecordingMetadataStore.storeFolderName]
      }
    }
  }

  static func load(for videoURL: URL) -> RecordingMetadata? {
    do {
      let unifiedLocation = try requiredStoreLocation()
      var unifiedIndex = try loadIndex(from: unifiedLocation)

      if let metadata = try loadStoredMetadata(
        for: videoURL,
        location: unifiedLocation,
        index: &unifiedIndex
      ) {
        return metadata.canonicalizedForCurrentVersion()
      }

      if let metadata = try migrateLegacySidecarIfNeeded(
        for: videoURL,
        location: unifiedLocation,
        index: &unifiedIndex
      ) {
        return metadata.canonicalizedForCurrentVersion()
      }

      for (layout, location) in try allStoreLocationsForRead() where layout == .legacy {
        var index = try loadIndex(from: location)
        guard let metadata = try loadStoredMetadata(for: videoURL, location: location, index: &index)
        else {
          continue
        }

        let canonicalMetadata = metadata.canonicalizedForCurrentVersion()
        try save(canonicalMetadata, for: videoURL)
        try? deleteStoredMetadata(for: videoURL, location: location, index: &index)
        return canonicalMetadata
      }
    } catch {
      recordingMetadataLogger.error("Failed to load recording metadata for \(videoURL.path, privacy: .public): \(error.localizedDescription, privacy: .public)")
    }

    return nil
  }

  static func save(_ metadata: RecordingMetadata, for videoURL: URL) throws {
    let location = try requiredStoreLocation()
    var index = try loadIndex(from: location)

    let existingEntry = resolveEntry(for: videoURL, index: index)?.entry
    let entry = try makeEntry(id: existingEntry?.id ?? UUID(), for: videoURL)
    let metadataURL = self.metadataURL(for: entry.id, location: location)
    let normalizedMetadata = metadata.canonicalizedForCurrentVersion()

    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    let data = try encoder.encode(normalizedMetadata)

    upsert(entry: entry, into: &index)
    let indexData = try encodedIndexData(index)

    try data.write(to: metadataURL, options: .atomic)
    do {
      try indexData.write(to: location.indexURL, options: .atomic)
    } catch {
      if existingEntry == nil {
        try? FileManager.default.removeItem(at: metadataURL)
      }
      throw error
    }

    if let legacyLocation = try storeLocation(layout: .legacy, createIfNeeded: false),
       legacyLocation.entriesURL != location.entriesURL,
       var legacyIndex = try? loadIndex(from: legacyLocation) {
      try? deleteStoredMetadata(for: videoURL, location: legacyLocation, index: &legacyIndex)
    }
    try deleteLegacySidecarIfPresent(for: videoURL)
  }

  static func storeAudioSource(from sourceURL: URL) throws -> URL {
    try storeSidecar(from: sourceURL, kind: .audio)
  }

  /// Copies a file (or folder, for cursor images) into the store's folder for `kind`
  /// under a fresh UUID name. Metadata references it via `audioSourceURL` (absolute) or
  /// by `lastPathComponent` (camera, cursor images); deleting the metadata — directly
  /// or through orphan cleanup — deletes the sidecar too.
  static func storeSidecar(from sourceURL: URL, kind: RecordingSidecarKind) throws -> URL {
    let location = try requiredStoreLocation()
    let kindURL = location.sidecarURL(for: kind)
    try FileManager.default.createDirectory(at: kindURL, withIntermediateDirectories: true)
    var destinationURL = kindURL.appendingPathComponent(UUID().uuidString)
    if let fileExtension = sourceURL.pathExtension.isEmpty ? kind.defaultPathExtension : sourceURL.pathExtension {
      destinationURL.appendPathExtension(fileExtension)
    }

    try FileManager.default.copyItem(at: sourceURL, to: destinationURL)
    return destinationURL
  }

  /// Location of a sidecar item stored under `name` for `kind`, or `nil` when the name
  /// would escape the kind's folder.
  static func sidecarURL(named name: String, kind: RecordingSidecarKind) throws -> URL? {
    let location = try requiredStoreLocation()
    return RecordingSidecarReference.named(kind, name).resolvedURL(in: location.sidecarURL(for: kind))
  }

  static func moveAssociation(from oldURL: URL, to newURL: URL) throws {
    let unifiedLocation = try requiredStoreLocation()
    var unifiedIndex = try loadIndex(from: unifiedLocation)

    if let resolved = resolveEntry(for: oldURL, index: unifiedIndex) {
      let entry = try makeEntry(id: resolved.entry.id, for: newURL)
      unifiedIndex.entries[resolved.index] = entry
      try saveIndex(unifiedIndex, to: unifiedLocation)
      if let legacyLocation = try storeLocation(layout: .legacy, createIfNeeded: false),
         legacyLocation.entriesURL != unifiedLocation.entriesURL,
         var legacyIndex = try? loadIndex(from: legacyLocation) {
        try? deleteStoredMetadata(for: oldURL, location: legacyLocation, index: &legacyIndex)
      }
      try deleteLegacySidecarIfPresent(for: oldURL)
      try deleteLegacySidecarIfPresent(for: newURL)
      return
    }

    if let legacyLocation = try storeLocation(layout: .legacy, createIfNeeded: false),
       legacyLocation.entriesURL != unifiedLocation.entriesURL {
      var legacyIndex = try loadIndex(from: legacyLocation)
      if let metadata = try loadStoredMetadata(for: oldURL, location: legacyLocation, index: &legacyIndex) {
        try save(metadata, for: newURL)
        try? deleteStoredMetadata(for: oldURL, location: legacyLocation, index: &legacyIndex)
        try deleteLegacySidecarIfPresent(for: oldURL)
        try deleteLegacySidecarIfPresent(for: newURL)
        return
      }
    }

    if let metadata = try loadLegacySidecarMetadata(for: oldURL) {
      try save(metadata, for: newURL)
      try deleteLegacySidecarIfPresent(for: oldURL)
    }
  }

  static func delete(for videoURL: URL) throws {
    var firstError: Error?
    for location in try allStoreLocationsForMaintenance() {
      do {
        var index = try loadIndex(from: location)
        try deleteStoredMetadata(for: videoURL, location: location, index: &index)
      } catch {
        if firstError == nil { firstError = error }
      }
    }

    do {
      try deleteLegacySidecarIfPresent(for: videoURL)
    } catch {
      if firstError == nil { firstError = error }
    }

    if let firstError {
      throw firstError
    }
  }

  static func performOrphanCleanup(now: Date = Date()) throws {
    var firstError: Error?
    for location in try allStoreLocationsForMaintenance() {
      do {
        var index = try loadIndex(from: location)
        var keptEntries: [MetadataIndexEntry] = []
        var metadataURLsToDelete: [URL] = []

        for entry in index.entries {
          let metadataURL = self.metadataURL(for: entry.id, location: location)

          guard FileManager.default.fileExists(atPath: metadataURL.path) else {
            metadataURLsToDelete.append(metadataURL)
            continue
          }

          switch cleanupDisposition(for: entry, now: now) {
          case .keep(let updatedEntry):
            keptEntries.append(updatedEntry)
          case .delete:
            metadataURLsToDelete.append(metadataURL)
          }
        }

        guard keptEntries != index.entries || !metadataURLsToDelete.isEmpty else {
          continue
        }

        index.entries = keptEntries
        try saveIndex(index, to: location)

        for metadataURL in metadataURLsToDelete {
          deleteMetadataFileAndSidecars(at: metadataURL, location: location)
        }
      } catch {
        if firstError == nil { firstError = error }
      }
    }

    if let firstError {
      throw firstError
    }
  }

  private static func resolvedAppSupportDirectory() -> URL? {
    #if DEBUG
    if let override = testAppSupportDirectoryOverride {
      return override
    }
    #endif
    return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
  }

  private static func storeLocation(
    layout: StoreLayout,
    createIfNeeded: Bool
  ) throws -> StoreLocation? {
    guard let appSupportURL = resolvedAppSupportDirectory() else {
      return nil
    }

    let baseURL = appSupportURL
      .appendingPathComponent(appSupportFolderName, isDirectory: true)

    let rootURL = layout.pathComponents.reduce(baseURL) { partial, component in
      partial.appendingPathComponent(component, isDirectory: true)
    }
    let entriesURL = rootURL.appendingPathComponent(entriesFolderName, isDirectory: true)
    let audioSourcesURL = rootURL.appendingPathComponent(RecordingSidecarKind.audio.folderName, isDirectory: true)
    let indexURL = rootURL.appendingPathComponent(indexFileName)

    if createIfNeeded {
      try FileManager.default.createDirectory(
        at: entriesURL,
        withIntermediateDirectories: true,
        attributes: nil
      )
      try FileManager.default.createDirectory(
        at: audioSourcesURL,
        withIntermediateDirectories: true,
        attributes: nil
      )
    } else if !FileManager.default.fileExists(atPath: rootURL.path) {
      return nil
    }

    return StoreLocation(
      entriesURL: entriesURL,
      indexURL: indexURL,
      rootURL: rootURL
    )
  }

  private static func requiredStoreLocation() throws -> StoreLocation {
    if let location = try storeLocation(layout: .unified, createIfNeeded: true) {
      return location
    }

    throw CocoaError(.fileNoSuchFile)
  }

  private static func allStoreLocationsForRead() throws -> [(layout: StoreLayout, location: StoreLocation)] {
    var result: [(layout: StoreLayout, location: StoreLocation)] = []

    if let unified = try storeLocation(layout: .unified, createIfNeeded: false) {
      result.append((.unified, unified))
    }

    if let legacy = try storeLocation(layout: .legacy, createIfNeeded: false) {
      let alreadyIncluded = result.contains { $0.location.entriesURL == legacy.entriesURL }
      if !alreadyIncluded {
        result.append((.legacy, legacy))
      }
    }

    return result
  }

  private static func allStoreLocationsForMaintenance() throws -> [StoreLocation] {
    var locations: [StoreLocation] = []

    if let unified = try storeLocation(layout: .unified, createIfNeeded: false) {
      locations.append(unified)
    }

    if let legacy = try storeLocation(layout: .legacy, createIfNeeded: false),
       !locations.contains(where: { $0.entriesURL == legacy.entriesURL }) {
      locations.append(legacy)
    }

    return locations
  }

  /// Metadata grows with the recording: about 20 KB per second at 120 Hz mouse sampling,
  /// so this leaves room for recordings of several hours.
  static let maxMetadataFileBytes: Int = 268_435_456
  private static let maxIndexFileBytes: Int = 16_777_216

  private static var effectiveMaxIndexFileBytes: Int {
    #if DEBUG
    return testMaxIndexFileBytesOverride ?? maxIndexFileBytes
    #else
    return maxIndexFileBytes
    #endif
  }

  private static func readBoundedMetadataData(
    from url: URL,
    maxBytes: Int = maxMetadataFileBytes
  ) throws -> Data {
    let values = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
    guard values.isRegularFile == true else {
      throw CocoaError(.fileReadCorruptFile)
    }
    if let fileSize = values.fileSize, fileSize < 0 || fileSize > maxBytes {
      throw CocoaError(.fileReadTooLarge)
    }
    let data = try Data(contentsOf: url, options: [.mappedIfSafe])
    guard data.count <= maxBytes else {
      throw CocoaError(.fileReadTooLarge)
    }
    return data
  }

  private static func loadIndex(from location: StoreLocation) throws -> MetadataIndex {
    try readIndex(at: location.indexURL)
  }

  // Only a genuinely missing index is a new store. Decoding and I/O errors
  // must propagate to writers so a later save cannot replace the catalog.
  private static func readIndex(at url: URL) throws -> MetadataIndex {
    do {
      let data = try readBoundedMetadataData(from: url, maxBytes: effectiveMaxIndexFileBytes)
      return try JSONDecoder().decode(MetadataIndex.self, from: data)
    } catch CocoaError.fileReadNoSuchFile, CocoaError.fileNoSuchFile {
      return MetadataIndex()
    } catch {
      recordingMetadataLogger.error("Failed to read metadata index at \(url.path, privacy: .public): \(error.localizedDescription, privacy: .public)")
      throw error
    }
  }

  private static func encodedIndexData(_ index: MetadataIndex) throws -> Data {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    let data = try encoder.encode(index)
    let limit = effectiveMaxIndexFileBytes
    guard data.count <= limit else {
      throw StoreError.indexTooLarge(bytes: data.count, limit: limit)
    }
    return data
  }

  private static func saveIndex(_ index: MetadataIndex, to location: StoreLocation) throws {
    let data = try encodedIndexData(index)
    try data.write(to: location.indexURL, options: .atomic)
  }

  private static func loadStoredMetadata(
    for videoURL: URL,
    location: StoreLocation,
    index: inout MetadataIndex
  ) throws -> RecordingMetadata? {
    guard let resolved = resolveEntry(for: videoURL, index: index) else {
      return nil
    }

    let metadataURL = self.metadataURL(for: resolved.entry.id, location: location)
    guard FileManager.default.fileExists(atPath: metadataURL.path) else {
      index.entries.remove(at: resolved.index)
      try saveIndex(index, to: location)
      return nil
    }

    let data = try readBoundedMetadataData(from: metadataURL)
    let metadata = try JSONDecoder().decode(RecordingMetadata.self, from: data)

    if index.entries[resolved.index] != resolved.entry {
      index.entries[resolved.index] = resolved.entry
      do {
        try saveIndex(index, to: location)
      } catch {
        recordingMetadataLogger.error("Failed to refresh metadata index entry for \(videoURL.path, privacy: .public): \(error.localizedDescription, privacy: .public)")
      }
    }

    return metadata
  }

  private static func deleteStoredMetadata(
    for videoURL: URL,
    location: StoreLocation,
    index: inout MetadataIndex
  ) throws {
    guard let resolved = resolveEntry(for: videoURL, index: index) else {
      return
    }

    let metadataURL = self.metadataURL(for: resolved.entry.id, location: location)
    index.entries.remove(at: resolved.index)
    try saveIndex(index, to: location)

    deleteMetadataFileAndSidecars(at: metadataURL, location: location)
  }

  private static func resolveEntry(
    for videoURL: URL,
    index: MetadataIndex
  ) -> (index: Int, entry: MetadataIndexEntry)? {
    let targetPath = normalizedPath(for: videoURL)

    if let exactIndex = index.entries.firstIndex(where: { $0.lastKnownPath == targetPath }) {
      return (exactIndex, refreshedEntry(index.entries[exactIndex], with: videoURL))
    }

    for (indexPosition, entry) in index.entries.enumerated() {
      guard let bookmarkedURL = resolveBookmarkedURL(for: entry) else { continue }
      guard normalizedPath(for: bookmarkedURL) == targetPath else { continue }
      return (indexPosition, refreshedEntry(entry, with: videoURL))
    }

    return nil
  }

  private static func upsert(entry: MetadataIndexEntry, into index: inout MetadataIndex) {
    if let existingIndex = index.entries.firstIndex(where: { $0.id == entry.id }) {
      index.entries[existingIndex] = entry
    } else {
      index.entries.append(entry)
    }
  }

  private static func makeEntry(id: UUID, for videoURL: URL) throws -> MetadataIndexEntry {
    MetadataIndexEntry(
      id: id,
      lastKnownPath: normalizedPath(for: videoURL),
      bookmarkData: try videoBookmarkData(for: videoURL),
      staleSince: nil
    )
  }

  private static func refreshedEntry(_ entry: MetadataIndexEntry, with videoURL: URL) -> MetadataIndexEntry {
    var refreshed = entry
    refreshed.lastKnownPath = normalizedPath(for: videoURL)
    refreshed.staleSince = nil

    if let bookmarkData = try? videoBookmarkData(for: videoURL) {
      refreshed.bookmarkData = bookmarkData
    }

    return refreshed
  }

  private static func videoBookmarkData(for videoURL: URL) throws -> Data {
    try SandboxFileAccessManager.shared.withScopedAccess(to: videoURL) {
      try videoURL.standardizedFileURL.bookmarkData(
        options: [.minimalBookmark],
        includingResourceValuesForKeys: nil,
        relativeTo: nil
      )
    }
  }

  private static func resolveBookmarkedURL(for entry: MetadataIndexEntry) -> URL? {
    var isStale = false

    do {
      return try URL(
        resolvingBookmarkData: entry.bookmarkData,
        options: [.withoutUI, .withoutMounting],
        relativeTo: nil,
        bookmarkDataIsStale: &isStale
      )
      .standardizedFileURL
      .resolvingSymlinksInPath()
    } catch {
      return nil
    }
  }

  private static func cleanupDisposition(
    for entry: MetadataIndexEntry,
    now: Date
  ) -> CleanupDisposition {
    if let bookmarkedURL = resolveBookmarkedURL(for: entry),
       FileManager.default.fileExists(atPath: bookmarkedURL.path)
    {
      return .keep(refreshedCleanupEntry(entry, resolvedURL: bookmarkedURL))
    }

    let lastKnownURL = URL(fileURLWithPath: entry.lastKnownPath)
    if FileManager.default.fileExists(atPath: lastKnownURL.path) {
      return .keep(refreshedCleanupEntry(entry, resolvedURL: lastKnownURL))
    }

    guard let staleSince = entry.staleSince else {
      var staleEntry = entry
      staleEntry.staleSince = now
      return .keep(staleEntry)
    }

    if now.timeIntervalSince(staleSince) >= orphanGracePeriod {
      return .delete
    }

    return .keep(entry)
  }

  private static func refreshedCleanupEntry(
    _ entry: MetadataIndexEntry,
    resolvedURL: URL
  ) -> MetadataIndexEntry {
    var refreshed = entry
    refreshed.lastKnownPath = normalizedPath(for: resolvedURL)
    refreshed.staleSince = nil

    if let bookmarkData = try? videoBookmarkData(for: resolvedURL) {
      refreshed.bookmarkData = bookmarkData
    }

    return refreshed
  }

  private static func normalizedPath(for videoURL: URL) -> String {
    videoURL.standardizedFileURL.resolvingSymlinksInPath().path
  }

  private static func metadataURL(for id: UUID, location: StoreLocation) -> URL {
    location.entriesURL
      .appendingPathComponent(id.uuidString)
      .appendingPathExtension(metadataFileExtension)
  }

  /// Deletes the metadata file and every sidecar it references that lives inside this
  /// store (audio source, camera movie, cursor image folder). References pointing
  /// outside the store are never touched.
  private static func deleteMetadataFileAndSidecars(at metadataURL: URL, location: StoreLocation) {
    if
      let data = try? readBoundedMetadataData(from: metadataURL),
      let metadata = try? JSONDecoder().decode(RecordingMetadata.self, from: data)
    {
      for reference in metadata.sidecarReferences {
        guard let sidecarURL = reference.resolvedURL(in: location.sidecarURL(for: reference.kind)),
              FileManager.default.fileExists(atPath: sidecarURL.path)
        else { continue }
        try? FileManager.default.removeItem(at: sidecarURL)
      }
    } else if FileManager.default.fileExists(atPath: metadataURL.path) {
      recordingMetadataLogger.error("Unreadable recording metadata at \(metadataURL.path, privacy: .public); its sidecars may be left behind")
    }

    if FileManager.default.fileExists(atPath: metadataURL.path) {
      try? FileManager.default.removeItem(at: metadataURL)
    }
  }

  private static func migrateLegacySidecarIfNeeded(
    for videoURL: URL,
    location: StoreLocation,
    index: inout MetadataIndex
  ) throws -> RecordingMetadata? {
    guard let metadata = try loadLegacySidecarMetadata(for: videoURL) else {
      return nil
    }

    let entry = try makeEntry(id: UUID(), for: videoURL)
    let metadataURL = self.metadataURL(for: entry.id, location: location)
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    let data = try encoder.encode(metadata)

    upsert(entry: entry, into: &index)
    let indexData = try encodedIndexData(index)

    try data.write(to: metadataURL, options: .atomic)
    do {
      try indexData.write(to: location.indexURL, options: .atomic)
    } catch {
      try? FileManager.default.removeItem(at: metadataURL)
      throw error
    }
    try deleteLegacySidecarIfPresent(for: videoURL)

    return metadata
  }

  private static func loadLegacySidecarMetadata(for videoURL: URL) throws -> RecordingMetadata? {
    let sidecarURL = legacySidecarURL(for: videoURL)

    return try SandboxFileAccessManager.shared.withScopedAccess(to: sidecarURL.deletingLastPathComponent()) {
      guard FileManager.default.fileExists(atPath: sidecarURL.path) else {
        return nil
      }

      let data = try readBoundedMetadataData(from: sidecarURL)
      return try JSONDecoder().decode(RecordingMetadata.self, from: data)
    }
  }

  private static func deleteLegacySidecarIfPresent(for videoURL: URL) throws {
    let sidecarURL = legacySidecarURL(for: videoURL)

    try SandboxFileAccessManager.shared.withScopedAccess(to: sidecarURL.deletingLastPathComponent()) {
      guard FileManager.default.fileExists(atPath: sidecarURL.path) else { return }
      try FileManager.default.removeItem(at: sidecarURL)
    }
  }

  private static func legacySidecarURL(for videoURL: URL) -> URL {
    videoURL
      .deletingPathExtension()
      .appendingPathExtension(legacySidecarExtension)
  }
}

private extension RecordingMetadata {
  func canonicalizedForCurrentVersion() -> RecordingMetadata {
    let normalizedSamples: [RecordedMouseSample]
    switch coordinateSpace {
    case .topLeftNormalized:
      normalizedSamples = mouseSamples
    case .bottomLeftNormalized:
      normalizedSamples = mouseSamples.map { sample in
        var normalized = sample
        normalized.normalizedY = (1 - sample.normalizedY).clamped(to: 0...1)
        return normalized
      }
    }

    return RecordingMetadata(
      version: RecordingMetadata.currentVersion,
      coordinateSpace: .topLeftNormalized,
      captureSize: captureSize,
      samplesPerSecond: samplesPerSecond,
      mouseSamples: normalizedSamples,
      audioSourceURL: audioSourceURL,
      audioSourceTrackRoles: audioSourceTrackRoles,
      audioSourceTracks: audioSourceTracks,
      cursorCapture: cursorCapture,
      isCursorBaked: isCursorBaked,
      cameraSource: cameraSource,
      studioSourceFileName: studioSourceFileName
    )
  }
}

private extension CGFloat {
  func clamped(to range: ClosedRange<CGFloat>) -> CGFloat {
    Swift.min(Swift.max(self, range.lowerBound), range.upperBound)
  }
}
