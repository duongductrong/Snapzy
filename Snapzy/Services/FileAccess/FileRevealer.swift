//
//  FileRevealer.swift
//  Snapzy
//
//  Shows files in Finder with scoped access. One entry point for History,
//  Quick Access and automation "Reveal" steps.
//

import AppKit
import Foundation

@MainActor
enum FileRevealer {
  @discardableResult
  static func reveal(
    _ urls: [URL],
    activateViewer: ([URL]) -> Void = { NSWorkspace.shared.activateFileViewerSelecting($0) }
  ) -> Bool {
    let existing = urls.filter { FileManager.default.fileExists(atPath: $0.path) }
    guard !existing.isEmpty else {
      DiagnosticLogger.shared.log(.warning, .action, "Reveal in Finder skipped; file missing")
      return false
    }
    let accesses = existing.map { SandboxFileAccessManager.shared.beginAccessingURL($0) }
    defer { accesses.forEach { $0.stop() } }
    activateViewer(existing)
    return true
  }
}
