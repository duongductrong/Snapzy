//
//  CaptureViewModel+AllInOne.swift
//  Snapzy
//
//  Connects All-in-One Capture Mode to Snapzy's existing capture, recording,
//  scrolling, OCR, translation, cutout, annotate, copy, and pin engines.
//

import AppKit
import Foundation

/// The frozen pixels behind an All-in-One area and the app that was in front when they were taken.
struct AllInOneFrozenArea {
  let session: FrozenAreaCaptureSession
  let context: CaptureContext
}

extension ScreenCaptureViewModel {
  /// Entry point from global shortcut (`⌥⇧A`), Menu Bar, and `snapzy://capture/all-in-one`.
  func startAllInOneCapture() {
    if AllInOneCaptureController.shared.isActive {
      AllInOneCaptureController.shared.cancel()
      return
    }

    guard !isAreaSelectionActive else {
      DiagnosticLogger.shared.log(.debug, .capture, "All-in-One blocked: area selection already active")
      return
    }

    let excludeDesktopIcons = DesktopIconManager.shared.isIconHidingEnabled
    let excludeDesktopWidgets = DesktopIconManager.shared.isWidgetHidingEnabled
    let excludeOwnApplication = !includesOwnAppInScreenshots
    let prefetchedContentTask = captureManager.prefetchShareableContent(
      includeDesktopWindows: excludeDesktopIcons || excludeDesktopWidgets
    )
    // The snapshot outlives app switches, so name the capture after the app it shows.
    let snapshotContext = CaptureContext.fromFrontmostApp()
    let hiddenWindowSession = hideVisibleNormalWindowsIfNeeded(excludeOwnApplication)

    let freeze = freezesAreaCapture
    let delay = hiddenWindowSession.didHideWindows ? windowHideSettleDelay : 0
    isAreaSelectionActive = true
    Task { @MainActor [weak self] in
      if delay > 0 { try? await Task.sleep(for: .seconds(delay)) }
      guard let self else {
        hiddenWindowSession.restore()
        return
      }

      defer { self.isAreaSelectionActive = false }

      // Opening the crosshair can dismiss hover menus. Take the snapshot first,
      // then use the same pixels for selection, framing and the final area crop.
      let frozenArea: AllInOneFrozenArea?
      do {
        if freeze {
          let prepared = try await self.prepareFrozenAreaSession(
            showCursor: self.showsCursorInScreenshots,
            excludeDesktopIcons: excludeDesktopIcons,
            excludeDesktopWidgets: excludeDesktopWidgets,
            excludeOwnApplication: excludeOwnApplication,
            prefetchedContentTask: prefetchedContentTask,
            buildsPixelCache: true
          )
          frozenArea = AllInOneFrozenArea(session: prepared.session, context: snapshotContext)
        } else {
          frozenArea = nil
        }
      } catch {
        hiddenWindowSession.restore()
        let failure = error as? CaptureError ?? .captureFailed(error.localizedDescription)
        self.lastCaptureResult = .failure(failure)
        DiagnosticLogger.shared.logError(.capture, error, "All-in-One frozen snapshot failed")
        AppToastManager.shared.show(message: failure.localizedDescription, style: .error, position: .bottomCenter)
        return
      }

      AllInOneCaptureController.shared.start(
        prefetchedContentTask: prefetchedContentTask,
        excludeOwnApplication: excludeOwnApplication,
        backdrops: frozenArea?.session.backdrops ?? [:],
        onExecuteAction: { [weak self] action, target, config, onSessionEnded in
          guard let self else {
            onSessionEnded()
            return
          }
          self.executeAllInOneAction(
            action,
            target: target,
            configuration: config,
            frozenArea: frozenArea,
            onSessionEnded: onSessionEnded
          )
        },
        onSessionCleanup: {
          hiddenWindowSession.restore()
        }
      )
    }
  }

  // MARK: - Action Dispatch

