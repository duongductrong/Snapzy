//
//  SnapzyConfigurationFileWriter.swift
//  Snapzy
//
//  Atomic TOML configuration writes that preserve file symlinks.
//

import Darwin
import Foundation

nonisolated enum SnapzyConfigurationFileWriter {
  private static let maxSymlinkHops = 32

  /// Writes `content` atomically to `url`.
  ///
  /// If `url` is a symbolic link, resolves the link chain and writes atomically
  /// to the final target path so the symlink entry itself is preserved.
  static func write(_ content: String, to url: URL) throws {
    let fileManager = FileManager.default
    let (targetURL, wasSymlink) = try resolveTarget(for: url, fileManager: fileManager)
    let parentDirectory = targetURL.deletingLastPathComponent()

    if wasSymlink {
      // Do not create missing directory trees outside the symlink's parent.
      var isDirectory: ObjCBool = false
      guard fileManager.fileExists(atPath: parentDirectory.path, isDirectory: &isDirectory),
            isDirectory.boolValue
      else {
        throw fileError(ENOENT, url: targetURL)
      }
    } else {
      try fileManager.createDirectory(at: parentDirectory, withIntermediateDirectories: true)
    }

    var targetIsDirectory: ObjCBool = false
    if fileManager.fileExists(atPath: targetURL.path, isDirectory: &targetIsDirectory),
       targetIsDirectory.boolValue
    {
      throw fileError(EISDIR, url: targetURL)
    }

    let existingPermissions = (try? fileManager.attributesOfItem(atPath: targetURL.path)[.posixPermissions]) as? NSNumber
    try content.write(to: targetURL, atomically: true, encoding: .utf8)
    if let existingPermissions {
      try? fileManager.setAttributes([.posixPermissions: existingPermissions], ofItemAtPath: targetURL.path)
    }
  }

  private static func resolveTarget(
    for url: URL,
    fileManager: FileManager
  ) throws -> (url: URL, wasSymlink: Bool) {
    var currentURL = url
    var wasSymlink = false

    for hop in 0...maxSymlinkHops {
      var st = stat()
      let statResult: Int32 = currentURL.withUnsafeFileSystemRepresentation { ptr in
        guard let ptr else {
          errno = EINVAL
          return -1
        }
        return lstat(ptr, &st)
      }

      if statResult != 0 {
        let code = errno
        if code == ENOENT {
          return (currentURL, wasSymlink)
        }
        throw fileError(code, url: currentURL)
      }

      guard (st.st_mode & S_IFMT) == S_IFLNK else {
        return (currentURL, wasSymlink)
      }

      if hop == maxSymlinkHops {
        throw fileError(ELOOP, url: url)
      }

      wasSymlink = true
      let destination = try fileManager.destinationOfSymbolicLink(atPath: currentURL.path)
      if destination.hasSuffix("/") {
        throw fileError(ENOTDIR, url: currentURL)
      }
      currentURL = resolveDestination(destination, relativeTo: currentURL)
    }

    preconditionFailure("Unreachable: loop always returns or throws at maxSymlinkHops")
  }

  private static func resolveDestination(_ destination: String, relativeTo linkURL: URL) -> URL {
    let rawPath: String
    if destination.hasPrefix("/") {
      rawPath = destination
    } else {
      rawPath = (linkURL.deletingLastPathComponent().path as NSString).appendingPathComponent(destination)
    }

    let rawNS = rawPath as NSString
    let lastComponent = rawNS.lastPathComponent
    if lastComponent == "." || lastComponent == ".." {
      if let resolved = realPath(for: rawPath) {
        return URL(fileURLWithPath: resolved)
      }
      return URL(fileURLWithPath: rawPath)
    }

    // Resolve symlinks in the parent directory via the kernel so `..` follows POSIX
    // semantics instead of lexically cancelling intermediate symlink components.
    let parentPath = rawNS.deletingLastPathComponent
    if let resolvedParent = realPath(for: parentPath) {
      return URL(fileURLWithPath: resolvedParent, isDirectory: true)
        .appendingPathComponent(lastComponent)
    }

    return URL(fileURLWithPath: rawPath)
  }

  private static func realPath(for path: String) -> String? {
    let url = URL(fileURLWithPath: path)
    return url.withUnsafeFileSystemRepresentation { ptr in
      guard let ptr, let resolved = realpath(ptr, nil) else { return nil }
      defer { free(resolved) }
      return String(cString: resolved)
    }
  }

  private static func fileError(_ code: Int32, url: URL) -> NSError {
    NSError(
      domain: NSPOSIXErrorDomain,
      code: Int(code),
      userInfo: [
        NSFilePathErrorKey: url.path,
        NSLocalizedDescriptionKey: "\(String(cString: strerror(code))): \(url.path)",
      ]
    )
  }
}
