import AppKit
import ImageIO
import SwiftUI
import XCTest
@testable import Snapzy

@MainActor
final class ScreenshotColorSpaceTests: XCTestCase {
  private static var retainedStates: [AnnotateState] = []

  private func customColorSpace() throws -> CGColorSpace {
    try XCTUnwrap(CGColorSpace(
      calibratedRGBWhitePoint: [0.95047, 1, 1.08883],
      blackPoint: nil,
      gamma: [1.8, 1.8, 1.8],
      matrix: [0.4124564, 0.2126729, 0.0193339,
               0.3575761, 0.7151522, 0.1191920,
               0.1804375, 0.0721750, 0.9503041]
    ))
  }

  private func namelessP3ColorSpace() throws -> CGColorSpace {
    try XCTUnwrap(CGColorSpace(
      calibratedRGBWhitePoint: [0.9504559271, 1, 1.0890577508],
      blackPoint: nil,
      gamma: [2.2, 2.2, 2.2],
      matrix: [0.4865709486, 0.2289745641, 0,
               0.2656676932, 0.6917385218, 0.0451133819,
               0.1982172852, 0.0792869141, 1.0439443689]
    ))
  }

  private func documentImage(in space: CGColorSpace, bitsPerComponent: Int = 8) throws -> CGImage {
    let isGray = space.model == .monochrome
    let samples: [UInt16] = isGray ? [12345] : [12345, 34567, 45678, 65535]
    var data = Data()
    for _ in 0..<(8 * 6) {
      for sample in samples {
        if bitsPerComponent == 16 {
          data.append(UInt8(sample >> 8))
          data.append(UInt8(sample & 255))
        } else {
          data.append(UInt8(sample >> 8))
        }
      }
    }
    let alphaInfo: CGImageAlphaInfo = isGray ? .none : .premultipliedLast
    var bitmapInfo = CGBitmapInfo(rawValue: alphaInfo.rawValue)
    if bitsPerComponent == 16 { bitmapInfo.insert(.byteOrder16Big) }
    return try XCTUnwrap(CGImage(
      width: 8, height: 6, bitsPerComponent: bitsPerComponent,
      bitsPerPixel: samples.count * bitsPerComponent,
      bytesPerRow: 8 * samples.count * bitsPerComponent / 8,
      space: space, bitmapInfo: bitmapInfo,
      provider: XCTUnwrap(CGDataProvider(data: data as CFData)),
      decode: nil, shouldInterpolate: false, intent: .defaultIntent
    ))
  }

  /// Compares what two color spaces mean rather than their serialized ICC bytes.
  /// ImageIO re-serializes CalRGB spaces as ICC data, and newer macOS releases emit
  /// a different (but equivalent) profile size, so byte equality is OS-dependent.
  private func assertSameColorimetry(
    _ actual: CGColorSpace?, _ expected: CGColorSpace?,
    file: StaticString = #filePath, line: UInt = #line
  ) throws {
    let actual = try XCTUnwrap(actual, file: file, line: line)
    let expected = try XCTUnwrap(expected, file: file, line: line)
    XCTAssertEqual(actual.model, expected.model, file: file, line: line)
    let reference = try XCTUnwrap(CGColorSpace(name: CGColorSpace.extendedLinearSRGB))
    // Primaries, white and mid-gray catch both gamut and transfer-curve changes.
    let probes: [[CGFloat]] = expected.model == .monochrome
      ? [[0, 1], [0.5, 1], [1, 1]]
      : [[1, 0, 0, 1], [0, 1, 0, 1], [0, 0, 1, 1], [1, 1, 1, 1], [0.5, 0.5, 0.5, 1]]
    for probe in probes {
      let a = try XCTUnwrap(CGColor(colorSpace: actual, components: probe)?
        .converted(to: reference, intent: .relativeColorimetric, options: nil)?.components, file: file, line: line)
      let e = try XCTUnwrap(CGColor(colorSpace: expected, components: probe)?
        .converted(to: reference, intent: .relativeColorimetric, options: nil)?.components, file: file, line: line)
      for (av, ev) in zip(a.prefix(3), e.prefix(3)) {
        XCTAssertEqual(av, ev, accuracy: 0.002, "probe \(probe)", file: file, line: line)
      }
    }
  }

