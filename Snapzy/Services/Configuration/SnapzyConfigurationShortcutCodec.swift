//
//  SnapzyConfigurationShortcutCodec.swift
//  Snapzy
//
//  Friendly TOML shortcut key/modifier conversion.
//

import Carbon.HIToolbox
import Foundation

enum SnapzyConfigurationShortcutCodec {
  private static let keyCodePrefix = "KEYCODE:"

  /// The key's label, or `keycode:<n>` when the label would not import as the same key
  /// (keypad keys share labels with the main keyboard; some keys have no label).
  static func exportKey(_ config: ShortcutConfig) -> String {
    let label = ShortcutConfig.keyCodeToString(config.keyCode)
    return keyCode(for: label) == config.keyCode ? label : "\(keyCodePrefix.lowercased())\(config.keyCode)"
  }

  static func exportModifiers(_ config: ShortcutConfig) -> [String] {
    var values: [String] = []
    if config.modifiers & UInt32(cmdKey) != 0 { values.append("command") }
    if config.modifiers & UInt32(shiftKey) != 0 { values.append("shift") }
    if config.modifiers & UInt32(optionKey) != 0 { values.append("option") }
    if config.modifiers & UInt32(controlKey) != 0 { values.append("control") }
    if config.modifiers & ShortcutConfig.functionCarbonModifier != 0 { values.append("fn") }
    return values
  }

  static func shortcut(key: String, modifiers: [String], requireModifier: Bool) -> ShortcutConfig? {
    guard let keyCode = keyCode(for: key) else { return nil }
    guard let carbonModifiers = self.carbonModifiers(from: modifiers) else { return nil }
    guard !requireModifier || carbonModifiers != 0 else { return nil }
    return ShortcutConfig(keyCode: keyCode, modifiers: carbonModifiers)
  }

  static func overlayShortcut(key: String, modifiers: [String]) -> CaptureOverlayShortcut? {
    guard let keyCode = keyCode(for: key) else { return nil }
    guard let carbonModifiers = carbonModifiers(from: modifiers) else { return nil }
    return CaptureOverlayShortcut(keyCode: keyCode, modifiers: carbonModifiers)
  }

  private static func carbonModifiers(from modifiers: [String]) -> UInt32? {
    var carbonModifiers: UInt32 = 0
    for modifier in modifiers.map({ $0.lowercased() }) {
      switch modifier {
      case "command", "cmd":
        carbonModifiers |= UInt32(cmdKey)
      case "shift":
        carbonModifiers |= UInt32(shiftKey)
      case "option", "alt":
        carbonModifiers |= UInt32(optionKey)
      case "control", "ctrl":
        carbonModifiers |= UInt32(controlKey)
      case "fn", "function":
        carbonModifiers |= ShortcutConfig.functionCarbonModifier
      default:
        return nil
      }
    }
    return carbonModifiers
  }

