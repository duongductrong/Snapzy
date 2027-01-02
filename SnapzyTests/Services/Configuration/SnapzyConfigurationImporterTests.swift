//
//  SnapzyConfigurationImporterTests.swift
//  SnapzyTests
//
//  Unit tests for TOML configuration import validation and application.
//

import XCTest
@testable import Snapzy

@MainActor
final class SnapzyConfigurationImporterTests: XCTestCase {
  func testSharedTemplateRoundTripsWithDisabledOverrideIntact() {
    let defaults = UserDefaultsFactory.make()
    defaults.set("Shared-{type}", forKey: PreferencesKeys.screenshotFileNameTemplate)
    defaults.set("Movies/{time}", forKey: PreferencesKeys.recordingFileNameTemplate)
    defaults.set(true, forKey: CaptureOutputKind.recording.utcKey)
    defaults.set(false, forKey: PreferencesKeys.separateRecordingFileName)
    let exported = SnapzyConfigurationExporter.exportTOML(defaults: defaults)
    let restored = UserDefaultsFactory.make()
    XCTAssertFalse(SnapzyConfigurationImporter.importTOML(exported, defaults: restored).hasErrors)
    XCTAssertFalse(CaptureOutputNaming.usesSeparateRecordingTemplate(defaults: restored))
    XCTAssertEqual(CaptureOutputNaming.resolvedTemplate(for: .recording, defaults: restored), "Shared-{type}")
    restored.set(true, forKey: PreferencesKeys.separateRecordingFileName)
    XCTAssertEqual(CaptureOutputNaming.resolvedTemplate(for: .recording, defaults: restored), "Movies/{time}")
    XCTAssertTrue(restored.bool(forKey: CaptureOutputKind.recording.utcKey))
  }

  func testLegacyTemplatesMigrateAndExplicitResetRestoresSharing() {
    let defaults = UserDefaultsFactory.make()
    let legacy = """
    [capture.naming]
    screenshot_template = "Shots/{date}"
    recording_template = "Movies/{time}"
    """
    defaults.set(false, forKey: PreferencesKeys.separateRecordingFileName)
    XCTAssertFalse(SnapzyConfigurationImporter.importTOML(legacy, defaults: defaults).hasErrors)
    XCTAssertTrue(CaptureOutputNaming.usesSeparateRecordingTemplate(defaults: defaults))
    let equal = legacy.replacingOccurrences(of: "Movies/{time}", with: "Shots/{date}")
    XCTAssertFalse(SnapzyConfigurationImporter.importTOML(equal, defaults: defaults).hasErrors)
    XCTAssertFalse(CaptureOutputNaming.usesSeparateRecordingTemplate(defaults: defaults))
    let invalid = legacy + "\nseparate_recording_template = \"bogus\""
    XCTAssertTrue(SnapzyConfigurationImporter.importTOML(invalid, defaults: defaults).hasErrors)
    XCTAssertEqual(defaults.string(forKey: PreferencesKeys.recordingFileNameTemplate), "Shots/{date}")
    defaults.set(true, forKey: PreferencesKeys.separateRecordingFileName)
    let document = SnapzyConfigurationDefaultDocument.toml()
    XCTAssertFalse(SnapzyConfigurationImporter.importTOML(document, defaults: defaults).hasErrors)
    XCTAssertFalse(CaptureOutputNaming.usesSeparateRecordingTemplate(defaults: defaults))
  }

  func testNamingOptionsRoundTripIndependentlyWithoutCounters() {
    let defaults = UserDefaultsFactory.make()
    let screenshot = CaptureOutputKind.screenshot
    let recording = CaptureOutputKind.recording
    defaults.set(true, forKey: screenshot.utcKey)
    defaults.set(true, forKey: recording.removeInvalidKey)
    defaults.set(123, forKey: screenshot.counterKey)
    let exported = SnapzyConfigurationExporter.exportTOML(defaults: defaults)
    let restored = UserDefaultsFactory.make()
    let result = SnapzyConfigurationImporter.importTOML(exported, defaults: restored)
    XCTAssertFalse(result.hasErrors)
    XCTAssertEqual(CaptureNamingOptions.stored(for: screenshot, in: restored), .init(useUTC: true))
    XCTAssertEqual(CaptureNamingOptions.stored(for: recording, in: restored), .init(removeInvalidCharacters: true))
    XCTAssertNil(restored.object(forKey: screenshot.counterKey))
    XCTAssertTrue(SnapzyConfigurationSyncCoordinator.syncBookkeepingDefaultsKeys.contains(screenshot.counterKey))
  }

  func testImportingDefaultDocumentResetsDelayedCaptureCountdown() {
    restoreMenuBarCustomizationAfterTest()
    let defaults = UserDefaultsFactory.make()
    defaults.set(10, forKey: PreferencesKeys.screenshotDelayedCaptureSeconds)

    let source = SnapzyConfigurationDefaultDocument.toml()
    let result = SnapzyConfigurationImporter.importTOML(source, defaults: defaults)

    XCTAssertFalse(result.hasErrors)
    XCTAssertEqual(defaults.integer(forKey: PreferencesKeys.screenshotDelayedCaptureSeconds), 3)
  }

  func testImportAppliesCaptureAndRecordingSettingsToProvidedDefaults() {
    let defaults = UserDefaultsFactory.make()
    let source = """
    schema_version = 1

    [capture.screenshot]
    format = "webp"
    show_cursor = true

    [recording]
    fps = 60
    """

    let result = SnapzyConfigurationImporter.importTOML(source, defaults: defaults)

    XCTAssertFalse(result.hasErrors)
    XCTAssertGreaterThanOrEqual(result.appliedChangeCount, 3)
    XCTAssertEqual(defaults.string(forKey: PreferencesKeys.screenshotFormat), "webp")
    XCTAssertEqual(defaults.object(forKey: PreferencesKeys.screenshotShowCursor) as? Bool, true)
    XCTAssertEqual(defaults.object(forKey: PreferencesKeys.recordingFPS) as? Int, 60)
  }

