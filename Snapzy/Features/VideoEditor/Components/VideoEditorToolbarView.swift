//
//  VideoEditorToolbarView.swift
//  Snapzy
//
//  Top toolbar for video editor with undo/redo, filename, and save actions
//

import AppKit
import SwiftUI

private enum VideoEditorToolbarSection: Hashable {
  case left
  case right
}

private struct VideoEditorToolbarSectionWidthKey: PreferenceKey {
  static var defaultValue: [VideoEditorToolbarSection: CGFloat] = [:]

  static func reduce(
    value: inout [VideoEditorToolbarSection: CGFloat],
    nextValue: () -> [VideoEditorToolbarSection: CGFloat]
  ) {
    value.merge(nextValue(), uniquingKeysWith: { _, next in next })
  }
}

private extension View {
  func measureVideoEditorToolbarWidth(for section: VideoEditorToolbarSection) -> some View {
    background(
      GeometryReader { proxy in
        Color.clear.preference(
          key: VideoEditorToolbarSectionWidthKey.self,
          value: [section: proxy.size.width]
        )
      }
    )
  }
}

/// Top toolbar for video editor window
struct VideoEditorToolbarView: View {
  let state: VideoEditorState
  var isAuthoringLocked = false
  var aiChrome = VideoEditorAgentController.Chrome()
  var aiLayout = VideoEditorAILayout.defaultValue
  var projectContext: VideoEditorProjectContext?

  var body: some View {
    VideoEditorObserving(state, read: VideoEditorToolbarContent.Inputs.init) { inputs in
      VideoEditorToolbarContent(
        state: state,
        inputs: inputs,
        isAuthoringLocked: isAuthoringLocked,
        aiChrome: aiChrome,
        aiLayout: aiLayout,
        projectContext: projectContext
      )
      .equatable()
    }
  }
}

/// The toolbar itself, re-rendered only when something it shows changes.
private struct VideoEditorToolbarContent: View, Equatable {
  @MainActor
  struct Inputs: Equatable {
    let canUndo: Bool
    let canRedo: Bool
    let isLeftSidebarVisible: Bool
    let isVideoInfoSidebarVisible: Bool
    let isRenamingFile: Bool
    let filename: String

    init(state: VideoEditorState) {
      canUndo = state.canUndo
      canRedo = state.canRedo
      isLeftSidebarVisible = state.isLeftSidebarVisible
      isVideoInfoSidebarVisible = state.isVideoInfoSidebarVisible
      isRenamingFile = state.isRenamingFile
      filename = state.filename
    }
  }

  static func == (lhs: Self, rhs: Self) -> Bool {
    lhs.state === rhs.state && lhs.inputs == rhs.inputs && lhs.isAuthoringLocked == rhs.isAuthoringLocked
      && lhs.aiChrome == rhs.aiChrome && lhs.aiLayout == rhs.aiLayout && lhs.projectContext === rhs.projectContext
  }

  let state: VideoEditorState
  let inputs: Inputs
  /// Not observed: the toolbar follows `aiChrome`, so typing in the prompt doesn't re-render it.
  private let agent: VideoEditorAgentController

  /// A run holds the timeline: everything but the AI toggle stands down.
  var isAuthoringLocked: Bool
  var aiChrome: VideoEditorAgentController.Chrome
  /// The toggle belongs to the sidebar; the dock has its own orb over the player.
  var aiLayout: VideoEditorAILayout
  private static let emptyProjectContext = VideoEditorProjectContext()

  @ObservedObject private var projectContext: VideoEditorProjectContext

  init(
    state: VideoEditorState,
    inputs: Inputs,
    isAuthoringLocked: Bool,
    aiChrome: VideoEditorAgentController.Chrome,
    aiLayout: VideoEditorAILayout,
    projectContext: VideoEditorProjectContext?
  ) {
    self.state = state
    self.inputs = inputs
    self.isAuthoringLocked = isAuthoringLocked
    self.aiChrome = aiChrome
    self.aiLayout = aiLayout
    self.projectContext = projectContext ?? Self.emptyProjectContext
    agent = state.agent
  }

  @ObservedObject private var shortcuts = VideoEditorShortcutManager.shared

  @State private var editingFilename: String = ""
  @State private var renameError: String?
  @State private var leftSectionWidth: CGFloat = 0
  @State private var rightSectionWidth: CGFloat = 0
  @FocusState private var isFilenameFieldFocused: Bool

