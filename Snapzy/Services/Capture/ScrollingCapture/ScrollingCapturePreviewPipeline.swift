//
//  ScrollingCapturePreviewPipeline.swift
//  Snapzy
//
//  Off-MainActor coalesced thumbnail pipeline for scrolling capture.
//  Allows at most one render in flight and one latest pending request, dropping
//  obsolete intermediate preview renders while keeping all committed strips
//  available via immutable snapshots so the incremental tile cache catches up.
//

import CoreGraphics
import Foundation

nonisolated struct ScrollingCapturePreviewRequest: Sendable {
  let sessionGeneration: Int
  let outputRevision: Int
  let step: Int
  let frameSequence: Int
  let maxPixelWidth: Int
  let maxPixelHeight: Int
  let snapshot: ScrollingCapturePreviewSnapshot
}

nonisolated struct ScrollingCapturePreviewResult: Sendable {
  let sessionGeneration: Int
  let outputRevision: Int
  let step: Int
  let frameSequence: Int
  let outputHeight: Int
  let image: CGImage
}

nonisolated final class ScrollingCapturePreviewPipeline: @unchecked Sendable {
  private let queue: DispatchQueue
  private let stateLock = NSLock()
  private let onResult: @Sendable (ScrollingCapturePreviewResult) -> Void

  // Guarded by `stateLock`.
  private var activeSessionGeneration = 0
  private var isRendering = false
  private var pendingRequest: ScrollingCapturePreviewRequest?

  // Confined strictly to `queue`.
  private var tileCacheSessionGeneration = 0
  private let tileCache: ScrollingCapturePreviewTileCache

  init(
    tileHeight: Int = 512,
    maxCacheBytes: Int = 16 * 1024 * 1024,
    queueLabel: String = "com.snapzy.scrolling-capture.preview-render",
    onResult: @escaping @Sendable (ScrollingCapturePreviewResult) -> Void
  ) {
    self.queue = DispatchQueue(label: queueLabel, qos: .userInitiated)
    self.tileCache = ScrollingCapturePreviewTileCache(
      tileHeight: tileHeight,
      maxCacheBytes: maxCacheBytes
    )
    self.onResult = onResult
  }

  /// Submits a preview render request. At most one request executes on `queue`
  /// and at most one latest pending request is retained for the active session.
  func submit(_ request: ScrollingCapturePreviewRequest) {
    var shouldScheduleDrain = false

    stateLock.lock()
    if request.sessionGeneration > activeSessionGeneration {
      activeSessionGeneration = request.sessionGeneration
      pendingRequest = request
    } else if request.sessionGeneration == activeSessionGeneration {
      if pendingRequest == nil || request.outputRevision >= pendingRequest!.outputRevision {
        pendingRequest = request
      }
    }

    if !isRendering, pendingRequest != nil {
      isRendering = true
      shouldScheduleDrain = true
    }
    stateLock.unlock()

    if shouldScheduleDrain {
      queue.async { [weak self] in
        self?.drainLoop()
      }
    }
  }

  /// Invalidates any in-flight or pending preview work for older generations
  /// and asynchronously releases tile buffers on the preview queue.
  func invalidate(newGeneration: Int) {
    stateLock.lock()
    if newGeneration > activeSessionGeneration {
      activeSessionGeneration = newGeneration
    }
    pendingRequest = nil
    stateLock.unlock()

    queue.async { [weak self] in
      guard let self else { return }
      self.stateLock.lock()
      let currentGeneration = self.activeSessionGeneration
      let hasPendingForCurrent = self.pendingRequest?.sessionGeneration == currentGeneration
      self.stateLock.unlock()

      if self.tileCacheSessionGeneration < currentGeneration, !hasPendingForCurrent {
        self.tileCache.reset()
        self.tileCacheSessionGeneration = currentGeneration
      }
    }
  }

  /// Waits for currently queued work to settle (primarily for tests).
  func waitForIdle() async {
    await withCheckedContinuation { continuation in
      queue.async {
        continuation.resume()
      }
    }
  }

  private func drainLoop() {
    while true {
      stateLock.lock()
      guard let request = pendingRequest else {
        isRendering = false
        stateLock.unlock()
        return
      }
      pendingRequest = nil
      let currentGeneration = activeSessionGeneration
      stateLock.unlock()

      guard request.sessionGeneration == currentGeneration else {
        continue
      }

      if tileCacheSessionGeneration != request.sessionGeneration {
        tileCache.reset()
        tileCacheSessionGeneration = request.sessionGeneration
      }

      let renderedImage: CGImage? = autoreleasepool {
        let renderTrace = ScrollingCaptureSignpost.begin(
          "Render preview",
          session: request.sessionGeneration,
          step: request.step,
          frame: request.frameSequence,
          revision: request.outputRevision
        )
        defer { ScrollingCaptureSignpost.end(renderTrace) }
        return tileCache.render(
          snapshot: request.snapshot,
          maxPixelWidth: request.maxPixelWidth,
          maxPixelHeight: request.maxPixelHeight
        )
      }

      stateLock.lock()
      let stillActive = request.sessionGeneration == activeSessionGeneration
      stateLock.unlock()

      if stillActive, let renderedImage {
        onResult(
          ScrollingCapturePreviewResult(
            sessionGeneration: request.sessionGeneration,
            outputRevision: request.outputRevision,
            step: request.step,
            frameSequence: request.frameSequence,
            outputHeight: request.snapshot.outputHeight,
            image: renderedImage
          )
        )
      }
    }
  }
}

