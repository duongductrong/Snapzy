//
//  ScrollingCaptureOffsetVerifier.swift
//  Snapzy
//
//  Checks a candidate scroll offset against the two frames it claims to
//  describe, judging only rows that carry content.
//

import Foundation

/// Score-based matching cannot separate offsets on a page with large flat
/// areas: white matches white at every offset, so many candidates tie and the
/// correct one is discarded as ambiguous.
///
/// The verification asks the definition of the offset instead. If content moved
/// up by `offset`, row `y` of the current frame is row `y + offset` of the
/// previous one, and that must hold across the whole overlap — not just the
/// bands the search sampled. Rows that carry no contrast are left out, because
/// they agree however the frames are aligned, and a repeated layout that
/// matches over a narrow band does not survive the whole-overlap check.
nonisolated enum ScrollingCaptureOffsetVerifier {
  /// Luma difference above which one sample is judged not to match. Generous,
  /// because a correct offset still differs where text was re-rasterised, a
  /// caret blinked, or an image finished decoding between frames.
  static let maximumSampleDifference = 24
  /// Difference below which a sample counts as unchanged from the same place in
  /// the previous frame. Fixed chrome is drawn identically, so this is tight:
  /// content that merely looks similar must not be mistaken for it.
  static let unchangedSampleDifference = 6
  /// Share of a row's contrasty samples that must agree for the row to match.
  ///
  /// Counted per sample rather than averaged over the row. A repeating layout
  /// lines up at a multiple of its period everywhere except the few columns
  /// that differ, and a mean over the row hides that minority: the rows read as
  /// matching and a wrong repeat is confirmed.
  static let minimumMatchingSampleFraction = 0.8
  /// Overlap smaller than this proves nothing.
  static let minimumOverlapRows = 16
  /// A row that varies by less than this, both along its width and against the
  /// row above it, counts as background and is left out.
  static let backgroundRowSpread = 12
  /// Rows with content needed before the verdict means anything.
  static let minimumInformativeRows = 4
  /// Share of those rows that must agree. Not all of them, because a capture
  /// region can hold fixed chrome that no offset makes agree.
  static let minimumMatchingRowFraction = 0.5

  /// Rows sampled down the overlap, and samples taken along each row. A sparse
  /// grid cannot separate neighbouring offsets on a page of text: both the
  /// right offset and one a pixel away came back confirmed, and the sweep then
  /// had a band of candidates with nothing to choose between.
  static let rowSamples = 160
  static let columnSamples = 64

  /// What the frames say about an offset, before it is turned into a verdict.
  struct Evidence {
    /// Rows carrying anything at all, judgeable or not. Blank page has none.
    var rowsWithContent: Int
    /// Rows that carry content and are not fixed chrome.
    var informativeRows: Int
    /// Informative rows that agree at this offset.
    var matchingRows: Int

    var matchingFraction: Double {
      informativeRows > 0 ? Double(matchingRows) / Double(informativeRows) : 0
    }
  }

  enum Verdict {
    case verified
    case rejected
    /// The overlap is blank page: no row carries anything to see, so it stitches
    /// seamlessly however the frames are aligned.
    case blank
    /// The overlap carries content, but not in a form this check can judge, so
    /// the caller should fall back to its own scoring.
    case noEvidence

    var isVerified: Bool { self == .verified }
  }

  /// - Returns: true when `offset` is consistent with the two frames. An
  ///   overlap with too little content to judge counts as unverified.
  static func matches(
    previous: ScrollingCaptureLumaPlane,
    current: ScrollingCaptureLumaPlane,
    offset: Int,
    headerHeight: Int = 0,
    footerHeight: Int = 0,
    columnStart: Int = 0,
    columnEnd: Int? = nil
  ) -> Bool {
    verdict(
      previous: previous,
      current: current,
      offset: offset,
      headerHeight: headerHeight,
      footerHeight: footerHeight,
      columnStart: columnStart,
      columnEnd: columnEnd
    ).isVerified
  }

  /// Judges `offset` against the two frames it claims to describe.
  static func verdict(
    previous: ScrollingCaptureLumaPlane,
    current: ScrollingCaptureLumaPlane,
    offset: Int,
    headerHeight: Int = 0,
    footerHeight: Int = 0,
    columnStart: Int = 0,
    columnEnd: Int? = nil
  ) -> Verdict {
    guard
      let evidence = evidence(
        previous: previous,
        current: current,
        offset: offset,
        headerHeight: headerHeight,
        footerHeight: footerHeight,
        columnStart: columnStart,
        columnEnd: columnEnd
      )
    else {
      let comparable = offset > 0
        && previous.width == current.width
        && previous.height == current.height
      return comparable ? .noEvidence : .rejected
    }

    guard evidence.rowsWithContent >= minimumInformativeRows else { return .blank }
    guard evidence.informativeRows >= minimumInformativeRows else { return .noEvidence }
    return evidence.matchingFraction >= minimumMatchingRowFraction ? .verified : .rejected
  }

  /// Counts how the frames answer at `offset`.
  ///
  /// - Returns: nil when the overlap is too small or too narrow to judge.
  static func evidence(
    previous: ScrollingCaptureLumaPlane,
    current: ScrollingCaptureLumaPlane,
    offset: Int,
    headerHeight: Int = 0,
    footerHeight: Int = 0,
    columnStart: Int = 0,
    columnEnd: Int? = nil,
    rowSamples: Int = ScrollingCaptureOffsetVerifier.rowSamples,
    columnSamples: Int = ScrollingCaptureOffsetVerifier.columnSamples
  ) -> Evidence? {
    plan(
      previous: previous,
      current: current,
      headerHeight: headerHeight,
      footerHeight: footerHeight,
      columnStart: columnStart,
      columnEnd: columnEnd,
      rowSamples: rowSamples,
      columnSamples: columnSamples
    )?.evidence(offset: offset)
  }

  /// Per-strip and seam-zone agreement summary used by the conditional fast path
  /// to prove multi-region visual consensus before skipping Vision.
  struct FastPathConsensus {
    struct BandSummary {
      let informativeRows: Int
      let matchingRows: Int

      var matchingFraction: Double {
        informativeRows > 0 ? Double(matchingRows) / Double(informativeRows) : 0
      }
    }

    let totalInformativeRows: Int
    let totalMatchingRows: Int
    let bands: [BandSummary]
    let seamInformativeRows: Int
    let seamMatchingRows: Int
    let seamMeanAbsLumaError: Double

    var overallMatchingFraction: Double {
      totalInformativeRows > 0 ? Double(totalMatchingRows) / Double(totalInformativeRows) : 0
    }

    var seamMatchingFraction: Double {
      seamInformativeRows > 0 ? Double(seamMatchingRows) / Double(seamInformativeRows) : 0
    }
  }

  /// Everything about a pair of frames that does not depend on the offset:
  /// which sampled rows carry content, which of those are fixed chrome, and
  /// where along each row the contrast sits.
  ///
  /// All of it is a property of `current`, or of `current` against the same row
  /// of `previous`, so it is measured once and reused for every offset a caller
  /// asks about. Reading it again per offset made judging the thousand offsets
  /// of a sweep take seconds a frame.
  struct Plan {
    fileprivate let previous: ScrollingCaptureLumaPlane
    fileprivate let current: ScrollingCaptureLumaPlane
    fileprivate let rows: [Row]
    /// First row below the scrolling area.
    fileprivate let contentBottom: Int
    fileprivate let contentTop: Int
    let totalRowsWithContent: Int
    let totalInformativeRows: Int
    let totalChangedSamples: Int

    fileprivate struct Row {
      let y: Int
      /// Columns carrying contrast, with the value `current` holds at each.
      let columns: [Int]
      let values: [Int]
      /// Exact mismatch ceiling equivalent to `Double(agreeing) / Double(columns.count) >= minimumMatchingSampleFraction`.
      let maxAllowedMismatches: Int
      let hasContent: Bool
      /// Carries content and is not fixed chrome, so an offset has to explain it.
      let isInformative: Bool
    }

    /// Counts how the frames answer at `offset`.
    func evidence(offset: Int) -> Evidence? {
      guard offset > 0 else { return nil }
      let upper = contentBottom - offset
      guard upper - contentTop >= minimumOverlapRows else { return nil }

      let width = previous.width
      var rowsWithContent = 0
      var informativeRows = 0
      var matchedRows = 0

      previous.withUnsafePixels { prevPixels in
        guard let prevBase = prevPixels.baseAddress else { return }
        rows.withUnsafeBufferPointer { rowBuf in
          guard let rowBase = rowBuf.baseAddress else { return }
          let rowCount = rowBuf.count
          var rowIdx = 0
          while rowIdx < rowCount {
            let row = rowBase[rowIdx]
            if row.y >= upper { break }
            if row.hasContent { rowsWithContent += 1 }
            if row.isInformative {
              informativeRows += 1
              let prevRowOffset = (row.y + offset) * width
              let allowedMismatches = row.maxAllowedMismatches
              var mismatches = 0
              row.columns.withUnsafeBufferPointer { colBuf in
                row.values.withUnsafeBufferPointer { valBuf in
                  guard let colBase = colBuf.baseAddress, let valBase = valBuf.baseAddress else { return }
                  let count = colBuf.count
                  var index = 0
                  while index < count {
                    let previousValue = Int(prevBase[prevRowOffset + colBase[index]])
                    let curVal = valBase[index]
                    let diff = curVal >= previousValue ? curVal - previousValue : previousValue - curVal
                    if diff > maximumSampleDifference {
                      mismatches += 1
                      if mismatches > allowedMismatches { break }
                    }
                    index += 1
                  }
                }
              }
              if mismatches <= allowedMismatches {
                matchedRows += 1
              }
            }
            rowIdx += 1
          }
        }
      }

      return Evidence(
        rowsWithContent: rowsWithContent,
        informativeRows: informativeRows,
        matchingRows: matchedRows
      )
    }

    /// A scrollbar does not tell us how many pixels moved. Before applying
    /// motion priors, check for a unique translation of the moving samples,
    /// including small steps below the normal search floor. Reject a candidate
    /// on its first mismatch. Repeated or changing content uses the usual search.
    func uniqueTranslation() -> Int? {
      let length = contentBottom - contentTop
      let maxOffset = length - max(96, length / 4)
      guard maxOffset > 0, totalInformativeRows >= minimumInformativeRows else { return nil }
      let moving = rows.filter(\.isInformative)
      guard let first = moving.first else { return nil }
      return previous.withUnsafePixels { pixels in
        var candidate: Int?
        offsets: for offset in 1...maxOffset {
          var count = 0
          var last = first.y
          for row in moving {
            guard row.y + offset < contentBottom else { break }
            let base = (row.y + offset) * previous.width
            for i in row.columns.indices {
              let difference = abs(Int(pixels[base + row.columns[i]]) - row.values[i])
              if difference > unchangedSampleDifference { continue offsets }
            }
            count += 1
            last = row.y
          }
          // A blinking caret or a small selection alone is not a scroll.
          guard count >= minimumInformativeRows, last - first.y >= (length - offset) / 4 else { continue }
          guard candidate == nil else { return nil }
          candidate = offset
        }
        return candidate
      }
    }

    /// Judges `offset` against the two frames it was built from.
    func verdict(offset: Int) -> Verdict {
      guard let evidence = evidence(offset: offset) else {
        return offset > 0 ? .noEvidence : .rejected
      }
      guard evidence.rowsWithContent >= minimumInformativeRows else { return .blank }
      guard evidence.informativeRows >= minimumInformativeRows else { return .noEvidence }
      return evidence.matchingFraction >= minimumMatchingRowFraction ? .verified : .rejected
    }

    /// Measures consensus across 3 disjoint vertical strips plus seam-zone luma error
    /// near `contentBottom - offset`.
    func fastPathConsensus(offset: Int, bandCount: Int = 3) -> FastPathConsensus? {
      guard offset > 0, bandCount >= 1 else { return nil }
      let upper = contentBottom - offset
      let overlap = upper - contentTop
      guard overlap >= minimumOverlapRows * bandCount else { return nil }

      let seamZoneHeight = min(96, max(32, overlap / 4))
      let seamStart = max(contentTop, upper - seamZoneHeight)
      let width = previous.width

      var bandInformative = Array(repeating: 0, count: bandCount)
      var bandMatching = Array(repeating: 0, count: bandCount)
      var totalInformative = 0
      var totalMatching = 0
      var seamInformative = 0
      var seamMatching = 0
      var seamErrorSum = 0
      var seamSampleCount = 0

      previous.withUnsafePixels { prevPixels in
        guard let prevBase = prevPixels.baseAddress else { return }
        for row in rows {
          guard row.y < upper else { break }
          guard row.isInformative else { continue }

          let bandIndex = min(bandCount - 1, max(0, ((row.y - contentTop) * bandCount) / overlap))
          let inSeamZone = row.y >= seamStart
          totalInformative += 1
          bandInformative[bandIndex] += 1
          if inSeamZone { seamInformative += 1 }

          let prevRowOffset = (row.y + offset) * width
          let cols = row.columns
          let vals = row.values
          let count = cols.count
          var mismatches = 0
          var rowErrorSum = 0
          var index = 0
          while index < count {
            let diff = abs(vals[index] - Int(prevBase[prevRowOffset + cols[index]]))
            if inSeamZone { rowErrorSum += diff }
            if diff > maximumSampleDifference {
              mismatches += 1
              if !inSeamZone && mismatches > row.maxAllowedMismatches { break }
            }
            index += 1
          }

          if inSeamZone {
            seamErrorSum += rowErrorSum
            seamSampleCount += count
          }
          if mismatches <= row.maxAllowedMismatches {
            totalMatching += 1
            bandMatching[bandIndex] += 1
            if inSeamZone { seamMatching += 1 }
          }
        }
      }

      let bands = (0..<bandCount).map {
        FastPathConsensus.BandSummary(informativeRows: bandInformative[$0], matchingRows: bandMatching[$0])
      }
      let seamMeanError = seamSampleCount > 0 ? Double(seamErrorSum) / Double(seamSampleCount) : 255.0
      return FastPathConsensus(
        totalInformativeRows: totalInformative,
        totalMatchingRows: totalMatching,
        bands: bands,
        seamInformativeRows: seamInformative,
        seamMatchingRows: seamMatching,
        seamMeanAbsLumaError: seamMeanError
      )
    }

    /// Scans `range` (skipping `candidate ± exclusionRadius`) for distinct competing offset
    /// peaks that reach `competingMatchingFraction` under the standard ±24 luma tolerance.
    /// Returns one representative offset per contiguous competing run (up to `maxPeaks`)
    /// so the caller can distinguish genuine repeating layouts from loose-luma coincidences.
    func competingOffsetPeaks(
      excluding candidate: Int,
      exclusionRadius: Int,
      in range: ClosedRange<Int>,
      competingMatchingFraction: Double = 0.35,
      maxPeaks: Int = 8
    ) -> [Int]? {
      let width = previous.width
      let informative = rows.filter(\.isInformative)
      guard informative.count >= minimumInformativeRows else { return nil }

      return previous.withUnsafePixels { prevPixels in
        guard let prevBase = prevPixels.baseAddress else { return nil }
        var peaks: [Int] = []
        var activeCount = informative.count
        var inRun = false
        var bestRunOffset = 0
        var bestRunMatches = -1
        var lastRunOffset = Int.min

        func flushRun() {
          if inRun {
            peaks.append(bestRunOffset)
            inRun = false
            bestRunMatches = -1
          }
        }

        for offset in range {
          let upper = contentBottom - offset
          while activeCount > 0 && informative[activeCount - 1].y >= upper {
            activeCount -= 1
          }
          guard abs(offset - candidate) > exclusionRadius else {
            flushRun()
            continue
          }
          guard upper - contentTop >= minimumOverlapRows else { break }
          guard activeCount >= minimumInformativeRows else {
            flushRun()
            continue
          }

          let requiredMatches = max(
            minimumInformativeRows,
            Int(ceil(Double(activeCount) * competingMatchingFraction))
          )
          let maxAllowedRowFailures = activeCount - requiredMatches
          var matchedRows = 0
          var failedRows = 0

          var rowIndex = 0
          while rowIndex < activeCount {
            let row = informative[rowIndex]
            let prevRowOffset = (row.y + offset) * width
            let allowedMismatches = row.maxAllowedMismatches
            var mismatches = 0
            row.columns.withUnsafeBufferPointer { colBuf in
              row.values.withUnsafeBufferPointer { valBuf in
                guard let colBase = colBuf.baseAddress, let valBase = valBuf.baseAddress else { return }
                let count = colBuf.count
                var i = 0
                while i < count {
                  let curVal = valBase[i]
                  let prevVal = Int(prevBase[prevRowOffset + colBase[i]])
                  let diff = curVal >= prevVal ? curVal - prevVal : prevVal - curVal
                  if diff > maximumSampleDifference {
                    mismatches += 1
                    if mismatches > allowedMismatches { break }
                  }
                  i += 1
                }
              }
            }
            if mismatches <= allowedMismatches {
              matchedRows += 1
            } else {
              failedRows += 1
              if failedRows > maxAllowedRowFailures { break }
            }
            rowIndex += 1
          }

          if matchedRows >= requiredMatches {
            if inRun && offset - lastRunOffset <= 4 {
              if matchedRows > bestRunMatches {
                bestRunMatches = matchedRows
                bestRunOffset = offset
              }
            } else {
              flushRun()
              if peaks.count >= maxPeaks { return peaks }
              inRun = true
              bestRunOffset = offset
              bestRunMatches = matchedRows
            }
            lastRunOffset = offset
          } else if inRun && offset - lastRunOffset > 4 {
            flushRun()
            if peaks.count >= maxPeaks { return peaks }
          }
        }
        flushRun()
        return peaks
      }
    }

    /// Computes the fraction of informative rows matching at `offset` under a stricter
    /// luma tolerance (`tolerance`, default 10), separating genuine repeating patterns
    /// from loose ±24 luma coincidences.
    func tightMatchingFraction(offset: Int, tolerance: Int = 10) -> Double {
      guard offset > 0 else { return 0 }
      let upper = contentBottom - offset
      guard upper - contentTop >= minimumOverlapRows else { return 0 }

      let width = previous.width
      var informativeRows = 0
      var matchedRows = 0

      previous.withUnsafePixels { prevPixels in
        guard let prevBase = prevPixels.baseAddress else { return }
        for row in rows {
          guard row.y < upper else { break }
          guard row.isInformative else { continue }
          informativeRows += 1

          let prevRowOffset = (row.y + offset) * width
          let allowedMismatches = row.maxAllowedMismatches
          let cols = row.columns
          let vals = row.values
          let count = cols.count
          var mismatches = 0
          var i = 0
          while i < count {
            if abs(vals[i] - Int(prevBase[prevRowOffset + cols[i]])) > tolerance {
              mismatches += 1
              if mismatches > allowedMismatches { break }
            }
            i += 1
          }
          if mismatches <= allowedMismatches {
            matchedRows += 1
          }
        }
      }

      guard informativeRows >= minimumInformativeRows else { return 0 }
      return Double(matchedRows) / Double(informativeRows)
    }
  }

  /// Measures what the two frames say regardless of offset. Rows are sampled
  /// over the whole scrolling area, so every offset is judged on the same rows
  /// and their answers can be compared.
  ///
  /// - Returns: nil when the frames cannot be compared at all.
  static func plan(
    previous: ScrollingCaptureLumaPlane,
    current: ScrollingCaptureLumaPlane,
    headerHeight: Int = 0,
    footerHeight: Int = 0,
    columnStart: Int = 0,
    columnEnd: Int? = nil,
    rowSamples: Int = ScrollingCaptureOffsetVerifier.rowSamples,
    columnSamples: Int = ScrollingCaptureOffsetVerifier.columnSamples
  ) -> Plan? {
    guard
      previous.width == current.width,
      previous.height == current.height
    else { return nil }

    let firstColumn = max(0, columnStart)
    let lastColumn = min(previous.width, columnEnd ?? previous.width)
    let columnSpan = lastColumn - firstColumn
    guard columnSpan > 1 else { return nil }

    // Rows of `current` that could have come from `previous`, skipping fixed
    // chrome at either edge: those rows match at every offset.
    let contentTop = headerHeight
    let contentBottom = previous.height - footerHeight
    guard contentBottom - contentTop >= minimumOverlapRows else { return nil }

    let rowStep = max(1, (contentBottom - contentTop) / max(1, rowSamples))
    let columnStep = max(1, columnSpan / max(1, columnSamples))

    let width = previous.width
    var rows: [Plan.Row] = []
    rows.reserveCapacity((contentBottom - contentTop) / rowStep + 1)
    var totalRowsWithContent = 0
    var totalInformativeRows = 0
    var totalChangedSamples = 0

    previous.withUnsafePixels { prevPixels in
      current.withUnsafePixels { currPixels in
        guard let prevBase = prevPixels.baseAddress, let currBase = currPixels.baseAddress else { return }

        var row = contentTop
        while row < contentBottom {
          var columns: [Int] = []
          var values: [Int] = []
          var unchanged = 0
          var minimum = 255
          var maximum = 0
          var verticalChange = 0
          var samples = 0
          let rowOffset = row * width
          let rowAboveOffset = (row > 0 ? row - 1 : 0) * width

          var column = firstColumn
          while column < lastColumn {
            let value = Int(currBase[rowOffset + column])
            if value < minimum { minimum = value }
            if value > maximum { maximum = value }
            let aboveVal = Int(currBase[rowAboveOffset + column])
            let vDiff = value >= aboveVal ? value - aboveVal : aboveVal - value
            if vDiff > verticalChange { verticalChange = vDiff }
            let prevVal = Int(prevBase[rowOffset + column])
            let pDiff = value >= prevVal ? value - prevVal : prevVal - value
            if pDiff > unchangedSampleDifference {
              totalChangedSamples += 1
            }
            samples += 1

            // Samples that carry contrast say the most: flat background agrees
            // however the frames are aligned.
            let nextCol = column + columnStep < lastColumn ? column + columnStep : lastColumn - 1
            let neighbour = Int(currBase[rowOffset + nextCol])
            let hDiff = value >= neighbour ? value - neighbour : neighbour - value
            if hDiff >= backgroundRowSpread {
              columns.append(column)
              values.append(value)
              if pDiff <= unchangedSampleDifference {
                unchanged += 1
              }
            }
            column += columnStep
          }

          // Both directions count: a line of text varies along its width, while a
          // horizontal rule is flat across but differs sharply from the row above.
          let spread = max(maximum - minimum, verticalChange)
          if samples > 0, spread >= backgroundRowSpread {
            // A row that did not move is fixed chrome — a toolbar, a pinned header, a
            // prompt box — and no offset makes it agree. On a window capture such
            // rows can outnumber the scrolling content and vote down the true
            // offset, so they say nothing either way.
            let stayedPut = columns.count >= 2
              && Double(unchanged) / Double(columns.count) >= minimumMatchingSampleFraction
            let isInformative = columns.count >= 3 && !stayedPut
            let maxAllowedMismatches: Int
            if isInformative {
              var required = columns.count
              var k = 0
              while k <= columns.count {
                if Double(k) / Double(columns.count) >= minimumMatchingSampleFraction {
                  required = k
                  break
                }
                k += 1
              }
              maxAllowedMismatches = columns.count - required
              totalInformativeRows += 1
            } else {
              maxAllowedMismatches = 0
            }
            totalRowsWithContent += 1

            rows.append(
              Plan.Row(
                y: row,
                columns: isInformative ? columns : [],
                values: isInformative ? values : [],
                maxAllowedMismatches: maxAllowedMismatches,
                hasContent: true,
                isInformative: isInformative
              )
            )
          }
          row += rowStep
        }
      }
    }

    return Plan(
      previous: previous,
      current: current,
      rows: rows,
      contentBottom: contentBottom,
      contentTop: contentTop,
      totalRowsWithContent: totalRowsWithContent,
      totalInformativeRows: totalInformativeRows,
      totalChangedSamples: totalChangedSamples
    )
  }
}
