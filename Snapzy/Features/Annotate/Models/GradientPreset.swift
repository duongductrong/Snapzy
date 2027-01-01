//
//  GradientPreset.swift
//  Snapzy
//

import SwiftUI

/// Existing project files store gradient IDs as strings. A user gradient carries its two
/// sRGB stops and direction in that same field, so a saved style is independent of the gallery.
nonisolated struct GradientPreset: RawRepresentable, Identifiable, Hashable, CaseIterable, Sendable {
  let rawValue: String
  let colors: [Color]
  let angle: Int?
  private let lights: [Highlight]

  var id: String { rawValue }

  // The original set is also used by the video editor and the automation API.
  static let pinkOrange = GradientPreset("pinkOrange", [.pink, .orange])
  static let bluePurple = GradientPreset("bluePurple", [.blue, .purple])
  static let greenBlue = GradientPreset("greenBlue", [.green, .blue])
  static let orangeRed = GradientPreset("orangeRed", [.orange, .red])
  static let purplePink = GradientPreset("purplePink", [.purple, .pink])
  static let blueGreen = GradientPreset("blueGreen", [.blue, .green])
  static let yellowOrange = GradientPreset("yellowOrange", [.yellow, .orange])
  static let cyanBlue = GradientPreset("cyanBlue", [.cyan, .blue])

  static let allCases: [GradientPreset] = [
    .pinkOrange, .bluePurple, .greenBlue, .orangeRed, .purplePink, .blueGreen, .yellowOrange, .cyanBlue,
  ]

  static let editorPresets: [GradientPreset] = [
    blend("rose-dusk", 162, 0x21044D, 0xFD5D9B, 0xFF774F, 0xA76FFA, .bottomLeft, .bottomRight),
    blend("violet-bay", 197, 0x191772, 0x356FF8, 0xBCF7FF, 0xD493FF, .bottomLeft, .bottomLeft),
    blend("blue-hour", 232, 0x060334, 0x053599, 0x3BC9FD, 0x048BD6, .bottomRight, .bottomRight),
    blend("lagoon", 267, 0x1B5252, 0x3BC7A8, 0xAFFFC6, 0x3CE6FA, .topLeft, .bottomLeft),
    blend("nectar", 302, 0xD50A62, 0xFF506B, 0xFFF17F, 0xFF8B4A, .bottomLeft, .topRight),
    blend("nebula", 337, 0x190049, 0xB140DB, 0xFFE8AD, 0x149EFF, .bottomLeft, .bottomRight),
    blend("pearl", 12, 0x9BAEB2, 0xDBDCDC, 0xF9BECC, 0xFFEDE2, .bottomLeft, .bottomLeft),
    blend("daybreak", 47, 0x3C51A7, 0x8CA9F0, 0xFFF09C, 0xEFABEA, .bottomRight, .bottomRight),
    blend("breeze", 82, 0x266ED1, 0x71DAFF, 0x6553FB, 0xB3FFF1, .topLeft, .bottomLeft),
    blend("midnight", 117, 0x06041B, 0x1D0377, 0x3884FC, 0x813EF3, .bottomLeft, .topRight),
    blend("salt-lake", 152, 0x143154, 0x5699CF, 0xFFE9CA, 0xFFC583, .bottomLeft, .bottomRight),
    blend("orchid", 187, 0x3E1BA6, 0xFF9CDA, 0xFFDDCE, 0x9ABFEE, .bottomLeft, .bottomLeft),
    blend("flame", 222, 0x510036, 0xE51339, 0xFFC220, 0xFF6C40, .bottomRight, .bottomRight),
    blend("sundown", 257, 0x122875, 0xC04BB0, 0xFFBB76, 0xEA3352, .topLeft, .bottomLeft),
    blend("tide", 292, 0x006C95, 0x42ABBA, 0xFFFAB2, 0x94F8EA, .bottomLeft, .topRight),
  ] + allCases

  private init(_ id: String, _ colors: [Color], angle: Int? = nil, lights: [Highlight] = []) {
    rawValue = id
    self.colors = colors
    self.angle = angle
    self.lights = lights
  }

  init?(rawValue: String) {
    if let preset = Self.editorPresets.first(where: { $0.rawValue == rawValue }) {
      self = preset
      return
    }
    let parts = rawValue.split(separator: ":", omittingEmptySubsequences: false)
    guard parts.count == 4, parts[0] == "linear",
          let angle = Int(parts[1]), (0 ... 359).contains(angle),
          parts[2].count == 6, parts[3].count == 6,
          let from = UInt32(parts[2], radix: 16), let to = UInt32(parts[3], radix: 16) else { return nil }
    self.init(from: from, to: to, angle: angle)
  }

  init?(from: Color, to: Color, angle: Int) {
    guard let first = Self.rgb(from), let last = Self.rgb(to) else { return nil }
    self.init(from: first, to: last, angle: angle)
  }

  private init(from: UInt32, to: UInt32, angle: Int) {
    let degrees = (angle % 360 + 360) % 360
    let id = String(format: "linear:%d:%06X:%06X", degrees, from, to)
    self.init(id, [Color(editorRGB: from), Color(editorRGB: to)], angle: degrees)
  }

  private static func rgb(_ color: Color) -> UInt32? {
    guard let value = RGBAColor(color: color) else { return nil }
    return [value.red, value.green, value.blue].reduce(UInt32(0)) {
      $0 << 8 | UInt32(($1 * 255).rounded())
    }
  }

  private struct Highlight: Hashable, Sendable {
    let color: Color
    let corner: Corner
    enum Corner: Sendable {
      case bottomLeft, bottomRight, topLeft, topRight

      var center: CGPoint {
        switch self {
        case .bottomLeft: CGPoint(x: 0.12, y: 0.91)
        case .bottomRight: CGPoint(x: 0.80, y: 0.91)
        case .topLeft: CGPoint(x: 0.10, y: 0.03)
        case .topRight: CGPoint(x: 0.76, y: 0.17)
        }
      }
    }
  }

  private static func blend(
    _ id: String, _ angle: Int, _ from: UInt32, _ to: UInt32, _ first: UInt32, _ second: UInt32,
    _ a: Highlight.Corner, _ b: Highlight.Corner
  ) -> GradientPreset {
    GradientPreset(id, [Color(editorRGB: from), Color(editorRGB: to)], angle: angle, lights: [
      Highlight(color: Color(editorRGB: first), corner: a),
      Highlight(color: Color(editorRGB: second), corner: b),
    ])
  }

  @MainActor @ViewBuilder
  var background: some View {
    if angle == nil {
      LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing)
    } else {
      Canvas { graphics, size in
        graphics.withCGContext { draw(in: $0, size: size, flipped: true) }
      }
    }
  }

  /// Share geometry across the picker, the live image and the AppKit bitmap export. Angles
  /// start at twelve o'clock and increase clockwise. AppKit bitmap coordinates start at the bottom.
  func draw(in context: CGContext, size: CGSize, flipped: Bool = false) {
    guard size.width > 0, size.height > 0 else { return }
    context.saveGState()
    defer { context.restoreGState() }
    let space = CGColorSpaceCreateDeviceRGB()
    let stops = colors.map { NSColor($0).cgColor }
    guard let gradient = CGGradient(colorsSpace: space, colors: stops as CFArray, locations: nil) else { return }
    guard let angle else {
      context.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: size.width, y: size.height), options: [])
      return
    }

    if !flipped {
      context.translateBy(x: 0, y: size.height)
      context.scaleBy(x: 1, y: -1)
    }
    let radians = CGFloat(angle) * .pi / 180
    let dx = sin(radians), dy = -cos(radians)
    let radius = (size.width * abs(dx) + size.height * abs(dy)) / 2
    func point(_ t: CGFloat) -> CGPoint {
      CGPoint(x: size.width / 2 + dx * radius * t, y: size.height / 2 + dy * radius * t)
    }
    context.drawLinearGradient(
      gradient, start: point(-1), end: point(lights.isEmpty ? 1 : 0.4),
      options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]
    )
    context.scaleBy(x: size.width, y: size.height)
    for light in lights {
      let center = light.corner.center
      let color = NSColor(light.color)
      let stops = [color.cgColor, color.withAlphaComponent(0).cgColor]
      if let glow = CGGradient(colorsSpace: space, colors: stops as CFArray, locations: nil) {
        context.drawRadialGradient(
          glow, startCenter: center, startRadius: 0, endCenter: center, endRadius: 0.80, options: []
        )
      }
    }
  }
}

extension Color {
  nonisolated init(editorRGB rgb: UInt32) {
    self.init(
      .sRGB, red: Double((rgb >> 16) & 255) / 255, green: Double((rgb >> 8) & 255) / 255,
      blue: Double(rgb & 255) / 255
    )
  }
}