  func testImportAcceptsHEICAndAVIFScreenshotFormats() {
    for format in ["heic", "avif"] {
      let defaults = UserDefaultsFactory.make()
      let source = """
      schema_version = 1

      [capture.screenshot]
      format = "\(format)"
      """

      let result = SnapzyConfigurationImporter.importTOML(source, defaults: defaults)

      XCTAssertFalse(result.hasErrors, format)
      XCTAssertEqual(defaults.string(forKey: PreferencesKeys.screenshotFormat), format)
    }
  }

  func testImportRejectsUnknownScreenshotFormat() {
    let defaults = UserDefaultsFactory.make()
    let source = """
    schema_version = 1

    [capture.screenshot]
    format = "bmp"
    """

    let result = SnapzyConfigurationImporter.importTOML(source, defaults: defaults)

    XCTAssertTrue(result.hasErrors)
    XCTAssertNil(defaults.string(forKey: PreferencesKeys.screenshotFormat))
  }

  func testImportAppliesCloudShareLinkStyle() {
    let defaults = UserDefaultsFactory.make()
    let source = """
    schema_version = 1

    [cloud]
    share_link_style = "short"
    """

    let result = SnapzyConfigurationImporter.importTOML(source, defaults: defaults)

    XCTAssertFalse(result.hasErrors)
    XCTAssertEqual(CloudShareLinkStyle.stored(userDefaults: defaults), .short)
  }

  func testImportRejectsUnknownCloudShareLinkStyle() {
    let defaults = UserDefaultsFactory.make()
    let source = """
    schema_version = 1

    [cloud]
    share_link_style = "tiny"
    """

    let result = SnapzyConfigurationImporter.importTOML(source, defaults: defaults)

    XCTAssertTrue(result.hasErrors)
    XCTAssertNil(defaults.string(forKey: PreferencesKeys.cloudShareLinkStyle))
  }

  func testImportAppliesRecordingMaxResolution() {
    let defaults = UserDefaultsFactory.make()
    let source = """
    schema_version = 1

    [recording]
    max_resolution = "fhd1080"
    """

    let result = SnapzyConfigurationImporter.importTOML(source, defaults: defaults)

    XCTAssertFalse(result.hasErrors)
    XCTAssertEqual(defaults.string(forKey: PreferencesKeys.recordingMaxResolution), "fhd1080")
  }

  func testImportRejectsInvalidRecordingMaxResolution() {
    let defaults = UserDefaultsFactory.make()
    let source = """
    schema_version = 1

    [recording]
    max_resolution = "8k"
    """

    let result = SnapzyConfigurationImporter.importTOML(source, defaults: defaults)

    XCTAssertTrue(result.hasErrors)
    XCTAssertNil(defaults.string(forKey: PreferencesKeys.recordingMaxResolution))
  }

  func testImportAppliesMagnifierSize() {
    let defaults = UserDefaultsFactory.make()
    let source = """
    schema_version = 1

    [capture.screenshot]
    magnifier_size = "large"
    """

    let result = SnapzyConfigurationImporter.importTOML(source, defaults: defaults)

    XCTAssertFalse(result.hasErrors)
    XCTAssertEqual(defaults.string(forKey: PreferencesKeys.screenshotMagnifierSize), "large")
  }

  func testImportAppliesClipboardContent() {
    let defaults = UserDefaultsFactory.make()
    let source = """
    schema_version = 1

    [capture.screenshot]
    clipboard_content = "image_only"
    """

    let result = SnapzyConfigurationImporter.importTOML(source, defaults: defaults)

    XCTAssertFalse(result.hasErrors)
    XCTAssertEqual(ClipboardImageContentOption.current(defaults: defaults), .imageOnly)
  }

  func testImportRejectsInvalidClipboardContent() {
    let defaults = UserDefaultsFactory.make()
    let source = """
    schema_version = 1

    [capture.screenshot]
    clipboard_content = "file_only"
    """

    let result = SnapzyConfigurationImporter.importTOML(source, defaults: defaults)

    XCTAssertTrue(result.hasErrors)
    XCTAssertNil(defaults.string(forKey: PreferencesKeys.clipboardImageContent))
  }

  func testImportRejectsInvalidMagnifierSize() {
    let defaults = UserDefaultsFactory.make()
    let source = """
    schema_version = 1

    [capture.screenshot]
    magnifier_size = "huge"
    """

    let result = SnapzyConfigurationImporter.importTOML(source, defaults: defaults)

    XCTAssertTrue(result.hasErrors)
    XCTAssertNil(defaults.string(forKey: PreferencesKeys.screenshotMagnifierSize))
  }

  func testImportingDefaultDocumentResetsMagnifierSettings() {
    restoreMenuBarCustomizationAfterTest()
    let defaults = UserDefaultsFactory.make()
    defaults.set(true, forKey: PreferencesKeys.screenshotShowMagnifierByDefault)
    defaults.set(false, forKey: PreferencesKeys.screenshotShowMagnifierColorPanel)
    defaults.set(MagnifierSizeOption.large.rawValue, forKey: PreferencesKeys.screenshotMagnifierSize)

    let result = SnapzyConfigurationImporter.importTOML(SnapzyConfigurationDefaultDocument.toml(), defaults: defaults)

    XCTAssertFalse(result.hasErrors)
    XCTAssertEqual(defaults.object(forKey: PreferencesKeys.screenshotShowMagnifierByDefault) as? Bool, false)
    XCTAssertEqual(defaults.object(forKey: PreferencesKeys.screenshotShowMagnifierColorPanel) as? Bool, true)
    XCTAssertEqual(defaults.string(forKey: PreferencesKeys.screenshotMagnifierSize), "medium")
  }

