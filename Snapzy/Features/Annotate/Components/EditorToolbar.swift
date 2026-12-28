//
//  EditorToolbar.swift
//  Snapzy
//

import SwiftUI

/// Only the drawing strip is allowed to shrink. macOS window controls, transforms, undo
/// and the current commit/cancel actions stay reachable at the minimum window size.
struct EditorToolbar<Actions: View>: View {
  let state: AnnotateState
  let snapshot: AnnotateToolbarSnapshot
  @ViewBuilder let actions: () -> Actions

  var body: some View {
    HStack(spacing: 12) {
      transforms.fixedSize()
      EditorToolStrip(state: state, snapshot: snapshot)
      HStack(spacing: 4) {
        EditorSymbolButton("arrow.uturn.backward", L10n.Common.undo, width: 27, action: state.undo)
          .disabled(!snapshot.canUndo)
        EditorSymbolButton("arrow.uturn.forward", L10n.Common.redo, width: 27, action: state.redo)
          .disabled(!snapshot.canRedo)
      }
      .fixedSize()
      actions().fixedSize()
    }
    .windowTrafficLightsInset()
    .padding(.trailing, 14)
    .frame(height: 50)
    .background(Color.editorChrome)
  }

  private var transforms: some View {
    HStack(spacing: 6) {
      EditorSymbolButton("crop", L10n.AnnotateUI.crop, selected: snapshot.selectedTool == .crop) {
        state.beginCropInteraction()
      }
      .editorCapsule()
      HStack(spacing: 0) {
        EditorSymbolButton(
          "scissors", L10n.AnnotateUI.cutOut, selected: snapshot.selectedTool == .cutOut, width: 28
        ) {
          state.beginCutOutInteraction()
        }
        .disabled(!snapshot.canApplyCutOut)
        EditorMenuButton(title: L10n.AnnotateUI.rotateAndFlip) {
          AnnotateImageTransformAction.menu(for: state)
        } label: {
          EditorChevron().frame(width: 16, height: 26)
        }
        .disabled(!snapshot.canRotateImage)
      }
      .editorCapsule()
      EditorSymbolButton("photo", L10n.AnnotateUI.toggleSidebar, selected: snapshot.showSidebar) {
        state.toggleSidebarVisibility()
      }
      .editorCapsule()
    }
  }
}

private struct EditorToolStrip: View {
  typealias Item = AnnotateToolbarCollapsibleItem
  let state: AnnotateState
  let snapshot: AnnotateToolbarSnapshot
  @ObservedObject private var shortcuts = AnnotateShortcutManager.shared
  @AppStorage(PreferencesKeys.editorToolbarFavorites) private var favorites = ""
  @AppStorage(PreferencesKeys.editorShowsAllTools) private var showAll = false
  @State private var customizing = false

  private var active: Item {
    snapshot.isInteractiveTextSelectionActive ? .interactiveOCR : .tool(snapshot.selectedTool)
  }

  var body: some View {
    GeometryReader { geometry in
      let width = geometry.size.width
      let compact = width < (showAll ? 790 : 616)
      let slot: CGFloat = compact ? 29 : 35
      let propertyWidth: CGFloat = width < 355 ? 48 : 148
      let capacity = Int((width - propertyWidth - 12) / slot) - 1
      let row = EditorToolOrder(stored: favorites)
        .layout(capacity: capacity, showAll: showAll, active: active, combine: snapshot.isCombineMode)

      HStack(spacing: 12) {
        HStack(spacing: 0) {
          ForEach(row.visible) { item in
            toolButton(item, width: slot)
          }
          EditorMenuButton(title: L10n.EditorLayout.moreTools) {
            moreMenu(row.overflow)
          } label: {
            Image(systemName: "ellipsis")
              .font(.system(size: 14, weight: .bold))
              .frame(width: slot, height: 26)
          }
          .popover(isPresented: $customizing, arrowEdge: .bottom) {
            EditorToolbarPicker(stored: $favorites, showAll: $showAll)
          }
        }
        .background(.primary.opacity(0.066), in: Capsule())
        .fixedSize()

        EditorPropertyButtons(state: state, compact: propertyWidth < 100)
      }
      .frame(maxHeight: .infinity)
    }
  }

  private func toolButton(_ item: Item, width: CGFloat) -> some View {
    let isCurrent = item == active || (item == .backgroundCutout && snapshot.isCutoutApplied)
    return EditorSymbolButton(item.editorIcon, help(item), selected: isCurrent, width: width) {
      switch item {
      case .tool(let tool): state.activateTool(tool)
      case .interactiveOCR: state.toggleInteractiveTextSelection()
      case .backgroundCutout: state.toggleBackgroundCutout()
      case .addImage: Item.postAddImage()
      }
    }
    .disabled(!enabled(item))
    .overlay(alignment: .trailing) {
      if !isCurrent {
        Rectangle().fill(.primary.opacity(0.11)).frame(width: 1, height: 14)
      }
    }
  }

  private func help(_ item: Item) -> String {
    guard case let .tool(tool) = item, shortcuts.isShortcutEnabled(for: tool),
          let key = shortcuts.shortcut(for: tool) else { return item.editorLabel }
    return "\(item.editorLabel) (\(String(key).uppercased()))"
  }

  private func enabled(_ item: Item) -> Bool {
    switch item {
    case .tool(let tool): snapshot.editorMode != .mockup || tool == .selection
    case .interactiveOCR: snapshot.canUseInteractiveTextSelection
    case .backgroundCutout: snapshot.canUseBackgroundCutout && snapshot.hasImage && !snapshot.isCutoutProcessing
    case .addImage: true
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
          .frame(height: 26)
          .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .help("\(L10n.Common.saveAs) (⇧⌘S)")
      Rectangle().fill(.white.opacity(0.4)).frame(width: 1, height: 14)
      EditorMenuButton(title: L10n.EditorLayout.saveOptions, makeMenu: menu) {
        EditorChevron().frame(width: 23, height: 26)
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

struct EditorSymbolButton: View {
  let icon: String
  let title: String
  let selected: Bool
  let width: CGFloat
  let action: () -> Void
  @State private var hovering = false
  @Environment(\.isEnabled) private var enabled

  init(_ icon: String, _ title: String, selected: Bool = false, width: CGFloat = 35, action: @escaping () -> Void) {
    self.icon = icon
    self.title = title
    self.selected = selected
    self.width = width
    self.action = action
  }

  var body: some View {
    Button(action: action) {
      Image(systemName: icon)
        .font(.system(size: 14, weight: .semibold))
        .foregroundStyle(selected ? Color.white : .primary)
        .frame(width: width, height: 26)
        .background {
          if selected {
            Capsule().fill(Color.accentColor)
          } else if hovering && enabled {
            Capsule().fill(.primary.opacity(0.09))
          }
        }
        .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .onHover { hovering = $0 }
    .accessibilityLabel(title)
    .accessibilityAddTraits(selected ? .isSelected : [])
    .help(title)
  }
}

extension View {
  func editorCapsule() -> some View {
    background(Color(nsColor: .controlBackgroundColor), in: Capsule())
      .overlay(Capsule().strokeBorder(.primary.opacity(0.065), lineWidth: 0.6).allowsHitTesting(false))
  }
}
