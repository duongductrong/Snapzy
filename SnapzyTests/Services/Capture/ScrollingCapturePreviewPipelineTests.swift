//
//  ScrollingCapturePreviewPipelineTests.swift
//  SnapzyTests
//
//  Unit tests for Phase 1 incremental tiled preview cache, background coalescing
//  pipeline, single-queue stitcher store, and MainActor UI stability invariants.
//

import CoreGraphics
import Foundation
import XCTest
@testable import Snapzy

final class ScrollingCapturePreviewPipelineTests: XCTestCase {

  // MARK: - Incremental Tile Cache

  func testTileCache_ingestsCommittedSlicesOnceAcrossLongHeights() throws {
    let width = 360
    let sliceHeight = 200
    let targetHeights = [1_000, 7_000, 19_000, 31_000]
    let cache = ScrollingCapturePreviewTileCache(tileHeight: 256, maxCacheBytes: 16 * 1024 * 1024)

    var committed: [ScrollingCapturePreviewSlice] = []
    var nextID: UInt64 = 1
    var totalHeight = 0
    var revision = 0

    for milestone in targetHeights {
      while totalHeight < milestone {
        let rows = min(sliceHeight, milestone - totalHeight)
        let buffer = makeColorBuffer(
          width: width,
          height: rows,
          red: UInt8((nextID * 37) % 250),
          green: UInt8((nextID * 73) % 250),
          blue: UInt8((nextID * 113) % 250)
        )
        committed.append(ScrollingCapturePreviewSlice(id: nextID, buffer: buffer, startRow: 0, rowCount: rows))
        nextID += 1
        totalHeight += rows
        revision += 1

        let snapshot = ScrollingCapturePreviewSnapshot(
          outputRevision: revision,
          width: width,
          outputHeight: totalHeight,
          committedSlices: committed,
          tailSlice: nil,
          footerSlice: nil
        )
        let preview = try XCTUnwrap(cache.render(snapshot: snapshot, maxPixelWidth: 220, maxPixelHeight: 420))
        XCTAssertLessThanOrEqual(preview.width, 220)
        XCTAssertLessThanOrEqual(preview.height, 420)
      }

      XCTAssertEqual(
        cache.stats.totalCommittedSlicesIngested,
        committed.count,
        "Previously committed slices must not be re-ingested at \(milestone) px"
      )
      XCTAssertEqual(cache.stats.cacheResetCount, 1, "Cache must only initialize geometry once")
      XCTAssertLessThanOrEqual(cache.stats.cacheBytes, cache.maxCacheBytes)
    }

    // Re-rendering the same revision with same bounds must be a pure cache hit.
    let sameRevisionSnapshot = ScrollingCapturePreviewSnapshot(
      outputRevision: revision,
      width: width,
      outputHeight: totalHeight,
      committedSlices: committed,
      tailSlice: nil,
      footerSlice: nil
    )
    let cachedAgain = cache.render(snapshot: sameRevisionSnapshot, maxPixelWidth: 220, maxPixelHeight: 420)
    XCTAssertNotNil(cachedAgain)
    XCTAssertEqual(cache.stats.totalCommittedSlicesIngested, committed.count)
  }

  func testTileCache_compactsVerticallyWhenExceedingMemoryCap() throws {
    // Use a tight cap so compaction must trigger multiple times over 31,000 px.
    let capBytes = 512 * 1024
    let cache = ScrollingCapturePreviewTileCache(tileHeight: 128, maxCacheBytes: capBytes)
    let width = 320
    var committed: [ScrollingCapturePreviewSlice] = []
    var totalHeight = 0

    for index in 1...155 {
      let buffer = makeColorBuffer(
        width: width,
        height: 200,
        red: UInt8((index * 19) % 255),
        green: 120,
        blue: 200
      )
      committed.append(
        ScrollingCapturePreviewSlice(id: UInt64(index), buffer: buffer, startRow: 0, rowCount: 200)
      )
      totalHeight += 200
      let snapshot = ScrollingCapturePreviewSnapshot(
        outputRevision: index,
        width: width,
        outputHeight: totalHeight,
        committedSlices: committed,
        tailSlice: nil,
        footerSlice: nil
      )
      let preview = try XCTUnwrap(cache.render(snapshot: snapshot, maxPixelWidth: 220, maxPixelHeight: 420))
      XCTAssertGreaterThan(preview.width, 0)
      XCTAssertGreaterThan(preview.height, 0)
      XCTAssertLessThanOrEqual(cache.stats.cacheBytes, capBytes)
    }

    XCTAssertGreaterThan(cache.stats.compactionCount, 0, "Expected vertical tile compaction to enforce memory cap")
    XCTAssertEqual(cache.stats.totalCommittedSlicesIngested, committed.count)
  }

