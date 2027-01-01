//
//  EditorToolbarMenus.swift
//  Snapzy
//

import SwiftUI

struct EditorToolbarPicker: View {
  @Binding var stored: String
  @Binding var showAll: Bool
  @Environment(\.dismiss) private var dismiss

  private var order: EditorToolOrder { EditorToolOrder(stored: stored) }

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      HStack {
        Text(L10n.EditorLayout.customize).font(.headline)
        Spacer()
        Button(L10n.Common.done) { dismiss() }.keyboardShortcut(.defaultAction)
      }
      Toggle(L10n.EditorLayout.showAll, isOn: $showAll)
      Text(L10n.EditorLayout.customizeHint)
        .foregroundStyle(.secondary)
        .font(.callout)
        .fixedSize(horizontal: false, vertical: true)
      ScrollView {
        VStack(alignment: .leading, spacing: 3) {
          ForEach(order.favorites + order.others) { item in
            row(item)
          }
        }
      }
      .frame(height: 310)
      Button(L10n.Common.reset) {
        stored = ""
        showAll = false
      }
    }
    .frame(width: 288)
    .padding(16)
  }

  private func row(_ item: EditorToolOrder.Item) -> some View {
    let favorites = order.favorites
    let index = favorites.firstIndex(of: item)
    return HStack {
      Toggle(isOn: Binding(
        get: { index != nil },
        set: { enabled in
          store(enabled ? favorites + [item] : favorites.filter { $0 != item })
        }
      )) {
        Label(item.editorLabel, systemImage: item.editorIcon)
          .lineLimit(1)
      }
      .disabled(item == .tool(.selection))
      Spacer()
      if let index, index > 0 {
        Button {
          var next = favorites
          next.swapAt(index, index - 1)
          store(next)
        } label: {
          Image(systemName: "chevron.up").frame(width: 18, height: 20)
        }
        .disabled(index == 1)
        .accessibilityLabel(L10n.EditorLayout.moveUp)
        Button {
          var next = favorites
          next.swapAt(index, index + 1)
          store(next)
        } label: {
          Image(systemName: "chevron.down").frame(width: 18, height: 20)
        }
        .disabled(index == favorites.count - 1)
        .accessibilityLabel(L10n.EditorLayout.moveDown)
      }
    }
    .frame(height: 24)
    .buttonStyle(.borderless)
  }

  private func store(_ items: [EditorToolOrder.Item]) {
    stored = items.map(\.storageID).joined(separator: ",")
  }
}

enum EditorAIMenu {
  static func make(state: AnnotateState) -> NSMenu {
    let menu = NSMenu()
    menu.autoenablesItems = false

    func add(_ title: String, _ icon: String, enabled: Bool = true, _ run: @escaping () -> Void) {
      let item = ClosureMenuItem(title: title, keyEquivalent: "", handler: run)
      item.image = NSImage(systemSymbolName: icon, accessibilityDescription: nil)
      item.isEnabled = enabled
      menu.addItem(item)
    }

    if AnnotateAgentProviderResolver.isFeatureAvailable {
      add(L10n.EditorLayout.ask, "sparkles", enabled: state.agent.isAvailable) {
        state.agent.presentPrompt()
      }
    }
    let canTranslate = state.canAutoTranslate && !state.isAutoTranslateRunning
    add(L10n.AnnotateTranslate.translateWholeImage, "translate", enabled: canTranslate) {
      state.autoTranslate()
    }
    let region = state.isTranslateAreaSelecting
      ? L10n.AnnotateTranslate.cancelAreaSelection : L10n.AnnotateTranslate.translateArea
    add(region, "text.viewfinder", enabled: canTranslate || state.isTranslateAreaSelecting) {
      state.toggleTranslateAreaSelection()
    }
    menu.addItem(.separator())
    let menus = AnnotateTranslationMenus(state: state)
    let language = NSMenuItem(
      title: "\(L10n.Translate.targetLanguageLabel) · \(state.autoTranslateTarget.displayName)",
      action: nil, keyEquivalent: ""
    )
    language.submenu = menus.languageMenu()
    language.isEnabled = !state.isAutoTranslateRunning
    menu.addItem(language)
    let options = NSMenuItem(title: L10n.AnnotateTranslate.options, action: nil, keyEquivalent: "")
    options.submenu = menus.optionsMenu()
    menu.addItem(options)
    add(L10n.AnnotateAI.settings, "gearshape") { AnnotateAgentAISettings.open() }
    return menu
  }
}
