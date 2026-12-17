//
//  MemoryTextCardView.swift
//  Snapzy
//
//  Structured editable Text Memory Card view and shared `MemoryTextCardEditorView`
//  reused verbatim by Snapzy Notes. Supports live checklists, numbered lists,
//  wavy dividers, pure-Swift inline calculator pills, OCR reading sweep, and
//  1-click Snapzy Translation.
//

import SwiftUI

struct MemoryTextCardView: View {
  let card: MemoryCard
  let isHovered: Bool
  let isShakeArmed: Bool
  let isTranslating: Bool
  let onDocumentChange: (MemoryTextDocument) -> Void
  let onScrollOverflowChanged: (Bool) -> Void
  let onClose: () -> Void
  let onSelectPalette: (MemoryCardPalette) -> Void
  let onChangeOpacity: (Double) -> Void
  let onToggleLock: () -> Void
  let onOpenInNotes: () -> Void
  let onCopyPlainText: () -> Void
  let onCopyMarkdown: () -> Void
  let onTranslate: () -> Void
  let onShare: () -> Void
  let onDeletePermanently: () -> Void

  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  private var document: MemoryTextDocument {
    if case .text(let doc) = card.payload { return doc }
    return .empty
  }

  var body: some View {
    let shape = Radius.rect(Radius.card)

    ZStack(alignment: .top) {
      // Main structured editor body
      MemoryTextCardEditorView(
        document: document,
        palette: card.palette,
        isLocked: card.isLocked,
        topContentPadding: 34,
        onDocumentChange: onDocumentChange,
        onScrollOverflowChanged: onScrollOverflowChanged
      )

      // Minimal floating hover chrome
      MemoryCardChromeBarView(
        card: card,
        isHovered: isHovered,
        isTranslating: isTranslating,
        onClose: onClose,
        onSelectPalette: onSelectPalette,
        onChangeOpacity: onChangeOpacity,
        onToggleLock: onToggleLock,
        onOpenInNotes: onOpenInNotes,
        onCopyPrimary: onCopyPlainText,
        onCopyMarkdown: onCopyMarkdown,
        onTranslate: onTranslate,
        onAddChecklist: {
          var next = document
          next.blocks.append(MemoryTextBlock(kind: .checklist(isChecked: false), text: ""))
          onDocumentChange(next)
        },
        onAddDivider: {
          var next = document
          next.blocks.append(MemoryTextBlock(kind: .divider, text: ""))
          next.blocks.append(MemoryTextBlock(kind: .paragraph, text: ""))
          onDocumentChange(next)
        },
        onShare: onShare,
        onDeletePermanently: onDeletePermanently
      )
    }
    .background {
      if card.palette.isSolidSurface {
        shape.fill(card.palette.backgroundColor)
      }
    }
    // Wrap content directly with liquidGlassSurface (macOS 26 .glassEffect wraps content cleanly).
    .liquidGlassSurface(
      shape: shape,
      isVisible: !card.palette.isSolidSurface,
      substrate: LiquidGlassTokens.baseDarkness,
      tint: 0.06,
      layer: .backdrop,
      withRimLighting: true
    )
    .clipShape(shape)
    .overlay(
      shape
        .strokeBorder(
          isShakeArmed
            ? Color.red.opacity(0.88)
            : (card.palette.isSolidSurface ? card.palette.hairlineColor : Color.clear),
          lineWidth: isShakeArmed ? 2.0 : 0.75
        )
    )
    .animation(reduceMotion ? .easeOut(duration: 0.14) : LiquidGlassTokens.hoverSpring, value: isShakeArmed)
  }
}

// MARK: - Shared Structured Block Editor (Floating Text Card + Snapzy Notes)

struct MemoryTextCardEditorView: View {
  let document: MemoryTextDocument
  let palette: MemoryCardPalette
  var isLocked: Bool = false
  var topContentPadding: CGFloat = 14
  var useAdaptiveNotesInk: Bool = false
  let onDocumentChange: (MemoryTextDocument) -> Void
  var onScrollOverflowChanged: ((Bool) -> Void)? = nil

  @State private var showingTranslatedPreview = true
  @FocusState private var focusedBlockID: UUID?
  @AppStorage(PreferencesKeys.screenMemoryInlineCalculatorEnabled) private var inlineCalculatorEnabled = true
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  private var primaryInk: Color {
    useAdaptiveNotesInk ? LiquidGlassTokens.inkPrimary : palette.inkColor
  }

  private var mutedInk: Color {
    useAdaptiveNotesInk ? LiquidGlassTokens.inkBody : palette.mutedInkColor
  }

  private var hairlineInk: Color {
    useAdaptiveNotesInk ? LiquidGlassTokens.inkFaint : palette.hairlineColor
  }

