//
//  ScreenMemoryCoordinator.swift
//  Snapzy
//
//  Central orchestrator for Screen Memory: bridges the capture overlay,
//  Scrolling Capture handoff, off-main OCR text recognition, floating
//  Memory Card windows, and the unified Snapzy Notes window.
//

import AppKit
import Combine
import CoreGraphics
import Foundation
import os.log

private nonisolated let logger = Logger(subsystem: "Snapzy", category: "ScreenMemoryCoordinator")

@MainActor
final class ScreenMemoryCoordinator {
  static let shared = ScreenMemoryCoordinator()

  let store: ScreenMemoryStore
  private let overlayController = MemoryCaptureOverlayController()
  private var floatingControllers: [UUID: MemoryCardWindowController] = [:]
  private var pendingEntranceSources: [UUID: CGRect] = [:]
  private var notesWindowController: MemoryNotesWindowController?

  private var cancellables = Set<AnyCancellable>()
  private var screenChangeObserver: NSObjectProtocol?
  private var ocrTasks: [UUID: Task<Void, Never>] = [:]
  private var isStarted = false
  private var lastCaptureMode: MemoryCaptureMode = .image
  private var latestCardsSnapshot: [MemoryCard] = []
  private(set) var areCardsHidden = false

  init(store: ScreenMemoryStore = .shared) {
    self.store = store
  }

  // Explicit and nonisolated: see #668.
  nonisolated deinit {}

  var hasActiveCards: Bool {
    !store.floatingCards.isEmpty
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

    let displays = MemoryCaptureOverlayController.currentDisplayGeometries()
    store.reconcileDisplays(displays)
    latestCardsSnapshot = store.cards
    syncWindows(cards: latestCardsSnapshot)

    // `@Published` delivers on `willSet`: always reconcile from the emitted value, never stale `store.cards`.
    store.$cards
      .dropFirst()
      .sink { [weak self] newCards in
        guard let self else { return }
        self.latestCardsSnapshot = newCards
        self.syncWindows(cards: newCards)
      }
      .store(in: &cancellables)

    screenChangeObserver = NotificationCenter.default.addObserver(
      forName: NSApplication.didChangeScreenParametersNotification,
      object: nil,
      queue: .main
    ) { [weak self] _ in
      MainActor.assumeIsolated {
        guard let self else { return }
        let liveDisplays = MemoryCaptureOverlayController.currentDisplayGeometries()
        self.store.reconcileDisplays(liveDisplays)
        self.latestCardsSnapshot = self.store.cards
        self.syncWindows(cards: self.latestCardsSnapshot)
      }
    }
  }

  func flush() {
    overlayController.cancel()
    if let screenChangeObserver {
      NotificationCenter.default.removeObserver(screenChangeObserver)
      self.screenChangeObserver = nil
    }
    for task in ocrTasks.values {
      task.cancel()
    }
    ocrTasks.removeAll()
    store.flushNow()
  }

  // MARK: - User Entry Points

  func startCapture(initialMode: MemoryCaptureMode? = nil) {
    guard ensureScreenRecordingPermission() else { return }

    if overlayController.isOverlayActive {
      overlayController.cancel()
      return
    }

    // Prime Vision OCR models during the user's drag, matching CaptureViewModel.
    OCRWarmUpService.shared.prime()

    let mode = initialMode ?? ScreenMemoryPreferences.resolveInitialCaptureMode(lastUsed: lastCaptureMode)
    overlayController.start(initialMode: mode, armScrolling: false) { [weak self] outcome in
      self?.handleCaptureOutcome(outcome)
    }
  }

  func startScrollingCapture(initialMode: MemoryCaptureMode? = nil) {
    guard ensureScreenRecordingPermission() else { return }

    if overlayController.isOverlayActive {
      overlayController.cancel()
    }

    OCRWarmUpService.shared.prime()

    let mode = initialMode ?? ScreenMemoryPreferences.resolveInitialCaptureMode(lastUsed: lastCaptureMode)
    overlayController.start(initialMode: mode, armScrolling: true) { [weak self] outcome in
      self?.handleCaptureOutcome(outcome)
    }
  }