  private func assertOriginalImagePreserved(_ output: CGImage, from source: CGImage) throws {
    try assertSameColorimetry(output.colorSpace, source.colorSpace)
    XCTAssertEqual(output.bitsPerComponent, source.bitsPerComponent)
    XCTAssertEqual(output.colorSpace?.model, source.colorSpace?.model)
    XCTAssertEqual(output.width, source.width)
    XCTAssertEqual(output.height, source.height)
    let expected = try XCTUnwrap(NSBitmapImageRep(cgImage: source).colorAt(x: 3, y: 3))
    let actual = try XCTUnwrap(NSBitmapImageRep(cgImage: output).colorAt(x: 3, y: 3))
    let accuracy: CGFloat = source.bitsPerComponent > 8 ? 0.00004 : 0.005
    if source.colorSpace?.model == .monochrome {
      XCTAssertEqual(actual.whiteComponent, expected.whiteComponent, accuracy: accuracy)
    } else {
      XCTAssertEqual(actual.redComponent, expected.redComponent, accuracy: accuracy)
      XCTAssertEqual(actual.greenComponent, expected.greenComponent, accuracy: accuracy)
      XCTAssertEqual(actual.blueComponent, expected.blueComponent, accuracy: accuracy)
    }
    XCTAssertEqual(actual.alphaComponent, expected.alphaComponent, accuracy: accuracy)
  }

  private func image(
    in colorSpace: CGColorSpace,
    alpha: CGFloat = 1,
    alphaInfo: CGImageAlphaInfo = .premultipliedLast,
    rgb: [CGFloat] = [0.5, 0.25, 0.125]
  ) throws -> CGImage {
    let context = try XCTUnwrap(CGContext(
      data: nil, width: 8, height: 6, bitsPerComponent: 8, bytesPerRow: 0,
      space: colorSpace, bitmapInfo: alphaInfo.rawValue
    ))
    context.setFillColor(try XCTUnwrap(CGColor(colorSpace: colorSpace, components: rgb + [alpha])))
    context.fill(CGRect(x: 0, y: 0, width: 8, height: 6))
    return try XCTUnwrap(context.makeImage())
  }

  private func assertConverted(_ output: CGImage, from source: CGImage, file: StaticString = #filePath, line: UInt = #line) throws {
    let sRGB = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
    XCTAssertTrue(CFEqual(output.colorSpace, sRGB), file: file, line: line)
    XCTAssertEqual(output.width, source.width, file: file, line: line)
    XCTAssertEqual(output.height, source.height, file: file, line: line)
    // colorAt exposes RGB components as calibrated NSColor values even for a
    // tagged bitmap. Use the image's actual ICC profile for the reference transform.
    let sourceColor = try XCTUnwrap(NSBitmapImageRep(cgImage: source).colorAt(x: 3, y: 3))
    let reference = try XCTUnwrap(CGColor(
      colorSpace: XCTUnwrap(source.colorSpace),
      components: [sourceColor.redComponent, sourceColor.greenComponent,
                   sourceColor.blueComponent, sourceColor.alphaComponent]
    ))
    let expected = try XCTUnwrap(reference.converted(to: sRGB, intent: .relativeColorimetric, options: nil)?.components)
    let actual = try XCTUnwrap(NSBitmapImageRep(cgImage: output).colorAt(x: 3, y: 3))
    XCTAssertEqual(actual.redComponent, expected[0], accuracy: 0.015, file: file, line: line)
    XCTAssertEqual(actual.greenComponent, expected[1], accuracy: 0.015, file: file, line: line)
    XCTAssertEqual(actual.blueComponent, expected[2], accuracy: 0.015, file: file, line: line)
    XCTAssertEqual(actual.alphaComponent, expected[3], accuracy: 0.005, file: file, line: line)
    // A profile-only change would leave the source red component at approximately 0.5.
    XCTAssertGreaterThan(abs(actual.redComponent - 0.5), 0.025, file: file, line: line)
  }

  func testCustomAndMissingDisplayProfilesExplicitlyRequestSRGB() throws {
    XCTAssertTrue(CFEqual(ScreenshotColorSpace.captureColorSpaceName(for: try customColorSpace()), CGColorSpace.sRGB))
    XCTAssertTrue(CFEqual(ScreenshotColorSpace.captureColorSpaceName(for: nil), CGColorSpace.sRGB))
    XCTAssertTrue(CFEqual(ScreenshotColorSpace.captureColorSpaceName(for: CGColorSpace(name: CGColorSpace.sRGB)), CGColorSpace.sRGB))
    XCTAssertTrue(CFEqual(ScreenshotColorSpace.captureColorSpaceName(for: CGColorSpace(name: CGColorSpace.displayP3)), CGColorSpace.displayP3))
  }