  private static func keyCode(for key: String) -> UInt32? {
    let name = key.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
    if name.hasPrefix(keyCodePrefix) {
      return UInt16(name.dropFirst(keyCodePrefix.count)).map(UInt32.init)
    }
    switch name {
    case "0": return UInt32(kVK_ANSI_0)
    case "1": return UInt32(kVK_ANSI_1)
    case "2": return UInt32(kVK_ANSI_2)
    case "3": return UInt32(kVK_ANSI_3)
    case "4": return UInt32(kVK_ANSI_4)
    case "5": return UInt32(kVK_ANSI_5)
    case "6": return UInt32(kVK_ANSI_6)
    case "7": return UInt32(kVK_ANSI_7)
    case "8": return UInt32(kVK_ANSI_8)
    case "9": return UInt32(kVK_ANSI_9)
    case "A": return UInt32(kVK_ANSI_A)
    case "B": return UInt32(kVK_ANSI_B)
    case "C": return UInt32(kVK_ANSI_C)
    case "D": return UInt32(kVK_ANSI_D)
    case "E": return UInt32(kVK_ANSI_E)
    case "F": return UInt32(kVK_ANSI_F)
    case "G": return UInt32(kVK_ANSI_G)
    case "H": return UInt32(kVK_ANSI_H)
    case "I": return UInt32(kVK_ANSI_I)
    case "J": return UInt32(kVK_ANSI_J)
    case "K": return UInt32(kVK_ANSI_K)
    case "L": return UInt32(kVK_ANSI_L)
    case "M": return UInt32(kVK_ANSI_M)
    case "N": return UInt32(kVK_ANSI_N)
    case "O": return UInt32(kVK_ANSI_O)
    case "P": return UInt32(kVK_ANSI_P)
    case "Q": return UInt32(kVK_ANSI_Q)
    case "R": return UInt32(kVK_ANSI_R)
    case "S": return UInt32(kVK_ANSI_S)
    case "T": return UInt32(kVK_ANSI_T)
    case "U": return UInt32(kVK_ANSI_U)
    case "V": return UInt32(kVK_ANSI_V)
    case "W": return UInt32(kVK_ANSI_W)
    case "X": return UInt32(kVK_ANSI_X)
    case "Y": return UInt32(kVK_ANSI_Y)
    case "Z": return UInt32(kVK_ANSI_Z)
    case "F1": return UInt32(kVK_F1)
    case "F2": return UInt32(kVK_F2)
    case "F3": return UInt32(kVK_F3)
    case "F4": return UInt32(kVK_F4)
    case "F5": return UInt32(kVK_F5)
    case "F6": return UInt32(kVK_F6)
    case "F7": return UInt32(kVK_F7)
    case "F8": return UInt32(kVK_F8)
    case "F9": return UInt32(kVK_F9)
    case "F10": return UInt32(kVK_F10)
    case "F11": return UInt32(kVK_F11)
    case "F12": return UInt32(kVK_F12)
    case "F13": return UInt32(kVK_F13)
    case "F14": return UInt32(kVK_F14)
    case "F15": return UInt32(kVK_F15)
    case "F16": return UInt32(kVK_F16)
    case "F17": return UInt32(kVK_F17)
    case "F18": return UInt32(kVK_F18)
    case "F19": return UInt32(kVK_F19)
    case "F20": return UInt32(kVK_F20)
    case "SPACE": return UInt32(kVK_Space)
    // Named keys. Both the exported symbol and a readable word are accepted so a
    // hand-written config stays legible and export/import still round-trips.
    case "⌫", "DELETE", "BACKSPACE": return UInt32(kVK_Delete)
    case "↩", "RETURN", "ENTER": return UInt32(kVK_Return)
    case "⎋", "ESC", "ESCAPE": return UInt32(kVK_Escape)
    case "⇥", "TAB": return UInt32(kVK_Tab)
    case "←", "LEFT": return UInt32(kVK_LeftArrow)
    case "→", "RIGHT": return UInt32(kVK_RightArrow)
    case "↑", "UP": return UInt32(kVK_UpArrow)
    case "↓", "DOWN": return UInt32(kVK_DownArrow)
    case "⌦": return UInt32(kVK_ForwardDelete)
    case "↖", "HOME": return UInt32(kVK_Home)
    case "↘", "END": return UInt32(kVK_End)
    case "⇞", "PAGEUP": return UInt32(kVK_PageUp)
    case "⇟", "PAGEDOWN": return UInt32(kVK_PageDown)
    case ";": return UInt32(kVK_ANSI_Semicolon)
    case "'": return UInt32(kVK_ANSI_Quote)
    case ",": return UInt32(kVK_ANSI_Comma)
    case ".": return UInt32(kVK_ANSI_Period)
    case "/": return UInt32(kVK_ANSI_Slash)
    case "\\": return UInt32(kVK_ANSI_Backslash)
    case "[": return UInt32(kVK_ANSI_LeftBracket)
    case "]": return UInt32(kVK_ANSI_RightBracket)
    case "-": return UInt32(kVK_ANSI_Minus)
    case "=": return UInt32(kVK_ANSI_Equal)
    case "`": return UInt32(kVK_ANSI_Grave)
    default: return nil
    }
  }
}