  func testImportRejectsUnsupportedSchemaBeforeMutatingDefaults() {
    let defaults = UserDefaultsFactory.make()
    defaults.set("png", forKey: PreferencesKeys.screenshotFormat)
    let source = """
    schema_version = 99

    [capture.screenshot]
    format = "webp"
    """

    let result = SnapzyConfigurationImporter.importTOML(source, defaults: defaults)

    XCTAssertTrue(result.hasErrors)
    XCTAssertEqual(result.appliedChangeCount, 0)
    XCTAssertEqual(defaults.string(forKey: PreferencesKeys.screenshotFormat), "png")
  }

  func testImportRejectsInvalidEnumsBeforeApplyingAnyMutation() {
    let defaults = UserDefaultsFactory.make()
    defaults.set("png", forKey: PreferencesKeys.screenshotFormat)
    let source = """
    schema_version = 1

    [capture.screenshot]
    format = "bmp"
    show_cursor = true
    """

    let result = SnapzyConfigurationImporter.importTOML(source, defaults: defaults)

    XCTAssertTrue(result.hasErrors)
    XCTAssertEqual(result.appliedChangeCount, 0)
    XCTAssertEqual(defaults.string(forKey: PreferencesKeys.screenshotFormat), "png")
    XCTAssertNil(defaults.object(forKey: PreferencesKeys.screenshotShowCursor))
  }

  func testImportRejectsUnknownShortcutModifiers() {
    let defaults = UserDefaultsFactory.make()
    let source = """
    schema_version = 1

    [shortcuts.global.fullscreen]
    key = "3"
    modifiers = ["command", "hyper"]
    """

    let result = SnapzyConfigurationImporter.importTOML(source, defaults: defaults)

    XCTAssertTrue(result.hasErrors)
    XCTAssertEqual(result.appliedChangeCount, 0)
  }

  func testImportExpandsTildePathsAgainstUserHomeDirectory() {
    let defaults = UserDefaultsFactory.make()
    let source = """
    schema_version = 1

    [general]
    export_location = "~/Desktop"
    """

    let result = SnapzyConfigurationImporter.importTOML(source, defaults: defaults)

    XCTAssertFalse(result.hasErrors)
    XCTAssertTrue(result.issues.isEmpty)
    XCTAssertEqual(
      defaults.string(forKey: PreferencesKeys.exportLocation),
      SnapzyConfigurationPaths.expandedUserPath("~/Desktop")
    )
  }

  func testImportAppliesQuickAccessTwoFingerSwipeSetting() {
    let defaults = UserDefaultsFactory.make()
    let manager = QuickAccessManager.shared
    let original = manager.twoFingerSwipeToDismissEnabled
    manager.twoFingerSwipeToDismissEnabled = true
    defer { manager.twoFingerSwipeToDismissEnabled = original }
    let source = """
    schema_version = 1

    [quick_access]
    two_finger_swipe_to_dismiss = false
    """

    let result = SnapzyConfigurationImporter.importTOML(source, defaults: defaults)

    XCTAssertFalse(result.hasErrors)
    XCTAssertFalse(manager.twoFingerSwipeToDismissEnabled)
  }

  func testImportWithoutAnnotateShortcutSectionDoesNotResetActionEnablement() {
    let defaults = UserDefaultsFactory.make()
    let manager = AnnotateShortcutManager.shared
    let original = manager.isActionShortcutEnabled(for: .copyAndClose)
    manager.setActionShortcutEnabled(false, for: .copyAndClose)
    defer { manager.setActionShortcutEnabled(original, for: .copyAndClose) }

    let source = """
    schema_version = 1

    [capture.screenshot]
    show_cursor = true
    """

    let result = SnapzyConfigurationImporter.importTOML(source, defaults: defaults)

    XCTAssertFalse(result.hasErrors)
    XCTAssertFalse(manager.isActionShortcutEnabled(for: .copyAndClose))
  }

  func testImportAnnotateToolAcceptsNumericShortcut() {
    let defaults = UserDefaultsFactory.make()
    let manager = AnnotateShortcutManager.shared
    manager.resetToDefaults()
    defer { manager.resetToDefaults() }

    let source = """
    schema_version = 1

    [shortcuts.annotate_tools]
    rectangle = "1"
    """

    let result = SnapzyConfigurationImporter.importTOML(source, defaults: defaults)

    XCTAssertFalse(result.hasErrors)
    XCTAssertEqual(manager.shortcut(for: .rectangle), "1")
  }

  func testImportAnnotateToolNormalizesUppercaseShortcut() {
    let defaults = UserDefaultsFactory.make()
    let manager = AnnotateShortcutManager.shared
    manager.resetToDefaults()
    defer { manager.resetToDefaults() }

    let source = """
    schema_version = 1

    [shortcuts.annotate_tools]
    rectangle = "R"
    """

    let result = SnapzyConfigurationImporter.importTOML(source, defaults: defaults)

    XCTAssertFalse(result.hasErrors)
    XCTAssertEqual(manager.shortcut(for: .rectangle), "r")
    XCTAssertEqual(manager.tool(for: "r"), .rectangle)
  }

  func testImportAnnotateToolAcceptsSpecialCharacterShortcut() {
    let defaults = UserDefaultsFactory.make()
    let manager = AnnotateShortcutManager.shared
    manager.resetToDefaults()
    defer { manager.resetToDefaults() }

    let source = """
    schema_version = 1

    [shortcuts.annotate_tools]
    rectangle = "="
    """

    let result = SnapzyConfigurationImporter.importTOML(source, defaults: defaults)

    XCTAssertFalse(result.hasErrors)
    XCTAssertEqual(manager.shortcut(for: .rectangle), "=")
  }

  func testImportAnnotateToolAllowsEmptyShortcut() {
    let defaults = UserDefaultsFactory.make()
    let manager = AnnotateShortcutManager.shared
    manager.resetToDefaults()
    manager.setShortcut("9", for: .rectangle)
    defer { manager.resetToDefaults() }

    let source = """
    schema_version = 1

    [shortcuts.annotate_tools]
    rectangle = ""
    """

    let result = SnapzyConfigurationImporter.importTOML(source, defaults: defaults)

    XCTAssertFalse(result.hasErrors)
    XCTAssertNil(manager.shortcut(for: .rectangle))
  }