  func testCustomICCConversionTransformsPixelsAndPreservesAlpha() throws {
    let profile = try customColorSpace()
    let iccData = try XCTUnwrap(profile.copyICCData())
    let customICC = try XCTUnwrap(CGColorSpace(iccData: iccData))
    for alpha: CGFloat in [1, 0.5] {
      let source = try image(in: customICC, alpha: alpha)
      try assertConverted(XCTUnwrap(ScreenshotColorSpace.normalizedForExport(source)), from: source)
    }
  }

  func testStandardColorSpacesKeepOriginalImageWithoutRedrawing() throws {
    for name in [CGColorSpace.sRGB, CGColorSpace.displayP3] {
      let source = try image(in: XCTUnwrap(CGColorSpace(name: name)), rgb: [1, 0, 0])
      let output = try XCTUnwrap(ScreenshotColorSpace.normalizedForExport(source))
      XCTAssertTrue(source === output)
    }
  }

  private func assertP3Preserved(_ output: CGImage, from source: CGImage) throws {
    let p3 = try XCTUnwrap(CGColorSpace(name: CGColorSpace.displayP3))
    XCTAssertTrue(CFEqual(output.colorSpace, p3))
    XCTAssertEqual(output.width, source.width)
    XCTAssertEqual(output.height, source.height)
    let expected = try XCTUnwrap(NSBitmapImageRep(cgImage: source).colorAt(x: 3, y: 3))
    let actual = try XCTUnwrap(NSBitmapImageRep(cgImage: output).colorAt(x: 3, y: 3))
    XCTAssertEqual(actual.redComponent, expected.redComponent, accuracy: 0.005)
    XCTAssertEqual(actual.greenComponent, expected.greenComponent, accuracy: 0.005)
    XCTAssertEqual(actual.blueComponent, expected.blueComponent, accuracy: 0.005)
    XCTAssertEqual(actual.alphaComponent, expected.alphaComponent, accuracy: 0.005)
  }

  func testOpaqueNormalizationPreservesOpaqueAlphaFormats() throws {
    for alphaInfo: CGImageAlphaInfo in [.noneSkipFirst, .noneSkipLast] {
      let source = try image(in: customColorSpace(), alphaInfo: alphaInfo)
      let output = try XCTUnwrap(ScreenshotColorSpace.normalizedForExport(source))
      XCTAssertEqual(output.alphaInfo, .noneSkipLast)
      try assertConverted(output, from: source)
    }
  }

  func testOpaqueCustomProfilePNGDoesNotGainAlpha() async throws {
    let source = try image(in: customColorSpace(), alphaInfo: .noneSkipFirst)
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let result = await ScreenCaptureManager.shared.saveProcessedImage(
      source, to: directory, fileName: "opaque-test", format: .png, emitCompletion: false
    )
    guard case .success(let url) = result else { return XCTFail("Capture save failed: \(result)") }
    let decoder = try XCTUnwrap(CGImageSourceCreateWithURL(url as CFURL, nil))
    let properties = try XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(decoder, 0, nil) as? [CFString: Any])
    XCTAssertFalse(properties[kCGImagePropertyHasAlpha] as? Bool ?? false)
    try assertConverted(XCTUnwrap(CGImageSourceCreateImageAtIndex(decoder, 0, nil)), from: source)

