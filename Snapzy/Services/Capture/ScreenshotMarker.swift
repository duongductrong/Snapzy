//
//  ScreenshotMarker.swift
//  Snapzy
//

import Darwin
import Foundation

/// Finder uses this marker for Desktop Stacks. Some volumes don't support extended attributes.
nonisolated enum ScreenshotMarker {
  private static let attribute = "com.apple.metadata:kMDItemIsScreenCapture"

  static func mark(at url: URL) {
    guard let data = try? PropertyListSerialization.data(fromPropertyList: true, format: .binary, options: 0) else {
      return
    }
    set(data, at: url)
  }

  /// An atomic write replaces the file, so read its marker before replacing it.
  @MainActor
  static func writeImage(_ data: Data, to destination: URL, preservingMarkerFrom source: URL?) throws {
    let marker = source.flatMap { url in
      if url == destination { return read(at: url) }
      return SandboxFileAccessManager.shared.withScopedAccess(to: url) { read(at: url) }
    }
    try data.write(to: destination, options: .atomic)
    if let marker { set(marker, at: destination) }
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

  private static func set(_ data: Data, at url: URL) {
    _ = data.withUnsafeBytes { bytes in
      Darwin.setxattr(url.path, attribute, bytes.baseAddress, bytes.count, 0, 0)
    }
  }
}
