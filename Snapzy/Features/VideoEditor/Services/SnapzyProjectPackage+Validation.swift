//
//  SnapzyProjectPackage+Validation.swift
//  Snapzy
//
//  Bounded reads and strict unique-ID validation for untrusted `.snapzy` JSON.
//

import AppKit
import CoreMedia
import CryptoKit
import Foundation
import UniformTypeIdentifiers

nonisolated extension SnapzyProjectPackage {
  // MARK: - Bounded File Reading & Strict Unique-ID Validation

  static func readBoundedFileData(from url: URL, maxBytes: Int) throws -> Data {
    let values: URLResourceValues
    do {
      values = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
    } catch {
      throw SnapzyProjectPackageError.manifestCorrupted(error.localizedDescription)
    }
    guard values.isRegularFile == true else {
      throw SnapzyProjectPackageError.manifestCorrupted("Expected regular file at \(url.lastPathComponent)")
    }
    if let size = values.fileSize {
      guard size >= 0 else {
        throw SnapzyProjectPackageError.manifestCorrupted("Negative file size for \(url.lastPathComponent)")
      }
      if size > maxBytes {
        throw SnapzyProjectPackageError.manifestTooLarge(maxBytes)
      }
    }
    let data: Data
    do {
      data = try Data(contentsOf: url, options: [.mappedIfSafe])
    } catch {
      throw SnapzyProjectPackageError.manifestCorrupted(error.localizedDescription)
    }
    if data.count > maxBytes {
      throw SnapzyProjectPackageError.manifestTooLarge(maxBytes)
    }
    return data
  }

  /// Strictly rejects duplicate item IDs across every persisted collection in an untrusted `.snapzy` manifest.
  static func validateUniqueIDsInManifestJSON(_ data: Data) throws {
    guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
          let editState = root["editState"] as? [String: Any]
    else {
      return
    }
    try assertUniqueStringIDs(in: editState["clips"] as? [[String: Any]], label: "clips")
    try assertUniqueStringIDs(in: editState["zoomSegments"] as? [[String: Any]], label: "zoomSegments")
    try assertUniqueStringIDs(in: editState["speedSegments"] as? [[String: Any]], label: "speedSegments")
    try assertUniqueStringIDs(in: editState["audioClips"] as? [[String: Any]], label: "audioClips")
    try assertUniqueStringIDs(in: editState["textOverlays"] as? [[String: Any]], label: "textOverlays")
    if let captions = editState["captions"] as? [String: Any] {
      try assertUniqueStringIDs(in: captions["segments"] as? [[String: Any]], label: "captions.segments")
    }
    if let cameraSettings = editState["cameraSettings"] as? [String: Any] {
      try assertUniqueStringIDs(
        in: cameraSettings["hiddenRanges"] as? [[String: Any]],
        label: "cameraSettings.hiddenRanges"
      )
    }
  }

  static func validateUniqueIDsInRecordingMetadataJSON(_ data: Data) throws {
    guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
          let tracks = root["audioSourceTracks"] as? [[String: Any]]
    else {
      return
    }
    var seenTrackIDs = Set<Int>()
    var seenRoles = Set<String>()
    for item in tracks {
      if let tid = item["trackID"] as? Int, !seenTrackIDs.insert(tid).inserted {
        throw SnapzyProjectPackageError.manifestCorrupted(
          "Duplicate trackID '\(tid)' in recordingMetadata.audioSourceTracks"
        )
      }
      if let role = item["role"] as? String, !seenRoles.insert(role.lowercased()).inserted {
        throw SnapzyProjectPackageError.manifestCorrupted(
          "Duplicate role '\(role)' in recordingMetadata.audioSourceTracks"
        )
      }
      if let rawID = item["id"] as? String, !seenRoles.insert("id:\(rawID.lowercased())").inserted {
        throw SnapzyProjectPackageError.manifestCorrupted(
          "Duplicate ID '\(rawID)' in recordingMetadata.audioSourceTracks"
        )
      }
    }
  }

  static func assertUniqueStringIDs(in items: [[String: Any]]?, label: String) throws {
    guard let items else { return }
    var seen = Set<String>()
    seen.reserveCapacity(items.count)
    for item in items {
      guard let rawID = item["id"] as? String else { continue }
      let normalized = rawID.lowercased()
      if !seen.insert(normalized).inserted {
        throw SnapzyProjectPackageError.manifestCorrupted("Duplicate ID '\(rawID)' in \(label)")
      }
    }
  }
}