  var body: some View {
    HStack(spacing: WindowSpacingConfiguration.default.toolbarItemSpacing) {
      leftSection
        .fixedSize(horizontal: true, vertical: false)
        .measureVideoEditorToolbarWidth(for: .left)
        .frame(width: reservedSideWidth, alignment: .leading)
        .disabled(isAuthoringLocked)
      centerSection
        .frame(maxWidth: .infinity, alignment: .center)
        .padding(.horizontal, WindowSpacingConfiguration.default.toolbarItemSpacing)
        .disabled(isAuthoringLocked)
      rightSection
        .fixedSize(horizontal: true, vertical: false)
        .measureVideoEditorToolbarWidth(for: .right)
        .frame(width: reservedSideWidth, alignment: .trailing)
    }
    .windowToolbarPadding()
    .liquidGlassGroup(spacing: Spacing.xs)
    .onPreferenceChange(VideoEditorToolbarSectionWidthKey.self) { widths in
      leftSectionWidth = widths[.left] ?? 0
      rightSectionWidth = widths[.right] ?? 0
    }
  }

  // MARK: - Left Section

  private var leftSection: some View {
    HStack(spacing: WindowSpacingConfiguration.default.toolbarItemSpacing) {
      undoRedoGroup

      ToolbarDivider()

      if !state.isGIF {
        leftSidebarToggleButton

        ToolbarDivider()
      }

      fileActionsGroup
    }
    .padding(.leading, trafficLightsInsetWidth)
  }

  private var undoRedoGroup: some View {
    HStack(spacing: 4) {
      ToolbarButton(icon: "arrow.uturn.backward", isSelected: false) {
        state.undo()
      }
      .disabled(!inputs.canUndo)
      .keyboardShortcut("z", modifiers: [.command])
      .help(L10n.VideoEditor.undoShortcutHint)

      ToolbarButton(icon: "arrow.uturn.forward", isSelected: false) {
        state.redo()
      }
      .disabled(!inputs.canRedo)
      .keyboardShortcut("z", modifiers: [.command, .shift])
      .help(L10n.VideoEditor.redoShortcutHint)
    }
  }

  private var fileActionsGroup: some View {
    HStack(spacing: 4) {
      ToolbarButton(icon: "folder", isSelected: false) {
        if projectContext.hasProjectPackage {
          projectContext.revealInFinder()
        } else {
          state.openInFinder()
        }
      }
      .help(L10n.Common.openInFinder)

      ToolbarButton(
        icon: "info.circle",
        selectedIcon: "info.circle.fill",
        isSelected: inputs.isVideoInfoSidebarVisible,
        activeGlassTint: ZoomColors.primary
      ) {
        state.toggleVideoInfoSidebar()
      }
      .keyboardShortcut(aiChrome.allowsPlainKeyShortcuts ? KeyboardShortcut("i", modifiers: []) : nil)
      .help(inputs.isVideoInfoSidebarVisible ? L10n.VideoEditor.hideVideoInfoHint : L10n.VideoEditor.showVideoInfoHint)
      .popover(isPresented: Binding(
        get: { inputs.isVideoInfoSidebarVisible },
        set: { state.isVideoInfoSidebarVisible = $0 }
      ), arrowEdge: .bottom) {
        VideoDetailsSidebarView(state: state)
          .frame(width: 320)
          .frame(height: 380)
      }
    }
  }

  private var leftSidebarToggleButton: some View {
    ToolbarButton(
      icon: "sidebar.left",
      isSelected: inputs.isLeftSidebarVisible,
      activeGlassTint: ZoomColors.primary
    ) {
      state.toggleLeftSidebar()
    }
    .keyboardShortcut("b", modifiers: [.command])
    .help(inputs.isLeftSidebarVisible ? L10n.VideoEditor.hideLeftSidebarHint : L10n.VideoEditor.showLeftSidebarHint)
  }

  // MARK: - Center Section

  private var centerSection: some View {
    HStack(spacing: 6) {
      if inputs.isRenamingFile {
        TextField(L10n.VideoEditor.filenamePlaceholder, text: $editingFilename, onCommit: commitRename)
          .textFieldStyle(.plain)
          .font(.system(size: 13, weight: .medium))
          .frame(width: 200)
          .padding(.horizontal, 8)
          .padding(.vertical, 4)
          .liquidGlassChrome(
            shape: Radius.controlRect(forHeight: 24),
            isVisible: true,
            isActive: true
          )
          .focused($isFilenameFieldFocused)
          .onAppear {
            editingFilename = filenameWithoutExtension
            isFilenameFieldFocused = true
          }
          .onExitCommand(perform: cancelRename)
      } else {
        if projectContext.hasProjectPackage {
          Image(systemName: "shippingbox.fill")
            .font(.system(size: 11, weight: .semibold))
            .foregroundColor(.accentColor)
        }

        Text(displayedTitle)
          .font(.system(size: 13, weight: .medium))
          .lineLimit(1)
          .truncationMode(.middle)
          .frame(maxWidth: 300)

        ToolbarButton(
          icon: "pencil",
          isSelected: false
        ) {
          startRename()
        }
        .help(L10n.Common.renameFile)
      }

      if let error = renameError {
        Text(error)
          .font(.system(size: 10))
          .foregroundColor(.red)
          .lineLimit(1)
          .truncationMode(.tail)
      }
    }
    .frame(maxWidth: .infinity, alignment: .center)
    .background {
      if inputs.isRenamingFile {
        Button(action: cancelRename) {
          EmptyView()
        }
        .keyboardShortcut(.cancelAction)
        .opacity(0)
        .frame(width: 0, height: 0)
      }
    }
  }

