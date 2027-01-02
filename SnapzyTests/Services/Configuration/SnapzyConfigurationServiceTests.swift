//
//  SnapzyConfigurationServiceTests.swift
//  SnapzyTests
//
//  Tests for configuration file materialization.
//

import XCTest
@testable import Snapzy

@MainActor
final class SnapzyConfigurationServiceTests: XCTestCase {
  func testConfigFileURLAppendsConfigTomlToSelectedDirectory() {
    let directory = URL(fileURLWithPath: "/Users/example/.config/snapzy", isDirectory: true)

    let url = SnapzyConfigurationService.shared.configFileURL(inDirectory: directory)

    XCTAssertEqual(url.path, "/Users/example/.config/snapzy/config.toml")
  }

  func testSuggestedConfigDirectoryMatchingUsesCanonicalPath() {
    let expectedDirectory = SnapzyConfigurationPaths.suggestedConfigDirectoryURL

    XCTAssertTrue(SnapzyConfigurationService.shared.isSuggestedConfigDirectory(expectedDirectory))
    XCTAssertFalse(
      SnapzyConfigurationService.shared.isSuggestedConfigDirectory(
        expectedDirectory.deletingLastPathComponent()
      )
    )
  }

  func testSuggestedConfigParentDirectoryMatchingUsesCanonicalPath() {
    let expectedParentDirectory = SnapzyConfigurationPaths.suggestedConfigDirectoryURL
      .deletingLastPathComponent()

    XCTAssertTrue(SnapzyConfigurationService.shared.isSuggestedConfigParentDirectory(expectedParentDirectory))
    XCTAssertFalse(
      SnapzyConfigurationService.shared.isSuggestedConfigParentDirectory(
        expectedParentDirectory.appendingPathComponent("snapzy")
      )
    )
  }

  func testSuggestedConfigRootDirectoryMatchingUsesCanonicalPath() {
    let expectedRootDirectory = SnapzyConfigurationPaths.userHomeDirectory

    XCTAssertTrue(SnapzyConfigurationService.shared.isSuggestedConfigRootDirectory(expectedRootDirectory))
    XCTAssertFalse(
      SnapzyConfigurationService.shared.isSuggestedConfigRootDirectory(
        expectedRootDirectory.appendingPathComponent(".config", isDirectory: true)
      )
    )
  }

