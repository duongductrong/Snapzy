//
//  AnnotateState+InteractiveText.swift
//  Snapzy
//
//  WeChat-style interactive OCR text selection on the Annotate canvas.
//  Supports both explicit lock mode (toolbar `text.viewfinder` button) and
//  passive Preview-style auto-selection when using the Selection tool after a
//  debounced, low-priority (`.utility`) background warm-up.
//

import AppKit
import Combine
import Foundation

extension AnnotateState {
  /// Whether interactive OCR text selection is available for the current canvas state.
  var canUseInteractiveTextSelection: Bool {
    hasImage && editorMode == .annotate && !isCombineMode && effectiveSourceImage != nil
  }

  /// Solid covers can use the same local OCR geometry without entering text-selection mode.
  var isTextRedactionActive: Bool {
    selectedTool == .blur && blurType == .solid && canUseInteractiveTextSelection
      && !isInteractiveTextSelectionActive && !isTranslateAreaSelecting && editingTextAnnotationId == nil
  }

  func textRedactionBounds(at point: CGPoint, wholeLine: Bool) -> CGRect? {
    guard isTextRedactionActive, let image = effectiveSourceImage,
          interactiveTextLayoutImageID == ObjectIdentifier(image),
          let visible = interactiveTextVisibleBounds else { return nil }
    return interactiveTextLayout?.redactionBounds(at: point, wholeLine: wholeLine, visibleBounds: visible)
  }

  /// Whether passive Preview-style text selection is ready while using the Selection tool.
  /// Annotations always keep hit-test priority in passive mode; explicit mode (`text.viewfinder`)
  /// lets users select text even underneath annotations or while on another tool.
  var canPassiveSelectText: Bool {
    isAutoSelectTextEnabled
      && canUseInteractiveTextSelection
      && !isInteractiveTextSelectionActive
      && selectedTool == .selection
      && !isCropInteractionActive
      && !isCutOutInteractionActive
      && !isTranslateAreaSelecting
      && editingTextAnnotationId == nil
      && interactiveTextLayout != nil
  }

  /// Whether either explicit OCR mode or passive auto-select can interact with text right now.
  var canInteractWithTextSelection: Bool {
    isInteractiveTextSelectionActive || canPassiveSelectText
  }

  /// Whether a non-empty text range is currently selected on the image.
  var hasInteractiveTextSelection: Bool {
    canInteractWithTextSelection && (interactiveTextSelection?.isEmpty == false)
  }

  /// Visible portion of the source image in image points (clips to applied crop when cropped).
  var interactiveTextVisibleBounds: CGRect? {
    guard hasImage else { return nil }
    let imageBounds = sourceImageBounds
    if let appliedCanvasRect {
      let clipped = appliedCanvasRect.intersection(imageBounds)
      return clipped.isNull ? nil : clipped
    }
    return imageBounds
  }

  func toggleInteractiveTextSelection() {
    if isInteractiveTextSelectionActive {
      deactivateInteractiveTextSelection()
    } else {
      activateInteractiveTextSelection()
    }
  }

  func activateInteractiveTextSelection() {
    guard canUseInteractiveTextSelection else { return }
    cancelInteractiveTextWarmUp()
    if isCropInteractionActive {
      cancelCrop()
    }
    if isCutOutInteractionActive {
      cancelCutOutInteraction()
    }
    if isTranslateAreaSelecting {
      endTranslateAreaSelection()
    }
    if editingTextAnnotationId != nil {
      commitTextEditing()
    }
    deselectAnnotation()
    isInteractiveTextSelectionActive = true
    interactiveTextSelection = nil
    prepareInteractiveTextLayoutIfNeeded()
  }

  func deactivateInteractiveTextSelection() {
    cancelInteractiveTextWarmUp()
    interactiveTextOperationID = nil
    isInteractiveTextAnalyzing = false
    if interactiveTextSelection != nil {
      interactiveTextSelection = nil
    }
    if isInteractiveTextSelectionActive {
      isInteractiveTextSelectionActive = false
    }
  }

