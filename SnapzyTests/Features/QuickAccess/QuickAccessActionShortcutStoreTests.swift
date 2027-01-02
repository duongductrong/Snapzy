//
//  QuickAccessActionShortcutStoreTests.swift
//  SnapzyTests
//
//  Unit tests for Quick Access card action shortcut persistence and gating.
//

import Carbon.HIToolbox
import XCTest
@testable import Snapzy

@MainActor
final class QuickAccessActionShortcutStoreTests: XCTestCase {
  // Keep MainActor ObservableObjects alive for the test process; XCTest scope
  // cleanup can crash while deinitializing app-level observable stores.
  private static var retainedStores: [QuickAccessActionShortcutStore] = []

  private func makeStore(suiteName: String = UUID().uuidString) -> QuickAccessActionShortcutStore {
    let defaults = UserDefaults(suiteName: suiteName)!
    defaults.removePersistentDomain(forName: suiteName)
    let store = QuickAccessActionShortcutStore(defaults: defaults)
    Self.retainedStores.append(store)
    return store
  }

  func testDefaults_bindEveryActionWithARequiredModifier() {
    let store = makeStore()

    for action in QuickAccessActionKind.allCases {
      let shortcut = try? XCTUnwrap(store.shortcut(for: action))
      XCTAssertNotNil(shortcut, "\(action.rawValue) should ship with a default binding")
      guard let shortcut else { continue }
      XCTAssertTrue(
        QuickAccessActionShortcutStore.hasRequiredModifier(shortcut),
        "\(action.rawValue) default must carry ⌘/⌥/⌃ — it consumes the key while hovering"
      )
      XCTAssertFalse(QuickAccessActionShortcutStore.containsFunctionModifier(shortcut))
    }

    XCTAssertEqual(
      store.shortcut(for: .copy),
      ShortcutConfig(keyCode: UInt32(kVK_ANSI_C), modifiers: UInt32(cmdKey))
    )
    XCTAssertEqual(store.activeBindings.count, QuickAccessActionKind.allCases.count)
  }

  func testCopyPathDoesNotReplaceCopyOrAnExistingCustomShortcut() throws {
    let store = makeStore()
    let path = ShortcutConfig(keyCode: UInt32(kVK_ANSI_C), modifiers: UInt32(cmdKey | shiftKey))
    let event = try XCTUnwrap(makeKeyEvent(for: path))
    XCTAssertEqual(store.shortcut(for: .copyFilePath), path)
    XCTAssertEqual(
      QuickAccessHoverShortcutRegistry.matchingAction(for: event, bindings: store.activeBindings), .copyFilePath
    )
    store.setShortcut(path, for: .edit)
    XCTAssertEqual(
      QuickAccessHoverShortcutRegistry.matchingAction(for: event, bindings: store.activeBindings), .edit
    )
  }

  func testUpgradeKeepsAnOlderCustomShiftCommandCBinding() {
    let defaults = UserDefaultsFactory.make()
    let previous = QuickAccessActionShortcutStore(defaults: defaults)
    Self.retainedStores.append(previous)
    let path = ShortcutConfig(keyCode: UInt32(kVK_ANSI_C), modifiers: UInt32(cmdKey | shiftKey))
    previous.setShortcut(path, for: .collapseToEdge)
    let reloaded = QuickAccessActionShortcutStore(defaults: defaults)
    Self.retainedStores.append(reloaded)
    XCTAssertNil(reloaded.shortcut(for: .copyFilePath))
    XCTAssertEqual(reloaded.action(matching: path), .collapseToEdge)
  }

  func testDefaults_haveNoDuplicateBindings() {
    let store = makeStore()
    let bindings = store.activeBindings.map(\.shortcut)
    XCTAssertEqual(Set(bindings.map { "\($0.keyCode)-\($0.modifiers)" }).count, bindings.count)
  }

  func testClearedShortcut_persistsAsClearedRatherThanFallingBackToDefault() {
    let suiteName = UUID().uuidString
    let defaults = UserDefaults(suiteName: suiteName)!
    defaults.removePersistentDomain(forName: suiteName)

    let store = QuickAccessActionShortcutStore(defaults: defaults)
    Self.retainedStores.append(store)
    store.setShortcut(nil, for: .copy)

    let reloaded = QuickAccessActionShortcutStore(defaults: defaults)
    Self.retainedStores.append(reloaded)
    XCTAssertNil(reloaded.shortcut(for: .copy))
    XCTAssertNotNil(reloaded.shortcut(for: .delete))
  }

  func testActiveBindings_excludeDisabledActionsAndRespectMasterToggle() {
    let store = makeStore()

    store.setEnabled(false, for: .delete)
    XCTAssertFalse(store.activeBindings.contains { $0.action == .delete })
    XCTAssertTrue(store.activeBindings.contains { $0.action == .copy })

    store.isEnabled = false
    XCTAssertTrue(store.activeBindings.isEmpty)
  }

  func testActiveBindings_dropFnCombosQuickAccessDoesNotRoute() {
    let store = makeStore()
    store.setShortcut(
      ShortcutConfig(
        keyCode: UInt32(kVK_ANSI_C),
        modifiers: UInt32(cmdKey) | ShortcutConfig.functionCarbonModifier
      ),
      for: .copy
    )

    XCTAssertFalse(store.activeBindings.contains { $0.action == .copy })
  }

