//
//  EditorLayoutTests.swift
//  SnapzyTests
//

import AppKit
import SwiftUI
import XCTest
@testable import Snapzy

@MainActor
final class EditorLayoutTests: XCTestCase {
  typealias Item = AnnotateToolbarCollapsibleItem

  func testNewLayoutIsOptInAndDoesNotReplaceClassicDefaults() {
    let defaults = UserDefaultsFactory.make()
    XCTAssertFalse(defaults.bool(forKey: PreferencesKeys.useNewDesign))
    let original = AnnotateToolPreference.initialTool(userDefaults: defaults)
    defaults.set(true, forKey: PreferencesKeys.useNewDesign)
    XCTAssertEqual(AnnotateToolPreference.initialTool(userDefaults: defaults), original)
    let order = EditorToolOrder(stored: "")
    XCTAssertEqual(order.favorites.count, 12)
    XCTAssertEqual(order.others, [.tool(.stamp), .tool(.measure), .tool(.magnifier), .tool(.watermark),
                                  .interactiveOCR, .backgroundCutout])
  }

  func testEveryToolIsReachableAtEveryWidthAndInCombineMode() {
    let standard = Set(AnnotationToolType.inlineAnnotateTools.map(Item.tool) + [.interactiveOCR, .backgroundCutout])
    XCTAssertEqual(standard.count, 18)
    for stored in ["", "selection,stamp,blur,arrow", "selection", "selection,arrow,arrow", "crop,garbage"] {
      let order = EditorToolOrder(stored: stored)
      for capacity in [1, 2, 5, 12, 16, 18, 40] {
        for showAll in [true, false] {
          for active in standard {
            let row = order.layout(capacity: capacity, showAll: showAll, active: active, combine: true)
            XCTAssertEqual(row.visible.first, .tool(.selection))
            XCTAssertLessThanOrEqual(row.visible.count, capacity)
            if capacity > 1 { XCTAssertTrue(row.visible.contains(active)) }
            let items = row.visible + row.overflow
            XCTAssertEqual(items.count, standard.count + 1)
            XCTAssertEqual(Set(items), standard.union([.addImage]))
          }
        }
      }
    }
  }

  func testCustomOrderSurvivesOverflowAndTemporaryActivation() {
    let order = EditorToolOrder(stored: "selection,stamp,interactiveOCR,arrow,unknown")
    XCTAssertEqual(order.favorites, [.tool(.selection), .tool(.stamp), .interactiveOCR, .tool(.arrow)])
    let small = order.layout(capacity: 3, showAll: false, active: .tool(.pencil), combine: false)
    XCTAssertEqual(small.visible, [.tool(.selection), .tool(.stamp), .tool(.pencil)])
    let restored = order.layout(capacity: 18, showAll: false, active: .tool(.arrow), combine: false)
    XCTAssertEqual(restored.visible, order.favorites)
    let full = order.layout(capacity: 18, showAll: true, active: nil, combine: false)
    XCTAssertEqual(full.visible.count, 18)
    XCTAssertTrue(full.overflow.isEmpty)
    XCTAssertEqual(EditorToolOrder(stored: "selection,arrow,arrow").favorites, EditorToolOrder.defaults)
  }

  func testGalleryKeepsThreeRowsAndSelectedCustomItem() {
    func items(_ expanded: Bool, _ scope: EditorGalleryLayout.Scope, selected: Int) -> [Int] {
      EditorGalleryLayout.items(
        builtIn: Array(0 ..< 23), mine: [23, 24], expanded: expanded, scope: scope, isSelected: { $0 == selected }
      )
    }
    XCTAssertEqual(EditorGalleryLayout.columns.count * 3, EditorGalleryLayout.limit + 1)
    XCTAssertEqual(items(false, .mine, selected: 17), [23, 24] + Array(0 ... 10) + [17])
    XCTAssertEqual(items(false, .all, selected: 3), [23, 24] + Array(0 ... 11))
    XCTAssertEqual(items(true, .mine, selected: 4), [23, 24])
    XCTAssertEqual(items(true, .builtIn, selected: 24), Array(0 ..< 23))
    XCTAssertEqual(items(true, .all, selected: 24), [23, 24] + Array(0 ..< 23))
  }

