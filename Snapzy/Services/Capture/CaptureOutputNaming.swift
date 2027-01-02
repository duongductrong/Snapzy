//
//  CaptureOutputNaming.swift
//  Snapzy
//
//  Shared output filename generation for screenshots and recordings.
//

import AppKit
import Foundation

/// Contextual metadata about the capture source, used for template token replacement.
/// It also carries the post-capture routing, because it already travels from the
/// capture entry point through every selection path down to the file write.
nonisolated struct CaptureContext: Equatable {
  let appName: String?
  let windowTitle: String?
  var postCaptureRouting: PostCaptureRouting = .standard
  /// Bundle id of the captured (or frontmost) app; automation conditions match on it.
  var bundleID: String? = nil

  static let empty = CaptureContext(appName: nil, windowTitle: nil)

  /// Max characters for windowTitle in filenames to prevent excessively long paths.
  private static let maxTitleLength = 80

  func withRouting(_ routing: PostCaptureRouting) -> CaptureContext {
    var copy = self
    copy.postCaptureRouting = routing
    return copy
  }

  var sanitizedWindowTitle: String? {
    guard let title = windowTitle, !title.isEmpty else { return nil }
    if title.count <= Self.maxTitleLength { return title }
    return String(title.prefix(Self.maxTitleLength))
  }

  /// Creates a CaptureContext from a process ID, resolving app name from NSRunningApplication.
  @MainActor
  static func fromPID(_ pid: Int32?, windowTitle: String? = nil) -> CaptureContext {
    guard let pid else { return CaptureContext(appName: nil, windowTitle: windowTitle) }
    let app = NSRunningApplication(processIdentifier: pid)
    let name = app?.localizedName
      ?? app?.bundleIdentifier.flatMap { $0.split(separator: ".").last.map(String.init) }
    return CaptureContext(appName: name, windowTitle: windowTitle, bundleID: app?.bundleIdentifier)
  }

  /// Creates a CaptureContext from the frontmost application (for fullscreen/area captures).
  @MainActor
  static func fromFrontmostApp() -> CaptureContext {
    guard let app = NSWorkspace.shared.frontmostApplication else { return .empty }
    let ownBundleID = Bundle.main.bundleIdentifier
    // Don't resolve Snapzy itself as the app name
    if app.bundleIdentifier == ownBundleID { return .empty }
    return CaptureContext(
      appName: app.localizedName,
      windowTitle: nil,
      bundleID: app.bundleIdentifier
    )
  }
}

enum CaptureOutputKind: CaseIterable {
  case screenshot
  case recording

  var defaultTemplate: String {
    switch self {
    case .screenshot:
      return "Snapzy_{datetime}_{ms}"
    case .recording:
      return "Snapzy_Recording_{datetime}"
    }
  }

  var typeTokenValue: String {
    switch self {
    case .screenshot:
      return "screenshot"
    case .recording:
      return "recording"
    }
  }

  var templatePreferenceKey: String {
    switch self {
    case .screenshot:
      return PreferencesKeys.screenshotFileNameTemplate
    case .recording:
      return PreferencesKeys.recordingFileNameTemplate
    }
  }

  func normalizedTemplate(_ value: String?) -> String {
    let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    return trimmed.isEmpty ? defaultTemplate : trimmed
  }

  var utcKey: String { templatePreferenceKey + ".useUTC" }
  var removeInvalidKey: String { templatePreferenceKey + ".removeInvalidCharacters" }
  var counterKey: String { templatePreferenceKey + ".counter" }

  func nextNumber(in defaults: UserDefaults) -> Int {
    let last = defaults.integer(forKey: counterKey)
    return last > 0 && last < Int.max ? last + 1 : 1
  }
}

struct CaptureNamingOptions: Equatable {
  var useUTC = false
  var removeInvalidCharacters = false

  static func stored(for kind: CaptureOutputKind, in defaults: UserDefaults) -> Self {
    Self(
      useUTC: defaults.bool(forKey: kind.utcKey),
      removeInvalidCharacters: defaults.bool(forKey: kind.removeInvalidKey)
    )
  }
}

enum CaptureOutputNaming {
  private static let invalidPathComponentCharacters = CharacterSet(charactersIn: "\\:?%*|\"<>\n\r\t")
  private static let knownExtensions: Set<String> = ["png", "jpg", "jpeg", "webp", "heic", "heif", "avif", "mov", "mp4", "gif"]

