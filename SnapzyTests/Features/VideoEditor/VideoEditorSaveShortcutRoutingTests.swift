//
//  VideoEditorSaveShortcutRoutingTests.swift
//  SnapzyTests
//
//  ⌘S has one meaning per window: captures / plain videos / GIFs commit the edit (Save or
//  Convert, as before projects existed); a window that belongs to a `.snapzy` project saves
//  the project. Promoting a capture with Save Project switches the window over.
//

import AppKit
import ImageIO
@testable import Snapzy
import UniformTypeIdentifiers
import XCTest

@MainActor
final class VideoEditorSaveShortcutRoutingTests: XCTestCase {
  private var tempDir: URL!

  override func setUpWithError() throws {
    tempDir = FileManager.default.temporaryDirectory
      .appendingPathComponent("SaveShortcutRoutingTests_\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
  }

  override func tearDownWithError() throws {
    VideoEditorManager.shared.closeAll()
    if let tempDir {
      try? FileManager.default.removeItem(at: tempDir)
    }
  }

  func testCaptureWindowCommitsEdit_untilPromotedToProject() async throws {
    let video = try await VideoEditorProjectMediaFixtures.makeVideo(in: tempDir, name: "capture.mov", seconds: 2)
    let controller = VideoEditorWindowController(url: video)
    defer { controller.window?.close() }
    let state = try XCTUnwrap(controller.editorState)
    await state.loadMetadata()

    XCTAssertEqual(controller.saveShortcutAction, .commitEdit)
    XCTAssertFalse(controller.projectContext.hasProjectPackage)

    let pkg = tempDir.appendingPathComponent("Promoted.snapzy", isDirectory: true)
    _ = try controller.performSaveProjectPackageSync(to: pkg)

    XCTAssertEqual(controller.saveShortcutAction, .saveProject)
    XCTAssertTrue(controller.projectContext.hasProjectPackage, "Bottom bar switches to Export… once promoted")
  }

  func testProjectWindowSavesProject() async throws {
    let video = try await VideoEditorProjectMediaFixtures.makeVideo(in: tempDir, name: "source.mov", seconds: 2)
    let authoring = VideoEditorState(url: video)
    addTeardownBlock { @MainActor in authoring.cancelPendingPerformanceWork() }
    await authoring.loadMetadata()
    let pkg = tempDir.appendingPathComponent("Opened.snapzy", isDirectory: true)
    _ = try SnapzyProjectPackage.save(state: authoring, to: pkg)

    let controller = VideoEditorWindowController(project: try SnapzyProjectPackage.load(from: pkg))
    defer { controller.window?.close() }
    XCTAssertEqual(controller.saveShortcutAction, .saveProject)
  }

  func testGIFWindowAlwaysCommitsEdit() throws {
    let gif = try makeGIF(named: "anim.gif")
    let controller = VideoEditorWindowController(url: gif)
    defer { controller.window?.close() }
    XCTAssertEqual(controller.saveShortcutAction, .commitEdit)
  }

  func testRegularFolderEndingInSnapzy_isNotTreatedAsProjectPackage() async throws {
    // Legacy user folder whose name happens to end in `.snapzy` without a `manifest.json`.
    let legacyFolder = tempDir.appendingPathComponent("backup.snapzy", isDirectory: true)
    try FileManager.default.createDirectory(at: legacyFolder, withIntermediateDirectories: true)
    let siblingFile = legacyFolder.appendingPathComponent("important.txt")
    try Data("do-not-delete".utf8).write(to: siblingFile)
    let video = try await VideoEditorProjectMediaFixtures.makeVideo(in: legacyFolder, name: "clip.mov", seconds: 2)

    XCTAssertNil(SnapzyProjectPackage.enclosingProjectPackageURL(for: video))
    XCTAssertFalse(SnapzyProjectPackage.isInsideProjectPackage(video))

    let controller = VideoEditorWindowController(url: video, originalURL: video)
    defer { controller.window?.close() }
    let state = try XCTUnwrap(controller.editorState)
    await state.loadMetadata()

    XCTAssertNil(controller.projectPackageURL)
    XCTAssertFalse(controller.projectContext.hasProjectPackage)
    XCTAssertEqual(controller.saveShortcutAction, .commitEdit)
    XCTAssertEqual(controller.saveTarget, .destination)
    XCTAssertTrue(FileManager.default.fileExists(atPath: siblingFile.path))
  }

  func testDirectOpenOfInternalProjectMedia_neverAdoptsPackageOrAllowsInPlaceOverwrite() async throws {
    let sourceVideo = try await VideoEditorProjectMediaFixtures.makeVideo(in: tempDir, name: "source.mov", seconds: 3)
    let authoring = VideoEditorState(url: sourceVideo)
    addTeardownBlock { @MainActor in authoring.cancelPendingPerformanceWork() }
    await authoring.loadMetadata()
    _ = authoring.addZoom(at: 1.0)

    let pkg = tempDir.appendingPathComponent("Existing.snapzy", isDirectory: true)
    let saved = try SnapzyProjectPackage.save(state: authoring, to: pkg)
    let manifestBefore = try Data(contentsOf: pkg.appendingPathComponent("manifest.json"))
    let internalPrimaryURL = saved.sessionData.sourceSnapshotURL

    XCTAssertEqual(
      SnapzyProjectPackage.enclosingProjectPackageURL(for: internalPrimaryURL),
      pkg.standardizedFileURL
    )
    XCTAssertTrue(SnapzyProjectPackage.isInsideProjectPackage(internalPrimaryURL))

    // Simulates dragging `Existing.snapzy/Media/primary.mov` from Finder "Show Package Contents".
    let controller = VideoEditorWindowController(url: internalPrimaryURL, originalURL: internalPrimaryURL)
    defer { controller.window?.close() }
    let state = try XCTUnwrap(controller.editorState)
    await state.loadMetadata()

    XCTAssertNil(controller.projectPackageURL)
    XCTAssertFalse(controller.projectContext.hasProjectPackage)
    XCTAssertEqual(controller.saveShortcutAction, .commitEdit)
    XCTAssertEqual(
      controller.saveTarget,
      .copyOnly,
      "Direct open of media inside a real .snapzy package must export a copy instead of mutating Media/primary.*"
    )
    XCTAssertEqual(
      try Data(contentsOf: pkg.appendingPathComponent("manifest.json")),
      manifestBefore
    )
  }

  func testConcurrentEditsDuringAsyncSave_keepDirtyStateBackgroundAndUndoIntact() async throws {
    let video = try await VideoEditorProjectMediaFixtures.makeVideo(in: tempDir, name: "source.mov", seconds: 3)
    let bgA = try makePNG(named: "bgA.png", shade: 0.25)
    let bgB = try makePNG(named: "bgB.png", shade: 0.75)

    let authoring = VideoEditorState(url: video)
    addTeardownBlock { @MainActor in authoring.cancelPendingPerformanceWork() }
    await authoring.loadMetadata()
    authoring.backgroundStyle = .wallpaper(bgA)
    let pkg = tempDir.appendingPathComponent("AsyncEdit.snapzy", isDirectory: true)
    _ = try SnapzyProjectPackage.save(state: authoring, to: pkg)

    let controller = VideoEditorWindowController(project: try SnapzyProjectPackage.load(from: pkg))
    defer { controller.window?.close() }
    let state = try XCTUnwrap(controller.editorState)
    await state.loadMetadata()

    let zoom1 = state.addZoom(at: 0.5)
    XCTAssertTrue(state.hasUnsavedChanges)

    var zoom2: UUID?
    let saveFinished = expectation(description: "First async save completes")
    controller.projectPackageSaver = { editorState, existingSnapshotURL, existingPkgURL, destinationURL in
      let loaded = try await SnapzyProjectPackage.saveAsync(
        state: editorState,
        existingSourceSnapshotURL: existingSnapshotURL,
        existingPackageURL: existingPkgURL,
        to: destinationURL
      )
      // Simulate edits arriving on MainActor while the off-main package write was in flight.
      zoom2 = editorState.addZoom(at: 2.0)
      editorState.backgroundStyle = .wallpaper(bgB)
      return loaded
    }

    var firstSaveSucceeded = false
    controller.performSaveProjectPackage(to: pkg) { ok in
      firstSaveSucceeded = ok
      saveFinished.fulfill()
    }
    await fulfillment(of: [saveFinished], timeout: 10)

    XCTAssertTrue(firstSaveSucceeded)
    XCTAssertTrue(state.hasUnsavedChanges, "Edits made during async save must remain marked unsaved")
    XCTAssertFalse(controller.projectContext.showsJustSavedBadge)
    XCTAssertTrue(state.canUndo, "Undo stack must not be cleared when post-snapshot edits remain unsaved")
    XCTAssertEqual(state.backgroundStyle, .wallpaper(bgB), "Live background change must not be clobbered by saved bgA")
    XCTAssertTrue(state.zoomSegments.contains { $0.id == zoom1 })
    XCTAssertTrue(state.zoomSegments.contains { $0.id == zoom2 })

    // Disk package from the first save contains zoom1 only (proving zoom2 is truly unsaved).
    let diskAfterFirstSave = try SnapzyProjectPackage.load(from: pkg)
    XCTAssertEqual(diskAfterFirstSave.sessionData.zoomSegments.map(\.id), [zoom1])

    // Saving again without concurrent edits persists zoom2 + bgB and clears dirty state.
    controller.projectPackageSaver = { editorState, existingSnapshotURL, existingPkgURL, destinationURL in
      try await SnapzyProjectPackage.saveAsync(
        state: editorState,
        existingSourceSnapshotURL: existingSnapshotURL,
        existingPackageURL: existingPkgURL,
        to: destinationURL
      )
    }
    let secondSaveFinished = expectation(description: "Second async save completes")
    var secondSaveSucceeded = false
    controller.performSaveProjectPackage(to: pkg) { ok in
      secondSaveSucceeded = ok
      secondSaveFinished.fulfill()
    }
    await fulfillment(of: [secondSaveFinished], timeout: 10)

    XCTAssertTrue(secondSaveSucceeded)
    XCTAssertFalse(state.hasUnsavedChanges)
    XCTAssertTrue(controller.projectContext.showsJustSavedBadge)

    let diskAfterSecondSave = try SnapzyProjectPackage.load(from: pkg)
    XCTAssertEqual(Set(diskAfterSecondSave.sessionData.zoomSegments.map(\.id)), Set([zoom1, try XCTUnwrap(zoom2)]))
  }

  func testClosingWindowDuringAsyncSave_doesNotReRegisterClosedController() async throws {
    let video = try await VideoEditorProjectMediaFixtures.makeVideo(in: tempDir, name: "close_source.mov", seconds: 2)
    let authoring = VideoEditorState(url: video)
    addTeardownBlock { @MainActor in authoring.cancelPendingPerformanceWork() }
    await authoring.loadMetadata()
    let pkg = tempDir.appendingPathComponent("CloseDuringSave.snapzy", isDirectory: true)
    _ = try SnapzyProjectPackage.save(state: authoring, to: pkg)

    let controller = try XCTUnwrap(VideoEditorManager.shared.openProjectSync(at: pkg))
    let state = try XCTUnwrap(controller.editorState)
    await state.loadMetadata()

    let saveFinished = expectation(description: "Save callback fires after close")
    controller.projectPackageSaver = { editorState, existingSnapshotURL, existingPkgURL, destinationURL in
      let loaded = try await SnapzyProjectPackage.saveAsync(
        state: editorState,
        existingSourceSnapshotURL: existingSnapshotURL,
        existingPackageURL: existingPkgURL,
        to: destinationURL
      )
      controller.window?.close()
      return loaded
    }

    var saveResult = true
    controller.performSaveProjectPackage(to: pkg) { ok in
      saveResult = ok
      saveFinished.fulfill()
    }
    await fulfillment(of: [saveFinished], timeout: 10)

    XCTAssertFalse(saveResult)
    let probe = VideoEditorWindowController(url: video)
    defer { probe.window?.close() }
    XCTAssertFalse(
      VideoEditorManager.shared.isProjectOpenInAnotherWindow(pkg, excluding: probe),
      "Closed window must not be re-registered in VideoEditorManager when an in-flight save finishes"
    )
  }

  func testRenameUntouchedProject_keepsCleanDirtyStateAndRelocatesAllMediaURLs() async throws {
    let primary = try await VideoEditorProjectMediaFixtures.makeVideo(in: tempDir, name: "primary.mov", seconds: 2)
    let secondary = try await VideoEditorProjectMediaFixtures.makeVideo(in: tempDir, name: "secondary.mov", seconds: 1.5)
    let music = try VideoEditorProjectMediaFixtures.makeAudio(in: tempDir, name: "music.caf", seconds: 1)
    let bg = try makePNG(named: "wall.png", shade: 0.4)

    let authoring = VideoEditorState(url: primary)
    addTeardownBlock { @MainActor in authoring.cancelPendingPerformanceWork() }
    await authoring.loadMetadata()
    _ = await authoring.insertClip(url: secondary)
    _ = await authoring.addAudioClip(url: music)
    authoring.backgroundStyle = .wallpaper(bg)

    let pkgA = tempDir.appendingPathComponent("UntouchedA.snapzy", isDirectory: true)
    _ = try SnapzyProjectPackage.save(state: authoring, to: pkgA)

    let controller = try XCTUnwrap(VideoEditorManager.shared.openProjectSync(at: pkgA))
    let state = try XCTUnwrap(controller.editorState)
    await state.loadMetadata()
    XCTAssertFalse(state.hasUnsavedChanges)

    try controller.projectContext.onRenameProject?("UntouchedB")

    let expectedRoot = tempDir
      .appendingPathComponent("UntouchedB.snapzy", isDirectory: true)
      .standardizedFileURL
      .resolvingSymlinksInPath()
      .path
    XCTAssertFalse(state.hasUnsavedChanges, "Renaming an untouched project must not falsely flag unsaved changes")
    XCTAssertTrue(state.editingSourceURL.path.hasPrefix(expectedRoot))
    XCTAssertTrue(state.clips.compactMap(\.url).allSatisfy { $0.path.hasPrefix(expectedRoot) })
    XCTAssertTrue(state.audioClips.compactMap(\.fileURL).allSatisfy { $0.path.hasPrefix(expectedRoot) })
    if case .wallpaper(let bgURL) = state.backgroundStyle {
      XCTAssertTrue(bgURL.path.hasPrefix(expectedRoot))
    } else {
      XCTFail("Expected wallpaper background after rename")
    }
  }

  func testRenameDirtyProject_relocatesSplitClipsAndUndoStackToNewPackageURL() async throws {
    let primary = try await VideoEditorProjectMediaFixtures.makeVideo(in: tempDir, name: "primary.mov", seconds: 2)
    let secondary = try await VideoEditorProjectMediaFixtures.makeVideo(in: tempDir, name: "broll.mov", seconds: 2)
    let music = try VideoEditorProjectMediaFixtures.makeAudio(in: tempDir, name: "theme.caf", seconds: 1)
    let bg = try makePNG(named: "orig_bg.png", shade: 0.3)

    let authoring = VideoEditorState(url: primary)
    addTeardownBlock { @MainActor in authoring.cancelPendingPerformanceWork() }
    await authoring.loadMetadata()
    _ = await authoring.insertClip(url: secondary)
    _ = await authoring.addAudioClip(url: music)
    authoring.backgroundStyle = .wallpaper(bg)

    let pkgA = tempDir.appendingPathComponent("DirtyA.snapzy", isDirectory: true)
    _ = try SnapzyProjectPackage.save(state: authoring, to: pkgA)

    let controller = try XCTUnwrap(VideoEditorManager.shared.openProjectSync(at: pkgA))
    let state = try XCTUnwrap(controller.editorState)
    await state.loadMetadata()

    let secondaryClipID = try XCTUnwrap(state.clips.first { $0.url != nil }?.id)
    let secondaryPlacement = try XCTUnwrap(state.playbackPlacements.first { $0.clip.id == secondaryClipID })
    let secondaryMidpoint = (secondaryPlacement.start + secondaryPlacement.end) / 2
    let audioClipID = try XCTUnwrap(state.audioClips.first { $0.fileURL != nil }?.id)

    // 1) Split the secondary clip (creates brand-new clip UUIDs not in manifest!), then delete audio & change bg.
    XCTAssertNotNil(state.splitClip(atTimeline: secondaryMidpoint))
    XCTAssertEqual(state.clips.compactMap(\.url).count, 2)
    state.deleteAudioClip(id: audioClipID)
    let frameSettings = VideoEditorFrameSettings(
      style: .gradient(.pinkOrange),
      padding: state.backgroundPadding,
      shadowIntensity: state.backgroundShadowIntensity,
      cornerRadius: state.backgroundCornerRadius,
      alignment: state.backgroundAlignment,
      aspectRatio: state.backgroundAspectRatio
    )
    state.setFrameSettings(frameSettings)
    XCTAssertTrue(state.hasUnsavedChanges)

    // 2) Rename DirtyA.snapzy -> DirtyB.snapzy BEFORE saving.
    try controller.projectContext.onRenameProject?("DirtyB")
    let pkgB = tempDir.appendingPathComponent("DirtyB.snapzy", isDirectory: true)
    let rootB = pkgB.standardizedFileURL.resolvingSymlinksInPath().path

    // Split secondary clips (new UUIDs) must already be relocated to DirtyB.snapzy.
    let liveFileURLs = state.clips.compactMap(\.url)
    XCTAssertEqual(liveFileURLs.count, 2)
    XCTAssertTrue(liveFileURLs.allSatisfy { $0.path.hasPrefix(rootB) && FileManager.default.fileExists(atPath: $0.path) })
    XCTAssertTrue(state.hasUnsavedChanges)

    // 3) Undo all 3 edits -> every restored URL (wallpaper, audio clip, original secondary clip) must point inside DirtyB.snapzy!
    state.undo() // restores wallpaper
    if case .wallpaper(let restoredBgURL) = state.backgroundStyle {
      XCTAssertTrue(restoredBgURL.path.hasPrefix(rootB))
      XCTAssertTrue(FileManager.default.fileExists(atPath: restoredBgURL.path))
    } else {
      XCTFail("Expected restored wallpaper background after undo")
    }

    state.undo() // restores deleted audio clip
    let restoredAudioURL = try XCTUnwrap(state.audioClips.first { $0.id == audioClipID }?.fileURL)
    XCTAssertTrue(restoredAudioURL.path.hasPrefix(rootB))
    XCTAssertTrue(FileManager.default.fileExists(atPath: restoredAudioURL.path))

    state.undo() // rejoins split secondary clip back to original ID
    let restoredClipURL = try XCTUnwrap(state.clips.first { $0.id == secondaryClipID }?.url)
    XCTAssertTrue(restoredClipURL.path.hasPrefix(rootB))
    XCTAssertTrue(FileManager.default.fileExists(atPath: restoredClipURL.path))
    XCTAssertFalse(state.hasUnsavedChanges, "Undoing all edits after rename must return cleanly to saved state")

    // 4) Redo & save DirtyB.snapzy succeeds with zero missing media errors.
    state.redo()
    let savedB = try controller.performSaveProjectPackageSync(to: pkgB)
    XCTAssertEqual(savedB.packageURL.standardizedFileURL, pkgB.standardizedFileURL)
  }

  func testRenameRollback_restoresOriginalPackagePathWhenReloadFails() async throws {
    let primary = try await VideoEditorProjectMediaFixtures.makeVideo(in: tempDir, name: "rollback.mov", seconds: 2)
    let authoring = VideoEditorState(url: primary)
    addTeardownBlock { @MainActor in authoring.cancelPendingPerformanceWork() }
    await authoring.loadMetadata()

    let oldPkg = tempDir.appendingPathComponent("BeforeRollback.snapzy", isDirectory: true)
    let failedNewPkg = tempDir.appendingPathComponent("AfterRollback.snapzy", isDirectory: true)
    _ = try SnapzyProjectPackage.save(state: authoring, to: oldPkg)

    let controller = try XCTUnwrap(VideoEditorManager.shared.openProjectSync(at: oldPkg))
    let state = try XCTUnwrap(controller.editorState)
    await state.loadMetadata()

    // Corrupt manifest.json after open so `moveItem` succeeds but `SnapzyProjectPackage.load` throws.
    try Data("not-valid-json".utf8).write(
      to: oldPkg.appendingPathComponent("manifest.json"),
      options: .atomic
    )

    XCTAssertThrowsError(try controller.projectContext.onRenameProject?("AfterRollback"))
    XCTAssertTrue(FileManager.default.fileExists(atPath: oldPkg.path), "Failed rename must move package back to old path")
    XCTAssertFalse(FileManager.default.fileExists(atPath: failedNewPkg.path))
    XCTAssertEqual(controller.projectPackageURL?.standardizedFileURL, oldPkg.standardizedFileURL)
  }

  private func makePNG(named name: String, shade: CGFloat) throws -> URL {
    let url = tempDir.appendingPathComponent(name)
    let destination = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil))
    let context = try XCTUnwrap(CGContext(
      data: nil,
      width: 16,
      height: 16,
      bitsPerComponent: 8,
      bytesPerRow: 0,
      space: CGColorSpaceCreateDeviceRGB(),
      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ))
    context.setFillColor(CGColor(gray: shade, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: 16, height: 16))
    CGImageDestinationAddImage(destination, try XCTUnwrap(context.makeImage()), nil)
    XCTAssertTrue(CGImageDestinationFinalize(destination))
    return url
  }

  private func makeGIF(named name: String) throws -> URL {
    let url = tempDir.appendingPathComponent(name)
    let destination = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, UTType.gif.identifier as CFString, 2, nil))
    let context = try XCTUnwrap(CGContext(
      data: nil,
      width: 16,
      height: 16,
      bitsPerComponent: 8,
      bytesPerRow: 0,
      space: CGColorSpaceCreateDeviceRGB(),
      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ))
    for shade in [0.2, 0.8] {
      context.setFillColor(CGColor(gray: shade, alpha: 1))
      context.fill(CGRect(x: 0, y: 0, width: 16, height: 16))
      CGImageDestinationAddImage(destination, try XCTUnwrap(context.makeImage()), nil)
    }
    XCTAssertTrue(CGImageDestinationFinalize(destination))
    return url
  }
}
