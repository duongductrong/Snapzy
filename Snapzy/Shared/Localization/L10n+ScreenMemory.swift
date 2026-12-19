//
//  L10n+ScreenMemory.swift
//  Snapzy
//

import Foundation

extension L10n {
  nonisolated enum ScreenMemory {
    static var title: String {
      L10n.string("screen-memory.title", defaultValue: "Screen Memory", comment: "Screen Memory feature name")
    }

    static var menuCapture: String {
      L10n.string("screen-memory.menu-capture", defaultValue: "Capture Memory Card", comment: "Menu bar action: start Screen Memory capture")
    }

    static var menuScrolling: String {
      L10n.string("screen-memory.menu-scrolling", defaultValue: "Scrolling Memory Card", comment: "Menu bar action: start scrolling Screen Memory capture")
    }

    static var menuHideAll: String {
      L10n.string("screen-memory.menu-hide-all", defaultValue: "Hide All Cards", comment: "Menu bar action: hide all Screen Memory cards and docks")
    }

    static var menuShowAll: String {
      L10n.string("screen-memory.menu-show-all", defaultValue: "Show All Cards", comment: "Menu bar action: show all Screen Memory cards and docks")
    }

    static var shortcutTitle: String {
      L10n.string("screen-memory.shortcut-title", defaultValue: "Screen Memory", comment: "Shortcuts settings row title for Screen Memory")
    }

    static var shortcutDescription: String {
      L10n.string(
        "screen-memory.shortcut-description",
        defaultValue: "Capture floating Image or editable Text Memory Cards",
        comment: "Shortcuts settings row description for Screen Memory"
      )
    }

    static var modeImage: String {
      L10n.string("screen-memory.mode-image", defaultValue: "Image", comment: "Screen Memory capture mode: image card")
    }

    static var modeText: String {
      L10n.string("screen-memory.mode-text", defaultValue: "Text", comment: "Screen Memory capture mode: OCR text card")
    }

    static var modeScroll: String {
      L10n.string("screen-memory.mode-scroll", defaultValue: "Scrolling", comment: "Screen Memory capture mode badge: scrolling capture armed")
    }

    static var overlayHint: String {
      L10n.string(
        "screen-memory.overlay-hint",
        defaultValue: "Tab / Scroll: Mode  ·  S: Scrolling  ·  Esc: Cancel",
        comment: "Bottom keycap hint in Screen Memory capture overlay"
      )
    }

    static var overlayHintScrolling: String {
      L10n.string(
        "screen-memory.overlay-hint-scrolling",
        defaultValue: "Drag a region to start Scrolling Memory Card  ·  S: Normal  ·  Esc: Cancel",
        comment: "Bottom keycap hint in Screen Memory capture overlay when scrolling capture is armed"
      )
    }

    static var permissionRequired: String {
      L10n.string(
        "screen-memory.permission-required",
        defaultValue: "Screen Recording permission is required for Screen Memory.",
        comment: "Toast warning when Screen Recording permission is missing"
      )
    }

    static var actionClose: String {
      L10n.string("screen-memory.action-close", defaultValue: "Move to Notes", comment: "Tooltip for closing a floating card into Snapzy Notes")
    }

    static var actionPalette: String {
      L10n.string("screen-memory.action-palette", defaultValue: "Card Color", comment: "Tooltip for card color palette picker")
    }

    static var actionOpacity: String {
      L10n.string("screen-memory.action-opacity", defaultValue: "Opacity", comment: "Label for floating card opacity slider")
    }

    static var actionCopyText: String {
      L10n.string("screen-memory.action-copy-text", defaultValue: "Copy Text", comment: "Action to copy plain text from a Text Card")
    }

    static var actionTranslate: String {
      L10n.string("screen-memory.action-translate", defaultValue: "Translate", comment: "Action to translate a Text Card")
    }

    static var actionShowOriginal: String {
      L10n.string("screen-memory.action-show-original", defaultValue: "Original", comment: "Toggle pill showing original text before translation")
    }

    static var actionShowTranslated: String {
      L10n.string("screen-memory.action-show-translated", defaultValue: "Translated", comment: "Toggle pill showing translated text")
    }

    static var actionApplyTranslation: String {
      L10n.string("screen-memory.action-apply-translation", defaultValue: "Apply", comment: "Replace card text with translated preview")
    }

    static var editorPlaceholder: String {
      L10n.string(
        "screen-memory.editor-placeholder",
        defaultValue: "Start typing… Try [] for checklists or 2 + 2 =",
        comment: "Placeholder shown inside an empty Text Memory Card"
      )
    }

    static var ocrReading: String {
      L10n.string("screen-memory.ocr-reading", defaultValue: "Reading text…", comment: "Status shown inside a Text Card while OCR runs")
    }

    static var ocrEmpty: String {
      L10n.string("screen-memory.ocr-empty", defaultValue: "No text detected — tap to type", comment: "Fallback hint when OCR finds no text")
    }

    static var toastCopied: String {
      L10n.string("screen-memory.toast-copied", defaultValue: "Copied to clipboard", comment: "Toast confirmation when card content is copied")
    }

    static var toastTranslateUnavailable: String {
      L10n.string(
        "screen-memory.toast-translate-unavailable",
        defaultValue: "Translation requires macOS 15 or a configured AI engine.",
        comment: "Toast warning when no translation engine is available"
      )
    }

    static var settingsPreviewCards: String {
      L10n.string("screen-memory.settings-preview-cards", defaultValue: "Floating Cards", comment: "Screen Memory Settings preview segment: floating cards scene")
    }

    static var settingsPreviewCapture: String {
      L10n.string("screen-memory.settings-preview-capture", defaultValue: "Capture Frame", comment: "Screen Memory Settings preview segment: capture overlay scene")
    }

    static var settingsSectionCapture: String {
      L10n.string("screen-memory.settings-section-capture", defaultValue: "Capture", comment: "Screen Memory Settings section header: capture")
    }

    static var settingsSectionCards: String {
      L10n.string("screen-memory.settings-section-cards", defaultValue: "Floating Cards", comment: "Screen Memory Settings section header: floating cards")
    }

    static var settingsDefaultModeTitle: String {
      L10n.string("screen-memory.settings-default-mode-title", defaultValue: "Default capture mode", comment: "Setting title: default Screen Memory capture mode")
    }

    static var settingsDefaultModeDescription: String {
      L10n.string(
        "screen-memory.settings-default-mode-desc",
        defaultValue: "Choose whether Screen Memory opens in your last used mode or always starts in Image or Text mode.",
        comment: "Setting description: default Screen Memory capture mode"
      )
    }

    static var settingsDefaultModeRemember: String {
      L10n.string("screen-memory.settings-default-mode-remember", defaultValue: "Remember Last", comment: "Picker option: remember last capture mode")
    }

    static var settingsPillSideTitle: String {
      L10n.string("screen-memory.settings-pill-side-title", defaultValue: "Mode pill position", comment: "Setting title: capture crosshair mode pill side")
    }

    static var settingsPillSideDescription: String {
      L10n.string(
        "screen-memory.settings-pill-side-desc",
        defaultValue: "Choose which side of the capture crosshair the curved Image/Text mode pill hugs.",
        comment: "Setting description: capture crosshair mode pill side"
      )
    }

    static var settingsPillSideLeft: String {
      L10n.string("screen-memory.settings-pill-side-left", defaultValue: "Left of Crosshair", comment: "Picker option: place mode pill on left of crosshair")
    }

    static var settingsPillSideRight: String {
      L10n.string("screen-memory.settings-pill-side-right", defaultValue: "Right of Crosshair", comment: "Picker option: place mode pill on right of crosshair")
    }

    static var settingsShortcutTitle: String {
      L10n.string("screen-memory.settings-shortcut-title", defaultValue: "Capture shortcut", comment: "Setting title: Screen Memory global shortcut")
    }

    static var settingsShortcutDescription: String {
      L10n.string(
        "screen-memory.settings-shortcut-desc",
        defaultValue: "Global hotkey to launch the Screen Memory capture overlay.",
        comment: "Setting description: Screen Memory global shortcut"
      )
    }

    static var settingsShortcutCustomize: String {
      L10n.string("screen-memory.settings-shortcut-customize", defaultValue: "Customize…", comment: "Button title to jump to Shortcuts tab")
    }

    static var settingsDefaultPaletteTitle: String {
      L10n.string("screen-memory.settings-default-palette-title", defaultValue: "Default note color", comment: "Setting title: default Text Memory Card palette")
    }

    static var settingsDefaultPaletteDescription: String {
      L10n.string(
        "screen-memory.settings-default-palette-desc",
        defaultValue: "Surface style applied to newly captured Text Cards and blank notes.",
        comment: "Setting description: default Text Memory Card palette"
      )
    }

    static var settingsDefaultOpacityTitle: String {
      L10n.string("screen-memory.settings-default-opacity-title", defaultValue: "Default card opacity", comment: "Setting title: default opacity for newly created cards")
    }

    static var settingsDefaultOpacityDescription: String {
      L10n.string(
        "screen-memory.settings-default-opacity-desc",
        defaultValue: "Initial transparency applied to newly created floating Image and Text Cards.",
        comment: "Setting description: default opacity for newly created cards"
      )
    }

    static var paletteGlass: String {
      L10n.string("screen-memory.palette-glass", defaultValue: "Glass", comment: "Card surface palette name: Liquid Glass")
    }

    static var palettePaper: String {
      L10n.string("screen-memory.palette-paper", defaultValue: "Paper", comment: "Card surface palette name: Paper white")
    }

    static var paletteMint: String {
      L10n.string("screen-memory.palette-mint", defaultValue: "Mint", comment: "Card surface palette name: Mint green")
    }

    static var paletteAmber: String {
      L10n.string("screen-memory.palette-amber", defaultValue: "Amber", comment: "Card surface palette name: Amber yellow")
    }

    static var paletteSky: String {
      L10n.string("screen-memory.palette-sky", defaultValue: "Sky", comment: "Card surface palette name: Sky blue")
    }

    static var paletteCoral: String {
      L10n.string("screen-memory.palette-coral", defaultValue: "Coral", comment: "Card surface palette name: Coral rose")
    }

    static func paletteName(_ palette: MemoryCardPalette) -> String {
      switch palette {
      case .glass: return paletteGlass
      case .paper: return palettePaper
      case .mint: return paletteMint
      case .amber: return paletteAmber
      case .sky: return paletteSky
      case .coral: return paletteCoral
      }
    }
  }
}
