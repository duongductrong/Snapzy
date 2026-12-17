//
//  MemoryNotesWindowController.swift
//  Snapzy
//
//  Native macOS Liquid Glass window hosting the unified Snapzy Notes library.
//  Handles keyboard navigation (Up/Down, Cmd+N, Cmd+F, Cmd+Backspace) and clean
//  activation policy handoff with Snapzy's menu bar accessory mode.
//

import AppKit
import Carbon.HIToolbox
import SwiftUI

@MainActor
final class MemoryNotesWindowController: NSObject, NSWindowDelegate {
  private let store: ScreenMemoryStore
  private let viewModel = MemoryNotesViewModel()
  private let onNewNote: () -> UUID
  private let onFloatCard: (UUID) -> Void
  private let onArchiveCard: (UUID) -> Void
  private let onExtractText: (UUID) -> Void
  private let onOpenInAnnotate: (UUID) -> Void
  private let onDeletePermanently: (UUID) -> Void
  private let onUndoDismissal: () -> Void

  private var window: MemoryNotesWindow?

  init(
    store: ScreenMemoryStore,
    onNewNote: @escaping () -> UUID,
    onFloatCard: @escaping (UUID) -> Void,
    onArchiveCard: @escaping (UUID) -> Void,
    onExtractText: @escaping (UUID) -> Void,
    onOpenInAnnotate: @escaping (UUID) -> Void,
    onDeletePermanently: @escaping (UUID) -> Void,
    onUndoDismissal: @escaping () -> Void
  ) {
    self.store = store
    self.onNewNote = onNewNote
    self.onFloatCard = onFloatCard
    self.onArchiveCard = onArchiveCard
    self.onExtractText = onExtractText
    self.onOpenInAnnotate = onOpenInAnnotate
    self.onDeletePermanently = onDeletePermanently
    self.onUndoDismissal = onUndoDismissal
    super.init()
  }

  // Explicit and nonisolated: see #668.
  nonisolated deinit {}

  func show(selecting cardID: UUID? = nil) {
    if let cardID {
      viewModel.selectedCardID = cardID
    } else if viewModel.selectedCardID == nil {
      viewModel.selectedCardID = store.allNotesOrdered.first?.id
    }

    if NSApp.activationPolicy() != .regular {
      NSApp.setActivationPolicy(.regular)
    }

    let win = ensureWindow()
    win.makeKeyAndOrderFront(nil)
    NSApp.activate(ignoringOtherApps: true)
  }

  func close() {
    window?.close()
  }

  private func ensureWindow() -> MemoryNotesWindow {
    if let existing = window {
      return existing
    }

    let screenFrame = (NSScreen.main ?? NSScreen.screens.first)?.visibleFrame
      ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
    let size = CGSize(width: 840, height: 560)
    let frame = CGRect(
      x: round(screenFrame.midX - size.width * 0.5),
      y: round(screenFrame.midY - size.height * 0.5),
      width: size.width,
      height: size.height
    )

    let created = MemoryNotesWindow(contentRect: frame)
    created.title = L10n.ScreenMemory.notesTitle
    created.delegate = self
    created.onKeyDown = { [weak self] event in
      self?.handleKeyDown(event) ?? false
    }
    CaptureChromeWindowRegistry.configureAppWindow(created)

    let rootView = MemoryNotesView(
      store: store,
      viewModel: viewModel,
      onNewNote: { [weak self] in
        guard let self else { return }
        let createdID = self.onNewNote()
        self.viewModel.selectedCardID = createdID
      },
      onFloatCard: onFloatCard,
      onArchiveCard: onArchiveCard,
      onExtractText: onExtractText,
      onOpenInAnnotate: onOpenInAnnotate,
      onDeletePermanently: onDeletePermanently
    )
    created.contentView = NSHostingView(rootView: rootView)
    window = created
    return created
  }

  // MARK: - Keyboard Navigation

