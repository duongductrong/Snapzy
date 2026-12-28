//
//  PreferencesWorkspaceSidebar.swift
//  Snapzy
//

import SwiftUI

extension PreferencesTab {
  static var workspaceGroups: [(title: String, tabs: [PreferencesTab])] {
    [
      (L10n.SettingsLayout.workspace, [.general, .menuBar, .shortcuts, .capture, .annotate]),
      (L10n.SettingsLayout.workflow, [.quickAccess, .screenMemory, .history, .automations, .ai, .translate]),
      (L10n.SettingsLayout.system, [.cloud, .permissions, .commandLine, .advanced]),
    ]
  }

  var workspaceSymbol: (name: String, tint: Color) {
    let style: (String, UInt32)
    switch self {
    case .general: style = ("gearshape", 0x777E89)
    case .menuBar: style = ("menubar.rectangle", 0x338F9F)
    case .shortcuts: style = ("command", 0x6D7992)
    case .capture: style = ("camera", 0x1786FA)
    case .annotate: style = ("pencil", 0xF36E48)
    case .quickAccess: style = ("square.2.layers.3d", 0x795AD8)
    case .screenMemory: style = ("note", 0xF39820)
    case .history: style = ("clock.arrow.circlepath", 0x48967D)
    case .automations: style = ("bolt", 0xDD9928)
    case .ai: style = ("sparkles", 0x6C66D8)
    case .translate: style = ("character.bubble", 0x18A785)
    case .cloud: style = ("cloud", 0x3195E8)
    case .permissions: style = ("lock", 0x6B7889)
    case .commandLine: style = ("terminal", 0x33373F)
    case .advanced: style = ("slider.horizontal.3", 0x707888)
    case .about: style = ("info.circle", 0x1973F3)
    }
    return (style.0, Color(editorRGB: style.1))
  }
}

struct PreferencesWorkspaceSidebar: View {
  let selected: PreferencesTab
  @Binding var query: String
  @Binding var active: String?
  let entries: [PreferencesSearchEntry]
  let select: (PreferencesTab) -> Void
  let open: (PreferencesSearchEntry) -> Void
  @FocusState private var searching: Bool
  @State private var hovered: PreferencesTab?

  var body: some View {
    VStack(spacing: 0) {
      searchBox
        .padding(.top, 46)
        .padding(.horizontal, 14)
        .padding(.bottom, 4)
      ScrollViewReader { proxy in
        ScrollView {
          VStack(alignment: .leading, spacing: 0) {
            ForEach(PreferencesTab.workspaceGroups, id: \.title) { group in
              Text(group.title)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.secondary)
                .accessibilityAddTraits(.isHeader)
                .padding(.leading, 8)
                .padding(.top, 10)
                .padding(.bottom, 5)
              ForEach(group.tabs) { tab in
                tabButton(tab).id(tab)
              }
            }
          }
          .padding(.horizontal, 11)
          .padding(.bottom, 7)
        }
        .onChange(of: selected) { tab in proxy.scrollTo(tab) }
        .onAppear { proxy.scrollTo(selected) }
        .focusable()
        .modifier(SidebarFocusEffectDisabledModifier())
        .onMoveCommand { direction in
          guard let next = adjacent(in: PreferencesTab.workspaceGroups.flatMap(\.tabs) + [.about],
                                    to: selected, direction: direction) else { return }
          select(next)
        }
      }
      Divider().padding(.horizontal, 16)
      PreferencesSidebarProfileHeader(isSelected: selected == .about, compact: true) {
        select(.about)
      }
      .padding(.horizontal, 9)
      .padding(.vertical, 8)
    }
    .frame(width: 224)
    .background(Color.preferencesRail)
    .background {
      Button("") { searching = true }
        .keyboardShortcut("f", modifiers: .command)
        .hidden()
    }
    .accessibilityElement(children: .contain)
    .accessibilityLabel(L10n.PreferencesGeneral.sidebarAccessibilityLabel)
  }

  private var searchBox: some View {
    HStack(spacing: 5) {
      Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
      TextField(L10n.PreferencesGeneral.sidebarSearchPlaceholder, text: $query)
        .textFieldStyle(.plain)
        .focused($searching)
        .onSubmit {
          if let entry = entries.first(where: { $0.id == active }) ?? entries.first { open(entry) }
        }
        .onMoveCommand { direction in
          guard !query.isEmpty else { return }
          if let next = adjacent(in: entries.map(\.id), to: active, direction: direction) {
            active = next
          }
        }
        .onExitCommand {
          query = ""
          searching = false
        }
      if !query.isEmpty {
        Button { query = "" } label: { Image(systemName: "xmark.circle.fill") }
          .buttonStyle(.plain)
          .accessibilityLabel(L10n.SettingsLayout.clearSearch)
      }
    }
    .font(.system(size: 12.5))
    .padding(.horizontal, 8)
    .frame(height: 28)
    .background(.primary.opacity(0.05), in: Radius.rect(Radius.controlS))
    .overlay {
      Radius.rect(Radius.controlS)
        .strokeBorder(searching ? Color.accentColor : .primary.opacity(0.10), lineWidth: searching ? 2 : 1)
        .allowsHitTesting(false)
    }
  }

  private func adjacent<T: Equatable>(in items: [T], to item: T?, direction: MoveCommandDirection) -> T? {
    guard direction == .up || direction == .down, !items.isEmpty else { return nil }
    guard let item, let index = items.firstIndex(of: item) else {
      return direction == .up ? items.last : items.first
    }
    let next = index + (direction == .up ? -1 : 1)
    return items[(next + items.count) % items.count]
  }

  private func tabButton(_ tab: PreferencesTab) -> some View {
    let current = selected == tab
    let symbol = tab.workspaceSymbol
    return Button {
      searching = false
      select(tab)
    } label: {
      HStack(spacing: 9) {
        Image(systemName: symbol.name)
          .font(.system(size: 12, weight: .semibold))
          .foregroundStyle(.white)
          .frame(width: 20, height: 20)
          .background(symbol.tint, in: Radius.rect(Radius.controlXS))
        Text(tab.title)
          .font(.system(size: 13, weight: current ? .semibold : .regular))
          .lineLimit(1)
        Spacer(minLength: 0)
      }
      .padding(.horizontal, 8)
      .frame(height: 29)
      .background(.primary.opacity(current ? 0.095 : (hovered == tab ? 0.05 : 0)),
                  in: Radius.rect(Radius.controlS))
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .padding(.bottom, 1)
    .onHover { over in hovered = over ? tab : nil }
    .accessibilityLabel(tab.title)
    .accessibilityAddTraits(current ? .isSelected : [])
  }
}