  func testTileCache_subPixelSlicesMapProportionallyWithoutFakeRows() throws {
    // 1,000 tiny 2px strips (= 2,000 px total): top half red, bottom half blue.
    // Scaled into maxPixelHeight 200 -> each strip is 0.2 px tall; clamping each strip
    // to 1 px would distort proportions, whereas proportional mapping keeps 50/50 split.
    let cache = ScrollingCapturePreviewTileCache(tileHeight: 128, maxCacheBytes: 4 * 1024 * 1024)
    let width = 200
    var committed: [ScrollingCapturePreviewSlice] = []
    for index in 0..<1_000 {
      let isTopHalf = index < 500
      let buffer = makeColorBuffer(
        width: width,
        height: 2,
        red: isTopHalf ? 240 : 15,
        green: 20,
        blue: isTopHalf ? 15 : 240
      )
      committed.append(
        ScrollingCapturePreviewSlice(id: UInt64(index + 1), buffer: buffer, startRow: 0, rowCount: 2)
      )
    }

    let snapshot = ScrollingCapturePreviewSnapshot(
      outputRevision: 1,
      width: width,
      outputHeight: 2_000,
      committedSlices: committed,
      tailSlice: nil,
      footerSlice: nil
    )
    let preview = try XCTUnwrap(cache.render(snapshot: snapshot, maxPixelWidth: 200, maxPixelHeight: 200))
    XCTAssertEqual(preview.height, 200)

    let rows = TestImageFactory.rgbaRows(of: preview, rowCount: preview.height)
    let topSample = samplePixel(in: rows, width: preview.width, x: preview.width / 2, y: 20)
    let upperMidSample = samplePixel(in: rows, width: preview.width, x: preview.width / 2, y: 90)
    let lowerMidSample = samplePixel(in: rows, width: preview.width, x: preview.width / 2, y: 110)
    let bottomSample = samplePixel(in: rows, width: preview.width, x: preview.width / 2, y: 180)

    XCTAssertGreaterThan(topSample.r, 200)
    XCTAssertLessThan(topSample.b, 50)
    XCTAssertGreaterThan(upperMidSample.r, 200, "Row 90/200 should still be in top red half")
    XCTAssertGreaterThan(lowerMidSample.b, 200, "Row 110/200 should already be in bottom blue half")
    XCTAssertGreaterThan(bottomSample.b, 200)
    XCTAssertLessThan(bottomSample.r, 50)
  }

  func testTileCache_skippedRevisionsCatchUpAndTailUpdatesDoNotReingestCommitted() throws {
    let width = 240
    let progressiveCache = ScrollingCapturePreviewTileCache()
    let skippingCache = ScrollingCapturePreviewTileCache()

    var committed: [ScrollingCapturePreviewSlice] = []
    var totalHeight = 0

    for idx in 1...6 {
      let buffer = makeColorBuffer(
        width: width,
        height: 120,
        red: UInt8(idx * 35),
        green: UInt8(255 - idx * 30),
        blue: 100
      )
      committed.append(ScrollingCapturePreviewSlice(id: UInt64(idx), buffer: buffer, startRow: 0, rowCount: 120))
      totalHeight += 120
      let snap = ScrollingCapturePreviewSnapshot(
        outputRevision: idx,
        width: width,
        outputHeight: totalHeight,
        committedSlices: committed,
        tailSlice: nil,
        footerSlice: nil
      )
      _ = progressiveCache.render(snapshot: snap, maxPixelWidth: 220, maxPixelHeight: 420)
      if idx == 1 || idx == 6 {
        _ = skippingCache.render(snapshot: snap, maxPixelWidth: 220, maxPixelHeight: 420)
      }
    }

    let tailA = ScrollingCapturePreviewSlice(
      id: 0,
      buffer: makeColorBuffer(width: width, height: 80, red: 250, green: 10, blue: 10),
      startRow: 0,
      rowCount: 80
    )
    let tailB = ScrollingCapturePreviewSlice(
      id: 0,
      buffer: makeColorBuffer(width: width, height: 80, red: 10, green: 250, blue: 10),
      startRow: 0,
      rowCount: 80
    )

    let snapWithTailA = ScrollingCapturePreviewSnapshot(
      outputRevision: 7,
      width: width,
      outputHeight: totalHeight + 80,
      committedSlices: committed,
      tailSlice: tailA,
      footerSlice: nil
    )
    let snapWithTailB = ScrollingCapturePreviewSnapshot(
      outputRevision: 8,
      width: width,
      outputHeight: totalHeight + 80,
      committedSlices: committed,
      tailSlice: tailB,
      footerSlice: nil
    )

    let progressiveA = try XCTUnwrap(
      progressiveCache.render(snapshot: snapWithTailA, maxPixelWidth: 220, maxPixelHeight: 420)
    )
    let skippingA = try XCTUnwrap(
      skippingCache.render(snapshot: snapWithTailA, maxPixelWidth: 220, maxPixelHeight: 420)
    )
    XCTAssertEqual(
      TestImageFactory.rgbaRows(of: progressiveA, rowCount: progressiveA.height),
      TestImageFactory.rgbaRows(of: skippingA, rowCount: skippingA.height),
      "Skipping intermediate revisions must produce identical output once caught up"
    )

    let ingestedBeforeTailChange = skippingCache.stats.totalCommittedSlicesIngested
    let skippingB = try XCTUnwrap(
      skippingCache.render(snapshot: snapWithTailB, maxPixelWidth: 220, maxPixelHeight: 420)
    )
    XCTAssertEqual(
      skippingCache.stats.totalCommittedSlicesIngested,
      ingestedBeforeTailChange,
      "Updating tail must not re-ingest committed slices"
    )
    XCTAssertNotEqual(
      TestImageFactory.rgbaRows(of: skippingA, rowCount: skippingA.height),
      TestImageFactory.rgbaRows(of: skippingB, rowCount: skippingB.height)
    )
  }

