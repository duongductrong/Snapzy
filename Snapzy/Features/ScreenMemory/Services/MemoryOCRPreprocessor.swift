//
//  MemoryOCRPreprocessor.swift
//  Snapzy
//
//  Off-main OCR crop normalization (detached sRGB bitmap, quiet edge margin
//  for tight single-line crops, and 2x upscale for tiny 1x UI strips) plus
//  fast-level fallback when Vision `.accurate` fails with an engine error.
//

import CoreGraphics
import Foundation
import Vision

nonisolated enum MemoryOCRPreprocessor {
  /// Minimum pixel dimensions below which a tight text crop benefits from a quiet border.
  private static let paddingTriggerWidth = 220
  private static let paddingTriggerHeight = 140
  private static let quietMarginPixels = 24
  /// Single-line 1x UI crops shorter than this are upscaled 2x for cleaner glyph detection.
  private static let upscaleTriggerHeight = 56

  /// Returns a detached 8-bit sRGB bitmap suitable for Vision OCR.
  /// Tight crops get an edge-sampled quiet margin so glyphs never touch pixel boundaries,
  /// and tiny 1x height strips are upscaled 2x with high-quality interpolation.
  static func prepareForOCR(_ image: CGImage) -> CGImage {
    let srcW = image.width
    let srcH = image.height
    guard srcW > 2, srcH > 2 else { return image }

    let scale = srcH < upscaleTriggerHeight ? 2 : 1
    let scaledW = srcW * scale
    let scaledH = srcH * scale
    let needsMargin = srcW < paddingTriggerWidth || srcH < paddingTriggerHeight
    let margin = needsMargin ? quietMarginPixels : 0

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

  /// Fast-recognition fallback used only when `OCRService`'s `.accurate` pipeline throws an
  /// engine error (for example macOS Vision `CRImageReaderError` / E5RT failures on locales
  /// where `OCRService` intentionally skips `.fast` auto-fallback).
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
