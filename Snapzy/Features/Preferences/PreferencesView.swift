//
//  PreferencesView.swift
//  Snapzy
//
//  Root preferences window: NavigationSplitView with the tiled sidebar and grouped-form detail.
//

import SwiftUI

struct PreferencesView: View {
  @ObservedObject private var themeManager = ThemeManager.shared
  @ObservedObject private var navigationState = PreferencesNavigationState.shared
  @AppStorage(PreferencesKeys.useNewDesign) private var useNewDesign = false

  @State private var workspace = PreferencesWorkspace()

  private var showingList: Bool { useNewDesign && workspace.showingList }
  private var sidebarWidth: CGFloat { useNewDesign ? 224 : 220 }

  var body: some View {
    NavigationSplitView(columnVisibility: columnVisibilityBinding) {
      sidebar
        .modifier(SidebarToggleRemovalModifier())
        .navigationSplitViewColumnWidth(min: sidebarWidth, ideal: sidebarWidth, max: sidebarWidth)
    } detail: {
      detail
    }
    .navigationSplitViewStyle(.balanced)
    .background(NonCollapsibleSplitViewModifier())
    .background {
      if useNewDesign { PreferencesWindowLayout() }
    }
    .environment(\.usesWorkspaceLayout, useNewDesign)
    .onChange(of: useNewDesign) { _ in closeList() }
    .onChange(of: navigationState.selectedTab) { _ in closeList() }
    .onChange(of: navigationState.revealRequest) { if $0 != nil { closeList() } }
    .preferredColorScheme(themeManager.systemAppearance)
    .frame(
      minWidth: useNewDesign ? 744 : PreferencesWindowController.minimumContentSize.width,
      minHeight: PreferencesWindowController.minimumContentSize.height
    )
  }

  /// Lock column visibility to .all so the sidebar cannot be collapsed.
  private var columnVisibilityBinding: Binding<NavigationSplitViewVisibility> {
    Binding(
      get: { .all },
      set: { _ in }
    )
  }

  // MARK: - Sidebar

  @ViewBuilder
  private var sidebar: some View {
    if useNewDesign {
      PreferencesWorkspaceSidebar(
        selected: navigationState.selectedTab,
        query: $workspace.query,
        active: $workspace.active,
        entries: workspace.results,
        select: { tab in
          closeList()
          navigationState.select(tab)
        },
        open: open
      )
    } else {
      PreferencesSidebarView(navigationState: navigationState)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(L10n.PreferencesGeneral.sidebarAccessibilityLabel)
    }
  }

  private func closeList() {
    if workspace.showingList || !workspace.query.isEmpty { workspace = PreferencesWorkspace() }
  }

  private func open(_ entry: PreferencesSearchEntry) {
    closeList()
    navigationState.reveal(entry)
  }

  // MARK: - Detail

