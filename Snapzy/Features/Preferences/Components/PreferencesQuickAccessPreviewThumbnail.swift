//
//  PreferencesQuickAccessPreviewThumbnail.swift
//  Snapzy
//
//  Screenshot-like thumbnail used by the Quick Access settings preview.
//

import ImageIO
import SwiftUI

struct QuickAccessSettingsPreviewThumbnail: View {
  let width: CGFloat
  let height: CGFloat

  @Environment(\.colorScheme) private var colorScheme

  /// Downsampled wallpaper thumbnails. The bundled wallpapers are 6016 px (a full decode is
  /// ~52 MB of IOSurface), but this preview draws ~100 pt, so only a small thumbnail is
  /// decoded, and it lives in an `NSCache` the system can purge instead of a `static let`.
  private static let thumbnailCache: NSCache<NSString, NSImage> = {
    let cache = NSCache<NSString, NSImage>()
    cache.countLimit = 4
    cache.totalCostLimit = 8 * 1024 * 1024
    return cache
  }()

  private static func wallpaperThumbnail(named resourceName: String, maxPixelSize: Int) -> NSImage? {
    let key = "\(resourceName)@\(maxPixelSize)" as NSString
    if let cached = thumbnailCache.object(forKey: key) { return cached }

    let url = [
      Bundle.main.url(forResource: resourceName, withExtension: "jpg", subdirectory: "Wallpapers"),
      Bundle.main.url(forResource: resourceName, withExtension: "jpg", subdirectory: "Resources/Wallpapers"),
      Bundle.main.url(forResource: resourceName, withExtension: "jpg"),
    ]
    .compactMap { $0 }
    .first
    guard let url,
          let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
          let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
          ] as CFDictionary)
    else { return nil }

    let image = NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
    thumbnailCache.setObject(image, forKey: key, cost: cgImage.width * cgImage.height * 4)
    return image
  }

  /// Covers a 2x display at the preview's largest overlay scale (1.5x) without upscaling.
  private var thumbnailMaxPixelSize: Int {
    min(1024, max(256, Int((max(width, height) * 3).rounded(.up))))
  }

  private var previewWallpaperImage: NSImage? {
    let primary = colorScheme == .dark ? "default-tahoe-dark" : "default-tahoe-light"
    let fallback = colorScheme == .dark ? "default-tahoe-light" : "default-tahoe-dark"
    return Self.wallpaperThumbnail(named: primary, maxPixelSize: thumbnailMaxPixelSize)
      ?? Self.wallpaperThumbnail(named: fallback, maxPixelSize: thumbnailMaxPixelSize)
  }

  var body: some View {
    ZStack {
      wallpaperBackground

      LinearGradient(
        colors: [
          Color.black.opacity(0.04),
          Color.black.opacity(0.22),
        ],
        startPoint: .topLeading,
        endPoint: .bottomTrailing
      )
    }
    .frame(width: width, height: height)
    .clipped()
  }

  @ViewBuilder
  private var wallpaperBackground: some View {
    if let image = previewWallpaperImage {
      Image(nsImage: image)
        .resizable()
        .scaledToFill()
        .frame(width: width, height: height)
        .clipped()
    } else {
      fallbackWallpaperGradient
    }
  }

  private var fallbackWallpaperGradient: some View {
    ZStack {
      LinearGradient(
        colors: fallbackGradientColors,
        startPoint: .topLeading,
        endPoint: .bottomTrailing
      )

      RoundedRectangle(cornerRadius: height * 0.7)
        .fill(
          LinearGradient(
            colors: [
              Color(red: 0.82, green: 0.72, blue: 1.0).opacity(0.52),
              Color(red: 0.14, green: 0.54, blue: 1.0).opacity(0.18),
            ],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
          )
        )
        .frame(width: width * 0.78, height: height * 1.34)
        .rotationEffect(.degrees(-24))
        .offset(x: width * 0.28, y: -height * 0.08)
        .blur(radius: 5)
    }
  }

  private var fallbackGradientColors: [Color] {
    switch colorScheme {
    case .dark:
      return [
        Color(red: 0.02, green: 0.03, blue: 0.24),
        Color(red: 0.04, green: 0.26, blue: 0.78),
        Color(red: 0.58, green: 0.42, blue: 0.94),
      ]
    case .light:
      return [
        Color(red: 0.68, green: 0.84, blue: 0.98),
        Color(red: 0.88, green: 0.94, blue: 0.98),
        Color(red: 0.78, green: 0.74, blue: 0.96),
      ]
    @unknown default:
      return [
        Color(red: 0.68, green: 0.84, blue: 0.98),
        Color(red: 0.88, green: 0.94, blue: 0.98),
        Color(red: 0.78, green: 0.74, blue: 0.96),
      ]
    }
  }
}
