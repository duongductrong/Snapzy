//
//  VideoEditorFontLibraryPopover.swift
//  Snapzy
//
//  Shared font library used by the Captions panel and the Text Studio inspector:
//  macOS system font first, installed families, opt-in OFL catalog (downloads only
//  through the host's confirmation), and user-imported font files.
//

import SwiftUI

struct VideoEditorFontLibraryPopover: View {
  let selectedFontId: String
  let onSelect: (String) -> Void
  let onImport: () -> Void
  let onRequestDownload: (VideoEditorCatalogFontFamily) -> Void
  let onShowLicense: (VideoEditorCatalogFontFamily) -> Void

  @ObservedObject private var fontManager = VideoEditorFontManager.shared
  @State private var query = ""

  private var trimmedQuery: String {
    query.trimmingCharacters(in: .whitespacesAndNewlines)
  }

  private func matches(_ text: String) -> Bool {
    trimmedQuery.isEmpty || text.localizedCaseInsensitiveContains(trimmedQuery)
  }

  var body: some View {
    let installed = fontManager.installedFamilies.filter { matches($0.familyName) }
    let catalog = VideoEditorFontManager.curatedCatalog.filter { matches($0.displayName) || matches($0.categoryLabel) }
    let imported = fontManager.importedFonts.filter { matches($0.displayName) }
    let warnings = VideoEditorFontManager.curatedCatalog.filter { fontManager.integrityWarningIds.contains($0.id) }

    VStack(alignment: .leading, spacing: 8) {
      header
      searchField
      ForEach(warnings) { family in
        VideoEditorFontIntegrityWarningRow(
          family: family,
          onDownloadAgain: { onRequestDownload(family) },
          onDismiss: { fontManager.dismissIntegrityWarning(family.id) }
        )
      }
      Divider()

      ScrollView(.vertical, showsIndicators: true) {
        LazyVStack(alignment: .leading, spacing: 3.5) {
          if matches(L10n.VideoEditor.systemFontDisplayName) {
            VideoEditorFontRow(
              id: VideoEditorFontResolver.defaultFamilyId,
              name: L10n.VideoEditor.systemFontDisplayName,
              subtitle: L10n.VideoEditor.fontSubtitleSystem,
              useResolvedPreview: false,
              isSelected: selectedFontId == VideoEditorFontResolver.defaultFamilyId || selectedFontId.isEmpty
            ) { onSelect(VideoEditorFontResolver.defaultFamilyId) }
          }

          if !installed.isEmpty {
            sectionTitle(L10n.VideoEditor.installedFontsSection)
            ForEach(installed) { family in
              VideoEditorFontRow(
                id: family.id,
                name: family.familyName,
                subtitle: family.familyName,
                useResolvedPreview: true,
                isSelected: selectedFontId == family.id
              ) { onSelect(family.id) }
            }
          }

          if !catalog.isEmpty {
            VStack(alignment: .leading, spacing: 1.5) {
              Text(L10n.VideoEditor.oflFontsSection)
                .font(.system(size: 9.5, weight: .semibold))
                .foregroundColor(SidebarColors.labelTertiary)
              Text(L10n.VideoEditor.fontSourceAttribution)
                .font(.system(size: 8.5))
                .foregroundColor(.secondary)
            }
            .padding(.horizontal, 4)
            .padding(.top, 5)
            ForEach(catalog) { item in
              VideoEditorCatalogFontRow(
                item: item,
                isSelected: selectedFontId == item.id,
                onSelect: { onSelect(item.id) },
                onRequestDownload: { onRequestDownload(item) },
                onShowLicense: { onShowLicense(item) }
              )
            }
          }

          if !imported.isEmpty {
            sectionTitle(L10n.VideoEditor.importedFontsSection)
            ForEach(imported) { custom in
              VideoEditorFontRow(
                id: custom.id,
                name: custom.displayName,
                subtitle: L10n.VideoEditor.fontSubtitleImportedFile,
                useResolvedPreview: true,
                isSelected: selectedFontId == custom.id
              ) { onSelect(custom.id) }
            }
          }
        }
      }
      .frame(maxHeight: 280)

      if let error = fontManager.lastErrorMessage {
        Text(error)
          .font(.system(size: 10))
          .foregroundColor(.red)
          .lineLimit(3)
      }
    }
    .padding(11)
    .frame(width: 284)
  }

  private var header: some View {
    HStack {
      Text(L10n.VideoEditor.fontLibraryButton)
        .font(.system(size: 12, weight: .semibold))
      Spacer()
      Button(action: onImport) {
        HStack(spacing: 4) {
          Image(systemName: "plus.circle.fill")
            .font(.system(size: 10.5, weight: .semibold))
          Text(L10n.VideoEditor.fontImportLocalFile)
            .font(.system(size: 10.5, weight: .semibold))
            .lineLimit(1)
        }
        .foregroundColor(.accentColor)
      }
      .buttonStyle(.plain)
      .accessibilityIdentifier("video-editor.import-local-font-button")
    }
  }

  private var searchField: some View {
    HStack(spacing: 6) {
      Image(systemName: "magnifyingglass")
        .font(.system(size: 10, weight: .medium))
        .foregroundColor(.secondary)
      TextField(L10n.VideoEditor.fontSearchPlaceholder, text: $query)
        .textFieldStyle(.plain)
        .font(.system(size: 11))
      if !query.isEmpty {
        Button {
          query = ""
        } label: {
          Image(systemName: "xmark.circle.fill")
            .font(.system(size: 10))
            .foregroundColor(.secondary)
        }
        .buttonStyle(.plain)
      }
    }
    .padding(.horizontal, 8)
    .frame(height: 26)
    .background(
      Radius.controlRect(forHeight: 26)
        .fill(Color.primary.opacity(0.05))
        .overlay(Radius.controlRect(forHeight: 26).strokeBorder(Color.primary.opacity(0.10), lineWidth: 0.5))
    )
  }

  private func sectionTitle(_ text: String) -> some View {
    Text(text)
      .font(.system(size: 9.5, weight: .semibold))
      .foregroundColor(SidebarColors.labelTertiary)
      .padding(.horizontal, 4)
      .padding(.top, 4)
  }
}
