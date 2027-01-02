//
//  HistoryWindowController.swift
//  Snapzy
//
//  Manages the capture history browser window lifecycle
//

import AppKit
import Carbon.HIToolbox
import UniformTypeIdentifiers

extension Notification.Name {
  static let historyCopySelection = Notification.Name("historyCopySelection")
  static let historyActivateSelection = Notification.Name("historyActivateSelection")
  static let historyDeleteSelection = Notification.Name("historyDeleteSelection")
  static let historySelectAll = Notification.Name("historySelectAll")
  static let historyMoveFocus = Notification.Name("historyMoveFocus")
}

final class HistoryWindow: NSWindow {
  override func performKeyEquivalent(with event: NSEvent) -> Bool {
    guard event.type == .keyDown else {
      return super.performKeyEquivalent(with: event)
    }

    let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)

    if event.keyCode == 8 && flags == .command {
      if isTextInputActive {
        return super.performKeyEquivalent(with: event)
      }

      NotificationCenter.default.post(name: .historyCopySelection, object: self)
      return true
    }

    if event.keyCode == 0 && flags == .command {
      if isTextInputActive {
        return super.performKeyEquivalent(with: event)
      }

      NotificationCenter.default.post(name: .historySelectAll, object: self)
      return true
    }

    if HistoryFloatingManager.shared.isToggleModeShortcutEnabled,
       let toggleShortcut = HistoryFloatingManager.shared.toggleModeShortcut,
       let eventShortcut = ShortcutConfig(from: event) {
      if eventShortcut.keyCode == toggleShortcut.keyCode && eventShortcut.modifiers == toggleShortcut.modifiers {
        if isTextInputActive {
          return super.performKeyEquivalent(with: event)
        }
        HistoryFloatingManager.shared.togglePresentationMode()
        return true
      }
    }

    return super.performKeyEquivalent(with: event)
  }

  override func keyDown(with event: NSEvent) {
    let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)

    if !isTextInputActive, flags.isEmpty, (event.keyCode == 51 || event.keyCode == 117) {
      NotificationCenter.default.post(name: .historyDeleteSelection, object: self)
      return
    }

    super.keyDown(with: event)
  }

  private var isTextInputActive: Bool {
    guard let responder = firstResponder else { return false }
    return responder is NSTextView || responder is NSTextField
  }
}

/// Manages the capture history browser window
@MainActor
final class HistoryWindowController {
  static let shared = HistoryWindowController()

  private init() {}

  func showWindow() {
    DiagnosticLogger.shared.log(.info, .history, "History window requested")
    HistoryFloatingManager.shared.showExpanded()
    NSApp.activate(ignoringOtherApps: true)
  }

  func hideWindow() {
    DiagnosticLogger.shared.log(.debug, .history, "History window hide requested")
    HistoryFloatingManager.shared.hide()
  }

  func copyToClipboard(_ records: [CaptureHistoryRecord]) {
    let existingRecords = records.filter(\.fileExists)
    guard !existingRecords.isEmpty else {
      DiagnosticLogger.shared.log(
        .warning,
        .clipboard,
        "History clipboard copy skipped; no existing files",
        context: ["requestedCount": "\(records.count)"]
      )
      return
    }

    if existingRecords.count == 1, let record = existingRecords.first {
      switch record.captureType {
      case .screenshot, .gif:
        ClipboardHelper.copyImage(from: record.fileURL)
      case .video:
        ClipboardHelper.copyMediaFile(from: record.fileURL)
      }
    } else {
      ClipboardHelper.copyFileURLs(existingRecords.map(\.fileURL))
    }

    AppToastManager.shared.show(
      message: L10n.Common.copiedToClipboard,
      style: .success,
      duration: 1.6,
      variant: .compact
    )
    DiagnosticLogger.shared.log(
      .info,
      .clipboard,
      "History copied selection to clipboard",
      context: [
        "requestedCount": "\(records.count)",
        "copiedCount": "\(existingRecords.count)",
        "multiItem": existingRecords.count > 1 ? "true" : "false",
      ]
    )
  }

