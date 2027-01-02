//
//  RecentScreenshotSelections.swift
//  Snapzy
//
//  In-memory history for browsing previous screenshot targets.
//

import AppKit

struct RecentScreenshotSelections {
  enum Direction: Equatable {
    case older, newer

    init?(event: NSEvent) {
      guard event.type == .keyDown,
            event.modifierFlags.intersection([.command, .option, .control, .function]).isEmpty else {
        return nil
      }
      switch event.characters {
      case ",", "<": self = .older
      case ".", ">": self = .newer
      default: return nil
      }
    }
  }

  private struct WindowKey: Equatable {
    let windowID: CGWindowID
    let pid: Int32
  }

  private var regions: [CGRect] = []
  private var windows: [WindowKey] = []

  // Keep only geometry and process-scoped IDs. Never retain titles, pixels or popovers.
  mutating func remember(_ target: AreaSelectionTarget) {
    switch target {
    case .rect(let rect) where !rect.isEmpty && !rect.isInfinite:
      regions = Self.prepending(rect, to: regions)
    case .window(let window) where window.kind == .normal:
      guard let pid = window.ownerPID else { return }
      windows = Self.prepending(WindowKey(windowID: window.windowID, pid: pid), to: windows)
    default:
      break
    }
  }

  private static func prepending<T: Equatable>(_ item: T, to list: [T]) -> [T] {
    [item] + list.filter { $0 != item }.prefix(4)
  }

  func targets(
    for mode: AreaSelectionInteractionMode,
    lastArea: CGRect?,
    screens: [CGRect],
    snapshot: WindowSelectionSnapshot?
  ) -> [AreaSelectionTarget] {
    switch mode {
    case .manualRegion:
      // Include the existing Repeat Last Area value after relaunch or an All-in-One selection.
      let areas = lastArea.map { Self.prepending($0, to: regions) } ?? regions
      return areas.filter { rect in
        // A selection spanning displays must not silently shrink after a disconnect.
        let visible = screens.reduce(CGRect.null) { $0.union($1.intersection(rect)) }
        return !rect.isEmpty && visible == rect
      }.map(AreaSelectionTarget.rect)
    case .applicationWindow:
      guard let snapshot else { return [] }
      return windows.compactMap { key in
        guard let target = snapshot.orderedCandidates.first(where: {
          $0.target.windowID == key.windowID && $0.target.ownerPID == key.pid && $0.target.kind == .normal
        })?.target, screens.contains(where: { $0.intersects(target.frame) }) else { return nil }
        return .window(target)
      }
    case .fullDisplay:
      return []
    }
  }

  static func index(
    moving direction: Direction, from preview: AreaSelectionTarget?, in choices: [AreaSelectionTarget]
  ) -> Int? {
    guard !choices.isEmpty else { return nil }
    guard let preview, let index = choices.firstIndex(of: preview) else {
      return direction == .older ? 0 : choices.count - 1
    }
    return (index + choices.count + (direction == .older ? 1 : -1)) % choices.count
  }
}
