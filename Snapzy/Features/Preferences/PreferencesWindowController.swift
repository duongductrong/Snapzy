//
//  PreferencesWindowController.swift
//  Snapzy
//
//  Dedicated window controller for Preferences/Settings window.
//  Directly manages NSWindow lifecycle, size constraints, and activation policy (.regular ↔ .accessory).
//

import AppKit
import Combine
import SwiftUI

@MainActor
final class PreferencesWindowController: NSObject, NSWindowDelegate {
  static let shared = PreferencesWindowController()

  private(set) var window: NSWindow?
  private var themeObserver: AnyCancellable?

  var isVisible: Bool { window?.isVisible ?? false }

  /// Default content size: wide enough for sidebar and grouped form cards,
  /// tall enough for long panes without excessive initial scrolling.
  static let defaultContentSize = CGSize(width: 800, height: 620)
  static let workspaceSize = CGSize(width: 964, height: 692)

  /// Minimum window size to prevent label truncation.
  static let minimumContentSize = CGSize(width: 700, height: 520)

  private var didElevateActivationPolicy = false

  override private init() {
    super.init()
  }

  /// Presents the Preferences window, optionally navigating directly to a specific tab.
  func show(tab: PreferencesTab? = nil) {
    if let tab {
      PreferencesNavigationState.shared.select(tab)
    }

    // Elevate to regular app so Snapzy appears in the top-left menu bar and takes key focus
    // Another window (the automation canvas) may have dropped the policy while ours was hidden.
    if !didElevateActivationPolicy || NSApp.activationPolicy() != .regular {
      NSApp.setActivationPolicy(.regular)
      didElevateActivationPolicy = true
      DiagnosticLogger.shared.log(.debug, .ui, "Activation policy elevated for preferences window")
    }

    NSApp.activate(ignoringOtherApps: true)

    let window = self.window ?? makeWindow()
    self.window = window

    if !window.isVisible {
      window.center()
    }
    window.makeKeyAndOrderFront(nil)
    configureNonCollapsibleSidebar()
  }

  /// Closes the Preferences window.
  func close() {
    window?.performClose(nil)
  }

  /// Ensures the underlying AppKit split view item for the sidebar cannot be collapsed.
  private func configureNonCollapsibleSidebar() {
    DispatchQueue.main.async { [weak self] in
      guard let window = self?.window,
            let splitView = window.contentView?.firstDescendant(ofType: NSSplitView.self),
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

  private func makeWindow() -> NSWindow {
    let modern = UserDefaults.standard.bool(forKey: PreferencesKeys.useNewDesign)
    let created = NSWindow(
      contentRect: NSRect(origin: .zero, size: modern ? Self.workspaceSize : Self.defaultContentSize),
      styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
      backing: .buffered,
      defer: false
    )
    created.title = PreferencesNavigationState.shared.selectedTab.title
    created.delegate = self
    created.isReleasedWhenClosed = false
    created.level = .normal
    created.collectionBehavior = [.managed, .participatesInCycle, .fullScreenAuxiliary]
    created.contentMinSize = Self.minimumContentSize

    // Let the sidebar material run the full height under the titlebar behind the traffic lights
    created.titlebarAppearsTransparent = true

    // Sync appearance and background with current theme
    created.appearance = ThemeManager.shared.nsAppearance
    created.backgroundColor = WindowSurfacePalette.backgroundColor(for: ThemeManager.shared.preferredAppearance)

    let rootView = PreferencesView()
    created.contentView = NSHostingView(rootView: rootView)

    setupThemeObserver(for: created)

    return created
  }

  private func setupThemeObserver(for window: NSWindow) {
    themeObserver = ThemeManager.shared.objectWillChange
      .receive(on: RunLoop.main)
      .sink { [weak window] _ in
        guard let window else { return }
        window.appearance = ThemeManager.shared.nsAppearance
        window.backgroundColor = WindowSurfacePalette.backgroundColor(for: ThemeManager.shared.preferredAppearance)
      }
  }

  // MARK: - NSWindowDelegate

  func windowWillClose(_ notification: Notification) {
    // Check if any visible normal windows remain
    let visibleWindows = NSApp.windows.filter { win in
      win.isVisible &&
      win !== self.window &&
      win.className != "NSStatusBarWindow" &&
      win.level == .normal
    }

    // If no normal windows remain, revert back to accessory (menu bar only) mode
    if visibleWindows.isEmpty && didElevateActivationPolicy {
      NSApp.setActivationPolicy(.accessory)
      didElevateActivationPolicy = false
      DiagnosticLogger.shared.log(.debug, .ui, "Activation policy restored to accessory after preferences closed")
    }

    // A closed (ordered-out) window keeps its NSHostingView alive, and SwiftUI does not
    // fire onDisappear/cancel `.task` for it — so looping work such as the animated
    // CaptureSettingsPreview kept rendering off-screen (~20–35% CPU while idle).
    // Tear the hierarchy down; `show()` rebuilds it on demand.
    guard let closingWindow = notification.object as? NSWindow, closingWindow === window else { return }
    DispatchQueue.main.async { [weak self] in
      guard let self, self.window === closingWindow, !closingWindow.isVisible else { return }
      closingWindow.contentView = nil
      closingWindow.delegate = nil
      self.themeObserver = nil
      self.window = nil
    }
  }
}
