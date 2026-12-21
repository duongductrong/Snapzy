//
//  QuickAccessFileDrag.swift
//  Snapzy
//

import AppKit

struct QuickAccessDragFile {
  let id: UUID
  let url: URL
  let thumbnail: NSImage
}

/// Snapshots one native drag. The stack can change before AppKit reports the drop.
@MainActor
final class QuickAccessFileDrag {
  private let ids: [UUID]
  let items: [NSDraggingItem]
  private let scopes: [SandboxFileAccessManager.ScopedAccess]

  init?(files: [QuickAccessDragFile], at point: NSPoint) {
    guard !files.isEmpty, files.allSatisfy({ $0.url.isFileURL }) else { return nil }
    let access = files.map { SandboxFileAccessManager.shared.beginAccessingURL($0.url) }
    // Never silently send a partial selection.
    guard files.allSatisfy({ FileManager.default.fileExists(atPath: $0.url.path) }) else {
      for scope in access { scope.stop() }
      return nil
    }
    scopes = access
    ids = files.map(\.id)
    items = files.map { Self.makeItem(for: $0, at: point) }
  }

  deinit {
    for scope in scopes { scope.stop() }
  }

  func droppedIDs(for operation: NSDragOperation) -> [UUID] {
    operation.isEmpty ? [] : ids
  }

  private static func makeItem(for file: QuickAccessDragFile, at point: NSPoint) -> NSDraggingItem {
    let dragItem = NSDraggingItem(pasteboardWriter: file.url as NSURL)
    let imageSize = NSSize(width: 120, height: 75)
    let dragImage = NSImage(size: imageSize)
    dragImage.lockFocus()
    file.thumbnail.draw(
      in: NSRect(origin: .zero, size: imageSize),
      from: .zero,
      operation: .sourceOver,
      fraction: 0.8
    )
    dragImage.unlockFocus()

    dragItem.setDraggingFrame(
      NSRect(
        x: point.x - imageSize.width / 2,
        y: point.y - imageSize.height / 2,
        width: imageSize.width,
        height: imageSize.height
      ),
      contents: dragImage
    )
    return dragItem
  }
}
