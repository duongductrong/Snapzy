//
//  ScrollingCaptureStitcher.swift
//  Snapzy
//
//  Vertical stitcher for scrolling capture sessions.
//

import AppKit
import Foundation
import Vision
import simd

nonisolated enum ScrollingCaptureMergeDirection {
  case unresolved
  case appendFromBottom
  case appendFromTop
}

nonisolated enum ScrollingCaptureStitchOutcome {
  case initialized
  case appended(deltaY: Int)
  case ignoredNoMovement
  case ignoredAlignmentFailed
  case reachedHeightLimit
}

nonisolated enum ScrollingCaptureStitchSafety: Equatable {
  case confirmed
  case tentative(reason: String)
  case unsafe(reason: String)

  var isUnsafe: Bool {
    if case .unsafe = self {
      return true
    }
    return false
  }
}

nonisolated enum ScrollingCaptureAlignmentPath: String {
  case initialFrame = "initial-frame"
  case fastGuided = "fast-guided"
  case guidedVision = "guided-vision"
  case recoveryVision = "recovery-vision"
  case noMovement = "no-movement"
  case duplicateBoundary = "duplicate-boundary"
  case alignmentFailed = "alignment-failed"
  case heightLimit = "height-limit"
}

nonisolated struct ScrollingCaptureAlignmentDebugInfo {
  let path: ScrollingCaptureAlignmentPath
  let usedVisionEstimate: Bool
  let didInvokeVision: Bool
  let confidence: Double
  let pixelScore: Double?
  let totalScore: Double?
  let appendDeltaY: Int?
  let visionAgreementCount: Int

  init(
    path: ScrollingCaptureAlignmentPath,
    usedVisionEstimate: Bool,
    didInvokeVision: Bool = false,
    confidence: Double,
    pixelScore: Double?,
    totalScore: Double?,
    appendDeltaY: Int?,
    visionAgreementCount: Int
  ) {
    self.path = path
    self.usedVisionEstimate = usedVisionEstimate
    self.didInvokeVision = didInvokeVision
    self.confidence = confidence
    self.pixelScore = pixelScore
    self.totalScore = totalScore
    self.appendDeltaY = appendDeltaY
    self.visionAgreementCount = visionAgreementCount
  }
}

nonisolated struct ScrollingCaptureStitchUpdate {
  let outcome: ScrollingCaptureStitchOutcome
  let mergedImage: CGImage?
  let acceptedFrameCount: Int
  let outputHeight: Int
  let matchFailureCount: Int
  let mergeDirection: ScrollingCaptureMergeDirection
  let likelyReachedBoundary: Bool
  let safety: ScrollingCaptureStitchSafety
  let alignmentDebug: ScrollingCaptureAlignmentDebugInfo?
  let outputRevision: Int
  let usableContentHeight: Int

  init(
    outcome: ScrollingCaptureStitchOutcome,
    mergedImage: CGImage?,
    acceptedFrameCount: Int,
    outputHeight: Int,
    matchFailureCount: Int,
    mergeDirection: ScrollingCaptureMergeDirection,
    likelyReachedBoundary: Bool,
    safety: ScrollingCaptureStitchSafety,
    alignmentDebug: ScrollingCaptureAlignmentDebugInfo?,
    outputRevision: Int = 0,
    usableContentHeight: Int = 0
  ) {
    self.outcome = outcome
    self.mergedImage = mergedImage
    self.acceptedFrameCount = acceptedFrameCount
    self.outputHeight = outputHeight
    self.matchFailureCount = matchFailureCount
    self.mergeDirection = mergeDirection
    self.likelyReachedBoundary = likelyReachedBoundary
    self.safety = safety
    self.alignmentDebug = alignmentDebug
    self.outputRevision = outputRevision
    self.usableContentHeight = usableContentHeight
  }
}

