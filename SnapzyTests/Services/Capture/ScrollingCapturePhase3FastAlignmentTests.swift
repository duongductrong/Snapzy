//
//  ScrollingCapturePhase3FastAlignmentTests.swift
//  SnapzyTests
//
//  Tests for Phase 3 conditional Vision fast path, 3-strip consensus,
//  anti-repetition Vision fallback, direct-range sweep equivalence,
//  blank-region tentative safety, and rollback flag parity.
//

import CoreGraphics
import Foundation
import XCTest
@testable import Snapzy

final class ScrollingCapturePhase3FastAlignmentTests: XCTestCase {

  // MARK: - Conditional Vision Fast Path & Parity

  func testConditionalVision_skipsVisionOnWarmHighDetailFramesAndMatchesLegacyByteForByte() throws {
    let width = 360
    let height = 480
    let step = 80
    let offsets = [0, 80, 160, 240, 320, 400, 480]

    let legacy = ScrollingCaptureStitcher(useConditionalVision: false)
    let conditional = ScrollingCaptureStitcher(useConditionalVision: true)

    let frames = try offsets.map { offset in
      try XCTUnwrap(makeUniqueTexturedFrame(width: width, height: height, offset: offset))
    }

    _ = legacy.start(with: frames[0])
    _ = conditional.start(with: frames[0])

    var skippedVisionCount = 0
    for index in 1..<frames.count {
      let legacyUpdate = try XCTUnwrap(
        legacy.append(frames[index], maxOutputHeight: 10_000, expectedSignedDeltaPixels: step, renderMergedImage: false)
      )
      let condUpdate = try XCTUnwrap(
        conditional.append(frames[index], maxOutputHeight: 10_000, expectedSignedDeltaPixels: step, renderMergedImage: false)
      )

      guard case .appended(let legacyDelta) = legacyUpdate.outcome,
            case .appended(let condDelta) = condUpdate.outcome else {
        return XCTFail("Expected both stitchers to append at step \(index)")
      }
      XCTAssertEqual(condDelta, legacyDelta)
      XCTAssertEqual(condDelta, step)
      XCTAssertEqual(condUpdate.outputHeight, legacyUpdate.outputHeight)
      XCTAssertEqual(legacyUpdate.alignmentDebug?.didInvokeVision, true)

      if index == 1 {
        // First moving pair runs Vision to establish direction & initial fade measurement.
        XCTAssertEqual(condUpdate.alignmentDebug?.didInvokeVision, true)
      } else if condUpdate.alignmentDebug?.didInvokeVision == false {
        skippedVisionCount += 1
        XCTAssertEqual(condUpdate.alignmentDebug?.path, .fastGuided)
      }
    }

    XCTAssertGreaterThanOrEqual(skippedVisionCount, offsets.count - 2)

    let legacyRGBA = try XCTUnwrap(rgbaBytes(of: try XCTUnwrap(legacy.mergedImage())))
    let condRGBA = try XCTUnwrap(rgbaBytes(of: try XCTUnwrap(conditional.mergedImage())))
    XCTAssertEqual(condRGBA, legacyRGBA, "Conditional Vision output must match legacy byte-for-byte")
  }

  // MARK: - Mandatory Vision Fallback Triggers