  private func executeAllInOneAction(
    _ action: AllInOneActionKind,
    target: AllInOneSelectionTarget,
    configuration: AllInOneConfiguration,
    frozenArea: AllInOneFrozenArea?,
    onSessionEnded: @escaping @MainActor () -> Void
  ) {
    switch action {
    case .screenshot:
      performAllInOneStillCapture(
        target: target, mode: .standard, frozenArea: frozenArea, onSessionEnded: onSessionEnded
      )

    case .annotate:
      performAllInOneStillCapture(
        target: target, mode: .openAnnotate, frozenArea: frozenArea, onSessionEnded: onSessionEnded
      )

    case .copyImage:
      performAllInOneStillCapture(
        target: target, mode: .copyOnly, frozenArea: frozenArea, onSessionEnded: onSessionEnded
      )

    case .pinToScreen:
      performAllInOneStillCapture(
        target: target, mode: .pinOnly, frozenArea: frozenArea, onSessionEnded: onSessionEnded
      )

    case .delayedCapture:
      let seconds = CaptureDelayOption.current().seconds
      let detail = target.scope == .fullscreen ? L10n.Actions.captureFullscreen : nil
      CaptureDelayCountdownController.shared.start(
        seconds: seconds,
        captureName: "allInOneDelayed",
        detail: detail,
        onCancel: {
          onSessionEnded()
        }
      ) { [weak self] in
        guard let self else {
          onSessionEnded()
          return
        }
        self.performAllInOneStillCapture(target: target, mode: .standard, onSessionEnded: onSessionEnded)
      }

    case .recordVideo:
      performAllInOneRecording(
        target: target,
        outputMode: .video,
        startImmediately: configuration.recordBehavior == .startImmediately,
        onSessionEnded: onSessionEnded
      )

    case .recordGIF:
      performAllInOneRecording(
        target: target,
        outputMode: .gif,
        startImmediately: configuration.recordBehavior == .startImmediately,
        onSessionEnded: onSessionEnded
      )

    case .scrollingCapture:
      performAllInOneScrollingCapture(rect: target.rect, onSessionEnded: onSessionEnded)

    case .captureText:
      performAllInOneTextCapture(
        target: target, translate: false, frozenArea: frozenArea, onSessionEnded: onSessionEnded
      )

    case .translate:
      if case .unavailable(let reason) = TranslationEngineResolver().resolve(), !isOCRProcessing {
        TranslationCardManager.shared.presentUnavailable(reason)
        onSessionEnded()
        return
      }
      performAllInOneTextCapture(
        target: target, translate: true, frozenArea: frozenArea, onSessionEnded: onSessionEnded
      )

    case .objectCutout:
      performAllInOneObjectCutout(target: target, frozenArea: frozenArea, onSessionEnded: onSessionEnded)
    }
  }

  /// App metadata for file names and automations. A frozen area belongs to the app in its
  /// snapshot, even if another app came forward before the action was picked.
  static func allInOneCaptureContext(
    for target: AllInOneSelectionTarget,
    frozenArea: AllInOneFrozenArea?
  ) -> CaptureContext {
    switch target {
    case .window(let windowTarget):
      CaptureContext.fromPID(windowTarget.ownerPID, windowTitle: windowTarget.title)
    case .rect:
      frozenArea?.context ?? CaptureContext.fromFrontmostApp()
    case .display:
      CaptureContext.fromFrontmostApp()
    }
  }

  // MARK: - Still Capture (Screenshot / Annotate / Copy / Pin)

  private enum AllInOneStillMode {
    case standard
    case openAnnotate
    case copyOnly
    case pinOnly
  }

