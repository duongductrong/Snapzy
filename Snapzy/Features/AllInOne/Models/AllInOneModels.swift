//
//  AllInOneModels.swift
//  Snapzy
//
//  Core domain models and configuration schema for All-in-One Capture Mode.
//

import CoreGraphics
import Foundation

// MARK: - Target Scope & Selection

enum AllInOneTargetScope: String, CaseIterable, Codable, Identifiable, Sendable {
  case area
  case window
  case fullscreen

  var id: String { rawValue }

  var title: String {
    switch self {
    case .area: L10n.AllInOne.scopeArea
    case .window: L10n.AllInOne.scopeWindow
    case .fullscreen: L10n.AllInOne.scopeFullscreen
    }
  }

  var tooltip: String {
    switch self {
    case .area: L10n.AllInOne.scopeAreaTooltip
    case .window: L10n.AllInOne.scopeWindowTooltip
    case .fullscreen: L10n.AllInOne.scopeFullscreenTooltip
    }
  }

  var systemImage: String {
    switch self {
    case .area: "viewfinder"
    case .window: "macwindow"
    case .fullscreen: "display"
    }
  }
}

enum AllInOneSelectionTarget: Equatable {
  case rect(CGRect)
  case window(WindowCaptureTarget)
  case display(CGDirectDisplayID, frame: CGRect)

  var scope: AllInOneTargetScope {
    switch self {
    case .rect: .area
    case .window: .window
    case .display: .fullscreen
    }
  }

  var rect: CGRect {
    switch self {
    case .rect(let r): r
    case .window(let target): target.frame
    case .display(_, let frame): frame
    }
  }

  var windowTarget: WindowCaptureTarget? {
    guard case .window(let target) = self else { return nil }
    return target
  }

  var displayID: CGDirectDisplayID? {
    guard case .display(let id, _) = self else { return nil }
    return id
  }
}

// MARK: - Actions

/// Actions available on the All-in-One capture bar and overflow menu.
/// Raw values are persisted in UserDefaults and `config.toml` — never rename.
enum AllInOneActionKind: String, CaseIterable, Identifiable, Codable, Hashable, Sendable {
  // Default visible core capture engines
  case screenshot
  case recordVideo
  case recordGIF
  case scrollingCapture
  case captureText

  // Advanced opt-in actions (available in overflow `⋯` by default; pinnable to bar)
  case annotate
  case translate
  case objectCutout
  case delayedCapture
  case copyImage
  case pinToScreen

  var id: String { rawValue }

  static let defaultVisibleKinds: Set<AllInOneActionKind> = [
    .screenshot,
    .recordVideo,
    .recordGIF,
    .scrollingCapture,
    .captureText,
  ]

  var isVisibleByDefault: Bool {
    Self.defaultVisibleKinds.contains(self)
  }

  var title: String {
    switch self {
    case .screenshot: L10n.AllInOne.actionScreenshot
    case .recordVideo: L10n.AllInOne.actionRecordVideo
    case .recordGIF: L10n.AllInOne.actionRecordGIF
    case .scrollingCapture: L10n.AllInOne.actionScrollingCapture
    case .captureText: L10n.AllInOne.actionCaptureText
    case .annotate: L10n.AllInOne.actionAnnotate
    case .translate: L10n.AllInOne.actionTranslate
    case .objectCutout: L10n.AllInOne.actionObjectCutout
    case .delayedCapture: L10n.AllInOne.actionDelayedCapture
    case .copyImage: L10n.AllInOne.actionCopyImage
    case .pinToScreen: L10n.AllInOne.actionPinToScreen
    }
  }

  var shortLabel: String {
    switch self {
    case .screenshot: L10n.AllInOne.actionScreenshotShort
    case .recordVideo: L10n.AllInOne.actionRecordVideoShort
    case .recordGIF: L10n.AllInOne.actionRecordGIFShort
    case .scrollingCapture: L10n.AllInOne.actionScrollingCaptureShort
    case .captureText: L10n.AllInOne.actionCaptureTextShort
    case .annotate: L10n.AllInOne.actionAnnotateShort
    case .translate: L10n.AllInOne.actionTranslateShort
    case .objectCutout: L10n.AllInOne.actionObjectCutoutShort
    case .delayedCapture: L10n.AllInOne.actionDelayedCaptureShort
    case .copyImage: L10n.AllInOne.actionCopyImageShort
    case .pinToScreen: L10n.AllInOne.actionPinToScreenShort
    }
  }

