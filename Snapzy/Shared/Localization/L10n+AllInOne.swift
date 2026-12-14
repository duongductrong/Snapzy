//
//  L10n+AllInOne.swift
//  Snapzy
//
//  Localized strings for All-in-One Capture Mode (HUD, Precision Pill, Settings, Shortcuts).
//

import Foundation

extension L10n {
  nonisolated enum AllInOne {
    // MARK: - General / Entry Points
    static let title = string(
      "all-in-one.title",
      defaultValue: "All-in-One",
      comment: "All-in-One capture mode title"
    )
    static let captureTitle = string(
      "all-in-one.capture-title",
      defaultValue: "All-in-One Capture",
      comment: "Menu bar and shortcut title for All-in-One capture mode"
    )
    static let shortcutDescription = string(
      "all-in-one.shortcut-description",
      defaultValue: "Frame an area, window, or display first, then choose Screenshot, Record, GIF, Scroll, OCR, and more.",
      comment: "Subtitle for All-in-One shortcut in Settings"
    )
    static let hudAccessibility = string(
      "all-in-one.hud-accessibility",
      defaultValue: "All-in-One capture toolbar",
      comment: "Accessibility label for the All-in-One floating action bar"
    )
    static let precisionPillAccessibility = string(
      "all-in-one.precision-pill-accessibility",
      defaultValue: "Selection dimensions and aspect ratio controls",
      comment: "Accessibility label for the All-in-One top dimension pill"
    )

    // MARK: - Target Scopes
    static let scopeArea = string(
      "all-in-one.scope.area",
      defaultValue: "Area",
      comment: "Target scope label for rectangular area selection"
    )
    static let scopeWindow = string(
      "all-in-one.scope.window",
      defaultValue: "Window",
      comment: "Target scope label for application window selection"
    )
    static let scopeFullscreen = string(
      "all-in-one.scope.fullscreen",
      defaultValue: "Display",
      comment: "Target scope label for full display selection"
    )
    static let scopeAreaTooltip = string(
      "all-in-one.scope.area-tooltip",
      defaultValue: "Select an editable area",
      comment: "Tooltip for Area scope toggle"
    )
    static let scopeWindowTooltip = string(
      "all-in-one.scope.window-tooltip",
      defaultValue: "Pick a window (A)",
      comment: "Tooltip for Window scope toggle"
    )
    static let scopeFullscreenTooltip = string(
      "all-in-one.scope.fullscreen-tooltip",
      defaultValue: "Select full display (F)",
      comment: "Tooltip for Display scope toggle"
    )

    // MARK: - Actions (Full & Short Bar Labels)
    static let actionScreenshot = string(
      "all-in-one.action.screenshot",
      defaultValue: "Screenshot",
      comment: "All-in-One action title: capture screenshot"
    )
    static let actionScreenshotShort = string(
      "all-in-one.action.screenshot-short",
      defaultValue: "Capture",
      comment: "Short bar label for Screenshot action"
    )
    static let actionRecordVideo = string(
      "all-in-one.action.record-video",
      defaultValue: "Record Video",
      comment: "All-in-One action title: record video"
    )
    static let actionRecordVideoShort = string(
      "all-in-one.action.record-video-short",
      defaultValue: "Record",
      comment: "Short bar label for Record Video action"
    )
    static let actionRecordGIF = string(
      "all-in-one.action.record-gif",
      defaultValue: "Record GIF",
      comment: "All-in-One action title: record GIF"
    )
    static let actionRecordGIFShort = string(
      "all-in-one.action.record-gif-short",
      defaultValue: "GIF",
      comment: "Short bar label for Record GIF action"
    )
    static let actionScrollingCapture = string(
      "all-in-one.action.scrolling",
      defaultValue: "Scrolling Capture",
      comment: "All-in-One action title: scrolling capture"
    )
    static let actionScrollingCaptureShort = string(
      "all-in-one.action.scrolling-short",
      defaultValue: "Scroll",
      comment: "Short bar label for Scrolling Capture action"
    )
    static let actionCaptureText = string(
      "all-in-one.action.capture-text",
      defaultValue: "Capture Text (OCR)",
      comment: "All-in-One action title: OCR text recognition"
    )
    static let actionCaptureTextShort = string(
      "all-in-one.action.capture-text-short",
      defaultValue: "Text",
      comment: "Short bar label for Capture Text action"
    )
    static let actionAnnotate = string(
      "all-in-one.action.annotate",
      defaultValue: "Capture & Annotate",
      comment: "All-in-One action title: capture and open Annotate window"
    )
    static let actionAnnotateShort = string(
      "all-in-one.action.annotate-short",
      defaultValue: "Annotate",
      comment: "Short bar label for Annotate action"
    )
    static let actionTranslate = string(
      "all-in-one.action.translate",
      defaultValue: "Translate Text",
      comment: "All-in-One action title: capture and translate text"
    )
    static let actionTranslateShort = string(
      "all-in-one.action.translate-short",
      defaultValue: "Translate",
      comment: "Short bar label for Translate action"
    )
    static let actionObjectCutout = string(
      "all-in-one.action.object-cutout",
      defaultValue: "Object Cutout",
      comment: "All-in-One action title: extract foreground subject"
    )
    static let actionObjectCutoutShort = string(
      "all-in-one.action.object-cutout-short",
      defaultValue: "Cutout",
      comment: "Short bar label for Object Cutout action"
    )
    static let actionDelayedCapture = string(
      "all-in-one.action.delayed",
      defaultValue: "Delayed Capture",
      comment: "All-in-One action title: self-timer capture"
    )
    static let actionDelayedCaptureShort = string(
      "all-in-one.action.delayed-short",
      defaultValue: "Timer",
      comment: "Short bar label for Delayed Capture action"
    )
    static let actionCopyImage = string(
      "all-in-one.action.copy-image",
      defaultValue: "Copy Image",
      comment: "All-in-One action title: copy selection straight to clipboard"
    )
    static let actionCopyImageShort = string(
      "all-in-one.action.copy-image-short",
      defaultValue: "Copy",
      comment: "Short bar label for Copy Image action"
    )
    static let actionPinToScreen = string(
      "all-in-one.action.pin",
      defaultValue: "Pin to Screen",
      comment: "All-in-One action title: capture and pin floating window"
    )
    static let actionPinToScreenShort = string(
      "all-in-one.action.pin-short",
      defaultValue: "Pin",
      comment: "Short bar label for Pin action"
    )

    // MARK: - HUD & Precision Pill Controls
    static let moreActionsTooltip = string(
      "all-in-one.hud.more-tooltip",
      defaultValue: "More actions & options",
      comment: "Tooltip for the All-in-One overflow button"
    )
    static let customizeAction = string(
      "all-in-one.hud.customize",
      defaultValue: "Customize All-in-One…",
      comment: "Overflow menu action opening All-in-One preferences"
    )
    static let recallLastArea = string(
      "all-in-one.hud.recall-last-area",
      defaultValue: "Restore Last Selection",
      comment: "Button/menu item restoring the previous selection rect"
    )
    static let lockAspectRatio = string(
      "all-in-one.hud.lock-aspect-ratio",
      defaultValue: "Lock Aspect Ratio",
      comment: "Toggle locking the selection aspect ratio"
    )
    static let unlockAspectRatio = string(
      "all-in-one.hud.unlock-aspect-ratio",
      defaultValue: "Unlock Aspect Ratio",
      comment: "Toggle unlocking the selection aspect ratio"
    )
    static let exactSizePopoverTitle = string(
      "all-in-one.precision.title",
      defaultValue: "Selection Geometry",
      comment: "Title of the exact dimensions and aspect ratio popover"
    )
    static let exactWidthLabel = string(
      "all-in-one.precision.width",
      defaultValue: "Width",
      comment: "Width label in exact dimensions popover"
    )
    static let exactHeightLabel = string(
      "all-in-one.precision.height",
      defaultValue: "Height",
      comment: "Height label in exact dimensions popover"
    )
    static let aspectRatioLabel = string(
      "all-in-one.precision.aspect-ratio",
      defaultValue: "Aspect Ratio",
      comment: "Aspect ratio section label in exact dimensions popover"
    )
    static let aspectPresetFree = string(
      "all-in-one.precision.preset-free",
      defaultValue: "Free",
      comment: "Unlocked aspect ratio preset"
    )
    static let unitLabel = string(
      "all-in-one.precision.unit",
      defaultValue: "Units",
      comment: "Coordinate unit picker label (pt / px)"
    )
    static let unitPoints = string(
      "all-in-one.precision.unit-points",
      defaultValue: "Points (pt)",
      comment: "Points unit display option"
    )
    static let unitPixels = string(
      "all-in-one.precision.unit-pixels",
      defaultValue: "Pixels (px)",
      comment: "Pixels unit display option"
    )
    static let applyDimensions = string(
      "all-in-one.precision.apply",
      defaultValue: "Apply",
      comment: "Button applying typed width and height"
    )
    static let centerOnDisplay = string(
      "all-in-one.precision.center",
      defaultValue: "Center on Display",
      comment: "Button centering the selection rectangle on the current display"
    )
    static let unsupportedScrollingFullscreen = string(
      "all-in-one.unsupported.scrolling-fullscreen",
      defaultValue: "Scrolling Capture requires a single-display area or window.",
      comment: "Tooltip when Scrolling Capture is disabled in All-in-One"
    )
    static let unsupportedCutoutOS = string(
      "all-in-one.unsupported.cutout-os",
      defaultValue: "Object Cutout requires macOS 14 or later.",
      comment: "Tooltip when Object Cutout is unavailable on macOS 13"
    )
    static let unsupportedMultiDisplayRecord = string(
      "all-in-one.hint.multi-display-record",
      defaultValue: "Captures the display containing the largest portion of the selection.",
      comment: "Tooltip hint when recording a cross-display selection"
    )

    // MARK: - Settings Pane
    static let settingsAppearanceSection = string(
      "all-in-one.settings.appearance-section",
      defaultValue: "Appearance & Layout",
      comment: "Settings section title for All-in-One appearance"
    )
    static let settingsDisplayStyle = string(
      "all-in-one.settings.display-style",
      defaultValue: "Toolbar Style",
      comment: "Setting title for All-in-One HUD display style"
    )
    static let settingsDisplayStyleDescription = string(
      "all-in-one.settings.display-style-description",
      defaultValue: "Choose how actions are rendered on the floating Liquid Glass bar.",
      comment: "Setting description for All-in-One display style"
    )
    static let styleIconAndLabel = string(
      "all-in-one.style.icon-and-label",
      defaultValue: "Stacked Tiles",
      comment: "Display style showing calm vertical icon-over-label glass tiles"
    )
    static let styleCompactPill = string(
      "all-in-one.style.compact-pill",
      defaultValue: "Compact Pills",
      comment: "Display style showing compact horizontal icon and label pills"
    )
    static let styleIconOnly = string(
      "all-in-one.style.icon-only",
      defaultValue: "Icons Only",
      comment: "Display style showing compact icon buttons only"
    )
    static let styleIconAndKeycap = string(
      "all-in-one.style.icon-and-keycap",
      defaultValue: "Icon & Keycap",
      comment: "Display style showing icon with single-key accelerator badge"
    )
    static let settingsShowScopeSwitcher = string(
      "all-in-one.settings.show-scope-switcher",
      defaultValue: "Show target scope switcher",
      comment: "Toggle for Area / Window / Display switcher on All-in-One bar"
    )
    static let settingsShowScopeSwitcherDesc = string(
      "all-in-one.settings.show-scope-switcher-desc",
      defaultValue: "Switch between Area, Window, and Display without restarting the capture.",
      comment: "Description for target scope switcher toggle"
    )
    static let moreShort = string(
      "all-in-one.hud.more-short",
      defaultValue: "More",
      comment: "Short label under the overflow (more options) button in the All-in-One toolbar"
    )
    static let scopeMenuTitle = string(
      "all-in-one.hud.scope-menu-title",
      defaultValue: "Capture Target",
      comment: "Header of the capture target dropdown (Area, Window, Display)"
    )
    static func scopeDropdownTooltip(_ scope: String) -> String {
      L10n.format(
        "all-in-one.hud.scope-dropdown-tooltip",
        defaultValue: "Capture target: %@ — click to change",
        comment: "Tooltip for the capture target dropdown; %@ is the current target",
        scope
      )
    }
    static func ratioDropdownTooltip(_ ratio: String) -> String {
      L10n.format(
        "all-in-one.hud.ratio-dropdown-tooltip",
        defaultValue: "Aspect ratio: %@ — click to change",
        comment: "Tooltip for the aspect ratio dropdown; %@ is the current ratio",
        ratio
      )
    }
    static let settingsShowPrecisionPill = string(
      "all-in-one.settings.show-precision-pill",
      defaultValue: "Show dimensions & ratio pod",
      comment: "Toggle for the companion dimensions & aspect ratio glass pod"
    )
    static let settingsShowPrecisionPillDesc = string(
      "all-in-one.settings.show-precision-pill-desc",
      defaultValue: "Display inline editable W × H fields, unit toggle, aspect ratio lock, and last-area restore beside the main bar.",
      comment: "Description for dimensions & ratio pod toggle"
    )
    static let settingsShowOverflowMenu = string(
      "all-in-one.settings.show-overflow-menu",
      defaultValue: "Show overflow menu (⋯)",
      comment: "Toggle for overflow menu containing hidden actions"
    )
    static let settingsShowOverflowMenuDesc = string(
      "all-in-one.settings.show-overflow-menu-desc",
      defaultValue: "Keep hidden actions and quick customization reachable from the bar.",
      comment: "Description for overflow menu toggle"
    )

    static let settingsActionsSection = string(
      "all-in-one.settings.actions-section",
      defaultValue: "Visible Actions & Shortcuts",
      comment: "Settings section title for customizing visible All-in-One actions"
    )
    static let settingsActionsDescription = string(
      "all-in-one.settings.actions-description",
      defaultValue: "Drag to reorder, toggle which actions appear directly on the bar, and customize single-key accelerators while framing. Hidden actions stay available in the ⋯ menu.",
      comment: "Description for All-in-One action customizer"
    )
    static let settingsTooManyActionsHint = string(
      "all-in-one.settings.too-many-actions-hint",
      defaultValue: "Showing more than 7 labeled actions can make the bar wide on smaller screens. Consider switching to Icons Only or keeping secondary actions in ⋯.",
      comment: "Soft guidance shown when many labeled actions are visible"
    )
    static let settingsKeyPlaceholder = string(
      "all-in-one.settings.key-placeholder",
      defaultValue: "Key",
      comment: "Placeholder for single-key accelerator field"
    )
    static let settingsKeyConflictTooltip = string(
      "all-in-one.settings.key-conflict-tooltip",
      defaultValue: "Already used by another All-in-One action or scope key",
      comment: "Tooltip when a chosen single-key accelerator collides"
    )
    static let settingsResetButton = string(
      "all-in-one.settings.reset",
      defaultValue: "Reset All-in-One Defaults",
      comment: "Button resetting All-in-One customization to factory defaults"
    )

    static let settingsBehaviorSection = string(
      "all-in-one.settings.behavior-section",
      defaultValue: "Behavior",
      comment: "Settings section title for All-in-One behavior"
    )
    static let settingsEntryMode = string(
      "all-in-one.settings.entry-mode",
      defaultValue: "On launch",
      comment: "Setting title for All-in-One initial launch behavior"
    )
    static let settingsEntryModeDesc = string(
      "all-in-one.settings.entry-mode-desc",
      defaultValue: "Start with a fresh crosshair selection or immediately reopen your last captured area.",
      comment: "Setting description for All-in-One launch behavior"
    )
    static let entryDrawFirst = string(
      "all-in-one.entry.draw-first",
      defaultValue: "Draw new selection",
      comment: "Entry mode: draw selection first"
    )
    static let entryRestoreLast = string(
      "all-in-one.entry.restore-last",
      defaultValue: "Restore last selection",
      comment: "Entry mode: restore previous area immediately"
    )
    static let settingsRememberLastArea = string(
      "all-in-one.settings.remember-last-area",
      defaultValue: "Remember last selection",
      comment: "Toggle to save All-in-One area selections into shared last area"
    )
    static let settingsRememberLastAreaDesc = string(
      "all-in-one.settings.remember-last-area-desc",
      defaultValue: "Shares your most recent region with Area Capture so you can recall it anytime.",
      comment: "Description for remember last selection toggle"
    )
    static let settingsRecordBehavior = string(
      "all-in-one.settings.record-behavior",
      defaultValue: "When choosing Record or GIF",
      comment: "Setting title for Record action behavior in All-in-One"
    )
    static let settingsRecordBehaviorDesc = string(
      "all-in-one.settings.record-behavior-desc",
      defaultValue: "Open the recording setup bar to adjust audio and camera, or begin recording right away with saved settings.",
      comment: "Setting description for Record action behavior"
    )
    static let recordOpenControls = string(
      "all-in-one.record.open-controls",
      defaultValue: "Open Recording Controls",
      comment: "Record behavior: hand off to pre-record setup toolbar"
    )
    static let recordStartImmediately = string(
      "all-in-one.record.start-immediately",
      defaultValue: "Start Recording Immediately",
      comment: "Record behavior: start recording immediately with saved prefs"
    )
    static let settingsDoubleClick = string(
      "all-in-one.settings.double-click",
      defaultValue: "Double-click inside selection",
      comment: "Setting title for double-clicking inside the All-in-One region"
    )
    static let settingsDoubleClickDesc = string(
      "all-in-one.settings.double-click-desc",
      defaultValue: "Optionally run an immediate action when double-clicking inside the framed area.",
      comment: "Setting description for double-click action"
    )
    static let doubleClickNone = string(
      "all-in-one.double-click.none",
      defaultValue: "Do Nothing",
      comment: "Double-click option: disabled"
    )
    static let settingsReturnAction = string(
      "all-in-one.settings.return-action",
      defaultValue: "Return key (↩) action",
      comment: "Setting title for pressing Return while framing"
    )
    static let settingsReturnActionDesc = string(
      "all-in-one.settings.return-action-desc",
      defaultValue: "Action run when pressing Return while framing. The chosen action is marked ↩ in the list above.",
      comment: "Setting description for the Return key action"
    )
    static let returnActionFirstVisible = string(
      "all-in-one.return.first-visible",
      defaultValue: "First Visible Action",
      comment: "Return key option: trigger first visible action on dock"
    )
    static let settingsConfigureShortcut = string(
      "all-in-one.settings.configure-shortcut",
      defaultValue: "Configure Shortcut…",
      comment: "Button jumping to Settings -> Shortcuts"
    )
    static let previewCaption = string(
      "all-in-one.settings.preview-caption",
      defaultValue: "Live preview of your floating Liquid Glass All-in-One bar",
      comment: "Caption under the interactive All-in-One preview in Settings"
    )
  }
}
