//
//  SnapzyConfigurationDefaultDocument.swift
//  Snapzy
//
//  Builds a complete default TOML configuration for restore-defaults flows.
//

import AppKit
import Foundation
import SnapzyMeasureCore

@MainActor
enum SnapzyConfigurationDefaultDocument {
  static func toml() -> String {
    var writer = SimpleTOMLWriter()
    writer.root("schema_version", 1)
    writer.root("snapzy_min_version", Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.20.0")

    writeGeneral(&writer)
    writeMenuBar(&writer)
    writeCapture(&writer)
    writeRecording(&writer)
    writeQuickAccess(&writer)
    writeHistory(&writer)
    writeCloud(&writer)
    writeAnnotate(&writer)
    writeShortcuts(&writer)

    return writer.output
  }

  private static func writeGeneral(_ writer: inout SimpleTOMLWriter) {
    writer.section("general")
    writer.value("language", "system")
    writer.value("appearance", "system")
    writer.value("use_liquid_glass", true)
    writer.value("play_sounds", true)
    writer.value("url_scheme_enabled", true)
    writer.value("cli_enabled", true)
    writer.value("show_menu_bar_icon", true)
    writer.value("start_at_login", false)
    writer.value("export_location", SandboxFileAccessManager.shared.defaultExportDirectory.path)

    writer.section("updates")
    writer.value("check_automatically", true)
    writer.value("download_automatically", false)
    writer.value("channel", UpdateChannel.stable.rawValue)

    writer.section("diagnostics")
    writer.value("enabled", true)
    writer.value("retention_days", LogCleanupScheduler.defaultRetentionDays)
  }

  private static func writeMenuBar(_ writer: inout SimpleTOMLWriter) {
    writer.section("menu_bar")
    writer.value("icon_style", MenuBarIconStyle.default.rawValue)
    writer.value("show_item_icons", false)
    writer.stringArray("item_order", MenuBarItemKind.allCases.filter(\.isCustomizable).map(\.rawValue))
    writer.stringArray("hidden_items", [])
  }

  private static func writeCapture(_ writer: inout SimpleTOMLWriter) {
    writer.section("capture")
    writer.value("hide_desktop_icons", false)
    writer.value("hide_desktop_widgets", false)

    writer.section("capture.naming")
    writer.value("separate_recording_template", false)
    writer.value("screenshot_template", CaptureOutputKind.screenshot.defaultTemplate)
    writer.value("recording_template", CaptureOutputKind.recording.defaultTemplate)
    for kind in CaptureOutputKind.allCases {
      writer.value("\(kind.typeTokenValue)_use_utc", false)
      writer.value("\(kind.typeTokenValue)_remove_invalid_characters", false)
    }

    writer.section("capture.screenshot")
    writer.value("format", ImageFormatOption.png.rawValue)
    writer.value("clipboard_content", ClipboardImageContentOption.defaultValue.rawValue)
    writer.value("include_snapzy", false)
    writer.value("show_cursor", false)
    writer.value("freeze_area", false)
    writer.value("delayed_capture_seconds", CaptureDelayOption.defaultValue.seconds)
    writer.value("show_selection_area_overlay", true)
    writer.value("reverse_magnifier_zoom_direction", false)
    writer.value("show_magnifier_by_default", false)
    writer.value("show_magnifier_color_panel", true)
    writer.value("magnifier_size", MagnifierSizeOption.defaultValue.rawValue)
    writer.value("include_window_shadow", WindowShadowPreference.defaultIncludeShadow)

    writer.section("capture.scrolling")
    writer.value("show_hints", true)

    writer.section("capture.ocr")
    writer.value("success_notification", true)
    writer.value("selected_model", OCRModelSelection.builtIn.persistedValue)
    writer.value("custom_models", "[]")

    writer.section("capture.translate")
    writer.value("target_language", "")
    writer.value("selected_engine", TranslationEngineSelection.builtIn.persistedValue)

    writer.section("capture.object_cutout")
    writer.value("auto_crop", true)

    writeAllInOne(&writer, configuration: .default)

    writeAfterCapture(&writer, type: .screenshot)
    writeAfterCapture(&writer, type: .recording)
  }

  private static func writeAllInOne(_ writer: inout SimpleTOMLWriter, configuration: AllInOneConfiguration) {
    writer.section("capture.all_in_one")
    writer.value("display_style", configuration.displayStyle.rawValue)
    writer.value("entry_mode", configuration.entryMode.rawValue)
    writer.value("record_behavior", configuration.recordBehavior.rawValue)
    writer.value("double_click_action", configuration.doubleClickAction.rawValue)
    writer.value("primary_return_action", configuration.primaryReturnAction?.rawValue ?? "")
    writer.value("shows_target_scope_switcher", configuration.showsTargetScopeSwitcher)
    writer.value("shows_precision_pill", configuration.showsPrecisionPill)
    writer.value("shows_overflow_menu", configuration.showsOverflowMenu)
    writer.value("remember_last_area", configuration.rememberLastArea)
    writer.value("dimension_unit", configuration.dimensionUnit.rawValue)
    writer.stringArray("actions_order", configuration.entries.map(\.kind.rawValue))
    writer.stringArray("visible_actions", configuration.visibleEntries.map(\.kind.rawValue))

    writer.section("capture.all_in_one.accelerators")
    for entry in configuration.entries {
      writer.value(entry.kind.rawValue, entry.accelerator ?? "")
    }
  }

  private static func writeRecording(_ writer: inout SimpleTOMLWriter) {
    writer.section("recording")
    writer.value("format", VideoFormat.mov.rawValue)
    writer.value("quality", VideoQuality.high.rawValue)
    writer.value("max_resolution", RecordingMaxResolution.auto.rawValue)
    writer.value("fps", 30)
    writer.value("output_mode", RecordingOutputMode.video.rawValue)
    writer.value("toolbar_display_style", RecordingToolbarDisplayStyle.recordingToolbarDefault.rawValue)
    writer.value("capture_system_audio", true)
    writer.value("capture_microphone", false)
    writer.value("microphone_device_id", "")
    writer.value("remember_last_area", true)
    writer.value("include_snapzy", false)
    writer.value("show_cursor", true)
    writer.value("dim_non_selected_area", true)
    writer.value("studio_mode", false)
    writer.value("highlight_clicks", false)
    writer.value("show_keystrokes", false)
    writer.value("video_editor_zoom_transition_duration", 0.4)
    writer.value("video_editor_caption_language", "")

    writer.section("recording.mouse_highlight")
    writer.value("size", 50)
    writer.value("animation_duration", 0.7)
    writer.value("color", SnapzyConfigurationColor.hexString(from: MouseHighlightConfiguration.defaultHighlightColor))
    writer.value("opacity", 0.5)
    writer.value("ripple_count", 3)

    writer.section("recording.keystrokes")
    writer.value("font_size", Double(KeystrokeOverlayConfiguration.defaultFontSize))
    writer.value("position", KeystrokeOverlayConfiguration.defaultPosition.rawValue)
    writer.value("display_duration", KeystrokeOverlayConfiguration.defaultDisplayDuration)

    writer.section("recording.annotation_shortcuts")
    writer.value("modifier", RecordingAnnotationShortcutConfig.defaultModifier.rawValue)
    writer.value("hold_duration", RecordingAnnotationShortcutConfig.defaultHoldDuration)
  }

  private static func writeQuickAccess(_ writer: inout SimpleTOMLWriter) {
    writer.section("quick_access")
    writer.value("enabled", true)
    writer.value("play_sounds", true)
    writer.value("open_in_finder_after_save", true)
    writer.value("position", QuickAccessPosition.bottomRight.rawValue)
    writer.value("auto_dismiss", true)
    writer.value("auto_dismiss_delay", 10)
    writer.value("pause_countdown_on_hover", true)
    writer.value("overlay_scale", 1.0)
    writer.value("drag_drop", true)
    writer.value("two_finger_swipe_to_dismiss", true)
    writer.value("swipe_toward_edge_collapses", false)
    writer.value("swipe_sensitivity", 1.0)
    writer.value("trackpad_swipe_mode", QuickAccessTrackpadSwipeMode.inverted.rawValue)
    writer.value("pin_zoom_mode", QuickAccessPinZoomMode.defaultMode.rawValue)
    writer.value("swipe_left_action", "dismiss")
    writer.value("swipe_right_action", "dismiss")
    writer.value("hide_card_when_window_open", true)
    writer.value("animation_style", "slide")
    writer.stringArray("actions_order", QuickAccessActionKind.defaultOrder.map(\.rawValue))
    writer.stringArray("enabled_actions", QuickAccessActionKind.defaultEnabledActions.map(\.rawValue).sorted())

    writer.section("quick_access.slots")
    for slot in QuickAccessActionSlot.allCases {
      writer.value(slot.configKey, QuickAccessActionSlot.defaultAssignments[slot]?.rawValue ?? "")
    }
  }

  private static func writeHistory(_ writer: inout SimpleTOMLWriter) {
    writer.section("history")
    writer.value("enabled", true)
    writer.value("retention_days", 30)
    writer.value("max_count", 500)
    writer.value("background_style", HistoryBackgroundStyle.defaultStyle.rawValue)
    writer.value("open_on_launch", false)

    writer.section("history.floating")
    writer.value("enabled", true)
    writer.value("position", HistoryPanelPosition.topCenter.rawValue)
    writer.value("default_filter", "all")
    writer.value("max_displayed_items", 10)
    writer.value("scale", HistoryFloatingLayout.defaultScale)
    writer.value("auto_clear_days", 0)
  }

  private static func writeCloud(_ writer: inout SimpleTOMLWriter) {
    writer.section("cloud")
    writer.value("provider", CloudProviderType.awsS3.rawValue)
    writer.value("bucket", "")
    writer.value("region", "us-east-1")
    writer.value("endpoint", "")
    writer.value("custom_domain", "")
    writer.value("expire_time", CloudExpireTime.day7.rawValue)
    writer.value("share_link_style", CloudShareLinkStyle.defaultStyle.rawValue)
    writer.value("uploads_window_position", CloudUploadFloatingPosition.defaultPosition.rawValue)
  }

  private static func writeAnnotate(_ writer: inout SimpleTOMLWriter) {
    writer.section("annotate")
    writer.value("clipboard_image_open_behavior", AnnotateClipboardImageBehavior.ask.rawValue)
    writer.value("default_tool", AnnotateToolPreference.fallbackTool.rawValue)
    writer.value("remember_last_tool", false)
    writer.value("close_after_drag", true)
    writer.value("bring_forward_after_drag", false)
    writer.value("quick_properties_sync", true)
    writer.value("combine_save_as_edit", true)
    writer.value("auto_expand_canvas", true)
    writer.value("crop_snap_to_edges", true)
    writer.value("auto_select_text", true)
    writer.value("highlighter_text_snapping", true)
    writer.value("measure_unit", MeasureUnit.points.rawValue)
    writer.value("measure_axis", MeasureAxis.both.rawValue)

    writer.section("annotate.ai")
    writer.value("provider", AgentProviderSelection.automatic.persistedValue)
    writer.value("send_image", true)
    writer.value("cli_timeout", AnnotateAgentAISettings.defaultCLITimeout)
    for kind in AnnotateAgentCLIKind.allCases {
      writer.value("\(kind.rawValue)_model", "")
      writer.value("\(kind.rawValue)_effort", "")
    }
  }

  private static func writeShortcuts(_ writer: inout SimpleTOMLWriter) {
    writer.section("shortcuts")
    writer.value("enabled", false)

    for kind in GlobalShortcutKind.allCases {
      writeGlobalShortcut(&writer, kind: kind)
    }

    writeOverlayShortcut(
      &writer,
      section: "shortcuts.overlay.area_application_capture",
      shortcut: CaptureOverlayShortcutSettings.defaultApplicationCaptureShortcut
    )
    writeOverlayShortcut(
      &writer,
      section: "shortcuts.overlay.recording_application_capture",
      shortcut: CaptureOverlayShortcutSettings.defaultRecordingApplicationCaptureShortcut
    )

    writer.section("shortcuts.quick_access.edit_latest_capture")
    writer.value("enabled", false)
    let defaultEditorShortcut = QuickAccessManager.defaultOpenEditorShortcut
    writer.value("key", SnapzyConfigurationShortcutCodec.exportKey(defaultEditorShortcut))
    writer.stringArray("modifiers", SnapzyConfigurationShortcutCodec.exportModifiers(defaultEditorShortcut))

    writer.section("shortcuts.quick_access.card_actions")
    writer.value("enabled", true)
    for action in QuickAccessActionKind.defaultOrder {
      writer.section("shortcuts.quick_access.card_actions.\(action.configKey)")
      writer.value("enabled", true)
      guard let shortcut = QuickAccessActionShortcutStore.defaultShortcuts[action] else {
        writer.value("key", "")
        writer.stringArray("modifiers", [])
        continue
      }
      writer.value("key", SnapzyConfigurationShortcutCodec.exportKey(shortcut))
      writer.stringArray("modifiers", SnapzyConfigurationShortcutCodec.exportModifiers(shortcut))
    }

    writer.section("shortcuts.annotate_tools")
    writer.stringArray("disabled", [])
    for tool in AnnotateShortcutManager.configurableTools {
      writer.value(String(tool.rawValue), String(tool.defaultShortcut))
    }

    writer.section("shortcuts.annotate_actions")
    writer.stringArray("disabled", [])
    for kind in AnnotateActionShortcutKind.allCases {
      writer.section("shortcuts.annotate_actions.\(kind.configKey)")
      writer.value("enabled", true)
      writeShortcutValues(&writer, shortcut: annotateActionShortcut(for: kind))
    }

    for kind in VideoEditorActionShortcutKind.allCases {
      writer.section("shortcuts.video_editor.\(kind.configKey)")
      writer.value("enabled", true)
      writeShortcutValues(&writer, shortcut: VideoEditorShortcutManager.defaultShortcut(for: kind))
    }
  }

  private static func writeAfterCapture(_ writer: inout SimpleTOMLWriter, type: CaptureType) {
    writer.section("capture.after.\(type.rawValue)")
    writer.value("save", true)
    writer.value("quick_access", true)
    writer.value("copy_file", true)
    writer.value("open_annotate", false)
    writer.value("ask_save_as", false)
  }

  private static func writeGlobalShortcut(_ writer: inout SimpleTOMLWriter, kind: GlobalShortcutKind) {
    writer.section("shortcuts.global.\(kind.configKey)")
    writer.value("enabled", true)
    writeShortcutValues(&writer, shortcut: globalShortcut(for: kind))
  }

  private static func writeOverlayShortcut(
    _ writer: inout SimpleTOMLWriter,
    section: String,
    shortcut: CaptureOverlayShortcut
  ) {
    writer.section(section)
    writer.value("enabled", true)
    let shortcutConfig = ShortcutConfig(keyCode: shortcut.keyCode, modifiers: shortcut.modifiers)
    writeShortcutValues(&writer, shortcut: shortcutConfig)
  }

  private static func writeShortcutValues(_ writer: inout SimpleTOMLWriter, shortcut: ShortcutConfig?) {
    guard let shortcut else {
      writer.value("key", "")
      writer.stringArray("modifiers", [])
      return
    }

    writer.value("key", SnapzyConfigurationShortcutCodec.exportKey(shortcut))
    writer.stringArray("modifiers", SnapzyConfigurationShortcutCodec.exportModifiers(shortcut))
  }

  private static func globalShortcut(for kind: GlobalShortcutKind) -> ShortcutConfig? {
    switch kind {
    case .fullscreen: return .defaultFullscreen
    case .area: return .defaultArea
    case .repeatArea: return .defaultRepeatArea
    case .areaAnnotate: return .defaultAreaAnnotate
    case .activeWindow: return .defaultActiveWindowCapture
    case .scrollingCapture: return .defaultScrollingCapture
    case .recording: return .defaultRecording
    case .pauseResumeRecording: return nil
    case .togglePenRecording: return nil
    case .restartRecording: return nil
    case .deleteRecording: return nil
    case .delayedCapture: return nil
    case .delayedFullscreen: return nil
    case .annotate: return .defaultAnnotate
    case .videoEditor: return .defaultVideoEditor
    case .cloudUploads: return .defaultCloudUploads
    case .shortcutList: return .defaultShortcutList
    case .ocr: return .defaultOCR
    case .translate: return .defaultTranslate
    case .smartElement: return .defaultSmartElement
    case .objectCutout: return .defaultObjectCutout
    case .history: return .defaultHistory
    case .pickColor: return nil
    case .measureScreen: return .defaultMeasureScreen
    case .allInOne: return .defaultAllInOne
    case .screenMemory: return .defaultScreenMemory
    }
  }

  private static func annotateActionShortcut(for kind: AnnotateActionShortcutKind) -> ShortcutConfig? {
    switch kind {
    case .copyAndClose: return AnnotateShortcutManager.defaultCopyAndClose
    case .toggleSidebar: return AnnotateShortcutManager.defaultToggleSidebar
    case .togglePin: return AnnotateShortcutManager.defaultTogglePin
    case .cloudUpload: return AnnotateShortcutManager.defaultCloudUpload
    case .autoRedactSensitiveData: return AnnotateShortcutManager.defaultAutoRedactSensitiveData
    case .autoTranslate: return AnnotateShortcutManager.defaultAutoTranslate
    case .translateArea: return AnnotateShortcutManager.defaultTranslateArea
    case .aiPrompt: return AnnotateShortcutManager.defaultAIPrompt
    }
  }
}
