//
//  ClipboardHelper.swift
//  Snapzy
//
//  Format-aware clipboard write utility.
//  Writes one pasteboard item with file and pixel-data representations
//  so receiving apps see a single image while choosing the type they support.
//

import AppKit
import Foundation
import os.log
import UniformTypeIdentifiers

private nonisolated let logger = Logger(subsystem: "Snapzy", category: "ClipboardHelper")

/// Centralized helper for copying images to clipboard while respecting the configured format.
///
/// Strategy: write the file URL via `writeObjects([NSURL])` to obtain sandbox extensions,
/// then augment the first pasteboard item with pixel-data representations via `addTypes`
/// so file-aware apps (Finder, Preview) use the URL and image-consuming apps
/// (Telegram, Slack, Chrome, etc.) use image data, without treating the same
/// screenshot as separate clipboard items.
/// Temp files must NOT be deleted immediately — the receiving app needs them at paste time.
/// Orphaned temp files are cleaned up on next launch by `TempCaptureManager.cleanupOrphanedFiles()`.
///
/// When `ClipboardImageContentOption` is `.imageOnly`, image copies skip the file URL and
/// write pixel data only (still one pasteboard item). Media and multi-file copies are unaffected.
enum ClipboardHelper {
  // MARK: - Text

  /// The one writer for links and text (Cloud links, translations, automations).
  /// Returns the pasteboard change count after the write.
  @discardableResult
  static func copyText(_ text: String) -> Int {
    let pasteboard = NSPasteboard.general
    pasteboard.clearContents()
    pasteboard.setString(text, forType: .string)
    SnapzyPasteboardWrites.record(pasteboard)
    return pasteboard.changeCount
  }

  // MARK: - Reading

  /// Writes the clipboard's image (pixel data, or an image file reference) as a
  /// PNG into `directory` and returns it; `nil` when the clipboard holds no image.
  static func readImageFile(
    from pasteboard: NSPasteboard = .general,
    into directory: URL,
    date: Date = Date()
  ) -> URL? {
    let image: NSImage? = {
      if let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
         let file = urls.first(where: { UTType(filenameExtension: $0.pathExtension)?.conforms(to: .image) == true }),
         let image = NSImage(contentsOf: file)
      {
        return image
      }
      return (pasteboard.readObjects(forClasses: [NSImage.self], options: nil) as? [NSImage])?.first
    }()
    guard let image,
          let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil)
    else { return nil }

