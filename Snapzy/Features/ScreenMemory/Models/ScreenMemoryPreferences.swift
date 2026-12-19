//
//  ScreenMemoryPreferences.swift
//  Snapzy
//
//  Minimal UserDefaults accessors for Screen Memory floating OCR text cards.
//

import Foundation

nonisolated enum ScreenMemoryDefaultCaptureMode: String, CaseIterable, Identifiable, Sendable {
  case rememberLast
  case image
  case text

  var id: String {
    rawValue
  }
}

nonisolated enum ScreenMemoryModePillSide: String, CaseIterable, Identifiable, Sendable {
  case left
  case right

  var id: String {
    rawValue
  }
}

nonisolated enum ScreenMemoryPreferences {
  static let defaultOpacityValue: Double = 1.0

  static func defaultCaptureMode(userDefaults: UserDefaults = .standard) -> ScreenMemoryDefaultCaptureMode {
    guard let raw = userDefaults.string(forKey: PreferencesKeys.screenMemoryDefaultCaptureMode),
          let value = ScreenMemoryDefaultCaptureMode(rawValue: raw) else {
      return .rememberLast
    }
    return value
  }

  static func resolveInitialCaptureMode(
    lastUsed: MemoryCaptureMode,
    userDefaults: UserDefaults = .standard
  ) -> MemoryCaptureMode {
    switch defaultCaptureMode(userDefaults: userDefaults) {
    case .rememberLast:
      lastUsed
    case .image:
      .image
    case .text:
      .text
    }
  }

  static func modePillSide(userDefaults: UserDefaults = .standard) -> ScreenMemoryModePillSide {
    guard let raw = userDefaults.string(forKey: PreferencesKeys.screenMemoryModePillSide),
          let value = ScreenMemoryModePillSide(rawValue: raw) else {
      return .left
    }
    return value
  }

  static func defaultPalette(userDefaults: UserDefaults = .standard) -> MemoryCardPalette {
    guard let raw = userDefaults.string(forKey: PreferencesKeys.screenMemoryDefaultPalette),
          let value = MemoryCardPalette(rawValue: raw) else {
      return .mint
    }
    return value
  }

  static func defaultOpacity(userDefaults: UserDefaults = .standard) -> Double {
    guard let stored = userDefaults.object(forKey: PreferencesKeys.screenMemoryDefaultOpacity) as? Double,
          stored.isFinite else {
      return defaultOpacityValue
    }
    return min(max(stored, MemoryCard.minOpacity), MemoryCard.maxOpacity)
  }
}
