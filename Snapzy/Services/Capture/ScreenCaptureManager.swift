//
//  ScreenCaptureManager.swift
//  Snapzy
//
//  Core manager for screen capture functionality
//

import AppKit
import Combine
import CoreGraphics
import CoreImage
import CoreMedia
import Foundation
import ImageIO
import os.log
import ScreenCaptureKit

private let logger = Logger(subsystem: "Snapzy", category: "ScreenCaptureManager")
typealias ShareableContentPrefetchTask = Task<SCShareableContent, Error>

private enum ShareableContentCacheMode: String {
  case standard = "standard"
  case desktopInclusive = "desktop-inclusive"

  var includeDesktopWindows: Bool {
    self == .desktopInclusive
  }
}

private struct ShareableContentCacheEntry {
  let mode: ShareableContentCacheMode
  let task: ShareableContentPrefetchTask
  let createdAt: Date

  /// Window lists and frames go stale as soon as anything moves, opens or
  /// relaunches, so an entry only bridges the prefetch-to-capture gap.
  static let maxAge: TimeInterval = 3

  var isFresh: Bool { Date().timeIntervalSince(createdAt) < Self.maxAge }
}

/// Result type for capture operations
enum CaptureResult {
  case success(URL)
  case failure(CaptureError)
}

/// Who started a capture. Headless captures (the `snapzy` CLI) never prompt
/// for Screen Recording and never emit `captureCompletedPublisher`, so no
/// post-capture actions (Quick Access, clipboard, history, auto-open) run.
nonisolated enum CaptureInvocation: Equatable, Sendable {
  case interactive
  /// `includeWindowShadow` overrides the window-shadow preference for window captures.
  case headless(includeWindowShadow: Bool)

  var emitsCompletion: Bool {
    self == .interactive
  }

  var promptsForPermission: Bool {
    self == .interactive
  }

  /// Interactive captures fall back to "something close" (another display, a
  /// rect instead of a window); headless callers get an error instead.
  var allowsBestEffortFallback: Bool {
    self == .interactive
  }

  var windowShadowOverride: Bool? {
    guard case .headless(let includeWindowShadow) = self else { return nil }
    return includeWindowShadow
  }
}

struct MultiDisplayScreenshotResult {
  let savedURLs: [URL]
  let failures: [CGDirectDisplayID: CaptureError]
  let acquisitionDurationMs: Int
  let saveDurationMs: Int

  var primaryCaptureResult: CaptureResult {
    if let firstURL = savedURLs.first {
      return .success(firstURL)
    }

    if let firstFailure = failures.values.first {
      return .failure(firstFailure)
    }

    return .failure(.noDisplayFound)
  }
}

/// Errors that can occur during capture
enum CaptureError: Error, LocalizedError {
  case permissionDenied
  case unavailable(String)
  case noDisplayFound
  case captureFailed(String)
  case saveFailed(String)
  case cancelled

  var errorDescription: String? {
    switch self {
    case .permissionDenied:
      return L10n.ScreenCapture.permissionDenied
    case .unavailable(let reason):
      return reason
    case .noDisplayFound:
      return L10n.ScreenCapture.noDisplayFound
    case .captureFailed(let reason):
      return L10n.ScreenCapture.captureFailed(reason)
    case .saveFailed(let reason):
      return L10n.ScreenCapture.saveFailed(reason)
    case .cancelled:
      return L10n.ScreenCapture.cancelled
    }
  }
}

nonisolated enum ScreenRecordingPermissionStatus: Equatable {
  case notGranted
  case granted
  case grantedButUnavailableDueToAppIdentity(String)
}

/// Manager class handling all screen capture operations
@MainActor
final class ScreenCaptureManager: ObservableObject {

  struct PreparedAreaCaptureContext {
    let contentFilter: SCContentFilter
    let configuration: SCStreamConfiguration
    let pixelCropRect: CGRect
    let sourceRect: CGRect
    let outputWidth: Int
    let outputHeight: Int
    let scaleFactor: CGFloat
    // Logical (point-space) geometry used at crop time to reconcile against the
    // actually-returned image dimensions. Needed because SCStream may return an
    // image whose pixel size differs from screenFrame × scaleFactor on scaled
    // HiDPI / non-default-density displays (issue #308).
    let screenFrame: CGRect
    let logicalCropSize: CGSize
    let minimumOutputScaleFactor: CGFloat
    let assumedFullPixelSize: CGSize
    let displayID: CGDirectDisplayID
    let quickLookCaptures: [ImmediateQuickLookCapture]
  }

  struct PreparedAreaCaptureResult {
    let image: CGImage
    let scaleFactor: CGFloat
  }

  private struct DisplayCaptureTarget {
    let displayID: CGDirectDisplayID
    let order: Int
    let screen: NSScreen
    let screenFrame: CGRect
    let display: SCDisplay?
    let scaleFactor: CGFloat
  }

  private struct DisplayCapturePayload {
    let displayID: CGDirectDisplayID
    let order: Int
    let image: CGImage
    let scaleFactor: CGFloat
  }

  private enum DisplayPayloadResult {
    case success(DisplayCapturePayload)
    case failure(CGDirectDisplayID, CaptureError)
  }

  static let shared = ScreenCaptureManager()

  @Published private(set) var permissionStatus: ScreenRecordingPermissionStatus = .notGranted
  @Published private(set) var hasPermission: Bool = false
  @Published private(set) var requiresRelaunchToActivate: Bool = false
  @Published private(set) var isCapturing: Bool = false

  /// Publisher for successful capture completions
  private let captureCompletedSubject = PassthroughSubject<CaptureCompletionEvent, Never>()
  var captureCompletedPublisher: AnyPublisher<CaptureCompletionEvent, Never> {
    captureCompletedSubject.eraseToAnyPublisher()
  }
  private var standardShareableContentCache: ShareableContentCacheEntry?
  private var desktopInclusiveShareableContentCache: ShareableContentCacheEntry?
  private var screenParametersObserver: NSObjectProtocol?
  /// Floor for screenshot output density. Keep at 1.0 so non-Retina external
  /// displays save at native pixel size (issue #414). Mixed-DPI composites still
  /// promote low-density slices up to the highest native scale in the selection.
  private nonisolated static let minimumScreenshotOutputScaleFactor: CGFloat = 1.0

  private init() {
    screenParametersObserver = NotificationCenter.default.addObserver(
      forName: NSApplication.didChangeScreenParametersNotification,
      object: nil,
      queue: .main
    ) { [weak self] _ in
      Task { @MainActor [weak self] in
        self?.invalidateShareableContentCache()
      }
    }

    Task {
      await checkPermission()
    }
  }

  // MARK: - Permission Handling

  private var activeProbeTask: Task<Bool, Never>?

  /// Check if screen recording permission is granted
  func checkPermission() async {
    AppIdentityManager.shared.refresh()
    if CGPreflightScreenCaptureAccess() {
      requiresRelaunchToActivate = false
      updatePermissionStatus(systemGranted: true)
      return
    }

    // Direct check failed (Mach audit token in current process is stale or not granted).
    // Probe via a fast child process to see if TCC.db on disk has granted permission.
    if await probeScreenCapturePermission() {
      requiresRelaunchToActivate = true
      updatePermissionStatus(systemGranted: true)
      return
    }

    requiresRelaunchToActivate = false
    updatePermissionStatus(systemGranted: false)
  }

  /// Request screen recording permission by triggering the system prompt.
  ///
  /// Strategy (macOS 13+):
  /// 1. Fast-path if already granted (`CGPreflightScreenCaptureAccess`).
  /// 2. Try `SCShareableContent.current` — on macOS 13–14 this triggers the
  ///    native system dialog that auto-adds the app to Screen Recording.
  /// 3. If SCShareableContent throws (not-permitted), fall back to
  ///    `CGRequestScreenCaptureAccess()` which opens System Settings on
  ///    macOS 15+ so the user can manually toggle the app on.
  func requestPermission() async -> Bool {
    AppIdentityManager.shared.refresh(force: true)

    // Fast path: already granted by the system.
    if CGPreflightScreenCaptureAccess() {
      requiresRelaunchToActivate = false
      updatePermissionStatus(systemGranted: true)
      return hasPermission
    }

    // Primary: ScreenCaptureKit triggers the native permission dialog (macOS 13-14)
    // and auto-adds the app to the Screen Recording list.
    do {
      _ = try await SCShareableContent.current
      // If we reach here, the system granted access.
      requiresRelaunchToActivate = false
      updatePermissionStatus(systemGranted: true)
      return hasPermission
    } catch {
      // Check if user already granted permission on disk
      if await probeScreenCapturePermission() {
        requiresRelaunchToActivate = true
        updatePermissionStatus(systemGranted: true)
        return hasPermission
      }

      // Fallback: CGRequestScreenCaptureAccess opens System Settings on macOS 15+.
      let granted = CGRequestScreenCaptureAccess()
      if !granted {
        openScreenRecordingPreferences()
      }
      await checkPermission()
      return hasPermission
    }
  }

  /// Probe whether Screen Recording permission has been toggled ON in System Settings,
  /// even if this current process's Mach audit token has not yet been refreshed by launchd.
  func probeScreenCapturePermission() async -> Bool {
    if let existing = activeProbeTask {
      return await existing.value
    }

    let task = Task<Bool, Never> {
      await performSubprocessProbe()
    }
    activeProbeTask = task
    let result = await task.value
    activeProbeTask = nil
    return result
  }

  private func performSubprocessProbe() async -> Bool {
    // Avoid running probe in unit test harnesses
    if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil {
      return false
    }

    guard let executableURL = Bundle.main.executableURL,
          executableURL.lastPathComponent.contains("Snapzy"),
          FileManager.default.isExecutableFile(atPath: executableURL.path) else {
      return false
    }

    return await withCheckedContinuation { continuation in
      DispatchQueue.global(qos: .userInitiated).async {
        let process = Process()
        process.executableURL = executableURL
        process.arguments = ["--check-screen-capture-granted"]

        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe

        do {
          try process.run()

          let deadline = DispatchTime.now() + .milliseconds(800)
          let group = DispatchGroup()
          group.enter()
          DispatchQueue.global().async {
            process.waitUntilExit()
            group.leave()
          }

          if group.wait(timeout: deadline) == .timedOut {
            process.terminate()
            continuation.resume(returning: false)
          } else {
            let isGranted = (process.terminationStatus == 0)
            continuation.resume(returning: isGranted)
          }
        } catch {
          continuation.resume(returning: false)
        }
      }
    }
  }

