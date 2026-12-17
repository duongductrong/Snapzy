//
//  MemoryNotesView.swift
//  Snapzy
//
//  Built-in Snapzy Notes window view: calm, native macOS Liquid Glass two-column
//  library unified with Screen Memory cards. Reuses `MemoryTextCardEditorView`
//  directly so floating notes and archived notes share one structured editor.
//

import AppKit
import Combine
import SwiftUI

nonisolated enum MemoryNotesFilter: String, CaseIterable, Hashable {
  case all
  case active
  case notes
  case images
}

@MainActor
final class MemoryNotesViewModel: ObservableObject {
  @Published var selectedCardID: UUID?
  @Published var searchText: String = ""
  @Published var filter: MemoryNotesFilter = .all
  @Published var focusSearchTrigger: Int = 0

  init() {}

  // Explicit and nonisolated: see #668.
  deinit {}

  func filteredCards(from store: ScreenMemoryStore) -> [MemoryCard] {
    let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

    return store.allNotesOrdered.filter { card in
      switch filter {
      case .all:
        break
      case .active:
        guard card.placement.isFloating || card.placement.isDocked else { return false }
      case .notes:
        guard card.payload.isText else { return false }
      case .images:
        guard card.payload.isImage else { return false }
      }

      guard !query.isEmpty else { return true }
      switch card.payload {
      case .text(let document):
        return document.plainText().lowercased().contains(query)
      case .image(let content):
        return content.dimensionsLabel.lowercased().contains(query)
          || L10n.ScreenMemory.modeImage.lowercased().contains(query)
      }
    }
  }
}

struct MemoryNotesView: View {
  @ObservedObject var store: ScreenMemoryStore
  @ObservedObject var viewModel: MemoryNotesViewModel
  let onNewNote: () -> Void
  let onFloatCard: (UUID) -> Void
  let onDockCard: (UUID, MemoryCardEdge) -> Void
  let onExtractText: (UUID) -> Void
  let onOpenInAnnotate: (UUID) -> Void
  let onDeletePermanently: (UUID) -> Void

  @State private var showPalettePopover = false
  @State private var imagePreviewZoom: CGFloat = 1.0
  @FocusState private var isSearchFocused: Bool

  private var visibleCards: [MemoryCard] {
    viewModel.filteredCards(from: store)
  }

  private var selectedCard: MemoryCard? {
    if let id = viewModel.selectedCardID,
       let match = visibleCards.first(where: { $0.id == id }) {
      return match
    }
    return visibleCards.first
  }

  var body: some View {
    ZStack {
      LiquidGlassWindowBackdrop(cornerRadius: Radius.window)

      HStack(spacing: 0) {
        sidebarColumn
          .frame(width: 260)

        Rectangle()
          .fill(LiquidGlassTokens.inkFaint.opacity(0.6))
          .frame(width: 0.75)

        detailColumn
          .frame(maxWidth: .infinity, maxHeight: .infinity)
      }
    }
    .frame(minWidth: 700, minHeight: 460)
    .onChange(of: viewModel.focusSearchTrigger) { _ in
      isSearchFocused = true
    }
    .onChange(of: viewModel.selectedCardID) { _ in
      imagePreviewZoom = 1.0
    }
    .onAppear {
      if viewModel.selectedCardID == nil {
        viewModel.selectedCardID = visibleCards.first?.id
      }
    }
  }

  // MARK: - Left Sidebar