  var body: some View {
    VStack(spacing: 0) {
      if let translated = document.translatedPreview, !translated.isEmpty {
        translationBanner(translated: translated)
          .padding(.top, topContentPadding)
          .padding(.horizontal, 16)
          .padding(.bottom, 6)
      }

      if document.isOCRLoading {
        MemoryOCRReadingSkeletonView(inkColor: primaryInk)
          .padding(.top, topContentPadding)
          .padding(.horizontal, 18)
          .padding(.bottom, 16)
          .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
      } else if let translated = document.translatedPreview,
                !translated.isEmpty,
                showingTranslatedPreview {
        GeometryReader { outerGeo in
          ScrollView(.vertical, showsIndicators: false) {
            Text(translated)
              .font(.system(size: 13.5, weight: .regular))
              .foregroundStyle(primaryInk)
              .textSelection(.enabled)
              .frame(maxWidth: .infinity, alignment: .leading)
              .padding(.horizontal, 18)
              .padding(.top, 8)
              .padding(.bottom, 18)
              .background(
                GeometryReader { contentGeo in
                  Color.clear
                    .onAppear {
                      onScrollOverflowChanged?(contentGeo.size.height > outerGeo.size.height + 6)
                    }
                    .onChange(of: contentGeo.size.height) { newHeight in
                      onScrollOverflowChanged?(newHeight > outerGeo.size.height + 6)
                    }
                    .onChange(of: outerGeo.size.height) { newOuter in
                      onScrollOverflowChanged?(contentGeo.size.height > newOuter + 6)
                    }
                }
              )
          }
        }
      } else {
        GeometryReader { outerGeo in
          ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: 6) {
              ForEach(document.blocks) { block in
                blockRow(for: block)
              }

              // Tap-below area to append a new paragraph quickly.
              if !isLocked {
                Color.clear
                  .frame(height: 28)
                  .contentShape(Rectangle())
                  .onTapGesture {
                    appendBlockIfNeeded()
                  }
              }
            }
            .padding(.horizontal, 18)
            .padding(.top, document.translatedPreview == nil ? topContentPadding : 8)
            .padding(.bottom, 14)
            .background(
              GeometryReader { contentGeo in
                Color.clear
                  .onAppear {
                    onScrollOverflowChanged?(contentGeo.size.height > outerGeo.size.height + 6)
                  }
                  .onChange(of: contentGeo.size.height) { newHeight in
                    onScrollOverflowChanged?(newHeight > outerGeo.size.height + 6)
                  }
                  .onChange(of: outerGeo.size.height) { newOuter in
                    onScrollOverflowChanged?(contentGeo.size.height > newOuter + 6)
                  }
              }
            )
          }
        }
      }
    }
  }

  @ViewBuilder
  private func translationBanner(translated: String) -> some View {
    HStack(spacing: 6) {
      Button {
        withAnimation(LiquidGlassTokens.settleSpring) {
          showingTranslatedPreview.toggle()
        }
      } label: {
        HStack(spacing: 4) {
          Image(systemName: "translate")
            .font(.system(size: 10, weight: .semibold))
          Text(showingTranslatedPreview ? L10n.ScreenMemory.actionShowTranslated : L10n.ScreenMemory.actionShowOriginal)
            .font(.system(size: 11, weight: .semibold))
        }
        .foregroundStyle(primaryInk)
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(
          Capsule(style: .continuous)
            .fill(hairlineInk)
        )
        .contentShape(Capsule(style: .continuous))
      }
      .buttonStyle(.plain)

      Spacer(minLength: 4)

      if showingTranslatedPreview {
        Button {
          var next = MemoryTextDocument.parse(fromOCRText: translated)
          next.translatedPreview = nil
          onDocumentChange(next)
        } label: {
          Text(L10n.ScreenMemory.actionApplyTranslation)
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(LiquidGlassTokens.inkOnAccent)
            .padding(.horizontal, 9)
            .padding(.vertical, 4)
            .background(
              Capsule(style: .continuous)
                .fill(Color.accentColor)
            )
            .contentShape(Capsule(style: .continuous))
        }
        .buttonStyle(.plain)
      }

      Button {
        var next = document
        next.translatedPreview = nil
        onDocumentChange(next)
      } label: {
        Image(systemName: "xmark")
          .font(.system(size: 9.5, weight: .bold))
          .foregroundStyle(mutedInk)
          .frame(width: 20, height: 20)
          .contentShape(Circle())
      }
      .buttonStyle(.plain)
    }
  }

  @ViewBuilder
  private func blockRow(for block: MemoryTextBlock) -> some View {
    switch block.kind {
    case .divider:
      MemoryWavyDividerShape()
        .stroke(hairlineInk, style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
        .frame(height: 8)
        .padding(.vertical, 6)
        .contextMenu {
          if !isLocked {
            Button(L10n.ScreenMemory.actionDelete) {
              removeBlock(id: block.id)
            }
          }
        }

    case .checklist(let isChecked):
      HStack(alignment: .firstTextBaseline, spacing: 9) {
        Button {
          guard !isLocked else { return }
          var next = document
          next.toggleChecklist(blockID: block.id)
          MemorySound.checkToggle.play(reduceMotion: reduceMotion)
          onDocumentChange(next)
        } label: {
          ZStack {
            if isChecked {
              Circle()
                .fill(Color(red: 0.14, green: 0.72, blue: 0.42))
              Image(systemName: "checkmark")
                .font(.system(size: 9.5, weight: .bold))
                .foregroundStyle(Color.white)
            } else {
              Circle()
                .strokeBorder(mutedInk.opacity(0.75), lineWidth: 1.5)
            }
          }
          .frame(width: 17, height: 17)
          .scaleEffect(isChecked ? 1.0 : 0.96)
          .contentShape(Circle())
          .animation(reduceMotion ? .none : .spring(response: 0.22, dampingFraction: 0.68), value: isChecked)
        }
        .buttonStyle(.plain)
        .offset(y: 2)

        editableTextField(
          for: block,
          font: .system(size: 13.5, weight: .regular),
          textColor: isChecked ? mutedInk : primaryInk,
          strikethrough: isChecked
        )
      }

    case .numbered(let number):
      HStack(alignment: .firstTextBaseline, spacing: 7) {
        Text("\(number).")
          .font(.system(size: 13.5, weight: .medium).monospacedDigit())
          .foregroundStyle(mutedInk)
          .frame(minWidth: 18, alignment: .trailing)

        editableTextField(
          for: block,
          font: .system(size: 13.5, weight: .regular),
          textColor: primaryInk,
          strikethrough: false
        )
      }

    case .heading:
      editableTextField(
        for: block,
        font: .system(size: 19, weight: .bold),
        textColor: primaryInk,
        strikethrough: false,
        tracking: -0.02 * 19
      )
      .padding(.bottom, 2)

    case .paragraph:
      editableTextField(
        for: block,
        font: .system(size: 13.5, weight: .regular),
        textColor: primaryInk,
        strikethrough: false
      )
    }
  }

  @ViewBuilder
  private func editableTextField(
    for block: MemoryTextBlock,
    font: Font,
    textColor: Color,
    strikethrough: Bool,
    tracking: CGFloat = 0
  ) -> some View {
    let calcMatch = inlineCalculatorEnabled ? MemoryInlineCalculator.evaluateLine(block.text) : nil
    let isOnlyEmptyBlock = document.blocks.count == 1 && block.text.isEmpty

    HStack(alignment: .firstTextBaseline, spacing: 6) {
      TextField(
        isOnlyEmptyBlock ? L10n.ScreenMemory.editorPlaceholder : "",
        text: Binding(
          get: {
            document.blocks.first(where: { $0.id == block.id })?.text ?? block.text
          },
          set: { newValue in
            guard !isLocked else { return }
            updateBlockText(id: block.id, newText: newValue)
          }
        ),
        axis: .vertical
      )
      .textFieldStyle(.plain)
      .font(font)
      .tracking(tracking)
      .foregroundStyle(textColor)
      .strikethrough(strikethrough, color: mutedInk)
      .disabled(isLocked)
      .focused($focusedBlockID, equals: block.id)
      .onSubmit {
        guard !isLocked else { return }
        if let calcMatch {
          commitCalculation(match: calcMatch, blockID: block.id)
        } else {
          insertBlockAfter(id: block.id)
        }
      }
      .contextMenu {
        if !isLocked && document.blocks.count > 1 {
          Button(L10n.ScreenMemory.actionDelete) {
            removeBlock(id: block.id)
          }
        }
      }

      if let calcMatch, !isLocked {
        Button {
          commitCalculation(match: calcMatch, blockID: block.id)
        } label: {
          Text(calcMatch.formattedResult)
            .font(.system(size: 12, weight: .semibold).monospacedDigit())
            .foregroundStyle(Color.white)
            .padding(.horizontal, 8)
            .padding(.vertical, 2.5)
            .background(
              Capsule(style: .continuous)
                .fill(Color(red: 0.08, green: 0.56, blue: 1.00))
            )
            .contentShape(Capsule(style: .continuous))
        }
        .buttonStyle(.plain)
        .help(L10n.ScreenMemory.calcInsertHint)
        .transition(.scale(scale: 0.9).combined(with: .opacity))
      }
    }
  }

  // MARK: - Block Editing Helpers

  private func updateBlockText(id: UUID, newText: String) {
    var next = document
    guard let idx = next.blocks.firstIndex(where: { $0.id == id }) else { return }
    next.blocks[idx].text = newText
    _ = next.applyAutoFormatIfNeeded(blockID: id)
    onDocumentChange(next)
  }

  private func commitCalculation(match: MemoryCalculationMatch, blockID: UUID) {
    var next = document
    guard let idx = next.blocks.firstIndex(where: { $0.id == blockID }) else { return }
    let trimmed = next.blocks[idx].text.trimmingCharacters(in: .whitespaces)
    next.blocks[idx].text = "\(trimmed) \(match.formattedResult)"
    MemorySound.checkToggle.play(reduceMotion: reduceMotion)
    onDocumentChange(next)
  }

  private func insertBlockAfter(id: UUID) {
    var next = document
    guard let idx = next.blocks.firstIndex(where: { $0.id == id }) else { return }
    let current = next.blocks[idx]

    // Pressing Enter on an empty checklist/numbered item reverts it cleanly to a plain paragraph.
    if current.text.trimmingCharacters(in: .whitespaces).isEmpty {
      switch current.kind {
      case .checklist, .numbered:
        next.blocks[idx].kind = .paragraph
        onDocumentChange(next)
        return
      default:
        break
      }
    }

    let nextKind: MemoryTextBlock.Kind
    switch current.kind {
    case .checklist:
      nextKind = .checklist(isChecked: false)
    case .numbered(let number):
      nextKind = .numbered(index: number + 1)
    case .heading, .paragraph, .divider:
      nextKind = .paragraph
    }

    let created = MemoryTextBlock(kind: nextKind, text: "")
    next.blocks.insert(created, at: idx + 1)
    onDocumentChange(next)
    focusedBlockID = created.id
  }

  private func appendBlockIfNeeded() {
    if let last = document.blocks.last, last.kind != .divider, last.text.isEmpty {
      focusedBlockID = last.id
      return
    }
    var next = document
    let created = MemoryTextBlock(kind: .paragraph, text: "")
    next.blocks.append(created)
    onDocumentChange(next)
    focusedBlockID = created.id
  }

  private func removeBlock(id: UUID) {
    var next = document
    next.blocks.removeAll { $0.id == id }
    if next.blocks.isEmpty {
      next.blocks = [MemoryTextBlock(kind: .paragraph, text: "")]
    }
    onDocumentChange(next)
  }
}

