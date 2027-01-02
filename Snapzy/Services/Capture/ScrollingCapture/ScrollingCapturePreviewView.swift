//
//  ScrollingCapturePreviewView.swift
//  Snapzy
//
//  SwiftUI content for the scrolling capture preview rail.
//  Shares the HUD's Liquid Glass surface; the image well is concentric with the panel corner.
//

import SwiftUI

enum ScrollingCapturePreviewLayout {
  static let panelPadding: CGFloat = 12
  static let headerRowHeight: CGFloat = 18
  static let captionRowHeight: CGFloat = 30
  static let verticalSpacing: CGFloat = 8
  static let panelCornerRadius = Radius.panel
  /// Concentric with the panel: outer radius minus the padding between the two edges.
  static let wellCornerRadius = panelCornerRadius - panelPadding

  static func maximumSize(for axis: ScrollingCaptureAxis) -> CGSize {
    axis == .horizontal ? CGSize(width: 384, height: 160) : CGSize(width: 220, height: 420)
  }

  static func previewHeight(for image: CGImage?, axis: ScrollingCaptureAxis = .vertical) -> CGFloat {
    let minimum: CGFloat = axis == .horizontal ? 84 : 160
    guard let image, image.width > 0, image.height > 0 else {
      return minimum
    }

    let maximum = maximumSize(for: axis)
    let scaledHeight = (maximum.width * CGFloat(image.height) / CGFloat(image.width)).rounded()
    return min(maximum.height, max(minimum, scaledHeight))
  }

  static func panelSize(for image: CGImage?, axis: ScrollingCaptureAxis = .vertical) -> CGSize {
    panelSize(forPreviewHeight: previewHeight(for: image, axis: axis), showsCaption: image != nil, axis: axis)
  }

  static func panelSize(
    forPreviewHeight previewHeight: CGFloat, showsCaption: Bool, axis: ScrollingCaptureAxis = .vertical
  ) -> CGSize {
    CGSize(
      width: maximumSize(for: axis).width + panelPadding * 2,
      height: panelPadding * 2
        + headerRowHeight
        + verticalSpacing
        + previewHeight
        + (showsCaption ? verticalSpacing + captionRowHeight : 0)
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
    let previewWidth = ScrollingCapturePreviewLayout.maximumSize(for: model.axis).width
    let previewHeight = ScrollingCapturePreviewLayout.previewHeight(for: model.activePreviewImage, axis: model.axis)
    let panelSize = ScrollingCapturePreviewLayout.panelSize(for: model.activePreviewImage, axis: model.axis)

    VStack(alignment: .leading, spacing: ScrollingCapturePreviewLayout.verticalSpacing) {
      HStack(spacing: 6) {
        Text(L10n.Common.preview)
          .font(.system(size: 13, weight: .semibold))
          .foregroundStyle(.primary)
          .lineLimit(1)

        Circle()
          .fill(Color.orange.opacity(0.95))
          .frame(width: 6, height: 6)
          .opacity(model.isLiveActivityActive ? 1 : 0)

        Spacer(minLength: 4)

        HStack(spacing: 5) {
          Circle()
            .fill(badgeColor)
            .frame(width: 6, height: 6)
          Text(model.previewTruthState.badgeLabel ?? "")
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(Color.primary.opacity(0.75))
            .lineLimit(1)
        }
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
            width: previewWidth,
            height: previewHeight,
            alignment: .center
          )
          .clipShape(Radius.rect(ScrollingCapturePreviewLayout.wellCornerRadius))
        } else {
          VStack(spacing: 8) {
            Image(systemName: "photo")
              .font(.system(size: 22, weight: .medium))
              .foregroundStyle(Color.primary.opacity(0.75))
            Text(L10n.ScrollingCapture.captionStartCaptureToLockFirstFrame + ".")
              .font(.system(size: 11))
              .foregroundStyle(Color.primary.opacity(0.75))
              .multilineTextAlignment(.center)
          }
          .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
      }
      .frame(width: previewWidth, height: previewHeight)
      .background(
        Radius.rect(ScrollingCapturePreviewLayout.wellCornerRadius)
          .fill(.quaternary.opacity(0.5))
      )

      if model.activePreviewImage != nil {
        // Reserve fixed two-line caption height so status or recovery updates never shift layout.
        Text(model.previewCaption)
          .font(.system(size: 11))
          .foregroundStyle(Color.primary.opacity(0.75))
          .lineLimit(2)
          .truncationMode(.tail)
          .frame(
            maxWidth: .infinity,
            minHeight: ScrollingCapturePreviewLayout.captionRowHeight,
            maxHeight: ScrollingCapturePreviewLayout.captionRowHeight,
            alignment: .topLeading
          )
      }
    }
    .padding(ScrollingCapturePreviewLayout.panelPadding)
    .frame(width: panelSize.width, height: panelSize.height, alignment: .topLeading)
    .scrollingCaptureChrome(shape: Radius.rect(ScrollingCapturePreviewLayout.panelCornerRadius))
  }
}