  private var sidebarColumn: some View {
    VStack(spacing: 10) {
      // Top spacing clears macOS traffic lights under .fullSizeContentView.
      HStack {
        Text(L10n.ScreenMemory.notesTitle)
          .font(.system(size: 13.5, weight: .semibold))
          .foregroundStyle(LiquidGlassTokens.inkPrimary)

        Spacer()

        Button(action: onNewNote) {
          Image(systemName: "square.and.pencil")
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(LiquidGlassTokens.inkPrimary)
            .frame(width: 28, height: 28)
            .liquidGlassSurface(
              shape: Radius.controlRect(forHeight: 28),
              substrate: LiquidGlassTokens.controlSubstrateResting,
              tint: 0.06,
              isInteractive: true
            )
            .contentShape(Radius.controlRect(forHeight: 28))
        }
        .buttonStyle(.plain)
        .help(L10n.ScreenMemory.actionNewNote)
      }
      .padding(.top, 36)
      .padding(.horizontal, 14)

      // Calm native search pill
      HStack(spacing: 6) {
        Image(systemName: "magnifyingglass")
          .font(.system(size: 11.5, weight: .medium))
          .foregroundStyle(LiquidGlassTokens.inkMuted)

        TextField(L10n.ScreenMemory.notesSearchPlaceholder, text: $viewModel.searchText)
          .textFieldStyle(.plain)
          .font(.system(size: 12.5))
          .foregroundStyle(LiquidGlassTokens.inkPrimary)
          .focused($isSearchFocused)

        if !viewModel.searchText.isEmpty {
          Button {
            viewModel.searchText = ""
          } label: {
            Image(systemName: "xmark.circle.fill")
              .font(.system(size: 11))
              .foregroundStyle(LiquidGlassTokens.inkMuted)
          }
          .buttonStyle(.plain)
        }
      }
      .padding(.horizontal, 10)
      .padding(.vertical, 6)
      .liquidGlassSurface(
        shape: Capsule(style: .continuous),
        substrate: LiquidGlassTokens.controlSubstrateResting,
        tint: 0.04
      )
      .contentShape(Capsule(style: .continuous))
      .padding(.horizontal, 12)

      // Segmented filter: All / Active / Notes / Images
      LiquidGlassSegmentedControl(
        items: MemoryNotesFilter.allCases,
        selection: $viewModel.filter,
        activeGlassTint: nil,
        controlHeight: 28
      ) { filter in
        Text(filterLabel(filter))
          .lineLimit(1)
      }
      .padding(.horizontal, 12)

      // Notes & Captures list
      if visibleCards.isEmpty {
        VStack(spacing: 6) {
          Spacer()
          Image(systemName: store.cards.isEmpty ? "note.text" : "magnifyingglass")
            .font(.system(size: 22, weight: .light))
            .foregroundStyle(LiquidGlassTokens.inkMuted)

          Text(store.cards.isEmpty ? L10n.ScreenMemory.notesEmptyTitle : L10n.ScreenMemory.notesNoResults)
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(LiquidGlassTokens.inkBody)

          if store.cards.isEmpty {
            Text(L10n.ScreenMemory.notesEmptySubtitle)
              .font(.system(size: 11.5))
              .foregroundStyle(LiquidGlassTokens.inkMuted)
              .multilineTextAlignment(.center)
              .padding(.horizontal, 18)
          }
          Spacer()
        }
      } else {
        ScrollView(.vertical, showsIndicators: false) {
          LazyVStack(spacing: 4) {
            ForEach(visibleCards) { card in
              MemoryNotesSidebarRow(
                card: card,
                isSelected: selectedCard?.id == card.id,
                store: store,
                onSelect: {
                  viewModel.selectedCardID = card.id
                }
              )
            }
          }
          .padding(.horizontal, 10)
          .padding(.vertical, 4)
        }
      }
    }
  }

  // MARK: - Right Detail Pane

  @ViewBuilder
  private var detailColumn: some View {
    if let card = selectedCard {
      VStack(spacing: 0) {
        detailToolbar(for: card)

        Rectangle()
          .fill(LiquidGlassTokens.inkFaint.opacity(0.45))
          .frame(height: 0.75)

        switch card.payload {
        case .text(let document):
          HStack(spacing: 0) {
            // Subtle palette identity strip on the leading edge of the editor.
            if card.palette.isSolidSurface {
              RoundedRectangle(cornerRadius: Radius.ornament, style: .continuous)
                .fill(card.palette.swatchColor)
                .frame(width: 3)
                .padding(.vertical, 16)
                .padding(.leading, 14)
            }

            MemoryTextCardEditorView(
              document: document,
              palette: card.palette,
              isLocked: false,
              topContentPadding: 18,
              useAdaptiveNotesInk: true,
              onDocumentChange: { updatedDoc in
                store.updateCard(card.id) { $0.payload = .text(updatedDoc) }
              }
            )
            .id(card.id)
          }

        case .image(let content):
          notesImageDetailView(card: card, content: content)
        }
      }
    } else {
      VStack(spacing: 8) {
        Image(systemName: "note.text")
          .font(.system(size: 28, weight: .ultraLight))
          .foregroundStyle(LiquidGlassTokens.inkMuted)
        Text(L10n.ScreenMemory.notesSelectPrompt)
          .font(.system(size: 13))
          .foregroundStyle(LiquidGlassTokens.inkMuted)
      }
    }
  }

