//
//  PreferencesAnnotateSettingsView.swift
//  Snapzy
//
//  Annotate preferences tab for editor behavior settings.
//

import SwiftUI

struct AnnotateSettingsView: View {
  @Environment(\.usesWorkspaceLayout) private var modern
  @AppStorage(PreferencesKeys.editorToolbarFavorites) private var favorites = ""
  @AppStorage(PreferencesKeys.editorShowsAllTools) private var showAll = false
  @State private var customizing = false
  @AppStorage(PreferencesKeys.annotateClipboardImageOpenBehavior)
  private var annotateClipboardImageOpenBehavior = AnnotateClipboardImageBehavior.ask.rawValue
  @AppStorage(PreferencesKeys.annotateDefaultTool)
  private var annotateDefaultTool = AnnotationToolType.selection.rawValue
  @AppStorage(PreferencesKeys.annotateRememberLastTool)
  private var annotateRememberLastTool = false
  @AppStorage(PreferencesKeys.annotateCloseAfterDrag) private var annotateCloseAfterDrag = true
  @AppStorage(PreferencesKeys.annotateBringForwardAfterDrag)
  private var annotateBringForwardAfterDrag = false
  @AppStorage(PreferencesKeys.annotateQuickPropertiesSyncEnabled)
  private var annotateQuickPropertiesSyncEnabled = true
  @AppStorage(PreferencesKeys.annotateCombineSaveAsEdit)
  private var annotateCombineSaveAsEdit = true
  @AppStorage(PreferencesKeys.annotateCropSnapToEdgesEnabled)
  private var annotateCropSnapToEdgesEnabled = true
  @AppStorage(PreferencesKeys.annotateAutoExpandCanvasEnabled)
  private var annotateAutoExpandCanvasEnabled = true
  @AppStorage(PreferencesKeys.annotateHighlighterTextSnappingEnabled)
  private var annotateHighlighterTextSnappingEnabled = true
  @AppStorage(PreferencesKeys.annotateAutoSelectTextEnabled)
  private var annotateAutoSelectTextEnabled = true

  var body: some View {
    Form {
      if !modern {
        Section {
          AnnotateSettingsPreview()
            .padding(.vertical, 4)
        }
      }

      Section {
        SettingRow(
          title: L10n.PreferencesAnnotate.defaultToolTitle,
          description: L10n.PreferencesAnnotate.defaultToolDescription
        ) {
          Picker("", selection: $annotateDefaultTool) {
            ForEach(AnnotationToolType.inlineAnnotateTools) { tool in
              Label(tool.displayName, systemImage: tool.icon).tag(tool.rawValue)
            }
          }
          .labelsHidden()
          .pickerStyle(.menu)
          .fixedSize()
          .frame(width: 180, alignment: .trailing)
        }
        .disabled(annotateRememberLastTool)
        .opacity(annotateRememberLastTool ? 0.5 : 1)

        SettingRow(
          title: L10n.PreferencesAnnotate.rememberLastToolTitle,
          description: L10n.PreferencesAnnotate.rememberLastToolDescription
        ) {
          Toggle("", isOn: $annotateRememberLastTool)
            .labelsHidden()
        }

        SettingRow(
          title: L10n.PreferencesAnnotate.quickPropertiesSyncTitle,
          description: L10n.PreferencesAnnotate.quickPropertiesSyncDescription
        ) {
          Toggle("", isOn: $annotateQuickPropertiesSyncEnabled)
            .labelsHidden()
        }
        if modern {
          let count = EditorToolOrder(stored: favorites).favorites.count
          let detail = showAll ? L10n.EditorLayout.showAll :
            "\(L10n.SettingsLayout.favorites) (\(count)) · \(L10n.SettingsLayout.toolbarHint)"
          SettingRow(title: L10n.SettingsLayout.toolbar, description: detail, descriptionStyle: .subtitle) {
            Button(L10n.EditorLayout.customize) { customizing.toggle() }
              .popover(isPresented: $customizing) {
                EditorToolbarPicker(stored: $favorites, showAll: $showAll)
              }
          }
        }
      } header: {
        HStack {
          Text(L10n.PreferencesAnnotate.toolsSection)
          if modern {
            Spacer()
            Button {
              AnnotateManager.shared.openEmptyAnnotation()
            } label: {
              Label(L10n.SettingsLayout.openEditor, systemImage: "macwindow")
            }
            .buttonStyle(.link)
          }
        }
      }

      Section(L10n.PreferencesAnnotate.drawingSection) {
        SettingRow(
          title: L10n.AnnotateUI.autoExpandCanvas,
          description: L10n.AnnotateUI.autoExpandCanvasDescription
        ) {
          Toggle("", isOn: $annotateAutoExpandCanvasEnabled)
            .labelsHidden()
        }

        SettingRow(
          title: L10n.AnnotateUI.cropSnapToEdges,
          description: L10n.AnnotateUI.cropSnapToEdgesDescription
        ) {
          Toggle("", isOn: $annotateCropSnapToEdgesEnabled)
            .labelsHidden()
        }

        SettingRow(
          title: L10n.AnnotateUI.highlighterTextSnapping,
          description: L10n.AnnotateUI.highlighterTextSnappingDescription
        ) {
          Toggle("", isOn: $annotateHighlighterTextSnappingEnabled)
            .labelsHidden()
        }

        SettingRow(
          title: L10n.AnnotateUI.autoSelectText,
          description: L10n.AnnotateUI.autoSelectTextDescription
        ) {
          Toggle("", isOn: $annotateAutoSelectTextEnabled)
            .labelsHidden()
        }
      }

      Section(L10n.PreferencesAnnotate.openSaveSection) {
        SettingRow(
          title: L10n.PreferencesAnnotate.clipboardTitle,
          description: L10n.PreferencesAnnotate.clipboardDescription
        ) {
          Picker("", selection: $annotateClipboardImageOpenBehavior) {
            ForEach(AnnotateClipboardImageBehavior.allCases) { behavior in
              Text(behavior.displayName).tag(behavior.rawValue)
            }
          }
          .labelsHidden()
          .pickerStyle(.menu)
          .fixedSize()
          .frame(width: 180, alignment: .trailing)
        }

        SettingRow(
          title: L10n.PreferencesAnnotate.combineSaveAsEditTitle,
          description: L10n.PreferencesAnnotate.combineSaveAsEditDescription
        ) {
          Toggle("", isOn: $annotateCombineSaveAsEdit)
            .labelsHidden()
        }
      }

      Section(L10n.PreferencesAnnotate.dragSection) {
        SettingRow(
          title: L10n.PreferencesAnnotate.closeAfterDragTitle,
          description: L10n.PreferencesAnnotate.closeAfterDragDescription
        ) {
          Toggle("", isOn: $annotateCloseAfterDrag)
            .labelsHidden()
        }

        SettingRow(
          title: L10n.PreferencesAnnotate.bringForwardAfterDragTitle,
          description: L10n.PreferencesAnnotate.bringForwardAfterDragDescription
        ) {
          Toggle("", isOn: $annotateBringForwardAfterDrag)
            .labelsHidden()
        }
        .disabled(annotateCloseAfterDrag)
      }
    }
    .formStyle(.grouped)
  }
}

#Preview {
  AnnotateSettingsView()
    .frame(width: 600, height: 550)
}
