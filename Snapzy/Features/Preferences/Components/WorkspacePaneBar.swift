//
//  WorkspacePaneBar.swift
//  Snapzy
//

import SwiftUI

/// Keep the active category visible, even on pages with long forms.
/// At narrow widths place the action underneath before falling back to a menu.
struct WorkspacePaneBar<Pane: Hashable & CaseIterable, Action: View>: View {
  @Binding var selection: Pane
  let title: (Pane) -> String
  @ViewBuilder let action: () -> Action

  var body: some View {
    ViewThatFits(in: .horizontal) {
      HStack(spacing: 12) {
        picker.pickerStyle(.segmented).fixedSize()
        Spacer(minLength: 8)
        action().fixedSize()
      }
      HStack {
        picker.pickerStyle(.menu).fixedSize()
        Spacer()
        action()
      }
    }
    .buttonStyle(.link)
    .padding(.horizontal, 26)
    .padding(.top, 19)
    .padding(.bottom, 4)
  }

  private var picker: some View {
    Picker(title(selection), selection: $selection) {
      ForEach(Array(Pane.allCases), id: \.self) { pane in
        Text(title(pane)).tag(pane)
      }
    }
    .labelsHidden()
  }
}

struct WorkspacePreviewButton<Preview: View>: View {
  @State private var isPresented = false
  var label = L10n.SettingsLayout.preview
  @ViewBuilder let preview: () -> Preview

  var body: some View {
    Button { isPresented.toggle() } label: {
      Label(label, systemImage: "eye")
    }
    .buttonStyle(.link)
    .popover(isPresented: $isPresented) {
      VStack(spacing: 14) {
        preview()
        Button(L10n.Common.done) { isPresented = false }
          .keyboardShortcut(.defaultAction)
      }
      .padding(18)
    }
  }
}
