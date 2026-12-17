//
//  ScreenMemoryPreferences.swift
//  Snapzy
//
//  Typed UserDefaults accessors and option enums for Screen Memory customization.
//

import Foundation

nonisolated enum ScreenMemoryDefaultCaptureMode: String, CaseIterable, Identifiable, Sendable {
  case rememberLast
  case image
  case text

  var id: String { rawValue }
}

nonisolated enum ScreenMemoryModePillSide: String, CaseIterable, Identifiable, Sendable {
  case left
  case right

  var id: String { rawValue }
}

nonisolated enum ScreenMemoryPreferences {
  static let defaultOpacityValue: Double = 1.0
  static let defaultLockHoverDimOpacityValue: Double = 0.20
  static let minLockHoverDimOpacity: Double = 0.05
  static let maxLockHoverDimOpacity: Double = 0.50
  static let defaultMaxLibraryImagesValue: Int = 40
  static let maxLibraryImageOptions: [Int] = [20, 40, 80, 150]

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
      return lastUsed
    case .image:
      return .image
    case .text:
      return .text
    }
  }

  static func modePillSide(userDefaults: UserDefaults = .standard) -> ScreenMemoryModePillSide {
    guard let raw = userDefaults.string(forKey: PreferencesKeys.screenMemoryModePillSide),
          let value = ScreenMemoryModePillSide(rawValue: raw) else {
      return .left
    }
    return value
  }

  static func playSoundsEnabled(userDefaults: UserDefaults = .standard) -> Bool {
    userDefaults.object(forKey: PreferencesKeys.screenMemoryPlaySounds) as? Bool ?? true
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

  static func lockHoverDimOpacity(userDefaults: UserDefaults = .standard) -> Double {
    guard let stored = userDefaults.object(forKey: PreferencesKeys.screenMemoryLockHoverDimOpacity) as? Double,
          stored.isFinite else {
      return defaultLockHoverDimOpacityValue
    }
    return min(max(stored, minLockHoverDimOpacity), maxLockHoverDimOpacity)
  }

  static func twoFingerThrowEnabled(userDefaults: UserDefaults = .standard) -> Bool {
    userDefaults.object(forKey: PreferencesKeys.screenMemoryTwoFingerThrowEnabled) as? Bool ?? true
  }

  static func shakeToDismissEnabled(userDefaults: UserDefaults = .standard) -> Bool {
    userDefaults.object(forKey: PreferencesKeys.screenMemoryShakeToDismissEnabled) as? Bool ?? true
  }

  static func pinchToResizeEnabled(userDefaults: UserDefaults = .standard) -> Bool {
    userDefaults.object(forKey: PreferencesKeys.screenMemoryPinchToResizeEnabled) as? Bool ?? true
  }

  static func inlineCalculatorEnabled(userDefaults: UserDefaults = .standard) -> Bool {
    userDefaults.object(forKey: PreferencesKeys.screenMemoryInlineCalculatorEnabled) as? Bool ?? true
  }

  static func maxLibraryImages(userDefaults: UserDefaults = .standard) -> Int {
    guard let stored = userDefaults.object(forKey: PreferencesKeys.screenMemoryMaxLibraryImages) as? Int else {
      return defaultMaxLibraryImagesValue
    }
    return min(max(stored, 10), 500)
  }
}