  func clearInteractiveTextSelection() {
    if interactiveTextSelection != nil {
      interactiveTextSelection = nil
    }
  }

  /// Unwinds interactive OCR one step on Esc: clear any active (explicit or passive)
  /// text selection first, then exit explicit OCR mode on the next Esc.
  @discardableResult
  func handleInteractiveTextEscape() -> Bool {
    if hasInteractiveTextSelection {
      interactiveTextSelection = nil
      return true
    }
    guard isInteractiveTextSelectionActive else { return false }
    deactivateInteractiveTextSelection()
    return true
  }

  func selectAllInteractiveText() {
    guard canInteractWithTextSelection,
          let layout = interactiveTextLayout else { return }
    deselectAnnotation()
    interactiveTextSelection = layout.selectAll(visibleBounds: interactiveTextVisibleBounds)
  }

  func interactiveTextHighlightRects() -> [CGRect] {
    guard canInteractWithTextSelection,
          let selection = interactiveTextSelection,
          !selection.isEmpty,
          let layout = interactiveTextLayout else {
      return []
    }
    return layout.highlightRects(for: selection, visibleBounds: interactiveTextVisibleBounds)
  }

  func selectedInteractiveText() -> String {
    guard canInteractWithTextSelection,
          let selection = interactiveTextSelection,
          !selection.isEmpty,
          let layout = interactiveTextLayout else {
      return ""
    }
    return layout.selectedText(for: selection, visibleBounds: interactiveTextVisibleBounds)
  }

  /// Copies the selected OCR text to the system pasteboard.
  /// Returns true when non-empty text was copied.
  @discardableResult
  func copyInteractiveTextSelection(to pasteboard: NSPasteboard = .general) -> Bool {
    let text = selectedInteractiveText()
    guard !text.isEmpty else { return false }
    pasteboard.clearContents()
    pasteboard.setString(text, forType: .string)
    SoundManager.play("Pop")
    AppToastManager.shared.show(
      message: L10n.Common.copiedToClipboard,
      style: .success,
      position: .bottomCenter,
      duration: 1.5,
      variant: .compact
    )
    DiagnosticLogger.shared.log(.info, .ocr, "Interactive OCR selection copied", context: [
      "chars": "\(text.count)"
    ])
    return true
  }

  /// Invalidates cached interactive OCR layout when the effective source image changes.
  /// Re-runs immediately when explicit OCR mode is active, or schedules a debounced
  /// `.utility` background warm-up when Auto-Select Text is enabled.
  func invalidateInteractiveTextLayout() {
    cancelInteractiveTextWarmUp()
    interactiveTextOperationID = nil
    interactiveTextLayout = nil
    interactiveTextLayoutImageID = nil
    interactiveTextSelection = nil
    isInteractiveTextAnalyzing = false
    if isTextRedactionActive {
      prepareInteractiveTextLayoutIfNeeded()
    } else if isInteractiveTextSelectionActive {
      if canUseInteractiveTextSelection {
        prepareInteractiveTextLayoutIfNeeded()
      } else {
        isInteractiveTextSelectionActive = false
      }
    } else if isAutoSelectTextEnabled {
      scheduleInteractiveTextWarmUpIfNeeded()
    }
  }

  /// Cancels any pending or in-flight low-priority background warm-up.
  func cancelInteractiveTextWarmUp() {
    interactiveTextWarmUpCancelFlag?.cancel()
    interactiveTextWarmUpCancelFlag = nil
    interactiveTextWarmUpTask?.cancel()
    interactiveTextWarmUpTask = nil
  }

  // ponytail: skip passive warm-up above 16 MP (covers 5K Retina; giant scrolling captures still run on explicit click).
  private static let maxInteractiveTextWarmUpPixels = 16_000_000