  func testEnsureConfigExistsCreatesParentDirectoryAndFile() throws {
    let homeDirectory = temporaryHomeDirectory()
    defer { try? FileManager.default.removeItem(at: homeDirectory) }
    let url = SnapzyConfigurationPaths.suggestedConfigURL(homeDirectory: homeDirectory)
    let manager = QuickAccessManager.shared
    let originalTwoFingerSwipe = manager.twoFingerSwipeToDismissEnabled
    manager.twoFingerSwipeToDismissEnabled = true
    defer { manager.twoFingerSwipeToDismissEnabled = originalTwoFingerSwipe }

    let returnedURL = try SnapzyConfigurationService.shared.ensureConfigExists(at: url)

    XCTAssertEqual(returnedURL.path, url.path)
    XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))

    let source = try String(contentsOf: url, encoding: .utf8)
    let document = try SimpleTOMLParser.parse(source)
    XCTAssertEqual(document.value(at: "schema_version")?.intValue, 1)
    XCTAssertEqual(document.value(at: "quick_access", "two_finger_swipe_to_dismiss")?.boolValue, true)
  }

  func testExportIncludesQuickAccessTwoFingerSwipeSetting() throws {
    let manager = QuickAccessManager.shared
    let original = manager.twoFingerSwipeToDismissEnabled
    manager.twoFingerSwipeToDismissEnabled = false
    defer { manager.twoFingerSwipeToDismissEnabled = original }

    let source = SnapzyConfigurationExporter.exportTOML(defaults: UserDefaultsFactory.make())
    let document = try SimpleTOMLParser.parse(source)

    XCTAssertEqual(document.value(at: "quick_access", "two_finger_swipe_to_dismiss")?.boolValue, false)
  }

  func testDefaultDocumentUsesDescriptiveShareLinks() throws {
    let document = try SimpleTOMLParser.parse(SnapzyConfigurationDefaultDocument.toml())

    XCTAssertEqual(document.value(at: "cloud", "share_link_style")?.stringValue, "descriptive")
  }

  func testExportIncludesShareLinkStyleForObjectStorageOnly() throws {
    let defaults = UserDefaultsFactory.make()
    defaults.set(CloudProviderType.cloudflareR2.rawValue, forKey: PreferencesKeys.cloudProviderType)
    defaults.set(CloudShareLinkStyle.short.rawValue, forKey: PreferencesKeys.cloudShareLinkStyle)

    let objectStorage = try SimpleTOMLParser.parse(SnapzyConfigurationExporter.exportTOML(defaults: defaults))
    XCTAssertEqual(objectStorage.value(at: "cloud", "share_link_style")?.stringValue, "short")

    defaults.set(CloudProviderType.googleDrive.rawValue, forKey: PreferencesKeys.cloudProviderType)
    let googleDrive = try SimpleTOMLParser.parse(SnapzyConfigurationExporter.exportTOML(defaults: defaults))
    XCTAssertNil(googleDrive.value(at: "cloud", "share_link_style"))
  }

  func testExportForImgbbKeepsAPIKeyOut() throws {
    let defaults = UserDefaultsFactory.make()
    defaults.set(CloudProviderType.imgbb.rawValue, forKey: PreferencesKeys.cloudProviderType)
    defaults.set(CloudExpireTime.day3.rawValue, forKey: PreferencesKeys.cloudExpireTime)

    let source = SnapzyConfigurationExporter.exportTOML(defaults: defaults)
    let document = try SimpleTOMLParser.parse(source)

    XCTAssertEqual(document.value(at: "cloud", "provider")?.stringValue, "imgbb")
    XCTAssertEqual(document.value(at: "cloud", "expire_time")?.stringValue, "3d")
    XCTAssertNil(document.value(at: "cloud", "share_link_style"))
    XCTAssertNil(document.value(at: "cloud", "bucket"))
    XCTAssertFalse(source.lowercased().contains("api_key"))
  }

  func testDefaultDocumentIncludesQuickAccessSoundSetting() throws {
    let document = try SimpleTOMLParser.parse(SnapzyConfigurationDefaultDocument.toml())

    XCTAssertEqual(document.value(at: "quick_access", "play_sounds")?.boolValue, true)
    XCTAssertEqual(
      document.value(at: "quick_access", "pin_zoom_mode")?.stringValue,
      QuickAccessPinZoomMode.defaultMode.rawValue
    )
  }

  func testDefaultDocumentIncludesMagnifierSettings() throws {
    let document = try SimpleTOMLParser.parse(SnapzyConfigurationDefaultDocument.toml())

    XCTAssertEqual(document.value(at: "capture", "screenshot", "show_magnifier_by_default")?.boolValue, false)
    XCTAssertEqual(document.value(at: "capture", "screenshot", "finish_markup_double_command")?.boolValue, false)
    XCTAssertEqual(document.value(at: "capture", "screenshot", "show_magnifier_color_panel")?.boolValue, true)
    XCTAssertEqual(
      document.value(at: "capture", "screenshot", "magnifier_size")?.stringValue,
      MagnifierSizeOption.defaultValue.rawValue
    )
  }

  func testExportIncludesMagnifierSize() throws {
    let defaults = UserDefaultsFactory.make()
    XCTAssertEqual(
      try SimpleTOMLParser.parse(SnapzyConfigurationExporter.exportTOML(defaults: defaults))
        .value(at: "capture", "screenshot", "magnifier_size")?.stringValue,
      "medium"
    )

    defaults.set(MagnifierSizeOption.small.rawValue, forKey: PreferencesKeys.screenshotMagnifierSize)
    let document = try SimpleTOMLParser.parse(SnapzyConfigurationExporter.exportTOML(defaults: defaults))

    XCTAssertEqual(document.value(at: "capture", "screenshot", "magnifier_size")?.stringValue, "small")
  }

  func testExportIncludesQuickAccessSoundSetting() throws {
    let defaults = UserDefaultsFactory.make()
    defaults.set(false, forKey: PreferencesKeys.quickAccessPlaySounds)

    let source = SnapzyConfigurationExporter.exportTOML(defaults: defaults)
    let document = try SimpleTOMLParser.parse(source)

    XCTAssertEqual(document.value(at: "quick_access", "play_sounds")?.boolValue, false)
  }

  func testDefaultDocumentIncludesQuickAccessOpenInFinderSetting() throws {
    let document = try SimpleTOMLParser.parse(SnapzyConfigurationDefaultDocument.toml())

    XCTAssertEqual(document.value(at: "quick_access", "open_in_finder_after_save")?.boolValue, true)
  }

  func testExportIncludesQuickAccessOpenInFinderSetting() throws {
    let defaults = UserDefaultsFactory.make()
    defaults.set(false, forKey: PreferencesKeys.quickAccessOpenInFinderAfterSave)

    let source = SnapzyConfigurationExporter.exportTOML(defaults: defaults)
    let document = try SimpleTOMLParser.parse(source)

    XCTAssertEqual(document.value(at: "quick_access", "open_in_finder_after_save")?.boolValue, false)
  }

  func testEnsureConfigExistsDoesNotOverwriteExistingFile() throws {
    let homeDirectory = temporaryHomeDirectory()
    defer { try? FileManager.default.removeItem(at: homeDirectory) }
    let url = SnapzyConfigurationPaths.suggestedConfigURL(homeDirectory: homeDirectory)
    let existingSource = """
    schema_version = 1

    [general]
    language = "system"
    """

    try FileManager.default.createDirectory(
      at: url.deletingLastPathComponent(),
      withIntermediateDirectories: true
    )
    try existingSource.write(to: url, atomically: true, encoding: .utf8)

    try SnapzyConfigurationService.shared.ensureConfigExists(at: url)

    XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), existingSource)
  }

  func testImportBackupReplacingManagedConfigWritesSelectedTomlToManagedFile() throws {
    let directory = temporaryHomeDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let backupURL = directory.appendingPathComponent("backup.toml")
    let managedURL = directory
      .appendingPathComponent(".config", isDirectory: true)
      .appendingPathComponent("snapzy", isDirectory: true)
      .appendingPathComponent("config.toml")
    let source = "schema_version = 1\n"

    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    try source.write(to: backupURL, atomically: true, encoding: .utf8)

    let result = try SnapzyConfigurationService.shared.importBackupReplacingManagedConfig(
      from: backupURL,
      managedConfigURL: managedURL
    )

    XCTAssertFalse(result.hasErrors)
    XCTAssertEqual(try String(contentsOf: managedURL, encoding: .utf8), source)
  }

  func testImportBackupReplacingManagedConfigDoesNotOverwriteWhenInvalid() throws {
    let directory = temporaryHomeDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let backupURL = directory.appendingPathComponent("invalid.toml")
    let managedURL = directory
      .appendingPathComponent(".config", isDirectory: true)
      .appendingPathComponent("snapzy", isDirectory: true)
      .appendingPathComponent("config.toml")
    let existingSource = "schema_version = 1\n"
    let invalidSource = """
    schema_version = 99

    [capture.screenshot]
    format = "webp"
    """

    try FileManager.default.createDirectory(at: managedURL.deletingLastPathComponent(), withIntermediateDirectories: true)
    try existingSource.write(to: managedURL, atomically: true, encoding: .utf8)
    try invalidSource.write(to: backupURL, atomically: true, encoding: .utf8)

    let result = try SnapzyConfigurationService.shared.importBackupReplacingManagedConfig(
      from: backupURL,
      managedConfigURL: managedURL
    )

    XCTAssertTrue(result.hasErrors)
    XCTAssertEqual(try String(contentsOf: managedURL, encoding: .utf8), existingSource)
  }

  func testSyncDecisionAlreadyCurrentWhenSourcesMatch() {
    let defaults = UserDefaultsFactory.make()
    let source = "schema_version = 1\n"

    let decision = SnapzyConfigurationService.syncDecision(
      fileSource: source,
      currentSource: source,
      defaults: defaults
    )

    XCTAssertEqual(decision, .alreadyCurrent)
  }

  func testSyncDecisionAutoSyncsWhenFileMatchesLastAppliedSignature() {
    let defaults = UserDefaultsFactory.make()
    let fileSource = "schema_version = 1\n"
    let currentSource = "schema_version = 1\n\n[general]\nplay_sounds = false\n"
    SnapzyConfigurationAutoImporter.markCurrentFileApplied(fileSource, defaults: defaults)

    let decision = SnapzyConfigurationService.syncDecision(
      fileSource: fileSource,
      currentSource: currentSource,
      defaults: defaults
    )

    XCTAssertEqual(decision, .syncAutomatically)
  }

  func testSyncDecisionAsksBeforeReplacingExternallyChangedFile() {
    let defaults = UserDefaultsFactory.make()
    let fileSource = "schema_version = 1\n\n[general]\nplay_sounds = true\n"
    let currentSource = "schema_version = 1\n\n[general]\nplay_sounds = false\n"

    let decision = SnapzyConfigurationService.syncDecision(
      fileSource: fileSource,
      currentSource: currentSource,
      defaults: defaults
    )

    XCTAssertEqual(decision, .askBeforeReplacing)
  }

  func testPrepareManagedConfigForOpeningCreatesMissingFileFromCurrentSettings() throws {
    try withRestoredLastAppliedSignature {
      let directory = temporaryHomeDirectory()
      defer { try? FileManager.default.removeItem(at: directory) }
      let managedURL = directory.appendingPathComponent("config.toml")

      let result = try SnapzyConfigurationService.shared.prepareManagedConfigForOpening(at: managedURL)

      XCTAssertEqual(result.status, .synced)
      XCTAssertTrue(FileManager.default.fileExists(atPath: managedURL.path))
      let source = try String(contentsOf: managedURL, encoding: .utf8)
      XCTAssertTrue(SnapzyConfigurationAutoImporter.isCurrentFileApplied(source))
    }
  }

  func testPrepareManagedConfigForOpeningAutoSyncsStaleAppOwnedFile() throws {
    try withRestoredLastAppliedSignature {
      let directory = temporaryHomeDirectory()
      defer { try? FileManager.default.removeItem(at: directory) }
      let managedURL = directory.appendingPathComponent("config.toml")
      let staleSource = "schema_version = 1\n"

      try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
      try staleSource.write(to: managedURL, atomically: true, encoding: .utf8)
      SnapzyConfigurationAutoImporter.markCurrentFileApplied(staleSource)

      let result = try SnapzyConfigurationService.shared.prepareManagedConfigForOpening(at: managedURL)
      let syncedSource = try String(contentsOf: managedURL, encoding: .utf8)

      XCTAssertEqual(result.status, .synced)
      XCTAssertNotEqual(syncedSource, staleSource)
      XCTAssertTrue(SnapzyConfigurationAutoImporter.isCurrentFileApplied(syncedSource))
    }
  }

  func testPrepareManagedConfigForOpeningDoesNotOverwriteExternalChangesWithoutConfirmation() throws {
    try withRestoredLastAppliedSignature {
      let directory = temporaryHomeDirectory()
      defer { try? FileManager.default.removeItem(at: directory) }
      let managedURL = directory.appendingPathComponent("config.toml")
      let externalSource = "schema_version = 1\n\n[general]\nplay_sounds = false\n"

      try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
      try externalSource.write(to: managedURL, atomically: true, encoding: .utf8)

      let result = try SnapzyConfigurationService.shared.prepareManagedConfigForOpening(at: managedURL)

      XCTAssertEqual(result.status, .needsConfirmation)
      XCTAssertEqual(try String(contentsOf: managedURL, encoding: .utf8), externalSource)
    }
  }

  func testSyncManagedConfigToCurrentSettingsOverwritesAfterConfirmation() throws {
    try withRestoredLastAppliedSignature {
      let directory = temporaryHomeDirectory()
      defer { try? FileManager.default.removeItem(at: directory) }
      let managedURL = directory.appendingPathComponent("config.toml")
      let externalSource = "schema_version = 1\n\n[general]\nplay_sounds = false\n"

      try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
      try externalSource.write(to: managedURL, atomically: true, encoding: .utf8)

      try SnapzyConfigurationService.shared.syncManagedConfigToCurrentSettings(at: managedURL)
      let syncedSource = try String(contentsOf: managedURL, encoding: .utf8)

      XCTAssertNotEqual(syncedSource, externalSource)
      XCTAssertTrue(SnapzyConfigurationAutoImporter.isCurrentFileApplied(syncedSource))
    }
  }

  func testSyncManagedConfigToCurrentSettingsIfUnchangedOverwritesApprovedFile() throws {
    try withRestoredLastAppliedSignature {
      let directory = temporaryHomeDirectory()
      defer { try? FileManager.default.removeItem(at: directory) }
      let managedURL = directory.appendingPathComponent("config.toml")
      let externalSource = "schema_version = 1\n\n[general]\nplay_sounds = false\n"

      try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
      try externalSource.write(to: managedURL, atomically: true, encoding: .utf8)

      let result = try SnapzyConfigurationService.shared.prepareManagedConfigForOpening(at: managedURL)
      try SnapzyConfigurationService.shared.syncManagedConfigToCurrentSettingsIfUnchanged(
        at: managedURL,
        expectedFileSignature: result.observedFileSignature
      )

      let syncedSource = try String(contentsOf: managedURL, encoding: .utf8)
      XCTAssertNotEqual(syncedSource, externalSource)
      XCTAssertTrue(SnapzyConfigurationAutoImporter.isCurrentFileApplied(syncedSource))
    }
  }

  func testSyncManagedConfigToCurrentSettingsIfUnchangedDoesNotOverwriteChangedFile() throws {
    try withRestoredLastAppliedSignature {
      let directory = temporaryHomeDirectory()
      defer { try? FileManager.default.removeItem(at: directory) }
      let managedURL = directory.appendingPathComponent("config.toml")
      let approvedSource = "schema_version = 1\n\n[general]\nplay_sounds = false\n"
      let changedSource = "schema_version = 1\n\n[general]\nplay_sounds = true\n"

      try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
      try approvedSource.write(to: managedURL, atomically: true, encoding: .utf8)

      let result = try SnapzyConfigurationService.shared.prepareManagedConfigForOpening(at: managedURL)
      try changedSource.write(to: managedURL, atomically: true, encoding: .utf8)

      XCTAssertThrowsError(
        try SnapzyConfigurationService.shared.syncManagedConfigToCurrentSettingsIfUnchanged(
          at: managedURL,
          expectedFileSignature: result.observedFileSignature
        )
      ) { error in
        XCTAssertTrue(error is SnapzyConfigurationSyncError)
      }
      XCTAssertEqual(try String(contentsOf: managedURL, encoding: .utf8), changedSource)
    }
  }

  func testExportIncludesNewConfigurationFields() throws {
    let defaults = UserDefaultsFactory.make()
    defaults.set(false, forKey: PreferencesKeys.showMenuBarIcon)
    defaults.set(true, forKey: PreferencesKeys.screenshotFreezeArea)
    defaults.set(false, forKey: PreferencesKeys.screenshotShowSelectionAreaOverlay)
    defaults.set(true, forKey: PreferencesKeys.captureMarkupDoubleCommand)
    defaults.set(true, forKey: PreferencesKeys.screenshotReverseMagnifierZoomDirection)
    defaults.set(true, forKey: PreferencesKeys.screenshotShowMagnifierByDefault)
    defaults.set(false, forKey: PreferencesKeys.captureIncludeWindowShadow)
    defaults.set(0.65, forKey: PreferencesKeys.videoEditorZoomTransitionDuration)
    defaults.set(false, forKey: PreferencesKeys.annotateCombineSaveAsEdit)
    defaults.set(AnnotationToolType.arrow.rawValue, forKey: PreferencesKeys.annotateDefaultTool)
    defaults.set(true, forKey: PreferencesKeys.annotateRememberLastTool)

    let manager = QuickAccessManager.shared
    let originalHide = manager.hideCardWhenWindowOpen
    let originalStyle = manager.animationStyle
    let originalLeftAction = QuickAccessSwipeActionStore.shared.swipeLeftAction
    let originalRightAction = QuickAccessSwipeActionStore.shared.swipeRightAction
    let originalTrackpadMode = QuickAccessTrackpadSwipeModeStore.shared.mode
    let pinZoomModeStore = QuickAccessPinZoomModeStore.shared
    let originalPinZoomMode = pinZoomModeStore.mode

    manager.hideCardWhenWindowOpen = false
    manager.animationStyle = .scale
    QuickAccessSwipeActionStore.shared.setAction(.left, action: .pinToScreen)
    QuickAccessSwipeActionStore.shared.setAction(.right, action: nil)
    QuickAccessTrackpadSwipeModeStore.shared.setMode(.natural)
    pinZoomModeStore.setMode(.windowFollowsImage)

    defer {
      manager.hideCardWhenWindowOpen = originalHide
      manager.animationStyle = originalStyle
      QuickAccessSwipeActionStore.shared.setAction(.left, action: originalLeftAction)
      QuickAccessSwipeActionStore.shared.setAction(.right, action: originalRightAction)
      QuickAccessTrackpadSwipeModeStore.shared.setMode(originalTrackpadMode)
      pinZoomModeStore.setMode(originalPinZoomMode)
    }

    let source = SnapzyConfigurationExporter.exportTOML(defaults: defaults)
    let document = try SimpleTOMLParser.parse(source)

    XCTAssertEqual(document.value(at: "general", "show_menu_bar_icon")?.boolValue, false)
    XCTAssertEqual(document.value(at: "capture", "screenshot", "freeze_area")?.boolValue, true)
    XCTAssertEqual(document.value(at: "capture", "screenshot", "show_selection_area_overlay")?.boolValue, false)
    XCTAssertEqual(document.value(at: "capture", "screenshot", "finish_markup_double_command")?.boolValue, true)
    XCTAssertEqual(document.value(at: "capture", "screenshot", "reverse_magnifier_zoom_direction")?.boolValue, true)
    XCTAssertEqual(document.value(at: "capture", "screenshot", "show_magnifier_by_default")?.boolValue, true)
    XCTAssertEqual(document.value(at: "capture", "screenshot", "include_window_shadow")?.boolValue, false)
    XCTAssertEqual(document.value(at: "recording", "video_editor_zoom_transition_duration")?.doubleValue, 0.65)
    XCTAssertEqual(document.value(at: "annotate", "combine_save_as_edit")?.boolValue, false)
    XCTAssertEqual(document.value(at: "annotate", "default_tool")?.stringValue, "arrow")
    XCTAssertEqual(document.value(at: "annotate", "remember_last_tool")?.boolValue, true)
    XCTAssertEqual(document.value(at: "quick_access", "trackpad_swipe_mode")?.stringValue, "natural")
    XCTAssertEqual(
      document.value(at: "quick_access", "pin_zoom_mode")?.stringValue,
      QuickAccessPinZoomMode.windowFollowsImage.rawValue
    )
    XCTAssertEqual(document.value(at: "quick_access", "swipe_left_action")?.stringValue, "pinToScreen")
    XCTAssertEqual(document.value(at: "quick_access", "swipe_right_action")?.stringValue, "none")
    XCTAssertEqual(document.value(at: "quick_access", "hide_card_when_window_open")?.boolValue, false)
    XCTAssertEqual(document.value(at: "quick_access", "animation_style")?.stringValue, "scale")
  }

  func testConfigWritesPreserveRelativeSymlinkAndPermissions() throws {
    try withRestoredLastAppliedSignature {
      let root = temporaryHomeDirectory()
      defer { try? FileManager.default.removeItem(at: root) }

      let targetURL = root.appendingPathComponent("dotfiles/snapzy/.config/snapzy/config.toml")
      let symlinkURL = root.appendingPathComponent("home/.config/snapzy/config.toml")
      let relativeDest = "../../../dotfiles/snapzy/.config/snapzy/config.toml"
      let staleSource = "schema_version = 1\n"

      try FileManager.default.createDirectory(at: targetURL.deletingLastPathComponent(), withIntermediateDirectories: true)
      try FileManager.default.createDirectory(at: symlinkURL.deletingLastPathComponent(), withIntermediateDirectories: true)
      try staleSource.write(to: targetURL, atomically: true, encoding: .utf8)
      try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: targetURL.path)
      try FileManager.default.createSymbolicLink(atPath: symlinkURL.path, withDestinationPath: relativeDest)
      SnapzyConfigurationAutoImporter.markCurrentFileApplied(staleSource)

      let syncResult = try SnapzyConfigurationService.shared.syncManagedConfigIfSafe(at: symlinkURL)
      XCTAssertEqual(syncResult.status, .synced)
      XCTAssertEqual(syncResult.fileURL.path, symlinkURL.path)
      XCTAssertTrue(isSymbolicLink(at: symlinkURL))
      XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath: symlinkURL.path), relativeDest)
      XCTAssertNotEqual(try String(contentsOf: targetURL, encoding: .utf8), staleSource)
      XCTAssertEqual(
        try FileManager.default.attributesOfItem(atPath: targetURL.path)[.posixPermissions] as? Int,
        0o600
      )

      let replacedURL = try SnapzyConfigurationService.shared.replaceManagedConfig(with: staleSource, at: symlinkURL)
      XCTAssertEqual(replacedURL.path, symlinkURL.path)
      XCTAssertTrue(isSymbolicLink(at: symlinkURL))
      XCTAssertEqual(try String(contentsOf: targetURL, encoding: .utf8), staleSource)
    }
  }

  func testFileWriterHandlesDanglingAndCyclicSymlinksWithoutClobbering() throws {
    let root = temporaryHomeDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)

    // Dangling symlink with existing parent materializes the target and keeps the link.
    let existingDir = root.appendingPathComponent("dotfiles", isDirectory: true)
    let materializedTarget = existingDir.appendingPathComponent("config.toml")
    let danglingLink = root.appendingPathComponent("dangling-ok.toml")
    try FileManager.default.createDirectory(at: existingDir, withIntermediateDirectories: true)
    try FileManager.default.createSymbolicLink(at: danglingLink, withDestinationURL: materializedTarget)

    let returnedURL = try SnapzyConfigurationService.shared.ensureConfigExists(at: danglingLink)
    XCTAssertEqual(returnedURL.path, danglingLink.path)
    XCTAssertTrue(isSymbolicLink(at: danglingLink))
    XCTAssertTrue(FileManager.default.fileExists(atPath: materializedTarget.path))

    // Dangling symlink with missing parent fails without clobbering link or creating dirs.
    let missingDir = root.appendingPathComponent("missing/dotfiles", isDirectory: true)
    let brokenLink = root.appendingPathComponent("dangling-broken.toml")
    try FileManager.default.createSymbolicLink(at: brokenLink, withDestinationURL: missingDir.appendingPathComponent("config.toml"))
    XCTAssertThrowsError(try SnapzyConfigurationFileWriter.write("schema_version = 1\n", to: brokenLink)) { error in
      XCTAssertEqual((error as? POSIXError)?.code, .ENOENT)
    }
    XCTAssertTrue(isSymbolicLink(at: brokenLink))
    XCTAssertFalse(FileManager.default.fileExists(atPath: missingDir.path))

    // Symlink loop throws ELOOP and directory symlink throws EISDIR without clobbering.
    let loopA = root.appendingPathComponent("loop-a.toml")
    let loopB = root.appendingPathComponent("loop-b.toml")
    try FileManager.default.createSymbolicLink(at: loopA, withDestinationURL: loopB)
    try FileManager.default.createSymbolicLink(at: loopB, withDestinationURL: loopA)
    XCTAssertThrowsError(try SnapzyConfigurationFileWriter.write("schema_version = 1\n", to: loopA)) { error in
      XCTAssertEqual((error as? POSIXError)?.code, .ELOOP)
    }
    XCTAssertTrue(isSymbolicLink(at: loopA))

    let dirLink = root.appendingPathComponent("dir-link.toml")
    try FileManager.default.createSymbolicLink(at: dirLink, withDestinationURL: existingDir)
    XCTAssertThrowsError(try SnapzyConfigurationFileWriter.write("schema_version = 1\n", to: dirLink)) { error in
      XCTAssertEqual((error as? POSIXError)?.code, .EISDIR)
    }
    XCTAssertTrue(isSymbolicLink(at: dirLink))

    // Relative `..` across an intermediate symlink resolves per POSIX semantics, not lexically.
    let nestedDir = existingDir.appendingPathComponent("nested", isDirectory: true)
    let subDirLink = root.appendingPathComponent("sub")
    let parentTraversalLink = root.appendingPathComponent("via-sub.toml")
    try FileManager.default.createDirectory(at: nestedDir, withIntermediateDirectories: true)
    try FileManager.default.createSymbolicLink(at: subDirLink, withDestinationURL: nestedDir)
    try FileManager.default.createSymbolicLink(atPath: parentTraversalLink.path, withDestinationPath: "sub/../config.toml")
    try SnapzyConfigurationFileWriter.write("schema_version = 1\n", to: parentTraversalLink)
    XCTAssertTrue(isSymbolicLink(at: parentTraversalLink))
    XCTAssertEqual(try String(contentsOf: materializedTarget, encoding: .utf8), "schema_version = 1\n")
  }

  func testFileWriterPreservesSymlinkOnReadOnlyTarget() throws {
    let root = temporaryHomeDirectory()
    let storeDir = root.appendingPathComponent("store", isDirectory: true)
    defer {
      try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: storeDir.path)
      try? FileManager.default.removeItem(at: root)
    }

    let targetURL = storeDir.appendingPathComponent("config.toml")
    let symlinkURL = root.appendingPathComponent("config.toml")
    try FileManager.default.createDirectory(at: storeDir, withIntermediateDirectories: true)
    try "schema_version = 1\n".write(to: targetURL, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o444], ofItemAtPath: targetURL.path)
    try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: storeDir.path)
    try FileManager.default.createSymbolicLink(at: symlinkURL, withDestinationURL: targetURL)

    XCTAssertThrowsError(try SnapzyConfigurationFileWriter.write("schema_version = 1\n[general]\n", to: symlinkURL))
    XCTAssertTrue(isSymbolicLink(at: symlinkURL))
    XCTAssertEqual(try String(contentsOf: targetURL, encoding: .utf8), "schema_version = 1\n")
  }

  /// Regression: restore-defaults TOML must include Smart Element's default shortcut (`⌥⇧4`)
  /// instead of writing an empty key that wipes the binding.
  func testDefaultDocumentIncludesSmartElementShortcut() throws {
    let document = try SimpleTOMLParser.parse(SnapzyConfigurationDefaultDocument.toml())
    XCTAssertEqual(
      document.value(at: "shortcuts", "global", "smart_element", "key")?.stringValue,
      SnapzyConfigurationShortcutCodec.exportKey(.defaultSmartElement)
    )
    XCTAssertEqual(
      document.value(at: "shortcuts", "global", "smart_element", "modifiers")?.stringArrayValue,
      SnapzyConfigurationShortcutCodec.exportModifiers(.defaultSmartElement)
    )
  }

  /// Restore defaults leaves a setting untouched when its key is missing, so the
  /// default document must cover every key the exporter writes.
  func testDefaultDocumentCoversExportedAppSettings() throws {
    let exported = try SimpleTOMLParser.parse(
      SnapzyConfigurationExporter.exportTOML(defaults: UserDefaultsFactory.make())
    )
    let defaults = try SimpleTOMLParser.parse(SnapzyConfigurationDefaultDocument.toml())
    // Cloud is cleared by `CloudManager.clearConfiguration()`; automations are user content.
    let excluded = ["cloud.", "automations"]
    let missing = leafPaths(.table(exported.root)).subtracting(leafPaths(.table(defaults.root)))
      .filter { path in !excluded.contains { path.hasPrefix($0) } }

    XCTAssertEqual(missing.sorted(), [])
  }

  private func leafPaths(_ value: SimpleTOMLValue, prefix: String = "") -> Set<String> {
    guard case .table(let table) = value else { return [prefix] }
    return table.reduce(into: []) { paths, entry in
      paths.formUnion(leafPaths(entry.value, prefix: prefix.isEmpty ? entry.key : "\(prefix).\(entry.key)"))
    }
  }

  func testImportingDefaultDocumentResetsMenuBarAndAppSettings() {
    restoreMenuBarCustomizationAfterTest()
    let store = MenuBarCustomizationStore.shared
    store.applyConfiguration(
      order: store.itemOrder.reversed(), hiddenItems: [.openHistory], iconStyle: .cameraFill, showItemIcons: true
    )
    let defaults = UserDefaultsFactory.make()
    defaults.set(false, forKey: PreferencesKeys.useLiquidGlass)
    defaults.set(false, forKey: PreferencesKeys.recordingDimNonSelectedArea)
    defaults.set("beta", forKey: PreferencesKeys.updateChannel)

    let result = SnapzyConfigurationImporter.importTOML(SnapzyConfigurationDefaultDocument.toml(), defaults: defaults)

    XCTAssertFalse(result.hasErrors)
    XCTAssertEqual(store.itemOrder, MenuBarItemKind.allCases.filter(\.isCustomizable))
    XCTAssertEqual(store.hiddenItems, [])
    XCTAssertEqual(store.iconStyle, .default)
    XCTAssertFalse(store.showItemIcons)
    XCTAssertTrue(defaults.bool(forKey: PreferencesKeys.useLiquidGlass))
    XCTAssertTrue(defaults.bool(forKey: PreferencesKeys.recordingDimNonSelectedArea))
    XCTAssertEqual(defaults.string(forKey: PreferencesKeys.updateChannel), UpdateChannel.stable.rawValue)
  }

  private func isSymbolicLink(at url: URL) -> Bool {
    (try? FileManager.default.attributesOfItem(atPath: url.path)[.type] as? FileAttributeType) == .typeSymbolicLink
  }

  private func temporaryHomeDirectory() -> URL {
    FileManager.default.temporaryDirectory
      .appendingPathComponent("snapzy-config-service-\(UUID().uuidString)", isDirectory: true)
  }

  private func withRestoredLastAppliedSignature(_ body: () throws -> Void) rethrows {
    let defaults = UserDefaults.standard
    let key = PreferencesKeys.configurationLastAppliedSignature
    let previousValue = defaults.object(forKey: key)
    defer {
      if let previousValue {
        defaults.set(previousValue, forKey: key)
      } else {
        defaults.removeObject(forKey: key)
      }
    }
    try body()
  }
}
