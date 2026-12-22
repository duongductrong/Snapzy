//
//  CaptureFileRenamePrompt.swift
//  Snapzy
//
//  "Rename…" dialog for History and Quick Access. A modal alert keeps the
//  text field's keystrokes away from the floating panels' shortcuts. A failed
//  rename re-asks with the typed name and the reason, so nothing is lost.
//

import AppKit

@MainActor
enum CaptureFileRenamePrompt {
  /// Asks for a new name for `url` and renames it. A Quick Access card showing
  /// the file keeps its auto-dismiss countdown on hold while the dialog is open,
  /// so the card (and a temp capture) cannot vanish under it.
  /// - Returns: the renamed URL, or `nil` when cancelled or refused.
  @discardableResult
  static func run(for url: URL) -> URL? {
    guard FileManager.default.fileExists(atPath: url.path) else {
      showFailure(.sourceMissing)
      return nil
    }
    // An open editor saves back to the path it was opened with.
    guard !AnnotateManager.shared.isEditingFile(url), !VideoEditorManager.shared.isEditingFile(url) else {
      showFailure(.openInEditor)
      return nil
    }

    let quickAccess = QuickAccessManager.shared
    let quickAccessItem = quickAccess.items.first { $0.url.standardizedFileURL == url.standardizedFileURL }
    // A conversion or optimization still writes to the old path.
    guard quickAccessItem?.processingState ?? .idle == .idle else {
      showFailure(.busy)
      return nil
    }
    let quickAccessItemID = quickAccessItem?.id
    if let quickAccessItemID { quickAccess.pauseCountdownForActivity(quickAccessItemID) }
    defer {
      if let quickAccessItemID { quickAccess.resumeCountdownForActivity(quickAccessItemID) }
    }

    var proposedName = CaptureFileRenameService.editableName(for: url)
    var failureMessage: String?
    while let name = askForName(fileName: url.lastPathComponent, proposedName: proposedName, failureMessage: failureMessage) {
      do {
        let renamedURL = try CaptureFileRenameService.rename(url, to: name)
        if renamedURL != url {
          AppToastManager.shared.show(
            message: L10n.CaptureRename.renamedToast(renamedURL.lastPathComponent),
            style: .success
          )
        }
        return renamedURL
      } catch let error as CaptureFileRenameError where error == .sourceMissing {
        showFailure(error)
        return nil
      } catch {
        proposedName = name
        failureMessage = error.localizedDescription
      }
    }
    return nil
  }

  private static func askForName(fileName: String, proposedName: String, failureMessage: String?) -> String? {
    let alert = NSAlert()
    alert.alertStyle = failureMessage == nil ? .informational : .warning
    alert.messageText = L10n.CaptureRename.title
    alert.informativeText = failureMessage ?? L10n.CaptureRename.message(fileName)
    alert.addButton(withTitle: L10n.CaptureRename.confirm)
    alert.addButton(withTitle: L10n.Common.cancel)

    let field = NSTextField(string: proposedName)
    field.frame = NSRect(x: 0, y: 0, width: 300, height: 24)
    field.usesSingleLineMode = true
    field.cell?.isScrollable = true
    field.cell?.wraps = false
    alert.accessoryView = field
    alert.window.initialFirstResponder = field

    NSApp.activate(ignoringOtherApps: true)
    guard alert.runModal() == .alertFirstButtonReturn else { return nil }
    return field.stringValue
  }

  private static func showFailure(_ error: CaptureFileRenameError) {
    AppToastManager.shared.show(message: error.localizedDescription, style: .warning)
  }
}