// Instances are confined to the coordinator's serial processing queue during capture.
nonisolated final class ScrollingCaptureStitcher: @unchecked Sendable {
  private enum MatchSearchMode {
    case guided
    case recovery
  }

  private struct RasterImage {
    let buffer: ScrollingCaptureRasterBuffer

    var width: Int { buffer.width }
    var height: Int { buffer.height }
    var bytesPerRow: Int { buffer.bytesPerRow }
    var pixels: [UInt8] { buffer.pixels }

    init?(cgImage: CGImage, traceContext: ScrollingCaptureSignpost.Context = .none) {
      let interval = ScrollingCaptureSignpost.begin("Rasterize frame", context: traceContext)
      defer { ScrollingCaptureSignpost.end(interval) }
      let width = cgImage.width
      let height = cgImage.height
      let bytesPerRow = width * 4
      var pixels = [UInt8](repeating: 0, count: height * bytesPerRow)
      let colorSpace = CGColorSpaceCreateDeviceRGB()
      let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue

      let drew = pixels.withUnsafeMutableBytes { rawBuffer -> Bool in
        guard let baseAddress = rawBuffer.baseAddress else { return false }
        guard
          let context = CGContext(
            data: baseAddress,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: bytesPerRow,
            space: colorSpace,
            bitmapInfo: bitmapInfo
          )
        else {
          return false
        }

        context.interpolationQuality = .none
        context.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))
        return true
      }

      guard drew else { return nil }

      self.buffer = ScrollingCaptureRasterBuffer(
        width: width,
        height: height,
        bytesPerRow: bytesPerRow,
        pixels: pixels
      )
    }

    init(width: Int, height: Int, bytesPerRow: Int, pixels: [UInt8]) {
      self.buffer = ScrollingCaptureRasterBuffer(
        width: width,
        height: height,
        bytesPerRow: bytesPerRow,
        pixels: pixels
      )
    }

    /// A copy of `rowCount` rows from `startRow`, so a committed strip does not
    /// keep the whole frame it was cut from alive.
    func rows(startRow: Int, rowCount: Int) -> RasterImage {
      let start = startRow * bytesPerRow
      let end = start + rowCount * bytesPerRow
      return RasterImage(
        width: width,
        height: rowCount,
        bytesPerRow: bytesPerRow,
        pixels: Array(pixels[start ..< end])
      )
    }

    /// ScreenCaptureKit can round antialiased text differently in the display
    /// stream and a still. Keep the offset exact: every channel of every pixel
    /// must agree to within two levels, even in a narrow line-number gutter.
    private static func pixelsMatch(_ a: UnsafeRawPointer, _ b: UnsafeRawPointer, count: Int) -> Bool {
      if memcmp(a, b, count) == 0 { return true }
      let tolerance: UInt8 = 2
      var offset = 0
      while offset + 16 <= count {
        let lhs = a.loadUnaligned(fromByteOffset: offset, as: SIMD16<UInt8>.self)
        let rhs = b.loadUnaligned(fromByteOffset: offset, as: SIMD16<UInt8>.self)
        if simd_reduce_max(simd_max(lhs, rhs) &- simd_min(lhs, rhs)) > tolerance { return false }
        offset += 16
      }
      while offset < count {
        let lhs = a.load(fromByteOffset: offset, as: UInt8.self)
        let rhs = b.load(fromByteOffset: offset, as: UInt8.self)
        if abs(Int(lhs) - Int(rhs)) > tolerance { return false }
        offset += 1
      }
      return true
    }

    /// A repeating list may differ only in its line numbers, outside the
    /// sampled columns. Require one unique strip and a match of the
    /// entire overlap, including both margins, before overruling the grid.
    func exactScrollDelta(to current: RasterImage) -> Int? {
      // A missed update can leave less overlap than the usual guided search.
      // Use the recovery range only with full-width verification.
      let minimumOverlap = ScrollingCaptureStitcher.recoveryMinimumOverlap(for: height)
      let stripRows = 16
      guard width > 1, width == current.width, height == current.height,
            bytesPerRow == current.bytesPerRow, height > minimumOverlap else { return nil }
      return pixels.withUnsafeBytes { previousBytes in
        current.pixels.withUnsafeBytes { currentBytes in
          guard let previous = previousBytes.baseAddress, let next = currentBytes.baseAddress else { return nil }
          // Start on a changed, non-uniform row so large blank regions neither
          // suggest a scroll nor require a full strip comparison at every row.
          guard let anchor = (0..<(minimumOverlap - stripRows)).first(where: { row in
            let offset = row * bytesPerRow
            return !Self.pixelsMatch(previous + offset, next + offset, count: bytesPerRow)
              && !Self.pixelsMatch(next + offset, next + offset + 4, count: bytesPerRow - 4)
          }) else { return nil }
          // Leave room to confirm movement half an overlap below the anchor.
          // One blinking marker can straddle the midpoint of a short overlap.
          let maximumDelta = height - max(minimumOverlap, 2 * (anchor + 1))
          guard maximumDelta > 0 else { return nil }
          let start = anchor * bytesPerRow
          var found: Int?
          for delta in 1...maximumDelta {
            let candidate = previous + start + delta * bytesPerRow
            if Self.pixelsMatch(candidate, next + start, count: stripRows * bytesPerRow) {
              guard found == nil else { return nil }
              found = delta
            }
          }
          guard let delta = found else { return nil }
          let overlapRows = height - delta
          let overlap = overlapRows * bytesPerRow
          let later = (anchor + overlapRows / 2) * bytesPerRow
          guard !Self.pixelsMatch(previous + later, next + later, count: overlap - later),
                Self.pixelsMatch(previous + delta * bytesPerRow, next, count: overlap) else { return nil }
          return delta
        }
      }
    }

    func blockDifference(
      comparedTo other: RasterImage,
      startRow: Int,
      otherStartRow: Int,
      rowCount: Int,
      xStart: Int,
      xEnd: Int,
      columnStride: Int,
      rowStride: Int
    ) -> Double {
      guard rowCount > 0 else { return 255 }
      guard startRow >= 0, otherStartRow >= 0 else { return 255 }
      guard startRow + rowCount <= height, otherStartRow + rowCount <= other.height else { return 255 }

      let safeStart = max(0, xStart)
      let safeEnd = min(min(width, other.width), xEnd)
      guard safeStart < safeEnd else { return 255 }

      let safeColumnStride = max(1, columnStride)
      let safeRowStride = max(1, rowStride)
      let lhsBytesPerRow = bytesPerRow
      let rhsBytesPerRow = other.bytesPerRow
      var totalColor = 0
      var totalLuma = 0
      var count = 0

      buffer.pixels.withUnsafeBufferPointer { lhs in
        other.buffer.pixels.withUnsafeBufferPointer { rhs in
          guard let lhsBase = lhs.baseAddress, let rhsBase = rhs.baseAddress else { return }
          var rowOffset = 0
          while rowOffset < rowCount {
            let lhsOffset = (startRow + rowOffset) * lhsBytesPerRow
            let rhsOffset = (otherStartRow + rowOffset) * rhsBytesPerRow

            var x = safeStart
            while x < safeEnd {
              let lhsIndex = lhsOffset + x * 4
              let rhsIndex = rhsOffset + x * 4
              let lr = Int(lhsBase[lhsIndex])
              let lg = Int(lhsBase[lhsIndex + 1])
              let lb = Int(lhsBase[lhsIndex + 2])
              let rr = Int(rhsBase[rhsIndex])
              let rg = Int(rhsBase[rhsIndex + 1])
              let rb = Int(rhsBase[rhsIndex + 2])
              let dr = lr >= rr ? lr - rr : rr - lr
              let dg = lg >= rg ? lg - rg : rg - lg
              let db = lb >= rb ? lb - rb : rb - lb
              let lhsLuma = lr * 299 + lg * 587 + lb * 114
              let rhsLuma = rr * 299 + rg * 587 + rb * 114
              let dl = lhsLuma >= rhsLuma ? lhsLuma - rhsLuma : rhsLuma - lhsLuma
              totalColor += dr + dg + db
              totalLuma += dl
              count += 1
              x += safeColumnStride
            }
            rowOffset += safeRowStride
          }
        }
      }

      guard count > 0 else { return 255 }
      return (Double(totalColor) * (0.42 / 3.0) + Double(totalLuma) * (0.58 / 1000.0)) / Double(count)
    }

    func copyRows(
      startRow: Int,
      rowCount: Int,
      into destination: inout [UInt8],
      destinationRow: Int
    ) {
      guard rowCount > 0 else { return }

      let srcOffset = startRow * bytesPerRow
      let dstOffset = destinationRow * bytesPerRow
      let byteCount = rowCount * bytesPerRow
      buffer.pixels.withUnsafeBytes { srcRaw in
        destination.withUnsafeMutableBytes { dstRaw in
          guard let srcBase = srcRaw.baseAddress, let dstBase = dstRaw.baseAddress else { return }
          memcpy(dstBase.advanced(by: dstOffset), srcBase.advanced(by: srcOffset), byteCount)
        }
      }
    }

    func makeCGImage() -> CGImage? {
      Self.makeCGImage(width: width, height: height, bytesPerRow: bytesPerRow, pixels: pixels)
    }

    func makeLumaPlane() -> ScrollingCaptureLumaPlane {
      ScrollingCaptureLumaPlane(rgbaPixels: pixels, width: width, height: height, bytesPerRow: bytesPerRow)
    }

    func makeCroppedCGImage(
      xStart: Int,
      xEnd: Int,
      startRow: Int,
      rowCount: Int
    ) -> CGImage? {
      let safeXStart = max(0, xStart)
      let safeXEnd = min(width, xEnd)
      let safeStartRow = max(0, startRow)
      let safeRowCount = min(rowCount, height - safeStartRow)

      guard safeXStart < safeXEnd, safeRowCount > 0 else { return nil }

      let croppedWidth = safeXEnd - safeXStart
      let croppedBytesPerRow = croppedWidth * 4
      var croppedPixels = [UInt8](repeating: 0, count: safeRowCount * croppedBytesPerRow)
      let srcBytesPerRow = bytesPerRow

      buffer.pixels.withUnsafeBytes { srcRaw in
        croppedPixels.withUnsafeMutableBytes { dstRaw in
          guard let srcBase = srcRaw.baseAddress, let dstBase = dstRaw.baseAddress else { return }
          for localRow in 0..<safeRowCount {
            let sourceIndex = (safeStartRow + localRow) * srcBytesPerRow + safeXStart * 4
            let destinationIndex = localRow * croppedBytesPerRow
            memcpy(dstBase.advanced(by: destinationIndex), srcBase.advanced(by: sourceIndex), croppedBytesPerRow)
          }
        }
      }

      return Self.makeCGImage(
        width: croppedWidth,
        height: safeRowCount,
        bytesPerRow: croppedBytesPerRow,
        pixels: croppedPixels
      )
    }

    static func makeCGImage(
      width: Int,
      height: Int,
      bytesPerRow: Int,
      pixels: [UInt8]
    ) -> CGImage? {
      let data = Data(pixels) as CFData
      guard let provider = CGDataProvider(data: data) else { return nil }

      let bitmapInfo = CGBitmapInfo(rawValue:
        CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
      )

      return CGImage(
        width: width,
        height: height,
        bitsPerComponent: 8,
        bitsPerPixel: 32,
        bytesPerRow: bytesPerRow,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: bitmapInfo,
        provider: provider,
        decode: nil,
        shouldInterpolate: false,
        intent: .defaultIntent
      )
    }
  }

  private struct ContentSlice {
    let id: UInt64
    let raster: RasterImage
    let startRow: Int
    let rowCount: Int
  }

  private struct Match {
    let direction: ScrollingCaptureMergeDirection
    let deltaY: Int
    let pixelScore: Double
    let totalScore: Double
    let strongBandCount: Int
    let bandCount: Int
    let worstBandScore: Double
    let bandVariance: Double
    /// True when the frames themselves confirmed this offset across the whole
    /// overlap, rather than it merely scoring well.
    var confirmedByFrames = false
    /// True when the overlap was blank page and the offset is only the distance
    /// the scroll was asked to travel: the frames could not tell it apart from
    /// a page that did not move.
    var isBlankOverlap = false
  }

  private struct MatchSearchResult {
    let best: Match
    let runnerUp: Match?
  }

  private struct OverlapMetrics {
    let averageDifference: Double
    let strongBandCount: Int
    let bandCount: Int
    let worstDifference: Double
    let variance: Double
  }

  private struct VisionAlignmentEstimate {
    let deltaY: Int
    let agreementCount: Int
    let observedCount: Int
    let deltaSpread: Int
  }

  private struct BestMatchEvaluation {
    let match: Match?
    let searchRunnerUp: Match?
  }

  /// Per-pair, per-region cache of `OverlapMetrics` strictly scoped to a single `append` call.
  private nonisolated final class OverlapMetricsCache {
    private var bottomCache: [Int: OverlapMetrics?] = [:]
    private var topCache: [Int: OverlapMetrics?] = [:]

    func metrics(
      direction: ScrollingCaptureMergeDirection,
      deltaY: Int,
      compute: () -> OverlapMetrics?
    ) -> OverlapMetrics? {
      switch direction {
      case .appendFromBottom:
        if let cached = bottomCache[deltaY] { return cached }
        let computed = compute()
        bottomCache[deltaY] = computed
        return computed
      case .appendFromTop:
        if let cached = topCache[deltaY] { return cached }
        let computed = compute()
        topCache[deltaY] = computed
        return computed
      case .unresolved:
        return nil
      }
    }
  }

  /// The offset verification for one frame pair, shared by every search of
  /// that pair. The plan depends only on the pair and the regions left out of
  /// it, and the sweeps of the guided and recovery searches ask about the same
  /// offsets again.
  private nonisolated final class OffsetVerification {
    private let plan: ScrollingCaptureOffsetVerifier.Plan?
    private var verdicts: [ScrollingCaptureOffsetVerifier.Verdict?]

    init(plan: ScrollingCaptureOffsetVerifier.Plan?, maximumOffset: Int) {
      self.plan = plan
      verdicts = Array(repeating: nil, count: max(0, maximumOffset) + 1)
    }

    func verdict(_ offset: Int) -> ScrollingCaptureOffsetVerifier.Verdict {
      guard let plan else { return .noEvidence }
      guard verdicts.indices.contains(offset) else { return plan.verdict(offset: offset) }
      if let known = verdicts[offset] { return known }
      let verdict = plan.verdict(offset: offset)
      verdicts[offset] = verdict
      return verdict
    }

    func fastPathConsensus(offset: Int) -> ScrollingCaptureOffsetVerifier.FastPathConsensus? {
      plan?.fastPathConsensus(offset: offset, bandCount: 3)
    }

    func competingOffsetPeaks(
      excluding candidate: Int,
      exclusionRadius: Int,
      in range: ClosedRange<Int>,
      competingMatchingFraction: Double = 0.35
    ) -> [Int]? {
      plan?.competingOffsetPeaks(
        excluding: candidate,
        exclusionRadius: exclusionRadius,
        in: range,
        competingMatchingFraction: competingMatchingFraction
      )
    }

    func tightMatchingFraction(offset: Int, tolerance: Int = 10) -> Double {
      plan?.tightMatchingFraction(offset: offset, tolerance: tolerance) ?? 1.0
    }

    var isVisuallyStationaryNonBlank: Bool {
      guard let plan else { return false }
      return plan.totalRowsWithContent >= ScrollingCaptureOffsetVerifier.minimumInformativeRows
        && plan.totalInformativeRows == 0
        && plan.totalChangedSamples <= 12
    }
  }

  private var baseRaster: RasterImage?
  private var lastRaster: RasterImage?
  private var contentSlices: [ContentSlice] = []
  private var headerHeight = 0
  private var footerHeight = 0
  private var leadingStaticWidth = 0
  private var trailingStaticWidth = 0
  private var mergeDirection: ScrollingCaptureMergeDirection = .unresolved
  private var cachedMergedImage: CGImage?
  private var lastMatch: Match?
  private var matchNotFoundCount = 0
  /// First row of `lastRaster` that belongs to the output but is not committed
  /// yet; the tail runs from here to the bottom of the content area. Pages fade
  /// or dim content near the bottom edge for as long as it sits there, so rows
  /// are only committed once a later frame has carried them `edgeClearance`
  /// rows clear of that edge. Until then they are rendered from the newest
  /// frame, along with the footer band below them.
  ///
  /// Anchored to its first row rather than stored as a count, so a footer
  /// estimate that grows mid-capture shortens the tail instead of shifting it.
  private var tailStartRow: Int?
  private var lastLuma: ScrollingCaptureLumaPlane?
  /// Votes on which rows are fixed chrome, gathered across frame pairs that
  /// moved.
  private var stickyVotes = ScrollingCaptureStickyEdgeAccumulator()
  /// Votes on which side columns stay put, cast column by column.
  private var sideVotes = ScrollingCaptureStickyEdgeAccumulator()
  /// Rounds after which the chrome estimate is frozen for the capture.
  private static let settledStickyRounds = 8
  /// Rows of movement needed before a frame pair can vote on chrome.
  private static let minimumStickyMeasurementDelta = 8
  /// Shortest travel worth committing. Below this a step is indistinguishable
  /// from the jitter a page shows while it settles.
  private static let minimumConfirmedDelta = 18
  /// Rows appended in a row over blank page, where the frames cannot tell a
  /// scroll from a page that stopped. Bounded so a page that ends in white
  /// space, or a selection over a blank area, still reaches its end.
  private var consecutiveBlankRows = 0
  /// Deepest bottom-edge treatment measured on this page, in pixels.
  private var measuredDimmedDepth: Int?
  private var dimmingMeasurementCount = 0

  /// Pages that show no measurable treatment still keep a little lag, which
  /// absorbs a partly drawn row at the boundary.
  private static let minimumEdgeClearance = 80
  /// Added to the measured depth, since its last rows are the least certain.
  private static let edgeClearanceMargin = 60
  /// Rows of movement needed before a frame pair can say anything about the
  /// edge treatment.
  private static let minimumDimmingMeasurementDelta = 8
  /// Measurements after which the depth estimate is treated as settled.
  private static let maximumDimmingMeasurements = 8

  let useConditionalVision: Bool

  private(set) var acceptedFrameCount = 0
  private(set) var outputRevision = 0
  private var nextSliceIdentifier: UInt64 = 1
  private let previewTileCache = ScrollingCapturePreviewTileCache()
  private var activeTraceContext: ScrollingCaptureSignpost.Context = .none

  init(useConditionalVision: Bool = true) {
    self.useConditionalVision = useConditionalVision
  }

  /// True when the latest appended rows crossed a blank region estimated from
  /// scroll events rather than visually verified content.
  var hasUnverifiedBlankTravel: Bool {
    consecutiveBlankRows > 0
  }

  var previewCacheStats: ScrollingCapturePreviewTileCache.Stats {
    previewTileCache.stats
  }

  private func allocateSliceID() -> UInt64 {
    let id = nextSliceIdentifier
    nextSliceIdentifier += 1
    return id
  }

  /// The newest accepted frame, for diagnostics: the pair that failed to align
  /// is this frame and the one the commit brought in.
  func lastAcceptedImage() -> CGImage? {
    lastRaster?.makeCGImage()
  }

  var outputHeight: Int {
    renderedSlices.reduce(0) { $0 + $1.rowCount }
  }

  /// Moving content height inside a single viewport, excluding detected fixed header,
  /// fixed footer, and bottom-edge fade depth.
  var usableContentHeight: Int {
    guard let baseRaster else { return 0 }
    let fade = min(measuredDimmedDepth ?? 0, max(0, baseRaster.height - headerHeight - footerHeight) / 3)
    return max(1, baseRaster.height - headerHeight - footerHeight - fade)
  }

  #if SCROLL_CAPTURE_BENCHMARK
  /// Output row at the start of each rendered slice after the first.
  var benchmarkSeamRows: [Int] {
    var row = 0
    return renderedSlices.filter { $0.rowCount > 0 }.dropLast().map {
      row += $0.rowCount
      return row
    }
  }
  #endif

  private var tailRowCount: Int {
    guard let tailStartRow, let lastRaster else { return 0 }
    return max(0, lastRaster.height - footerHeight - tailStartRow)
  }

  private var chromeHasSettled: Bool {
    stickyVotes.rounds >= Self.settledStickyRounds
  }

  private var sidesHaveSettled: Bool {
    sideVotes.rounds >= Self.settledStickyRounds
  }

  func start(
    with image: CGImage,
    traceContext: ScrollingCaptureSignpost.Context = .none
  ) -> ScrollingCaptureStitchUpdate? {
    let previousTraceContext = activeTraceContext
    activeTraceContext = traceContext
    defer { activeTraceContext = previousTraceContext }
    guard let raster = RasterImage(cgImage: image, traceContext: traceContext) else { return nil }

    baseRaster = raster
    lastRaster = raster
    contentSlices = [ContentSlice(id: allocateSliceID(), raster: raster, startRow: 0, rowCount: raster.height)]
    headerHeight = 0
    footerHeight = 0
    leadingStaticWidth = 0
    trailingStaticWidth = 0
    mergeDirection = .unresolved
    cachedMergedImage = image
    lastMatch = nil
    matchNotFoundCount = 0
    tailStartRow = nil
    lastLuma = nil
    stickyVotes = ScrollingCaptureStickyEdgeAccumulator()
    sideVotes = ScrollingCaptureStickyEdgeAccumulator()
    measuredDimmedDepth = nil
    dimmingMeasurementCount = 0
    consecutiveBlankRows = 0
    acceptedFrameCount = 1
    outputRevision = 1
    previewTileCache.reset()

    return ScrollingCaptureStitchUpdate(
      outcome: .initialized,
      mergedImage: image,
      acceptedFrameCount: acceptedFrameCount,
      outputHeight: outputHeight,
      matchFailureCount: matchNotFoundCount,
      mergeDirection: mergeDirection,
      likelyReachedBoundary: false,
      safety: .confirmed,
      alignmentDebug: ScrollingCaptureAlignmentDebugInfo(
        path: .initialFrame,
        usedVisionEstimate: false,
        confidence: 1,
        pixelScore: nil,
        totalScore: nil,
        appendDeltaY: nil,
        visionAgreementCount: 0
      ),
      outputRevision: outputRevision,
      usableContentHeight: usableContentHeight
    )
  }

  func append(
    _ image: CGImage,
    maxOutputHeight: Int,
    expectedSignedDeltaPixels: Int? = nil,
    renderMergedImage: Bool = true,
    allowsSettledPartialStep: Bool = false,
    requiresExpectedTravel: Bool = false,
    traceContext: ScrollingCaptureSignpost.Context = .none
  ) -> ScrollingCaptureStitchUpdate? {
    let previousTraceContext = activeTraceContext
    activeTraceContext = traceContext
    defer { activeTraceContext = previousTraceContext }
    guard let lastRaster, let baseRaster else { return start(with: image, traceContext: traceContext) }
    guard let raster = RasterImage(cgImage: image, traceContext: traceContext) else { return nil }
    let expectedDeltaPixels = expectedSignedDeltaPixels.map(abs)
    guard raster.width == lastRaster.width, raster.height == lastRaster.height else {
      matchNotFoundCount += 1
      return currentUpdate(outcome: .ignoredAlignmentFailed, includeMergedImage: renderMergedImage)
    }

    let previousLuma: ScrollingCaptureLumaPlane
    if let cachedLuma = lastLuma {
      previousLuma = cachedLuma
    } else {
      let computed = lastRaster.makeLumaPlane()
      self.lastLuma = computed
      previousLuma = computed
    }
    let currentLuma = raster.makeLumaPlane()
    // Until the votes settle, this pair's own estimate keeps chrome that has
    // not been voted in yet out of the matching region. Static side columns,
    // such as a window sidebar, never match at a real scroll offset and would
    // dilute every score. They are found first, because a sidebar stays put in
    // every row and would otherwise make ordinary rows look like chrome.
    let pairStaticSides = sidesHaveSettled
      ? ScrollingCaptureStaticSides.none
      : ScrollingCaptureStickyEdgeDetector.detectSides(
        previous: previousLuma,
        current: currentLuma,
        rowStart: headerHeight,
        rowEnd: raster.height - footerHeight
      )
    let inferredLeadingStaticWidth = max(leadingStaticWidth, pairStaticSides.leading)
    let inferredTrailingStaticWidth = max(trailingStaticWidth, pairStaticSides.trailing)
    // Chrome comes from votes only. A single frame pair is a poor witness: on a
    // page with large flat areas it reports bands hundreds of pixels deep that
    // are not there, which shrinks the searchable content area until a long
    // scroll has no overlap left to match.
    let inferredHeaderHeight = headerHeight
    let inferredFooterHeight = footerHeight
    let verification = makeOffsetVerification(
      previousLuma: previousLuma,
      currentLuma: currentLuma,
      headerHeight: inferredHeaderHeight,
      footerHeight: inferredFooterHeight,
      leadingStaticWidth: inferredLeadingStaticWidth,
      trailingStaticWidth: inferredTrailingStaticWidth
    )
    let metricsCache = OverlapMetricsCache()
    let frameDifference = contentDifference(
      previous: lastRaster,
      current: raster,
      headerHeight: inferredHeaderHeight,
      footerHeight: inferredFooterHeight,
      leadingStaticWidth: inferredLeadingStaticWidth,
      trailingStaticWidth: inferredTrailingStaticWidth
    )

    // Check outside the sampled margins before declaring a frame stationary
    // or breaking a tie. A confirmed fast step needs no extra scan.
    lazy var exactDelta: Int? = {
      guard !requiresExpectedTravel, let delta = lastRaster.exactScrollDelta(to: raster),
            delta >= Self.minimumConfirmedDelta else { return nil }
      if let expectedDeltaPixels, !Self.matchesStep(delta, expected: expectedDeltaPixels) { return nil }
      return delta
    }()

    // Fast path for visually stationary non-blank frames: when the full 160x64
    // verification grid confirms content exists, zero informative rows moved,
    // <=12 samples changed across the entire content area (tolerating a blinking
    // caret), and RGB+luma content difference is < 1.5, skip Vision + broad search
    // + sweep and return `ignoredNoMovement` immediately. Blank pages
    // (`totalRowsWithContent < 4`) bypass this so blank-overlap travel still works.
    if useConditionalVision,
       frameDifference < 1.5,
       verification.isVisuallyStationaryNonBlank,
       exactDelta == nil
    {
      return currentUpdate(
        outcome: .ignoredNoMovement,
        includeMergedImage: renderMergedImage,
        likelyReachedBoundary: true,
        alignmentDebug: ScrollingCaptureAlignmentDebugInfo(
          path: .duplicateBoundary,
          usedVisionEstimate: false,
          didInvokeVision: false,
          confidence: 1,
          pixelScore: nil,
          totalScore: nil,
          appendDeltaY: nil,
          visionAgreementCount: 0
        )
      )
    }

    let fadeIsSettledForFastPath = dimmingMeasurementCount >= Self.maximumDimmingMeasurements
      || (dimmingMeasurementCount >= 1 && (measuredDimmedDepth ?? 0) == 0)
    let canAttemptFastPathWithoutVision =
      useConditionalVision
      && !allowsSettledPartialStep
      && !requiresExpectedTravel
      && matchNotFoundCount == 0
      && consecutiveBlankRows == 0
      && mergeDirection != .unresolved
      && fadeIsSettledForFastPath
      && frameDifference >= 12.0
      && (expectedDeltaPixels ?? 0) >= Self.minimumConfirmedDelta

    var visionAlignmentEstimate: VisionAlignmentEstimate?
    var didInvokeVision = false
    let matchingExpectedDelta: Int?
    let fastGuidedMatch: Match?
    var alignmentPath: ScrollingCaptureAlignmentPath = .fastGuided
    var match: Match?
    var confirmedFastPathWithoutVision = false

    if canAttemptFastPathWithoutVision {
      matchingExpectedDelta = expectedSignedDeltaPixels
      let fastEvaluation = bestMatch(
        previous: lastRaster,
        current: raster,
        verification: verification,
        metricsCache: metricsCache,
        requiresExpectedTravel: requiresExpectedTravel,
        headerHeight: inferredHeaderHeight,
        footerHeight: inferredFooterHeight,
        leadingStaticWidth: inferredLeadingStaticWidth,
        trailingStaticWidth: inferredTrailingStaticWidth,
        expectedSignedDeltaPixels: matchingExpectedDelta,
        requestedDeltaPixels: expectedDeltaPixels,
        visionAlignmentEstimate: nil,
        searchMode: .guided
      )
      fastGuidedMatch = fastEvaluation.match

      let contentHeight = raster.height - inferredHeaderHeight - inferredFooterHeight
      let broadRange = broadDeltaRange(
        for: contentHeight,
        expectedDeltaPixels: expectedDeltaPixels,
        visionAlignmentEstimate: nil,
        searchMode: .guided
      )

      if let candidate = fastGuidedMatch,
         let expectedDeltaPixels,
         let broadRange,
         fastPathConfirmsWithoutVision(
           previous: lastRaster,
           current: raster,
           metricsCache: metricsCache,
           candidate: candidate,
           runnerUp: fastEvaluation.searchRunnerUp,
           expectedDeltaPixels: expectedDeltaPixels,
           headerHeight: inferredHeaderHeight,
           footerHeight: inferredFooterHeight,
           leadingStaticWidth: inferredLeadingStaticWidth,
           trailingStaticWidth: inferredTrailingStaticWidth,
           broadRange: broadRange,
           verification: verification
         )
      {
        match = candidate
        alignmentPath = .fastGuided
        confirmedFastPathWithoutVision = true
      } else {
        // Any remaining doubt runs the full Vision path before touching stitcher state.
        didInvokeVision = true
        visionAlignmentEstimate = estimateVisionAlignment(
          previous: lastRaster,
          current: raster,
          headerHeight: inferredHeaderHeight,
          footerHeight: inferredFooterHeight,
          leadingStaticWidth: inferredLeadingStaticWidth,
          trailingStaticWidth: inferredTrailingStaticWidth
        )
        match = fastGuidedMatch
      }
    } else {
      didInvokeVision = true
      visionAlignmentEstimate = estimateVisionAlignment(
        previous: lastRaster,
        current: raster,
        headerHeight: inferredHeaderHeight,
        footerHeight: inferredFooterHeight,
        leadingStaticWidth: inferredLeadingStaticWidth,
        trailingStaticWidth: inferredTrailingStaticWidth
      )
      // A wheel request is an upper bound at the end of a scroll area. Only a
      // viewport independently verified as settled may use a smaller visual prior.
      if allowsSettledPartialStep,
         let expectedDeltaPixels,
         let estimate = visionAlignmentEstimate,
         estimate.agreementCount >= 2,
         estimate.deltaY > 0, estimate.deltaY < expectedDeltaPixels {
        matchingExpectedDelta = estimate.deltaY * ((expectedSignedDeltaPixels ?? 0) < 0 ? -1 : 1)
      } else {
        matchingExpectedDelta = expectedSignedDeltaPixels
      }
      fastGuidedMatch = bestMatch(
        previous: lastRaster,
        current: raster,
        verification: verification,
        metricsCache: metricsCache,
        requiresExpectedTravel: requiresExpectedTravel,
        headerHeight: inferredHeaderHeight,
        footerHeight: inferredFooterHeight,
        leadingStaticWidth: inferredLeadingStaticWidth,
        trailingStaticWidth: inferredTrailingStaticWidth,
        expectedSignedDeltaPixels: matchingExpectedDelta,
        requestedDeltaPixels: expectedDeltaPixels,
        visionAlignmentEstimate: nil,
        searchMode: .guided
      ).match
      match = fastGuidedMatch
    }

    let confirmedExpectedStep = confirmedFastPathWithoutVision && match?.deltaY == expectedDeltaPixels
    // A single line after a long scroll can look like a duplicate boundary.
    // Keep the full overlap proof for that check and for sticky-edge voting.
    let fullOverlapDelta = confirmedExpectedStep ? nil : exactDelta
    if let fullOverlapDelta {
      match = Match(
        direction: .appendFromBottom, deltaY: fullOverlapDelta, pixelScore: 0, totalScore: 0,
        strongBandCount: 1, bandCount: 1, worstBandScore: 0, bandVariance: 0, confirmedByFrames: true
      )
    } else if !confirmedFastPathWithoutVision {
      let strongVisionMovement = hasStrongVisionMovement(visionAlignmentEstimate)

      if
        frameDifference < 8.5,
        !strongVisionMovement,
        fastGuidedMatch == nil
      {
        return currentUpdate(
          outcome: .ignoredNoMovement,
          includeMergedImage: renderMergedImage,
          likelyReachedBoundary: true,
          alignmentDebug: ScrollingCaptureAlignmentDebugInfo(
            path: .duplicateBoundary,
            usedVisionEstimate: visionAlignmentEstimate != nil,
            didInvokeVision: didInvokeVision,
            confidence: 1,
            pixelScore: nil,
            totalScore: nil,
            appendDeltaY: nil,
            visionAgreementCount: 0
          )
        )
      }

      if shouldValidateFastGuidedMatch(match, visionAlignmentEstimate: visionAlignmentEstimate) {
        let guidedVisionMatch = bestMatch(
          previous: lastRaster,
          current: raster,
          verification: verification,
          metricsCache: metricsCache,
          requiresExpectedTravel: requiresExpectedTravel,
          headerHeight: inferredHeaderHeight,
          footerHeight: inferredFooterHeight,
          leadingStaticWidth: inferredLeadingStaticWidth,
          trailingStaticWidth: inferredTrailingStaticWidth,
          expectedSignedDeltaPixels: matchingExpectedDelta,
          requestedDeltaPixels: expectedDeltaPixels,
          visionAlignmentEstimate: visionAlignmentEstimate,
          searchMode: .guided
        ).match

        if let guidedVisionMatch {
          match = guidedVisionMatch
          alignmentPath = .guidedVision
        } else if match == nil || !fastGuidedMatchDisagreesWithVision(match, visionAlignmentEstimate: visionAlignmentEstimate) {
          match = fastGuidedMatch
          alignmentPath = .fastGuided
        } else {
          match = nil
        }
      }

      if match == nil {
        match = bestMatch(
          previous: lastRaster,
          current: raster,
          verification: verification,
          metricsCache: metricsCache,
          requiresExpectedTravel: requiresExpectedTravel,
          headerHeight: inferredHeaderHeight,
          footerHeight: inferredFooterHeight,
          leadingStaticWidth: inferredLeadingStaticWidth,
          trailingStaticWidth: inferredTrailingStaticWidth,
          expectedSignedDeltaPixels: matchingExpectedDelta,
          requestedDeltaPixels: expectedDeltaPixels,
          visionAlignmentEstimate: visionAlignmentEstimate,
          searchMode: .recovery
        ).match
        alignmentPath = .recoveryVision
      }
    }

    if
      let expectedDeltaPixels,
      expectedDeltaPixels > 0,
      let candidate = match,
      // The frames confirmed this offset across the whole overlap, which beats
      // any expectation about how far the page should have travelled: a page
      // often moves less than it was asked to, and a short move that the frames
      // confirm is real content, not a mid-scroll frame.
      !candidate.confirmedByFrames,
      !isVerifiedSettledPartialMatch(candidate, expectedDeltaPixels: expectedDeltaPixels,
        visionAlignmentEstimate: visionAlignmentEstimate, allowed: allowsSettledPartialStep),
      stronglyContradictsKnownStep(
        candidate,
        expectedDeltaPixels: expectedDeltaPixels,
        visionAlignmentEstimate: visionAlignmentEstimate
      )
    {
      matchNotFoundCount += 1
      return currentUpdate(
        outcome: .ignoredAlignmentFailed,
        includeMergedImage: renderMergedImage,
        alignmentDebug: ScrollingCaptureAlignmentDebugInfo(
          path: .alignmentFailed,
          usedVisionEstimate: visionAlignmentEstimate != nil,
          didInvokeVision: didInvokeVision,
          confidence: matcherConfidence(for: candidate),
          pixelScore: candidate.pixelScore,
          totalScore: candidate.totalScore,
          appendDeltaY: candidate.deltaY,
          visionAgreementCount: visionAlignmentEstimate?.agreementCount ?? 0
        )
      )
    }

    if isLikelyDuplicateBoundary(
      frameDifference: frameDifference,
      match: match,
      expectedDeltaPixels: expectedDeltaPixels,
      visionAlignmentEstimate: visionAlignmentEstimate
    ), fullOverlapDelta == nil {
      return currentUpdate(
        outcome: .ignoredNoMovement,
        includeMergedImage: renderMergedImage,
        likelyReachedBoundary: true,
        alignmentDebug: ScrollingCaptureAlignmentDebugInfo(
          path: .duplicateBoundary,
          usedVisionEstimate: visionAlignmentEstimate != nil,
          didInvokeVision: didInvokeVision,
          confidence: match.map { matcherConfidence(for: $0) } ?? 1,
          pixelScore: match?.pixelScore,
          totalScore: match?.totalScore,
          appendDeltaY: nil,
          visionAgreementCount: visionAlignmentEstimate?.agreementCount ?? 0
        )
      )
    }

    guard let match else {
      matchNotFoundCount += 1
      return currentUpdate(
        outcome: .ignoredAlignmentFailed,
        includeMergedImage: renderMergedImage,
        alignmentDebug: ScrollingCaptureAlignmentDebugInfo(
          path: .alignmentFailed,
          usedVisionEstimate: visionAlignmentEstimate != nil,
          didInvokeVision: didInvokeVision,
          confidence: 0,
          pixelScore: nil,
          totalScore: nil,
          appendDeltaY: nil,
          visionAgreementCount: visionAlignmentEstimate?.agreementCount ?? 0
        )
      )
    }

    // Blank page scrolling past and blank page standing still look the same.
    // Crossing up to one viewport of it keeps a capture moving over a gap
    // between sections; past that it is treated as the end, or a page that
    // ends in white space would be extended with blank rows until the height
    // limit, and Auto Scroll would never see the end.
    if match.isBlankOverlap,
       consecutiveBlankRows + match.deltaY > blankCrossingLimit(frameHeight: raster.height) {
      return currentUpdate(
        outcome: .ignoredNoMovement,
        includeMergedImage: renderMergedImage,
        likelyReachedBoundary: true,
        safety: .tentative(reason: "blank-overlap-limit"),
        alignmentDebug: ScrollingCaptureAlignmentDebugInfo(
          path: .duplicateBoundary,
          usedVisionEstimate: visionAlignmentEstimate != nil,
          didInvokeVision: didInvokeVision,
          confidence: matcherConfidence(for: match),
          pixelScore: match.pixelScore,
          totalScore: match.totalScore,
          appendDeltaY: nil,
          visionAgreementCount: visionAlignmentEstimate?.agreementCount ?? 0
        )
      )
    }

    let previousFooterHeight = footerHeight
    let wasDirectionUnresolved = mergeDirection == .unresolved
    if match.isBlankOverlap {
      // Blank-overlap estimates must never train chrome/side/fade detectors or
      // accelerate subsequent matching; only bootstrap slices if direction was unresolved.
      if mergeDirection == .unresolved {
        mergeDirection = match.direction
        bootstrapContentSlices(with: baseRaster)
      }
    } else {
      // If the entire overlap moved, text that repeats at the same screen
      // position is not evidence of a fixed header or footer. Counting it
      // would progressively shrink the space available for the next step.
      let votedStickyEdges = fullOverlapDelta == nil ? voteOnStickyEdgesIfNeeded(
        previous: previousLuma,
        current: currentLuma,
        deltaY: match.deltaY,
        columnStart: inferredLeadingStaticWidth,
        columnEnd: raster.width - inferredTrailingStaticWidth
      ) : .none

      measureEdgeDimmingIfNeeded(
        previous: previousLuma,
        current: currentLuma,
        deltaY: match.deltaY,
        headerHeight: max(inferredHeaderHeight, votedStickyEdges.top),
        footerHeight: max(inferredFooterHeight, votedStickyEdges.bottom),
        leadingStaticWidth: inferredLeadingStaticWidth,
        trailingStaticWidth: inferredTrailingStaticWidth
      )

      // Side columns only steer matching, never where strips are cut, so they can
      // keep growing with the votes.
      let votedStaticSides = voteOnStaticSidesIfNeeded(
        previous: previousLuma,
        current: currentLuma,
        deltaY: match.deltaY,
        rowStart: max(inferredHeaderHeight, votedStickyEdges.top),
        rowEnd: raster.height - max(inferredFooterHeight, votedStickyEdges.bottom)
      )

      if mergeDirection == .unresolved {
        mergeDirection = match.direction
        headerHeight = max(inferredHeaderHeight, votedStickyEdges.top)
        footerHeight = max(inferredFooterHeight, votedStickyEdges.bottom)
        leadingStaticWidth = max(inferredLeadingStaticWidth, votedStaticSides.leading)
        trailingStaticWidth = max(inferredTrailingStaticWidth, votedStaticSides.trailing)
        bootstrapContentSlices(with: baseRaster)
      } else {
        // Chrome only grows, and stops changing once the votes settle: any strip
        // cut with a band too short repeats that chrome down the capture.
        headerHeight = max(headerHeight, votedStickyEdges.top)
        footerHeight = max(footerHeight, votedStickyEdges.bottom)
        leadingStaticWidth = max(leadingStaticWidth, votedStaticSides.leading)
        trailingStaticWidth = max(trailingStaticWidth, votedStaticSides.trailing)
      }
    }
    let chromeMutatedSlices = footerHeight != previousFooterHeight || wasDirectionUnresolved

    let remainingHeight = maxOutputHeight - outputHeight
    guard remainingHeight > 0 else {
      if chromeMutatedSlices {
        outputRevision += 1
        cachedMergedImage = nil
      }
      return currentUpdate(
        outcome: .reachedHeightLimit,
        includeMergedImage: renderMergedImage,
        safety: match.isBlankOverlap ? .tentative(reason: "blank-overlap-estimated") : nil,
        alignmentDebug: makeAlignmentDebugInfo(
          for: match,
          path: .heightLimit,
          usedVisionEstimate: visionAlignmentEstimate != nil,
          didInvokeVision: didInvokeVision,
          visionAlignmentEstimate: visionAlignmentEstimate
        )
      )
    }

    let acceptedDelta = min(match.deltaY, remainingHeight)
    guard sliceStartRow(for: match.direction, in: raster, deltaY: match.deltaY) != nil else {
      matchNotFoundCount += 1
      if chromeMutatedSlices {
        outputRevision += 1
        cachedMergedImage = nil
      }
      return currentUpdate(
        outcome: .ignoredAlignmentFailed,
        includeMergedImage: renderMergedImage,
        alignmentDebug: ScrollingCaptureAlignmentDebugInfo(
          path: .alignmentFailed,
          usedVisionEstimate: visionAlignmentEstimate != nil,
          didInvokeVision: didInvokeVision,
          confidence: 0,
          pixelScore: match.pixelScore,
          totalScore: match.totalScore,
          appendDeltaY: nil,
          visionAgreementCount: visionAlignmentEstimate?.agreementCount ?? 0
        )
      )
    }

    advanceTail(from: lastRaster, to: raster, deltaY: match.deltaY, acceptedDelta: acceptedDelta)
    self.lastRaster = raster
    self.lastLuma = currentLuma
    if !match.isBlankOverlap {
      self.lastMatch = Match(
        direction: match.direction,
        deltaY: acceptedDelta,
        pixelScore: match.pixelScore,
        totalScore: match.totalScore,
        strongBandCount: match.strongBandCount,
        bandCount: match.bandCount,
        worstBandScore: match.worstBandScore,
        bandVariance: match.bandVariance
      )
    }
    self.matchNotFoundCount = 0
    consecutiveBlankRows = match.isBlankOverlap ? consecutiveBlankRows + acceptedDelta : 0
    acceptedFrameCount += 1
    outputRevision += 1
    cachedMergedImage = nil

    let outcome: ScrollingCaptureStitchOutcome = acceptedDelta < match.deltaY
      ? .reachedHeightLimit
      : .appended(deltaY: acceptedDelta)

    return currentUpdate(
      outcome: outcome,
      includeMergedImage: renderMergedImage,
      safety: match.isBlankOverlap ? .tentative(reason: "blank-overlap-estimated") : nil,
      alignmentDebug: makeAlignmentDebugInfo(
        for: match,
        path: acceptedDelta < match.deltaY ? .heightLimit : alignmentPath,
        usedVisionEstimate: visionAlignmentEstimate != nil,
        didInvokeVision: didInvokeVision,
        visionAlignmentEstimate: visionAlignmentEstimate,
        appendDeltaY: acceptedDelta
      )
    )
  }

  func mergedImage(
    traceContext: ScrollingCaptureSignpost.Context? = nil
  ) -> CGImage? {
    if let cachedMergedImage {
      return cachedMergedImage
    }

    let interval = ScrollingCaptureSignpost.begin(
      "Render full image",
      context: traceContext ?? activeTraceContext
    )
    defer { ScrollingCaptureSignpost.end(interval) }
    guard let baseRaster else { return nil }
    let slices = renderedSlices
    let width = baseRaster.width
    let bytesPerRow = baseRaster.bytesPerRow
    let height = slices.reduce(0) { $0 + $1.rowCount }
    guard height > 0 else { return nil }

    var mergedPixels = [UInt8](repeating: 0, count: height * bytesPerRow)
    var destinationRow = 0

    for slice in slices {
      slice.raster.copyRows(
        startRow: slice.startRow,
        rowCount: slice.rowCount,
        into: &mergedPixels,
        destinationRow: destinationRow
      )
      destinationRow += slice.rowCount
    }

    cachedMergedImage = RasterImage.makeCGImage(
      width: width,
      height: height,
      bytesPerRow: bytesPerRow,
      pixels: mergedPixels
    )
    return cachedMergedImage
  }

  /// Builds an immutable O(1) snapshot of the stitcher's committed slices,
  /// mutable tail, and footer for off-queue preview rendering.
  func makePreviewSnapshot() -> ScrollingCapturePreviewSnapshot? {
    guard let baseRaster else { return nil }

    var committed: [ScrollingCapturePreviewSlice] = []
    committed.reserveCapacity(contentSlices.count)
    var totalHeight = 0

    for slice in contentSlices where slice.rowCount > 0 {
      committed.append(
        ScrollingCapturePreviewSlice(
          id: slice.id,
          buffer: slice.raster.buffer,
          startRow: slice.startRow,
          rowCount: slice.rowCount
        )
      )
      totalHeight += slice.rowCount
    }

    var tailSlice: ScrollingCapturePreviewSlice?
    var footerSlice: ScrollingCapturePreviewSlice?
    if mergeDirection != .unresolved, let lastRaster {
      let contentBottom = lastRaster.height - footerHeight
      let currentTailRowCount = tailRowCount
      if currentTailRowCount > 0 {
        tailSlice = ScrollingCapturePreviewSlice(
          id: 0,
          buffer: lastRaster.buffer,
          startRow: contentBottom - currentTailRowCount,
          rowCount: currentTailRowCount
        )
        totalHeight += currentTailRowCount
      }
      if footerHeight > 0 {
        footerSlice = ScrollingCapturePreviewSlice(
          id: 0,
          buffer: lastRaster.buffer,
          startRow: contentBottom,
          rowCount: footerHeight
        )
        totalHeight += footerHeight
      }
    }

    guard totalHeight > 0 else { return nil }
    return ScrollingCapturePreviewSnapshot(
      outputRevision: outputRevision,
      width: baseRaster.width,
      outputHeight: totalHeight,
      committedSlices: committed,
      tailSlice: tailSlice,
      footerSlice: footerSlice
    )
  }

  func previewImage(maxPixelWidth: Int, maxPixelHeight: Int) -> CGImage? {
    guard let snapshot = makePreviewSnapshot() else { return nil }
    return previewTileCache.render(
      snapshot: snapshot,
      maxPixelWidth: maxPixelWidth,
      maxPixelHeight: maxPixelHeight
    )
  }

  private func currentUpdate(
    outcome: ScrollingCaptureStitchOutcome,
    includeMergedImage: Bool = true,
    likelyReachedBoundary: Bool = false,
    safety: ScrollingCaptureStitchSafety? = nil,
    alignmentDebug: ScrollingCaptureAlignmentDebugInfo? = nil
  ) -> ScrollingCaptureStitchUpdate {
    ScrollingCaptureStitchUpdate(
      outcome: outcome,
      mergedImage: includeMergedImage ? mergedImage() : cachedMergedImage,
      acceptedFrameCount: acceptedFrameCount,
      outputHeight: outputHeight,
      matchFailureCount: matchNotFoundCount,
      mergeDirection: mergeDirection,
      likelyReachedBoundary: likelyReachedBoundary,
      safety: safety ?? defaultSafety(for: outcome),
      alignmentDebug: alignmentDebug,
      outputRevision: outputRevision,
      usableContentHeight: usableContentHeight
    )
  }

  private func defaultSafety(for outcome: ScrollingCaptureStitchOutcome) -> ScrollingCaptureStitchSafety {
    switch outcome {
    case .initialized, .appended, .ignoredNoMovement, .reachedHeightLimit:
      return .confirmed
    case .ignoredAlignmentFailed:
      return .unsafe(reason: "alignment-failed")
    }
  }

  private func makeAlignmentDebugInfo(
    for match: Match,
    path: ScrollingCaptureAlignmentPath,
    usedVisionEstimate: Bool,
    didInvokeVision: Bool = false,
    visionAlignmentEstimate: VisionAlignmentEstimate?,
    appendDeltaY: Int? = nil
  ) -> ScrollingCaptureAlignmentDebugInfo {
    ScrollingCaptureAlignmentDebugInfo(
      path: path,
      usedVisionEstimate: usedVisionEstimate,
      didInvokeVision: didInvokeVision,
      confidence: matcherConfidence(for: match),
      pixelScore: match.pixelScore,
      totalScore: match.totalScore,
      appendDeltaY: appendDeltaY,
      visionAgreementCount: visionAlignmentEstimate?.agreementCount ?? 0
    )
  }

  /// A padded footer with only a divider or a small button can stay below
  /// the contrast threshold even after voting settles. Always take the entire
  /// possible footer from the newest frame. The measured clearance applies
  /// above the known footer, so the two reservations can overlap.
  private func commitBoundary(in raster: RasterImage) -> Int {
    let possibleFooter = Int(Double(raster.height) * ScrollingCaptureStickyEdgeDetector.maximumEdgeFraction)
    return raster.height - max(possibleFooter, footerHeight + edgeClearance)
  }

  /// The base frame keeps its header, which is genuine content the first time
  /// it is seen. Its own bottom rows are edge-treated like any other frame's,
  /// so they stay in the tail until a later frame carries them clear.
  private func bootstrapContentSlices(with baseRaster: RasterImage) {
    let tailStart = max(headerHeight + 1, commitBoundary(in: baseRaster))
    tailStartRow = tailStart
    contentSlices = [ContentSlice(id: allocateSliceID(), raster: baseRaster, startRow: 0, rowCount: tailStart)]
  }

  /// Committed slices, then the uncommitted tail and the footer band, both
  /// drawn from the newest accepted frame. Fixed chrome along the bottom is
  /// kept out of every strip, so it appears once, at the end, in the state the
  /// capture finished in.
  private var renderedSlices: [ContentSlice] {
    guard mergeDirection != .unresolved, let lastRaster else { return contentSlices }
    let contentBottom = lastRaster.height - footerHeight
    var slices = contentSlices
    if tailRowCount > 0 {
      slices.append(
        ContentSlice(id: 0, raster: lastRaster, startRow: contentBottom - tailRowCount, rowCount: tailRowCount)
      )
    }
    if footerHeight > 0 {
      slices.append(ContentSlice(id: 0, raster: lastRaster, startRow: contentBottom, rowCount: footerHeight))
    }
    return slices
  }

  /// Votes with frame pairs that really moved until the estimate settles.
  /// - Returns: the chrome the votes support so far.
  private func voteOnStickyEdgesIfNeeded(
    previous: ScrollingCaptureLumaPlane,
    current: ScrollingCaptureLumaPlane,
    deltaY: Int,
    columnStart: Int,
    columnEnd: Int
  ) -> ScrollingCaptureStickyEdges {
    if !chromeHasSettled, deltaY >= Self.minimumStickyMeasurementDelta {
      stickyVotes.add(
        ScrollingCaptureStickyEdgeDetector.chromeRows(
          previous: previous,
          current: current,
          columnStart: columnStart,
          columnEnd: columnEnd
        )
      )
    }
    return stickyVotes.edges(frameHeight: current.height)
  }

  private func voteOnStaticSidesIfNeeded(
    previous: ScrollingCaptureLumaPlane,
    current: ScrollingCaptureLumaPlane,
    deltaY: Int,
    rowStart: Int,
    rowEnd: Int
  ) -> ScrollingCaptureStaticSides {
    if !sidesHaveSettled, deltaY >= Self.minimumStickyMeasurementDelta {
      sideVotes.add(
        ScrollingCaptureStickyEdgeDetector.staticColumns(
          previous: previous,
          current: current,
          rowStart: rowStart,
          rowEnd: rowEnd
        )
      )
    }
    return sideVotes.sides(frameWidth: current.width)
  }

  /// Blank rows that may be appended in a row: one viewport of content area.
  private func blankCrossingLimit(frameHeight: Int) -> Int {
    max(1, frameHeight - headerHeight - footerHeight)
  }

  /// Rows the tail must be carried clear of the bottom edge before it is
  /// committed. Capped so it never holds back more than a third of the frame.
  private var edgeClearance: Int {
    guard let baseRaster else { return 0 }
    let usableHeight = baseRaster.height - headerHeight - footerHeight
    guard usableHeight > 0 else { return 0 }
    let measured = (measuredDimmedDepth ?? 0) + Self.edgeClearanceMargin
    return min(max(Self.minimumEdgeClearance, measured), usableHeight / 3)
  }

  /// Rows above the bottom of the content area that say nothing about an
  /// offset, because the page draws them differently there.
  ///
  /// A page that fades its content out towards a pinned footer redraws the
  /// same rows paler as they approach the edge, so the correct offset still
  /// leaves them disagreeing. On a Gemini conversation those rows outnumbered
  /// the ones that agreed, and the true step was voted down at 48% of the
  /// rows — just under the bar — while no other offset came close.
  private func verificationFooter(footerHeight: Int, headerHeight: Int, frameHeight: Int) -> Int {
    guard let measuredDimmedDepth, measuredDimmedDepth > 0 else { return footerHeight }
    let usableHeight = frameHeight - headerHeight - footerHeight
    guard usableHeight > 0 else { return footerHeight }
    return footerHeight + min(measuredDimmedDepth, usableHeight / 3)
  }

  /// Measured on the first few frame pairs that really moved, then frozen. The
  /// depth only ever grows, since a band that reaches further on one pair
  /// reaches that far.
  private func measureEdgeDimmingIfNeeded(
    previous: ScrollingCaptureLumaPlane,
    current: ScrollingCaptureLumaPlane,
    deltaY: Int,
    headerHeight: Int,
    footerHeight: Int,
    leadingStaticWidth: Int,
    trailingStaticWidth: Int
  ) {
    guard
      dimmingMeasurementCount < Self.maximumDimmingMeasurements,
      deltaY >= Self.minimumDimmingMeasurementDelta
    else { return }

    let columns = matchingColumnBounds(
      width: previous.width,
      leadingStaticWidth: leadingStaticWidth,
      trailingStaticWidth: trailingStaticWidth
    )
    guard
      let depth = ScrollingCaptureEdgeDimmingDetector.dimmedDepth(
        previous: previous,
        current: current,
        offset: deltaY,
        headerHeight: headerHeight,
        footerHeight: footerHeight,
        xStart: columns?.0 ?? 0,
        xEnd: columns?.1
      )
    else { return }

    dimmingMeasurementCount += 1
    measuredDimmedDepth = max(measuredDimmedDepth ?? 0, depth)
  }

  /// Moves the uncommitted tail from `previous` into `current`, which shows the
  /// content `deltaY` rows higher, and commits every tail row that now sits at
  /// least `edgeClearance` rows above the bottom edge.
  private func advanceTail(
    from previous: RasterImage,
    to current: RasterImage,
    deltaY: Int,
    acceptedDelta: Int
  ) {
    let previousContentBottom = previous.height - footerHeight
    let contentBottom = current.height - footerHeight
    var tailStart = min(tailStartRow ?? previousContentBottom, previousContentBottom)

    // Tail rows that scroll under the header in `current` can only come from
    // `previous`.
    let hiddenEnd = min(headerHeight + deltaY, previousContentBottom)
    if hiddenEnd > tailStart {
      commitRows(from: previous, startRow: tailStart, rowCount: hiddenEnd - tailStart)
      tailStart = hiddenEnd
    }

    var tailTop = min(tailStart - deltaY, contentBottom)

    // The height limit clipped this step, so nothing will follow it.
    if acceptedDelta < deltaY {
      let clippedEnd = contentBottom - deltaY + acceptedDelta
      commitRows(from: current, startRow: tailTop, rowCount: clippedEnd - tailTop)
      tailStartRow = contentBottom
      return
    }

    let clean = commitBoundary(in: current) - tailTop
    if clean > 0 {
      commitRows(from: current, startRow: tailTop, rowCount: clean)
      tailTop += clean
    }
    tailStartRow = tailTop
  }

  private func commitRows(from raster: RasterImage, startRow: Int, rowCount: Int) {
    guard rowCount > 0 else { return }
    let interval = ScrollingCaptureSignpost.begin("Copy strip", context: activeTraceContext)
    defer { ScrollingCaptureSignpost.end(interval) }
    // Copy the rows rather than keep the frame: a long capture commits a strip
    // from every frame, and holding each whole frame made memory grow with the
    // number of steps instead of with the output.
    contentSlices.append(
      ContentSlice(
        id: allocateSliceID(),
        raster: raster.rows(startRow: startRow, rowCount: rowCount),
        startRow: 0,
        rowCount: rowCount
      )
    )
  }

  private func makeOffsetVerification(
    previousLuma: ScrollingCaptureLumaPlane,
    currentLuma: ScrollingCaptureLumaPlane,
    headerHeight: Int,
    footerHeight: Int,
    leadingStaticWidth: Int,
    trailingStaticWidth: Int
  ) -> OffsetVerification {
    let columns = matchingColumnBounds(
      width: previousLuma.width,
      leadingStaticWidth: leadingStaticWidth,
      trailingStaticWidth: trailingStaticWidth
    )
    // The rows a pair of frames offers, measured once: the sweeps ask about
    // every offset in the range, and reading the same pixels for each of them
    // took seconds a frame.
    let plan = ScrollingCaptureOffsetVerifier.plan(
      previous: previousLuma,
      current: currentLuma,
      headerHeight: headerHeight,
      footerHeight: verificationFooter(
        footerHeight: footerHeight,
        headerHeight: headerHeight,
        frameHeight: previousLuma.height
      ),
      columnStart: columns?.0 ?? 0,
      columnEnd: columns?.1
    )
    return OffsetVerification(plan: plan, maximumOffset: previousLuma.height)
  }

  private func sliceStartRow(
    for direction: ScrollingCaptureMergeDirection,
    in raster: RasterImage,
    deltaY: Int
  ) -> Int? {
    switch direction {
    case .appendFromBottom:
      let contentBottom = raster.height - footerHeight
      let startRow = contentBottom - deltaY
      return startRow >= headerHeight ? startRow : nil
    case .appendFromTop:
      let startRow = headerHeight
      let contentBottom = raster.height - footerHeight
      return startRow + deltaY <= contentBottom ? startRow : nil
    case .unresolved:
      return nil
    }
  }

  private func contentDifference(
    previous: RasterImage,
    current: RasterImage,
    headerHeight: Int,
    footerHeight: Int,
    leadingStaticWidth: Int,
    trailingStaticWidth: Int
  ) -> Double {
    let contentHeight = previous.height - headerHeight - footerHeight
    guard contentHeight > 24 else { return 255 }

    guard let (xStart, xEnd) = matchingColumnBounds(
      width: previous.width,
      leadingStaticWidth: leadingStaticWidth,
      trailingStaticWidth: trailingStaticWidth
    ) else {
      return 255
    }

    let columnStride = max(2, (xEnd - xStart) / 72)
    let bandHeight = max(12, min(24, contentHeight / 8))
    let bandCount = 8
    var total = 0.0
    var count = 0

    for index in 0..<bandCount {
      let ratio = Double(index + 1) / Double(bandCount + 1)
      let row = headerHeight + min(
        max(0, contentHeight - bandHeight),
        Int(Double(max(0, contentHeight - bandHeight)) * ratio)
      )

      total += previous.blockDifference(
        comparedTo: current,
        startRow: row,
        otherStartRow: row,
        rowCount: bandHeight,
        xStart: xStart,
        xEnd: xEnd,
        columnStride: columnStride,
        rowStride: 2
      )
      count += 1
    }

    return count > 0 ? total / Double(count) : 255
  }

  /// Strict multi-strip visual consensus and anti-repetition gate that decides
  /// whether a guided match is unambiguous enough to skip Vision registration.
  private func fastPathConfirmsWithoutVision(
    previous: RasterImage,
    current: RasterImage,
    metricsCache: OverlapMetricsCache,
    candidate: Match,
    runnerUp: Match?,
    expectedDeltaPixels: Int,
    headerHeight: Int,
    footerHeight: Int,
    leadingStaticWidth: Int,
    trailingStaticWidth: Int,
    broadRange: ClosedRange<Int>,
    verification: OffsetVerification
  ) -> Bool {
    let contentHeight = previous.height - headerHeight - footerHeight
    guard candidate.direction == .appendFromBottom else { return false }
    guard !candidate.isBlankOverlap, candidate.confirmedByFrames else { return false }
    guard candidate.deltaY >= max(Self.minimumConfirmedDelta, 20) else { return false }

    let overlapHeight = contentHeight - candidate.deltaY
    guard overlapHeight >= max(96, contentHeight / 4) else { return false }

    let expectedTolerance = max(16, expectedDeltaPixels / 3)
    guard abs(candidate.deltaY - expectedDeltaPixels) <= expectedTolerance else { return false }

    guard candidate.pixelScore <= 4.5,
          candidate.worstBandScore <= 10.5,
          candidate.bandVariance <= 8.0,
          matcherConfidence(for: candidate) >= 0.88
    else { return false }

    if let runnerUp {
      guard runnerUp.pixelScore - candidate.pixelScore >= 6.0,
            runnerUp.totalScore - candidate.totalScore >= 6.0
      else { return false }
    }

    guard let consensus = verification.fastPathConsensus(offset: candidate.deltaY) else {
      return false
    }
    guard consensus.totalInformativeRows >= 15,
          consensus.overallMatchingFraction >= 0.88,
          consensus.bands.count == 3,
          consensus.bands.allSatisfy({ $0.informativeRows >= 4 && $0.matchingFraction >= 0.80 }),
          consensus.seamInformativeRows >= 2,
          consensus.seamMatchingFraction >= 0.85,
          consensus.seamMeanAbsLumaError <= 6.5
    else { return false }

    let exclusionRadius = max(12, candidate.deltaY / 8)
    guard let competingPeaks = verification.competingOffsetPeaks(
      excluding: candidate.deltaY,
      exclusionRadius: exclusionRadius,
      in: broadRange,
      competingMatchingFraction: 0.35
    ) else {
      return false
    }

    // Any competing loose-luma peak must be disproven by BOTH RGB+luma overlap error
    // AND strict ±10 luma matching; genuine repeating layouts fail this and fall back to Vision.
    for peak in competingPeaks {
      if verification.tightMatchingFraction(offset: peak, tolerance: 10) >= 0.35 {
        return false
      }
      guard let compMetrics = overlapMetrics(
        previous: previous,
        current: current,
        metricsCache: metricsCache,
        direction: .appendFromBottom,
        deltaY: peak,
        headerHeight: headerHeight,
        footerHeight: footerHeight,
        leadingStaticWidth: leadingStaticWidth,
        trailingStaticWidth: trailingStaticWidth
      ) else {
        return false
      }
      if compMetrics.averageDifference <= max(16.0, candidate.pixelScore + 12.0)
        || compMetrics.worstDifference <= 18.0
      {
        return false
      }
    }

    return true
  }

  private func bestMatch(
    previous: RasterImage,
    current: RasterImage,
    verification: OffsetVerification,
    metricsCache: OverlapMetricsCache,
    requiresExpectedTravel: Bool,
    headerHeight: Int,
    footerHeight: Int,
    leadingStaticWidth: Int,
    trailingStaticWidth: Int,
    expectedSignedDeltaPixels: Int?,
    requestedDeltaPixels: Int?,
    visionAlignmentEstimate: VisionAlignmentEstimate?,
    searchMode: MatchSearchMode
  ) -> BestMatchEvaluation {
    let contentHeight = previous.height - headerHeight - footerHeight
    let expectedDeltaPixels = expectedSignedDeltaPixels.map(abs)
    // A settled viewport lowers the expected step to what Vision measured, but
    // the page may still have travelled the whole step it was asked to, so both
    // distances are plausible and either may confirm a candidate.
    let expectations = [expectedDeltaPixels, requestedDeltaPixels]
      .compactMap { $0 }
      .filter { $0 > 24 }
    guard let broadRange = broadDeltaRange(
      for: contentHeight,
      expectedDeltaPixels: expectedDeltaPixels,
      visionAlignmentEstimate: visionAlignmentEstimate,
      searchMode: searchMode
    ) else { return BestMatchEvaluation(match: nil, searchRunnerUp: nil) }

    let directions: [ScrollingCaptureMergeDirection]
    if mergeDirection == .unresolved {
      directions = [.appendFromBottom]
    } else {
      directions = [mergeDirection]
    }

    let focusedRange = focusedDeltaRange(
      inside: broadRange,
      expectedDeltaPixels: expectedDeltaPixels,
      visionAlignmentEstimate: visionAlignmentEstimate,
      searchMode: searchMode
    )

    var searchResult = searchBestMatch(
      previous: previous,
      current: current,
      metricsCache: metricsCache,
      headerHeight: headerHeight,
      footerHeight: footerHeight,
      leadingStaticWidth: leadingStaticWidth,
      trailingStaticWidth: trailingStaticWidth,
      directions: directions,
      deltaRange: focusedRange ?? broadRange,
      expectedDeltaPixels: expectedDeltaPixels,
      visionAlignmentEstimate: visionAlignmentEstimate,
      searchMode: searchMode
    )

    if !isAcceptable(
      searchResult?.best,
      expectedDeltaPixels: expectedDeltaPixels,
      visionAlignmentEstimate: visionAlignmentEstimate,
      searchMode: searchMode
    )
      || isAmbiguous(searchResult, expectedDeltaPixels: expectedDeltaPixels),
      focusedRange != nil
    {
      // Widen the search when the focused window came back with nothing
      // convincing. Whether it produces a candidate or not, the frames still
      // get their say below.
      let broaderResult = searchBestMatch(
        previous: previous,
        current: current,
        metricsCache: metricsCache,
        headerHeight: headerHeight,
        footerHeight: footerHeight,
        leadingStaticWidth: leadingStaticWidth,
        trailingStaticWidth: trailingStaticWidth,
        directions: directions,
        deltaRange: broadRange,
        expectedDeltaPixels: expectedDeltaPixels,
        visionAlignmentEstimate: visionAlignmentEstimate,
        searchMode: searchMode
      )

      if broaderResult?.best.totalScore ?? .greatestFiniteMagnitude
        < searchResult?.best.totalScore ?? .greatestFiniteMagnitude
      {
        searchResult = broaderResult
      }
    }

    func verdict(_ deltaY: Int) -> ScrollingCaptureOffsetVerifier.Verdict {
      verification.verdict(deltaY)
    }

    // The frames themselves are the authority: if content moved up by this
    // offset, every row that carries contrast lines up across the whole
    // overlap. Scores only propose candidates, because on a page with large
    // flat areas background agrees at every offset, the sampled bands tie, and
    // the scan settles on whichever candidate it happened to see first.
    // What the scroll was asked to travel, confirmed by the frames, is the
    // strongest evidence there is, and the scan measured it to the pixel.
    func matchesExpectedStep(_ deltaY: Int) -> Bool {
      expectations.contains { Self.matchesStep(deltaY, expected: $0) }
    }

    // Vision is the tie-breaker on a repeating layout, where a wrong repeat of
    // the pattern lines up as convincingly as the true offset. It is not
    // reliable enough on a flat page to overrule an offset the frames confirm
    // at the distance the page was asked to travel.
    func visionConfirms(_ deltaY: Int) -> Bool {
      guard
        let visionAlignmentEstimate,
        visionAlignmentEstimate.agreementCount >= 2,
        visionAlignmentEstimate.deltaY > 0
      else { return false }
      let tolerance = max(24, visionAlignmentEstimate.deltaY / 4)
      return abs(deltaY - visionAlignmentEstimate.deltaY) <= tolerance
    }

    /// The scan's own proposal is taken without a sweep only at the distance the
    /// scroll was asked to travel, or farther when Vision agrees (frames were
    /// missed). A shorter move may be an intermediate frame caught mid-scroll,
    /// so it goes through the sweep, which commits it only when no competing
    /// offset is confirmed.
    func isPlausibleTravel(_ deltaY: Int, visionConfirms: Bool) -> Bool {
      guard let largest = expectations.max() else { return true }
      if matchesExpectedStep(deltaY) { return true }
      // A shorter move goes through the sweep instead, which commits it only
      // when the frames confirm no competing offset.
      return deltaY > largest && visionConfirms
    }

    if let best = searchResult?.best, best.direction == .appendFromBottom,
       verdict(best.deltaY) == .verified,
       fitsAnyExpectation(best.deltaY, expectations: expectations),
       isPlausibleTravel(best.deltaY, visionConfirms: visionConfirms(best.deltaY)) {
      var confirmed = best
      confirmed.confirmedByFrames = true
      return BestMatchEvaluation(match: confirmed, searchRunnerUp: searchResult?.runnerUp)
    }

    let confirmed = sweptVerifiedMatch(
      deltaRange: broadRange,
      previous: previous,
      current: current,
      metricsCache: metricsCache,
      searchBest: searchResult?.best,
      expectations: expectations,
      headerHeight: headerHeight,
      footerHeight: footerHeight,
      leadingStaticWidth: leadingStaticWidth,
      trailingStaticWidth: trailingStaticWidth,
      visionAlignmentEstimate: visionAlignmentEstimate,
      requiresExpectedTravel: requiresExpectedTravel,
      verdict: verdict
    )
    if let confirmed {
      return BestMatchEvaluation(match: confirmed, searchRunnerUp: searchResult?.runnerUp)
    }

    // A viewport of blank page carries nothing to judge: the rows agree however
    // the frames are aligned, so refusing would stall a capture over content
    // that stitches seamlessly at any offset. Take the distance the scroll was
    // asked to travel, as long as the frames do not contradict it.
    if
      let blankStep = expectations.first(where: { verdict($0) == .blank }),
      let metrics = overlapMetrics(
        previous: previous,
        current: current,
        metricsCache: metricsCache,
        direction: .appendFromBottom,
        deltaY: blankStep,
        headerHeight: headerHeight,
        footerHeight: footerHeight,
        leadingStaticWidth: leadingStaticWidth,
        trailingStaticWidth: trailingStaticWidth
      )
    {
      let blankMatch = Match(
        direction: .appendFromBottom,
        deltaY: blankStep,
        pixelScore: metrics.averageDifference,
        totalScore: metrics.averageDifference,
        strongBandCount: metrics.strongBandCount,
        bandCount: metrics.bandCount,
        worstBandScore: metrics.worstDifference,
        bandVariance: metrics.variance,
        confirmedByFrames: true,
        isBlankOverlap: true
      )
      return BestMatchEvaluation(match: blankMatch, searchRunnerUp: searchResult?.runnerUp)
    }

    // Nothing confirmed and no distance to fall back on. The score gates are
    // the last resort, and only where the frames carry too little to judge:
    // committing an offset the frames actively contradict splices together
    // content that was never adjacent.
    guard
      let searchResult,
      verdict(searchResult.best.deltaY) != .rejected,
      isAcceptable(
        searchResult.best,
        expectedDeltaPixels: expectedDeltaPixels,
        visionAlignmentEstimate: visionAlignmentEstimate,
        searchMode: searchMode
      ),
      !isAmbiguous(searchResult, expectedDeltaPixels: expectedDeltaPixels)
    else {
      return BestMatchEvaluation(match: nil, searchRunnerUp: searchResult?.runnerUp)
    }
    return BestMatchEvaluation(match: searchResult.best, searchRunnerUp: searchResult.runnerUp)
  }

  /// A confirmed offset still has to be a plausible step. An intermediate frame
  /// caught mid-scroll really did move a few pixels, so it is confirmed, but
  /// committing it pins later steps to the wrong overlap.
  private func fitsAnyExpectation(_ deltaY: Int, expectations: [Int]) -> Bool {
    guard !expectations.isEmpty else { return true }
    // A page often travels a little less than it was asked to, and farther when
    // frames were missed. Only a small fraction of every plausible distance is
    // implausible.
    return expectations.contains { expectation in
      deltaY <= expectation * 2 && deltaY >= max(18, expectation - max(16, expectation / 3))
    }
  }

  /// Sweeps the plausible range with the verifier and takes the confirmed run
  /// of offsets that best fits how far the scroll was expected to travel. This
  /// is what a flat page needs: judging content rows over the whole overlap
  /// separates offsets that the band scores cannot.
  private func sweptVerifiedMatch(
    deltaRange: ClosedRange<Int>,
    previous: RasterImage,
    current: RasterImage,
    metricsCache: OverlapMetricsCache,
    searchBest: Match?,
    expectations: [Int],
    headerHeight: Int,
    footerHeight: Int,
    leadingStaticWidth: Int,
    trailingStaticWidth: Int,
    visionAlignmentEstimate: VisionAlignmentEstimate?,
    requiresExpectedTravel: Bool,
    verdict: (Int) -> ScrollingCaptureOffsetVerifier.Verdict
  ) -> Match? {
    let interval = ScrollingCaptureSignpost.begin("Sweep offsets", context: activeTraceContext)
    defer { ScrollingCaptureSignpost.end(interval) }
    // Every offset in `deltaRange` is checked in ascending order directly (equivalent
    // to deduplicating/sorting all sub-ranges clamped into `deltaRange`, without Set/sort overhead).
    let coarseStep = max(2, (deltaRange.upperBound - deltaRange.lowerBound) / 220)
    var runs: [[Int]] = []
    for delta in deltaRange where verdict(delta) == .verified {
      if var last = runs.last, let tail = last.last, delta - tail <= coarseStep * 2 {
        last.append(delta)
        runs[runs.count - 1] = last
      } else {
        runs.append([delta])
      }
    }
    guard !runs.isEmpty else { return nil }

    let centers = runs.map { $0[$0.count / 2] }
    func distanceToExpectation(_ center: Int) -> Int {
      expectations.map { abs(center - $0) }.min() ?? Int.max
    }
    let chosenCenter: Int
    if centers.count == 1, let only = centers.first,
       !requiresExpectedTravel || fitsAnyExpectation(only, expectations: expectations) {
      // One confirmed answer needs no tie-breaking, however far the page
      // turned out to travel: a page often moves a fraction of the step it was
      // asked to, and the frames have confirmed this offset over the whole
      // overlap. Unless the previous frame is known to be stale, as after a
      // manual scroll that would not lock: then an offset far from the travel
      // can be a repeat of the layout, and committing it skips content.
      chosenCenter = only
    } else if let nearest = centers.filter({ center in
      expectations.contains { abs(center - $0) <= max(16, $0 * 15 / 100) }
    }).min(by: { distanceToExpectation($0) < distanceToExpectation($1) }) {
      // Several confirmed offsets mean the frames alone cannot say which is
      // real — a repeating layout lines up at more than one distance, and one
      // of them may be an intermediate frame caught mid-scroll. Only an offset
      // close to the step the scroll was asked to make is safe then.
      chosenCenter = nearest
    } else {
      return nil
    }

    guard
      let chosenRun = runs.first(where: { $0[$0.count / 2] == chosenCenter }),
      let runStart = chosenRun.first,
      let runEnd = chosenRun.last
    else { return nil }

    // A flat page confirms a wide band of offsets, so the run says which
    // neighbourhood is right, not which pixel. The scan measured to the pixel,
    // so its answer wins whenever it falls inside the confirmed run.
    var deltaY = chosenCenter
    if let searchBest, searchBest.direction == .appendFromBottom,
       searchBest.deltaY >= runStart - coarseStep, searchBest.deltaY <= runEnd + coarseStep,
       verdict(searchBest.deltaY) == .verified {
      deltaY = searchBest.deltaY
    } else if let expectation = expectations.first(where: {
      $0 >= runStart - coarseStep && $0 <= runEnd + coarseStep && verdict($0) == .verified
    }) {
      // Otherwise a distance the scroll was asked to travel, when the frames
      // confirm it, beats the middle of a band.
      deltaY = expectation
    } else {
      var refined: [Int] = []
      let lower = max(deltaRange.lowerBound, chosenCenter - coarseStep)
      let upper = min(deltaRange.upperBound, chosenCenter + coarseStep)
      for delta in lower...upper where verdict(delta) == .verified {
        refined.append(delta)
      }
      if !refined.isEmpty { deltaY = refined[refined.count / 2] }
    }

    guard deltaY >= ScrollingCaptureStitcher.minimumConfirmedDelta else { return nil }

    guard let metrics = overlapMetrics(
      previous: previous,
      current: current,
      metricsCache: metricsCache,
      direction: .appendFromBottom,
      deltaY: deltaY,
      headerHeight: headerHeight,
      footerHeight: footerHeight,
      leadingStaticWidth: leadingStaticWidth,
      trailingStaticWidth: trailingStaticWidth
    ) else { return nil }

    return Match(
      direction: .appendFromBottom,
      deltaY: deltaY,
      pixelScore: metrics.averageDifference,
      totalScore: metrics.averageDifference,
      strongBandCount: metrics.strongBandCount,
      bandCount: metrics.bandCount,
      worstBandScore: metrics.worstDifference,
      bandVariance: metrics.variance,
      confirmedByFrames: true
    )
  }

  private static func matchesStep(_ delta: Int, expected: Int) -> Bool {
    abs(delta - expected) <= max(12, expected / 10)
  }

  private static func recoveryMinimumOverlap(for height: Int) -> Int {
    max(96, Int(Double(height) * 0.16))
  }

  private func broadDeltaRange(
    for contentHeight: Int,
    expectedDeltaPixels: Int?,
    visionAlignmentEstimate: VisionAlignmentEstimate?,
    searchMode: MatchSearchMode
  ) -> ClosedRange<Int>? {
    let defaultMinOverlap = max(160, Int(Double(contentHeight) * 0.26))
    let aggressiveMinOverlap = Self.recoveryMinimumOverlap(for: contentHeight)
    let defaultMinDelta = max(14, min(120, contentHeight / 28))
    let signalMinDelta: Int
    let signalMinOverlap: Int

    if searchMode == .guided, let expectedDeltaPixels, expectedDeltaPixels > 0 {
      signalMinDelta = max(12, expectedDeltaPixels / 2)
      signalMinOverlap = contentHeight - expectedDeltaPixels
    } else if searchMode == .guided, let lastMatch {
      signalMinDelta = max(12, lastMatch.deltaY / 2)
      signalMinOverlap = contentHeight - lastMatch.deltaY
    } else {
      signalMinDelta = defaultMinDelta
      signalMinOverlap = defaultMinOverlap
    }

    var minimumOverlapFloor = aggressiveMinOverlap
    var preferredMinimumOverlap = signalMinOverlap

    if let visionAlignmentEstimate, visionAlignmentEstimate.deltaY > 0 {
      let visionOverlapFloor = visionAlignmentEstimate.agreementCount >= 2
        ? max(56, Int(Double(contentHeight) * 0.08))
        : aggressiveMinOverlap
      minimumOverlapFloor = min(minimumOverlapFloor, visionOverlapFloor)
      preferredMinimumOverlap = min(
        preferredMinimumOverlap,
        max(visionOverlapFloor, contentHeight - visionAlignmentEstimate.deltaY)
      )
    }

    let minDelta = min(defaultMinDelta, signalMinDelta)
    let minOverlap = max(minimumOverlapFloor, min(defaultMinOverlap, preferredMinimumOverlap))
    let maxDelta = max(minDelta, contentHeight - minOverlap)
    return maxDelta > minDelta ? minDelta...maxDelta : nil
  }

  private func focusedDeltaRange(
    inside broadRange: ClosedRange<Int>,
    expectedDeltaPixels: Int?,
    visionAlignmentEstimate: VisionAlignmentEstimate?,
    searchMode: MatchSearchMode
  ) -> ClosedRange<Int>? {
    guard searchMode == .guided || visionAlignmentEstimate != nil else { return nil }

    var centers: [Int] = []

    if let expectedDeltaPixels, expectedDeltaPixels > 0 {
      centers.append(clamp(expectedDeltaPixels, to: broadRange))
    }

    if let lastMatch, lastMatchAgreesWithExpected(
      lastMatchDelta: lastMatch.deltaY,
      expectedDeltaPixels: expectedDeltaPixels
    ) {
      centers.append(clamp(lastMatch.deltaY, to: broadRange))
    }

    if let visionAlignmentEstimate, visionAlignmentEstimate.deltaY > 0 {
      let clampedVisionDelta = clamp(visionAlignmentEstimate.deltaY, to: broadRange)
      let repeatCount = max(2, visionAlignmentEstimate.agreementCount + 1)
      for _ in 0..<repeatCount {
        centers.append(clampedVisionDelta)
      }
    }

    guard !centers.isEmpty else { return nil }

    let center = Int(round(Double(centers.reduce(0, +)) / Double(centers.count)))
    let spread = max(28, min(96, center / 2 + 12))
    let lower = max(broadRange.lowerBound, center - spread)
    let upper = min(broadRange.upperBound, center + spread)
    return lower < upper ? lower...upper : nil
  }

  private func searchBestMatch(
    previous: RasterImage,
    current: RasterImage,
    metricsCache: OverlapMetricsCache,
    headerHeight: Int,
    footerHeight: Int,
    leadingStaticWidth: Int,
    trailingStaticWidth: Int,
    directions: [ScrollingCaptureMergeDirection],
    deltaRange: ClosedRange<Int>,
    expectedDeltaPixels: Int?,
    visionAlignmentEstimate: VisionAlignmentEstimate?,
    searchMode: MatchSearchMode
  ) -> MatchSearchResult? {
    let interval = ScrollingCaptureSignpost.begin("Search offsets", context: activeTraceContext)
    defer { ScrollingCaptureSignpost.end(interval) }
    let contentHeight = previous.height - headerHeight - footerHeight
    let coarseStep = max(2, min(10, contentHeight / 160))
    var coarseCandidates: [Match] = []

    for direction in directions {
      for delta in stride(from: deltaRange.lowerBound, through: deltaRange.upperBound, by: coarseStep) {
        guard let metrics = overlapMetrics(
          previous: previous,
          current: current,
          metricsCache: metricsCache,
          direction: direction,
          deltaY: delta,
          headerHeight: headerHeight,
          footerHeight: footerHeight,
          leadingStaticWidth: leadingStaticWidth,
          trailingStaticWidth: trailingStaticWidth
        ) else {
          continue
        }

        let totalScore = metrics.averageDifference
          + consistencyPenalty(for: metrics, searchMode: searchMode)
          + priorPenalty(
          deltaY: delta,
          expectedDeltaPixels: expectedDeltaPixels,
          visionAlignmentEstimate: visionAlignmentEstimate,
          direction: direction,
          searchMode: searchMode
        )

        let candidate = Match(
          direction: direction,
          deltaY: delta,
          pixelScore: metrics.averageDifference,
          totalScore: totalScore,
          strongBandCount: metrics.strongBandCount,
          bandCount: metrics.bandCount,
          worstBandScore: metrics.worstDifference,
          bandVariance: metrics.variance
        )

        coarseCandidates.append(candidate)
      }
    }

    guard
      let coarseBest = coarseCandidates.min(by: { $0.totalScore < $1.totalScore })
    else {
      return nil
    }

    let refineRadius = max(8, coarseStep * 2)
    let refineStart = max(deltaRange.lowerBound, coarseBest.deltaY - refineRadius)
    let refineEnd = min(deltaRange.upperBound, coarseBest.deltaY + refineRadius)
    var refinedBest = coarseBest

    for delta in refineStart...refineEnd {
      guard let metrics = overlapMetrics(
        previous: previous,
        current: current,
        metricsCache: metricsCache,
        direction: coarseBest.direction,
        deltaY: delta,
        headerHeight: headerHeight,
        footerHeight: footerHeight,
        leadingStaticWidth: leadingStaticWidth,
        trailingStaticWidth: trailingStaticWidth
      ) else {
        continue
      }

      let totalScore = metrics.averageDifference
        + consistencyPenalty(for: metrics, searchMode: searchMode)
        + priorPenalty(
        deltaY: delta,
        expectedDeltaPixels: expectedDeltaPixels,
        visionAlignmentEstimate: visionAlignmentEstimate,
        direction: coarseBest.direction,
        searchMode: searchMode
      )

      if totalScore < refinedBest.totalScore {
        refinedBest = Match(
          direction: coarseBest.direction,
          deltaY: delta,
          pixelScore: metrics.averageDifference,
          totalScore: totalScore,
          strongBandCount: metrics.strongBandCount,
          bandCount: metrics.bandCount,
          worstBandScore: metrics.worstDifference,
          bandVariance: metrics.variance
        )
      }
    }

    let ambiguityWindow = max(24, coarseStep * 3)
    let runnerUp = coarseCandidates
      .filter { candidate in
        candidate.direction != refinedBest.direction || abs(candidate.deltaY - refinedBest.deltaY) > ambiguityWindow
      }
      .min(by: { $0.totalScore < $1.totalScore })

    return MatchSearchResult(best: refinedBest, runnerUp: runnerUp)
  }

  private func overlapMetrics(
    previous: RasterImage,
    current: RasterImage,
    metricsCache: OverlapMetricsCache,
    direction: ScrollingCaptureMergeDirection,
    deltaY: Int,
    headerHeight: Int,
    footerHeight: Int,
    leadingStaticWidth: Int,
    trailingStaticWidth: Int
  ) -> OverlapMetrics? {
    metricsCache.metrics(direction: direction, deltaY: deltaY) {
      let contentHeight = previous.height - headerHeight - footerHeight
      let overlapHeight = contentHeight - deltaY
      guard overlapHeight > 24 else { return nil }

      guard let (xStart, xEnd) = matchingColumnBounds(
        width: previous.width,
        leadingStaticWidth: leadingStaticWidth,
        trailingStaticWidth: trailingStaticWidth
      ) else {
        return nil
      }

      let columnStride = max(2, (xEnd - xStart) / 72)
      let bandCount = min(10, max(6, overlapHeight / 80))
      let bandHeight = max(12, min(28, overlapHeight / max(3, bandCount + 1)))
      var differences: [Double] = []
      differences.reserveCapacity(bandCount)

      for index in 0..<bandCount {
        let ratio = Double(index + 1) / Double(bandCount + 1)
        let rowOffset = min(
          max(0, overlapHeight - bandHeight),
          Int(Double(max(0, overlapHeight - bandHeight)) * ratio)
        )

        let previousRow: Int
        let currentRow: Int

        switch direction {
        case .appendFromBottom:
          previousRow = headerHeight + deltaY + rowOffset
          currentRow = headerHeight + rowOffset
        case .appendFromTop:
          previousRow = headerHeight + rowOffset
          currentRow = headerHeight + deltaY + rowOffset
        case .unresolved:
          return nil
        }

        let difference = previous.blockDifference(
          comparedTo: current,
          startRow: previousRow,
          otherStartRow: currentRow,
          rowCount: bandHeight,
          xStart: xStart,
          xEnd: xEnd,
          columnStride: columnStride,
          rowStride: 2
        )
        differences.append(difference)
      }

      guard !differences.isEmpty else { return nil }

      let averageDifference = differences.reduce(0.0, +) / Double(differences.count)
      let strongThreshold = max(8.2, min(10.5, averageDifference * 0.92))
      let strongBandCount = differences.filter { $0 <= strongThreshold }.count
      let worstDifference = differences.max() ?? averageDifference
      let variance = differences.reduce(0.0) { partialResult, difference in
        let delta = difference - averageDifference
        return partialResult + delta * delta
      } / Double(differences.count)

      return OverlapMetrics(
        averageDifference: averageDifference,
        strongBandCount: strongBandCount,
        bandCount: differences.count,
        worstDifference: worstDifference,
        variance: variance
      )
    }
  }

  private func consistencyPenalty(
    for metrics: OverlapMetrics,
    searchMode: MatchSearchMode
  ) -> Double {
    guard metrics.bandCount > 0 else { return 255 }

    let strongRatio = Double(metrics.strongBandCount) / Double(metrics.bandCount)
    let weakBandCount = max(0, metrics.bandCount - metrics.strongBandCount)
    var penalty = Double(weakBandCount) * (searchMode == .guided ? 1.1 : 0.9)

    if strongRatio < 0.5 {
      penalty += (0.5 - strongRatio) * (searchMode == .guided ? 9 : 7)
    }

    if metrics.worstDifference > 18 {
      penalty += min(6, (metrics.worstDifference - 18) * 0.4)
    }

    if metrics.variance > 14 {
      penalty += min(5, (metrics.variance - 14) * 0.3)
    }

    return penalty
  }

  private func priorPenalty(
    deltaY: Int,
    expectedDeltaPixels: Int?,
    visionAlignmentEstimate: VisionAlignmentEstimate?,
    direction: ScrollingCaptureMergeDirection,
    searchMode: MatchSearchMode
  ) -> Double {
    var penalty = 0.0

    if searchMode == .guided, let expectedDeltaPixels, expectedDeltaPixels > 0 {
      penalty += deviationPenalty(candidate: deltaY, expected: expectedDeltaPixels, weight: 22)

      let largeLeapThreshold = max(expectedDeltaPixels * 2, expectedDeltaPixels + 180)
      if deltaY > largeLeapThreshold {
        penalty += 14
      }
    }

    if searchMode == .guided, let lastMatch, lastMatchAgreesWithExpected(
      lastMatchDelta: lastMatch.deltaY,
      expectedDeltaPixels: expectedDeltaPixels
    ) {
      penalty += deviationPenalty(candidate: deltaY, expected: lastMatch.deltaY, weight: 18)

      let largeLeapThreshold = max(lastMatch.deltaY * 2, lastMatch.deltaY + 160)
      if deltaY > largeLeapThreshold {
        penalty += 10
      }
    }

    if let visionAlignmentEstimate, visionAlignmentEstimate.deltaY > 0 {
      let agreementBonus = Double(max(0, visionAlignmentEstimate.agreementCount - 1)) * 6.0
      let spreadDiscount = Double(min(visionAlignmentEstimate.deltaSpread, 12)) * 0.4
      let weight = (searchMode == .guided ? 24.0 : 30.0) + agreementBonus - spreadDiscount
      penalty += deviationPenalty(candidate: deltaY, expected: visionAlignmentEstimate.deltaY, weight: weight)

      let largeLeapThreshold = max(
        visionAlignmentEstimate.deltaY * 2,
        visionAlignmentEstimate.deltaY + max(96, 148 - visionAlignmentEstimate.agreementCount * 18)
      )
      if deltaY > largeLeapThreshold {
        penalty += searchMode == .guided ? 8 : 12
      }
    }

    if mergeDirection != .unresolved && direction != mergeDirection {
      penalty += 1_000
    }

    return penalty
  }

  private func deviationPenalty(candidate: Int, expected: Int, weight: Double) -> Double {
    let baseline = max(1, expected)
    let deviation = Double(abs(candidate - expected)) / Double(baseline)
    return deviation * weight
  }

  private func lastMatchAgreesWithExpected(
    lastMatchDelta: Int,
    expectedDeltaPixels: Int?
  ) -> Bool {
    guard let expectedDeltaPixels, expectedDeltaPixels > 0 else { return true }
    let tolerance = max(28, expectedDeltaPixels / 2)
    return abs(lastMatchDelta - expectedDeltaPixels) <= tolerance
  }

  private func isVerifiedSettledPartialMatch(
    _ match: Match,
    expectedDeltaPixels: Int,
    visionAlignmentEstimate: VisionAlignmentEstimate?,
    allowed: Bool
  ) -> Bool {
    guard allowed, match.deltaY < expectedDeltaPixels,
          let estimate = visionAlignmentEstimate, estimate.agreementCount >= 2 else { return false }
    return abs(estimate.deltaY - match.deltaY) <= 2
      && match.pixelScore < 2
      && match.bandVariance < 2
      && matcherConfidence(for: match) >= 0.9
  }

  private func stronglyContradictsKnownStep(
    _ match: Match,
    expectedDeltaPixels: Int,
    visionAlignmentEstimate: VisionAlignmentEstimate?
  ) -> Bool {
    let error = abs(match.deltaY - expectedDeltaPixels)
    let tooLarge = error > max(48, expectedDeltaPixels)
    let tooSmall = match.deltaY < max(18, expectedDeltaPixels / 2)
    guard tooLarge || tooSmall else { return false }

    let confidence = matcherConfidence(for: match)
    let visionDelta = visionAlignmentEstimate?.deltaY ?? 0
    let independentlyStrong =
      confidence >= 0.88
      && match.pixelScore < 6.5
      && (visionAlignmentEstimate?.agreementCount ?? 0) >= 2
      && visionDelta > 0
      && abs(visionDelta - match.deltaY) <= max(24, expectedDeltaPixels / 4)
      && error <= max(56, Int(Double(expectedDeltaPixels) * 0.65))

    return !independentlyStrong
  }

  private func isAcceptable(
    _ match: Match?,
    expectedDeltaPixels: Int?,
    visionAlignmentEstimate: VisionAlignmentEstimate?,
    searchMode: MatchSearchMode
  ) -> Bool {
    guard let match else { return false }

    switch searchMode {
    case .guided:
      guard match.pixelScore < 18 && match.totalScore < 28 else { return false }
    case .recovery:
      guard match.pixelScore < 20.5 && match.totalScore < 31 else { return false }
    }

    let requiredStrongBands = searchMode == .guided
      ? max(3, match.bandCount / 2)
      : max(3, match.bandCount / 3)
    let bandCredit = max(0, (visionAlignmentEstimate?.agreementCount ?? 0) - 1)
    if match.strongBandCount + bandCredit < requiredStrongBands && match.pixelScore > 8.8 {
      return false
    }

    if match.worstBandScore > (searchMode == .guided ? 26 : 29), match.bandVariance > 18 {
      return false
    }

    if let expectedDeltaPixels, expectedDeltaPixels > 0 {
      let tolerance = max(28, expectedDeltaPixels)
      if abs(match.deltaY - expectedDeltaPixels) > tolerance && match.pixelScore > 9.5 {
        return false
      }
    }

    if let visionAlignmentEstimate, visionAlignmentEstimate.deltaY > 0 {
      let tolerance = searchMode == .guided
        ? max(20, visionAlignmentEstimate.deltaY / max(2, visionAlignmentEstimate.agreementCount))
        : max(32, Int(Double(visionAlignmentEstimate.deltaY) * 0.65))
      if abs(match.deltaY - visionAlignmentEstimate.deltaY) > tolerance && match.pixelScore > 10.5 {
        return false
      }
    }

    return true
  }

  private func isAmbiguous(
    _ searchResult: MatchSearchResult?,
    expectedDeltaPixels: Int?
  ) -> Bool {
    guard
      let searchResult,
      let runnerUp = searchResult.runnerUp
    else {
      return false
    }

    let best = searchResult.best
    let scoreGap = runnerUp.totalScore - best.totalScore
    let pixelGap = runnerUp.pixelScore - best.pixelScore
    let deltaGap = abs(runnerUp.deltaY - best.deltaY)
    let directionConflict = runnerUp.direction != best.direction

    if directionConflict && scoreGap < 2.4 {
      return true
    }

    if deltaGap >= max(40, best.deltaY / 3) && scoreGap < 1.3 {
      return true
    }

    if deltaGap >= max(28, best.deltaY / 4) && pixelGap < 0.9 && best.pixelScore > 8.5 {
      return true
    }

    if deltaGap >= max(28, best.deltaY / 4) && pixelGap < 0.5 && best.pixelScore > 2.5 {
      return true
    }

    if best.pixelScore > 14 && scoreGap < 2.0 {
      return true
    }

    if let expectedDeltaPixels, expectedDeltaPixels > 0 {
      let tolerance = max(56, expectedDeltaPixels / 2)
      if abs(best.deltaY - expectedDeltaPixels) > tolerance && scoreGap < 3.2 {
        return true
      }
    }

    return false
  }

  private func matcherConfidence(for match: Match) -> Double {
    let pixelComponent = max(0, 1 - match.pixelScore / 20)
    let totalComponent = max(0, 1 - match.totalScore / 32)
    let strongBandComponent = Double(match.strongBandCount) / Double(max(1, match.bandCount))
    let variancePenalty = min(1, match.bandVariance / 30)

    let confidence =
      pixelComponent * 0.4 +
      totalComponent * 0.3 +
      strongBandComponent * 0.2 +
      (1 - variancePenalty) * 0.1

    return min(1, max(0, confidence))
  }

  private func shouldValidateFastGuidedMatch(
    _ match: Match?,
    visionAlignmentEstimate: VisionAlignmentEstimate?
  ) -> Bool {
    guard let match else { return true }
    guard let visionAlignmentEstimate, visionAlignmentEstimate.deltaY > 0 else { return false }

    return matcherConfidence(for: match) < 0.82
      || fastGuidedMatchDisagreesWithVision(match, visionAlignmentEstimate: visionAlignmentEstimate)
  }

  private func fastGuidedMatchDisagreesWithVision(
    _ match: Match?,
    visionAlignmentEstimate: VisionAlignmentEstimate?
  ) -> Bool {
    guard let match, let visionAlignmentEstimate, visionAlignmentEstimate.deltaY > 0 else { return false }

    let tolerance: Int
    if visionAlignmentEstimate.agreementCount >= 2 {
      tolerance = max(18, visionAlignmentEstimate.deltaY / 3)
    } else {
      tolerance = max(32, visionAlignmentEstimate.deltaY / 2)
    }

    return abs(match.deltaY - visionAlignmentEstimate.deltaY) > tolerance
  }

  private func hasStrongVisionMovement(_ visionAlignmentEstimate: VisionAlignmentEstimate?) -> Bool {
    guard let visionAlignmentEstimate else { return false }
    return visionAlignmentEstimate.agreementCount >= 2 && visionAlignmentEstimate.deltaY >= 10
  }

  private func isLikelyDuplicateBoundary(
    frameDifference: Double,
    match: Match?,
    expectedDeltaPixels: Int?,
    visionAlignmentEstimate: VisionAlignmentEstimate?
  ) -> Bool {
    guard frameDifference < 8.5 else { return false }
    guard !hasStrongVisionMovement(visionAlignmentEstimate) else { return false }
    guard let match else { return true }

    let priorDelta = lastMatch?.deltaY ?? 0
    let baselineDelta = max(priorDelta, expectedDeltaPixels ?? 0)
    let suspiciousDeltaCeiling = max(18, min(36, max(baselineDelta / 2, priorDelta / 3)))
    let suspiciousExpectedMismatch = baselineDelta > 0 && match.deltaY < max(18, baselineDelta / 2)
    let lowConfidence = matcherConfidence(for: match) < 0.84

    return lowConfidence || suspiciousExpectedMismatch || match.deltaY <= suspiciousDeltaCeiling
  }

  private func clamp(_ value: Int, to range: ClosedRange<Int>) -> Int {
    min(range.upperBound, max(range.lowerBound, value))
  }

  private func estimateVisionAlignment(
    previous: RasterImage,
    current: RasterImage,
    headerHeight: Int,
    footerHeight: Int,
    leadingStaticWidth: Int,
    trailingStaticWidth: Int
  ) -> VisionAlignmentEstimate? {
    let interval = ScrollingCaptureSignpost.begin("Vision registration", context: activeTraceContext)
    defer { ScrollingCaptureSignpost.end(interval) }
    guard let (xStart, xEnd) = matchingColumnBounds(
      width: previous.width,
      leadingStaticWidth: leadingStaticWidth,
      trailingStaticWidth: trailingStaticWidth
    ) else {
      return nil
    }

    let contentHeight = previous.height - headerHeight - footerHeight
    guard contentHeight > 80 else { return nil }

    let verticalTrim = min(24, max(6, contentHeight / 24))
    let startRow = headerHeight + verticalTrim
    let rowCount = contentHeight - verticalTrim * 2
    guard rowCount > 64 else { return nil }

    var regions: [(xStart: Int, xEnd: Int, startRow: Int, rowCount: Int)] = [
      (xStart, xEnd, startRow, rowCount)
    ]

    let contentWidth = xEnd - xStart
    if contentWidth > 220 {
      let horizontalTrim = max(14, min(36, contentWidth / 8))
      regions.append((
        xStart + horizontalTrim,
        xEnd - horizontalTrim,
        startRow,
        rowCount
      ))
    }

    if rowCount > 170 {
      let centeredRowCount = max(96, Int(Double(rowCount) * 0.72))
      let centeredStartRow = startRow + (rowCount - centeredRowCount) / 2
      regions.append((xStart, xEnd, centeredStartRow, centeredRowCount))
    }

    var samples: [Int] = []

    for region in regions {
      if let delta = estimateVisionTranslation(
        previous: previous,
        current: current,
        xStart: region.xStart,
        xEnd: region.xEnd,
        startRow: region.startRow,
        rowCount: region.rowCount
      ) {
        samples.append(delta)
      }
    }

    guard !samples.isEmpty else { return nil }

    let sortedSamples = samples.sorted()
    var bestCluster: [Int] = []

    for sample in sortedSamples {
      let tolerance = max(6, sample / 10)
      let cluster = sortedSamples.filter { abs($0 - sample) <= tolerance }
      if cluster.count > bestCluster.count {
        bestCluster = cluster
      }
    }

    let chosenSamples = bestCluster.isEmpty ? sortedSamples : bestCluster
    let medianIndex = chosenSamples.count / 2
    let deltaY = chosenSamples[medianIndex]
    let deltaSpread = max(0, (chosenSamples.last ?? deltaY) - (chosenSamples.first ?? deltaY))

    return VisionAlignmentEstimate(
      deltaY: deltaY,
      agreementCount: chosenSamples.count,
      observedCount: samples.count,
      deltaSpread: deltaSpread
    )
  }

  private func estimateVisionTranslation(
    previous: RasterImage,
    current: RasterImage,
    xStart: Int,
    xEnd: Int,
    startRow: Int,
    rowCount: Int
  ) -> Int? {
    guard
      let previousImage = previous.makeCroppedCGImage(
        xStart: xStart,
        xEnd: xEnd,
        startRow: startRow,
        rowCount: rowCount
      ),
      let currentImage = current.makeCroppedCGImage(
        xStart: xStart,
        xEnd: xEnd,
        startRow: startRow,
        rowCount: rowCount
      )
    else {
      return nil
    }

    let request = VNTranslationalImageRegistrationRequest(
      targetedCGImage: currentImage,
      options: [:],
      completionHandler: nil
    )
    let handler = VNSequenceRequestHandler()

    do {
      try handler.perform([request], on: previousImage)
    } catch {
      return nil
    }

    guard let observation = request.results?.first as? VNImageTranslationAlignmentObservation else {
      return nil
    }

    let transform = observation.alignmentTransform
    let horizontalShift = abs(transform.tx)
    let verticalShift = abs(transform.ty)

    guard horizontalShift.isFinite, verticalShift.isFinite else { return nil }
    guard verticalShift >= 6 else { return nil }
    guard horizontalShift <= max(10, CGFloat(previousImage.width) * 0.03) else { return nil }

    let deltaY = Int(round(verticalShift))
    let maxUsefulDelta = max(18, rowCount - max(72, Int(Double(rowCount) * 0.12)))
    guard deltaY <= maxUsefulDelta else { return nil }

    return deltaY
  }

  private func matchingColumnBounds(
    width: Int,
    leadingStaticWidth: Int,
    trailingStaticWidth: Int
  ) -> (Int, Int)? {
    let safetyInset = max(10, width / 48)
    let xStart = max(leadingStaticWidth, leadingStaticWidth + safetyInset)
    let xEnd = min(width, width - trailingStaticWidth - safetyInset)
    guard xEnd - xStart >= max(48, width / 5) else {
      let fallbackStart = min(max(0, leadingStaticWidth), max(0, width - 2))
      let fallbackEnd = max(fallbackStart + 1, width - trailingStaticWidth)
      return fallbackEnd - fallbackStart >= max(40, width / 6)
        ? (fallbackStart, fallbackEnd)
        : nil
    }

    return (xStart, xEnd)
  }
}