  private var detailBody: some View {
    ScrollViewReader { proxy in
      page
        .environment(\.preferencesHighlightedSetting, navigationState.highlightedSetting)
        .onChange(of: navigationState.revealRequest) { request in
          guard let request else { return }
          // Let the newly selected page lay out before scrolling into it.
          DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
            guard navigationState.revealRequest == request else { return }
            if request.scrolls {
              withAnimation(.easeInOut(duration: 0.25)) {
                proxy.scrollTo(request.title, anchor: .center)
              }
            }
            navigationState.didReveal(request)
          }
        }
    }
  }

  private var detail: some View {
    ZStack {
      // Keep drafts and the selected pane alive while browsing search results.
      detailBody
        .opacity(showingList ? 0 : 1)
        .accessibilityHidden(showingList)
        .allowsHitTesting(!showingList)
      if showingList {
        PreferencesOptionList(
          entries: workspace.entries(for: navigationState.selectedTab),
          active: workspace.active,
          open: open
        )
      }
    }
    .navigationTitle(useNewDesign ? workspace.title(for: navigationState.selectedTab) : navigationState.title)
    .navigationSplitViewColumnWidth(min: useNewDesign ? 510 : 480, ideal: 580)
    .toolbar {
      ToolbarItemGroup(placement: .navigation) {
        Button {
          closeList()
          navigationState.goBack()
        } label: {
          Image(systemName: "chevron.left")
        }
        .disabled(!navigationState.canGoBack)
        .help(L10n.PreferencesGeneral.navigationBack)
        .accessibilityLabel(L10n.PreferencesGeneral.navigationBack)
        .keyboardShortcut("[", modifiers: .command)

        Button {
          closeList()
          navigationState.goForward()
        } label: {
          Image(systemName: "chevron.right")
        }
        .disabled(!navigationState.canGoForward)
        .help(L10n.PreferencesGeneral.navigationForward)
        .accessibilityLabel(L10n.PreferencesGeneral.navigationForward)
        .keyboardShortcut("]", modifiers: .command)
      }

      if useNewDesign {
        ToolbarItem(placement: .primaryAction) {
          if showingList {
            Button(L10n.Common.done, action: closeList)
              .keyboardShortcut(.cancelAction)
          } else {
            Button { workspace.catalog = true } label: {
              Label(L10n.SettingsLayout.allOptions, systemImage: "list.bullet")
                .labelStyle(.titleAndIcon)
            }
            .help(L10n.SettingsLayout.allOptions)
          }
        }
      }
    }
  }

  private var page: some View {
    Group {
      switch navigationState.selectedTab {
      case .general:
        LazyView(GeneralSettingsView())
      case .menuBar:
        LazyView(MenuBarSettingsView())
      case .capture:
        LazyView(CaptureSettingsView())
      case .annotate:
        LazyView(AnnotateSettingsView())
      case .ai:
        LazyView(AISettingsView())
      case .translate:
        LazyView(TranslateSettingsView())
      case .quickAccess:
        LazyView(QuickAccessSettingsView())
      case .screenMemory:
        LazyView(ScreenMemorySettingsView())
      case .history:
        LazyView(HistorySettingsView())
      case .shortcuts:
        LazyView(ShortcutsSettingsView())
      case .automations:
        LazyView(AutomationsSettingsView())
      case .permissions:
        LazyView(PermissionsSettingsView())
      case .commandLine:
        LazyView(CommandLineSettingsView())
      case .cloud:
        LazyView(CloudSettingsView())
      case .advanced:
        LazyView(AdvancedSettingsView())
      case .about:
        LazyView(AboutSettingsView())
      }
    }
    .id(navigationState.selectedTab)
    .transition(.opacity)
    .animation(.easeOut(duration: 0.12), value: navigationState.selectedTab)
  }
}

// MARK: - Sidebar Toggle Modifier

private struct SidebarToggleRemovalModifier: ViewModifier {
  func body(content: Content) -> some View {
    if #available(macOS 14.0, *) {
      content.toolbar(removing: .sidebarToggle)
    } else {
      content
    }
  }
}

// MARK: - Non-Collapsible Split View Modifier

/// Enforces non-collapsible behavior on the underlying AppKit `NSSplitViewItem`
/// for the sidebar column, preventing collapsing via shortcuts (⌘⌥S),
/// divider dragging, or divider double-clicking.
private struct NonCollapsibleSplitViewModifier: NSViewRepresentable {
  func makeNSView(context: Context) -> NSView {
    let view = NSView()
    DispatchQueue.main.async {
      configure(from: view)
    }
    return view
  }

  func updateNSView(_ nsView: NSView, context: Context) {
    DispatchQueue.main.async {
      configure(from: nsView)
    }
  }

  private func configure(from view: NSView) {
    guard let window = view.window else { return }
    guard let splitView = window.contentView?.firstDescendant(ofType: NSSplitView.self),
          let splitViewController = splitView.delegate as? NSSplitViewController,
          let sidebarItem = splitViewController.splitViewItems.first else {
      return
    }

    if sidebarItem.canCollapse {
      sidebarItem.canCollapse = false
    }
    if sidebarItem.isCollapsed {
      sidebarItem.isCollapsed = false
    }
  }
}

#Preview {
  PreferencesView()
}
