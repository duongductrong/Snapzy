//
//  VideoEditorFontLibraryRows.swift
//  Snapzy
//
//  Rows of the shared Video Editor font library: a selectable font, an opt-in OFL
//  catalog family (download / license / select), and a launch integrity warning.
//

import SwiftUI

struct VideoEditorFontRow: View {
  let id: String
  let name: String
  let subtitle: String
  let useResolvedPreview: Bool
  let isSelected: Bool
  let action: () -> Void

  var body: some View {
    Button(action: action) {
      HStack(spacing: 6) {
        VStack(alignment: .leading, spacing: 1) {
          Text(name)
            .font(
              useResolvedPreview
                ? Font(VideoEditorFontResolver.cachedPreviewFont(familyId: id, size: 12, weight: 600, italic: false))
                : .system(size: 12, weight: .semibold)
            )
            .foregroundColor(.primary)
            .lineLimit(1)
          if subtitle != name {
            Text(subtitle)
              .font(.system(size: 9.5))
              .foregroundColor(.secondary)
              .lineLimit(1)
          }
        }
        Spacer()
        if isSelected { VideoEditorFontSelectedMark() }
      }
      .padding(.horizontal, 8)
      .padding(.vertical, 6)
      .background(VideoEditorFontRowBackground(isSelected: isSelected))
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityIdentifier("video-editor.font-item.\(id)")
  }
}

struct VideoEditorCatalogFontRow: View {
  let item: VideoEditorCatalogFontFamily
  let isSelected: Bool
  let onSelect: () -> Void
  let onRequestDownload: () -> Void
  let onShowLicense: () -> Void

  @ObservedObject private var fontManager = VideoEditorFontManager.shared

  var body: some View {
    let isDownloaded = fontManager.downloadedCatalogIds.contains(item.id)
    HStack(spacing: 6) {
      Button(action: onSelect) {
        VStack(alignment: .leading, spacing: 1) {
          Text(item.displayName)
            .font(
              isDownloaded
                ? Font(VideoEditorFontResolver.cachedPreviewFont(
                  familyId: item.id,
                  size: 12,
                  weight: 600,
                  italic: false
                ))
                : .system(size: 12, weight: .medium)
            )
            .foregroundColor(isDownloaded ? .primary : SidebarColors.labelSecondary)
            .lineLimit(1)
          Text("\(item.categoryLabel) · SIL OFL 1.1")
            .font(.system(size: 9.5))
            .foregroundColor(.secondary)
            .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .disabled(!isDownloaded)

      if fontManager.downloadingIds.contains(item.id) {
        ProgressView().controlSize(.small)
      } else if isDownloaded {
        Button(action: onShowLicense) {
          Image(systemName: "doc.text")
            .font(.system(size: 10.5, weight: .medium))
            .foregroundColor(.secondary)
            .frame(width: 20, height: 20)
        }
        .buttonStyle(.plain)
        .help(L10n.VideoEditor.fontLicenseButton)
        .accessibilityLabel(L10n.VideoEditor.fontLicenseButton)
        if isSelected { VideoEditorFontSelectedMark() }
      } else {
        Button(action: onRequestDownload) {
          HStack(spacing: 3) {
            Image(systemName: "arrow.down.circle")
              .font(.system(size: 10, weight: .semibold))
            Text(L10n.VideoEditor.fontDownloadOFLButton)
              .font(.system(size: 9.5, weight: .semibold))
              .lineLimit(1)
          }
          .foregroundColor(.accentColor)
          .padding(.horizontal, 7)
          .padding(.vertical, 3.5)
          .background(Color.accentColor.opacity(0.11), in: Radius.rect(Radius.ornament))
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("video-editor.download-ofl-font.\(item.id)")
      }
    }
    .padding(.horizontal, 8)
    .padding(.vertical, 6)
    .background(VideoEditorFontRowBackground(isSelected: isSelected))
    .accessibilityIdentifier("video-editor.catalog-font-item.\(item.id)")
  }
}

/// Shown when a downloaded family failed its launch-time SHA-256 check and was removed.
struct VideoEditorFontIntegrityWarningRow: View {
  let family: VideoEditorCatalogFontFamily
  let onDownloadAgain: () -> Void
  let onDismiss: () -> Void

  var body: some View {
    HStack(alignment: .top, spacing: 6) {
      Image(systemName: "exclamationmark.shield.fill")
        .font(.system(size: 10, weight: .semibold))
        .foregroundColor(.orange)
      VStack(alignment: .leading, spacing: 3) {
        Text(L10n.VideoEditor.fontIntegrityWarning(family.displayName))
          .font(.system(size: 10, weight: .medium))
          .fixedSize(horizontal: false, vertical: true)
        Button(L10n.VideoEditor.fontDownloadAgainButton, action: onDownloadAgain)
          .buttonStyle(.plain)
          .font(.system(size: 10, weight: .semibold))
          .foregroundColor(.accentColor)
      }
      Spacer(minLength: 4)
      Button(action: onDismiss) {
        Image(systemName: "xmark").font(.system(size: 9, weight: .semibold)).foregroundColor(.secondary)
      }
      .buttonStyle(.plain)
      .accessibilityLabel(L10n.VideoEditor.fontDismissWarning)
    }
    .padding(8)
    .background(Color.orange.opacity(0.10), in: Radius.rect(Radius.ornament))
    .accessibilityIdentifier("video-editor.font-integrity-warning.\(family.id)")
  }
}

private struct VideoEditorFontSelectedMark: View {
  var body: some View {
    Image(systemName: "checkmark.circle.fill")
      .font(.system(size: 12))
      .foregroundColor(.accentColor)
  }
}

private struct VideoEditorFontRowBackground: View {
  let isSelected: Bool

  var body: some View {
    Radius.controlRect(forHeight: 24)
      .fill(isSelected ? Color.accentColor.opacity(0.12) : Color.primary.opacity(0.03))
  }
}