  private func detailToolbar(for card: MemoryCard) -> some View {
    HStack(spacing: 6) {
      // Placement status pill + Float/Dock toggle
      Button {
        if card.placement.isFloating {
          onDockCard(card.id, .right)
        } else {
          onFloatCard(card.id)
        }
      } label: {
        HStack(spacing: 5) {
          Image(systemName: card.placement.isFloating ? "sidebar.right" : "macwindow.on.rectangle")
            .font(.system(size: 11.5, weight: .medium))
          Text(card.placement.isFloating ? L10n.ScreenMemory.actionDockRight : L10n.ScreenMemory.actionFloat)
            .font(.system(size: 11.5, weight: .medium))
        }
        .foregroundStyle(LiquidGlassTokens.inkPrimary)
        .padding(.horizontal, 10)
        .frame(height: ControlMetrics.toolbarButton)
        .liquidGlassSurface(
          shape: Capsule(style: .continuous),
          substrate: LiquidGlassTokens.controlSubstrateResting,
          tint: 0.06,
          isInteractive: true
        )
        .contentShape(Capsule(style: .continuous))
      }
      .buttonStyle(.plain)

      Spacer(minLength: 8)

      // Pin in Notes
      toolbarIconButton(
        systemName: card.isPinnedInNotes ? "pin.fill" : "pin",
        tooltip: card.isPinnedInNotes ? L10n.ScreenMemory.actionUnpinNote : L10n.ScreenMemory.actionPinNote,
        isActive: card.isPinnedInNotes
      ) {
        store.updateCard(card.id, touchUpdatedAt: false) { $0.isPinnedInNotes.toggle() }
      }

      // Palette picker for Text cards
      if card.payload.isText {
        Button {
          showPalettePopover.toggle()
        } label: {
          Circle()
            .fill(card.palette.swatchColor)
            .frame(width: 12, height: 12)
            .overlay(Circle().strokeBorder(Color.white.opacity(0.65), lineWidth: 1))
            .frame(width: ControlMetrics.toolbarButton, height: ControlMetrics.toolbarButton)
            .liquidGlassSurface(
              shape: Radius.controlRect(forHeight: ControlMetrics.toolbarButton),
              substrate: LiquidGlassTokens.controlSubstrateResting,
              tint: 0.06,
              isInteractive: true
            )
            .contentShape(Radius.controlRect(forHeight: ControlMetrics.toolbarButton))
        }
        .buttonStyle(.plain)
        .help(L10n.ScreenMemory.actionPalette)
        .popover(isPresented: $showPalettePopover, arrowEdge: .bottom) {
          MemoryPalettePopoverView(selected: card.palette) { palette in
            store.updateCard(card.id) { $0.palette = palette }
            showPalettePopover = false
          }
        }
      }

      // Copy Markdown / Image
      toolbarIconButton(
        systemName: "doc.on.doc",
        tooltip: card.payload.isText ? L10n.ScreenMemory.actionCopyMarkdown : L10n.ScreenMemory.actionCopyImage
      ) {
        switch card.payload {
        case .text(let document):
          ClipboardHelper.copyText(document.markdown())
        case .image(let content):
          store.ensureImageAssetsWritten()
          ClipboardHelper.copyImage(from: store.imageURL(for: content.imageFileName))
        }
        AppToastManager.shared.show(message: L10n.ScreenMemory.toastCopied, style: .info)
      }

      // Share
      toolbarIconButton(
        systemName: "square.and.arrow.up",
        tooltip: L10n.ScreenMemory.actionShare
      ) {
        presentShareSheet(for: card)
      }

      // Delete permanently
      toolbarIconButton(
        systemName: "trash",
        tooltip: L10n.ScreenMemory.actionDelete,
        isDestructive: true
      ) {
        let nextSelection = nextCardIDAfterRemoving(card.id)
        onDeletePermanently(card.id)
        viewModel.selectedCardID = nextSelection
      }
    }
    .padding(.horizontal, 14)
    .padding(.top, 12)
    .padding(.bottom, 10)
  }