  enum HistoryOpenResolution: Equatable {
    case openProject(URL)
    case missingLinkedProject(displayName: String, hasOriginalFile: Bool)
    case openCaptureFile
    case unavailable
  }

  func resolveOpenAction(
    for record: CaptureHistoryRecord,
    preferLinkedProject: Bool = true
  ) -> HistoryOpenResolution {
    if record.captureType == .video, preferLinkedProject, record.hasLinkedProject {
      if let projectURL = CaptureHistoryStore.shared.resolveAndHealProjectURL(for: record) {
        return .openProject(projectURL)
      }
      return .missingLinkedProject(
        displayName: record.linkedProjectDisplayName
          ?? SnapzyProjectPackage.suggestedProjectFilename(for: record.fileURL),
        hasOriginalFile: record.fileExists
      )
    }
    return record.fileExists ? .openCaptureFile : .unavailable
  }

  func openItem(_ record: CaptureHistoryRecord, preferLinkedProject: Bool = true) {
    switch resolveOpenAction(for: record, preferLinkedProject: preferLinkedProject) {
    case .openProject(let projectURL):
      HistoryFloatingManager.shared.hide()
      DiagnosticLogger.shared.log(
        .info,
        .history,
        "History opening linked .snapzy project",
        context: [
          "fileName": record.fileName,
          "project": projectURL.lastPathComponent,
        ]
      )
      VideoEditorManager.shared.openProject(at: projectURL)

    case .missingLinkedProject(let displayName, let hasOriginalFile):
      DiagnosticLogger.shared.log(
        .warning,
        .history,
        "History linked .snapzy project missing",
        context: [
          "fileName": record.fileName,
          "project": displayName,
          "hasOriginalFile": hasOriginalFile ? "true" : "false",
        ]
      )
      guard !DatabaseManager.isRunningUnderXCTest else { return }
      presentMissingLinkedProjectAlert(
        for: record,
        projectName: displayName,
        hasOriginalFile: hasOriginalFile
      )

    case .openCaptureFile:
      openOriginalCaptureItem(record)

    case .unavailable:
      DiagnosticLogger.shared.log(
        .warning,
        .history,
        "History open skipped; file missing",
        context: ["fileName": record.fileName, "type": record.captureType.rawValue]
      )
    }
  }

  @discardableResult
  func revealInFinder(
    _ records: [CaptureHistoryRecord],
    reveal: (([URL]) -> Bool)? = nil,
    isPinned: (() -> Bool)? = nil,
    dismiss: (() -> Void)? = nil
  ) -> Bool {
    revealAndDismissIfNeeded(
      records.map(\.fileURL),
      reveal: reveal,
      isPinned: isPinned,
      dismiss: dismiss
    )
  }

  func revealLinkedProject(
    _ record: CaptureHistoryRecord,
    reveal: (([URL]) -> Bool)? = nil,
    isPinned: (() -> Bool)? = nil,
    dismiss: (() -> Void)? = nil
  ) {
    guard record.captureType == .video, record.hasLinkedProject else { return }
    if let projectURL = CaptureHistoryStore.shared.resolveAndHealProjectURL(for: record) {
      revealAndDismissIfNeeded(
        [projectURL],
        reveal: reveal,
        isPinned: isPinned,
        dismiss: dismiss
      )
      return
    }
    guard !DatabaseManager.isRunningUnderXCTest else { return }
    let displayName = record.linkedProjectDisplayName
      ?? SnapzyProjectPackage.suggestedProjectFilename(for: record.fileURL)
    presentMissingLinkedProjectAlert(
      for: record,
      projectName: displayName,
      hasOriginalFile: record.fileExists
    )
  }

