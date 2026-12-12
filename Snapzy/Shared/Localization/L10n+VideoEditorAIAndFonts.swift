//
//  L10n+VideoEditorAIAndFonts.swift
//  Snapzy
//
//  Localized strings for opt-in SIL OFL 1.1 font downloads and AI timeline gap tools.
//

import Foundation

extension L10n.VideoEditor {
  nonisolated static let oflFontsSection = L10n.string(
    "video-editor.ofl-fonts-section",
    defaultValue: "Downloadable Open Fonts (SIL OFL 1.1)",
    comment: "Section header in the Video Editor font picker for opt-in downloadable SIL Open Font License 1.1 fonts"
  )

  nonisolated static let fontDownloadOFLButton = L10n.string(
    "video-editor.font-download-ofl-button",
    defaultValue: "Download (OFL)",
    comment: "Button label to explicitly download a curated SIL Open Font License 1.1 font family"
  )

  nonisolated static let fontLicenseButton = L10n.string(
    "video-editor.font-license-button",
    defaultValue: "OFL License",
    comment: "Button and sheet title for viewing the downloaded SIL Open Font License 1.1 text"
  )

  nonisolated static let fontSourceAttribution = L10n.string(
    "video-editor.font-source-attribution",
    defaultValue: "Source: github.com/google/fonts @ 50268007 (SHA-256 verified)",
    comment: "Attribution subtitle disclosing the pinned Google Fonts commit and SHA-256 verification for opt-in OFL font downloads"
  )

  nonisolated static let aiStepClosedGaps = L10n.string(
    "video-editor.ai-step-closed-gaps",
    defaultValue: "Closed timeline gaps",
    comment: "AI transcript step row when empty timeline gaps were closed"
  )
}

extension L10n.VideoEditor {
  nonisolated static let fontSubtitleSystem = L10n.string(
    "video-editor.font-subtitle-system",
    defaultValue: "macOS System",
    comment: "Subtitle under the macOS system font row in the Video Editor font library"
  )

  nonisolated static let fontSubtitleImportedFile = L10n.string(
    "video-editor.font-subtitle-imported-file",
    defaultValue: "TTF / OTF",
    comment: "Subtitle under a user-imported font file row in the Video Editor font library"
  )

  nonisolated static func fontDownloadConfirmTitle(_ familyName: String) -> String {
    L10n.format(
      "video-editor.font-download-confirm-title",
      defaultValue: "Download %@?",
      comment: "Title of the confirmation shown before downloading an OFL font family. %@ is the font family name.",
      familyName
    )
  }

  nonisolated static func fontDownloadConfirmMessage(_ familyName: String, commit: String) -> String {
    L10n.format(
      "video-editor.font-download-confirm-message",
      defaultValue: "%@ is licensed under the SIL Open Font License 1.1. It will be downloaded from "
        + "github.com/google/fonts (commit %@), verified with SHA-256, and stored only on this Mac for your "
        + "own use. Snapzy does not bundle or redistribute this font.",
      comment: "Body of the confirmation shown before downloading an OFL font family. First %@ is the font family name, second %@ is the short pinned commit id.",
      familyName,
      commit
    )
  }

  nonisolated static let fontDownloadConfirmButton = L10n.string(
    "video-editor.font-download-confirm-button",
    defaultValue: "Download",
    comment: "Confirm button that starts downloading an OFL font family"
  )

  nonisolated static func fontIntegrityWarning(_ familyName: String) -> String {
    L10n.format(
      "video-editor.font-integrity-warning",
      defaultValue: "%@ failed an integrity check and was removed.",
      comment: "Warning in the font library when a downloaded font failed its launch-time SHA-256 check and was removed. %@ is the font family name.",
      familyName
    )
  }

  nonisolated static let fontDownloadAgainButton = L10n.string(
    "video-editor.font-download-again-button",
    defaultValue: "Download Again",
    comment: "Button to download a font family again after it failed an integrity check"
  )

  nonisolated static let fontDismissWarning = L10n.string(
    "video-editor.font-dismiss-warning",
    defaultValue: "Dismiss",
    comment: "Accessibility label for dismissing a font integrity warning"
  )
}
