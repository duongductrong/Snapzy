//
//  VideoEditorMainView.swift
//  Snapzy
//
//  Main container view for video editor
//

import AVFoundation
import Combine
import SwiftUI

/// Main view for video editor containing player, timeline, controls, and info
struct VideoEditorMainView: View {
  /// Not observed: any edit would re-render and lay out the whole window. Parts that draw
  /// editor state observe it themselves; the few values this view needs are mirrored below.
  let state: VideoEditorState
  @State private var isExporting: Bool
  @State private var isLeftSidebarVisible: Bool
  @State private var confirmsSmartAutoZoom: Bool
  /// The AI prompt: while it runs, authoring is locked (play and the transport stay live).
  /// Not observed: the editor follows `aiChrome` only, so typing in the prompt never
  /// re-renders the player, timeline or toolbar.
  private let agent: VideoEditorAgentController
  @State private var aiChrome = VideoEditorAgentController.Chrome()
  @AppStorage(PreferencesKeys.videoEditorAILayout)
  private var aiLayout = VideoEditorAILayout.defaultValue
  /// The editor narrows for the sidebar in one step (no per-frame relayout of the player and
  /// timeline); the panel itself slides in on top as a cheap transform animation.
  @State private var reservesAIPanelSpace = false
  /// Slid in (animated offset). The panel stays mounted after its first showing, so reopening
  /// moves a ready view instead of rebuilding the transcript, the text field and the glass.
  @State private var showsAIPanel = false
  @State private var mountsAIPanel = false
  /// Fully slid out: rendered at zero opacity so the off-window glass costs nothing.
  @State private var parksAIPanel = true
  @State private var aiPanelGeneration = 0
  @State private var isSavingProject = false
  var projectContext: VideoEditorProjectContext?
  var initialPlayheadSeconds: Double?
  var primaryActionTitle: String = "Convert"
  var onSave: (() -> Void)?
  /// ⌘S — the controller decides between saving the project and committing the edit.
  var onSaveShortcut: (() -> Void)?
  /// ⌘E — render a new standalone copy.
  var onExportCopy: (() -> Void)?
  var onCancel: (() -> Void)?
  var onSaveProject: (() -> Void)?
  var onSaveProjectAs: (() -> Void)?
  var onOpenProjectOrVideo: (() -> Void)?
  var onMetadataLoaded: (() -> Void)?

  init(
    state: VideoEditorState,
    projectContext: VideoEditorProjectContext? = nil,
    initialPlayheadSeconds: Double? = nil,
    primaryActionTitle: String = "Convert",
    onSave: (() -> Void)? = nil,
    onSaveShortcut: (() -> Void)? = nil,
    onExportCopy: (() -> Void)? = nil,
    onCancel: (() -> Void)? = nil,
    onSaveProject: (() -> Void)? = nil,
    onSaveProjectAs: (() -> Void)? = nil,
    onOpenProjectOrVideo: (() -> Void)? = nil,
    onMetadataLoaded: (() -> Void)? = nil
  ) {
    self.state = state
    agent = state.agent
    _isExporting = State(initialValue: state.isExporting)
    _isLeftSidebarVisible = State(initialValue: state.isLeftSidebarVisible)
    _confirmsSmartAutoZoom = State(initialValue: state.showSmartAutoZoomConfirmation)
    self.projectContext = projectContext
    self.initialPlayheadSeconds = initialPlayheadSeconds
    self.primaryActionTitle = primaryActionTitle
    self.onSave = onSave
    self.onSaveShortcut = onSaveShortcut
    self.onExportCopy = onExportCopy
    self.onCancel = onCancel
    self.onSaveProject = onSaveProject
    self.onSaveProjectAs = onSaveProjectAs
    self.onOpenProjectOrVideo = onOpenProjectOrVideo
    self.onMetadataLoaded = onMetadataLoaded
  }

  private var isAuthoringLocked: Bool { aiChrome.isRunning || isSavingProject }

  /// Placeholder for previews / hosts that never attach a project (never becomes a project).
  private static let standaloneProjectContext = VideoEditorProjectContext()

