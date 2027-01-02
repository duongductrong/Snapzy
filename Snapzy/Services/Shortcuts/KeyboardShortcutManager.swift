//
//  KeyboardShortcutManager.swift
//  Snapzy
//
//  Manages global keyboard shortcuts for screen capture
//

import AppKit
import Carbon.HIToolbox
import Combine

/// Represents a keyboard shortcut configuration
struct ShortcutConfig: Equatable, Codable {
  let keyCode: UInt32
  let modifiers: UInt32

  /// Custom bit used to store the Fn modifier flag.
  /// Carbon does not provide a native Fn constant, so we use an otherwise-unused bit internally.
  static let functionCarbonModifier: UInt32 = 0x2000

  /// Memberwise initializer
  init(keyCode: UInt32, modifiers: UInt32) {
    self.keyCode = keyCode
    self.modifiers = modifiers
  }

  /// Cmd + Shift + 3
  static let defaultFullscreen = ShortcutConfig(
    keyCode: UInt32(kVK_ANSI_3),
    modifiers: UInt32(cmdKey | shiftKey)
  )

  /// Cmd + Shift + 4
  static let defaultArea = ShortcutConfig(
    keyCode: UInt32(kVK_ANSI_4),
    modifiers: UInt32(cmdKey | shiftKey)
  )

  /// Ctrl + Cmd + Shift + 4
  static let defaultRepeatArea = ShortcutConfig(
    keyCode: UInt32(kVK_ANSI_4),
    modifiers: UInt32(controlKey | cmdKey | shiftKey)
  )

  /// Cmd + Shift + 7
  static let defaultAreaAnnotate = ShortcutConfig(
    keyCode: UInt32(kVK_ANSI_7),
    modifiers: UInt32(cmdKey | shiftKey)
  )

  /// Cmd + Shift + 5
  static let defaultRecording = ShortcutConfig(
    keyCode: UInt32(kVK_ANSI_5),
    modifiers: UInt32(cmdKey | shiftKey)
  )

  /// Cmd + Shift + Space — suggested value only; the shortcut ships unbound (cleared) by default.
  static let defaultPauseResumeRecording = ShortcutConfig(
    keyCode: UInt32(kVK_Space),
    modifiers: UInt32(cmdKey | shiftKey)
  )

  /// Cmd + Shift + 6
  static let defaultScrollingCapture = ShortcutConfig(
    keyCode: UInt32(kVK_ANSI_6),
    modifiers: UInt32(cmdKey | shiftKey)
  )

  /// Cmd + Shift + 2
  static let defaultOCR = ShortcutConfig(
    keyCode: UInt32(kVK_ANSI_2),
    modifiers: UInt32(cmdKey | shiftKey)
  )

  /// Option + Shift + 4
  static let defaultSmartElement = ShortcutConfig(
    keyCode: UInt32(kVK_ANSI_4),
    modifiers: UInt32(optionKey | shiftKey)
  )

  /// Option + Shift + A (All-in-One Capture): "A" for All-in-One, in the ⌥⇧ capture family.
  static let defaultAllInOne = ShortcutConfig(
    keyCode: UInt32(kVK_ANSI_A),
    modifiers: UInt32(optionKey | shiftKey)
  )

  /// Option + Shift + S (Screen Memory): "S" for Screen Memory, in the ⌥⇧ capture family.
  static let defaultScreenMemory = ShortcutConfig(
    keyCode: UInt32(kVK_ANSI_S),
    modifiers: UInt32(optionKey | shiftKey)
  )

  /// Option + Shift + 2 (Snip to Translate): pairs with OCR's ⇧⌘2 in the ⌥⇧ tool family.
  static let defaultTranslate = ShortcutConfig(
    keyCode: UInt32(kVK_ANSI_2),
    modifiers: UInt32(optionKey | shiftKey)
  )

  /// Option + Shift + M (Measure Screen): sits with Smart Element's ⌥⇧4 as a screen-inspection
  /// tool and avoids the system's ⌥⌘ bindings (⌥⌘M minimizes all windows).
  static let defaultMeasureScreen = ShortcutConfig(
    keyCode: UInt32(kVK_ANSI_M),
    modifiers: UInt32(optionKey | shiftKey)
  )

  /// Cmd + Shift + 1
  static let defaultObjectCutout = ShortcutConfig(
    keyCode: UInt32(kVK_ANSI_1),
    modifiers: UInt32(cmdKey | shiftKey)
  )

  /// Cmd + Shift + 9
  static let defaultActiveWindowCapture = ShortcutConfig(
    keyCode: UInt32(kVK_ANSI_9),
    modifiers: UInt32(cmdKey | shiftKey)
  )

  /// Cmd + Shift + A
  static let defaultAnnotate = ShortcutConfig(
    keyCode: UInt32(kVK_ANSI_A),
    modifiers: UInt32(cmdKey | shiftKey)
  )

  /// Cmd + Shift + E
  static let defaultVideoEditor = ShortcutConfig(
    keyCode: UInt32(kVK_ANSI_E),
    modifiers: UInt32(cmdKey | shiftKey)
  )

  /// Cmd + Shift + L
  static let defaultCloudUploads = ShortcutConfig(
    keyCode: UInt32(kVK_ANSI_L),
    modifiers: UInt32(cmdKey | shiftKey)
  )

  /// Cmd + Shift + K
  static let defaultShortcutList = ShortcutConfig(
    keyCode: UInt32(kVK_ANSI_K),
    modifiers: UInt32(cmdKey | shiftKey)
  )

  /// Cmd + Shift + H
  static let defaultHistory = ShortcutConfig(
    keyCode: UInt32(kVK_ANSI_H),
    modifiers: UInt32(cmdKey | shiftKey)
  )

  var displayString: String {
    var parts: [String] = []

    if modifiers & UInt32(cmdKey) != 0 { parts.append("⌘") }
    if modifiers & UInt32(shiftKey) != 0 { parts.append("⇧") }
    if modifiers & UInt32(optionKey) != 0 { parts.append("⌥") }
    if modifiers & UInt32(controlKey) != 0 { parts.append("⌃") }
    if modifiers & Self.functionCarbonModifier != 0 { parts.append("fn") }

    let keyChar = Self.keyCodeToDisplayString(keyCode)

    parts.append(keyChar)
    return parts.joined(separator: " ")
  }

  /// Individual key parts for keycap-style rendering
  var displayParts: [String] {
    var parts: [String] = []
    if modifiers & UInt32(cmdKey) != 0 { parts.append("⌘") }
    if modifiers & UInt32(shiftKey) != 0 { parts.append("⇧") }
    if modifiers & UInt32(optionKey) != 0 { parts.append("⌥") }
    if modifiers & UInt32(controlKey) != 0 { parts.append("⌃") }
    if modifiers & Self.functionCarbonModifier != 0 { parts.append("fn") }
    parts.append(Self.keyCodeToDisplayString(keyCode))
    return parts
  }

  /// Initialize from NSEvent for shortcut recording
  init?(from event: NSEvent) {
    guard event.type == .keyDown else { return nil }

    // Convert Cocoa modifiers to Carbon modifiers
    var carbonModifiers: UInt32 = 0
    if event.modifierFlags.contains(.command) { carbonModifiers |= UInt32(cmdKey) }
    if event.modifierFlags.contains(.shift) { carbonModifiers |= UInt32(shiftKey) }
    if event.modifierFlags.contains(.option) { carbonModifiers |= UInt32(optionKey) }
    if event.modifierFlags.contains(.control) { carbonModifiers |= UInt32(controlKey) }
    if event.modifierFlags.contains(.function) {
      carbonModifiers |= Self.functionCarbonModifier
    }

    // Require at least one modifier
    guard carbonModifiers != 0 else { return nil }

    self.keyCode = UInt32(event.keyCode)
    self.modifiers = carbonModifiers
  }

  /// Modifier flags that participate in shortcut matching (excludes capsLock, numericPad, etc.).
  private static let matchableEventModifiers: NSEvent.ModifierFlags = [
    .command, .shift, .option, .control, .function,
  ]

  /// Whether a key event exactly matches this shortcut (keyCode + full modifier set, incl. Fn).
  func matches(event: NSEvent) -> Bool {
    guard UInt32(event.keyCode) == keyCode else { return false }
    let flags = event.modifierFlags.intersection(Self.matchableEventModifiers)
    var expected: NSEvent.ModifierFlags = []
    if modifiers & UInt32(cmdKey) != 0 { expected.insert(.command) }
    if modifiers & UInt32(shiftKey) != 0 { expected.insert(.shift) }
    if modifiers & UInt32(optionKey) != 0 { expected.insert(.option) }
    if modifiers & UInt32(controlKey) != 0 { expected.insert(.control) }
    if modifiers & Self.functionCarbonModifier != 0 { expected.insert(.function) }
    return flags == expected
  }

  /// Map key code to display character
  static func keyCodeToString(_ keyCode: UInt32) -> String {
    switch Int(keyCode) {
    case kVK_ANSI_0: return "0"
    case kVK_ANSI_1: return "1"
    case kVK_ANSI_2: return "2"
    case kVK_ANSI_3: return "3"
    case kVK_ANSI_4: return "4"
    case kVK_ANSI_5: return "5"
    case kVK_ANSI_6: return "6"
    case kVK_ANSI_7: return "7"
    case kVK_ANSI_8: return "8"
    case kVK_ANSI_9: return "9"
    case kVK_ANSI_A: return "A"
    case kVK_ANSI_B: return "B"
    case kVK_ANSI_C: return "C"
    case kVK_ANSI_D: return "D"
    case kVK_ANSI_E: return "E"
    case kVK_ANSI_F: return "F"
    case kVK_ANSI_G: return "G"
    case kVK_ANSI_H: return "H"
    case kVK_ANSI_I: return "I"
    case kVK_ANSI_J: return "J"
    case kVK_ANSI_K: return "K"
    case kVK_ANSI_L: return "L"
    case kVK_ANSI_M: return "M"
    case kVK_ANSI_N: return "N"
    case kVK_ANSI_O: return "O"
    case kVK_ANSI_P: return "P"
    case kVK_ANSI_Q: return "Q"
    case kVK_ANSI_R: return "R"
    case kVK_ANSI_S: return "S"
    case kVK_ANSI_T: return "T"
    case kVK_ANSI_U: return "U"
    case kVK_ANSI_V: return "V"
    case kVK_ANSI_W: return "W"
    case kVK_ANSI_X: return "X"
    case kVK_ANSI_Y: return "Y"
    case kVK_ANSI_Z: return "Z"
    case kVK_F1: return "F1"
    case kVK_F2: return "F2"
    case kVK_F3: return "F3"
    case kVK_F4: return "F4"
    case kVK_F5: return "F5"
    case kVK_F6: return "F6"
    case kVK_F7: return "F7"
    case kVK_F8: return "F8"
    case kVK_F9: return "F9"
    case kVK_F10: return "F10"
    case kVK_F11: return "F11"
    case kVK_F12: return "F12"
    case kVK_F13: return "F13"
    case kVK_F14: return "F14"
    case kVK_F15: return "F15"
    case kVK_F16: return "F16"
    case kVK_F17: return "F17"
    case kVK_F18: return "F18"
    case kVK_F19: return "F19"
    case kVK_F20: return "F20"
    case kVK_Space: return "Space"
    case kVK_Return: return "↩"
    case kVK_Tab: return "⇥"
    case kVK_Delete: return "⌫"
    case kVK_Escape: return "⎋"
    case kVK_LeftArrow: return "←"
    case kVK_RightArrow: return "→"
    case kVK_UpArrow: return "↑"
    case kVK_DownArrow: return "↓"
    // Punctuation & symbol keys
    case kVK_ANSI_Semicolon: return ";"
    case kVK_ANSI_Quote: return "'"
    case kVK_ANSI_Comma: return ","
    case kVK_ANSI_Period: return "."
    case kVK_ANSI_Slash: return "/"
    case kVK_ANSI_Backslash: return "\\"
    case kVK_ANSI_LeftBracket: return "["
    case kVK_ANSI_RightBracket: return "]"
    case kVK_ANSI_Minus: return "-"
    case kVK_ANSI_Equal: return "="
    case kVK_ANSI_Grave: return "`"
    // Keypad keys
    case kVK_ANSI_KeypadDecimal: return "."
    case kVK_ANSI_KeypadMultiply: return "*"
    case kVK_ANSI_KeypadPlus: return "+"
    case kVK_ANSI_KeypadDivide: return "/"
    case kVK_ANSI_KeypadMinus: return "-"
    case kVK_ANSI_KeypadEquals: return "="
    case kVK_ANSI_KeypadEnter: return "↩"
    case kVK_ANSI_Keypad0: return "0"
    case kVK_ANSI_Keypad1: return "1"
    case kVK_ANSI_Keypad2: return "2"
    case kVK_ANSI_Keypad3: return "3"
    case kVK_ANSI_Keypad4: return "4"
    case kVK_ANSI_Keypad5: return "5"
    case kVK_ANSI_Keypad6: return "6"
    case kVK_ANSI_Keypad7: return "7"
    case kVK_ANSI_Keypad8: return "8"
    case kVK_ANSI_Keypad9: return "9"
    // Navigation keys
    case kVK_ForwardDelete: return "⌦"
    case kVK_Home: return "↖"
    case kVK_End: return "↘"
    case kVK_PageUp: return "⇞"
    case kVK_PageDown: return "⇟"
    case 0x3F: return "fn"
    default: return "?"
    }
  }

