//
//  CaptureNamingEditor.swift
//  Snapzy
//

import SwiftUI

extension CaptureOutputKind: Identifiable {
  var id: Self { self }

  var templateTitle: String {
    switch self {
    case .screenshot: L10n.PreferencesCapture.screenshotTemplateTitle
    case .recording: L10n.PreferencesCapture.recordingTemplateTitle
    }
  }

  var templateSymbol: String { self == .screenshot ? "camera" : "video" }
  var templateAnchor: String { self == .screenshot ? L10n.CaptureNaming.format : templateTitle }
}

struct CaptureNamingRow: View {
  let kind: CaptureOutputKind
  let fileExtension: String
  let template: String
  let shared: Bool
  let customize: () -> Void
  @Environment(\.preferencesHighlightedSetting) private var highlight
  @AppStorage private var useUTC: Bool
  @AppStorage private var removeInvalid: Bool

  init(
    kind: CaptureOutputKind, fileExtension: String, template: String, shared: Bool = false,
    customize: @escaping () -> Void
  ) {
    self.kind = kind
    self.fileExtension = fileExtension
    self.template = template
    self.shared = shared
    self.customize = customize
    _useUTC = AppStorage(wrappedValue: false, kind.utcKey)
    _removeInvalid = AppStorage(wrappedValue: false, kind.removeInvalidKey)
  }

  var body: some View {
    let options = CaptureNamingOptions(useUTC: useUTC, removeInvalidCharacters: removeInvalid)
    let title = shared ? L10n.CaptureNaming.format : kind.templateTitle
    let preview = kind.preview(
      kind.normalizedTemplate(template), fileExtension: fileExtension, options: options, date: Date()
    )
    HStack(spacing: 10) {
      Image(systemName: shared ? "doc.text" : kind.templateSymbol)
        .font(.system(size: 15, weight: .medium))
        .foregroundStyle(.secondary)
        .frame(width: 22)
        .accessibilityHidden(true)
      VStack(alignment: .leading, spacing: 3) {
        Text(title)
        Text(verbatim: preview)
          .font(.caption.monospacedDigit())
          .foregroundStyle(.secondary)
          .lineLimit(1)
          .truncationMode(.middle)
          .accessibilityLabel(kind == .screenshot
            ? L10n.PreferencesCapture.screenshotPreview(preview)
            : L10n.PreferencesCapture.recordingPreview(preview))
          .help(preview)
      }
      Spacer(minLength: 0)
      Button(L10n.CaptureNaming.customize, action: customize)
        .accessibilityLabel("\(title) – \(L10n.CaptureNaming.customize)")
        .fixedSize()
    }
    .id(kind.templateAnchor)
    .background(
      Radius.rect(Radius.card).fill(Color.accentColor.opacity(highlight == kind.templateAnchor ? 0.16 : 0))
        .padding(.horizontal, -6).padding(.vertical, -4)
    )
    .padding(.vertical, 2)
  }
}

private extension CaptureOutputKind {
  func preview(_ template: String, fileExtension: String, options: CaptureNamingOptions, date: Date) -> String {
    let name = CaptureOutputNaming.resolveTemplateBaseName(
      template, kind: self, date: date,
      context: CaptureContext(appName: "Safari", windowTitle: "GitHub"),
      options: options, counter: nextNumber(in: .standard)
    )
    return "\(name).\(fileExtension)"
  }
}

struct CaptureNamingEditor: View {
  private static let fieldHeight: CGFloat = 62

  let kind: CaptureOutputKind
  let fileExtension: String
  let sharedRecordingExtension: String?
  let save: (String, CaptureNamingOptions) -> Void
  @Environment(\.dismiss) private var dismiss
  @State private var template: String
  @State private var options: CaptureNamingOptions
  @State private var target = CaptureTemplateField.Target()
  @State private var plainText = false
  @State private var drag: (label: String, point: CGPoint)?
  @State private var fieldOrigin: CGPoint = .zero
  @Namespace private var fieldSpace

  init(
    kind: CaptureOutputKind, fileExtension: String, sharedRecordingExtension: String? = nil,
    template: String, options: CaptureNamingOptions,
    save: @escaping (String, CaptureNamingOptions) -> Void
  ) {
    self.kind = kind
    self.fileExtension = fileExtension
    self.sharedRecordingExtension = sharedRecordingExtension
    self.save = save
    _template = State(initialValue: template)
    _options = State(initialValue: options)
  }

