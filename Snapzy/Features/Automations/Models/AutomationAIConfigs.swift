//
//  AutomationAIConfigs.swift
//  Snapzy
//
//  Milestone 6 step settings: Redact (on-device Vision + pattern matching)
//  and AI Describe (`aiAnnotate`: the user's AI provider writes text about
//  the image — alt text, a summary, an answer to the prompt).
//

import Foundation

struct AutomationRedactConfig: Codable, Equatable, Sendable {
  typealias Category = SensitiveDataCategory

  enum Style: String, Codable, CaseIterable, Identifiable, Sendable {
    case pixelate
    case blur
    /// Solid black box: nothing of the original survives.
    case solid

    var id: String { rawValue }
  }

  static let defaultCategories: [Category] = [.emails, .phoneNumbers, .paymentCards, .credentials]

  /// Kept in `Category.allCases` order, without duplicates.
  var categories: [Category]
  var style: Style

  init(categories: [Category] = AutomationRedactConfig.defaultCategories, style: Style = .pixelate) {
    self.categories = Category.allCases.filter(categories.contains)
    self.style = style
  }

  private enum CodingKeys: String, CodingKey {
    case categories, style, keepIPAddresses
  }

  /// Before there was a separate switch, URL scans also covered literal IP
  /// hosts. Never reveal a host silently when loading an existing workflow.
  init(savedCategories: [Category], style: Style, keepIPAddresses: Bool) {
    var restored = savedCategories
    if restored.contains(.urls), !keepIPAddresses {
      restored.append(.ipAddresses)
    }
    self.init(categories: restored, style: style)
  }

  var keepsIPAddresses: Bool {
    categories.contains(.urls) && !categories.contains(.ipAddresses)
  }

  func encode(to encoder: Encoder) throws {
    var container = encoder.container(keyedBy: CodingKeys.self)
    try container.encode(categories, forKey: .categories)
    try container.encode(style, forKey: .style)
    if keepsIPAddresses {
      try container.encode(true, forKey: .keepIPAddresses)
    }
  }

  init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    // Unknown category names (a newer Snapzy) are dropped, not fatal.
    let raw = (try? container.decode([String].self, forKey: .categories)) ?? Self.defaultCategories.map(\.rawValue)
    self.init(
      savedCategories: raw.compactMap(Category.init(rawValue:)),
      style: container.value(.style, default: .pixelate),
      keepIPAddresses: container.value(.keepIPAddresses, default: false)
    )
  }
}

struct AutomationAIAnnotateConfig: Codable, Equatable, Sendable {
  /// Which AI answers. `nil` = the provider chosen in Settings → AI.
  enum Provider: Equatable, Sendable {
    case settings
    case endpoint(UUID)
    case cli(String)

    var persistedValue: String {
      switch self {
      case .settings: "settings"
      case .endpoint(let id): "endpoint:\(id.uuidString)"
      case .cli(let kind): "cli:\(kind)"
      }
    }

    init(persistedValue: String?) {
      switch persistedValue {
      case let value? where value.hasPrefix("endpoint:"):
        self = UUID(uuidString: String(value.dropFirst("endpoint:".count))).map(Provider.endpoint) ?? .settings
      case let value? where value.hasPrefix("cli:"):
        self = .cli(String(value.dropFirst("cli:".count)))
      default:
        self = .settings
      }
    }
  }

  static let defaultPrompt = "Write concise alt text for this screenshot."
  static let maxPromptLength = 2000
  static let timeoutSeconds = 120

  var prompt: String
  var provider: Provider

  init(prompt: String = AutomationAIAnnotateConfig.defaultPrompt, provider: Provider = .settings) {
    self.prompt = prompt
    self.provider = provider
  }

  var trimmedPrompt: String {
    String(prompt.trimmingCharacters(in: .whitespacesAndNewlines).prefix(Self.maxPromptLength))
  }

  private enum CodingKeys: String, CodingKey {
    case prompt, provider
  }

  init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    prompt = container.value(.prompt, default: Self.defaultPrompt)
    provider = Provider(persistedValue: try? container.decode(String.self, forKey: .provider))
  }

  func encode(to encoder: Encoder) throws {
    var container = encoder.container(keyedBy: CodingKeys.self)
    try container.encode(prompt, forKey: .prompt)
    try container.encode(provider.persistedValue, forKey: .provider)
  }
}