  /// Map key code to the key label users see on their active keyboard layout.
  static func keyCodeToDisplayString(_ keyCode: UInt32) -> String {
    let fallback = keyCodeToString(keyCode)

    if fallback.count != 1, fallback != "?" {
      return fallback
    }

    return currentLayoutPrintableKeyDisplayString(for: keyCode) ?? fallback
  }
}

extension ShortcutConfig {
  var menuKeyEquivalent: String? {
    switch Int(keyCode) {
    case kVK_Space:
      return " "
    case kVK_Return, kVK_ANSI_KeypadEnter:
      return "\r"
    case kVK_Tab:
      return "\t"
    case kVK_Delete:
      return Self.unicodeScalarString(Int(NSDeleteCharacter))
    case kVK_Escape:
      return "\u{1B}"
    case kVK_LeftArrow:
      return Self.unicodeScalarString(Int(NSLeftArrowFunctionKey))
    case kVK_RightArrow:
      return Self.unicodeScalarString(Int(NSRightArrowFunctionKey))
    case kVK_UpArrow:
      return Self.unicodeScalarString(Int(NSUpArrowFunctionKey))
    case kVK_DownArrow:
      return Self.unicodeScalarString(Int(NSDownArrowFunctionKey))
    case kVK_F1:
      return Self.unicodeScalarString(Int(NSF1FunctionKey))
    case kVK_F2:
      return Self.unicodeScalarString(Int(NSF2FunctionKey))
    case kVK_F3:
      return Self.unicodeScalarString(Int(NSF3FunctionKey))
    case kVK_F4:
      return Self.unicodeScalarString(Int(NSF4FunctionKey))
    case kVK_F5:
      return Self.unicodeScalarString(Int(NSF5FunctionKey))
    case kVK_F6:
      return Self.unicodeScalarString(Int(NSF6FunctionKey))
    case kVK_F7:
      return Self.unicodeScalarString(Int(NSF7FunctionKey))
    case kVK_F8:
      return Self.unicodeScalarString(Int(NSF8FunctionKey))
    case kVK_F9:
      return Self.unicodeScalarString(Int(NSF9FunctionKey))
    case kVK_F10:
      return Self.unicodeScalarString(Int(NSF10FunctionKey))
    case kVK_F11:
      return Self.unicodeScalarString(Int(NSF11FunctionKey))
    case kVK_F12:
      return Self.unicodeScalarString(Int(NSF12FunctionKey))
    case kVK_F13:
      return Self.unicodeScalarString(Int(NSF13FunctionKey))
    case kVK_F14:
      return Self.unicodeScalarString(Int(NSF14FunctionKey))
    case kVK_F15:
      return Self.unicodeScalarString(Int(NSF15FunctionKey))
    case kVK_F16:
      return Self.unicodeScalarString(Int(NSF16FunctionKey))
    case kVK_F17:
      return Self.unicodeScalarString(Int(NSF17FunctionKey))
    case kVK_F18:
      return Self.unicodeScalarString(Int(NSF18FunctionKey))
    case kVK_F19:
      return Self.unicodeScalarString(Int(NSF19FunctionKey))
    case kVK_F20:
      return Self.unicodeScalarString(Int(NSF20FunctionKey))
    case kVK_ForwardDelete:
      return Self.unicodeScalarString(Int(NSDeleteFunctionKey))
    case kVK_Home:
      return Self.unicodeScalarString(Int(NSHomeFunctionKey))
    case kVK_End:
      return Self.unicodeScalarString(Int(NSEndFunctionKey))
    case kVK_PageUp:
      return Self.unicodeScalarString(Int(NSPageUpFunctionKey))
    case kVK_PageDown:
      return Self.unicodeScalarString(Int(NSPageDownFunctionKey))
    default:
      return Self.currentLayoutPrintableKeyEquivalent(for: keyCode)
        ?? Self.fallbackPrintableKeyEquivalent(for: keyCode)
    }
  }

  var menuModifierFlags: NSEvent.ModifierFlags {
    var flags: NSEvent.ModifierFlags = []
    if modifiers & UInt32(cmdKey) != 0 { flags.insert(.command) }
    if modifiers & UInt32(shiftKey) != 0 { flags.insert(.shift) }
    if modifiers & UInt32(optionKey) != 0 { flags.insert(.option) }
    if modifiers & UInt32(controlKey) != 0 { flags.insert(.control) }
    return flags
  }

  private static func currentLayoutPrintableKeyEquivalent(for keyCode: UInt32) -> String? {
    resolvePrintableKeyEquivalent(
      from: TISCopyCurrentKeyboardLayoutInputSource().takeRetainedValue(),
      keyCode: keyCode
    ) ?? resolvePrintableKeyEquivalent(
      from: TISCopyCurrentASCIICapableKeyboardLayoutInputSource().takeRetainedValue(),
      keyCode: keyCode
    )
  }

  private static func resolvePrintableKeyEquivalent(
    from inputSource: TISInputSource,
    keyCode: UInt32
  ) -> String? {
    guard let layoutDataPointer = TISGetInputSourceProperty(
      inputSource,
      kTISPropertyUnicodeKeyLayoutData
    ) else { return nil }

    let layoutData = unsafeBitCast(layoutDataPointer, to: CFData.self)
    guard let keyboardLayoutBytes = CFDataGetBytePtr(layoutData) else { return nil }

    var deadKeyState: UInt32 = 0
    let maxLength = 4
    var actualLength = 0
    var unicodeChars = [UniChar](repeating: 0, count: Int(maxLength))

    let status = keyboardLayoutBytes.withMemoryRebound(
      to: UCKeyboardLayout.self,
      capacity: 1
    ) { keyboardLayout in
      UCKeyTranslate(
        keyboardLayout,
        UInt16(keyCode),
        UInt16(kUCKeyActionDisplay),
        0,
        UInt32(LMGetKbdType()),
        OptionBits(kUCKeyTranslateNoDeadKeysMask),
        &deadKeyState,
        maxLength,
        &actualLength,
        &unicodeChars
      )
    }

    guard status == noErr, actualLength > 0 else { return nil }

    let keyEquivalent = String(utf16CodeUnits: unicodeChars, count: Int(actualLength))
      .trimmingCharacters(in: .controlCharacters)
    guard let printable = keyEquivalent.first else { return nil }
    return String(printable).lowercased()
  }

  private static func currentLayoutPrintableKeyDisplayString(for keyCode: UInt32) -> String? {
    guard let keyEquivalent = currentLayoutPrintableKeyEquivalent(for: keyCode),
          let printable = keyEquivalent.first else { return nil }

    let keyLabel = String(printable)
    guard printable.isLetter else { return keyLabel }

    let uppercased = keyLabel.uppercased()
    return uppercased.count == 1 ? uppercased : keyLabel
  }

  private static func fallbackPrintableKeyEquivalent(for keyCode: UInt32) -> String? {
    let display = keyCodeToString(keyCode)
    guard display != "?", display.count == 1 else { return nil }
    return display.lowercased()
  }

  private static func unicodeScalarString(_ codePoint: Int) -> String? {
    guard let scalar = UnicodeScalar(codePoint) else { return nil }
    return String(Character(scalar))
  }
}

enum GlobalShortcutKind: String, CaseIterable, Codable {
  case fullscreen
  case area
  case repeatArea
  case areaAnnotate
  case activeWindow
  case scrollingCapture
  case recording
  case pauseResumeRecording
  case togglePenRecording
  case restartRecording
  case deleteRecording
  case delayedCapture
  case delayedFullscreen
  case annotate
  case videoEditor
  case cloudUploads
  case shortcutList
  case ocr
  case translate
  case smartElement
  case objectCutout
  case history
  case pickColor
  case measureScreen
  case allInOne
  case screenMemory

  var isSystemConflictRelevant: Bool {
    switch self {
    case .fullscreen, .area, .repeatArea, .recording:
      return true
    default:
      return false
    }
  }
}

extension GlobalShortcutKind {
  var displayName: String {
    switch self {
    case .fullscreen:
      return L10n.Actions.captureFullscreen
    case .area:
      return L10n.Actions.captureArea
    case .repeatArea:
      return L10n.Actions.captureRepeatArea
    case .areaAnnotate:
      return L10n.Actions.captureAreaAnnotate
    case .activeWindow:
      return L10n.Actions.captureActiveWindow
    case .scrollingCapture:
      return L10n.Actions.scrollingCapture
    case .recording:
      return L10n.Actions.recordVideo
    case .pauseResumeRecording:
      return L10n.Actions.pauseResumeRecording
    case .togglePenRecording:
      return L10n.Actions.togglePenRecording
    case .restartRecording:
      return L10n.Actions.restartRecording
    case .deleteRecording:
      return L10n.Actions.deleteRecording
    case .delayedCapture:
      return L10n.Actions.captureDelayed
    case .delayedFullscreen:
      return L10n.Actions.captureDelayedFullscreen
    case .annotate:
      return L10n.Actions.openAnnotate
    case .videoEditor:
      return L10n.Actions.openVideoEditor
    case .cloudUploads:
      return L10n.Actions.cloudUploads
    case .shortcutList:
      return L10n.Actions.showShortcutList
    case .ocr:
      return L10n.Actions.captureTextOCR
    case .smartElement:
      return L10n.Actions.captureSmartElement
    case .objectCutout:
      return L10n.Actions.captureSubject
    case .history:
      return L10n.Actions.openHistory
    case .pickColor:
      return L10n.Actions.pickColor
    case .measureScreen:
      return L10n.Actions.measureScreen
    case .translate:
      return L10n.Translate.actionTitle
    case .allInOne:
      return L10n.AllInOne.captureTitle
    case .screenMemory:
      return L10n.ScreenMemory.shortcutTitle
    }
  }
}