  private func performAllInOneStillCapture(
    target: AllInOneSelectionTarget,
    mode: AllInOneStillMode,
    frozenArea: AllInOneFrozenArea? = nil,
    onSessionEnded: @escaping @MainActor () -> Void
  ) {
    let resolvedSaveDirectory: URL
    if mode == .copyOnly {
      resolvedSaveDirectory = tempCaptureManager.tempCaptureDirectory
    } else {
      guard let dir = fileAccessManager.ensureExportDirectoryForOperation(
        promptMessage: L10n.Recording.chooseSaveLocationMessage
      ) else {
        lastCaptureResult = .failure(.saveFailed(L10n.ScreenCapture.saveLocationPermissionRequired))
        onSessionEnded()
        return
      }
      saveDirectory = dir
      resolvedSaveDirectory = tempCaptureManager.resolveSaveDirectory(
        for: .screenshot,
        exportDirectory: dir
      )
    }

    let showCursor = showsCursorInScreenshots
    let excludeDesktopIcons = DesktopIconManager.shared.isIconHidingEnabled
    let excludeDesktopWidgets = DesktopIconManager.shared.isWidgetHidingEnabled
    let excludeOwnApplication = !includesOwnAppInScreenshots
    let usesFrozenArea = target.scope == .area && frozenArea != nil
    let prefetchedContentTask = usesFrozenArea ? nil : captureManager.prefetchShareableContent(
      includeDesktopWindows: excludeDesktopIcons || excludeDesktopWidgets
    )
    let context = Self.allInOneCaptureContext(for: target, frozenArea: frozenArea)

    // Standard mode emits interactive completion (Quick Access / Clipboard / Save / Default Automation).
    // Direct actions (Annotate / Copy / Pin) suppress duplicate post-capture triggers and run explicitly.
    let includeWindowShadow = UserDefaults.standard.object(forKey: PreferencesKeys.captureIncludeWindowShadow) as? Bool
      ?? WindowShadowPreference.defaultIncludeShadow
    let invocation: CaptureInvocation = mode == .standard
      ? .interactive
      : .headless(includeWindowShadow: includeWindowShadow)

    Task { @MainActor in
      defer {
        self.isCapturing = false
        onSessionEnded()
      }
      self.isCapturing = true
      await Task.yield()

      let result: CaptureResult
      switch target {
      case .rect(let rect):
        if let frozenArea {
          do {
            let crop = try await frozenArea.session.cropArea(
              rect, minimumOutputScaleFactor: self.preferredScreenshotOutputScaleFactor
            )
            result = await self.captureManager.saveProcessedImage(
              crop.image, to: resolvedSaveDirectory, format: self.resolvedFormat,
              scaleFactor: crop.scaleFactor, emitCompletion: invocation.emitsCompletion, context: context,
              captureOrigin: rect
            )
          } catch {
            DiagnosticLogger.shared.logError(.capture, error, "All-in-One frozen area crop failed")
            result = .failure(error as? CaptureError ?? .captureFailed(error.localizedDescription))
          }
        } else {
          result = await self.captureManager.captureArea(
            rect: rect,
            saveDirectory: resolvedSaveDirectory,
            format: self.resolvedFormat,
            showCursor: showCursor,
            excludeDesktopIcons: excludeDesktopIcons,
            excludeDesktopWidgets: excludeDesktopWidgets,
            excludeOwnApplication: excludeOwnApplication,
            prefetchedContentTask: prefetchedContentTask,
            context: context,
            invocation: invocation
          )
        }

      case .window(let windowTarget):
        result = await self.captureManager.captureWindow(
          target: windowTarget,
          saveDirectory: resolvedSaveDirectory,
          format: self.resolvedFormat,
          showCursor: showCursor,
          excludeDesktopIcons: excludeDesktopIcons,
          excludeDesktopWidgets: excludeDesktopWidgets,
          excludeOwnApplication: excludeOwnApplication,
          prefetchedContentTask: prefetchedContentTask,
          context: context,
          invocation: invocation
        )

      case .display(let displayID, let frame):
        if mode == .standard {
          let batch = await self.captureManager.captureAllDisplays(
            saveDirectory: resolvedSaveDirectory,
            format: self.resolvedFormat,
            showCursor: showCursor,
            excludeDesktopIcons: excludeDesktopIcons,
            excludeDesktopWidgets: excludeDesktopWidgets,
            excludeOwnApplication: excludeOwnApplication,
            prefetchedContentTask: prefetchedContentTask,
            targetDisplayIDs: [displayID],
            context: context
          )
          result = batch.primaryCaptureResult
          // Display batches save with `emitCompletion: false`, so no completion event
          // reaches `captureCompletedPublisher`; run after-capture actions here. A separate
          // task lets the session end (and hidden windows return) first, as for Area.
          if !batch.savedURLs.isEmpty {
            Task { @MainActor in
              await self.postCaptureHandler.handleScreenshotCaptures(urls: batch.savedURLs)
            }
          }
        } else {
          result = await self.captureManager.captureArea(
            rect: frame,
            saveDirectory: resolvedSaveDirectory,
            format: self.resolvedFormat,
            showCursor: showCursor,
            excludeDesktopIcons: excludeDesktopIcons,
            excludeDesktopWidgets: excludeDesktopWidgets,
            excludeOwnApplication: excludeOwnApplication,
            prefetchedContentTask: prefetchedContentTask,
            context: context,
            invocation: invocation
          )
        }
      }

      self.lastCaptureResult = result
      switch result {
      case .success(let url):
        SoundManager.playScreenshotCapture()
        switch mode {
        case .standard:
          break
        case .openAnnotate:
          AnnotateManager.shared.openAnnotation(url: url)
          NSApp.activate(ignoringOtherApps: true)
        case .copyOnly:
          ClipboardHelper.copyImage(from: url)
          AppToastManager.shared.show(
            message: L10n.Common.copiedToClipboard,
            style: .success,
            position: .bottomCenter
          )
        case .pinOnly:
          _ = await QuickAccessManager.shared.pinScreenshot(url: url)
        }

      case .failure(let error):
        AppToastManager.shared.show(
          message: error.localizedDescription,
          style: .error,
          position: .bottomCenter
        )
        QuickAccessSound.failed.play()
      }
    }
  }

