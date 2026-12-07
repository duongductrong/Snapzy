//
//  MenuBarIconRenderer.swift
//  Snapzy
//
//  Renders 18pt template status bar images for each menu bar icon style and
//  manages the user-imported custom icon file.
//

import AppKit

@MainActor
final class MenuBarIconRenderer {
  static let shared = MenuBarIconRenderer()

  private let fileManager = FileManager.default
  private let appSupportFolderName = "Snapzy"
  private let customIconFolderName = "MenuBarIcon"
  private let customIconFileName = "custom.png"
  /// Overrides the folder holding `custom.png`; nil uses Application Support.
  private let customIconDirectory: URL?

  /// - Parameter customIconDirectory: Tests pass a temporary folder so they never
  ///   touch the user's real custom icon. Production code uses `shared`.
  init(customIconDirectory: URL? = nil) {
    self.customIconDirectory = customIconDirectory
  }

  /// Explicit and nonisolated: the synthesized main-actor deinit hops through the
  /// back-deployed swift_task_deinitOnExecutor, which aborts on macOS 13-15 (#668).
  nonisolated deinit {}

  // MARK: - Rendering

  /// Rendered status images keyed by style (+ custom file stamp). Preferences views call
  /// `statusImage(for:)` from view bodies; without this every body evaluation re-decoded
  /// the 3714 px bundled artwork (or the user's PNG) and re-drew it.
  private var statusImageCache: [String: NSImage] = [:]
  /// Small template copy of the bundled mark for in-app chrome (Preferences sidebar tile).
  private var cachedBundledGlyph: NSImage?

  /// 18pt template image for the given style, cached. Falls back to the bundled
  /// default artwork when a custom icon is missing or undecodable.
  func statusImage(for style: MenuBarIconStyle) -> NSImage? {
    let key = cacheKey(for: style)
    if let cached = statusImageCache[key] { return cached }
    guard let image = renderStatusImage(for: style) else { return nil }
    statusImageCache[key] = image
    return image
  }

  /// The bundled mark rendered once into a small template bitmap (canvas-proportional, so a
  /// SwiftUI `.resizable().scaledToFit()` frame sizes it exactly like the full asset). Using
  /// `Image("MenubarIcon")` directly makes CoreUI keep a 26 MB decoded surface alive.
  func bundledGlyphImage() -> NSImage? {
    if let cachedBundledGlyph { return cachedBundledGlyph }
    guard let source = NSImage(named: "MenubarIcon") else { return nil }
    let canvas = NSSize(width: 32, height: 32)
    let glyph = NSImage(size: canvas)
    glyph.lockFocus()
    NSGraphicsContext.current?.imageInterpolation = .high
    source.draw(
      in: NSRect(origin: .zero, size: canvas),
      from: NSRect(origin: .zero, size: source.size),
      operation: .copy,
      fraction: 1.0
    )
    glyph.unlockFocus()
    glyph.isTemplate = true
    cachedBundledGlyph = glyph
    return glyph
  }

  private func invalidateCaches() {
    statusImageCache.removeAll()
  }

  private func cacheKey(for style: MenuBarIconStyle) -> String {
    guard style == .custom, let url = customIconURL,
          let attributes = try? fileManager.attributesOfItem(atPath: url.path) else {
      return style.rawValue
    }
    let modified = (attributes[.modificationDate] as? Date)?.timeIntervalSinceReferenceDate ?? 0
    let size = (attributes[.size] as? NSNumber)?.intValue ?? 0
    return "\(style.rawValue)|\(modified)|\(size)"
  }

  private func renderStatusImage(for style: MenuBarIconStyle) -> NSImage? {
    switch style {
    case .default:
      return makeBundledStatusImage()
    case .custom:
      if let custom = makeCustomStatusImage() {
        return custom
      }
      return makeBundledStatusImage()
    default:
      return makeSymbolStatusImage(symbolName: style.symbolName)
    }
  }

