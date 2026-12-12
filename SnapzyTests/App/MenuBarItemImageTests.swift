//
//  MenuBarItemImageTests.swift
//  SnapzyTests
//
//  Unit tests for the glyph images handed to status bar menu items.
//

@testable import Snapzy
import XCTest

@MainActor
final class MenuBarItemImageTests: XCTestCase {
  func testSymbol_returnsImageForKnownSymbolAndNilForUnknownName() {
    XCTAssertNotNil(MenuBarItemImage.symbol("crop"))
    XCTAssertNotNil(MenuBarItemImage.symbol("text.viewfinder"))
    XCTAssertNil(MenuBarItemImage.symbol("definitely.not.a.real.symbol.name"))
  }

  /// The hiding policy keys off the representation: a bitmap rep keeps drawing on
  /// SDK 26.2-linked release builds even with the setting off, so glyphs must stay
  /// symbol-backed and let `preferredImageVisibility` decide visibility.
  func testSymbol_isSymbolBackedNotRasterized() {
    guard let image = MenuBarItemImage.symbol("crop") else {
      return XCTFail("Expected an image for a built-in symbol")
    }

    XCTAssertFalse(
      image.representations.contains { $0 is NSBitmapImageRep },
      "Rasterizing would bypass the off-by-default setting on release builds, got \(image.representations.map { NSStringFromClass(type(of: $0)) })"
    )
  }

  func testSymbol_keepsTemplateRendering() {
    let image = MenuBarItemImage.symbol("gear")
    XCTAssertTrue(image?.isTemplate == true, "Template tinting keeps glyphs legible in both appearances")
  }

  func testSymbol_keepsAccessibilityDescription() {
    let image = MenuBarItemImage.symbol("crop", accessibilityDescription: "Capture Area")
    XCTAssertEqual(image?.accessibilityDescription, "Capture Area")
  }

  /// Menus size the image well from the glyph's natural size, so the helper must not
  /// rescale the symbol it hands back.
  func testSymbol_preservesNaturalGlyphSize() {
    let reference = NSImage(systemSymbolName: "crop", accessibilityDescription: nil)
    let image = MenuBarItemImage.symbol("crop")

    guard let reference, let image else {
      return XCTFail("Expected both the reference and helper images")
    }
    XCTAssertEqual(image.size.width, reference.size.width, accuracy: 0.5)
    XCTAssertEqual(image.size.height, reference.size.height, accuracy: 0.5)
  }

  /// macOS 27 hides menu images by policy and hands apps `preferredImageVisibility` as
  /// the opt-out. With the setting on, the helper must set it on the entries that carry
  /// a glyph, and leave separators and text-only rows alone. Below macOS 27 the property
  /// does not exist, so the call has to be a no-op that still cannot crash.
  func testEnableIcons_marksGlyphBearingItemsVisible() {
    let previous = MenuBarCustomizationStore.shared.showItemIcons
    MenuBarCustomizationStore.shared.setShowItemIcons(true)
    defer { MenuBarCustomizationStore.shared.setShowItemIcons(previous) }

    let submenu = NSMenu(title: "Sub")
    let child = NSMenuItem(title: "Child", action: nil, keyEquivalent: "")
    child.image = MenuBarItemImage.symbol("crop")
    submenu.addItem(child)

    let parent = NSMenuItem(title: "Parent", action: nil, keyEquivalent: "")
    parent.image = MenuBarItemImage.symbol("gear")
    parent.submenu = submenu

    let menu = NSMenu()
    menu.addItem(parent)
    menu.addItem(.separator())
    let textOnly = NSMenuItem(title: "Text only", action: nil, keyEquivalent: "")
    menu.addItem(textOnly)

    MenuBarItemImage.enableIcons(in: menu)

    if rawImageVisibility(of: parent) != nil {
      XCTAssertEqual(rawImageVisibility(of: parent), 1, "Rows with a glyph need the documented opt-out")
      XCTAssertEqual(rawImageVisibility(of: child), 1, "Submenu rows need the same opt-out")
      XCTAssertEqual(rawImageVisibility(of: textOnly), 0, "Rows without a glyph stay untouched")
    } else {
      XCTAssertNil(rawImageVisibility(of: child), "Below macOS 27 there is no such property, so the call must leave it alone")
    }
  }

  /// With the setting off, AppKit's macOS 27 default must stay in charge: rows keep
  /// `.automatic` (0) instead of being forced visible.
  func testEnableIcons_settingOff_leavesRowsAutomatic() {
    let previous = MenuBarCustomizationStore.shared.showItemIcons
    MenuBarCustomizationStore.shared.setShowItemIcons(false)
    defer { MenuBarCustomizationStore.shared.setShowItemIcons(previous) }

    let item = NSMenuItem(title: "Row", action: nil, keyEquivalent: "")
    item.image = MenuBarItemImage.symbol("crop")
    let menu = NSMenu()
    menu.addItem(item)

    MenuBarItemImage.enableIcons(in: menu)

    XCTAssertEqual(
      rawImageVisibility(of: item) ?? 0,
      0,
      "The off-by-default setting must not opt rows out of AppKit's hiding policy"
    )
  }