  private func handleKeyDown(_ event: NSEvent) -> Bool {
    let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])

    // Cmd+N -> New note
    if modifiers == .command, Int(event.keyCode) == kVK_ANSI_N {
      let createdID = onNewNote()
      viewModel.selectedCardID = createdID
      return true
    }

    // Cmd+F -> Focus search bar
    if modifiers == .command, Int(event.keyCode) == kVK_ANSI_F {
      viewModel.focusSearchTrigger += 1
      return true
    }

    // Cmd+Backspace -> Delete selected item ONLY when focus is not inside a text editor or search field.
    if modifiers == .command,
       Int(event.keyCode) == kVK_Delete,
       !(window?.firstResponder is NSTextView) {
      if let selectedID = viewModel.selectedCardID {
        let cards = viewModel.filteredCards(from: store)
        let idx = cards.firstIndex(where: { $0.id == selectedID })
        onDeletePermanently(selectedID)
        let remaining = viewModel.filteredCards(from: store)
        if let idx, !remaining.isEmpty {
          viewModel.selectedCardID = remaining[min(idx, remaining.count - 1)].id
        } else {
          viewModel.selectedCardID = remaining.first?.id
        }
        return true
      }
    }

    // Cmd+Z -> Restore last archived card when focus is not inside a text editor.
    if modifiers == .command,
       Int(event.keyCode) == kVK_ANSI_Z,
       !(window?.firstResponder is NSTextView),
       store.canUndoDismissal {
      onUndoDismissal()
      return true
    }

    // Up / Down arrows navigate the list when not actively editing a text field
    if modifiers.isEmpty, !(window?.firstResponder is NSTextView) {
      let list = viewModel.filteredCards(from: store)
      guard !list.isEmpty else { return false }
      if Int(event.keyCode) == kVK_DownArrow {
        if let current = viewModel.selectedCardID,
           let idx = list.firstIndex(where: { $0.id == current }),
           idx + 1 < list.count {
          viewModel.selectedCardID = list[idx + 1].id
        } else {
          viewModel.selectedCardID = list.first?.id
        }
        return true
      }
      if Int(event.keyCode) == kVK_UpArrow {
        if let current = viewModel.selectedCardID,
           let idx = list.firstIndex(where: { $0.id == current }),
           idx - 1 >= 0 {
          viewModel.selectedCardID = list[idx - 1].id
        } else {
          viewModel.selectedCardID = list.first?.id
        }
        return true
      }
    }

    return false
  }

  // MARK: - NSWindowDelegate

  func windowWillClose(_ notification: Notification) {
    guard let closingWindow = notification.object as? NSWindow else { return }
    CaptureChromeWindowRegistry.shared.unregister(closingWindow)
    window = nil
    NSApp.revertActivationPolicyToAccessoryIfNeeded(excluding: closingWindow)
  }
}

@MainActor
private final class MemoryNotesWindow: NSWindow {
  var onKeyDown: ((NSEvent) -> Bool)?

  init(contentRect: CGRect) {
    super.init(
      contentRect: contentRect,
      styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
      backing: .buffered,
      defer: false
    )
    minSize = NSSize(width: 700, height: 460)
    titleVisibility = .hidden
    titlebarAppearsTransparent = true
    isMovableByWindowBackground = true
    backgroundColor = .clear
    isOpaque = false
    isReleasedWhenClosed = false
    // LiquidGlassWindowBackdrop renders a dark scrim; pin Dark Aqua so adaptive inks stay legible in Light Mode.
    appearance = NSAppearance(named: .darkAqua)
  }

  // Explicit and nonisolated: see #668.
  nonisolated deinit {}

  override func performKeyEquivalent(with event: NSEvent) -> Bool {
    if let textView = firstResponder as? NSTextView {
      if textView.performKeyEquivalent(with: event) {
        return true
      }
      // Also handle standard Edit shortcuts for SwiftUI TextField field editors (e.g. sidebar search).
      let modifiers = event.modifierFlags.intersection([.command, .shift, .option, .control])
      let key = event.charactersIgnoringModifiers?.lowercased()
      let code = Int(event.keyCode)
      if modifiers == .command {
        if key == "a" || code == kVK_ANSI_A {
          textView.selectAll(nil)
          return true
        }
        if key == "c" || code == kVK_ANSI_C {
          textView.copy(nil)
          return true
        }
        if key == "x" || code == kVK_ANSI_X {
          textView.cut(nil)
          return true
        }
        if key == "v" || code == kVK_ANSI_V {
          textView.paste(nil)
          return true
        }
        if key == "z" || code == kVK_ANSI_Z {
          textView.undoManager?.undo()
          return true
        }
      } else if modifiers == [.command, .shift], (key == "z" || code == kVK_ANSI_Z) {
        textView.undoManager?.redo()
        return true
      }
    }
    return super.performKeyEquivalent(with: event)
  }

  override func sendEvent(_ event: NSEvent) {
    if event.type == .keyDown, onKeyDown?(event) == true {
      return
    }
    if event.type == .keyDown,
       event.modifierFlags.contains(.command),
       firstResponder is NSTextView,
       performKeyEquivalent(with: event) {
      return
    }
    super.sendEvent(event)
  }
}
