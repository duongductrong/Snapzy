//
//  PreferencesAllInOneSettingsView.swift
//  Snapzy
//
//  Advanced customization UI for All-in-One Capture Mode under Settings -> Capture -> All-in-One.
//

import SwiftUI
import UniformTypeIdentifiers

extension UTType {
  static let allInOneActionReorder = UTType("com.snapzy.all-in-one-action-reorder") ?? .text
}

struct AllInOneSettingsSections: View {
  @ObservedObject private var store = AllInOneConfigurationStore.shared
  @AppStorage(PreferencesKeys.hideAreaToolbarWhileDragging)
  private var hideAreaToolbarWhileDragging = false
  @State private var draggedAction: AllInOneActionKind?
  @State private var activeDragID: UUID?
  @StateObject private var dragEndMonitor = PreferencesDragEndMouseUpMonitor()

  private var config: AllInOneConfiguration { store.configuration }

  var body: some View {
    appearanceSection
    actionsSection
    behaviorSection
  }

  // MARK: - Appearance & Layout

  private var appearanceSection: some View {
    Section(L10n.AllInOne.settingsAppearanceSection) {
      SettingRow(
        title: L10n.AllInOne.settingsDisplayStyle,
        description: L10n.AllInOne.settingsDisplayStyleDescription
      ) {
        Picker("", selection: Binding(
          get: { config.displayStyle },
          set: { store.setDisplayStyle($0) }
        )) {
          ForEach(AllInOneDisplayStyle.allCases) { style in
            Text(style.title).tag(style)
          }
        }
        .labelsHidden()
        .fixedSize()
      }

      SettingRow(
        title: L10n.AllInOne.settingsShowScopeSwitcher,
        description: L10n.AllInOne.settingsShowScopeSwitcherDesc
      ) {
        Toggle("", isOn: Binding(
          get: { config.showsTargetScopeSwitcher },
          set: { store.setShowsTargetScopeSwitcher($0) }
        ))
        .labelsHidden()
      }

      SettingRow(
        title: L10n.AllInOne.settingsShowPrecisionPill,
        description: L10n.AllInOne.settingsShowPrecisionPillDesc
      ) {
        Toggle("", isOn: Binding(
          get: { config.showsPrecisionPill },
          set: { store.setShowsPrecisionPill($0) }
        ))
        .labelsHidden()
      }

      SettingRow(
        title: L10n.AllInOne.settingsShowOverflowMenu,
        description: L10n.AllInOne.settingsShowOverflowMenuDesc
      ) {
        Toggle("", isOn: Binding(
          get: { config.showsOverflowMenu },
          set: { store.setShowsOverflowMenu($0) }
        ))
        .labelsHidden()
      }
    }
  }

  // MARK: - Visible Actions & Order (Advanced Customizer)

  private var actionsSection: some View {
    Section(L10n.AllInOne.settingsActionsSection) {
      VStack(alignment: .leading, spacing: 10) {
        Text(L10n.AllInOne.settingsActionsDescription)
          .font(.caption)
          .foregroundColor(.secondary)
          .fixedSize(horizontal: false, vertical: true)

        VStack(spacing: 0) {
          ForEach(Array(store.entries.enumerated()), id: \.element.kind) { index, entry in
            AllInOneActionConfigRow(
              entry: entry,
              index: index,
              store: store,
              draggedAction: $draggedAction,
              activeDragID: $activeDragID
            )
            if index < store.entries.count - 1 {
              Divider()
            }
          }
        }
        .onAppear {
          let dragged = $draggedAction
          let active = $activeDragID
          dragEndMonitor.start {
            if dragged.wrappedValue != nil { dragged.wrappedValue = nil }
            if active.wrappedValue != nil { active.wrappedValue = nil }
          }
        }
        .onDisappear {
          dragEndMonitor.stop()
        }

        if (config.displayStyle == .iconAndLabel || config.displayStyle == .compactPill) && store.visibleEntries.count > 7 {
          HStack(alignment: .top, spacing: 6) {
            Image(systemName: "info.circle")
              .font(.system(size: 11))
              .foregroundColor(.orange)
              .padding(.top, 1)
            Text(L10n.AllInOne.settingsTooManyActionsHint)
              .font(.caption)
              .foregroundColor(.secondary)
              .fixedSize(horizontal: false, vertical: true)
          }
        }

        HStack {
          Button(L10n.AllInOne.settingsConfigureShortcut) {
            PreferencesNavigationState.shared.select(.shortcuts)
          }
          .buttonStyle(.bordered)
          .controlSize(.regular)

          Spacer()

          Button(L10n.AllInOne.settingsResetButton) {
            store.resetToDefaults()
          }
          .buttonStyle(.bordered)
          .controlSize(.regular)
        }
      }
      .padding(.vertical, 4)
    }
  }