  /// Reads `preferredImageVisibility` the way the helper writes it. The property is not
  /// in the macOS 26 SDK headers CI builds against, so naming it directly would not
  /// compile there; 0 is `.automatic`, 1 is `.visible`.
  private func rawImageVisibility(of item: NSMenuItem) -> Int? {
    guard item.responds(to: Selector(("preferredImageVisibility"))) else { return nil }
    return (item.value(forKey: "preferredImageVisibility") as? NSNumber)?.intValue
  }

  func testEnableIcons_acceptsNilAndEmptyMenus() {
    MenuBarItemImage.enableIcons(in: nil)
    MenuBarItemImage.enableIcons(in: NSMenu())
  }

  /// Regression: importing a high-resolution transparent PNG (e.g. 256×256 hollow ring)
  /// must scale into the 18×18pt menu bar canvas rather than multiplying raw pixel dimensions.
  func testCustomStatusImage_scalesHighResTransparentPNGInto18ptCanvas() throws {
    let renderer = try makeIsolatedRenderer()
    try writeCustomIcon(for: renderer, pixelSize: 256) {
      let ring = NSBezierPath()
      ring.appendOval(in: NSRect(x: 28, y: 28, width: 200, height: 200))
      ring.appendOval(in: NSRect(x: 84, y: 84, width: 88, height: 88))
      ring.windingRule = .evenOdd
      ring.fill()
    }

    let (rendered, bounds, pixels) = try renderVisibleBounds(renderer)
    XCTAssertEqual(rendered.size, NSSize(width: 18, height: 18))
    XCTAssertTrue(rendered.isTemplate)

    let occupancy = max(bounds.width, bounds.height) / pixels
    XCTAssertGreaterThan(occupancy, 0.75, "Visible ring should fill ~89% of the 18pt canvas")
    XCTAssertLessThanOrEqual(occupancy, 1.0)
  }

  /// Artwork sitting in one corner of its PNG must still render fully visible and
  /// centered, since only the alpha-bounds region is drawn.
  func testCustomStatusImage_centersOffCenterArtwork() throws {
    let renderer = try makeIsolatedRenderer()
    // Asymmetric 60×40 block in the top-left corner of a 256×256 canvas.
    try writeCustomIcon(for: renderer, pixelSize: 256) {
      NSRect(x: 10, y: 256 - 10 - 40, width: 60, height: 40).fill()
    }

    let (_, bounds, pixels) = try renderVisibleBounds(renderer)
    let tolerance = pixels * 0.08
    XCTAssertEqual(bounds.midX, pixels / 2, accuracy: tolerance, "Artwork should be horizontally centered")
    XCTAssertEqual(bounds.midY, pixels / 2, accuracy: tolerance, "Artwork should be vertically centered")
    XCTAssertEqual(bounds.width / pixels, 0.89, accuracy: 0.08, "Longer side should fill ~89%")
    XCTAssertEqual(bounds.height / bounds.width, 40.0 / 60.0, accuracy: 0.12, "Aspect ratio should be kept")
  }

  func testCustomIconURL_usesInjectedDirectory() throws {
    let renderer = try makeIsolatedRenderer()
    let url = try XCTUnwrap(renderer.customIconURL)
    XCTAssertEqual(url.lastPathComponent, "custom.png")
    XCTAssertNotEqual(url, MenuBarIconRenderer.shared.customIconURL)
    XCTAssertFalse(renderer.hasCustomIcon)
  }

  // MARK: - Bundled default icon

  /// Guards the bundled `MenubarIcon` asset against the hardcoded 0.7528 source-occupancy
  /// constant in `MenuBarIconRenderer`: whatever resolution the asset ships at, the rendered
  /// 18pt status image must stay centered and fill ~89% of the canvas.
  func testDefaultStatusImage_isCenteredAndFillsTargetOccupancy() throws {
    let renderer = try makeIsolatedRenderer()
    let image = try XCTUnwrap(renderer.statusImage(for: .default))
    XCTAssertEqual(image.size, NSSize(width: 18, height: 18))
    XCTAssertTrue(image.isTemplate)
    // Fixed 1x + 2x reps: the glyph must not depend on the main screen's backing scale
    // (CI runners are 1x, so a `lockFocus` bitmap there is only 18 px).
    let pixelWidths = image.representations.map(\.pixelsWide).sorted()
    XCTAssertEqual(pixelWidths, [18, 36])

    let mask = try renderDefaultAlphaMask(of: image, pixelSize: 72)
    let bounds = try XCTUnwrap(MenuBarIconRenderer.alphaBoundingBox(of: mask))
    let pixels = CGFloat(mask.width)
    XCTAssertEqual(max(bounds.width, bounds.height) / pixels, 0.89, accuracy: 0.04)
    XCTAssertEqual(bounds.midX, pixels / 2, accuracy: pixels * 0.03)
    XCTAssertEqual(bounds.midY, pixels / 2, accuracy: pixels * 0.03)
  }