  var body: some View {
    let shared = sharedRecordingExtension != nil
    let title = shared ? L10n.CaptureNaming.format : kind.templateTitle
    VStack(alignment: .leading, spacing: 14) {
      VStack(alignment: .leading, spacing: 5) {
        HStack {
          Label(title, systemImage: shared ? "doc.text" : kind.templateSymbol).font(.headline)
          Spacer()
          Toggle(isOn: $plainText) {
            Label(L10n.Common.text, systemImage: "chevron.left.forwardslash.chevron.right")
          }
          .toggleStyle(.button)
          .controlSize(.small)
        }
        Text(L10n.CaptureNaming.hint).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
      }

      CaptureTemplateField(template: $template, target: target, title: title, plainText: plainText, submit: confirm)
        .frame(height: Self.fieldHeight)
        .background(Color(nsColor: .textBackgroundColor), in: Radius.controlRect(forHeight: Self.fieldHeight))
        .overlay(Radius.controlRect(forHeight: Self.fieldHeight).strokeBorder(.separator))
        .background {
          GeometryReader { geometry in
            let origin = geometry.frame(in: .named(fieldSpace)).origin
            Color.clear.onAppear { fieldOrigin = origin }.onChange(of: origin) { fieldOrigin = $0 }
          }
        }
        .overlay(alignment: .topLeading) {
          if let drag {
            Text(drag.label)
              .font(.callout.weight(.medium))
              .padding(.horizontal, 8).padding(.vertical, 4)
              .foregroundStyle(.white)
              .background(Color.accentColor, in: Capsule())
              .shadow(radius: 3)
              .offset(x: drag.point.x + 8, y: drag.point.y + 6)
              .allowsHitTesting(false)
          }
        }
        .zIndex(1)

      TimelineView(.periodic(from: .now, by: 1)) { timeline in
        HStack(alignment: .firstTextBaseline, spacing: 10) {
          Text(L10n.Common.preview).foregroundStyle(.secondary)
          VStack(alignment: .leading, spacing: 5) {
            previewRow(kind, fileExtension: fileExtension, date: timeline.date)
            if let sharedRecordingExtension {
              previewRow(.recording, fileExtension: sharedRecordingExtension, date: timeline.date)
            }
          }
          .monospacedDigit()
          .lineLimit(2)
          .truncationMode(.middle)
          .textSelection(.enabled)
        }
      }

      HStack(alignment: .top, spacing: 16) {
        ForEach(CaptureTemplateFields.columns, id: \.self) { column in
          VStack(spacing: 6) {
            ForEach(column, id: \.self) { field in
              tokenButton(field)
            }
          }
        }
      }
      .padding(12)
      .background(.quaternary.opacity(0.5), in: Radius.rect(Radius.card))

      VStack(alignment: .leading, spacing: 6) {
        Toggle(L10n.CaptureNaming.removeInvalid, isOn: $options.removeInvalidCharacters)
        Toggle(L10n.CaptureNaming.utc, isOn: $options.useUTC)
      }
      .toggleStyle(.checkbox)

      Divider()
      HStack {
        Button(L10n.Common.resetToDefault) {
          template = kind.defaultTemplate
          options = .init()
        }
        Spacer()
        Button(L10n.Common.cancel) { dismiss() }.keyboardShortcut(.cancelAction)
        Button(L10n.Common.ok, action: confirm).keyboardShortcut(.defaultAction)
      }
    }
    .padding(22)
    .frame(width: 690)
    .coordinateSpace(name: fieldSpace)
  }

  private func previewRow(_ output: CaptureOutputKind, fileExtension: String, date: Date) -> some View {
    HStack(alignment: .firstTextBaseline, spacing: 6) {
      if sharedRecordingExtension != nil {
        Image(systemName: output.templateSymbol)
          .foregroundStyle(.secondary)
          .frame(width: 18)
          .accessibilityLabel(output.templateTitle)
      }
      Text(verbatim: output.preview(
        kind.normalizedTemplate(template), fileExtension: fileExtension, options: options, date: date
      ))
    }
  }

  private func relativePoint(_ point: CGPoint) -> CGPoint {
    CGPoint(x: point.x - fieldOrigin.x, y: point.y - fieldOrigin.y)
  }

  private func tokenButton(_ field: String) -> some View {
    let token = "{\(field)}"
    let label = CaptureTemplateFields.labels[field] ?? field
    return Button {
      target.insert(token)
    } label: {
      HStack(spacing: 4) {
        Text(label).font(.system(size: 12)).lineLimit(2).fixedSize(horizontal: false, vertical: true)
        Spacer(minLength: 0)
        Text(verbatim: token)
          .font(.system(size: 11, weight: .medium, design: .monospaced))
          .padding(.horizontal, 6)
          .frame(height: 22)
          .background(Color.accentColor.opacity(0.2), in: Capsule())
      }
      .frame(maxWidth: .infinity, minHeight: 24)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityLabel(label)
    .help("\(label)  \(token)")
    .simultaneousGesture(
      DragGesture(minimumDistance: 4, coordinateSpace: .named(fieldSpace))
        .onChanged { value in
          let point = relativePoint(value.location)
          drag = (label, point)
          target.drag(to: point)
        }
        .onEnded { value in
          drag = nil
          target.drag(to: relativePoint(value.location), dropping: token)
        }
    )
  }

  private func confirm() {
    save(kind.normalizedTemplate(template), options)
    dismiss()
  }
}