  private func notesImageDetailView(card: MemoryCard, content: MemoryImageContent) -> some View {
    VStack(spacing: 12) {
      ScrollView([.horizontal, .vertical], showsIndicators: false) {
        MemoryNotesAsyncImageView(
          fileName: content.imageFileName,
          store: store,
          contentMode: .fit
        )
        .frame(maxWidth: 520 * imagePreviewZoom, maxHeight: 380 * imagePreviewZoom)
        .clipShape(Radius.rect(Radius.card))
        .overlay(
          Radius.rect(Radius.card)
            .strokeBorder(LiquidGlassTokens.inkFaint, lineWidth: 0.75)
        )
        .padding(20)
        .onTapGesture(count: 2) {
          withAnimation(LiquidGlassTokens.settleSpring) {
            imagePreviewZoom = imagePreviewZoom > 1.05 ? 1.0 : 2.0
          }
        }
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity)

      HStack(spacing: 8) {
        Text(content.dimensionsLabel)
          .font(.system(size: 11.5, weight: .medium).monospacedDigit())
          .foregroundStyle(LiquidGlassTokens.inkMuted)

        Spacer()

        Button {
          onExtractText(card.id)
        } label: {
          HStack(spacing: 5) {
            Image(systemName: "text.viewfinder")
              .font(.system(size: 11.5, weight: .medium))
            Text(L10n.ScreenMemory.actionExtractText)
              .font(.system(size: 12, weight: .medium))
          }
          .foregroundStyle(LiquidGlassTokens.inkPrimary)
          .padding(.horizontal, 12)
          .frame(height: ControlMetrics.toolbarButton)
          .liquidGlassSurface(
            shape: Capsule(style: .continuous),
            substrate: LiquidGlassTokens.controlSubstrateResting,
            tint: 0.06,
            isInteractive: true
          )
          .contentShape(Capsule(style: .continuous))
        }
        .buttonStyle(.plain)

        Button {
          onOpenInAnnotate(card.id)
        } label: {
          HStack(spacing: 5) {
            Image(systemName: "pencil.tip.crop.circle")
              .font(.system(size: 11.5, weight: .medium))
            Text(L10n.ScreenMemory.actionAnnotate)
              .font(.system(size: 12, weight: .medium))
          }
          .foregroundStyle(LiquidGlassTokens.inkPrimary)
          .padding(.horizontal, 12)
          .frame(height: ControlMetrics.toolbarButton)
          .liquidGlassSurface(
            shape: Capsule(style: .continuous),
            substrate: LiquidGlassTokens.controlSubstrateResting,
            tint: 0.06,
            isInteractive: true
          )
          .contentShape(Capsule(style: .continuous))
        }
        .buttonStyle(.plain)
      }
      .padding(.horizontal, 18)
      .padding(.bottom, 14)
    }
  }

  private func toolbarIconButton(
    systemName: String,
    tooltip: String,
    isActive: Bool = false,
    isDestructive: Bool = false,
    action: @escaping () -> Void
  ) -> some View {
    let shape = Radius.controlRect(forHeight: ControlMetrics.toolbarButton)
    return Button(action: action) {
      Image(systemName: systemName)
        .font(.system(size: 12.5, weight: .medium))
        .foregroundStyle(
          isDestructive
            ? Color.red.opacity(0.9)
            : (isActive ? Color.accentColor : LiquidGlassTokens.inkPrimary)
        )
        .frame(width: ControlMetrics.toolbarButton, height: ControlMetrics.toolbarButton)
        .liquidGlassSurface(
          shape: shape,
          substrate: LiquidGlassTokens.controlSubstrateResting,
          tint: isActive ? 0.14 : 0.06,
          isInteractive: true
        )
        .contentShape(shape)
    }
    .buttonStyle(.plain)
    .help(tooltip)
    .accessibilityLabel(tooltip)
  }

  private func filterLabel(_ filter: MemoryNotesFilter) -> String {
    switch filter {
    case .all: return L10n.ScreenMemory.notesFilterAll
    case .active: return L10n.ScreenMemory.notesFilterActive
    case .notes: return L10n.ScreenMemory.notesFilterNotes
    case .images: return L10n.ScreenMemory.notesFilterImages
    }
  }

  private func nextCardIDAfterRemoving(_ removedID: UUID) -> UUID? {
    let list = visibleCards
    guard let idx = list.firstIndex(where: { $0.id == removedID }) else { return list.first?.id }
    if idx + 1 < list.count { return list[idx + 1].id }
    if idx - 1 >= 0 { return list[idx - 1].id }
    return nil
  }

  private func presentShareSheet(for card: MemoryCard) {
    guard let window = NSApp.keyWindow, let view = window.contentView else { return }
    let items: [Any]
    switch card.payload {
    case .text(let document):
      items = [document.markdown()]
    case .image(let content):
      store.ensureImageAssetsWritten()
      items = [store.imageURL(for: content.imageFileName)]
    }
    let picker = NSSharingServicePicker(items: items)
    let rect = NSRect(x: view.bounds.maxX - 96, y: view.bounds.maxY - 48, width: 1, height: 1)
    picker.show(relativeTo: rect, of: view, preferredEdge: .minY)
  }
}

