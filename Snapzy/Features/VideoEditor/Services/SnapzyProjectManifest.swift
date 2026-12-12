//
//  SnapzyProjectManifest.swift
//  Snapzy
//
//  Versioned `manifest.json` model stored at the root of a `.snapzy` package.
//

import Foundation

// MARK: - Versioned Manifest

nonisolated struct SnapzyProjectManifest: Codable, Equatable {
  static let currentSchemaVersion = 1
  static let maxPlayheadSeconds: Double = 864_000

  var schemaVersion: Int
  var createdAt: Date
  var updatedAt: Date
  var appVersion: String
  var primaryMediaRelativePath: String
  var recordingMetadataRelativePath: String?
  var secondaryClipRelativePaths: [UUID: String]
  var audioClipRelativePaths: [UUID: String]
  /// Human-readable display names for referenced custom/installed font IDs (font binaries are never embedded).
  var referencedFontDisplayNames: [String: String]?
  var backgroundImageRelativePath: String?
  var cameraSidecarRelativePath: String?
  var cursorImagesRelativePath: String?
  var playheadSeconds: Double
  var editState: PersistedVideoEditorEditState

  init(
    schemaVersion: Int = SnapzyProjectManifest.currentSchemaVersion,
    createdAt: Date,
    updatedAt: Date,
    appVersion: String,
    primaryMediaRelativePath: String,
    recordingMetadataRelativePath: String? = nil,
    secondaryClipRelativePaths: [UUID: String] = [:],
    audioClipRelativePaths: [UUID: String] = [:],
    referencedFontDisplayNames: [String: String]? = nil,
    backgroundImageRelativePath: String? = nil,
    cameraSidecarRelativePath: String? = nil,
    cursorImagesRelativePath: String? = nil,
    playheadSeconds: Double = 0,
    editState: PersistedVideoEditorEditState
  ) {
    self.schemaVersion = schemaVersion
    self.createdAt = createdAt
    self.updatedAt = updatedAt
    self.appVersion = String(appVersion.prefix(64))
    self.primaryMediaRelativePath = primaryMediaRelativePath
    self.recordingMetadataRelativePath = recordingMetadataRelativePath
    self.secondaryClipRelativePaths = secondaryClipRelativePaths
    self.audioClipRelativePaths = audioClipRelativePaths
    self.referencedFontDisplayNames = referencedFontDisplayNames
    self.backgroundImageRelativePath = backgroundImageRelativePath
    self.cameraSidecarRelativePath = cameraSidecarRelativePath
    self.cursorImagesRelativePath = cursorImagesRelativePath
    self.playheadSeconds = playheadSeconds.isFinite
      ? min(max(0, playheadSeconds), Self.maxPlayheadSeconds)
      : 0
    self.editState = editState
  }

  private enum CodingKeys: String, CodingKey {
    case schemaVersion
    case createdAt
    case updatedAt
    case appVersion
    case primaryMediaRelativePath
    case recordingMetadataRelativePath
    case secondaryClipRelativePaths
    case audioClipRelativePaths
    case referencedFontDisplayNames
    case embeddedFontDisplayNames
    case backgroundImageRelativePath
    case cameraSidecarRelativePath
    case cursorImagesRelativePath
    case playheadSeconds
    case editState
  }

  init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    schemaVersion = try c.decode(Int.self, forKey: .schemaVersion)
    createdAt = try c.decode(Date.self, forKey: .createdAt)
    updatedAt = try c.decode(Date.self, forKey: .updatedAt)
    let rawVersion = try c.decodeIfPresent(String.self, forKey: .appVersion) ?? "1.0"
    appVersion = String(rawVersion.prefix(64))
    primaryMediaRelativePath = try c.decode(String.self, forKey: .primaryMediaRelativePath)
    recordingMetadataRelativePath = try c.decodeIfPresent(String.self, forKey: .recordingMetadataRelativePath)
    secondaryClipRelativePaths = try Self.decodeUUIDPathMap(from: c, forKey: .secondaryClipRelativePaths)
    audioClipRelativePaths = try Self.decodeUUIDPathMap(from: c, forKey: .audioClipRelativePaths)
    referencedFontDisplayNames = try c.decodeIfPresent([String: String].self, forKey: .referencedFontDisplayNames)
      ?? (c.decodeIfPresent([String: String].self, forKey: .embeddedFontDisplayNames))
    backgroundImageRelativePath = try c.decodeIfPresent(String.self, forKey: .backgroundImageRelativePath)
    cameraSidecarRelativePath = try c.decodeIfPresent(String.self, forKey: .cameraSidecarRelativePath)
    cursorImagesRelativePath = try c.decodeIfPresent(String.self, forKey: .cursorImagesRelativePath)
    let rawPlayhead = try c.decodeIfPresent(Double.self, forKey: .playheadSeconds) ?? 0
    playheadSeconds = rawPlayhead.isFinite
      ? min(max(0, rawPlayhead), Self.maxPlayheadSeconds)
      : 0
    editState = try c.decode(PersistedVideoEditorEditState.self, forKey: .editState)
  }

  func encode(to encoder: Encoder) throws {
    var c = encoder.container(keyedBy: CodingKeys.self)
    try c.encode(schemaVersion, forKey: .schemaVersion)
    try c.encode(createdAt, forKey: .createdAt)
    try c.encode(updatedAt, forKey: .updatedAt)
    try c.encode(appVersion, forKey: .appVersion)
    try c.encode(primaryMediaRelativePath, forKey: .primaryMediaRelativePath)
    try c.encodeIfPresent(recordingMetadataRelativePath, forKey: .recordingMetadataRelativePath)
    try c.encode(Self.encodeUUIDPathMap(secondaryClipRelativePaths), forKey: .secondaryClipRelativePaths)
    try c.encode(Self.encodeUUIDPathMap(audioClipRelativePaths), forKey: .audioClipRelativePaths)
    try c.encodeIfPresent(referencedFontDisplayNames, forKey: .referencedFontDisplayNames)
    try c.encodeIfPresent(backgroundImageRelativePath, forKey: .backgroundImageRelativePath)
    try c.encodeIfPresent(cameraSidecarRelativePath, forKey: .cameraSidecarRelativePath)
    try c.encodeIfPresent(cursorImagesRelativePath, forKey: .cursorImagesRelativePath)
    let clampedPlayhead = playheadSeconds.isFinite
      ? min(max(0, playheadSeconds), Self.maxPlayheadSeconds)
      : 0
    try c.encode(clampedPlayhead, forKey: .playheadSeconds)
    try c.encode(editState, forKey: .editState)
  }

  private static func encodeUUIDPathMap(_ map: [UUID: String]) -> [String: String] {
    Dictionary(map.map { ($0.key.uuidString, $0.value) }, uniquingKeysWith: { first, _ in first })
  }

  private static func decodeUUIDPathMap(
    from container: KeyedDecodingContainer<CodingKeys>,
    forKey key: CodingKeys
  ) throws -> [UUID: String] {
    if let stringDict = try? container.decodeIfPresent([String: String].self, forKey: key) {
      guard stringDict.count <= 2_000 else {
        throw DecodingError.dataCorruptedError(
          forKey: key,
          in: container,
          debugDescription: "Manifest path map exceeds maximum item count"
        )
      }
      var resolved: [UUID: String] = [:]
      resolved.reserveCapacity(stringDict.count)
      for (rawUUID, path) in stringDict {
        guard let id = UUID(uuidString: rawUUID) else {
          throw DecodingError.dataCorruptedError(
            forKey: key,
            in: container,
            debugDescription: "Invalid UUID key in manifest map: \(rawUUID)"
          )
        }
        resolved[id] = path
      }
      return resolved
    }
    return try container.decodeIfPresent([UUID: String].self, forKey: key) ?? [:]
  }
}
