//
//  EditorCanvasControls.swift
//  Snapzy
//

import SwiftUI

struct EditorPlainColors: View {
  let state: AnnotateState
  let selection: BackgroundStyle
  @ObservedObject private var palette = AnnotateColorPaletteStore.shared
  @State private var showingPicker = false
  @State private var draft = Color(editorRGB: 0x9776ED)

  private static let swatches: [UInt32] = [
    0x111111, 0xFFFFFF, 0xFF3045, 0xFF8712, 0xFFBF12, 0x23B967, 0x1287FA, 0xAB41ED, 0xFF2D63,
    0x8A8B93, 0xE5E7EC, 0xFFB9AD, 0xFFD8AE, 0xFFE798, 0xA9EAC2, 0xAEDBFF, 0xDFBDFF,
  ]

  private var selected: Color? {
    if case let .solidColor(color) = selection { return color }
    return nil
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      EditorGalleryHeading(title: L10n.EditorLayout.plainColor)
      LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 9), spacing: 8) {
        ForEach(Self.swatches, id: \.self) { rgb in
          let color = Color(editorRGB: rgb)
          Button {
            select(color)
          } label: {
            Circle()
              .fill(color)
              .overlay { Circle().strokeBorder(.primary.opacity(0.07), lineWidth: 0.5) }
              .colorSwatchStyle(isSelected: AnnotateColorPaletteStore.colorsMatch(selected, color))
          }
          .buttonStyle(.plain)
          .accessibilityLabel(String(format: "#%06X", rgb))
        }

        Button {
          draft = selected ?? draft
          showingPicker = true
        } label: {
          Circle()
            .fill(AngularGradient(colors: [.red, .yellow, .green, .cyan, .blue, .purple, .red], center: .center))
            .overlay {
              Circle().fill(RadialGradient(colors: [.white, .clear], center: .center, startRadius: 0, endRadius: 9))
            }
            .aspectRatio(1, contentMode: .fit)
        }
        .buttonStyle(.plain)
        .help(L10n.Common.custom)
        .accessibilityLabel(L10n.Common.custom)
        .popover(isPresented: $showingPicker, arrowEdge: .trailing) {
          VStack(alignment: .leading, spacing: 12) {
            HStack {
              Text(L10n.EditorLayout.plainColor).font(.headline)
              Spacer()
              Text(SnapzyConfigurationColor.hexString(from: NSColor(draft)))
                .font(.system(size: 11, design: .monospaced))
                .textSelection(.enabled)
              Radius.rect(Radius.ornament)
                .fill(draft)
                .frame(width: 24, height: 17)
                .overlay(Radius.rect(Radius.ornament).stroke(.secondary.opacity(0.3)))
            }
            if !palette.customColors.isEmpty {
              LazyVGrid(columns: [GridItem(.adaptive(minimum: 20))]) {
                ForEach(palette.customColors, id: \.self) { color in
                  AnnotateColorSwatchButton(
                    color: color, isSelected: AnnotateColorPaletteStore.colorsMatch(selected, color),
                    size: 18, onDelete: { palette.removeColor(color) }
                  ) {
                    select(color)
                    showingPicker = false
                  }
                }
              }
            }
            AnnotateCustomColorPickerPanel(
              selectedColor: $draft, draftColor: $draft, onCancel: { showingPicker = false }
            ) {
              palette.addColor(draft)
              select(draft)
              showingPicker = false
            }
          }
          .frame(width: 206)
          .padding(14)
        }
      }
    }
  }

  private func select(_ color: Color) {
    if state.padding <= 0 { state.padding = 24 }
    state.backgroundStyle = .solidColor(color)
  }
}

struct EditorCanvasControls: View {
  let state: AnnotateState
  let effects: AnnotationCanvasEffects
  let isCombineMode: Bool

  var body: some View {
    VStack(alignment: .leading, spacing: 15) {
      EditorEffectSlider(
        title: L10n.Common.padding, value: effects.padding, maximum: 300,
        preview: { state.previewPadding = $0 }
      ) { value in
        state.padding = value
        if value > 0, state.backgroundStyle == .none { state.backgroundStyle = .solidColor(.white) }
      }
      HStack(spacing: 20) {
        EditorEffectSlider(
          title: L10n.Common.shadow, value: effects.shadowIntensity * 100, maximum: 100, unit: "%",
          preview: { state.previewShadowIntensity = $0.map { $0 / 100 } },
          commit: { state.shadowIntensity = $0 / 100 }
        )
        EditorEffectSlider(
          title: L10n.Common.corners, value: effects.cornerRadius, maximum: 60,
          preview: { state.previewCornerRadius = $0 }, commit: { state.cornerRadius = $0 }
        )
      }
      if !isCombineMode {
        HStack(alignment: .top, spacing: 20) {
          alignment.frame(maxWidth: .infinity, alignment: .leading)
          ratio.frame(maxWidth: .infinity, alignment: .leading)
        }
      }
    }
    .padding(.top, 5)
  }