  func testActionMatching_resolvesConfigBackToAction() {
    let store = makeStore()
    let saveShortcut = ShortcutConfig(keyCode: UInt32(kVK_ANSI_S), modifiers: UInt32(cmdKey))

    XCTAssertEqual(store.action(matching: saveShortcut), .saveOrOpen)
    XCTAssertNil(
      store.action(matching: ShortcutConfig(keyCode: UInt32(kVK_ANSI_Z), modifiers: UInt32(cmdKey)))
    )
  }

  func testEventMatching_requiresExactModifiersForEveryRegisteredBinding() throws {
    let store = makeStore()

    for binding in store.activeBindings {
      let exactEvent = try XCTUnwrap(makeKeyEvent(for: binding.shortcut))
      XCTAssertEqual(
        QuickAccessHoverShortcutRegistry.matchingAction(
          for: exactEvent,
          bindings: store.activeBindings
        ),
        binding.action,
        "Exact (binding.shortcut.displayString) should trigger \(binding.action.rawValue)"
      )

      // Shift can be part of a different valid binding (⌘C and ⌘⇧C).
      let extraModifier: NSEvent.ModifierFlags = binding.shortcut.modifiers & UInt32(shiftKey) == 0
        ? .shift : .control
      let modifiedEvent = try XCTUnwrap(makeKeyEvent(for: binding.shortcut, adding: extraModifier))
      XCTAssertEqual(
        QuickAccessHoverShortcutRegistry.matchingAction(
          for: modifiedEvent,
          bindings: store.activeBindings
        ),
        binding.action == .copy ? .copyFilePath : nil,
        "An extra modifier must not trigger \(binding.action.rawValue)"
      )
    }
  }

  func testCmdShiftP_doesNotMatchQuickAccessCmdPBinding() throws {
    let store = makeStore()
    let cmdShiftP = try XCTUnwrap(
      makeKeyEvent(
        for: ShortcutConfig(keyCode: UInt32(kVK_ANSI_P), modifiers: UInt32(cmdKey)),
        adding: .shift
      )
    )

    XCTAssertNil(
      QuickAccessHoverShortcutRegistry.matchingAction(
        for: cmdShiftP,
        bindings: store.activeBindings
      )
    )
  }

  func testExactBindingRepeatsStillResolveSoTheTapCanConsumeThem() throws {
    let store = makeStore()
    let exactRepeat = try XCTUnwrap(
      makeKeyEvent(for: store.activeBindings[0].shortcut, isARepeat: true)
    )

    XCTAssertEqual(
      QuickAccessHoverShortcutRegistry.matchingAction(
        for: exactRepeat,
        bindings: store.activeBindings
      ),
      store.activeBindings[0].action
    )
  }

  func testActiveBindings_dropShortcutsWithoutRequiredModifier() {
    let store = makeStore()
    store.setShortcut(
      ShortcutConfig(keyCode: UInt32(kVK_ANSI_P), modifiers: UInt32(shiftKey)),
      for: .pinToScreen
    )

    XCTAssertFalse(store.activeBindings.contains { $0.action == .pinToScreen })
  }

  func testResetToDefaults_restoresClearedAndDisabledEntries() {
    let store = makeStore()
    store.setShortcut(nil, for: .copy)
    store.setEnabled(false, for: .edit)
    store.isEnabled = false

    store.resetToDefaults()

    XCTAssertTrue(store.isEnabled)
    XCTAssertTrue(store.isEnabled(for: .edit))
    XCTAssertEqual(
      store.shortcut(for: .copy),
      QuickAccessActionShortcutStore.defaultShortcuts[.copy]
    )
  }

  func testRequiredModifier_rejectsShiftOnlyCombos() {
    let shiftOnly = ShortcutConfig(keyCode: UInt32(kVK_ANSI_C), modifiers: UInt32(shiftKey))
    let bare = ShortcutConfig(keyCode: UInt32(kVK_ANSI_C), modifiers: 0)
    let control = ShortcutConfig(keyCode: UInt32(kVK_ANSI_C), modifiers: UInt32(controlKey))

    XCTAssertFalse(QuickAccessActionShortcutStore.hasRequiredModifier(shiftOnly))
    XCTAssertFalse(QuickAccessActionShortcutStore.hasRequiredModifier(bare))
    XCTAssertTrue(QuickAccessActionShortcutStore.hasRequiredModifier(control))
  }

  private func makeKeyEvent(
    for shortcut: ShortcutConfig,
    adding extraModifiers: NSEvent.ModifierFlags = [],
    isARepeat: Bool = false
  ) -> NSEvent? {
    var flags = extraModifiers
    if shortcut.modifiers & UInt32(cmdKey) != 0 { flags.insert(.command) }
    if shortcut.modifiers & UInt32(shiftKey) != 0 { flags.insert(.shift) }
    if shortcut.modifiers & UInt32(optionKey) != 0 { flags.insert(.option) }
    if shortcut.modifiers & UInt32(controlKey) != 0 { flags.insert(.control) }
    if shortcut.modifiers & ShortcutConfig.functionCarbonModifier != 0 { flags.insert(.function) }

    return NSEvent.keyEvent(
      with: .keyDown,
      location: .zero,
      modifierFlags: flags,
      timestamp: 0,
      windowNumber: 0,
      context: nil,
      characters: "",
      charactersIgnoringModifiers: "",
      isARepeat: isARepeat,
      keyCode: UInt16(shortcut.keyCode)
    )
  }
}
