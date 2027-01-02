//
//  RedactionCategoryButton.swift
//  Snapzy
//

import SwiftUI

/// The shield remains a one-click action. Its adjacent disclosure and
/// the setting edit the same local selection without starting a scan.
struct RedactionCategoryButton: View {
  var showsLabel = false
  var arrowEdge: Edge = .top
  @State private var isPresented = false

  var body: some View {
    Group {
      if showsLabel {
        Button(L10n.Common.edit) { isPresented.toggle() }
      } else {
        Button { isPresented.toggle() } label: {
          Image(systemName: "chevron.down")
            .font(.system(size: 10, weight: .semibold))
            .frame(width: 18, height: 24)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
      }
    }
    .accessibilityLabel(L10n.SelectiveRedaction.categories)
    .help(L10n.SelectiveRedaction.categories)
    .popover(isPresented: $isPresented, arrowEdge: arrowEdge) {
      RedactionCategoryPicker()
    }
  }
}

struct RedactionCategoryPicker: View {
  @AppStorage(PreferencesKeys.editorRedactionCategories)
  private var stored = EditorRedactionSelection.initial.stored
  @Environment(\.dismiss) private var dismiss

  var body: some View {
    VStack(alignment: .leading, spacing: 9) {
      Text(L10n.SelectiveRedaction.categories).font(.headline)
      ForEach(SensitiveDataCategory.allCases) { category in
        if category == .faces { Divider() }
        Toggle(category.displayName, isOn: binding(for: category))
          .toggleStyle(.checkbox)
      }
      Text(stored.isEmpty ? L10n.SelectiveRedaction.empty : L10n.SelectiveRedaction.review)
        .font(.caption)
        .foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
      Divider()
      HStack {
        Button(L10n.Common.reset) { stored = EditorRedactionSelection.initial.stored }
          .disabled(stored == EditorRedactionSelection.initial.stored)
        Spacer()
        Button(L10n.Common.done) { dismiss() }
          .keyboardShortcut(.defaultAction)
      }
    }
    .padding(16)
    .frame(width: 270)
  }

  private func binding(for category: SensitiveDataCategory) -> Binding<Bool> {
    Binding(
      get: { EditorRedactionSelection(stored: stored).categories.contains(category) },
      set: { enabled in
        var selection = EditorRedactionSelection(stored: stored)
        if enabled {
          selection.categories.insert(category)
        } else {
          selection.categories.remove(category)
        }
        stored = selection.stored
      }
    )
  }
}