/// Shortcut action types
enum ShortcutAction: Equatable {
  case captureFullscreen
  case captureArea
  case captureRepeatArea
  case captureDelayed
  case captureDelayedFullscreen
  case captureAreaAnnotate
  case captureApplication
  case captureActiveWindow
  case captureScrolling
  case captureOCR
  case captureSmartElement
  case captureObjectCutout
  case recordVideo
  case recordApplication
  case pauseResumeRecording
  case togglePenRecording
  case restartRecording
  case deleteRecording
  case openAnnotate
  case openVideoEditor
  case openCloudUploads
  case openShortcutList
  case openHistory
  case pickColor
  case measureScreen
  case captureTranslate
  case allInOne
  case screenMemory
  /// A user automation's keyboard trigger.
  case runAutomation(UUID)
}

/// Protocol for handling shortcut events
protocol KeyboardShortcutDelegate: AnyObject {
  func shortcutTriggered(_ action: ShortcutAction)
}

/// Manager for registering and handling global keyboard shortcuts
@MainActor
final class KeyboardShortcutManager {

  static let shared = KeyboardShortcutManager()

  weak var delegate: KeyboardShortcutDelegate?

  private(set) var fullscreenShortcut: ShortcutConfig
  private(set) var areaShortcut: ShortcutConfig
  private(set) var repeatAreaShortcut: ShortcutConfig
  private(set) var areaAnnotateShortcut: ShortcutConfig
  private(set) var scrollingCaptureShortcut: ShortcutConfig
  private(set) var recordingShortcut: ShortcutConfig
  /// Backing value holds the recommended `defaultPauseResumeRecording` combo even while the shortcut
  /// is unbound. The shortcut ships cleared (in `clearedShortcuts`), so always resolve the effective
  /// binding through `shortcut(for: .pauseResumeRecording)` — which returns nil when cleared — never
  /// this property directly.
  private(set) var pauseResumeRecordingShortcut: ShortcutConfig
  private(set) var annotateShortcut: ShortcutConfig
  private(set) var videoEditorShortcut: ShortcutConfig
  private(set) var cloudUploadsShortcut: ShortcutConfig
  private(set) var shortcutListShortcut: ShortcutConfig
  private(set) var ocrShortcut: ShortcutConfig
  private(set) var smartElementShortcut: ShortcutConfig
  private(set) var objectCutoutShortcut: ShortcutConfig
  private(set) var historyShortcut: ShortcutConfig
  private(set) var activeWindowShortcut: ShortcutConfig
  private(set) var togglePenRecordingShortcut: ShortcutConfig
  private(set) var restartRecordingShortcut: ShortcutConfig
  private(set) var deleteRecordingShortcut: ShortcutConfig
  private(set) var delayedCaptureShortcut: ShortcutConfig
  private(set) var delayedFullscreenShortcut: ShortcutConfig
  private(set) var pickColorShortcut: ShortcutConfig
  private(set) var measureScreenShortcut: ShortcutConfig
  private(set) var translateShortcut: ShortcutConfig
  private(set) var allInOneShortcut: ShortcutConfig
  private(set) var screenMemoryShortcut: ShortcutConfig
  private(set) var isEnabled: Bool = false
  private var disabledShortcuts: Set<GlobalShortcutKind> = []
  private var clearedShortcuts: Set<GlobalShortcutKind> = []
  private var temporarySuspensionCount: Int = 0
  private var cancellables = Set<AnyCancellable>()

  /// Global shortcut kinds that only apply during an active recording session.
  /// They hold their global registration only while a recording session is active
  /// so their key combos stay available to other apps the rest of the time.
  private static let recordingSessionKinds: Set<GlobalShortcutKind> = [
    .pauseResumeRecording,
    .togglePenRecording,
    .restartRecording,
    .deleteRecording,
  ]

  /// Recording-session activity source. Production reads the live recorder;
  /// tests can substitute a stub to exercise session gating deterministically.
  var isRecordingSessionActive: () -> Bool = { ScreenRecordingManager.shared.isActive }

  /// Authoritative session-activity truth for the current observation-driven refresh.
  ///
  /// `@Published` delivers on `willSet`: the sink fires BEFORE the new value is
  /// committed to `ScreenRecordingManager.state`, so re-reading
  /// `ScreenRecordingManager.shared.isActive` from inside the sink observes the
  /// stale pre-transition value (session kinds stayed unregistered during a
  /// recording and registered after it ended — issue #517). The publisher's
  /// emitted value is the committed truth; it is parked here only for the
  /// duration of the refresh it triggered (synchronous, main-actor confined).
  private var sessionActivityOverride: Bool?

  /// Whether a binding for `kind` should hold a global registration right now.
  /// Session-scoped kinds register only while a recording session is active.
  func shouldRegisterNow(for kind: GlobalShortcutKind) -> Bool {
    guard Self.recordingSessionKinds.contains(kind) else { return true }
    if let sessionActivityOverride { return sessionActivityOverride }
    return isRecordingSessionActive()
  }

  private var fullscreenHotkeyRef: EventHotKeyRef?
  private var areaHotkeyRef: EventHotKeyRef?
  private var repeatAreaHotkeyRef: EventHotKeyRef?
  private var areaAnnotateHotkeyRef: EventHotKeyRef?
  private var scrollingCaptureHotkeyRef: EventHotKeyRef?
  private var recordingHotkeyRef: EventHotKeyRef?
  private var pauseResumeRecordingHotkeyRef: EventHotKeyRef?
  private var applicationCaptureHotkeyRef: EventHotKeyRef?
  private var applicationRecordingHotkeyRef: EventHotKeyRef?
  private var annotateHotkeyRef: EventHotKeyRef?
  private var videoEditorHotkeyRef: EventHotKeyRef?
  private var cloudUploadsHotkeyRef: EventHotKeyRef?
  private var shortcutListHotkeyRef: EventHotKeyRef?
  private var ocrHotkeyRef: EventHotKeyRef?
  private var smartElementHotkeyRef: EventHotKeyRef?
  private var objectCutoutHotkeyRef: EventHotKeyRef?
  private var historyHotkeyRef: EventHotKeyRef?
  private var activeWindowHotkeyRef: EventHotKeyRef?
  private var togglePenRecordingHotkeyRef: EventHotKeyRef?
  private var restartRecordingHotkeyRef: EventHotKeyRef?
  private var deleteRecordingHotkeyRef: EventHotKeyRef?
  private var delayedCaptureHotkeyRef: EventHotKeyRef?
  private var delayedFullscreenHotkeyRef: EventHotKeyRef?
  private var pickColorHotkeyRef: EventHotKeyRef?
  private var measureScreenHotkeyRef: EventHotKeyRef?
  private var translateHotkeyRef: EventHotKeyRef?
  private var allInOneHotkeyRef: EventHotKeyRef?
  private var screenMemoryHotkeyRef: EventHotKeyRef?

  /// Automation hotkeys: ids are assigned per registration pass, starting above
  /// the fixed `ZSF*` ids, and mapped back to the automation that owns them.
  private static let automationHotkeySignature = OSType(0x5A53_5700)  // "ZSW\0"
  private static let automationHotkeyBaseID: UInt32 = 1000
  private var automationHotkeyRefs: [EventHotKeyRef] = []
  private var automationIDsByHotkeyID: [UInt32: UUID] = [:]
  /// Each automation keeps its hotkey id for the app's lifetime, so a keypress
  /// dispatched across a re-registration still reaches the same automation.
  private var stableAutomationHotkeyIDs: [UUID: UInt32] = [:]
  private let automationStore: AutomationStore = .shared
  /// `@Published` emits on willSet: the store still holds the previous list while
  /// the observer runs, so the emitted list is parked here for that refresh.
  private var automationsOverride: [Automation]?

  /// Fn-containing bindings can't be expressed via Carbon `RegisterEventHotKey`;
  /// they are dispatched through key event monitors instead.
  private(set) var fnBindings: [(id: UInt32, config: ShortcutConfig)] = []
  /// Quick Access owns this binding while its panel is visible. It survives
  /// refreshes of the global shortcut list.
  var quickAccessFnBinding: (config: ShortcutConfig, action: () -> Void)? {
    didSet { updateFnMonitors() }
  }
  private var fnGlobalMonitor: Any?
  private var fnLocalMonitor: Any?

  // Hotkey IDs
  private let fullscreenHotkeyID = EventHotKeyID(signature: OSType(0x5A53_4631), id: 1)  // "ZSF1"
  private let areaHotkeyID = EventHotKeyID(signature: OSType(0x5A53_4632), id: 2)  // "ZSF2"
  private let scrollingCaptureHotkeyID = EventHotKeyID(signature: OSType(0x5A53_4633), id: 3)  // "ZSF3"
  private let recordingHotkeyID = EventHotKeyID(signature: OSType(0x5A53_4634), id: 4)  // "ZSF4"
  private let annotateHotkeyID = EventHotKeyID(signature: OSType(0x5A53_4635), id: 5)  // "ZSF5"
  private let videoEditorHotkeyID = EventHotKeyID(signature: OSType(0x5A53_4636), id: 6)  // "ZSF6"
  private let ocrHotkeyID = EventHotKeyID(signature: OSType(0x5A53_4637), id: 7)  // "ZSF7"
  private let cloudUploadsHotkeyID = EventHotKeyID(signature: OSType(0x5A53_4638), id: 8)  // "ZSF8"
  private let objectCutoutHotkeyID = EventHotKeyID(signature: OSType(0x5A53_4639), id: 9)  // "ZSF9"
  private let shortcutListHotkeyID = EventHotKeyID(signature: OSType(0x5A53_4641), id: 10)  // "ZSFA"
  private let historyHotkeyID = EventHotKeyID(signature: OSType(0x5A53_4642), id: 11)  // "ZSFB"
  private let applicationCaptureHotkeyID = EventHotKeyID(signature: OSType(0x5A53_4643), id: 12)  // "ZSFC"
  private let applicationRecordingHotkeyID = EventHotKeyID(signature: OSType(0x5A53_4644), id: 13)  // "ZSFD"
  private let areaAnnotateHotkeyID = EventHotKeyID(signature: OSType(0x5A53_4645), id: 14)  // "ZSFE"
  private let activeWindowHotkeyID = EventHotKeyID(signature: OSType(0x5A53_4646), id: 15)  // "ZSFF"
  private let smartElementHotkeyID = EventHotKeyID(signature: OSType(0x5A53_4647), id: 16)  // "ZSFG"
  private let pauseResumeRecordingHotkeyID = EventHotKeyID(signature: OSType(0x5A53_4648), id: 17)  // "ZSFH"
  private let togglePenRecordingHotkeyID = EventHotKeyID(signature: OSType(0x5A53_4649), id: 18)  // "ZSFI"
  private let restartRecordingHotkeyID = EventHotKeyID(signature: OSType(0x5A53_464A), id: 19)    // "ZSFJ"
  private let deleteRecordingHotkeyID = EventHotKeyID(signature: OSType(0x5A53_464B), id: 20)     // "ZSFK"
  private let repeatAreaHotkeyID = EventHotKeyID(signature: OSType(0x5A53_464C), id: 21)         // "ZSFL"
  private let delayedCaptureHotkeyID = EventHotKeyID(signature: OSType(0x5A53_464D), id: 22)     // "ZSFM"
  private let delayedFullscreenHotkeyID = EventHotKeyID(signature: OSType(0x5A53_464E), id: 23) // "ZSFN"
  private let pickColorHotkeyID = EventHotKeyID(signature: OSType(0x5A53_464F), id: 24)         // "ZSFO"
  private let measureScreenHotkeyID = EventHotKeyID(signature: OSType(0x5A53_4650), id: 25)     // "ZSFP"
  private let translateHotkeyID = EventHotKeyID(signature: OSType(0x5A53_4651), id: 26)         // "ZSFQ"
  private let allInOneHotkeyID = EventHotKeyID(signature: OSType(0x5A53_4652), id: 27)          // "ZSFR"
  private let screenMemoryHotkeyID = EventHotKeyID(signature: OSType(0x5A53_4653), id: 28)      // "ZSFS"

