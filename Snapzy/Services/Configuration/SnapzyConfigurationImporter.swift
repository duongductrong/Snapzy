//
//  SnapzyConfigurationImporter.swift
//  Snapzy
//
//  Applies validated TOML config to Snapzy stores.
//

import AppKit
import Foundation
import SnapzyMeasureCore
import Sparkle

@MainActor
enum SnapzyConfigurationImporter {
  private struct PreparedImport {
    let issues: [SnapzyConfigurationIssue]
    let mutations: [() -> Void]
  }

  static func validateTOML(
    _ source: String,
    defaults: UserDefaults = .standard,
    keychainStore: OCRKeychainStoring = OCRKeychainStore()
  ) -> [SnapzyConfigurationIssue] {
    prepareImport(source, defaults: defaults, keychainStore: keychainStore).issues
  }

  static func importTOML(
    _ source: String,
    defaults: UserDefaults = .standard,
    keychainStore: OCRKeychainStoring = OCRKeychainStore()
  ) -> SnapzyConfigurationImportResult {
    let preparedImport = prepareImport(source, defaults: defaults, keychainStore: keychainStore)

    guard !preparedImport.issues.contains(where: { $0.severity == .error }) else {
      return SnapzyConfigurationImportResult(appliedChangeCount: 0, issues: preparedImport.issues)
    }

    preparedImport.mutations.forEach { $0() }
    KeyboardShortcutManager.shared.refreshShortcutRegistration()
    CloudManager.shared.reloadStateFromDefaults()
    // Guard mirrors the AppStatusBarController pattern: shared stores track
    // the standard defaults only; skipping avoids pruning real user state
    // when tests import into isolated defaults.
    if defaults == UserDefaults.standard {
      CustomOCRModelStore.shared.reloadFromDefaults()
    }
    defaults.synchronize()

    return SnapzyConfigurationImportResult(
      appliedChangeCount: preparedImport.mutations.count,
      issues: preparedImport.issues
    )
  }

  private static func prepareImport(
    _ source: String,
    defaults: UserDefaults,
    keychainStore: OCRKeychainStoring
  ) -> PreparedImport {
    let document: SimpleTOMLDocument
    do {
      document = try SimpleTOMLParser.parse(source)
    } catch {
      return PreparedImport(
        issues: [SnapzyConfigurationIssue(severity: .error, message: error.localizedDescription)],
        mutations: []
      )
    }

    var reader = SnapzyConfigurationReader(document: document)
    var mutations: [() -> Void] = []

    validateSchema(&reader)
    collectGeneral(&reader, defaults: defaults, mutations: &mutations)
    collectMenuBar(&reader, mutations: &mutations)
    collectCapture(&reader, defaults: defaults, keychainStore: keychainStore, mutations: &mutations)
    collectRecording(&reader, defaults: defaults, mutations: &mutations)
    collectQuickAccess(&reader, defaults: defaults, mutations: &mutations)
    collectHistory(&reader, defaults: defaults, mutations: &mutations)
    collectCloud(&reader, defaults: defaults, mutations: &mutations)
    collectAnnotate(&reader, defaults: defaults, mutations: &mutations)
    collectShortcuts(&reader, mutations: &mutations)
    collectAutomations(&reader, defaults: defaults, mutations: &mutations)

    return PreparedImport(issues: reader.issues, mutations: mutations)
  }

  private static func collectAutomations(
    _ reader: inout SnapzyConfigurationReader,
    defaults: UserDefaults,
    mutations: inout [() -> Void]
  ) {
    let result = SnapzyConfigurationAutomationsCodec.parse(reader.document)
    result.warnings.forEach { reader.warning($0) }
    // AutomationStore tracks the standard defaults only; tests importing into
    // isolated defaults must not rewrite the user's automations.
    guard let automations = result.automations, defaults == UserDefaults.standard else { return }
    mutations.append {
      AutomationStore.shared.replaceAll(automations)
    }
  }

  private static func validateSchema(_ reader: inout SnapzyConfigurationReader) {
    guard let schemaVersion = reader.int("schema_version") else { return }
    if schemaVersion != 1 {
      reader.error("Unsupported schema_version \(schemaVersion). Snapzy currently supports schema_version 1.")
    }
  }

  private static func collectGeneral(
    _ reader: inout SnapzyConfigurationReader,
    defaults: UserDefaults,
    mutations: inout [() -> Void]
  ) {
    if let language = reader.string("general", "language") {
      let normalized = language == "system" ? "" : AppLanguageManager.normalizedLanguageIdentifier(from: language)
      if normalized == nil, language != "system" {
        reader.error("general.language must be system or a supported language identifier")
      } else {
        mutations.append { AppLanguageManager.shared.selectLanguage(normalized ?? "") }
      }
    }
    if let appearance = reader.string("general", "appearance") {
      guard let mode = appearanceMode(from: appearance) else {
        reader.error("general.appearance must be system, light, or dark")
        return
      }
      mutations.append { ThemeManager.shared.preferredAppearance = mode }
    }
    collectBool(&reader, "general", "use_liquid_glass", mutations: &mutations) {
      defaults.set($0, forKey: PreferencesKeys.useLiquidGlass)
    }
    collectBool(&reader, "general", "play_sounds", mutations: &mutations) {
      defaults.set($0, forKey: PreferencesKeys.playSounds)
    }
    collectBool(&reader, "general", "url_scheme_enabled", mutations: &mutations) {
      defaults.set($0, forKey: PreferencesKeys.urlSchemeEnabled)
    }
    // The CLI server follows this key; approved apps are machine-specific and never imported.
    collectBool(&reader, "general", "cli_enabled", mutations: &mutations) {
      defaults.set($0, forKey: PreferencesKeys.cliEnabled)
    }
    collectBool(&reader, "general", "show_menu_bar_icon", mutations: &mutations) {
      defaults.set($0, forKey: PreferencesKeys.showMenuBarIcon)
      if defaults == UserDefaults.standard {
        AppStatusBarController.shared.setMenuBarIconVisible($0)
      }
    }
    if let startAtLogin = reader.bool("general", "start_at_login") {
      mutations.append { LoginItemManager.setEnabled(startAtLogin) }
    }
    if let exportLocation = reader.string("general", "export_location") {
      mutations.append { defaults.set(expandedPath(exportLocation), forKey: PreferencesKeys.exportLocation) }
    }
    collectBool(&reader, "updates", "check_automatically", mutations: &mutations) {
      UpdaterManager.shared.updater.automaticallyChecksForUpdates = $0
    }
    collectBool(&reader, "updates", "download_automatically", mutations: &mutations) {
      UpdaterManager.shared.updater.automaticallyDownloadsUpdates = $0
    }
    collectEnumString(&reader, "updates", "channel", allowed: UpdateChannel.allCases.map(\.rawValue), mutations: &mutations) {
      defaults.set($0, forKey: PreferencesKeys.updateChannel)
    }
    collectBool(&reader, "diagnostics", "enabled", mutations: &mutations) {
      defaults.set($0, forKey: PreferencesKeys.diagnosticsEnabled)
    }
    collectInt(&reader, "diagnostics", "retention_days", range: LogCleanupScheduler.retentionDaysRange, mutations: &mutations) {
      defaults.set($0, forKey: PreferencesKeys.diagnosticsRetentionDays)
    }
  }

