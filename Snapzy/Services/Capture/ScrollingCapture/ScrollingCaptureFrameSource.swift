//
//  ScrollingCaptureFrameSource.swift
//  Snapzy
//
//  Region-scoped ScreenCaptureKit stream used for low-latency scrolling preview.
//

import AppKit
import CoreImage
import CoreMedia
import Foundation
import ScreenCaptureKit

final class ScrollingCaptureFrameSource: NSObject {
  /// Explicit nonisolated deinit avoids back-deployed main-actor executor abort on macOS 13–15 (#668).
  nonisolated deinit {}

  nonisolated struct StreamStats: Equatable, Sendable {
    var callbackCount = 0
    var completeFrameCount = 0
    var droppedIncompleteCount = 0
    var droppedInvalidTimestampCount = 0
    var droppedThrottledCount = 0
    var conversionFailureCount = 0
    var deliveredFrameCount = 0
    var frameAgeTotalMs = 0.0
    var frameAgeMaxMs = 0.0
    var surfaceHoldTotalMs = 0.0
    var surfaceHoldMaxMs = 0.0
  }

  private nonisolated final class StreamReference: @unchecked Sendable {
    let stream: SCStream

    init(_ stream: SCStream) {
      self.stream = stream
    }
  }

  private let sampleQueue = DispatchQueue(
    label: "com.snapzy.scrolling-capture.preview-stream",
    qos: .userInteractive
  )
  private let previewFPS: Int
  private let streamQueueDepth: Int
  private let enforceCallbackThrottle: Bool
  private let minimumPublishInterval: TimeInterval
  private let ciContext: CIContext
  private let statsLock = NSLock()
  private nonisolated(unsafe) var stats = StreamStats()

  private var stream: SCStream?
  private nonisolated(unsafe) var traceSession = 0
  private nonisolated(unsafe) var lastPublishedAt: TimeInterval = 0
  private nonisolated(unsafe) var nextSequenceNumber = 0
  private var onFrame: ((ScrollingCaptureFrame) -> Void)?
  private var onFailure: ((String) -> Void)?

  init(
    previewFPS: Int = ScrollingCaptureConfiguration.streamMaxFPS,
    queueDepth: Int = 3,
    enforceCallbackThrottle: Bool = ScrollingCaptureConfiguration.useLegacyStreamCallbackThrottle
  ) {
    self.previewFPS = max(1, previewFPS)
    self.streamQueueDepth = max(2, queueDepth)
    self.enforceCallbackThrottle = enforceCallbackThrottle
    self.minimumPublishInterval = 1.0 / Double(max(1, previewFPS))
    self.ciContext = CIContext(options: [.cacheIntermediates: false])
  }

  nonisolated func statsSnapshot() -> StreamStats {
    statsLock.lock()
    defer { statsLock.unlock() }
    return stats
  }

  @MainActor
  func start(
    with context: ScreenCaptureManager.PreparedAreaCaptureContext,
    session: Int,
    frameHandler: @escaping (ScrollingCaptureFrame) -> Void,
    failureHandler: @escaping (String) -> Void
  ) async throws {
    stop()

    traceSession = session
    onFrame = frameHandler
    onFailure = failureHandler
    lastPublishedAt = 0
    nextSequenceNumber = 0
    statsLock.withLock {
      stats = StreamStats()
    }

    let configuration = ScreenCaptureManager.shared.makeAreaStreamConfiguration(
      from: context,
      maximumFrameRate: previewFPS,
      showsCursor: false,
      queueDepth: streamQueueDepth
    )
    let stream = SCStream(filter: context.contentFilter, configuration: configuration, delegate: self)
    try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: sampleQueue)
    self.stream = stream
    do {
      try await stream.startCapture()
    } catch {
      stop()
      throw error
    }
  }

  @MainActor
  func stop() {
    let activeStream = stream
    stream = nil
    onFrame = nil
    onFailure = nil

    guard let activeStream else { return }

    do {
      try activeStream.removeStreamOutput(self, type: .screen)
    } catch {
      // Best-effort teardown: stream may already be winding down.
    }

    let streamReference = StreamReference(activeStream)
    Task.detached(priority: .userInitiated) {
      do {
        try await streamReference.stream.stopCapture()
      } catch {
        // Best-effort teardown: stream may already be stopped.
      }
    }
  }
}

