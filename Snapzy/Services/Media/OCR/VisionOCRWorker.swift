//
//  VisionOCRWorker.swift
//  Snapzy
//
//  Off-main execution for the CPU-heavy parts of OCR: bitmap normalization,
//  Core Image filtering, and synchronous Vision requests.
//

import CoreGraphics
import CoreImage
import Foundation
import Vision

/// Dedicated GCD queue for blocking image/Vision work.
///
/// `VNImageRequestHandler.perform` is synchronous and can take hundreds of
/// milliseconds per pass (accurate recognition, several fallback profiles). Running it on
/// the main actor froze the UI; running it inside a Swift Task would pin a
/// cooperative-pool thread. A separate queue keeps both free.
nonisolated enum OCRWorkQueue {
  private static let queue = DispatchQueue(
    label: "com.snapzy.ocr.work",
    qos: .userInitiated,
    attributes: .concurrent
  )

  /// `qos` below the queue's own (e.g. `.utility` for the launch warm-up) runs that block
  /// at the lower priority; `.unspecified` keeps the queue's `.userInitiated`.
  static func run<T: Sendable>(
    qos: DispatchQoS = .unspecified,
    _ work: @escaping @Sendable () throws -> T
  ) async throws -> T {
    try await withCheckedThrowingContinuation { continuation in
      queue.async(qos: qos, flags: flags(for: qos)) {
        continuation.resume(with: Result { try work() })
      }
    }
  }

  static func run<T: Sendable>(
    qos: DispatchQoS = .unspecified,
    _ work: @escaping @Sendable () -> T
  ) async -> T {
    await withCheckedContinuation { continuation in
      queue.async(qos: qos, flags: flags(for: qos)) {
        continuation.resume(returning: work())
      }
    }
  }

  private static func flags(for qos: DispatchQoS) -> DispatchWorkItemFlags {
    qos == .unspecified ? [] : .enforceQoS
  }
}

/// Sendable snapshot of a `VisionOCRProfile`'s request settings.
nonisolated struct VisionRecognitionConfiguration: Sendable {
  let usesLanguageCorrection: Bool
  let recognitionLanguages: [String]
  let customWords: [String]
  let minimumTextHeight: Float?
  let automaticallyDetectsLanguage: Bool
  /// `.fast` needs no Neural Engine model compile, so it answers in well under a second
  /// even when `.accurate` is stuck compiling or cannot load its model. It reads fewer
  /// languages and is less accurate, so it is only a fallback.
  var usesFastRecognition = false

  /// The same settings at `.fast` level.
  var fastFallback: VisionRecognitionConfiguration {
    var configuration = self
    configuration.usesFastRecognition = true
    return configuration
  }

  /// Limit the change to 4K-sized captures in either orientation. Smaller
  /// images, including warm-up, and the fast fallback stay on the legacy path.
  func prefersSwiftRequest(width: Int, height: Int) -> Bool {
    !usesFastRecognition && width * height >= 3840 * 2160
  }

  func configure(_ request: VNRecognizeTextRequest) {
    request.recognitionLevel = usesFastRecognition ? .fast : .accurate
    request.usesLanguageCorrection = usesLanguageCorrection
    if !recognitionLanguages.isEmpty {
      // `.fast` rejects languages it cannot read (e.g. CJK); keep the ones it can.
      var languages = recognitionLanguages
      if usesFastRecognition {
        let supported = Set((try? request.supportedRecognitionLanguages()) ?? [])
        languages = languages.filter(supported.contains)
      }
      if !languages.isEmpty {
        request.recognitionLanguages = languages
      }
    }
    if !customWords.isEmpty {
      request.customWords = customWords
    }
    if let minimumTextHeight {
      request.minimumTextHeight = minimumTextHeight
    }
    if #available(macOS 13.0, *) {
      request.automaticallyDetectsLanguage = automaticallyDetectsLanguage
    }
  }
}

/// One recognized text candidate, detached from Vision's observation objects.
nonisolated struct VisionTextCandidate: Sendable {
  let string: String
  let confidence: Float
}

/// One recognized line with its top candidates (best first).
nonisolated struct VisionTextObservation: Sendable {
  let candidates: [VisionTextCandidate]
  let boundingBox: CGRect
}