    let nsImage = NSImage(cgImage: source, size: NSSize(width: 8, height: 6))
    let png = try XCTUnwrap(AnnotateExporter.imageData(from: nsImage, for: "png"))
    let annotationDecoder = try XCTUnwrap(CGImageSourceCreateWithData(png as CFData, nil))
    let annotationProperties = try XCTUnwrap(
      CGImageSourceCopyPropertiesAtIndex(annotationDecoder, 0, nil) as? [CFString: Any]
    )
    XCTAssertFalse(annotationProperties[kCGImagePropertyHasAlpha] as? Bool ?? false)
  }

  func testP3CaptureFilePreservesSaturatedColors() async throws {
    let source = try image(in: XCTUnwrap(CGColorSpace(name: CGColorSpace.displayP3)), rgb: [1, 0, 0])
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let result = await ScreenCaptureManager.shared.saveProcessedImage(
      source, to: directory, fileName: "p3-test", format: .png, emitCompletion: false
    )
    guard case .success(let url) = result else { return XCTFail("Capture save failed: \(result)") }
    let decoder = try XCTUnwrap(CGImageSourceCreateWithURL(url as CFURL, nil))
    try assertP3Preserved(XCTUnwrap(CGImageSourceCreateImageAtIndex(decoder, 0, nil)), from: source)
  }

  func testCaptureFileUsesConvertedSRGBPixels() async throws {
    let source = try image(in: customColorSpace())
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let result = await ScreenCaptureManager.shared.saveProcessedImage(
      source, to: directory, fileName: "color-test", format: .png, scaleFactor: 2, emitCompletion: false
    )
    guard case .success(let url) = result else { return XCTFail("Capture save failed: \(result)") }
    let decoder = try XCTUnwrap(CGImageSourceCreateWithURL(url as CFURL, nil))
    try assertConverted(XCTUnwrap(CGImageSourceCreateImageAtIndex(decoder, 0, nil)), from: source)
    let properties = try XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(decoder, 0, nil) as? [CFString: Any])
    XCTAssertEqual(properties[kCGImagePropertyDPIWidth] as? Double, 144)
  }

  private func annotationOutputs(from source: CGImage) throws -> [CGImage] {
    let nsImage = NSImage(cgImage: source, size: NSSize(width: 8, height: 6))
    let state = AnnotateState()
    Self.retainedStates.append(state)
    state.loadImage(nsImage)
    let snapshot = try XCTUnwrap(state.makeRenderSnapshot())
    let rendered = try XCTUnwrap(AnnotateExporter.renderFlatFinalImage(snapshot: snapshot))
    let mockup = try XCTUnwrap(AnnotateExporter.renderMockupFlatImage(snapshot: snapshot))
    let effects = try XCTUnwrap(AnnotateExporter.renderCanvasEffects(
      sourceImage: nsImage, effects: state.canvasEffectsSnapshot
    ))
    var outputs = try [rendered, mockup, effects].map { try XCTUnwrap(AnnotateExporter.bestCGImage(from: $0)) }
    for image in [nsImage, rendered, mockup, effects] {
      let png = try XCTUnwrap(AnnotateExporter.imageData(from: image, for: "png"))
      let pngDecoder = try XCTUnwrap(CGImageSourceCreateWithData(png as CFData, nil))
      outputs.append(try XCTUnwrap(CGImageSourceCreateImageAtIndex(pngDecoder, 0, nil)))
    }
    // ClipboardHelper offers the rendered image's TIFF alongside the encoded PNG.
    let tiff = try XCTUnwrap(rendered.tiffRepresentation)
    let tiffDecoder = try XCTUnwrap(CGImageSourceCreateWithData(tiff as CFData, nil))
    outputs.append(try XCTUnwrap(CGImageSourceCreateImageAtIndex(tiffDecoder, 0, nil)))
    return outputs
  }

  func testAnnotationEncodingAndRenderingPreserveImportedCustomProfile() throws {
    let source = try image(in: customColorSpace())
    for output in try annotationOutputs(from: source) {
      try assertOriginalImagePreserved(output, from: source)
    }
  }

  func testAnnotationPNGAndRenderPathsPreserveDisplayP3() throws {
    let source = try image(in: XCTUnwrap(CGColorSpace(name: CGColorSpace.displayP3)), rgb: [1, 0, 0])
    for output in try annotationOutputs(from: source) {
      try assertP3Preserved(output, from: source)
    }
  }
  func testNamelessP3ProfileIsDetectedAndCapturePixelsPassThrough() throws {
    let profile = try namelessP3ColorSpace()
    XCTAssertNil(profile.name)
    XCTAssertFalse(CFEqual(profile, CGColorSpace(name: CGColorSpace.displayP3)))
    XCTAssertTrue(CFEqual(ScreenshotColorSpace.captureColorSpaceName(for: profile), CGColorSpace.displayP3))
    let source = try image(in: profile, rgb: [1, 0, 0])
    XCTAssertTrue(try XCTUnwrap(ScreenshotColorSpace.normalizedForExport(source)) === source)
  }

  func testNonP3GamutsAreNotMistakenForP3AfterClipping() throws {
    let profiles = try [
      customColorSpace(),
      XCTUnwrap(CGColorSpace(name: CGColorSpace.adobeRGB1998)),
      XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB)),
      XCTUnwrap(CGColorSpace(name: CGColorSpace.rommrgb)),
    ]
    for profile in profiles {
      XCTAssertTrue(CFEqual(ScreenshotColorSpace.captureColorSpaceName(for: profile), CGColorSpace.sRGB))
    }
  }

  func testDeviceRGBImagesDoNotAllocateAnotherFullFrame() throws {
    let source = try image(in: CGColorSpaceCreateDeviceRGB())
    XCTAssertTrue(try XCTUnwrap(ScreenshotColorSpace.normalizedForExport(source)) === source)
  }

  func testGrayAndHighPrecisionCapturesAreNotReducedToEightBitRGB() throws {
    let sources = try [
      documentImage(in: XCTUnwrap(CGColorSpace(name: CGColorSpace.genericGrayGamma2_2))),
      documentImage(in: customColorSpace(), bitsPerComponent: 16),
    ]
    for source in sources {
      XCTAssertTrue(try XCTUnwrap(ScreenshotColorSpace.normalizedForExport(source)) === source)
    }
  }

  func testImageEncodingPreservesDocumentProfilesGrayAndSixteenBitPixels() throws {
    let sources = try [
      documentImage(in: XCTUnwrap(CGColorSpace(name: CGColorSpace.adobeRGB1998))),
      documentImage(in: XCTUnwrap(CGColorSpace(name: CGColorSpace.rommrgb))),
      documentImage(in: XCTUnwrap(CGColorSpace(name: CGColorSpace.genericGrayGamma2_2))),
      documentImage(in: XCTUnwrap(CGColorSpace(name: CGColorSpace.adobeRGB1998)), bitsPerComponent: 16),
      documentImage(in: customColorSpace(), bitsPerComponent: 16),
    ]
    for source in sources {
      let image = NSImage(cgImage: source, size: NSSize(width: 8, height: 6))
      let png = try XCTUnwrap(AnnotateExporter.imageData(from: image, for: "png"))
      let decoder = try XCTUnwrap(CGImageSourceCreateWithData(png as CFData, nil))
      let decoded = try XCTUnwrap(CGImageSourceCreateImageAtIndex(decoder, 0, nil))
      try assertOriginalImagePreserved(decoded, from: source)
    }
  }

  func testAnnotationRenderingPreservesRGBDocumentProfilesAndPrecision() throws {
    let sources = try [
      documentImage(in: XCTUnwrap(CGColorSpace(name: CGColorSpace.adobeRGB1998))),
      documentImage(in: XCTUnwrap(CGColorSpace(name: CGColorSpace.rommrgb))),
      documentImage(in: XCTUnwrap(CGColorSpace(name: CGColorSpace.adobeRGB1998)), bitsPerComponent: 16),
      documentImage(in: customColorSpace(), bitsPerComponent: 16),
    ]
    for source in sources {
      for output in try annotationOutputs(from: source) {
        try assertOriginalImagePreserved(output, from: source)
      }
    }
  }

  func testAnnotationRenderingPreservesNamelessP3Profile() throws {
    let source = try image(in: namelessP3ColorSpace(), rgb: [1, 0, 0])
    for output in try annotationOutputs(from: source) {
      try assertOriginalImagePreserved(output, from: source)
    }
  }

  private func inlineCaptureState(from source: CGImage) throws -> AnnotateState {
    // Exercise the production crop without a live screen capture or real display cursor.
    let displayID: CGDirectDisplayID = 999_999_999
    let frame = CGRect(x: 0, y: 0, width: source.width, height: source.height)
    let suite = "ScreenshotColorSpaceTests.inline.\(UUID().uuidString)"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    defaults.set(false, forKey: PreferencesKeys.screenshotAutoDetectWindowUnderCursor)
    defaults.set(false, forKey: PreferencesKeys.screenshotAutoDetectElementUnderCursor)
    defer { defaults.removePersistentDomain(forName: suite) }
    let session = InlineAreaAnnotateSession(
      primaryDisplayID: displayID,
      desktopFrame: frame,
      displays: [InlineAreaAnnotateDisplay(
        displayID: displayID, screenFrame: frame, localFrame: frame, controlInsets: .zero,
        backdropImage: NSImage(cgImage: source, size: frame.size), backdropCGImage: source
      )],
      frozenSession: FrozenAreaCaptureSession.fromSnapshot(FrozenDisplaySnapshot(
        displayID: displayID, screenFrame: frame, scaleFactor: 1, colorSpaceName: nil, image: source
      )),
      saveDirectory: FileManager.default.temporaryDirectory,
      outputFormat: .png,
      defaults: defaults,
      onComplete: { _ in }
    )
    defer { session.cancel() }
    session.beginAnnotating(with: frame)
    XCTAssertEqual(session.phase, .annotating)
    Self.retainedStates.append(session.state)
    return session.state
  }

  private func reopenedInlineCaptureOutputs(from source: CGImage) async throws -> [CGImage] {
    let state = try inlineCaptureState(from: source)
    let original = try XCTUnwrap(state.sourceImage)
    let cropped = try XCTUnwrap(AnnotateExporter.bestCGImage(from: original))
    state.annotations = [AnnotationItem(
      type: .rectangle, bounds: CGRect(x: 6, y: 1, width: 1, height: 1),
      properties: AnnotationProperties(strokeColor: .white, strokeWidth: 1)
    )]
    let rendered = try XCTUnwrap(AnnotateExporter.renderFinalImage(state: state))
    let renderedCG = try XCTUnwrap(AnnotateExporter.bestCGImage(from: rendered))
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let result = await ScreenCaptureManager.shared.saveProcessedImage(
      renderedCG, to: directory, fileName: "inline-capture", format: .png, emitCompletion: false
    )
    let url: URL
    switch result {
    case .success(let savedURL): url = savedURL
    case .failure(let error): throw error
    }
    let firstData = try Data(contentsOf: url)
    let firstDecoder = try XCTUnwrap(CGImageSourceCreateWithData(firstData as CFData, nil))
    let firstSave = try XCTUnwrap(CGImageSourceCreateImageAtIndex(firstDecoder, 0, nil))

    // Persist the actual crop state, just like persistCommittedSession, then reload
    // its original pixels rather than reopening the already-normalized output file.
    let originalData = try XCTUnwrap(AnnotateExporter.imageData(from: original, for: "png"))
    let store = AnnotationSessionStore(rootDirectory: directory.appendingPathComponent("sessions"))
    XCTAssertTrue(store.persist(AnnotationSessionData.snapshot(from: state, originalImageData: originalData), for: url))
    let loaded = try XCTUnwrap(store.load(for: url))
    let restoredImage = try XCTUnwrap(NSImage(data: loaded.originalImageData))
    restoredImage.size = try XCTUnwrap(loaded.sourceLogicalSize)
    let restored = AnnotateState(appliesDefaultCanvasPresetOnNewImages: false)
    Self.retainedStates.append(restored)
    restored.loadImage(restoredImage, url: url)
    restored.annotations = loaded.annotations
    restored.applyCanvasEffects(loaded.canvasEffects)
    XCTAssertEqual(restored.annotations.count, 1)
    XCTAssertEqual(restored.sourceImage?.size, original.size)
    let snapshot = try XCTUnwrap(restored.makeRenderSnapshot())
    let reopened = try XCTUnwrap(AnnotateExporter.renderFlatFinalImage(snapshot: snapshot))
    let encoded = try XCTUnwrap(AnnotateExporter.imageData(from: reopened, for: "png"))
    let decoder = try XCTUnwrap(CGImageSourceCreateWithData(encoded as CFData, nil))
    let tiff = try XCTUnwrap(reopened.tiffRepresentation)
    let tiffDecoder = try XCTUnwrap(CGImageSourceCreateWithData(tiff as CFData, nil))
    return [
      cropped, firstSave,
      try XCTUnwrap(AnnotateExporter.bestCGImage(from: restoredImage)),
      try XCTUnwrap(CGImageSourceCreateImageAtIndex(decoder, 0, nil)),
      try XCTUnwrap(CGImageSourceCreateImageAtIndex(tiffDecoder, 0, nil))
    ]
  }

  func testInlineCaptureSessionReopenPreservesConvertedSRGBPixels() async throws {
    let source = try image(in: customColorSpace())
    for output in try await reopenedInlineCaptureOutputs(from: source) {
      try assertConverted(output, from: source)
    }
  }

  func testInlineCaptureSessionReopenPreservesP3ProfilesAndPixels() async throws {
    for profile in try [XCTUnwrap(CGColorSpace(name: CGColorSpace.displayP3)), namelessP3ColorSpace()] {
      let source = try image(in: profile, rgb: [1, 0, 0])
      for output in try await reopenedInlineCaptureOutputs(from: source) {
        try assertOriginalImagePreserved(output, from: source)
      }
    }
  }

}
