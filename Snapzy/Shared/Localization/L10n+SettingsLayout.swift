//
//  L10n+SettingsLayout.swift
//  Snapzy
//

import Foundation

extension L10n {
  nonisolated enum SettingsLayout {
    static let title = string(
      "preferences-general.layout.title",
      defaultValue: "New Design",
      comment: "Preferences and menu bar, New Design"
    )
    static let overview = string(
      "preferences-general.layout.overview",
      defaultValue: "Switch the editor, settings and menu bar together. You can switch back at any time.",
      comment: "Preferences and menu bar, Switch the editor, settings and menu bar together. You can switch back at any time."
    )
    static let workspace = string(
      "preferences-general.layout.workspace",
      defaultValue: "Workspace",
      comment: "Preferences and menu bar, Workspace"
    )
    static let workflow = string(
      "preferences-general.layout.workflow",
      defaultValue: "Workflow",
      comment: "Preferences and menu bar, Workflow"
    )
    static let system = string(
      "preferences-general.layout.system",
      defaultValue: "System",
      comment: "Preferences and menu bar, System"
    )
    static let about = string(
      "preferences-general.layout.about",
      defaultValue: "About Snapzy",
      comment: "Preferences and menu bar, About Snapzy"
    )
    static let allOptions = string(
      "preferences-general.layout.all-options",
      defaultValue: "All options",
      comment: "Preferences and menu bar, All options"
    )
    static let results = string(
      "preferences-general.layout.results",
      defaultValue: "Search results",
      comment: "Preferences and menu bar, Search results"
    )
    static let installed = string(
      "preferences-general.layout.installed",
      defaultValue: "Installed version",
      comment: "Preferences and menu bar, Installed version"
    )
    static let menuLayout = string(
      "preferences-general.layout.menu-layout",
      defaultValue: "Menu layout",
      comment: "Preferences and menu bar, Menu layout"
    )
    static let compact = string(
      "preferences-general.layout.compact",
      defaultValue: "Compact",
      comment: "Preferences and menu bar, Compact"
    )
    static let full = string(
      "preferences-general.layout.full",
      defaultValue: "Full",
      comment: "Preferences and menu bar, Full"
    )
    static let compactHint = string(
      "preferences-general.layout.compact-hint",
      defaultValue: "Choose how many captures to keep at the top. Find the rest in More Captures.",
      comment: "Preferences and menu bar, Choose how many captures to keep at the top. Find the rest in More Captures."
    )
    static let fullHint = string(
      "preferences-general.layout.full-hint",
      defaultValue: "Show all captures in their original order and list tools directly in the menu.",
      comment: "Preferences and menu bar, Show all captures in their original order and list tools directly in the menu."
    )
    static let customHint = string(
      "preferences-general.layout.custom-hint",
      defaultValue: "Choose and reorder your favorites. The rest stay in More Captures.",
      comment: "Preferences and menu bar, Choose and reorder your favorites. The rest stay in More Captures."
    )
    static let moreCaptures = string(
      "preferences-general.layout.more-captures",
      defaultValue: "More Captures",
      comment: "Preferences and menu bar, More Captures"
    )
    static let moreTools = string(
      "preferences-general.layout.more-tools",
      defaultValue: "More Tools",
      comment: "Preferences and menu bar, More Tools"
    )
    static let visible = string(
      "preferences-general.layout.visible",
      defaultValue: "Visible captures",
      comment: "Preferences and menu bar, Visible captures"
    )
    static let order = string(
      "preferences-general.layout.order",
      defaultValue: "Capture order",
      comment: "Preferences and menu bar, Capture order"
    )
    static let tryMenu = string(
      "preferences-general.layout.try-menu",
      defaultValue: "Try the menu",
      comment: "Preferences and menu bar, Try the menu"
    )
    static let activeOnly = string(
      "preferences-general.layout.active-only",
      defaultValue: "Only enabled shortcuts appear in the menu.",
      comment: "Preferences and menu bar, Only enabled shortcuts appear in the menu."
    )
    static let noneActive = string(
      "preferences-general.layout.none-active",
      defaultValue: "No capture shortcuts are enabled. Turn them on under Shortcuts.",
      comment: "Preferences and menu bar, No capture shortcuts are enabled. Turn them on under Shortcuts."
    )
    static let assignments = string(
      "preferences-general.layout.assignments",
      defaultValue: "Key assignments",
      comment: "Preferences and menu bar, Key assignments"
    )
    static let moreItems = string(
      "preferences-general.layout.more-items",
      defaultValue: "Other menu items",
      comment: "Preferences and menu bar, Other menu items"
    )
    static let preview = string(
      "preferences-general.layout.preview",
      defaultValue: "Preview",
      comment: "Preferences and menu bar, Preview"
    )
    static let toolbar = string(
      "preferences-general.layout.toolbar",
      defaultValue: "Toolbar",
      comment: "Preferences and menu bar, Toolbar"
    )
    static let openEditor = string(
      "preferences-general.layout.open-editor",
      defaultValue: "Open editor",
      comment: "Preferences and menu bar, Open editor"
    )
    static let showExample = string(
      "preferences-general.layout.show-example",
      defaultValue: "Show example",
      comment: "Preferences and menu bar, Show example"
    )
    static let seeMenu = string(
      "preferences-general.layout.see-menu",
      defaultValue: "See in menu",
      comment: "Preferences and menu bar, See in menu"
    )
    static let contributors = string(
      "preferences-general.layout.contributors",
      defaultValue: "Contributors",
      comment: "Preferences and menu bar, Contributors"
    )
    static let toolbarHint = string(
      "preferences-general.layout.toolbar-hint",
      defaultValue: "Other tools stay in the More menu.",
      comment: "Preferences and menu bar, Other tools stay in the More menu."
    )
    static let shortcutSection = string(
      "preferences-general.layout.shortcut-section",
      defaultValue: "Keyboard shortcuts",
      comment: "Preferences and menu bar, Keyboard shortcuts"
    )
    static let qaActions = string(
      "preferences-general.layout.qa-actions",
      defaultValue: "Actions",
      comment: "Preferences and menu bar, Actions"
    )
    static let qaBehaviour = string(
      "preferences-general.layout.qa-behaviour",
      defaultValue: "Behavior",
      comment: "Preferences and menu bar, Behavior"
    )
    static let qaSwipe = string(
      "preferences-general.layout.qa-swipe",
      defaultValue: "Swipe",
      comment: "Preferences and menu bar, Swipe"
    )
    static let tools = string(
      "preferences-general.layout.tools",
      defaultValue: "Tools",
      comment: "Preferences and menu bar, Tools"
    )
    static let editor = string(
      "preferences-general.layout.editor",
      defaultValue: "Editor",
      comment: "Preferences and menu bar, Editor"
    )
    static let less = string(
      "preferences-general.layout.less",
      defaultValue: "Fewer captures",
      comment: "Preferences and menu bar, Fewer captures"
    )
    static let more = string(
      "preferences-general.layout.more",
      defaultValue: "More visible captures",
      comment: "Preferences and menu bar, More visible captures"
    )
    static let aboutText = string(
      "preferences-general.layout.about-text",
      defaultValue: "Screenshots and screen recording for macOS",
      comment: "Preferences and menu bar, Screenshots and screen recording for macOS"
    )
    static let closePreview = string(
      "preferences-general.layout.close-preview",
      defaultValue: "Close preview",
      comment: "Preferences and menu bar, Close preview"
    )
    static let simpleActions = string(
      "preferences-general.layout.simple-actions",
      defaultValue: "Simple actions",
      comment: "Preferences and menu bar, Simple actions"
    )
    static let windowBehaviour = string(
      "preferences-general.layout.window-behaviour",
      defaultValue: "Window behavior",
      comment: "Preferences and menu bar, Window behavior"
    )
    static let disabledKeys = string(
      "preferences-general.layout.disabled-keys",
      defaultValue: "Global shortcuts are off. Your assignments are saved.",
      comment: "Preferences and menu bar, Global shortcuts are off. Your assignments are saved."
    )
    static let favorites = string(
      "preferences-general.layout.favorites",
      defaultValue: "Favorites",
      comment: "Preferences and menu bar, Favorites"
    )
    static let resetLayout = string(
      "preferences-general.layout.reset-layout",
      defaultValue: "Reset menu layout",
      comment: "Preferences and menu bar, Reset menu layout"
    )
    static let related = string(
      "preferences-general.layout.related",
      defaultValue: "Related settings",
      comment: "Preferences and menu bar, Related settings"
    )
    static let confirmRequired = string(
      "preferences-general.layout.confirm-required",
      defaultValue: "Requires confirmation.",
      comment: "Preferences and menu bar, Requires confirmation."
    )
    static let activateCustom = string(
      "preferences-general.layout.activate-custom",
      defaultValue: "Use Custom",
      comment: "Preferences and menu bar, Use Custom"
    )
    static let customInactive = string(
      "preferences-general.layout.custom-inactive",
      defaultValue: "These favorites are used in Custom mode.",
      comment: "Preferences and menu bar, These favorites are used in Custom mode."
    )
    static let otherItemsHint = string(
      "preferences-general.layout.other-items-hint",
      defaultValue: "Reorder tools and choose which items to include in both designs.",
      comment: "Preferences and menu bar, Reorder tools and choose which items to include in both designs."
    )
    static let requiredRights = string(
      "preferences-general.layout.required-rights",
      defaultValue: "Required for capture and saving",
      comment: "Preferences and menu bar, Required for capture and saving"
    )
    static let optionalRights = string(
      "preferences-general.layout.optional-rights",
      defaultValue: "Optional permissions",
      comment: "Preferences and menu bar, Optional permissions"
    )
    static let screenPermission = string(
      "preferences-general.layout.screen-permission",
      defaultValue: "Capture screenshots and recordings.",
      comment: "Preferences and menu bar, Capture screenshots and recordings."
    )
    static let savePermission = string(
      "preferences-general.layout.save-permission",
      defaultValue: "Save captures to the selected folder.",
      comment: "Preferences and menu bar, Save captures to the selected folder."
    )
    static let permissionsNote = string(
      "preferences-general.layout.permissions-note",
      defaultValue: "macOS manages these permissions. Refresh the status after changes. If needed, restart Snapzy.",
      comment: "Preferences and menu bar, macOS manages these permissions. Refresh the status after changes. If needed, restart Snapzy."
    )
    static let clearSearch = string(
      "preferences-general.layout.clear-search",
      defaultValue: "Clear search",
      comment: "Preferences and menu bar, Clear search"
    )
  }
}
