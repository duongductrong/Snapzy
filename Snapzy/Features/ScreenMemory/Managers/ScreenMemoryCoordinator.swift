//
//  ScreenMemoryCoordinator.swift
//  Snapzy
//
//  In-memory coordinator for floating OCR text cards. Image captures reuse
//  Snapzy's existing Quick Access pin window instead of a second image library.
//

import AppKit
import CoreGraphics
import Foundation

@MainActor
final class ScreenMemoryCoordinator {
  static let shared = ScreenMemoryCoordinator()

  private let overlayController = MemoryCaptureOverlayController()
  private var floatingControllers: [UUID: MemoryCardWindowController] = [:]
  private var ocrTasks: [UUID: Task<Void, Never>] = [:]
  private var imageTasks: [UUID: Task<Void, Never>] = [:]
  private let imagePinService = MemoryImagePinService()
  private var screenChangeObserver: NSObjectProtocol?
  private var isStarted = false
  private var isStopping = false
  private var lastCaptureMode: MemoryCaptureMode = .text
  private let sessionGate = ScreenMemorySessionGate()
  private var isOtherCaptureBusy: () -> Bool = { false }
  private(set) var areCardsHidden = false

  /// Explicit and nonisolated: see #668.
  nonisolated deinit {}

  var hasActiveCards: Bool {
    !floatingControllers.isEmpty
  }

  var isCaptureOverlayActive: Bool {
    overlayController.isOverlayActive
  }

  func cancelActiveCapture() {
    overlayController.cancel()
  }

  // MARK: - Lifecycle

  func start() {
    guard !isStarted else { return }
    isStarted = true
    isStopping = false

    screenChangeObserver = NotificationCenter.default.addObserver(
      forName: NSApplication.didChangeScreenParametersNotification,
      object: nil,
      queue: .main
    ) { [weak self] _ in
      MainActor.assumeIsolated {
        guard let self else { return }
        let displays = MemoryCaptureOverlayController.currentDisplayGeometries()
        for controller in self.floatingControllers.values {
          controller.clampToDisplays(displays)
        }
      }
    }
  }

  func flush() {
    isStopping = true
    isStarted = false
    overlayController.cancel()
    for task in imageTasks.values {
      task.cancel()
    }
    imageTasks.removeAll()
    if let screenChangeObserver {
      NotificationCenter.default.removeObserver(screenChangeObserver)
      self.screenChangeObserver = nil
    }
    for task in ocrTasks.values {
      task.cancel()
    }
    ocrTasks.removeAll()
    for controller in floatingControllers.values {
      controller.close()
    }
    floatingControllers.removeAll()
  }

  // MARK: - Entry Points

  func startCapture(
    initialMode: MemoryCaptureMode? = nil,
    isOtherCaptureBusy: @escaping () -> Bool = { false }
  ) {
    guard ensureScreenRecordingPermission() else { return }
    if overlayController.isOverlayActive {
      overlayController.cancel()
      return
    }
    sessionGate.performIfAvailable(isOtherCaptureBusy: isOtherCaptureBusy) {
      self.isOtherCaptureBusy = isOtherCaptureBusy
      OCRWarmUpService.shared.prime()
      let mode = initialMode ?? ScreenMemoryPreferences.resolveInitialCaptureMode(lastUsed: lastCaptureMode)
      overlayController.start(initialMode: mode, armScrolling: false) { [weak self] outcome in
        self?.handleCaptureOutcome(outcome)
      }
    }
  }

  func startScrollingCapture(
    initialMode: MemoryCaptureMode? = nil,
    isOtherCaptureBusy: @escaping () -> Bool = { false }
  ) {
    guard ensureScreenRecordingPermission() else { return }
    if overlayController.isOverlayActive {
      overlayController.cancel()
    }
    sessionGate.performIfAvailable(isOtherCaptureBusy: isOtherCaptureBusy) {
      self.isOtherCaptureBusy = isOtherCaptureBusy
      OCRWarmUpService.shared.prime()
      let mode = initialMode ?? ScreenMemoryPreferences.resolveInitialCaptureMode(lastUsed: lastCaptureMode)
      overlayController.start(initialMode: mode, armScrolling: true) { [weak self] outcome in
        self?.handleCaptureOutcome(outcome)
      }
    }
  }

  func toggleCardsVisibility() {
    areCardsHidden.toggle()
    for controller in floatingControllers.values {
      controller.setHidden(areCardsHidden)
    }
  }

  // MARK: - Capture Handling

  private func handleCaptureOutcome(_ outcome: MemoryCaptureOverlayController.CaptureOutcome) {
    guard !isStopping else { return }
    switch outcome {
    case .cancelled:
      return

    case .captured(let mode, let rect, let displayID, let image, let scale):
      lastCaptureMode = mode
      areCardsHidden = false
      handleCapturedImage(mode: mode, selectionRect: rect, displayID: displayID, image: image, scale: scale)

    case .scrollingRequested(let mode, let rect, let displayID):
      // beginSession resets the current session. Never hand off over a session
      // that started after Screen Memory's initial admission check.
      sessionGate.performIfAvailable(isOtherCaptureBusy: isOtherCaptureBusy) {
        lastCaptureMode = mode
        areCardsHidden = false
        let tempDir = FileManager.default.temporaryDirectory
        ScrollingCaptureCoordinator.shared.beginSession(
          rect: rect,
          saveDirectory: tempDir,
          format: .png,
          prefetchedContentTask: nil,
          onImageReady: { [weak self] stitchedImage, scale in
            self?.handleCapturedImage(
              mode: mode, selectionRect: rect, displayID: displayID, image: stitchedImage, scale: scale
            )
          }
        )
      }
    }
  }

