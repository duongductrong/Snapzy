//
//  ScrollingCaptureHUDView.swift
//  Snapzy
//
//  SwiftUI content for the scrolling capture control HUD.
//  One Liquid Glass capsule, like the All-in-One dock: the capsule owns the glass and the
//  buttons highlight with plates, so glass is never nested.
//

import SwiftUI

struct ScrollingCaptureHUDView: View {
  @Environment(\.colorScheme) private var colorScheme
  @ObservedObject var model: ScrollingCaptureSessionModel
  let onStart: () -> Void
  let onDone: () -> Void
  let onCancel: () -> Void
  let onToggleAutoScroll: () -> Void
  let onKeepCapturing: () -> Void
  let onDiscard: () -> Void

  var body: some View {
    content
      .padding(ToolbarConstants.verticalPadding)
      .fixedSize()
      .scrollingCaptureChrome(shape: Capsule(style: .continuous))
      .animation(LiquidGlassTokens.settleSpring, value: model.phase)
      .animation(LiquidGlassTokens.settleSpring, value: model.isConfirmingDiscard)
  }

  @ViewBuilder
  private var content: some View {
    if model.isConfirmingDiscard {
      discardConfirmation
    } else {
      actionButtons
    }
  }

  // MARK: - Discard Confirmation

  /// Asked inside the HUD rather than in an alert: an alert would activate Snapzy, taking focus
  /// from the app being captured. The question sits where Cancel was, so a double-click on Cancel
  /// cannot land on Discard.
  private var discardConfirmation: some View {
    HStack(spacing: ToolbarConstants.itemSpacing) {
      Text(L10n.ScrollingCapture.discardConfirmTitle)
        .font(.system(size: 13, weight: .semibold))
        .foregroundStyle(.primary)
        .padding(.horizontal, 14)

      Button(L10n.ScrollingCapture.keepCapturing, action: onKeepCapturing)
        .buttonStyle(ScrollingCaptureHUDButtonStyle())

      Button(L10n.ScrollingCapture.discardConfirmButton, role: .destructive, action: onDiscard)
        .buttonStyle(ScrollingCaptureHUDButtonStyle(fill: .red))
    }
  }

  // MARK: - Actions

  @ViewBuilder
  private var actionButtons: some View {
    switch model.phase {
    case .ready:
      HStack(spacing: ToolbarConstants.itemSpacing) {
        Button(L10n.Common.cancel, action: onCancel)
          .buttonStyle(ScrollingCaptureHUDButtonStyle())

        Divider().frame(height: 16)
        Button {
          model.selectAxis(nil)
        } label: {
          HStack(spacing: 5) {
            Image(systemName: "arrow.up.and.down.and.arrow.left.and.right")
              .foregroundStyle(colorScheme == .dark ? Color.white : Color.black)
            Text(L10n.ScrollDirection.automatic)
          }
          .fixedSize()
        }
        .buttonStyle(ScrollingCaptureHUDButtonStyle(isActive: model.isDetectingAxis))
        .accessibilityAddTraits(model.isDetectingAxis ? .isSelected : [])
        .help(L10n.ScrollDirection.hint)
        ForEach(ScrollingCaptureAxis.allCases, id: \.self) { axis in
          let horizontal = axis == .horizontal
          let selected = !model.isDetectingAxis && model.axis == axis
          let title = horizontal ? L10n.ScrollingCapture.horizontal : L10n.ScrollingCapture.vertical
          Button {
            model.selectAxis(axis)
          } label: {
            HStack(spacing: 5) {
              Image(systemName: horizontal ? "arrow.right" : "arrow.down")
                .foregroundStyle(colorScheme == .dark ? Color.white : Color.black)
              Text(title)
            }
            .fixedSize()
          }
          .buttonStyle(ScrollingCaptureHUDButtonStyle(isActive: selected))
          .accessibilityLabel(title)
          .accessibilityAddTraits(selected ? .isSelected : [])
          .help(horizontal ? L10n.ScrollingCapture.scrollRight : L10n.ScrollingCapture.guidanceScrollDownSteadily)
        }
        Divider().frame(height: 16)

        Button(L10n.ScrollingCapture.startCapture, action: onStart)
          .buttonStyle(ScrollingCaptureHUDButtonStyle(fill: .accentColor))
          .disabled(!model.canStartCapture)
      }

    case .capturing, .finalizing, .saving:
      HStack(spacing: ToolbarConstants.itemSpacing) {
        Button(L10n.Common.cancel, action: onCancel)
          .buttonStyle(ScrollingCaptureHUDButtonStyle())
          .disabled(!model.canCancelSession)

        Button(action: onToggleAutoScroll) {
          ZStack {
            // Reserve stable width across toggle states so Cancel and Done never shift.
            Label(L10n.ScrollingCapture.autoScroll, systemImage: autoScrollSymbol)
              .lineLimit(1)
              .fixedSize(horizontal: true, vertical: false)
              .hidden()
            Label(L10n.ScrollingCapture.stopAutoScroll, systemImage: "stop.fill")
              .lineLimit(1)
              .fixedSize(horizontal: true, vertical: false)
              .hidden()
            Label(
              model.isAutoScrolling ? L10n.ScrollingCapture.stopAutoScroll : L10n.ScrollingCapture.autoScroll,
              systemImage: model.isAutoScrolling ? "stop.fill" : autoScrollSymbol
            )
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
          }
        }
        .buttonStyle(ScrollingCaptureHUDButtonStyle(isActive: model.isAutoScrolling))
        .disabled(!model.canToggleAutoScroll)

        Button(L10n.Common.done, action: onDone)
          .buttonStyle(ScrollingCaptureHUDButtonStyle(fill: .accentColor))
          .disabled(!model.canFinishCapture)
      }
    }
  }

  private var autoScrollSymbol: String {
    model.axis == .horizontal ? "arrow.right.circle.fill" : "arrow.down.circle.fill"
  }
}
