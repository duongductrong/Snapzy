//
//  ShortcutRecorderView.swift
//  Snapzy
//
//  SwiftUI view for recording custom keyboard shortcuts
//

import AppKit
import Carbon.HIToolbox
import SwiftUI

/// A view that allows users to record custom keyboard shortcuts
struct ShortcutRecorderView: View {
  let label: String
  let description: String
  let footnote: String?
  @Binding var shortcut: ShortcutConfig?
  let defaultShortcut: ShortcutConfig?
  @Environment(\.usesWorkspaceLayout) private var modern
  let isEnabled: Binding<Bool>?
  let validationIssue: ShortcutValidationIssue?
  /// Swaps shortcuts with the action that owns the rejected combination.
  /// Shown in the validation popover only when the issue carries a swap proposal.
  let onSwap: (() -> Void)?
  let onShortcutChanged: (ShortcutConfig?) -> Bool
  /// Off when the host lays out its own title (e.g. a list row with a subtitle);
  /// the recorder then renders only the keycap field (and options menu).
  let showsLabel: Bool
  /// Off when the host already offers enable / reset elsewhere.
  let showsOptionsMenu: Bool

  @State private var isRecording = false
  @State private var eventMonitor: Any?
  @State private var didSuspendGlobalShortcuts = false

  init(
    label: String,
    description: String = "",
    footnote: String? = nil,
    shortcut: Binding<ShortcutConfig?>,
    defaultShortcut: ShortcutConfig? = nil,
    isEnabled: Binding<Bool>? = nil,
    validationIssue: ShortcutValidationIssue? = nil,
    onSwap: (() -> Void)? = nil,
    showsLabel: Bool = true,
    showsOptionsMenu: Bool = true,
    onShortcutChanged: @escaping (ShortcutConfig?) -> Bool
  ) {
    self.showsLabel = showsLabel
    self.showsOptionsMenu = showsOptionsMenu
    self.label = label
    self.description = description
    self.footnote = footnote
    self._shortcut = shortcut
    self.defaultShortcut = defaultShortcut
    self.isEnabled = isEnabled
    self.validationIssue = validationIssue
    self.onSwap = onSwap
    self.onShortcutChanged = onShortcutChanged
  }

  var body: some View {
    HStack(spacing: 12) {
      if showsLabel {
        if modern {
          Text(label).help(rowHelpText).accessibilityHint(rowHelpText)
        } else if rowHelpText.isEmpty {
          Text(label)
        } else {
          Text(label)
            .hint(rowHelpText, variant: .icon(.info))
        }

        Spacer()
      }

      Button {
        startRecording()
      } label: {
        if isRecording {
          KeyCapRecordingView(minWidth: 100)
        } else if let shortcut {
          KeyCapGroupView(parts: shortcut.displayParts)
        } else {
          KeyCapPlaceholderView(title: L10n.PreferencesShortcuts.setShortcut)
        }
      }
      .buttonStyle(ShortcutKeycapButtonStyle(isRecording: isRecording))
      .shortcutValidationHighlight(issue: validationIssue, onSwap: onSwap)
      .disabled(!isInteractionEnabled)
      .help(isInteractionEnabled ? L10n.ShortcutRecorder.clickToRecord : L10n.ShortcutRecorder.turnOnToEdit)

      if showsOptionsMenu {
        ShortcutOptionsMenuButton(
          isEnabled: toggleBinding,
          isDefault: shortcut == defaultShortcut,
          isBusy: isRecording,
          onReset: resetToDefault
        )
      }
    }
    .workspaceAnchor(label)
    .opacity(rowOpacity)
    .onChange(of: isInteractionEnabled) { newValue in
      if !newValue {
        stopRecording()
      }
    }
    .onDisappear {
      stopRecording()
    }
  }

  private var toggleBinding: Binding<Bool>? {
    guard let isEnabled else { return nil }
    return Binding(
      get: { isEnabled.wrappedValue },
      set: { isEnabled.wrappedValue = $0 }
    )
  }

  /// Description + footnote, shown from the ⓘ beside the title like `SettingRow`.
  private var rowHelpText: String {
    var parts: [String] = []
    if !description.isEmpty { parts.append(description) }
    if let footnote { parts.append(footnote) }
    return parts.joined(separator: "\n")
  }

  private var rowOpacity: Double {
    guard let isEnabled else { return 1 }
    return isEnabled.wrappedValue ? 1 : 0.62
  }

  private var isInteractionEnabled: Bool {
    isEnabled?.wrappedValue ?? true
  }

  private func resetToDefault() {
    if onShortcutChanged(defaultShortcut) {
      shortcut = defaultShortcut
    }
  }

