//
//  FakeQuickAccessManager.swift
//  SnapzyTests
//
//  Records QuickAccessManaging calls for assertion.
//

import AppKit
import Foundation
@testable import Snapzy

@MainActor
final class FakeQuickAccessManager: QuickAccessManaging {
  private(set) var addedScreenshots: [URL] = []
  private(set) var lastPreviewTIFF: Data?
  private(set) var addedVideos: [URL] = []
  private(set) var createdScreenshotItems: [QuickAccessItem] = []
  private(set) var createdVideoItems: [QuickAccessItem] = []
  private(set) var pinnedScreenshotIDs: [UUID] = []
  private(set) var pinnedScreenshotURLs: [URL] = []
  private(set) var replacedURLs: [(old: URL, new: URL)] = []
  var onAddScreenshot: ((URL) -> Void)?
  var onAddVideo: ((URL) -> Void)?

  /// Explicit and nonisolated: avoids back-deployed isolated deinit abort on macOS 13-15 (#668).
  nonisolated deinit {}

  @discardableResult
  func addScreenshot(url: URL, previewTIFF: Data? = nil) async -> QuickAccessItem? {
    lastPreviewTIFF = previewTIFF
    onAddScreenshot?(url)
    addedScreenshots.append(url)
    let item = QuickAccessItem(url: url, thumbnail: NSImage(size: NSSize(width: 1, height: 1)))
    createdScreenshotItems.append(item)
    return item
  }

  @discardableResult
  func addVideo(url: URL) async -> QuickAccessItem? {
    onAddVideo?(url)
    addedVideos.append(url)
    let item = QuickAccessItem(
      url: url,
      thumbnail: NSImage(size: NSSize(width: 1, height: 1)),
      duration: 0
    )
    createdVideoItems.append(item)
    return item
  }

  func pinScreenshot(id: UUID) {
    pinnedScreenshotIDs.append(id)
  }

  @discardableResult
  func pinScreenshot(url: URL) async -> QuickAccessItem? {
    pinnedScreenshotURLs.append(url)
    let item = QuickAccessItem(url: url, thumbnail: NSImage(size: NSSize(width: 1, height: 1)))
    createdScreenshotItems.append(item)
    return item
  }

  func replaceItemURL(_ oldURL: URL, with newURL: URL) {
    replacedURLs.append((oldURL, newURL))
  }
}