  private static func collectMenuBar(
    _ reader: inout SnapzyConfigurationReader,
    mutations: inout [() -> Void]
  ) {
    if let iconStyleStr = reader.string("menu_bar", "icon_style") {
      guard let style = MenuBarIconStyle(rawValue: iconStyleStr) else {
        reader.error("menu_bar.icon_style is invalid")
        return
      }
      mutations.append {
        // The custom PNG file is not portable across machines; fall back to
        // the bundled default when no custom icon exists locally.
        let resolved = (style == .custom && !MenuBarIconRenderer.shared.hasCustomIcon) ? .default : style
        MenuBarCustomizationStore.shared.setIconStyle(resolved)
      }
    }

    // macOS 27 "Show icons in menus" opt-in; reader.bool reports a
    // non-boolean value as an error, which rejects the whole import.
    let showItemIcons = reader.bool("menu_bar", "show_item_icons")
    let order = reader.stringArray("menu_bar", "item_order")?.compactMap(MenuBarItemKind.init(rawValue:))
    let hidden = reader.stringArray("menu_bar", "hidden_items")?.compactMap(MenuBarItemKind.init(rawValue:))
    if order != nil || hidden != nil || showItemIcons != nil {
      mutations.append {
        MenuBarCustomizationStore.shared.applyConfiguration(
          order: order,
          hiddenItems: hidden.map(Set.init),
          iconStyle: nil,
          showItemIcons: showItemIcons
        )
      }
    }
  }

