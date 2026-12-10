//
//  FastTextRecognitionHelper.swift
//  snapzy
//
//  Private mode of the embedded helper, used by Snapzy.app itself (not a CLI command):
//  `snapzy __fast-text-recognition '<settings json>'` reads raw RGBA pixels on stdin
//  and prints `.fast` Vision text observations as JSON.
//
//  While macOS compiles Vision's `.accurate` model for the Neural Engine (tens of seconds
//  after an OS update), every text request in the app's process queues behind it, `.fast`
//  included. A separate process is not blocked, and `.fast` needs no compiled model.
//

import CoreGraphics
import Foundation
import Vision

enum FastTextRecognitionHelper {
  static let argument = "__fast-text-recognition"

  /// Must match `FastTextRecognitionHelperClient.Settings` in the app.
  private struct Settings: Decodable {
    let width: Int
    let height: Int
    let languages: [String]
    let usesLanguageCorrection: Bool
    let customWords: [String]
    let minimumTextHeight: Float?
  }

  /// Must match `FastTextRecognitionHelperClient.Observation` in the app.
  private struct Observation: Encodable {
    struct Candidate: Encodable {
      let string: String
      let confidence: Float
    }

    let candidates: [Candidate]
    let x: Double
    let y: Double
    let width: Double
    let height: Double
  }

  /// Returns the process exit status.
  static func run(settingsJSON: String) -> Int32 {
    guard let settings = try? JSONDecoder().decode(Settings.self, from: Data(settingsJSON.utf8)) else {
      return fail("invalid settings")
    }
    let pixels = FileHandle.standardInput.readDataToEndOfFile()
    let bytesPerRow = settings.width * 4
    guard
      settings.width > 0, settings.height > 0,
      pixels.count == bytesPerRow * settings.height,
      let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
      let provider = CGDataProvider(data: pixels as CFData),
      let image = CGImage(
        width: settings.width,
        height: settings.height,
        bitsPerComponent: 8,
        bitsPerPixel: 32,
        bytesPerRow: bytesPerRow,
        space: colorSpace,
        bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
        provider: provider,
        decode: nil,
        shouldInterpolate: false,
        intent: .defaultIntent
      )
    else {
      return fail("invalid image")
    }

    let request = VNRecognizeTextRequest()
    request.recognitionLevel = .fast
    request.usesLanguageCorrection = settings.usesLanguageCorrection
    let supported = Set((try? request.supportedRecognitionLanguages()) ?? [])
    let languages = settings.languages.filter(supported.contains)
    if !languages.isEmpty {
      request.recognitionLanguages = languages
    }
    if !settings.customWords.isEmpty {
      request.customWords = settings.customWords
    }
    if let minimumTextHeight = settings.minimumTextHeight {
      request.minimumTextHeight = minimumTextHeight
    }

    do {
      try VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
    } catch {
      return fail("recognition failed: \(error.localizedDescription)")
    }

    let observations = (request.results ?? []).map { observation in
      Observation(
        candidates: observation.topCandidates(5).map { .init(string: $0.string, confidence: $0.confidence) },
        x: observation.boundingBox.origin.x,
        y: observation.boundingBox.origin.y,
        width: observation.boundingBox.width,
        height: observation.boundingBox.height
      )
    }
    guard let output = try? JSONEncoder().encode(observations) else {
      return fail("encoding failed")
    }
    FileHandle.standardOutput.write(output)
    return 0
  }

  private static func fail(_ message: String) -> Int32 {
    FileHandle.standardError.write(Data("\(argument): \(message)\n".utf8))
    return 1
  }
}
