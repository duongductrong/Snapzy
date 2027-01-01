import AVFoundation
import CoreGraphics
import CoreMedia
import CoreVideo
import Foundation
import XCTest
@testable import Snapzy

@MainActor
final class RecordingFinalizationTests: XCTestCase {
  private var tempDirectory: URL!

  override func setUp() async throws {
    try await super.setUp()
    tempDirectory = FileManager.default.temporaryDirectory
      .appendingPathComponent("SnapzyTests_RecordingFinalization_\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: tempDirectory, withIntermediateDirectories: true)
  }

  override func tearDown() async throws {
    RecordingMetadataStore.testAppSupportDirectoryOverride = nil
    RecordingMetadataStore.testMaxIndexFileBytesOverride = nil
    if let tempDirectory {
      try? FileManager.default.removeItem(at: tempDirectory)
    }
    try await super.tearDown()
  }

  // MARK: - RecordingSession.finishWriting & Output Validation

  func testMissingWriterDoesNotReportSuccess() async {
    let session = RecordingSession()
    let completed = await session.finishWriting()
    XCTAssertFalse(completed)
  }

  func testUnstartedAndCancelledWritersDoNotReportSuccess() async throws {
    let unstartedURL = tempDirectory.appendingPathComponent("unstarted.mov")
    let unstartedSession = RecordingSession()
    unstartedSession.assetWriter = try AVAssetWriter(outputURL: unstartedURL, fileType: .mov)
    let unstartedCompleted = await unstartedSession.finishWriting()
    XCTAssertFalse(unstartedCompleted)

    let cancelledURL = tempDirectory.appendingPathComponent("cancelled.mov")
    let writer = try AVAssetWriter(outputURL: cancelledURL, fileType: .mov)
    let input = makeVideoWriterInput()
    writer.add(input)
    XCTAssertTrue(writer.startWriting())
    writer.startSession(atSourceTime: .zero)

    let cancelledSession = RecordingSession()
    cancelledSession.assetWriter = writer
    cancelledSession.videoInput = input
    cancelledSession.cancelWriting()
    let cancelledCompleted = await cancelledSession.finishWriting()
    XCTAssertFalse(cancelledCompleted)
  }

  func testWriterWithoutSessionDoesNotReportSuccess() async throws {
    let url = tempDirectory.appendingPathComponent("no-session.mov")
    let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
    let input = makeVideoWriterInput()
    writer.add(input)
    XCTAssertTrue(writer.startWriting())

    let session = RecordingSession()
    session.assetWriter = writer
    session.videoInput = input
    session.finishInputs()

    let completed = await session.finishWriting()
    XCTAssertFalse(completed)
  }

  func testCompletedWriterWithVideoFramesReportsSuccessAndValidOutput() async throws {
    let url = tempDirectory.appendingPathComponent("valid-session.mov")
    let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
    let input = makeVideoWriterInput()
    let adaptor = AVAssetWriterInputPixelBufferAdaptor(
      assetWriterInput: input,
      sourcePixelBufferAttributes: [
        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
        kCVPixelBufferWidthKey as String: 64,
        kCVPixelBufferHeightKey as String: 64,
      ]
    )
    writer.add(input)
    XCTAssertTrue(writer.startWriting())
    writer.startSession(atSourceTime: .zero)
    XCTAssertTrue(adaptor.append(try makePixelBuffer(width: 64, height: 64), withPresentationTime: .zero))
    XCTAssertTrue(
      adaptor.append(
        try makePixelBuffer(width: 64, height: 64),
        withPresentationTime: CMTime(value: 1, timescale: 30)
      )
    )

    let session = RecordingSession()
    session.assetWriter = writer
    session.videoInput = input
    session.pixelBufferAdaptor = adaptor
    session.finishInputs()

    let completed = await session.finishWriting()
    XCTAssertTrue(completed)

    let validation = await ScreenRecordingManager.validateFinishedRecordingOutput(
      writerCompleted: completed,
      outputURL: url
    )
    XCTAssertTrue(validation.isValid)
    XCTAssertEqual(validation.videoTrackCount, 1)
    XCTAssertNil(validation.errorDescription)
  }

  func testValidateFinishedRecordingOutputRejectsFailedEmptyAndCorruptOutputs() async throws {
    let validURL = tempDirectory.appendingPathComponent("valid-check.mov")
    try await writeTestMovie(to: validURL, fileType: .mov, includeVideo: true, audioTrackCount: 0)

    let failedWriter = await ScreenRecordingManager.validateFinishedRecordingOutput(
      writerCompleted: false,
      outputURL: validURL
    )
    XCTAssertFalse(failedWriter.isValid)

    let nilURL = await ScreenRecordingManager.validateFinishedRecordingOutput(
      writerCompleted: true,
      outputURL: nil
    )
    XCTAssertFalse(nilURL.isValid)

    let missingURL = tempDirectory.appendingPathComponent("missing.mov")
    let missing = await ScreenRecordingManager.validateFinishedRecordingOutput(
      writerCompleted: true,
      outputURL: missingURL
    )
    XCTAssertFalse(missing.isValid)

    // A writer whose session started with zero appended frames completes with 0 video tracks.
    let emptySessionURL = tempDirectory.appendingPathComponent("empty-session.mov")
    let writer = try AVAssetWriter(outputURL: emptySessionURL, fileType: .mov)
    let input = makeVideoWriterInput()
    writer.add(input)
    XCTAssertTrue(writer.startWriting())
    writer.startSession(atSourceTime: .zero)
    input.markAsFinished()
    await writer.finishWriting()
    XCTAssertEqual(writer.status, .completed)

    let emptySession = await ScreenRecordingManager.validateFinishedRecordingOutput(
      writerCompleted: true,
      outputURL: emptySessionURL
    )
    XCTAssertFalse(emptySession.isValid)
    XCTAssertEqual(emptySession.videoTrackCount, 0)

    let corruptURL = tempDirectory.appendingPathComponent("corrupt.mov")
    try Data("not a quicktime movie".utf8).write(to: corruptURL)
    let corrupt = await ScreenRecordingManager.validateFinishedRecordingOutput(
      writerCompleted: true,
      outputURL: corruptURL
    )
    XCTAssertFalse(corrupt.isValid)
    XCTAssertNotNil(corrupt.errorDescription)
  }

  // MARK: - MixProgress & Audio Compatibility Exporter

  func testFailedInputDoesNotWaitForTheOtherCallback() {
    let progress = RecordingAudioCompatibilityExporter.MixProgress(inputCount: 2)
    progress.fail(CocoaError(.fileWriteOutOfSpace))
    progress.fail(CocoaError(.fileReadCorruptFile))
    XCTAssertTrue(progress.hasFailed)
    XCTAssertThrowsError(try progress.waitForCompletion(stallTimeout: 1)) {
      XCTAssertEqual(($0 as? CocoaError)?.code, .fileWriteOutOfSpace)
    }
  }

  func testConcurrentFailWakesBlockedWaiterImmediately() {
    let progress = RecordingAudioCompatibilityExporter.MixProgress(inputCount: 2)
    let expectation = expectation(description: "waiter wakes on first failure")
    let start = ProcessInfo.processInfo.systemUptime
    let lock = NSLock()
    var caughtError: Error?

    DispatchQueue.global().async {
      do {
        try progress.waitForCompletion(stallTimeout: 10)
      } catch {
        lock.withLock { caughtError = error }
      }
      expectation.fulfill()
    }

    DispatchQueue.global().asyncAfter(deadline: .now() + 0.03) {
      progress.fail(RecordingAudioCompatibilityExporter.ExportError.appendFailed("video"))
    }

    wait(for: [expectation], timeout: 2.0)
    let elapsed = ProcessInfo.processInfo.systemUptime - start
    XCTAssertLessThan(elapsed, 2.0)
    let error = lock.withLock { caughtError }
    guard let exportError = error as? RecordingAudioCompatibilityExporter.ExportError,
          case .appendFailed("video") = exportError else {
      return XCTFail("Expected appendFailed(\"video\"), got \(String(describing: error))")
    }
  }

  func testConcurrentFinishedInputsWakeBlockedWaiterCleanly() {
    let progress = RecordingAudioCompatibilityExporter.MixProgress(inputCount: 2)
    let expectation = expectation(description: "waiter completes when all inputs finish")
    let lock = NSLock()
    var caughtError: Error?

    DispatchQueue.global().async {
      do {
        try progress.waitForCompletion(stallTimeout: 10)
      } catch {
        lock.withLock { caughtError = error }
      }
      expectation.fulfill()
    }

    DispatchQueue.global().asyncAfter(deadline: .now() + 0.02) {
      progress.finishedInput()
      progress.finishedInput()
    }

    wait(for: [expectation], timeout: 2.0)
    XCTAssertNil(lock.withLock { caughtError })
  }

  func testStalledAndCompletedInputs() throws {
    let stalled = RecordingAudioCompatibilityExporter.MixProgress(inputCount: 2)
    stalled.finishedInput()
    XCTAssertThrowsError(try stalled.waitForCompletion(stallTimeout: 0.02)) { error in
      guard case RecordingAudioCompatibilityExporter.ExportError.writerFailed(let message) = error else {
        return XCTFail("Expected ExportError.writerFailed on stall, got \(error)")
      }
      XCTAssertTrue(message.contains("Timed out"))
    }

    let done = RecordingAudioCompatibilityExporter.MixProgress(inputCount: 2)
    done.finishedInput()
    done.finishedInput()
    try done.waitForCompletion(stallTimeout: 0.02)
  }

  func testProgressAdvancementResetsMonotonicStallDeadline() {
    final class FakeClock: @unchecked Sendable {
      private let lock = NSLock()
      private var now: TimeInterval = 100
      /// The synthesized main-actor deinit aborts on macOS 13-15 (#668).
      nonisolated deinit {}
      func read() -> TimeInterval { lock.withLock { now } }
      func advance(by delta: TimeInterval) { lock.withLock { now += delta } }
    }

    let clock = FakeClock()
    let progress = RecordingAudioCompatibilityExporter.MixProgress(
      inputCount: 1,
      uptimeProvider: { clock.read() }
    )
    let expectation = expectation(description: "advancing progress avoids stall past initial window")
    let lock = NSLock()
    var caughtError: Error?

    DispatchQueue.global().async {
      do {
        try progress.waitForCompletion(stallTimeout: 0.05)
      } catch {
        lock.withLock { caughtError = error }
      }
      expectation.fulfill()
    }

    // Advance virtual clock in 0.03s steps past the 0.05s stall window (total 0.12s > 0.05s)
    // while reporting progress on each step.
    DispatchQueue.global().asyncAfter(deadline: .now() + 0.01) {
      for _ in 0 ..< 4 {
        clock.advance(by: 0.03)
        progress.advanced()
        Thread.sleep(forTimeInterval: 0.01)
      }
      progress.finishedInput()
    }

    wait(for: [expectation], timeout: 2.0)
    XCTAssertNil(lock.withLock { caughtError })
  }

  func testFinalizationTimeoutScalesOnlyForMP4() {
    XCTAssertEqual(
      RecordingAudioCompatibilityExporter.finalizationTimeout(forSourceBytes: 0, fileType: .mov),
      60
    )
    XCTAssertEqual(
      RecordingAudioCompatibilityExporter.finalizationTimeout(forSourceBytes: 5_000_000_000, fileType: .mov),
      60
    )
    XCTAssertEqual(
      RecordingAudioCompatibilityExporter.finalizationTimeout(forSourceBytes: 0, fileType: .mp4),
      60
    )
    XCTAssertEqual(
      RecordingAudioCompatibilityExporter.finalizationTimeout(forSourceBytes: 500_000_000, fileType: .mp4),
      110
    )
    XCTAssertEqual(
      RecordingAudioCompatibilityExporter.finalizationTimeout(forSourceBytes: 10_000_000_000, fileType: .mp4),
      600
    )
  }

  func testAudioCompatibilityExporterNormalizesRealMultiTrackMoviesAndPreservesSource() async throws {
    for (ext, fileType) in [("mov", AVFileType.mov), ("mp4", AVFileType.mp4)] {
      let sourceURL = tempDirectory.appendingPathComponent("multitrack.\(ext)")
      try await writeTestMovie(to: sourceURL, fileType: fileType, includeVideo: true, audioTrackCount: 2)

      let result = try await RecordingAudioCompatibilityExporter.normalizeIfNeeded(
        at: sourceURL,
        fileType: fileType,
        preservesAudioSource: true,
        appliesMixdownHeadroom: true
      )

      XCTAssertTrue(result.didNormalize)
      XCTAssertEqual(result.audioTrackCount, 2)
      XCTAssertEqual(result.outputURL, sourceURL)

      let normalizedAsset = AVURLAsset(url: sourceURL)
      let normalizedVideo = try await normalizedAsset.loadTracks(withMediaType: .video)
      let normalizedAudio = try await normalizedAsset.loadTracks(withMediaType: .audio)
      XCTAssertEqual(normalizedVideo.count, 1)
      XCTAssertEqual(normalizedAudio.count, 1)

      let preservedURL = try XCTUnwrap(result.audioSourceURL)
      defer { try? FileManager.default.removeItem(at: preservedURL) }
      XCTAssertTrue(FileManager.default.fileExists(atPath: preservedURL.path))
      let preservedAudio = try await AVURLAsset(url: preservedURL).loadTracks(withMediaType: .audio)
      XCTAssertEqual(preservedAudio.count, 2)
    }
  }

  func testAudioCompatibilityExporterRetainsOriginalFileWhenMixdownFails() async throws {
    let failDir = tempDirectory.appendingPathComponent("mix-fail", isDirectory: true)
    try FileManager.default.createDirectory(at: failDir, withIntermediateDirectories: true)
    let audioOnlyURL = failDir.appendingPathComponent("audio-only-multitrack.mov")
    try await writeTestMovie(to: audioOnlyURL, fileType: .mov, includeVideo: false, audioTrackCount: 2)
    let originalBytes = try Data(contentsOf: audioOnlyURL)

    do {
      _ = try await RecordingAudioCompatibilityExporter.normalizeIfNeeded(
        at: audioOnlyURL,
        fileType: .mov,
        preservesAudioSource: true,
        appliesMixdownHeadroom: true
      )
      XCTFail("Expected missingVideoTrack error")
    } catch RecordingAudioCompatibilityExporter.ExportError.missingVideoTrack {
      // Expected
    }

    XCTAssertEqual(try Data(contentsOf: audioOnlyURL), originalBytes)
    let remainingFiles = try FileManager.default.contentsOfDirectory(atPath: failDir.path)
    XCTAssertEqual(remainingFiles, ["audio-only-multitrack.mov"])
  }

  // MARK: - RecordingMetadataStore Unreadable & Oversized Indexes

  func testCorruptIndexIsPreservedAndBlocksWritesWithoutWritingOrphanEntry() throws {
    let storeBase = try installIsolatedMetadataStore()
    let unifiedIndexURL = unifiedMetadataIndexURL(in: storeBase)
    let entriesURL = unifiedIndexURL.deletingLastPathComponent().appendingPathComponent("Entries", isDirectory: true)
    try FileManager.default.createDirectory(at: entriesURL, withIntermediateDirectories: true)

    let corruptBytes = Data("{corrupt-index".utf8)
    try corruptBytes.write(to: unifiedIndexURL)

    let videoURL = try makeDummyVideoFile(named: "sample.mov")
    let renamedURL = try makeDummyVideoFile(named: "renamed.mov")

    XCTAssertNil(RecordingMetadataStore.load(for: videoURL))
    XCTAssertThrowsError(try RecordingMetadataStore.save(makeMetadata(), for: videoURL))
    XCTAssertThrowsError(try RecordingMetadataStore.moveAssociation(from: videoURL, to: renamedURL))
    XCTAssertThrowsError(try RecordingMetadataStore.performOrphanCleanup())

    XCTAssertEqual(try Data(contentsOf: unifiedIndexURL), corruptBytes)
    let entryFiles = try FileManager.default.contentsOfDirectory(atPath: entriesURL.path)
    XCTAssertTrue(entryFiles.isEmpty, "Failed save must not leave an orphaned entry file")
  }

  func testOversizedIndexIsRejectedOnReadAndPreserved() throws {
    let storeBase = try installIsolatedMetadataStore()
    let unifiedIndexURL = unifiedMetadataIndexURL(in: storeBase)
    try FileManager.default.createDirectory(
      at: unifiedIndexURL.deletingLastPathComponent(),
      withIntermediateDirectories: true
    )

    FileManager.default.createFile(atPath: unifiedIndexURL.path, contents: nil)
    let handle = try FileHandle(forWritingTo: unifiedIndexURL)
    try handle.truncate(atOffset: 16_777_217)
    try handle.close()

    let videoURL = try makeDummyVideoFile(named: "oversized.mov")
    XCTAssertThrowsError(try RecordingMetadataStore.save(makeMetadata(), for: videoURL)) { error in
      XCTAssertEqual((error as? CocoaError)?.code, .fileReadTooLarge)
    }

    let size = try unifiedIndexURL.resourceValues(forKeys: [.fileSizeKey]).fileSize
    XCTAssertEqual(size, 16_777_217)
  }

  func testSaveEnforcesMaxIndexSizeWithoutOrphanEntryOrClobberingExistingIndex() throws {
    let storeBase = try installIsolatedMetadataStore()
    let unifiedIndexURL = unifiedMetadataIndexURL(in: storeBase)
    let entriesURL = unifiedIndexURL.deletingLastPathComponent().appendingPathComponent("Entries", isDirectory: true)

    let video1 = try makeDummyVideoFile(named: "first.mov")
    let video2 = try makeDummyVideoFile(named: "second.mov")
    let metadata1 = makeMetadata()

    try RecordingMetadataStore.save(metadata1, for: video1)
    let indexAfterFirst = try Data(contentsOf: unifiedIndexURL)
    let entriesAfterFirst = try FileManager.default.contentsOfDirectory(atPath: entriesURL.path)
    XCTAssertEqual(entriesAfterFirst.count, 1)

    // Cap index just above the first entry so load succeeds, but adding a second entry exceeds it.
    RecordingMetadataStore.testMaxIndexFileBytesOverride = indexAfterFirst.count + 16

    XCTAssertThrowsError(try RecordingMetadataStore.save(makeMetadata(), for: video2)) { error in
      guard case RecordingMetadataStore.StoreError.indexTooLarge = error else {
        return XCTFail("Expected StoreError.indexTooLarge, got \(error)")
      }
    }

    XCTAssertEqual(try Data(contentsOf: unifiedIndexURL), indexAfterFirst)
    XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: entriesURL.path), entriesAfterFirst)
    XCTAssertEqual(RecordingMetadataStore.load(for: video1), metadata1)

