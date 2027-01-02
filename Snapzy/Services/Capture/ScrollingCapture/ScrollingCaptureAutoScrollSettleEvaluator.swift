//
//  ScrollingCaptureAutoScrollSettleEvaluator.swift
//  Snapzy
//
//  Off-MainActor multi-region vertical motion signature and event-driven settle
//  tracker for Phase 4 Step A Auto Scroll (eliminates blind 300 ms waits while
//  staying immune to blinking carets and slow-starting pages).
//

import CoreGraphics
import Foundation

/// Compact 64x64 grayscale signature with per-region horizontal row profiles,
/// computed once per frame off MainActor so blinking carets or small indicators
/// do not falsely keep a page looking in motion.
nonisolated struct ScrollingCaptureAutoScrollFrameSignature: Sendable {
  static let gridSize = 64
  static let verticalBands = 4
  static let horizontalColumns = 3
  static let regionCount = verticalBands * horizontalColumns // 12 regions

  let sequenceNumber: Int?
  let pixels: [UInt8]
  /// `regionCount * (gridSize / verticalBands)` horizontal row averages.
  let regionRowMeans: [Double]

  init?(cgImage: CGImage, sequenceNumber: Int? = nil, axis: ScrollingCaptureAxis = .vertical) {
    let size = Self.gridSize
    var buffer = [UInt8](repeating: 0, count: size * size)
    let drew = buffer.withUnsafeMutableBytes { rawBuffer -> Bool in
      guard let baseAddress = rawBuffer.baseAddress,
            let context = CGContext(
              data: baseAddress,
              width: size,
              height: size,
              bitsPerComponent: 8,
              bytesPerRow: size,
              space: CGColorSpaceCreateDeviceGray(),
              bitmapInfo: CGImageAlphaInfo.none.rawValue
            ) else {
        return false
      }
      context.interpolationQuality = .low
      axis.drawFrame(cgImage, in: context)
      return true
    }
    guard drew else { return nil }
    self.init(grayscale64x64: buffer, sequenceNumber: sequenceNumber)
  }

  init?(grayscale64x64 pixels: [UInt8], sequenceNumber: Int? = nil) {
    let size = Self.gridSize
    guard pixels.count == size * size else { return nil }
    self.sequenceNumber = sequenceNumber
    self.pixels = pixels

    let bandHeight = size / Self.verticalBands
    let colWidth = size / Self.horizontalColumns
    var rowMeans = [Double](repeating: 0, count: Self.regionCount * bandHeight)

    pixels.withUnsafeBufferPointer { ptr in
      guard let base = ptr.baseAddress else { return }
      for band in 0..<Self.verticalBands {
        let rowStart = band * bandHeight
        for col in 0..<Self.horizontalColumns {
          let xStart = col * colWidth
          let xEnd = (col == Self.horizontalColumns - 1) ? size : (xStart + colWidth)
          let width = max(1, xEnd - xStart)
          let regionIndex = band * Self.horizontalColumns + col
          let meanBase = regionIndex * bandHeight

          for localY in 0..<bandHeight {
            let yOffset = (rowStart + localY) * size
            var sum = 0
            for x in xStart..<xEnd {
              sum += Int(base[yOffset + x])
            }
            rowMeans[meanBase + localY] = Double(sum) / Double(width)
          }
        }
      }
    }

    self.regionRowMeans = rowMeans
  }

  /// Compares vertical content motion across 12 spatial regions (4 vertical bands x 3 columns).
  /// A blinking text caret or tiny corner indicator alters <= 1 small spot with negligible
  /// horizontal row-profile shift, whereas real vertical scrolling shifts multiple regions
  /// (or produces a broad horizontal profile shift in a sparse single-block page).
  func hasVerticalContentMotion(comparedTo other: ScrollingCaptureAutoScrollFrameSignature) -> Bool {
    let size = Self.gridSize
    let bandHeight = size / Self.verticalBands
    let colWidth = size / Self.horizontalColumns

    var movingRegions = 0
    var hasStrongSparseRegionMotion = false

    pixels.withUnsafeBufferPointer { lhsPtr in
      other.pixels.withUnsafeBufferPointer { rhsPtr in
        guard let lhs = lhsPtr.baseAddress, let rhs = rhsPtr.baseAddress else { return }

        for band in 0..<Self.verticalBands {
          let rowStart = band * bandHeight
          for col in 0..<Self.horizontalColumns {
            let xStart = col * colWidth
            let xEnd = (col == Self.horizontalColumns - 1) ? size : (xStart + colWidth)
            let regionWidth = xEnd - xStart
            let pixelCount = max(1, bandHeight * regionWidth)
            let regionIndex = band * Self.horizontalColumns + col
            let meanBase = regionIndex * bandHeight

            var absDiffSum = 0
            var changedPixels = 0
            var profileDiffSum = 0.0

            for localY in 0..<bandHeight {
              let yOffset = (rowStart + localY) * size
              for x in xStart..<xEnd {
                let d = abs(Int(lhs[yOffset + x]) - Int(rhs[yOffset + x]))
                absDiffSum += d
                if d > 10 {
                  changedPixels += 1
                }
              }
              profileDiffSum += abs(regionRowMeans[meanBase + localY] - other.regionRowMeans[meanBase + localY])
            }

            let meanAbsDiff = Double(absDiffSum) / Double(pixelCount)
            let changedFraction = Double(changedPixels) / Double(pixelCount)
            let rowProfileDiff = profileDiffSum / Double(bandHeight)

            if meanAbsDiff >= 2.2 && changedFraction >= 0.04 && rowProfileDiff >= 1.2 {
              movingRegions += 1
            }
            if meanAbsDiff >= 6.0 && changedFraction >= 0.15 && rowProfileDiff >= 3.5 {
              hasStrongSparseRegionMotion = true
            }
          }
        }
      }
    }

    return movingRegions >= 2 || hasStrongSparseRegionMotion
  }
}