  @discardableResult
  private func revealAndDismissIfNeeded(
    _ urls: [URL],
    reveal: (([URL]) -> Bool)?,
    isPinned: (() -> Bool)?,
    dismiss: (() -> Void)?
  ) -> Bool {
    let revealAction = reveal ?? { FileRevealer.reveal($0) }
    guard revealAction(urls) else { return false }
    let pinned = isPinned?() ?? HistoryFloatingManager.shared.isPinned
    if !pinned {
      (dismiss ?? { HistoryFloatingManager.shared.hide() })()
    }
    return true
  }

  private func openOriginalCaptureItem(_ record: CaptureHistoryRecord) {
    guard record.fileExists else { return }
    HistoryFloatingManager.shared.hide()

    Task { @MainActor in
      guard let item = await QuickAccessManager.shared.restoreHistoryItem(record) else {
        return
      }

      switch record.captureType {
      case .screenshot:
        DiagnosticLogger.shared.log(
          .info,
          .history,
          "History opening screenshot through quick access",
          context: ["fileName": record.fileName, "itemId": item.id.uuidString]
        )
        AnnotateManager.shared.openAnnotation(for: item)
      case .video, .gif:
        DiagnosticLogger.shared.log(
          .info,
          .history,
          "History opening media through quick access",
          context: [
            "fileName": record.fileName,
            "type": record.captureType.rawValue,
            "itemId": item.id.uuidString,
          ]
        )
        VideoEditorManager.shared.openEditor(for: item, preferLinkedProject: false)
      }
    }
  }

  private func presentMissingLinkedProjectAlert(
    for record: CaptureHistoryRecord,
    projectName: String,
    hasOriginalFile: Bool
  ) {
    let response = HistoryFloatingManager.shared.performModalInteraction {
      let alert = NSAlert()
      alert.alertStyle = .warning
      alert.messageText = L10n.VideoEditor.projectMissingAlertTitle
      alert.informativeText = L10n.VideoEditor.projectMissingAlertMessage(projectName)
      if hasOriginalFile {
        alert.addButton(withTitle: L10n.VideoEditor.projectMissingOpenOriginalAction)
        alert.addButton(withTitle: L10n.VideoEditor.projectMissingLocateAction)
        alert.addButton(withTitle: L10n.Common.cancel)
      } else {
        alert.addButton(withTitle: L10n.VideoEditor.projectMissingLocateAction)
        alert.addButton(withTitle: L10n.Common.cancel)
      }
      return alert.runModal()
    }

    if hasOriginalFile {
      switch response {
      case .alertFirstButtonReturn:
        CaptureHistoryStore.shared.updateProjectLink(id: record.id, projectURL: nil)
        openOriginalCaptureItem(record)
      case .alertSecondButtonReturn:
        locateLinkedProject(for: record)
      default:
        break
      }
    } else if response == .alertFirstButtonReturn {
      locateLinkedProject(for: record)
    }
  }

  private func locateLinkedProject(for record: CaptureHistoryRecord) {
    let selectedURL: URL? = HistoryFloatingManager.shared.performModalInteraction {
      let panel = NSOpenPanel()
      panel.title = L10n.VideoEditor.projectLocatePanelTitle
      panel.allowsMultipleSelection = false
      panel.canChooseDirectories = false
      panel.canChooseFiles = true
      panel.treatsFilePackagesAsDirectories = false
      panel.allowedContentTypes = [SnapzyProjectPackage.projectUTType]
      guard panel.runModal() == .OK,
            let url = panel.url,
            SnapzyProjectPackage.isProjectURL(url)
      else {
        return nil
      }
      return url
    }

    guard let selectedURL else { return }
    CaptureHistoryStore.shared.updateProjectLink(id: record.id, projectURL: selectedURL)
    HistoryFloatingManager.shared.hide()
    VideoEditorManager.shared.openProject(at: selectedURL)
  }

