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
          maskControls(selected).id(selected.id)
        }
        Divider()
        FreezeFrameSection(state: state)
        if !state.privacyMasks.isEmpty {
          Divider()
          ForEach(state.privacyMasks.sorted { $0.startTime < $1.startTime }) { mask in
            Button {
              state.selectPrivacyMask(mask)
            } label: {
              HStack {
                Label(mask.style.title, systemImage: mask.style.symbol)
                if mask.firstTrackingLoss != nil {
                  Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                    .accessibilityLabel(L10n.MaskTracking.lost)
                } else if mask.motion != nil {
                  Image(systemName: "viewfinder")
                    .accessibilityLabel(L10n.MaskTracking.review)
                }
                Spacer(minLength: 2)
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
    HStack(spacing: 6) {
      if mask.motion == nil {
        Button {
          state.trackSelectedMask()
        } label: {
          Label(L10n.MaskTracking.track, systemImage: "viewfinder")
        }
        .help(L10n.MaskTracking.help)
      } else {
        Button {
          state.removeMaskTracking()
        } label: {
          Label(L10n.MaskTracking.stop, systemImage: "xmark.circle")
        }
      }
      Spacer(minLength: 0)
      Button(role: .destructive) {
        state.removePrivacyMask(id: mask.id)
      } label: {
        Label(L10n.Common.delete, systemImage: "trash").labelStyle(.iconOnly)
      }
      .help(L10n.Common.delete)
    }
    .controlSize(.small)
    if state.maskTrackingFailed {
      Text(L10n.MaskTracking.failed)
        .foregroundStyle(.secondary)
        .font(.callout)
        .fixedSize(horizontal: false, vertical: true)
    } else if mask.firstTrackingLoss != nil {
      VStack(alignment: .leading, spacing: 5) {
        Label {
          Text(L10n.MaskTracking.lost)
        } icon: {
          Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
        }
        .font(.callout)
        .fixedSize(horizontal: false, vertical: true)
        Button(L10n.MaskTracking.inspect) { state.showTrackingLoss() }
          .controlSize(.small)
      }
    } else if mask.motion != nil {
      Text(L10n.MaskTracking.review)
        .foregroundStyle(.secondary)
        .font(.caption)
        .fixedSize(horizontal: false, vertical: true)
    }
  }

  private func edit(_ mask: VideoEditorPrivacyMask, _ change: (inout VideoEditorPrivacyMask) -> Void) {
    guard var copy = state.privacyMasks.first(where: { $0.id == mask.id }) else { return }
    change(&copy)
    state.updatePrivacyMask(copy)
    if let updated = state.selectedPrivacyMask { state.selectPrivacyMask(updated) }
  }
}

/// Existing timeline edits commit after Return, focus loss or a stepper click.
/// A new still's draft must be available even if Insert leaves focus here.
struct VideoEffectTimeField: View {
  let state: VideoEditorState
  let label: String
  let seconds: Double
  let limits: ClosedRange<Double>
  var updatesAsTyped = false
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
        .frame(width: 84)
        .focused($focused)
        .onSubmit { focused = false }
        .onChange(of: draft) { raw in
          guard updatesAsTyped, focused, let value = Self.parse(raw) else { return }
          commitIfChanged(clamped(value))
        }
        .onChange(of: focused) { active in
          if active {
            state.beginTextFieldEditing(token: token)
          } else {
            state.endTextFieldEditing(token: token)
            setValue(Self.parse(draft) ?? seconds)
          }
        }
        .onDisappear { state.endTextFieldEditing(token: token) }
      Text(L10n.VideoEffects.seconds).foregroundStyle(.secondary)
      Stepper(label, value: Binding(get: { seconds }, set: setValue), in: limits, step: 0.1)
        .labelsHidden()
        .controlSize(.small)
    }
    .onAppear { draft = formatted(seconds) }
    .onChange(of: seconds) { value in
      if !focused || !updatesAsTyped { draft = formatted(value) }
    }
  }

  static func parse(_ raw: String) -> Double? {
    let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
      .replacingOccurrences(of: ",", with: ".")
    guard text.allSatisfy({ $0.isNumber || $0 == "." }),
          let value = Double(text), value.isFinite else { return nil }
    return value
  }

  private func formatted(_ value: Double) -> String {
    value.formatted(.number.grouping(.never).precision(.fractionLength(0...3)))
  }

  private func setValue(_ requested: Double) {
    let value = clamped(requested)
    draft = formatted(value)
    commitIfChanged(value)
  }

  private func clamped(_ value: Double) -> Double {
    value.isFinite ? min(limits.upperBound, max(limits.lowerBound, value)) : seconds
  }

  private func commitIfChanged(_ value: Double) {
    if abs(value - seconds) > 0.0001 { commit(value) }
  }
}

private struct FreezeFrameSection: View {
  @ObservedObject var state: VideoEditorState
  @State private var proposedDuration = 2.0
  @State private var insertion: Task<Void, Never>?
  @State private var failed = false

  private var selectedStill: TimelineClip? {
    guard let clip = state.selectedClip, clip.freezeFrame != nil else { return nil }
    return clip
  }

  var body: some View {
    let selected = selectedStill
    VStack(alignment: .leading, spacing: 10) {
      Text(L10n.VideoEffects.freeze).font(.headline)
      Text(L10n.VideoEffects.freezeHint)
        .font(.caption)
        .foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
      VideoEffectTimeField(
        state: state, label: L10n.Common.duration, seconds: selected?.duration ?? proposedDuration,
        limits: TimelineClip.minDuration...TimelineClip.maxDurationSeconds,
        updatesAsTyped: selected == nil
      ) { duration in
        if let selected {
          state.resizeFreezeFrame(id: selected.id, duration: duration)
        } else {
          proposedDuration = duration
        }
      }
      .id(selected?.id)

      if let selected {
        Button(role: .destructive) {
          state.removeClip(id: selected.id)
        } label: {
          Label(L10n.Common.delete, systemImage: "trash")
        }
        .disabled(state.clips.count <= 1)
      } else {
        Button {
          failed = false
          insertion = Task { @MainActor in
            defer { insertion = nil }
            do {
              _ = try await state.insertFreezeFrame(duration: proposedDuration)
            } catch {
              failed = !(error is CancellationError)
            }
          }
        } label: {
          Label(L10n.VideoEffects.insert, systemImage: "pause.rectangle")
        }
        .disabled(insertion != nil || state.clips.isEmpty || state.drawingPrivacyMask != nil)
        if failed {
          Text(L10n.VideoEffects.freezeError)
            .foregroundStyle(.secondary)
            .font(.callout)
            .fixedSize(horizontal: false, vertical: true)
        }
      }
    }
    .controlSize(.small)
    .onDisappear { insertion?.cancel() }
  }
}
