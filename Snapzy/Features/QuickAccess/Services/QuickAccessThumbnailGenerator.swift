//
//  ThumbnailGenerator.swift
//  Snapzy
//
//  Efficient thumbnail generation from image and video files
//

import AppKit
import AVFoundation
import Foundation
import ImageIO
import os.log

private let logger = Logger(subsystem: "Snapzy", category: "ThumbnailGenerator")

/// Result of thumbnail generation containing optional thumbnail and duration
struct ThumbnailResult {
  let thumbnail: NSImage?
  let duration: TimeInterval?
}

/// Utility for generating thumbnails from image and video files
enum ThumbnailGenerator {

  /// A decoded image thumbnail and the point size to show it at.
  nonisolated struct DecodedImageThumbnail: @unchecked Sendable {
    let image: CGImage
    let displaySize: CGSize
  }

  private static let videoExtensions: Set<String> = ["mov", "mp4", "m4v"]

  private static func isVideoFile(_ url: URL) -> Bool {
    videoExtensions.contains(url.pathExtension.lowercased())
  }

  /// Generate thumbnail from image or video URL
  /// - Parameters:
  ///   - url: Source file URL (image or video)
  ///   - maxSize: Maximum dimension for thumbnail
  ///   - previewTIFF: Optional pixels from auto-copy of this same screenshot.
  /// - Returns: ThumbnailResult with thumbnail and optional duration (for videos)
  static func generate(from url: URL, maxSize: CGFloat = 200, previewTIFF: Data? = nil) async -> ThumbnailResult {
    let scopedAccess = await MainActor.run {
      SandboxFileAccessManager.shared.beginAccessingURL(url)
    }
    defer { scopedAccess.stop() }

    if isVideoFile(url) {
      return await generateFromVideo(url: url, maxSize: maxSize)
    } else {
      let thumbnail = await generateFromImage(url: url, maxSize: maxSize, previewTIFF: previewTIFF)
      return ThumbnailResult(thumbnail: thumbnail, duration: nil)
    }
  }

  /// Generate thumbnail from image file (backward compatible)
  static func generateImageThumbnail(from url: URL, maxSize: CGFloat = 200) async -> NSImage? {
    return await generateFromImage(url: url, maxSize: maxSize)
  }

  private static func normalizeRetinaLogicalSizeIfNeeded(_ image: NSImage) -> NSImage {
    guard let rep = image.representations.first, rep.pixelsWide > 0, rep.pixelsHigh > 0 else {
      return image
    }

    let currentSize = image.size
    let pixelWidth = CGFloat(rep.pixelsWide)
    let pixelHeight = CGFloat(rep.pixelsHigh)
    let scaleFactor = NSScreen.main?.backingScaleFactor ?? 1.0
    guard scaleFactor > 1 else { return image }

    let isUnscaledLogicalSize =
      abs(currentSize.width - pixelWidth) < 0.5 &&
      abs(currentSize.height - pixelHeight) < 0.5
    guard isUnscaledLogicalSize else { return image }

    image.size = NSSize(
      width: pixelWidth / scaleFactor,
      height: pixelHeight / scaleFactor
    )
    return image
  }

  /// Generate a simple placeholder thumbnail for failed loads
  static func placeholderThumbnail(size: CGFloat = 200) -> NSImage {
    let thumbSize = NSSize(width: size, height: size)
    let image = NSImage(size: thumbSize)
    image.lockFocus()
    NSColor.systemGray.withAlphaComponent(0.3).setFill()
    NSBezierPath(roundedRect: NSRect(origin: .zero, size: thumbSize), xRadius: 8, yRadius: 8).fill()
    let iconRect = NSRect(x: size * 0.3, y: size * 0.3, width: size * 0.4, height: size * 0.4)
    NSColor.systemGray.withAlphaComponent(0.5).setFill()
    NSBezierPath(ovalIn: iconRect).fill()
    image.unlockFocus()
    return image
  }

  // MARK: - Private Methods

  private static func generateFromImage(url: URL, maxSize: CGFloat, previewTIFF: Data? = nil) async -> NSImage? {
    let screenScale = max(1, NSScreen.main?.backingScaleFactor ?? 1)
    // Retry with backoff: 0ms, 100ms, 300ms
    let delays: [UInt64] = [0, 100, 300]

    for (attempt, delayMs) in delays.enumerated() {
      if delayMs > 0 {
        try? await Task.sleep(nanoseconds: delayMs * 1_000_000)
      }

      guard FileManager.default.fileExists(atPath: url.path) else {
        logger.warning("File not found on attempt \(attempt + 1): \(url.lastPathComponent)")
        continue
      }

      if let decoded = await decodeImageThumbnail(
        at: url, maxSize: maxSize, screenScale: screenScale, previewTIFF: previewTIFF
      ) {
        return NSImage(cgImage: decoded.image, size: decoded.displaySize)
      }

      logger.warning("Image thumbnail decode failed on attempt \(attempt + 1): \(url.lastPathComponent)")
    }

    logger.error("Thumbnail generation failed after \(delays.count) attempts: \(url.lastPathComponent)")
    return nil
  }

