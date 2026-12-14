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

@MainActor
final class AllInOneSessionState: ObservableObject {
  /// Explicit nonisolated deinit avoids back-deployed main-actor executor abort on macOS 13–15 (#668).
  nonisolated deinit {}

  @Published var target: AllInOneSelectionTarget
  @Published var lockedAspectRatio: CGFloat? = nil
  @Published var editingDimensionField: AllInOneDimensionField? = nil
  @Published var activePopover: AllInOneActivePopover? = nil
  @Published var hasLastAreaToRecall: Bool = false
  @Published var displayScaleFactor: CGFloat = 2.0
  @Published var spansMultipleDisplays: Bool = false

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
    let multiplier: CGFloat = unit == .pixels ? displayScaleFactor : 1.0
    return (
      width: max(1, Int((rect.width * multiplier).rounded())),
      height: max(1, Int((rect.height * multiplier).rounded()))
    )
  }

  func formattedDimensions(unit: AllInOneDimensionUnit) -> String {
    let dims = displayDimensions(unit: unit)
    return "\(dims.width) × \(dims.height) \(unit.suffix)"
  }

  func updateTarget(_ newTarget: AllInOneSelectionTarget) {
    guard target != newTarget else { return }
    target = newTarget
    refreshDisplayMetrics()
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
    if displayScaleFactor != nextScaleFactor {
      displayScaleFactor = nextScaleFactor
    }
  }
}