  private func startRecording() {
    guard !isRecording, isInteractionEnabled else { return }
    isRecording = true
    KeyboardShortcutManager.shared.beginTemporaryShortcutSuppression()
    didSuspendGlobalShortcuts = true

    // Add local event monitor for key events
    eventMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
      // Escape cancels recording
      if event.keyCode == UInt16(kVK_Escape) {
        stopRecording()
        return nil
      }

      // Backspace/Delete clears only the shortcut value. The row toggle is independent.
      if isClearShortcutEvent(event) {
        _ = onShortcutChanged(nil)
        stopRecording()
        return nil
      }

      // Try to create shortcut from event
      if let newShortcut = ShortcutConfig(from: event) {
        _ = onShortcutChanged(newShortcut)
        stopRecording()
        return nil
      }

      // Invalid shortcut (no modifier), keep recording
      return nil
    }
  }

  private func isClearShortcutEvent(_ event: NSEvent) -> Bool {
    switch Int(event.keyCode) {
    case kVK_Delete, kVK_ForwardDelete:
      return event.modifierFlags
        .intersection([.command, .control, .option, .shift])
        .isEmpty
    default:
      return false
    }
  }

  private func stopRecording() {
    isRecording = false
    if let monitor = eventMonitor {
      NSEvent.removeMonitor(monitor)
      eventMonitor = nil
    }
    if didSuspendGlobalShortcuts {
      KeyboardShortcutManager.shared.endTemporaryShortcutSuppression()
      didSuspendGlobalShortcuts = false
    }
  }
}

/// Compact gear menu combining per-row shortcut options: enable/disable + reset to default.
/// Stays interactive while the row's shortcut is disabled so it can be re-enabled.
struct ShortcutOptionsMenuButton: View {
  @Environment(\.usesWorkspaceLayout) private var modern
  /// nil when the row has no enable/disable concept (menu then only offers reset)
  var isEnabled: Binding<Bool>? = nil
  let isDefault: Bool
  let isBusy: Bool
  let onReset: () -> Void

  var body: some View {
    if modern, let isEnabled {
      HStack(spacing: 6) {
        if !isDefault {
          Button(action: onReset) {
            Image(systemName: "arrow.counterclockwise")
          }
          .buttonStyle(.borderless)
          .accessibilityLabel(L10n.Common.resetToDefault)
          .help(L10n.Common.resetToDefault)
        }
        Toggle(L10n.Common.enabled, isOn: isEnabled)
          .toggleStyle(.switch)
          .controlSize(.small)
          .labelsHidden()
      }
      .disabled(isBusy)
    } else {
      optionsMenu
    }
  }

  private var optionsMenu: some View {
    Menu {
      if let isEnabled {
        Toggle(L10n.Common.enabled, isOn: isEnabled)
        Divider()
      }
      Button {
        onReset()
      } label: {
        Label(L10n.Common.resetToDefault, systemImage: "arrow.counterclockwise")
      }
      .disabled(isDefault)
    } label: {
      Image(systemName: "gearshape")
        .font(.system(size: 12, weight: .semibold))
        .foregroundColor(.secondary)
        .contentShape(Rectangle())
    }
    .menuStyle(.borderlessButton)
    .menuIndicator(.hidden)
    .fixedSize()
    .disabled(isBusy)
    .help(L10n.Common.options)
    .accessibilityLabel(L10n.Common.options)
  }
}

/// Geometry shared by the recorder field, its validation highlight and the legacy button style.
/// All three draw the same rectangle on top of each other, so they must agree on the radius.
enum ShortcutRecorderMetrics {
  /// A `KeyCapView` is 26pt tall and the styles add 4pt of vertical padding either side.
  static let fieldHeight: CGFloat = 34
  static var fieldRadius: CGFloat { Radius.control(forHeight: fieldHeight) }
}

/// Transparent button style for keycap-based shortcut recorder; the keycap pills themselves
/// carry the resting and recording visuals, this only adds press feedback.
struct ShortcutKeycapButtonStyle: ButtonStyle {
  let isRecording: Bool
  /// No inset by default: the keycap's own height sets the row, so recorder rows match
  /// `SettingRow` rows, and the row's 12pt spacing separates it from the options menu.
  var horizontalPadding: CGFloat = 0
  var verticalPadding: CGFloat = 0

  func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .padding(.horizontal, horizontalPadding)
      .padding(.vertical, verticalPadding)
      .contentShape(Radius.rect(ShortcutRecorderMetrics.fieldRadius))
      .scaleEffect(configuration.isPressed ? 0.97 : 1.0)
      .animation(.easeInOut(duration: 0.1), value: configuration.isPressed)
  }
}

// MARK: - Validation Highlight + Popover

/// Lightweight coordinator ensuring only one validation popover is visible at a time.
/// Uses a closure callback to dismiss the previous popover — no Combine import needed.
@MainActor
enum ShortcutValidationPopoverCoordinator {
  private static var activeDismiss: (() -> Void)?
  private static var activeID: String?

  static func show(id: String, dismiss: @escaping () -> Void) {
    // Dismiss previous if different
    if activeID != id {
      activeDismiss?()
    }
    activeID = id
    activeDismiss = dismiss
  }