  func testClearingAnnotateToolKeyStillAppliesDisabledList() {
    let manager = AnnotateShortcutManager.shared
    let originalKey = manager.shortcut(for: .rectangle)
    let disabled = AnnotateShortcutManager.configurableTools.filter { !manager.isShortcutEnabled(for: $0) }
    defer {
      manager.setShortcut(originalKey, for: .rectangle)
      for tool in AnnotateShortcutManager.configurableTools {
        manager.setShortcutEnabled(!disabled.contains(tool), for: tool)
      }
    }

    for enabled in [true, false] {
      manager.setShortcut("9", for: .rectangle)
      manager.setShortcutEnabled(!enabled, for: .rectangle)
      var writer = SimpleTOMLWriter()
      writer.section("shortcuts.annotate_tools")
      writer.stringArray("disabled", enabled ? [] : ["rectangle"])
      writer.value("rectangle", "")
      let result = SnapzyConfigurationImporter.importTOML(writer.output, defaults: UserDefaultsFactory.make())

      XCTAssertFalse(result.hasErrors)
      XCTAssertNil(manager.shortcut(for: .rectangle))
      XCTAssertEqual(manager.isShortcutEnabled(for: .rectangle), enabled)
    }
  }

  func testImportAnnotateToolRejectsMultiCharacterShortcut() {
    let defaults = UserDefaultsFactory.make()
    let manager = AnnotateShortcutManager.shared
    manager.resetToDefaults()
    manager.setShortcut("9", for: .rectangle)
    defer { manager.resetToDefaults() }

    let source = """
    schema_version = 1

    [shortcuts.annotate_tools]
    rectangle = "12"
    """

    let result = SnapzyConfigurationImporter.importTOML(source, defaults: defaults)

    XCTAssertTrue(result.hasErrors)
    XCTAssertEqual(result.appliedChangeCount, 0)
    XCTAssertEqual(manager.shortcut(for: .rectangle), "9")
  }

  func testImportAnnotateActionAllowsEmptyShortcutWhileEnabled() {
    let defaults = UserDefaultsFactory.make()
    let manager = AnnotateShortcutManager.shared
    manager.resetToDefaults()
    defer { manager.resetToDefaults() }

    let source = """
    schema_version = 1

    [shortcuts.annotate_actions.auto_redact_sensitive_data]
    enabled = true
    key = ""
    modifiers = []
    """

    let result = SnapzyConfigurationImporter.importTOML(source, defaults: defaults)

    XCTAssertFalse(result.hasErrors)
    XCTAssertNil(manager.shortcut(for: .autoRedactSensitiveData))
    XCTAssertTrue(manager.isActionShortcutEnabled(for: .autoRedactSensitiveData))
  }

  func testImportAnnotateActionAppliesAutoRedactShortcut() {
    let defaults = UserDefaultsFactory.make()
    let manager = AnnotateShortcutManager.shared
    manager.resetToDefaults()
    defer { manager.resetToDefaults() }

    let source = """
    schema_version = 1

    [shortcuts.annotate_actions.auto_redact_sensitive_data]
    enabled = true
    key = "r"
    modifiers = ["command", "shift"]
    """

    let result = SnapzyConfigurationImporter.importTOML(source, defaults: defaults)

    XCTAssertFalse(result.hasErrors)
    XCTAssertNotNil(manager.shortcut(for: .autoRedactSensitiveData))
    XCTAssertTrue(manager.isActionShortcutEnabled(for: .autoRedactSensitiveData))
  }

  func testImportAppliesVideoEditorAIPromptShortcut() {
    let defaults = UserDefaultsFactory.make()
    let manager = VideoEditorShortcutManager.shared
    manager.resetToDefaults()
    defer { manager.resetToDefaults() }

    let source = """
    schema_version = 1

    [shortcuts.video_editor.ai_prompt]
    enabled = false
    key = "j"
    modifiers = ["command", "option"]
    """

    let result = SnapzyConfigurationImporter.importTOML(source, defaults: defaults)

    XCTAssertFalse(result.hasErrors)
    XCTAssertEqual(manager.shortcut(for: .aiPrompt)?.displayString, "⌘ ⌥ J")
    XCTAssertFalse(manager.isActionShortcutEnabled(for: .aiPrompt))
  }

  func testImportRejectsReservedVideoEditorShortcut() {
    let defaults = UserDefaultsFactory.make()
    let manager = VideoEditorShortcutManager.shared
    manager.resetToDefaults()
    defer { manager.resetToDefaults() }

    let source = """
    schema_version = 1

    [shortcuts.video_editor.ai_prompt]
    key = "z"
    modifiers = ["command"]
    """

    let result = SnapzyConfigurationImporter.importTOML(source, defaults: defaults)

    XCTAssertTrue(result.hasErrors)
    XCTAssertEqual(manager.shortcut(for: .aiPrompt), VideoEditorShortcutManager.defaultAIPrompt)
  }

  func testDefaultDocumentIncludesVideoEditorAIPromptShortcut() {
    let source = SnapzyConfigurationDefaultDocument.toml()
    XCTAssertTrue(source.contains("[shortcuts.video_editor.ai_prompt]"))
  }