  private var isAIPanelVisible: Bool {
    aiLayout == .sidebar && aiChrome.isPromptPresented && (agent.isAvailable || aiChrome.isRunning)
  }

  private static var aiPanelSlotWidth: CGFloat {
    VideoEditorAIPanelView.width + 2 * VideoEditorAIPanelView.inset
  }

  private var aiPanelAnimation: Animation { .spring(response: 0.32, dampingFraction: 0.9) }

  /// How long the slide takes to settle, after which a closed panel is parked.
  private static let aiPanelSettleDelay: TimeInterval = 0.4
  /// Keeps the panel's shadow from peeking in at the window edge while slid out.
  private static let aiPanelShadowOverhang: CGFloat = 32

  var body: some View {
    let _ = VideoEditorRenderRateGuard.record("VideoEditorMainView", isPlaying: state.isPlaying)
    // The AI panel sits beside the whole editor, toolbar included: it runs the full window
    // height and the editor narrows to make room. Its header sits on the toolbar line.
    HStack(spacing: 0) {
      VStack(spacing: 0) {
        // Locks its own authoring controls during a run; the AI toggle stays live.
        VideoEditorToolbarView(
          state: state,
          isAuthoringLocked: isAuthoringLocked,
          aiChrome: aiChrome,
          aiLayout: aiLayout,
          projectContext: projectContext
        )

        Divider()

        VStack(spacing: 0) {
          if state.isGIF {
            gifContent
          } else {
            videoEditorContent
          }

          // Bottom bar with Cancel/Save
          VideoEditorBottomBar(
            state: state,
            projectContext: projectContext ?? Self.standaloneProjectContext,
            primaryActionTitle: primaryActionTitle,
            onCancel: { onCancel?() },
            onConvert: { onSave?() },
            onSaveProject: onSaveProject,
            onSaveProjectAs: onSaveProjectAs,
            onOpenProjectOrVideo: onOpenProjectOrVideo
          )
          .disabled(isAuthoringLocked)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity)

      if reservesAIPanelSpace {
        // Compressible on purpose. The hosting view publishes this HStack's minimum width
        // as the window's content minimum, so a rigid slot would make AppKit widen the
        // window whenever editor min + slot exceeds it. The slot is offered space first
        // (priority) after the editor's minimum, so normally it is full width; in a window
        // too narrow for both, the panel overlaps the editor's trailing edge instead.
        Color.clear
          .frame(minWidth: 0, idealWidth: Self.aiPanelSlotWidth, maxWidth: Self.aiPanelSlotWidth)
          .layoutPriority(1)
          .transition(.identity)
      }
    }
    .overlay(alignment: .trailing) {
      if mountsAIPanel, aiLayout == .sidebar {
        // Offset only: an opacity fade on glass re-samples the backdrop every frame.
        VideoEditorAIPanelView(state: state)
          .environment(\.aiStatusAnimationPaused, parksAIPanel)
          .padding(VideoEditorAIPanelView.inset)
          .offset(x: showsAIPanel ? 0 : Self.aiPanelSlotWidth + Self.aiPanelShadowOverhang)
          .opacity(parksAIPanel ? 0 : 1)
          .allowsHitTesting(showsAIPanel)
          .accessibilityHidden(!showsAIPanel)
      }
    }
    // Apple Translation for the agent's translate_captions (needs a view to hand out sessions).
    .modifier(VideoEditorCaptionTranslationHost(translator: state.captionTranslator))
    .onReceive(agent.chromePublisher) { aiChrome = $0 }
    .onReceive(state.$isExporting.removeDuplicates()) { isExporting = $0 }
    .onReceive(state.$isLeftSidebarVisible.removeDuplicates()) { isLeftSidebarVisible = $0 }
    .onReceive(state.$showSmartAutoZoomConfirmation.removeDuplicates()) { confirmsSmartAutoZoom = $0 }
    .onReceive((projectContext ?? Self.standaloneProjectContext).$isSavingProject) { isSavingProject = $0 }
    .onAppear {
      aiChrome = agent.chrome
      isSavingProject = (projectContext ?? Self.standaloneProjectContext).isSavingProject
      syncAIPanel(animated: false)
    }
    .onChange(of: isAIPanelVisible) { _ in syncAIPanel(animated: true) }
    // Keyboard shortcuts
    .background {
      if let saveShortcut = onSaveShortcut ?? onSave {
        Button("", action: saveShortcut)
          .keyboardShortcut("s", modifiers: [.command])
          .opacity(0)
          .frame(width: 0, height: 0)
          .disabled(isAuthoringLocked || isExporting)
      }

      if let onExportCopy, !state.isGIF {
        Button("", action: onExportCopy)
          .keyboardShortcut("e", modifiers: [.command])
          .opacity(0)
          .frame(width: 0, height: 0)
          .disabled(isAuthoringLocked || isExporting)
      }

      if let onSaveProjectAs, !state.isGIF {
        Button("", action: onSaveProjectAs)
          .keyboardShortcut("s", modifiers: [.command, .shift])
          .opacity(0)
          .frame(width: 0, height: 0)
          .disabled(isAuthoringLocked || isExporting)
      }

      if let onOpenProjectOrVideo {
        Button("", action: onOpenProjectOrVideo)
          .keyboardShortcut("o", modifiers: [.command])
          .opacity(0)
          .frame(width: 0, height: 0)
          .disabled(isAuthoringLocked || isExporting)
      }

      // Cloud upload shortcut (⌘U)
      Button("") {
        NotificationCenter.default.post(name: .videoEditorCloudUpload, object: nil)
      }
      .keyboardShortcut("u", modifiers: [.command])
      .opacity(0)
      .frame(width: 0, height: 0)
      .disabled(isAuthoringLocked)

      // The AI prompt shortcut (configurable, default ⌘K) is matched by VideoEditorWindow.
      if !state.isGIF {
        VideoEditorEditingShortcuts(state: state)
          .disabled(isAuthoringLocked)
          .disabled(!aiChrome.allowsPlainKeyShortcuts)
      }
    }
    .disabled(isExporting)
    .overlay {
      // Export progress overlay. The spring is scoped to the overlay: on the whole editor
      // it also animated everything that changed with the same update (e.g. the caption
      // panel's new sections when caption generation finished).
      ZStack {
        if isExporting {
          ExportProgressOverlay(state: state)
            .transition(.opacity.combined(with: .scale(scale: 0.96)))
        }
      }
      .animation(.spring(response: 0.4, dampingFraction: 0.85), value: isExporting)
    }
    .alert(
      L10n.VideoEditor.smartAutoZoomConfirmTitle,
      isPresented: Binding(get: { confirmsSmartAutoZoom }, set: { state.showSmartAutoZoomConfirmation = $0 })
    ) {
      Button(L10n.VideoEditor.smartAutoZoomKeepAndFillGaps) {
        state.confirmSmartAutoZoom(policy: .fillGaps)
      }
      .keyboardShortcut(.defaultAction)

      Button(L10n.VideoEditor.smartAutoZoomReplaceAll, role: .destructive) {
        state.confirmSmartAutoZoom(policy: .replaceAll)
      }

      Button(L10n.Common.cancel, role: .cancel) {
        state.cancelSmartAutoZoomConfirmation()
      }
    } message: {
      Text(L10n.VideoEditor.smartAutoZoomConfirmMessage)
    }
    .ignoresSafeArea(.all, edges: .top)
    .task {
      await state.loadMetadata()
      if let initialPlayheadSeconds, initialPlayheadSeconds > 0, !state.sessionRestoreFailed {
        let clamped = min(initialPlayheadSeconds, max(0, CMTimeGetSeconds(state.timelineDuration)))
        state.seek(to: CMTime(seconds: clamped, preferredTimescale: 600))
      }
      onMetadataLoaded?()
      await state.extractFrames()
    }
  }

  /// Reserves the sidebar's space without animation (one layout pass for the editor), then
  /// slides the panel over it. On close the editor takes the space back under the leaving panel.
  private func syncAIPanel(animated: Bool) {
    let visible = isAIPanelVisible
    aiPanelGeneration &+= 1
    let generation = aiPanelGeneration
    var instant = Transaction()
    instant.disablesAnimations = true
    instant.animation = nil
    withTransaction(instant) { reservesAIPanelSpace = visible }

    guard animated else {
      withTransaction(instant) {
        if visible { mountsAIPanel = true }
        showsAIPanel = visible
        parksAIPanel = !visible
      }
      return
    }

    if visible {
      withTransaction(instant) {
        mountsAIPanel = true
        parksAIPanel = false
      }
      // Always slide on the next turn. A panel mounted just now must lay out off-window
      // first, or it would appear in place; and for a mounted panel, the editor's one-step
      // narrowing above (player, sidebar, every timeline track) would otherwise share the
      // slide's first frames and make the spring start late and jump.
      DispatchQueue.main.async {
        guard generation == aiPanelGeneration else { return }
        withAnimation(aiPanelAnimation) { showsAIPanel = true }
      }
    } else {
      withAnimation(aiPanelAnimation) { showsAIPanel = false }
      DispatchQueue.main.asyncAfter(deadline: .now() + Self.aiPanelSettleDelay) {
        guard generation == aiPanelGeneration, !showsAIPanel else { return }
        withTransaction(instant) { parksAIPanel = true }
      }
    }
  }

  private var gifContent: some View {
    VStack(spacing: 0) {
      AnimatedGIFView(url: state.sourceURL)
        .frame(minHeight: 200)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .layoutPriority(1)
        .padding(.top, WindowSpacingConfiguration.default.contentTopPadding)
        .padding(.bottom, WindowSpacingConfiguration.default.contentBottomPadding)
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
  }

  private var videoEditorContent: some View {
    VStack(spacing: 0) {
      videoWorkspaceRow
        .frame(maxWidth: .infinity, maxHeight: .infinity)

      Divider()

      VideoEditorTimelineRegion(state: state)
        .disabled(isAuthoringLocked)
        .windowContentHPadding()
        .padding(.top, WindowSpacingConfiguration.default.contentTopPadding)
        .padding(.bottom, WindowSpacingConfiguration.default.contentBottomPadding)
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
  }

  private var videoWorkspaceRow: some View {
    HStack(spacing: 0) {
      Group {
        VideoEditorLeftRail(state: state)

        Divider()

        if isLeftSidebarVisible {
          // The player column resizes in one step: animating the row's layout re-laid out
          // the player (AVPlayerView, background raster, shadow) and every timeline track
          // on each frame for 200 ms. Only the panel's content fades in, which is cheap.
          VideoEditorLeftSidebar(state: state)
            .frame(maxHeight: .infinity, alignment: .top)
            .transition(.asymmetric(
              insertion: .opacity.animation(.easeOut(duration: 0.18)),
              removal: .identity
            ))

          Divider()
        }
      }
      .disabled(isAuthoringLocked)

      videoPlayerColumn
    }
  }

  private var videoPlayerColumn: some View {
    VStack(spacing: 0) {
      ZoomableVideoPlayerSection(state: state)
        .frame(minHeight: 200)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay(alignment: .bottom) {
          if aiLayout == .dock {
            // Outside the player's zoom transform, like the Annotate dock over its canvas.
            GeometryReader { proxy in
              VideoEditorAIDockView(state: state, maxWidth: proxy.size.width - 32)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                .padding(.bottom, 14)
            }
          }
        }

      VideoControlsView(state: state)
        .padding(.horizontal, WindowSpacingConfiguration.default.contentHPadding)
        .padding(.top, 8)
        .padding(.bottom, 4)
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
  }
}

/// Plain-key editing shortcuts (Z, S, Delete, I, O, ⌘=, ⌘-, ⌘0). Follows only what enables them.
private struct VideoEditorEditingShortcuts: View {
  let state: VideoEditorState

  var body: some View {
    VideoEditorObserving(state, read: VideoEditorEditingShortcutButtons.Inputs.init) { inputs in
      VideoEditorEditingShortcutButtons(state: state, inputs: inputs)
        .equatable()
        .disabled(inputs.isEditingText)
    }
  }
}

private struct VideoEditorEditingShortcutButtons: View, Equatable {
  @MainActor
  struct Inputs: Equatable {
    let canSplit: Bool
    let canDelete: Bool
    let canDuplicate: Bool
    /// Plain keys belong to the text field while a title is edited on the canvas.
    let isEditingText: Bool

    init(state: VideoEditorState) {
      isEditingText = state.isEditingTextOverlayField
      canSplit = state.canSplitAtPlayhead
      canDuplicate = state.canDuplicateSelected
      canDelete =
        state.selectedCaptionId != nil ||
        !state.selectedCaptionIds.isEmpty ||
        state.selectedTextOverlayId != nil ||
        !state.selectedTextOverlayIds.isEmpty ||
        state.selectedAudioClipId != nil ||
        !state.selectedAudioClipIds.isEmpty ||
        state.selectedZoomId != nil ||
        state.selectedSpeedId != nil ||
        state.canDeleteSelectedClip
    }
  }

  let state: VideoEditorState
  let inputs: Inputs

  static func == (lhs: Self, rhs: Self) -> Bool {
    lhs.state === rhs.state && lhs.inputs == rhs.inputs
  }

  var body: some View {
    // Add zoom at playhead (Z key)
    Button("") {
      let currentTime = CMTimeGetSeconds(state.currentTime)
      state.addZoom(at: currentTime)
    }
    .keyboardShortcut("z", modifiers: [])
    .opacity(0)
    .frame(width: 0, height: 0)

    // Split at playhead (S key)
    Button("") {
      state.splitAtPlayhead()
    }
    .keyboardShortcut("s", modifiers: [])
    .opacity(0)
    .frame(width: 0, height: 0)
    .disabled(!inputs.canSplit)

    // Delete selected captions / text overlays / audio clips / zoom / speed / video clip
    // (supports multi-select via ⌘A + Delete/Backspace or Forward Delete in 1 atomic Undo).
    Button("") {
      _ = state.deleteSelectedTrackItems()
    }
    .keyboardShortcut(.delete, modifiers: [])
    .opacity(0)
    .frame(width: 0, height: 0)
    .disabled(!inputs.canDelete)

    Button("") {
      _ = state.deleteSelectedTrackItems()
    }
    .keyboardShortcut(.deleteForward, modifiers: [])
    .opacity(0)
    .frame(width: 0, height: 0)
    .disabled(!inputs.canDelete)

    // Duplicate selected video or audio clip (⌘D)
    Button("") {
      state.duplicateSelectedTimelineItem()
    }
    .keyboardShortcut("d", modifiers: [.command])
    .opacity(0)
    .frame(width: 0, height: 0)
    .disabled(!inputs.canDuplicate)

    // Note: Space, J/K/L shuttle, ,/. frame stepping, and T / M / N / [ / ] plain-key
    // shortcuts are routed by VideoEditorWindow.sendEvent behind `isActivelyEditingTextInput`
    // and IME marked-text checks so typing in caption or rename fields never triggers them.

    // Set trim start at playhead (I key)
    Button("") {
      state.setTrimStart(state.currentTime)
    }
    .keyboardShortcut("i", modifiers: [])
    .opacity(0)
    .frame(width: 0, height: 0)

    // Set trim end at playhead (O key)
    Button("") {
      state.setTrimEnd(state.currentTime)
    }
    .keyboardShortcut("o", modifiers: [])
    .opacity(0)
    .frame(width: 0, height: 0)

    // Timeline zoom in (⌘= / ⌘+)
    Button("") {
      state.timelineViewport.zoomIn(anchorTime: CMTimeGetSeconds(state.currentTime))
    }
    .keyboardShortcut("=", modifiers: [.command])
    .opacity(0)
    .frame(width: 0, height: 0)

    // Timeline zoom out (⌘-)
    Button("") {
      state.timelineViewport.zoomOut(anchorTime: CMTimeGetSeconds(state.currentTime))
    }
    .keyboardShortcut("-", modifiers: [.command])
    .opacity(0)
    .frame(width: 0, height: 0)

    // Timeline fit (⌘0)
    Button("") {
      state.timelineViewport.fit()
    }
    .keyboardShortcut("0", modifiers: [.command])
    .opacity(0)
    .frame(width: 0, height: 0)
  }
}