  /// Current bundled-artwork rendering (moved from AppStatusBarController).
  private func makeBundledStatusImage() -> NSImage? {
    guard let appIcon = NSImage(named: "MenubarIcon") else { return nil }

    let canvasSize = NSSize(width: 18, height: 18)
    let targetVisibleOccupancy: CGFloat = 0.89
    // Current MenubarIcon PNG alpha bounds occupy 75.28% of its transparent canvas.
    let sourceVisibleOccupancy: CGFloat = 0.7528
    let drawSize = NSSize(
      width: canvasSize.width * targetVisibleOccupancy / sourceVisibleOccupancy,
      height: canvasSize.height * targetVisibleOccupancy / sourceVisibleOccupancy
    )
    let drawRect = NSRect(
      x: (canvasSize.width - drawSize.width) / 2,
      y: (canvasSize.height - drawSize.height) / 2,
      width: drawSize.width,
      height: drawSize.height
    )

    // Explicit 1x and 2x reps instead of `lockFocus`, which bakes a single bitmap at whatever
    // backing scale the main screen has at render time (1x on CI / external displays). With
    // both reps AppKit picks the sharp one per display, and the output is deterministic.
    let resizedIcon = NSImage(size: canvasSize)
    for scale in [1, 2] {
      guard let rep = Self.makeBitmapRep(canvasSize: canvasSize, scale: scale, draw: {
        appIcon.draw(
          in: drawRect,
          from: NSRect(origin: .zero, size: appIcon.size),
          operation: .copy,
          fraction: 1.0
        )
      }) else { return nil }
      resizedIcon.addRepresentation(rep)
    }
    // Template images let AppKit adapt the glyph color to the current menu bar material.
    resizedIcon.isTemplate = true
    return resizedIcon
  }

  /// Transparent bitmap of `canvasSize` points at `scale`, with `draw` run in point coordinates.
  private static func makeBitmapRep(
    canvasSize: NSSize,
    scale: Int,
    draw: () -> Void
  ) -> NSBitmapImageRep? {
    guard let rep = NSBitmapImageRep(
      bitmapDataPlanes: nil,
      pixelsWide: Int(canvasSize.width) * scale,
      pixelsHigh: Int(canvasSize.height) * scale,
      bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
      colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
    ), let context = NSGraphicsContext(bitmapImageRep: rep) else { return nil }
    rep.size = canvasSize
    NSGraphicsContext.saveGraphicsState()
    defer { NSGraphicsContext.restoreGraphicsState() }
    NSGraphicsContext.current = context
    context.imageInterpolation = .high
    context.cgContext.scaleBy(x: CGFloat(scale), y: CGFloat(scale))
    draw()
    context.flushGraphics()
    return rep
  }

  private func makeSymbolStatusImage(symbolName: String?) -> NSImage? {
    guard let symbolName else { return nil }
    let config = NSImage.SymbolConfiguration(pointSize: 15, weight: .regular)
    let image = NSImage(systemSymbolName: symbolName, accessibilityDescription: nil)?
      .withSymbolConfiguration(config)
    image?.isTemplate = true
    return image
  }

  /// Renders the user-imported PNG with alpha-bounds normalization so its
  /// visible content matches the bundled icon's 89% canvas occupancy and is
  /// centered on the canvas, even when the artwork sits off-center in its PNG.
  private func makeCustomStatusImage() -> NSImage? {
    guard let url = customIconURL,
          fileManager.fileExists(atPath: url.path),
          let source = NSImage(contentsOf: url),
          let cgImage = source.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
      return nil
    }

    let canvasSize = NSSize(width: 18, height: 18)
    let targetVisibleOccupancy: CGFloat = 0.89

    // Crop to the visible artwork so transparent padding (centered or not) is
    // dropped; fully opaque images keep their whole frame.
    let content = Self.visibleContent(of: cgImage)
    let contentSize = NSSize(width: content.width, height: content.height)

    // Fit the longer visible side to the target occupancy, preserving aspect ratio.
    let fitScale = min(
      canvasSize.width * targetVisibleOccupancy / contentSize.width,
      canvasSize.height * targetVisibleOccupancy / contentSize.height
    )
    guard fitScale.isFinite, fitScale > 0 else { return nil }
    let drawSize = NSSize(width: contentSize.width * fitScale, height: contentSize.height * fitScale)

    let drawRect = NSRect(
      x: (canvasSize.width - drawSize.width) / 2,
      y: (canvasSize.height - drawSize.height) / 2,
      width: drawSize.width,
      height: drawSize.height
    )