extension ScrollingCaptureFrameSource: SCStreamOutput {
  nonisolated func stream(
    _ stream: SCStream,
    didOutputSampleBuffer sampleBuffer: CMSampleBuffer,
    of type: SCStreamOutputType
  ) {
    let surfaceEnteredAt = ProcessInfo.processInfo.systemUptime
    let callbackSession = traceSession
    let streamID = ObjectIdentifier(stream)

    let producedFrame: (frame: ScrollingCaptureFrame, callbackTime: TimeInterval)? = autoreleasepool {
      guard type == .screen, sampleBuffer.isValid else { return nil }
      recordStats { $0.callbackCount += 1 }

      let attachments = CMSampleBufferGetSampleAttachmentsArray(
        sampleBuffer,
        createIfNecessary: false
      ) as? [[SCStreamFrameInfo: Any]]
      if
        let statusRaw = attachments?.first?[.status] as? Int,
        let status = SCFrameStatus(rawValue: statusRaw),
        status != .complete
      {
        recordStats { $0.droppedIncompleteCount += 1 }
        return nil
      }

      guard let pixelBuffer = sampleBuffer.imageBuffer else {
        recordStats { $0.droppedIncompleteCount += 1 }
        return nil
      }

      let now = ProcessInfo.processInfo.systemUptime
      guard let displayTime = attachments?.first?[.displayTime] as? UInt64, displayTime > 0 else {
        recordStats { $0.droppedInvalidTimestampCount += 1 }
        return nil
      }
      let capturedAt = CMClockMakeHostTimeFromSystemUnits(displayTime).seconds
      guard capturedAt.isFinite, capturedAt > 0 else {
        recordStats { $0.droppedInvalidTimestampCount += 1 }
        return nil
      }

      recordStats { $0.completeFrameCount += 1 }

      if enforceCallbackThrottle, now - lastPublishedAt < minimumPublishInterval {
        recordStats { $0.droppedThrottledCount += 1 }
        return nil
      }

      let candidateSequence = nextSequenceNumber + 1
      let conversion = ScrollingCaptureSignpost.begin(
        "Convert stream frame",
        session: callbackSession,
        frame: candidateSequence
      )
      defer { ScrollingCaptureSignpost.end(conversion) }

      let cgImage: CGImage? = autoreleasepool {
        let imageRect = CGRect(
          x: 0,
          y: 0,
          width: CVPixelBufferGetWidth(pixelBuffer),
          height: CVPixelBufferGetHeight(pixelBuffer)
        )
        let ciImage = CIImage(cvPixelBuffer: pixelBuffer)
        return ciContext.createCGImage(ciImage, from: imageRect)
      }
      let surfaceReleasedAt = ProcessInfo.processInfo.systemUptime
      let holdMs = max(0, (surfaceReleasedAt - surfaceEnteredAt) * 1_000)

      guard let cgImage else {
        recordStats {
          $0.conversionFailureCount += 1
          $0.surfaceHoldTotalMs += holdMs
          $0.surfaceHoldMaxMs = max($0.surfaceHoldMaxMs, holdMs)
        }
        return nil
      }

      let ageMs = max(0, (now - capturedAt) * 1_000)
      recordStats {
        $0.deliveredFrameCount += 1
        $0.frameAgeTotalMs += ageMs
        $0.frameAgeMaxMs = max($0.frameAgeMaxMs, ageMs)
        $0.surfaceHoldTotalMs += holdMs
        $0.surfaceHoldMaxMs = max($0.surfaceHoldMaxMs, holdMs)
      }

      lastPublishedAt = now
      nextSequenceNumber += 1
      let frame = ScrollingCaptureFrame(
        sequenceNumber: nextSequenceNumber,
        image: cgImage,
        capturedAt: capturedAt,
        motionScore: nil
      )
      return (frame, now)
    }

    guard let producedFrame else { return }
    DispatchQueue.main.async { [weak self] in
      guard
        let self,
        self.stream.map({ ObjectIdentifier($0) }) == streamID,
        self.traceSession == callbackSession
      else { return }
      ScrollingCaptureSignpost.event(
        "Frame received by stream",
        session: callbackSession,
        frame: producedFrame.frame.sequenceNumber,
        sourceTime: producedFrame.callbackTime
      )
      self.onFrame?(producedFrame.frame)
    }
  }

  private nonisolated func recordStats(_ mutate: (inout StreamStats) -> Void) {
    statsLock.lock()
    mutate(&stats)
    statsLock.unlock()
  }
}

extension ScrollingCaptureFrameSource: SCStreamDelegate {
  nonisolated func stream(_ stream: SCStream, didStopWithError error: Error) {
    let streamID = ObjectIdentifier(stream)
    let callbackSession = traceSession
    DispatchQueue.main.async { [weak self] in
      guard
        let self,
        self.stream.map({ ObjectIdentifier($0) }) == streamID,
        self.traceSession == callbackSession
      else { return }
      self.onFailure?(error.localizedDescription)
    }
  }
}
