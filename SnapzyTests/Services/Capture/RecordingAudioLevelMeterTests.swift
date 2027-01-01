//
//  RecordingAudioLevelMeterTests.swift
//  SnapzyTests
//
//  Tests for RecordingAudioLevelMeter using real synthesized PCM sample buffers
//  (sine tone vs silence). No mocked RMS — the meter processes genuine audio data.
//

import AVFoundation
@testable import Snapzy
import XCTest

final class RecordingAudioLevelMeterTests: XCTestCase {
  // MARK: - RMS from real audio

  func testLevelRisesForLoudSineTone() {
    let meter = RecordingAudioLevelMeter()
    let buffer = Self.makeSineBuffer(amplitude: 0.8)

    // Ingest a few buffers to let ballistics build up.
    for _ in 0 ..< 10 {
      meter.ingest(buffer, source: .microphone)
      drainQueues(meter, 0.02)
    }

    XCTAssertTrue(
      waitForLevel(meter) { $0 > 0.3 },
      "Loud sine tone should drive the level well above zero (was \(meter.level))"
    )
    XCTAssertLessThanOrEqual(meter.level, 1.0, "Level must stay normalized within 0...1")
  }

  func testLevelStaysZeroForSilence() {
    let meter = RecordingAudioLevelMeter()
    let silence = Self.makeSineBuffer(amplitude: 0.0)

    for _ in 0 ..< 10 {
      meter.ingest(silence, source: .system)
      drainQueues(meter, 0.02)
    }

    XCTAssertEqual(meter.level, 0, accuracy: 0.0001, "Silence must be gated to a flat zero level")
  }

  func testCombinesSourcesUsingMax() {
    let meter = RecordingAudioLevelMeter()
    let loud = Self.makeSineBuffer(amplitude: 0.8)
    let silent = Self.makeSineBuffer(amplitude: 0.0)

    // Loud mic + silent system → level driven by the louder source.
    for _ in 0 ..< 10 {
      meter.ingest(silent, source: .system)
      meter.ingest(loud, source: .microphone)
      drainQueues(meter, 0.02)
    }

    XCTAssertTrue(waitForLevel(meter) { $0 > 0.3 }, "max(system, mic) should follow the loud source")
  }

  // MARK: - Lifecycle

  func testResetReturnsLevelToZero() {
    let meter = RecordingAudioLevelMeter()
    let loud = Self.makeSineBuffer(amplitude: 0.8)
    for _ in 0 ..< 10 {
      meter.ingest(loud, source: .microphone)
      drainQueues(meter, 0.02)
    }
    XCTAssertTrue(waitForLevel(meter) { $0 > 0.3 })

    meter.reset()
    XCTAssertTrue(waitForLevel(meter) { $0 == 0 }, "reset() must zero the published level")
  }

  func testFreezeIgnoresNewInput() {
    let meter = RecordingAudioLevelMeter()
    let loud = Self.makeSineBuffer(amplitude: 0.8)
    for _ in 0 ..< 10 {
      meter.ingest(loud, source: .microphone)
      drainQueues(meter, 0.02)
    }
    XCTAssertTrue(waitForLevel(meter) { $0 > 0.3 })
    let frozenLevel = meter.level

    meter.freeze()
    drainQueues(meter, 0.05)

    // Feeding silence while frozen must NOT change the held level.
    let silence = Self.makeSineBuffer(amplitude: 0.0)
    for _ in 0 ..< 10 {
      meter.ingest(silence, source: .microphone)
      drainQueues(meter, 0.02)
    }
    XCTAssertEqual(meter.level, frozenLevel, accuracy: 0.0001, "Frozen meter must hold its level")

    // Unfreezing then feeding silence lets it decay back toward zero.
    meter.unfreeze()
    for _ in 0 ..< 40 {
      meter.ingest(silence, source: .microphone)
      drainQueues(meter, 0.02)
    }
    XCTAssertTrue(waitForLevel(meter) { $0 < frozenLevel }, "After unfreeze, silence should let level fall")
  }

  // MARK: - Multi-channel & format resilience (#918)