  @discardableResult
  func deleteRecords(_ records: [CaptureHistoryRecord], asksConfirmation: Bool) -> Int {
    let recordsToDelete = uniqueRecords(records)
    guard !recordsToDelete.isEmpty else { return 0 }

    if asksConfirmation {
      let isConfirmed = HistoryFloatingManager.shared.performModalInteraction {
        confirmDelete(records: recordsToDelete)
      }
      guard isConfirmed else {
        DiagnosticLogger.shared.log(
          .debug,
          .history,
          "History delete cancelled by user",
          context: ["recordCount": "\(recordsToDelete.count)"]
        )
        return 0
      }
    }

    let scopedAccesses = recordsToDelete.map {
      SandboxFileAccessManager.shared.beginAccessingURL($0.fileURL)
    }

    let existingFileURLs = recordsToDelete
      .filter { FileManager.default.fileExists(atPath: $0.filePath) }
      .map(\.fileURL)

    if !existingFileURLs.isEmpty {
      NSWorkspace.shared.recycle(existingFileURLs) { _, error in
        scopedAccesses.forEach { $0.stop() }
        guard let error else { return }
        MainActor.assumeIsolated {
          DiagnosticLogger.shared.logError(
            .fileAccess,
            error,
            "History recycle files failed",
            context: ["fileCount": "\(existingFileURLs.count)"]
          )
        }
      }
    } else {
      scopedAccesses.forEach { $0.stop() }
    }

    let ids = recordsToDelete.map(\.id)
    CaptureHistoryStore.shared.remove(ids: ids)
    ids.forEach { HistoryThumbnailGenerator.shared.deleteThumbnail(for: $0) }
    recordsToDelete
      .filter { $0.captureType == .screenshot }
      .forEach { AnnotationSessionStore.shared.deleteSession(for: $0.fileURL) }

    AppToastManager.shared.show(
      message: L10n.PreferencesHistory.deletedCaptures(recordsToDelete.count),
      style: .success,
      duration: 1.7,
      variant: .compact
    )

    DiagnosticLogger.shared.log(
      .info,
      .history,
      "History records deleted",
      context: [
        "recordCount": "\(recordsToDelete.count)",
        "fileCount": "\(existingFileURLs.count)",
      ]
    )
    return recordsToDelete.count
  }

  private func uniqueRecords(_ records: [CaptureHistoryRecord]) -> [CaptureHistoryRecord] {
    var seenIds = Set<UUID>()
    return records.filter { record in
      seenIds.insert(record.id).inserted
    }
  }

  /// Moves every history capture to Trash after one confirmation. Returns the number removed.
  @discardableResult
  func clearAllHistory() -> Int {
    let records = CaptureHistoryStore.shared.records
    guard !records.isEmpty else { return 0 }

    let isConfirmed = HistoryFloatingManager.shared.performModalInteraction {
      let alert = NSAlert()
      alert.messageText = L10n.PreferencesHistory.clearHistoryAlertTitle
      alert.informativeText = L10n.PreferencesHistory.clearHistoryAlertMessage
      alert.alertStyle = .warning
      alert.addButton(withTitle: L10n.PreferencesHistory.clearHistoryConfirm)
      alert.addButton(withTitle: L10n.Common.cancel)
      return alert.runModal() == .alertFirstButtonReturn
    }
    guard isConfirmed else { return 0 }

    return deleteRecords(records, asksConfirmation: false)
  }

  private func confirmDelete(records: [CaptureHistoryRecord]) -> Bool {
    let alert = NSAlert()
    alert.messageText = L10n.PreferencesHistory.deleteSelectedAlertTitle
    alert.informativeText = L10n.PreferencesHistory.deleteSelectedAlertMessage(records.count)
    alert.alertStyle = .warning
    alert.addButton(withTitle: L10n.Common.deleteAction)
    alert.addButton(withTitle: L10n.Common.cancel)

    return alert.runModal() == .alertFirstButtonReturn
  }
}