  func testConditionalVision_keepsVisionForRepeatedPatternsAndRejectsIntermediateAndSkippedFrames() throws {
    let width = 280
    let height = 360
    let frame0 = try XCTUnwrap(makeRepeatedBandFrame(width: width, height: height, offset: 0, period: 48))
    let frame1 = try XCTUnwrap(makeRepeatedBandFrame(width: width, height: height, offset: 80, period: 48))
    let frame2 = try XCTUnwrap(makeRepeatedBandFrame(width: width, height: height, offset: 160, period: 48))

    let stitcher = ScrollingCaptureStitcher(useConditionalVision: true)
    _ = stitcher.start(with: frame0)
    let u1 = try XCTUnwrap(stitcher.append(frame1, maxOutputHeight: 10_000, expectedSignedDeltaPixels: 80, renderMergedImage: false))
    let u2 = try XCTUnwrap(stitcher.append(frame2, maxOutputHeight: 10_000, expectedSignedDeltaPixels: 80, renderMergedImage: false))

    if case .appended(let d1) = u1.outcome, case .appended(let d2) = u2.outcome {
      XCTAssertEqual(d1, 80)
      XCTAssertEqual(d2, 80)
    } else {
      XCTFail("Expected clean appends on known repeated step")
    }
    // Even after step 1, repeated layout MUST trigger Vision fallback rather than taking the Vision-free fast path.
    XCTAssertEqual(u2.alignmentDebug?.didInvokeVision, true)

    // Intermediate 12/80 frame must still be rejected.
    let intermediate = try XCTUnwrap(makeRepeatedBandFrame(width: width, height: height, offset: 172, period: 48))
    let uInter = try XCTUnwrap(
      stitcher.append(intermediate, maxOutputHeight: 10_000, expectedSignedDeltaPixels: 80, renderMergedImage: false)
    )
    if case .appended = uInter.outcome {
      XCTFail("Intermediate 12/80 frame on repeated page must be rejected")
    }
    XCTAssertEqual(uInter.alignmentDebug?.didInvokeVision, true)

    // Skipped-band 240/80 frame must still be rejected.
    let skipped = try XCTUnwrap(makeRepeatedBandFrame(width: width, height: height, offset: 400, period: 48))
    let uSkip = try XCTUnwrap(
      stitcher.append(skipped, maxOutputHeight: 10_000, expectedSignedDeltaPixels: 80, renderMergedImage: false)
    )
    if case .appended = uSkip.outcome {
      XCTFail("Skipped-band 240/80 frame on repeated page must be rejected")
    }
    XCTAssertEqual(uSkip.alignmentDebug?.didInvokeVision, true)

    // Settled 12/80 tail MUST run Vision and accept the exact 12 px tail!
    let settledTail = try XCTUnwrap(
      stitcher.append(
        intermediate,
        maxOutputHeight: 10_000,
        expectedSignedDeltaPixels: 80,
        renderMergedImage: false,
        allowsSettledPartialStep: true
      )
    )
    guard case .appended(let tailDelta) = settledTail.outcome else {
      return XCTFail("Expected settled 12/80 tail to append, got \(settledTail.outcome)")
    }
    XCTAssertEqual(tailDelta, 12)
    XCTAssertEqual(settledTail.alignmentDebug?.didInvokeVision, true)
  }

  func testConditionalVision_keepsVisionWhenPriorMissingOrWrongOrRequiresExpectedTravel() throws {
    let width = 360
    let height = 480
    let frames = try [0, 80, 160, 240, 320].map {
      try XCTUnwrap(makeUniqueTexturedFrame(width: width, height: height, offset: $0))
    }

    let stitcher = ScrollingCaptureStitcher(useConditionalVision: true)
    _ = stitcher.start(with: frames[0])
    _ = stitcher.append(frames[1], maxOutputHeight: 10_000, expectedSignedDeltaPixels: 80, renderMergedImage: false)

    // Missing prior -> must invoke Vision.
    let missingPrior = try XCTUnwrap(
      stitcher.append(frames[2], maxOutputHeight: 10_000, expectedSignedDeltaPixels: nil, renderMergedImage: false)
    )
    XCTAssertEqual(missingPrior.alignmentDebug?.didInvokeVision, true)
    if case .appended(let d) = missingPrior.outcome { XCTAssertEqual(d, 80) } else { XCTFail("Expected append") }

    // Strongly wrong prior (2.5x) -> must invoke Vision and still stitch exact 80 px.
    let wrongPrior = try XCTUnwrap(
      stitcher.append(frames[3], maxOutputHeight: 10_000, expectedSignedDeltaPixels: 200, renderMergedImage: false)
    )
    XCTAssertEqual(wrongPrior.alignmentDebug?.didInvokeVision, true)
    if case .appended(let d) = wrongPrior.outcome { XCTAssertEqual(d, 80) } else { XCTFail("Expected append") }

    // Stale-frame requiresExpectedTravel -> must invoke Vision.
    let staleGuard = try XCTUnwrap(
      stitcher.append(
        frames[4],
        maxOutputHeight: 10_000,
        expectedSignedDeltaPixels: 80,
        renderMergedImage: false,
        requiresExpectedTravel: true
      )
    )
    XCTAssertEqual(staleGuard.alignmentDebug?.didInvokeVision, true)
    if case .appended(let d) = staleGuard.outcome { XCTAssertEqual(d, 80) } else { XCTFail("Expected append") }
  }

