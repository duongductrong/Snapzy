//
//  PreferencesWorkspace.swift
//  Snapzy
//

import SwiftUI

private struct WorkspaceLayoutKey: EnvironmentKey {
  static let defaultValue = false
}

extension EnvironmentValues {
  var usesWorkspaceLayout: Bool {
    get { self[WorkspaceLayoutKey.self] }
    set { self[WorkspaceLayoutKey.self] = newValue }
  }
}

/// Search and the per-page catalog share the native split view and navigation history.
struct PreferencesWorkspace {
  var query = "" {
    didSet {
      active = nil
      results = searching ? WorkspaceOptions.results(for: query) : []
      if searching { catalog = false }
    }
  }
  var active: String?
  var catalog = false
  private(set) var results: [PreferencesSearchEntry] = []

  private var searching: Bool { !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
  var showingList: Bool { catalog || searching }

  func title(for tab: PreferencesTab) -> String {
    if searching { return L10n.SettingsLayout.results }
    if catalog { return "\(tab.title) · \(L10n.Common.options)" }
    return tab.title
  }

  func entries(for tab: PreferencesTab) -> [PreferencesSearchEntry] {
    searching ? results : WorkspaceOptions.forPage(tab)
  }
}

struct PreferencesOptionList: View {
  let entries: [PreferencesSearchEntry]
  let active: String?
  let open: (PreferencesSearchEntry) -> Void
  @State private var hovered: String?

  private var sections: [PreferencesTab] {
    var seen = Set<PreferencesTab>()
    return entries.map(\.tab).filter { seen.insert($0).inserted }
  }

  var body: some View {
    ScrollViewReader { proxy in
      ScrollView {
        VStack(alignment: .leading, spacing: 22) {
          if entries.isEmpty {
            Text(L10n.PreferencesGeneral.sidebarSearchNoResults)
              .foregroundStyle(.secondary)
              .frame(maxWidth: .infinity, alignment: .leading)
          }
          ForEach(sections) { tab in
            let items = entries.filter { $0.tab == tab }
            WorkspaceSection(tab.title) {
              ForEach(items) { entry in
                if entry.id != items.first?.id { Divider() }
                row(entry).id(entry.id)
              }
            }
          }
        }
        .padding(.horizontal, 28)
        .padding(.vertical, 22)
      }
      .onChange(of: active) { if let id = $0 { proxy.scrollTo(id) } }
      .onChange(of: entries.first?.id) { if let id = $0 { proxy.scrollTo(id, anchor: .top) } }
    }
  }

  private func row(_ entry: PreferencesSearchEntry) -> some View {
    let fullPath = WorkspaceOptions.path(for: entry, includingPage: true)
    return Button { open(entry) } label: {
      HStack(spacing: 8) {
        Text(entry.title)
          .frame(maxWidth: .infinity, alignment: .leading)
          .lineLimit(2)
        let path = WorkspaceOptions.path(for: entry)
        if !path.isEmpty {
          Text(path)
            .font(.system(size: 12))
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.trailing)
            .lineLimit(2)
            .frame(maxWidth: 245, alignment: .trailing)
        }
        Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
      }
      .padding(.vertical, 9)
      .padding(.horizontal, 6)
      .frame(minHeight: 38)
      .background(.primary.opacity(active == entry.id || hovered == entry.id ? 0.07 : 0),
                  in: Radius.rect(Radius.controlXS))
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityLabel(entry.title)
    .accessibilityValue(fullPath)
    .help([entry.title, fullPath, entry.detail ?? ""]
      .filter { !$0.isEmpty }.joined(separator: "\n"))
    .onHover { hovering in hovered = hovering ? entry.id : nil }
  }
}

struct WorkspaceSection<Content: View>: View {
  let title: String
  @ViewBuilder let content: () -> Content

  init(_ title: String, @ViewBuilder content: @escaping () -> Content) {
    self.title = title
    self.content = content
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      Text(title).font(.system(size: 13, weight: .semibold)).accessibilityAddTraits(.isHeader)
      VStack(alignment: .leading, spacing: 0, content: content)
        .padding(.horizontal, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(nsColor: .controlBackgroundColor), in: Radius.rect(Radius.card))
        .overlay(Radius.rect(Radius.card).strokeBorder(.primary.opacity(0.06)).allowsHitTesting(false))
    }
  }
}
