//
//  VideoEditorEffectsPanel.swift
//  Snapzy
//

import SwiftUI

extension VideoEditorPrivacyMask.Style {
  var title: String {
    self == .blur ? L10n.VideoEffects.blur : L10n.VideoEffects.pixelate
  }

  var symbol: String {
    self == .blur ? "drop" : "checkerboard.rectangle"
  }
}

struct VideoEditorEffectsPanel: View {
  @ObservedObject var state: VideoEditorState
  @State private var strength: Double?

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 14) {
        Text(L10n.VideoEffects.title).font(.title3.weight(.semibold))
        Text(L10n.VideoEffects.mask).font(.headline)
        HStack(spacing: 6) {
          ForEach(VideoEditorPrivacyMask.Style.allCases, id: \.self) { style in
            Button {
              state.startDrawingMask(style)
            } label: {
              Label(style.title, systemImage: style.symbol)
                .frame(maxWidth: .infinity)
            }
            .controlSize(.small)
            .disabled(state.clips.isEmpty)
          }
        }
        if state.drawingPrivacyMask != nil {
          Text(L10n.VideoEffects.draw).font(.callout).fixedSize(horizontal: false, vertical: true)
          Button(L10n.Common.cancel) { state.drawingPrivacyMask = nil }
        } else {
          Text(L10n.VideoEffects.help)
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        }
        if let selected = state.selectedPrivacyMask {
          Divider()
          maskControls(selected)
        }
        if !state.privacyMasks.isEmpty {
          Divider()
          ForEach(state.privacyMasks.sorted { $0.startTime < $1.startTime }) { mask in
            Button {
              state.selectPrivacyMask(mask)
            } label: {
              HStack {
                Label(mask.style.title, systemImage: mask.style.symbol)
                Spacer()
                Text(verbatim: Self.rangeLabel(mask)).monospacedDigit().font(.caption)
              }
              .padding(7)
              .background(
                state.selectedPrivacyMaskID == mask.id ? Color.accentColor.opacity(0.17) : Color.secondary.opacity(0.07),
                in: RoundedRectangle(cornerRadius: 7)
              )
              .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
          }
        }
      }
      .padding(14)
    }
    .onChange(of: state.selectedPrivacyMaskID) { _ in strength = nil }
  }

  private static func rangeLabel(_ mask: VideoEditorPrivacyMask) -> String {
    let formatter = FloatingPointFormatStyle<Double>.number.precision(.fractionLength(0...2))
    return mask.startTime.formatted(formatter) + " – " + mask.endTime.formatted(formatter) + " " + L10n.VideoEffects.seconds
  }

  @ViewBuilder
  private func maskControls(_ mask: VideoEditorPrivacyMask) -> some View {
    let length = TimelineSequence.duration(state.clips)
    let minimum = VideoEditorPrivacyMask.minimumDuration
    Picker(L10n.VideoEffects.mask, selection: Binding(
      get: { mask.style },
      set: { style in edit(mask) { $0.style = style } }
    )) {
      ForEach(VideoEditorPrivacyMask.Style.allCases, id: \.self) { style in
        Text(style.title).tag(style)
      }
    }
    .pickerStyle(.segmented)
    .labelsHidden()
    VideoEffectTimeField(
      state: state, label: L10n.VideoEffects.start, seconds: mask.startTime,
      limits: 0...max(0, length - minimum)
    ) { value in
      edit(mask) { $0.startTime = value }
    }
    VideoEffectTimeField(
      state: state, label: L10n.Common.duration, seconds: mask.duration,
      limits: minimum...max(minimum, length - mask.startTime)
    ) { value in
      edit(mask) { $0.duration = value }
    }
    VStack(alignment: .leading, spacing: 4) {
      HStack {
        Text(L10n.VideoEffects.strength)
        Spacer()
        Text((strength ?? mask.strength).formatted(.percent.precision(.fractionLength(0))))
          .monospacedDigit().foregroundStyle(.secondary)
      }
      Slider(value: Binding(get: { strength ?? mask.strength }, set: { strength = $0 }), in: 0...1) { editing in
        if !editing, let value = strength {
          edit(mask) { $0.strength = value }
          strength = nil
        }
      }
      .accessibilityLabel(L10n.VideoEffects.strength)
    }
    Button(role: .destructive) {
      state.removePrivacyMask(id: mask.id)
    } label: {
      Label(L10n.Common.delete, systemImage: "trash")
    }
    .controlSize(.small)
  }

  private func edit(_ mask: VideoEditorPrivacyMask, _ change: (inout VideoEditorPrivacyMask) -> Void) {
    guard var copy = state.privacyMasks.first(where: { $0.id == mask.id }) else { return }
    change(&copy)
    state.updatePrivacyMask(copy)
    if let updated = state.selectedPrivacyMask { state.selectPrivacyMask(updated) }
  }
}

/// Only commit after Return, focus loss or a stepper click. This lets someone
/// enter a decimal duration without creating an undo step for every digit.
struct VideoEffectTimeField: View {
  let state: VideoEditorState
  let label: String
  let seconds: Double
  let limits: ClosedRange<Double>
  let commit: (Double) -> Void
  @State private var draft = ""
  @State private var token = UUID().uuidString
  @FocusState private var focused: Bool

  var body: some View {
    HStack(spacing: 5) {
      Text(label).fixedSize(horizontal: false, vertical: true)
      Spacer(minLength: 2)
      TextField(label, text: $draft)
        .labelsHidden()
        .monospacedDigit()
        .multilineTextAlignment(.trailing)
        .frame(width: 76)
        .focused($focused)
        .onSubmit { focused = false }
        .onChange(of: focused) { active in
          if active {
            state.beginTextFieldEditing(token: token)
          } else {
            state.endTextFieldEditing(token: token)
            let normalized = draft.trimmingCharacters(in: .whitespacesAndNewlines)
              .replacingOccurrences(of: ",", with: ".")
            setValue(Double(normalized) ?? seconds)
          }
        }
        .onDisappear { state.endTextFieldEditing(token: token) }
      Text(L10n.VideoEffects.seconds).foregroundStyle(.secondary)
      Stepper(label, value: Binding(get: { seconds }, set: setValue), in: limits, step: 0.1)
        .labelsHidden()
        .controlSize(.small)
    }
    .onAppear { draft = formatted(seconds) }
    .onChange(of: seconds) { value in draft = formatted(value) }
  }

  private func formatted(_ value: Double) -> String {
    value.formatted(.number.grouping(.never).precision(.fractionLength(0...3)))
  }

  private func setValue(_ requested: Double) {
    let value = requested.isFinite ? min(limits.upperBound, max(limits.lowerBound, requested)) : seconds
    draft = formatted(value)
    if abs(value - seconds) > 0.0001 { commit(value) }
  }
}
