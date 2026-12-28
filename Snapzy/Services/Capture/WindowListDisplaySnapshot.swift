//
//  WindowListDisplaySnapshot.swift
//  Snapzy
//
//  Core Graphics display snapshots that leave out specific windows by ID
//

import CoreGraphics

/// Drop-in replacements for the Core Graphics fast paths (`CGDisplayCreateImage`,
/// `CGWindowListCreateImage(.optionOnScreenOnly)`) that leave out Snapzy's capture chrome.
///
/// Chrome stays visible to screen recorders, so it is no longer hidden from Core Graphics
/// by `sharingType`. Composite the other windows when capture chrome is on screen.
/// Every returned image holds the screen as it was at the call.
enum WindowListDisplaySnapshot {
  /// A missing ID does not guarantee a selection panel is gone when Core Graphics
  /// reads the pixels (#888). Keep an explicit list for frozen selections. Other
  /// captures retain the direct path when the pool is hidden.
  nonisolated static func compositedWindowIDs(
    onScreenWindowIDs: [CGWindowID],
    excluding excluded: Set<CGWindowID>,
    forFrozenSelection: Bool = false
  ) -> [CGWindowID]? {
    guard !excluded.isEmpty,
          forFrozenSelection || onScreenWindowIDs.contains(where: excluded.contains)
    else { return nil }
    return onScreenWindowIDs.filter { !excluded.contains($0) }
  }

  /// Recreating a pooled selection window gives it a new ID while the off-main grab
  /// may still be in flight. Retry once with both IDs, then defer to ScreenCaptureKit.
  nonisolated static func captureWithStableExclusions(
    excluding initial: Set<CGWindowID>,
    currentExclusions: @MainActor () -> Set<CGWindowID>,
    capture: (Set<CGWindowID>) -> CGImage?
  ) async -> CGImage? {
    var excluded = initial
    for _ in 0..<2 {
      guard !Task.isCancelled, let image = capture(excluded) else { return nil }
      let current = await currentExclusions()
      if current.isSubset(of: excluded) { return image }
      excluded.formUnion(current)
    }
    return nil
  }

  /// `CGDisplayCreateImage(displayID)` without the `excluded` windows and the desktop
  /// elements `filter` hides. `hiding` has no default so every caller has to decide.
  ///
  /// With an active filter, nil can mean the desktop elements could not be identified: fall
  /// back to ScreenCaptureKit, never to an unfiltered snapshot.
  nonisolated static func captureDisplay(
    _ displayID: CGDirectDisplayID,
    excluding excluded: Set<CGWindowID>,
    hiding filter: DesktopElementFilter,
    forFrozenSelection: Bool = false
  ) -> CGImage? {
    if filter.isActive {
      return captureDisplay(displayID, excluding: excluded, hidingDesktopElements: filter)
    }
    guard let windowIDs = compositedWindowIDs(
      onScreenWindowIDs: onScreenWindowIDs(),
      excluding: excluded,
      forFrozenSelection: forFrozenSelection
    ) else {
      return CGDisplayCreateImage(displayID)
    }
    return image(bounds: CGDisplayBounds(displayID), windowIDs: windowIDs, imageOption: .bestResolution)
  }

  /// `CGWindowListCreateImage(bounds, .optionOnScreenOnly, kCGNullWindowID, imageOption)`
  /// without the `excluded` windows.
  nonisolated static func captureOnScreenWindows(
    bounds: CGRect,
    imageOption: CGWindowImageOption,
    excluding excluded: Set<CGWindowID>
  ) -> CGImage? {
    guard let windowIDs = compositedWindowIDs(onScreenWindowIDs: onScreenWindowIDs(), excluding: excluded) else {
      return CGWindowListCreateImage(bounds, .optionOnScreenOnly, kCGNullWindowID, imageOption)
    }
    return image(bounds: bounds, windowIDs: windowIDs, imageOption: imageOption)
  }

