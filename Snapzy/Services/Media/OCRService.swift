//
//  OCRService.swift
//  Snapzy
//
//  Provides OCR text recognition using Vision framework
//

import AppKit
import CoreImage
import Vision

/// Errors that can occur during OCR processing
enum OCRError: LocalizedError {
  case imageConversionFailed
  case noTextFound
  case recognitionFailed(Error)
  /// The Vision engine could not run, so nothing is known about the image's text.
  case engineUnavailable(Error)

  var errorDescription: String? {
    switch self {
    case .imageConversionFailed:
      return L10n.OCR.imageConversionFailed
    case .noTextFound:
      return L10n.OCR.noTextFound
    case .recognitionFailed(let error):
      return L10n.OCR.recognitionFailed(error.localizedDescription)
    case .engineUnavailable:
      return L10n.OCR.engineUnavailable
    }
  }
}

/// Service for performing OCR text recognition on images
@MainActor
final class OCRService {

  static let shared = OCRService()

  private typealias OCRCandidate = (result: OCRResult, score: Float)

  private struct OCRPassSummary {
    var acceptedResult: OCRResult?
    var bestCandidate: OCRCandidate?
    var lastError: Error?
    /// Failure of the pass's first profile, which a later "no text" must not hide.
    var firstProfileFailure: Error?
    var engineFailure: Error?
  }

  /// State shared by every pass of one recognition call.
  private final class OCRRun {
    /// Set when the first Vision call ends, so a cold model load does not use up the
    /// recovery budget.
    var recoveryStartTime: TimeInterval?
    var imageWasNormalized = true
    var didRetryEngine = false
    /// Set once `.accurate` failed to load its model even after the retry: the rest of the
    /// run reads at `.fast`, which needs no Neural Engine model.
    var usesFastRecognition = false
    var accurateEngineFailure: Error?
    /// Set once the fast helper answered because `.accurate` was compiling.
    var usedFastHelper = false

    var levelDescription: String {
      usedFastHelper ? "fast-helper" : usesFastRecognition ? "fast" : "accurate"
    }
  }

  /// `@concurrent` keeps optimized builds from importing a macOS 15 runtime symbol (#725).
  typealias VisionRecognizer = @concurrent @Sendable (CGImage, VisionRecognitionConfiguration) async throws
    -> [VisionTextObservation]

  nonisolated struct Tuning {
    var engineRetryDelay: TimeInterval = 1.5
    /// Once recovery has run this long after the first Vision call, a usable candidate
    /// is returned instead of starting more passes.
    var recoveryTimeBudget: TimeInterval = 5
    /// Below this score a candidate is likely garbage (e.g. CJK read as Latin),
    /// so recovery continues regardless of the budget.
    var budgetMinimumScore: Float = 0.45
    /// An `.accurate` call still running after this is waiting on a model compile, and the
    /// fast helper reads the text instead. Warm `.accurate` on a dense full-display capture
    /// took about 0.85 s on an M1 Pro.
    var accurateDeadline: TimeInterval = 2
  }

  /// Only Apple silicon compiles `.accurate` for the Neural Engine. On Intel a slow
  /// `.accurate` run is just slow, and reading it at `.fast` would only lower quality.
  nonisolated static var defaultFastHelper: VisionRecognizer? {
    #if arch(arm64)
      return { try await FastTextRecognitionHelperClient.recognizeText(in: $0, configuration: $1, timeout: 3) }
    #else
      return nil
    #endif
  }

  private let modelResolver = OCRModelResolver()
  private let visionRecognizer: VisionRecognizer
  /// `.fast` recognition in another process; nil disables the stall escape.
  private let fastHelper: VisionRecognizer?
  private let stallMonitor: VisionAccurateStallMonitor
  private let tuning: Tuning
  private let clock: () -> TimeInterval

  init(
    visionRecognizer: @escaping VisionRecognizer = { try await VisionOCRWorker.recognizeText(in: $0, configuration: $1) },
    fastHelper: VisionRecognizer? = OCRService.defaultFastHelper,
    stallMonitor: VisionAccurateStallMonitor = .shared,
    tuning: Tuning = Tuning(),
    clock: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
  ) {
    self.visionRecognizer = visionRecognizer
    self.fastHelper = fastHelper
    self.stallMonitor = stallMonitor
    self.tuning = tuning
    self.clock = clock
  }

  // MARK: - Image Normalization

