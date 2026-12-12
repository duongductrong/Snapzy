//
//  SnapzyProjectPackage.swift
//  Snapzy
//
//  Self-contained, atomic `.snapzy` macOS document package engine for Video Editor
//  projects. Bundles unrendered primary media, secondary timeline video clips,
//  imported/detached multi-track audio clips, recording metadata + Studio sidecars,
//  and custom background wallpapers inside a single portable `<Name>.snapzy`
//  package directory while storing font references only (never redistributing or
//  auto-installing user-imported commercial font binaries).
//

import AppKit
import CoreMedia
import CryptoKit
import Foundation
import UniformTypeIdentifiers

// MARK: - Package Engine

nonisolated enum SnapzyProjectPackage {
  static let fileExtension = "snapzy"
  static let utTypeIdentifier = "com.trongduong.snapzy.project"
  static let manifestFileName = "manifest.json"
  static let mediaDirectoryName = "Media"
  static let recordingMetadataFileName = "recording-metadata.json"
  static let maxManifestBytes = 8_388_608 // 8 MB
  /// Matches `RecordingMetadataStore.maxMetadataFileBytes` so multi-hour 120 Hz recordings package cleanly.
  static let maxMetadataBytes = 268_435_456 // 256 MB

  @MainActor
  static var registeredFontDisplayNamesStorage: [String: String] = [:]

  @MainActor
  static func registerReferencedFontNames(_ map: [String: String]) {
    for (rawKey, rawName) in map {
      let key = rawKey.trimmingCharacters(in: .whitespacesAndNewlines)
      let name = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
      guard !key.isEmpty, !name.isEmpty else { continue }
      registeredFontDisplayNamesStorage[key] = String(name.prefix(128))
    }
  }

  @MainActor
  static func referencedFontDisplayName(for fontId: String) -> String? {
    registeredFontDisplayNamesStorage[fontId.trimmingCharacters(in: .whitespacesAndNewlines)]
  }

  struct LoadedProject: Equatable, Sendable {
    let packageURL: URL
    let manifest: SnapzyProjectManifest
    let sessionData: VideoEditorSessionData
    let playheadSeconds: Double
  }

  struct SaveInputSnapshot: Sendable {
    let sessionData: VideoEditorSessionData
    let playheadSeconds: Double
    let existingPackageURL: URL?
    let studioCameraSidecarURL: URL?
    let studioCursorImagesSidecarURL: URL?
    let referencedFontNames: [String: String]
    let destinationURL: URL
  }

  static var projectUTType: UTType {
    UTType(utTypeIdentifier)
      ?? UTType(filenameExtension: fileExtension, conformingTo: .package)
      ?? .package
  }

  static func isProjectURL(_ url: URL) -> Bool {
    let resolved = (url as NSURL).filePathURL ?? url
    return resolved.pathExtension.lowercased() == fileExtension
  }

  /// Returns `true` if `url` is an existing `.snapzy` package (directory containing `manifest.json`)
  /// or any file/folder nested inside one.
  static func isInsideProjectPackage(_ url: URL) -> Bool {
    enclosingProjectPackageURL(for: url) != nil
  }

  /// Resolves the enclosing `.snapzy` project package URL if `url` is an existing `.snapzy` package
  /// (directory containing `manifest.json`) or points to media nested inside one
  /// (e.g. `MyProject.snapzy/Media/primary.mov`). Regular directories whose names merely end in
  /// `.snapzy` without a `manifest.json` are never treated as project packages.
  static func enclosingProjectPackageURL(for url: URL) -> URL? {
    let fm = FileManager.default
    let resolved = ((url as NSURL).filePathURL ?? url).standardizedFileURL
    var current = resolved
    while !current.path.isEmpty {
      if current.pathExtension.lowercased() == fileExtension {
        var isDirectory: ObjCBool = false
        let manifestURL = current.appendingPathComponent(manifestFileName, isDirectory: false)
        if fm.fileExists(atPath: current.path, isDirectory: &isDirectory),
           isDirectory.boolValue,
           fm.fileExists(atPath: manifestURL.path) {
          return current.standardizedFileURL
        }
      }
      if current.path == "/" {
        break
      }
      let parent = current.deletingLastPathComponent()
      if parent.path == current.path {
        break
      }
      current = parent
    }
    return nil
  }

  static func normalizedPackageURL(_ url: URL) -> URL {
    let resolved = ((url as NSURL).filePathURL ?? url).standardizedFileURL
    if isProjectURL(resolved) {
      return resolved
    }
    return resolved.appendingPathExtension(fileExtension).standardizedFileURL
  }

  static func suggestedProjectFilename(for baseURL: URL) -> String {
    let rawBase = baseURL.deletingPathExtension().lastPathComponent
      .trimmingCharacters(in: .whitespacesAndNewlines)
    let cleanBase = rawBase.isEmpty ? "Untitled" : rawBase
    return "\(cleanBase).\(fileExtension)"
  }

  // MARK: - Path Security & Sanitization

  static func resolveRelativePath(_ relativePath: String, inside packageURL: URL) throws -> URL {
    let trimmed = relativePath.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty,
          !trimmed.hasPrefix("/"),
          !trimmed.hasPrefix("~")
    else {
      throw SnapzyProjectPackageError.invalidPackageLayout("Disallowed relative path: \(relativePath)")
    }

    let components = trimmed.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
    guard !components.isEmpty,
          !components.contains(where: { $0.isEmpty || $0 == "." || $0 == ".." })
    else {
      throw SnapzyProjectPackageError.invalidPackageLayout("Invalid relative path components: \(relativePath)")
    }

    let rootResolved = packageURL.standardizedFileURL.resolvingSymlinksInPath()
    let candidate = components.reduce(packageURL.standardizedFileURL) { partial, component in
      partial.appendingPathComponent(component)
    }.resolvingSymlinksInPath()

    let rootPrefix = rootResolved.path.hasSuffix("/") ? rootResolved.path : rootResolved.path + "/"
    guard candidate.path.hasPrefix(rootPrefix) else {
      throw SnapzyProjectPackageError.invalidPackageLayout("Path escapes .snapzy boundary: \(relativePath)")
    }
    return candidate
  }

  static func isSafeSinglePathComponent(_ name: String) -> Bool {
    !name.isEmpty && name != "." && name != ".." && !name.contains("/") && !name.contains("\\")
  }

  static func canonicalPath(for url: URL) -> String {
    url.standardizedFileURL.resolvingSymlinksInPath().path
  }

  static func shortHash(for string: String) -> String {
    let digest = SHA256.hash(data: Data(string.utf8))
    return digest.prefix(4).map { String(format: "%02x", $0) }.joined()
  }

  static func sanitizedExtension(for url: URL, fallback: String) -> String {
    let ext = url.pathExtension.lowercased()
      .replacingOccurrences(of: "[^a-z0-9]+", with: "", options: .regularExpression)
    return ext.isEmpty ? fallback : ext
  }

  static func sanitizedFileStem(for url: URL, fallback: String) -> String {
    let raw = url.deletingPathExtension().lastPathComponent
      .lowercased()
      .replacingOccurrences(of: "[^a-z0-9_-]+", with: "-", options: .regularExpression)
      .trimmingCharacters(in: CharacterSet(charactersIn: "-_"))
    if raw.isEmpty {
      return fallback
    }
    return String(raw.prefix(32))
  }
}
