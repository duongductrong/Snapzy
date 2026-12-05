//
//  ScreenshotColorSpace.swift
//  Snapzy
//
//  Color-managed screenshot output for standard and custom display profiles.
//

import CoreGraphics

nonisolated enum ScreenshotColorSpace {
  /// ScreenCaptureKit accepts named spaces, not arbitrary display ICC profiles.
  /// Explicitly request sRGB for custom profiles instead of relying on its default.
  static func captureColorSpaceName(for displayColorSpace: CGColorSpace?) -> CFString {
    if let name = displayColorSpace?.name, CFEqual(name, CGColorSpace.displayP3) {
      return CGColorSpace.displayP3
    }
    return CGColorSpace.sRGB
  }

  /// Drawing into a tagged destination transforms RGB values using the source ICC
  /// profile. Copying an image with a different color space would only relabel them.
  static func convertToSRGB(_ image: CGImage) -> CGImage? {
    guard let sRGB = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
    if let sourceSpace = image.colorSpace, CFEqual(sourceSpace, sRGB) {
      return image
    }
    guard let context = CGContext(
      data: nil,
      width: image.width,
      height: image.height,
      bitsPerComponent: 8,
      bytesPerRow: 0,
      space: sRGB,
      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ) else { return nil }
    context.setRenderingIntent(.relativeColorimetric)
    context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
    return context.makeImage()
  }
}