  /// Schedules a debounced, `.utility`-QoS background Vision pass for the current
  /// image so text selection is ready without blocking window open or drawing.
  /// Mutates no `@Published` state, avoiding SwiftUI re-renders while idle.
  func scheduleInteractiveTextWarmUpIfNeeded() {
    cancelInteractiveTextWarmUp()
    guard isAutoSelectTextEnabled,
          canUseInteractiveTextSelection,
          !isInteractiveTextAnalyzing,
          !isInteractiveTextSelectionActive,
          !isAutoTranslateRunning,
          !isSensitiveRedactionScanning,
          !isOCRProcessing,
          !interactiveTextStallMonitor.isStalled,
          let image = effectiveSourceImage else { return }

    let imageID = ObjectIdentifier(image)
    if interactiveTextLayoutImageID == imageID, interactiveTextLayout != nil {
      return
    }

    let imagePointSize = image.size
    let preferredLanguage = AppLanguageManager.shared.activeOCRLanguageIdentifier
    let debounceNanoseconds = interactiveTextWarmUpDebounceNanoseconds
    let cancelFlag = InteractiveTextCancellationFlag()
    interactiveTextWarmUpCancelFlag = cancelFlag

    interactiveTextWarmUpTask = Task { [weak self] in
      if debounceNanoseconds > 0 {
        try? await Task.sleep(nanoseconds: debounceNanoseconds)
      }
      guard !Task.isCancelled, !cancelFlag.isCancelled, let self else { return }
      guard self.isAutoSelectTextEnabled,
            self.canUseInteractiveTextSelection,
            !self.isInteractiveTextSelectionActive,
            !self.isAutoTranslateRunning,
            !self.isSensitiveRedactionScanning,
            !self.isOCRProcessing,
            !self.interactiveTextStallMonitor.isStalled,
            let currentImage = self.effectiveSourceImage,
            ObjectIdentifier(currentImage) == imageID else {
        self.clearWarmUpHandleIfMatching(cancelFlag)
        return
      }
      guard let cgImage = AnnotateExporter.bestCGImage(from: currentImage) else {
        self.clearWarmUpHandleIfMatching(cancelFlag)
        return
      }
      guard cgImage.width * cgImage.height <= Self.maxInteractiveTextWarmUpPixels else {
        self.clearWarmUpHandleIfMatching(cancelFlag)
        return
      }

      let detectTask = Task {
        try await AnnotateInteractiveTextDetector.detect(
          in: cgImage,
          imagePointSize: imagePointSize,
          preferredLanguageIdentifier: preferredLanguage,
          qos: .utility,
          cancellationFlag: cancelFlag
        )
      }
      // Report cold Neural Engine compiles (>2 s) to the stall monitor (shared in the app) so global
      // capture OCR escapes to the fast helper instead of queuing behind this warm-up.
      let timedResult = await self.interactiveTextStallMonitor.result(
        of: detectTask,
        within: OCRService.Tuning().accurateDeadline
      )
      let finalResult: Result<AnnotateInteractiveTextLayout, Error>
      if let timedResult {
        finalResult = timedResult
      } else {
        finalResult = await detectTask.result
      }

      switch finalResult {
      case .success(let layout):
        guard !Task.isCancelled,
              !cancelFlag.isCancelled,
              self.effectiveSourceImage.map({ ObjectIdentifier($0) }) == imageID else {
          return
        }
        self.interactiveTextLayout = layout
        self.interactiveTextLayoutImageID = imageID
        self.clearWarmUpHandleIfMatching(cancelFlag)
        self.interactiveTextLayoutDidChangeSubject.send()
        DiagnosticLogger.shared.log(.debug, .ocr, "Interactive OCR warm-up finished", context: [
          "lines": "\(layout.lines.count)"
        ])
      case .failure(let error):
        self.clearWarmUpHandleIfMatching(cancelFlag)
        if !(error is CancellationError) {
          DiagnosticLogger.shared.log(.debug, .ocr, "Interactive OCR warm-up skipped", context: [
            "reason": error.localizedDescription
          ])
        }
      }
    }
  }

  private func clearWarmUpHandleIfMatching(_ flag: InteractiveTextCancellationFlag) {
    guard interactiveTextWarmUpCancelFlag === flag else { return }
    interactiveTextWarmUpCancelFlag = nil
    interactiveTextWarmUpTask = nil
  }

