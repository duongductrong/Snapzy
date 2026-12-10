//
//  FastTextRecognitionHelperClient.swift
//  Snapzy
//
//  Runs `.fast` text recognition in the embedded `snapzy` helper process.
//

import CoreGraphics
import Foundation

/// While Vision's `.accurate` model is compiling for the Neural Engine, every text request
/// in Snapzy's process queues behind it, `.fast` included (50 s measured on macOS 27.2.1).
/// The embedded helper (`Contents/Helpers/snapzy`) is another process, so it is not
/// blocked, and `.fast` needs no compiled model: it answers in about 0.1 s.
nonisolated enum FastTextRecognitionHelperClient {
  /// Must match `FastTextRecognitionHelper` in the SnapzyCLI target.
  static let argument = "__fast-text-recognition"

  private struct Settings: Encodable {
    let width: Int
    let height: Int
    let languages: [String]
    let usesLanguageCorrection: Bool
    let customWords: [String]
    let minimumTextHeight: Float?
  }

  private struct Observation: Decodable {
    struct Candidate: Decodable {
      let string: String
      let confidence: Float
    }

    let candidates: [Candidate]
    let x: Double
    let y: Double
    let width: Double
    let height: Double
  }

  enum HelperError: Error {
    case unavailable
    case invalidImage
    case timedOut
    case failed(status: Int32, message: String)
  }

  static var executableURL: URL? {
    let url = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/snapzy")
    return FileManager.default.isExecutableFile(atPath: url.path) ? url : nil
  }

  /// Recognizes text at `.fast` in the helper. The helper is killed after `timeout`.
  static func recognizeText(
    in image: CGImage,
    configuration: VisionRecognitionConfiguration,
    timeout: TimeInterval
  ) async throws -> [VisionTextObservation] {
    guard let executableURL else { throw HelperError.unavailable }
    return try await OCRWorkQueue.run {
      try run(executableURL: executableURL, image: image, configuration: configuration, timeout: timeout)
    }
  }

  /// Blocking; internal for tests.
  static func run(
    executableURL: URL,
    image: CGImage,
    configuration: VisionRecognitionConfiguration,
    timeout: TimeInterval
  ) throws -> [VisionTextObservation] {
    guard let pixels = rgbaPixels(of: image) else { throw HelperError.invalidImage }
    let settings = Settings(
      width: image.width,
      height: image.height,
      languages: configuration.recognitionLanguages,
      usesLanguageCorrection: configuration.usesLanguageCorrection,
      customWords: configuration.customWords,
      minimumTextHeight: configuration.minimumTextHeight
    )
    let settingsJSON = String(decoding: try JSONEncoder().encode(settings), as: UTF8.self)

    let process = Process()
    process.executableURL = executableURL
    process.arguments = [argument, settingsJSON]
    let input = Pipe()
    let output = Pipe()
    let errorOutput = Pipe()
    process.standardInput = input
    process.standardOutput = output
    process.standardError = errorOutput
    // Keeps files the helper may write (e.g. coverage profiles) out of the app's cwd.
    process.currentDirectoryURL = FileManager.default.temporaryDirectory
    try process.run()
    // A helper that exits before reading every pixel must not kill Snapzy with SIGPIPE.
    _ = fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)

    let timedOut = TimeoutFlag()
    DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + timeout) {
      guard process.isRunning else { return }
      timedOut.set()
      process.terminate()
    }

    // Write on another thread: the helper reads all input before writing, but a large
    // image fills the pipe, and stdout must be drained here meanwhile.
    DispatchQueue.global(qos: .userInitiated).async {
      try? input.fileHandleForWriting.write(contentsOf: pixels)
      try? input.fileHandleForWriting.close()
    }
    let outputData = output.fileHandleForReading.readDataToEndOfFile()
    let errorData = errorOutput.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()

    if timedOut.isSet { throw HelperError.timedOut }
    guard process.terminationStatus == 0 else {
      throw HelperError.failed(
        status: process.terminationStatus,
        message: String(decoding: errorData, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
      )
    }

    return try JSONDecoder().decode([Observation].self, from: outputData).map { observation in
      VisionTextObservation(
        candidates: observation.candidates.map { VisionTextCandidate(string: $0.string, confidence: $0.confidence) },
        boundingBox: CGRect(x: observation.x, y: observation.y, width: observation.width, height: observation.height)
      )
    }
  }

  /// Tightly packed 8-bit sRGB premultiplied RGBA, top row first.
  private static func rgbaPixels(of image: CGImage) -> Data? {
    let width = image.width
    let height = image.height
    let bytesPerRow = width * 4
    guard width > 0, height > 0, let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
    var data = Data(count: bytesPerRow * height)
    let drawn = data.withUnsafeMutableBytes { buffer -> Bool in
      guard let context = CGContext(
        data: buffer.baseAddress,
        width: width,
        height: height,
        bitsPerComponent: 8,
        bytesPerRow: bytesPerRow,
        space: colorSpace,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
      ) else { return false }
      context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
      return true
    }
    return drawn ? data : nil
  }
}

private final nonisolated class TimeoutFlag: @unchecked Sendable {
  private let lock = NSLock()
  private var value = false

  var isSet: Bool { lock.withLock { value } }

  func set() { lock.withLock { value = true } }
}
