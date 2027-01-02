//
//  OCRTestImageRenderer.swift
//  SnapzyTests
//
//  Synthetic OCR fixture rendering helpers.
//

import AppKit
@testable import Snapzy

enum OCRTestImageRenderer {
  /// Draw at a fixed pixel size, independent of the display scale of the test host.
  static func render4KDocument(rows: [String]) throws -> CGImage {
    guard let bitmap = NSBitmapImageRep(
      bitmapDataPlanes: nil, pixelsWide: 3840, pixelsHigh: 2160,
      bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
      colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
    ), let context = NSGraphicsContext(bitmapImageRep: bitmap) else { throw OCRError.imageConversionFailed }

    NSGraphicsContext.saveGraphicsState()
    defer { NSGraphicsContext.restoreGraphicsState() }
    NSGraphicsContext.current = context
    NSColor.white.setFill()
    NSRect(x: 0, y: 0, width: 3840, height: 2160).fill()
    let font = NSFont(name: "PingFangSC-Regular", size: 36) ?? NSFont.systemFont(ofSize: 36)
    let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor.black]
    for (index, row) in rows.enumerated() {
      let y = 2160 - 80 - CGFloat(index + 1) * font.pointSize * 1.55
      (row as NSString).draw(at: NSPoint(x: 70, y: y), withAttributes: attributes)
    }
    guard let image = bitmap.cgImage else { throw OCRError.imageConversionFailed }
    return image
  }

  static func renderImage(text: String) throws -> CGImage {
    try renderImage(textChunks: [text], horizontalGap: 0)
  }

  static func renderImage(textChunks: [String], horizontalGap: CGFloat) throws -> CGImage {
    let font = NSFont.systemFont(ofSize: 48, weight: .regular)
    let attributes: [NSAttributedString.Key: Any] = [
      .font: font,
      .foregroundColor: NSColor.black
    ]
    let textSizes = textChunks.map {
      ($0 as NSString).size(withAttributes: attributes)
    }
    let textWidth = textSizes.map(\.width).reduce(0, +)
      + horizontalGap * CGFloat(max(textChunks.count - 1, 0))
    let textHeight = textSizes.map(\.height).max() ?? 0
    let padding: CGFloat = 40
    let imageSize = NSSize(
      width: ceil(textWidth + padding * 2),
      height: ceil(textHeight + padding * 2)
    )
    let image = NSImage(size: imageSize)

    image.lockFocus()
    NSColor.white.setFill()
    NSBezierPath(rect: NSRect(origin: .zero, size: imageSize)).fill()
    var x = padding
    for (index, text) in textChunks.enumerated() {
      (text as NSString).draw(
        at: NSPoint(x: x, y: padding),
        withAttributes: attributes
      )
      x += textSizes[index].width + horizontalGap
    }
    image.unlockFocus()

    guard let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
      throw OCRError.imageConversionFailed
    }
    return cgImage
  }

  static func renderVerticalCJKImage(text: String) throws -> CGImage {
    let font = NSFont.systemFont(ofSize: 58, weight: .semibold)
    let attributes: [NSAttributedString.Key: Any] = [
      .font: font,
      .foregroundColor: NSColor(calibratedRed: 0.76, green: 0.22, blue: 0.14, alpha: 1)
    ]
    let characters = text.map(String.init)
    let glyphSizes = characters.map {
      ($0 as NSString).size(withAttributes: attributes)
    }
    let maxGlyphWidth = glyphSizes.map(\.width).max() ?? 0
    let maxGlyphHeight = glyphSizes.map(\.height).max() ?? 0
    let horizontalPadding: CGFloat = 14
    let verticalPadding: CGFloat = 10
    let lineGap: CGFloat = 10
    let imageSize = NSSize(
      width: ceil(maxGlyphWidth + horizontalPadding * 2),
      height: ceil(
        (maxGlyphHeight * CGFloat(characters.count))
          + (lineGap * CGFloat(max(characters.count - 1, 0)))
          + verticalPadding * 2
      )
    )
    let image = NSImage(size: imageSize)

    image.lockFocus()
    NSColor(calibratedRed: 0.86, green: 0.91, blue: 0.84, alpha: 1).setFill()
    NSBezierPath(rect: NSRect(origin: .zero, size: imageSize)).fill()

    var y = imageSize.height - verticalPadding - maxGlyphHeight
    for (index, character) in characters.enumerated() {
      let glyphSize = glyphSizes[index]
      let x = (imageSize.width - glyphSize.width) / 2
      (character as NSString).draw(
        at: NSPoint(x: x, y: y),
        withAttributes: attributes
      )
      y -= maxGlyphHeight + lineGap
    }
    image.unlockFocus()

    guard let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
      throw OCRError.imageConversionFailed
    }
    return cgImage
  }
}