  static func resolveBaseName(
    customName: String?,
    kind: CaptureOutputKind,
    date: Date = Date(),
    context: CaptureContext = .empty,
    defaults: UserDefaults = .standard
  ) -> String {
    if let customName {
      let sanitizedCustomName = sanitizeBaseName(customName)
      if !sanitizedCustomName.isEmpty {
        return sanitizedCustomName
      }
    }

    let source = templateSource(for: kind, defaults: defaults)
    let template = storedTemplate(for: source, defaults: defaults)
    // Allocate once per generated name, even when the same token occurs twice.
    // Previews, explicit file names and automation variables never reserve a number.
    let number = kind.nextNumber(in: defaults)
    if template.contains("{counter}") {
      defaults.set(number, forKey: kind.counterKey)
    }
    return resolveTemplateBaseName(
      template, kind: kind, date: date, context: context,
      options: .stored(for: source, in: defaults), counter: number,
      random: template.contains("{random}") ? String(UUID().uuidString.prefix(6)) : ""
    )
  }

  /// Freeze the choice before the user edits the shared template. In older versions
  /// a customized screenshot name alone left recordings on their original default.
  static func migrateTemplateMode(in defaults: UserDefaults) {
    let key = PreferencesKeys.separateRecordingFileName
    guard defaults.object(forKey: key) == nil else { return }
    defaults.set(hasRecordingOverride(in: defaults), forKey: key)
  }

  static func hasRecordingOverride(in defaults: UserDefaults) -> Bool {
    let hasPreferences = CaptureOutputKind.allCases.contains { kind in
      defaults.object(forKey: kind.templatePreferenceKey) != nil
        || defaults.object(forKey: kind.utcKey) != nil
        || defaults.object(forKey: kind.removeInvalidKey) != nil
    }
    guard hasPreferences else { return false }
    return storedTemplate(for: .recording, defaults: defaults) != storedTemplate(for: .screenshot, defaults: defaults)
      || CaptureNamingOptions.stored(for: .recording, in: defaults) != .stored(for: .screenshot, in: defaults)
  }

  static func usesSeparateRecordingTemplate(defaults: UserDefaults = .standard) -> Bool {
    (defaults.object(forKey: PreferencesKeys.separateRecordingFileName) as? Bool)
      ?? hasRecordingOverride(in: defaults)
  }

  /// The source controls the format and its options. Tokens and counters still belong to the actual capture.
  private static func templateSource(for kind: CaptureOutputKind, defaults: UserDefaults) -> CaptureOutputKind {
    kind == .recording && usesSeparateRecordingTemplate(defaults: defaults) ? .recording : .screenshot
  }

  static func resolvedTemplate(for kind: CaptureOutputKind, defaults: UserDefaults = .standard) -> String {
    storedTemplate(for: templateSource(for: kind, defaults: defaults), defaults: defaults)
  }

  /// Export the dormant override too, so it can be restored after sharing or importing settings.
  static func storedTemplate(for kind: CaptureOutputKind, defaults: UserDefaults) -> String {
    kind.normalizedTemplate(defaults.string(forKey: kind.templatePreferenceKey))
  }

  static func resolveTemplateBaseName(
    _ template: String,
    kind: CaptureOutputKind,
    date: Date = Date(),
    context: CaptureContext = .empty,
    options: CaptureNamingOptions = .init(),
    counter: Int = 1,
    random: String = "A7D4F2"
  ) -> String {
    let timeZone = options.useUTC ? TimeZone.gmt : TimeZone.current
    var values = tokenValues(kind: kind, date: date, context: context, timeZone: timeZone)
    values["{counter}"] = String(counter)
    values["{random}"] = random
    // Interpolate once. A window title can itself contain text like "{counter}".
    let parsed = template.replacing(#/\{[a-zA-Z_.]+\}/#) { match in
      let token = String(match.output)
      // Only a slash in the template itself can request a subfolder.
      return values[token]?.replacingOccurrences(of: "/", with: "-") ?? token
    }
    let sanitizedParsed = sanitizeBaseName(parsed, removeInvalid: options.removeInvalidCharacters)
    if !sanitizedParsed.isEmpty {
      return sanitizedParsed
    }

    return fallbackName(for: kind, date: date, timeZone: timeZone)
  }

  nonisolated static func makeUniqueFileURL(in directory: URL, baseName: String, fileExtension: String) -> URL {
    var candidate = directory.appendingPathComponent("\(baseName).\(fileExtension)")
    var suffix = 2

    while FileManager.default.fileExists(atPath: candidate.path) {
      candidate = directory.appendingPathComponent("\(baseName)_\(suffix).\(fileExtension)")
      suffix += 1
    }

    return candidate
  }

