//
//  AnnotateExportSaveTests.swift
//  SnapzyTests
//
//  Characterization tests for AnnotateExporter render + save paths.
//  ALWAYS-RUN: renderFinalImage non-nil + dims (NO pixel equality — retina
//  pixel fidelity is already covered in AnnotateCoreTests), saveToOriginal /
//  saveToFile writing to a temp dir. CI-SKIP: saveAs (NSSavePanel),
//  copyToClipboard (NSPasteboard).
//

import AppKit
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import XCTest
@testable import Snapzy

@MainActor
final class AnnotateExportSaveTests: XCTestCase {
  private static var retainedAnnotateStates: [AnnotateState] = []

  private var tempDir: URL!

  override func setUp() {
    super.setUp()
    tempDir = FileManager.default.temporaryDirectory
      .appendingPathComponent("SnapzyTests_ExportSave_\(UUID().uuidString)", isDirectory: true)
    try? FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
  }

  override func tearDown() {
    try? FileManager.default.removeItem(at: tempDir)
    tempDir = nil
    super.tearDown()
  }

  private func makeAnnotateState() -> AnnotateState {
    let state = AnnotateState()
    Self.retainedAnnotateStates.append(state)
    return state
  }

  private func makeImage(width: Int, height: Int) throws -> NSImage {
    let cgImage = try XCTUnwrap(TestImageFactory.solidColor(width: width, height: height))
    return NSImage(cgImage: cgImage, size: NSSize(width: width, height: height))
  }

  // MARK: - renderFinalImage (dims only)

  func testRenderFinalImageReturnsNonNilImageMatchingSourceDimensions() throws {
    let state = makeAnnotateState()
    state.loadImage(try makeImage(width: 200, height: 120))

    let rendered = try XCTUnwrap(AnnotateExporter.renderFinalImage(state: state))

    // Default state: no crop, backgroundStyle == .none (padding 0), 1x image.
    // Point-size equals source point-size; pixel dims equal source pixel dims.
    XCTAssertEqual(rendered.size.width, 200, accuracy: 0.0001)
    XCTAssertEqual(rendered.size.height, 120, accuracy: 0.0001)

    let renderedCG = try XCTUnwrap(AnnotateExporter.bestCGImage(from: rendered))
    XCTAssertEqual(renderedCG.width, 200)
    XCTAssertEqual(renderedCG.height, 120)
  }

  func testRenderFinalImageReturnsNilWhenNoSourceImage() {
    let state = makeAnnotateState()
    XCTAssertNil(AnnotateExporter.renderFinalImage(state: state))
  }

  func testRenderFinalImageWithAnnotationsKeepsSourceDimensions() throws {
    let state = makeAnnotateState()
    state.loadImage(try makeImage(width: 160, height: 160))
    state.annotations = [
      AnnotationItem(
        type: .rectangle,
        bounds: CGRect(x: 10, y: 10, width: 40, height: 40),
        properties: AnnotationProperties()
      )
    ]

    let rendered = try XCTUnwrap(AnnotateExporter.renderFinalImage(state: state))
    XCTAssertEqual(rendered.size.width, 160, accuracy: 0.0001)
    XCTAssertEqual(rendered.size.height, 160, accuracy: 0.0001)
  }

  func testRenderFinalImageUsesCombinedBoundsGapAndPadding() throws {
    let state = makeAnnotateState()
    state.loadImage(try makeImage(width: 200, height: 100))
    // The gap spaces images as they are placed; placed images then stay put.
    state.setCombineGap(10)
    state.importImage(try makeImage(width: 100, height: 100))
    state.padding = 24

    let rendered = try XCTUnwrap(AnnotateExporter.renderFinalImage(state: state))

    XCTAssertEqual(rendered.size.width, 358, accuracy: 0.001)
    XCTAssertEqual(rendered.size.height, 148, accuracy: 0.001)
  }

