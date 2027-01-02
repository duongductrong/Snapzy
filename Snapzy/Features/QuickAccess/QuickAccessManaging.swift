//
//  QuickAccessManaging.swift
//  Snapzy
//
//  Protocol extracted from QuickAccessManager for DI.
//

import Foundation

@MainActor
protocol QuickAccessManaging {
  @discardableResult
  func addScreenshot(url: URL, previewTIFF: Data?) async -> QuickAccessItem?

  @discardableResult
  func addVideo(url: URL) async -> QuickAccessItem?

  func pinScreenshot(id: UUID)

  @discardableResult
  func pinScreenshot(url: URL) async -> QuickAccessItem?

  /// Points the card showing `oldURL` (if any) at `newURL`, e.g. after the
  /// after-capture Save panel moved a temp capture the card already shows.
  func replaceItemURL(_ oldURL: URL, with newURL: URL)
}

extension QuickAccessManager: QuickAccessManaging {}