  private var eventHandler: EventHandlerRef?

  // UserDefaults keys
  private let fullscreenShortcutKey = "fullscreenShortcut"
  private let areaShortcutKey = "areaShortcut"
  private let repeatAreaShortcutKey = "repeatAreaShortcut"
  private let areaAnnotateShortcutKey = "areaAnnotateShortcut"
  private let scrollingCaptureShortcutKey = "scrollingCaptureShortcut"
  private let recordingShortcutKey = "recordingShortcut"
  private let pauseResumeRecordingShortcutKey = "pauseResumeRecordingShortcut"
  private let annotateShortcutKey = "annotateShortcut"
  private let videoEditorShortcutKey = "videoEditorShortcut"
  private let cloudUploadsShortcutKey = "cloudUploadsShortcut"
  private let shortcutListShortcutKey = PreferencesKeys.shortcutListShortcut
  private let ocrShortcutKey = "ocrShortcut"
  private let smartElementShortcutKey = PreferencesKeys.smartElementShortcut
  private let objectCutoutShortcutKey = "objectCutoutShortcut"
  private let historyShortcutKey = "historyShortcut"
  private let activeWindowShortcutKey = "activeWindowShortcut"
  private let togglePenRecordingShortcutKey = "togglePenRecordingShortcut"
  private let restartRecordingShortcutKey = "restartRecordingShortcut"
  private let deleteRecordingShortcutKey = "deleteRecordingShortcut"
  private let delayedCaptureShortcutKey = "delayedCaptureShortcut"
  private let delayedFullscreenShortcutKey = "delayedFullscreenShortcut"
  private let pickColorShortcutKey = "pickColorShortcut"
  private let measureScreenShortcutKey = "measureScreenShortcut"
  private let translateShortcutKey = "translateShortcut"
  private let allInOneShortcutKey = PreferencesKeys.allInOneShortcut
  private let screenMemoryShortcutKey = PreferencesKeys.screenMemoryShortcut
  private let shortcutsEnabledKey = "shortcutsEnabled"
  private let disabledShortcutsKey = PreferencesKeys.disabledGlobalShortcuts
  private let clearedShortcutsKey = PreferencesKeys.clearedGlobalShortcuts

  private init() {
    fullscreenShortcut = .defaultFullscreen
    areaShortcut = .defaultArea
    repeatAreaShortcut = .defaultRepeatArea
    areaAnnotateShortcut = .defaultAreaAnnotate
    scrollingCaptureShortcut = .defaultScrollingCapture
    recordingShortcut = .defaultRecording
    pauseResumeRecordingShortcut = .defaultPauseResumeRecording
    annotateShortcut = .defaultAnnotate
    videoEditorShortcut = .defaultVideoEditor
    cloudUploadsShortcut = .defaultCloudUploads
    shortcutListShortcut = .defaultShortcutList
    ocrShortcut = .defaultOCR
    smartElementShortcut = .defaultSmartElement
    objectCutoutShortcut = .defaultObjectCutout
    historyShortcut = .defaultHistory
    activeWindowShortcut = .defaultActiveWindowCapture
    togglePenRecordingShortcut = ShortcutConfig(keyCode: 0, modifiers: 0)
    restartRecordingShortcut = ShortcutConfig(keyCode: 0, modifiers: 0)
    deleteRecordingShortcut = ShortcutConfig(keyCode: 0, modifiers: 0)
    delayedCaptureShortcut = ShortcutConfig(keyCode: 0, modifiers: 0)
    delayedFullscreenShortcut = ShortcutConfig(keyCode: 0, modifiers: 0)
    pickColorShortcut = ShortcutConfig(keyCode: 0, modifiers: 0)
    measureScreenShortcut = .defaultMeasureScreen
    translateShortcut = .defaultTranslate
    allInOneShortcut = .defaultAllInOne
    screenMemoryShortcut = .defaultScreenMemory
    loadShortcuts()
    loadDisabledShortcuts()
    loadClearedShortcuts()
    seedDefaultClearedShortcutsOnFirstLaunchIfNeeded()
    unbindNewDefaultIfTaken(
      kind: .translate,
      storageKey: translateShortcutKey,
      defaultConfig: .defaultTranslate
    )
    unbindNewDefaultIfTaken(
      kind: .allInOne,
      storageKey: allInOneShortcutKey,
      defaultConfig: .defaultAllInOne
    )
    unbindNewDefaultIfTaken(
      kind: .screenMemory,
      storageKey: screenMemoryShortcutKey,
      defaultConfig: .defaultScreenMemory
    )
    setupEventHandler()
    observeRecordingSessionState()
    observeAutomations()

    // Auto-enable if previously enabled
    if UserDefaults.standard.bool(forKey: shortcutsEnabledKey) {
      enable()
    }
  }

  // MARK: - Public API

  /// Enable global shortcuts
  func enable() {
    guard !isEnabled else { return }
    isEnabled = true
    UserDefaults.standard.set(true, forKey: shortcutsEnabledKey)
    refreshShortcutRegistration()
  }

  /// Disable global shortcuts
  func disable() {
    guard isEnabled else { return }
    isEnabled = false
    UserDefaults.standard.set(false, forKey: shortcutsEnabledKey)
    refreshShortcutRegistration()
  }

  /// Temporarily suspend registered hotkeys without mutating the persisted enabled setting.
  func beginTemporaryShortcutSuppression() {
    temporarySuspensionCount += 1
    refreshShortcutRegistration()
  }

  /// Resume registered hotkeys once all temporary suppression requests are released.
  func endTemporaryShortcutSuppression() {
    guard temporarySuspensionCount > 0 else { return }
    temporarySuspensionCount -= 1
    refreshShortcutRegistration()
  }

  var isTemporarilySuspended: Bool {
    temporarySuspensionCount > 0
  }

  private var shouldRegisterShortcuts: Bool {
    isEnabled && !isTemporarilySuspended
  }

  func refreshShortcutRegistration() {
    unregisterAllShortcuts()
    fnBindings.removeAll()

    if shouldRegisterShortcuts {
      registerShortcuts()
    }

    updateFnMonitors()
  }

  /// Re-register shortcuts when a recording session starts or ends so
  /// session-scoped kinds only hold their global hotkeys while a session is
  /// active. `state` is only mutated on the main actor, so the sink fires
  /// synchronously on main.
  ///
  /// The sink acts on the EMITTED value, not on a fresh property read:
  /// `@Published` fires on willSet, so `ScreenRecordingManager.shared.isActive`
  /// would still answer with the previous state here (see
  /// `sessionActivityOverride`).
  private func observeRecordingSessionState() {
    ScreenRecordingManager.shared.$state
      .map { $0 != .idle }
      .removeDuplicates()
      .dropFirst()
      .sink { [weak self] isActive in
        guard let self else { return }
        self.sessionActivityOverride = isActive
        self.refreshShortcutRegistration()
        self.sessionActivityOverride = nil
      }
      .store(in: &cancellables)
  }

  /// Re-register when automations change so their hotkeys follow edits immediately.
  private func observeAutomations() {
    automationStore.$automations
      .removeDuplicates { lhs, rhs in
        Self.hotkeySignature(lhs) == Self.hotkeySignature(rhs)
      }
      .dropFirst()
      .sink { [weak self] automations in
        guard let self else { return }
        self.automationsOverride = automations
        self.refreshShortcutRegistration()
        self.automationsOverride = nil
      }
      .store(in: &cancellables)
  }

  private static func hotkeySignature(_ automations: [Automation]) -> [String] {
    automations.map { "\($0.id.uuidString)|\($0.isEnabled)|\(String(describing: $0.hotkey))" }
  }

  /// Exposed for the shortcuts settings UI: true when at least one enabled binding
  /// relies on the Fn modifier (and therefore on Accessibility permission).
  var hasFnBoundShortcuts: Bool {
    let globalUsesFn = GlobalShortcutKind.allCases.contains { kind in
      guard isShortcutEnabled(for: kind), let config = shortcut(for: kind) else { return false }
      return config.modifiers & ShortcutConfig.functionCarbonModifier != 0
    }
    return globalUsesFn || automationStore.automations.contains { automation in
      guard automation.isEnabled, let config = automation.hotkey else { return false }
      return config.modifiers & ShortcutConfig.functionCarbonModifier != 0
    }
  }

  func shortcut(for kind: GlobalShortcutKind) -> ShortcutConfig? {
    guard !clearedShortcuts.contains(kind) else { return nil }

    switch kind {
    case .fullscreen: return fullscreenShortcut
    case .area: return areaShortcut
    case .repeatArea: return repeatAreaShortcut
    case .areaAnnotate: return areaAnnotateShortcut
    case .activeWindow: return activeWindowShortcut
    case .scrollingCapture: return scrollingCaptureShortcut
    case .recording: return recordingShortcut
    case .pauseResumeRecording: return pauseResumeRecordingShortcut
    case .togglePenRecording: return togglePenRecordingShortcut
    case .restartRecording: return restartRecordingShortcut
    case .deleteRecording: return deleteRecordingShortcut
    case .delayedCapture: return delayedCaptureShortcut
    case .delayedFullscreen: return delayedFullscreenShortcut
    case .annotate: return annotateShortcut
    case .videoEditor: return videoEditorShortcut
    case .cloudUploads: return cloudUploadsShortcut
    case .shortcutList: return shortcutListShortcut
    case .ocr: return ocrShortcut
    case .smartElement: return smartElementShortcut
    case .objectCutout: return objectCutoutShortcut
    case .history: return historyShortcut
    case .pickColor: return pickColorShortcut
    case .measureScreen: return measureScreenShortcut
    case .translate: return translateShortcut
    case .allInOne: return allInOneShortcut
    case .screenMemory: return screenMemoryShortcut
    }
  }

  func isShortcutEnabled(for kind: GlobalShortcutKind) -> Bool {
    !disabledShortcuts.contains(kind)
  }

  func setShortcutEnabled(_ enabled: Bool, for kind: GlobalShortcutKind) {
    guard isShortcutEnabled(for: kind) != enabled else { return }
    mutateShortcutRegistration {
      if enabled {
        disabledShortcuts.remove(kind)
      } else {
        disabledShortcuts.insert(kind)
      }
      saveDisabledShortcuts()
    }
  }

  /// Update fullscreen shortcut
  func setFullscreenShortcut(_ config: ShortcutConfig?) {
    mutateShortcutRegistration {
      setShortcut(config, for: .fullscreen) {
        fullscreenShortcut = $0
      }
      saveShortcuts()
      saveClearedShortcuts()
    }
  }

  /// Update area shortcut
  func setAreaShortcut(_ config: ShortcutConfig?) {
    mutateShortcutRegistration {
      setShortcut(config, for: .area) {
        areaShortcut = $0
      }
      saveShortcuts()
      saveClearedShortcuts()
    }
  }

