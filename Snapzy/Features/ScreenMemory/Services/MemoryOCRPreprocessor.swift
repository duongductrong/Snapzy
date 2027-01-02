//
//  MemoryOCRPreprocessor.swift
//  Snapzy
//
//  Off-main OCR crop normalization (detached sRGB bitmap, edge-sampled quiet
//  margin so glyphs near selection edges are never clipped, and 2x upscale for
//  tiny 1x UI strips), multilingual OCR language resolution across app UI,
//  active keyboard input source, and macOS preferred languages, plus guarded
//  fast-level fallback only for Latin languages `.fast` can actually read.
//

import Carbon.HIToolbox
import CoreGraphics
import Foundation
import Vision

nonisolated enum MemoryOCRPreprocessor {
  /// Minimum pixel dimensions below which a tight text crop receives a wider quiet border.
  private static let tightCropTriggerWidth = 220
  private static let tightCropTriggerHeight = 140
  private static let tightQuietMarginPixels = 24
  private static let standardQuietMarginPixels = 16
  private static let maxMarginSourceDimension = 4096
  /// Single-line 1x UI crops shorter than this are upscaled 2x for cleaner glyph detection.
  private static let upscaleTriggerHeight = 56

  /// Languages backed by a dedicated bilingual `[lang, "en-US"]` profile in `VisionOCRProfile`.
  private static let specializedOCRLanguages: Set<String> = [
    "vi", "zh-Hans", "zh-Hant", "ja", "ko", "ru", "es", "fr", "de",
  ]

  /// Resolves the best OCR language identifier for Screen Memory without letting an
  /// English app-UI override hide the user's macOS language or active keyboard layout.
  ///
  /// - Returns: A specialized language code (whose `VisionOCRProfile` includes `"en-US"`
  ///   so mixed Latin + native text reads accurately), or `nil` for Vision auto-detection
  ///   (never `"en"`, which would allow `.fast` fallback to strip non-English diacritics).
  @MainActor
  static func resolvePreferredLanguage(
    appLanguage: String?,
    systemLanguages: [String],
    inputSourceLanguages: [String]
  ) -> String? {
    if let normalizedApp = AppLanguageManager.normalizedLanguageIdentifier(from: appLanguage),
       specializedOCRLanguages.contains(normalizedApp) {
      return normalizedApp
    }

    for candidate in inputSourceLanguages {
      if let normalized = AppLanguageManager.normalizedLanguageIdentifier(from: candidate),
         specializedOCRLanguages.contains(normalized) {
        return normalized
      }
    }

    for candidate in systemLanguages {
      if let normalized = AppLanguageManager.normalizedLanguageIdentifier(from: candidate),
         specializedOCRLanguages.contains(normalized) {
        return normalized
      }
    }

    return nil
  }

  /// Active macOS keyboard input source languages (e.g. `["vi"]` for Telex, `["ja"]` for Kana).
  /// Must be called on the main actor because `TISCopyCurrentKeyboardInputSource` requires main thread.
  @MainActor
  static func currentKeyboardInputSourceLanguages() -> [String] {
    guard let source = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue(),
          let rawPointer = TISGetInputSourceProperty(source, kTISPropertyInputSourceLanguages) else {
      return []
    }
    let languages = Unmanaged<CFArray>.fromOpaque(rawPointer).takeUnretainedValue()
    return (languages as? [String]) ?? []
  }

  /// Whether `.fast` Vision recognition can read the resolved language without destroying
  /// diacritics or non-Latin scripts. Returns `false` for `nil` (auto-detect), Vietnamese,
  /// CJK, Russian, and any other script `.fast` cannot read accurately.
  @MainActor
  static func supportsFastFallback(for languageIdentifier: String?) -> Bool {
    guard let normalized = AppLanguageManager.normalizedLanguageIdentifier(from: languageIdentifier),
          !normalized.isEmpty else {
      return false
    }
    let supported = VisionOCRWorker.fastRecognitionLanguages
    return supported.contains { $0 == normalized || $0.hasPrefix(normalized + "-") }
  }

  /// Returns a detached 8-bit sRGB bitmap suitable for Vision OCR.
  /// Every crop receives an edge-sampled quiet margin so characters touching the selection
  /// boundary are never clipped, and tiny 1x strips are upscaled 2x with high-quality filtering.
  static func prepareForOCR(_ image: CGImage) -> CGImage {
    let srcW = image.width
    let srcH = image.height
    guard srcW > 2, srcH > 2 else { return image }

    let scale = srcH < upscaleTriggerHeight ? 2 : 1
    let scaledW = srcW * scale
    let scaledH = srcH * scale
    let margin: Int
    if srcW < tightCropTriggerWidth || srcH < tightCropTriggerHeight {
      margin = tightQuietMarginPixels
    } else if scaledW <= maxMarginSourceDimension && scaledH <= maxMarginSourceDimension {
      margin = standardQuietMarginPixels
    } else {
      margin = 0
    }

    let dstW = scaledW + margin * 2
    let dstH = scaledH + margin * 2
    let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()

    guard let context = CGContext(
      data: nil,
      width: dstW,
      height: dstH,
      bitsPerComponent: 8,
      bytesPerRow: 0,
      space: colorSpace,
      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ) else {
      return image
    }

    context.interpolationQuality = .high
    if margin > 0 {
      let bg = sampleCornerBackgroundColor(of: image, colorSpace: colorSpace)
      context.setFillColor(bg)
      context.fill(CGRect(x: 0, y: 0, width: dstW, height: dstH))
    }

    context.draw(image, in: CGRect(x: margin, y: margin, width: scaledW, height: scaledH))
    return context.makeImage() ?? image
  }

  /// Fast-recognition fallback used ONLY when `OCRService`'s `.accurate` pipeline throws an
  /// engine error AND `supportsFastFallback(for:)` confirms `.fast` supports the target language.
  static func fastFallbackRecognize(in image: CGImage) async -> String? {
    let config = VisionRecognitionConfiguration(
      usesLanguageCorrection: true,
      recognitionLanguages: ["en-US", "fr-FR", "de-DE", "es-ES", "pt-BR"],
      customWords: [],
      minimumTextHeight: 0.008,
      automaticallyDetectsLanguage: false,
      usesFastRecognition: true
    )

    var observations: [VisionTextObservation] = []

    #if arch(arm64)
      if let helperResult = try? await FastTextRecognitionHelperClient.recognizeText(
        in: image,
        configuration: config,
        timeout: 3
      ), !helperResult.isEmpty {
        observations = helperResult
      }
    #endif

    if observations.isEmpty,
       let inProcessResult = try? await VisionOCRWorker.recognizeText(in: image, configuration: config),
       !inProcessResult.isEmpty {
      observations = inProcessResult
    }

    guard !observations.isEmpty else { return nil }

    // Vision bounding boxes use normalized bottom-left origin: sort top-to-bottom, then left-to-right.
    let sorted = observations.sorted { lhs, rhs in
      let verticalDelta = abs(lhs.boundingBox.midY - rhs.boundingBox.midY)
      let rowTolerance = max(min(lhs.boundingBox.height, rhs.boundingBox.height) * 0.55, 0.015)
      if verticalDelta > rowTolerance {
        return lhs.boundingBox.midY > rhs.boundingBox.midY
      }
      return lhs.boundingBox.minX < rhs.boundingBox.minX
    }

    let text = sorted
      .compactMap { $0.candidates.first?.string.trimmingCharacters(in: .whitespacesAndNewlines) }
      .filter { !$0.isEmpty }
      .joined(separator: "\n")

    return text.isEmpty ? nil : text
  }

  /// Samples the 4 corner pixels of `image` and returns their average sRGB color so the quiet
  /// margin blends naturally into dark or light UI surfaces without introducing false borders.
  private static func sampleCornerBackgroundColor(of image: CGImage, colorSpace: CGColorSpace) -> CGColor {
    var pixel = [UInt8](repeating: 255, count: 4)
    guard let tinyCtx = CGContext(
      data: &pixel,
      width: 1,
      height: 1,
      bitsPerComponent: 8,
      bytesPerRow: 4,
      space: colorSpace,
      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ) else {
      return CGColor(colorSpace: colorSpace, components: [1, 1, 1, 1])!
    }

    let w = image.width
    let h = image.height
    let corners: [CGRect] = [
      CGRect(x: 0, y: 0, width: 1, height: 1),
      CGRect(x: max(w - 1, 0), y: 0, width: 1, height: 1),
      CGRect(x: 0, y: max(h - 1, 0), width: 1, height: 1),
      CGRect(x: max(w - 1, 0), y: max(h - 1, 0), width: 1, height: 1),
    ]

    var rSum: CGFloat = 0
    var gSum: CGFloat = 0
    var bSum: CGFloat = 0
    var samples: CGFloat = 0

    for rect in corners {
      if let sample = image.cropping(to: rect) {
        tinyCtx.clear(CGRect(x: 0, y: 0, width: 1, height: 1))
        tinyCtx.draw(sample, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        rSum += CGFloat(pixel[0]) / 255.0
        gSum += CGFloat(pixel[1]) / 255.0
        bSum += CGFloat(pixel[2]) / 255.0
        samples += 1
      }
    }

    guard samples > 0 else {
      return CGColor(colorSpace: colorSpace, components: [1, 1, 1, 1])!
    }
    return CGColor(
      colorSpace: colorSpace,
      components: [rSum / samples, gSum / samples, bSum / samples, 1.0]
    ) ?? CGColor(gray: 1.0, alpha: 1.0)
  }
}
