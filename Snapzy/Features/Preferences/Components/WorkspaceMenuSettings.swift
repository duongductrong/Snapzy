//
//  WorkspaceMenuSettings.swift
//  Snapzy
//

import SwiftUI

/// The controls and the real menu share a single layout. The preview is a
/// read-only rendering of the same NSMenu that the menu bar button presents.
struct WorkspaceMenuSettings<IconPicker: View, OtherItems: View>: View {
  @ViewBuilder let iconPicker: () -> IconPicker
  @ViewBuilder let otherItems: () -> OtherItems
  @ObservedObject private var store = MenuBarCustomizationStore.shared
  @State private var shortcutsEnabled = KeyboardShortcutManager.shared.isEnabled
  @State private var confirmDisable = false
  @State private var expanded = false
  @State private var inspectingFavorites = false

  private typealias Strings = L10n.SettingsLayout

  var body: some View {
    GeometryReader { geometry in
      let menu = AppStatusBarController.shared.makeStatusMenu()
      if geometry.size.width >= 630 {
        HStack(alignment: .top, spacing: 20) {
          ScrollView {
            controls(menu)
              .padding(.leading, 26)
              .padding(.trailing, 5)
              .padding(.vertical, 22)
          }
          preview(menu, height: geometry.size.height - 110)
            .frame(width: min(310, geometry.size.width * 0.40))
            .padding(.trailing, 25)
            .padding(.vertical, 22)
        }
      } else {
        ScrollView {
          VStack(alignment: .leading, spacing: 24) {
            controls(menu)
            preview(menu, height: 460)
          }
          .padding(20)
        }
      }
    }
    .toggleStyle(.switch)
    .controlSize(.small)
    .onReceive(PreferencesNavigationState.shared.$revealRequest) { request in
      guard let request else { return }
      let item = request.pane.flatMap(MenuBarItemKind.init(rawValue:))
      let capture = item.map(MenuBarLayout.captures.contains) ?? false
      inspectingFavorites = capture || request.title == Strings.order
      if item != nil && !capture { expanded = true }
    }
    .onChange(of: store.layout.mode) { _ in inspectingFavorites = false }
    .alert(L10n.PreferencesShortcuts.disableShortcutsTitle, isPresented: $confirmDisable) {
      Button(L10n.Common.cancel, role: .cancel) {}
      Button(L10n.Common.disable, role: .destructive) {
        KeyboardShortcutManager.shared.disable()
        shortcutsEnabled = false
      }
    } message: {
      Text(L10n.PreferencesShortcuts.disableShortcutsMessage)
    }
  }

  private func controls(_ menu: NSMenu) -> some View {
    VStack(alignment: .leading, spacing: 20) {
      layoutControls
      if store.layout.mode == .custom || inspectingFavorites { favorites }
      shortcutControls(menu)
      WorkspaceSection(L10n.PreferencesMenuBar.iconSection, content: iconPicker)
        .workspaceAnchor(L10n.PreferencesMenuBar.iconSection)
      DisclosureGroup(Strings.moreItems, isExpanded: $expanded) {
        if expanded {
          VStack(alignment: .leading, spacing: 18) {
            hint(Strings.otherItemsHint)
            WorkspaceSection(L10n.PreferencesMenuBar.appSection) {
              ForEach([MenuBarItemKind.screenMemory, .automations, .checkForUpdates], id: \.self) { kind in
                if kind != .screenMemory { Divider() }
                HStack {
                  Text(kind.settingsTitle)
                  Spacer()
                  Toggle(kind.settingsTitle, isOn: Binding(
                    get: { !store.isHidden(kind) },
                    set: { store.setHidden(kind, hidden: !$0) }
                  )).labelsHidden()
                }
                .padding(.vertical, 9)
                .workspaceAnchor(kind.settingsTitle)
              }
            }
            otherItems()
          }
          .padding(.top, 10)
        }
      }
      .font(.system(size: 13))
      HStack {
        Spacer()
        Button(L10n.PreferencesMenuBar.resetButton) {
          store.layout = MenuBarLayout()
        }
        .buttonStyle(.link)
        .help(Strings.resetLayout)
        .workspaceAnchor(L10n.PreferencesMenuBar.resetButton)
      }
    }
    .font(.system(size: 13))
  }

  private var layoutControls: some View {
    WorkspaceSection(Strings.menuLayout) {
      modePicker
        .padding(.top, 12)
        .workspaceAnchor(Strings.menuLayout)
      hint(store.layout.mode.detail).padding(.vertical, 10)
      Divider()
      if store.layout.mode != .full {
        HStack {
          Text(Strings.visible)
          Spacer()
          if store.layout.mode == .compact {
            countButton(-1)
            Text("\(store.layout.compactCount)").monospacedDigit().frame(minWidth: 15)
            countButton(1)
          } else {
            Text("\(store.layout.primary.count) / \(MenuBarLayout.captures.count)")
              .font(.callout.monospacedDigit())
              .padding(.horizontal, 8)
              .padding(.vertical, 3)
              .background(.secondary.opacity(0.09), in: Capsule())
          }
        }
        .padding(.vertical, 8)
        .workspaceAnchor(Strings.visible)
        Divider()
      }
      HStack {
        Text(L10n.PreferencesMenuBar.showItemIconsTitle)
        Spacer()
        Toggle(L10n.PreferencesMenuBar.showItemIconsTitle, isOn: Binding(
          get: { store.showItemIcons }, set: store.setShowItemIcons
        )).labelsHidden()
      }
      .padding(.vertical, 9)
      .workspaceAnchor(L10n.PreferencesMenuBar.showItemIconsTitle)
    }
  }