  func testStitcher_previewDoesNotAlterMergedPixelsAndSkipsRevisionOnIgnoredFrames() throws {
    let width = 280
    let height = 360
    let step = 64
    let stitcher = ScrollingCaptureStitcher()

    let f0 = try XCTUnwrap(TestImageFactory.texturedScrollingFrame(width: width, height: height, logicalYOffset: 0))
    let startUpdate = try XCTUnwrap(stitcher.start(with: f0))
    XCTAssertEqual(startUpdate.outputRevision, 1)
    XCTAssertNotNil(stitcher.previewImage(maxPixelWidth: 220, maxPixelHeight: 420))

    // Identical frame must not advance outputRevision.
    let noMove = try XCTUnwrap(
      stitcher.append(f0, maxOutputHeight: 10_000, expectedSignedDeltaPixels: step, renderMergedImage: false)
    )
    if case .ignoredNoMovement = noMove.outcome {} else {
      XCTFail("Expected .ignoredNoMovement, got \(noMove.outcome)")
    }
    XCTAssertEqual(noMove.outputRevision, 1)

    for index in 1...6 {
      let frame = try XCTUnwrap(
        TestImageFactory.texturedScrollingFrame(width: width, height: height, logicalYOffset: index * step)
      )
      let update = try XCTUnwrap(
        stitcher.append(frame, maxOutputHeight: 10_000, expectedSignedDeltaPixels: step, renderMergedImage: false)
      )
      guard case .appended(let deltaY) = update.outcome else {
        return XCTFail("Expected append at step \(index), got \(update.outcome)")
      }
      XCTAssertEqual(deltaY, step)
      XCTAssertEqual(update.outputRevision, index + 1)
      XCTAssertNotNil(stitcher.previewImage(maxPixelWidth: 220, maxPixelHeight: 420))
    }

    let merged = try XCTUnwrap(stitcher.mergedImage())
    let reference = try XCTUnwrap(
      TestImageFactory.texturedScrollingFrame(width: width, height: height + step * 6, logicalYOffset: 0)
    )
    XCTAssertEqual(merged.height, reference.height)
    XCTAssertEqual(
      TestImageFactory.rgbaRows(of: merged, rowCount: merged.height),
      TestImageFactory.rgbaRows(of: reference, rowCount: reference.height)
    )
  }

  // MARK: - Background Preview Pipeline & Stitcher Store

