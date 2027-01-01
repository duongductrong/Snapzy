//
//  AreaSelectionDisplayFrameInterval.swift
//  Snapzy
//
//  Shortest frame interval across connected displays, used to coalesce overlay
//  updates (hover, drag render, magnifier) to one per frame the display can show.
//

import AppKit

enum AreaSelectionDisplayFrameInterval {
  private static var cached: TimeInterval?
  private static var observer: NSObjectProtocol?

  /// Cached because it is read on every pointer event; refreshed when the display
  /// configuration changes.
  static var current: TimeInterval {
    if let cached { return cached }
    if observer == nil {
      observer = NotificationCenter.default.addObserver(
        forName: NSApplication.didChangeScreenParametersNotification,
        object: nil,
        queue: .main
      ) { _ in
        MainActor.assumeIsolated { cached = nil }
      }
    }
    let fps = NSScreen.screens.map(\.maximumFramesPerSecond).max() ?? 60
    let interval = 1.0 / Double(max(fps, 1))
    cached = interval
    return interval
  }
}