  func testConditionalVision_keepsVisionOnSmall16px1xSteps() throws {
    let width = 320
    let height = 160
    let step = 16
    let stitcher = ScrollingCaptureStitcher(useConditionalVision: true)
    _ = stitcher.start(with: try XCTUnwrap(makeUniqueTexturedFrame(width: width, height: height, offset: 0)))

    for index in 1...6 {
      let frame = try XCTUnwrap(makeUniqueTexturedFrame(width: width, height: height, offset: index * step))
      let update = try XCTUnwrap(
        stitcher.append(frame, maxOutputHeight: 10_000, expectedSignedDeltaPixels: step, renderMergedImage: false)
      )
      guard case .appended(let deltaY) = update.outcome else {
        return XCTFail("Expected 16 px 1x step \(index) to append, got \(update.outcome)")
      }
      XCTAssertEqual(deltaY, step)
      XCTAssertEqual(update.alignmentDebug?.didInvokeVision, true)
    }
  }

  // MARK: - OffsetVerifier 3-Strip Consensus & Exactness

  func testOffsetVerifierPlan_threeBandConsensusAndCompetingPeaks() throws {
    let width = 320
    let height = 420
    // 1. Unique textured pair at offset 70 -> all 3 vertical strips agree, seam error 0, no competing tight peaks.
    let prevUnique = try XCTUnwrap(ScrollingCaptureLumaPlane(cgImage: try XCTUnwrap(makeUniqueTexturedFrame(width: width, height: height, offset: 0))))
    let currUnique = try XCTUnwrap(ScrollingCaptureLumaPlane(cgImage: try XCTUnwrap(makeUniqueTexturedFrame(width: width, height: height, offset: 70))))
    let uniquePlan = try XCTUnwrap(ScrollingCaptureOffsetVerifier.plan(previous: prevUnique, current: currUnique))

    let consensus = try XCTUnwrap(uniquePlan.fastPathConsensus(offset: 70, bandCount: 3))
    XCTAssertEqual(consensus.bands.count, 3)
    XCTAssertTrue(consensus.bands.allSatisfy { $0.informativeRows >= 4 && $0.matchingFraction >= 0.95 })
    XCTAssertLessThanOrEqual(consensus.seamMeanAbsLumaError, 1.0)
    let uniquePeaks = try XCTUnwrap(uniquePlan.competingOffsetPeaks(excluding: 70, exclusionRadius: 12, in: 14...300))
    XCTAssertTrue(uniquePeaks.allSatisfy { uniquePlan.tightMatchingFraction(offset: $0, tolerance: 10) < 0.35 })

    // 2. Horizontally textured repeating table (period 48, offset 80) -> rich horizontal contrast
    // produces informative rows AND exposes competing repeat peaks at 80 ± 48 under tight luma check.
    let prevRep = try XCTUnwrap(ScrollingCaptureLumaPlane(cgImage: try XCTUnwrap(makeRepeatingTableFrame(width: width, height: height, offset: 0, period: 48))))
    let currRep = try XCTUnwrap(ScrollingCaptureLumaPlane(cgImage: try XCTUnwrap(makeRepeatingTableFrame(width: width, height: height, offset: 80, period: 48))))
    let repPlan = try XCTUnwrap(ScrollingCaptureOffsetVerifier.plan(previous: prevRep, current: currRep))
    let repPeaks = try XCTUnwrap(repPlan.competingOffsetPeaks(excluding: 80, exclusionRadius: 12, in: 14...300))
    XCTAssertFalse(repPeaks.isEmpty, "Textured repeating layout must expose competing peaks")
    XCTAssertTrue(
      repPeaks.contains { repPlan.tightMatchingFraction(offset: $0, tolerance: 10) >= 0.35 },
      "Competing repeat period must stay high under tight luma check"
    )

    // 3. Horizontally flat repeated bands (only 2 horizontal transitions per row) ->
    // competingOffsetPeaks returns nil (insufficient horizontal contrast -> conservative Vision fallback).
    let prevFlatRep = try XCTUnwrap(ScrollingCaptureLumaPlane(cgImage: try XCTUnwrap(makeRepeatedBandFrame(width: width, height: height, offset: 0, period: 48))))
    let currFlatRep = try XCTUnwrap(ScrollingCaptureLumaPlane(cgImage: try XCTUnwrap(makeRepeatedBandFrame(width: width, height: height, offset: 80, period: 48))))
    let flatRepPlan = try XCTUnwrap(ScrollingCaptureOffsetVerifier.plan(previous: prevFlatRep, current: currFlatRep))
    XCTAssertNil(flatRepPlan.competingOffsetPeaks(excluding: 80, exclusionRadius: 12, in: 14...300))
  }

