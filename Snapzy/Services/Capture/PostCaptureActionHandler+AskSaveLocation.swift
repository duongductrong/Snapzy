//
//  PostCaptureActionHandler+AskSaveLocation.swift
//  Snapzy
//
//  After Capture "Ask where to save" (#822). With it on, Save is off, so the
//  capture sits in the temp folder; before the default automation runs, the
//  Save panel picks a name and folder and the file moves there. Every later
//  step (preset, copy, Quick Access, Annotate, History) sees the final path.
//  Cancel or a failed move keeps the temp file: the capture is never lost.
//

import Foundation

extension PostCaptureActionHandler {
  /// The capture URLs the default automation should run on.
  /// - Parameter updatingCards: a Quick Access card already shows the temp
  ///   file (GIF / studio recording flows); point it at the moved file.
  func resolveAskedDestinations(
    _ urls: [URL],
    automation: Automation,
    type: CaptureType,
    updatingCards: Bool = false
  ) async -> [URL] {
    guard automation.captureSpec?.askSaveLocation == true,
          let saveAsPrompter,
          let tempCaptures,
          !urls.isEmpty,
          urls.allSatisfy({
            tempCaptures.isTempFile($0) && FileManager.default.fileExists(atPath: $0.path)
          })
    else { return urls }

    let isSingle = urls.count == 1
    let chosen: URL?
    if isSingle {
      chosen = await saveAsPrompter.chooseDestination(for: urls[0], type: type)
    } else {
      chosen = await saveAsPrompter.chooseFolder(forCount: urls.count, type: type)
    }
    guard let chosen else {
      DiagnosticLogger.shared.log(
        .info,
        .action,
        "Ask where to save cancelled; capture kept in temp",
        context: ["captureType": type.rawValue, "count": "\(urls.count)"]
      )
      return urls
    }

    var finalURLs: [URL] = []
    var movedCount = 0
    var failedCount = 0
    for url in urls {
      // Single: the panel's own name (Replace was already confirmed there).
      // Batch: the generated names inside the chosen folder, never overwriting.
      let destination = isSingle
        ? chosen
        : CaptureOutputNaming.makeUniqueFileURL(
          in: chosen,
          baseName: url.deletingPathExtension().lastPathComponent,
          fileExtension: url.pathExtension
        )
      // A folder inside the temp captures dir is not "saved": launch cleanup
      // could delete it. Same path = nothing to do.
      if tempCaptures.isTempFile(destination) {
        if destination.standardizedFileURL != url.standardizedFileURL { failedCount += 1 }
        finalURLs.append(url)
        continue
      }
      // Before the move: a folder watch on the destination must not fire on it.
      AutomationFileOriginTracker.shared.markWritten([destination])
      do {
        try tempCaptures.moveTempCapture(url, to: destination, replacingExisting: isSingle)
        movedCount += 1
        finalURLs.append(destination)
        followMove(from: url, to: destination, updatingCards: updatingCards)
      } catch {
        failedCount += 1
        finalURLs.append(url)
        DiagnosticLogger.shared.logError(
          .fileAccess,
          error,
          "Ask where to save move failed; capture kept in temp",
          context: ["fileName": url.lastPathComponent]
        )
      }
    }

    if movedCount > 0 {
      let savedDirectory = isSingle ? chosen.deletingLastPathComponent() : chosen
      saveAsPrompter.rememberDirectory(savedDirectory, for: type)
    }

    if failedCount > 0 {
      AppToastManager.shared.show(message: L10n.AfterCapture.saveAsMoveFailed)
    } else if movedCount > 0 {
      DiagnosticLogger.shared.log(
        .info,
        .action,
        "Ask where to save moved capture",
        context: ["captureType": type.rawValue, "count": "\(movedCount)"]
      )
    }
    return finalURLs
  }

  /// What is keyed by the capture's path and may exist before the move: the
  /// inline-annotate session (saved before completion), a video editor
  /// session, the pin entrance origin, and a card already showing the file.
  private func followMove(from oldURL: URL, to newURL: URL, updatingCards: Bool) {
    _ = AnnotationSessionStore.shared.moveSession(from: oldURL, to: newURL)
    _ = VideoEditorSessionStore.shared.moveSession(from: oldURL, to: newURL)
    if let origin = CaptureOriginStore.shared.origin(for: oldURL) {
      CaptureOriginStore.shared.record(url: newURL, screenRect: origin)
    }
    if updatingCards { quickAccess.replaceItemURL(oldURL, with: newURL) }
  }
}