  /// Date and context tokens are shared with automations. Only capture naming
  /// supplies the per-capture random value and counter.
  static func tokenValues(
    kind: CaptureOutputKind,
    date: Date,
    context: CaptureContext,
    timeZone: TimeZone = .current
  ) -> [String: String] {
    // Derive the numeric components from the same timestamp for every field.
    // Keep the user's locale for names of weekdays and months.
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = timeZone
    let parts = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
    func padded(_ value: Int?) -> String {
      String(format: "%02d", value ?? 0)
    }
    let year = String(format: "%04d", parts.year ?? 0)
    let shortYear = String(year.suffix(2))
    let month = padded(parts.month)
    let day = padded(parts.day)
    let hour = padded(parts.hour)
    let minute = padded(parts.minute)
    let second = padded(parts.second)
    let datePart = "\(year)-\(month)-\(day)"
    let timePart = "\(hour)-\(minute)-\(second)"
    let monthName = format(date, style: "MMMM", timeZone: timeZone)
    let monthShort = format(date, style: "MMM", timeZone: timeZone)
    let title = (context.sanitizedWindowTitle ?? "").replacingOccurrences(of: "/", with: "-")
    return [
      "{type}": kind.typeTokenValue,
      "{year}": year,
      "{yearShort}": shortYear,
      "{year_short}": shortYear,
      "{yy}": shortYear,
      "{month}": month,
      "{monthName}": monthName,
      "{monthShort}": monthShort,
      "{month_name}": monthName,
      "{month_short}": monthShort,
      "{day}": day,
      "{weekday}": format(date, style: "EEEE", timeZone: timeZone),
      "{hour}": hour,
      "{minute}": minute,
      "{second}": second,
      "{ampm}": format(date, style: "a", timeZone: timeZone),
      "{date}": datePart,
      "{time}": timePart,
      "{datetime}": "\(datePart)_\(timePart)",
      "{ms}": format(date, style: "SSS", timeZone: timeZone),
      "{timestamp}": String(Int(date.timeIntervalSince1970)),
      "{appName}": context.appName ?? "",
      "{app_name}": context.appName ?? "",
      "{window.title}": title,
      "{windowTitle}": title,
    ]
  }

  /// Base name made safe for the file system (`/` keeps sub-folders); empty when nothing is left.
  static func sanitizedBaseName(_ value: String) -> String {
    sanitizeBaseName(value)
  }

  private static func sanitizeBaseName(_ value: String, removeInvalid: Bool = false) -> String {
    let components = value
      .split(separator: "/", omittingEmptySubsequences: true)
      .map { sanitizePathComponent(String($0), removeInvalid: removeInvalid) }
      .filter { !$0.isEmpty }

    guard !components.isEmpty else { return "" }

    var sanitizedComponents = components
    sanitizedComponents[sanitizedComponents.count - 1] = stripKnownExtension(
      from: sanitizedComponents[sanitizedComponents.count - 1]
    )
    sanitizedComponents = sanitizedComponents.filter { !$0.isEmpty }

    return sanitizedComponents.joined(separator: "/")
  }

  private static func sanitizePathComponent(_ value: String, removeInvalid: Bool) -> String {
    var sanitized = value.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !sanitized.isEmpty else { return "" }

    sanitized = sanitized.components(separatedBy: invalidPathComponentCharacters)
      .joined(separator: removeInvalid ? "" : "_")
    sanitized = sanitized.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
    sanitized = sanitized.replacingOccurrences(of: "_{2,}", with: "_", options: .regularExpression)
    sanitized = sanitized.trimmingCharacters(in: CharacterSet(charactersIn: ". "))
    return sanitized
  }

  private static func stripKnownExtension(from component: String) -> String {
    var sanitized = component
    let pathExtension = (sanitized as NSString).pathExtension.lowercased()
    if knownExtensions.contains(pathExtension) {
      sanitized = (sanitized as NSString).deletingPathExtension
    }

    sanitized = sanitized.trimmingCharacters(in: CharacterSet(charactersIn: ". "))
    return sanitized
  }

  private static func format(_ date: Date, style: String, timeZone: TimeZone) -> String {
    let formatter = DateFormatter()
    // Pin only the calendar so date tokens always resolve to Gregorian values
    // regardless of the user's system calendar. Without this, users on a
    // Buddhist calendar (e.g. Thai `th_TH`) get the Buddhist year (e.g. 2569)
    // instead of the Gregorian year (e.g. 2026) in filenames. The locale is
    // left alone so `{monthName}`/`{monthShort}` stay localized.
    formatter.calendar = Calendar(identifier: .gregorian)
    formatter.timeZone = timeZone
    formatter.dateFormat = style
    return formatter.string(from: date)
  }

  private static func fallbackName(for kind: CaptureOutputKind, date: Date, timeZone: TimeZone) -> String {
    switch kind {
    case .screenshot:
      return "Snapzy_\(format(date, style: "yyyy-MM-dd_HH-mm-ss-SSS", timeZone: timeZone))"
    case .recording:
      return "Snapzy_Recording_\(format(date, style: "yyyy-MM-dd_HH-mm-ss", timeZone: timeZone))"
    }
  }
}