  func testImportAppliesNewConfigurationFields() {
    let defaults = UserDefaultsFactory.make()
    let manager = QuickAccessManager.shared
    
    let originalHide = manager.hideCardWhenWindowOpen
    let originalStyle = manager.animationStyle
    let originalLeftAction = QuickAccessSwipeActionStore.shared.swipeLeftAction
    let originalRightAction = QuickAccessSwipeActionStore.shared.swipeRightAction
    let originalTrackpadMode = QuickAccessTrackpadSwipeModeStore.shared.mode
    let pinZoomModeStore = QuickAccessPinZoomModeStore.shared
    let originalPinZoomMode = pinZoomModeStore.mode
    
    defer {
      manager.hideCardWhenWindowOpen = originalHide
      manager.animationStyle = originalStyle
      QuickAccessSwipeActionStore.shared.setAction(.left, action: originalLeftAction)
      QuickAccessSwipeActionStore.shared.setAction(.right, action: originalRightAction)
      QuickAccessTrackpadSwipeModeStore.shared.setMode(originalTrackpadMode)
      pinZoomModeStore.setMode(originalPinZoomMode)
      QuickAccessPinWindowManager.shared.setPinZoomMode(originalPinZoomMode)
    }

    let source = """
    schema_version = 1

    [general]
    show_menu_bar_icon = false

    [capture.screenshot]
    freeze_area = true
    delayed_capture_seconds = 5
    show_selection_area_overlay = false
    reverse_magnifier_zoom_direction = true
    show_magnifier_by_default = true
    include_window_shadow = false

    [recording]
    video_editor_zoom_transition_duration = 0.55

    [annotate]
    combine_save_as_edit = false
    default_tool = "arrow"
    remember_last_tool = true

    [quick_access]
    play_sounds = false
    open_in_finder_after_save = false
    trackpad_swipe_mode = "natural"
    pin_zoom_mode = "windowFollowsImage"
    swipe_left_action = "pinToScreen"
    swipe_right_action = "none"
    hide_card_when_window_open = false
    animation_style = "scale"
    """

    let result = SnapzyConfigurationImporter.importTOML(source, defaults: defaults)

    XCTAssertFalse(result.hasErrors)
    
    // general
    XCTAssertEqual(defaults.object(forKey: PreferencesKeys.showMenuBarIcon) as? Bool, false)
    
    // capture.screenshot
    XCTAssertEqual(defaults.object(forKey: PreferencesKeys.screenshotFreezeArea) as? Bool, true)
    XCTAssertEqual(defaults.object(forKey: PreferencesKeys.screenshotDelayedCaptureSeconds) as? Int, 5)
    XCTAssertEqual(defaults.object(forKey: PreferencesKeys.screenshotShowSelectionAreaOverlay) as? Bool, false)
    XCTAssertEqual(defaults.object(forKey: PreferencesKeys.screenshotReverseMagnifierZoomDirection) as? Bool, true)
    XCTAssertEqual(defaults.object(forKey: PreferencesKeys.screenshotShowMagnifierByDefault) as? Bool, true)
    XCTAssertEqual(defaults.object(forKey: PreferencesKeys.captureIncludeWindowShadow) as? Bool, false)
    
    // recording
    XCTAssertEqual(defaults.object(forKey: PreferencesKeys.videoEditorZoomTransitionDuration) as? Double, 0.55)

    // annotate
    XCTAssertEqual(defaults.object(forKey: PreferencesKeys.annotateCombineSaveAsEdit) as? Bool, false)
    XCTAssertEqual(defaults.string(forKey: PreferencesKeys.annotateDefaultTool), "arrow")
    XCTAssertEqual(defaults.object(forKey: PreferencesKeys.annotateRememberLastTool) as? Bool, true)
    
    // quick access
    XCTAssertEqual(defaults.object(forKey: PreferencesKeys.quickAccessPlaySounds) as? Bool, false)
    XCTAssertEqual(defaults.object(forKey: PreferencesKeys.quickAccessOpenInFinderAfterSave) as? Bool, false)
    XCTAssertEqual(QuickAccessTrackpadSwipeModeStore.shared.mode, .natural)
    XCTAssertEqual(pinZoomModeStore.mode, .windowFollowsImage)
    XCTAssertEqual(QuickAccessSwipeActionStore.shared.swipeLeftAction, .pinToScreen)
    XCTAssertNil(QuickAccessSwipeActionStore.shared.swipeRightAction)
    XCTAssertFalse(manager.hideCardWhenWindowOpen)
    XCTAssertEqual(manager.animationStyle, .scale)
  }

  func testImportRejectsOutOfRangeVideoEditorZoomTransitionDuration() {
    let defaults = UserDefaultsFactory.make()
    let source = """
    schema_version = 1

    [recording]
    video_editor_zoom_transition_duration = 10.0
    """

    let result = SnapzyConfigurationImporter.importTOML(source, defaults: defaults)
    XCTAssertTrue(result.hasErrors)
    XCTAssertNil(defaults.object(forKey: PreferencesKeys.videoEditorZoomTransitionDuration))
  }

  func testImportRejectsInvalidEnumValues() {
    let defaults = UserDefaultsFactory.make()
    
    let sourceInvalidTrackpad = """
    schema_version = 1
    [quick_access]
    trackpad_swipe_mode = "invalid_mode"
    """
    let result1 = SnapzyConfigurationImporter.importTOML(sourceInvalidTrackpad, defaults: defaults)
    XCTAssertTrue(result1.hasErrors)

    let sourceInvalidPinZoomMode = """
    schema_version = 1
    [quick_access]
    pin_zoom_mode = "invalid_mode"
    """
    let resultPinZoomMode = SnapzyConfigurationImporter.importTOML(sourceInvalidPinZoomMode, defaults: defaults)
    XCTAssertTrue(resultPinZoomMode.hasErrors)

    let sourceInvalidLeftAction = """
    schema_version = 1
    [quick_access]
    swipe_left_action = "invalid_action"
    """
    let result2 = SnapzyConfigurationImporter.importTOML(sourceInvalidLeftAction, defaults: defaults)
    XCTAssertTrue(result2.hasErrors)

    let sourceInvalidAnim = """
    schema_version = 1
    [quick_access]
    animation_style = "invalid_style"
    """
    let result3 = SnapzyConfigurationImporter.importTOML(sourceInvalidAnim, defaults: defaults)
    XCTAssertTrue(result3.hasErrors)
  }

