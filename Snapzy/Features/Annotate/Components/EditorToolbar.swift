//
//  EditorToolbar.swift
//  Snapzy
//

import SwiftUI

/// Reserve a stable space for the inspector so changing tools doesn't move the favorites.
struct EditorToolStripLayout: Equatable {
  static let propertyWidth: CGFloat = 40
  static let groupSpacing: CGFloat = 12
  let compact: Bool
  let capacity: Int

  init(width: CGFloat) {
    let spacing = AnnotateToolbarCollapseLayout.itemSpacing
    let slot = ControlMetrics.toolbarButton + spacing
    let fullInspector = 3 * Self.propertyWidth + 2 * spacing
    // Keep Selection, five drawing tools and More before collapsing the inspector.
    let available = width - Self.groupSpacing - ControlMetrics.toolbarButton
    compact = available < 6 * slot + fullInspector
    capacity = max(1, Int((available - (compact ? Self.propertyWidth : fullInspector)) / slot))
  }
}

struct EditorToolStrip<ItemButton: View>: View {
  typealias Item = AnnotateToolbarCollapsibleItem
  let state: AnnotateState
  let snapshot: AnnotateToolbarSnapshot
  let itemButton: (Item) -> ItemButton
  @State private var layout = EditorToolStripLayout(width: 0)
  @ObservedObject private var shortcuts = AnnotateShortcutManager.shared
  @AppStorage(PreferencesKeys.editorToolbarFavorites) private var favorites = ""
  @AppStorage(PreferencesKeys.editorShowsAllTools) private var showAll = false
  @State private var customizing = false

  private var active: Item {
    snapshot.isInteractiveTextSelectionActive ? .interactiveOCR : .tool(snapshot.selectedTool)
  }

  var body: some View {
    let row = EditorToolOrder(stored: favorites)
      .layout(capacity: layout.capacity, showAll: showAll, active: active, combine: snapshot.isCombineMode)

    HStack(spacing: EditorToolStripLayout.groupSpacing) {
      HStack(spacing: AnnotateToolbarCollapseLayout.itemSpacing) {
        ForEach(row.visible) { item in
          buttonWithShortcut(item)
            .accessibilityLabel(item.editorLabel)
            .accessibilityAddTraits(isSelected(item) ? .isSelected : [])
        }
        EditorMenuButton(title: L10n.EditorLayout.moreTools) {
          moreMenu(row.overflow)
        } label: {
          EditorMoreIcon()
        }
        .popover(isPresented: $customizing, arrowEdge: .bottom) {
          EditorToolbarPicker(stored: $favorites, showAll: $showAll)
        }
      }
      EditorPropertyButtons(state: state, compact: layout.compact)
    }
    .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
    .frame(height: ControlMetrics.toolbarButton)
    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width in
      let next = EditorToolStripLayout(width: width)
      if next != layout { layout = next }
    }
  }

  private func isSelected(_ item: Item) -> Bool {
    item == active || (item == .backgroundCutout && snapshot.isCutoutApplied)
  }

  @ViewBuilder
  private func buttonWithShortcut(_ item: Item) -> some View {
    if case let .tool(tool) = item, shortcuts.isShortcutEnabled(for: tool),
       let key = shortcuts.shortcut(for: tool) {
      itemButton(item).help("\(item.editorLabel) (\(String(key).uppercased()))")
    } else {
      itemButton(item)
    }
  }

  private func moreMenu(_ items: [Item]) -> NSMenu {
    let menu = NSMenu()
    menu.autoenablesItems = false
    for item in items {
      menu.addItem(item.menuItem(state: state))
    }
    if !items.isEmpty { menu.addItem(.separator()) }
    let ai = NSMenuItem(title: L10n.AnnotateTranslate.aiTools, action: nil, keyEquivalent: "")
    ai.image = NSImage(systemSymbolName: "sparkles", accessibilityDescription: nil)
    ai.submenu = EditorAIMenu.make(state: state)
    menu.addItem(ai)
    menu.addItem(.separator())
    let all = ClosureMenuItem(title: L10n.EditorLayout.showAll, keyEquivalent: "") { showAll.toggle() }
    all.state = showAll ? .on : .off
    menu.addItem(all)
    let customize = ClosureMenuItem(title: L10n.EditorLayout.customize, keyEquivalent: "") {
      customizing = true
    }
    customize.image = NSImage(systemSymbolName: "slider.horizontal.3", accessibilityDescription: nil)
    menu.addItem(customize)
    return menu
  }
}

struct EditorSaveButton: View {
  let state: AnnotateState
  let saveAs: () -> Void
  let done: () -> Void

  var body: some View {
    HStack(spacing: 0) {
      Button(action: saveAs) {
        Text(L10n.Common.saveAs)
          .font(.system(size: 13, weight: .semibold))
          .padding(.leading, 13)
          .padding(.trailing, 7)
          .frame(height: ControlMetrics.toolbarButton)
          .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .help("\(L10n.Common.saveAs) (⇧⌘S)")
      Rectangle().fill(.white.opacity(0.4)).frame(width: 1, height: 14)
      EditorMenuButton(title: L10n.EditorLayout.saveOptions, makeMenu: menu) {
        EditorChevron().frame(width: 23, height: ControlMetrics.toolbarButton)
      }
    }
    .foregroundStyle(.white)
    .background(Color.accentColor, in: Capsule())
  }

  private func menu() -> NSMenu {
    let menu = NSMenu()
    menu.autoenablesItems = false
    if let url = state.sourceURL {
      let name = NSMenuItem(title: url.lastPathComponent, action: nil, keyEquivalent: "")
      name.isEnabled = false
      menu.addItem(name)
      menu.addItem(.separator())
    }
    let save = ClosureMenuItem(title: L10n.Common.saveAs, keyEquivalent: "s", handler: saveAs)
    save.keyEquivalentModifierMask = [.command, .shift]
    save.image = NSImage(systemSymbolName: "folder", accessibilityDescription: nil)
    menu.addItem(save)
    let close = ClosureMenuItem(title: L10n.EditorLayout.saveAndClose, keyEquivalent: "s", handler: done)
    close.keyEquivalentModifierMask = .command
    close.image = NSImage(systemSymbolName: "checkmark", accessibilityDescription: nil)
    menu.addItem(close)
    return menu
  }
}

struct EditorChevron: View {
  var body: some View {
    Image(systemName: "chevron.down")
      .font(.system(size: 9, weight: .semibold))
      .opacity(0.75)
  }
}

struct EditorMenuButton<Content: View>: View {
  let title: String
  let makeMenu: () -> NSMenu
  @ViewBuilder let label: () -> Content
  @State private var anchor = MenuAnchor()

  var body: some View {
    Button {
      guard let view = anchor.view else { return }
      let origin = NSPoint(x: 0, y: view.isFlipped ? view.bounds.height + 4 : -4)
      makeMenu().popUp(positioning: nil, at: origin, in: view)
    } label: {
      label().contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .background(MenuAnchorView(anchor: anchor))
    .help(title)
    .accessibilityLabel(title)
  }
}

struct EditorMoreIcon: View {
  var body: some View {
    Image(systemName: "ellipsis")
      .font(.system(size: 14, weight: .medium))
      .frame(width: ControlMetrics.toolbarButton, height: ControlMetrics.toolbarButton)
      .liquidGlassControl(isActive: false, in: Radius.controlRect(forHeight: ControlMetrics.toolbarButton))
  }
}
