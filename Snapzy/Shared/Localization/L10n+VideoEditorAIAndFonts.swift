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