    // Even when the index is strictly capped below its encoded size, loading existing metadata
    // must still succeed if refreshing the entry bookmark cannot save.
    RecordingMetadataStore.testMaxIndexFileBytesOverride = indexAfterFirst.count
    XCTAssertEqual(RecordingMetadataStore.load(for: video1), metadata1)
  }

  func testDeleteContinuesAcrossStoresAndLegacySidecarWhenLegacyIndexIsCorrupt() throws {
    let storeBase = try installIsolatedMetadataStore()
    let videoURL = try makeDummyVideoFile(named: "dual-store.mov")
    try RecordingMetadataStore.save(makeMetadata(), for: videoURL)
    XCTAssertNotNil(RecordingMetadataStore.load(for: videoURL))

    let legacySidecarURL = videoURL
      .deletingPathExtension()
      .appendingPathExtension("snapzy-recording.json")
    try Data("{}".utf8).write(to: legacySidecarURL)

    let legacyIndexURL = storeBase
      .appendingPathComponent("Snapzy/RecordingMetadata/index.json")
    try FileManager.default.createDirectory(
      at: legacyIndexURL.deletingLastPathComponent(),
      withIntermediateDirectories: true
    )
    let corruptLegacy = Data("{broken-legacy".utf8)
    try corruptLegacy.write(to: legacyIndexURL)

    XCTAssertThrowsError(try RecordingMetadataStore.delete(for: videoURL))

    XCTAssertNil(RecordingMetadataStore.load(for: videoURL))
    XCTAssertFalse(FileManager.default.fileExists(atPath: legacySidecarURL.path))
    XCTAssertEqual(try Data(contentsOf: legacyIndexURL), corruptLegacy)
  }

  // MARK: - Helpers

  private func installIsolatedMetadataStore() throws -> URL {
    let appSupport = tempDirectory.appendingPathComponent("AppSupport-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: appSupport, withIntermediateDirectories: true)
    RecordingMetadataStore.testAppSupportDirectoryOverride = appSupport
    return appSupport
  }

  private func unifiedMetadataIndexURL(in appSupport: URL) -> URL {
    appSupport.appendingPathComponent("Snapzy/Captures/RecordingMetadata/index.json")
  }

  private func makeDummyVideoFile(named name: String) throws -> URL {
    let url = tempDirectory.appendingPathComponent(name)
    try Data("video-placeholder".utf8).write(to: url)
    return url
  }

  private func makeMetadata() -> RecordingMetadata {
    RecordingMetadata(
      coordinateSpace: .topLeftNormalized,
      captureSize: CGSize(width: 640, height: 360),
      samplesPerSecond: 60,
      mouseSamples: [
        RecordedMouseSample(time: 0.0, normalizedX: 0.25, normalizedY: 0.25, isInsideCapture: true),
        RecordedMouseSample(time: 0.5, normalizedX: 0.75, normalizedY: 0.75, isInsideCapture: true),
      ]
    )
  }

  private func makeVideoWriterInput(width: Int = 64, height: Int = 64) -> AVAssetWriterInput {
    let input = AVAssetWriterInput(
      mediaType: .video,
      outputSettings: [
        AVVideoCodecKey: AVVideoCodecType.h264,
        AVVideoWidthKey: width,
        AVVideoHeightKey: height,
      ]
    )
    input.expectsMediaDataInRealTime = false
    return input
  }

  private func makePixelBuffer(width: Int, height: Int) throws -> CVPixelBuffer {
    var pixelBuffer: CVPixelBuffer?
    let status = CVPixelBufferCreate(
      kCFAllocatorDefault,
      width,
      height,
      kCVPixelFormatType_32BGRA,
      nil,
      &pixelBuffer
    )
    guard status == kCVReturnSuccess, let pixelBuffer else {
      throw NSError(domain: "RecordingFinalizationTests", code: Int(status))
    }
    CVPixelBufferLockBaseAddress(pixelBuffer, [])
    defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, []) }
    if let base = CVPixelBufferGetBaseAddress(pixelBuffer) {
      memset(base, 0x80, CVPixelBufferGetBytesPerRow(pixelBuffer) * height)
    }
    return pixelBuffer
  }

  private func makeSilentAudioSampleBuffer(frameCount: Int, presentationTime: CMTime) throws -> CMSampleBuffer {
    var asbd = AudioStreamBasicDescription(
      mSampleRate: 48_000,
      mFormatID: kAudioFormatLinearPCM,
      mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
      mBytesPerPacket: 8,
      mFramesPerPacket: 1,
      mBytesPerFrame: 8,
      mChannelsPerFrame: 2,
      mBitsPerChannel: 32,
      mReserved: 0
    )

    var formatDescription: CMAudioFormatDescription?
    let fmtStatus = CMAudioFormatDescriptionCreate(
      allocator: kCFAllocatorDefault,
      asbd: &asbd,
      layoutSize: 0,
      layout: nil,
      magicCookieSize: 0,
      magicCookie: nil,
      extensions: nil,
      formatDescriptionOut: &formatDescription
    )
    guard fmtStatus == noErr, let formatDescription else {
      throw NSError(domain: "RecordingFinalizationTests", code: Int(fmtStatus))
    }

    let dataSize = frameCount * Int(asbd.mBytesPerFrame)
    var blockBuffer: CMBlockBuffer?
    let blockStatus = CMBlockBufferCreateWithMemoryBlock(
      allocator: kCFAllocatorDefault,
      memoryBlock: nil,
      blockLength: dataSize,
      blockAllocator: kCFAllocatorDefault,
      customBlockSource: nil,
      offsetToData: 0,
      dataLength: dataSize,
      flags: 0,
      blockBufferOut: &blockBuffer
    )
    guard blockStatus == kCMBlockBufferNoErr, let blockBuffer else {
      throw NSError(domain: "RecordingFinalizationTests", code: Int(blockStatus))
    }
    CMBlockBufferFillDataBytes(with: 0, blockBuffer: blockBuffer, offsetIntoDestination: 0, dataLength: dataSize)

    var timing = CMSampleTimingInfo(
      duration: CMTime(value: 1, timescale: 48_000),
      presentationTimeStamp: presentationTime,
      decodeTimeStamp: .invalid
    )
    var sampleBuffer: CMSampleBuffer?
    let sampleStatus = CMSampleBufferCreateReady(
      allocator: kCFAllocatorDefault,
      dataBuffer: blockBuffer,
      formatDescription: formatDescription,
      sampleCount: frameCount,
      sampleTimingEntryCount: 1,
      sampleTimingArray: &timing,
      sampleSizeEntryCount: 0,
      sampleSizeArray: nil,
      sampleBufferOut: &sampleBuffer
    )
    guard sampleStatus == noErr, let sampleBuffer else {
      throw NSError(domain: "RecordingFinalizationTests", code: Int(sampleStatus))
    }
    return sampleBuffer
  }

  private func writeTestMovie(
    to url: URL,
    fileType: AVFileType,
    includeVideo: Bool,
    audioTrackCount: Int
  ) async throws {
    try? FileManager.default.removeItem(at: url)
    let writer = try AVAssetWriter(outputURL: url, fileType: fileType)

    var videoInput: AVAssetWriterInput?
    var adaptor: AVAssetWriterInputPixelBufferAdaptor?
    if includeVideo {
      let input = makeVideoWriterInput(width: 64, height: 64)
      let bufferAdaptor = AVAssetWriterInputPixelBufferAdaptor(
        assetWriterInput: input,
        sourcePixelBufferAttributes: [
          kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
          kCVPixelBufferWidthKey as String: 64,
          kCVPixelBufferHeightKey as String: 64,
        ]
      )
      writer.add(input)
      videoInput = input
      adaptor = bufferAdaptor
    }

    var audioInputs: [AVAssetWriterInput] = []
    for _ in 0 ..< audioTrackCount {
      let audioInput = AVAssetWriterInput(
        mediaType: .audio,
        outputSettings: RecordingAudioEncodingSettings.makeSystemAudioSettings()
      )
      audioInput.expectsMediaDataInRealTime = false
      writer.add(audioInput)
      audioInputs.append(audioInput)
    }

    XCTAssertTrue(writer.startWriting())
    writer.startSession(atSourceTime: .zero)

    if let videoInput, let adaptor {
      for frame in 0 ..< 4 {
        while !videoInput.isReadyForMoreMediaData {
          try await Task.sleep(nanoseconds: 5_000_000)
        }
        let pts = CMTime(value: CMTimeValue(frame), timescale: 30)
        XCTAssertTrue(adaptor.append(try makePixelBuffer(width: 64, height: 64), withPresentationTime: pts))
      }
      videoInput.markAsFinished()
    }

    for audioInput in audioInputs {
      for chunk in 0 ..< 6 {
        while !audioInput.isReadyForMoreMediaData {
          try await Task.sleep(nanoseconds: 5_000_000)
        }
        let pts = CMTime(value: CMTimeValue(chunk * 1024), timescale: 48_000)
        XCTAssertTrue(audioInput.append(try makeSilentAudioSampleBuffer(frameCount: 1024, presentationTime: pts)))
      }
      audioInput.markAsFinished()
    }

    await writer.finishWriting()
    XCTAssertEqual(writer.status, .completed, "Fixture movie failed: \(writer.error?.localizedDescription ?? "unknown")")
  }
}