  /// Decodes a downsampled thumbnail with ImageIO, off the main actor (#832).
  ///
  /// `ThumbnailGenerator` is main-actor isolated by the module default, so the previous
  /// `NSImage(contentsOf:)` + `draw(in:)` path decoded and resampled the full-resolution
  /// capture on the main thread right after every capture, stalling the next area
  /// selection. ImageIO decodes only what the thumbnail needs, and
  /// `kCGImageSourceShouldCacheImmediately` makes it decode here rather than lazily at
  /// first draw, which would land back on the main thread.
  @concurrent
  nonisolated private static func decodeImageThumbnail(
    at url: URL,
    maxSize: CGFloat,
    screenScale: CGFloat,
    previewTIFF: Data?
  ) async -> DecodedImageThumbnail? {
    let sourceOptions = [kCGImageSourceShouldCache: false] as CFDictionary
    guard
      let source = CGImageSourceCreateWithURL(url as CFURL, sourceOptions),
      let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
      let pixelWidth = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.doubleValue,
      let pixelHeight = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.doubleValue,
      pixelWidth > 0, pixelHeight > 0
    else { return nil }

    let orientation = (properties[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1
    let swapsAxes = (5 ... 8).contains(orientation)
    let pixelSize = swapsAxes
      ? CGSize(width: pixelHeight, height: pixelWidth)
      : CGSize(width: pixelWidth, height: pixelHeight)

    let displaySize = thumbnailDisplaySize(
      pixelSize: pixelSize,
      dpi: (properties[kCGImagePropertyDPIWidth] as? NSNumber)?.doubleValue,
      maxSize: maxSize,
      screenScale: screenScale
    )
    let maxPixelSize = min(
      max(pixelSize.width, pixelSize.height),
      (max(displaySize.width, displaySize.height) * screenScale).rounded(.up)
    )

    let options: [CFString: Any] = [
      kCGImageSourceCreateThumbnailFromImageAlways: true,
      kCGImageSourceCreateThumbnailWithTransform: true,
      kCGImageSourceShouldCacheImmediately: true,
      kCGImageSourceThumbnailMaxPixelSize: max(1, Int(maxPixelSize)),
    ]
    // Keep the PNG's original DPI and logical size, but skip a second full
    // decompression when auto-copy already produced the pixels for this capture.
    if let previewTIFF, orientation == 1, url.pathExtension.lowercased() == "png",
       let tiff = CGImageSourceCreateWithData(previewTIFF as CFData, sourceOptions),
       let image = CGImageSourceCreateThumbnailAtIndex(tiff, 0, options as CFDictionary) {
      return DecodedImageThumbnail(image: image, displaySize: displaySize)
    }
    guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
      return nil
    }
    return DecodedImageThumbnail(image: image, displaySize: displaySize)
  }

  /// Point size of the thumbnail: the capture's logical size scaled to fit `maxSize`, never
  /// upscaled. A capture saved without Retina DPI metadata reports its pixel size as its
  /// point size, so it is divided by the screen scale (same rule as
  /// `normalizeRetinaLogicalSizeIfNeeded`).
  nonisolated static func thumbnailDisplaySize(
    pixelSize: CGSize,
    dpi: Double?,
    maxSize: CGFloat,
    screenScale: CGFloat
  ) -> CGSize {
    var logical = pixelSize
    if let dpi, dpi > 0, abs(dpi - 72) > 0.5 {
      logical = CGSize(width: pixelSize.width * 72 / dpi, height: pixelSize.height * 72 / dpi)
    } else if screenScale > 1 {
      logical = CGSize(width: pixelSize.width / screenScale, height: pixelSize.height / screenScale)
    }
    let longest = max(logical.width, logical.height)
    guard longest > 0 else { return logical }
    let scale = min(maxSize / longest, 1)
    return CGSize(width: logical.width * scale, height: logical.height * scale)
  }

  private static func generateFromVideo(url: URL, maxSize: CGFloat) async -> ThumbnailResult {
    let asset = AVURLAsset(url: url)

    // Get duration
    let duration: TimeInterval?
    do {
      let cmDuration = try await asset.load(.duration)
      duration = CMTimeGetSeconds(cmDuration)
    } catch {
      duration = nil
    }

    // Generate thumbnail from first frame
    let imageGenerator = AVAssetImageGenerator(asset: asset)
    imageGenerator.appliesPreferredTrackTransform = true
    imageGenerator.maximumSize = CGSize(width: maxSize * 2, height: maxSize * 2)

    let time = CMTimeMakeWithSeconds(0, preferredTimescale: 600)

    do {
      let (cgImage, _) = try await imageGenerator.image(at: time)
      let nsImage = NSImage(cgImage: cgImage, size: NSZeroSize)
      let scaledThumbnail = scaleImage(nsImage, maxSize: maxSize)
      return ThumbnailResult(thumbnail: scaledThumbnail, duration: duration)
    } catch {
      logger.error("Failed to generate video thumbnail: \(error.localizedDescription)")
      return ThumbnailResult(thumbnail: nil, duration: duration)
    }
  }

  private static func scaleImage(_ image: NSImage, maxSize: CGFloat) -> NSImage {
    let normalizedImage = normalizeRetinaLogicalSizeIfNeeded(image)
    let originalSize = normalizedImage.size
    guard originalSize.width > 0, originalSize.height > 0 else { return image }

    let scale: CGFloat
    if originalSize.width > originalSize.height {
      scale = min(maxSize / originalSize.width, 1.0)
    } else {
      scale = min(maxSize / originalSize.height, 1.0)
    }

    if scale >= 1.0 { return normalizedImage }

    let newSize = CGSize(
      width: originalSize.width * scale,
      height: originalSize.height * scale
    )

    let thumbnail = NSImage(size: newSize)
    thumbnail.lockFocus()
    NSGraphicsContext.current?.imageInterpolation = .high
    normalizedImage.draw(
      in: NSRect(origin: .zero, size: newSize),
      from: NSRect(origin: .zero, size: originalSize),
      operation: .copy,
      fraction: 1.0
    )
    thumbnail.unlockFocus()

    return thumbnail
  }
}
