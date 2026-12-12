//
//  ShareableContentQuery.swift
//  Snapzy
//
//  ScreenCaptureKit shareable-content queries used by screenshot flows
//

import Foundation
import ScreenCaptureKit

nonisolated enum ShareableContentQuery {
  /// On-screen windows only, desktop windows included.
  ///
  /// Screenshot flows must not use `SCShareableContent.current`: it also walks every
  /// off-screen window of every process, which takes seconds once WindowServer holds
  /// thousands of them, and the synchronous mouse-up grab queues behind that fetch
  /// (issue #838).
  static func onScreen() async throws -> SCShareableContent {
    try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
  }

  /// Content prefetched for a capture. On-screen only, except for standard prefetches
  /// before macOS 14.4: there `ownApplications(in:)` could only recover Snapzy through a
  /// full enumeration after the mouse is released, so the full one stays up front.
  static func forCapturePrefetch(includeDesktopWindows: Bool) async throws -> SCShareableContent {
    if !includeDesktopWindows, #unavailable(macOS 14.4) {
      return try await SCShareableContent.current
    }
    return try await onScreen()
  }

  /// Snapzy's own entry for an app-level capture filter.
  ///
  /// `onScreen()` lists only apps that own an on-screen window, so a menu-bar-only Snapzy
  /// is usually missing from it. The filter still needs the entry: excluding the app also
  /// covers windows it shows after the content was fetched.
  static func ownApplications(in content: SCShareableContent) async throws -> [SCRunningApplication] {
    guard let bundleID = Bundle.main.bundleIdentifier else { return [] }
    return try await matches(
      in: content.applications,
      where: { $0.bundleIdentifier == bundleID },
      otherwiseSearching: { try await contentListingOwnApplication().applications }
    )
  }

  /// `listed` entries passing `isIncluded`; only when there are none, the entries passing it
  /// from `fallback`, which is therefore never queried for an app that is already listed.
  static func matches<Element>(
    in listed: [Element],
    where isIncluded: (Element) -> Bool,
    otherwiseSearching fallback: () async throws -> [Element]
  ) async rethrows -> [Element] {
    let found = listed.filter(isIncluded)
    guard found.isEmpty else { return found }
    return try await fallback().filter(isIncluded)
  }

  /// macOS 14.4+ can list just this process, at a cost independent of how many windows
  /// other processes own. Earlier releases only offer the full enumeration.
  private static func contentListingOwnApplication() async throws -> SCShareableContent {
    if #available(macOS 14.4, *), let content = try? await currentProcessContent() {
      return content
    }
    return try await SCShareableContent.current
  }

  @available(macOS 14.4, *)
  private static func currentProcessContent() async throws -> SCShareableContent {
    try await withCheckedThrowingContinuation { continuation in
      SCShareableContent.getCurrentProcessShareableContent { content, error in
        if let content {
          continuation.resume(returning: content)
        } else {
          continuation.resume(throwing: error ?? CocoaError(.featureUnsupported))
        }
      }
    }
  }
}