  /// Open System Preferences to Screen Recording section
  func openScreenRecordingPreferences() {
    let url = URL(
      string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")!
    NSWorkspace.shared.open(url)
  }

  /// Start loading shareable content before the user finishes a selection so
  /// the actual screenshot can happen immediately on completion.
  func prefetchShareableContent(
    includeDesktopWindows: Bool = false,
    forceRefresh: Bool = false
  ) -> ShareableContentPrefetchTask? {
    guard hasPermission else { return nil }

    let cacheMode = shareableContentCacheMode(includeDesktopWindows: includeDesktopWindows)
    if !forceRefresh, let cached = shareableContentCacheEntry(for: cacheMode), cached.isFresh {
      return cached.task
    }

    let task = makeShareableContentPrefetchTask(includeDesktopWindows: includeDesktopWindows)
    setShareableContentCacheEntry(
      ShareableContentCacheEntry(mode: cacheMode, task: task, createdAt: Date()),
      for: cacheMode
    )
    return task
  }

  func captureFastDisplaySnapshot(
    displayID: CGDirectDisplayID,
    hiding filter: DesktopElementFilter
  ) -> FrozenDisplaySnapshot? {
    guard let screen = NSScreen.screens.first(where: { $0.displayID == displayID }) else {
      return nil
    }
    guard let image = WindowListDisplaySnapshot.captureDisplay(
      displayID,
      excluding: CaptureChromeWindowRegistry.shared.screenshotExcludedWindowIDs(),
      hiding: filter
    ) else {
      return nil
    }

    let scaleFactor = Self.imageScaleFactor(
      for: image,
      screenFrame: screen.frame,
      fallback: screen.backingScaleFactor
    )

    return FrozenDisplaySnapshot(
      displayID: displayID,
      screenFrame: screen.frame,
      scaleFactor: scaleFactor,
      colorSpaceName: preferredCaptureColorSpaceName(for: screen),
      image: image
    )
  }

  /// Off-main-thread variant — caller must resolve NSScreen data and
  /// `CaptureChromeWindowRegistry.screenshotExcludedWindowIDs()` on main thread first,
  /// then pass as value types so the Core Graphics capture can run on a background thread.
  /// Pass `buildsPixelCache` when the snapshot backs the area selection overlay.
  nonisolated func captureFastDisplaySnapshotOffMain(
    displayID: CGDirectDisplayID,
    screenFrame: CGRect,
    backingScaleFactor: CGFloat,
    colorSpaceName: CFString?,
    excludedWindowIDs: Set<CGWindowID>,
    hiding filter: DesktopElementFilter,
    buildsPixelCache: Bool
  ) -> FrozenDisplaySnapshot? {
    guard let image = WindowListDisplaySnapshot.captureDisplay(
      displayID,
      excluding: excludedWindowIDs,
      hiding: filter
    ) else {
      return nil
    }

    let scaleFactor = Self.imageScaleFactor(
      for: image,
      screenFrame: screenFrame,
      fallback: backingScaleFactor
    )

    return FrozenDisplaySnapshot(
      displayID: displayID,
      screenFrame: screenFrame,
      scaleFactor: scaleFactor,
      colorSpaceName: colorSpaceName,
      image: image,
      pixelCache: buildsPixelCache ? AreaSelectionBackdropPixelCache.build(from: image) : nil
    )
  }

  func captureDisplaySnapshots(
    displayIDs: Set<CGDirectDisplayID>? = nil,
    showCursor: Bool = false,
    excludeDesktopIcons: Bool = false,
    excludeDesktopWidgets: Bool = false,
    excludeOwnApplication: Bool = false,
    prefetchedContentTask: ShareableContentPrefetchTask? = nil
  ) async throws -> [CGDirectDisplayID: FrozenDisplaySnapshot] {
    if let unavailableError = await ensureCaptureAvailability() {
      throw unavailableError
    }

    isCapturing = true
    defer { isCapturing = false }
    DiagnosticLogger.shared.log(.info, .capture, "Frozen display snapshot capture started")

    return try await captureDisplaySnapshotsCore(
      displayIDs: displayIDs,
      showCursor: showCursor,
      excludeDesktopIcons: excludeDesktopIcons,
      excludeDesktopWidgets: excludeDesktopWidgets,
      excludeOwnApplication: excludeOwnApplication,
      prefetchedContentTask: prefetchedContentTask
    )
  }

  /// Core display snapshot logic without `isCapturing` management. Callers that
  /// already manage their own `isCapturing` lifecycle (e.g. `captureArea` composite
  /// path) use this directly to avoid double-setting the flag.
  private func captureDisplaySnapshotsCore(
    displayIDs: Set<CGDirectDisplayID>? = nil,
    showCursor: Bool = false,
    excludeDesktopIcons: Bool = false,
    excludeDesktopWidgets: Bool = false,
    excludeOwnApplication: Bool = false,
    prefetchedContentTask: ShareableContentPrefetchTask? = nil
  ) async throws -> [CGDirectDisplayID: FrozenDisplaySnapshot] {
    let quickLookCaptures = WindowSelectionQueryService.captureImmediateQuickLookCaptures()
    let includeDesktopWindows = excludeDesktopIcons || excludeDesktopWidgets
    let content = try await loadShareableContent(
      prefetchedContentTask: prefetchedContentTask,
      includeDesktopWindows: includeDesktopWindows
    )

    let screensToCapture = NSScreen.screens.filter { screen in
      guard let displayID = screen.displayID else { return false }
      guard let displayIDs else { return true }
      return displayIDs.contains(displayID)
    }

    guard !screensToCapture.isEmpty else {
      throw CaptureError.noDisplayFound
    }

    let ownApplications = try await ownApplicationsForFilter(
      content: content,
      excludeOwnApplication: excludeOwnApplication
    )

    var snapshots = try await withThrowingTaskGroup(
      of: (CGDirectDisplayID, FrozenDisplaySnapshot).self,
      returning: [CGDirectDisplayID: FrozenDisplaySnapshot].self
    ) { group in
      for screen in screensToCapture {
        guard let displayID = screen.displayID else { continue }
        guard let display = content.displays.first(where: { $0.displayID == Int(displayID) }) else {
          throw CaptureError.noDisplayFound
        }

        // Compute filter, scale factor, and configuration on the main actor
        // before entering the child task, since these methods are @MainActor-isolated.
        let filter = buildFilter(
          display: display,
          content: content,
          excludeDesktopIcons: excludeDesktopIcons,
          excludeDesktopWidgets: excludeDesktopWidgets,
          excludeOwnApplication: excludeOwnApplication,
          ownApplications: ownApplications
        )
        let scaleFactor = displaySnapshotScaleFactor(
          for: screen,
          display: display,
          contentFilter: filter
        )
        let configuration = makeDisplaySnapshotConfiguration(
          for: screen,
          scaleFactor: scaleFactor,
          showsCursor: showCursor
        )
        let screenFrame = screen.frame

        group.addTask {
          let image = try await Self.captureImageCompat(
            contentFilter: filter,
            configuration: configuration
          )
          let imageScaleFactor = Self.imageScaleFactor(
            for: image,
            screenFrame: screenFrame,
            fallback: scaleFactor
          )
          return (displayID, FrozenDisplaySnapshot(
            displayID: displayID,
            screenFrame: screenFrame,
            scaleFactor: imageScaleFactor,
            colorSpaceName: configuration.colorSpaceName,
            image: image
          ))
        }
      }

      var result: [CGDirectDisplayID: FrozenDisplaySnapshot] = [:]
      for try await (displayID, snapshot) in group {
        result[displayID] = snapshot
      }
      return result
    }

    if !quickLookCaptures.isEmpty {
      for (displayID, snapshot) in snapshots {
        let restoredImage = Self.imageByCompositingQuickLookWindows(
          baseImage: snapshot.image,
          screenFrame: snapshot.screenFrame,
          captures: quickLookCaptures.filter { $0.displayID == displayID }
        )
        guard restoredImage !== snapshot.image else { continue }
        snapshots[displayID] = FrozenDisplaySnapshot(
          displayID: snapshot.displayID,
          screenFrame: snapshot.screenFrame,
          scaleFactor: Self.imageScaleFactor(
            for: restoredImage,
            screenFrame: snapshot.screenFrame,
            fallback: snapshot.scaleFactor
          ),
          colorSpaceName: snapshot.colorSpaceName,
          image: restoredImage
        )
      }
    }

    guard !snapshots.isEmpty else {
      throw CaptureError.noDisplayFound
    }

    return snapshots
  }

  // MARK: - Capture Fullscreen

  /// Capture the entire screen and save to specified directory
  /// - Parameters:
  ///   - saveDirectory: Directory URL where the screenshot will be saved
  ///   - fileName: Optional custom filename (without extension). If nil, uses timestamp
  ///   - displayID: Optional specific display to capture. If nil, captures main display
  ///   - format: Image format for saving (default: PNG)
  ///   - showCursor: Whether the cursor should appear in the captured screenshot
  /// - Returns: CaptureResult with the saved file URL or error
  func captureFullscreen(
    saveDirectory: URL,
    fileName: String? = nil,
    displayID: CGDirectDisplayID? = nil,
    format: ImageFormat = .png,
    showCursor: Bool = false,
    excludeDesktopIcons: Bool = false,
    excludeDesktopWidgets: Bool = false,
    excludeOwnApplication: Bool = false,
    prefetchedContentTask: ShareableContentPrefetchTask? = nil,
    context: CaptureContext = .empty,
    invocation: CaptureInvocation = .interactive
  ) async -> CaptureResult {
    if let unavailableError = await ensureCaptureAvailability(promptsForPermission: invocation.promptsForPermission) {
      return .failure(unavailableError)
    }

    isCapturing = true
    defer { isCapturing = false }
    DiagnosticLogger.shared.log(.info, .capture, "Fullscreen capture started")

    do {
      let quickLookCaptures = WindowSelectionQueryService.captureImmediateQuickLookCaptures()
      let includeDesktopWindows = excludeDesktopIcons || excludeDesktopWidgets
      let content = try await loadShareableContent(
        prefetchedContentTask: prefetchedContentTask,
        includeDesktopWindows: includeDesktopWindows
      )

      // Get the target display
      let targetDisplayID = displayID ?? ScreenUtility.activeDisplayID()
      // A headless caller named this display; never substitute another one.
      let fallbackDisplay = invocation.allowsBestEffortFallback ? content.displays.first : nil
      guard
        let display = content.displays.first(where: { $0.displayID == targetDisplayID })
          ?? fallbackDisplay
      else {
        return .failure(.noDisplayFound)
      }

      // Configure capture — exclude desktop icons/widgets if requested
      let filter = buildFilter(
        display: display,
        content: content,
        excludeDesktopIcons: excludeDesktopIcons,
        excludeDesktopWidgets: excludeDesktopWidgets,
        excludeOwnApplication: excludeOwnApplication,
        ownApplications: try await ownApplicationsForFilter(
          content: content,
          excludeOwnApplication: excludeOwnApplication
        )
      )
      // Get the display's backing scale factor dynamically
      let matchedScreen = NSScreen.screens.first(where: {
        Int($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID ?? 0)
          == display.displayID
      })
      let nativeScaleFactor = displaySnapshotScaleFactor(
        for: matchedScreen,
        display: display,
        contentFilter: filter
      )
      let outputScaleFactor = max(nativeScaleFactor, Self.minimumScreenshotOutputScaleFactor)

      let config = SCStreamConfiguration()
      let includeWindowShadow = UserDefaults.standard.object(forKey: PreferencesKeys.captureIncludeWindowShadow) as? Bool ?? WindowShadowPreference.defaultIncludeShadow
      if #available(macOS 14.0, *) { config.ignoreShadowsSingleWindow = WindowShadowPreference.ignoreShadowsSingleWindow(includeShadow: includeWindowShadow) }
      if #available(macOS 14.2, *) { config.captureResolution = .best }
      let captureFrame = matchedScreen?.frame ?? display.frame
      config.width = max(1, Int((captureFrame.width * nativeScaleFactor).rounded()))
      config.height = max(1, Int((captureFrame.height * nativeScaleFactor).rounded()))
      config.pixelFormat = kCVPixelFormatType_32BGRA
      config.showsCursor = showCursor
      config.colorSpaceName = matchedScreen.map(preferredCaptureColorSpaceName(for:)) ?? CGColorSpace.sRGB

      // Capture the image (compat: SCScreenshotManager requires macOS 14+)
      let capturedImage = try await Self.captureImageCompat(
        contentFilter: filter,
        configuration: config
      )
      let image = Self.imageByCompositingQuickLookWindows(
        baseImage: capturedImage,
        screenFrame: captureFrame,
        captures: quickLookCaptures.filter { $0.displayID == display.displayID }
      )

      DiagnosticLogger.shared.log(
        .debug,
        .capture,
        "Fullscreen captured image",
        context: [
          "displayID": "\(display.displayID)",
          "actualFull": "\(image.width)x\(image.height)",
          "configFull": "\(config.width)x\(config.height)",
          "nativeScale": String(format: "%.3f", Double(nativeScaleFactor)),
          "outputScale": String(format: "%.3f", Double(outputScaleFactor)),
        ]
      )

      let imageScaleFactor = matchedScreen.map {
        Self.imageScaleFactor(for: image, screenFrame: $0.frame, fallback: nativeScaleFactor)
      } ?? nativeScaleFactor
      let promotedImage = Self.promoteScreenshotImageIfNeeded(
        image,
        logicalSize: captureFrame.size,
        sourceScaleFactor: imageScaleFactor,
        minimumOutputScaleFactor: outputScaleFactor,
        colorSpaceName: config.colorSpaceName
      )

      // Save the image
      return await saveImage(
        promotedImage.image,
        to: saveDirectory,
        fileName: fileName,
        format: format,
        scaleFactor: promotedImage.scaleFactor,
        emitCompletion: invocation.emitsCompletion,
        context: context
      )

    } catch {
      DiagnosticLogger.shared.log(.error, .capture, "Fullscreen capture failed: \(error.localizedDescription)")
      return .failure(.captureFailed(error.localizedDescription))
    }
  }

  func captureAllDisplays(
    saveDirectory: URL,
    fileName: String? = nil,
    format: ImageFormat = .png,
    showCursor: Bool = false,
    excludeDesktopIcons: Bool = false,
    excludeDesktopWidgets: Bool = false,
    excludeOwnApplication: Bool = false,
    allowFastPathWhenOwnApplicationHidden: Bool = false,
    prefetchedContentTask: ShareableContentPrefetchTask? = nil,
    targetDisplayIDs: Set<CGDirectDisplayID>? = nil,
    context: CaptureContext = .empty
  ) async -> MultiDisplayScreenshotResult {
    let fallbackDisplayID = targetDisplayIDs?.first ?? CGMainDisplayID()

    if let unavailableError = await ensureCaptureAvailability() {
      return MultiDisplayScreenshotResult(
        savedURLs: [],
        failures: [fallbackDisplayID: unavailableError],
        acquisitionDurationMs: 0,
        saveDurationMs: 0
      )
    }

    isCapturing = true
    defer { isCapturing = false }

    do {
      let canUseFastPath = canUseFastDisplayCapturePath(
        showCursor: showCursor,
        excludeDesktopIcons: excludeDesktopIcons,
        excludeDesktopWidgets: excludeDesktopWidgets,
        excludeOwnApplication: excludeOwnApplication,
        allowFastPathWhenOwnApplicationHidden: allowFastPathWhenOwnApplicationHidden
      )
      let content: SCShareableContent?
      let targets: [DisplayCaptureTarget]
      let quickLookCaptures = canUseFastPath
        ? []
        : WindowSelectionQueryService.captureImmediateQuickLookCaptures()

      if canUseFastPath {
        content = nil
        targets = makeFastDisplayCaptureTargets(targetDisplayIDs: targetDisplayIDs)
      } else {
        let includeDesktopWindows = excludeDesktopIcons || excludeDesktopWidgets
        let loadedContent = try await loadShareableContent(
          prefetchedContentTask: prefetchedContentTask,
          includeDesktopWindows: includeDesktopWindows
        )
        content = loadedContent
        targets = makeDisplayCaptureTargets(
          content: loadedContent,
          targetDisplayIDs: targetDisplayIDs
        )
      }

      guard !targets.isEmpty else {
        return MultiDisplayScreenshotResult(
          savedURLs: [],
          failures: [fallbackDisplayID: .noDisplayFound],
          acquisitionDurationMs: 0,
          saveDurationMs: 0
        )
      }

      let acquisitionStartedAt = Date()
      let payloads = await captureDisplayPayloads(
        targets: targets,
        content: content,
        canUseFastPath: canUseFastPath,
        showCursor: showCursor,
        excludeDesktopIcons: excludeDesktopIcons,
        excludeDesktopWidgets: excludeDesktopWidgets,
        excludeOwnApplication: excludeOwnApplication,
        quickLookCaptures: quickLookCaptures
      )
      let acquisitionDurationMs = Int(Date().timeIntervalSince(acquisitionStartedAt) * 1000)

      let savedPayloads = payloads.compactMap { result -> DisplayCapturePayload? in
        if case .success(let payload) = result { return payload }
        return nil
      }
      var failures: [CGDirectDisplayID: CaptureError] = [:]
      for result in payloads {
        if case .failure(let displayID, let error) = result {
          failures[displayID] = error
        }
      }

      let saveStartedAt = Date()
      let saveResult = await saveDisplayPayloads(
        savedPayloads,
        to: saveDirectory,
        baseFileName: fileName,
        format: format,
        context: context
      )
      let savedURLs = saveResult.savedURLs
      for (displayID, error) in saveResult.failures {
        failures[displayID] = error
      }
      let saveDurationMs = Int(Date().timeIntervalSince(saveStartedAt) * 1000)
      let captureScope = targetDisplayIDs == nil ? "all-displays" : "selected-displays"
      let completionMessage = targetDisplayIDs == nil
        ? "Multi-display fullscreen capture completed"
        : "Selected-display fullscreen capture completed"

      DiagnosticLogger.shared.log(
        acquisitionDurationMs <= 50 ? .info : .warning,
        .capture,
        completionMessage,
        context: [
          "captureScope": captureScope,
          "displayCount": "\(targets.count)",
          "savedCount": "\(savedURLs.count)",
          "failureCount": "\(failures.count)",
          "acquisition_ms": "\(acquisitionDurationMs)",
          "save_ms": "\(saveDurationMs)",
          "target_ms": "50",
          "perfect_ms": "30",
        ]
      )

      return MultiDisplayScreenshotResult(
        savedURLs: savedURLs,
        failures: failures,
        acquisitionDurationMs: acquisitionDurationMs,
        saveDurationMs: saveDurationMs
      )
    } catch {
      DiagnosticLogger.shared.logError(.capture, error, "Multi-display fullscreen capture failed")
      return MultiDisplayScreenshotResult(
        savedURLs: [],
        failures: [fallbackDisplayID: .captureFailed(error.localizedDescription)],
        acquisitionDurationMs: 0,
        saveDurationMs: 0
      )
    }
  }

  private func makeDisplayCaptureTargets(
    content: SCShareableContent,
    targetDisplayIDs: Set<CGDirectDisplayID>? = nil
  ) -> [DisplayCaptureTarget] {
    NSScreen.screens.enumerated().compactMap { order, screen in
      guard let displayID = screen.displayID,
            targetDisplayIDs?.contains(displayID) ?? true,
            let display = content.displays.first(where: { $0.displayID == Int(displayID) }) else {
        return nil
      }

      return DisplayCaptureTarget(
        displayID: displayID,
        order: order,
        screen: screen,
        screenFrame: screen.frame,
        display: display,
        scaleFactor: displaySnapshotScaleFactor(for: screen, display: display)
      )
    }
  }

  private func makeFastDisplayCaptureTargets(
    targetDisplayIDs: Set<CGDirectDisplayID>? = nil
  ) -> [DisplayCaptureTarget] {
    NSScreen.screens.enumerated().compactMap { order, screen in
      guard let displayID = screen.displayID,
            targetDisplayIDs?.contains(displayID) ?? true else { return nil }
      return DisplayCaptureTarget(
        displayID: displayID,
        order: order,
        screen: screen,
        screenFrame: screen.frame,
        display: nil,
        scaleFactor: screen.backingScaleFactor
      )
    }
  }

  /// Fullscreen keeps using ScreenCaptureKit while desktop elements are hidden: Core Graphics
  /// was not measurably faster there, since nothing on screen waits for the image.
  private func canUseFastDisplayCapturePath(
    showCursor: Bool,
    excludeDesktopIcons: Bool,
    excludeDesktopWidgets: Bool,
    excludeOwnApplication: Bool,
    allowFastPathWhenOwnApplicationHidden: Bool
  ) -> Bool {
    !showCursor
      && !excludeDesktopIcons
      && !excludeDesktopWidgets
      && (!excludeOwnApplication || allowFastPathWhenOwnApplicationHidden)
  }

  private func captureDisplayPayloads(
    targets: [DisplayCaptureTarget],
    content: SCShareableContent?,
    canUseFastPath: Bool,
    showCursor: Bool,
    excludeDesktopIcons: Bool,
    excludeDesktopWidgets: Bool,
    excludeOwnApplication: Bool,
    quickLookCaptures: [ImmediateQuickLookCapture]
  ) async -> [DisplayPayloadResult] {
    if canUseFastPath {
      return await captureDisplayPayloadsUsingCoreGraphics(
        targets: targets,
        excludedWindowIDs: CaptureChromeWindowRegistry.shared.screenshotExcludedWindowIDs()
      )
    }

    guard let content else {
      return targets.map { .failure($0.displayID, .noDisplayFound) }
    }

    let ownApplications: [SCRunningApplication]
    do {
      ownApplications = try await ownApplicationsForFilter(
        content: content,
        excludeOwnApplication: excludeOwnApplication
      )
    } catch {
      return targets.map { .failure($0.displayID, .captureFailed(error.localizedDescription)) }
    }

    let requests = targets.compactMap {
      target -> (
        displayID: CGDirectDisplayID,
        order: Int,
        screenFrame: CGRect,
        filter: SCContentFilter,
        configuration: SCStreamConfiguration,
        captureScale: CGFloat,
        outputScale: CGFloat
      )? in
      guard let display = target.display else { return nil }
      let filter = buildFilter(
        display: display,
        content: content,
        excludeDesktopIcons: excludeDesktopIcons,
        excludeDesktopWidgets: excludeDesktopWidgets,
        excludeOwnApplication: excludeOwnApplication,
        ownApplications: ownApplications
      )
      let nativeScaleFactor = displaySnapshotScaleFactor(
        for: target.screen,
        display: display,
        contentFilter: filter
      )
      let captureScale = nativeScaleFactor
      let outputScale = max(nativeScaleFactor, Self.minimumScreenshotOutputScaleFactor)
      let configuration = makeDisplaySnapshotConfiguration(
        for: target.screen,
        scaleFactor: captureScale,
        showsCursor: showCursor
      )
      return (target.displayID, target.order, target.screenFrame, filter, configuration, captureScale, outputScale)
    }

    return await withTaskGroup(of: DisplayPayloadResult.self) { group in
      for request in requests {
        group.addTask {
          do {
            let image = try await Self.captureImageCompat(
              contentFilter: request.filter,
              configuration: request.configuration
            )
            let restoredImage = Self.imageByCompositingQuickLookWindows(
              baseImage: image,
              screenFrame: request.screenFrame,
              captures: quickLookCaptures.filter { $0.displayID == request.displayID }
            )
            let imageScaleFactor = Self.imageScaleFactor(
              for: restoredImage,
              screenFrame: request.screenFrame,
              fallback: request.captureScale
            )
            let promotedImage = Self.promoteScreenshotImageIfNeeded(
              restoredImage,
              logicalSize: request.screenFrame.size,
              sourceScaleFactor: imageScaleFactor,
              minimumOutputScaleFactor: request.outputScale,
              colorSpaceName: request.configuration.colorSpaceName
            )
            return .success(
              DisplayCapturePayload(
                displayID: request.displayID,
                order: request.order,
                image: promotedImage.image,
                scaleFactor: promotedImage.scaleFactor
              )
            )
          } catch {
            return .failure(request.displayID, .captureFailed(error.localizedDescription))
          }
        }
      }

      var results: [DisplayPayloadResult] = []
      for await result in group {
        results.append(result)
      }
      return results.sorted(by: Self.displayPayloadResultOrder)
    }
  }

  private nonisolated func captureDisplayPayloadsUsingCoreGraphics(
    targets: [DisplayCaptureTarget],
    excludedWindowIDs: Set<CGWindowID>
  ) async -> [DisplayPayloadResult] {
    let requests = targets.map {
      (
        displayID: $0.displayID,
        order: $0.order,
        screenFrame: $0.screenFrame,
        scaleFactor: $0.scaleFactor
      )
    }

    return await withTaskGroup(of: DisplayPayloadResult.self) { group in
      for request in requests {
        group.addTask {
          guard let image = WindowListDisplaySnapshot.captureDisplay(
            request.displayID,
            excluding: excludedWindowIDs,
            hiding: .none
          ) else {
            return .failure(request.displayID, .captureFailed(L10n.ScreenCapture.unableToCaptureSelectedArea))
          }

          let imageScaleFactor = Self.imageScaleFactor(
            for: image,
            screenFrame: request.screenFrame,
            fallback: request.scaleFactor
          )
          let promotedImage = Self.promoteScreenshotImageIfNeeded(
            image,
            logicalSize: request.screenFrame.size,
            sourceScaleFactor: imageScaleFactor,
            minimumOutputScaleFactor: max(
              request.scaleFactor,
              Self.minimumScreenshotOutputScaleFactor
            ),
            colorSpaceName: nil
          )

          return .success(
            DisplayCapturePayload(
              displayID: request.displayID,
              order: request.order,
              image: promotedImage.image,
              scaleFactor: promotedImage.scaleFactor
            )
          )
        }
      }

      var results: [DisplayPayloadResult] = []
      for await result in group {
        results.append(result)
      }
      return results.sorted(by: Self.displayPayloadResultOrder)
    }
  }

  private nonisolated static func displayPayloadResultOrder(_ lhs: DisplayPayloadResult, _ rhs: DisplayPayloadResult) -> Bool {
    func order(_ result: DisplayPayloadResult) -> Int {
      switch result {
      case .success(let payload):
        return payload.order
      case .failure:
        return Int.max
      }
    }
    return order(lhs) < order(rhs)
  }

  private func saveDisplayPayloads(
    _ payloads: [DisplayCapturePayload],
    to directory: URL,
    baseFileName: String?,
    format: ImageFormat,
    context: CaptureContext = .empty
  ) async -> (savedURLs: [URL], failures: [CGDirectDisplayID: CaptureError]) {
    guard !payloads.isEmpty else {
      return ([], [:])
    }

    let baseName = CaptureOutputNaming.resolveBaseName(
      customName: baseFileName,
      kind: .screenshot,
      context: context
    )
    let needsDisplaySuffix = payloads.count > 1

    return await withTaskGroup(of: (order: Int, displayID: CGDirectDisplayID, result: CaptureResult).self) { group in
      for payload in payloads {
        let outputName = needsDisplaySuffix ? "\(baseName)_Display-\(payload.order + 1)" : baseName
        group.addTask { [weak self] in
          guard let self else {
            return (payload.order, payload.displayID, .failure(.captureFailed(L10n.ScreenCapture.unableToCaptureSelectedArea)))
          }

          let result = await self.saveImage(
            payload.image,
            to: directory,
            fileName: outputName,
            format: format,
            scaleFactor: payload.scaleFactor,
            emitCompletion: false,
            context: context
          )
          return (payload.order, payload.displayID, result)
        }
      }

      var saved: [(order: Int, url: URL)] = []
      var failures: [CGDirectDisplayID: CaptureError] = [:]
      for await item in group {
        switch item.result {
        case .success(let url):
          saved.append((item.order, url))
        case .failure(let error):
          failures[item.displayID] = error
        }
      }

      let urls = saved.sorted { $0.order < $1.order }.map(\.url)
      return (urls, failures)
    }
  }

  // MARK: - Capture Specific Area

  /// Capture a specific rectangular area of the screen
  /// - Parameters:
  ///   - rect: The rectangle area to capture (in screen coordinates)
  ///   - saveDirectory: Directory URL where the screenshot will be saved
  ///   - fileName: Optional custom filename (without extension)
  ///   - format: Image format for saving
  ///   - showCursor: Whether the cursor should appear in the captured screenshot
  /// - Returns: CaptureResult with the saved file URL or error
  func captureArea(
    rect: CGRect,
    saveDirectory: URL,
    fileName: String? = nil,
    format: ImageFormat = .png,
    showCursor: Bool = false,
    excludeDesktopIcons: Bool = false,
    excludeDesktopWidgets: Bool = false,
    excludeOwnApplication: Bool = false,
    prefetchedContentTask: ShareableContentPrefetchTask? = nil,
    context: CaptureContext = .empty,
    freeform: FreeformSelection? = nil,
    invocation: CaptureInvocation = .interactive
  ) async -> CaptureResult {
    if let unavailableError = await ensureCaptureAvailability(promptsForPermission: invocation.promptsForPermission) {
      return .failure(unavailableError)
    }

    isCapturing = true
    defer { isCapturing = false }
    DiagnosticLogger.shared.log(.info, .capture, "Area capture started \(Int(rect.width))x\(Int(rect.height))")

    do {
      let intersectingDisplayIDs = Self.displayIDsIntersecting(rect)

      // Multi-display composite path: when the selection spans ≥2 displays,
      // capture all intersecting displays in parallel and composite them using
      // the frozen path's battle-tested algorithm (DRY).
      if intersectingDisplayIDs.count > 1 {
        DiagnosticLogger.shared.log(
          .info,
          .capture,
          "Area capture spans multiple displays, using composite path",
          context: [
            "displayCount": "\(intersectingDisplayIDs.count)",
            "rect": "\(Int(rect.origin.x)),\(Int(rect.origin.y)) \(Int(rect.width))x\(Int(rect.height))",
          ]
        )

        let compositeResult = try await captureAreaComposite(
          rect: rect,
          displayIDs: intersectingDisplayIDs,
          showCursor: showCursor,
          excludeDesktopIcons: excludeDesktopIcons,
          excludeDesktopWidgets: excludeDesktopWidgets,
          excludeOwnApplication: excludeOwnApplication,
          prefetchedContentTask: prefetchedContentTask
        )

        return await saveImage(
          compositeResult.image,
          to: saveDirectory,
          fileName: fileName,
          format: format,
          scaleFactor: compositeResult.scaleFactor,
          emitCompletion: invocation.emitsCompletion,
          context: context,
          captureOrigin: rect,
          freeform: freeform
        )
      }

      // Single-display optimized path (existing behavior, unchanged).
      let preparedContext = try await makePreparedAreaCaptureContext(
        rect: rect,
        showCursor: showCursor,
        excludeDesktopIcons: excludeDesktopIcons,
        excludeDesktopWidgets: excludeDesktopWidgets,
        excludeOwnApplication: excludeOwnApplication,
        prefetchedContentTask: prefetchedContentTask,
        minimumOutputScaleFactor: Self.minimumScreenshotOutputScaleFactor
      )

      guard let captured = try await capturePreparedArea(preparedContext) else {
        return .failure(.captureFailed(L10n.ScreenCapture.failedToCropCapturedImage))
      }

      // Save the cropped image. Use the post-reconciliation scale so DPI metadata
      // matches the actual returned pixels (native density; mixed composites may promote).
      return await saveImage(
        captured.image,
        to: saveDirectory,
        fileName: fileName,
        format: format,
        scaleFactor: captured.scaleFactor,
        emitCompletion: invocation.emitsCompletion,
        context: context,
        captureOrigin: rect,
        freeform: freeform
      )

    } catch {
      DiagnosticLogger.shared.log(.error, .capture, "Area capture failed: \(error.localizedDescription)")
      return .failure(.captureFailed(error.localizedDescription))
    }
  }

  func captureWindow(
    target: WindowCaptureTarget,
    saveDirectory: URL,
    fileName: String? = nil,
    format: ImageFormat = .png,
    showCursor: Bool = false,
    excludeDesktopIcons: Bool = false,
    excludeDesktopWidgets: Bool = false,
    excludeOwnApplication: Bool = false,
    prefetchedContentTask: ShareableContentPrefetchTask? = nil,
    immediateMenuBarPopoverCapture: ImmediateMenuBarPopoverCapture? = nil,
    context: CaptureContext = .empty,
    invocation: CaptureInvocation = .interactive
  ) async -> CaptureResult {
    if let unavailableError = await ensureCaptureAvailability(promptsForPermission: invocation.promptsForPermission) {
      return .failure(unavailableError)
    }

    isCapturing = true
    defer { isCapturing = false }
    DiagnosticLogger.shared.log(
      .info,
      .capture,
      "Window capture started",
      context: ["windowID": "\(target.windowID)"]
    )

    let shareableWindow = await WindowSelectionQueryService.resolveWindow(
      windowID: target.windowID,
      prefetchedContentTask: prefetchedContentTask
    )
    let imagePath = WindowCaptureImagePath.resolve(
      targetKind: target.kind,
      hasShareableWindow: shareableWindow != nil,
      hasRetainedMenuBarPopover: immediateMenuBarPopoverCapture != nil
    )

    switch imagePath {
    case .screenCaptureKit:
      guard let shareableWindow else {
        assertionFailure("ScreenCaptureKit path selected without a shareable window")
        return .failure(.captureFailed(L10n.ScreenCapture.failedToCropCapturedImage))
      }

      do {
        let windowImage = try await captureWindowImage(
          shareableWindow,
          fallbackTarget: target,
          showCursor: showCursor,
          includeWindowShadowOverride: invocation.windowShadowOverride
        )
        return await saveImage(
          windowImage.image,
          to: saveDirectory,
          fileName: fileName,
          format: format,
          scaleFactor: windowImage.scaleFactor,
          emitCompletion: invocation.emitsCompletion,
          context: context,
          captureOrigin: target.frame
        )
      } catch {
        DiagnosticLogger.shared.logError(
          .capture,
          error,
          "Exact window capture failed; falling back to rect capture"
        )
      }

    case .retainedMenuBarPopover:
      guard let immediateMenuBarPopoverCapture else {
        assertionFailure("Retained popover path selected without an image")
        return .failure(.captureFailed(L10n.ScreenCapture.failedToCropCapturedImage))
      }
      return await saveImage(
        immediateMenuBarPopoverCapture.image,
        to: saveDirectory,
        fileName: fileName,
        format: format,
        scaleFactor: immediateMenuBarPopoverCapture.scaleFactor,
        emitCompletion: invocation.emitsCompletion,
        context: context,
        captureOrigin: target.frame
      )

    case .coreGraphicsWindow:
      if let windowImage = await captureMenuBarPopoverImage(target: target) {
        return await saveImage(
          windowImage.image,
          to: saveDirectory,
          fileName: fileName,
          format: format,
          scaleFactor: windowImage.scaleFactor,
          emitCompletion: invocation.emitsCompletion,
          context: context,
          captureOrigin: target.frame
        )
      }
      DiagnosticLogger.shared.log(
        .info,
        .capture,
        "Menu bar popover Core Graphics capture failed; falling back to area capture",
        context: ["windowID": "\(target.windowID)"]
      )

    case .areaFallback:
      DiagnosticLogger.shared.log(
        .info,
        .capture,
        "Window missing from shareable content; falling back to area capture",
        context: ["windowID": "\(target.windowID)"]
      )
    }

    // A rect capture would return whatever covers the window; a headless
    // caller asked for this window, so report the failure instead.
    guard invocation.allowsBestEffortFallback else {
      return .failure(.captureFailed("The window could not be captured directly; it may have closed or moved"))
    }

    return await captureArea(
      rect: target.frame,
      saveDirectory: saveDirectory,
      fileName: fileName,
      format: format,
      showCursor: showCursor,
      excludeDesktopIcons: excludeDesktopIcons,
      excludeDesktopWidgets: excludeDesktopWidgets,
      excludeOwnApplication: excludeOwnApplication,
      prefetchedContentTask: prefetchedContentTask,
      context: context,
      invocation: invocation
    )
  }

  private func captureMenuBarPopoverImage(
    target: WindowCaptureTarget
  ) async -> (image: CGImage, scaleFactor: CGFloat)? {
    let image = await Task.detached(priority: .userInitiated) {
      CGImage(
        windowListFromArrayScreenBounds: .null,
        windowArray: [target.windowID] as CFArray,
        imageOption: [.bestResolution]
      )
    }.value

    guard let image else { return nil }
    let scaleFactor = max(
      Self.imageScaleFactor(
        for: image,
        screenFrame: target.frame,
        fallback: Self.minimumScreenshotOutputScaleFactor
      ),
      Self.minimumScreenshotOutputScaleFactor
    )
    return (image, scaleFactor)
  }

  // MARK: - Image Saving

  /// Save a CGImage to disk with write verification
  ///
  /// - Parameter captureOrigin: the captured region in screen coordinates, remembered so a later
  ///   pin can animate out of the place the shot was taken rather than out of the screen center.
  private func saveImage(
    _ sourceImage: CGImage,
    to directory: URL,
    fileName: String?,
    format: ImageFormat,
    scaleFactor: CGFloat? = nil,
    emitCompletion: Bool = true,
    context: CaptureContext = .empty,
    captureOrigin: CGRect? = nil,
    freeform: FreeformSelection? = nil
  ) async -> CaptureResult {
    // Settings and config only offer formats this Mac can encode, but a synced or
    // hand-edited preference can still name one (AVIF on an older macOS). Fall back to PNG.
    // Keep freeform transparency even when the default format is opaque.
    let requestedFormat: ImageFormat = freeform == nil ? format : .png
    let format: ImageFormat = requestedFormat.isEncoderAvailable ? requestedFormat : .png
    if !requestedFormat.isEncoderAvailable {
      DiagnosticLogger.shared.log(
        .warning,
        .capture,
        "Image encoder unavailable, saving PNG instead",
        context: ["requested": requestedFormat.fileExtension]
      )
    }

    let directoryAccess = SandboxFileAccessManager.shared.beginAccessingURL(directory)
    defer { directoryAccess.stop() }
    let scopedDirectory = directoryAccess.url

    // Resolve filename using user-configurable template (with legacy fallback).
    let baseName = CaptureOutputNaming.resolveBaseName(
      customName: fileName,
      kind: .screenshot,
      context: context
    )
    let fileExtension = format.fileExtension

    logger.info("Saving capture to \(scopedDirectory.lastPathComponent)/\(baseName).\(fileExtension)")

    // Capture format properties before entering detached task
    let utType = format.utType

    // Move file I/O to background thread to avoid blocking main thread
    let isWebP = fileExtension == "webp"
    let destinationProperties = Self.imageDestinationProperties(for: format, scaleFactor: scaleFactor)
    let fileURL = CaptureOutputNaming.makeUniqueFileURL(
      in: scopedDirectory,
      baseName: baseName,
      fileExtension: fileExtension
    )
    let writeResult: Result<URL, CaptureError> = await Task.detached {
      // Create directory if needed
      do {
        try FileManager.default.createDirectory(
          at: fileURL.deletingLastPathComponent(),
          withIntermediateDirectories: true
        )
      } catch {
        return .failure(.saveFailed(L10n.ScreenCapture.couldNotCreateDirectory(error.localizedDescription)))
      }

      guard let normalized = ScreenshotColorSpace.normalizedForExport(sourceImage) else {
        return .failure(.saveFailed(L10n.ScreenCapture.failedToCreateImageFromFrame))
      }
      let image: CGImage
      if let freeform {
        guard let masked = freeform.maskedImage(normalized) else {
          return .failure(.saveFailed(L10n.ScreenCapture.failedToCropCapturedImage))
        }
        image = masked
      } else {
        image = normalized
      }

      // Encode under a hidden name, mark it, then rename it into place: Finder and
      // folder watchers only ever see a complete, already-marked screenshot.
      let temporaryURL = ScreenshotMarker.temporaryURL(for: fileURL)
      var published = false
      defer {
        if !published { try? FileManager.default.removeItem(at: temporaryURL) }
      }

      if isWebP {
        // WebP: use WebPEncoder (cwebp CLI) since ImageIO doesn't support WebP encoding
        guard WebPEncoderService.write(image, to: temporaryURL) else {
          return .failure(.saveFailed(L10n.ScreenCapture.webpEncodingFailed))
        }
      } else {
        // PNG/JPEG/HEIC/AVIF: use CGImageDestination
        guard
          let destination = CGImageDestinationCreateWithURL(
            temporaryURL as CFURL,
            utType,
            1,
            nil
          )
        else {
          return .failure(.saveFailed(L10n.ScreenCapture.couldNotCreateImageDestination))
        }

        CGImageDestinationAddImage(destination, image, destinationProperties)

        guard CGImageDestinationFinalize(destination) else {
          return .failure(.saveFailed(L10n.ScreenCapture.failedToWriteImageToDisk))
        }
      }

      // Verify file is fully written
      guard await Self.verifyFileWritten(at: temporaryURL) else {
        return .failure(.saveFailed(L10n.ScreenCapture.fileWriteVerificationFailed(fileURL.lastPathComponent)))
      }
      ScreenshotMarker.mark(at: temporaryURL)

      // Never overwrite: if another file took the name meanwhile, pick the next free one.
      var finalURL = fileURL
      for _ in 0..<8 {
        do {
          try ScreenshotMarker.moveIntoPlace(temporaryURL, at: finalURL, overwriting: false)
          published = true
          return .success(finalURL)
        } catch POSIXError.EEXIST {
          finalURL = CaptureOutputNaming.makeUniqueFileURL(
            in: scopedDirectory,
            baseName: baseName,
            fileExtension: fileExtension
          )
        } catch {
          return .failure(.saveFailed(L10n.ScreenCapture.failedToWriteImageToDisk))
        }
      }
      return .failure(.saveFailed(L10n.ScreenCapture.failedToWriteImageToDisk))
    }.value

    switch writeResult {
    case .success(let url):
      if let captureOrigin {
        CaptureOriginStore.shared.record(url: url, screenRect: captureOrigin)
      }
      DiagnosticLogger.shared.log(.info, .capture, "Capture saved: \(url.lastPathComponent)")
      // Automation conditions and variables prefer what the capture knows (window app, title).
      AutomationRunner.shared.noteCaptureContext(context)
      if emitCompletion {
        captureCompletedSubject.send(CaptureCompletionEvent(url: url, routing: context.postCaptureRouting))
      }
      return .success(url)
    case .failure(let error):
      DiagnosticLogger.shared.log(.error, .capture, "Save failed: \(error.localizedDescription)")
      logger.error("Save failed: \(error.localizedDescription)")
      return .failure(error)
    }
  }

  /// Save an already-processed image (for example OCR/cutout post-processing flows)
  /// using the same naming, sandbox access, verification, and post-capture pipeline.
  func saveProcessedImage(
    _ image: CGImage,
    to directory: URL,
    fileName: String? = nil,
    format: ImageFormat = .png,
    scaleFactor: CGFloat? = nil,
    emitCompletion: Bool = true,
    context: CaptureContext = .empty,
    captureOrigin: CGRect? = nil,
    freeform: FreeformSelection? = nil
  ) async -> CaptureResult {
    await saveImage(
      image,
      to: directory,
      fileName: fileName,
      format: format,
      scaleFactor: scaleFactor,
      emitCompletion: emitCompletion,
      context: context,
      captureOrigin: captureOrigin,
      freeform: freeform
    )
  }

  /// Verify file exists on disk with non-zero size, retrying up to maxAttempts.
  /// Runs on caller's thread (designed for background execution).
  private nonisolated static func verifyFileWritten(at url: URL, maxAttempts: Int = 3, delayMs: UInt64 = 50) async -> Bool {
    let logger = Logger(subsystem: "Snapzy", category: "ScreenCaptureManager")
    for attempt in 1...maxAttempts {
      if FileManager.default.fileExists(atPath: url.path) {
        let attrs = try? FileManager.default.attributesOfItem(atPath: url.path)
        let size = attrs?[.size] as? UInt64 ?? 0
        if size > 0 {
          logger.debug("File verified on attempt \(attempt): \(url.lastPathComponent) (\(size) bytes)")
          return true
        }
      }
      if attempt < maxAttempts {
        try? await Task.sleep(nanoseconds: delayMs * 1_000_000)
      }
    }
    logger.error("File verification failed after \(maxAttempts) attempts: \(url.lastPathComponent)")
    return false
  }

  private nonisolated static func imageDestinationProperties(
    for format: ImageFormat,
    scaleFactor: CGFloat?
  ) -> CFDictionary? {
    let resolvedScale = max(Double(scaleFactor ?? 1.0), 1.0)
    let dpi = resolvedScale * 72.0
    var properties: [CFString: Any] = [
      kCGImagePropertyDPIWidth: dpi,
      kCGImagePropertyDPIHeight: dpi
    ]

    switch format {
    case .png:
      let pixelsPerMeter = Int((dpi / 0.0254).rounded())
      properties[kCGImagePropertyPNGDictionary] = [
        kCGImagePropertyPNGXPixelsPerMeter: pixelsPerMeter,
        kCGImagePropertyPNGYPixelsPerMeter: pixelsPerMeter
      ] as CFDictionary
    case .jpeg(let quality), .heic(let quality), .avif(let quality):
      properties[kCGImageDestinationLossyCompressionQuality] = quality
    case .webp:
      break
    }

    return properties as CFDictionary
  }

  // MARK: - Utility

  /// Restore Quick Look previews that ScreenCaptureKit omits from a filtered
  /// display capture.
  ///
  /// Retained frames are AppKit global rectangles (origin at the bottom left).
  /// This context is untransformed, so it draws in that same bottom-left space:
  /// destination Y is the frame's bottom, `frame.minY - screenFrame.minY`.
  /// `WindowCaptureSelectionPolicy.displaySnapshotCropRect` keeps a top-left
  /// crop because `CGImage` pixels start at the top. Using that top-left Y as
  /// the destination places the retained crop at its vertical mirror.
  nonisolated static func imageByCompositingQuickLookWindows(
    baseImage: CGImage,
    screenFrame: CGRect,
    captures: [ImmediateQuickLookCapture]
  ) -> CGImage {
    // `CGRect.width` and `height` are absolute. A negative stored size would
    // otherwise pass and be composited against the standardized frame.
    guard
      !captures.isEmpty,
      screenFrame.size.width > 0,
      screenFrame.size.height > 0,
      baseImage.width > 0,
      baseImage.height > 0
    else {
      return baseImage
    }

    let baseBounds = CGRect(x: 0, y: 0, width: baseImage.width, height: baseImage.height)
    let scaleX = CGFloat(baseImage.width) / screenFrame.width
    let scaleY = CGFloat(baseImage.height) / screenFrame.height
    let colorSpace = baseImage.colorSpace ?? CGColorSpaceCreateDeviceRGB()
    guard let context = CGContext(
      data: nil,
      width: baseImage.width,
      height: baseImage.height,
      bitsPerComponent: 8,
      bytesPerRow: 0,
      space: colorSpace,
      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ) else {
      return baseImage
    }

    context.interpolationQuality = .none
    context.draw(baseImage, in: baseBounds)

    for capture in captures where capture.frame.intersects(screenFrame) {
      let frame = capture.frame.intersection(screenFrame)
      guard !frame.isEmpty else { continue }

      let destinationRect = CGRect(
        x: (frame.minX - screenFrame.minX) * scaleX,
        y: (frame.minY - screenFrame.minY) * scaleY,
        width: frame.width * scaleX,
        height: frame.height * scaleY
      ).integral.intersection(baseBounds)
      guard !destinationRect.isEmpty else { continue }

      context.draw(capture.image, in: destinationRect)
    }

    return context.makeImage() ?? baseImage
  }

  /// Get list of available displays
  func getAvailableDisplays() async -> [SCDisplay] {
    do {
      let content = try await SCShareableContent.current
      return content.displays
    } catch {
      DiagnosticLogger.shared.log(.warning, .capture, "Failed to get available displays", context: ["error": error.localizedDescription])
      return []
    }
  }

  /// Capture a specific area and return as CGImage (for OCR)
  func captureAreaAsImage(
    rect: CGRect,
    excludeDesktopIcons: Bool = false,
    excludeDesktopWidgets: Bool = false,
    excludeOwnApplication: Bool = false,
    prefetchedContentTask: ShareableContentPrefetchTask? = nil
  ) async throws -> CGImage? {
    if let unavailableError = await ensureCaptureAvailability() {
      throw unavailableError
    }

    // Multi-display composite path for OCR/cutout: when the selection spans
    // ≥2 displays, capture and composite all intersecting displays.
    let intersectingDisplayIDs = Self.displayIDsIntersecting(rect)
    if intersectingDisplayIDs.count > 1 {
      let compositeResult = try await captureAreaComposite(
        rect: rect,
        displayIDs: intersectingDisplayIDs,
        showCursor: false,
        excludeDesktopIcons: excludeDesktopIcons,
        excludeDesktopWidgets: excludeDesktopWidgets,
        excludeOwnApplication: excludeOwnApplication,
        prefetchedContentTask: prefetchedContentTask
      )
      return compositeResult.image
    }

    let context = try await makePreparedAreaCaptureContext(
      rect: rect,
      showCursor: false,
      excludeDesktopIcons: excludeDesktopIcons,
      excludeDesktopWidgets: excludeDesktopWidgets,
      excludeOwnApplication: excludeOwnApplication,
      prefetchedContentTask: prefetchedContentTask
    )

    return try await capturePreparedArea(context)?.image
  }

  func prepareAreaCapture(
    rect: CGRect,
    showCursor: Bool = false,
    excludeDesktopIcons: Bool = false,
    excludeDesktopWidgets: Bool = false,
    excludeOwnApplication: Bool = false,
    prefetchedContentTask: ShareableContentPrefetchTask? = nil
  ) async throws -> PreparedAreaCaptureContext {
    if let unavailableError = await ensureCaptureAvailability() {
      throw unavailableError
    }

    return try await makePreparedAreaCaptureContext(
      rect: rect,
      showCursor: showCursor,
      excludeDesktopIcons: excludeDesktopIcons,
      excludeDesktopWidgets: excludeDesktopWidgets,
      excludeOwnApplication: excludeOwnApplication,
      prefetchedContentTask: prefetchedContentTask
    )
  }

  func capturePreparedArea(_ context: PreparedAreaCaptureContext) async throws -> PreparedAreaCaptureResult? {
    let fullImage = try await Self.captureImageCompat(
      contentFilter: context.contentFilter,
      configuration: context.configuration
    )
    let restoredImage = Self.imageByCompositingQuickLookWindows(
      baseImage: fullImage,
      screenFrame: context.screenFrame,
      captures: context.quickLookCaptures
    )

    // Reconcile assumed-vs-actual: SCStream can return an image whose pixel
    // size differs from `screenFrame × assumedScale` on scaled HiDPI displays.
    // Trusting the pre-computed `pixelCropRect` against the actual image clamps
    // the crop to upper-left when the image is smaller than assumed (issue #308).
    let reconciled = Self.reconciledPixelCrop(
      fullImagePixelWidth: restoredImage.width,
      fullImagePixelHeight: restoredImage.height,
      screenFrame: context.screenFrame,
      logicalSourceRect: context.sourceRect,
      logicalCropSize: context.logicalCropSize,
      fallbackScale: context.scaleFactor
    )

    let assumedWidth = Int(context.assumedFullPixelSize.width.rounded())
    let assumedHeight = Int(context.assumedFullPixelSize.height.rounded())
    let mismatch =
      abs(restoredImage.width - assumedWidth) > 1 ||
      abs(restoredImage.height - assumedHeight) > 1

    DiagnosticLogger.shared.log(
      .debug,
      .capture,
      "Area captured image",
      context: [
        "displayID": "\(context.displayID)",
        "actualFull": "\(restoredImage.width)x\(restoredImage.height)",
        "assumedFull": "\(assumedWidth)x\(assumedHeight)",
        "actualScale": String(format: "%.3f", Double(reconciled.actualScale)),
        "assumedScale": String(format: "%.3f", Double(context.scaleFactor)),
        "rebuiltCrop": "\(Int(reconciled.pixelCrop.origin.x))x\(Int(reconciled.pixelCrop.origin.y))+\(Int(reconciled.pixelCrop.width))x\(Int(reconciled.pixelCrop.height))",
      ]
    )

    if mismatch {
      DiagnosticLogger.shared.log(
        .info,
        .capture,
        "#308 dimension mismatch (actual≠assumed) — rebuilt crop from actual pixels",
        context: [
          "displayID": "\(context.displayID)",
          "actualFull": "\(restoredImage.width)x\(restoredImage.height)",
          "assumedFull": "\(assumedWidth)x\(assumedHeight)",
          "actualScale": String(format: "%.3f", Double(reconciled.actualScale)),
        ]
      )
    }

    let fullImageBounds = CGRect(
      x: 0,
      y: 0,
      width: restoredImage.width,
      height: restoredImage.height
    )
    let capturedImage: CGImage?
    if reconciled.pixelCrop.integral == fullImageBounds.integral {
      capturedImage = restoredImage
    } else if reconciled.pixelCrop.isEmpty {
      capturedImage = nil
    } else {
      capturedImage = restoredImage.cropping(to: reconciled.pixelCrop)
    }

    guard let capturedImage else {
      return nil
    }

    // Promote only when the caller requested a higher output density than the
    // captured native scale (e.g. mixed-DPI composite). Native-density images
    // pass through unchanged; the sharpener only runs when an actual upscale happened.
    let promoted = FrozenAreaCaptureSession.imageByPromotingScaleIfNeeded(
      capturedImage,
      logicalSize: context.logicalCropSize,
      sourceScaleFactor: reconciled.actualScale,
      minimumOutputScaleFactor: context.minimumOutputScaleFactor,
      colorSpaceName: context.configuration.colorSpaceName
    )

    let didPromote = promoted.scaleFactor > reconciled.actualScale + 0.0001
    let outputImage = didPromote
      ? FrozenAreaCaptureSession.sharpenPromotedImageIfUseful(
        promoted.image,
        colorSpaceName: context.configuration.colorSpaceName
      )
      : promoted.image

    return PreparedAreaCaptureResult(image: outputImage, scaleFactor: promoted.scaleFactor)
  }

  /// Pure geometry helper — given the actually-returned pixel dimensions, the
  /// logical screen frame, and the logical (point-space, top-left, screen-local)
  /// source rect, returns the pixel crop rect and the derived actual scale.
  /// Exposed (internal) for unit-testing scale-mismatch without SCStream.
  nonisolated static func reconciledPixelCrop(
    fullImagePixelWidth: Int,
    fullImagePixelHeight: Int,
    screenFrame: CGRect,
    logicalSourceRect: CGRect,
    logicalCropSize: CGSize,
    fallbackScale: CGFloat
  ) -> (pixelCrop: CGRect, actualScale: CGFloat) {
    let actualScale = dimensionScale(
      pixelWidth: fullImagePixelWidth,
      pixelHeight: fullImagePixelHeight,
      frame: screenFrame
    ) ?? max(fallbackScale, 1)

    let originX = (logicalSourceRect.origin.x * actualScale).rounded()
    let originY = (logicalSourceRect.origin.y * actualScale).rounded()
    let width = CGFloat(max(1, Int((logicalCropSize.width * actualScale).rounded())))
    let height = CGFloat(max(1, Int((logicalCropSize.height * actualScale).rounded())))

    let rawCrop = CGRect(x: originX, y: originY, width: width, height: height)
    let imageBounds = CGRect(
      x: 0,
      y: 0,
      width: CGFloat(fullImagePixelWidth),
      height: CGFloat(fullImagePixelHeight)
    )
    return (rawCrop.intersection(imageBounds), actualScale)
  }

  /// Pure straddle picker — index of the frame in `frames` with the LARGEST area
  /// intersection with `rect`, or `nil` if no frame intersects. Mirrors the
  /// pattern in `AreaSelectionWindow.primaryDisplayID`. Exposed (internal) for
  /// unit-testing the phase-03 selection without `NSScreen`.
  nonisolated static func indexOfLargestIntersectingFrame(
    frames: [CGRect],
    rect: CGRect
  ) -> Int? {
    var bestIndex: Int?
    var bestArea: CGFloat = 0
    for (index, frame) in frames.enumerated() {
      let intersection = frame.intersection(rect)
      guard !intersection.isEmpty else { continue }
      let area = intersection.width * intersection.height
      if area > bestArea {
        bestArea = area
        bestIndex = index
      }
    }
    return bestIndex
  }

  /// Returns all display IDs whose screen frame intersects with the given rect.
  /// When only one display intersects, the caller can use the optimized
  /// single-display path; when ≥2 intersect, the caller switches to the
  /// multi-display composite path. Exposed (internal) for unit-testing.
  static func displayIDsIntersecting(_ rect: CGRect) -> Set<CGDirectDisplayID> {
    var result = Set<CGDirectDisplayID>()
    for screen in NSScreen.screens {
      guard let displayID = screen.displayID else { continue }
      if screen.frame.intersects(rect) {
        result.insert(displayID)
      }
    }
    return result
  }

  // MARK: - Multi-Display Area Composite

  /// Captures all intersecting displays in parallel and composites them into a
  /// single image using `FrozenAreaCaptureSession.cropCompositeImage`. This
  /// reuses the frozen path's battle-tested multi-display composite algorithm
  /// (DRY) for the live area capture path when a selection spans ≥2 displays.
  ///
  /// The caller (`captureArea` / `captureAreaAsImage`) already manages
  /// `isCapturing`, so this method uses `captureDisplaySnapshotsCore` to avoid
  /// double-setting the flag.
  private func captureAreaComposite(
    rect: CGRect,
    displayIDs: Set<CGDirectDisplayID>,
    showCursor: Bool,
    excludeDesktopIcons: Bool,
    excludeDesktopWidgets: Bool,
    excludeOwnApplication: Bool,
    prefetchedContentTask: ShareableContentPrefetchTask?
  ) async throws -> FrozenAreaCropResult {
    // 1. Capture all intersecting displays in parallel (uses core method to
    //    avoid isCapturing double-set since our caller already manages it).
    let snapshots = try await captureDisplaySnapshotsCore(
      displayIDs: displayIDs,
      showCursor: showCursor,
      excludeDesktopIcons: excludeDesktopIcons,
      excludeDesktopWidgets: excludeDesktopWidgets,
      excludeOwnApplication: excludeOwnApplication,
      prefetchedContentTask: prefetchedContentTask
    )

    // 2. Create a temporary session from the captured snapshots (DRY: reuses
    //    the frozen path's FrozenAreaCaptureSession without any freeze UI).
    let session = FrozenAreaCaptureSession.fromSnapshots(Array(snapshots.values))

    // 3. Determine the primary display (largest intersection) for the
    //    AreaSelectionResult. This mirrors how AreaSelectionWindow picks the
    //    primary display during selection.
    let screens = NSScreen.screens
    let frames = screens.map(\.frame)
    let primaryIndex = Self.indexOfLargestIntersectingFrame(frames: frames, rect: rect)
    let primaryDisplayID: CGDirectDisplayID
    if let primaryIndex, let displayID = screens[primaryIndex].displayID {
      primaryDisplayID = displayID
    } else {
      primaryDisplayID = displayIDs.first ?? CGMainDisplayID()
    }

    // 4. Build the selection result that the composite algorithm expects.
    let selectionResult = AreaSelectionResult(
      target: .rect(rect),
      displayID: primaryDisplayID,
      mode: .screenshot,
      displayIDs: displayIDs
    )

    // 5. Composite using the frozen path's algorithm: per-display intersection,
    //    coordinate transforms, pixel alignment, scale normalization, vImage
    //    promotion, sharpening, and CGContext compositing.
    let compositeResult = try session.cropCompositeImage(
      for: selectionResult,
      minimumOutputScaleFactor: Self.minimumScreenshotOutputScaleFactor
    )

    DiagnosticLogger.shared.log(
      .info,
      .capture,
      "Area composite completed",
      context: [
        "displays": "\(displayIDs.count)",
        "outputSize": "\(compositeResult.image.width)x\(compositeResult.image.height)",
        "scaleFactor": String(format: "%.2f", Double(compositeResult.scaleFactor)),
      ]
    )

    return compositeResult
  }

  func makeAreaStreamConfiguration(
    from context: PreparedAreaCaptureContext,
    maximumFrameRate: Int = 30,
    showsCursor: Bool = false,
    queueDepth: Int? = nil
  ) -> SCStreamConfiguration {
    let configuration = SCStreamConfiguration()
    configuration.width = context.outputWidth
    configuration.height = context.outputHeight
    configuration.pixelFormat = kCVPixelFormatType_32BGRA
    configuration.showsCursor = showsCursor
    configuration.sourceRect = context.sourceRect
    configuration.queueDepth = queueDepth ?? (maximumFrameRate >= 60 ? 3 : 2)
    configuration.minimumFrameInterval = CMTime(
      value: 1,
      timescale: CMTimeScale(max(1, maximumFrameRate))
    )
    let includeWindowShadow = UserDefaults.standard.object(forKey: PreferencesKeys.captureIncludeWindowShadow) as? Bool ?? WindowShadowPreference.defaultIncludeShadow
    if #available(macOS 14.0, *) {
      configuration.ignoreShadowsSingleWindow = WindowShadowPreference.ignoreShadowsSingleWindow(includeShadow: includeWindowShadow)
    }
    if #available(macOS 14.2, *) {
      configuration.captureResolution = .best
    }
    configuration.colorSpaceName = context.configuration.colorSpaceName
    return configuration
  }

  private func makePreparedAreaCaptureContext(
    rect: CGRect,
    showCursor: Bool,
    excludeDesktopIcons: Bool,
    excludeDesktopWidgets: Bool,
    excludeOwnApplication: Bool,
    prefetchedContentTask: ShareableContentPrefetchTask?,
    minimumOutputScaleFactor: CGFloat = ScreenCaptureManager.minimumScreenshotOutputScaleFactor
  ) async throws -> PreparedAreaCaptureContext {
    let quickLookCaptures = WindowSelectionQueryService.captureImmediateQuickLookCaptures()
    let includeDesktopWindows = excludeDesktopIcons || excludeDesktopWidgets
    let content = try await loadShareableContent(
      prefetchedContentTask: prefetchedContentTask,
      includeDesktopWindows: includeDesktopWindows
    )

    // Pick the display with the LARGEST intersection (phase-03). Order-dependent
    // `first` pick was wrong for straddling selections — see issue #308 notes and
    // `AreaSelectionWindow.primaryDisplayID` for the mirrored pattern.
    let targetScreen: NSScreen?
    if let bestIndex = Self.indexOfLargestIntersectingFrame(
      frames: NSScreen.screens.map(\.frame),
      rect: rect
    ) {
      targetScreen = NSScreen.screens[bestIndex]
    } else {
      targetScreen = nil
    }

    let targetDisplayID: CGDirectDisplayID
    if let screen = targetScreen,
       let displayID = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID {
      targetDisplayID = displayID
    } else {
      targetDisplayID = CGMainDisplayID()
    }

    guard let display = content.displays.first(where: { $0.displayID == Int(targetDisplayID) })
            ?? content.displays.first
    else {
      throw CaptureError.noDisplayFound
    }

    let contentFilter = buildFilter(
      display: display,
      content: content,
      excludeDesktopIcons: excludeDesktopIcons,
      excludeDesktopWidgets: excludeDesktopWidgets,
      excludeOwnApplication: excludeOwnApplication,
      ownApplications: try await ownApplicationsForFilter(
        content: content,
        excludeOwnApplication: excludeOwnApplication
      )
    )
    guard let matchingScreen = targetScreen ?? NSScreen.screens.first(where: {
      Int($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID ?? 0)
        == display.displayID
    }) else {
      throw CaptureError.noDisplayFound
    }

    let screenFrame = matchingScreen.frame
    let nativeScaleFactor = displaySnapshotScaleFactor(
      for: matchingScreen,
      display: display,
      contentFilter: contentFilter
    )
    let captureScale = nativeScaleFactor
    let outputScale = max(nativeScaleFactor, minimumOutputScaleFactor)

    let relativeRect = CGRect(
      x: rect.origin.x - screenFrame.origin.x,
      y: rect.origin.y - screenFrame.origin.y,
      width: rect.width,
      height: rect.height
    )

    let screenBounds = CGRect(x: 0, y: 0, width: screenFrame.width, height: screenFrame.height)
    let clampedRect = relativeRect.intersection(screenBounds)

    guard !clampedRect.isEmpty else {
      throw CaptureError.captureFailed(L10n.ScreenCapture.selectionOutsideDisplayBounds)
    }

    let alignedRect = pixelAlignedRect(clampedRect, scaleFactor: captureScale, bounds: screenBounds)
    guard !alignedRect.isEmpty else {
      throw CaptureError.captureFailed(L10n.ScreenCapture.selectionOutsideDisplayBounds)
    }

    let flippedY = screenFrame.height - alignedRect.origin.y - alignedRect.height
    let sourceRect = CGRect(
      x: alignedRect.origin.x,
      y: flippedY,
      width: alignedRect.width,
      height: alignedRect.height
    )
    let outputWidth = max(1, Int((alignedRect.width * captureScale).rounded()))
    let outputHeight = max(1, Int((alignedRect.height * captureScale).rounded()))
    let fullCaptureWidth = max(1, Int((screenFrame.width * captureScale).rounded()))
    let fullCaptureHeight = max(1, Int((screenFrame.height * captureScale).rounded()))

    let config = SCStreamConfiguration()
    let includeWindowShadow = UserDefaults.standard.object(forKey: PreferencesKeys.captureIncludeWindowShadow) as? Bool ?? WindowShadowPreference.defaultIncludeShadow
    if #available(macOS 14.0, *) { config.ignoreShadowsSingleWindow = WindowShadowPreference.ignoreShadowsSingleWindow(includeShadow: includeWindowShadow) }
    if #available(macOS 14.2, *) { config.captureResolution = .best }
    config.width = fullCaptureWidth
    config.height = fullCaptureHeight
    config.pixelFormat = kCVPixelFormatType_32BGRA
    config.showsCursor = showCursor
    config.colorSpaceName = preferredCaptureColorSpaceName(for: matchingScreen)

    let pixelCropRect = CGRect(
      x: (sourceRect.origin.x * captureScale).rounded(),
      y: (sourceRect.origin.y * captureScale).rounded(),
      width: CGFloat(outputWidth),
      height: CGFloat(outputHeight)
    ).intersection(
      CGRect(x: 0, y: 0, width: CGFloat(fullCaptureWidth), height: CGFloat(fullCaptureHeight))
    )

    let context = PreparedAreaCaptureContext(
      contentFilter: contentFilter,
      configuration: config,
      pixelCropRect: pixelCropRect,
      sourceRect: sourceRect,
      outputWidth: outputWidth,
      outputHeight: outputHeight,
      scaleFactor: captureScale,
      screenFrame: screenFrame,
      logicalCropSize: alignedRect.size,
      minimumOutputScaleFactor: outputScale,
      assumedFullPixelSize: CGSize(width: fullCaptureWidth, height: fullCaptureHeight),
      displayID: targetDisplayID,
      quickLookCaptures: quickLookCaptures
    )

    DiagnosticLogger.shared.log(
      .debug,
      .capture,
      "Area prepared context",
      context: [
        "displayID": "\(targetDisplayID)",
        "screenFrame": "\(Int(screenFrame.width))x\(Int(screenFrame.height))",
        "nativeScale": String(format: "%.3f", Double(nativeScaleFactor)),
        "scale": String(format: "%.3f", Double(captureScale)),
        "outputScale": String(format: "%.3f", Double(outputScale)),
        "assumedFull": "\(fullCaptureWidth)x\(fullCaptureHeight)",
        "assumedPixelCrop": "\(Int(pixelCropRect.origin.x))x\(Int(pixelCropRect.origin.y))+\(Int(pixelCropRect.width))x\(Int(pixelCropRect.height))",
      ]
    )

    return context
  }

  private func captureWindowImage(
    _ window: SCWindow,
    fallbackTarget: WindowCaptureTarget,
    showCursor: Bool,
    includeWindowShadowOverride: Bool? = nil
  ) async throws -> (image: CGImage, scaleFactor: CGFloat) {
    let contentFilter = SCContentFilter(desktopIndependentWindow: window)
    let scaleFactor = max(
      resolvedWindowScaleFactor(
        window: window,
        contentFilter: contentFilter,
        fallbackDisplayID: fallbackTarget.displayID
      ),
      Self.minimumScreenshotOutputScaleFactor
    )
    let contentRect: CGRect
    if #available(macOS 14.0, *) {
      contentRect = contentFilter.contentRect.isEmpty ? window.frame : contentFilter.contentRect
    } else {
      contentRect = window.frame
    }

    let configuration = SCStreamConfiguration()
    let includeWindowShadow = includeWindowShadowOverride
      ?? UserDefaults.standard.object(forKey: PreferencesKeys.captureIncludeWindowShadow) as? Bool ?? WindowShadowPreference.defaultIncludeShadow
    // The content rect excludes the shadow, so a shadowed window gets a padded
    // canvas to render 1:1 (issue #569). Only macOS 14+ pads: its screenshot
    // path leaves unused canvas transparent for the fringe trim below.
    let padsCanvasForShadow: Bool
    if #available(macOS 14.0, *) {
      configuration.ignoreShadowsSingleWindow = WindowShadowPreference.ignoreShadowsSingleWindow(includeShadow: includeWindowShadow)
      padsCanvasForShadow = includeWindowShadow
    } else {
      padsCanvasForShadow = false
    }
    if #available(macOS 14.2, *) { configuration.captureResolution = .best }
    let canvasPixelSize = WindowCaptureResolution.canvasPixelSize(
      logicalSize: contentRect.size,
      scaleFactor: scaleFactor,
      includesShadow: padsCanvasForShadow
    )
    configuration.width = Int(canvasPixelSize.width)
    configuration.height = Int(canvasPixelSize.height)
    // Scale down only, never up, so the window stays native inside the canvas.
    configuration.scalesToFit = false
    configuration.pixelFormat = kCVPixelFormatType_32BGRA
    configuration.showsCursor = showCursor

    configuration.colorSpaceName = screenContainingWindow(window, fallbackDisplayID: fallbackTarget.displayID)
      .map(preferredCaptureColorSpaceName(for:)) ?? CGColorSpace.sRGB

    let image = try await Self.captureImageCompat(
      contentFilter: contentFilter,
      configuration: configuration
    )

    // A cursor drawn in the padding would survive the trim and grow the
    // image, so take the trim bounds from a cursor-free pass instead.
    let fringeReference: CGImage?
    if padsCanvasForShadow && showCursor {
      configuration.showsCursor = false
      fringeReference = try await Self.captureImageCompat(
        contentFilter: contentFilter,
        configuration: configuration
      )
    } else {
      fringeReference = nil
    }

    func rejectIfUndersized(_ candidate: CGImage, requiresNativeSize: Bool = false) throws {
      let actualPixelSize = CGSize(width: candidate.width, height: candidate.height)
      let isUndersized = WindowCaptureResolution.isUndersized(
        pixelSize: actualPixelSize,
        logicalSize: contentRect.size,
        expectedScaleFactor: scaleFactor
      )
      let isScaledBelowNative = requiresNativeSize && WindowCaptureResolution.isScaledBelowNative(
        pixelSize: actualPixelSize,
        logicalSize: contentRect.size,
        scaleFactor: scaleFactor
      )
      guard isUndersized || isScaledBelowNative else {
        return
      }

      let expectedPixelSize = WindowCaptureResolution.expectedPixelSize(
        logicalSize: contentRect.size,
        scaleFactor: scaleFactor
      )
      let actualScaleFactor = WindowCaptureResolution.actualScaleFactor(
        pixelSize: actualPixelSize,
        logicalSize: contentRect.size
      )
      DiagnosticLogger.shared.log(
        .warning,
        .capture,
        "Window capture returned an undersized image; falling back to display crop",
        context: [
          "windowID": "\(fallbackTarget.windowID)",
          "expected": "\(Int(expectedPixelSize.width))x\(Int(expectedPixelSize.height))",
          "actual": "\(candidate.width)x\(candidate.height)",
          "requestedScale": String(format: "%.3f", Double(scaleFactor)),
          "actualScale": actualScaleFactor.map { String(format: "%.3f", Double($0)) } ?? "unknown",
        ]
      )
      throw CaptureError.captureFailed("ScreenCaptureKit returned an undersized window image")
    }

    // A padded canvas is always large, so only the trimmed window shows
    // whether ScreenCaptureKit rendered it at the requested scale.
    if !padsCanvasForShadow {
      try rejectIfUndersized(image)
    }

    let normalizedImage = await Task.detached(priority: .userInitiated) {
      Self.trimTransparentWindowFringe(from: image, boundsFrom: fringeReference)
    }.value

    if padsCanvasForShadow {
      // The trimmed window still carries its shadow, so anything smaller than
      // the native window was scaled down and would come out soft.
      try rejectIfUndersized(normalizedImage.image, requiresNativeSize: true)
      if normalizedImage.image.width >= image.width || normalizedImage.image.height >= image.height {
        DiagnosticLogger.shared.log(
          .warning,
          .capture,
          "Shadowed window filled its padded canvas; it may have been scaled down",
          context: [
            "windowID": "\(fallbackTarget.windowID)",
            "canvas": "\(image.width)x\(image.height)",
            "output": "\(normalizedImage.image.width)x\(normalizedImage.image.height)",
          ]
        )
      }
    }

    if normalizedImage.didTrim {
      DiagnosticLogger.shared.log(
        .debug,
        .capture,
        "Trimmed transparent window capture fringe",
        context: [
          "input": "\(image.width)x\(image.height)",
          "output": "\(normalizedImage.image.width)x\(normalizedImage.image.height)"
        ]
      )
    }
    return (normalizedImage.image, scaleFactor)
  }

  private func resolvedWindowScaleFactor(
    window: SCWindow,
    contentFilter: SCContentFilter,
    fallbackDisplayID: CGDirectDisplayID
  ) -> CGFloat {
    // Prefer the display's backing scale. On some macOS releases,
    // independent-window filters can transiently report a nominal 1x
    // pointPixelScale for a Retina window; the display scale remains stable.
    // A real 1x display still stays native because its backing scale is 1.
    let screenScaleFactor = screenContainingWindow(
      window,
      fallbackDisplayID: fallbackDisplayID
    )?.backingScaleFactor
    let filterPointPixelScale: CGFloat?
    if #available(macOS 14.0, *) {
      filterPointPixelScale = CGFloat(contentFilter.pointPixelScale)
    } else {
      filterPointPixelScale = nil
    }

    return WindowCaptureResolution.scaleFactor(
      displayBackingScaleFactor: screenScaleFactor,
      filterPointPixelScale: filterPointPixelScale,
      fallback: NSScreen.main?.backingScaleFactor ?? 2.0
    )
  }

  private func screenContainingWindow(
    _ window: SCWindow,
    fallbackDisplayID: CGDirectDisplayID
  ) -> NSScreen? {
    let midpoint = CGPoint(x: window.frame.midX, y: window.frame.midY)
    if let screen = NSScreen.screens.first(where: { $0.frame.contains(midpoint) }) {
      return screen
    }
    if let screen = NSScreen.screens.first(where: { $0.displayID == fallbackDisplayID }) {
      return screen
    }
    return NSScreen.screens.max {
      $0.frame.intersection(window.frame).width * $0.frame.intersection(window.frame).height
        < $1.frame.intersection(window.frame).width * $1.frame.intersection(window.frame).height
    }
  }

  /// Crops `image` to its non-transparent bounds, measured on `reference`
  /// when given (a same-size capture, e.g. one without the cursor).
  private nonisolated static func trimTransparentWindowFringe(
    from image: CGImage,
    boundsFrom reference: CGImage? = nil,
    alphaThreshold: UInt8 = 1
  ) -> (image: CGImage, didTrim: Bool) {
    let boundsSource: CGImage
    if let reference, reference.width == image.width, reference.height == image.height {
      boundsSource = reference
    } else {
      boundsSource = image
    }
    guard let alphaBounds = transparentFringeBounds(in: boundsSource, alphaThreshold: alphaThreshold) else {
      return (image, false)
    }

    let imageBounds = CGRect(x: 0, y: 0, width: image.width, height: image.height)
    let cropRect = alphaBounds.integral.intersection(imageBounds)
    guard
      !cropRect.isEmpty,
      cropRect.integral != imageBounds.integral,
      let croppedImage = image.cropping(to: cropRect)
    else {
      return (image, false)
    }

    return (croppedImage, true)
  }

  private nonisolated static func transparentFringeBounds(
    in image: CGImage,
    alphaThreshold: UInt8
  ) -> CGRect? {
    let width = image.width
    let height = image.height
    guard width > 0, height > 0 else { return nil }

    if let directBounds = directTransparentFringeBounds(in: image, alphaThreshold: alphaThreshold) {
      return directBounds
    }

    return redrawTransparentFringeBounds(in: image, alphaThreshold: alphaThreshold)
  }

  private nonisolated static func directTransparentFringeBounds(
    in image: CGImage,
    alphaThreshold: UInt8
  ) -> CGRect? {
    guard
      image.bitsPerComponent == 8,
      image.bitsPerPixel == 32,
      let providerData = image.dataProvider?.data,
      let baseAddress = CFDataGetBytePtr(providerData),
      let alphaOffset = alphaByteOffset(for: image)
    else {
      return nil
    }

    let width = image.width
    let height = image.height
    let bytesPerPixel = 4
    let bytesPerRow = image.bytesPerRow
    let dataLength = CFDataGetLength(providerData)
    guard bytesPerRow >= width * bytesPerPixel, dataLength >= height * bytesPerRow else {
      return nil
    }

    let pixels = UnsafeRawBufferPointer(start: baseAddress, count: dataLength)
    return scanTransparentFringeBounds(
      pixels: pixels,
      width: width,
      height: height,
      bytesPerRow: bytesPerRow,
      bytesPerPixel: bytesPerPixel,
      alphaOffset: alphaOffset,
      alphaThreshold: alphaThreshold
    )
  }

  private nonisolated static func redrawTransparentFringeBounds(
    in image: CGImage,
    alphaThreshold: UInt8
  ) -> CGRect? {
    let width = image.width
    let height = image.height
    let bytesPerPixel = 4
    let bytesPerRow = width * bytesPerPixel
    var pixels = [UInt8](repeating: 0, count: height * bytesPerRow)
    let colorSpace = CGColorSpaceCreateDeviceRGB()
    let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue

    let didDraw = pixels.withUnsafeMutableBytes { rawBuffer -> Bool in
      guard let baseAddress = rawBuffer.baseAddress else { return false }
      guard let context = CGContext(
        data: baseAddress,
        width: width,
        height: height,
        bitsPerComponent: 8,
        bytesPerRow: bytesPerRow,
        space: colorSpace,
        bitmapInfo: bitmapInfo
      ) else {
        return false
      }

      context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
      return true
    }
    guard didDraw else { return nil }

    return pixels.withUnsafeBytes { rawBuffer in
      scanTransparentFringeBounds(
        pixels: rawBuffer,
        width: width,
        height: height,
        bytesPerRow: bytesPerRow,
        bytesPerPixel: bytesPerPixel,
        alphaOffset: 3,
        alphaThreshold: alphaThreshold
      )
    }
  }

  private nonisolated static func scanTransparentFringeBounds(
    pixels: UnsafeRawBufferPointer,
    width: Int,
    height: Int,
    bytesPerRow: Int,
    bytesPerPixel: Int,
    alphaOffset: Int,
    alphaThreshold: UInt8
  ) -> CGRect? {
    guard width > 0, height > 0, bytesPerPixel > alphaOffset else { return nil }

    func rowHasContent(_ y: Int) -> Bool {
      let rowStart = y * bytesPerRow
      var offset = rowStart + alphaOffset
      let rowEnd = rowStart + (width * bytesPerPixel)
      while offset < rowEnd {
        if pixels[offset] > alphaThreshold {
          return true
        }
        offset += bytesPerPixel
      }
      return false
    }

    func columnHasContent(_ x: Int, minY: Int, maxY: Int) -> Bool {
      var offset = minY * bytesPerRow + x * bytesPerPixel + alphaOffset
      for _ in minY...maxY {
        if pixels[offset] > alphaThreshold {
          return true
        }
        offset += bytesPerRow
      }
      return false
    }

    var minY = 0
    while minY < height && !rowHasContent(minY) {
      minY += 1
    }
    guard minY < height else { return nil }

    var maxY = height - 1
    while maxY > minY && !rowHasContent(maxY) {
      maxY -= 1
    }

    var minX = 0
    while minX < width && !columnHasContent(minX, minY: minY, maxY: maxY) {
      minX += 1
    }

    var maxX = width - 1
    while maxX > minX && !columnHasContent(maxX, minY: minY, maxY: maxY) {
      maxX -= 1
    }

    return CGRect(
      x: minX,
      y: minY,
      width: maxX - minX + 1,
      height: maxY - minY + 1
    )
  }

  private nonisolated static func alphaByteOffset(for image: CGImage) -> Int? {
    guard image.bitsPerComponent == 8, image.bitsPerPixel == 32 else {
      return nil
    }

    guard let alphaInfo = CGImageAlphaInfo(rawValue: image.bitmapInfo.rawValue & CGBitmapInfo.alphaInfoMask.rawValue) else {
      return nil
    }
    let byteOrder = CGBitmapInfo(rawValue: image.bitmapInfo.rawValue & CGBitmapInfo.byteOrderMask.rawValue)

    switch alphaInfo {
    case .first, .premultipliedFirst:
      return byteOrder == .byteOrder32Little ? 3 : 0
    case .last, .premultipliedLast:
      return byteOrder == .byteOrder32Little ? 0 : 3
    default:
      return nil
    }
  }

  private func displaySnapshotScaleFactor(
    for screen: NSScreen?,
    display: SCDisplay,
    contentFilter: SCContentFilter? = nil
  ) -> CGFloat {
    if #available(macOS 14.0, *), let contentFilter {
      let pointPixelScale = CGFloat(contentFilter.pointPixelScale)
      if pointPixelScale.isFinite, pointPixelScale > 0 {
        return pointPixelScale
      }
    }

    if let screen,
       let displayScale = Self.dimensionScale(
        pixelWidth: display.width,
        pixelHeight: display.height,
        frame: screen.frame
       ) {
      return displayScale
    }

    if let displayScale = Self.dimensionScale(
      pixelWidth: display.width,
      pixelHeight: display.height,
      frame: display.frame
    ) {
      return displayScale
    }

    if let screen {
      return max(screen.backingScaleFactor, 1)
    }

    return 2
  }

  private nonisolated static func imageScaleFactor(
    for image: CGImage,
    screenFrame: CGRect,
    fallback: CGFloat
  ) -> CGFloat {
    dimensionScale(
      pixelWidth: image.width,
      pixelHeight: image.height,
      frame: screenFrame
    ) ?? max(fallback, 1)
  }

  private nonisolated static func promoteScreenshotImageIfNeeded(
    _ image: CGImage,
    logicalSize: CGSize,
    sourceScaleFactor: CGFloat,
    minimumOutputScaleFactor: CGFloat,
    colorSpaceName: CFString?
  ) -> (image: CGImage, scaleFactor: CGFloat) {
    FrozenAreaCaptureSession.imageByPromotingScaleIfNeeded(
      image,
      logicalSize: logicalSize,
      sourceScaleFactor: sourceScaleFactor,
      minimumOutputScaleFactor: max(minimumOutputScaleFactor, Self.minimumScreenshotOutputScaleFactor),
      colorSpaceName: colorSpaceName
    )
  }

  private nonisolated static func dimensionScale(
    pixelWidth: Int,
    pixelHeight: Int,
    frame: CGRect
  ) -> CGFloat? {
    let widthScale = frame.width > 0 ? CGFloat(pixelWidth) / frame.width : 0
    let heightScale = frame.height > 0 ? CGFloat(pixelHeight) / frame.height : 0
    let candidates = [widthScale, heightScale].filter { $0.isFinite && $0 > 0 }
    return candidates.max()
  }

  private func pixelAlignedRect(_ rect: CGRect, scaleFactor: CGFloat, bounds: CGRect) -> CGRect {
    guard scaleFactor > 0 else { return rect.intersection(bounds) }

    let minX = floor(rect.minX * scaleFactor) / scaleFactor
    let minY = floor(rect.minY * scaleFactor) / scaleFactor
    let maxX = ceil(rect.maxX * scaleFactor) / scaleFactor
    let maxY = ceil(rect.maxY * scaleFactor) / scaleFactor

    let alignedRect = CGRect(
      x: minX,
      y: minY,
      width: max(0, maxX - minX),
      height: max(0, maxY - minY)
    )

    return alignedRect.intersection(bounds)
  }

  private func makeDisplaySnapshotConfiguration(
    for screen: NSScreen,
    scaleFactor: CGFloat,
    showsCursor: Bool
  ) -> SCStreamConfiguration {
    let configuration = SCStreamConfiguration()
    let includeWindowShadow = UserDefaults.standard.object(forKey: PreferencesKeys.captureIncludeWindowShadow) as? Bool ?? WindowShadowPreference.defaultIncludeShadow
    if #available(macOS 14.0, *) { configuration.ignoreShadowsSingleWindow = WindowShadowPreference.ignoreShadowsSingleWindow(includeShadow: includeWindowShadow) }
    if #available(macOS 14.2, *) { configuration.captureResolution = .best }
    configuration.width = max(1, Int((screen.frame.width * scaleFactor).rounded()))
    configuration.height = max(1, Int((screen.frame.height * scaleFactor).rounded()))
    configuration.pixelFormat = kCVPixelFormatType_32BGRA
    configuration.showsCursor = showsCursor
    configuration.colorSpaceName = preferredCaptureColorSpaceName(for: screen)
    return configuration
  }

  func preferredCaptureColorSpaceName(for screen: NSScreen) -> CFString {
    ScreenshotColorSpace.captureColorSpaceName(for: screen.colorSpace?.cgColorSpace)
  }

  // MARK: - Filter Builder

  private func loadShareableContent(
    prefetchedContentTask: ShareableContentPrefetchTask?,
    includeDesktopWindows: Bool = false
  ) async throws -> SCShareableContent {
    let cacheMode = shareableContentCacheMode(includeDesktopWindows: includeDesktopWindows)
    let loadStartedAt = Date()

    if let prefetchedContentTask {
      do {
        let content = try await prefetchedContentTask.value
        logShareableContentLoad(mode: cacheMode, source: "prefetched", startedAt: loadStartedAt)
        return content
      } catch {
        invalidateShareableContentCache(mode: cacheMode)
        logger.debug("Prefetched shareable content failed; refetching current content")
      }
    }

    if let cachedTask = prefetchShareableContent(includeDesktopWindows: includeDesktopWindows) {
      do {
        let content = try await cachedTask.value
        logShareableContentLoad(mode: cacheMode, source: "cached", startedAt: loadStartedAt)
        return content
      } catch {
        invalidateShareableContentCache(mode: cacheMode)
        logger.debug("Cached shareable content failed; forcing refresh")
      }
    }

    guard let refreshedTask = prefetchShareableContent(
      includeDesktopWindows: includeDesktopWindows,
      forceRefresh: true
    ) else {
      let content = try await fetchShareableContent(includeDesktopWindows: includeDesktopWindows)
      logShareableContentLoad(mode: cacheMode, source: "direct", startedAt: loadStartedAt)
      return content
    }

    do {
      let content = try await refreshedTask.value
      logShareableContentLoad(mode: cacheMode, source: "refreshed", startedAt: loadStartedAt)
      return content
    } catch {
      invalidateShareableContentCache(mode: cacheMode)
      throw error
    }
  }

  func ensureCaptureAvailability(promptsForPermission: Bool = true) async -> CaptureError? {
    // The full permission check re-reads app identity — strict bundle signature
    // validation, hundreds of milliseconds on the main actor whenever the bundle
    // changed — and churns published state, so it used to freeze the UI in front
    // of every capture (issue #509). A cached grant the system still confirms is
    // enough to keep going; anything else takes the full path, so revoked access
    // and identity changes are still detected and surfaced.
    if Self.canTrustGrantedStatus(permissionStatus, systemGranted: CGPreflightScreenCaptureAccess()) {
      return nil
    }

    // A capture blocked by app identity may follow the user fixing the cause
    // (clearing quarantine, moving the app), so re-evaluate instead of serving
    // the cached result. Only blocked users pay for this; they cannot capture
    // until it passes anyway.
    if Self.needsFreshIdentityCheck(permissionStatus) {
      AppIdentityManager.shared.refresh(force: true)
    }

    await checkPermission()

    switch permissionStatus {
    case .granted:
      return nil
    case .notGranted:
      guard promptsForPermission else { return .permissionDenied }
      let granted = await requestPermission()
      if granted {
        return nil
      }
      return .permissionDenied
    case .grantedButUnavailableDueToAppIdentity(let reason):
      return .unavailable(reason)
    }
  }

  /// Only a cached grant that the system still confirms is worth skipping a full
  /// check for; the other statuses need the real permission flow.
  nonisolated static func canTrustGrantedStatus(
    _ status: ScreenRecordingPermissionStatus,
    systemGranted: Bool
  ) -> Bool {
    status == .granted && systemGranted
  }

  /// A capture blocked by app identity must not be answered from the cached
  /// identity evaluation, or a fix the user just made would go unnoticed until
  /// relaunch or a visit to Preferences.
  nonisolated static func needsFreshIdentityCheck(_ status: ScreenRecordingPermissionStatus) -> Bool {
    if case .grantedButUnavailableDueToAppIdentity = status {
      return true
    }
    return false
  }

  private func updatePermissionStatus(systemGranted: Bool) {
    if !systemGranted {
      permissionStatus = .notGranted
      hasPermission = false
      invalidateShareableContentCache()
      return
    }

    let identityHealth = AppIdentityManager.shared.health
    if !identityHealth.isHealthy {
      permissionStatus = .grantedButUnavailableDueToAppIdentity(identityHealth.summary)
      hasPermission = false
      invalidateShareableContentCache()
      return
    }

    permissionStatus = .granted
    hasPermission = true
    if !requiresRelaunchToActivate {
      _ = prefetchShareableContent()
      if DesktopIconManager.shared.isIconHidingEnabled || DesktopIconManager.shared.isWidgetHidingEnabled {
        _ = prefetchShareableContent(includeDesktopWindows: true)
      }
    }
  }

  private func shareableContentCacheMode(includeDesktopWindows: Bool) -> ShareableContentCacheMode {
    includeDesktopWindows ? .desktopInclusive : .standard
  }

  private func shareableContentCacheEntry(for mode: ShareableContentCacheMode) -> ShareableContentCacheEntry? {
    switch mode {
    case .standard:
      standardShareableContentCache
    case .desktopInclusive:
      desktopInclusiveShareableContentCache
    }
  }

  private func setShareableContentCacheEntry(
    _ entry: ShareableContentCacheEntry?,
    for mode: ShareableContentCacheMode
  ) {
    switch mode {
    case .standard:
      standardShareableContentCache = entry
    case .desktopInclusive:
      desktopInclusiveShareableContentCache = entry
    }
  }

  private func fetchShareableContent(includeDesktopWindows: Bool) async throws -> SCShareableContent {
    let startedAt = Date()
    let content = try await ShareableContentQuery.forCapturePrefetch(
      includeDesktopWindows: includeDesktopWindows
    )
    DiagnosticLogger.shared.log(
      .debug,
      .capture,
      "Shareable content fetched",
      context: [
        "mode": shareableContentCacheMode(includeDesktopWindows: includeDesktopWindows).rawValue,
        "duration_ms": "\(Int(Date().timeIntervalSince(startedAt) * 1000))",
        "windows": "\(content.windows.count)",
      ]
    )
    return content
  }

  private func makeShareableContentPrefetchTask(includeDesktopWindows: Bool) -> ShareableContentPrefetchTask {
    Task(priority: .userInitiated) {
      try await self.fetchShareableContent(includeDesktopWindows: includeDesktopWindows)
    }
  }

  private func logShareableContentLoad(
    mode: ShareableContentCacheMode,
    source: String,
    startedAt: Date
  ) {
    let durationMs = Int(Date().timeIntervalSince(startedAt) * 1000)
    DiagnosticLogger.shared.log(
      .debug,
      .capture,
      "Shareable content loaded",
      context: [
        "mode": mode.rawValue,
        "source": source,
        "duration_ms": "\(durationMs)",
      ]
    )
  }

  private func invalidateShareableContentCache(mode: ShareableContentCacheMode? = nil) {
    switch mode {
    case .standard:
      standardShareableContentCache = nil
    case .desktopInclusive:
      desktopInclusiveShareableContentCache = nil
    case nil:
      standardShareableContentCache = nil
      desktopInclusiveShareableContentCache = nil
    }
  }

  /// Compatibility wrapper: uses SCScreenshotManager on macOS 14+, falls back to SCStream single-frame capture on macOS 13.
  private static func captureImageCompat(
    contentFilter: SCContentFilter,
    configuration: SCStreamConfiguration
  ) async throws -> CGImage {
    if #available(macOS 14.0, *) {
      return try await SCScreenshotManager.captureImage(
        contentFilter: contentFilter,
        configuration: configuration
      )
    } else {
      // Fallback: use SCStream to capture a single frame. The session keeps the
      // stream/output/delegate alive, surfaces stream errors, and bounds the wait
      // with a timeout so the capture can never hang forever (issue #286).
      return try await SingleFrameStreamCaptureSession.capture(
        contentFilter: contentFilter,
        configuration: configuration
      )
    }
  }

  /// Snapzy's entry for `buildFilter`, or empty when the filter has no use for it: own app
  /// included and no visible capture chrome to leave out. Resolved apart from `buildFilter`
  /// because `content` usually doesn't list a menu-bar-only Snapzy.
  private func ownApplicationsForFilter(
    content: SCShareableContent,
    excludeOwnApplication: Bool
  ) async throws -> [SCRunningApplication] {
    let hasVisibleChrome = !CaptureChromeWindowRegistry.shared
      .screenshotExcludedWindowIDs(visibleOnly: true)
      .isEmpty
    guard excludeOwnApplication || hasVisibleChrome else { return [] }
    return try await ShareableContentQuery.ownApplications(in: content)
  }

  /// Build SCContentFilter, optionally excluding Finder (desktop icons) and/or widgets.
  /// Open Finder windows are preserved via exceptingWindows.
  /// Wallpaper is preserved because it's rendered by Dock/WallpaperAgent, not Finder.
  private func buildFilter(
    display: SCDisplay,
    content: SCShareableContent,
    excludeDesktopIcons: Bool,
    excludeDesktopWidgets: Bool,
    excludeOwnApplication: Bool,
    ownApplications: [SCRunningApplication]
  ) -> SCContentFilter {
    let iconManager = DesktopIconManager.shared
    var excludedApps: [SCRunningApplication] = []
    var exceptedWindows: [SCWindow] = []

    if let bundleID = Bundle.main.bundleIdentifier {
      if excludeOwnApplication {
        excludedApps += ownApplications
      } else {
        // Snapzy is included but its visible capture chrome is not. SCK cannot exclude an
        // app and individual windows at once, so exclude Snapzy and except its other windows.
        let chromeWindowIDs = CaptureChromeWindowRegistry.shared.screenshotExcludedWindowIDs(visibleOnly: true)
        if !chromeWindowIDs.isEmpty {
          excludedApps += ownApplications
          exceptedWindows += content.windows.filter {
            $0.owningApplication?.bundleIdentifier == bundleID && !chromeWindowIDs.contains($0.windowID)
          }
        }
      }
    }

    if excludeDesktopIcons {
      excludedApps += iconManager.getFinderApps(from: content)
      exceptedWindows += iconManager.getVisibleFinderWindows(from: content)
    }

    if excludeDesktopWidgets {
      excludedApps += iconManager.getWidgetApps(from: content)
    }

    if !excludedApps.isEmpty {
      return SCContentFilter(display: display, excludingApplications: excludedApps, exceptingWindows: exceptedWindows)
    }
    return SCContentFilter(display: display, excludingWindows: [])
  }
}

