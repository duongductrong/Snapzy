//
//  CloudSkyBackdrop.swift
//  Snapzy
//
//  Reusable brand backdrop: a halftone cobalt sky with a cumulus bank, used by
//  the settings previews and hero surfaces.
//

import ImageIO
import SwiftUI

/// Decorative desktop-style backdrop for previews and hero surfaces.
///
/// The bundled photo is decoded exactly once per process into a cropped, opaque
/// bitmap shared by every instance, so on-screen cost is one scaled texture
/// (~2.2 MB) however many backdrops are visible. Loaded with ImageIO rather than
/// the asset catalog so CoreUI never keeps its own IOSurface copy around.
/// Decoding is synchronous on purpose: previews that rasterize themselves once
/// (`ImageRenderer`) must see the image on their first render.
struct CloudSkyBackdrop: View {
  var body: some View {
    // Size comes from the proposed frame only: an aspect-fill image reports an
    // ideal size larger than its container, so it is drawn in an overlay and
    // never participates in layout.
    Color(red: 0.16, green: 0.36, blue: 0.93)
      .overlay {
        if let image = Self.image {
          GeometryReader { proxy in
            let scale = max(
              proxy.size.width / CGFloat(image.width),
              proxy.size.height / CGFloat(image.height)
            )
            Image(decorative: image, scale: 1)
              .resizable()
              .interpolation(.high)
              .frame(width: CGFloat(image.width) * scale, height: CGFloat(image.height) * scale)
              // Fill horizontally centered but pinned to the top, so wide strips keep
              // the cloud tops and the open sky above them.
              .frame(width: proxy.size.width, height: proxy.size.height, alignment: .top)
          }
        }
      }
      .clipped()
      .allowsHitTesting(false)
      .accessibilityHidden(true)
  }

  /// Unit-space band of the source photo that holds the cloud bank; the rest is
  /// fading haze that every preview strip would crop away anyway.
  private static let cropBand: (top: CGFloat, height: CGFloat) = (0.09, 0.53)

  private static let image: CGImage? = {
    let url = [
      Bundle.main.url(forResource: "cloud-sky", withExtension: "webp", subdirectory: "Backdrops"),
      Bundle.main.url(forResource: "cloud-sky", withExtension: "webp", subdirectory: "Resources/Backdrops"),
      Bundle.main.url(forResource: "cloud-sky", withExtension: "webp"),
    ]
    .compactMap { $0 }
    .first
    guard let url,
          let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
          let full = CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCache: false] as CFDictionary)
    else { return nil }

    // Redraw the band into its own buffer: `CGImage.cropping(to:)` would keep the
    // whole decoded photo alive behind the crop.
    let width = full.width
    let height = Int((CGFloat(full.height) * cropBand.height).rounded())
    let top = Int((CGFloat(full.height) * cropBand.top).rounded())
    guard let space = CGColorSpace(name: CGColorSpace.sRGB),
          let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
          )
    else { return nil }
    // CoreGraphics is bottom-up: shift the full image so the band lands in the context.
    context.draw(full, in: CGRect(x: 0, y: height + top - full.height, width: width, height: full.height))
    return context.makeImage()
  }()
}

#Preview {
  CloudSkyBackdrop()
    .frame(width: 600, height: 300)
}
