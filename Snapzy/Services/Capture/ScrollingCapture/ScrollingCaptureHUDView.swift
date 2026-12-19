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
  @ObservedObject var model: ScrollingCaptureSessionModel
  let onStart: () -> Void
  let onDone: () -> Void
  let onCancel: () -> Void
  let onToggleAutoScroll: () -> Void

  var body: some View {
    actionButtons
      .padding(ToolbarConstants.verticalPadding)
      .fixedSize()
      .scrollingCaptureChrome(shape: Capsule(style: .continuous))
      .animation(LiquidGlassTokens.settleSpring, value: model.phase)
  }

  // MARK: - Actions

  @ViewBuilder
  private var actionButtons: some View {
    switch model.phase {
    case .ready:
      HStack(spacing: ToolbarConstants.itemSpacing) {
        Button(L10n.Common.cancel, action: onCancel)
          .buttonStyle(ScrollingCaptureHUDButtonStyle())

        Button(L10n.ScrollingCapture.startCapture, action: onStart)
          .buttonStyle(ScrollingCaptureHUDButtonStyle(isPrimary: true))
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
            Label(L10n.ScrollingCapture.autoScroll, systemImage: "play.fill")
              .lineLimit(1)
              .fixedSize(horizontal: true, vertical: false)
              .hidden()
            Label(L10n.ScrollingCapture.stopAutoScroll, systemImage: "stop.fill")
              .lineLimit(1)
              .fixedSize(horizontal: true, vertical: false)
              .hidden()
            Label(
              model.isAutoScrolling ? L10n.ScrollingCapture.stopAutoScroll : L10n.ScrollingCapture.autoScroll,
              systemImage: model.isAutoScrolling ? "stop.fill" : "play.fill"
            )
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
          }
        }
        .buttonStyle(ScrollingCaptureHUDButtonStyle(isActive: model.isAutoScrolling))
        .disabled(!model.canToggleAutoScroll)

        Button(L10n.Common.done, action: onDone)
          .buttonStyle(ScrollingCaptureHUDButtonStyle(isPrimary: true))
          .disabled(!model.canFinishCapture)
      }
    }
  }
}