private struct MemoryNotesAsyncImageView: View {
  let fileName: String
  let store: ScreenMemoryStore
  let contentMode: ContentMode

  @State private var loadedImage: NSImage?

  var body: some View {
    Group {
      if let image = loadedImage ?? store.cachedImage(for: fileName) {
        Image(nsImage: image)
          .resizable()
          .aspectRatio(contentMode: contentMode)
      } else {
        Color.white.opacity(0.06)
          .overlay(
            Image(systemName: "photo")
              .font(.system(size: 14, weight: .light))
              .foregroundStyle(LiquidGlassTokens.inkMuted)
          )
      }
    }
    .onAppear {
      loadIfNeeded()
    }
    .onChange(of: fileName) { _ in
      loadedImage = nil
      loadIfNeeded()
    }
  }

  private func loadIfNeeded() {
    if let cached = store.cachedImage(for: fileName) {
      loadedImage = cached
      return
    }
    store.loadImageAsync(for: fileName) { img in
      loadedImage = img
    }
  }
}

private struct MemoryNotesSidebarRow: View {
  let card: MemoryCard
  let isSelected: Bool
  let store: ScreenMemoryStore
  let onSelect: () -> Void

  @State private var isHovered = false

  var body: some View {
    let shape = Radius.rect(Radius.tile)

    Button(action: onSelect) {
      HStack(alignment: .center, spacing: 10) {
        // Leading visual anchor: 32x32 async image thumbnail or palette dot.
        if case .image(let content) = card.payload {
          MemoryNotesAsyncImageView(
            fileName: content.imageFileName,
            store: store,
            contentMode: .fill
          )
          .frame(width: 32, height: 32)
          .clipShape(Radius.rect(Radius.ornament))
        } else {
          Circle()
            .fill(card.palette.swatchColor)
            .frame(width: 10, height: 10)
            .overlay(Circle().strokeBorder(Color.white.opacity(0.35), lineWidth: 0.75))
            .frame(width: 18, alignment: .center)
        }

        VStack(alignment: .leading, spacing: 2) {
          HStack(spacing: 4) {
            if card.isPinnedInNotes {
              Image(systemName: "pin.fill")
                .font(.system(size: 8.5, weight: .semibold))
                .foregroundStyle(LiquidGlassTokens.inkMuted)
            }

            Text(displayTitle)
              .font(.system(size: 12.5, weight: .semibold))
              .foregroundStyle(LiquidGlassTokens.inkPrimary)
              .lineLimit(1)

            Spacer(minLength: 4)

            if let badge = placementBadge {
              Text(badge)
                .font(.system(size: 9.5, weight: .medium))
                .foregroundStyle(LiquidGlassTokens.inkBody)
                .padding(.horizontal, 6)
                .padding(.vertical, 1.5)
                .background(
                  Capsule(style: .continuous)
                    .fill(LiquidGlassTokens.veilFill.opacity(0.10))
                )
            }
          }

          HStack(spacing: 6) {
            if !card.displaySubtitle.isEmpty {
              Text(card.displaySubtitle)
                .font(.system(size: 11))
                .foregroundStyle(LiquidGlassTokens.inkMuted)
                .lineLimit(1)
            }
            Spacer(minLength: 4)
            Text(card.updatedAt, style: .relative)
              .font(.system(size: 10))
              .foregroundStyle(LiquidGlassTokens.inkMuted.opacity(0.85))
              .lineLimit(1)
          }
        }
      }
      .padding(.horizontal, 10)
      .padding(.vertical, 8)
      .background(
        shape
          .fill(
            isSelected
              ? LiquidGlassTokens.veilFill.opacity(0.14)
              : (isHovered ? LiquidGlassTokens.veilFill.opacity(0.06) : .clear)
          )
      )
      .contentShape(shape)
    }
    .buttonStyle(.plain)
    .onHover { hovering in
      isHovered = hovering
    }
  }

  private var displayTitle: String {
    switch card.payload {
    case .text(let document):
      let t = document.title
      return t == "Untitled Note" ? L10n.ScreenMemory.untitledNote : t
    case .image(let content):
      return "\(L10n.ScreenMemory.modeImage) (\(content.dimensionsLabel))"
    }
  }

  private var placementBadge: String? {
    switch card.placement {
    case .floating:
      return L10n.ScreenMemory.notesStatusFloating
    case .docked:
      return L10n.ScreenMemory.notesStatusDocked
    case .library:
      return nil
    }
  }
}
