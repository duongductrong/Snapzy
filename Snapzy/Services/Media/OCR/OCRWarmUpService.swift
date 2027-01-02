//
//  OCRWarmUpService.swift
//  Snapzy
//
//  Runs Vision text recognition and QR detection on a sample image after launch, after
//  wake and when an OCR shortcut opens the selection, so the Neural Engine models they
//  need are compiled and loaded before the real capture.
//

import AppKit
import CoreGraphics
import CoreText

/// macOS compiles Vision's accurate text recognizer for the Neural Engine on first use
/// and caches the result per OS build (`~/Library/Caches/<bundle id>/
/// com.apple.e5rt.e5bundlecache/<build>`). After a macOS update that compile takes tens of
/// seconds (about 56 s on 27.2.1), and without a warm-up it happens inside the user's
/// first ⌘⇧2. When the cache is already warm the warm-up costs well under a second.
@MainActor
final class OCRWarmUpService {
  static let shared = OCRWarmUpService()

  /// Leaves launch work (status bar, shortcuts, splash) to finish first.
  static let launchDelay: TimeInterval = 8
  /// #842's cold run came minutes after a wake; re-check once the system settles.
  static let wakeDelay: TimeInterval = 5

  private var pending: Task<Void, Never>?
  private var running: Task<Void, Never>?
  private var wakeObserver: NSObjectProtocol?

  private init() {}

  /// Warms up after launch and after every wake.
  func start() {
    guard wakeObserver == nil else { return }
    wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
      forName: NSWorkspace.didWakeNotification,
      object: nil,
      queue: .main
    ) { _ in
      Task { @MainActor in
        OCRWarmUpService.shared.schedule(after: OCRWarmUpService.wakeDelay, reason: "wake")
      }
    }
    schedule(after: Self.launchDelay, reason: "launch")
  }

  /// Called when an OCR or translate shortcut opens the selection: the drag (about 1-2 s)
  /// hides loading the models into this process.
  func prime() {
    warmUp(reason: "shortcut", qos: .userInitiated)
  }

  /// A recognition that starts before a scheduled warm-up loads the models itself.
  func cancelPending() {
    pending?.cancel()
    pending = nil
  }

  private func schedule(after delay: TimeInterval, reason: String) {
    pending?.cancel()
    pending = Task { [weak self] in
      try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
      guard !Task.isCancelled, let self else { return }
      self.pending = nil
      self.warmUp(reason: reason, qos: .utility)
    }
  }

  /// Joins a warm-up already in flight instead of starting a second one.
  private func warmUp(reason: String, qos: DispatchQoS) {
    cancelPending()
    guard running == nil else { return }
    running = Task { [weak self] in
      await Self.performWarmUp(reason: reason, qos: qos)
      self?.running = nil
    }
  }

  private static func performWarmUp(reason: String, qos: DispatchQoS) async {
    let startTime = CFAbsoluteTimeGetCurrent()
    guard let image = await OCRWorkQueue.run(qos: qos, { makeSampleImage() }) else {
      DiagnosticLogger.shared.log(.warning, .ocr, "OCR warm-up skipped: sample image unavailable")
      return
    }

    // Same profile the capture path resolves, so the same networks get compiled.
    let request = OCRRequest(
      image: image,
      preferredLanguageIdentifier: AppLanguageManager.shared.activeOCRLanguageIdentifier,
      contentType: .interfaceText
    )
    let profile = VisionOCRProfile.resolve(for: request, systemLanguages: AppLanguageManager.systemPreferredLanguages)
    let configuration = profile.recognitionConfiguration

    async let qrTask = QRCodeService.shared.detect(in: image, qos: qos)
    let textTask = Task { try await VisionOCRWorker.recognizeText(in: image, configuration: configuration, qos: qos) }
    // Past the deadline the model is compiling: mark it stalled, so a capture meanwhile
    // goes straight to the fast helper instead of queueing behind this call.
    var textResult = await VisionAccurateStallMonitor.shared.result(
      of: textTask,
      within: OCRService.Tuning().accurateDeadline
    )
    let compiled = textResult == nil
    if compiled {
      DiagnosticLogger.shared.log(.info, .ocr, "OCR warm-up waiting for model compile", context: ["reason": reason])
      textResult = await textTask.result
    }
    _ = try? await qrTask

    let duration = CFAbsoluteTimeGetCurrent() - startTime
    switch textResult {
    case .success(let observations):
      DiagnosticLogger.shared.log(
        compiled ? .info : .debug,
        .ocr,
        "OCR warm-up completed",
        context: [
          "reason": reason,
          "durationMs": String(format: "%.1f", duration * 1000),
          "coldStart": compiled ? "true" : "false",
          "profile": profile.id,
          "lines": "\(observations.count)",
        ]
      )
    case .failure(let error):
      var context = OCRDiagnostics.errorContext(error)
      context["reason"] = reason
      context["profile"] = profile.id
      context["durationMs"] = String(format: "%.1f", duration * 1000)
      DiagnosticLogger.shared.log(.warning, .ocr, "OCR warm-up failed", context: context)
    case nil:
      break
    }
  }

  /// Dark text on white in an sRGB bitmap. It must contain real text: on a blank
  /// image Vision runs only the text detector and never loads the recognizer, which is
  /// the slow network to compile.
  nonisolated static func makeSampleImage() -> CGImage? {
    let width = 480
    let height = 96
    guard
      let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
      let context = CGContext(
        data: nil,
        width: width,
        height: height,
        bitsPerComponent: 8,
        bytesPerRow: 0,
        space: colorSpace,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
      )
    else { return nil }

    context.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: width, height: height))

    let font = CTFontCreateUIFontForLanguage(.system, 36, nil)
      ?? CTFontCreateWithName("Helvetica" as CFString, 36, nil)
    let attributes: [NSAttributedString.Key: Any] = [
      NSAttributedString.Key(kCTFontAttributeName as String): font,
      NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 1),
    ]
    let line = CTLineCreateWithAttributedString(
      NSAttributedString(string: "Snapzy Text 2048", attributes: attributes)
    )
    context.textPosition = CGPoint(x: 24, y: 34)
    CTLineDraw(line, context)
    return context.makeImage()
  }
}