  /// ScreenCaptureKit images are sometimes backed by IOSurfaces or use color
  /// spaces that Vision cannot read directly, producing CRImageReaderError.
  /// Normalize to a standard sRGB bitmap (on the OCR work queue) before recognition.
  private func normalizedImageForVision(_ image: CGImage) async -> CGImage? {
    if let normalized = await OCRWorkQueue.run({ VisionOCRWorker.normalizedImageForVision(image) }) {
      return normalized
    }
    DiagnosticLogger.shared.log(
      .warning,
      .ocr,
      "OCR image normalization failed; using original image",
      context: ["width": "\(image.width)", "height": "\(image.height)"]
    )
    return nil
  }

  // MARK: - Engine Routing

  /// Route the request through the provider for the persisted model selection.
  /// Unavailable selections fall back to built-in Vision via `OCRModelResolver`.
  func recognize(_ request: OCRRequest) async throws -> OCRResult {
    let resolution = modelResolver.resolveStoredSelection()
    return try await resolution.provider.recognize(request)
  }

  // MARK: - Vision Pipeline

  /// Built-in Apple Vision recognition with profile/language recovery passes.
  /// Kept intact for `VisionOCRProvider`; other engines plug in via `OCRProvider`.
  func recognizeWithVision(_ request: OCRRequest) async throws -> OCRResult {
    try await recognizeWithVision(request, allowsGeometryChangingRecovery: true)
  }

  /// Text with positions for overlays (Annotate Auto Translate). Always Vision, because
  /// custom endpoints return no geometry. Inherits the OCR language, profiles and the
  /// contrast recovery pass; skips the vertical-CJK pass, whose normalized image has
  /// different geometry, so every returned box maps onto the source image.
  func recognizeLayout(_ request: OCRRequest) async throws -> OCRResult {
    try await recognizeWithVision(request, allowsGeometryChangingRecovery: false)
  }