  // MARK: - Recording & GIF Handoff

  private func performAllInOneRecording(
    target: AllInOneSelectionTarget,
    outputMode: RecordingOutputMode,
    startImmediately: Bool,
    onSessionEnded: @escaping @MainActor () -> Void
  ) {
    guard hasPermission else {
      requestPermission()
      onSessionEnded()
      return
    }
    guard !RecordingCoordinator.shared.isActive, !ScreenRecordingManager.shared.isActive else {
      onSessionEnded()
      return
    }

    let captureMode: RecordingCaptureMode
    let windowTarget: WindowCaptureTarget?
    var rect = target.rect

    switch target {
    case .rect(let r):
      captureMode = .area
      windowTarget = nil
      // Enforce recording minimum size without rejecting small frames
      rect.size.width = max(rect.width, AllInOneRectMath.recordingMinimumSize)
      rect.size.height = max(rect.height, AllInOneRectMath.recordingMinimumSize)
    case .window(let target):
      captureMode = .application
      windowTarget = target
    case .display(_, let frame):
      captureMode = .fullscreen
      windowTarget = nil
      rect = frame
    }

    RecordingCoordinator.shared.showToolbar(
      for: rect,
      captureMode: captureMode,
      windowTarget: windowTarget,
      initialOutputMode: outputMode,
      autoStartRecording: startImmediately,
      onSessionEnded: onSessionEnded
    )
  }

  // MARK: - Scrolling Capture Handoff