  private static func collectCapture(
    _ reader: inout SnapzyConfigurationReader,
    defaults: UserDefaults,
    keychainStore: OCRKeychainStoring,
    mutations: inout [() -> Void]
  ) {
    collectBool(&reader, "capture", "hide_desktop_icons", mutations: &mutations) {
      defaults.set($0, forKey: PreferencesKeys.hideDesktopIcons)
    }
    collectBool(&reader, "capture", "hide_desktop_widgets", mutations: &mutations) {
      defaults.set($0, forKey: PreferencesKeys.hideDesktopWidgets)
    }
    collectString(&reader, "capture", "naming", "screenshot_template", mutations: &mutations) {
      defaults.set($0, forKey: PreferencesKeys.screenshotFileNameTemplate)
    }
    let recordingTemplate = reader.string("capture", "naming", "recording_template")
    if let recordingTemplate {
      mutations.append { defaults.set(recordingTemplate, forKey: PreferencesKeys.recordingFileNameTemplate) }
    }
    for kind in CaptureOutputKind.allCases {
      collectBool(&reader, "capture", "naming", "\(kind.typeTokenValue)_use_utc", mutations: &mutations) {
        defaults.set($0, forKey: kind.utcKey)
      }
      let cleanupKey = "\(kind.typeTokenValue)_remove_invalid_characters"
      collectBool(&reader, "capture", "naming", cleanupKey, mutations: &mutations) {
        defaults.set($0, forKey: kind.removeInvalidKey)
      }
    }
    if let separate = reader.bool("capture", "naming", "separate_recording_template") {
      mutations.append { defaults.set(separate, forKey: PreferencesKeys.separateRecordingFileName) }
    } else if recordingTemplate != nil {
      // Legacy exports include both templates. Compare after applying their options.
      mutations.append {
        let separate = CaptureOutputNaming.hasRecordingOverride(in: defaults)
        defaults.set(separate, forKey: PreferencesKeys.separateRecordingFileName)
      }
    }
    if let format = reader.string("capture", "screenshot", "format") {
      guard let option = ImageFormatOption(rawValue: format) else {
        reader.error("capture.screenshot.format must be png, jpeg, webp, heic, or avif")
        return
      }
      if !option.isEncoderAvailable {
        // Keep the value so a config synced from a newer Mac round-trips; captures fall back to PNG here.
        reader.warning("capture.screenshot.format \(format) can't be encoded on this macOS; screenshots save as PNG")
      }
      mutations.append { defaults.set(format, forKey: PreferencesKeys.screenshotFormat) }
    }
    collectEnumString(
      &reader, "capture", "screenshot", "clipboard_content",
      allowed: ClipboardImageContentOption.allCases.map(\.rawValue),
      mutations: &mutations
    ) {
      defaults.set($0, forKey: PreferencesKeys.clipboardImageContent)
    }
    collectBool(&reader, "capture", "screenshot", "include_snapzy", mutations: &mutations) {
      defaults.set($0, forKey: PreferencesKeys.screenshotIncludeOwnApp)
    }
    collectBool(&reader, "capture", "screenshot", "show_cursor", mutations: &mutations) {
      defaults.set($0, forKey: PreferencesKeys.screenshotShowCursor)
    }
    collectBool(&reader, "capture", "screenshot", "freeze_area", mutations: &mutations) {
      defaults.set($0, forKey: PreferencesKeys.screenshotFreezeArea)
    }
    if let seconds = reader.int("capture", "screenshot", "delayed_capture_seconds") {
      guard let option = CaptureDelayOption(rawValue: seconds) else {
        reader.error("capture.screenshot.delayed_capture_seconds must be 3, 5, or 10")
        return
      }
      mutations.append { defaults.set(option.seconds, forKey: PreferencesKeys.screenshotDelayedCaptureSeconds) }
    }
    collectBool(&reader, "capture", "screenshot", "show_selection_area_overlay", mutations: &mutations) {
      defaults.set($0, forKey: PreferencesKeys.screenshotShowSelectionAreaOverlay)
    }
    collectBool(&reader, "capture", "screenshot", "reverse_magnifier_zoom_direction", mutations: &mutations) {
      defaults.set($0, forKey: PreferencesKeys.screenshotReverseMagnifierZoomDirection)
    }
    collectBool(&reader, "capture", "screenshot", "show_magnifier_by_default", mutations: &mutations) {
      defaults.set($0, forKey: PreferencesKeys.screenshotShowMagnifierByDefault)
    }
    collectBool(&reader, "capture", "screenshot", "show_magnifier_color_panel", mutations: &mutations) {
      defaults.set($0, forKey: PreferencesKeys.screenshotShowMagnifierColorPanel)
    }
    collectEnumString(&reader, "capture", "screenshot", "magnifier_size", allowed: MagnifierSizeOption.allCases.map(\.rawValue), mutations: &mutations) {
      defaults.set($0, forKey: PreferencesKeys.screenshotMagnifierSize)
    }
    collectBool(&reader, "capture", "screenshot", "include_window_shadow", mutations: &mutations) {
      defaults.set($0, forKey: PreferencesKeys.captureIncludeWindowShadow)
    }
    collectBool(&reader, "capture", "scrolling", "show_hints", mutations: &mutations) {
      defaults.set($0, forKey: PreferencesKeys.scrollingCaptureShowHints)
    }
    collectBool(&reader, "capture", "ocr", "success_notification", mutations: &mutations) {
      defaults.set($0, forKey: PreferencesKeys.ocrSuccessNotificationEnabled)
    }
    collectString(&reader, "capture", "ocr", "selected_model", mutations: &mutations) {
      defaults.set($0, forKey: PreferencesKeys.ocrSelectedModel)
    }
    collectCustomOCRModels(&reader, defaults: defaults, keychainStore: keychainStore, mutations: &mutations)
    collectString(&reader, "capture", "translate", "target_language", mutations: &mutations) {
      if $0.isEmpty {
        defaults.removeObject(forKey: PreferencesKeys.translateTargetLanguage)
      } else {
        defaults.set($0, forKey: PreferencesKeys.translateTargetLanguage)
      }
    }
    collectString(&reader, "capture", "translate", "selected_engine", mutations: &mutations) {
      defaults.set($0, forKey: PreferencesKeys.translateSelectedEngine)
    }
    collectBool(&reader, "capture", "object_cutout", "auto_crop", mutations: &mutations) {
      defaults.set($0, forKey: PreferencesKeys.backgroundCutoutAutoCropEnabled)
    }
    collectAllInOne(&reader, defaults: defaults, mutations: &mutations)
    collectAfterCapture(&reader, type: .screenshot, defaults: defaults, mutations: &mutations)
    collectAfterCapture(&reader, type: .recording, defaults: defaults, mutations: &mutations)
  }