  func testGalleryResourcesDoNotChangeClassicImages() async {
    let manager = SystemWallpaperManager.shared
    await manager.loadDefaultWallpapers()
    XCTAssertEqual(manager.defaultWallpapers.count, 12)
    XCTAssertEqual(Set(manager.editorWallpapers).count, 18)
    for item in manager.editorWallpapers {
      XCTAssertTrue(FileManager.default.fileExists(atPath: item.fullImageURL.path))
    }
  }

  func testGradientsSurvivePresetRoundTripWithoutGalleryState() throws {
    let custom = try XCTUnwrap(GradientPreset(from: .black, to: .white, angle: 495))
    XCTAssertEqual(custom.rawValue, "linear:135:000000:FFFFFF")
    XCTAssertEqual(GradientPreset.allCases.count, 8)
    XCTAssertEqual(Set(GradientPreset.editorPresets.map(\.id)).count, 23)
    for preset in GradientPreset.editorPresets + [custom] {
      let style = try XCTUnwrap(CodableBackgroundStyle(from: .gradient(preset)))
      let json = try JSONEncoder().encode(style)
      let decoded = try JSONDecoder().decode(CodableBackgroundStyle.self, from: json)
      XCTAssertEqual(decoded.toBackgroundStyle(), .gradient(preset))
    }
    XCTAssertEqual(GradientPreset(rawValue: "pinkOrange"), .pinkOrange)
    for invalid in ["", "unknown", "linear:20:00:FFF", "linear:-1:AAAAAA:000000", "linear:180:GAA000:010101"] {
      XCTAssertNil(GradientPreset(rawValue: invalid))
    }
  }

  func testCustomGradientDirectionIsPreservedInBitmapExport() throws {
    let source = try XCTUnwrap(TestImageFactory.solidColor(width: 20, height: 20))
    let image = NSImage(cgImage: source, size: NSSize(width: 20, height: 20))
    let preset = try XCTUnwrap(GradientPreset(rawValue: "linear:180:FF0000:0000FF"))
    let effects = AnnotationCanvasEffects(backgroundStyle: .gradient(preset), padding: 20, shadowIntensity: 0)
    let rendered = try XCTUnwrap(AnnotateExporter.renderCanvasEffects(sourceImage: image, effects: effects))
    let bitmap = NSBitmapImageRep(cgImage: try XCTUnwrap(AnnotateExporter.bestCGImage(from: rendered)))
    let top = try XCTUnwrap(bitmap.colorAt(x: 2, y: 1)?.usingColorSpace(.sRGB))
    let bottom = try XCTUnwrap(bitmap.colorAt(x: 2, y: bitmap.pixelsHigh - 2)?.usingColorSpace(.sRGB))
    XCTAssertGreaterThan(top.redComponent, 0.9)
    XCTAssertGreaterThan(bottom.blueComponent, 0.9)
  }

  func testSingleRowLeavesRoomForMoreAndInspector() {
    let slot = ControlMetrics.toolbarButton + AnnotateToolbarCollapseLayout.itemSpacing
    let compactInspector = EditorToolStripLayout.propertyWidth
    let fullInspector = 3 * compactInspector + 2 * AnnotateToolbarCollapseLayout.itemSpacing
    let fixed = EditorToolStripLayout.groupSpacing + ControlMetrics.toolbarButton
    for width in stride(from: CGFloat(120), through: 900, by: 1) {
      let layout = EditorToolStripLayout(width: width)
      let inspector = layout.compact ? compactInspector : fullInspector
      let used = CGFloat(layout.capacity) * slot + inspector + fixed
      XCTAssertGreaterThanOrEqual(layout.capacity, 1)
      XCTAssertLessThanOrEqual(used, width)
      XCTAssertGreaterThan(used + slot, width)
    }
    XCTAssertTrue(EditorToolStripLayout(width: 240).compact)
    XCTAssertFalse(EditorToolStripLayout(width: 620).compact)
    XCTAssertGreaterThanOrEqual(EditorToolStripLayout(width: 780).capacity, EditorToolOrder.all.count)
  }

  func testToolbarUsesInstalledSymbols() {
    for tool in EditorToolOrder.all {
      if case let .tool(type) = tool {
        XCTAssertEqual(tool.editorIcon, type.icon)
      }
      XCTAssertNotNil(NSImage(systemSymbolName: tool.editorIcon, accessibilityDescription: nil), tool.editorIcon)
    }
  }
}