  func testFourChannelInterleavedWithoutChannelLayoutDoesNotCrashAndComputesRMS() throws {
    // Reproduces issue #918: 4-channel USB audio interfaces (e.g. Audient EVO4) emit
    // 48 kHz 32-bit interleaved Float32 (formatFlags = 0x9) with 248 frames and no
    // AudioChannelLayout, where AVAudioFormat(cmAudioFormatDescription:) returned nil.
    let buffer = try Self.makeInterleavedFloat32Buffer(
      channelCount: 4,
      frames: 248,
      channelAmplitudes: [0.8, 0.0, 0.0, 0.0]
    )

    // RMS across 4 channels where channel 0 is constant 0.8 and channels 1..3 are 0:
    // sqrt(0.8^2 / 4) = 0.4
    let rms = try XCTUnwrap(RecordingAudioLevelMeter.rms(from: buffer))
    XCTAssertEqual(rms, 0.4, accuracy: 0.001)

    let meter = RecordingAudioLevelMeter()
    for _ in 0 ..< 10 {
      meter.ingest(buffer, source: .microphone)
      drainQueues(meter, 0.02)
    }

    XCTAssertTrue(
      waitForLevel(meter) { $0 > 0.3 },
      "4-channel interleaved mic audio should drive level safely (was \(meter.level))"
    )
  }

  func testMultiChannelNonInterleavedWithoutChannelLayoutComputesRMS() throws {
    // Covers ScreenCaptureKit stereo non-interleaved (formatFlags = 0x29) and
    // >2ch planar virtual audio devices (e.g. BlackHole 8ch/16ch) without channel layouts.
    let stereo = try Self.makeNonInterleavedFloat32Buffer(
      channelCount: 2,
      frames: 960,
      channelAmplitudes: [0.5, 0.5]
    )
    XCTAssertEqual(try XCTUnwrap(RecordingAudioLevelMeter.rms(from: stereo)), 0.5, accuracy: 0.001)

    let eightChannel = try Self.makeNonInterleavedFloat32Buffer(
      channelCount: 8,
      frames: 512,
      channelAmplitudes: Array(repeating: 0.6, count: 8)
    )
    XCTAssertEqual(try XCTUnwrap(RecordingAudioLevelMeter.rms(from: eightChannel)), 0.6, accuracy: 0.001)

    let meter = RecordingAudioLevelMeter()
    for _ in 0 ..< 10 {
      meter.ingest(eightChannel, source: .system)
      drainQueues(meter, 0.02)
    }

    XCTAssertTrue(
      waitForLevel(meter) { $0 > 0.3 },
      "8-channel non-interleaved system audio should drive level safely (was \(meter.level))"
    )
  }

  func testInt16AndInt32InterleavedPCMComputeRMS() throws {
    let int16Buffer = try Self.makeInterleavedInt16Buffer(
      channelCount: 4,
      frames: 256,
      value: Int16(Int16.max / 2)
    )
    XCTAssertEqual(
      try XCTUnwrap(RecordingAudioLevelMeter.rms(from: int16Buffer)),
      Float(Int16.max / 2) / Float(Int16.max),
      accuracy: 0.001
    )

    let int32Buffer = try Self.makeInterleavedInt32Buffer(
      channelCount: 4,
      frames: 256,
      value: Int32(Int32.max / 4)
    )
    XCTAssertEqual(
      try XCTUnwrap(RecordingAudioLevelMeter.rms(from: int32Buffer)),
      Float(Int32.max / 4) / Float(Int32.max),
      accuracy: 0.001
    )
  }

  func testUnsupportedAndNonFiniteBuffersHandledSafely() throws {
    // Non-PCM (AAC) format returns nil
    let aacBuffer = try Self.makeNonPCMBuffer()
    XCTAssertNil(RecordingAudioLevelMeter.rms(from: aacBuffer))

    // Big-endian PCM returns nil
    let bigEndianBuffer = try Self.makeInterleavedFloat32Buffer(
      channelCount: 2,
      frames: 128,
      channelAmplitudes: [0.5, 0.5],
      extraFlags: kAudioFormatFlagIsBigEndian
    )
    XCTAssertNil(RecordingAudioLevelMeter.rms(from: bigEndianBuffer))

    // Non-finite Float32 samples are ignored instead of poisoning the meter with NaN
    let nanBuffer = try Self.makeInterleavedFloat32Buffer(
      channelCount: 2,
      frames: 64,
      channelAmplitudes: [.nan, 0.5]
    )
    XCTAssertEqual(try XCTUnwrap(RecordingAudioLevelMeter.rms(from: nanBuffer)), 0.5, accuracy: 0.001)

    let allNanBuffer = try Self.makeInterleavedFloat32Buffer(
      channelCount: 2,
      frames: 64,
      channelAmplitudes: [.nan, .infinity]
    )
    XCTAssertNil(RecordingAudioLevelMeter.rms(from: allNanBuffer))
  }

  // MARK: - Helpers