  private static func collectAllInOne(
    _ reader: inout SnapzyConfigurationReader,
    defaults: UserDefaults,
    mutations: inout [() -> Void]
  ) {
    var hasAnyValue = false
    let displayStyleRaw = reader.string("capture", "all_in_one", "display_style")
    var parsedDisplayStyle: AllInOneDisplayStyle?
    if let displayStyleRaw {
      guard let style = AllInOneDisplayStyle(rawValue: displayStyleRaw) else {
        reader.error("capture.all_in_one.display_style is invalid")
        return
      }
      parsedDisplayStyle = style
      hasAnyValue = true
    }

    let entryModeRaw = reader.string("capture", "all_in_one", "entry_mode")
    var parsedEntryMode: AllInOneEntryMode?
    if let entryModeRaw {
      guard let mode = AllInOneEntryMode(rawValue: entryModeRaw) else {
        reader.error("capture.all_in_one.entry_mode is invalid")
        return
      }
      parsedEntryMode = mode
      hasAnyValue = true
    }

    let recordBehaviorRaw = reader.string("capture", "all_in_one", "record_behavior")
    var parsedRecordBehavior: AllInOneRecordBehavior?
    if let recordBehaviorRaw {
      guard let behavior = AllInOneRecordBehavior(rawValue: recordBehaviorRaw) else {
        reader.error("capture.all_in_one.record_behavior is invalid")
        return
      }
      parsedRecordBehavior = behavior
      hasAnyValue = true
    }

    let doubleClickRaw = reader.string("capture", "all_in_one", "double_click_action")
    var parsedDoubleClick: AllInOneDoubleClickAction?
    if let doubleClickRaw {
      guard let action = AllInOneDoubleClickAction(rawValue: doubleClickRaw) else {
        reader.error("capture.all_in_one.double_click_action is invalid")
        return
      }
      parsedDoubleClick = action
      hasAnyValue = true
    }

    let returnActionRaw = reader.string("capture", "all_in_one", "primary_return_action")
    var hasReturnAction = false
    var parsedReturnAction: AllInOneActionKind?
    if let returnActionRaw {
      hasReturnAction = true
      hasAnyValue = true
      if !returnActionRaw.isEmpty {
        guard let action = AllInOneActionKind(rawValue: returnActionRaw) else {
          reader.error("capture.all_in_one.primary_return_action is invalid")
          return
        }
        parsedReturnAction = action
      }
    }

    let dimensionUnitRaw = reader.string("capture", "all_in_one", "dimension_unit")
    var parsedDimensionUnit: AllInOneDimensionUnit?
    if let dimensionUnitRaw {
      guard let unit = AllInOneDimensionUnit(rawValue: dimensionUnitRaw) else {
        reader.error("capture.all_in_one.dimension_unit is invalid")
        return
      }
      parsedDimensionUnit = unit
      hasAnyValue = true
    }

    let showsScope = reader.bool("capture", "all_in_one", "shows_target_scope_switcher")
    let showsPill = reader.bool("capture", "all_in_one", "shows_precision_pill")
    let showsOverflow = reader.bool("capture", "all_in_one", "shows_overflow_menu")
    let rememberLast = reader.bool("capture", "all_in_one", "remember_last_area")
    let orderRaw = reader.stringArray("capture", "all_in_one", "actions_order")
    let visibleRaw = reader.stringArray("capture", "all_in_one", "visible_actions")

    var acceleratorOverrides: [AllInOneActionKind: String?] = [:]
    for kind in AllInOneActionKind.allCases {
      if let keyStr = reader.string("capture", "all_in_one", "accelerators", kind.rawValue) {
        acceleratorOverrides[kind] = AllInOneActionEntry.normalizedAccelerator(keyStr)
        hasAnyValue = true
      }
    }

    if showsScope != nil || showsPill != nil || showsOverflow != nil
        || rememberLast != nil || orderRaw != nil || visibleRaw != nil {
      hasAnyValue = true
    }

    guard hasAnyValue else { return }

    mutations.append {
      var config: AllInOneConfiguration = {
        if defaults == UserDefaults.standard {
          return AllInOneConfigurationStore.shared.configuration
        }
        if let data = defaults.data(forKey: PreferencesKeys.allInOneConfiguration),
           let decoded = try? JSONDecoder().decode(AllInOneConfiguration.self, from: data) {
          return decoded.normalized()
        }
        return .default
      }()

      if let parsedDisplayStyle { config.displayStyle = parsedDisplayStyle }
      if let parsedEntryMode { config.entryMode = parsedEntryMode }
      if let parsedRecordBehavior { config.recordBehavior = parsedRecordBehavior }
      if let parsedDoubleClick { config.doubleClickAction = parsedDoubleClick }
      if hasReturnAction { config.primaryReturnAction = parsedReturnAction }
      if let parsedDimensionUnit { config.dimensionUnit = parsedDimensionUnit }
      if let showsScope { config.showsTargetScopeSwitcher = showsScope }
      if let showsPill { config.showsPrecisionPill = showsPill }
      if let showsOverflow { config.showsOverflowMenu = showsOverflow }
      if let rememberLast { config.rememberLastArea = rememberLast }

      let existingByKind = Dictionary(uniqueKeysWithValues: config.entries.map { ($0.kind, $0) })
      let visibleSet = visibleRaw.map { Set($0.compactMap(AllInOneActionKind.init(rawValue:))) }
      let orderedKinds: [AllInOneActionKind] = orderRaw?.compactMap(AllInOneActionKind.init(rawValue:))
        ?? config.entries.map(\.kind)

      var rebuilt: [AllInOneActionEntry] = []
      var seen = Set<AllInOneActionKind>()
      for kind in orderedKinds + AllInOneActionKind.allCases where seen.insert(kind).inserted {
        var entry = existingByKind[kind] ?? AllInOneActionEntry(kind: kind)
        if let visibleSet {
          entry.isVisible = visibleSet.contains(kind)
        }
        if let override = acceleratorOverrides[kind] {
          entry.accelerator = override
        }
        rebuilt.append(entry)
      }
      config.entries = rebuilt
      config = config.normalized()

      if defaults == UserDefaults.standard {
        AllInOneConfigurationStore.shared.applyConfiguration(config)
      } else if let data = try? JSONEncoder().encode(config) {
        defaults.set(data, forKey: PreferencesKeys.allInOneConfiguration)
      }
    }
  }