  private func recognizeWithVision(
    _ request: OCRRequest,
    allowsGeometryChangingRecovery: Bool
  ) async throws -> OCRResult {
    // Vision rejects images this small with an error; there is nothing to read in them.
    guard request.image.width > 2, request.image.height > 2 else { throw OCRError.noTextFound }

    // A warm-up that has not started yet has nothing left to do: this call loads the models.
    OCRWarmUpService.shared.cancelPending()

    let run = OCRRun()
    let normalizedImage = await normalizedImageForVision(request.image)
    run.imageWasNormalized = normalizedImage != nil
    let request = OCRRequest(
      image: normalizedImage ?? request.image,
      preferredLanguageIdentifier: request.preferredLanguageIdentifier,
      contentType: request.contentType
    )

    let profile = VisionOCRProfile.resolve(for: request)
    let languageContext = request.preferredLanguageIdentifier ?? "auto"
    let primaryProfiles = uniqueProfiles([profile] + VisionOCRProfile.recoveryProfiles(for: request, primary: profile))
    let primaryPass = await runRecognitionPass(
      for: request,
      profiles: primaryProfiles,
      languageContext: languageContext,
      run: run,
      previousBest: nil
    )

    if let acceptedResult = primaryPass.acceptedResult {
      return await checkingInitialUmlaut(in: acceptedResult, request: request, profile: profile, run: run)
    }
    if let engineFailure = primaryPass.engineFailure {
      return try resultAfterEngineFailure(engineFailure, bestCandidate: primaryPass.bestCandidate)
    }

    var bestCandidate = primaryPass.bestCandidate
    var lastError = primaryPass.lastError

    let sourceImage = request.image
    if !isRecoveryBudgetSpent(run, bestCandidate: bestCandidate),
      let enhancedImage = await OCRWorkQueue.run({ VisionOCRWorker.makeContrastEnhancedImage(from: sourceImage) }) {
      let enhancedProfiles = uniqueProfiles(VisionOCRProfile.enhancedRecoveryProfiles(for: request, primary: profile))
      if !enhancedProfiles.isEmpty {
        let enhancedRequest = OCRRequest(
          image: enhancedImage,
          preferredLanguageIdentifier: request.preferredLanguageIdentifier,
          contentType: request.contentType
        )

        DiagnosticLogger.shared.log(
          .info,
          .ocr,
          "OCR contrast-enhanced recovery started",
          context: [
            "sourceProfile": profile.id,
            "profiles": enhancedProfiles.map(\.id).joined(separator: ",")
          ]
        )

        let enhancedPass = await runRecognitionPass(
          for: enhancedRequest,
          profiles: enhancedProfiles,
          languageContext: "\(languageContext)+contrast",
          run: run,
          previousBest: bestCandidate
        )

        bestCandidate = betterCandidate(bestCandidate, than: enhancedPass.bestCandidate)
        if let acceptedResult = enhancedPass.acceptedResult {
          return acceptedResult
        }
        if let engineFailure = enhancedPass.engineFailure {
          return try resultAfterEngineFailure(engineFailure, bestCandidate: bestCandidate)
        }
        lastError = enhancedPass.lastError ?? lastError
      }
    }

    if allowsGeometryChangingRecovery,
      request.contentType != .code,
      !isRecoveryBudgetSpent(run, bestCandidate: bestCandidate),
      let verticalImage = await OCRWorkQueue.run({ VerticalCJKTextNormalizer.normalizedImage(from: sourceImage) }) {
      let verticalRequest = OCRRequest(
        image: verticalImage,
        preferredLanguageIdentifier: request.preferredLanguageIdentifier,
        contentType: request.contentType
      )
      let verticalProfiles = uniqueProfiles(
        [profile]
          + VisionOCRProfile.recoveryProfiles(for: request, primary: profile)
          + VisionOCRProfile.enhancedRecoveryProfiles(for: request, primary: profile)
      )

      DiagnosticLogger.shared.log(
        .info,
        .ocr,
        "OCR vertical CJK recovery started",
        context: [
          "sourceProfile": profile.id,
          "sourceSize": "\(request.image.width)x\(request.image.height)",
          "normalizedSize": "\(verticalImage.width)x\(verticalImage.height)",
          "profiles": verticalProfiles.map(\.id).joined(separator: ",")
        ]
      )

      let verticalPass = await runRecognitionPass(
        for: verticalRequest,
        profiles: verticalProfiles,
        languageContext: "\(languageContext)+vertical-cjk",
        run: run,
        previousBest: bestCandidate
      )

      bestCandidate = betterCandidate(bestCandidate, than: verticalPass.bestCandidate)
      if let acceptedResult = verticalPass.acceptedResult {
        return acceptedResult
      }
      if let engineFailure = verticalPass.engineFailure {
        return try resultAfterEngineFailure(engineFailure, bestCandidate: bestCandidate)
      }
      lastError = verticalPass.lastError ?? lastError
    }

    if let bestCandidate {
      DiagnosticLogger.shared.log(
        .warning,
        .ocr,
        "OCR returning best available candidate",
        context: [
          "profile": bestCandidate.result.profileID,
          "confidence": String(format: "%.3f", bestCandidate.result.averageConfidence),
          "score": String(format: "%.3f", bestCandidate.score)
        ]
      )
      return bestCandidate.result
    }

    throw primaryPass.firstProfileFailure ?? lastError ?? OCRError.noTextFound
  }

  /// A candidate found before the engine broke is still worth returning; without one
  /// the caller must hear that recognition failed, never that there was no text.
  private func resultAfterEngineFailure(_ failure: Error, bestCandidate: OCRCandidate?) throws -> OCRResult {
    guard let bestCandidate else { throw OCRError.engineUnavailable(failure) }
    DiagnosticLogger.shared.log(
      .warning,
      .ocr,
      "OCR engine failed during recovery; returning best available candidate",
      context: ["profile": bestCandidate.result.profileID]
    )
    return bestCandidate.result
  }

  private func isRecoveryBudgetSpent(_ run: OCRRun, bestCandidate: OCRCandidate?) -> Bool {
    guard let bestCandidate, bestCandidate.score >= tuning.budgetMinimumScore,
      let recoveryStartTime = run.recoveryStartTime
    else { return false }
    return clock() - recoveryStartTime > tuning.recoveryTimeBudget
  }

  /// Recognize text from a CGImage
  /// - Parameter image: The image to extract text from
  /// - Returns: Recognized text joined by newlines
  func recognizeText(
    from image: CGImage,
    preferredLanguageIdentifier: String? = nil,
    contentType: OCRContentType = .interfaceText
  ) async throws -> String {
    let result = try await recognize(
      OCRRequest(
        image: image,
        preferredLanguageIdentifier: preferredLanguageIdentifier,
        contentType: contentType
      )
    )
    return result.text
  }

