//
//  LaunchRecoveryAlert.swift
//  Snapzy
//

import AppKit

/// Build the prompts separately from the launch flow so they can be checked
/// without opening, repairing or moving the user's database.
@MainActor
enum LaunchRecoveryAlert {
  private typealias Copy = L10n.LaunchRecovery

  static func migration(error: Error, note: String?) -> NSAlert {
    make(
      title: Copy.migration,
      paragraphs: [Copy.migrationReason, error.localizedDescription, note, Copy.migrationOptions],
      buttons: [Copy.retry, Copy.fresh + "…", L10n.Menu.quitSnapzy]
    )
  }

  static func confirmStartFresh(error: Error, path: String) -> NSAlert {
    make(
      title: Copy.freshTitle,
      paragraphs: [Copy.freshDetails, displayPath(path), error.localizedDescription],
      buttons: [Copy.fresh, L10n.Common.cancel]
    )
  }

  static func database(error: Error, path: String, note: String?) -> NSAlert {
    make(
      title: Copy.database,
      paragraphs: [Copy.databaseReason, displayPath(path), error.localizedDescription, note, Copy.databaseOptions],
      buttons: [Copy.repair, Copy.reset + "…", L10n.Menu.quitSnapzy]
    )
  }

  static func confirmReset(error: Error, path: String) -> NSAlert {
    make(
      title: Copy.resetTitle,
      paragraphs: [Copy.resetDetails, displayPath(path), error.localizedDescription],
      buttons: [Copy.reset, L10n.Common.cancel]
    )
  }

  /// Keep separators and file names in filesystem order in a right-to-left paragraph.
  private static func displayPath(_ path: String) -> String {
    "\u{2066}\(path)\u{2069}"
  }

  private static func make(title: String, paragraphs: [String?], buttons: [String]) -> NSAlert {
    let alert = NSAlert()
    alert.alertStyle = .critical
    alert.messageText = title
    alert.informativeText = paragraphs.compactMap { $0 }.joined(separator: "\n\n")
    for button in buttons {
      alert.addButton(withTitle: button)
    }
    return alert
  }
}