    let rendered = NSImage(size: canvasSize)
    rendered.lockFocus()
    NSImage(cgImage: content, size: contentSize).draw(
      in: drawRect,
      from: NSRect(origin: .zero, size: contentSize),
      operation: .copy,
      fraction: 1.0
    )
    rendered.unlockFocus()
    // Template rendering makes any imported PNG monochrome automatically.
    rendered.isTemplate = true
    return rendered
  }

  /// The image cropped to its alpha bounds, or the image itself when it has no
  /// transparent padding to trim.
  private static func visibleContent(of cgImage: CGImage) -> CGImage {
    let fullRect = CGRect(x: 0, y: 0, width: cgImage.width, height: cgImage.height)
    guard let alphaBounds = alphaBoundingBox(of: cgImage) else { return cgImage }
    // Alpha bounds use top-left-origin pixel coordinates, matching `cropping(to:)`.
    let cropRect = alphaBounds.integral.intersection(fullRect)
    guard !cropRect.isEmpty, let cropped = cgImage.cropping(to: cropRect) else { return cgImage }
    return cropped
  }

  // MARK: - Custom Icon Storage

  /// URL of the stored custom icon: Application Support/Snapzy/MenuBarIcon/custom.png,
  /// or `custom.png` inside the injected directory.
  var customIconURL: URL? {
    if let customIconDirectory {
      return customIconDirectory.appendingPathComponent(customIconFileName, isDirectory: false)
    }

    guard
      let appSupportURL = fileManager.urls(
        for: .applicationSupportDirectory, in: .userDomainMask
      ).first
    else {
      return nil
    }

    return appSupportURL
      .appendingPathComponent(appSupportFolderName, isDirectory: true)
      .appendingPathComponent(customIconFolderName, isDirectory: true)
      .appendingPathComponent(customIconFileName, isDirectory: false)
  }

  var hasCustomIcon: Bool {
    guard let url = customIconURL else { return false }
    return fileManager.fileExists(atPath: url.path)
  }

  /// Modification date of the stored custom icon, used for cache invalidation.
  var customIconModificationDate: Date? {
    guard let url = customIconURL else { return nil }
    return try? fileManager.attributesOfItem(atPath: url.path)[.modificationDate] as? Date
  }

  /// Validates and copies a user-picked PNG into Application Support.
  @discardableResult
  func saveCustomIcon(from sourceURL: URL) -> Bool {
    guard let destinationURL = customIconURL else { return false }

    // Validate the pick decodes as an image before replacing the stored copy.
    guard let image = NSImage(contentsOf: sourceURL),
          image.cgImage(forProposedRect: nil, context: nil, hints: nil) != nil else {
      DiagnosticLogger.shared.log(
        .warning, .ui, "Custom menu bar icon rejected: undecodable image",
        context: ["path": sourceURL.path]
      )
      return false
    }

    do {
      let directory = destinationURL.deletingLastPathComponent()
      try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
      if fileManager.fileExists(atPath: destinationURL.path) {
        try fileManager.removeItem(at: destinationURL)
      }
      try fileManager.copyItem(at: sourceURL, to: destinationURL)
      invalidateCaches()
      DiagnosticLogger.shared.log(.info, .ui, "Custom menu bar icon imported")
      return true
    } catch {
      DiagnosticLogger.shared.log(
        .error, .ui, "Custom menu bar icon import failed",
        context: ["error": error.localizedDescription]
      )
      return false
    }
  }

  func removeCustomIcon() {
    guard let url = customIconURL, fileManager.fileExists(atPath: url.path) else { return }
    try? fileManager.removeItem(at: url)
    invalidateCaches()
  }

  // MARK: - Alpha Bounds

  /// Alpha bounding box of the image in top-left-origin pixel coordinates,
  /// detected on a downsampled bitmap. Returns nil when the image has no transparent pixels.
  static nonisolated func alphaBoundingBox(of cgImage: CGImage) -> CGRect? {
    let sampleSize = 128
    var bitmap = [UInt8](repeating: 0, count: sampleSize * sampleSize * 4)

    guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
          let context = CGContext(
            data: &bitmap,
            width: sampleSize,
            height: sampleSize,
            bitsPerComponent: 8,
            bytesPerRow: sampleSize * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
          )
    else {
      return nil
    }

    context.draw(cgImage, in: CGRect(x: 0, y: 0, width: sampleSize, height: sampleSize))

    var minX = sampleSize
    var minY = sampleSize
    var maxX = -1
    var maxY = -1
    var foundTransparent = false

    for y in 0..<sampleSize {
      for x in 0..<sampleSize {
        let alpha = bitmap[(y * sampleSize + x) * 4 + 3]
        if alpha < 8 {
          foundTransparent = true
          continue
        }
        minX = min(minX, x)
        minY = min(minY, y)
        maxX = max(maxX, x)
        maxY = max(maxY, y)
      }
    }

    // No transparent pixels means the content fills the canvas; normalization
    // by alpha bounds would be meaningless.
    guard foundTransparent, maxX >= minX, maxY >= minY else { return nil }

    let scaleX = CGFloat(cgImage.width) / CGFloat(sampleSize)
    let scaleY = CGFloat(cgImage.height) / CGFloat(sampleSize)
    return CGRect(
      x: CGFloat(minX) * scaleX,
      y: CGFloat(minY) * scaleY,
      width: CGFloat(maxX - minX + 1) * scaleX,
      height: CGFloat(maxY - minY + 1) * scaleY
    )
  }
}