/// Sole owner of `ScrollingCaptureStitcher`, strictly confined to a serial processing queue.
/// MainActor never reads or mutates the stitcher instance directly.
nonisolated final class ScrollingCaptureStitcherStore: @unchecked Sendable {
  struct ProcessOutcome: Sendable {
    let update: ScrollingCaptureStitchUpdate?
    let previewSnapshot: ScrollingCapturePreviewSnapshot?
  }

  struct FinalImageResult: Sendable {
    let image: CGImage
    let outputRevision: Int
    let outputHeight: Int
  }

  private let queue: DispatchQueue
  // Confined strictly to `queue`.
  private var activeGeneration = 0
  private var useConditionalVision = true
  private var stitcher: ScrollingCaptureStitcher?

  init(queue: DispatchQueue) {
    self.queue = queue
  }

  func reset(generation: Int, useConditionalVision: Bool = true) {
    queue.async { [weak self] in
      guard let self, generation >= self.activeGeneration else { return }
      self.activeGeneration = generation
      self.useConditionalVision = useConditionalVision
      self.stitcher = nil
    }
  }

  func processFrame(
    generation: Int,
    image: CGImage,
    maxOutputHeight: Int,
    axis: ScrollingCaptureAxis = .vertical,
    detectAxis: Bool = false,
    isScrollbarDrag: Bool = false,
    expectedSignedDeltaPixels: Int?,
    allowsSettledPartialStep: Bool,
    requiresExpectedTravel: Bool,
    traceContext: ScrollingCaptureSignpost.Context
  ) async -> ProcessOutcome {
    await withCheckedContinuation { continuation in
      queue.async { [weak self] in
        autoreleasepool {
          guard let self, generation >= self.activeGeneration else {
            continuation.resume(returning: ProcessOutcome(update: nil, previewSnapshot: nil))
            return
          }
          if generation > self.activeGeneration {
            self.activeGeneration = generation
            self.stitcher = nil
          }

          let previousRevision = self.stitcher?.outputRevision ?? 0
          let update: ScrollingCaptureStitchUpdate?
          if var existing = self.stitcher {
            var expected = expectedSignedDeltaPixels
            if previousRevision == 1, existing.acceptedFrameCount == 1,
               detectAxis || axis != existing.axis, let anchor = existing.mergedImage() {
              var candidate = axis
              if detectAxis, let first = ScrollingCaptureAutoScrollFrameSignature(cgImage: anchor),
                 let next = ScrollingCaptureAutoScrollFrameSignature(cgImage: image),
                 let motion = ScrollingCaptureAxis.motion(from: first, to: next) {
                candidate = motion
                // An app that redirected the wheel may use a different speed.
                if candidate != axis { expected = nil }
              }
              // An Auto Scroll step already has a direction, even when the
              // first manual gesture has yet to produce a verified extension.
              if candidate != existing.axis {
                let oriented = ScrollingCaptureStitcher(useConditionalVision: self.useConditionalVision, axis: candidate)
                if oriented.start(with: anchor, traceContext: traceContext) != nil {
                  existing = oriented
                  self.stitcher = oriented
                }
              }
            }
            update = existing.append(
              image,
              maxOutputHeight: maxOutputHeight,
              isScrollbarDrag: isScrollbarDrag,
              expectedSignedDeltaPixels: expected,
              renderMergedImage: false,
              allowsSettledPartialStep: allowsSettledPartialStep,
              requiresExpectedTravel: requiresExpectedTravel,
              traceContext: traceContext
            )
          } else {
            let newStitcher = ScrollingCaptureStitcher(useConditionalVision: self.useConditionalVision, axis: axis)
            self.stitcher = newStitcher
            update = newStitcher.start(with: image, traceContext: traceContext)
          }

          let snapshot: ScrollingCapturePreviewSnapshot?
          if let stitcher = self.stitcher, stitcher.outputRevision > previousRevision {
            snapshot = stitcher.makePreviewSnapshot()
          } else {
            snapshot = nil
          }

          continuation.resume(returning: ProcessOutcome(update: update, previewSnapshot: snapshot))
        }
      }
    }
  }

  func renderFinalMergedImage(
    generation: Int,
    expectedRevision: Int,
    traceContext: ScrollingCaptureSignpost.Context
  ) async -> FinalImageResult? {
    await withCheckedContinuation { continuation in
      queue.async { [weak self] in
        autoreleasepool {
          guard
            let self,
            generation == self.activeGeneration,
            let stitcher = self.stitcher,
            expectedRevision > 0,
            stitcher.outputRevision == expectedRevision,
            let merged = stitcher.mergedImage(traceContext: traceContext)
          else {
            continuation.resume(returning: nil)
            return
          }

          continuation.resume(
            returning: FinalImageResult(
              image: merged,
              outputRevision: stitcher.outputRevision,
              outputHeight: stitcher.outputHeight
            )
          )
        }
      }
    }
  }

  func lastAcceptedImage(generation: Int, completion: @escaping @Sendable (CGImage?) -> Void) {
    queue.async { [weak self] in
      guard let self, generation == self.activeGeneration else {
        completion(nil)
        return
      }
      completion(self.stitcher?.lastAcceptedImage())
    }
  }
}
