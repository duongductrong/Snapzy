//
//  VideoEditorFontLicenseSheet.swift
//  Snapzy
//
//  Shows the `OFL.txt` stored next to a downloaded SIL OFL 1.1 catalog font family.
//

import SwiftUI

struct VideoEditorFontLicenseSheet: View {
  let family: VideoEditorCatalogFontFamily
  let onDone: () -> Void

  @ObservedObject private var fontManager = VideoEditorFontManager.shared

  var body: some View {
    let text = fontManager.licenseText(for: family.id) ?? L10n.VideoEditor.fontSourceAttribution
    VStack(alignment: .leading, spacing: 10) {
      HStack {
        VStack(alignment: .leading, spacing: 2) {
          Text("\(family.displayName) — \(L10n.VideoEditor.fontLicenseButton)")
            .font(.system(size: 13, weight: .semibold))
          Text(L10n.VideoEditor.fontSourceAttribution)
            .font(.system(size: 10.5))
            .foregroundColor(.secondary)
        }
        Spacer()
        Button(L10n.Common.done, action: onDone)
          .keyboardShortcut(.cancelAction)
      }

      Divider()

      ScrollView {
        Text(text)
          .font(.system(size: 11, design: .monospaced))
          .textSelection(.enabled)
          .frame(maxWidth: .infinity, alignment: .leading)
          .padding(8)
      }
      .background(Color.primary.opacity(0.04), in: Radius.rect(Radius.ornament))
    }
    .padding(16)
    .frame(width: 520, height: 420)
  }
}