  @discardableResult
  func createBlankNoteCard(floatImmediately: Bool = true) -> UUID {
    areCardsHidden = false
    let displays = MemoryCaptureOverlayController.currentDisplayGeometries()
    let targetDisplay = displayUnderMouse(from: displays)
    let size = CGSize(width: 320, height: 240)
    let offset = CGFloat((store.floatingCards.count % 5) * 18)
    let frame = MemoryThrowPhysics.clampFrame(
      CGRect(
        x: round(targetDisplay.visibleFrame.midX - size.width * 0.5 + offset),
        y: round(targetDisplay.visibleFrame.midY - size.height * 0.5 - offset),
        width: size.width,
        height: size.height
      ),
      inside: targetDisplay.visibleFrame
    )

    let placement: MemoryCardPlacement = floatImmediately
      ? .floating(displayID: targetDisplay.displayID, frame: frame)
      : .library(archivedAt: Date(), lastFloatingFrame: frame)

    let card = MemoryCard(
      payload: .text(.empty),
      placement: placement,
      palette: ScreenMemoryPreferences.defaultPalette(),
      opacity: ScreenMemoryPreferences.defaultOpacity()
    )
    store.addCard(card)
    if floatImmediately {
      MemorySound.capturePop.play(reduceMotion: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
    }
    return card.id
  }

  func openNotesWindow(selecting cardID: UUID? = nil) {
    ensureNotesWindowController().show(selecting: cardID)
  }

  func toggleCardsVisibility() {
    areCardsHidden.toggle()
    for controller in floatingControllers.values {
      controller.setHidden(areCardsHidden)
    }
  }

  func undoLastDismissal() {
    areCardsHidden = false
    let displays = MemoryCaptureOverlayController.currentDisplayGeometries()
    if store.undoLastDismissal(on: displays) != nil {
      MemorySound.popOut.play(reduceMotion: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
    }
  }

  // MARK: - Capture Outcome Handling

  private func handleCaptureOutcome(_ outcome: MemoryCaptureOverlayController.CaptureOutcome) {
    switch outcome {
    case .cancelled:
      return

    case .captured(let mode, let rect, let displayID, let image, let scaleFactor):
      lastCaptureMode = mode
      areCardsHidden = false
      spawnCardFromCapture(
        mode: mode,
        selectionRect: rect,
        displayID: displayID,
        image: image,
        scaleFactor: scaleFactor
      )

    case .scrollingRequested(let mode, let rect, let displayID):
      lastCaptureMode = mode
      areCardsHidden = false
      let tempDir = FileManager.default.temporaryDirectory
      ScrollingCaptureCoordinator.shared.beginSession(
        rect: rect,
        saveDirectory: tempDir,
        format: .png,
        prefetchedContentTask: nil,
        onImageReady: { [weak self] stitchedImage, scale in
          MemorySound.capturePop.play(reduceMotion: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
          self?.spawnCardFromCapture(
            mode: mode,
            selectionRect: rect,
            displayID: displayID,
            image: stitchedImage,
            scaleFactor: scale
          )
        }
      )
    }
  }

  private func spawnCardFromCapture(
    mode: MemoryCaptureMode,
    selectionRect: CGRect,
    displayID: CGDirectDisplayID,
    image: CGImage,
    scaleFactor: CGFloat
  ) {
    let displays = MemoryCaptureOverlayController.currentDisplayGeometries()
    let targetDisplay = displays.first(where: { $0.displayID == displayID }) ?? displayUnderMouse(from: displays)

    switch mode {
    case .image:
      let cardID = UUID()
      guard let fileName = store.saveImageAsset(image, for: cardID) else {
        logger.error("ScreenMemory: failed saving captured PNG for card \(cardID)")
        return
      }
      let content = MemoryImageContent(
        imageFileName: fileName,
        pixelWidth: image.width,
        pixelHeight: image.height,
        scaleFactor: max(scaleFactor, 1.0)
      )
      let logical = content.logicalSize
      let maxW = targetDisplay.visibleFrame.width * 0.65
      let maxH = targetDisplay.visibleFrame.height * 0.65
      let fitScale = min(1.0, min(maxW / max(logical.width, 1), maxH / max(logical.height, 1)))
      let targetSize = CGSize(
        width: max(190, round(logical.width * fitScale)),
        height: max(112, round(logical.height * fitScale))
      )
      let candidate = CGRect(
        x: round(selectionRect.midX - targetSize.width * 0.5),
        y: round(selectionRect.midY - targetSize.height * 0.5),
        width: targetSize.width,
        height: targetSize.height
      )
      let clamped = MemoryThrowPhysics.clampFrame(candidate, inside: targetDisplay.visibleFrame)

      let card = MemoryCard(
        id: cardID,
        payload: .image(content),
        placement: .floating(displayID: targetDisplay.displayID, frame: clamped),
        palette: .glass,
        opacity: ScreenMemoryPreferences.defaultOpacity()
      )
      presentNewFloatingCard(card, entranceFrom: selectionRect)

    case .text:
      let targetWidth = min(max(selectionRect.width, 280), 420)
      let targetHeight = min(max(selectionRect.height, 170), 340)
      let candidate = CGRect(
        x: round(selectionRect.midX - targetWidth * 0.5),
        y: round(selectionRect.midY - targetHeight * 0.5),
        width: round(targetWidth),
        height: round(targetHeight)
      )
      let clamped = MemoryThrowPhysics.clampFrame(candidate, inside: targetDisplay.visibleFrame)

      let loadingDoc = MemoryTextDocument(blocks: [], isOCRLoading: true)
      let card = MemoryCard.makeTextCard(
        document: loadingDoc,
        frame: clamped,
        displayID: targetDisplay.displayID,
        palette: ScreenMemoryPreferences.defaultPalette(),
        opacity: ScreenMemoryPreferences.defaultOpacity()
      )
      presentNewFloatingCard(card, entranceFrom: selectionRect)
      runOCR(for: card.id, image: image)
    }
  }

  private func presentNewFloatingCard(_ card: MemoryCard, entranceFrom sourceRect: CGRect?) {
    if let sourceRect {
      pendingEntranceSources[card.id] = sourceRect
    }
    store.addCard(card)
  }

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

        let parsed = MemoryTextDocument.parse(fromOCRText: result.text)
        self.store.updateCard(cardID) { card in
          card.payload = .text(parsed)
        }
      } catch is CancellationError {
        return
      } catch OCRError.noTextFound {
        self.finishEmptyOCRCard(cardID, toastMessage: L10n.ScreenMemory.ocrEmpty)
      } catch {
        // Only fall back to `.fast` when the resolved language is readable by `.fast`.
        // Never corrupt Vietnamese, CJK, Russian, or auto-detected multilingual text with `.fast`.
        if MemoryOCRPreprocessor.supportsFastFallback(for: preferredLanguage),
           let recovered = await MemoryOCRPreprocessor.fastFallbackRecognize(in: prepared),
           !Task.isCancelled {
          let parsed = MemoryTextDocument.parse(fromOCRText: recovered)
          self.store.updateCard(cardID) { card in
            card.payload = .text(parsed)
          }
          return
        }
        guard !Task.isCancelled else { return }
        self.finishEmptyOCRCard(cardID, toastMessage: error.localizedDescription)
      }
    }
  }

