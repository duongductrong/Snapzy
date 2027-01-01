//
//  DesktopElementFilter.swift
//  Snapzy
//
//  Which on-screen windows "Hide desktop icons / widgets" leaves out of a Core Graphics snapshot
//

import AppKit

/// The desktop elements a Core Graphics snapshot leaves out, matching the ScreenCaptureKit
/// filter built by `ScreenCaptureManager`, except that raised Finder windows stay: the Quick
/// Look preview is a Finder window at layer 3.
nonisolated struct DesktopElementFilter: Equatable, Sendable {
  let hidesIcons: Bool
  let hidesWidgets: Bool
  /// Also leaves out every Snapzy window. Only matters while icons or widgets are hidden:
  /// the ScreenCaptureKit filter excludes the whole app, including windows that are not in
  /// `CaptureChromeWindowRegistry`.
  let hidesOwnApplication: Bool

  static let none = DesktopElementFilter(hidesIcons: false, hidesWidgets: false, hidesOwnApplication: false)

  var isActive: Bool {
    hidesIcons || hidesWidgets
  }

  /// The filter for a Core Graphics capture, or nil when the capture has to use
  /// ScreenCaptureKit: the cursor is shown, or the user opted out of the fast path.
  static func forCoreGraphics(
    showCursor: Bool,
    hidesIcons: Bool,
    hidesWidgets: Bool,
    hidesOwnApplication: Bool,
    usesScreenCaptureKit: Bool
  ) -> DesktopElementFilter? {
    let filter = DesktopElementFilter(
      hidesIcons: hidesIcons,
      hidesWidgets: hidesWidgets,
      hidesOwnApplication: hidesOwnApplication
    )
    return showCursor || (filter.isActive && usesScreenCaptureKit) ? nil : filter
  }

  struct Window: Equatable, Sendable {
    let id: CGWindowID
    let ownerPID: pid_t
    let layer: Int
  }

  /// Processes that own the desktop elements.
  struct Owners: Equatable, Sendable {
    let finder: Set<pid_t>
    /// Draws the desktop widgets; always running in a normal login session.
    let notificationCenter: Set<pid_t>
    let otherWidgetHosts: Set<pid_t>

    private static let notificationCenterBundleID = "com.apple.notificationcenterui"
    private static let otherWidgetHostBundleIDs: Set<String> = [
      "com.apple.widgetkit.simulator",
      "com.apple.widgetkitextensionhost",
    ]
    /// Shared with the ScreenCaptureKit filter so both paths hide the same processes.
    static let widgetBundleIDs = otherWidgetHostBundleIDs.union([notificationCenterBundleID])

    static func current() -> Owners {
      Owners(
        finder: pids("com.apple.finder"),
        notificationCenter: pids(notificationCenterBundleID),
        otherWidgetHosts: otherWidgetHostBundleIDs.reduce(into: []) { $0.formUnion(pids($1)) }
      )
    }

    private static func pids(_ bundleIdentifier: String) -> Set<pid_t> {
      Set(
        NSRunningApplication.runningApplications(withBundleIdentifier: bundleIdentifier)
          .map(\.processIdentifier)
          .filter(isRunning)
      )
    }

    /// `NSRunningApplication` can still list a process that just quit, e.g. while Finder
    /// relaunches. Signal 0 only checks that the process exists.
    static func isRunning(_ pid: pid_t) -> Bool {
      kill(pid, 0) == 0 || errno != ESRCH
    }
  }

  /// Front-to-back IDs of the windows to composite, or nil when the desktop elements cannot
  /// be told apart reliably (Finder relaunching, no window list). The caller must then use
  /// ScreenCaptureKit, never an unfiltered image.
  func compositedWindowIDs(
    windows: [Window],
    owners: Owners,
    ownPID: pid_t,
    excluding excluded: Set<CGWindowID>
  ) -> [CGWindowID]? {
    guard !windows.isEmpty,
          !hidesIcons || !owners.finder.isEmpty,
          !hidesWidgets || !owners.notificationCenter.isEmpty,
          !hidesIcons || !hasUnknownDesktopIconWindow(windows, owners: owners)
    else { return nil }

    return windows
      .filter { !excluded.contains($0.id) && !hides($0, owners: owners, ownPID: ownPID) }
      .map(\.id)
  }

  /// A window at the desktop icon level that no known Finder owns: a relaunched Finder whose
  /// new PID was not reported yet, or a third-party desktop that only ScreenCaptureKit handles.
  private func hasUnknownDesktopIconWindow(_ windows: [Window], owners: Owners) -> Bool {
    let iconLevel = Int(CGWindowLevelForKey(.desktopIconWindow))
    return windows.contains { $0.layer == iconLevel && !owners.finder.contains($0.ownerPID) }
  }

  private func hides(_ window: Window, owners: Owners, ownPID: pid_t) -> Bool {
    // Desktop icons live in one Finder window far below layer 0; open Finder windows are at 0.
    if hidesIcons, window.layer < 0, owners.finder.contains(window.ownerPID) { return true }
    if hidesWidgets,
       owners.notificationCenter.contains(window.ownerPID) || owners.otherWidgetHosts.contains(window.ownerPID) {
      return true
    }
    return hidesOwnApplication && window.ownerPID == ownPID
  }
}