  func testStillImageSavesNeverReplaceImportOnlyFiles() async throws {
    let image = try makeImage(width: 32, height: 24)
    for (ext, type, count) in [("gif", UTType.gif, 2), ("TIFF", .tiff, 2), ("bmp", .bmp, 1)] {
      let url = tempDir.appendingPathComponent("original.\(ext)")
      let destination = try XCTUnwrap(
        CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, count, nil)
      )
      for index in 0 ..< count {
        let frame = try XCTUnwrap(TestImageFactory.solidColor(width: 32, height: 24, red: UInt8(index * 200)))
        CGImageDestinationAddImage(destination, frame, nil)
      }
      XCTAssertTrue(CGImageDestinationFinalize(destination))
      let original = try Data(contentsOf: url)
      let source = try XCTUnwrap(CGImageSourceCreateWithData(original as CFData, nil))
      XCTAssertEqual(CGImageSourceGetCount(source), count)
      let state = makeAnnotateState()
      state.loadImage(image, url: url)

      XCTAssertFalse(AnnotateExporter.saveToOriginal(state: state), ext)
      XCTAssertFalse(AnnotateExporter.saveToFile(image: image, state: state), ext)
      let saved = await AnnotateExporter.saveToFileOffMain(image: image, sourceURL: url)
      XCTAssertFalse(saved, ext)
      XCTAssertEqual(try Data(contentsOf: url), original, ext)

      let copy = tempDir.appendingPathComponent("copy-\(ext).png")
      XCTAssertTrue(AnnotateExporter.save(state: state, to: copy))
      XCTAssertNotNil(NSImage(contentsOf: copy))
      XCTAssertEqual(try Data(contentsOf: url), original)
    }
  }

  func testImportOnlySourcesProtectImplicitWritesAndSuggestPNGSaveAsName() {
    let gifURL = URL(fileURLWithPath: "/tmp/motion.gif")
    let tiffURL = URL(fileURLWithPath: "/tmp/pages.TIFF")
    let bmpURL = URL(fileURLWithPath: "/tmp/drawing.bmp")
    let noExtURL = URL(fileURLWithPath: "/tmp/diagram")
    let pngURL = URL(fileURLWithPath: "/tmp/shot.png")
    let jpgURL = URL(fileURLWithPath: "/tmp/photo.jpg")

    for url in [gifURL, tiffURL, bmpURL, noExtURL] {
      XCTAssertTrue(AnnotateWindowController.isImportOnlySource(url), url.lastPathComponent)
      XCTAssertTrue(
        AnnotateWindowController.protectsSourceFromImplicitWrite(
          sourceURL: url,
          isCombineMode: false,
          isManualImportSession: false
        ),
        url.lastPathComponent
      )
    }

    for url in [pngURL, jpgURL] {
      XCTAssertFalse(AnnotateWindowController.isImportOnlySource(url), url.lastPathComponent)
      XCTAssertFalse(
        AnnotateWindowController.protectsSourceFromImplicitWrite(
          sourceURL: url,
          isCombineMode: false,
          isManualImportSession: false
        ),
        url.lastPathComponent
      )
      XCTAssertTrue(
        AnnotateWindowController.protectsSourceFromImplicitWrite(
          sourceURL: url,
          isCombineMode: true,
          isManualImportSession: true
        ),
        url.lastPathComponent
      )
    }

    XCTAssertEqual(
      AnnotateWindowController.suggestedSaveAsFileName(for: gifURL, isCombineMode: false),
      "motion_annotated.png"
    )
    XCTAssertEqual(
      AnnotateWindowController.suggestedSaveAsFileName(for: tiffURL, isCombineMode: false),
      "pages_annotated.png"
    )
    XCTAssertEqual(
      AnnotateWindowController.suggestedSaveAsFileName(for: bmpURL, isCombineMode: false),
      "drawing_annotated.png"
    )
    XCTAssertEqual(
      AnnotateWindowController.suggestedSaveAsFileName(for: noExtURL, isCombineMode: false),
      "diagram_annotated.png"
    )
    XCTAssertEqual(
      AnnotateWindowController.suggestedSaveAsFileName(for: jpgURL, isCombineMode: false),
      "photo_annotated.jpg"
    )
  }

  func testTemporaryCloudUploadFileNameMatchesSessionMode() {
    let tiffURL = URL(fileURLWithPath: "/tmp/pages.tiff")
    let gifURL = URL(fileURLWithPath: "/tmp/motion.gif")

    XCTAssertEqual(
      AnnotateBottomBarView.temporaryUploadFileName(
        for: tiffURL,
        isCombineMode: false,
        uniqueID: "1234"
      ),
      "pages_annotated.png"
    )
    XCTAssertEqual(
      AnnotateBottomBarView.temporaryUploadFileName(
        for: gifURL,
        isCombineMode: false,
        uniqueID: "1234"
      ),
      "motion_annotated.png"
    )
    XCTAssertEqual(
      AnnotateBottomBarView.temporaryUploadFileName(
        for: tiffURL,
        isCombineMode: true,
        uniqueID: "1234"
      ),
      "combined-1234.png"
    )
  }

  func testTemporaryCloudUploadFileNameFitsFileSystemLimit() throws {
    for base in [String(repeating: "a", count: 245), String(repeating: "ế", count: 80)] {
      let name = AnnotateBottomBarView.temporaryUploadFileName(
        for: URL(fileURLWithPath: "/tmp/\(base).tiff"),
        isCombineMode: false
      )
      XCTAssertTrue(name.hasSuffix("_annotated.png"))
      XCTAssertNoThrow(try Data([1]).write(to: tempDir.appendingPathComponent(name)))
    }
  }

  func testImportOnlyEditsRestoreFromSidecarWithoutChangingSource() throws {
    let url = tempDir.appendingPathComponent("pages.tiff")
    let original = try XCTUnwrap(makeImage(width: 40, height: 30).tiffRepresentation)
    try original.write(to: url)
    let state = makeAnnotateState()
    state.loadImage(try makeImage(width: 40, height: 30), url: url)
    state.markAsSaved()

    // Unedited files stay shareable as-is and need no session.
    XCTAssertFalse(AnnotateWindowController.needsSessionForUnwrittenSource(state))
    XCTAssertTrue(state.canShareSourceFile)

    state.cropRect = CGRect(x: 5, y: 5, width: 20, height: 10)
    state.hasUnsavedChanges = true
    XCTAssertTrue(AnnotateWindowController.needsSessionForUnwrittenSource(state))

    let store = AnnotationSessionStore(rootDirectory: tempDir.appendingPathComponent("sessions"))
    let snapshot = AnnotationSessionData.snapshot(from: state, originalImageData: original)
    XCTAssertTrue(store.persist(snapshot, for: url))
    XCTAssertEqual(try Data(contentsOf: url), original)

    let restored = try XCTUnwrap(store.load(for: url))
    let controller = AnnotateWindowController(url: url, sessionData: restored)
    Self.retainedAnnotateStates.append(controller.state)
    defer { controller.window?.close() }
    XCTAssertEqual(controller.state.cropRect, state.cropRect)
    XCTAssertFalse(controller.state.hasUnsavedChanges)
    // The file lacks the restored crop, so drag-out must render instead of sharing it.
    XCTAssertFalse(controller.state.canShareSourceFile)
  }

  func testCommitWithoutWritingSourceKeepsRenderingForLaterDrags() throws {
    let state = makeAnnotateState()
    let image = try makeImage(width: 40, height: 30)
    state.loadImage(image, url: tempDir.appendingPathComponent("pages.tiff"))
    state.markAsSaved()

    // Uploading an unedited file leaves it shareable as-is.
    state.markAsSavedWithoutWritingSource()
    XCTAssertTrue(state.canShareSourceFile)

    state.hasUnsavedChanges = true
    state.markAsSavedWithoutWritingSource()
    XCTAssertFalse(state.hasUnsavedChanges)
    XCTAssertFalse(state.canShareSourceFile)

    // A new base image starts clean.
    state.loadImage(image, url: tempDir.appendingPathComponent("next.tiff"))
    state.markAsSaved()
    XCTAssertTrue(state.canShareSourceFile)
  }

  func testManualCombineSessionIsNotStoredAgainstFirstPickedFile() throws {
    let state = makeAnnotateState()
    state.loadImage(try makeImage(width: 40, height: 30), url: tempDir.appendingPathComponent("first.tiff"))
    state.hasUnsavedChanges = true
    state.isManualImportSession = true
    XCTAssertTrue(AnnotateWindowController.needsSessionForUnwrittenSource(state))
    state.activateCombineMode()
    XCTAssertTrue(state.isCombineMode)
    XCTAssertFalse(AnnotateWindowController.needsSessionForUnwrittenSource(state))
  }

  // MARK: - saveToOriginal (writes to state.sourceURL)

  func testSavingEditsPreservesOnlyExistingScreenshotMarkers() async throws {
    let state = makeAnnotateState()
    let url = tempDir.appendingPathComponent("source.png")
    let image = try makeImage(width: 80, height: 60)
    state.loadImage(image, url: url)
    try XCTUnwrap(AnnotateExporter.imageData(from: image, for: "png")).write(to: url)

    XCTAssertTrue(AnnotateExporter.saveToOriginal(state: state))
    XCTAssertNil(ScreenshotMarker.read(at: url))

    ScreenshotMarker.mark(at: url)
    let marker = try XCTUnwrap(ScreenshotMarker.read(at: url))
    XCTAssertTrue(AnnotateExporter.saveToOriginal(state: state))
    XCTAssertEqual(ScreenshotMarker.read(at: url), marker)
    XCTAssertTrue(AnnotateExporter.saveToFile(image: image, state: state))
    XCTAssertEqual(ScreenshotMarker.read(at: url), marker)
    let saved = await AnnotateExporter.saveToFileOffMain(image: image, sourceURL: url)
    XCTAssertTrue(saved)
    XCTAssertEqual(ScreenshotMarker.read(at: url), marker)
  }

  func testSaveToOriginalWritesReadableFileAndReturnsTrue() throws {
    let state = makeAnnotateState()
    let url = tempDir.appendingPathComponent("capture.png")
    state.loadImage(try makeImage(width: 80, height: 60), url: url)

    let didSave = AnnotateExporter.saveToOriginal(state: state)

    XCTAssertTrue(didSave)
    XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))
    let reloaded = try XCTUnwrap(NSImage(contentsOf: url))
    XCTAssertGreaterThan(reloaded.size.width, 0)
    XCTAssertGreaterThan(reloaded.size.height, 0)
  }

  func testSaveToOriginalReturnsFalseWhenNoSourceURL() throws {
    let state = makeAnnotateState()
    state.loadImage(try makeImage(width: 40, height: 40))  // no URL

    XCTAssertFalse(AnnotateExporter.saveToOriginal(state: state))
  }

  // MARK: - saveToFile (writes pre-rendered image to state.sourceURL)

  func testSaveToFileWritesRenderedImageToTempURLAndReturnsTrue() throws {
    let state = makeAnnotateState()
    let url = tempDir.appendingPathComponent("background-save.png")
    state.loadImage(try makeImage(width: 100, height: 100), url: url)
    let rendered = AnnotateExporter.renderFinalImage(state: state)

    let didSave = AnnotateExporter.saveToFile(image: rendered, state: state)

    XCTAssertTrue(didSave)
    XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))
    let reloaded = try XCTUnwrap(NSImage(contentsOf: url))
    XCTAssertGreaterThan(reloaded.size.width, 0)
  }

  func testSaveToFileReturnsFalseWhenImageIsNil() throws {
    let state = makeAnnotateState()
    let url = tempDir.appendingPathComponent("noimage.png")
    state.loadImage(try makeImage(width: 40, height: 40), url: url)

    XCTAssertFalse(AnnotateExporter.saveToFile(image: nil, state: state))
  }

  func testSaveToFileReturnsFalseWhenNoSourceURL() throws {
    let state = makeAnnotateState()
    state.loadImage(try makeImage(width: 40, height: 40))  // no URL
    let rendered = AnnotateExporter.renderFinalImage(state: state)

    XCTAssertFalse(AnnotateExporter.saveToFile(image: rendered, state: state))
  }

  // MARK: - CI-SKIP (NSPasteboard / NSSavePanel)

  // copyToClipboard mutates the shared NSPasteboard (process-global, nondeterministic
  // under parallel CI). Local-only smoke test: must not crash.
  func testCopyToClipboardRunsWithoutCrashing() throws {
    try skipIfRunningInCI("copyToClipboard touches shared NSPasteboard")
    let state = makeAnnotateState()
    state.loadImage(try makeImage(width: 50, height: 50))

    AnnotateExporter.copyToClipboard(state: state)
    // No return value; success = no crash + a non-nil render underneath.
    XCTAssertNotNil(AnnotateExporter.renderFinalImage(state: state))
  }

  // saveAs presents a modal NSSavePanel; there is no headless path, so this is
  // documented as CI-SKIP and intentionally not driven (would block on the panel).
  func testSaveAsIsCoveredByManualInteractionOnly() throws {
    try skipIfRunningInCI("saveAs presents a modal NSSavePanel (no headless path)")
    // Intentionally not invoked: AnnotateExporter.saveAs(state:) opens a modal
    // panel that cannot be dismissed in an automated run. Placeholder to record
    // the CI-SKIP classification without hanging the suite.
    XCTAssertTrue(true)
  }
}
