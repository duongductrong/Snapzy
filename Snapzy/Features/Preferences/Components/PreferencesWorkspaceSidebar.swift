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
}

struct PreferencesWorkspaceSidebar: View {
  let selected: PreferencesTab
  @Binding var query: String
  @Binding var active: String?
  let entries: [PreferencesSearchEntry]
  let select: (PreferencesTab) -> Void
  let open: (PreferencesSearchEntry) -> Void
  @FocusState private var searching: Bool

  var body: some View {
    VStack(spacing: 0) {
      PreferencesSidebarSearchField(
        query: $query, isSearchFocused: $searching,
        submit: {
          if let entry = entries.first(where: { $0.id == active }) ?? entries.first { open(entry) }
        },
        moveSelection: { direction in
          if let next = adjacent(in: entries.map(\.id), to: active, direction: direction) {
            active = next
          }
        },
        exit: {
          query = ""
          searching = false
        }
      )
      .padding(.vertical, 4)
      .padding(.horizontal, 12)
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
                PreferencesSidebarRow(tab: tab, isSelected: selected == tab, height: 30) {
                  searching = false
                  select(tab)
                }
                .id(tab)
              }
            }
          }
          .padding(.horizontal, 12)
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
    .accessibilityElement(children: .contain)
    .accessibilityLabel(L10n.PreferencesGeneral.sidebarAccessibilityLabel)
  }

  private func adjacent<T: Equatable>(in items: [T], to item: T?, direction: MoveCommandDirection) -> T? {
    guard direction == .up || direction == .down, !items.isEmpty else { return nil }
    guard let item, let index = items.firstIndex(of: item) else {
      return direction == .up ? items.last : items.first
    }
    let next = index + (direction == .up ? -1 : 1)
    return items[(next + items.count) % items.count]
  }
}
