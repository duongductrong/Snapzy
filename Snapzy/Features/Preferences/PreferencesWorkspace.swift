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

extension Color {
  static let preferencesRail = Color(nsColor: NSColor(name: nil) { appearance in
    let dark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
    return dark ? NSColor(white: 0.145, alpha: 1)
      : NSColor(srgbRed: 0.937, green: 0.942, blue: 0.956, alpha: 1)
  })
  static let preferencesPage = Color(nsColor: NSColor(name: nil) { appearance in
    let dark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
    return NSColor(white: dark ? 0.117 : 1, alpha: 1)
  })
  static let preferencesCard = Color(nsColor: NSColor(name: nil) { appearance in
    let dark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
    return dark ? NSColor(white: 0.165, alpha: 1)
      : NSColor(srgbRed: 0.96, green: 0.96, blue: 0.97, alpha: 1)
  })
}

struct PreferencesWorkspace<Page: View>: View {
  @ObservedObject var navigation: PreferencesNavigationState
  @ViewBuilder let page: () -> Page
  @State private var query = ""
  @State private var catalog = false
  @State private var active: String?
  @State private var results: [PreferencesSearchEntry] = []

  private var searching: Bool { !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
  private var showingList: Bool { catalog || searching }
  private var tab: PreferencesTab { navigation.selectedTab }
  private var title: String {
    if searching { return L10n.SettingsLayout.results }
    if catalog { return "\(tab.title) · \(L10n.Common.options)" }
    return tab.title
  }

  var body: some View {
    HStack(spacing: 0) {
      PreferencesWorkspaceSidebar(
        selected: tab, query: $query, active: $active, entries: results,
        select: { tab in
          closeList()
          navigation.select(tab)
        },
        open: open
      )
      Divider()
      VStack(spacing: 0) {
        header
        Divider()
        ZStack {
          // Keep the underlying form alive while searching. In particular, a cloud
          // credential draft or a selected capture pane must survive dismissing search.
          page()
            .opacity(showingList ? 0 : 1)
            .accessibilityHidden(showingList)
            .allowsHitTesting(!showingList)
          if showingList {
            PreferencesOptionList(
              entries: searching ? results : WorkspaceOptions.forPage(tab),
              active: active, open: open
            )
          }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
      }
      .frame(minWidth: 510)
      .background(Color.preferencesPage)
    }
    .background(Color.preferencesPage)
    .environment(\.usesWorkspaceLayout, true)
    .frame(minWidth: 744, idealWidth: 964, minHeight: 520, idealHeight: 692)
    .ignoresSafeArea(.container, edges: .top)
    .background(PreferencesWindowLayout(title: title))
    .onChange(of: query) { value in
      active = nil
      results = searching ? WorkspaceOptions.results(for: value) : []
      if searching { catalog = false }
    }
    .onChange(of: tab) { _ in closeList() }
    .onChange(of: navigation.revealRequest) { if $0 != nil { closeList() } }
  }

  private var header: some View {
    HStack(spacing: 4) {
      Button {
        closeList()
        navigation.goBack()
      } label: {
        Image(systemName: "chevron.left").frame(width: 26, height: 28)
      }
      .disabled(!navigation.canGoBack)
      .help(L10n.PreferencesGeneral.navigationBack)
      .accessibilityLabel(L10n.PreferencesGeneral.navigationBack)
      .keyboardShortcut("[", modifiers: .command)
      Button {
        closeList()
        navigation.goForward()
      } label: {
        Image(systemName: "chevron.right").frame(width: 26, height: 28)
      }
      .disabled(!navigation.canGoForward)
      .help(L10n.PreferencesGeneral.navigationForward)
      .accessibilityLabel(L10n.PreferencesGeneral.navigationForward)
      .keyboardShortcut("]", modifiers: .command)
      Text(title).font(.system(size: 17, weight: .semibold)).lineLimit(1)
        .padding(.leading, 10)
        .accessibilityAddTraits(.isHeader)
      Spacer()
      if showingList {
        Button(L10n.Common.done, action: closeList)
          .buttonStyle(.bordered)
          .keyboardShortcut(.cancelAction)
      } else {
        Button { catalog = true } label: {
          Label(L10n.SettingsLayout.allOptions, systemImage: "list.bullet")
        }
        .foregroundStyle(Color.accentColor)
        .fixedSize()
      }
    }
    .buttonStyle(.plain)
    .padding(.leading, 16)
    .padding(.trailing, 28)
    .frame(height: 54)
  }

  private func closeList() {
    query = ""
    active = nil
    catalog = false
  }

  private func open(_ entry: PreferencesSearchEntry) {
    closeList()
    navigation.reveal(entry)
  }
}

private struct PreferencesOptionList: View {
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
        .background(Color.preferencesCard, in: Radius.rect(Radius.controlM))
        .overlay(Radius.rect(Radius.controlM).strokeBorder(.primary.opacity(0.06)).allowsHitTesting(false))
    }
  }
}