  /// macOS 13.0+ safe open-line SF Symbols with uniform optical stroke weight.
  var systemImage: String {
    switch self {
    case .screenshot: "camera"
    case .recordVideo: "video"
    case .recordGIF: "photo.on.rectangle"
    case .scrollingCapture: "arrow.up.and.down"
    case .captureText: "text.viewfinder"
    case .annotate: "pencil.and.scribble"
    case .translate: "translate"
    case .objectCutout: "person.crop.rectangle"
    case .delayedCapture: "timer"
    case .copyImage: "doc.on.doc"
    case .pinToScreen: "pin"
    }
  }

  /// Default single-key accelerator while All-in-One framing is active.
  /// `A` and `F` are reserved for Window and Display scope switching.
  var defaultAccelerator: String? {
    switch self {
    case .screenshot: nil // Triggered by Return by default
    case .recordVideo: "R"
    case .recordGIF: "G"
    case .scrollingCapture: "S"
    case .captureText: "T"
    case .annotate: "E"
    case .translate: "L"
    case .objectCutout: "O"
    case .delayedCapture: "D"
    case .copyImage: "C"
    case .pinToScreen: "P"
    }
  }

  var isRecordingAction: Bool {
    self == .recordVideo || self == .recordGIF
  }

  /// Whether this action is available for the current OS and target scope.
  func unsupportedReason(
    for scope: AllInOneTargetScope,
    spansMultipleDisplays: Bool,
    isMacOS14OrNewer: Bool = Self.runtimeSupportsObjectCutout
  ) -> String? {
    switch self {
    case .scrollingCapture:
      if scope == .fullscreen || spansMultipleDisplays {
        return L10n.AllInOne.unsupportedScrollingFullscreen
      }
      return nil
    case .objectCutout:
      if !isMacOS14OrNewer {
        return L10n.AllInOne.unsupportedCutoutOS
      }
      return nil
    default:
      return nil
    }
  }

  func isSupported(
    for scope: AllInOneTargetScope,
    spansMultipleDisplays: Bool,
    isMacOS14OrNewer: Bool = Self.runtimeSupportsObjectCutout
  ) -> Bool {
    unsupportedReason(
      for: scope,
      spansMultipleDisplays: spansMultipleDisplays,
      isMacOS14OrNewer: isMacOS14OrNewer
    ) == nil
  }

  private static var runtimeSupportsObjectCutout: Bool {
    if #available(macOS 14.0, *) {
      return true
    }
    return false
  }
}

// MARK: - Display & Behavior Options

enum AllInOneDisplayStyle: String, CaseIterable, Identifiable, Codable, Sendable {
  case iconAndLabel
  case compactPill
  case iconOnly
  case iconAndKeycap

  var id: String { rawValue }

  var title: String {
    switch self {
    case .iconAndLabel: L10n.AllInOne.styleIconAndLabel
    case .compactPill: L10n.AllInOne.styleCompactPill
    case .iconOnly: L10n.AllInOne.styleIconOnly
    case .iconAndKeycap: L10n.AllInOne.styleIconAndKeycap
    }
  }

  /// Whether this style renders tall (58pt) stacked pods vs sleek (44pt) compact pods.
  var isTallPodStyle: Bool {
    self == .iconAndLabel || self == .iconAndKeycap
  }
}

enum AllInOneEntryMode: String, CaseIterable, Identifiable, Codable, Sendable {
  case drawSelectionFirst
  case restoreLastSelection

  var id: String { rawValue }

  var title: String {
    switch self {
    case .drawSelectionFirst: L10n.AllInOne.entryDrawFirst
    case .restoreLastSelection: L10n.AllInOne.entryRestoreLast
    }
  }
}