  // MARK: - Right Section

  // The AI assistant toggle. The section is measured so the filename stays centered.
  // Hidden while the panel is open: the panel's own close button takes its place on this line.
  // `.snapzy` project actions live in the bottom bar next to Convert / Export.
  private var rightSection: some View {
    HStack(spacing: WindowSpacingConfiguration.default.toolbarItemSpacing) {
      if aiLayout == .sidebar, !state.isGIF, !aiChrome.isPromptPresented, agent.isAvailable || aiChrome.isRunning {
        aiPanelToggleButton
      }
    }
  }

  private var aiPanelToggleButton: some View {
    ToolbarButton(
      icon: AnnotateAgentGlyph.symbolName,
      isSelected: aiChrome.isPromptPresented,
      activeGlassTint: ZoomColors.primary,
      glyphGradient: TranslationCardMotion.rimHues
    ) {
      withAnimation(.spring(response: 0.34, dampingFraction: 0.9)) { agent.togglePrompt() }
    }
    .overlay(alignment: .topTrailing) {
      // Working while the panel is hidden: a pulsing dot says a run is still going.
      if aiChrome.isRunning, !aiChrome.isPromptPresented {
        VideoEditorAIRunningDot()
          .offset(x: 1, y: -1)
          .allowsHitTesting(false)
      }
    }
    .help(shortcuts.helpText(L10n.VideoEditorAI.togglePanelHelp, for: .aiPrompt))
    .accessibilityLabel(L10n.VideoEditorAI.togglePanelHelp)
  }

  // MARK: - Helpers

  private var reservedSideWidth: CGFloat {
    max(leftSectionWidth, rightSectionWidth)
  }

  private var trafficLightsInsetWidth: CGFloat {
    let trafficConfig = TrafficLightConfiguration.default
    return trafficConfig.horizontalOffset +
      (3 * 14) +
      (2 * trafficConfig.buttonSpacing) +
      WindowSpacingConfiguration.default.trafficLightsGap
  }

  private var displayedTitle: String {
    projectContext.packageDisplayName ?? inputs.filename
  }

  private var filenameWithoutExtension: String {
    if let stem = projectContext.packageStemName, !stem.isEmpty {
      return stem
    }
    let filename = inputs.filename
    if let dotIndex = filename.lastIndex(of: ".") {
      return String(filename[..<dotIndex])
    }
    return filename
  }

  private func startRename() {
    editingFilename = filenameWithoutExtension
    renameError = nil
    state.isRenamingFile = true
  }

  private func cancelRename() {
    isFilenameFieldFocused = false
    state.isRenamingFile = false
    renameError = nil
  }

  private func commitRename() {
    do {
      if projectContext.hasProjectPackage, let onRenameProject = projectContext.onRenameProject {
        try onRenameProject(editingFilename)
      } else {
        try state.renameFile(to: editingFilename)
      }
      state.isRenamingFile = false
      renameError = nil
    } catch {
      renameError = error.localizedDescription
    }
  }
}

private struct VideoEditorAIRunningDot: View {
  @State private var isPulsing = false
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    Circle()
      .fill(Color.accentColor)
      .frame(width: 7, height: 7)
      .scaleEffect(isPulsing ? 1.25 : 0.85)
      .opacity(isPulsing ? 1 : 0.6)
      .onAppear {
        guard !reduceMotion else { return }
        withAnimation(.easeInOut(duration: 0.8).repeatForever(autoreverses: true)) { isPulsing = true }
      }
  }
}

// MARK: - Preview

#Preview {
  VideoEditorToolbarView(
    state: VideoEditorState(url: URL(fileURLWithPath: "/tmp/test-video.mov"))
  )
  .frame(width: 800)
  .background(Color(NSColor.windowBackgroundColor))
}
