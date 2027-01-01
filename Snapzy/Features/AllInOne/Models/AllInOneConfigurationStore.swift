//
//  AllInOneConfigurationStore.swift
//  Snapzy
//
//  UserDefaults-backed configuration store for All-in-One Capture Mode.
//

import Combine
import Foundation

@MainActor
final class AllInOneConfigurationStore: ObservableObject {
  static let shared = AllInOneConfigurationStore()

  /// Explicit nonisolated deinit avoids back-deployed main-actor executor abort on macOS 13–15 (#668).
  nonisolated deinit {}

  @Published private(set) var configuration: AllInOneConfiguration

  private let defaults: UserDefaults

  init(defaults: UserDefaults = .standard) {
    self.defaults = defaults
    self.configuration = Self.load(from: defaults)
  }

  // MARK: - Queries

  var entries: [AllInOneActionEntry] { configuration.entries }
  var visibleEntries: [AllInOneActionEntry] { configuration.visibleEntries }
  var hiddenEntries: [AllInOneActionEntry] { configuration.hiddenEntries }

  func entry(for kind: AllInOneActionKind) -> AllInOneActionEntry {
    configuration.entries.first(where: { $0.kind == kind })
      ?? AllInOneActionEntry(kind: kind)
  }

  func isVisible(_ kind: AllInOneActionKind) -> Bool {
    entry(for: kind).isVisible
  }

  /// Guardrail: prevents hiding the last remaining visible action on the dock.
  func canHide(_ kind: AllInOneActionKind) -> Bool {
    guard isVisible(kind) else { return true }
    return configuration.visibleEntries.count > 1
  }

  // MARK: - Mutations

  func setVisible(_ kind: AllInOneActionKind, visible: Bool) {
    if !visible && !canHide(kind) { return }
    mutate { config in
      if let idx = config.entries.firstIndex(where: { $0.kind == kind }) {
        config.entries[idx].isVisible = visible
      }
    }
  }

  func setAccelerator(_ rawKey: String?, for kind: AllInOneActionKind) {
    let normalized = AllInOneActionEntry.normalizedAccelerator(rawKey)
    mutate { config in
      if let normalized {
        // Clear any existing duplicate on another action so accelerators stay unique
        for idx in config.entries.indices where config.entries[idx].kind != kind {
          if config.entries[idx].accelerator == normalized {
            config.entries[idx].accelerator = nil
          }
        }
      }
      if let idx = config.entries.firstIndex(where: { $0.kind == kind }) {
        config.entries[idx].accelerator = normalized
      }
    }
  }

  func moveAction(from source: IndexSet, to destination: Int) {
    guard !source.isEmpty else { return }
    mutate { config in
      var items = config.entries
      let moving = source.sorted().map { items[$0] }
      for index in source.sorted(by: >) {
        items.remove(at: index)
      }
      let removedBeforeDestination = source.filter { $0 < destination }.count
      let insertionIndex = max(0, min(destination - removedBeforeDestination, items.count))
      items.insert(contentsOf: moving, at: insertionIndex)
      config.entries = items
    }
  }

  func setDisplayStyle(_ style: AllInOneDisplayStyle) {
    mutate { $0.displayStyle = style }
  }

  func setEntryMode(_ mode: AllInOneEntryMode) {
    mutate { $0.entryMode = mode }
  }

  func setRecordBehavior(_ behavior: AllInOneRecordBehavior) {
    mutate { $0.recordBehavior = behavior }
  }

  func setDoubleClickAction(_ action: AllInOneDoubleClickAction) {
    mutate { $0.doubleClickAction = action }
  }

  func setPrimaryReturnAction(_ action: AllInOneActionKind?) {
    mutate { $0.primaryReturnAction = action }
  }

  func setShowsTargetScopeSwitcher(_ show: Bool) {
    mutate { $0.showsTargetScopeSwitcher = show }
  }

  func setShowsPrecisionPill(_ show: Bool) {
    mutate { $0.showsPrecisionPill = show }
  }

  func setShowsOverflowMenu(_ show: Bool) {
    mutate { $0.showsOverflowMenu = show }
  }

  func setRememberLastArea(_ remember: Bool) {
    mutate { $0.rememberLastArea = remember }
  }

  func setDimensionUnit(_ unit: AllInOneDimensionUnit) {
    mutate { $0.dimensionUnit = unit }
  }

  func resetToDefaults() {
    configuration = .default
    save()
  }

  func applyConfiguration(_ newConfig: AllInOneConfiguration) {
    configuration = newConfig.normalized()
    save()
  }

  // MARK: - Persistence

  private func mutate(_ transform: (inout AllInOneConfiguration) -> Void) {
    var updated = configuration
    transform(&updated)
    updated = updated.normalized()
    guard updated != configuration else { return }
    configuration = updated
    save()
  }

  private func save() {
    guard let data = try? JSONEncoder().encode(configuration) else { return }
    defaults.set(data, forKey: PreferencesKeys.allInOneConfiguration)
  }

  private static func load(from defaults: UserDefaults) -> AllInOneConfiguration {
    guard let data = defaults.data(forKey: PreferencesKeys.allInOneConfiguration),
          let decoded = try? JSONDecoder().decode(AllInOneConfiguration.self, from: data)
    else {
      return .default
    }
    return decoded.normalized()
  }
}