  func testDirectRangeSweepEquivalence_matchesSetSortedProbesExactly() throws {
    let width = 320
    let height = 420
    let prev = try XCTUnwrap(ScrollingCaptureLumaPlane(cgImage: try XCTUnwrap(makeUniqueTexturedFrame(width: width, height: height, offset: 0))))
    let curr = try XCTUnwrap(ScrollingCaptureLumaPlane(cgImage: try XCTUnwrap(makeUniqueTexturedFrame(width: width, height: height, offset: 92))))
    let plan = try XCTUnwrap(ScrollingCaptureOffsetVerifier.plan(previous: prev, current: curr))

    let deltaRange = 14...300
    let expectations = [80, 96]
    let candidates = [92, 90]

    // Legacy Set(probes).sorted() order
    var probes: [Int] = []
    for expectation in expectations {
      let fineLower = max(deltaRange.lowerBound, expectation / 2)
      let fineUpper = min(deltaRange.upperBound, expectation * 2)
      if fineLower <= fineUpper { probes.append(contentsOf: fineLower...fineUpper) }
    }
    for candidate in candidates {
      let lower = max(deltaRange.lowerBound, candidate - 8)
      let upper = min(deltaRange.upperBound, candidate + 8)
      if lower <= upper { probes.append(contentsOf: lower...upper) }
    }
    probes.append(contentsOf: deltaRange.lowerBound...deltaRange.upperBound)

    let legacyVerified = Set(probes).sorted().filter { plan.verdict(offset: $0) == .verified }
    let directVerified = deltaRange.filter { plan.verdict(offset: $0) == .verified }
    XCTAssertEqual(directVerified, legacyVerified)
    XCTAssertTrue(directVerified.contains(92))
  }

  // MARK: - Blank Region Tentative Safety & No Acceleration

  func testBlankRegion_marksTentativeDoesNotAccelerateOrLearnAndRecoversConfirmedWhenContentReappears() throws {
    let width = 320
    let height = 360
    let step = 80
    // Real continuous page:
    //   0 ..< 440   : Content A
    // 440 ..< 800   : Pure white blank gap (360 px = 1 viewport)
    // 800 ..< 1600  : Content B reappearing from the bottom
    func pageFrame(offset: Int) throws -> CGImage {
      let bytesPerRow = width * 4
      var pixels = [UInt8](repeating: 255, count: height * bytesPerRow)
      for y in 0..<height {
        let logicalY = offset + y
        if logicalY >= 440 && logicalY < 800 {
          continue // pure white blank gap
        }
        for x in 0..<width {
          var z = UInt64(logicalY) &* 0x9E37_79B9_7F4A_7C15 &+ UInt64(x) &* 0xBF58_476D_1CE4_E5B9
          z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
          z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
          z = z ^ (z >> 31)
          let index = y * bytesPerRow + x * 4
          pixels[index] = UInt8(truncatingIfNeeded: z)
          pixels[index + 1] = UInt8(truncatingIfNeeded: z >> 8)
          pixels[index + 2] = UInt8(truncatingIfNeeded: z >> 16)
          pixels[index + 3] = 255
        }
      }
      return try XCTUnwrap(makeCGImage(width: width, height: height, bytesPerRow: bytesPerRow, pixels: pixels))
    }

    let stitcher = ScrollingCaptureStitcher(useConditionalVision: true)
    _ = stitcher.start(with: try pageFrame(offset: 0))

    var sawTentativeBlank = false
    var sawConfirmedAfterBlank = false
    // Scroll from 80 through 1040 in 80 px steps across Content A -> Blank Gap -> Content B.
    for offset in stride(from: step, through: 1_040, by: step) {
      let update = try XCTUnwrap(
        stitcher.append(try pageFrame(offset: offset), maxOutputHeight: 10_000, expectedSignedDeltaPixels: step, renderMergedImage: false)
      )
      guard case .appended(let deltaY) = update.outcome else {
        return XCTFail("Expected append at offset \(offset), got \(update.outcome)")
      }
      XCTAssertEqual(deltaY, step)
      if update.safety == .tentative(reason: "blank-overlap-estimated") {
        sawTentativeBlank = true
        XCTAssertTrue(stitcher.hasUnverifiedBlankTravel)
        XCTAssertEqual(update.alignmentDebug?.didInvokeVision, true, "Blank steps must never skip Vision")
      } else if sawTentativeBlank && update.safety == .confirmed {
        sawConfirmedAfterBlank = true
        XCTAssertFalse(stitcher.hasUnverifiedBlankTravel)
      }
    }
    XCTAssertTrue(sawTentativeBlank, "Expected tentative safety while crossing pure blank gap")
    XCTAssertTrue(sawConfirmedAfterBlank, "Expected .confirmed safety once Content B reappeared and verified")

    // Exceeding one viewport of blank rows stops appending and keeps a savable merged image.
    let blank = try XCTUnwrap(TestImageFactory.solidColor(width: width, height: height, red: 255, green: 255, blue: 255))
    var reachedBlankLimit = false
    for _ in 0..<12 {
      let u = try XCTUnwrap(
        stitcher.append(blank, maxOutputHeight: 10_000, expectedSignedDeltaPixels: step, renderMergedImage: false)
      )
      if case .ignoredNoMovement = u.outcome, u.likelyReachedBoundary {
        XCTAssertEqual(u.safety, .tentative(reason: "blank-overlap-limit"))
        reachedBlankLimit = true
        break
      }
    }
    XCTAssertTrue(reachedBlankLimit, "Blank region must cap at one viewport and stop synthesizing whitespace")
    XCTAssertNotNil(stitcher.mergedImage(), "Verified content before blank limit must remain savable")
  }