    let bitmap = NSBitmapImageRep(cgImage: cgImage)
    guard let data = bitmap.representation(using: .png, properties: [:]) else { return nil }
    do {
      try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
      let formatter = DateFormatter()
      formatter.dateFormat = "yyyy-MM-dd_HH-mm-ss"
      formatter.locale = Locale(identifier: "en_US_POSIX")
      let url = CaptureOutputNaming.makeUniqueFileURL(
        in: directory,
        baseName: "Snapzy_Clipboard_\(formatter.string(from: date))",
        fileExtension: "png"
      )
      try data.write(to: url, options: .atomic)
      return url
    } catch {
      DiagnosticLogger.shared.logError(.clipboard, error, "Clipboard image write failed")
      return nil
    }
  }

  // MARK: - Clipboard-only capture

  /// No file URL or fallback file, even when the default clipboard mode includes one.
  static func copyAreaImageOnly(
    _ image: CGImage, scale: CGFloat, to pasteboard: NSPasteboard = .general
  ) async -> Bool {
    let pixels = await Task.detached(priority: .userInitiated) { () -> (Data, Data?)? in
      guard let normalized = ScreenshotColorSpace.normalizedForExport(image) else { return nil }
      let rep = NSBitmapImageRep(cgImage: normalized)
      rep.size = NSSize(width: CGFloat(image.width) / max(1, scale), height: CGFloat(image.height) / max(1, scale))
      guard let tiff = rep.tiffRepresentation else { return nil }
      return (tiff, rep.representation(using: .png, properties: [:]))
    }.value
    guard let (tiff, png) = pixels else { return false }
    pasteboard.clearContents()
    return publishImageData(to: pasteboard, sourceName: "area", tiffData: tiff, encodedData: png, encodedType: .png)
  }

  // MARK: - File-based copy

  /// Copy one or more file URLs to the clipboard.
  ///
  /// Used for non-image captures and multi-selection where Finder-style file copy
  /// semantics are more appropriate than rendering image pixel data.
  static func copyFileURLs(_ urls: [URL]) {
    guard !urls.isEmpty else { return }

    let pasteboard = NSPasteboard.general
    pasteboard.clearContents()
    let didWrite = pasteboard.writeObjects(urls.map { $0 as NSURL })
    SnapzyPasteboardWrites.record(pasteboard)
    if didWrite {
      PasteboardReferenceTracker.record(urls: urls, changeCount: pasteboard.changeCount)
    } else {
      logger.error("Clipboard: failed to write \(urls.count) file url(s)")
      DiagnosticLogger.shared.log(
        .warning,
        .clipboard,
        "File URLs clipboard write failed",
        context: ["count": "\(urls.count)"]
      )
    }

    logger.info("Clipboard: copied \(urls.count) file url(s)")
    DiagnosticLogger.shared.log(
      .info,
      .clipboard,
      "Copy file URLs",
      context: ["count": "\(urls.count)"]
    )
  }

  /// Copy a video/GIF/media file to clipboard as a file attachment.
  ///
  /// `writeObjects([NSURL])` stays the primary write because AppKit attaches
  /// the security-scoped handoff receivers need for sandboxed file reads.
  /// The extra URL/string representations live on the same pasteboard item and
  /// help Electron/WebView targets that inspect item-level fallback flavors.
  static func copyMediaFile(from url: URL) {
    DiagnosticLogger.shared.log(.info, .clipboard, "Copy media file", context: ["file": url.lastPathComponent])
    let fileAccess = SandboxFileAccessManager.shared.beginAccessingURL(url)
    defer { fileAccess.stop() }

    guard FileManager.default.fileExists(atPath: url.path) else {
      logger.error("ClipboardHelper: media file not found \(url.lastPathComponent)")
      DiagnosticLogger.shared.log(.error, .clipboard, "Media file not found", context: ["file": url.lastPathComponent])
      return
    }

    let pasteboard = NSPasteboard.general
    pasteboard.clearContents()
    let didWrite = pasteboard.writeObjects([url as NSURL])
    addFileURLFallbackRepresentations(to: pasteboard, fileURL: url)
    SnapzyPasteboardWrites.record(pasteboard)
    if didWrite {
      PasteboardReferenceTracker.record(urls: [url], changeCount: pasteboard.changeCount)
    }

    let readbackCount = (pasteboard.readObjects(forClasses: [NSURL.self], options: nil) as? [URL])?.count ?? 0
    DiagnosticLogger.shared.log(
      didWrite && readbackCount > 0 ? .info : .warning,
      .clipboard,
      "Media file URL written to clipboard",
      context: [
        "file": url.lastPathComponent,
        "writeObjects": didWrite ? "true" : "false",
        "readbackCount": "\(readbackCount)",
        "types": pasteboard.types?.map(\.rawValue).joined(separator: ",") ?? "none",
        "itemTypes": pasteboard.pasteboardItems?.first?.types.map(\.rawValue).joined(separator: ",") ?? "none",
      ]
    )
  }

  /// Copy an image file to clipboard with both file reference and image data.
  ///
  /// Writes a single pasteboard item with file URL plus encoded image data
  /// representations so apps can pick their preferred type without seeing
  /// duplicate clipboard items.
  ///
  /// - Important: Do NOT delete the file after calling this — the receiving app
  ///   needs it to exist at paste time.
  ///
  /// - Parameter content: overrides the user's clipboard content preference; `nil` uses it.
  static func copyImage(from url: URL, content: ClipboardImageContentOption? = nil) {
    DiagnosticLogger.shared.log(.info, .clipboard, "Copy image from file", context: ["file": url.lastPathComponent])
    let fileAccess = SandboxFileAccessManager.shared.beginAccessingURL(url)
    defer { fileAccess.stop() }

    guard FileManager.default.fileExists(atPath: url.path) else {
      logger.error("ClipboardHelper: file not found \(url.lastPathComponent)")
      DiagnosticLogger.shared.log(.error, .clipboard, "File not found", context: ["file": url.lastPathComponent])
      return
    }

    let pasteboard = NSPasteboard.general
    pasteboard.clearContents()

    let image = NSImage(contentsOf: url)
    let encodedData = try? Data(contentsOf: url)
    let encodedType = pasteboardImageType(for: url.pathExtension)

    writeSingleImageItem(
      to: pasteboard,
      fileURL: url,
      image: image,
      tiffData: image?.tiffRepresentation,
      encodedData: encodedData,
      encodedType: encodedType,
      content: content
    )

    if image == nil {
      // Fallback: file exists but NSImage can't decode it (e.g. WebP on macOS 13).
      // The pasteboard item still exposes the file URL and original encoded data.
      logger.warning("ClipboardHelper: could not decode image, file/data-only clipboard for \(url.lastPathComponent)")
      DiagnosticLogger.shared.log(
        .warning,
        .clipboard,
        "Image decode failed, file/data-only",
        context: ["file": url.lastPathComponent]
      )
    }

    logger.info("Clipboard: copied file \(url.lastPathComponent)")
  }

  /// Off-main variant of `copyImage(from:)` for the post-save re-copy path.
  /// File read, image decode and TIFF encode (the expensive parts, 50-150ms+ for
  /// Retina captures) run on the calling background queue; only the pasteboard
  /// write hops to main. Capture files live inside the app container, so no
  /// security scope is needed for the read — the scoped-access token is acquired
  /// on main for parity with the main-thread variant.
  nonisolated static func copyImageOffMain(from url: URL) async {
    DiagnosticLogger.shared.log(
      .info,
      .clipboard,
      "Copy image from file (off-main)",
      context: ["file": url.lastPathComponent]
    )

    guard FileManager.default.fileExists(atPath: url.path) else {
      logger.error("ClipboardHelper: file not found \(url.lastPathComponent)")
      DiagnosticLogger.shared.log(.error, .clipboard, "File not found", context: ["file": url.lastPathComponent])
      return
    }

    // Heavy work off-main
    let image = NSImage(contentsOf: url)
    let tiffData = image?.tiffRepresentation
    let encodedData = try? Data(contentsOf: url)
    let encodedType = pasteboardImageType(for: url.pathExtension)

    await MainActor.run {
      let fileAccess = SandboxFileAccessManager.shared.beginAccessingURL(url)
      defer { fileAccess.stop() }

      let pasteboard = NSPasteboard.general
      pasteboard.clearContents()
      writeSingleImageItem(
        to: pasteboard,
        fileURL: url,
        image: image,
        tiffData: tiffData,
        encodedData: encodedData,
        encodedType: encodedType
      )

      if image == nil {
        logger.warning("ClipboardHelper: could not decode image, file/data-only clipboard for \(url.lastPathComponent)")
        DiagnosticLogger.shared.log(
          .warning,
          .clipboard,
          "Image decode failed, file/data-only",
          context: ["file": url.lastPathComponent]
        )
      }
    }

    logger.info("Clipboard: copied file \(url.lastPathComponent)")
  }

  // MARK: - Render-based copy

  /// Copy an in-memory NSImage to clipboard by saving to a temp file first,
  /// then writing the file URL. This ensures the pasted result uses the correct format.
  ///
  /// Used by Annotate / Mockup copy where the image is rendered on-the-fly.
  /// - Parameter content: overrides the user's clipboard content preference; `nil` uses it.
  static func copyImage(
    _ image: NSImage,
    format: ImageFormatOption? = nil,
    content: ClipboardImageContentOption? = nil
  ) {
    DiagnosticLogger.shared.log(
      .info,
      .clipboard,
      "Copy rendered image",
      context: ["format": (format ?? currentFormat()).rawValue]
    )
    let resolvedFormat = format ?? currentFormat()
    let ext = resolvedFormat.format.fileExtension

    guard let data = AnnotateExporter.imageData(from: image, for: ext) else {
      logger.error("ClipboardHelper: failed to encode image as \(resolvedFormat.rawValue)")
      DiagnosticLogger.shared.log(
        .error,
        .clipboard,
        "Image encode failed",
        context: ["format": resolvedFormat.rawValue]
      )
      // Fallback: write NSImage directly (will produce PNG but at least something lands)
      let pasteboard = NSPasteboard.general
      pasteboard.clearContents()
      pasteboard.writeObjects([image])
      SnapzyPasteboardWrites.record(pasteboard)
      return
    }

    // Image-only mode needs no file reference, so skip the temp file entirely.
    if (content ?? ClipboardImageContentOption.current()) == .imageOnly {
      let pasteboard = NSPasteboard.general
      pasteboard.clearContents()
      if writeImageOnlyItem(
        to: pasteboard,
        sourceName: "rendered.\(ext)",
        tiffData: image.tiffRepresentation,
        encodedData: data,
        encodedType: pasteboardImageType(for: ext)
      ) {
        logger.info("Clipboard: copied rendered image as \(ext), image data only")
        return
      }
    }

    // Write to a temp file so the pasteboard can reference it
    let tempDir = TempCaptureManager.shared.tempCaptureDirectory
    let fileName = "Snapzy_clipboard_\(UUID().uuidString).\(ext)"
    let tempURL = tempDir.appendingPathComponent(fileName)

    do {
      try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
      try data.write(to: tempURL, options: .atomic)
    } catch {
      logger.error("ClipboardHelper: failed to write temp file: \(error.localizedDescription)")
      DiagnosticLogger.shared.logError(.clipboard, error, "Temp file write failed")
      // Fallback
      let pasteboard = NSPasteboard.general
      pasteboard.clearContents()
      pasteboard.writeObjects([image])
      SnapzyPasteboardWrites.record(pasteboard)
      return
    }

    let pasteboard = NSPasteboard.general
    pasteboard.clearContents()
    writeSingleImageItem(
      to: pasteboard,
      fileURL: tempURL,
      image: image,
      tiffData: image.tiffRepresentation,
      encodedData: data,
      encodedType: pasteboardImageType(for: ext)
    )

    logger.info("Clipboard: copied rendered image as \(ext) via temp file")
  }

  // MARK: - Helpers

  private static func writeSingleImageItem(
    to pasteboard: NSPasteboard,
    fileURL: URL,
    image: NSImage?,
    tiffData: Data?,
    encodedData: Data?,
    encodedType: NSPasteboard.PasteboardType?,
    content: ClipboardImageContentOption? = nil
  ) {
    defer { SnapzyPasteboardWrites.record(pasteboard) }
    if (content ?? ClipboardImageContentOption.current()) == .imageOnly,
       writeImageOnlyItem(
         to: pasteboard,
         sourceName: fileURL.lastPathComponent,
         tiffData: tiffData,
         encodedData: encodedData,
         encodedType: encodedType
       ) {
      return
    }

    // Use writeObjects with NSURL to ensure macOS grants a sandbox extension
    // to the receiving app. NSPasteboardItem.setString(url, forType: .fileURL)
    // does NOT grant sandbox extensions — this was the root cause of Area
    // Capture's "auto copy" failing in sandboxed builds.
    let didWriteURL = pasteboard.writeObjects([fileURL as NSURL])

    // Augment the first pasteboard item with image data representations so
    // image-consuming apps (Telegram, Slack, etc.) can paste inline images
    // instead of a file reference.
    var extraTypes: [NSPasteboard.PasteboardType] = []
    if let encodedType {
      extraTypes.append(encodedType)
    }
    if image != nil {
      extraTypes.append(.tiff)
    }

    var didWriteRepresentations = true
    if !extraTypes.isEmpty {
      let declaredChangeCount = pasteboard.addTypes(extraTypes, owner: nil)
      if declaredChangeCount == 0 {
        didWriteRepresentations = false
      }

      if let encodedData, let encodedType {
        didWriteRepresentations = pasteboard.setData(encodedData, forType: encodedType) && didWriteRepresentations
      }
      if let tiffData {
        didWriteRepresentations = pasteboard.setData(tiffData, forType: .tiff) && didWriteRepresentations
      }
    }

    if didWriteURL, didWriteRepresentations {
      PasteboardReferenceTracker.record(urls: [fileURL], changeCount: pasteboard.changeCount)
    } else {
      // A silent failure here leaves the pasteboard holding older content —
      // log loudly so diagnostic bundles can tell "never copied" apart from
      // "copied, then the referenced file was deleted".
      logger
        .error(
          "Clipboard: pasteboard write incomplete for \(fileURL.lastPathComponent) (url: \(didWriteURL), representations: \(didWriteRepresentations))"
        )
      DiagnosticLogger.shared.log(
        .warning,
        .clipboard,
        "Clipboard image write incomplete",
        context: [
          "file": fileURL.lastPathComponent,
          "writeObjects": didWriteURL ? "true" : "false",
          "representations": didWriteRepresentations ? "true" : "false",
          "types": pasteboard.types?.map(\.rawValue).joined(separator: ",") ?? "none",
        ]
      )
    }
  }

  /// Writes a single pasteboard item holding only image data (encoded format + TIFF),
  /// with no file reference. Used when the user picks "Image only" so receivers that
  /// mishandle file URLs (Citrix/RDP forwarding a file to Outlook, some terminals)
  /// paste an inline image.
  ///
  /// Returns `false` without touching the pasteboard when there is no decodable
  /// image (e.g. WebP on macOS 13): an item holding only WebP bytes would paste
  /// nowhere, so the caller keeps the file reference instead.
  private static func writeImageOnlyItem(
    to pasteboard: NSPasteboard,
    sourceName: String,
    tiffData: Data?,
    encodedData: Data?,
    encodedType: NSPasteboard.PasteboardType?
  ) -> Bool {
    guard let tiffData else {
      logger.warning("Clipboard: image-only copy needs decodable image, keeping file reference for \(sourceName)")
      DiagnosticLogger.shared.log(
        .warning,
        .clipboard,
        "Image-only copy fell back to file reference",
        context: ["file": sourceName]
      )
      return false
    }

    // Keep the existing file fallback limited to images with no TIFF representation.
    _ = publishImageData(
      to: pasteboard, sourceName: sourceName, tiffData: tiffData, encodedData: encodedData, encodedType: encodedType
    )
    return true
  }

  private static func publishImageData(
    to pasteboard: NSPasteboard, sourceName: String,
    tiffData: Data, encodedData: Data?, encodedType: NSPasteboard.PasteboardType?
  ) -> Bool {
    let item = NSPasteboardItem()
    var didSetData = true
    if let encodedData, let encodedType {
      didSetData = item.setData(encodedData, forType: encodedType) && didSetData
    }
    if encodedType != .tiff {
      didSetData = item.setData(tiffData, forType: .tiff) && didSetData
    }
    let didWrite = pasteboard.writeObjects([item])
    SnapzyPasteboardWrites.record(pasteboard)

    DiagnosticLogger.shared.log(
      didWrite && didSetData ? .info : .warning,
      .clipboard,
      "Image data written to clipboard (no file reference)",
      context: [
        "file": sourceName,
        "writeObjects": didWrite ? "true" : "false",
        "types": item.types.map(\.rawValue).joined(separator: ","),
      ]
    )
    return didWrite && didSetData
  }

  private static func addFileURLFallbackRepresentations(
    to pasteboard: NSPasteboard,
    fileURL: URL
  ) {
    pasteboard.addTypes([.URL, .string], owner: nil)
    pasteboard.setString(fileURL.absoluteString, forType: .URL)
    pasteboard.setString(fileURL.path, forType: .string)
  }

  private nonisolated static func pasteboardImageType(for fileExtension: String) -> NSPasteboard.PasteboardType? {
    let ext = fileExtension.lowercased()
    switch ext {
    case "png":
      return .png
    case "jpg", "jpeg":
      return NSPasteboard.PasteboardType(UTType.jpeg.identifier)
    case "webp":
      return NSPasteboard.PasteboardType(UTType.webP.identifier)
    case "tif", "tiff":
      return .tiff
    default:
      guard let type = UTType(filenameExtension: ext), type.conforms(to: .image) else {
        return nil
      }
      return NSPasteboard.PasteboardType(type.identifier)
    }
  }

  /// Read the user's preferred screenshot format from UserDefaults
  private static func currentFormat() -> ImageFormatOption {
    ImageFormatOption.current
  }

  // MARK: - Pasteboard reference tracking

  /// `true` when the general pasteboard still holds exactly what Snapzy last
  /// copied and that content references `url` — i.e. nothing has been copied
  /// since, so receivers may still read the file at paste time.
  ///
  /// Temp-file cleanup uses this to avoid deleting a file the pasteboard still
  /// references: receivers (Slack, Messenger, Finder, ...) resolve the file URL
  /// at paste time, so deleting the file breaks the paste.
  static func isReferencedByGeneralPasteboard(_ url: URL) -> Bool {
    PasteboardReferenceTracker.contains(url, changeCount: NSPasteboard.general.changeCount)
  }

  /// Clears the pasteboard reference record. Used by tests.
  static func resetPasteboardReferenceTracking() {
    PasteboardReferenceTracker.reset()
  }

  /// Remembers the file URL(s) Snapzy most recently wrote to the general
  /// pasteboard, together with the pasteboard's change count after the write.
  /// Comparing by `changeCount` means any newer clipboard content (copied in
  /// any app) automatically releases the file for deletion — no pasteboard
  /// content reads (and no paste-consent prompts) required.
  private enum PasteboardReferenceTracker {
    private static let lock = NSLock()
    private static var lastWrite: (urls: Set<URL>, changeCount: Int)?

    static func record(urls: [URL], changeCount: Int) {
      lock.lock()
      lastWrite = (Set(urls.map(\.standardizedFileURL)), changeCount)
      lock.unlock()
    }

    static func contains(_ url: URL, changeCount: Int) -> Bool {
      lock.lock()
      defer { lock.unlock() }
      guard let lastWrite, lastWrite.changeCount == changeCount else { return false }
      return lastWrite.urls.contains(url.standardizedFileURL)
    }

    static func reset() {
      lock.lock()
      lastWrite = nil
      lock.unlock()
    }
  }
}

/// The general pasteboard's change count after Snapzy's last write, so the
/// "image copied" automation trigger never fires on Snapzy's own copies.
nonisolated enum SnapzyPasteboardWrites {
  private static let lock = NSLock()
  private static var lastChangeCount: Int?

  static func record(_ pasteboard: NSPasteboard) {
    guard pasteboard.name == .general else { return }
    let count = pasteboard.changeCount
    lock.lock()
    lastChangeCount = count
    lock.unlock()
  }

  /// True when the pasteboard still holds what Snapzy wrote last.
  static func isOwned(changeCount: Int) -> Bool {
    lock.lock()
    defer { lock.unlock() }
    return lastChangeCount == changeCount
  }
}