enum AllInOneRecordBehavior: String, CaseIterable, Identifiable, Codable, Sendable {
  case openRecordingControls
  case startImmediately

  var id: String { rawValue }

  var title: String {
    switch self {
    case .openRecordingControls: L10n.AllInOne.recordOpenControls
    case .startImmediately: L10n.AllInOne.recordStartImmediately
    }
  }
}

enum AllInOneDoubleClickAction: String, CaseIterable, Identifiable, Codable, Sendable {
  case none
  case screenshot
  case copyImage
  case annotate
  case recordVideo

  var id: String { rawValue }

  var title: String {
    switch self {
    case .none: L10n.AllInOne.doubleClickNone
    case .screenshot: L10n.AllInOne.actionScreenshot
    case .copyImage: L10n.AllInOne.actionCopyImage
    case .annotate: L10n.AllInOne.actionAnnotate
    case .recordVideo: L10n.AllInOne.actionRecordVideo
    }
  }

  var resolvedActionKind: AllInOneActionKind? {
    switch self {
    case .none: nil
    case .screenshot: .screenshot
    case .copyImage: .copyImage
    case .annotate: .annotate
    case .recordVideo: .recordVideo
    }
  }
}

enum AllInOneDimensionUnit: String, CaseIterable, Identifiable, Codable, Sendable {
  case points
  case pixels

  var id: String { rawValue }

  var title: String {
    switch self {
    case .points: L10n.AllInOne.unitPoints
    case .pixels: L10n.AllInOne.unitPixels
    }
  }

  var suffix: String {
    switch self {
    case .points: "pt"
    case .pixels: "px"
    }
  }
}

enum AllInOneAspectRatioPreset: String, CaseIterable, Identifiable, Sendable {
  case free
  case ratio16x9
  case ratio16x10
  case ratio4x3
  case ratio1x1
  case ratio9x16
  case ratio21x9

  var id: String { rawValue }

  var label: String {
    switch self {
    case .free: L10n.AllInOne.aspectPresetFree
    case .ratio16x9: "16:9"
    case .ratio16x10: "16:10"
    case .ratio4x3: "4:3"
    case .ratio1x1: "1:1"
    case .ratio9x16: "9:16"
    case .ratio21x9: "21:9"
    }
  }

  /// Width / height ratio, or `nil` for unlocked `.free`.
  var ratio: CGFloat? {
    switch self {
    case .free: nil
    case .ratio16x9: 16.0 / 9.0
    case .ratio16x10: 16.0 / 10.0
    case .ratio4x3: 4.0 / 3.0
    case .ratio1x1: 1.0
    case .ratio9x16: 9.0 / 16.0
    case .ratio21x9: 21.0 / 9.0
    }
  }

  static func matching(ratio: CGFloat?, tolerance: CGFloat = 0.015) -> AllInOneAspectRatioPreset {
    guard let ratio else { return .free }
    for preset in allCases {
      if let presetRatio = preset.ratio, abs(presetRatio - ratio) <= tolerance {
        return preset
      }
    }
    return .free
  }
}

// MARK: - Persisted Action Entry & Configuration

struct AllInOneActionEntry: Codable, Equatable, Hashable, Identifiable, Sendable {
  var kind: AllInOneActionKind
  var isVisible: Bool
  /// Single uppercase ASCII letter or digit, or `nil` for none.
  var accelerator: String?

  var id: AllInOneActionKind { kind }

  init(kind: AllInOneActionKind, isVisible: Bool? = nil, accelerator: String? = nil) {
    self.kind = kind
    self.isVisible = isVisible ?? kind.isVisibleByDefault
    self.accelerator = Self.normalizedAccelerator(accelerator)
  }

  /// Reserved scope switching keys when scope switcher is enabled.
  static let reservedScopeKeys: Set<String> = ["A", "F"]

  /// Normalizes raw input to a single uppercase ASCII alphanumeric character, else `nil`.
  static func normalizedAccelerator(_ raw: String?) -> String? {
    guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased(),
          trimmed.count == 1,
          let scalar = trimmed.unicodeScalars.first,
          scalar.isASCII,
          CharacterSet.alphanumerics.contains(scalar)
    else {
      return nil
    }
    return trimmed
  }
}

