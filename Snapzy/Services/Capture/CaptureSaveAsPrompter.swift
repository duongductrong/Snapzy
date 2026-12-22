//
//  CaptureSaveAsPrompter.swift
//  Snapzy
//
//  After Capture "Ask where to save" (#822): the Save panel shown after a
//  standard capture. Picks a destination only; `PostCaptureActionHandler`
//  moves the temp capture there. Panels run one at a time: a capture that
//  finishes while a panel is open waits for it.
//

import AppKit
import UniformTypeIdentifiers

@MainActor
protocol CaptureSaveAsPrompting: AnyObject {
  /// Name and folder for one capture; `nil` when cancelled.
  func chooseDestination(for url: URL, type: CaptureType) async -> URL?
  /// One folder for several captures (multi-display fullscreen); `nil` when cancelled.
  func chooseFolder(forCount count: Int, type: CaptureType) async -> URL?
  /// Persists the folder after a move succeeds so cancelled, temp, or failed
  /// destinations never become the next panel's default folder.
  func rememberDirectory(_ directory: URL, for type: CaptureType)
}

@MainActor
final class CaptureSaveAsPrompter: CaptureSaveAsPrompting {
  static let shared = CaptureSaveAsPrompter()

  private let fileAccess: SandboxFileAccessing
  private let defaults: UserDefaults
  /// Shows a configured panel; a seam so tests run without AppKit panels.
  private let present: @MainActor (NSSavePanel) async -> URL?
  /// Last queued prompt; the next one awaits it.
  private var tail: Task<Void, Never>?

  init(
    fileAccess: SandboxFileAccessing = SandboxFileAccessManager.shared,
    defaults: UserDefaults = .standard,
    present: (@MainActor (NSSavePanel) async -> URL?)? = nil
  ) {
    self.fileAccess = fileAccess
    self.defaults = defaults
    self.present = present ?? Self.presentPanel
  }

  /// Explicit and nonisolated: the synthesized main-actor deinit hops through the
  /// back-deployed swift_task_deinitOnExecutor, which aborts on macOS 13-15 (#668).
  nonisolated deinit {}

  func chooseDestination(for url: URL, type: CaptureType) async -> URL? {
    await enqueue { [self] in
      let panel = NSSavePanel()
      panel.message = type == .screenshot
        ? L10n.AfterCapture.savePanelMessageScreenshot
        : L10n.AfterCapture.savePanelMessageRecording
      panel.nameFieldStringValue = url.lastPathComponent
      if let contentType = UTType(filenameExtension: url.pathExtension) {
        // Same format as the capture: the file is moved, never re-encoded.
        panel.allowedContentTypes = [contentType]
      }
      panel.canCreateDirectories = true
      panel.isExtensionHidden = false
      panel.directoryURL = initialDirectory(for: type)
      return await present(panel)
    }
  }

  func chooseFolder(forCount count: Int, type: CaptureType) async -> URL? {
    await enqueue { [self] in
      let panel = NSOpenPanel()
      panel.message = L10n.AfterCapture.folderPanelMessage(count)
      panel.prompt = L10n.AfterCapture.folderPanelPrompt
      panel.canChooseDirectories = true
      panel.canChooseFiles = false
      panel.allowsMultipleSelection = false
      panel.canCreateDirectories = true
      panel.directoryURL = initialDirectory(for: type)
      return await present(panel)
    }
  }

  func rememberDirectory(_ directory: URL, for type: CaptureType) {
    defaults.set(directory.path, forKey: Self.lastDirectoryKey(type))
  }

  // MARK: - Private

  private func enqueue(_ body: @escaping @MainActor () async -> URL?) async -> URL? {
    let previous = tail
    let task = Task { @MainActor in
      await previous?.value
      return await body()
    }
    tail = Task { @MainActor in _ = await task.value }
    return await task.value
  }

  /// Menu-bar app: activate first or the panel opens behind the frontmost app.
  private static func presentPanel(_ panel: NSSavePanel) async -> URL? {
    NSApp.activate(ignoringOtherApps: true)
    return await withCheckedContinuation { continuation in
      panel.begin { response in
        continuation.resume(returning: response == .OK ? panel.url : nil)
      }
    }
  }

  /// Last folder used for this capture type while it still exists (an
  /// unmounted drive falls back), else the export folder.
  private func initialDirectory(for type: CaptureType) -> URL {
    if let path = defaults.string(forKey: Self.lastDirectoryKey(type)) {
      var isDirectory: ObjCBool = false
      if FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory), isDirectory.boolValue {
        return URL(fileURLWithPath: path, isDirectory: true)
      }
    }
    return fileAccess.resolvedExportDirectoryURL()
  }

  static func lastDirectoryKey(_ type: CaptureType) -> String {
    "afterCapture.saveAs.lastDirectory.\(type.rawValue)"
  }
}
