//
//  AllInOneSessionState.swift
//  Snapzy
//
//  Live observable state shared between AllInOneCaptureController and its HUD windows.
//

import AppKit
import Combine
import Foundation

enum AllInOneDimensionField: Equatable {
  case width
  case height
}

enum AllInOneActivePopover: Equatable {
  case scope
  case ratio
  case overflow
}

/// Live W × H of the framed target. Only the HUD's dimension readouts observe it, so a resize
/// drag re-renders those leaf texts instead of every pod in the glass container (#900).
@MainActor
final class AllInOneLiveDimensions: ObservableObject {
  /// Explicit nonisolated deinit avoids back-deployed main-actor executor abort on macOS 13–15 (#668).
  nonisolated deinit {}

  @Published fileprivate(set) var size: CGSize
  @Published fileprivate(set) var displayScaleFactor: CGFloat = 2.0

  init(size: CGSize) {
    self.size = size
  }

  func displayDimensions(unit: AllInOneDimensionUnit) -> (width: Int, height: Int) {
    let multiplier: CGFloat = unit == .pixels ? displayScaleFactor : 1.0
    return (
      width: max(1, Int((size.width * multiplier).rounded())),
      height: max(1, Int((size.height * multiplier).rounded()))
    )
  }
}

@MainActor
final class AllInOneSessionState: ObservableObject {
  /// Explicit nonisolated deinit avoids back-deployed main-actor executor abort on macOS 13–15 (#668).
  nonisolated deinit {}

  /// Live geometry. Not `@Published`: a drag updates it once per frame, and publishing would
  /// re-render the whole Liquid Glass HUD each time (#900). `updateTarget(_:)` publishes only
  /// what the HUD shows: scope and window identity here, size through `liveDimensions`.
  private(set) var target: AllInOneSelectionTarget
  /// Fires on every geometry change, origin-only moves included, for AppKit consumers.
  let targetDidChange = PassthroughSubject<AllInOneSelectionTarget, Never>()
  let liveDimensions: AllInOneLiveDimensions

  @Published var lockedAspectRatio: CGFloat? = nil
  @Published var editingDimensionField: AllInOneDimensionField? = nil
  @Published var activePopover: AllInOneActivePopover? = nil
  @Published var hasLastAreaToRecall: Bool = false
  @Published var spansMultipleDisplays: Bool = false

  var displayScaleFactor: CGFloat { liveDimensions.displayScaleFactor }

  var isEditingDimensions: Bool {
    editingDimensionField != nil
  }

  var hasOpenPopover: Bool {
    activePopover != nil
  }

  func togglePopover(_ popover: AllInOneActivePopover) {
    editingDimensionField = nil
    activePopover = (activePopover == popover) ? nil : popover
  }

  func dismissTransientUI() {
    editingDimensionField = nil
    activePopover = nil
  }

  private var cachedScreens: [(frame: CGRect, visibleFrame: CGRect, scaleFactor: CGFloat)] = []

  init(target: AllInOneSelectionTarget) {
    self.target = target
    self.liveDimensions = AllInOneLiveDimensions(size: target.rect.size)
    refreshCachedScreens()
    refreshDisplayMetrics()
  }

  func refreshCachedScreens() {
    cachedScreens = NSScreen.screens.map { ($0.frame, $0.visibleFrame, $0.backingScaleFactor) }
  }

  func resolvedScreenBounds(for rect: CGRect) -> (frame: CGRect, visibleFrame: CGRect)? {
    let screens = cachedScreens.isEmpty
      ? NSScreen.screens.map { ($0.frame, $0.visibleFrame, $0.backingScaleFactor) }
      : cachedScreens
    var bestArea: CGFloat = -1
    var best: (frame: CGRect, visibleFrame: CGRect)?
    for screen in screens {
      let hit = screen.frame.intersection(rect)
      guard !hit.isNull, !hit.isEmpty else { continue }
      let area = hit.width * hit.height
      if area > bestArea {
        bestArea = area
        best = (screen.frame, screen.visibleFrame)
      }
    }
    return best ?? screens.first.map { ($0.frame, $0.visibleFrame) }
  }

  var scope: AllInOneTargetScope { target.scope }
  var rect: CGRect { target.rect }

  var isEditableArea: Bool {
    scope == .area
  }

  var activeAspectPreset: AllInOneAspectRatioPreset {
    AllInOneAspectRatioPreset.matching(ratio: lockedAspectRatio)
  }

  func displayDimensions(unit: AllInOneDimensionUnit) -> (width: Int, height: Int) {
    liveDimensions.displayDimensions(unit: unit)
  }

  func formattedDimensions(unit: AllInOneDimensionUnit) -> String {
    let dims = displayDimensions(unit: unit)
    return "\(dims.width) × \(dims.height) \(unit.suffix)"
  }

  func updateTarget(_ newTarget: AllInOneSelectionTarget, publishLiveDimensions: Bool = true) {
    guard target != newTarget else {
      if publishLiveDimensions {
        syncLiveDimensionsIfNeeded()
      }
      return
    }
    // Scope and window identity drive every pod (scope tile, action availability, title).
    if newTarget.scope != target.scope || newTarget.windowTarget != target.windowTarget {
      objectWillChange.send()
    }
    target = newTarget
    if publishLiveDimensions, liveDimensions.size != newTarget.rect.size {
      liveDimensions.size = newTarget.rect.size
    }
    refreshDisplayMetrics(publishScaleFactor: publishLiveDimensions)
    targetDidChange.send(newTarget)
  }

  /// Flushes deferred `liveDimensions` updates once an active resize drag completes.
  func syncLiveDimensionsIfNeeded() {
    if liveDimensions.size != target.rect.size {
      liveDimensions.size = target.rect.size
    }
    refreshDisplayMetrics(publishScaleFactor: true)
  }

  func resolvedDisplayScaleFactor(for rect: CGRect) -> CGFloat {
    let screens = cachedScreens.isEmpty
      ? NSScreen.screens.map { ($0.frame, $0.visibleFrame, $0.backingScaleFactor) }
      : cachedScreens
    let primary = screens
      .compactMap { screen -> (area: CGFloat, scale: CGFloat)? in
        let hit = screen.frame.intersection(rect)
        guard !hit.isNull, !hit.isEmpty else { return nil }
        return (hit.width * hit.height, screen.scaleFactor)
      }
      .max { $0.area < $1.area }
    return primary?.scale ?? screens.first?.scaleFactor ?? 2.0
  }

  func refreshDisplayMetrics(publishScaleFactor: Bool = true) {
    let r = target.rect
    let screens = cachedScreens.isEmpty
      ? NSScreen.screens.map { ($0.frame, $0.visibleFrame, $0.backingScaleFactor) }
      : cachedScreens
    var intersectingCount = 0
    var bestArea: CGFloat = -1
    var bestScale: CGFloat?
    for screen in screens {
      let hit = screen.frame.intersection(r)
      guard !hit.isNull, !hit.isEmpty else { continue }
      intersectingCount += 1
      let area = hit.width * hit.height
      if area > bestArea {
        bestArea = area
        bestScale = screen.scaleFactor
      }
    }
    let nextSpansMultipleDisplays = intersectingCount > 1
    if spansMultipleDisplays != nextSpansMultipleDisplays {
      spansMultipleDisplays = nextSpansMultipleDisplays
    }

    let nextScaleFactor = bestScale ?? screens.first?.scaleFactor ?? 2.0
    if publishScaleFactor, liveDimensions.displayScaleFactor != nextScaleFactor {
      liveDimensions.displayScaleFactor = nextScaleFactor
    }
  }
}
