//
//  MemoryCard.swift
//  Snapzy
//
//  In-memory data model for floating OCR text cards.
//

import CoreGraphics
import Foundation
import SwiftUI

nonisolated enum MemoryCaptureMode: String, Codable, Equatable, CaseIterable, Sendable {
  case image
  case text
}

nonisolated enum MemoryCardPalette: String, Codable, Equatable, CaseIterable, Sendable {
  case glass
  case paper
  case mint
  case amber
  case sky
  case coral

  var isSolidSurface: Bool {
    self != .glass
  }
}

@MainActor
extension MemoryCardPalette {
  var backgroundColor: Color {
    switch self {
    case .glass:
      .clear
    case .paper:
      Color(red: 0.985, green: 0.985, blue: 0.988)
    case .mint:
      Color(red: 0.275, green: 0.815, blue: 0.545)
    case .amber:
      Color(red: 0.992, green: 0.882, blue: 0.455)
    case .sky:
      Color(red: 0.440, green: 0.775, blue: 0.985)
    case .coral:
      Color(red: 0.985, green: 0.605, blue: 0.565)
    }
  }

  var swatchColor: Color {
    switch self {
    case .glass:
      Color(red: 0.48, green: 0.52, blue: 0.58)
    default:
      backgroundColor
    }
  }

  var inkColor: Color {
    switch self {
    case .glass:
      LiquidGlassTokens.inkPrimary
    case .paper, .mint, .amber, .sky, .coral:
      Color.black.opacity(0.88)
    }
  }

  var mutedInkColor: Color {
    switch self {
    case .glass:
      LiquidGlassTokens.inkBody
    case .paper, .mint, .amber, .sky, .coral:
      Color.black.opacity(0.46)
    }
  }

  var hairlineColor: Color {
    switch self {
    case .glass:
      LiquidGlassTokens.inkFaint
    case .paper:
      Color.black.opacity(0.11)
    case .mint, .amber, .sky, .coral:
      Color.black.opacity(0.14)
    }
  }
}

nonisolated struct MemoryDisplayGeometry: Equatable, Sendable {
  let displayID: UInt32
  let frame: CGRect
  let visibleFrame: CGRect

  init(displayID: UInt32, frame: CGRect, visibleFrame: CGRect? = nil) {
    self.displayID = displayID
    self.frame = frame
    self.visibleFrame = visibleFrame ?? frame
  }

  static func clampFrame(_ frame: CGRect, inside bounds: CGRect) -> CGRect {
    let clampedWidth = min(frame.width, bounds.width)
    let clampedHeight = min(frame.height, bounds.height)
    let minX = bounds.minX
    let maxX = max(minX, bounds.maxX - clampedWidth)
    let minY = bounds.minY
    let maxY = max(minY, bounds.maxY - clampedHeight)
    return CGRect(
      x: min(max(frame.minX, minX), maxX),
      y: min(max(frame.minY, minY), maxY),
      width: clampedWidth,
      height: clampedHeight
    )
  }
}

nonisolated struct MemoryTextDocument: Equatable, Sendable {
  var text: String
  var isOCRLoading: Bool
  var translatedPreview: String?

  init(text: String = "", isOCRLoading: Bool = false, translatedPreview: String? = nil) {
    self.text = text
    self.isOCRLoading = isOCRLoading
    self.translatedPreview = translatedPreview
  }

  static let empty = MemoryTextDocument()
}

nonisolated struct MemoryCard: Identifiable, Equatable, Sendable {
  static let minOpacity: Double = 0.35
  static let maxOpacity: Double = 1.0
  static let minSize = CGSize(width: 240, height: 140)

  let id: UUID
  var displayID: UInt32
  var frame: CGRect
  var document: MemoryTextDocument
  var palette: MemoryCardPalette
  var opacity: Double {
    didSet {
      let clamped = min(max(opacity, Self.minOpacity), Self.maxOpacity)
      if opacity != clamped {
        opacity = clamped
      }
    }
  }

  init(
    id: UUID = UUID(),
    displayID: UInt32,
    frame: CGRect,
    document: MemoryTextDocument = .empty,
    palette: MemoryCardPalette = .mint,
    opacity: Double = 1.0
  ) {
    self.id = id
    self.displayID = displayID
    self.frame = frame
    self.document = document
    self.palette = palette
    self.opacity = min(max(opacity, Self.minOpacity), Self.maxOpacity)
  }
}