  private func finishEmptyOCRCard(_ cardID: UUID, toastMessage: String) {
    store.updateCard(cardID) { card in
      let fallback = MemoryTextDocument(
        blocks: [MemoryTextBlock(kind: .paragraph, text: "")],
        isOCRLoading: false
      )
      card.payload = .text(fallback)
    }
    AppToastManager.shared.show(message: toastMessage, style: .info)
  }

  // MARK: - Window Reconciliation (Driven Strictly by Emitted Snapshots)

  private func syncWindows(cards: [MemoryCard]) {
    let activeFloating = cards
      .filter { $0.placement.isFloating }
      .sorted { $0.zOrder < $1.zOrder }
    let activeFloatingIDs = Set(activeFloating.map(\.id))

    for (id, controller) in floatingControllers where !activeFloatingIDs.contains(id) {
      controller.close(animated: false)
      floatingControllers.removeValue(forKey: id)
    }

    for card in activeFloating {
      if let existing = floatingControllers[card.id] {
        existing.update(card: card)
        existing.setHidden(areCardsHidden)
      } else {
        let entranceSource = pendingEntranceSources.removeValue(forKey: card.id)
        let controller = MemoryCardWindowController(
          card: card,
          entranceFrom: entranceSource,
          store: store,
          callbacks: makeCardCallbacks()
        )
        floatingControllers[card.id] = controller
        if !areCardsHidden {
          controller.show()
        }
      }
    }
  }

  // MARK: - Card Transitions & Actions