  /// Recognize text from an NSImage
  /// - Parameter image: The NSImage to extract text from
  /// - Returns: Recognized text joined by newlines
  func recognizeText(
    from image: NSImage,
    preferredLanguageIdentifier: String? = nil,
    contentType: OCRContentType = .interfaceText
  ) async throws -> String {
    guard let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
      DiagnosticLogger.shared.log(.error, .ocr, "NSImage to CGImage conversion failed")
      throw OCRError.imageConversionFailed
    }
    return try await recognizeText(
      from: cgImage,
      preferredLanguageIdentifier: preferredLanguageIdentifier,
      contentType: contentType
    )
  }

  // MARK: - Vision Runtime

  private func runRecognitionPass(
    for request: OCRRequest,
    profiles: [VisionOCRProfile],
    languageContext: String,
    run: OCRRun,
    previousBest: OCRCandidate?
  ) async -> OCRPassSummary {
    var summary = OCRPassSummary()

    for (index, profile) in profiles.enumerated() {
      let isFallback = index > 0

      // While `.accurate` compiles, a profile the fast helper cannot read would wait for it.
      if run.usedFastHelper, stallMonitor.isStalled, !Self.fastRecognitionReads(profile, request: request) {
        continue
      }

      if isFallback, isRecoveryBudgetSpent(run, bestCandidate: betterCandidate(previousBest, than: summary.bestCandidate)) {
        break
      }

      do {
        let result = try await recognize(
          request,
          using: profile,
          languageContext: languageContext,
          isFallback: isFallback,
          run: run
        )
        let qualityScore = score(result, from: profile, request: request)
        let candidate = (result: result, score: qualityScore)
        summary.bestCandidate = betterCandidate(summary.bestCandidate, than: candidate)

        if shouldAccept(result, from: profile, request: request, qualityScore: qualityScore) {
          summary.acceptedResult = result
          return summary
        }

        guard index < profiles.count - 1 else { continue }

        DiagnosticLogger.shared.log(
          .warning,
          .ocr,
          "OCR retrying with fallback profile after low-confidence result",
          context: [
            "profile": profile.id,
            "confidence": String(format: "%.3f", result.averageConfidence),
            "score": String(format: "%.3f", qualityScore)
          ]
        )
      } catch {
        summary.lastError = error
        if case OCRError.recognitionFailed(let underlying) = error {
          if OCREngineFailure.matches(underlying, imageWasNormalized: run.imageWasNormalized) {
            summary.engineFailure = underlying
            break
          }
          if index == 0 {
            summary.firstProfileFailure = error
          }
        }
        guard index < profiles.count - 1 else { break }

        DiagnosticLogger.shared.log(
          .warning,
          .ocr,
          "OCR retrying with fallback profile after failure",
          context: [
            "failedProfile": profile.id,
            "nextProfile": profiles[index + 1].id,
            "reason": error.localizedDescription
          ]
        )
      }
    }

    return summary
  }

  private func recognize(
    _ request: OCRRequest,
    using profile: VisionOCRProfile,
    languageContext: String,
    isFallback: Bool,
    run: OCRRun
  ) async throws -> OCRResult {
    DiagnosticLogger.shared.log(
      .info,
      .ocr,
      isFallback ? "OCR fallback started" : "OCR started",
      context: [
        "width": "\(request.image.width)",
        "height": "\(request.image.height)",
        "profile": profile.id,
        "language": languageContext,
        "contentType": request.contentType.rawValue
      ]
    )

    // Vision runs on the OCR work queue; only the cheap line ranking and
    // formatting below happens back on the main actor.
    let observations: [VisionTextObservation]
    do {
      observations = try await observeText(in: request, using: profile, run: run)
    } catch {
      throw OCRError.recognitionFailed(error)
    }

    let lines = observations.compactMap { observation -> OCRTextLine? in
      guard let candidate = bestTextCandidate(from: observation.candidates, request: request) else { return nil }
      return OCRTextLine(
        text: candidate.string,
        confidence: candidate.confidence,
        boundingBox: observation.boundingBox
      )
    }

    guard !lines.isEmpty else {
      DiagnosticLogger.shared.log(.warning, .ocr, "OCR completed: no text found", context: ["profile": profile.id])
      throw OCRError.noTextFound
    }

    let orderedLines = sortLinesForReadingOrder(lines)
    let resultText = formatText(from: orderedLines, request: request)
    let averageConfidence = orderedLines.map(\.confidence).reduce(0, +) / Float(orderedLines.count)
    let result = OCRResult(
      engine: .vision,
      profileID: profile.id,
      text: resultText,
      lines: orderedLines,
      averageConfidence: averageConfidence
    )

    DiagnosticLogger.shared.log(
      .info,
      .ocr,
      "OCR completed",
      context: [
        "profile": profile.id,
        "lines": "\(lines.count)",
        "chars": "\(resultText.count)",
        "level": run.levelDescription,
        "confidence": String(format: "%.3f", averageConfidence)
      ]
    )
    return result
  }

  /// One Vision call, retried once per recognition call when the engine itself fails.
  /// If `.accurate` still cannot load its model, the run continues at `.fast` for
  /// languages `.fast` reads (#842: E5RT Code 13 surfaced as a failed capture).
  ///
  /// `.fast` is no escape from a cold model compile: in the same process it queues
  /// behind the stuck `.accurate` call (measured 50 s on macOS 27.2.1). It only helps
  /// once `.accurate` has returned with an error.
  private func observeText(
    in request: OCRRequest,
    using profile: VisionOCRProfile,
    run: OCRRun
  ) async throws -> [VisionTextObservation] {
    if run.usesFastRecognition {
      guard Self.fastRecognitionReads(profile, request: request) else {
        throw run.accurateEngineFailure ?? OCRError.noTextFound
      }
      return try await visionRecognizer(request.image, profile.recognitionConfiguration.fastFallback)
    }

    let startTime = clock()

    do {
      let observations = try await accurateObservations(in: request, using: profile, run: run)
      run.recoveryStartTime = run.recoveryStartTime ?? clock()
      logIfSlow(since: startTime, profile: profile)
      return observations
    } catch {
      var context = OCRDiagnostics.runtimeContext()
      context.merge(OCRDiagnostics.errorContext(error)) { _, new in new }
      context["profile"] = profile.id
      context["durationMs"] = String(format: "%.1f", (clock() - startTime) * 1000)
      DiagnosticLogger.shared.logError(.ocr, error, "OCR handler failed", context: context)

      run.recoveryStartTime = run.recoveryStartTime ?? clock()

      guard OCREngineFailure.matches(error, imageWasNormalized: run.imageWasNormalized) else {
        throw error
      }

      if !run.didRetryEngine {
        run.didRetryEngine = true
        DiagnosticLogger.shared.log(.warning, .ocr, "OCR engine failed; retrying once", context: ["profile": profile.id])
        try? await Task.sleep(nanoseconds: UInt64(tuning.engineRetryDelay * 1_000_000_000))
        // A cancelled caller ends on the engine error, which also stops the fallbacks.
        guard !Task.isCancelled else { throw error }
        return try await observeText(in: request, using: profile, run: run)
      }

      // Text `.fast` cannot read (CJK, Vietnamese diacritics, ...) must not be copied
      // degraded; the caller reports the engine failure instead.
      guard !Task.isCancelled, Self.fastRecognitionReads(profile, request: request) else { throw error }
      DiagnosticLogger.shared.log(
        .warning,
        .ocr,
        "OCR engine failed again; falling back to fast recognition",
        context: ["profile": profile.id]
      )
      run.usesFastRecognition = true
      run.accurateEngineFailure = error
      return try await observeText(in: request, using: profile, run: run)
    }
  }

  /// `.accurate`, unless it is waiting on a model compile: past `accurateDeadline`, or while
  /// an earlier call is still stalled, the fast helper reads Latin-script text instead.
  /// Other languages, and a helper that fails or reads nothing, wait for `.accurate`.
  private func accurateObservations(
    in request: OCRRequest,
    using profile: VisionOCRProfile,
    run: OCRRun
  ) async throws -> [VisionTextObservation] {
    let image = request.image
    let configuration = profile.recognitionConfiguration
    let recognizer = visionRecognizer
    guard let fastHelper, Self.fastRecognitionReads(profile, request: request) else {
      return try await recognizer(image, configuration)
    }

    if stallMonitor.isStalled,
      let observations = await helperObservations(fastHelper, request: request, profile: profile, run: run, reason: "stalled") {
      return observations
    }

    let accurateTask = Task { try await recognizer(image, configuration) }
    if let result = await stallMonitor.result(of: accurateTask, within: tuning.accurateDeadline) {
      return try result.get()
    }
    if let observations = await helperObservations(fastHelper, request: request, profile: profile, run: run, reason: "deadline") {
      return observations
    }
    return try await accurateTask.value
  }

  private func helperObservations(
    _ fastHelper: VisionRecognizer,
    request: OCRRequest,
    profile: VisionOCRProfile,
    run: OCRRun,
    reason: String
  ) async -> [VisionTextObservation]? {
    let startTime = clock()
    do {
      let observations = try await fastHelper(request.image, profile.recognitionConfiguration.fastFallback)
      let context = [
        "profile": profile.id,
        "reason": reason,
        "lines": "\(observations.count)",
        "durationMs": String(format: "%.1f", (clock() - startTime) * 1000),
      ]
      guard !observations.isEmpty else {
        DiagnosticLogger.shared.log(.info, .ocr, "OCR fast helper read nothing; waiting for accurate", context: context)
        return nil
      }
      run.usedFastHelper = true
      DiagnosticLogger.shared.log(.info, .ocr, "OCR read by fast helper while accurate model compiles", context: context)
      return observations
    } catch {
      var context = OCRDiagnostics.errorContext(error)
      context["profile"] = profile.id
      context["reason"] = reason
      DiagnosticLogger.shared.log(.warning, .ocr, "OCR fast helper failed; waiting for accurate", context: context)
      return nil
    }
  }

  /// Whether `.fast` reads every language the profile asks for. A profile that only
  /// auto-detects is judged by the OCR language.
  private static func fastRecognitionReads(_ profile: VisionOCRProfile, request: OCRRequest) -> Bool {
    let languages = profile.recognitionLanguages.isEmpty
      ? [AppLanguageManager.normalizedLanguageIdentifier(from: request.preferredLanguageIdentifier)].compactMap { $0 }
      : profile.recognitionLanguages
    guard !languages.isEmpty else { return false }
    let supported = VisionOCRWorker.fastRecognitionLanguages
    return languages.allSatisfy { language in
      supported.contains { $0 == language || $0.hasPrefix(language + "-") }
    }
  }

  private func logIfSlow(since startTime: TimeInterval, profile: VisionOCRProfile) {
    let duration = clock() - startTime
    guard duration >= OCRDiagnostics.slowRecognitionThreshold else { return }
    var context = OCRDiagnostics.runtimeContext()
    context["profile"] = profile.id
    context["durationMs"] = String(format: "%.1f", duration * 1000)
    DiagnosticLogger.shared.log(.warning, .ocr, "OCR recognition slow", context: context)
  }

  /// Vision can be certain about the letters of a German label and still omit both
  /// dots over its initial capital, even in all five candidates. For a single word,
  /// ask the independent fast model to confirm just that mark on the same pixels.
  private func checkingInitialUmlaut(
    in result: OCRResult,
    request: OCRRequest,
    profile: VisionOCRProfile,
    run: OCRRun
  ) async -> OCRResult {
    guard request.contentType == .interfaceText,
          AppLanguageManager.normalizedLanguageIdentifier(from: request.preferredLanguageIdentifier) == "de",
          result.profileID == profile.id, !run.usesFastRecognition, !run.usedFastHelper,
          result.lines.count == 1, let line = result.lines.first,
          line.text == result.text, let initial = line.text.first,
          let umlaut = ["A": "Ä", "O": "Ö", "U": "Ü"][String(initial)],
          line.text.count > 1, line.text.dropFirst().allSatisfy(\.isLowercase) else { return result }

    // Bound the extra work to small captures. Never retry a failed corroboration.
    guard request.image.height <= 1_048_576 / request.image.width,
          Self.fastRecognitionReads(profile, request: request), !Task.isCancelled,
          let observations = try? await visionRecognizer(request.image, profile.recognitionConfiguration.fastFallback),
          observations.count == 1, let observation = observations.first,
          observation.boundingBox.contains(CGPoint(x: line.boundingBox.midX, y: line.boundingBox.midY)),
          let candidate = observation.candidates.first, candidate.confidence >= 0.5,
          candidate.string == umlaut + line.text.dropFirst() else {
      return result
    }

    let confidence = min(line.confidence, candidate.confidence)
    return OCRResult(
      engine: result.engine,
      profileID: result.profileID,
      text: candidate.string,
      lines: [OCRTextLine(text: candidate.string, confidence: confidence, boundingBox: line.boundingBox)],
      averageConfidence: confidence
    )
  }

  private func bestTextCandidate(
    from candidates: [VisionTextCandidate],
    request: OCRRequest
  ) -> VisionTextCandidate? {
    guard let topCandidate = candidates.first else { return nil }
    let preferredLanguage = AppLanguageManager.normalizedLanguageIdentifier(from: request.preferredLanguageIdentifier)

    guard shouldPreferDiacriticCandidates(for: preferredLanguage) else {
      return topCandidate
    }

    return candidates
      .filter { isViableDiacriticAlternative($0, topCandidate: topCandidate) }
      .max {
        languageCandidateScore($0, preferredLanguage: preferredLanguage)
          < languageCandidateScore($1, preferredLanguage: preferredLanguage)
      }
      ?? topCandidate
  }

  private func shouldPreferDiacriticCandidates(for languageIdentifier: String?) -> Bool {
    switch languageIdentifier {
    case "vi", "es", "fr", "de":
      return true
    default:
      return false
    }
  }

  private func isViableDiacriticAlternative(_ candidate: VisionTextCandidate, topCandidate: VisionTextCandidate) -> Bool {
    guard candidate.confidence >= topCandidate.confidence - 0.28 else { return false }

    let candidateText = candidate.string.trimmingCharacters(in: .whitespacesAndNewlines)
    let topText = topCandidate.string.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !candidateText.isEmpty, !topText.isEmpty else { return false }

    if candidateText == topText {
      return true
    }

    let foldedCandidate = foldedForDiacriticComparison(candidateText)
    let foldedTop = foldedForDiacriticComparison(topText)
    guard foldedCandidate == foldedTop else { return false }

    return diacriticMarkCount(in: candidateText) >= diacriticMarkCount(in: topText)
  }

  private func languageCandidateScore(_ candidate: VisionTextCandidate, preferredLanguage: String?) -> Float {
    var score = candidate.confidence
    let text = candidate.string

    if shouldPreferDiacriticCandidates(for: preferredLanguage) {
      score += min(Float(diacriticMarkCount(in: text)) * 0.025, 0.18)
    }

    if preferredLanguage == "vi", containsVietnameseToneOrVowelMark(in: text) {
      score += 0.08
    }

    return score
  }

  private func foldedForDiacriticComparison(_ text: String) -> String {
    text
      .folding(
        options: [.diacriticInsensitive, .caseInsensitive, .widthInsensitive],
        locale: Locale(identifier: "en_US_POSIX")
      )
      .filter { !$0.isWhitespace }
  }

  private func diacriticMarkCount(in text: String) -> Int {
    text.decomposedStringWithCanonicalMapping.unicodeScalars.reduce(into: 0) { count, scalar in
      if CharacterSet.nonBaseCharacters.contains(scalar) {
        count += 1
      }
    }
  }

  private func containsVietnameseToneOrVowelMark(in text: String) -> Bool {
    text.range(
      of: "[ăâđêôơưĂÂĐÊÔƠƯàáảãạằắẳẵặầấẩẫậèéẻẽẹềếểễệìíỉĩịòóỏõọồốổỗộờớởỡợùúủũụừứửữựỳýỷỹỵ]",
      options: .regularExpression
    ) != nil
  }

  private func shouldAccept(
    _ result: OCRResult,
    from profile: VisionOCRProfile,
    request: OCRRequest,
    qualityScore: Float
  ) -> Bool {
    let trimmedText = result.text.trimmingCharacters(in: .whitespacesAndNewlines)
    if trimmedText.isEmpty {
      return false
    }

    if meaningfulCharacterCount(in: trimmedText) == 0 {
      return false
    }

    if request.contentType == .code {
      return result.averageConfidence >= profile.minimumAcceptableConfidence
    }

    return qualityScore >= profile.minimumAcceptableConfidence
  }

  private func score(_ result: OCRResult, from profile: VisionOCRProfile, request: OCRRequest) -> Float {
    let trimmedText = result.text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmedText.isEmpty else { return 0 }

    let meaningfulCharacters = meaningfulCharacterCount(in: trimmedText)
    let cjkCharacters = cjkCharacterCount(in: trimmedText)
    let lineCount = max(result.lines.count, 1)
    let averageLineLength = Float(meaningfulCharacters) / Float(lineCount)
    let preferredLanguage = AppLanguageManager.normalizedLanguageIdentifier(from: request.preferredLanguageIdentifier)

    var qualityScore = result.averageConfidence

    switch meaningfulCharacters {
    case 24...:
      qualityScore += 0.18
    case 12...:
      qualityScore += 0.10
    case 4...:
      qualityScore += 0.04
    default:
      qualityScore -= 0.06
    }

    if averageLineLength >= 10 {
      qualityScore += 0.06
    } else if averageLineLength < 1.5 {
      qualityScore -= 0.08
    }

    if cjkCharacters > 0 {
      qualityScore += 0.05
    }

    if profile.prefersCJKContent {
      qualityScore += cjkCharacters > 0 ? 0.08 : -0.12
    }

    if let preferredLanguage, isCJKLanguage(preferredLanguage) {
      if containsExpectedScript(for: preferredLanguage, in: trimmedText) {
        qualityScore += 0.12
      } else if cjkCharacters == 0 {
        qualityScore -= 0.10
      }
    }

    return qualityScore
  }

  private func uniqueProfiles(_ profiles: [VisionOCRProfile]) -> [VisionOCRProfile] {
    var seenIDs = Set<String>()
    return profiles.filter { profile in
      seenIDs.insert(profile.id).inserted
    }
  }

  private func betterCandidate(_ lhs: OCRCandidate?, than rhs: OCRCandidate?) -> OCRCandidate? {
    switch (lhs, rhs) {
    case (nil, nil):
      return nil
    case let (candidate?, nil), let (nil, candidate?):
      return candidate
    case let (lhs?, rhs?):
      return lhs.score >= rhs.score ? lhs : rhs
    }
  }

  private func sortLinesForReadingOrder(_ lines: [OCRTextLine]) -> [OCRTextLine] {
    lines.sorted { lhs, rhs in
      let verticalDelta = abs(lhs.boundingBox.midY - rhs.boundingBox.midY)
      let rowTolerance = max(lhs.boundingBox.height, rhs.boundingBox.height) * 0.6
      if verticalDelta > rowTolerance {
        return lhs.boundingBox.maxY > rhs.boundingBox.maxY
      }
      return lhs.boundingBox.minX < rhs.boundingBox.minX
    }
  }

  private func formatText(from lines: [OCRTextLine], request: OCRRequest) -> String {
    let preferredLanguage = AppLanguageManager.normalizedLanguageIdentifier(from: request.preferredLanguageIdentifier)
    let formatter = OCRTextLayoutFormatter(
      imageSize: CGSize(width: request.image.width, height: request.image.height),
      prefersCJK: preferredLanguage.map(isCJKLanguage) ?? false
    )
    return formatter.format(lines)
  }

  private func meaningfulCharacterCount(in text: String) -> Int {
    text.unicodeScalars.reduce(into: 0) { count, scalar in
      guard !CharacterSet.whitespacesAndNewlines.contains(scalar) else { return }
      if CharacterSet.alphanumerics.contains(scalar) || isCJKScalar(scalar) || isKanaScalar(scalar) || isHangulScalar(scalar) {
        count += 1
      }
    }
  }

  private func cjkCharacterCount(in text: String) -> Int {
    text.unicodeScalars.reduce(into: 0) { count, scalar in
      if isCJKScalar(scalar) || isKanaScalar(scalar) || isHangulScalar(scalar) {
        count += 1
      }
    }
  }

  private func containsExpectedScript(for languageIdentifier: String, in text: String) -> Bool {
    text.unicodeScalars.contains { scalar in
      switch languageIdentifier {
      case "ja":
        return isCJKScalar(scalar) || isKanaScalar(scalar)
      case "ko":
        return isHangulScalar(scalar)
      case "zh-Hans", "zh-Hant":
        return isCJKScalar(scalar)
      default:
        return true
      }
    }
  }

  private func isCJKLanguage(_ languageIdentifier: String) -> Bool {
    switch languageIdentifier {
    case "ja", "ko", "zh-Hans", "zh-Hant":
      return true
    default:
      return false
    }
  }

  private func isCJKScalar(_ scalar: Unicode.Scalar) -> Bool {
    switch scalar.value {
    case 0x3400...0x4DBF, 0x4E00...0x9FFF, 0xF900...0xFAFF:
      return true
    default:
      return false
    }
  }

  private func isKanaScalar(_ scalar: Unicode.Scalar) -> Bool {
    switch scalar.value {
    case 0x3040...0x309F, 0x30A0...0x30FF:
      return true
    default:
      return false
    }
  }

  private func isHangulScalar(_ scalar: Unicode.Scalar) -> Bool {
    switch scalar.value {
    case 0x1100...0x11FF, 0x3130...0x318F, 0xAC00...0xD7AF:
      return true
    default:
      return false
    }
  }
}