  private func performAllInOneScrollingCapture(
    rect: CGRect,
    onSessionEnded: @escaping @MainActor () -> Void
  ) {
    guard !ScrollingCaptureCoordinator.shared.isActive else {
      AppToastManager.shared.show(
        message: L10n.ScrollingCapture.toastSessionAlreadyActive,
        style: .warning,
        position: .bottomCenter
      )
      onSessionEnded()
      return
    }

    guard let resolvedSaveDirectory = fileAccessManager.ensureExportDirectoryForOperation(
      promptMessage: L10n.Recording.chooseSaveLocationMessage
    ) else {
      lastCaptureResult = .failure(.saveFailed(L10n.ScreenCapture.saveLocationPermissionRequired))
      onSessionEnded()
      return
    }
    saveDirectory = resolvedSaveDirectory

    let excludeDesktopIcons = DesktopIconManager.shared.isIconHidingEnabled
    let excludeDesktopWidgets = DesktopIconManager.shared.isWidgetHidingEnabled
    let prefetchedContentTask = captureManager.prefetchShareableContent(
      includeDesktopWindows: excludeDesktopIcons || excludeDesktopWidgets
    )
    let actualSaveDirectory = tempCaptureManager.resolveSaveDirectory(
      for: .screenshot,
      exportDirectory: resolvedSaveDirectory
    )

    ScrollingCaptureCoordinator.shared.beginSession(
      rect: rect,
      saveDirectory: actualSaveDirectory,
      format: resolvedFormat,
      prefetchedContentTask: prefetchedContentTask,
      routing: .standard,
      onSessionEnded: onSessionEnded
    )
  }

  // MARK: - OCR & Snip to Translate

  /// Pixels for the actions that read an image instead of saving the capture. A frozen area is
  /// cropped from its snapshot, so the result matches the framed preview.
  private func allInOneSourceImage(
    target: AllInOneSelectionTarget,
    frozenArea: AllInOneFrozenArea?,
    excludeDesktopIcons: Bool,
    excludeDesktopWidgets: Bool,
    excludeOwnApplication: Bool,
    prefetchedContentTask: ShareableContentPrefetchTask?
  ) async throws -> (image: CGImage, scaleFactor: CGFloat)? {
    if case .rect(let rect) = target, let frozenArea {
      let crop = try await frozenArea.session.cropArea(rect)
      return (crop.image, crop.scaleFactor)
    }
    guard let image = try await captureManager.captureAreaAsImage(
      rect: target.rect,
      excludeDesktopIcons: excludeDesktopIcons,
      excludeDesktopWidgets: excludeDesktopWidgets,
      excludeOwnApplication: excludeOwnApplication,
      prefetchedContentTask: prefetchedContentTask
    ) else { return nil }
    return (image, Self.captureScaleFactor(for: image, rect: target.rect))
  }