  private func makeCardCallbacks() -> MemoryCardWindowCallbacks {
    MemoryCardWindowCallbacks(
      onArchive: { [weak self] cardID in
        self?.archiveCard(cardID)
      },
      onDeletePermanently: { [weak self] cardID in
        self?.ocrTasks[cardID]?.cancel()
        self?.ocrTasks[cardID] = nil
        self?.store.deleteCardPermanently(cardID)
      },
      onOpenInNotes: { [weak self] cardID in
        self?.openNotesWindow(selecting: cardID)
      },
      onExtractTextFromImage: { [weak self] cardID in
        self?.extractTextCard(fromImageCardID: cardID)
      },
      onOpenImageInAnnotate: { [weak self] cardID in
        self?.openImageCardInAnnotate(cardID)
      },
      onUndoDismissal: { [weak self] in
        self?.undoLastDismissal()
      }
    )
  }

  private func archiveCard(_ cardID: UUID) {
    if let controller = floatingControllers.removeValue(forKey: cardID) {
      controller.close(animated: true)
    }
    _ = store.archiveCard(cardID)
  }

  private func extractTextCard(fromImageCardID imageCardID: UUID) {
    guard let imageCard = store.card(id: imageCardID),
          case .image(let content) = imageCard.payload,
          let nsImage = store.loadImage(for: content.imageFileName),
          let cgImage = nsImage.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
      return
    }

    let displays = MemoryCaptureOverlayController.currentDisplayGeometries()
    let sourceFrame = imageCard.placement.lastKnownFloatingFrame ?? CGRect(x: 240, y: 240, width: 320, height: 240)
    let targetDisplay = displays.first(where: { $0.frame.contains(CGPoint(x: sourceFrame.midX, y: sourceFrame.midY)) })
      ?? displayUnderMouse(from: displays)

    let shifted = MemoryThrowPhysics.clampFrame(
      CGRect(
        x: sourceFrame.minX + 28,
        y: sourceFrame.minY - 24,
        width: min(max(sourceFrame.width, 300), 400),
        height: min(max(sourceFrame.height, 220), 340)
      ),
      inside: targetDisplay.visibleFrame
    )

    let textCard = MemoryCard.makeTextCard(
      document: MemoryTextDocument(blocks: [], isOCRLoading: true),
      frame: shifted,
      displayID: targetDisplay.displayID,
      palette: ScreenMemoryPreferences.defaultPalette(),
      opacity: ScreenMemoryPreferences.defaultOpacity()
    )
    presentNewFloatingCard(textCard, entranceFrom: sourceFrame)
    runOCR(for: textCard.id, image: cgImage)
  }

  private func openImageCardInAnnotate(_ cardID: UUID) {
    guard let card = store.card(id: cardID),
          case .image(let content) = card.payload else {
      return
    }
    store.ensureImageAssetsWritten()
    let sourceURL = store.imageURL(for: content.imageFileName)
    guard FileManager.default.fileExists(atPath: sourceURL.path) else { return }

    let detachedURL = FileManager.default.temporaryDirectory
      .appendingPathComponent("Snapzy_MemoryAnnotate_\(UUID().uuidString).png")
    do {
      try FileManager.default.copyItem(at: sourceURL, to: detachedURL)
      AnnotateManager.shared.openAnnotation(url: detachedURL)
    } catch {
      logger.error("ScreenMemory: failed staging temp PNG for Annotate: \(error.localizedDescription)")
    }
  }

  // MARK: - Helpers

  private func ensureNotesWindowController() -> MemoryNotesWindowController {
    if let existing = notesWindowController {
      return existing
    }
    let created = MemoryNotesWindowController(
      store: store,
      onNewNote: { [weak self] in
        self?.createBlankNoteCard(floatImmediately: false) ?? UUID()
      },
      onFloatCard: { [weak self] cardID in
        guard let self else { return }
        self.areCardsHidden = false
        let displays = MemoryCaptureOverlayController.currentDisplayGeometries()
        _ = self.store.floatCard(cardID, on: displays)
        MemorySound.popOut.play(reduceMotion: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
      },
      onArchiveCard: { [weak self] cardID in
        self?.archiveCard(cardID)
      },
      onExtractText: { [weak self] cardID in
        self?.extractTextCard(fromImageCardID: cardID)
      },
      onOpenInAnnotate: { [weak self] cardID in
        self?.openImageCardInAnnotate(cardID)
      },
      onDeletePermanently: { [weak self] cardID in
        self?.ocrTasks[cardID]?.cancel()
        self?.ocrTasks[cardID] = nil
        self?.store.deleteCardPermanently(cardID)
      },
      onUndoDismissal: { [weak self] in
        self?.undoLastDismissal()
      }
    )
    notesWindowController = created
    return created
  }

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