/// Deterministic clock-injected settle state machine for Phase 4 Step A Auto Scroll.
/// Separates "moved then settled for 100 ms" from "still identical to pre-step baseline",
/// ensuring a quiet frame before the page starts scrolling is never mistaken for end-of-page.
nonisolated struct ScrollingCaptureAutoScrollSettleTracker: Sendable {
  struct Configuration: Sendable {
    var quietInterval: TimeInterval = 0.10
    var noMotionMinimumWait: TimeInterval = 0.24
    var retryNoMotionMinimumWait: TimeInterval = 0.30
    var streamTimeout: TimeInterval = 0.60
  }

  enum Decision: Equatable, Sendable {
    case settled
    case wait(nextCheckDelay: TimeInterval)
    case fallbackToStills
  }

  let configuration: Configuration
  let stepStartedAt: TimeInterval
  let isRetry: Bool
  let baselineSignature: ScrollingCaptureAutoScrollFrameSignature?

  private(set) var lastObservedSignature: ScrollingCaptureAutoScrollFrameSignature?
  private(set) var lastObservedSequenceNumber: Int?
  private(set) var lastChangedAt: TimeInterval?
  private(set) var hasObservedMotionFromBaseline = false
  private(set) var hasObservedPostEventFrame = false

  init(
    stepStartedAt: TimeInterval,
    isRetry: Bool,
    baselineSignature: ScrollingCaptureAutoScrollFrameSignature?,
    configuration: Configuration = Configuration()
  ) {
    self.configuration = configuration
    self.stepStartedAt = stepStartedAt
    self.isRetry = isRetry
    self.baselineSignature = baselineSignature
  }

  mutating func observe(
    signature: ScrollingCaptureAutoScrollFrameSignature?,
    sequenceNumber: Int?,
    at now: TimeInterval
  ) -> Decision {
    let epsilon = 1e-6
    let stepElapsed = max(0, now - stepStartedAt)
    let remainingTimeout = configuration.streamTimeout - stepElapsed
    if remainingTimeout <= epsilon {
      return .fallbackToStills
    }

    if let signature {
      let isNewObservation: Bool
      if let sequenceNumber {
        isNewObservation = sequenceNumber != lastObservedSequenceNumber
      } else {
        isNewObservation = true
      }

      if isNewObservation {
        hasObservedPostEventFrame = true
        lastObservedSequenceNumber = sequenceNumber

        if !hasObservedMotionFromBaseline {
          if let baselineSignature {
            if signature.hasVerticalContentMotion(comparedTo: baselineSignature) {
              hasObservedMotionFromBaseline = true
            }
          } else {
            // Without a baseline signature, treat motion between post-event frames as motion.
            if let previous = lastObservedSignature,
               signature.hasVerticalContentMotion(comparedTo: previous) {
              hasObservedMotionFromBaseline = true
            }
          }
        }

        if let previous = lastObservedSignature {
          if signature.hasVerticalContentMotion(comparedTo: previous) {
            lastChangedAt = now
          }
        } else {
          lastChangedAt = now
        }
        lastObservedSignature = signature
      }
    }

    let requiredNoMotionWait = isRetry
      ? configuration.retryNoMotionMinimumWait
      : configuration.noMotionMinimumWait

    // Stream has not emitted any post-event frame yet (static desktop / end-of-page / weak stream).
    // Wait up to `requiredNoMotionWait`, then fall back to fresh still comparison instead of
    // stalling the full 600 ms timeout on a silent stream.
    guard hasObservedPostEventFrame else {
      if stepElapsed + epsilon >= requiredNoMotionWait {
        return .fallbackToStills
      }
      let nextDelay = min(remainingTimeout, max(0.01, requiredNoMotionWait - stepElapsed))
      return .wait(nextCheckDelay: nextDelay)
    }

    let quietElapsed = max(0, now - (lastChangedAt ?? now))
    if hasObservedMotionFromBaseline {
      if quietElapsed + epsilon >= configuration.quietInterval {
        return .settled
      }
      let nextDelay = min(remainingTimeout, max(0.01, configuration.quietInterval - quietElapsed))
      return .wait(nextCheckDelay: nextDelay)
    }

    // Post-event frame arrived but has not moved away from the pre-step baseline yet.
    // A quiet frame before the page starts scrolling is not enough to declare end-of-page:
    // require both the 100 ms quiet window AND the minimum no-motion patience window.
    if quietElapsed + epsilon >= configuration.quietInterval
      && stepElapsed + epsilon >= requiredNoMotionWait {
      return .settled
    }

    let waitForQuiet = max(0, configuration.quietInterval - quietElapsed)
    let waitForNoMotion = max(0, requiredNoMotionWait - stepElapsed)
    let nextDelay = min(remainingTimeout, max(0.01, max(waitForQuiet, waitForNoMotion)))
    return .wait(nextCheckDelay: nextDelay)
  }
}

