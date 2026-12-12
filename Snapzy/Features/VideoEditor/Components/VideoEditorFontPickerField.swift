//
//  VideoEditorFontPickerField.swift
//  Snapzy
//
//  Font field shared by the Captions panel and the Text Studio inspector: the current
//  font button, the font library popover, the missing-font notice, local font import,
//  the OFL license sheet, and the confirmation every OFL download must pass first.
//

import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct VideoEditorFontPickerField: View {
  let fontId: String
  /// Reads the target's font id at call time (nil when the target is gone).
  let currentFontId: () -> String?
  let onSelect: (String) -> Void
  var onOpen: () -> Void = {}

  @ObservedObject private var fontManager = VideoEditorFontManager.shared
  @State private var isShowingLibrary = false
  @State private var pendingDownload: VideoEditorCatalogFontFamily?
  @State private var licenseFamily: VideoEditorCatalogFontFamily?

  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      openButton
      if !fontManager.isFontAvailable(fontId) {
        missingNotice
      }
    }
    .sheet(item: $licenseFamily) { family in
      VideoEditorFontLicenseSheet(family: family) { licenseFamily = nil }
    }
    .alert(
      pendingDownload.map { L10n.VideoEditor.fontDownloadConfirmTitle($0.displayName) } ?? "",
      isPresented: Binding(get: { pendingDownload != nil }, set: { if !$0 { pendingDownload = nil } }),
      presenting: pendingDownload
    ) { family in
      Button(L10n.VideoEditor.fontDownloadConfirmButton) { startDownload(family) }
      Button(L10n.Common.cancel, role: .cancel) {}
    } message: { family in
      Text(L10n.VideoEditor.fontDownloadConfirmMessage(
        family.displayName,
        commit: String(VideoEditorFontManager.pinnedGoogleFontsCommit.prefix(8))
      ))
    }
  }

  private var openButton: some View {
    Button {
      onOpen()
      isShowingLibrary.toggle()
    } label: {
      HStack(spacing: 6) {
        Text(fontManager.displayName(for: fontId))
          .font(Font(VideoEditorFontResolver.cachedPreviewFont(familyId: fontId, size: 12, weight: 600, italic: false)))
          .foregroundColor(.primary)
          .lineLimit(1)
        Spacer(minLength: 4)
        HStack(spacing: 3) {
          Image(systemName: "textformat")
            .font(.system(size: 10, weight: .semibold))
          Text(L10n.VideoEditor.fontLibraryButton)
            .font(.system(size: 10, weight: .semibold))
            .lineLimit(1)
        }
        .foregroundColor(.accentColor)
      }
      .padding(.horizontal, 9)
      .frame(height: 28)
      .background(
        Radius.rect(Radius.ornament)
          .fill(Color.primary.opacity(0.055))
          .overlay(Radius.rect(Radius.ornament).strokeBorder(Color.primary.opacity(0.11), lineWidth: 0.6))
      )
    }
    .buttonStyle(.plain)
    .accessibilityLabel(L10n.VideoEditor.fontLibraryButton)
    .accessibilityIdentifier("video-editor.open-font-library")
    .popover(isPresented: $isShowingLibrary, arrowEdge: .trailing) {
      VideoEditorFontLibraryPopover(
        selectedFontId: fontId,
        onSelect: { id in
          guard fontManager.isFontAvailable(id) else { return }
          onSelect(id)
          isShowingLibrary = false
        },
        onImport: importFonts,
        onRequestDownload: requestDownload,
        onShowLicense: { family in
          isShowingLibrary = false
          licenseFamily = family
        }
      )
    }
  }

  private var missingNotice: some View {
    let missingCatalogFamily = VideoEditorFontManager.curatedCatalog.first { $0.id == fontId }
    return HStack(spacing: 6) {
      Image(systemName: "exclamationmark.triangle.fill")
        .font(.system(size: 9.5, weight: .semibold))
        .foregroundColor(.orange)
      Text(L10n.VideoEditor.fontMissingNotice)
        .font(.system(size: 9.5, weight: .medium))
        .foregroundColor(SidebarColors.labelSecondary)
        .lineLimit(1)
      Spacer(minLength: 4)
      if let missingCatalogFamily {
        if fontManager.downloadingIds.contains(missingCatalogFamily.id) {
          ProgressView().controlSize(.mini)
        } else {
          noticeButton(L10n.VideoEditor.fontDownloadOFLButton) { requestDownload(missingCatalogFamily) }
        }
      }
      noticeButton(L10n.VideoEditor.fontUseSystemSubstitute) { onSelect(VideoEditorFontResolver.defaultFamilyId) }
    }
    .padding(.horizontal, 8)
    .padding(.vertical, 5)
    .background(Color.orange.opacity(0.10), in: Radius.rect(Radius.ornament))
  }

  private func noticeButton(_ title: String, action: @escaping () -> Void) -> some View {
    Button(action: action) {
      Text(title)
        .font(.system(size: 9.5, weight: .semibold))
        .lineLimit(1)
        .foregroundColor(.accentColor)
    }
    .buttonStyle(.plain)
  }

  /// Downloads never start from a click alone: they always pass the confirmation alert.
  private func requestDownload(_ family: VideoEditorCatalogFontFamily) {
    isShowingLibrary = false
    pendingDownload = family
  }

  /// Applies the downloaded font only if the target still uses the font it had when the
  /// user confirmed, so a choice made while downloading is never overwritten.
  private func startDownload(_ family: VideoEditorCatalogFontFamily) {
    let fontIdAtRequest = currentFontId()
    Task { @MainActor in
      try? await fontManager.downloadCatalogFont(family)
      guard fontManager.downloadedCatalogIds.contains(family.id),
            let current = currentFontId(),
            current == fontIdAtRequest,
            current != family.id
      else { return }
      onSelect(family.id)
    }
  }

  private func importFonts() {
    let panel = NSOpenPanel()
    panel.canChooseFiles = true
    panel.canChooseDirectories = false
    panel.allowsMultipleSelection = true
    panel.allowedContentTypes = [
      .font,
      UTType(filenameExtension: "ttf") ?? .font,
      UTType(filenameExtension: "otf") ?? .font,
      UTType(filenameExtension: "ttc") ?? .font,
    ]
    guard panel.runModal() == .OK, !panel.urls.isEmpty else { return }
    let urls = panel.urls
    Task { @MainActor in
      if let importedId = await fontManager.importFontFilesAsync(from: urls) {
        onSelect(importedId)
        isShowingLibrary = false
      }
    }
  }
}
