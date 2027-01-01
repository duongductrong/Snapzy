//
//  MenuBarLayout.swift
//  Snapzy
//

import Foundation

/// Compact and Custom decide what to promote. Every remaining capture stays reachable.
/// The classic menu's hidden items and sort order are stored separately.
struct MenuBarLayout: Equatable {
  typealias Item = MenuBarItemKind

  enum Mode: String, CaseIterable {
    case compact, full, custom

    var title: String {
      switch self {
      case .compact: L10n.SettingsLayout.compact
      case .full: L10n.SettingsLayout.full
      case .custom: L10n.Common.custom
      }
    }

    var detail: String {
      switch self {
      case .compact: L10n.SettingsLayout.compactHint
      case .full: L10n.SettingsLayout.fullHint
      case .custom: L10n.SettingsLayout.customHint
      }
    }
  }

  static let countRange = 6 ... 9
  static let captures = Item.allCases.filter {
    $0.group == .capture && $0 != .screenMemory && $0 != .automations
  }

  private static let compactOrder: [Item] = [
    .allInOne, .captureArea, .captureAreaAnnotate, .captureFullscreen, .captureActiveWindow,
    .scrollingCapture, .captureOCR, .captureTranslate, .captureSmartElement,
  ]

  private static let favorites: [Item] = [
    .captureArea, .captureActiveWindow, .captureFullscreen, .scrollingCapture,
    .allInOne, .captureOCR, .captureAreaAnnotate, .captureTranslate,
  ]

  var mode: Mode = .compact
  private(set) var compactCount = 8
  private(set) var order: [Item]
  private(set) var pinned: Set<Item>

  var primary: [Item] {
    switch mode {
    case .compact: Array(Self.compactOrder.prefix(compactCount))
    case .full: Self.captures
    case .custom: order.filter { pinned.contains($0) }
    }
  }

  var overflow: [Item] {
    let visible = Set(primary)
    let commands = mode == .custom ? order : Self.captures
    return commands.filter { !visible.contains($0) }
  }

  init(defaults: UserDefaults? = nil) {
    let stored = defaults?.stringArray(forKey: PreferencesKeys.menuCaptureOrder)?
      .compactMap { Item(rawValue: $0) }
    var seen = Set<Item>()
    order = ((stored ?? Self.favorites) + Self.captures).filter {
      Self.captures.contains($0) && seen.insert($0).inserted
    }
    let items = defaults?.stringArray(forKey: PreferencesKeys.menuPinnedCaptures)?
      .compactMap { Item(rawValue: $0) }
    pinned = Set(items ?? Self.favorites).intersection(Self.captures)
    if let raw = defaults?.string(forKey: PreferencesKeys.menuLayoutMode) {
      mode = Mode(rawValue: raw) ?? .compact
    }
    if let count = defaults?.object(forKey: PreferencesKeys.menuCompactCount) as? Int {
      setCount(count)
    }
  }

  mutating func setCount(_ count: Int) {
    compactCount = min(Self.countRange.upperBound, max(Self.countRange.lowerBound, count))
  }

  mutating func setPinned(_ item: Item, _ enabled: Bool) {
    guard Self.captures.contains(item) else { return }
    if enabled { pinned.insert(item) } else { pinned.remove(item) }
  }

  mutating func move(_ item: Item, up: Bool) {
    guard let index = order.firstIndex(of: item) else { return }
    let other = index + (up ? -1 : 1)
    guard order.indices.contains(other) else { return }
    order.swapAt(index, other)
  }

  mutating func resetOrder() {
    let original = Self()
    order = original.order
    pinned = original.pinned
  }

  func save(to defaults: UserDefaults) {
    defaults.set(mode.rawValue, forKey: PreferencesKeys.menuLayoutMode)
    defaults.set(compactCount, forKey: PreferencesKeys.menuCompactCount)
    defaults.set(order.map(\.rawValue), forKey: PreferencesKeys.menuCaptureOrder)
    defaults.set(order.filter { pinned.contains($0) }.map(\.rawValue), forKey: PreferencesKeys.menuPinnedCaptures)
  }
}