  func testImportAppliesMenuBarCustomization() {
    let defaults = UserDefaultsFactory.make()
    let store = MenuBarCustomizationStore.shared
    let originalOrder = store.itemOrder
    let originalHidden = store.hiddenItems
    let originalStyle = store.iconStyle
    defer {
      store.applyConfiguration(
        order: originalOrder,
        hiddenItems: originalHidden,
        iconStyle: originalStyle,
        showItemIcons: nil
      )
    }
    let source = """
    schema_version = 1

    [menu_bar]
    icon_style = "cameraFill"
    item_order = ["shortcutList", "captureOCR"]
    hidden_items = ["openHistory"]
    """

    let result = SnapzyConfigurationImporter.importTOML(source, defaults: defaults)

    XCTAssertFalse(result.hasErrors)
    XCTAssertEqual(store.iconStyle, .cameraFill)
    XCTAssertEqual(store.orderedItems(for: .tools).first, .shortcutList)
    XCTAssertEqual(store.orderedItems(for: .capture).first, .captureOCR)
    XCTAssertTrue(store.isHidden(.openHistory))
  }

  func testImportRejectsInvalidMenuBarIconStyle() {
    let defaults = UserDefaultsFactory.make()
    let store = MenuBarCustomizationStore.shared
    let originalStyle = store.iconStyle
    defer { store.setIconStyle(originalStyle) }
    let source = """
    schema_version = 1

    [menu_bar]
    icon_style = "invalid_style"
    """

    let result = SnapzyConfigurationImporter.importTOML(source, defaults: defaults)

    XCTAssertTrue(result.hasErrors)
    XCTAssertEqual(store.iconStyle, originalStyle)
  }

  func testImportAppliesMenuBarShowItemIcons() {
    let defaults = UserDefaultsFactory.make()
    let store = MenuBarCustomizationStore.shared
    let originalShowItemIcons = store.showItemIcons
    defer { store.setShowItemIcons(originalShowItemIcons) }

    for expected in [!originalShowItemIcons, originalShowItemIcons] {
      let source = """
      schema_version = 1

      [menu_bar]
      show_item_icons = \(expected)
      """

      let result = SnapzyConfigurationImporter.importTOML(source, defaults: defaults)

      XCTAssertFalse(result.hasErrors)
      XCTAssertEqual(store.showItemIcons, expected)
    }
  }

  func testImportRejectsNonBooleanMenuBarShowItemIcons() {
    let defaults = UserDefaultsFactory.make()
    let store = MenuBarCustomizationStore.shared
    let originalShowItemIcons = store.showItemIcons
    defer { store.setShowItemIcons(originalShowItemIcons) }
    let source = """
    schema_version = 1

    [menu_bar]
    show_item_icons = "yes"
    """

    let result = SnapzyConfigurationImporter.importTOML(source, defaults: defaults)

    XCTAssertTrue(result.hasErrors)
    XCTAssertTrue(result.issues.contains { $0.message == "menu_bar.show_item_icons must be a boolean" })
    XCTAssertEqual(store.showItemIcons, originalShowItemIcons)
  }

  func testImportWithoutMenuBarShowItemIconsLeavesValueUnchanged() {
    let defaults = UserDefaultsFactory.make()
    let store = MenuBarCustomizationStore.shared
    let originalShowItemIcons = store.showItemIcons
    defer { store.setShowItemIcons(originalShowItemIcons) }
    store.setShowItemIcons(true)
    // Re-import the current order so applyConfiguration runs with the key absent.
    let currentOrder = store.itemOrder.map { "\"\($0.rawValue)\"" }.joined(separator: ", ")
    let source = """
    schema_version = 1

    [menu_bar]
    item_order = [\(currentOrder)]
    """

    let result = SnapzyConfigurationImporter.importTOML(source, defaults: defaults)

    XCTAssertFalse(result.hasErrors)
    XCTAssertTrue(store.showItemIcons)
  }

  func testExportIncludesMenuBarShowItemIcons() throws {
    let store = MenuBarCustomizationStore.shared
    let originalShowItemIcons = store.showItemIcons
    defer { store.setShowItemIcons(originalShowItemIcons) }

    for expected in [true, false] {
      store.setShowItemIcons(expected)
      let document = try SimpleTOMLParser.parse(
        SnapzyConfigurationExporter.exportTOML(defaults: UserDefaultsFactory.make())
      )

      XCTAssertEqual(document.value(at: "menu_bar", "show_item_icons")?.boolValue, expected)
    }
  }

  // MARK: - Video editor

  func testImportAcceptsEveryZoomTransitionDurationTheEditorCanStore() {
    let range = ZoomCalculator.transitionDurationRange
    for duration in [range.lowerBound, 0.8, range.upperBound] {
      let defaults = UserDefaultsFactory.make()
      var writer = SimpleTOMLWriter()
      writer.root("schema_version", 1)
      writer.section("recording")
      writer.value("video_editor_zoom_transition_duration", duration)

      let result = SnapzyConfigurationImporter.importTOML(writer.output, defaults: defaults)

      XCTAssertFalse(result.hasErrors, "\(duration)")
      XCTAssertEqual(defaults.double(forKey: PreferencesKeys.videoEditorZoomTransitionDuration), duration)
    }
  }

  // MARK: - Shortcuts

  func testImportKeepsDisabledEditLatestCaptureShortcut() {
    let manager = QuickAccessManager.shared
    let original = (manager.openEditorShortcut, manager.openEditorShortcutEnabled)
    defer {
      manager.setOpenEditorShortcut(original.0)
      manager.openEditorShortcutEnabled = original.1
    }
    let source = """
    schema_version = 1

    [shortcuts.quick_access.edit_latest_capture]
    enabled = false
    key = "return"
    modifiers = ["command"]
    """
    manager.setOpenEditorShortcut(nil)
    manager.openEditorShortcutEnabled = true

    let result = SnapzyConfigurationImporter.importTOML(source, defaults: UserDefaultsFactory.make())

    XCTAssertFalse(result.hasErrors)
    XCTAssertEqual(manager.openEditorShortcut, QuickAccessManager.defaultOpenEditorShortcut)
    XCTAssertFalse(manager.openEditorShortcutEnabled)
  }