  /// Update repeat area shortcut
  func setRepeatAreaShortcut(_ config: ShortcutConfig?) {
    mutateShortcutRegistration {
      setShortcut(config, for: .repeatArea) {
        repeatAreaShortcut = $0
      }
      saveShortcuts()
      saveClearedShortcuts()
    }
  }

  /// Update inline area annotate shortcut
  func setAreaAnnotateShortcut(_ config: ShortcutConfig?) {
    mutateShortcutRegistration {
      setShortcut(config, for: .areaAnnotate) {
        areaAnnotateShortcut = $0
      }
      saveShortcuts()
      saveClearedShortcuts()
    }
  }

  /// Update active window capture shortcut
  func setActiveWindowShortcut(_ config: ShortcutConfig?) {
    mutateShortcutRegistration {
      setShortcut(config, for: .activeWindow) {
        activeWindowShortcut = $0
      }
      saveShortcuts()
      saveClearedShortcuts()
    }
  }

  /// Update recording shortcut
  func setRecordingShortcut(_ config: ShortcutConfig?) {
    mutateShortcutRegistration {
      setShortcut(config, for: .recording) {
        recordingShortcut = $0
      }
      saveShortcuts()
      saveClearedShortcuts()
    }
  }

  /// Update pause/resume recording shortcut. Ships unbound; nil means "None".
  func setPauseResumeRecordingShortcut(_ config: ShortcutConfig?) {
    mutateShortcutRegistration {
      setShortcut(config, for: .pauseResumeRecording) {
        pauseResumeRecordingShortcut = $0
      }
      saveShortcuts()
      saveClearedShortcuts()
    }
  }

  /// Update toggle pen recording shortcut. Ships unbound; nil means "None".
  func setTogglePenRecordingShortcut(_ config: ShortcutConfig?) {
    mutateShortcutRegistration {
      setShortcut(config, for: .togglePenRecording) {
        togglePenRecordingShortcut = $0
      }
      saveShortcuts()
      saveClearedShortcuts()
    }
  }

  /// Update restart recording shortcut. Ships unbound; nil means "None".
  func setRestartRecordingShortcut(_ config: ShortcutConfig?) {
    mutateShortcutRegistration {
      setShortcut(config, for: .restartRecording) {
        restartRecordingShortcut = $0
      }
      saveShortcuts()
      saveClearedShortcuts()
    }
  }

  /// Update delete recording shortcut. Ships unbound; nil means "None".
  func setDeleteRecordingShortcut(_ config: ShortcutConfig?) {
    mutateShortcutRegistration {
      setShortcut(config, for: .deleteRecording) {
        deleteRecordingShortcut = $0
      }
      saveShortcuts()
      saveClearedShortcuts()
    }
  }

  /// Update delayed capture shortcut (unbound by default)
  func setDelayedCaptureShortcut(_ config: ShortcutConfig?) {
    mutateShortcutRegistration {
      setShortcut(config, for: .delayedCapture) {
        delayedCaptureShortcut = $0
      }
      saveShortcuts()
      saveClearedShortcuts()
    }
  }

  /// Update delayed fullscreen shortcut (unbound by default)
  func setDelayedFullscreenShortcut(_ config: ShortcutConfig?) {
    mutateShortcutRegistration {
      setShortcut(config, for: .delayedFullscreen) {
        delayedFullscreenShortcut = $0
      }
      saveShortcuts()
      saveClearedShortcuts()
    }
  }

  /// Update pick color shortcut (unbound by default)
  func setPickColorShortcut(_ config: ShortcutConfig?) {
    mutateShortcutRegistration {
      setShortcut(config, for: .pickColor) {
        pickColorShortcut = $0
      }
      saveShortcuts()
      saveClearedShortcuts()
    }
  }

  /// Update Snip to Translate shortcut (default ⌥⇧2)
  func setTranslateShortcut(_ config: ShortcutConfig?) {
    mutateShortcutRegistration {
      setShortcut(config, for: .translate) {
        translateShortcut = $0
      }
      saveShortcuts()
      saveClearedShortcuts()
    }
  }

  /// Update measure screen shortcut (default ⌥⇧M)
  func setMeasureScreenShortcut(_ config: ShortcutConfig?) {
    mutateShortcutRegistration {
      setShortcut(config, for: .measureScreen) {
        measureScreenShortcut = $0
      }
      saveShortcuts()
      saveClearedShortcuts()
    }
  }

  /// Update All-in-One capture shortcut (default ⌥⇧A)
  func setAllInOneShortcut(_ config: ShortcutConfig?) {
    mutateShortcutRegistration {
      setShortcut(config, for: .allInOne) {
        allInOneShortcut = $0
      }
      saveShortcuts()
      saveClearedShortcuts()
    }
  }

  /// Update Screen Memory shortcut (default ⌥⇧S)
  func setScreenMemoryShortcut(_ config: ShortcutConfig?) {
    mutateShortcutRegistration {
      setShortcut(config, for: .screenMemory) {
        screenMemoryShortcut = $0
      }
      saveShortcuts()
      saveClearedShortcuts()
    }
  }

  /// Update scrolling capture shortcut
  func setScrollingCaptureShortcut(_ config: ShortcutConfig?) {
    mutateShortcutRegistration {
      setShortcut(config, for: .scrollingCapture) {
        scrollingCaptureShortcut = $0
      }
      saveShortcuts()
      saveClearedShortcuts()
    }
  }

  /// Update OCR shortcut
  func setOCRShortcut(_ config: ShortcutConfig?) {
    mutateShortcutRegistration {
      setShortcut(config, for: .ocr) {
        ocrShortcut = $0
      }
      saveShortcuts()
      saveClearedShortcuts()
    }
  }

  /// Update smart element shortcut. No default is seeded; nil means "None".
  func setSmartElementShortcut(_ config: ShortcutConfig?) {
    mutateShortcutRegistration {
      setShortcut(config, for: .smartElement) {
        smartElementShortcut = $0
      }
      saveShortcuts()
      saveClearedShortcuts()
    }
  }

  /// Update object cutout shortcut
  func setObjectCutoutShortcut(_ config: ShortcutConfig?) {
    mutateShortcutRegistration {
      setShortcut(config, for: .objectCutout) {
        objectCutoutShortcut = $0
      }
      saveShortcuts()
      saveClearedShortcuts()
    }
  }

  /// Update annotate shortcut
  func setAnnotateShortcut(_ config: ShortcutConfig?) {
    mutateShortcutRegistration {
      setShortcut(config, for: .annotate) {
        annotateShortcut = $0
      }
      saveShortcuts()
      saveClearedShortcuts()
    }
  }

  /// Update video editor shortcut
  func setVideoEditorShortcut(_ config: ShortcutConfig?) {
    mutateShortcutRegistration {
      setShortcut(config, for: .videoEditor) {
        videoEditorShortcut = $0
      }
      saveShortcuts()
      saveClearedShortcuts()
    }
  }

  /// Update cloud uploads shortcut
  func setCloudUploadsShortcut(_ config: ShortcutConfig?) {
    mutateShortcutRegistration {
      setShortcut(config, for: .cloudUploads) {
        cloudUploadsShortcut = $0
      }
      saveShortcuts()
      saveClearedShortcuts()
    }
  }

  /// Update shortcut list overlay shortcut
  func setShortcutListShortcut(_ config: ShortcutConfig?) {
    mutateShortcutRegistration {
      setShortcut(config, for: .shortcutList) {
        shortcutListShortcut = $0
      }
      saveShortcuts()
      saveClearedShortcuts()
    }
  }

  /// Update history shortcut
  func setHistoryShortcut(_ config: ShortcutConfig?) {
    mutateShortcutRegistration {
      setShortcut(config, for: .history) {
        historyShortcut = $0
      }
      saveShortcuts()
      saveClearedShortcuts()
    }
  }

  private func setShortcut(
    _ config: ShortcutConfig?,
    for kind: GlobalShortcutKind,
    assign: (ShortcutConfig) -> Void
  ) {
    if let config {
      assign(config)
      clearedShortcuts.remove(kind)
    } else {
      clearedShortcuts.insert(kind)
    }
  }

  // MARK: - Persistence

  private func saveShortcuts() {
    let encoder = JSONEncoder()
    if let fullscreenData = try? encoder.encode(fullscreenShortcut) {
      UserDefaults.standard.set(fullscreenData, forKey: fullscreenShortcutKey)
    }
    if let areaData = try? encoder.encode(areaShortcut) {
      UserDefaults.standard.set(areaData, forKey: areaShortcutKey)
    }
    if let repeatAreaData = try? encoder.encode(repeatAreaShortcut) {
      UserDefaults.standard.set(repeatAreaData, forKey: repeatAreaShortcutKey)
    }
    if let areaAnnotateData = try? encoder.encode(areaAnnotateShortcut) {
      UserDefaults.standard.set(areaAnnotateData, forKey: areaAnnotateShortcutKey)
    }
    if let scrollingCaptureData = try? encoder.encode(scrollingCaptureShortcut) {
      UserDefaults.standard.set(scrollingCaptureData, forKey: scrollingCaptureShortcutKey)
    }
    if let recordingData = try? encoder.encode(recordingShortcut) {
      UserDefaults.standard.set(recordingData, forKey: recordingShortcutKey)
    }
    if clearedShortcuts.contains(.pauseResumeRecording) {
      UserDefaults.standard.removeObject(forKey: pauseResumeRecordingShortcutKey)
    } else if let pauseResumeRecordingData = try? encoder.encode(pauseResumeRecordingShortcut) {
      UserDefaults.standard.set(pauseResumeRecordingData, forKey: pauseResumeRecordingShortcutKey)
    }
    if clearedShortcuts.contains(.togglePenRecording) {
      UserDefaults.standard.removeObject(forKey: togglePenRecordingShortcutKey)
    } else if let data = try? encoder.encode(togglePenRecordingShortcut) {
      UserDefaults.standard.set(data, forKey: togglePenRecordingShortcutKey)
    }
    if clearedShortcuts.contains(.restartRecording) {
      UserDefaults.standard.removeObject(forKey: restartRecordingShortcutKey)
    } else if let data = try? encoder.encode(restartRecordingShortcut) {
      UserDefaults.standard.set(data, forKey: restartRecordingShortcutKey)
    }
    if clearedShortcuts.contains(.deleteRecording) {
      UserDefaults.standard.removeObject(forKey: deleteRecordingShortcutKey)
    } else if let data = try? encoder.encode(deleteRecordingShortcut) {
      UserDefaults.standard.set(data, forKey: deleteRecordingShortcutKey)
    }
    if clearedShortcuts.contains(.delayedCapture) {
      UserDefaults.standard.removeObject(forKey: delayedCaptureShortcutKey)
    } else if let data = try? encoder.encode(delayedCaptureShortcut) {
      UserDefaults.standard.set(data, forKey: delayedCaptureShortcutKey)
    }
    if clearedShortcuts.contains(.delayedFullscreen) {
      UserDefaults.standard.removeObject(forKey: delayedFullscreenShortcutKey)
    } else if let data = try? encoder.encode(delayedFullscreenShortcut) {
      UserDefaults.standard.set(data, forKey: delayedFullscreenShortcutKey)
    }
    if clearedShortcuts.contains(.pickColor) {
      UserDefaults.standard.removeObject(forKey: pickColorShortcutKey)
    } else if let data = try? encoder.encode(pickColorShortcut) {
      UserDefaults.standard.set(data, forKey: pickColorShortcutKey)
    }
    if clearedShortcuts.contains(.measureScreen) {
      UserDefaults.standard.removeObject(forKey: measureScreenShortcutKey)
    } else if let data = try? encoder.encode(measureScreenShortcut) {
      UserDefaults.standard.set(data, forKey: measureScreenShortcutKey)
    }
    if clearedShortcuts.contains(.translate) {
      UserDefaults.standard.removeObject(forKey: translateShortcutKey)
    } else if let data = try? encoder.encode(translateShortcut) {
      UserDefaults.standard.set(data, forKey: translateShortcutKey)
    }
    if clearedShortcuts.contains(.allInOne) {
      UserDefaults.standard.removeObject(forKey: allInOneShortcutKey)
    } else if let data = try? encoder.encode(allInOneShortcut) {
      UserDefaults.standard.set(data, forKey: allInOneShortcutKey)
    }
    if clearedShortcuts.contains(.screenMemory) {
      UserDefaults.standard.removeObject(forKey: screenMemoryShortcutKey)
    } else if let data = try? encoder.encode(screenMemoryShortcut) {
      UserDefaults.standard.set(data, forKey: screenMemoryShortcutKey)
    }
    if let annotateData = try? encoder.encode(annotateShortcut) {
      UserDefaults.standard.set(annotateData, forKey: annotateShortcutKey)
    }
    if let videoEditorData = try? encoder.encode(videoEditorShortcut) {
      UserDefaults.standard.set(videoEditorData, forKey: videoEditorShortcutKey)
    }
    if let cloudUploadsData = try? encoder.encode(cloudUploadsShortcut) {
      UserDefaults.standard.set(cloudUploadsData, forKey: cloudUploadsShortcutKey)
    }
    if let shortcutListData = try? encoder.encode(shortcutListShortcut) {
      UserDefaults.standard.set(shortcutListData, forKey: shortcutListShortcutKey)
    }
    if let ocrData = try? encoder.encode(ocrShortcut) {
      UserDefaults.standard.set(ocrData, forKey: ocrShortcutKey)
    }
    if let smartElementData = try? encoder.encode(smartElementShortcut) {
      UserDefaults.standard.set(smartElementData, forKey: smartElementShortcutKey)
    }
    if let objectCutoutData = try? encoder.encode(objectCutoutShortcut) {
      UserDefaults.standard.set(objectCutoutData, forKey: objectCutoutShortcutKey)
    }
    if let activeWindowData = try? encoder.encode(activeWindowShortcut) {
      UserDefaults.standard.set(activeWindowData, forKey: activeWindowShortcutKey)
    }
    if let historyData = try? encoder.encode(historyShortcut) {
      UserDefaults.standard.set(historyData, forKey: historyShortcutKey)
    }
  }

