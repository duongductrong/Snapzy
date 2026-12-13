//
//  SnapzyProjectPackage+Sidecars.swift
//  Snapzy
//
//  Package icon plus Studio camera / cursor sidecar copy and restore.
//

import AppKit
import CoreMedia
import CryptoKit
import Foundation
import UniformTypeIdentifiers

nonisolated extension SnapzyProjectPackage {
  static func applyPackageIcon(to packageURL: URL) {
    var targetURL = packageURL
    var values = URLResourceValues()
    values.isPackage = true
    try? targetURL.setResourceValues(values)

    let uiWork: @Sendable () -> Void = {
      let iconImage: NSImage? = {
        if let icnsURL = Bundle.main.url(forResource: "SnapzyProjectIcon", withExtension: "icns"),
           let image = NSImage(contentsOf: icnsURL) {
          return image
        }
        return NSImage(named: "SnapzyProjectIcon")
      }()
      if let iconImage {
        _ = NSWorkspace.shared.setIcon(iconImage, forFile: packageURL.path, options: [])
      }
      NSWorkspace.shared.noteFileSystemChanged(packageURL.path)
      NSWorkspace.shared.noteFileSystemChanged(packageURL.deletingLastPathComponent().path)
    }

    if Thread.isMainThread {
      uiWork()
    } else {
      DispatchQueue.main.async(execute: uiWork)
    }
  }

  /// Camera sidecars are regular movie files; refuse symlinks and anything past the cap, and
  /// only report success when the copy actually landed (so the manifest never lies).
  static let maxCameraSidecarBytes: Int64 = 4 * 1024 * 1024 * 1024

  static func copyBoundedSidecarFile(from sourceURL: URL, to destinationURL: URL) -> Bool {
    guard let values = try? sourceURL.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]),
          values.isRegularFile == true,
          values.isSymbolicLink != true,
          Int64(values.fileSize ?? 0) <= maxCameraSidecarBytes
    else { return false }
    do {
      try FileManager.default.copyItem(at: sourceURL, to: destinationURL)
      return true
    } catch {
      DiagnosticLogger.shared.logError(.editor, error, "Failed to copy camera sidecar into .snapzy")
      return false
    }
  }

  static func restoreStudioSidecarsIfNeeded(
    manifest: SnapzyProjectManifest,
    metadata: RecordingMetadata,
    packageURL: URL
  ) {
    let fm = FileManager.default
    guard let appSupportURL = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else {
      return
    }
    if let camRel = manifest.cameraSidecarRelativePath,
       let camName = metadata.cameraSource?.fileName,
       isSafeSinglePathComponent(camName),
       let pkgCamURL = try? resolveRelativePath(camRel, inside: packageURL),
       let camVals = try? pkgCamURL.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
       camVals.isRegularFile == true,
       camVals.isSymbolicLink != true {
      let camDir = appSupportURL
        .appendingPathComponent("Snapzy/Captures/RecordingMetadata/CameraSources", isDirectory: true)
      let targetCamURL = camDir.appendingPathComponent(camName, isDirectory: false)
      if !fm.fileExists(atPath: targetCamURL.path) {
        try? fm.createDirectory(at: camDir, withIntermediateDirectories: true)
        try? fm.copyItem(at: pkgCamURL, to: targetCamURL)
      }
    }

    if let cursorRel = manifest.cursorImagesRelativePath,
       let folderName = metadata.cursorCapture?.imagesFolderName,
       isSafeSinglePathComponent(folderName),
       let pkgCursorURL = try? resolveRelativePath(cursorRel, inside: packageURL),
       let dirVals = try? pkgCursorURL.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
       dirVals.isDirectory == true,
       dirVals.isSymbolicLink != true {
      let cursorRootDir = appSupportURL
        .appendingPathComponent("Snapzy/Captures/RecordingMetadata/CursorImages", isDirectory: true)
      let targetCursorURL = cursorRootDir.appendingPathComponent(folderName, isDirectory: true)
      if !fm.fileExists(atPath: targetCursorURL.path),
         let entries = try? fm.contentsOfDirectory(
           at: pkgCursorURL,
           includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey],
           options: [.skipsHiddenFiles]
         ),
         entries.count <= 256 {
        var totalBytes = 0
        var safeFiles: [URL] = []
        for entry in entries {
          guard let v = try? entry.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]),
                v.isRegularFile == true,
                v.isSymbolicLink != true,
                let sz = v.fileSize,
                sz >= 0
          else {
            safeFiles.removeAll()
            break
          }
          totalBytes += sz
          if totalBytes > 33_554_432 {
            safeFiles.removeAll()
            break
          }
          safeFiles.append(entry)
        }
        if !safeFiles.isEmpty {
          try? fm.createDirectory(at: targetCursorURL, withIntermediateDirectories: true)
          for file in safeFiles {
            let dst = targetCursorURL.appendingPathComponent(file.lastPathComponent, isDirectory: false)
            try? fm.copyItem(at: file, to: dst)
          }
        }
      }
    }
  }
}