  func testPreviewPipeline_coalescesBurstsMaintainsMonotonicRevisionsAndCancelsSafely() async throws {
    let lock = NSLock()
    var delivered: [(generation: Int, revision: Int)] = []

    let pipeline = ScrollingCapturePreviewPipeline { result in
      lock.lock()
      delivered.append((result.sessionGeneration, result.outputRevision))
      lock.unlock()
    }

    // Burst 20 revisions in session 1: revisions must never regress and final revision 20 must arrive.
    var slices: [ScrollingCapturePreviewSlice] = []
    for rev in 1...20 {
      let buffer = makeColorBuffer(width: 240, height: 100, red: UInt8(rev * 10), green: 90, blue: 180)
      slices.append(ScrollingCapturePreviewSlice(id: UInt64(rev), buffer: buffer, startRow: 0, rowCount: 100))
      let snapshot = ScrollingCapturePreviewSnapshot(
        outputRevision: rev,
        width: 240,
        outputHeight: rev * 100,
        committedSlices: slices,
        tailSlice: nil,
        footerSlice: nil
      )
      pipeline.submit(
        ScrollingCapturePreviewRequest(
          sessionGeneration: 1,
          outputRevision: rev,
          step: rev,
          frameSequence: rev,
          maxPixelWidth: 220,
          maxPixelHeight: 420,
          snapshot: snapshot
        )
      )
    }

    await pipeline.waitForIdle()

    lock.lock()
    let session1Results = delivered.filter { $0.generation == 1 }.map(\.revision)
    lock.unlock()

    XCTAssertFalse(session1Results.isEmpty)
    XCTAssertEqual(session1Results.last, 20, "Latest revision must always be rendered")
    XCTAssertTrue(
      zip(session1Results, session1Results.dropFirst()).allSatisfy { $0 < $1 },
      "Delivered preview revisions must be strictly increasing: \(session1Results)"
    )

    // Cancel session 1 and immediately start session 2 while submitting old and new work.
    pipeline.invalidate(newGeneration: 2)
    let staleSlice = ScrollingCapturePreviewSlice(
      id: 99,
      buffer: makeColorBuffer(width: 200, height: 100, red: 255, green: 0, blue: 0),
      startRow: 0,
      rowCount: 100
    )
    pipeline.submit(
      ScrollingCapturePreviewRequest(
        sessionGeneration: 1,
        outputRevision: 21,
        step: 0,
        frameSequence: 21,
        maxPixelWidth: 220,
        maxPixelHeight: 420,
        snapshot: ScrollingCapturePreviewSnapshot(
          outputRevision: 21,
          width: 200,
          outputHeight: 100,
          committedSlices: [staleSlice],
          tailSlice: nil,
          footerSlice: nil
        )
      )
    )

    let session2Slice = ScrollingCapturePreviewSlice(
      id: 1,
      buffer: makeColorBuffer(width: 200, height: 100, red: 0, green: 255, blue: 0),
      startRow: 0,
      rowCount: 100
    )
    pipeline.submit(
      ScrollingCapturePreviewRequest(
        sessionGeneration: 2,
        outputRevision: 1,
        step: 0,
        frameSequence: 1,
        maxPixelWidth: 220,
        maxPixelHeight: 420,
        snapshot: ScrollingCapturePreviewSnapshot(
          outputRevision: 1,
          width: 200,
          outputHeight: 100,
          committedSlices: [session2Slice],
          tailSlice: nil,
          footerSlice: nil
        )
      )
    )

    await pipeline.waitForIdle()

    lock.lock()
    let allDelivered = delivered
    lock.unlock()

    XCTAssertFalse(
      allDelivered.contains(where: { $0.generation == 1 && $0.revision == 21 }),
      "Stale session 1 request submitted after invalidation must be dropped"
    )
    XCTAssertEqual(allDelivered.last?.generation, 2)
    XCTAssertEqual(allDelivered.last?.revision, 1)
  }

  func testStitcherStore_enforcesRevisionMatchingAndSkipsPreviewSnapshotWhenUnchanged() async throws {
    let queue = DispatchQueue(label: "com.snapzy.tests.scrolling-stitcher-store")
    let store = ScrollingCaptureStitcherStore(queue: queue)

    let f0 = try XCTUnwrap(TestImageFactory.texturedScrollingFrame(width: 280, height: 360, logicalYOffset: 0))
    let f1 = try XCTUnwrap(TestImageFactory.texturedScrollingFrame(width: 280, height: 360, logicalYOffset: 64))

    let first = await store.processFrame(
      generation: 1,
      image: f0,
      maxOutputHeight: 10_000,
      expectedSignedDeltaPixels: nil,
      allowsSettledPartialStep: false,
      requiresExpectedTravel: false,
      traceContext: .none
    )
    XCTAssertEqual(first.update?.outputRevision, 1)
    XCTAssertNotNil(first.previewSnapshot)

    // Unchanged frame: must not emit a new preview snapshot or advance revision.
    let duplicate = await store.processFrame(
      generation: 1,
      image: f0,
      maxOutputHeight: 10_000,
      expectedSignedDeltaPixels: 64,
      allowsSettledPartialStep: false,
      requiresExpectedTravel: false,
      traceContext: .none
    )
    XCTAssertEqual(duplicate.update?.outputRevision, 1)
    XCTAssertNil(duplicate.previewSnapshot)

    let second = await store.processFrame(
      generation: 1,
      image: f1,
      maxOutputHeight: 10_000,
      expectedSignedDeltaPixels: 64,
      allowsSettledPartialStep: false,
      requiresExpectedTravel: false,
      traceContext: .none
    )
    XCTAssertEqual(second.update?.outputRevision, 2)
    XCTAssertNotNil(second.previewSnapshot)

    // Mismatched revision must be refused (never return stale/mismatched image).
    let wrongRevision = await store.renderFinalMergedImage(
      generation: 1,
      expectedRevision: 1,
      traceContext: .none
    )
    XCTAssertNil(wrongRevision)

    let matched = await store.renderFinalMergedImage(
      generation: 1,
      expectedRevision: 2,
      traceContext: .none
    )
    XCTAssertEqual(matched?.outputRevision, 2)
    XCTAssertEqual(matched?.outputHeight, 360 + 64)

    // Resetting to generation 2 invalidates generation 1 cleanly.
    store.reset(generation: 2)
    let afterReset = await store.renderFinalMergedImage(
      generation: 1,
      expectedRevision: 2,
      traceContext: .none
    )
    XCTAssertNil(afterReset)
  }

