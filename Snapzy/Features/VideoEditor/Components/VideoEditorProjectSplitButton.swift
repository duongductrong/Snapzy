//
//  VideoEditorProjectSplitButton.swift
//  Snapzy
//
//  Bottom-bar split button for `.snapzy` projects: a text segment that saves the project and a
//  chevron segment with the rest (open, Save As). Text-first on purpose — the bar's other
//  actions are words, so the project action reads as a peer of Convert / Export.
//

import AppKit
import SwiftUI

struct VideoEditorProjectSplitButton: View {
  let sessionRestoreFailed: Bool
  let hasUnsavedChanges: Bool
  let isExporting: Bool
  @ObservedObject var projectContext: VideoEditorProjectContext
  var onSaveProject: () -> Void
  var onSaveProjectAs: () -> Void
  var onOpenProjectOrVideo: () -> Void

  @State private var hoveredSegment: Segment?
  @State private var isMenuOpen = false
  @State private var menuAnchor = ProjectSplitMenuAnchor()

  private enum Segment { case save, menu }

  private var isProject: Bool { projectContext.hasProjectPackage }
  /// A project whose timeline did not restore cleanly can only be saved as a new copy.
  private var isInPlaceLocked: Bool { isProject && sessionRestoreFailed }
  private var showsUnsavedDot: Bool {
    isProject && hasUnsavedChanges && !projectContext.showsJustSavedBadge
  }

  var body: some View {
    HStack(spacing: 0) {
      Button(action: isInPlaceLocked ? onSaveProjectAs : onSaveProject) {
        HStack(spacing: 6) {
          Text(projectContext.showsJustSavedBadge ? L10n.VideoEditor.projectToolbarSaved : L10n.VideoEditor.projectToolbarSave)
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
          if showsUnsavedDot {
            Circle()
              .fill(Color.accentColor)
              .frame(width: 5, height: 5)
          }
        }
        .padding(.leading, 14)
        .padding(.trailing, 10)
        .frame(maxHeight: .infinity)
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .onHover { hoveredSegment = $0 ? .save : (hoveredSegment == .save ? nil : hoveredSegment) }
      .help(saveHelp)

      Rectangle()
        .fill(Color.primary.opacity(0.16))
        .frame(width: 1, height: 14)

      Button(action: presentMenu) {
        Image(systemName: "chevron.down")
          .font(.system(size: 9, weight: .bold))
          .opacity(0.7)
          .padding(.leading, 9)
          .padding(.trailing, 12)
          .frame(maxHeight: .infinity)
          .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .background(ProjectSplitMenuAnchorView(anchor: $menuAnchor))
      .onHover { hoveredSegment = $0 ? .menu : (hoveredSegment == .menu ? nil : hoveredSegment) }
      .help(L10n.VideoEditor.projectToolbarOpen)
    }
    .font(.system(size: 12, weight: .medium))
    .foregroundStyle(projectContext.showsJustSavedBadge ? Color.secondary : Color.primary)
    .fixedSize(horizontal: true, vertical: false)
    .frame(height: 28)
    .liquidGlassChrome(
      shape: Capsule(),
      isVisible: true,
      isActive: hoveredSegment != nil || isMenuOpen
    )
    .animation(LiquidGlassTokens.hoverSpring, value: hoveredSegment)
    .disabled(isExporting || projectContext.isSavingProject)
  }

  private var saveHelp: String {
    if isInPlaceLocked {
      return L10n.VideoEditor.projectRestoreFailedMessage
    }
    return isProject
      ? "\(L10n.VideoEditor.projectMenuSave) (⌘S)"
      : "\(L10n.VideoEditor.projectMenuSaveEllipsis) (⇧⌘S)"
  }

  private func presentMenu() {
    guard let view = menuAnchor.view else { return }
    let menu = NSMenu()
    menu.autoenablesItems = false

    let open = ClosureMenuItem(title: L10n.VideoEditor.projectMenuOpenOrVideo, keyEquivalent: "o") {
      onOpenProjectOrVideo()
    }
    open.keyEquivalentModifierMask = [.command]
    menu.addItem(open)

    if isProject {
      menu.addItem(.separator())
      let saveAs = ClosureMenuItem(title: L10n.VideoEditor.projectMenuSaveAs, keyEquivalent: "s") {
        onSaveProjectAs()
      }
      saveAs.keyEquivalentModifierMask = [.command, .shift]
      menu.addItem(saveAs)
    }

    isMenuOpen = true
    // AppKit flips the menu above the chevron when the screen edge leaves no room below.
    let origin = NSPoint(x: 0, y: view.isFlipped ? view.bounds.height + 4 : -4)
    menu.popUp(positioning: nil, at: origin, in: view)
    isMenuOpen = false
  }
}

// MARK: - Menu Anchor

private struct ProjectSplitMenuAnchor {
  weak var view: NSView?
}

/// Hands SwiftUI's backing `NSView` to `presentMenu` so the menu pops from the chevron.
private struct ProjectSplitMenuAnchorView: NSViewRepresentable {
  @Binding var anchor: ProjectSplitMenuAnchor

  func makeNSView(context _: Context) -> NSView {
    let view = NSView()
    DispatchQueue.main.async { anchor.view = view }
    return view
  }

  func updateNSView(_ nsView: NSView, context _: Context) {
    guard anchor.view !== nsView else { return }
    DispatchQueue.main.async { anchor.view = nsView }
  }
}
