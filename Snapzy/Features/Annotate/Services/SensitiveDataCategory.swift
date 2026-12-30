//
//  SensitiveDataCategory.swift
//  Snapzy
//

import Foundation

/// Stable raw values are also stored in automation JSON and TOML.
nonisolated enum SensitiveDataCategory: String, Codable, CaseIterable, Identifiable, Sendable {
  case emails
  case phoneNumbers
  case urls
  case ipAddresses
  /// Card numbers, expiry dates, cardholder names.
  case paymentCards
  /// Passwords, API keys, bearer and access tokens.
  case credentials
  case faces
  case people

  var id: String { rawValue }

  /// Read from the image's text; the others come from face / body detection.
  var isText: Bool {
    switch self {
    case .emails, .phoneNumbers, .urls, .ipAddresses, .paymentCards, .credentials: true
    case .faces, .people: false
    }
  }

  /// The category a detected region belongs to.
  init(_ kind: AnnotateSensitiveDataKind) {
    switch kind {
    case .email: self = .emails
    case .phoneNumber: self = .phoneNumbers
    case .url: self = .urls
    case .ipAddress: self = .ipAddresses
    case .creditCard, .paymentCardExpiration, .paymentCardholderName: self = .paymentCards
    case .credential, .accessToken: self = .credentials
    case .face: self = .faces
    case .person: self = .people
    }
  }
}

extension SensitiveDataCategory {
  @MainActor var displayName: String {
    switch self {
    case .emails: L10n.Automations.redactEmails
    case .phoneNumbers: L10n.Automations.redactPhoneNumbers
    case .urls: L10n.Automations.redactURLs
    case .ipAddresses: L10n.SelectiveRedaction.addresses
    case .paymentCards: L10n.Automations.redactPaymentCards
    case .credentials: L10n.Automations.redactCredentials
    case .faces: L10n.Automations.redactFaces
    case .people: L10n.Automations.redactPeople
    }
  }
}

/// The editor and its keyboard shortcut share one selection. An automation
/// carries its own explicit categories and never reads editor preferences.
struct EditorRedactionSelection: Equatable {
  static let initial = Self(categories: [.emails, .phoneNumbers, .urls, .ipAddresses, .paymentCards, .credentials])
  var categories: Set<SensitiveDataCategory>

  init(categories: Set<SensitiveDataCategory>) {
    self.categories = categories
  }

  init(stored: String) {
    categories = Set(stored.split(separator: ",").compactMap { SensitiveDataCategory(rawValue: String($0)) })
  }

  var stored: String {
    SensitiveDataCategory.allCases.filter(categories.contains).map(\.rawValue).joined(separator: ",")
  }

  static func current(in defaults: UserDefaults = .standard) -> Self {
    guard let value = defaults.string(forKey: PreferencesKeys.editorRedactionCategories) else { return initial }
    return Self(stored: value)
  }
}