  static func clear(id: String) {
    guard activeID == id else { return }
    activeID = nil
    activeDismiss = nil
  }
}

/// Popover content for validation messages — styled for macOS popover chrome.
private struct ShortcutValidationPopoverContent: View {
  let issue: ShortcutValidationIssue
  /// Non-nil when the conflict can be resolved by swapping with the owning action.
  let onSwap: (() -> Void)?

  var body: some View {
    HStack(spacing: 8) {
      HStack(spacing: 6) {
        Image(systemName: iconName)
          .font(.system(size: 11, weight: .semibold))
          .foregroundColor(accentColor)

        Text(issue.message)
          .font(.system(size: 12, weight: .medium))
          .foregroundColor(.primary)
          .lineLimit(2)
          .fixedSize(horizontal: false, vertical: true)
      }

      if let onSwap {
        Button(L10n.ShortcutRecorder.swap, action: onSwap)
          .buttonStyle(.liquidGlass(emphasis: .secondary, capsule: true))
          .fixedSize()
          .keyboardShortcut(.defaultAction)
        .help(L10n.ShortcutRecorder.swapHelp)
      }
    }
    .padding(.horizontal, 10)
    .padding(.vertical, 6)
    .frame(minWidth: 160, maxWidth: onSwap == nil ? 260 : 340)
  }

  private var accentColor: Color {
    issue.severity == .error ? .red : .orange
  }

  private var iconName: String {
    issue.severity == .error ? "xmark.octagon.fill" : "exclamationmark.triangle.fill"
  }
}

/// ViewModifier: red/orange pill highlight on keycap + macOS popover tooltip.
struct ShortcutValidationHighlightModifier: ViewModifier {
  let issue: ShortcutValidationIssue?
  var onSwap: (() -> Void)? = nil

  @State private var showPopover = false
  @State private var dismissTask: DispatchWorkItem?
  @State private var instanceID = UUID().uuidString

  func body(content: Content) -> some View {
    content
      .background(
        Radius.rect(ShortcutRecorderMetrics.fieldRadius)
          .fill(pillFill)
          .animation(.easeOut(duration: 0.2), value: issue)
      )
      .overlay(
        Radius.rect(ShortcutRecorderMetrics.fieldRadius)
          .strokeBorder(pillBorder, lineWidth: 1)
          .animation(.easeOut(duration: 0.2), value: issue)
      )
      .popover(
        isPresented: $showPopover,
        attachmentAnchor: .rect(.bounds),
        arrowEdge: .bottom
      ) {
        if let issue {
          ShortcutValidationPopoverContent(issue: issue, onSwap: swapAction(for: issue))
        }
      }
      .onChange(of: issue) { newIssue in
        dismissTask?.cancel()
        if newIssue != nil {
          // Dismiss any other active popover first
          ShortcutValidationPopoverCoordinator.show(id: instanceID) { [self] in
            dismissTask?.cancel()
            showPopover = false
          }
          withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) {
            showPopover = true
          }
          let task = DispatchWorkItem { [self] in
            showPopover = false
            ShortcutValidationPopoverCoordinator.clear(id: instanceID)
          }
          dismissTask = task
          // A swap offer stays until the user acts or clicks away; plain messages auto-hide.
          if swapAction(for: newIssue) == nil {
            DispatchQueue.main.asyncAfter(deadline: .now() + 4, execute: task)
          }
        } else {
          showPopover = false
          ShortcutValidationPopoverCoordinator.clear(id: instanceID)
        }
      }
      .onChange(of: showPopover) { isShowing in
        if !isShowing {
          ShortcutValidationPopoverCoordinator.clear(id: instanceID)
        }
      }
  }

  private func swapAction(for issue: ShortcutValidationIssue?) -> (() -> Void)? {
    guard issue?.swapProposal != nil, let onSwap else { return nil }
    return {
      dismissTask?.cancel()
      showPopover = false
      onSwap()
    }
  }

  private var pillFill: Color {
    guard let issue else { return .clear }
    return issue.severity == .error
      ? Color.red.opacity(0.12)
      : Color.orange.opacity(0.12)
  }

  private var pillBorder: Color {
    guard let issue else { return .clear }
    return issue.severity == .error
      ? Color.red.opacity(0.35)
      : Color.orange.opacity(0.35)
  }
}

extension View {
  func shortcutValidationHighlight(
    issue: ShortcutValidationIssue?,
    onSwap: (() -> Void)? = nil
  ) -> some View {
    modifier(ShortcutValidationHighlightModifier(issue: issue, onSwap: onSwap))
  }
}

/// Legacy button style kept for backward compatibility (e.g. if referenced elsewhere)
struct ShortcutButtonStyle: ButtonStyle {
  let isRecording: Bool

  func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .contentShape(Radius.rect(ShortcutRecorderMetrics.fieldRadius))
      .scaleEffect(configuration.isPressed ? 0.97 : 1.0)
      .animation(.easeInOut(duration: 0.1), value: configuration.isPressed)
  }
}