nonisolated enum VisionOCRWorker {
  private static let ciContext = CIContext(options: [.cacheIntermediates: false])

  /// Languages `.fast` recognition reads (en, fr, de, es, pt, it on macOS 27). Asking
  /// costs no model load.
  static let fastRecognitionLanguages: [String] = {
    let request = VNRecognizeTextRequest()
    request.recognitionLevel = .fast
    return (try? request.supportedRecognitionLanguages()) ?? []
  }()

  /// The legacy request can drop whole rows of dense text at 4K (#847), even
  /// when the remaining lines score high enough to skip language recovery.
  static func recognizeText(
    in image: CGImage,
    configuration: VisionRecognitionConfiguration,
    qos: DispatchQoS = .unspecified
  ) async throws -> [VisionTextObservation] {
    if #available(macOS 15, *), configuration.prefersSwiftRequest(width: image.width, height: image.height) {
      do {
        return try await recognizeLargeImage(image, configuration: configuration)
      } catch {
        // Leave cancellation and model failures to the caller. For request-specific
        // errors fall back to the same Vision request used on older systems.
        if Task.isCancelled || error is CancellationError || OCREngineFailure.matches(error) { throw error }
      }
    }

    return try await OCRWorkQueue.run(qos: qos) {
      let request = VNRecognizeTextRequest()
      configuration.configure(request)
      let handler = VNImageRequestHandler(cgImage: image, options: [:])
      try handler.perform([request])
      return (request.results ?? []).map { observation in
        VisionTextObservation(
          candidates: observation.topCandidates(5).map {
            VisionTextCandidate(string: $0.string, confidence: $0.confidence)
          },
          boundingBox: observation.boundingBox
        )
      }
    }
  }

  @available(macOS 15, *)
  private static func recognizeLargeImage(
    _ image: CGImage, configuration: VisionRecognitionConfiguration
  ) async throws -> [VisionTextObservation] {
    var request = RecognizeTextRequest()
    request.recognitionLevel = .accurate
    request.usesLanguageCorrection = configuration.usesLanguageCorrection
    request.automaticallyDetectsLanguage = configuration.automaticallyDetectsLanguage
    request.customWords = configuration.customWords
    if !configuration.recognitionLanguages.isEmpty {
      request.recognitionLanguages = configuration.recognitionLanguages.map { Locale.Language(identifier: $0) }
    }
    if let minimumTextHeight = configuration.minimumTextHeight {
      request.minimumTextHeightFraction = minimumTextHeight
    }

    let observations = try await request.perform(on: image)
    return observations.map { observation in
      VisionTextObservation(
        candidates: observation.topCandidates(5).map {
          VisionTextCandidate(string: $0.string, confidence: $0.confidence)
        },
        boundingBox: observation.boundingBox.cgRect
      )
    }
  }

  /// Draw the image into a standard sRGB bitmap so Vision can read it.
  /// Fixes `TextRecognition.CRImageReaderError` on IOSurface-backed images from
  /// `SCScreenshotManager`. Returns nil when normalization is not possible.
  static func normalizedImageForVision(_ image: CGImage) -> CGImage? {
    let width = image.width
    let height = image.height
    let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? image.colorSpace ?? CGColorSpaceCreateDeviceRGB()

    guard let context = CGContext(
      data: nil,
      width: width,
      height: height,
      bitsPerComponent: 8,
      bytesPerRow: 0,
      space: colorSpace,
      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ) else {
      return nil
    }

    context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
    return context.makeImage()
  }

  static func makeContrastEnhancedImage(from image: CGImage) -> CGImage? {
    let ciImage = CIImage(cgImage: image)

    guard
      let colorControls = CIFilter(name: "CIColorControls"),
      let sharpen = CIFilter(name: "CISharpenLuminance")
    else {
      return nil
    }

    colorControls.setValue(ciImage, forKey: kCIInputImageKey)
    colorControls.setValue(0, forKey: kCIInputSaturationKey)
    colorControls.setValue(1.32, forKey: kCIInputContrastKey)
    colorControls.setValue(0.02, forKey: kCIInputBrightnessKey)

    guard let normalizedImage = colorControls.outputImage?.cropped(to: ciImage.extent) else {
      return nil
    }

    sharpen.setValue(normalizedImage, forKey: kCIInputImageKey)
    sharpen.setValue(0.45, forKey: kCIInputSharpnessKey)

    guard let outputImage = sharpen.outputImage?.cropped(to: ciImage.extent) else {
      return nil
    }

    return ciContext.createCGImage(outputImage, from: ciImage.extent)
  }
}