  private func loadShortcuts() {
    let decoder = JSONDecoder()
    if let fullscreenData = UserDefaults.standard.data(forKey: fullscreenShortcutKey),
      let config = try? decoder.decode(ShortcutConfig.self, from: fullscreenData)
    {
      fullscreenShortcut = config
    }
    if let areaData = UserDefaults.standard.data(forKey: areaShortcutKey),
      let config = try? decoder.decode(ShortcutConfig.self, from: areaData)
    {
      areaShortcut = config
    }
    if let repeatAreaData = UserDefaults.standard.data(forKey: repeatAreaShortcutKey),
      let config = try? decoder.decode(ShortcutConfig.self, from: repeatAreaData)
    {
      repeatAreaShortcut = config
    }
    if let areaAnnotateData = UserDefaults.standard.data(forKey: areaAnnotateShortcutKey),
      let config = try? decoder.decode(ShortcutConfig.self, from: areaAnnotateData)
    {
      areaAnnotateShortcut = config
    }
    if let scrollingCaptureData = UserDefaults.standard.data(forKey: scrollingCaptureShortcutKey),
      let config = try? decoder.decode(ShortcutConfig.self, from: scrollingCaptureData)
    {
      scrollingCaptureShortcut = config
    }
    if let recordingData = UserDefaults.standard.data(forKey: recordingShortcutKey),
      let config = try? decoder.decode(ShortcutConfig.self, from: recordingData)
    {
      recordingShortcut = config
    }
    if let pauseResumeRecordingData = UserDefaults.standard.data(forKey: pauseResumeRecordingShortcutKey),
      let config = try? decoder.decode(ShortcutConfig.self, from: pauseResumeRecordingData)
    {
      pauseResumeRecordingShortcut = config
    }
    if let togglePenRecordingData = UserDefaults.standard.data(forKey: togglePenRecordingShortcutKey),
      let config = try? decoder.decode(ShortcutConfig.self, from: togglePenRecordingData)
    {
      togglePenRecordingShortcut = config
    }
    if let restartRecordingData = UserDefaults.standard.data(forKey: restartRecordingShortcutKey),
      let config = try? decoder.decode(ShortcutConfig.self, from: restartRecordingData)
    {
      restartRecordingShortcut = config
    }
    if let deleteRecordingData = UserDefaults.standard.data(forKey: deleteRecordingShortcutKey),
      let config = try? decoder.decode(ShortcutConfig.self, from: deleteRecordingData)
    {
      deleteRecordingShortcut = config
    }
    if let delayedCaptureData = UserDefaults.standard.data(forKey: delayedCaptureShortcutKey),
      let config = try? decoder.decode(ShortcutConfig.self, from: delayedCaptureData)
    {
      delayedCaptureShortcut = config
    }
    if let delayedFullscreenData = UserDefaults.standard.data(forKey: delayedFullscreenShortcutKey),
      let config = try? decoder.decode(ShortcutConfig.self, from: delayedFullscreenData)
    {
      delayedFullscreenShortcut = config
    }
    if let pickColorData = UserDefaults.standard.data(forKey: pickColorShortcutKey),
      let config = try? decoder.decode(ShortcutConfig.self, from: pickColorData)
    {
      pickColorShortcut = config
    }
    if let measureScreenData = UserDefaults.standard.data(forKey: measureScreenShortcutKey),
      let config = try? decoder.decode(ShortcutConfig.self, from: measureScreenData)
    {
      measureScreenShortcut = config
    }
    if let translateData = UserDefaults.standard.data(forKey: translateShortcutKey),
      let config = try? decoder.decode(ShortcutConfig.self, from: translateData)
    {
      translateShortcut = config
    }
    if let allInOneData = UserDefaults.standard.data(forKey: allInOneShortcutKey),
      let config = try? decoder.decode(ShortcutConfig.self, from: allInOneData)
    {
      allInOneShortcut = config
    }
    if let screenMemoryData = UserDefaults.standard.data(forKey: screenMemoryShortcutKey),
      let config = try? decoder.decode(ShortcutConfig.self, from: screenMemoryData)
    {
      screenMemoryShortcut = config
    }
    if let annotateData = UserDefaults.standard.data(forKey: annotateShortcutKey),
      let config = try? decoder.decode(ShortcutConfig.self, from: annotateData)
    {
      annotateShortcut = config
    }
    if let videoEditorData = UserDefaults.standard.data(forKey: videoEditorShortcutKey),
      let config = try? decoder.decode(ShortcutConfig.self, from: videoEditorData)
    {
      videoEditorShortcut = config
    }
    if let cloudUploadsData = UserDefaults.standard.data(forKey: cloudUploadsShortcutKey),
      let config = try? decoder.decode(ShortcutConfig.self, from: cloudUploadsData)
    {
      cloudUploadsShortcut = config
    }
    if let shortcutListData = UserDefaults.standard.data(forKey: shortcutListShortcutKey),
      let config = try? decoder.decode(ShortcutConfig.self, from: shortcutListData)
    {
      shortcutListShortcut = config
    }
    if let ocrData = UserDefaults.standard.data(forKey: ocrShortcutKey),
      let config = try? decoder.decode(ShortcutConfig.self, from: ocrData)
    {
      ocrShortcut = config
    }
    if let smartElementData = UserDefaults.standard.data(forKey: smartElementShortcutKey),
      let config = try? decoder.decode(ShortcutConfig.self, from: smartElementData)
    {
      smartElementShortcut = config
    }
    if let objectCutoutData = UserDefaults.standard.data(forKey: objectCutoutShortcutKey),
      let config = try? decoder.decode(ShortcutConfig.self, from: objectCutoutData)
    {
      objectCutoutShortcut = config
    }
    if let historyData = UserDefaults.standard.data(forKey: historyShortcutKey),
      let config = try? decoder.decode(ShortcutConfig.self, from: historyData)
    {
      historyShortcut = config
    }
    if let activeWindowData = UserDefaults.standard.data(forKey: activeWindowShortcutKey),
      let config = try? decoder.decode(ShortcutConfig.self, from: activeWindowData)
    {
      activeWindowShortcut = config
    }
  }

  private func saveDisabledShortcuts() {
    let rawValues = disabledShortcuts.map(\.rawValue).sorted()
    UserDefaults.standard.set(rawValues, forKey: disabledShortcutsKey)
  }

  private func saveClearedShortcuts() {
    let rawValues = clearedShortcuts.map(\.rawValue).sorted()
    UserDefaults.standard.set(rawValues, forKey: clearedShortcutsKey)
  }

  private func loadDisabledShortcuts() {
    let rawValues = UserDefaults.standard.array(forKey: disabledShortcutsKey) as? [String]
    disabledShortcuts = Self.disabledShortcutSet(from: rawValues)
  }

  static func disabledShortcutSet(from rawValues: [String]?) -> Set<GlobalShortcutKind> {
    Set((rawValues ?? []).compactMap(GlobalShortcutKind.init(rawValue:)))
  }

  private func loadClearedShortcuts() {
    guard let rawValues = UserDefaults.standard.array(forKey: clearedShortcutsKey) as? [String] else {
      clearedShortcuts = []
      return
    }
    clearedShortcuts = Set(rawValues.compactMap(GlobalShortcutKind.init(rawValue:)))
  }

  /// Ensure new optional-by-default shortcuts ship as unbound on a clean install,
  /// without overriding any user-configured value once they have been touched.
  private func seedDefaultClearedShortcutsOnFirstLaunchIfNeeded() {
    var didMutate = false
    if UserDefaults.standard.data(forKey: pauseResumeRecordingShortcutKey) == nil,
       !clearedShortcuts.contains(.pauseResumeRecording) {
      clearedShortcuts.insert(.pauseResumeRecording)
      didMutate = true
    }
    if UserDefaults.standard.data(forKey: togglePenRecordingShortcutKey) == nil,
       !clearedShortcuts.contains(.togglePenRecording) {
      clearedShortcuts.insert(.togglePenRecording)
      didMutate = true
    }
    if UserDefaults.standard.data(forKey: restartRecordingShortcutKey) == nil,
       !clearedShortcuts.contains(.restartRecording) {
      clearedShortcuts.insert(.restartRecording)
      didMutate = true
    }
    if UserDefaults.standard.data(forKey: deleteRecordingShortcutKey) == nil,
       !clearedShortcuts.contains(.deleteRecording) {
      clearedShortcuts.insert(.deleteRecording)
      didMutate = true
    }
    if UserDefaults.standard.data(forKey: delayedCaptureShortcutKey) == nil,
       !clearedShortcuts.contains(.delayedCapture) {
      clearedShortcuts.insert(.delayedCapture)
      didMutate = true
    }
    if UserDefaults.standard.data(forKey: delayedFullscreenShortcutKey) == nil,
       !clearedShortcuts.contains(.delayedFullscreen) {
      clearedShortcuts.insert(.delayedFullscreen)
      didMutate = true
    }
    if UserDefaults.standard.data(forKey: pickColorShortcutKey) == nil,
       !clearedShortcuts.contains(.pickColor) {
      clearedShortcuts.insert(.pickColor)
      didMutate = true
    }
    if didMutate {
      saveClearedShortcuts()
    }
  }