  func testClearingEditLatestCaptureKeyRespectsEnabledSetting() {
    let manager = QuickAccessManager.shared
    let original = (manager.openEditorShortcut, manager.openEditorShortcutEnabled)
    defer {
      manager.setOpenEditorShortcut(original.0)
      manager.openEditorShortcutEnabled = original.1
    }

    for (setting, expected) in [("enabled = true", true), ("enabled = false", false), ("", true)] {
      manager.openEditorShortcutEnabled = setting.isEmpty || !expected
      manager.setOpenEditorShortcut(QuickAccessManager.defaultOpenEditorShortcut)
      let source = """
      [shortcuts.quick_access.edit_latest_capture]
      \(setting)
      key = ""
      modifiers = []
      """
      let result = SnapzyConfigurationImporter.importTOML(source, defaults: UserDefaultsFactory.make())

      XCTAssertFalse(result.hasErrors)
      XCTAssertNil(manager.openEditorShortcut)
      XCTAssertEqual(manager.openEditorShortcutEnabled, expected)
    }
  }

  func testImportRejectsFnInQuickAccessCardActionShortcut() {
    let source = """
    schema_version = 1

    [shortcuts.quick_access.card_actions.copy]
    enabled = true
    key = "C"
    modifiers = ["command", "fn"]
    """

    let result = SnapzyConfigurationImporter.importTOML(source, defaults: UserDefaultsFactory.make())

    XCTAssertTrue(result.hasErrors)
  }

  func testImportClearsGlobalShortcutWithoutOverridingEnabled() {
    let manager = KeyboardShortcutManager.shared
    let original = (manager.shortcut(for: .pickColor), manager.isShortcutEnabled(for: .pickColor))
    defer {
      manager.setPickColorShortcut(original.0)
      manager.setShortcutEnabled(original.1, for: .pickColor)
    }

    for enabled in [true, false] {
      manager.setPickColorShortcut(.defaultSmartElement)
      manager.setShortcutEnabled(!enabled, for: .pickColor)
      let source = """
      schema_version = 1

      [shortcuts.global.pick_color]
      enabled = \(enabled)
      key = ""
      modifiers = []
      """

      let result = SnapzyConfigurationImporter.importTOML(source, defaults: UserDefaultsFactory.make())

      XCTAssertFalse(result.hasErrors)
      XCTAssertNil(manager.shortcut(for: .pickColor))
      XCTAssertEqual(manager.isShortcutEnabled(for: .pickColor), enabled)
    }
  }

  // MARK: - Custom OCR models

  func testImportAppliesCustomOCRModelsAndClearsAPIKeyFlag() throws {
    let defaults = UserDefaultsFactory.make()
    let keychain = FakeOCRKeychainStore()
    let id = UUID().uuidString
    let source = """
    schema_version = 1

    [capture.ocr]
    custom_models = "[{\\"id\\":\\"\(id)\\",\\"name\\":\\"My API\\",\\"baseURL\\":\\"https://api.example.com\\",\\"modelIdentifier\\":\\"test-model\\",\\"hasAPIKey\\":true}]"
    """

    let result = SnapzyConfigurationImporter.importTOML(source, defaults: defaults, keychainStore: keychain)

    XCTAssertFalse(result.hasErrors)
    let data = try XCTUnwrap(defaults.data(forKey: PreferencesKeys.ocrCustomModels))
    let models = try JSONDecoder().decode([CustomOCRModel].self, from: data)
    XCTAssertEqual(models.count, 1)
    XCTAssertEqual(models.first?.id.uuidString, id)
    XCTAssertEqual(models.first?.name, "My API")
    XCTAssertEqual(models.first?.baseURL, "https://api.example.com")
    XCTAssertEqual(models.first?.modelIdentifier, "test-model")
    // API keys never travel in config files.
    XCTAssertEqual(models.first?.hasAPIKey, false)
  }

  func testImportCustomOCRModelsReplacesExistingList() throws {
    let defaults = UserDefaultsFactory.make()
    let keychain = FakeOCRKeychainStore()
    let existing = CustomOCRModel(name: "Old", baseURL: "https://old.test", modelIdentifier: "old")
    defaults.set(try JSONEncoder().encode([existing]), forKey: PreferencesKeys.ocrCustomModels)
    let id = UUID().uuidString
    let source = """
    schema_version = 1

    [capture.ocr]
    custom_models = "[{\\"id\\":\\"\(id)\\",\\"name\\":\\"New\\",\\"baseURL\\":\\"https://new.test\\",\\"modelIdentifier\\":\\"new\\"}]"
    """

    let result = SnapzyConfigurationImporter.importTOML(source, defaults: defaults, keychainStore: keychain)

    XCTAssertFalse(result.hasErrors)
    let data = try XCTUnwrap(defaults.data(forKey: PreferencesKeys.ocrCustomModels))
    let models = try JSONDecoder().decode([CustomOCRModel].self, from: data)
    XCTAssertEqual(models.map(\.name), ["New"])
  }

  func testImportCustomOCRModelsDeletesKeychainKeysForDroppedModels() throws {
    let defaults = UserDefaultsFactory.make()
    let keychain = FakeOCRKeychainStore()
    let dropped = CustomOCRModel(name: "Old", baseURL: "https://old.test", modelIdentifier: "old")
    defaults.set(try JSONEncoder().encode([dropped]), forKey: PreferencesKeys.ocrCustomModels)
    keychain.seedKey("sk-old", for: dropped.id)
    let id = UUID().uuidString
    let source = """
    schema_version = 1

    [capture.ocr]
    custom_models = "[{\\"id\\":\\"\(id)\\",\\"name\\":\\"New\\",\\"baseURL\\":\\"https://new.test\\",\\"modelIdentifier\\":\\"new\\"}]"
    """

    let result = SnapzyConfigurationImporter.importTOML(source, defaults: defaults, keychainStore: keychain)

    XCTAssertFalse(result.hasErrors)
    XCTAssertEqual(keychain.deletedIDs, [dropped.id])
    XCTAssertNil(keychain.readKey(for: dropped.id))
  }