  private static func collectRecording(
    _ reader: inout SnapzyConfigurationReader,
    defaults: UserDefaults,
    mutations: inout [() -> Void]
  ) {
    collectEnumString(&reader, "recording", "format", allowed: VideoFormat.allCases.map(\.rawValue), mutations: &mutations) {
      defaults.set($0, forKey: PreferencesKeys.recordingFormat)
    }
    collectEnumString(&reader, "recording", "quality", allowed: VideoQuality.allCases.map(\.rawValue), mutations: &mutations) {
      defaults.set($0, forKey: PreferencesKeys.recordingQuality)
    }
    collectEnumString(&reader, "recording", "max_resolution", allowed: RecordingMaxResolution.allCases.map(\.rawValue), mutations: &mutations) {
      defaults.set($0, forKey: PreferencesKeys.recordingMaxResolution)
    }
    collectInt(&reader, "recording", "fps", range: 1...120, mutations: &mutations) {
      defaults.set($0, forKey: PreferencesKeys.recordingFPS)
    }
    collectEnumString(&reader, "recording", "output_mode", allowed: RecordingOutputMode.allCases.map(\.rawValue), mutations: &mutations) {
      defaults.set($0, forKey: PreferencesKeys.recordingOutputMode)
    }
    collectEnumString(
      &reader, "recording", "toolbar_display_style",
      allowed: RecordingToolbarDisplayStyle.allCases.map(\.rawValue), mutations: &mutations
    ) {
      defaults.set($0, forKey: PreferencesKeys.recordingToolbarDisplayStyle)
    }
    collectBool(&reader, "recording", "capture_system_audio", mutations: &mutations) {
      defaults.set($0, forKey: PreferencesKeys.recordingCaptureAudio)
    }
    collectBool(&reader, "recording", "capture_microphone", mutations: &mutations) {
      defaults.set($0, forKey: PreferencesKeys.recordingCaptureMicrophone)
    }
    collectString(&reader, "recording", "microphone_device_id", mutations: &mutations) {
      defaults.set($0, forKey: PreferencesKeys.recordingMicrophoneDeviceID)
    }
    collectBool(&reader, "recording", "remember_last_area", mutations: &mutations) {
      defaults.set($0, forKey: PreferencesKeys.recordingRememberLastArea)
    }
    collectBool(&reader, "recording", "include_snapzy", mutations: &mutations) {
      defaults.set($0, forKey: PreferencesKeys.recordingIncludeOwnApp)
    }
    collectBool(&reader, "recording", "show_cursor", mutations: &mutations) {
      defaults.set($0, forKey: PreferencesKeys.recordingShowCursor)
    }
    collectBool(&reader, "recording", "studio_mode", mutations: &mutations) {
      defaults.set($0, forKey: PreferencesKeys.recordingStudioMode)
    }
    collectBool(&reader, "recording", "dim_non_selected_area", mutations: &mutations) {
      defaults.set($0, forKey: PreferencesKeys.recordingDimNonSelectedArea)
    }
    collectBool(&reader, "recording", "highlight_clicks", mutations: &mutations) {
      defaults.set($0, forKey: PreferencesKeys.recordingHighlightClicks)
    }
    collectBool(&reader, "recording", "show_keystrokes", mutations: &mutations) {
      defaults.set($0, forKey: PreferencesKeys.recordingShowKeystrokes)
    }
    collectDouble(&reader, "recording", "mouse_highlight", "size", range: 20...120, mutations: &mutations) {
      defaults.set($0, forKey: PreferencesKeys.mouseHighlightSize)
    }
    collectDouble(&reader, "recording", "mouse_highlight", "animation_duration", range: 0.1...3, mutations: &mutations) {
      defaults.set($0, forKey: PreferencesKeys.mouseHighlightAnimationDuration)
    }
    if let colorHex = reader.string("recording", "mouse_highlight", "color") {
      guard let color = SnapzyConfigurationColor.color(from: colorHex),
            let data = try? NSKeyedArchiver.archivedData(
              withRootObject: color,
              requiringSecureCoding: false
            ) else {
        reader.error("recording.mouse_highlight.color must be #RRGGBB or #RRGGBBAA")
        return
      }
      mutations.append { defaults.set(data, forKey: PreferencesKeys.mouseHighlightColor) }
    }
    collectDouble(&reader, "recording", "mouse_highlight", "opacity", range: 0...1, mutations: &mutations) {
      defaults.set($0, forKey: PreferencesKeys.mouseHighlightOpacity)
    }
    collectInt(&reader, "recording", "mouse_highlight", "ripple_count", range: 1...6, mutations: &mutations) {
      defaults.set($0, forKey: PreferencesKeys.mouseHighlightRippleCount)
    }
    collectDouble(&reader, "recording", "keystrokes", "font_size", range: 10...48, mutations: &mutations) {
      defaults.set($0, forKey: PreferencesKeys.keystrokeFontSize)
    }
    collectEnumString(&reader, "recording", "keystrokes", "position", allowed: KeystrokeOverlayPosition.allCases.map(\.rawValue), mutations: &mutations) {
      defaults.set($0, forKey: PreferencesKeys.keystrokePosition)
    }
    collectDouble(&reader, "recording", "keystrokes", "display_duration", range: 0.3...10, mutations: &mutations) {
      defaults.set($0, forKey: PreferencesKeys.keystrokeDisplayDuration)
    }
    collectEnumString(&reader, "recording", "annotation_shortcuts", "modifier", allowed: AnnotationShortcutModifier.allCases.map(\.rawValue), mutations: &mutations) {
      defaults.set($0, forKey: PreferencesKeys.annotationShortcutModifier)
      RecordingAnnotationShortcutConfig.shared.modifier = AnnotationShortcutModifier(rawValue: $0) ?? .shift
    }
    collectDouble(&reader, "recording", "annotation_shortcuts", "hold_duration", range: 0.1...5, mutations: &mutations) {
      defaults.set($0, forKey: PreferencesKeys.annotationShortcutHoldDuration)
      RecordingAnnotationShortcutConfig.shared.holdDuration = $0
    }
    collectDouble(&reader, "recording", "video_editor_zoom_transition_duration", range: 0.15...0.75, mutations: &mutations) {
      defaults.set($0, forKey: PreferencesKeys.videoEditorZoomTransitionDuration)
    }
    collectString(&reader, "recording", "video_editor_caption_language", mutations: &mutations) {
      let value = $0.trimmingCharacters(in: .whitespaces)
      if value.isEmpty {
        defaults.removeObject(forKey: PreferencesKeys.videoEditorCaptionLanguage)
      } else {
        defaults.set(value, forKey: PreferencesKeys.videoEditorCaptionLanguage)
      }
    }
  }