  /// A default added in a later release (e.g. ⌥⇧2 for Translate) must not steal a
  /// combo the user already gave to another action: if it is taken, ship the new
  /// action unbound instead. Runs only while the new action was never configured.
  private func unbindNewDefaultIfTaken(
    kind: GlobalShortcutKind,
    storageKey: String,
    defaultConfig: ShortcutConfig
  ) {
    guard UserDefaults.standard.data(forKey: storageKey) == nil,
          !clearedShortcuts.contains(kind) else { return }
    let isTaken = GlobalShortcutKind.allCases.contains { other in
      other != kind && shortcut(for: other) == defaultConfig
    }
    guard isTaken else { return }
    clearedShortcuts.insert(kind)
    saveClearedShortcuts()
    DiagnosticLogger.shared.log(
      .info,
      .action,
      "New default shortcut already in use; leaving it unbound",
      context: ["kind": kind.rawValue]
    )
  }

  // MARK: - Private Methods

  private func setupEventHandler() {
    // Install Carbon event handler for hotkey events
    var eventType = EventTypeSpec(
      eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))

    let handlerBlock: EventHandlerUPP = { _, event, _ -> OSStatus in
      var hotkeyID = EventHotKeyID()
      let status = GetEventParameter(
        event,
        EventParamName(kEventParamDirectObject),
        EventParamType(typeEventHotKeyID),
        nil,
        MemoryLayout<EventHotKeyID>.size,
        nil,
        &hotkeyID
      )

      guard status == noErr else { return status }

      // Dispatch to main actor
      Task { @MainActor in
        KeyboardShortcutManager.shared.handleHotkey(id: hotkeyID.id)
      }

      return noErr
    }