  func testImportCustomOCRModelsReconcilesAPIKeyFlagWithKeychain() throws {
    let defaults = UserDefaultsFactory.make()
    let keychain = FakeOCRKeychainStore()
    // The kept id survives the replace and already has a key on this machine.
    let keptID = UUID()
    keychain.seedKey("sk-kept", for: keptID)
    let freshID = UUID()
    let source = """
    schema_version = 1

    [capture.ocr]
    custom_models = "[{\\"id\\":\\"\(keptID.uuidString)\\",\\"name\\":\\"Kept\\",\\"baseURL\\":\\"https://k.test\\",\\"modelIdentifier\\":\\"k\\"},{\\"id\\":\\"\(freshID.uuidString)\\",\\"name\\":\\"Fresh\\",\\"baseURL\\":\\"https://f.test\\",\\"modelIdentifier\\":\\"f\\",\\"hasAPIKey\\":true}]"
    """

    let result = SnapzyConfigurationImporter.importTOML(source, defaults: defaults, keychainStore: keychain)

    XCTAssertFalse(result.hasErrors)
    let data = try XCTUnwrap(defaults.data(forKey: PreferencesKeys.ocrCustomModels))
    let models = try JSONDecoder().decode([CustomOCRModel].self, from: data)
    XCTAssertEqual(models.first { $0.id == keptID }?.hasAPIKey, true)
    // "hasAPIKey":true in the file does not import — no key exists locally.
    XCTAssertEqual(models.first { $0.id == freshID }?.hasAPIKey, false)
  }

  func testImportRejectsMalformedCustomOCRModelsJSON() {
    let defaults = UserDefaultsFactory.make()
    let source = """
    schema_version = 1

    [capture.ocr]
    custom_models = "not json"
    """

    let result = SnapzyConfigurationImporter.importTOML(source, defaults: defaults)

    XCTAssertTrue(result.hasErrors)
    XCTAssertEqual(result.appliedChangeCount, 0)
    XCTAssertNil(defaults.data(forKey: PreferencesKeys.ocrCustomModels))
  }

  func testImportRejectsCustomOCRModelWithEmptyFields() {
    let defaults = UserDefaultsFactory.make()
    let id = UUID().uuidString
    let source = """
    schema_version = 1

    [capture.ocr]
    custom_models = "[{\\"id\\":\\"\(id)\\",\\"name\\":\\"My API\\",\\"baseURL\\":\\"\\",\\"modelIdentifier\\":\\"test-model\\"}]"
    """

    let result = SnapzyConfigurationImporter.importTOML(source, defaults: defaults)

    XCTAssertTrue(result.hasErrors)
    XCTAssertEqual(result.appliedChangeCount, 0)
    XCTAssertNil(defaults.data(forKey: PreferencesKeys.ocrCustomModels))
  }

  func testExportIncludesCustomOCRModelsAsJSON() throws {
    let defaults = UserDefaultsFactory.make()
    let model = CustomOCRModel(
      name: "My API",
      baseURL: "https://api.example.com",
      modelIdentifier: "test-model",
      prompt: "Read text",
      hasAPIKey: true
    )
    defaults.set(try JSONEncoder().encode([model]), forKey: PreferencesKeys.ocrCustomModels)

    let source = SnapzyConfigurationExporter.exportTOML(defaults: defaults)
    let document = try SimpleTOMLParser.parse(source)

    let json = try XCTUnwrap(document.value(at: "capture", "ocr", "custom_models")?.stringValue)
    let exported = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(json.utf8)) as? [[String: Any]])
    XCTAssertEqual(exported.count, 1)
    XCTAssertEqual(exported.first?["id"] as? String, model.id.uuidString)
    XCTAssertEqual(exported.first?["name"] as? String, "My API")
    // The exported payload is model metadata only — never key material.
    XCTAssertNil(exported.first?["apiKey"])
  }

  func testExportOmitsRemovedDownloadableOCRConfiguration() throws {
    let defaults = UserDefaultsFactory.make()

    let source = SnapzyConfigurationExporter.exportTOML(defaults: defaults)
    let document = try SimpleTOMLParser.parse(source)

    XCTAssertNil(document.value(at: "capture", "ocr", "catalog_models"))
  }

  func testImportIgnoresLegacyDownloadableOCRConfiguration() {
    let defaults = UserDefaultsFactory.make()
    let source = """
    schema_version = 1

    [capture.ocr]
    catalog_models = "no longer supported"
    selected_model = "dl:old-model"
    """

    let result = SnapzyConfigurationImporter.importTOML(source, defaults: defaults)

    XCTAssertFalse(result.hasErrors)
    XCTAssertEqual(defaults.string(forKey: PreferencesKeys.ocrSelectedModel), "dl:old-model")
    _ = OCRModelResolver(defaults: defaults).resolveStoredSelection()
    XCTAssertEqual(defaults.string(forKey: PreferencesKeys.ocrSelectedModel), "builtin")
  }

  func testCLIEnabledRoundTripsAndApprovalsStayLocal() {
    let defaults = UserDefaultsFactory.make()
    defaults.set(false, forKey: PreferencesKeys.cliEnabled)
    defaults.set(Data("[]".utf8), forKey: PreferencesKeys.cliApprovedCallers)

    let exported = SnapzyConfigurationExporter.exportTOML(defaults: defaults)
    XCTAssertTrue(exported.contains("cli_enabled = false"), exported)
    XCTAssertFalse(exported.contains("approved"), "approved apps are machine-specific")

    let target = UserDefaultsFactory.make()
    let result = SnapzyConfigurationImporter.importTOML(exported, defaults: target)
    XCTAssertFalse(result.hasErrors)
    XCTAssertEqual(target.object(forKey: PreferencesKeys.cliEnabled) as? Bool, false)
  }

  func testDefaultDocumentEnablesCLI() {
    XCTAssertTrue(SnapzyConfigurationDefaultDocument.toml().contains("cli_enabled = true"))
  }
}
