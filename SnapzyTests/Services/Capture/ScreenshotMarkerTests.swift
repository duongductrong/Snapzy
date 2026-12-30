//
//  ScreenshotMarkerTests.swift
//  SnapzyTests
//
//  The Finder screenshot marker and the attribute-preserving image writes.
//

import AppKit
import Darwin
@testable import Snapzy
import UniformTypeIdentifiers
import XCTest

final class ScreenshotMarkerTests: XCTestCase {
  private let tagAttribute = "com.apple.metadata:_kMDItemUserTags"
  private var directory: URL!

  override func setUpWithError() throws {
    directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("ScreenshotMarkerTests-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
  }

  override func tearDownWithError() throws {
    try? FileManager.default.removeItem(at: directory)
  }

  // MARK: - Helpers

  private func pngFile(_ name: String, width: Int = 40, height: Int = 30) throws -> URL {
    let url = directory.appendingPathComponent(name)
    try AutomationTestImages.png(width: width, height: height).write(to: url)
    return url
  }

  private func setAttribute(_ name: String, _ value: Data, at url: URL) {
    let result = value.withUnsafeBytes { Darwin.setxattr(url.path, name, $0.baseAddress, $0.count, 0, 0) }
    XCTAssertEqual(result, 0, "Could not set \(name)")
  }

  private func attribute(_ name: String, at url: URL) -> Data? {
    let size = Darwin.getxattr(url.path, name, nil, 0, 0, 0)
    guard size >= 0 else { return nil }
    var data = Data(count: size)
    let read = data.withUnsafeMutableBytes { Darwin.getxattr(url.path, name, $0.baseAddress, size, 0, 0) }
    return read == size ? data : nil
  }

  private func tagValue() throws -> Data {
    try PropertyListSerialization.data(fromPropertyList: ["Red\n6"], format: .binary, options: 0)
  }

  private func leftovers() throws -> [String] {
    try FileManager.default.contentsOfDirectory(atPath: directory.path).filter { $0.hasPrefix(".snapzy-") }
  }

  // MARK: - write

  func testMarkWritesBinaryPlistTrue() throws {
    let url = try pngFile("shot.png")
    ScreenshotMarker.mark(at: url)

    let data = try XCTUnwrap(ScreenshotMarker.read(at: url))
    var format = PropertyListSerialization.PropertyListFormat.xml
    let value = try PropertyListSerialization.propertyList(from: data, format: &format)
    XCTAssertEqual(format, .binary)
    XCTAssertEqual(value as? Bool, true)
  }

  func testRewriteKeepsMarkerTagsAndOtherAttributes() throws {
    let url = try pngFile("shot.png")
    ScreenshotMarker.mark(at: url)
    try setAttribute(tagAttribute, tagValue(), at: url)
    setAttribute("com.snapzy.test", Data("kept".utf8), at: url)
    let newData = AutomationTestImages.png(width: 80, height: 60)

    try ScreenshotMarker.write(newData, to: url, marker: nil, keepingAttributesOf: url)

    XCTAssertEqual(try Data(contentsOf: url), newData)
    XCTAssertEqual(ScreenshotMarker.read(at: url), ScreenshotMarker.value)
    XCTAssertEqual(attribute(tagAttribute, at: url), try tagValue())
    XCTAssertEqual(attribute("com.snapzy.test", at: url), Data("kept".utf8))
    XCTAssertEqual(try leftovers(), [])
  }

  func testWriteToNewFileCarriesOnlyTheGivenMarker() throws {
    let source = try pngFile("source.png")
    ScreenshotMarker.mark(at: source)
    try setAttribute(tagAttribute, tagValue(), at: source)
    let output = directory.appendingPathComponent("output.png")

    try ScreenshotMarker.write(
      Data("x".utf8),
      to: output,
      marker: ScreenshotMarker.read(at: source),
      keepingAttributesOf: nil
    )

    XCTAssertEqual(ScreenshotMarker.read(at: output), ScreenshotMarker.value)
    XCTAssertNil(attribute(tagAttribute, at: output))
  }

  func testUnmarkedRewriteStaysUnmarked() throws {
    let url = try pngFile("image.png")
    try ScreenshotMarker.write(Data("x".utf8), to: url, marker: nil, keepingAttributesOf: url)
    XCTAssertNil(ScreenshotMarker.read(at: url))
  }

  func testFailedWriteLeavesDestinationAndNoTemporaryFile() throws {
    // A non-empty directory cannot be replaced by a file: the rename fails.
    let destination = directory.appendingPathComponent("folder.png")
    try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
    try Data().write(to: destination.appendingPathComponent("child"))

    XCTAssertThrowsError(try ScreenshotMarker.write(
      Data("x".utf8),
      to: destination,
      marker: nil,
      keepingAttributesOf: destination
    ))

    XCTAssertTrue(FileManager.default.fileExists(atPath: destination.appendingPathComponent("child").path))
    XCTAssertEqual(try leftovers(), [])
  }

  func testMoveIntoPlaceWithoutOverwritingRefusesExistingFile() throws {
    let existing = try pngFile("taken.png")
    let original = try Data(contentsOf: existing)
    let temporary = ScreenshotMarker.temporaryURL(for: existing)
    try Data("new".utf8).write(to: temporary)

    XCTAssertThrowsError(try ScreenshotMarker.moveIntoPlace(temporary, at: existing, overwriting: false)) { error in
      XCTAssertEqual((error as? POSIXError)?.code, .EEXIST)
    }
    XCTAssertEqual(try Data(contentsOf: existing), original)
  }

  func testTemporaryURLIsHiddenSiblingWithSameExtension() {
    let destination = directory.appendingPathComponent("Sub/shot.webp")
    let temporary = ScreenshotMarker.temporaryURL(for: destination)
    XCTAssertEqual(temporary.deletingLastPathComponent(), destination.deletingLastPathComponent())
    XCTAssertTrue(temporary.lastPathComponent.hasPrefix("."))
    XCTAssertEqual(temporary.pathExtension, "webp")
  }

  // MARK: - Dragging to Finder

  @MainActor
  func testAnnotateDragPreservesTheMarkerForFileURLsAndPromises() async throws {
    for marked in [true, false] {
      let source = try pngFile("source-\(marked).png")
      if marked { ScreenshotMarker.mark(at: source) }
      try setAttribute(tagAttribute, tagValue(), at: source)
      let expected = marked ? ScreenshotMarker.value : nil
      let image = try XCTUnwrap(NSImage(contentsOf: source))
      let state = AnnotateState(image: image, url: source, appliesDefaultCanvasPresetOnNewImages: false)
      let handle = DragHandleNSView(state: state)

      for edited in [false, true] {
        if edited {
          state.cropRect = CGRect(x: 5, y: 5, width: 20, height: 10)
          state.hasUnsavedChanges = true
        }
        handle.updateState(state)
        let fallback = handle.fallbackFileURLForDragStart()
        XCTAssertEqual(fallback != nil, edited)
        if let fallback {
          XCTAssertEqual(ScreenshotMarker.read(at: fallback), expected)
          XCTAssertNil(attribute(tagAttribute, at: fallback))
        }

        let provider = AnnotateDragFilePromiseProvider(
          fileType: DragHandleNSView.preferredUTType().identifier,
          delegate: handle
        )
        provider.annotateState = state
        provider.fallbackFileURL = fallback
        let output = directory.appendingPathComponent("drop-\(marked)-\(edited)")
          .appendingPathExtension(DragHandleNSView.preferredFormatExtension())
        let written = expectation(description: "Write the promised image")
        handle.filePromiseProvider(provider, writePromiseTo: output) { error in
          XCTAssertNil(error)
          written.fulfill()
        }
        await fulfillment(of: [written], timeout: 5)

        XCTAssertEqual(ScreenshotMarker.read(at: output), expected)
        XCTAssertNil(attribute(tagAttribute, at: output))
        if let fallback {
          XCTAssertEqual(try Data(contentsOf: output), try Data(contentsOf: fallback))
        }
      }
    }
  }

  @MainActor
  func testPinnedDragInheritsOnlyTheScreenshotMarker() throws {
    for marked in [true, false] {
      let source = try pngFile("\(UUID().uuidString).png")
      if marked { ScreenshotMarker.mark(at: source) }
      try setAttribute(tagAttribute, tagValue(), at: source)
      let image = try XCTUnwrap(NSImage(contentsOf: source))
      let handle = QuickAccessPinDragHandleNSView(fileURL: source, image: image, thumbnail: image) { _ in }
      let output = try XCTUnwrap(handle.makeCurrentImageDragFileURL())
      defer { try? FileManager.default.removeItem(at: output) }

      XCTAssertEqual(ScreenshotMarker.read(at: output), marked ? ScreenshotMarker.value : nil)
      XCTAssertNil(attribute(tagAttribute, at: output))
    }
  }

  // MARK: - Automation transforms (Finder Desktop Stacks)

  func testAutomationTransformsKeepMarkerOfMarkedSource() throws {
    let source = try pngFile("capture.png", width: 400, height: 300)
    ScreenshotMarker.mark(at: source)
    try setAttribute(tagAttribute, tagValue(), at: source)

    let outputs = try [
      AutomationImageTransforms.resize(
        source,
        config: AutomationResizeConfig(mode: .scalePercent, maxDimension: 800, scalePercent: 50),
        into: directory,
        baseName: "resized"
      ).url,
      AutomationImageTransforms.convert(
        source,
        settings: AutomationConvertConfig(format: .webp, quality: 85).optimizeSettings,
        into: directory,
        baseName: "converted"
      ).url,
      AutomationImageTransforms.stripMetadata(source, into: directory, baseName: "stripped").url,
      AutomationImageTransforms.redact(
        source,
        regions: [CGRect(x: 0, y: 0, width: 20, height: 20)],
        style: .solid,
        into: directory,
        baseName: "redacted"
      ).url,
    ]

    for output in outputs {
      XCTAssertEqual(ScreenshotMarker.read(at: output), ScreenshotMarker.value, output.lastPathComponent)
      XCTAssertNil(attribute(tagAttribute, at: output), "Only the marker is inherited: \(output.lastPathComponent)")
    }
    XCTAssertEqual(try leftovers(), [])
  }

  func testAutomationTransformOfUnmarkedSourceStaysUnmarked() throws {
    let source = try pngFile("photo.png", width: 400, height: 300)
    let output = try AutomationImageTransforms.stripMetadata(source, into: directory, baseName: "out").url
    XCTAssertNil(ScreenshotMarker.read(at: output))
  }

  func testHeadlessDownscaleKeepsMarker() throws {
    let url = try pngFile("cli.png", width: 400, height: 300)
    ScreenshotMarker.mark(at: url)

    try HeadlessCapturePostProcessor.downscale(fileAt: url, format: .png, maxDimension: 100)

    XCTAssertEqual(try HeadlessCapturePostProcessor.fileInfo(at: url).pixelWidth, 100)
    XCTAssertEqual(ScreenshotMarker.read(at: url), ScreenshotMarker.value)
  }

  func testSaveToFolderCopyKeepsMarkerWhenCreatingAndOverwriting() throws {
    let working = try pngFile("working.png")
    ScreenshotMarker.mark(at: working)
    let folder = directory.appendingPathComponent("Desktop")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

    let created = folder.appendingPathComponent("new.png")
    try SaveToFolderStepHandler.copy(working, to: created, overwrite: false)
    XCTAssertEqual(ScreenshotMarker.read(at: created), ScreenshotMarker.value)

    let replaced = folder.appendingPathComponent("existing.png")
    try AutomationTestImages.png(width: 10, height: 10).write(to: replaced)
    XCTAssertNil(ScreenshotMarker.read(at: replaced))
    try SaveToFolderStepHandler.copy(working, to: replaced, overwrite: true)
    XCTAssertEqual(ScreenshotMarker.read(at: replaced), ScreenshotMarker.value)
  }
}
