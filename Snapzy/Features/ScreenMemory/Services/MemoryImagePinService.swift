import AppKit

/// Saves a Memory image through the normal background writer, then hands ownership
/// to a Quick Access pin and (when enabled) History. No default automation is run.
@MainActor
final class MemoryImagePinService {
  // Explicit actor isolation avoids macOS 15-only metadata for optional
  // nonsending async callbacks in optimized builds (see #725).
  typealias Save = @MainActor (CGImage, URL, CGFloat) async -> CaptureResult
  typealias Pin = @MainActor (URL, @escaping () -> Void) async -> Bool

  private let lifetime: CaptureFileLifetime
  private let directory: () -> URL
  private let save: Save
  private let addHistory: @MainActor (URL) async -> Void
  private let pin: Pin
  private let reclaim: (URL) -> Void
  private let recordOrigin: (URL, CGRect) -> Void
  private let showError: (String) -> Void

  init(
    lifetime: CaptureFileLifetime? = nil,
    directory: (() -> URL)? = nil,
    save: Save? = nil,
    addHistory: (@MainActor (URL) async -> Void)? = nil,
    pin: Pin? = nil,
    reclaim: ((URL) -> Void)? = nil,
    recordOrigin: ((URL, CGRect) -> Void)? = nil,
    showError: ((String) -> Void)? = nil
  ) {
    // Default arguments are checked outside the initializer's actor context.
    // Resolve live dependencies here, on main, while retaining injectable hooks.
    self.lifetime = lifetime ?? .shared
    self.directory = directory ?? { TempCaptureManager.shared.tempCaptureDirectory }
    self.save = save ?? { image, directory, scale in
      await ScreenCaptureManager.shared.saveProcessedImage(
        image, to: directory, format: .png, scaleFactor: scale, emitCompletion: false
      )
    }
    self.addHistory = addHistory ?? { url in
      await PostCaptureActionHandler.shared.addScreenshotToHistory(url: url)
    }
    self.pin = pin ?? { url, onClose in
      await QuickAccessManager.shared.pinManagedScreenshot(url: url, onClose: onClose)
    }
    self.reclaim = reclaim ?? { url in TempCaptureManager.shared.deleteIfUnreferenced(url) }
    self.recordOrigin = recordOrigin ?? { url, rect in
      CaptureOriginStore.shared.record(url: url, screenRect: rect)
    }
    self.showError = showError ?? { message in
      AppToastManager.shared.show(message: message, style: .warning)
    }
  }

  nonisolated deinit {}

  func saveAndPin(_ image: CGImage, scale: CGFloat, origin: CGRect) async {
    guard !Task.isCancelled else { return }
    guard lifetime.beginWrite() else {
      showError(CacheCleanupError.operationInProgress.localizedDescription)
      return
    }
    defer { lifetime.endWrite() }

    let result = await save(image, directory(), scale)
    switch result {
    case .failure(let error):
      if !Task.isCancelled { showError(error.localizedDescription) }
    case .success(let url):
      // The write admission excludes cache cleanup until both this reference and
      // the pin's reference are installed. Cancellation still reclaims a late write.
      guard lifetime.retain(url) else {
        reclaim(url)
        return
      }
      defer {
        lifetime.release(url)
        reclaim(url)
      }
      guard !Task.isCancelled else { return }
      recordOrigin(url, origin)
      await addHistory(url)
      guard !Task.isCancelled else { return }
      let reclaim = reclaim
      let didPin = await pin(url) { reclaim(url) }
      if !didPin, !Task.isCancelled {
        showError(L10n.ScreenCapture.failedToWriteImageToDisk)
      }
    }
  }
}