  /// Golden alpha mask (36x36) of the default status image. Catches silhouette drift when the
  /// bundled artwork is re-exported or re-sampled.
  func testDefaultStatusImage_matchesGoldenAlphaMask() throws {
    let renderer = try makeIsolatedRenderer()
    let image = try XCTUnwrap(renderer.statusImage(for: .default))
    let actual = try alphaBytes(of: renderDefaultAlphaMask(of: image, pixelSize: 36))

    let goldenData = try XCTUnwrap(Data(base64Encoded: Self.goldenDefaultMaskBase64, options: .ignoreUnknownCharacters))
    let goldenImage = try XCTUnwrap(NSBitmapImageRep(data: goldenData)?.cgImage)
    let golden = try alphaBytes(of: goldenImage)

    XCTAssertEqual(actual.count, golden.count)
    let meanDiff = zip(actual, golden).reduce(0.0) { $0 + abs(Double($1.0) - Double($1.1)) } / Double(actual.count) / 255.0
    XCTAssertLessThan(meanDiff, 0.03, "Default status icon silhouette drifted from the golden mask")
  }

  /// Draws the template image into a fixed-size bitmap so the check does not depend on the
  /// display's backing scale.
  private func renderDefaultAlphaMask(of image: NSImage, pixelSize: Int) throws -> CGImage {
    let bitmap = try XCTUnwrap(NSBitmapImageRep(
      bitmapDataPlanes: nil, pixelsWide: pixelSize, pixelsHigh: pixelSize,
      bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
      colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
    ))
    NSGraphicsContext.saveGraphicsState()
    defer { NSGraphicsContext.restoreGraphicsState() }
    let context = try XCTUnwrap(NSGraphicsContext(bitmapImageRep: bitmap))
    NSGraphicsContext.current = context
    context.imageInterpolation = .high
    NSColor.clear.setFill()
    NSRect(x: 0, y: 0, width: pixelSize, height: pixelSize).fill(using: .copy)
    image.draw(
      in: NSRect(x: 0, y: 0, width: pixelSize, height: pixelSize),
      from: .zero, operation: .sourceOver, fraction: 1.0
    )
    return try XCTUnwrap(bitmap.cgImage)
  }

  private func alphaBytes(of cgImage: CGImage) throws -> [UInt8] {
    let width = cgImage.width, height = cgImage.height
    var data = [UInt8](repeating: 0, count: width * height * 4)
    let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
    let context = try XCTUnwrap(CGContext(
      data: &data, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
      space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ))
    context.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))
    return stride(from: 3, to: data.count, by: 4).map { data[$0] }
  }

  private static let goldenDefaultMaskBase64 = """
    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
    fWaJ/wAbh58w7OQCmQAAAABJRU5ErkJggg==
    """

  // MARK: - Helpers

  /// Renderer bound to a per-test temporary folder, so the user's real
  /// Application Support custom icon is never read or overwritten.
  private func makeIsolatedRenderer() throws -> MenuBarIconRenderer {
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("MenuBarIconRendererTests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
    return MenuBarIconRenderer(customIconDirectory: directory)
  }

  /// Draws black artwork on a transparent square canvas and stores it as the custom PNG.
  private func writeCustomIcon(
    for renderer: MenuBarIconRenderer,
    pixelSize: Int,
    drawing: () -> Void
  ) throws {
    let bitmap = try XCTUnwrap(NSBitmapImageRep(
      bitmapDataPlanes: nil,
      pixelsWide: pixelSize,
      pixelsHigh: pixelSize,
      bitsPerSample: 8,
      samplesPerPixel: 4,
      hasAlpha: true,
      isPlanar: false,
      colorSpaceName: .deviceRGB,
      bytesPerRow: 0,
      bitsPerPixel: 0
    ))
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
    NSColor.clear.setFill()
    NSRect(x: 0, y: 0, width: pixelSize, height: pixelSize).fill(using: .copy)
    NSColor.black.setFill()
    drawing()
    NSGraphicsContext.restoreGraphicsState()

    let png = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
    try png.write(to: XCTUnwrap(renderer.customIconURL), options: .atomic)
  }

  /// Renders the custom style and returns its visible alpha bounds plus the
  /// rendered bitmap's side length in pixels (scale-independent).
  private func renderVisibleBounds(
    _ renderer: MenuBarIconRenderer
  ) throws -> (NSImage, CGRect, CGFloat) {
    let rendered = try XCTUnwrap(renderer.statusImage(for: .custom))
    let cgRendered = try XCTUnwrap(rendered.cgImage(forProposedRect: nil, context: nil, hints: nil))
    let bounds = try XCTUnwrap(
      MenuBarIconRenderer.alphaBoundingBox(of: cgRendered),
      "Rendered 18pt icon must contain visible pixels, not a blank crop"
    )
    return (rendered, bounds, CGFloat(cgRendered.width))
  }
}
