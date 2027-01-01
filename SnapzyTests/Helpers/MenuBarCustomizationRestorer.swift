//
//  MenuBarCustomizationRestorer.swift
//  SnapzyTests
//
//  Restores the shared menu bar customization after a test that imports configuration.
//

@testable import Snapzy
import XCTest

extension XCTestCase {
  /// `MenuBarCustomizationStore.shared` saves to the standard defaults even when a test
  /// imports into isolated ones. Call this before importing a `[menu_bar]` section.
  @MainActor
  func restoreMenuBarCustomizationAfterTest() {
    let store = MenuBarCustomizationStore.shared
    let (order, hidden, style, icons) = (store.itemOrder, store.hiddenItems, store.iconStyle, store.showItemIcons)
    addTeardownBlock { @MainActor in
      store.applyConfiguration(order: order, hiddenItems: hidden, iconStyle: style, showItemIcons: icons)
    }
  }
}
