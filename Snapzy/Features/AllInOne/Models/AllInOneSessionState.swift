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

  init(target: AllInOneSelectionTarget) {
    self.target = target
    self.liveDimensions = AllInOneLiveDimensions(size: target.rect.size)
    refreshDisplayMetrics()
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

  func updateTarget(_ newTarget: AllInOneSelectionTarget) {
    guard target != newTarget else { return }
    // Scope and window identity drive every pod (scope tile, action availability, title).
    if newTarget.scope != target.scope || newTarget.windowTarget != target.windowTarget {
      objectWillChange.send()
    }
    target = newTarget
    if liveDimensions.size != newTarget.rect.size {
      liveDimensions.size = newTarget.rect.size
    }
    refreshDisplayMetrics()
    targetDidChange.send(newTarget)
  }

  func refreshDisplayMetrics() {
    let r = target.rect
    let intersecting = NSScreen.screens.filter { !$0.frame.intersection(r).isNull && !$0.frame.intersection(r).isEmpty }
    let nextSpansMultipleDisplays = intersecting.count > 1
    if spansMultipleDisplays != nextSpansMultipleDisplays {
      spansMultipleDisplays = nextSpansMultipleDisplays
    }

    let primaryScreen = intersecting.max { a, b in
      let areaA = a.frame.intersection(r).width * a.frame.intersection(r).height
      let areaB = b.frame.intersection(r).width * b.frame.intersection(r).height
      return areaA < areaB
    } ?? NSScreen.main

    let nextScaleFactor = primaryScreen?.backingScaleFactor ?? 2.0
    if liveDimensions.displayScaleFactor != nextScaleFactor {
      liveDimensions.displayScaleFactor = nextScaleFactor
    }
  }
}
