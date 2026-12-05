//
//  OCRPendingResultPrompt.swift
//  Snapzy
//
//  Floating prompt holding a late OCR result until the user takes it. It stays until
//  clicked or closed, needs no notification permission, and keeps the text in memory only.
//

import AppKit
import SwiftUI

@MainActor
final class OCRPendingResultPrompt {
  static let shared = OCRPendingResultPrompt()

  fileprivate static let panelWidth: CGFloat = 380
  /// Same slot as the OCR link prompt, above the bottom-center toasts.
  private static let bottomMargin: CGFloat = 100

  private var panel: NSPanel?

  private init() {}

  func showCopy(text: String, onCopy: @escaping () -> Void) {
    show(
      message: L10n.OCR.pendingCopyMessage,
      preview: OCRNotificationContent.preview(text),
      actionTitle: L10n.OCR.pendingCopyAction,
      action: onCopy
    )
  }

  func showTranslation(sourceText: String, onTranslate: @escaping () -> Void) {
    show(
      message: L10n.OCR.pendingTranslateMessage,
      preview: OCRNotificationContent.preview(sourceText),
      actionTitle: L10n.OCR.pendingTranslateAction,
      action: onTranslate
    )
  }

  private func show(message: String, preview: String, actionTitle: String, action: @escaping () -> Void) {
    let mouseLocation = NSEvent.mouseLocation
    guard let screen = NSScreen.screens.first(where: { $0.frame.contains(mouseLocation) })
      ?? NSScreen.main ?? NSScreen.screens.first
    else { return }

    close()

    let view = OCRPendingResultView(
      message: message,
      preview: preview,
      actionTitle: actionTitle,
      onAction: { [weak self] in
        self?.close()
        action()
      },
      onClose: { [weak self] in self?.close() }
    )
    let hostingView = NSHostingView(rootView: view)
    let size = CGSize(width: Self.panelWidth, height: hostingView.fittingSize.height)
    let visibleFrame = screen.visibleFrame
    let frame = CGRect(
      x: visibleFrame.midX - size.width / 2,
      y: visibleFrame.minY + Self.bottomMargin,
      width: size.width,
      height: size.height
    )

    let newPanel = NSPanel(
      contentRect: frame,
      styleMask: [.borderless, .nonactivatingPanel],
      backing: .buffered,
      defer: false
    )
    newPanel.level = .statusBar
    newPanel.isOpaque = false
    newPanel.backgroundColor = .clear
    newPanel.hasShadow = true
    newPanel.hidesOnDeactivate = false
    newPanel.isMovableByWindowBackground = true
    newPanel.becomesKeyOnlyIfNeeded = true
    newPanel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
    CaptureChromeWindowRegistry.configureAppWindow(newPanel)
    newPanel.contentView = hostingView
    newPanel.orderFrontRegardless()
    panel = newPanel
    DiagnosticLogger.shared.log(.info, .ocr, "OCR pending result prompt shown")
  }

  private func close() {
    panel?.orderOut(nil)
    panel = nil
  }
}

private struct OCRPendingResultView: View {
  let message: String
  let preview: String
  let actionTitle: String
  let onAction: () -> Void
  let onClose: () -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      HStack(alignment: .top, spacing: 8) {
        VStack(alignment: .leading, spacing: 2) {
          Text(L10n.OCR.pendingTitle)
            .font(.system(size: 13, weight: .semibold))
          Text(message)
            .font(.system(size: 11))
            .foregroundColor(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        }
        Spacer(minLength: 6)
        Button(action: onClose) {
          Image(systemName: "xmark")
            .font(.system(size: 10, weight: .bold))
            .foregroundColor(.secondary)
            .frame(width: 20, height: 20)
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(L10n.Common.close)
      }

      Text(verbatim: preview)
        .font(.system(size: 12))
        .lineLimit(2)
        .frame(maxWidth: .infinity, alignment: .leading)

      HStack {
        Spacer()
        Button(actionTitle, action: onAction)
          .controlSize(.small)
      }
    }
    .padding(12)
    .frame(width: OCRPendingResultPrompt.panelWidth, alignment: .leading)
    .background(.regularMaterial, in: Radius.rect(Radius.panel))
    .overlay(Radius.rect(Radius.panel).strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.5))
  }
}