  func testLumaPlaneVImage_matchesScalarLumaFormulaBitForBit() {
    let width = 137
    let height = 29
    let bytesPerRow = width * 4 + 12 // include non-zero row padding
    var rgba = [UInt8](repeating: 0, count: height * bytesPerRow)
    for y in 0..<height {
      for x in 0..<width {
        let i = y * bytesPerRow + x * 4
        rgba[i] = UInt8((x * 19 + y * 37) & 0xFF)
        rgba[i + 1] = UInt8((x * 53 + y * 11) & 0xFF)
        rgba[i + 2] = UInt8((x * 7 + y * 83) & 0xFF)
        rgba[i + 3] = 255
      }
    }

    let plane = ScrollingCaptureLumaPlane(rgbaPixels: rgba, width: width, height: height, bytesPerRow: bytesPerRow)
    for y in 0..<height {
      for x in 0..<width {
        let i = y * bytesPerRow + x * 4
        let expected = (Int(rgba[i]) * 299 + Int(rgba[i + 1]) * 587 + Int(rgba[i + 2]) * 114) / 1000
        XCTAssertEqual(plane.value(x: x, y: y), expected, "Mismatch at (\(x), \(y))")
      }
    }
  }

  func testStationaryNonBlankFastPath_skipsVisionWithoutBreakingBlankOrSmallMove() throws {
    let width = 360
    let height = 420
    let frame0 = try XCTUnwrap(makeUniqueTexturedFrame(width: width, height: height, offset: 0))
    let frameSame = try XCTUnwrap(makeUniqueTexturedFrame(width: width, height: height, offset: 0))
    let frameMoved = try XCTUnwrap(makeUniqueTexturedFrame(width: width, height: height, offset: 24))

    let stitcher = ScrollingCaptureStitcher(useConditionalVision: true)
    _ = stitcher.start(with: frame0)

    let stationary = try XCTUnwrap(
      stitcher.append(frameSame, maxOutputHeight: 10_000, expectedSignedDeltaPixels: -29, renderMergedImage: false)
    )
    guard case .ignoredNoMovement = stationary.outcome else {
      return XCTFail("Expected .ignoredNoMovement for identical non-blank frame, got \(stationary.outcome)")
    }
    XCTAssertEqual(stationary.alignmentDebug?.path, .duplicateBoundary)
    XCTAssertEqual(stationary.alignmentDebug?.didInvokeVision, false, "Stationary non-blank frame should skip Vision")

    // A genuine small 24 px move right after must still append accurately.
    let moved = try XCTUnwrap(
      stitcher.append(frameMoved, maxOutputHeight: 10_000, expectedSignedDeltaPixels: -24, renderMergedImage: false)
    )
    guard case .appended(let deltaY) = moved.outcome else {
      return XCTFail("Expected .appended(24) after stationary frame, got \(moved.outcome)")
    }
    XCTAssertEqual(deltaY, 24)
  }