  private static func collectQuickAccess(
    _ reader: inout SnapzyConfigurationReader,
    defaults: UserDefaults,
    mutations: inout [() -> Void]
  ) {
    let manager = QuickAccessManager.shared
    collectBool(&reader, "quick_access", "enabled", mutations: &mutations) { manager.isEnabled = $0 }
    collectBool(&reader, "quick_access", "play_sounds", mutations: &mutations) {
      defaults.set($0, forKey: PreferencesKeys.quickAccessPlaySounds)
    }
    collectBool(&reader, "quick_access", "open_in_finder_after_save", mutations: &mutations) {
      defaults.set($0, forKey: PreferencesKeys.quickAccessOpenInFinderAfterSave)
    }
    if let position = reader.string("quick_access", "position") {
      guard let value = QuickAccessPosition(rawValue: position) else {
        reader.error("quick_access.position is invalid")
        return
      }
      mutations.append { manager.position = value }
    }
    collectBool(&reader, "quick_access", "auto_dismiss", mutations: &mutations) { manager.autoDismissEnabled = $0 }
    collectDouble(&reader, "quick_access", "auto_dismiss_delay", range: 3...30, mutations: &mutations) { manager.autoDismissDelay = $0 }
    collectBool(&reader, "quick_access", "pause_countdown_on_hover", mutations: &mutations) { manager.pauseCountdownOnHover = $0 }
    collectDouble(&reader, "quick_access", "overlay_scale", range: 0.75...1.5, mutations: &mutations) { manager.overlayScale = $0 }
    collectBool(&reader, "quick_access", "drag_drop", mutations: &mutations) { manager.dragDropEnabled = $0 }
    collectBool(&reader, "quick_access", "two_finger_swipe_to_dismiss", mutations: &mutations) { manager.twoFingerSwipeToDismissEnabled = $0 }
    collectBool(&reader, "quick_access", "swipe_toward_edge_collapses", mutations: &mutations) { manager.swipeTowardEdgeCollapses = $0 }
    collectDouble(&reader, "quick_access", "swipe_sensitivity", range: 0.5...3.0, mutations: &mutations) { manager.swipeSensitivity = $0 }

    if let swipeModeStr = reader.string("quick_access", "trackpad_swipe_mode") {
      guard let mode = QuickAccessTrackpadSwipeMode(rawValue: swipeModeStr) else {
        reader.error("quick_access.trackpad_swipe_mode must be natural or inverted")
        return
      }
      mutations.append {
        QuickAccessTrackpadSwipeModeStore.shared.setMode(mode)
      }
    }

    if let zoomModeString = reader.string("quick_access", "pin_zoom_mode") {
      guard let mode = QuickAccessPinZoomMode(rawValue: zoomModeString) else {
        reader.error("quick_access.pin_zoom_mode must be fixedViewport or windowFollowsImage")
        return
      }
      mutations.append {
        QuickAccessPinZoomModeStore.shared.setMode(mode)
        QuickAccessPinWindowManager.shared.setPinZoomMode(mode)
      }
    }

    if let actionStr = reader.string("quick_access", "swipe_left_action") {
      if actionStr == "none" {
        mutations.append {
          QuickAccessSwipeActionStore.shared.setAction(.left, action: nil)
        }
      } else if let action = QuickAccessActionKind(rawValue: actionStr) {
        mutations.append {
          QuickAccessSwipeActionStore.shared.setAction(.left, action: action)
        }
      } else {
        reader.error("quick_access.swipe_left_action is invalid")
      }
    }

    if let actionStr = reader.string("quick_access", "swipe_right_action") {
      if actionStr == "none" {
        mutations.append {
          QuickAccessSwipeActionStore.shared.setAction(.right, action: nil)
        }
      } else if let action = QuickAccessActionKind(rawValue: actionStr) {
        mutations.append {
          QuickAccessSwipeActionStore.shared.setAction(.right, action: action)
        }
      } else {
        reader.error("quick_access.swipe_right_action is invalid")
      }
    }

    collectBool(&reader, "quick_access", "hide_card_when_window_open", mutations: &mutations) {
      manager.hideCardWhenWindowOpen = $0
    }

    if let styleStr = reader.string("quick_access", "animation_style") {
      guard let style = QuickAccessAnimationStyle(rawValue: styleStr) else {
        reader.error("quick_access.animation_style must be slide or scale")
        return
      }
      mutations.append {
        manager.animationStyle = style
      }
    }

    let order = reader.stringArray("quick_access", "actions_order")?.compactMap(QuickAccessActionKind.init(rawValue:))
    let enabled = reader.stringArray("quick_access", "enabled_actions")?.compactMap(QuickAccessActionKind.init(rawValue:))
    let slots = quickAccessSlots(from: &reader)
    if order != nil || enabled != nil || slots != nil {
      mutations.append {
        QuickAccessActionConfigurationStore.shared.applyConfiguration(
          order: order,
          enabledActions: enabled.map(Set.init),
          slotAssignments: slots
        )
      }
    }
  }

  private static func collectHistory(
    _ reader: inout SnapzyConfigurationReader,
    defaults: UserDefaults,
    mutations: inout [() -> Void]
  ) {
    collectBool(&reader, "history", "enabled", mutations: &mutations) {
      defaults.set($0, forKey: PreferencesKeys.historyEnabled)
    }
    collectInt(&reader, "history", "retention_days", range: 0...90, mutations: &mutations) {
      defaults.set($0, forKey: PreferencesKeys.historyRetentionDays)
    }
    collectInt(&reader, "history", "max_count", range: 0...1000, mutations: &mutations) {
      defaults.set($0, forKey: PreferencesKeys.historyMaxCount)
    }
    collectEnumString(&reader, "history", "background_style", allowed: HistoryBackgroundStyle.allCases.map(\.rawValue), mutations: &mutations) {
      defaults.set($0, forKey: PreferencesKeys.historyBackgroundStyle)
    }
    collectBool(&reader, "history", "open_on_launch", mutations: &mutations) {
      defaults.set($0, forKey: PreferencesKeys.historyOpenOnLaunch)
    }

    let manager = HistoryFloatingManager.shared
    collectBool(&reader, "history", "floating", "enabled", mutations: &mutations) { manager.isEnabled = $0 }
    collectEnumString(&reader, "history", "floating", "position", allowed: ["topCenter", "bottomCenter", "center"], mutations: &mutations) {
      manager.position = HistoryPanelPosition(rawValue: $0) ?? .topCenter
    }
    if let filter = reader.string("history", "floating", "default_filter") {
      let value = filter == "all" ? nil : CaptureHistoryType(rawValue: filter)
      if value == nil, filter != "all" {
        reader.error("history.floating.default_filter is invalid")
      } else {
        mutations.append { manager.defaultFilter = value }
      }
    }
    collectInt(&reader, "history", "floating", "max_displayed_items", range: 3...20, mutations: &mutations) {
      manager.maxDisplayedItems = $0
    }
    collectDouble(&reader, "history", "floating", "scale", range: HistoryFloatingLayout.scaleRange, mutations: &mutations) {
      manager.panelScale = $0
    }
    collectInt(&reader, "history", "floating", "auto_clear_days", range: 0...365, mutations: &mutations) {
      manager.autoClearDays = $0
    }
  }