  private func performAllInOneTextCapture(
    target: AllInOneSelectionTarget,
    translate: Bool,
    frozenArea: AllInOneFrozenArea?,
    onSessionEnded: @escaping @MainActor () -> Void
  ) {
    if isOCRProcessing {
      CursorBubbleController.shared.show(ocrSlowNotice?.repeatTriggerMessage ?? L10n.OCR.alreadyRunning)
      onSessionEnded()
      return
    }

    isOCRProcessing = true
    OCRWarmUpService.shared.prime()

    let selectedRect = target.rect
    let excludeDesktopIcons = DesktopIconManager.shared.isIconHidingEnabled
    let excludeDesktopWidgets = DesktopIconManager.shared.isWidgetHidingEnabled
    let excludeOwnApplication = !includesOwnAppInScreenshots
    let usesFrozenArea = target.scope == .area && frozenArea != nil
    let prefetchedContentTask = usesFrozenArea ? nil : captureManager.prefetchShareableContent(
      includeDesktopWindows: excludeDesktopIcons || excludeDesktopWidgets
    )
    let clipboardChangeCount = NSPasteboard.general.changeCount

    let progressToast = AppStatusBarController.shared.isMenuBarIconVisible
      ? nil
      : AppToastManager.shared.show(
        message: L10n.OCR.capturingContent,
        style: .info,
        duration: nil,
        variant: .compact,
        iconMode: .spinner
      )
    let slowNotice = OCRSlowRunNotice(progressToast: progressToast)
    self.ocrSlowNotice = slowNotice

    Task { @MainActor in
      var progressToastResolved = false
      defer {
        self.isOCRProcessing = false
        self.ocrSlowNotice = nil
        slowNotice.dismiss()
        AppStatusBarController.shared.setProcessing(false)
        onSessionEnded()
        if let progressToast, !progressToastResolved {
          AppToastManager.shared.dismiss(progressToast)
        }
      }
      await Task.yield()

      do {
        AppStatusBarController.shared.setProcessing(true)
        guard let image = try await self.allInOneSourceImage(
          target: target,
          frozenArea: frozenArea,
          excludeDesktopIcons: excludeDesktopIcons,
          excludeDesktopWidgets: excludeDesktopWidgets,
          excludeOwnApplication: excludeOwnApplication,
          prefetchedContentTask: prefetchedContentTask
        )?.image else {
          AppToastManager.shared.show(
            message: L10n.ScreenCapture.unableToCaptureSelectedArea,
            style: .error,
            position: .bottomCenter
          )
          QuickAccessSound.failed.play()
          return
        }

        let processingStart = CFAbsoluteTimeGetCurrent()
        slowNotice.start()
        async let qrResultTask = self.detectQRCodes(in: image)
        async let textOutcomeTask = self.recognizeOCRText(in: image)
        let (qrResult, textOutcome) = await (qrResultTask, textOutcomeTask)
        slowNotice.stop()
        let processingDuration = CFAbsoluteTimeGetCurrent() - processingStart

        if translate {
          if let failure = textOutcome.failure {
            if let progressToast {
              AppToastManager.shared.update(progressToast, message: failure.localizedDescription, style: .error, duration: 4, variant: .compact)
              progressToastResolved = true
            } else {
              AppToastManager.shared.show(message: failure.localizedDescription, style: .error, duration: 4)
            }
            QuickAccessSound.failed.play()
            return
          }
          guard let recognizedText = textOutcome.text,
                !recognizedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            if let progressToast {
              AppToastManager.shared.update(progressToast, message: L10n.OCR.noTextFound, style: .warning, duration: 2.5, variant: .compact)
              progressToastResolved = true
            } else {
              AppToastManager.shared.show(message: L10n.OCR.noTextFound, style: .warning)
            }
            QuickAccessSound.failed.play()
            return
          }

          if OCRDeliveryPolicy.shouldHoldTranslation(elapsed: processingDuration) {
            OCRPendingResultPrompt.shared.showTranslation(sourceText: recognizedText) {
              TranslationCardManager.shared.present(sourceText: recognizedText, anchorRect: selectedRect)
            }
            if OCRResultNotifier.isEnabled() {
              QuickAccessSound.complete.play()
            }
          } else {
            TranslationCardManager.shared.present(sourceText: recognizedText, anchorRect: selectedRect)
          }
          return
        }

        let clipboardText = OCRQRPayloadComposer.compose(
          recognizedText: textOutcome.text,
          qrDetections: qrResult.detections,
          qrSectionTitle: L10n.OCR.qrCodesLabel
        )
        guard let clipboardText else {
          if let failure = textOutcome.failure {
            OCRResultNotifier.shared.report(.failure(for: failure))
          } else if qrResult.unsupportedPayloadCount > 0 {
            OCRResultNotifier.shared.report(.qrTextOnlyUnsupported)
          } else {
            OCRResultNotifier.shared.report(.noText)
          }
          QuickAccessSound.failed.play()
          return
        }

        let pasteboard = NSPasteboard.general
        if OCRDeliveryPolicy.shouldHoldClipboard(
          elapsed: processingDuration,
          changeCountAtStart: clipboardChangeCount,
          currentChangeCount: pasteboard.changeCount
        ) {
          OCRPendingResultPrompt.shared.showCopy(text: clipboardText) {
            ClipboardHelper.copyText(clipboardText)
            AppToastManager.shared.show(message: L10n.Common.copiedToClipboard, style: .success, position: .bottomCenter)
            Self.offerDetectedLinks(in: clipboardText)
          }
          if OCRResultNotifier.isEnabled() {
            QuickAccessSound.complete.play()
          }
          return
        }

        pasteboard.clearContents()
        pasteboard.setString(clipboardText, forType: .string)
        if let progressToast {
          AppToastManager.shared.update(progressToast, message: L10n.Common.copiedToClipboard, style: .success, duration: 2, variant: .compact)
          progressToastResolved = true
        }
        OCRResultNotifier.shared.report(.copied(clipboardText))
        QuickAccessSound.complete.play()
        Self.offerDetectedLinks(in: clipboardText)
      } catch {
        DiagnosticLogger.shared.logError(.ocr, error, "All-in-One OCR capture failed")
        AppToastManager.shared.show(message: error.localizedDescription, style: .error, position: .bottomCenter)
        QuickAccessSound.failed.play()
      }
    }
  }

  // MARK: - Object Cutout (macOS 14+)

  private func performAllInOneObjectCutout(
    target: AllInOneSelectionTarget,
    frozenArea: AllInOneFrozenArea?,
    onSessionEnded: @escaping @MainActor () -> Void
  ) {
    guard #available(macOS 14.0, *) else {
      AppToastManager.shared.show(message: L10n.ForegroundCutout.unsupportedOS, style: .warning, position: .bottomCenter)
      QuickAccessSound.failed.play()
      onSessionEnded()
      return
    }

    guard let resolvedSaveDirectory = fileAccessManager.ensureExportDirectoryForOperation(
      promptMessage: L10n.Recording.chooseSaveLocationMessage
    ) else {
      lastCaptureResult = .failure(.saveFailed(L10n.ScreenCapture.saveLocationPermissionRequired))
      onSessionEnded()
      return
    }
    saveDirectory = resolvedSaveDirectory

    let excludeDesktopIcons = DesktopIconManager.shared.isIconHidingEnabled
    let excludeDesktopWidgets = DesktopIconManager.shared.isWidgetHidingEnabled
    let excludeOwnApplication = !includesOwnAppInScreenshots
    let usesFrozenArea = target.scope == .area && frozenArea != nil
    let prefetchedContentTask = usesFrozenArea ? nil : captureManager.prefetchShareableContent(
      includeDesktopWindows: excludeDesktopIcons || excludeDesktopWidgets
    )
    let selectionContext = Self.allInOneCaptureContext(for: target, frozenArea: frozenArea)

    Task { @MainActor in
      defer {
        self.isCapturing = false
        onSessionEnded()
      }
      self.isCapturing = true
      await Task.yield()

      do {
        guard let source = try await self.allInOneSourceImage(
          target: target,
          frozenArea: frozenArea,
          excludeDesktopIcons: excludeDesktopIcons,
          excludeDesktopWidgets: excludeDesktopWidgets,
          excludeOwnApplication: excludeOwnApplication,
          prefetchedContentTask: prefetchedContentTask
        ) else {
          AppToastManager.shared.show(message: L10n.ScreenCapture.unableToCaptureSelectedArea, style: .error, position: .bottomCenter)
          QuickAccessSound.failed.play()
          return
        }

        let cutoutResult = try await ForegroundCutoutService.shared.extractForegroundResult(from: source.image)
        let (outputImage, _) = self.resolveObjectCutoutOutputImage(
          from: cutoutResult,
          autoCropEnabled: self.isBackgroundCutoutAutoCropEnabled
        )
        let output = self.resolvedCutoutOutputFormat()
        let actualSaveDirectory = self.tempCaptureManager.resolveSaveDirectory(
          for: .screenshot,
          exportDirectory: resolvedSaveDirectory
        )
        let result = await self.captureManager.saveProcessedImage(
          outputImage,
          to: actualSaveDirectory,
          format: output.format,
          scaleFactor: source.scaleFactor,
          context: selectionContext
        )
        self.lastCaptureResult = result
        switch result {
        case .success:
          SoundManager.playScreenshotCapture()
        case .failure(let error):
          AppToastManager.shared.show(message: error.localizedDescription, style: .error, position: .bottomCenter)
          QuickAccessSound.failed.play()
        }
      } catch {
        self.lastCaptureResult = .failure(.captureFailed(error.localizedDescription))
        self.showCutoutFailureToast(for: error)
        DiagnosticLogger.shared.logError(.capture, error, "All-in-One object cutout failed")
        QuickAccessSound.failed.play()
      }
    }
  }
}
