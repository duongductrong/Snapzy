//
//  ScreenshotMarker.swift
//  Snapzy
//

import Darwin
import Foundation

/// Finder uses this marker for Desktop Stacks. Some volumes don't support extended attributes.
///
/// Files are written beside their destination under a hidden name, given their
/// attributes there, then renamed into place: the file never appears unmarked, and a
/// rewrite keeps what the old file carried (Finder tags, quarantine, the marker).
nonisolated enum ScreenshotMarker {
  static let attribute = "com.apple.metadata:kMDItemIsScreenCapture"

  /// A binary property list `true`, as `screencapture` writes it.
  static let value = try? PropertyListSerialization.data(fromPropertyList: true, format: .binary, options: 0)

  static func mark(at url: URL) {
    guard let value else { return }
    set(value, at: url)
  }

  /// Rewrites `destination`, keeping the attributes of `replaced` (the file being
  /// replaced, `destination` by default) and the marker of `source`.
  @MainActor
  static func writeImage(
    _ data: Data,
    to destination: URL,
    preservingMarkerFrom source: URL?,
    replacing replaced: URL? = nil
  ) throws {
    let marker = source.flatMap { url in
      if url == destination { return read(at: url) }
      return SandboxFileAccessManager.shared.withScopedAccess(to: url) { read(at: url) }
    }
    let replaced = replaced ?? destination
    if replaced == destination {
      try write(data, to: destination, marker: marker, keepingAttributesOf: replaced)
    } else {
      try SandboxFileAccessManager.shared.withScopedAccess(to: replaced) {
        try write(data, to: destination, marker: marker, keepingAttributesOf: replaced)
      }
    }
  }

  /// Atomically writes `data` to `destination`, overwriting it. The new file carries
  /// every extended attribute of `replaced` (if any), then `marker` (if any).
  static func write(_ data: Data, to destination: URL, marker: Data?, keepingAttributesOf replaced: URL?) throws {
    let temporary = temporaryURL(for: destination)
    do {
      try data.write(to: temporary, options: .withoutOverwriting)
      if let replaced { copyAttributes(from: replaced, to: temporary) }
      if let marker { set(marker, at: temporary) }
      try moveIntoPlace(temporary, at: destination, overwriting: true)
    } catch {
      try? FileManager.default.removeItem(at: temporary)
      throw error
    }
  }

  /// A hidden sibling of `destination` on the same volume, so a rename can publish it.
  /// Folder scans skip hidden files, so it is never picked up half-written.
  static func temporaryURL(for destination: URL) -> URL {
    let name = ".snapzy-\(UUID().uuidString)"
    let ext = destination.pathExtension
    return destination.deletingLastPathComponent()
      .appendingPathComponent(ext.isEmpty ? name : "\(name).\(ext)")
  }

  /// Renames `temporary` to `destination` in one step; its attributes travel with it.
  /// Without `overwriting`, an existing destination fails with `EEXIST`.
  static func moveIntoPlace(_ temporary: URL, at destination: URL, overwriting: Bool) throws {
    let result = temporary.withUnsafeFileSystemRepresentation { from in
      destination.withUnsafeFileSystemRepresentation { to in
        Darwin.renamex_np(from, to, overwriting ? 0 : UInt32(RENAME_EXCL))
      }
    }
    if result != 0 {
      throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
    }
  }

  static func read(at url: URL) -> Data? {
    let size = Darwin.getxattr(url.path, attribute, nil, 0, 0, 0)
    guard size > 0 else { return nil }
    var data = Data(count: size)
    let bytesRead = data.withUnsafeMutableBytes { bytes in
      Darwin.getxattr(url.path, attribute, bytes.baseAddress, bytes.count, 0, 0)
    }
    return bytesRead == size ? data : nil
  }

  /// Best effort: an attribute this process may not write (protected, or a volume
  /// without extended attributes) is skipped, never failing the save.
  static func copyAttributes(from source: URL, to destination: URL) {
    let namesSize = Darwin.listxattr(source.path, nil, 0, 0)
    guard namesSize > 0 else { return }
    var names = [CChar](repeating: 0, count: namesSize)
    guard Darwin.listxattr(source.path, &names, namesSize, 0) == namesSize else { return }
    for rawName in names.split(separator: 0) {
      let name = String(decoding: rawName.map { UInt8(bitPattern: $0) }, as: UTF8.self)
      let size = Darwin.getxattr(source.path, name, nil, 0, 0, 0)
      guard size >= 0 else { continue }
      var value = [UInt8](repeating: 0, count: size)
      guard Darwin.getxattr(source.path, name, &value, size, 0, 0) == size else { continue }
      _ = Darwin.setxattr(destination.path, name, value, size, 0, 0)
    }
  }

  private static func set(_ data: Data, at url: URL) {
    _ = data.withUnsafeBytes { bytes in
      Darwin.setxattr(url.path, attribute, bytes.baseAddress, bytes.count, 0, 0)
    }
  }
}
