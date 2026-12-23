//
//  VideoEditorBottomBar.swift
//  Snapzy
//
//  Bottom bar for video editor with Cancel, Cloud Upload, .snapzy project and Convert actions
//

import SwiftUI

/// Bottom bar for video editor with Cancel, Cloud Upload, and Convert buttons
struct VideoEditorBottomBar: View {
  let state: VideoEditorState
  let projectContext: VideoEditorProjectContext
  var primaryActionTitle: String = L10n.VideoEditor.convert
  var onCancel: () -> Void
  var onConvert: () -> Void
  /// `.snapzy` actions; the split button is shown only when all are wired and not for GIFs.
  var onSaveProject: (() -> Void)?
  var onSaveProjectAs: (() -> Void)?
  var onOpenProjectOrVideo: (() -> Void)?

  var body: some View {
    VideoEditorObserving(state, read: VideoEditorBottomBarContent.Inputs.init) { inputs in
      VideoEditorBottomBarContent(
        state: state,
        inputs: inputs,
        projectContext: projectContext,
        primaryActionTitle: primaryActionTitle,
        onCancel: onCancel,
        onConvert: onConvert,
        onSaveProject: onSaveProject,
        onSaveProjectAs: onSaveProjectAs,
        onOpenProjectOrVideo: onOpenProjectOrVideo
      )
      .equatable()
    }
  }
}

/// The bar itself, re-rendered only when `Inputs` changes: every glass button is laid out
/// again on each render, and most edits (a slider, a drag) change nothing it shows.
private struct VideoEditorBottomBarContent: View, Equatable {
  @MainActor
  struct Inputs: Equatable {
    let cloudURL: URL?
    let cloudKey: String?
    let sessionRestoreFailed: Bool
    let hasUnsavedChanges: Bool
    let isExporting: Bool

    init(state: VideoEditorState) {
      cloudURL = state.cloudURL
      cloudKey = state.cloudKey
      sessionRestoreFailed = state.sessionRestoreFailed
      hasUnsavedChanges = state.hasUnsavedChanges
      isExporting = state.isExporting
    }
  }

  static func == (lhs: Self, rhs: Self) -> Bool {
    lhs.state === rhs.state && lhs.inputs == rhs.inputs && lhs.projectContext === rhs.projectContext
      && lhs.primaryActionTitle == rhs.primaryActionTitle
  }

  let state: VideoEditorState
  let inputs: Inputs
  /// Project windows render with "Export…"; captures keep "Save" / "Convert".
  @ObservedObject var projectContext: VideoEditorProjectContext
  let primaryActionTitle: String
  var onCancel: () -> Void
  var onConvert: () -> Void
  /// `.snapzy` actions; the split button is shown only when all are wired and not for GIFs.
  var onSaveProject: (() -> Void)?
  var onSaveProjectAs: (() -> Void)?
  var onOpenProjectOrVideo: (() -> Void)?

  @ObservedObject private var cloudManager = CloudManager.shared

  @State private var isCloudUploading = false
  @State private var cloudUploadProgress: Double = 0
  @State private var cloudUploadError: String?
  @State private var showCloudNotConfiguredAlert = false
  @State private var showOverwriteConfirmation = false
  @State private var expandedSettingsTab: VideoEditorExportSettingsTab?

  private var resolvedPrimaryActionTitle: String {
    projectContext.hasProjectPackage && !state.isGIF ? L10n.VideoEditor.exportEllipsis : primaryActionTitle
  }

  private var shouldShowCloudButton: Bool {
    // In `.snapzy` project mode, `state.sourceURL` points to the unrendered primary media inside
    // the package; cloud upload happens on the rendered export via Export… (⌘E) instead.
    !projectContext.hasProjectPackage
      && cloudManager.isConfigured
      && QuickAccessActionConfigurationStore.shared.isEnabled(.uploadToCloud)
  }

  private var alreadyUploadedToCloud: Bool {
    state.cloudURL != nil
  }

