//
//  OCREngineFailure.swift
//  Snapzy
//
//  Tells a broken Vision text engine apart from an image with no text, and gathers
//  the context needed to diagnose slow or failed recognition.
//

import AppKit
import Foundation

/// A failure of the Vision text recognition engine itself (model load, Neural Engine
/// runtime). No other profile or image variant can get past it.
nonisolated enum OCREngineFailure {
  private static let maximumUnderlyingDepth = 5

  /// - Parameter imageWasNormalized: false when Vision got the original bitmap. An image
  ///   reader error may then be about those pixels, which a re-rendered pass can still read.
  static func matches(_ error: Error, imageWasNormalized: Bool = true) -> Bool {
    var current: NSError? = error as NSError
    var depth = 0
    while let candidate = current, depth < maximumUnderlyingDepth {
      if imageWasNormalized, candidate.domain.contains("CRImageReaderError") { return true }
      if "\(candidate.domain) \(candidate.localizedDescription)".lowercased().contains("e5rt") { return true }
      current = candidate.userInfo[NSUnderlyingErrorKey] as? NSError
      depth += 1
    }
    return false
  }
}

nonisolated enum OCRDiagnostics {
  /// A single Vision call slower than this is logged. Warm recognition is well under 1 s.
  static let slowRecognitionThreshold: TimeInterval = 5

  /// How long ago the app launched and the Mac last woke, to correlate cold model caches.
  static func runtimeContext(now: Date = Date()) -> [String: String] {
    var context: [String: String] = [:]
    if let launchDate = NSRunningApplication.current.launchDate {
      context["secondsSinceLaunch"] = "\(Int(now.timeIntervalSince(launchDate)))"
    }
    if let wakeDate = lastWakeDate() {
      context["secondsSinceWake"] = "\(Int(now.timeIntervalSince(wakeDate)))"
    }
    return context
  }

  static func errorContext(_ error: Error) -> [String: String] {
    let nsError = error as NSError
    var context = ["errorDomain": nsError.domain, "errorCode": "\(nsError.code)"]
    if let underlying = nsError.userInfo[NSUnderlyingErrorKey] as? NSError {
      context["underlyingErrorDomain"] = underlying.domain
      context["underlyingErrorCode"] = "\(underlying.code)"
    }
    return context
  }

  private static func lastWakeDate() -> Date? {
    var wakeTime = timeval()
    var size = MemoryLayout<timeval>.stride
    guard sysctlbyname("kern.waketime", &wakeTime, &size, nil, 0) == 0, wakeTime.tv_sec > 0 else {
      return nil
    }
    return Date(timeIntervalSince1970: TimeInterval(wakeTime.tv_sec))
  }
}