  /// Spins the run loop briefly so the meter's serial queue and its main-thread
  /// publish can drain before assertions read `level`.
  private func drainQueues(_ meter: RecordingAudioLevelMeter, _ interval: TimeInterval) {
    meter.flushQueueForTesting()
    RunLoop.current.run(until: Date().addingTimeInterval(interval))
  }

  /// Polls `meter.level` (updated async on main) until `predicate` holds or timeout.
  private func waitForLevel(
    _ meter: RecordingAudioLevelMeter,
    timeout: TimeInterval = 2,
    predicate: @escaping (Float) -> Bool
  ) -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
      if predicate(meter.level) { return true }
      drainQueues(meter, 0.02)
    }
    return predicate(meter.level)
  }

  /// Builds a real mono Float32 48kHz PCM `CMSampleBuffer` containing a 440Hz sine
  /// at the given peak amplitude (0 = silence).
  private static func makeSineBuffer(amplitude: Float, frames: Int = 1024) -> CMSampleBuffer {
    let sampleRate = 48_000.0
    let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1)!
    let pcm = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames))!
    pcm.frameLength = AVAudioFrameCount(frames)

    let channel = pcm.floatChannelData![0]
    let twoPiF = 2.0 * Float.pi * 440.0 / Float(sampleRate)
    for i in 0 ..< frames {
      channel[i] = amplitude * sin(twoPiF * Float(i))
    }

    return makeSampleBuffer(from: pcm)!
  }

  private static func makeSampleBuffer(from pcm: AVAudioPCMBuffer) -> CMSampleBuffer? {
    let formatDesc = pcm.format.formatDescription

    var sampleBuffer: CMSampleBuffer?
    var timing = CMSampleTimingInfo(
      duration: CMTime(value: 1, timescale: CMTimeScale(pcm.format.streamDescription.pointee.mSampleRate)),
      presentationTimeStamp: .zero,
      decodeTimeStamp: .invalid
    )
    guard CMSampleBufferCreate(
      allocator: kCFAllocatorDefault,
      dataBuffer: nil,
      dataReady: false,
      makeDataReadyCallback: nil,
      refcon: nil,
      formatDescription: formatDesc,
      sampleCount: CMItemCount(pcm.frameLength),
      sampleTimingEntryCount: 1,
      sampleTimingArray: &timing,
      sampleSizeEntryCount: 0,
      sampleSizeArray: nil,
      sampleBufferOut: &sampleBuffer
    ) == noErr, let sampleBuffer else {
      return nil
    }

    guard CMSampleBufferSetDataBufferFromAudioBufferList(
      sampleBuffer,
      blockBufferAllocator: kCFAllocatorDefault,
      blockBufferMemoryAllocator: kCFAllocatorDefault,
      flags: 0,
      bufferList: pcm.mutableAudioBufferList
    ) == noErr else {
      return nil
    }

    return sampleBuffer
  }

  private static func makeInterleavedFloat32Buffer(
    channelCount: UInt32,
    frames: Int,
    channelAmplitudes: [Float],
    extraFlags: AudioFormatFlags = 0
  ) throws -> CMSampleBuffer {
    precondition(channelAmplitudes.count == Int(channelCount))
    let bytesPerFrame = UInt32(MemoryLayout<Float>.size) * channelCount
    var asbd = AudioStreamBasicDescription(
      mSampleRate: 48_000,
      mFormatID: kAudioFormatLinearPCM,
      mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked | extraFlags,
      mBytesPerPacket: bytesPerFrame,
      mFramesPerPacket: 1,
      mBytesPerFrame: bytesPerFrame,
      mChannelsPerFrame: channelCount,
      mBitsPerChannel: 32,
      mReserved: 0
    )
    var samples = [Float](repeating: 0, count: frames * Int(channelCount))
    for frame in 0 ..< frames {
      for ch in 0 ..< Int(channelCount) {
        samples[frame * Int(channelCount) + ch] = channelAmplitudes[ch]
      }
    }
    return try makeReadySampleBuffer(asbd: &asbd, frames: frames, bytesPerFrame: Int(bytesPerFrame), samples: samples)
  }

  private static func makeInterleavedInt16Buffer(
    channelCount: UInt32,
    frames: Int,
    value: Int16
  ) throws -> CMSampleBuffer {
    let bytesPerFrame = UInt32(MemoryLayout<Int16>.size) * channelCount
    var asbd = AudioStreamBasicDescription(
      mSampleRate: 48_000,
      mFormatID: kAudioFormatLinearPCM,
      mFormatFlags: kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked,
      mBytesPerPacket: bytesPerFrame,
      mFramesPerPacket: 1,
      mBytesPerFrame: bytesPerFrame,
      mChannelsPerFrame: channelCount,
      mBitsPerChannel: 16,
      mReserved: 0
    )
    let samples = [Int16](repeating: value, count: frames * Int(channelCount))
    return try makeReadySampleBuffer(asbd: &asbd, frames: frames, bytesPerFrame: Int(bytesPerFrame), samples: samples)
  }

  private static func makeInterleavedInt32Buffer(
    channelCount: UInt32,
    frames: Int,
    value: Int32
  ) throws -> CMSampleBuffer {
    let bytesPerFrame = UInt32(MemoryLayout<Int32>.size) * channelCount
    var asbd = AudioStreamBasicDescription(
      mSampleRate: 48_000,
      mFormatID: kAudioFormatLinearPCM,
      mFormatFlags: kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked,
      mBytesPerPacket: bytesPerFrame,
      mFramesPerPacket: 1,
      mBytesPerFrame: bytesPerFrame,
      mChannelsPerFrame: channelCount,
      mBitsPerChannel: 32,
      mReserved: 0
    )
    let samples = [Int32](repeating: value, count: frames * Int(channelCount))
    return try makeReadySampleBuffer(asbd: &asbd, frames: frames, bytesPerFrame: Int(bytesPerFrame), samples: samples)
  }

  private static func makeReadySampleBuffer<T>(
    asbd: inout AudioStreamBasicDescription,
    frames: Int,
    bytesPerFrame: Int,
    samples: [T]
  ) throws -> CMSampleBuffer {
    var formatDesc: CMAudioFormatDescription?
    XCTAssertEqual(
      CMAudioFormatDescriptionCreate(
        allocator: kCFAllocatorDefault,
        asbd: &asbd,
        layoutSize: 0,
        layout: nil,
        magicCookieSize: 0,
        magicCookie: nil,
        extensions: nil,
        formatDescriptionOut: &formatDesc
      ),
      noErr
    )
    let desc = try XCTUnwrap(formatDesc)

    let byteCount = samples.count * MemoryLayout<T>.size
    var blockBuffer: CMBlockBuffer?
    XCTAssertEqual(
      CMBlockBufferCreateWithMemoryBlock(
        allocator: kCFAllocatorDefault,
        memoryBlock: nil,
        blockLength: byteCount,
        blockAllocator: nil,
        customBlockSource: nil,
        offsetToData: 0,
        dataLength: byteCount,
        flags: kCMBlockBufferAssureMemoryNowFlag,
        blockBufferOut: &blockBuffer
      ),
      noErr
    )
    let block = try XCTUnwrap(blockBuffer)
    samples.withUnsafeBytes { raw in
      if let base = raw.baseAddress {
        XCTAssertEqual(
          CMBlockBufferReplaceDataBytes(
            with: base,
            blockBuffer: block,
            offsetIntoDestination: 0,
            dataLength: byteCount
          ),
          noErr
        )
      }
    }

    var sampleBuffer: CMSampleBuffer?
    var timing = CMSampleTimingInfo(
      duration: CMTime(value: 1, timescale: CMTimeScale(asbd.mSampleRate)),
      presentationTimeStamp: .zero,
      decodeTimeStamp: .invalid
    )
    var sampleSize = bytesPerFrame
    XCTAssertEqual(
      CMSampleBufferCreateReady(
        allocator: kCFAllocatorDefault,
        dataBuffer: block,
        formatDescription: desc,
        sampleCount: frames,
        sampleTimingEntryCount: 1,
        sampleTimingArray: &timing,
        sampleSizeEntryCount: 1,
        sampleSizeArray: &sampleSize,
        sampleBufferOut: &sampleBuffer
      ),
      noErr
    )
    return try XCTUnwrap(sampleBuffer)
  }

  private static func makeNonInterleavedFloat32Buffer(
    channelCount: UInt32,
    frames: Int,
    channelAmplitudes: [Float]
  ) throws -> CMSampleBuffer {
    precondition(channelAmplitudes.count == Int(channelCount))
    let bytesPerSample = UInt32(MemoryLayout<Float>.size)
    var asbd = AudioStreamBasicDescription(
      mSampleRate: 48_000,
      mFormatID: kAudioFormatLinearPCM,
      mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked | kAudioFormatFlagIsNonInterleaved,
      mBytesPerPacket: bytesPerSample,
      mFramesPerPacket: 1,
      mBytesPerFrame: bytesPerSample,
      mChannelsPerFrame: channelCount,
      mBitsPerChannel: 32,
      mReserved: 0
    )
    var formatDesc: CMAudioFormatDescription?
    XCTAssertEqual(
      CMAudioFormatDescriptionCreate(
        allocator: kCFAllocatorDefault,
        asbd: &asbd,
        layoutSize: 0,
        layout: nil,
        magicCookieSize: 0,
        magicCookie: nil,
        extensions: nil,
        formatDescriptionOut: &formatDesc
      ),
      noErr
    )
    let desc = try XCTUnwrap(formatDesc)

    var sampleBuffer: CMSampleBuffer?
    var timing = CMSampleTimingInfo(
      duration: CMTime(value: 1, timescale: 48_000),
      presentationTimeStamp: .zero,
      decodeTimeStamp: .invalid
    )
    XCTAssertEqual(
      CMSampleBufferCreate(
        allocator: kCFAllocatorDefault,
        dataBuffer: nil,
        dataReady: false,
        makeDataReadyCallback: nil,
        refcon: nil,
        formatDescription: desc,
        sampleCount: frames,
        sampleTimingEntryCount: 1,
        sampleTimingArray: &timing,
        sampleSizeEntryCount: 0,
        sampleSizeArray: nil,
        sampleBufferOut: &sampleBuffer
      ),
      noErr
    )
    let buffer = try XCTUnwrap(sampleBuffer)

    let count = Int(channelCount)
    let ablSize = MemoryLayout<AudioBufferList>.size + max(0, count - 1) * MemoryLayout<AudioBuffer>.stride
    let rawABL = UnsafeMutableRawPointer.allocate(
      byteCount: ablSize,
      alignment: MemoryLayout<AudioBufferList>.alignment
    )
    defer { rawABL.deallocate() }
    let ablPtr = rawABL.bindMemory(to: AudioBufferList.self, capacity: 1)
    ablPtr.pointee.mNumberBuffers = channelCount
    let abl = UnsafeMutableAudioBufferListPointer(ablPtr)

    let storage = UnsafeMutablePointer<Float>.allocate(capacity: count * frames)
    defer { storage.deallocate() }
    for ch in 0 ..< count {
      let base = storage.advanced(by: ch * frames)
      for f in 0 ..< frames {
        base[f] = channelAmplitudes[ch]
      }
      abl[ch] = AudioBuffer(
        mNumberChannels: 1,
        mDataByteSize: UInt32(frames * MemoryLayout<Float>.size),
        mData: base
      )
    }

    XCTAssertEqual(
      CMSampleBufferSetDataBufferFromAudioBufferList(
        buffer,
        blockBufferAllocator: kCFAllocatorDefault,
        blockBufferMemoryAllocator: kCFAllocatorDefault,
        flags: 0,
        bufferList: ablPtr
      ),
      noErr
    )
    return buffer
  }

  private static func makeNonPCMBuffer() throws -> CMSampleBuffer {
    var asbd = AudioStreamBasicDescription(
      mSampleRate: 48_000,
      mFormatID: kAudioFormatMPEG4AAC,
      mFormatFlags: 0,
      mBytesPerPacket: 0,
      mFramesPerPacket: 1024,
      mBytesPerFrame: 0,
      mChannelsPerFrame: 2,
      mBitsPerChannel: 0,
      mReserved: 0
    )
    var formatDesc: CMAudioFormatDescription?
    XCTAssertEqual(
      CMAudioFormatDescriptionCreate(
        allocator: kCFAllocatorDefault,
        asbd: &asbd,
        layoutSize: 0,
        layout: nil,
        magicCookieSize: 0,
        magicCookie: nil,
        extensions: nil,
        formatDescriptionOut: &formatDesc
      ),
      noErr
    )
    let desc = try XCTUnwrap(formatDesc)
    var sampleBuffer: CMSampleBuffer?
    var timing = CMSampleTimingInfo(
      duration: CMTime(value: 1024, timescale: 48_000),
      presentationTimeStamp: .zero,
      decodeTimeStamp: .invalid
    )
    XCTAssertEqual(
      CMSampleBufferCreate(
        allocator: kCFAllocatorDefault,
        dataBuffer: nil,
        dataReady: true,
        makeDataReadyCallback: nil,
        refcon: nil,
        formatDescription: desc,
        sampleCount: 1,
        sampleTimingEntryCount: 1,
        sampleTimingArray: &timing,
        sampleSizeEntryCount: 0,
        sampleSizeArray: nil,
        sampleBufferOut: &sampleBuffer
      ),
      noErr
    )
    return try XCTUnwrap(sampleBuffer)
  }
}
