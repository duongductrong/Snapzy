//
//  ScreenshotColorSpace.swift
//  Snapzy
//
//  Color-managed screenshot output for standard and custom display profiles.
//

import CoreGraphics

nonisolated enum ScreenshotColorSpace {
  /// Real P3 display profiles can be nameless and differ from the named P3 ICC.
  /// Compare their primaries and white in an extended space to avoid gamut clipping
  /// making a smaller space (such as sRGB) look like an identity conversion.
  static func isDisplayP3(_ space: CGColorSpace?) -> Bool {
    guard let space, space.model == .rgb,
          let p3 = CGColorSpace(name: CGColorSpace.displayP3) else { return false }
    if CFEqual(space, p3) { return true }
    guard let comparisonSpace = CGColorSpace(name: CGColorSpace.extendedLinearSRGB) else { return false }
    let probes: [[CGFloat]] = [
      [1, 0, 0, 1], [0, 1, 0, 1], [0, 0, 1, 1], [1, 1, 1, 1]
    ]
    return probes.allSatisfy { probe in
      guard let actual = CGColor(colorSpace: space, components: probe)?
              .converted(to: comparisonSpace, intent: .relativeColorimetric, options: nil)?.components,
            let expected = CGColor(colorSpace: p3, components: probe)?
              .converted(to: comparisonSpace, intent: .relativeColorimetric, options: nil)?.components
      else { return false }
      // Allow small ICC matrix/white-point rounding differences, not another gamut.
      return zip(actual.prefix(3), expected.prefix(3)).allSatisfy { abs($0 - $1) < 0.01 }
    }
  }

  /// ScreenCaptureKit needs a named output space even when the display ICC has no name.
  static func captureColorSpaceName(for displayColorSpace: CGColorSpace?) -> CFString {
    isDisplayP3(displayColorSpace) ? CGColorSpace.displayP3 : CGColorSpace.sRGB
  }

  /// Capture-only normalization. Preserve native P3 profiles, device RGB, grayscale,
  /// and high-precision images; transform other 8-bit RGB display profiles to sRGB.
  static func normalizedForExport(_ image: CGImage) -> CGImage? {
    guard let sourceSpace = image.colorSpace,
          sourceSpace.model == .rgb,
          image.bitsPerComponent <= 8 else { return image }
    guard let outputSpace = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
    if CFEqual(sourceSpace, outputSpace)
      || CFEqual(sourceSpace, CGColorSpaceCreateDeviceRGB())
      || isDisplayP3(sourceSpace) {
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