struct AllInOneConfiguration: Codable, Equatable, Sendable {
  var entries: [AllInOneActionEntry]
  var displayStyle: AllInOneDisplayStyle
  var entryMode: AllInOneEntryMode
  var recordBehavior: AllInOneRecordBehavior
  var doubleClickAction: AllInOneDoubleClickAction
  /// `nil` runs the first visible action on the dock when Return is pressed.
  var primaryReturnAction: AllInOneActionKind?
  var showsTargetScopeSwitcher: Bool
  var showsPrecisionPill: Bool
  var showsOverflowMenu: Bool
  var rememberLastArea: Bool
  var dimensionUnit: AllInOneDimensionUnit

  static let defaultEntries: [AllInOneActionEntry] = AllInOneActionKind.allCases.map { kind in
    AllInOneActionEntry(
      kind: kind,
      isVisible: kind.isVisibleByDefault,
      accelerator: kind.defaultAccelerator
    )
  }

  static let `default` = AllInOneConfiguration(
    entries: defaultEntries,
    displayStyle: .iconAndLabel,
    entryMode: .drawSelectionFirst,
    recordBehavior: .openRecordingControls,
    doubleClickAction: .none,
    primaryReturnAction: nil,
    showsTargetScopeSwitcher: true,
    showsPrecisionPill: true,
    showsOverflowMenu: true,
    rememberLastArea: true,
    dimensionUnit: .points
  )

  var visibleEntries: [AllInOneActionEntry] {
    entries.filter(\.isVisible)
  }

  var hiddenEntries: [AllInOneActionEntry] {
    entries.filter { !$0.isVisible }
  }

  /// Action invoked when pressing Return while framing.
  var resolvedReturnAction: AllInOneActionKind {
    if let explicit = primaryReturnAction {
      return explicit
    }
    return visibleEntries.first?.kind ?? .screenshot
  }

  /// Deduplicates entries, appends any newly added `AllInOneActionKind` cases,
  /// normalizes accelerators, and ensures at least one visible action exists.
  func normalized() -> AllInOneConfiguration {
    var copy = self
    var seen = Set<AllInOneActionKind>()
    var normalizedEntries: [AllInOneActionEntry] = []

    for entry in entries where seen.insert(entry.kind).inserted {
      normalizedEntries.append(
        AllInOneActionEntry(
          kind: entry.kind,
          isVisible: entry.isVisible,
          accelerator: entry.accelerator
        )
      )
    }

    for kind in AllInOneActionKind.allCases where seen.insert(kind).inserted {
      normalizedEntries.append(
        AllInOneActionEntry(
          kind: kind,
          isVisible: kind.isVisibleByDefault,
          accelerator: kind.defaultAccelerator
        )
      )
    }

    if !normalizedEntries.contains(where: \.isVisible), !normalizedEntries.isEmpty {
      normalizedEntries[0].isVisible = true
    }

    copy.entries = normalizedEntries
    return copy
  }

  /// Returns an action matching a single-key accelerator (case-insensitive),
  /// preferring visible entries first so visible bindings always win.
  func action(forAcceleratorKey key: String) -> AllInOneActionKind? {
    guard let normalized = AllInOneActionEntry.normalizedAccelerator(key) else { return nil }
    if let visibleMatch = visibleEntries.first(where: { $0.accelerator == normalized }) {
      return visibleMatch.kind
    }
    if showsOverflowMenu,
       let hiddenMatch = hiddenEntries.first(where: { $0.accelerator == normalized }) {
      return hiddenMatch.kind
    }
    return nil
  }

  /// Whether assigning `key` to `kind` collides with another entry or a reserved scope key.
  func hasAcceleratorConflict(_ key: String, for kind: AllInOneActionKind) -> Bool {
    guard let normalized = AllInOneActionEntry.normalizedAccelerator(key) else { return false }
    if showsTargetScopeSwitcher && AllInOneActionEntry.reservedScopeKeys.contains(normalized) {
      return true
    }
    return entries.contains { $0.kind != kind && $0.accelerator == normalized }
  }
}