  // MARK: - MainActor Model & Layout Stability

  @MainActor
  func testSessionModel_previewRevisionNeverRegressesAndLiveActivityDoesNotCountAsCaughtUp() throws {
    let model = ScrollingCaptureSessionModel(selectedRect: CGRect(x: 0, y: 0, width: 320, height: 400), sessionID: 3)
    let rawLive = try XCTUnwrap(TestImageFactory.solidColor(width: 100, height: 100, red: 20, green: 20, blue: 20))
    let rev1 = try XCTUnwrap(TestImageFactory.solidColor(width: 100, height: 140, red: 80, green: 80, blue: 80))
    let rev2 = try XCTUnwrap(TestImageFactory.solidColor(width: 100, height: 220, red: 160, green: 160, blue: 160))

    model.applyInitialLiveViewport(rawLive)
    XCTAssertTrue(model.activePreviewImage === rawLive)

    model.committedOutputRevision = 2
    model.setLiveActivityActive(true)
    XCTAssertFalse(model.isPreviewCaughtUp, "Live stream activity must not count as stitched preview catching up")

    XCTAssertTrue(model.applyPreviewImage(rev2, revision: 2))
    XCTAssertNil(model.livePreviewImage, "Locking stitched preview must clear raw live viewport")
    XCTAssertTrue(model.previewImage === rev2)
    XCTAssertTrue(model.isPreviewCaughtUp)

    // Late older revision must be rejected, and subsequent live frames must not replace stitched preview.
    XCTAssertFalse(model.applyPreviewImage(rev1, revision: 1))
    XCTAssertTrue(model.previewImage === rev2)
    model.applyInitialLiveViewport(rawLive)
    XCTAssertNil(model.livePreviewImage)
    XCTAssertTrue(model.activePreviewImage === rev2)
  }

  func testPreviewLayout_panelSizeStaysConstantOnceMaxPreviewHeightReached() throws {
    let tall1 = try XCTUnwrap(TestImageFactory.solidColor(width: 220, height: 800))
    let tall2 = try XCTUnwrap(TestImageFactory.solidColor(width: 220, height: 4_000))
    XCTAssertEqual(
      ScrollingCapturePreviewLayout.panelSize(for: tall1),
      ScrollingCapturePreviewLayout.panelSize(for: tall2)
    )
  }

  // MARK: - Helpers

  private func makeColorBuffer(
    width: Int,
    height: Int,
    red: UInt8,
    green: UInt8,
    blue: UInt8
  ) -> ScrollingCaptureRasterBuffer {
    let bytesPerRow = width * 4
    var pixels = [UInt8](repeating: 255, count: height * bytesPerRow)
    for idx in stride(from: 0, to: pixels.count, by: 4) {
      pixels[idx] = red
      pixels[idx + 1] = green
      pixels[idx + 2] = blue
      pixels[idx + 3] = 255
    }
    return ScrollingCaptureRasterBuffer(width: width, height: height, bytesPerRow: bytesPerRow, pixels: pixels)
  }

  private func samplePixel(
    in pixels: [UInt8],
    width: Int,
    x: Int,
    y: Int
  ) -> (r: UInt8, g: UInt8, b: UInt8) {
    let idx = (y * width + x) * 4
    return (pixels[idx], pixels[idx + 1], pixels[idx + 2])
  }
}
