//
//  CaptureWindowLevel.swift
//  Snapzy
//
//  Places capture chrome above every other app window, including always-on-top
//  windows that sit above the screen-saver level.
//

import AppKit
import CoreGraphics

struct CaptureWindowLevelSample: Equatable {
  var ownerPID: pid_t
  var layer: Int
}

enum CaptureWindowLevel {
  /// Full-screen selection overlays.
  static let overlayOffset = 0
  /// Recording annotations, camera preview, click highlights, scrolling preview.
  static let elevatedOverlayOffset = 1
  /// Toolbars, HUDs, and countdowns that must stay above the overlay.
  static let controlOffset = 2
  /// Cursor bubbles and modal panels opened from capture chrome.
  static let modalOffset = 3

  static func current(offset: Int = overlayOffset) -> NSWindow.Level {
    level(
      samples: onScreenSamples(),
      ownPID: pid_t(ProcessInfo.processInfo.processIdentifier),
      offset: offset
    )
  }

  static func level(
    samples: [CaptureWindowLevelSample],
    ownPID: pid_t,
    offset: Int = overlayOffset,
    minimum: Int = NSWindow.Level.screenSaver.rawValue,
    maximumExclusive: Int = Int(CGWindowLevelForKey(.cursorWindow))
  ) -> NSWindow.Level {
    var highestOther = minimum - 1
    for sample in samples where sample.ownerPID != ownPID {
      guard sample.layer >= 0, sample.layer < maximumExclusive else { continue }
      highestOther = max(highestOther, sample.layer)
    }

    let ceiling = max(minimum, maximumExclusive - 1)
    let raised = max(minimum, highestOther + 1)
    let raw = min(ceiling, raised + max(0, offset))
    return NSWindow.Level(rawValue: raw)
  }

  static func onScreenSamples() -> [CaptureWindowLevelSample] {
    let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
    guard let info = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] else {
      return []
    }

    return info.compactMap { window in
      let pidValue = window[kCGWindowOwnerPID as String]
      let pid: pid_t?
      if let value = pidValue as? pid_t {
        pid = value
      } else if let value = pidValue as? Int {
        pid = pid_t(value)
      } else {
        pid = nil
      }
      guard let pid, let layer = window[kCGWindowLayer as String] as? Int else { return nil }
      return CaptureWindowLevelSample(ownerPID: pid, layer: layer)
    }
  }
}

extension NSWindow {
  func applyCaptureWindowLevel(offset: Int) {
    level = CaptureWindowLevel.current(offset: offset)
  }
}