// MARK: - Image Format

enum ImageFormat {
  case png
  case jpeg(quality: CGFloat)
  case webp
  case heic(quality: CGFloat)
  case avif(quality: CGFloat)

  var fileExtension: String {
    switch self {
    case .png: return "png"
    case .jpeg: return "jpg"
    case .webp: return "webp"
    case .heic: return "heic"
    case .avif: return "avif"
    }
  }

  var utType: CFString {
    switch self {
    case .png: return ImageEncoderSupport.pngType as CFString
    case .jpeg: return ImageEncoderSupport.jpegType as CFString
    case .webp: return "org.webmproject.webp" as CFString
    case .heic: return ImageEncoderSupport.heicType as CFString
    case .avif: return ImageEncoderSupport.avifType as CFString
    }
  }

  /// Encoder quality for lossy ImageIO formats; `nil` for PNG and WebP.
  var lossyQuality: CGFloat? {
    switch self {
    case .jpeg(let quality), .heic(let quality), .avif(let quality): return quality
    case .png, .webp: return nil
    }
  }

  /// Whether this Mac has an encoder for the format (AVIF depends on the macOS release).
  var isEncoderAvailable: Bool {
    switch self {
    case .png, .jpeg, .webp: return true
    case .heic: return ImageEncoderSupport.canEncodeHEIC
    case .avif: return ImageEncoderSupport.canEncodeAVIF
    }
  }
}
