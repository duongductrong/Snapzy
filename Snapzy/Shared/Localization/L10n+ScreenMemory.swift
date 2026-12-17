//
//  L10n+ScreenMemory.swift
//  Snapzy
//
//  Localized strings for Screen Memory capture, floating cards, edge dock,
//  and the unified Snapzy Notes window.
//

import Foundation

extension L10n {
  nonisolated enum ScreenMemory {
    static var title: String {
      L10n.string("screen-memory.title", defaultValue: "Screen Memory", comment: "Screen Memory feature name")
    }

    static var notesTitle: String {
      L10n.string("screen-memory.notes-title", defaultValue: "Snapzy Notes", comment: "Built-in Snapzy Notes window title")
    }

    static var menuCapture: String {
      L10n.string("screen-memory.menu-capture", defaultValue: "Capture Memory Card", comment: "Menu bar action: start Screen Memory capture")
    }

    static var menuNewNote: String {
      L10n.string("screen-memory.menu-new-note", defaultValue: "New Blank Note", comment: "Menu bar action: create a floating blank note card")
    }

    static var menuScrolling: String {
      L10n.string("screen-memory.menu-scrolling", defaultValue: "Scrolling Memory Card", comment: "Menu bar action: start scrolling Screen Memory capture")
    }

    static var menuOpenNotes: String {
      L10n.string("screen-memory.menu-open-notes", defaultValue: "Snapzy Notes…", comment: "Menu bar action: open Snapzy Notes window")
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

    static var actionLock: String {
      L10n.string("screen-memory.action-lock", defaultValue: "Lock Click-Through", comment: "Tooltip to lock floating card into click-through mode")
    }

    static var actionUnlock: String {
      L10n.string("screen-memory.action-unlock", defaultValue: "Unlock Card", comment: "Tooltip to unlock a click-through floating card")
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

    static var actionCopyMarkdown: String {
      L10n.string("screen-memory.action-copy-markdown", defaultValue: "Copy Markdown", comment: "Action to copy Markdown from a Text Card")
    }

    static var actionCopyImage: String {
      L10n.string("screen-memory.action-copy-image", defaultValue: "Copy Image", comment: "Action to copy image from an Image Card")
    }

    static var actionExtractText: String {
      L10n.string("screen-memory.action-extract-text", defaultValue: "Extract Text", comment: "Action to OCR an Image Card into a Text Card")
    }

    static var actionAnnotate: String {
      L10n.string("screen-memory.action-annotate", defaultValue: "Open in Annotate", comment: "Action to open an Image Card in Snapzy Annotate")
    }

    static var actionZoomMode: String {
      L10n.string("screen-memory.action-zoom-mode", defaultValue: "Zoom Image", comment: "Toggle internal zoom/pan mode on an Image Card")
    }

    static var actionResetZoom: String {
      L10n.string("screen-memory.action-reset-zoom", defaultValue: "Reset Zoom", comment: "Reset internal image zoom back to 100%")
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

    static var actionAddChecklist: String {
      L10n.string("screen-memory.action-add-checklist", defaultValue: "Add Checklist Item", comment: "Action to insert a checklist item into a Text Card")
    }

    static var actionAddDivider: String {
      L10n.string("screen-memory.action-add-divider", defaultValue: "Insert Divider", comment: "Action to insert a wavy divider into a Text Card")
    }

    static var actionDockLeft: String {
      L10n.string("screen-memory.action-dock-left", defaultValue: "Dock to Left Edge", comment: "Action to dock a floating card to the left bezel")
    }

    static var actionDockRight: String {
      L10n.string("screen-memory.action-dock-right", defaultValue: "Dock to Right Edge", comment: "Action to dock a floating card to the right bezel")
    }

    static var actionFloat: String {
      L10n.string("screen-memory.action-float", defaultValue: "Float on Desktop", comment: "Action to restore a card as a floating desktop card")
    }

    static var actionPinNote: String {
      L10n.string("screen-memory.action-pin-note", defaultValue: "Pin in Notes", comment: "Action to pin an item at the top of Snapzy Notes")
    }

    static var actionUnpinNote: String {
      L10n.string("screen-memory.action-unpin-note", defaultValue: "Unpin", comment: "Action to unpin an item in Snapzy Notes")
    }

    static var actionOpenInNotes: String {
      L10n.string("screen-memory.action-open-in-notes", defaultValue: "Open in Snapzy Notes", comment: "Action to inspect a card inside Snapzy Notes")
    }

    static var actionShare: String {
      L10n.string("screen-memory.action-share", defaultValue: "Share…", comment: "Action to open macOS Share sheet for a note or image")
    }

    static var actionDelete: String {
      L10n.string("screen-memory.action-delete", defaultValue: "Delete Permanently", comment: "Action to permanently remove a note or capture")
    }

    static var actionUndo: String {
      L10n.string("screen-memory.action-undo", defaultValue: "Undo", comment: "Button inside Undo toast after shaking or closing a card")
    }

    static var actionNewNote: String {
      L10n.string("screen-memory.action-new-note", defaultValue: "New Note", comment: "Toolbar button in Snapzy Notes to create a note")
    }

    static var dragHint: String {
      L10n.string("screen-memory.drag-hint", defaultValue: "Drag", comment: "Compact drag-out chip label on floating Image Cards")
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

    static var untitledNote: String {
      L10n.string("screen-memory.untitled-note", defaultValue: "Untitled Note", comment: "Fallback title for an empty note")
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

    static var toastArchived: String {
      L10n.string("screen-memory.toast-archived", defaultValue: "Moved to Snapzy Notes", comment: "Undo toast message when a card is dismissed")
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

    static var calcInsertHint: String {
      L10n.string("screen-memory.calc-insert-hint", defaultValue: "Click to insert result", comment: "Tooltip on inline calculator result pill")
    }

    static var notesSearchPlaceholder: String {
      L10n.string("screen-memory.notes-search-placeholder", defaultValue: "Search notes and captures", comment: "Search field placeholder in Snapzy Notes sidebar")
    }

    static var notesFilterAll: String {
      L10n.string("screen-memory.notes-filter-all", defaultValue: "All", comment: "Snapzy Notes filter tab: all cards")
    }

    static var notesFilterActive: String {
      L10n.string("screen-memory.notes-filter-active", defaultValue: "Active", comment: "Snapzy Notes filter tab: floating or docked cards")
    }

    static var notesFilterNotes: String {
      L10n.string("screen-memory.notes-filter-notes", defaultValue: "Notes", comment: "Snapzy Notes filter tab: text cards only")
    }

    static var notesFilterImages: String {
      L10n.string("screen-memory.notes-filter-images", defaultValue: "Images", comment: "Snapzy Notes filter tab: image cards only")
    }

    static var notesStatusFloating: String {
      L10n.string("screen-memory.notes-status-floating", defaultValue: "Floating", comment: "Badge showing a card is currently floating on desktop")
    }

    static var notesStatusDocked: String {
      L10n.string("screen-memory.notes-status-docked", defaultValue: "Docked", comment: "Badge showing a card is currently docked to a screen edge")
    }

    static var notesEmptyTitle: String {
      L10n.string("screen-memory.notes-empty-title", defaultValue: "No notes yet", comment: "Empty state title in Snapzy Notes sidebar")
    }

    static var notesEmptySubtitle: String {
      L10n.string(
        "screen-memory.notes-empty-subtitle",
        defaultValue: "Capture with Screen Memory or press ⌘N to start a note.",
        comment: "Empty state subtitle in Snapzy Notes sidebar"
      )
    }

    static var notesNoResults: String {
      L10n.string("screen-memory.notes-no-results", defaultValue: "No matching items", comment: "Empty search result label in Snapzy Notes")
    }

    static var notesSelectPrompt: String {
      L10n.string("screen-memory.notes-select-prompt", defaultValue: "Select a note or image to view", comment: "Empty detail pane prompt in Snapzy Notes")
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