    InstallEventHandler(
      GetApplicationEventTarget(),
      handlerBlock,
      1,
      &eventType,
      nil,
      &eventHandler
    )
  }

  private func mutateShortcutRegistration(_ mutation: () -> Void) {
    mutation()
    refreshShortcutRegistration()
  }

  private func handleHotkey(id: UInt32) {
    let actionName: String
    let action: ShortcutAction

    switch id {
    case fullscreenHotkeyID.id:
      actionName = "fullscreen"
      action = .captureFullscreen
    case areaHotkeyID.id:
      actionName = "area"
      action = .captureArea
    case repeatAreaHotkeyID.id:
      actionName = "repeat-area"
      action = .captureRepeatArea
    case areaAnnotateHotkeyID.id:
      actionName = "area-annotate"
      action = .captureAreaAnnotate
    case activeWindowHotkeyID.id:
      actionName = "active-window"
      action = .captureActiveWindow
    case applicationCaptureHotkeyID.id:
      actionName = "application-capture"
      action = .captureApplication
    case scrollingCaptureHotkeyID.id:
      actionName = "scrolling-capture"
      action = .captureScrolling
    case recordingHotkeyID.id:
      actionName = "recording"
      action = .recordVideo
    case pauseResumeRecordingHotkeyID.id:
      actionName = "pause-resume-recording"
      action = .pauseResumeRecording
    case togglePenRecordingHotkeyID.id:
      actionName = "toggle-pen-recording"
      action = .togglePenRecording
    case restartRecordingHotkeyID.id:
      actionName = "restart-recording"
      action = .restartRecording
    case deleteRecordingHotkeyID.id:
      actionName = "delete-recording"
      action = .deleteRecording
    case delayedCaptureHotkeyID.id:
      actionName = "delayed-capture"
      action = .captureDelayed
    case delayedFullscreenHotkeyID.id:
      actionName = "delayed-fullscreen"
      action = .captureDelayedFullscreen
    case applicationRecordingHotkeyID.id:
      actionName = "application-recording"
      action = .recordApplication
    case annotateHotkeyID.id:
      actionName = "annotate"
      action = .openAnnotate
    case videoEditorHotkeyID.id:
      actionName = "video-editor"
      action = .openVideoEditor
    case cloudUploadsHotkeyID.id:
      actionName = "cloud-uploads"
      action = .openCloudUploads
    case shortcutListHotkeyID.id:
      actionName = "shortcut-list"
      action = .openShortcutList
    case ocrHotkeyID.id:
      actionName = "ocr"
      action = .captureOCR
    case smartElementHotkeyID.id:
      actionName = "smart-element"
      action = .captureSmartElement
    case objectCutoutHotkeyID.id:
      actionName = "object-cutout"
      action = .captureObjectCutout
    case historyHotkeyID.id:
      actionName = "history"
      action = .openHistory
    case pickColorHotkeyID.id:
      actionName = "pick-color"
      action = .pickColor
    case measureScreenHotkeyID.id:
      actionName = "measure-screen"
      action = .measureScreen
    case translateHotkeyID.id:
      actionName = "translate"
      action = .captureTranslate
    case allInOneHotkeyID.id:
      actionName = "all-in-one"
      action = .allInOne
    case screenMemoryHotkeyID.id:
      actionName = "screen-memory"
      action = .screenMemory
    default:
      guard let automationID = automationIDsByHotkeyID[id] else { return }
      actionName = "automation:\(automationID.uuidString.prefix(8))"
      action = .runAutomation(automationID)
    }

    DiagnosticLogger.shared.log(.info, .action, "Shortcut triggered: \(actionName)")

    guard let delegate = delegate else {
      DiagnosticLogger.shared.log(.warning, .action, "Shortcut \(actionName) ignored: delegate is nil")
      return
    }

    delegate.shortcutTriggered(action)
  }

  private func registerShortcuts() {
    guard shouldRegisterShortcuts else { return }
    defer { registerAutomationShortcuts() }

    registerShortcutIfNeeded(
      kind: .fullscreen,
      config: shortcut(for: .fullscreen),
      hotkeyID: fullscreenHotkeyID,
      ref: &fullscreenHotkeyRef
    )
    registerShortcutIfNeeded(
      kind: .area,
      config: shortcut(for: .area),
      hotkeyID: areaHotkeyID,
      ref: &areaHotkeyRef
    )
    registerShortcutIfNeeded(
      kind: .repeatArea,
      config: shortcut(for: .repeatArea),
      hotkeyID: repeatAreaHotkeyID,
      ref: &repeatAreaHotkeyRef
    )
    registerShortcutIfNeeded(
      kind: .areaAnnotate,
      config: shortcut(for: .areaAnnotate),
      hotkeyID: areaAnnotateHotkeyID,
      ref: &areaAnnotateHotkeyRef
    )
    registerShortcutIfNeeded(
      kind: .activeWindow,
      config: shortcut(for: .activeWindow),
      hotkeyID: activeWindowHotkeyID,
      ref: &activeWindowHotkeyRef
    )
    registerShortcutIfNeeded(
      kind: .scrollingCapture,
      config: shortcut(for: .scrollingCapture),
      hotkeyID: scrollingCaptureHotkeyID,
      ref: &scrollingCaptureHotkeyRef
    )
    registerShortcutIfNeeded(
      kind: .recording,
      config: shortcut(for: .recording),
      hotkeyID: recordingHotkeyID,
      ref: &recordingHotkeyRef
    )
    registerShortcutIfNeeded(
      kind: .pauseResumeRecording,
      config: shortcut(for: .pauseResumeRecording),
      hotkeyID: pauseResumeRecordingHotkeyID,
      ref: &pauseResumeRecordingHotkeyRef
    )
    registerShortcutIfNeeded(
      kind: .togglePenRecording,
      config: shortcut(for: .togglePenRecording),
      hotkeyID: togglePenRecordingHotkeyID,
      ref: &togglePenRecordingHotkeyRef
    )
    registerShortcutIfNeeded(
      kind: .restartRecording,
      config: shortcut(for: .restartRecording),
      hotkeyID: restartRecordingHotkeyID,
      ref: &restartRecordingHotkeyRef
    )
    registerShortcutIfNeeded(
      kind: .deleteRecording,
      config: shortcut(for: .deleteRecording),
      hotkeyID: deleteRecordingHotkeyID,
      ref: &deleteRecordingHotkeyRef
    )
    registerShortcutIfNeeded(
      kind: .delayedCapture,
      config: shortcut(for: .delayedCapture),
      hotkeyID: delayedCaptureHotkeyID,
      ref: &delayedCaptureHotkeyRef
    )
    registerShortcutIfNeeded(
      kind: .delayedFullscreen,
      config: shortcut(for: .delayedFullscreen),
      hotkeyID: delayedFullscreenHotkeyID,
      ref: &delayedFullscreenHotkeyRef
    )
    registerOverlayShortcutIfNeeded(
      label: "application-capture",
      parentKind: .area,
      config: CaptureOverlayShortcutSettings.applicationCaptureIndependentShortcut,
      hotkeyID: applicationCaptureHotkeyID,
      ref: &applicationCaptureHotkeyRef
    )
    registerOverlayShortcutIfNeeded(
      label: "application-recording",
      parentKind: .recording,
      config: CaptureOverlayShortcutSettings.recordingApplicationCaptureIndependentShortcut,
      hotkeyID: applicationRecordingHotkeyID,
      ref: &applicationRecordingHotkeyRef
    )
    registerShortcutIfNeeded(
      kind: .annotate,
      config: shortcut(for: .annotate),
      hotkeyID: annotateHotkeyID,
      ref: &annotateHotkeyRef
    )
    registerShortcutIfNeeded(
      kind: .videoEditor,
      config: shortcut(for: .videoEditor),
      hotkeyID: videoEditorHotkeyID,
      ref: &videoEditorHotkeyRef
    )
    registerShortcutIfNeeded(
      kind: .ocr,
      config: shortcut(for: .ocr),
      hotkeyID: ocrHotkeyID,
      ref: &ocrHotkeyRef
    )
    registerShortcutIfNeeded(
      kind: .smartElement,
      config: shortcut(for: .smartElement),
      hotkeyID: smartElementHotkeyID,
      ref: &smartElementHotkeyRef
    )
    registerShortcutIfNeeded(
      kind: .cloudUploads,
      config: shortcut(for: .cloudUploads),
      hotkeyID: cloudUploadsHotkeyID,
      ref: &cloudUploadsHotkeyRef
    )
    registerShortcutIfNeeded(
      kind: .shortcutList,
      config: shortcut(for: .shortcutList),
      hotkeyID: shortcutListHotkeyID,
      ref: &shortcutListHotkeyRef
    )
    registerShortcutIfNeeded(
      kind: .objectCutout,
      config: shortcut(for: .objectCutout),
      hotkeyID: objectCutoutHotkeyID,
      ref: &objectCutoutHotkeyRef
    )
    registerShortcutIfNeeded(
      kind: .history,
      config: shortcut(for: .history),
      hotkeyID: historyHotkeyID,
      ref: &historyHotkeyRef
    )
    registerShortcutIfNeeded(
      kind: .pickColor,
      config: shortcut(for: .pickColor),
      hotkeyID: pickColorHotkeyID,
      ref: &pickColorHotkeyRef
    )
    registerShortcutIfNeeded(
      kind: .measureScreen,
      config: shortcut(for: .measureScreen),
      hotkeyID: measureScreenHotkeyID,
      ref: &measureScreenHotkeyRef
    )
    registerShortcutIfNeeded(
      kind: .translate,
      config: shortcut(for: .translate),
      hotkeyID: translateHotkeyID,
      ref: &translateHotkeyRef
    )
    registerShortcutIfNeeded(
      kind: .allInOne,
      config: shortcut(for: .allInOne),
      hotkeyID: allInOneHotkeyID,
      ref: &allInOneHotkeyRef
    )
    registerShortcutIfNeeded(
      kind: .screenMemory,
      config: shortcut(for: .screenMemory),
      hotkeyID: screenMemoryHotkeyID,
      ref: &screenMemoryHotkeyRef
    )

    logRegistrationAudit()
  }

  /// One-line audit of the effective binding table: for every kind, the resolved
  /// combo plus its current disposition (registered / fn-monitor / session-gated /
  /// disabled / cleared / skipped).
  private func logRegistrationAudit() {
    let sessionActive = sessionActivityOverride ?? isRecordingSessionActive()
    let entries = GlobalShortcutKind.allCases.map { kind -> String in
      guard isShortcutEnabled(for: kind) else { return "\(kind.rawValue)=disabled" }
      guard let config = shortcut(for: kind) else { return "\(kind.rawValue)=cleared" }
      let combo = config.displayString
      if !shouldRegisterNow(for: kind) {
        return "\(kind.rawValue)=\(combo)[session-gated]"
      }
      if config.modifiers & ShortcutConfig.functionCarbonModifier != 0 {
        return "\(kind.rawValue)=\(combo)[fn-monitor]"
      }
      guard config.modifiers != 0 else {
        return "\(kind.rawValue)=\(combo)[skipped:no-modifier]"
      }
      return "\(kind.rawValue)=\(combo)[registered]"
    }
    DiagnosticLogger.shared.log(
      .info,
      .action,
      "Shortcut registration audit (session \(sessionActive ? "active" : "idle")): \(entries.joined(separator: ", "))"
    )
  }

  private func registerAutomationShortcuts() {
    for automation in automationsOverride ?? automationStore.automations {
      guard automation.isEnabled, !automation.hasUnsupportedSource, let config = automation.hotkey else { continue }
      let id = stableAutomationHotkeyIDs[automation.id]
        ?? Self.automationHotkeyBaseID + UInt32(stableAutomationHotkeyIDs.count)
      stableAutomationHotkeyIDs[automation.id] = id
      let hotkeyID = EventHotKeyID(signature: Self.automationHotkeySignature, id: id)
      automationIDsByHotkeyID[hotkeyID.id] = automation.id

      guard config.modifiers & ShortcutConfig.functionCarbonModifier == 0 else {
        fnBindings.append((id: hotkeyID.id, config: config))
        continue
      }
      guard config.modifiers != 0 else { continue }

      var ref: EventHotKeyRef?
      let status = RegisterEventHotKey(
        config.keyCode,
        config.modifiers,
        hotkeyID,
        GetApplicationEventTarget(),
        0,
        &ref
      )
      if status == noErr, let ref {
        automationHotkeyRefs.append(ref)
        DiagnosticLogger.shared.log(
          .info,
          .action,
          "Registered automation shortcut: \(config.displayString)",
          context: ["automation": automation.id.uuidString]
        )
      } else {
        DiagnosticLogger.shared.log(
          .warning,
          .action,
          "Failed to register automation shortcut",
          context: ["automation": automation.id.uuidString, "status": String(status)]
        )
      }
    }
  }

  private func registerShortcutIfNeeded(
    kind: GlobalShortcutKind,
    config: ShortcutConfig?,
    hotkeyID: EventHotKeyID,
    ref: inout EventHotKeyRef?
  ) {
    guard isShortcutEnabled(for: kind), let config else { return }

    // Recording-session kinds register only while a session is active; outside a
    // session the combo stays free for other apps. Gated before the Fn-diversion
    // so idle session Fn-bindings stay out of fnBindings too.
    guard shouldRegisterNow(for: kind) else { return }

    // Carbon cannot express the Fn modifier. Fn bindings are dispatched through
    // key event monitors (see updateFnMonitors) instead of RegisterEventHotKey,
    // so the non-Fn combo keeps working and Fn-only combos actually fire.
    guard config.modifiers & ShortcutConfig.functionCarbonModifier == 0 else {
      fnBindings.append((id: hotkeyID.id, config: config))
      return
    }

    guard config.modifiers != 0 else { return }

    let status = RegisterEventHotKey(
      config.keyCode,
      config.modifiers,
      hotkeyID,
      GetApplicationEventTarget(),
      0,
      &ref
    )

    if status != noErr || ref == nil {
      DiagnosticLogger.shared.log(
        .warning,
        .action,
        "Failed to register shortcut \(kind.rawValue)",
        context: ["status": String(status)]
      )
      ref = nil
      return
    }

    DiagnosticLogger.shared.log(
      .info,
      .action,
      "Registered shortcut \(kind.rawValue): \(config.displayString)"
    )
  }

  private func registerOverlayShortcutIfNeeded(
    label: String,
    parentKind: GlobalShortcutKind,
    config: ShortcutConfig?,
    hotkeyID: EventHotKeyID,
    ref: inout EventHotKeyRef?
  ) {
    guard isShortcutEnabled(for: parentKind), let config else { return }

    // Same Fn handling as registerShortcutIfNeeded: dispatch via key event monitors.
    guard config.modifiers & ShortcutConfig.functionCarbonModifier == 0 else {
      fnBindings.append((id: hotkeyID.id, config: config))
      return
    }

    guard config.modifiers != 0 else { return }

    let status = RegisterEventHotKey(
      config.keyCode,
      config.modifiers,
      hotkeyID,
      GetApplicationEventTarget(),
      0,
      &ref
    )

    if status != noErr || ref == nil {
      DiagnosticLogger.shared.log(
        .warning,
        .action,
        "Failed to register shortcut \(label)",
        context: ["status": String(status)]
      )
      ref = nil
      return
    }

    DiagnosticLogger.shared.log(
      .info,
      .action,
      "Registered shortcut \(label): \(config.displayString)"
    )
  }

  // MARK: - Fn Shortcut Dispatch

  /// Installs/removes the key event monitors used to dispatch Fn-containing
  /// shortcuts, based on the current registration state.
  private func updateFnMonitors() {
    guard !isTemporarilySuspended, quickAccessFnBinding != nil || !fnBindings.isEmpty else {
      removeFnMonitors()
      return
    }
    installFnMonitorsIfNeeded()
  }

  private func installFnMonitorsIfNeeded() {
    if fnGlobalMonitor == nil {
      fnGlobalMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] event in
        MainActor.assumeIsolated {
          self?.handleFnKeyDown(event)
        }
      }
    }

    if fnLocalMonitor == nil {
      fnLocalMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
        MainActor.assumeIsolated {
          self?.handleFnKeyDown(event)
        }
        // Passive: never consume the event, unlike Carbon hotkeys.
        return event
      }
    }
  }

  private func removeFnMonitors() {
    if let monitor = fnGlobalMonitor {
      NSEvent.removeMonitor(monitor)
      fnGlobalMonitor = nil
    }
    if let monitor = fnLocalMonitor {
      NSEvent.removeMonitor(monitor)
      fnLocalMonitor = nil
    }
  }

  private func handleFnKeyDown(_ event: NSEvent) {
    guard !isTemporarilySuspended, !event.isARepeat else { return }
    if let binding = quickAccessFnBinding, binding.config.matches(event: event) {
      binding.action()
      return
    }
    guard let binding = fnBindings.first(where: { $0.config.matches(event: event) }) else {
      return
    }
    handleHotkey(id: binding.id)
  }

  private func unregisterAllShortcuts() {
    for ref in automationHotkeyRefs {
      UnregisterEventHotKey(ref)
    }
    automationHotkeyRefs.removeAll()
    automationIDsByHotkeyID.removeAll()
    if let ref = fullscreenHotkeyRef {
      UnregisterEventHotKey(ref)
      fullscreenHotkeyRef = nil
    }
    if let ref = areaHotkeyRef {
      UnregisterEventHotKey(ref)
      areaHotkeyRef = nil
    }
    if let ref = repeatAreaHotkeyRef {
      UnregisterEventHotKey(ref)
      repeatAreaHotkeyRef = nil
    }
    if let ref = areaAnnotateHotkeyRef {
      UnregisterEventHotKey(ref)
      areaAnnotateHotkeyRef = nil
    }
    if let ref = activeWindowHotkeyRef {
      UnregisterEventHotKey(ref)
      activeWindowHotkeyRef = nil
    }
    if let ref = scrollingCaptureHotkeyRef {
      UnregisterEventHotKey(ref)
      scrollingCaptureHotkeyRef = nil
    }
    if let ref = recordingHotkeyRef {
      UnregisterEventHotKey(ref)
      recordingHotkeyRef = nil
    }
    if let ref = pauseResumeRecordingHotkeyRef {
      UnregisterEventHotKey(ref)
      pauseResumeRecordingHotkeyRef = nil
    }
    if let ref = togglePenRecordingHotkeyRef {
      UnregisterEventHotKey(ref)
      togglePenRecordingHotkeyRef = nil
    }
    if let ref = restartRecordingHotkeyRef {
      UnregisterEventHotKey(ref)
      restartRecordingHotkeyRef = nil
    }
    if let ref = deleteRecordingHotkeyRef {
      UnregisterEventHotKey(ref)
      deleteRecordingHotkeyRef = nil
    }
    if let ref = delayedCaptureHotkeyRef {
      UnregisterEventHotKey(ref)
      delayedCaptureHotkeyRef = nil
    }
    if let ref = delayedFullscreenHotkeyRef {
      UnregisterEventHotKey(ref)
      delayedFullscreenHotkeyRef = nil
    }
    if let ref = applicationCaptureHotkeyRef {
      UnregisterEventHotKey(ref)
      applicationCaptureHotkeyRef = nil
    }
    if let ref = applicationRecordingHotkeyRef {
      UnregisterEventHotKey(ref)
      applicationRecordingHotkeyRef = nil
    }
    if let ref = annotateHotkeyRef {
      UnregisterEventHotKey(ref)
      annotateHotkeyRef = nil
    }
    if let ref = videoEditorHotkeyRef {
      UnregisterEventHotKey(ref)
      videoEditorHotkeyRef = nil
    }
    if let ref = ocrHotkeyRef {
      UnregisterEventHotKey(ref)
      ocrHotkeyRef = nil
    }
    if let ref = smartElementHotkeyRef {
      UnregisterEventHotKey(ref)
      smartElementHotkeyRef = nil
    }
    if let ref = cloudUploadsHotkeyRef {
      UnregisterEventHotKey(ref)
      cloudUploadsHotkeyRef = nil
    }
    if let ref = shortcutListHotkeyRef {
      UnregisterEventHotKey(ref)
      shortcutListHotkeyRef = nil
    }
    if let ref = objectCutoutHotkeyRef {
      UnregisterEventHotKey(ref)
      objectCutoutHotkeyRef = nil
    }
    if let ref = historyHotkeyRef {
      UnregisterEventHotKey(ref)
      historyHotkeyRef = nil
    }
    if let ref = pickColorHotkeyRef {
      UnregisterEventHotKey(ref)
      pickColorHotkeyRef = nil
    }
    if let ref = measureScreenHotkeyRef {
      UnregisterEventHotKey(ref)
      measureScreenHotkeyRef = nil
    }
    if let ref = translateHotkeyRef {
      UnregisterEventHotKey(ref)
      translateHotkeyRef = nil
    }
    if let ref = allInOneHotkeyRef {
      UnregisterEventHotKey(ref)
      allInOneHotkeyRef = nil
    }
    if let ref = screenMemoryHotkeyRef {
      UnregisterEventHotKey(ref)
      screenMemoryHotkeyRef = nil
    }
  }

}
