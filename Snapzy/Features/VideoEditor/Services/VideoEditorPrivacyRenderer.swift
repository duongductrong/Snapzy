//
//  VideoEditorPrivacyRenderer.swift
//  Snapzy
//

import AVFoundation
import CoreImage

nonisolated enum VideoEditorPrivacyRenderer {
  /// Apply before any zoom or background. Limit the filter input as well
  /// as its output so blur and pixel cells cannot sample outside the box.
  static func render(_ input: CIImage, masks: [VideoEditorPrivacyMask], at seconds: TimeInterval) -> CIImage {
    var result = input
    for mask in masks where mask.contains(seconds) {
      let area = mask.imageRect(in: input.extent, at: seconds)
      guard !area.isEmpty else { continue }
      let crop = result.cropped(to: area).clampedToExtent()
      let unit = max(0.5, min(input.extent.width, input.extent.height) / 1080)
      let size = max(3, unit * (6 + mask.strength * 54))
      let filtered: CIImage
      switch mask.style {
      case .pixelate:
        filtered = crop.applyingFilter("CIPixellate", parameters: [
          kCIInputScaleKey: size,
          kCIInputCenterKey: CIVector(x: area.midX, y: area.midY),
        ])
      case .blur:
        filtered = crop.applyingGaussianBlur(sigma: size * 0.55)
      }
      result = filtered.cropped(to: area).composited(over: result)
    }
    return result
  }

  /// The AVPlayer requests frames at its own time, including paused seeks.
  /// Never drive a privacy effect from an approximate UI playback timer.
  static func preview(asset: AVAsset, masks: [VideoEditorPrivacyMask]) -> AVVideoComposition? {
    guard !masks.isEmpty else { return nil }
    return AVVideoComposition(asset: asset, applyingCIFiltersWithHandler: { request in
      let image = render(request.sourceImage, masks: masks, at: request.compositionTime.seconds)
      request.finish(with: image, context: nil)
    })
  }
}