  // MARK: - Helpers

  private func makeUniqueTexturedFrame(width: Int, height: Int, offset: Int) -> CGImage? {
    let bytesPerRow = width * 4
    var pixels = [UInt8](repeating: 0, count: height * bytesPerRow)
    for y in 0..<height {
      let logicalY = offset + y
      for x in 0..<width {
        // SplitMix64 hash with no short vertical LCG period.
        var z = UInt64(logicalY) &* 0x9E37_79B9_7F4A_7C15 &+ UInt64(x) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        z = z ^ (z >> 31)
        let index = y * bytesPerRow + x * 4
        pixels[index] = UInt8(truncatingIfNeeded: z)
        pixels[index + 1] = UInt8(truncatingIfNeeded: z >> 8)
        pixels[index + 2] = UInt8(truncatingIfNeeded: z >> 16)
        pixels[index + 3] = 255
      }
    }
    return makeCGImage(width: width, height: height, bytesPerRow: bytesPerRow, pixels: pixels)
  }

  private func makeRepeatingTableFrame(width: Int, height: Int, offset: Int, period: Int) -> CGImage? {
    let bytesPerRow = width * 4
    var pixels = [UInt8](repeating: 0, count: height * bytesPerRow)
    for y in 0..<height {
      let logicalY = offset + y
      let phase = logicalY % period
      for x in 0..<width {
        let index = y * bytesPerRow + x * 4
        // Repeating structured cells across the whole width (rich horizontal contrast every 16 px).
        let cellBit = ((x / 12) + (phase / 8)) % 2 == 0
        let shade: UInt8 = cellBit ? UInt8(40 + (phase * 3) % 140) : UInt8(180 + (phase * 2) % 60)
        pixels[index] = shade
        pixels[index + 1] = UInt8((Int(shade) + (x % 32) * 2) % 255)
        pixels[index + 2] = UInt8((Int(shade) + (phase * 5)) % 255)
        pixels[index + 3] = 255
      }
    }
    return makeCGImage(width: width, height: height, bytesPerRow: bytesPerRow, pixels: pixels)
  }

  private func makeRepeatedBandFrame(width: Int, height: Int, offset: Int, period: Int) -> CGImage? {
    let bytesPerRow = width * 4
    var pixels = [UInt8](repeating: 0, count: height * bytesPerRow)
    for y in 0..<height {
      let logicalY = offset + y
      let phase = logicalY % period
      for x in 0..<width {
        let index = y * bytesPerRow + x * 4
        if x >= 40 && x < 96 {
          pixels[index] = UInt8((logicalY >> 8) & 0xFF)
          pixels[index + 1] = UInt8(logicalY & 0xFF)
          pixels[index + 2] = 90
        } else {
          pixels[index] = UInt8((phase * 17) % 200 + 20)
          pixels[index + 1] = UInt8((phase * 43) % 200 + 20)
          pixels[index + 2] = UInt8((phase * 89) % 200 + 20)
        }
        pixels[index + 3] = 255
      }
    }
    return makeCGImage(width: width, height: height, bytesPerRow: bytesPerRow, pixels: pixels)
  }

  private func makeCGImage(width: Int, height: Int, bytesPerRow: Int, pixels: [UInt8]) -> CGImage? {
    let data = Data(pixels) as CFData
    guard let provider = CGDataProvider(data: data) else { return nil }
    let bitmapInfo = CGBitmapInfo(
      rawValue: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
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

  private func rgbaBytes(of image: CGImage) -> [UInt8]? {
    let width = image.width
    let height = image.height
    let bytesPerRow = width * 4
    var buffer = [UInt8](repeating: 0, count: height * bytesPerRow)
    let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
    let ok = buffer.withUnsafeMutableBytes { raw -> Bool in
      guard let base = raw.baseAddress,
            let ctx = CGContext(
              data: base,
              width: width,
              height: height,
              bitsPerComponent: 8,
              bytesPerRow: bytesPerRow,
              space: CGColorSpaceCreateDeviceRGB(),
              bitmapInfo: bitmapInfo
            ) else { return false }
      ctx.interpolationQuality = .none
      ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
      return true
    }
    return ok ? buffer : nil
  }
}