/// Computes `ScrollingCaptureAutoScrollFrameSignature` strictly off MainActor on a
/// serial background queue and caches signatures by stream sequence number so each
/// frame's feature is computed at most once.
nonisolated final class ScrollingCaptureAutoScrollSettleRunner: @unchecked Sendable {
  private let queue = DispatchQueue(
    label: "com.snapzy.scrolling-capture.settle-eval",
    qos: .userInitiated
  )
  private let maxCachedSignatures = 16

  // Confined strictly to `queue`.
  private var activeGeneration = 0
  private var cachedSignatures: [Int: ScrollingCaptureAutoScrollFrameSignature] = [:]
  private var cacheOrder: [Int] = []
  private var totalComputations = 0

  func reset(generation: Int) {
    queue.async { [weak self] in
      guard let self, generation >= self.activeGeneration else { return }
      self.activeGeneration = generation
      self.cachedSignatures.removeAll()
      self.cacheOrder.removeAll()
    }
  }

  /// Returns a cached signature for `sequenceNumber` or computes it once on the background queue.
  func signature(
    for image: CGImage,
    sequenceNumber: Int?,
    generation: Int,
    axis: ScrollingCaptureAxis = .vertical
  ) async -> ScrollingCaptureAutoScrollFrameSignature? {
    await withCheckedContinuation { continuation in
      queue.async { [weak self] in
        autoreleasepool {
          guard let self, generation >= self.activeGeneration else {
            continuation.resume(returning: nil)
            return
          }
          if generation > self.activeGeneration {
            self.activeGeneration = generation
            self.cachedSignatures.removeAll()
            self.cacheOrder.removeAll()
          }

          if let sequenceNumber, let cached = self.cachedSignatures[sequenceNumber] {
            continuation.resume(returning: cached)
            return
          }

          self.totalComputations += 1
          let computed = ScrollingCaptureAutoScrollFrameSignature(
            cgImage: image,
            sequenceNumber: sequenceNumber,
            axis: axis
          )
          if let sequenceNumber, let computed {
            self.cachedSignatures[sequenceNumber] = computed
            self.cacheOrder.append(sequenceNumber)
            if self.cacheOrder.count > self.maxCachedSignatures {
              let evicted = self.cacheOrder.removeFirst()
              self.cachedSignatures.removeValue(forKey: evicted)
            }
          }
          continuation.resume(returning: computed)
        }
      }
    }
  }

  /// Diagnostic counter for tests verifying once-per-frame signature caching.
  func computationCountForTesting() async -> Int {
    await withCheckedContinuation { continuation in
      queue.async { [weak self] in
        continuation.resume(returning: self?.totalComputations ?? 0)
      }
    }
  }
}