  var body: some View {
    VStack(spacing: 0) {
      Divider()

      VStack(spacing: 0) {
        // Settings drawer — expands above the pill row. It renders OUTSIDE the row's
        // glass group: a conditional insert inside a `GlassEffectContainer` re-composites
        // the merged glass pass and erases the sibling buttons' labels during the animation.
        // Top gap matches the row's bottom padding so the block is vertically balanced.
        if let settingsTab = expandedSettingsTab {
          VideoEditorExportSettingsDrawer(
            state: state,
            tab: settingsTab,
            onClose: {
              withAnimation(LiquidGlassTokens.settleSpring) {
                expandedSettingsTab = nil
              }
            }
          )
          .padding(.horizontal, WindowSpacingConfiguration.default.toolbarHPadding)
          .padding(.top, 12)
          .transition(
            .opacity
              .combined(with: .move(edge: .bottom))
          )
          .background {
            Button("") {
              withAnimation(LiquidGlassTokens.settleSpring) {
                expandedSettingsTab = nil
              }
            }
            .keyboardShortcut(.escape, modifiers: [])
            .opacity(0)
            .frame(width: 0, height: 0)
          }
        }

        HStack(spacing: 12) {
          // Cancel button (left)
          Button(L10n.Common.cancel, action: onCancel)
            .buttonStyle(.liquidGlass(emphasis: .secondary, capsule: true))

          // Export settings pills (Quality / Dimensions / Audio for video,
          // Dimensions / GIF Info for GIF) — each toggles its drawer section.
          VideoEditorExportSettingsBar(state: state, expandedTab: $expandedSettingsTab)

          Spacer()

          if shouldShowCloudButton {
            let tooltip = alreadyUploadedToCloud
              ? L10n.AnnotateUI.uploadedToCloud
              : (state.cloudKey != nil ? L10n.AnnotateUI.reuploadToCloud : L10n.AnnotateUI.uploadToCloud)

            BottomBarButton(
              icon: alreadyUploadedToCloud ? "checkmark.icloud" : "icloud.and.arrow.up",
              tooltip: tooltip
            ) {
              if state.cloudKey != nil, !alreadyUploadedToCloud {
                showOverwriteConfirmation = true
              } else {
                handleCloudUpload()
              }
            }
            .disabled(isCloudUploading || alreadyUploadedToCloud)
          }

          if !state.isGIF,
             let onSaveProject,
             let onSaveProjectAs,
             let onOpenProjectOrVideo {
            VideoEditorProjectSplitButton(
              sessionRestoreFailed: inputs.sessionRestoreFailed,
              hasUnsavedChanges: inputs.hasUnsavedChanges,
              isExporting: inputs.isExporting,
              projectContext: projectContext,
              onSaveProject: onSaveProject,
              onSaveProjectAs: onSaveProjectAs,
              onOpenProjectOrVideo: onOpenProjectOrVideo
            )
          }

          // Primary action (right). Shortcuts live in `VideoEditorMainView`: ⌘S runs this
          // action in capture windows and saves the project in project windows; ⌘E exports.
          Button(resolvedPrimaryActionTitle, action: onConvert)
            .buttonStyle(.liquidGlass(emphasis: .primary, capsule: true))
            .help(projectContext.hasProjectPackage ? "\(resolvedPrimaryActionTitle) (⌘E)" : "\(resolvedPrimaryActionTitle) (⌘S)")
        }
        .padding(.horizontal, WindowSpacingConfiguration.default.toolbarHPadding)
        .padding(.vertical, 12)
        // One effect container for the row, so the glass is evaluated in a single pass.
        // Stable content only — the drawer stays outside it (see comment above).
        .liquidGlassGroup(spacing: Spacing.sm)
      }

      // Cloud upload progress bar (always present to avoid layout shift)
      ProgressView(value: cloudUploadProgress)
        .progressViewStyle(.linear)
        .frame(height: 3)
        .opacity(isCloudUploading ? 1 : 0)
    }
    .alert(L10n.AnnotateUI.cloudNotConfiguredTitle, isPresented: $showCloudNotConfiguredAlert) {
      Button(L10n.Common.ok, role: .cancel) {}
    } message: {
      Text(L10n.AnnotateUI.cloudNotConfiguredMessage)
    }
    .alert(L10n.AnnotateUI.overwriteCloudFileTitle, isPresented: $showOverwriteConfirmation) {
      Button(L10n.Common.overwrite) {
        handleCloudUpload(overwrite: true)
      }
      .keyboardShortcut(.defaultAction)
      Button(L10n.Common.cancel, role: .cancel) {}
    } message: {
      Text(L10n.AnnotateUI.overwriteCloudFileMessage)
    }
    .onReceive(NotificationCenter.default.publisher(for: .videoEditorCloudUpload)) { _ in
      // ⌘U keyboard shortcut triggers cloud upload
      guard shouldShowCloudButton, !isCloudUploading, !alreadyUploadedToCloud else { return }
      if state.cloudKey != nil {
        showOverwriteConfirmation = true
      } else {
        handleCloudUpload()
      }
    }
  }