  // MARK: - Behavior

  private var behaviorSection: some View {
    Section(L10n.AllInOne.settingsBehaviorSection) {
      SettingRow(
        title: L10n.AllInOne.settingsEntryMode,
        description: L10n.AllInOne.settingsEntryModeDesc
      ) {
        Picker("", selection: Binding(
          get: { config.entryMode },
          set: { store.setEntryMode($0) }
        )) {
          ForEach(AllInOneEntryMode.allCases) { mode in
            Text(mode.title).tag(mode)
          }
        }
        .labelsHidden()
        .fixedSize()
      }

      SettingRow(
        title: L10n.AllInOne.settingsRememberLastArea,
        description: L10n.AllInOne.settingsRememberLastAreaDesc
      ) {
        Toggle("", isOn: Binding(
          get: { config.rememberLastArea },
          set: { store.setRememberLastArea($0) }
        ))
        .labelsHidden()
      }

      SettingRow(
        title: L10n.PreferencesCapture.hideAreaToolbarWhileDraggingTitle,
        description: L10n.PreferencesCapture.hideAreaToolbarWhileDraggingDescription
      ) {
        Toggle("", isOn: $hideAreaToolbarWhileDragging)
          .labelsHidden()
      }

      SettingRow(
        title: L10n.AllInOne.settingsRecordBehavior,
        description: L10n.AllInOne.settingsRecordBehaviorDesc
      ) {
        Picker("", selection: Binding(
          get: { config.recordBehavior },
          set: { store.setRecordBehavior($0) }
        )) {
          ForEach(AllInOneRecordBehavior.allCases) { behavior in
            Text(behavior.title).tag(behavior)
          }
        }
        .labelsHidden()
        .fixedSize()
      }

      SettingRow(
        title: L10n.AllInOne.settingsReturnAction,
        description: L10n.AllInOne.settingsReturnActionDesc
      ) {
        Picker("", selection: Binding<String>(
          get: { config.primaryReturnAction?.rawValue ?? "" },
          set: { raw in
            store.setPrimaryReturnAction(AllInOneActionKind(rawValue: raw))
          }
        )) {
          Text(L10n.AllInOne.returnActionFirstVisible).tag("")
          Divider()
          ForEach(AllInOneActionKind.allCases) { kind in
            Text(kind.title).tag(kind.rawValue)
          }
        }
        .labelsHidden()
        .fixedSize()
      }

      SettingRow(
        title: L10n.AllInOne.settingsDoubleClick,
        description: L10n.AllInOne.settingsDoubleClickDesc
      ) {
        Picker("", selection: Binding(
          get: { config.doubleClickAction },
          set: { store.setDoubleClickAction($0) }
        )) {
          ForEach(AllInOneDoubleClickAction.allCases) { action in
            Text(action.title).tag(action)
          }
        }
        .labelsHidden()
        .fixedSize()
      }
    }
  }
}

// MARK: - Action Customization Row

private struct AllInOneActionConfigRow: View {
  let entry: AllInOneActionEntry
  let index: Int
  @ObservedObject var store: AllInOneConfigurationStore
  @Binding var draggedAction: AllInOneActionKind?
  @Binding var activeDragID: UUID?

  @State private var isHandleHovered = false
  @State private var keyDraft: String = ""

  private var isReturnPrimary: Bool {
    store.configuration.resolvedReturnAction == entry.kind
  }

  private var isReservedConflict: Bool {
    guard let acc = entry.accelerator else { return false }
    return store.configuration.showsTargetScopeSwitcher && AllInOneActionEntry.reservedScopeKeys.contains(acc)
  }