  private var alignment: some View {
    VStack(alignment: .leading, spacing: 8) {
      EditorGalleryHeading(title: L10n.AnnotateUI.alignment)
      LazyVGrid(columns: Array(repeating: GridItem(.fixed(18), spacing: 8), count: 3), spacing: 7) {
        ForEach(ImageAlignment.allCases, id: \.self) { position in
          let active = effects.imageAlignment == position
          Button {
            state.imageAlignment = position
            if position != .center, state.padding < 24 {
              state.padding = 24
              if state.backgroundStyle == .none { state.backgroundStyle = .solidColor(.white) }
            }
          } label: {
            Radius.rect(Radius.ornament)
              .fill(active ? Color.accentColor : .clear)
              .padding(2)
              .frame(width: 18, height: 13)
              .overlay {
                Radius.rect(Radius.ornament)
                  .stroke(active ? Color.accentColor : Color.secondary.opacity(0.45), lineWidth: 1)
              }
              .contentShape(Rectangle())
          }
          .buttonStyle(.plain)
          .accessibilityLabel(position.rawValue)
          .accessibilityAddTraits(active ? .isSelected : [])
        }
      }
      .frame(width: 70)
    }
  }

  private var ratio: some View {
    VStack(alignment: .leading, spacing: 7) {
      EditorGalleryHeading(title: L10n.EditorLayout.ratio)
      Picker(L10n.EditorLayout.ratio, selection: Binding(
        get: { state.aspectRatio }, set: { state.aspectRatio = $0 }
      )) {
        ForEach(AspectRatioOption.allCases) { option in
          Text(option.effectiveDisplayName(orientation: effects.aspectRatioOrientation)).tag(option)
        }
      }
      .labelsHidden()
      .controlSize(.small)
      if effects.aspectRatio.supportsOrientation {
        Picker(L10n.AnnotateUI.toggleAspectRatioOrientation, selection: Binding(
          get: { state.aspectRatioOrientation }, set: { state.aspectRatioOrientation = $0 }
        )) {
          ForEach(AspectRatioOrientation.allCases) { orientation in
            Image(systemName: orientation.systemImageName).tag(orientation)
          }
        }
        .labelsHidden()
        .pickerStyle(.segmented)
        .controlSize(.small)
      }
    }
  }
}

/// Stick to the existing preview/commit split so a live drag does not dirty the style on every tick.
private struct EditorEffectSlider: View {
  let title: String
  let value: CGFloat
  let maximum: CGFloat
  var unit = " px"
  let preview: (CGFloat?) -> Void
  let commit: (CGFloat) -> Void

  @State private var drag: CGFloat?
  @State private var text = ""
  @FocusState private var editing: Bool

  var body: some View {
    VStack(alignment: .leading, spacing: 4) {
      HStack(spacing: 2) {
        EditorGalleryHeading(title: title).lineLimit(1).minimumScaleFactor(0.8)
        Spacer(minLength: 0)
        TextField(title, text: $text)
          .textFieldStyle(.plain)
          .font(.system(size: 10).monospacedDigit())
          .foregroundStyle(.secondary)
          .multilineTextAlignment(.trailing)
          .frame(width: 36)
          .focused($editing)
          .onSubmit { editing = false }
          .onChange(of: editing) { focused in
            if focused {
              text = String(Int(value.rounded()))
            } else if let input = Int(text) {
              let result = max(0, min(CGFloat(input), maximum))
              commit(result)
              updateLabel(result)
            } else {
              updateLabel(value)
            }
          }
      }
      Slider(value: Binding(
        get: { drag ?? value },
        set: {
          drag = $0.rounded()
          preview($0.rounded())
        }
      ), in: 0 ... maximum, onEditingChanged: { active in
        if !active, let final = drag {
          commit(final)
          drag = nil
          preview(nil)
        }
      })
      .controlSize(.small)
      .accessibilityLabel(title)
    }
    .onAppear { updateLabel(value) }
    .onChange(of: drag ?? value) { newValue in
      if !editing { updateLabel(newValue) }
    }
    .onDisappear {
      if drag != nil { preview(nil) }
    }
  }

  private func updateLabel(_ value: CGFloat) {
    text = "\(Int(value.rounded()))\(unit)"
  }
}