  // MARK: - Cloud Upload Flow

  private func handleCloudUpload(overwrite: Bool = false) {
    guard cloudManager.isConfigured else {
      showCloudNotConfiguredAlert = true
      return
    }

    let sourceURL = state.sourceURL

    isCloudUploading = true
    cloudUploadProgress = 0
    let uploadStartTime = Date()
    let oldCloudKey = overwrite ? nil : state.cloudKey // If not overwriting, save old key for cleanup

    // Animate progress to 80% quickly to show activity
    withAnimation(.easeOut(duration: 0.4)) {
      cloudUploadProgress = 0.8
    }

    Task {
      do {
        let fileAccess = SandboxFileAccessManager.shared.beginAccessingURL(sourceURL)
        defer { fileAccess.stop() }

        // Use old key if overwriting to replace the object, otherwise upload with fresh key
        let uploadKey = overwrite ? state.cloudKey : nil
        let result = try await cloudManager.upload(fileURL: sourceURL, existingKey: uploadKey)

        // Delete old cloud file if we generated a fresh one and had a previous one
        if let oldKey = oldCloudKey {
          Task.detached(priority: .utility) {
            do {
              try await CloudManager.shared.deleteByKey(key: oldKey)
            } catch {
              DiagnosticLogger.shared.logError(.cloud, error, "Video editor old cloud object cleanup failed")
            }
          }
        }

        // Store cloud URL and key on state
        state.cloudURL = result.publicURL
        state.cloudKey = result.key

        // Copy cloud link to pasteboard
        ClipboardHelper.copyText(result.publicURL.absoluteString)

        // Ensure minimum visual duration (~600ms total)
        let elapsed = Date().timeIntervalSince(uploadStartTime)
        let remainingDelay = max(0, 0.6 - elapsed)

        withAnimation(.easeIn(duration: 0.15)) {
          cloudUploadProgress = 1.0
        }

        if remainingDelay > 0 {
          try? await Task.sleep(nanoseconds: UInt64(remainingDelay * 1_000_000_000))
        }

        isCloudUploading = false
        SoundManager.play("Pop")

        // Sync with Quick Access item if linked
        if let itemId = state.quickAccessItemId {
          QuickAccessManager.shared.setCloudURL(id: itemId, url: result.publicURL, key: result.key)
        }

        DiagnosticLogger.shared.log(
          .info,
          .cloud,
          "Video editor cloud upload completed",
          context: ["fileName": sourceURL.lastPathComponent]
        )

        // Auto-close window
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
          NSApp.keyWindow?.close()
        }
      } catch {
        isCloudUploading = false
        cloudUploadProgress = 0
        cloudUploadError = error.localizedDescription
        DiagnosticLogger.shared.logError(
          .cloud,
          error,
          "Video editor cloud upload failed",
          context: ["fileName": sourceURL.lastPathComponent]
        )
      }
    }
  }
}

// MARK: - Preview

#Preview {
  VideoEditorBottomBar(
    state: VideoEditorState(url: URL(fileURLWithPath: "/tmp/test-video.mp4")),
    projectContext: VideoEditorProjectContext(),
    onCancel: {},
    onConvert: {}
  )
  .frame(width: 600)
  .background(Color(NSColor.windowBackgroundColor))
}