// MARK: - Continuous Sine-Wave Divider (Matching Reference Video)

struct MemoryWavyDividerShape: Shape {
  func path(in rect: CGRect) -> Path {
    var path = Path()
    let midY = rect.midY
    let amplitude = min(2.2, rect.height * 0.35)
    let wavelength: CGFloat = 14
    let step: CGFloat = 2

    path.move(to: CGPoint(x: rect.minX, y: midY))
    var x = rect.minX
    while x <= rect.maxX {
      let angle = ((x - rect.minX) / wavelength) * (.pi * 2)
      let y = midY + sin(angle) * amplitude
      path.addLine(to: CGPoint(x: x, y: y))
      x += step
    }
    return path
  }
}

// MARK: - OCR Reading-Sweep Loading Skeleton (Zero Spinner)

private struct MemoryOCRReadingSkeletonView: View {
  let inkColor: Color
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      Text(L10n.ScreenMemory.ocrReading)
        .font(.system(size: 12, weight: .semibold))
        .foregroundStyle(inkColor.opacity(0.62))

      skeletonLine(widthFactor: 0.72, height: 13)
      skeletonLine(widthFactor: 0.94, height: 10)
      skeletonLine(widthFactor: 0.86, height: 10)
      skeletonLine(widthFactor: 0.58, height: 10)
    }
    .overlay {
      if !reduceMotion {
        TimelineView(.animation) { context in
          let cycle = TranslationCardMotion.sweepDuration + TranslationCardMotion.sweepRest
          let elapsed = context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: cycle)
          let progress = min(max(elapsed / TranslationCardMotion.sweepDuration, 0), 1)
          let bandX = -0.3 + progress * 1.6

          LinearGradient(
            stops: [
              .init(color: .clear, location: max(0, bandX - 0.25)),
              .init(color: Color.white.opacity(0.32), location: min(max(bandX, 0), 1)),
              .init(color: .clear, location: min(1, bandX + 0.25)),
            ],
            startPoint: .leading,
            endPoint: .trailing
          )
          .blendMode(.plusLighter)
        }
      }
    }
  }

  private func skeletonLine(widthFactor: CGFloat, height: CGFloat) -> some View {
    GeometryReader { geo in
      Capsule(style: .continuous)
        .fill(inkColor.opacity(0.14))
        .frame(width: geo.size.width * widthFactor, height: height)
    }
    .frame(height: height)
  }
}