  /// Runs user-initiated Vision text layout detection for `effectiveSourceImage` unless
  /// already cached (e.g. from background warm-up) or in flight for the exact same image.
  func prepareInteractiveTextLayoutIfNeeded() {
    guard isInteractiveTextSelectionActive || isTextRedactionActive,
          canUseInteractiveTextSelection,
          let image = effectiveSourceImage else { return }

    let imageID = ObjectIdentifier(image)
    if interactiveTextLayoutImageID == imageID, let cached = interactiveTextLayout {
      isInteractiveTextAnalyzing = false
      if isInteractiveTextSelectionActive, cached.selectAll(visibleBounds: interactiveTextVisibleBounds) == nil {
        deactivateInteractiveTextSelection()
        OCRResultNotifier.shared.report(.noText)
      }
      return
    }
    if interactiveTextLayoutImageID == imageID, isInteractiveTextAnalyzing {
      return
    }

    // Upgrade any pending `.utility` warm-up immediately to user-initiated priority.
    cancelInteractiveTextWarmUp()

    guard let cgImage = AnnotateExporter.bestCGImage(from: image) else {
      guard isInteractiveTextSelectionActive else { return }
      deactivateInteractiveTextSelection()
      OCRResultNotifier.shared.report(.failure(for: OCRError.imageConversionFailed))
      return
    }

    let operationID = UUID()
    interactiveTextOperationID = operationID
    interactiveTextLayout = nil
    interactiveTextLayoutImageID = imageID
    isInteractiveTextAnalyzing = true

    let imagePointSize = image.size
    let preferredLanguage = AppLanguageManager.shared.activeOCRLanguageIdentifier
    DiagnosticLogger.shared.log(.info, .ocr, "Interactive OCR analysis started", context: [
      "width": "\(Int(imagePointSize.width))",
      "height": "\(Int(imagePointSize.height))"
    ])

    Task { [weak self] in
      do {
        let layout = try await AnnotateInteractiveTextDetector.detect(
          in: cgImage,
          imagePointSize: imagePointSize,
          preferredLanguageIdentifier: preferredLanguage,
          qos: .unspecified
        )
        guard let self,
              self.interactiveTextOperationID == operationID,
              self.effectiveSourceImage.map({ ObjectIdentifier($0) }) == imageID else {
          return
        }
        self.interactiveTextOperationID = nil
        self.isInteractiveTextAnalyzing = false
        self.interactiveTextLayout = layout
        self.interactiveTextLayoutDidChangeSubject.send()
        DiagnosticLogger.shared.log(.info, .ocr, "Interactive OCR analysis finished", context: [
          "lines": "\(layout.lines.count)"
        ])

        if self.isInteractiveTextSelectionActive,
           layout.selectAll(visibleBounds: self.interactiveTextVisibleBounds) == nil {
          self.deactivateInteractiveTextSelection()
          OCRResultNotifier.shared.report(.noText)
        }
      } catch {
        guard let self,
              self.interactiveTextOperationID == operationID,
              self.effectiveSourceImage.map({ ObjectIdentifier($0) }) == imageID else {
          return
        }
        self.interactiveTextOperationID = nil
        self.isInteractiveTextAnalyzing = false
        self.interactiveTextLayout = nil
        self.interactiveTextLayoutImageID = nil
        guard self.isInteractiveTextSelectionActive else { return }
        self.deactivateInteractiveTextSelection()
        DiagnosticLogger.shared.logError(.ocr, error, "Interactive OCR analysis failed")
        OCRResultNotifier.shared.report(.failure(for: error))
      }
    }
  }

  /// Test seam to inject a prebuilt layout without running Vision.
  func setInteractiveTextLayoutForTesting(_ layout: AnnotateInteractiveTextLayout?) {
    cancelInteractiveTextWarmUp()
    interactiveTextOperationID = nil
    isInteractiveTextAnalyzing = false
    interactiveTextLayout = layout
    interactiveTextLayoutImageID = effectiveSourceImage.map(ObjectIdentifier.init)
    interactiveTextLayoutDidChangeSubject.send()
  }
}