  private static func collectCloud(
    _ reader: inout SnapzyConfigurationReader,
    defaults: UserDefaults,
    mutations: inout [() -> Void]
  ) {
    collectEnumString(&reader, "cloud", "provider", allowed: CloudProviderType.allCases.map(\.rawValue), mutations: &mutations) {
      defaults.set($0, forKey: PreferencesKeys.cloudProviderType)
    }
    collectString(&reader, "cloud", "bucket", mutations: &mutations) {
      defaults.set($0, forKey: PreferencesKeys.cloudBucket)
    }
    collectString(&reader, "cloud", "folder_name", mutations: &mutations) {
      defaults.set($0, forKey: PreferencesKeys.cloudBucket)
    }
    collectString(&reader, "cloud", "region", mutations: &mutations) {
      defaults.set($0, forKey: PreferencesKeys.cloudRegion)
    }
    collectString(&reader, "cloud", "endpoint", mutations: &mutations) {
      defaults.set($0, forKey: PreferencesKeys.cloudEndpoint)
    }
    collectString(&reader, "cloud", "custom_domain", mutations: &mutations) {
      defaults.set($0, forKey: PreferencesKeys.cloudCustomDomain)
    }
    collectEnumString(&reader, "cloud", "expire_time", allowed: CloudExpireTime.allCases.map(\.rawValue), mutations: &mutations) {
      defaults.set($0, forKey: PreferencesKeys.cloudExpireTime)
    }
    collectEnumString(&reader, "cloud", "share_link_style", allowed: CloudShareLinkStyle.allCases.map(\.rawValue), mutations: &mutations) {
      defaults.set($0, forKey: PreferencesKeys.cloudShareLinkStyle)
    }
    collectEnumString(&reader, "cloud", "uploads_window_position", allowed: CloudUploadFloatingPosition.allCases.map(\.rawValue), mutations: &mutations) {
      defaults.set($0, forKey: PreferencesKeys.cloudUploadsFloatingPosition)
    }
    // Only which custom uploader is active; definitions are never imported.
    collectString(&reader, "cloud", "custom_uploader", mutations: &mutations) { raw in
      guard let id = UUID(uuidString: raw) else {
        if raw.isEmpty { defaults.removeObject(forKey: PreferencesKeys.cloudCustomUploaderID) }
        return
      }
      defaults.set(id.uuidString, forKey: PreferencesKeys.cloudCustomUploaderID)
    }
  }

  private static func collectAnnotate(
    _ reader: inout SnapzyConfigurationReader,
    defaults: UserDefaults,
    mutations: inout [() -> Void]
  ) {
    collectEnumString(&reader, "annotate", "clipboard_image_open_behavior", allowed: AnnotateClipboardImageBehavior.allCases.map(\.rawValue), mutations: &mutations) {
      defaults.set($0, forKey: PreferencesKeys.annotateClipboardImageOpenBehavior)
    }
    collectEnumString(&reader, "annotate", "default_tool", allowed: AnnotationToolType.inlineAnnotateTools.map(\.rawValue), mutations: &mutations) {
      defaults.set($0, forKey: PreferencesKeys.annotateDefaultTool)
    }
    collectBool(&reader, "annotate", "remember_last_tool", mutations: &mutations) {
      defaults.set($0, forKey: PreferencesKeys.annotateRememberLastTool)
    }
    collectBool(&reader, "annotate", "close_after_drag", mutations: &mutations) {
      defaults.set($0, forKey: PreferencesKeys.annotateCloseAfterDrag)
    }
    collectBool(&reader, "annotate", "bring_forward_after_drag", mutations: &mutations) {
      defaults.set($0, forKey: PreferencesKeys.annotateBringForwardAfterDrag)
    }
    collectBool(&reader, "annotate", "quick_properties_sync", mutations: &mutations) {
      defaults.set($0, forKey: PreferencesKeys.annotateQuickPropertiesSyncEnabled)
    }
    collectBool(&reader, "annotate", "combine_save_as_edit", mutations: &mutations) {
      defaults.set($0, forKey: PreferencesKeys.annotateCombineSaveAsEdit)
    }
    collectBool(&reader, "annotate", "auto_expand_canvas", mutations: &mutations) {
      defaults.set($0, forKey: PreferencesKeys.annotateAutoExpandCanvasEnabled)
    }
    collectBool(&reader, "annotate", "crop_snap_to_edges", mutations: &mutations) {
      defaults.set($0, forKey: PreferencesKeys.annotateCropSnapToEdgesEnabled)
    }
    collectBool(&reader, "annotate", "highlighter_text_snapping", mutations: &mutations) {
      defaults.set($0, forKey: PreferencesKeys.annotateHighlighterTextSnappingEnabled)
    }
    collectBool(&reader, "annotate", "auto_select_text", mutations: &mutations) {
      defaults.set($0, forKey: PreferencesKeys.annotateAutoSelectTextEnabled)
    }
    collectEnumString(&reader, "annotate", "measure_unit", allowed: MeasureUnit.allCases.map(\.rawValue), mutations: &mutations) {
      defaults.set($0, forKey: PreferencesKeys.annotateMeasureUnit)
    }
    collectEnumString(&reader, "annotate", "measure_axis", allowed: MeasureAxis.allCases.map(\.rawValue), mutations: &mutations) {
      defaults.set($0, forKey: PreferencesKeys.annotateMeasureAxis)
    }
    collectString(&reader, "annotate", "ai", "provider", mutations: &mutations) {
      // Unknown or malformed values read as automatic, like a removed endpoint.
      defaults.set(AgentProviderSelection(persistedValue: $0).persistedValue, forKey: PreferencesKeys.annotateAgentProvider)
    }
    collectBool(&reader, "annotate", "ai", "send_image", mutations: &mutations) {
      defaults.set($0, forKey: PreferencesKeys.annotateAgentSendImage)
    }
    collectDouble(&reader, "annotate", "ai", "cli_timeout", range: AnnotateAgentAISettings.cliTimeoutRange, mutations: &mutations) {
      defaults.set($0, forKey: PreferencesKeys.annotateAgentCLITimeout)
    }
    for kind in AnnotateAgentCLIKind.allCases {
      collectString(&reader, "annotate", "ai", "\(kind.rawValue)_model", mutations: &mutations) {
        let model = $0.trimmingCharacters(in: .whitespacesAndNewlines)
        if model.isEmpty {
          defaults.removeObject(forKey: kind.modelDefaultsKey)
        } else {
          defaults.set(model, forKey: kind.modelDefaultsKey)
        }
      }
      collectString(&reader, "annotate", "ai", "\(kind.rawValue)_effort", mutations: &mutations) {
        let effort = $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if effort.isEmpty {
          defaults.removeObject(forKey: kind.effortDefaultsKey)
        } else {
          defaults.set(effort, forKey: kind.effortDefaultsKey)
        }
      }
    }
  }