  private nonisolated static func captureDisplay(
    _ displayID: CGDirectDisplayID,
    excluding excluded: Set<CGWindowID>,
    hidingDesktopElements filter: DesktopElementFilter
  ) -> CGImage? {
    guard let windowIDs = compositedWindowIDs(
      hiding: filter,
      excluding: excluded,
      owners: DesktopElementFilter.Owners.current,
      windowInfo: onScreenWindowInfo
    ) else { return nil }

    // No `.shouldBeOpaque`: ImageIO takes about three times as long to write such an image as PNG.
    return image(bounds: CGDisplayBounds(displayID), windowIDs: windowIDs, imageOption: .bestResolution)
  }

  /// Resolves the windows to composite, or nil when that cannot be done reliably. The two
  /// providers are parameters so the relaunch and unreadable-entry cases can be tested.
  nonisolated static func compositedWindowIDs(
    hiding filter: DesktopElementFilter,
    excluding excluded: Set<CGWindowID>,
    owners currentOwners: () -> DesktopElementFilter.Owners,
    windowInfo: () -> [[String: Any]]?
  ) -> [CGWindowID]? {
    let owners = currentOwners()
    guard let windows = windowInfo().flatMap(desktopFilterWindows(from:)),
          let windowIDs = filter.compositedWindowIDs(
            windows: windows,
            owners: owners,
            ownPID: getpid(),
            excluding: excluded
          ),
          // Finder or Notification Center relaunched meanwhile: its new windows would slip through.
          currentOwners() == owners
    else { return nil }
    return windowIDs
  }

  private nonisolated static func onScreenWindowInfo() -> [[String: Any]]? {
    CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]]
  }

  /// nil when any entry cannot be read, so an unidentified window is never composited.
  private nonisolated static func desktopFilterWindows(
    from windowInfo: [[String: Any]]
  ) -> [DesktopElementFilter.Window]? {
    var windows: [DesktopElementFilter.Window] = []
    windows.reserveCapacity(windowInfo.count)
    for info in windowInfo {
      guard let id = info[kCGWindowNumber as String] as? CGWindowID,
            let ownerPID = info[kCGWindowOwnerPID as String] as? pid_t,
            let layer = info[kCGWindowLayer as String] as? Int
      else { return nil }
      windows.append(DesktopElementFilter.Window(id: id, ownerPID: ownerPID, layer: layer))
    }
    return windows
  }

  private nonisolated static func onScreenWindowIDs() -> [CGWindowID] {
    (onScreenWindowInfo() ?? []).compactMap { $0[kCGWindowNumber as String] as? CGWindowID }
  }

  private nonisolated static func image(
    bounds: CGRect,
    windowIDs: [CGWindowID],
    imageOption: CGWindowImageOption
  ) -> CGImage? {
    guard !windowIDs.isEmpty else { return nil }
    var pointers = windowIDs.map { UnsafeRawPointer(bitPattern: UInt($0)) }
    let windowArray = pointers.withUnsafeMutableBufferPointer {
      CFArrayCreate(kCFAllocatorDefault, $0.baseAddress, $0.count, nil)
    }
    guard let windowArray else { return nil }
    guard let image = CGImage(
      windowListFromArrayScreenBounds: bounds,
      windowArray: windowArray,
      imageOption: imageOption
    ), securePixels(of: image) else { return nil }
    return image
  }

  /// Unlike `CGDisplayCreateImage`, an image composited from a window list reads the screen on
  /// its first draw, so changes after the grab would still show up in it. Drawing one pixel
  /// fixes the whole image now; later draws no longer pay for it.
  private nonisolated static func securePixels(of image: CGImage) -> Bool {
    guard let pixel = image.cropping(to: CGRect(x: 0, y: 0, width: 1, height: 1)),
          let context = CGContext(
            data: nil,
            width: 1,
            height: 1,
            bitsPerComponent: 8,
            bytesPerRow: 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
          )
    else { return false }
    context.draw(pixel, in: CGRect(x: 0, y: 0, width: 1, height: 1))
    return true
  }
}