  private var modePicker: some View {
    HStack(spacing: 1) {
      ForEach(MenuBarLayout.Mode.allCases, id: \.self) { mode in
        let selected = store.layout.mode == mode
        Button {
          store.layout.mode = mode
        } label: {
          Text(mode.title)
            .font(.system(size: 12, weight: selected ? .semibold : .regular))
            .lineLimit(1)
            .minimumScaleFactor(0.85)
            .frame(maxWidth: .infinity, minHeight: 24)
            .background {
              if selected {
                Radius.rect(Radius.controlXS).fill(Color(nsColor: .controlBackgroundColor))
                  .shadow(color: .black.opacity(0.15), radius: 1.5, y: 1)
              }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .help(mode.detail)
      }
    }
    .padding(3)
    .background(.secondary.opacity(0.12), in: Radius.rect(Radius.controlS))
    .accessibilityElement(children: .contain)
    .accessibilityLabel(Strings.menuLayout)
  }

  private func countButton(_ delta: Int) -> some View {
    let count = store.layout.compactCount + delta
    return Button {
      store.layout.setCount(count)
    } label: {
      Image(systemName: delta > 0 ? "plus" : "minus")
        .frame(width: 10, height: 15)
    }
    .disabled(!MenuBarLayout.countRange.contains(count))
    .accessibilityLabel(delta > 0 ? Strings.more : Strings.less)
  }

  private var favorites: some View {
    WorkspaceSection(Strings.order) {
      if store.layout.mode != .custom {
        HStack {
          hint(Strings.customInactive)
          Spacer()
          Button(Strings.activateCustom) { store.layout.mode = .custom }
        }.padding(.vertical, 8)
        Divider()
      }
      ForEach(store.layout.order, id: \.self) { item in
        if item != store.layout.order.first { Divider() }
        HStack(spacing: 6) {
          Text(item.settingsTitle)
          Spacer(minLength: 2)
          moveButton(item, up: true)
          moveButton(item, up: false)
          Toggle(item.settingsTitle, isOn: Binding(
            get: { store.layout.pinned.contains(item) },
            set: { store.layout.setPinned(item, $0) }
          )).labelsHidden()
        }
        .padding(.vertical, 8)
        .workspaceAnchor(item.settingsTitle)
      }
      Divider()
      HStack {
        Spacer()
        Button(L10n.Common.reset) { store.layout.resetOrder() }
          .buttonStyle(.link)
          .help(Strings.order)
      }.padding(.vertical, 8)
    }
    .workspaceAnchor(Strings.order)
  }

  private func moveButton(_ item: MenuBarItemKind, up: Bool) -> some View {
    let title = up ? L10n.EditorLayout.moveUp : L10n.EditorLayout.moveDown
    return Button {
      withAnimation(.easeInOut(duration: 0.15)) { store.layout.move(item, up: up) }
    } label: {
      Image(systemName: up ? "chevron.up" : "chevron.down")
        .font(.system(size: 9, weight: .semibold))
        .frame(width: 11, height: 15)
    }
    .disabled(item == (up ? store.layout.order.first : store.layout.order.last))
    .help(title)
    .accessibilityLabel("\(item.settingsTitle), \(title)")
  }

  private func shortcutControls(_ menu: NSMenu) -> some View {
    let captures = menu.items.prefix { !$0.isSeparatorItem }
    let active = captures.contains { item in
      !item.keyEquivalent.isEmpty ||
        item.submenu?.items.contains { !$0.keyEquivalent.isEmpty } == true
    }
    return WorkspaceSection(Strings.shortcutSection) {
      HStack {
        VStack(alignment: .leading, spacing: 3) {
          Text(L10n.PreferencesShortcuts.enableShortcutsTitle)
          hint(shortcutsEnabled && !active ? Strings.noneActive : Strings.activeOnly)
        }
        Spacer()
        Toggle(L10n.PreferencesShortcuts.enableShortcutsTitle, isOn: Binding(
          get: { shortcutsEnabled },
          set: {
            if $0 {
              KeyboardShortcutManager.shared.enable()
              shortcutsEnabled = true
            } else {
              confirmDisable = true
            }
          }
        )).labelsHidden()
      }.padding(.vertical, 9)
        .workspaceAnchor(L10n.PreferencesShortcuts.enableShortcutsTitle)
      Divider()
      HStack {
        Text(Strings.assignments)
        Spacer()
        Button(PreferencesTab.shortcuts.title + "…") {
          PreferencesNavigationState.shared.select(.shortcuts)
        }
      }.padding(.vertical, 9)
        .workspaceAnchor(Strings.assignments)
    }
  }

  private func hint(_ text: String) -> some View {
    Text(text).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
  }

  private func preview(_ menu: NSMenu, height: CGFloat) -> some View {
    VStack(alignment: .leading, spacing: 9) {
      Text(Strings.preview).font(.system(size: 13, weight: .semibold))
      WorkspaceMenuPreview(items: menu.items, icon: store.iconStyle, maxHeight: max(240, height))
      HStack {
        Button {
          AppStatusBarController.shared.tryStatusMenu()
        } label: {
          HStack(spacing: 4) {
            Text(Strings.tryMenu)
            Image(systemName: "arrow.up.right").font(.caption)
          }
        }
        if menu.item(withTitle: L10n.Menu.grantPermission) != nil {
          Spacer()
          Button(PreferencesTab.permissions.title + "…") {
            PreferencesNavigationState.shared.select(.permissions)
          }
        }
      }
      .buttonStyle(.link)
      .font(.system(size: 13))
    }
  }
}
