//
//  MemorySound.swift
//  Snapzy
//
//  Pre-cached non-blocking sound and subtle haptic cues for Screen Memory
//  interactions, gated by Snapzy's Play Sounds and Reduce Motion preferences.
//

import AppKit

@MainActor
enum MemorySound: Sendable {
  case modeSwitch
  case capturePop
  case throwWhoosh
  case dockSettle
  case popOut
  case checkToggle
  case shakeDrop

  private static var cachedSounds: [String: NSSound] = [:]

  private static func sound(named name: String) -> NSSound? {
    if let existing = cachedSounds[name] {
      return existing
    }
    if let loaded = NSSound(named: name) {
      cachedSounds[name] = loaded
      return loaded
    }
    return nil
  }

  func play(reduceMotion: Bool = false) {
    guard !reduceMotion else { return }
    let globalEnabled = UserDefaults.standard.object(forKey: PreferencesKeys.playSounds) as? Bool ?? true
    guard globalEnabled, ScreenMemoryPreferences.playSoundsEnabled() else { return }

    guard let copy = Self.sound(named: soundName)?.copy() as? NSSound else { return }
    copy.volume = volume
    copy.play()
  }

  static func hapticAlignment() {
    guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
    guard ScreenMemoryPreferences.playSoundsEnabled() else { return }
    NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
  }

  private var soundName: String {
    switch self {
    case .modeSwitch, .dockSettle, .checkToggle:
      return "Tink"
    case .capturePop, .popOut:
      return "Pop"
    case .throwWhoosh:
      return "Blow"
    case .shakeDrop:
      return "Funk"
    }
  }

  private var volume: Float {
    switch self {
    case .modeSwitch: return 0.22
    case .capturePop: return 0.36
    case .throwWhoosh: return 0.30
    case .dockSettle: return 0.20
    case .popOut: return 0.34
    case .checkToggle: return 0.28
    case .shakeDrop: return 0.32
    }
  }
}
