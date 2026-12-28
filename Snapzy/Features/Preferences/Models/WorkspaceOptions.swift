//
//  WorkspaceOptions.swift
//  Snapzy
//

import Foundation

/// Keep the same localized, searchable settings as the classic sidebar. Only destinations
/// that move in the new layout and controls added by it belong here.
enum WorkspaceOptions {
  private static let options: [PreferencesSearchEntry] = {
    let updates = L10n.PreferencesGeneral.updatesSection
    var entries = PreferencesSearchEntry.catalog().map { entry -> PreferencesSearchEntry in
      if entry.tab == .general, entry.section == updates {
        return PreferencesSearchEntry(.about, section: updates, title: entry.title, detail: entry.detail,
                                      keywords: entry.keywords, anchored: entry.anchored)
      }
      func anchor() -> PreferencesSearchEntry {
        PreferencesSearchEntry(entry.tab, section: entry.section, title: entry.title, detail: entry.detail,
                               keywords: entry.keywords)
      }
      if entry.tab == .menuBar {
        if let kind = MenuBarItemKind.allCases.first(where: { $0.settingsTitle == entry.title }) {
          return anchor().inPane(kind.rawValue)
        }
        return anchor()
      }
      guard let section = entry.section else { return entry }
      switch entry.tab {
      case .permissions:
        let required = [L10n.Onboarding.screenRecording, L10n.Onboarding.saveFolder]
        guard entry.title != L10n.Onboarding.refreshStatus else { return entry }
        let heading = required.contains(entry.title) ? L10n.SettingsLayout.requiredRights : L10n.SettingsLayout.optionalRights
        return PreferencesSearchEntry(.permissions, section: heading, title: entry.title, detail: entry.detail,
                                      keywords: entry.keywords)
      case .quickAccess:
        let swipeOptions = [L10n.PreferencesQuickAccess.twoFingerSwipeTitle,
                            L10n.PreferencesQuickAccess.swipeTowardEdgeCollapsesTitle,
                            L10n.PreferencesQuickAccess.swipeSensitivityTitle]
        let pane = swipeOptions.contains(entry.title) ? QuickAccessPane.swipe : .matching(section)
        return entry.inPane(pane.rawValue)
      case .shortcuts:
        return anchor().inPane(ShortcutPane.matching(section).rawValue)
      default: break
      }
      return entry
    }
    let layout = L10n.SettingsLayout.menuLayout
    let keys = L10n.SettingsLayout.shortcutSection
    let additions: [PreferencesSearchEntry] = [
      .init(.general, section: updates, title: L10n.SettingsLayout.installed,
            keywords: ["version", "build", "stable", "beta"]),
      .init(.menuBar, section: layout, title: layout,
            keywords: ["compact", "full", "custom", "kompakt", "vollständig", "menu"]),
      .init(.menuBar, section: layout, title: L10n.SettingsLayout.visible, keywords: ["count", "capture"]),
      .init(.menuBar, section: layout, title: L10n.SettingsLayout.order, keywords: ["favorites", "custom"]),
      .init(.menuBar, section: layout, title: L10n.PreferencesMenuBar.showItemIconsTitle, keywords: ["symbols"]),
      .init(.menuBar, section: keys, title: L10n.PreferencesShortcuts.enableShortcutsTitle, keywords: ["hotkeys"]),
      .init(.menuBar, section: keys, title: L10n.SettingsLayout.assignments, keywords: ["keys", "shortcuts"]),
      .init(.quickAccess, section: L10n.PreferencesQuickAccess.optimizePresetsSection,
            title: L10n.PreferencesQuickAccess.optimizePresetsSection, keywords: ["optimize", "compress"],
            anchored: false).inPane(QuickAccessPane.actions.rawValue),
      .init(.annotate, section: L10n.PreferencesAnnotate.toolsSection, title: L10n.SettingsLayout.toolbar,
            keywords: ["favorites", "customize", "werkzeugleiste"]),
      .init(.automations, section: nil, title: L10n.Automations.pageAutomations,
            keywords: ["default", "workflow", "capture"], anchored: false).inPane("automations"),
      .init(.automations, section: nil, title: L10n.Automations.pageActivity,
            keywords: ["log", "history"], anchored: false).inPane("activity"),
    ]
    entries.insert(contentsOf: additions, at: 0)
    var seen = Set<String>()
    return entries.filter { seen.insert($0.id).inserted }
  }()

  private static let engine = PreferencesSearchEngine(
    entries: PreferencesTab.allCases.map { PreferencesSearchEntry(page: $0) } + options
  )

  static func forPage(_ tab: PreferencesTab) -> [PreferencesSearchEntry] {
    options.filter { $0.tab == tab }
  }

  static func results(for query: String) -> [PreferencesSearchEntry] {
    engine.groupedSearch(query).flatMap { group -> [PreferencesSearchEntry] in
      if group.settings.isEmpty, let page = group.pageResult { return [page.entry] }
      return group.settings.map(\.entry)
    }
  }

  /// The page is already the section header on screen. Include it when reading
  /// a result in isolation, for example in VoiceOver or a tooltip.
  static func path(for entry: PreferencesSearchEntry, includingPage: Bool = false) -> String {
    var parts = includingPage && !entry.isPage ? [entry.tab.title] : []
    if entry.tab == .capture, let pane = entry.pane.flatMap(CaptureSettingsPane.init(rawValue:)) {
      parts.append(pane.title)
    }
    if entry.tab == .quickAccess, let pane = entry.pane.flatMap(QuickAccessPane.init(rawValue:)) {
      parts.append(pane.title)
    }
    if entry.tab == .shortcuts, let pane = entry.pane.flatMap(ShortcutPane.init(rawValue:)) {
      parts.append(pane.title)
    }
    if let section = entry.section, section != parts.last, section != entry.title {
      parts.append(section)
    }
    return parts.joined(separator: " › ")
  }
}

enum QuickAccessPane: String, CaseIterable {
  case actions, appearance, behaviour, swipe

  var title: String {
    switch self {
    case .actions: L10n.SettingsLayout.qaActions
    case .appearance: L10n.PreferencesQuickAccess.appearanceSection
    case .behaviour: L10n.SettingsLayout.qaBehaviour
    case .swipe: L10n.SettingsLayout.qaSwipe
    }
  }

  static func matching(_ section: String) -> Self {
    switch section {
    case L10n.PreferencesQuickAccess.positionSection, L10n.PreferencesQuickAccess.appearanceSection: .appearance
    case L10n.PreferencesQuickAccess.behaviorsSection: .behaviour
    case L10n.PreferencesQuickAccess.swipeActionsSection: .swipe
    default: .actions
    }
  }
}

enum ShortcutPane: String, CaseIterable {
  case capture, recording, tools, editor

  var title: String {
    switch self {
    case .capture: L10n.ShortcutOverlay.captureSection
    case .recording: L10n.PreferencesShortcuts.recordingPage
    case .tools: L10n.SettingsLayout.tools
    case .editor: L10n.SettingsLayout.editor
    }
  }

  static func matching(_ section: String) -> Self {
    switch section {
    case L10n.ShortcutOverlay.captureSection: .capture
    case L10n.PreferencesShortcuts.recordingPage: .recording
    case L10n.ShortcutOverlay.annotateActions, L10n.ShortcutOverlay.annotateToolKeys: .editor
    default: .tools
    }
  }
}