  /// Imports the custom OCR endpoint list as a whole (replace semantics, like
  /// other list-like settings). API keys never travel in config files, so
  /// `hasAPIKey` is reconciled against the local Keychain at apply time: a key
  /// stored for an id that survives the replace stays valid, and keys of ids
  /// dropped by the replace are deleted.
  private static func collectCustomOCRModels(
    _ reader: inout SnapzyConfigurationReader,
    defaults: UserDefaults,
    keychainStore: OCRKeychainStoring,
    mutations: inout [() -> Void]
  ) {
    guard let json = reader.string("capture", "ocr", "custom_models") else { return }
    guard let data = json.data(using: .utf8),
          let decoded = try? JSONDecoder().decode([CustomOCRModel].self, from: data) else {
      reader.error("capture.ocr.custom_models must be a JSON array of custom model objects")
      return
    }
    let hasInvalidEntry = decoded.contains {
      $0.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        || $0.baseURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        || $0.modelIdentifier.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
    guard !hasInvalidEntry else {
      reader.error("capture.ocr.custom_models entries must have non-empty name, baseURL, and modelIdentifier")
      return
    }
    mutations.append {
      let stored = defaults.data(forKey: PreferencesKeys.ocrCustomModels)
        .flatMap { try? JSONDecoder().decode([CustomOCRModel].self, from: $0) } ?? []
      let importedIDs = Set(decoded.map(\.id))
      for dropped in stored where !importedIDs.contains(dropped.id) {
        keychainStore.deleteKey(for: dropped.id)
      }
      let reconciled = decoded.map { model -> CustomOCRModel in
        var copy = model
        copy.hasAPIKey = keychainStore.readKey(for: model.id) != nil
        return copy
      }
      guard let encoded = try? JSONEncoder().encode(reconciled) else { return }
      defaults.set(encoded, forKey: PreferencesKeys.ocrCustomModels)
    }
  }

  private static func collectAfterCapture(
    _ reader: inout SnapzyConfigurationReader,
    type: CaptureType,
    defaults: UserDefaults,
    mutations: inout [() -> Void]
  ) {
    let mapping: [(String, AfterCaptureAction)] = [
      ("save", .save),
      ("quick_access", .showQuickAccess),
      ("copy_file", .copyFile),
      ("open_annotate", .openAnnotate),
    ]

    for (key, action) in mapping {
      collectBool(&reader, "capture", "after", type.rawValue, key, mutations: &mutations) {
        PreferencesManager.shared.setAction(action, for: type, enabled: $0)
      }
    }

    // After `save`: when both are true, Ask wins and turns Save off.
    // Peek without `reader.bool`: the reads above / below already report non-boolean values.
    let section = ["capture", "after", type.rawValue]
    if reader.document.value(at: section + ["ask_save_as"])?.boolValue == true,
       reader.document.value(at: section + ["save"])?.boolValue == true {
      reader.warning(
        "capture.after.\(type.rawValue).save and ask_save_as can't both be true; ask_save_as wins and save is turned off"
      )
    }
    // AutomationStore tracks the standard defaults only; tests importing into
    // isolated defaults must not rewrite the user's after-capture settings.
    collectBool(&reader, "capture", "after", type.rawValue, "ask_save_as", mutations: &mutations) {
      guard defaults == UserDefaults.standard else { return }
      AutomationStore.shared.setAskSaveLocation($0, for: type)
    }
  }

  private static func collectBool(
    _ reader: inout SnapzyConfigurationReader,
    _ path: String...,
    mutations: inout [() -> Void],
    apply: @escaping (Bool) -> Void
  ) {
    guard let value = reader.bool(path) else { return }
    mutations.append { apply(value) }
  }

  private static func collectString(
    _ reader: inout SnapzyConfigurationReader,
    _ path: String...,
    mutations: inout [() -> Void],
    apply: @escaping (String) -> Void
  ) {
    guard let value = reader.string(path) else { return }
    mutations.append { apply(value) }
  }

  private static func collectEnumString(
    _ reader: inout SnapzyConfigurationReader,
    _ path: String...,
    allowed: [String],
    mutations: inout [() -> Void],
    apply: @escaping (String) -> Void
  ) {
    guard let value = reader.string(path) else { return }
    guard allowed.contains(value) else {
      reader.error("\(path.joined(separator: ".")) must be one of: \(allowed.joined(separator: ", "))")
      return
    }
    mutations.append { apply(value) }
  }

  private static func collectInt(
    _ reader: inout SnapzyConfigurationReader,
    _ path: String...,
    range: ClosedRange<Int>,
    mutations: inout [() -> Void],
    apply: @escaping (Int) -> Void
  ) {
    guard let value = reader.int(path) else { return }
    guard range.contains(value) else {
      reader.error("\(path.joined(separator: ".")) must be in \(range.lowerBound)...\(range.upperBound)")
      return
    }
    mutations.append { apply(value) }
  }

  private static func collectDouble(
    _ reader: inout SnapzyConfigurationReader,
    _ path: String...,
    range: ClosedRange<Double>,
    mutations: inout [() -> Void],
    apply: @escaping (Double) -> Void
  ) {
    guard let value = reader.double(path) else { return }
    guard range.contains(value) else {
      reader.error("\(path.joined(separator: ".")) must be in \(range.lowerBound)...\(range.upperBound)")
      return
    }
    mutations.append { apply(value) }
  }

  private static func appearanceMode(from value: String) -> AppearanceMode? {
    switch value.lowercased() {
    case "system": return .system
    case "light": return .light
    case "dark": return .dark
    default: return AppearanceMode(rawValue: value)
    }
  }

  private static func expandedPath(_ path: String) -> String {
    SnapzyConfigurationPaths.expandedUserPath(path)
  }
}