  private func handleCapturedImage(
    mode: MemoryCaptureMode,
    selectionRect: CGRect,
    displayID: CGDirectDisplayID,
    image: CGImage,
    scale: CGFloat
  ) {
    guard !isStopping else { return }
    switch mode {
    case .image:
      let id = UUID()
      imageTasks[id] = Task { @MainActor [weak self] in
        guard let self else { return }
        defer { imageTasks[id] = nil }
        await imagePinService.saveAndPin(image, scale: scale, origin: selectionRect)
      }

    case .text:
      spawnTextCard(selectionRect: selectionRect, displayID: displayID, image: image)
    }
  }

  private func spawnTextCard(selectionRect: CGRect, displayID: CGDirectDisplayID, image: CGImage) {
    let displays = MemoryCaptureOverlayController.currentDisplayGeometries()
    let targetDisplay = displays.first(where: { $0.displayID == displayID }) ?? displayUnderMouse(from: displays)

    let targetWidth = min(max(selectionRect.width, 280), 420)
    let targetHeight = min(max(selectionRect.height, 170), 340)
    let candidate = CGRect(
      x: round(selectionRect.midX - targetWidth * 0.5),
      y: round(selectionRect.midY - targetHeight * 0.5),
      width: round(targetWidth),
      height: round(targetHeight)
    )
    let clamped = MemoryDisplayGeometry.clampFrame(candidate, inside: targetDisplay.visibleFrame)

    let card = MemoryCard(
      displayID: targetDisplay.displayID,
      frame: clamped,
      document: MemoryTextDocument(text: "", isOCRLoading: true),
      palette: ScreenMemoryPreferences.defaultPalette(),
      opacity: ScreenMemoryPreferences.defaultOpacity()
    )
    let controller = MemoryCardWindowController(card: card) { [weak self] closedID in
      self?.closeCard(closedID)
    }
    floatingControllers[card.id] = controller
    controller.show()
    runOCR(for: card.id, image: image)
  }

  private func closeCard(_ cardID: UUID) {
    ocrTasks[cardID]?.cancel()
    ocrTasks[cardID] = nil
    floatingControllers.removeValue(forKey: cardID)?.close()
  }

  // MARK: - OCR

  private func runOCR(for cardID: UUID, image: CGImage) {
    ocrTasks[cardID]?.cancel()
    let preferredLanguage = MemoryOCRPreprocessor.resolvePreferredLanguage(
      appLanguage: AppLanguageManager.shared.activeOCRLanguageIdentifier,
      systemLanguages: Locale.preferredLanguages,
      inputSourceLanguages: MemoryOCRPreprocessor.currentKeyboardInputSourceLanguages()
    )
    ocrTasks[cardID] = Task { @MainActor [weak self] in
      guard let self else { return }
      defer { self.ocrTasks[cardID] = nil }

      let prepared = await OCRWorkQueue.run {
        MemoryOCRPreprocessor.prepareForOCR(image)
      }
      guard !Task.isCancelled else { return }

      do {
        let request = OCRRequest(
          image: prepared,
          preferredLanguageIdentifier: preferredLanguage,
          contentType: .interfaceText
        )
        let result = try await OCRService.shared.recognize(request)
        guard !Task.isCancelled else { return }
        floatingControllers[cardID]?.applyOCRResult(text: result.text, isLoading: false)
      } catch is CancellationError {
        return
      } catch OCRError.noTextFound {
        finishEmptyOCRCard(cardID, toastMessage: L10n.ScreenMemory.ocrEmpty)
      } catch {
        if MemoryOCRPreprocessor.supportsFastFallback(for: preferredLanguage),
           let recovered = await MemoryOCRPreprocessor.fastFallbackRecognize(in: prepared),
           !Task.isCancelled {
          floatingControllers[cardID]?.applyOCRResult(text: recovered, isLoading: false)
          return
        }
        guard !Task.isCancelled else { return }
        finishEmptyOCRCard(cardID, toastMessage: error.localizedDescription)
      }
    }
  }

  private func finishEmptyOCRCard(_ cardID: UUID, toastMessage: String) {
    floatingControllers[cardID]?.applyOCRResult(text: "", isLoading: false)
    AppToastManager.shared.show(message: toastMessage, style: .info)
  }

  // MARK: - Helpers

  private func ensureScreenRecordingPermission() -> Bool {
    if CGPreflightScreenCaptureAccess() {
      return true
    }
    Task { @MainActor in
      await ScreenCaptureManager.shared.checkPermission()
    }
    AppToastManager.shared.show(message: L10n.ScreenMemory.permissionRequired, style: .warning)
    return false
  }

  private func displayUnderMouse(from displays: [MemoryDisplayGeometry]) -> MemoryDisplayGeometry {
    let mouse = NSEvent.mouseLocation
    return displays.first(where: { $0.frame.contains(mouse) })
      ?? displays.first
      ?? MemoryDisplayGeometry(displayID: CGMainDisplayID(), frame: CGRect(x: 0, y: 0, width: 1440, height: 900))
  }
}
