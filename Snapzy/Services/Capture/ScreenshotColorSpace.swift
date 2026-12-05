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

  /// Keep standard sRGB and Display P3 images intact. Drawing custom profiles into
  /// sRGB transforms their pixels instead of merely replacing the profile tag.
  static func normalizedForExport(_ image: CGImage) -> CGImage? {
    let name = captureColorSpaceName(for: image.colorSpace)
    guard let outputSpace = CGColorSpace(name: name) else { return nil }
    if let sourceSpace = image.colorSpace, CFEqual(sourceSpace, outputSpace) {
      return image
    }
    let isOpaque = [.none, .noneSkipFirst, .noneSkipLast].contains(image.alphaInfo)
    let alphaInfo: CGImageAlphaInfo = isOpaque ? .noneSkipLast : .premultipliedLast
    guard let context = CGContext(
      data: nil,
      width: image.width,
      height: image.height,
      bitsPerComponent: 8,
      bytesPerRow: 0,
      space: outputSpace,
      bitmapInfo: alphaInfo.rawValue
    ) else { return nil }
    context.setRenderingIntent(.relativeColorimetric)
    context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
    return context.makeImage()
  }
}