  var body: some View {
    HStack(spacing: 8) {
      Image(systemName: "line.3.horizontal")
        .font(.system(size: 11, weight: .medium))
        .foregroundStyle(isHandleHovered ? .secondary : .quaternary)
        .frame(width: 14)
        .contentShape(Rectangle().inset(by: -4))
        .onHover { isHandleHovered = $0 }
        .onDrag {
          let dragID = UUID()
          activeDragID = dragID
          draggedAction = entry.kind

          let provider = AllInOneDragTrackingProvider()
          if let data = entry.kind.rawValue.data(using: .utf8) {
            provider.registerDataRepresentation(
              forTypeIdentifier: UTType.allInOneActionReorder.identifier,
              visibility: .all
            ) { completion in
              completion(data, nil)
              return nil
            }
          }
          provider.onDeinit = { [dragID] in
            Task { @MainActor in
              if activeDragID == dragID {
                activeDragID = nil
                draggedAction = nil
              }
            }
          }
          return provider
        } preview: {
          Color.clear.frame(width: 1, height: 1)
        }

      Image(systemName: entry.kind.systemImage)
        .font(.system(size: 13, weight: .medium))
        .foregroundColor(entry.isVisible ? .primary : .secondary)
        .frame(width: 20)

      VStack(alignment: .leading, spacing: 1) {
        HStack(spacing: 5) {
          Text(entry.kind.title)
            .font(.system(size: 13, weight: .regular))
            .foregroundColor(entry.isVisible ? .primary : .secondary)

          if isReturnPrimary {
            Text(verbatim: "↩")
              .font(.system(size: 10, weight: .semibold, design: .rounded))
              .foregroundColor(.accentColor)
              .padding(.horizontal, 5)
              .padding(.vertical, 1)
              .background(Capsule(style: .continuous).fill(Color.accentColor.opacity(0.14)))
          }
        }
      }

      Spacer()

      if isReservedConflict {
        Image(systemName: "exclamationmark.triangle.fill")
          .font(.system(size: 11))
          .foregroundColor(.orange)
          .help(L10n.AllInOne.settingsKeyConflictTooltip)
      }

      // Single-key accelerator input
      // Hidden label: inside a grouped Form a titled TextField renders its title above the field.
      TextField(L10n.AllInOne.settingsKeyPlaceholder, text: $keyDraft, prompt: Text(verbatim: "–"))
        .labelsHidden()
        .help(L10n.AllInOne.settingsKeyPlaceholder)
        .textFieldStyle(.roundedBorder)
        .font(.system(size: 11, weight: .semibold, design: .monospaced))
        .multilineTextAlignment(.center)
        .frame(width: 36)
        .onAppear {
          keyDraft = entry.accelerator ?? ""
        }
        .onChange(of: entry.accelerator) { newValue in
          let expected = newValue ?? ""
          if keyDraft != expected {
            keyDraft = expected
          }
        }
        .onChange(of: keyDraft) { newValue in
          let cleaned = newValue.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
          if cleaned.isEmpty {
            store.setAccelerator(nil, for: entry.kind)
          } else {
            let lastChar = String(cleaned.suffix(1))
            if let normalized = AllInOneActionEntry.normalizedAccelerator(lastChar) {
              if keyDraft != normalized {
                keyDraft = normalized
              }
              store.setAccelerator(normalized, for: entry.kind)
            } else {
              keyDraft = entry.accelerator ?? ""
            }
          }
        }

      Toggle("", isOn: Binding(
        get: { entry.isVisible },
        set: { store.setVisible(entry.kind, visible: $0) }
      ))
      .labelsHidden()
      .disabled(entry.isVisible && !store.canHide(entry.kind))
    }
    .padding(.vertical, 6)
    // Drag highlight bleeds past the content so the row's controls stay flush with the Form's other rows.
    .background(
      (draggedAction == entry.kind ? Color(NSColor.selectedControlColor).opacity(0.14) : Color.clear)
        .padding(.horizontal, -6)
    )
    .opacity(draggedAction == entry.kind ? 0.45 : 1.0)
    .onDrop(of: [UTType.allInOneActionReorder], delegate: AllInOneReorderDropDelegate(
      targetAction: entry.kind,
      targetIndex: index,
      store: store,
      draggedAction: $draggedAction
    ))
  }
}

private final class AllInOneDragTrackingProvider: NSItemProvider {
  var onDeinit: (() -> Void)?
  deinit {
    onDeinit?()
  }
}

private struct AllInOneReorderDropDelegate: DropDelegate {
  let targetAction: AllInOneActionKind
  let targetIndex: Int
  let store: AllInOneConfigurationStore
  @Binding var draggedAction: AllInOneActionKind?

  func dropEntered(info: DropInfo) {
    guard let draggedAction,
          draggedAction != targetAction,
          let sourceIndex = store.entries.firstIndex(where: { $0.kind == draggedAction })
    else {
      return
    }
    withAnimation(.easeInOut(duration: 0.16)) {
      let destination = targetIndex > sourceIndex ? targetIndex + 1 : targetIndex
      store.moveAction(from: IndexSet(integer: sourceIndex), to: destination)
    }
  }

  func dropUpdated(info: DropInfo) -> DropProposal? {
    DropProposal(operation: .move)
  }

  func performDrop(info: DropInfo) -> Bool {
    draggedAction = nil
    return true
  }
}
