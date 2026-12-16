//
//  ScrollingCapturePreviewView.swift
//  Snapzy
//
//  SwiftUI content for the scrolling capture preview rail.
//  Uses the shared Liquid Glass surface so the rail matches the capture HUD and
//  the rest of the app's floating panels.
//

import SwiftUI

enum ScrollingCapturePreviewLayout {
  static let panelWidth: CGFloat = 244
  static let panelPadding: CGFloat = 12
  static let previewWidth: CGFloat = 220
  static let minPreviewHeight: CGFloat = 160
  static let maxPreviewHeight: CGFloat = 420
  static let headerRowHeight: CGFloat = 18
  static let captionRowHeight: CGFloat = 30
  static let verticalSpacing: CGFloat = 8

  static func previewHeight(for image: CGImage?) -> CGFloat {
    guard let image, image.width > 0, image.height > 0 else {
      return minPreviewHeight
    }

    let scaledHeight = (previewWidth * CGFloat(image.height) / CGFloat(image.width)).rounded()
    return min(maxPreviewHeight, max(minPreviewHeight, scaledHeight))
  }

  static func panelSize(for image: CGImage?) -> CGSize {
    panelSize(forPreviewHeight: previewHeight(for: image))
  }

  static func panelSize(forPreviewHeight previewHeight: CGFloat) -> CGSize {
    CGSize(
      width: panelWidth,
      height: panelPadding * 2
        + headerRowHeight
        + verticalSpacing
        + previewHeight
        + verticalSpacing
        + captionRowHeight
    )
  }
}

struct ScrollingCapturePreviewView: View {
  @ObservedObject var model: ScrollingCaptureSessionModel

  private var badgeColor: Color {
    switch model.previewTruthState {
    case .committedOnly:
      return .secondary.opacity(0.9)
    case .liveSynced:
      return .green.opacity(0.9)
    case .liveAhead:
      return .orange.opacity(0.95)
    case .pausedRecovery:
      return .yellow.opacity(0.9)
    case .finalizing, .saving:
      return .blue.opacity(0.9)
    case .ready:
      return .clear
    }
  }

  var body: some View {
    let previewHeight = ScrollingCapturePreviewLayout.previewHeight(for: model.activePreviewImage)
    let panelSize = ScrollingCapturePreviewLayout.panelSize(forPreviewHeight: previewHeight)

    VStack(alignment: .leading, spacing: ScrollingCapturePreviewLayout.verticalSpacing) {
      HStack(spacing: 6) {
        Text(L10n.Common.preview)
          .font(.system(size: 12, weight: .semibold))
          .foregroundStyle(LiquidGlassTokens.inkPrimary)
          .lineLimit(1)

        Circle()
          .fill(Color.orange.opacity(0.95))
          .frame(width: 6, height: 6)
          .opacity(model.isLiveActivityActive ? 1 : 0)

        Spacer(minLength: 4)

        Text(model.previewTruthState.badgeLabel ?? "")
          .font(.system(size: 10, weight: .semibold))
          .foregroundStyle(.white)
          .lineLimit(1)
          .padding(.horizontal, 6)
          .padding(.vertical, 2)
          .background(
            Capsule(style: .continuous)
              .fill(badgeColor)
          )
          .opacity(model.previewTruthState.badgeLabel != nil ? 1 : 0)
      }
      .frame(height: ScrollingCapturePreviewLayout.headerRowHeight)

      Group {
        if let previewImage = model.activePreviewImage {
          ScrollingCapturePreviewRenderer(
            image: previewImage,
            scaling: .fit,
            traceSession: model.sessionID,
            traceRevision: model.previewRevision > 0 ? model.previewRevision : model.acceptedFrameCount
          )
          .frame(
            width: ScrollingCapturePreviewLayout.previewWidth,
            height: previewHeight,
            alignment: .center
          )
          .clipped()
        } else {
          VStack(spacing: 8) {
            Image(systemName: "photo")
              .font(.system(size: 22, weight: .medium))
              .foregroundStyle(LiquidGlassTokens.inkMuted)
            Text(L10n.ScrollingCapture.captionStartCaptureToLockFirstFrame + ".")
              .font(.system(size: 11))
              .foregroundStyle(LiquidGlassTokens.inkMuted)
              .multilineTextAlignment(.center)
          }
          .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
      }
      .frame(width: ScrollingCapturePreviewLayout.previewWidth, height: previewHeight)
      .background(
        RoundedRectangle(cornerRadius: 12, style: .continuous)
          .fill(Color.black.opacity(0.18))
      )
      .overlay(
        RoundedRectangle(cornerRadius: 12, style: .continuous)
          .strokeBorder(Color.white.opacity(0.10), lineWidth: LiquidGlassTokens.specularLineWidth)
      )

      // Reserve fixed two-line caption height so status or recovery updates never shift layout.
      Text(model.activePreviewImage != nil ? model.previewCaption : " ")
        .font(.system(size: 11))
        .foregroundStyle(LiquidGlassTokens.inkBody)
        .lineLimit(2)
        .truncationMode(.tail)
        .frame(
          maxWidth: .infinity,
          minHeight: ScrollingCapturePreviewLayout.captionRowHeight,
          maxHeight: ScrollingCapturePreviewLayout.captionRowHeight,
          alignment: .topLeading
        )
        .opacity(model.activePreviewImage != nil ? 1 : 0)
    }
    .padding(ScrollingCapturePreviewLayout.panelPadding)
    .frame(width: panelSize.width, height: panelSize.height, alignment: .topLeading)
    .liquidGlassSurface(
      shape: Radius.rect(Radius.card),
      substrate: LiquidGlassTokens.baseDarkness,
      tint: 0.04,
      highlight: .none,
      withRimLighting: true
    )
    .shadow(color: Color.black.opacity(0.20), radius: 10, y: 4)
  }
}
