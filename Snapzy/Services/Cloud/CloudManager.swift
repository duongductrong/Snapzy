//
//  CloudManager.swift
//  Snapzy
//
//  Singleton facade managing cloud configuration, Keychain credentials, and upload orchestration
//

import AppKit
import Combine
import Foundation
import os.log
import AVFoundation
import CoreMedia

private let logger = Logger(subsystem: "Snapzy", category: "CloudManager")

/// Central manager for cloud storage operations.
/// Acts as an Adapter/Facade — consumers don't need to know which provider is active.
@MainActor
final class CloudManager: ObservableObject {

  static let shared = CloudManager()

  // MARK: - Published State

  @Published private(set) var isConfigured: Bool = false
  @Published private(set) var providerType: CloudProviderType?
  @Published private(set) var cachedConfiguration: CloudConfiguration?
  @Published private(set) var cachedMaskedAccessKey: String = "••••••••"
  @Published var isUploading: Bool = false
  @Published var uploadProgress: Double = 0

  private enum DisplayStrings {
    static let hidden = "••••••••"
    static let storedSecurely = L10n.CloudSettings.storedSecurelyInKeychain
  }

  private enum CredentialSnapshotState {
    case value(String)
    case missing
    case unavailable
  }

  // MARK: - Init

  private init() {
    loadState()
  }

  private func loadState() {
    isConfigured = UserDefaults.standard.bool(forKey: PreferencesKeys.cloudConfigured)
    if let typeRaw = UserDefaults.standard.string(forKey: PreferencesKeys.cloudProviderType),
      let type = CloudProviderType(rawValue: typeRaw)
    {
      providerType = type
    }
    cachedConfiguration = loadConfiguration()
    cachedMaskedAccessKey = isConfigured ? DisplayStrings.storedSecurely : DisplayStrings.hidden
    DiagnosticLogger.shared.log(
      .debug,
      .cloud,
      "Cloud state loaded",
      context: [
        "configured": isConfigured ? "true" : "false",
        "provider": providerType?.rawValue ?? "none",
      ]
    )
  }

  // MARK: - Configuration

  /// Save cloud configuration and credentials.
  /// Non-sensitive config goes to UserDefaults, secrets go to Keychain.
  /// Providers without Keychain credentials (custom uploaders) skip the Keychain entirely.
  func saveConfiguration(
    _ config: CloudConfiguration,
    accessKey: String,
    secretKey: String,
    googleRefreshToken: String? = nil,
    googleAccountEmail: String? = nil
  ) throws {
    DiagnosticLogger.shared.log(
      .info,
      .cloud,
      "Cloud configuration save started",
      context: cloudContext(for: config)
    )

    if config.providerType.usesCloudCredentials {
      try saveCredentials(
        for: config,
        accessKey: accessKey,
        secretKey: secretKey,
        googleRefreshToken: googleRefreshToken
      )
    }

    let isGoogle = config.providerType == .googleDrive
    let usesObjectStorage = config.providerType.usesObjectStorage
    let hasNoBucket = config.providerType == .imgbb || config.providerType == .customHTTP
    let defaults = UserDefaults.standard
    defaults.set(config.providerType.rawValue, forKey: PreferencesKeys.cloudProviderType)
    // Google Drive and custom uploaders have no expiration.
    let finalExpireTime = isGoogle || config.providerType == .customHTTP ? CloudExpireTime.permanent : config.expireTime
    let finalBucket = hasNoBucket ? "" : config.bucket

    defaults.set(finalBucket, forKey: PreferencesKeys.cloudBucket)
    defaults.set(usesObjectStorage ? config.region : "", forKey: PreferencesKeys.cloudRegion)
    defaults.set(usesObjectStorage ? (config.endpoint ?? "") : "", forKey: PreferencesKeys.cloudEndpoint)
    defaults.set(usesObjectStorage ? (config.customDomain ?? "") : "", forKey: PreferencesKeys.cloudCustomDomain)
    defaults.set(config.usesVirtualHostedStyle, forKey: PreferencesKeys.cloudVirtualHostedStyle)
    defaults.set(finalExpireTime.rawValue, forKey: PreferencesKeys.cloudExpireTime)
    if isGoogle,
      let normalizedEmail = googleAccountEmail?
        .trimmingCharacters(in: .whitespacesAndNewlines)
        .lowercased(),
      !normalizedEmail.isEmpty
    {
      defaults.set(normalizedEmail, forKey: PreferencesKeys.cloudGoogleAccountEmail)
    } else {
      defaults.removeObject(forKey: PreferencesKeys.cloudGoogleAccountEmail)
    }
    defaults.set(true, forKey: PreferencesKeys.cloudConfigured)

    // Update state
    isConfigured = true
    providerType = config.providerType

    let finalConfig = CloudConfiguration(
      providerType: config.providerType,
      bucket: finalBucket,
      region: usesObjectStorage ? config.region : "",
      endpoint: usesObjectStorage ? config.endpoint : nil,
      customDomain: usesObjectStorage ? config.customDomain : nil,
      expireTime: finalExpireTime,
      virtualHostedStyle: config.usesVirtualHostedStyle
    )
    cachedConfiguration = finalConfig
    cachedMaskedAccessKey = config.providerType.usesCloudCredentials
      ? accessKeySummary(for: accessKey) : DisplayStrings.hidden
    CloudUsageService.shared.invalidateCache()

    logger.info("Cloud configuration saved: \(config.providerType.displayName)")
    DiagnosticLogger.shared.log(
      .info,
      .cloud,
      "Cloud configuration saved",
      context: cloudContext(for: finalConfig)
    )
  }

  /// Selects a custom uploader as the Cloud destination and marks Cloud configured
  /// through `saveConfiguration`. Nothing goes to the Keychain: uploader definitions hold
  /// only `{secret:NAME}` references.
  func saveCustomUploaderConfiguration(uploaderID: UUID) throws {
    guard CustomUploaderStore.shared.uploader(id: uploaderID) != nil else {
      throw CustomUploaderError.uploaderNotFound
    }
    UserDefaults.standard.set(uploaderID.uuidString, forKey: PreferencesKeys.cloudCustomUploaderID)
    try saveConfiguration(
      CloudConfiguration(
        providerType: .customHTTP,
        bucket: "",
        region: "",
        endpoint: nil,
        customDomain: nil,
        expireTime: .permanent
      ),
      accessKey: "",
      secretKey: ""
    )
  }

  /// Writes the provider's Keychain items, restoring the previous values if any write fails.
  private func saveCredentials(
    for config: CloudConfiguration,
    accessKey: String,
    secretKey: String,
    googleRefreshToken: String?
  ) throws {
    let isGoogle = config.providerType == .googleDrive
    let items = Self.credentialItems(for: config.providerType)
    let accessItem = items.access
    let secretItem = items.secret

    let accessKeySnapshot = snapshotCredential(item: accessItem, context: "saveConfiguration.snapshot.accessKey")
    let secretKeySnapshot = secretItem.map {
      snapshotCredential(item: $0, context: "saveConfiguration.snapshot.secretKey")
    }
    let googleRefreshTokenSnapshot = isGoogle ? snapshotCredential(item: .googleRefreshToken, context: "saveConfiguration.snapshot.googleRefreshToken") : nil

    do {
      try saveToKeychain(item: accessItem, value: accessKey)
      if let secretItem {
        try saveToKeychain(item: secretItem, value: secretKey)
      }
      if isGoogle, let refreshToken = googleRefreshToken {
        try saveToKeychain(item: .googleRefreshToken, value: refreshToken)
      }
    } catch {
      rollbackCredentialWrite(
        accessItem: accessItem,
        secretItem: secretItem,
        accessKeySnapshot: accessKeySnapshot,
        secretKeySnapshot: secretKeySnapshot,
        googleRefreshTokenSnapshot: googleRefreshTokenSnapshot
      )
      DiagnosticLogger.shared.logError(
        .cloud,
        error,
        "Cloud credential save failed; rollback attempted",
        context: cloudContext(for: config)
      )
      throw error
    }
  }

  /// Apply lifecycle expiration rule using explicit credentials before persistence.
  /// A permanent setting only calls the lifecycle API to remove the rule a
  /// previously saved expiring setting installed; otherwise it is skipped.
  func applyLifecycleRule(
    config: CloudConfiguration,
    accessKey: String,
    secretKey: String
  ) async throws {
    // imgbb sends expiration with each upload and Google Drive has none: no bucket rule to write.
    guard config.providerType.usesObjectStorage else { return }

    if config.expireTime.isPermanent {
      guard let previous = loadConfiguration(), !previous.expireTime.isPermanent else {
        logger.info("Skipping lifecycle rule — expiration is permanent")
        return
      }
    }

    let provider = try createProvider(config: config, accessKey: accessKey, secretKey: secretKey)
    do {
      if let days = config.expireTime.days {
        try await provider.setExpiration(days: days)
        logger.info("Lifecycle rule applied: \(days) days")
        DiagnosticLogger.shared.log(
          .info,
          .cloud,
          "Cloud lifecycle rule applied",
          context: cloudContext(for: config, extra: ["days": "\(days)"])
        )
      } else {
        try await provider.removeExpiration()
        logger.info("Lifecycle rule removed (permanent)")
        DiagnosticLogger.shared.log(
          .info,
          .cloud,
          "Cloud lifecycle rule removed",
          context: cloudContext(for: config)
        )
      }
    } catch {
      DiagnosticLogger.shared.logError(
        .cloud,
        error,
        "Cloud lifecycle rule update failed",
        context: cloudContext(for: config)
      )
      throw error
    }
  }

  /// Load the current cloud configuration (non-sensitive parts from UserDefaults).
  func loadConfiguration() -> CloudConfiguration? {
    guard isConfigured else { return nil }
    let defaults = UserDefaults.standard

    guard
      let typeRaw = defaults.string(forKey: PreferencesKeys.cloudProviderType),
      let type = CloudProviderType(rawValue: typeRaw)
    else {
      DiagnosticLogger.shared.log(
        .warning,
        .cloud,
        "Cloud configuration could not be loaded because provider type is missing or invalid",
        context: ["configured": isConfigured ? "true" : "false"]
      )
      return nil
    }

    let bucket = defaults.string(forKey: PreferencesKeys.cloudBucket) ?? ""
    let region = defaults.string(forKey: PreferencesKeys.cloudRegion) ?? ""
    let endpoint = defaults.string(forKey: PreferencesKeys.cloudEndpoint)
    let customDomain = defaults.string(forKey: PreferencesKeys.cloudCustomDomain)
    let expireRaw = defaults.string(forKey: PreferencesKeys.cloudExpireTime) ?? CloudExpireTime.day7.rawValue
    // Use standard init first, fallback to legacy migration for old hour/minute values
    let expireTime = CloudExpireTime(rawValue: expireRaw) ?? CloudExpireTime(legacyRawValue: expireRaw)

    return CloudConfiguration(
      providerType: type,
      bucket: bucket,
      region: region,
      endpoint: (endpoint?.isEmpty ?? true) ? nil : endpoint,
      customDomain: (customDomain?.isEmpty ?? true) ? nil : customDomain,
      expireTime: expireTime,
      virtualHostedStyle: defaults.bool(forKey: PreferencesKeys.cloudVirtualHostedStyle)
    )
  }

  /// Load masked access key for display (e.g. "AKIA••••WXYZ")
  func maskedAccessKey() -> String {
    guard providerType?.usesCloudCredentials ?? true else { return DisplayStrings.hidden }
    let item = Self.credentialItems(for: providerType ?? .awsS3).access
    guard let key = loadFromKeychain(item: item, context: "maskedAccessKey") else {
      return isConfigured ? DisplayStrings.storedSecurely : DisplayStrings.hidden
    }
    return accessKeySummary(for: key)
  }

  /// Refresh non-sensitive cloud summary for UI display without forcing a keychain read.
  func refreshCloudSummaryForDisplay() {
    cachedConfiguration = loadConfiguration()
    cachedMaskedAccessKey = isConfigured ? cachedMaskedAccessKey : DisplayStrings.hidden
  }

  func reloadStateFromDefaults() {
    loadState()
  }

  /// Load masked endpoint for display (e.g. "https://0ef6••••e2ca.r2.cloudflarestorage.com")
  func maskedEndpoint() -> String {
    guard let config = cachedConfiguration,
      let endpoint = config.endpoint, !endpoint.isEmpty
    else { return "••••••••" }

    // Try to mask the host portion while keeping scheme and domain suffix visible
    guard let url = URL(string: endpoint), let host = url.host else {
      // Fallback: mask middle of the raw string
      guard endpoint.count > 12 else { return "••••••••" }
      let prefix = String(endpoint.prefix(8))
      let suffix = String(endpoint.suffix(4))
      return "\(prefix)••••\(suffix)"
    }

    let hostParts = host.split(separator: ".")
    if hostParts.count >= 2 {
      // Mask the first subdomain (typically account ID), keep domain suffix
      let subdomain = String(hostParts[0])
      let domainSuffix = hostParts.dropFirst().joined(separator: ".")
      let maskedSub: String
      if subdomain.count > 8 {
        maskedSub = "\(subdomain.prefix(4))••••\(subdomain.suffix(4))"
      } else {
        maskedSub = "••••••••"
      }
      let scheme = url.scheme ?? "https"
      return "\(scheme)://\(maskedSub).\(domainSuffix)"
    }

    // Single-part host (e.g. localhost) — show as-is, no masking needed
    let scheme = url.scheme ?? "https"
    return "\(scheme)://\(host)"
  }

  /// Load the full access key (for edit mode)
  func loadAccessKey() -> String {
    loadFromKeychain(item: .accessKey, context: "loadAccessKey") ?? ""
  }

  /// Load the full secret key (for edit mode)
  func loadSecretKey() -> String {
    loadFromKeychain(item: .secretKey, context: "loadSecretKey") ?? ""
  }

  /// Load the imgbb API key (for edit mode)
  func loadImgbbAPIKey() -> String {
    loadFromKeychain(item: .imgbbAPIKey, context: "loadImgbbAPIKey") ?? ""
  }

  /// Load the Google Drive refresh token
  func loadGoogleRefreshToken() -> String? {
    loadFromKeychain(item: .googleRefreshToken, context: "loadGoogleRefreshToken")
  }

  /// Save the Google Drive refresh token
  func saveGoogleRefreshToken(_ token: String) throws {
    try saveToKeychain(item: .googleRefreshToken, value: token)
  }

  /// Load the Google Drive Client ID
  func loadGoogleClientId() -> String {
    loadFromKeychain(item: .googleClientId, context: "loadGoogleClientId") ?? ""
  }

  /// Load the Google Drive Client Secret
  func loadGoogleClientSecret() -> String {
    loadFromKeychain(item: .googleClientSecret, context: "loadGoogleClientSecret") ?? ""
  }

  /// Load the normalized Google Drive account email stored at authorization/validation time.
  func loadGoogleAccountEmail() -> String? {
    guard let email = UserDefaults.standard.string(forKey: PreferencesKeys.cloudGoogleAccountEmail)?
      .trimmingCharacters(in: .whitespacesAndNewlines)
      .lowercased(),
      !email.isEmpty
    else {
      return nil
    }
    return email
  }

  /// Create an in-memory snapshot of the current cloud configuration for transfer export.
  func exportTransferPayload() throws -> CloudCredentialTransferPayload {
    // Custom uploaders live in Settings and their secrets in the automation secret store;
    // an archive of Keychain credentials has nothing to carry for them.
    if let configuration = loadConfiguration(), !configuration.providerType.usesCloudCredentials {
      throw CustomUploaderError.transferUnsupported
    }
    guard let configuration = loadConfiguration(),
      let credentials = loadCredentialPair(context: "exportTransferPayload")
    else {
      DiagnosticLogger.shared.log(.warning, .cloud, "Cloud credential export failed because cloud is not configured")
      throw CloudError.notConfigured
    }

    DiagnosticLogger.shared.log(
      .info,
      .cloud,
      "Cloud credential export payload prepared",
      context: cloudContext(for: configuration)
    )

    let isGoogle = configuration.providerType == .googleDrive
    let googleClientId = isGoogle ? credentials.accessKey : nil
    let googleClientSecret = isGoogle ? credentials.secretKey : nil
    let googleRefreshToken = isGoogle ? loadGoogleRefreshToken() : nil

    return CloudCredentialTransferPayload(
      configuration: configuration,
      accessKey: credentials.accessKey,
      secretKey: credentials.secretKey,
      googleClientId: googleClientId,
      googleClientSecret: googleClientSecret,
      googleRefreshToken: googleRefreshToken,
      shareLinkStyle: configuration.providerType.usesObjectStorage ? CloudShareLinkStyle.stored().rawValue : nil
    )
  }

  /// Clear all cloud configuration and credentials
  func clearConfiguration() {
    deleteFromKeychain(item: .accessKey)
    deleteFromKeychain(item: .secretKey)
    deleteFromKeychain(item: .googleClientId)
    deleteFromKeychain(item: .googleClientSecret)
    deleteFromKeychain(item: .googleRefreshToken)
    deleteFromKeychain(item: .imgbbAPIKey)

    CloudPasswordService.shared.removePassword()

    Self.clearConfigurationDefaults(UserDefaults.standard)

    isConfigured = false
    providerType = nil
    cachedConfiguration = nil
    cachedMaskedAccessKey = DisplayStrings.hidden
    CloudUsageService.shared.invalidateCache()

    logger.info("Cloud configuration cleared")
    DiagnosticLogger.shared.log(.info, .cloud, "Cloud configuration cleared")
  }

  /// Removes the non-secret cloud settings that belong to the configured bucket.
  /// The uploads window position is a UI preference and survives a reset.
  static func clearConfigurationDefaults(_ defaults: UserDefaults) {
    defaults.removeObject(forKey: PreferencesKeys.cloudProviderType)
    defaults.removeObject(forKey: PreferencesKeys.cloudBucket)
    defaults.removeObject(forKey: PreferencesKeys.cloudRegion)
    defaults.removeObject(forKey: PreferencesKeys.cloudEndpoint)
    defaults.removeObject(forKey: PreferencesKeys.cloudCustomDomain)
    defaults.removeObject(forKey: PreferencesKeys.cloudVirtualHostedStyle)
    defaults.removeObject(forKey: PreferencesKeys.cloudExpireTime)
    defaults.removeObject(forKey: PreferencesKeys.cloudShareLinkStyle)
    defaults.removeObject(forKey: PreferencesKeys.cloudCustomUploaderID)
    defaults.removeObject(forKey: PreferencesKeys.cloudGoogleAccountEmail)
    defaults.set(false, forKey: PreferencesKeys.cloudConfigured)
    defaults.removeObject(forKey: PreferencesKeys.cloudPasswordSkipped)
  }

  // MARK: - Provider Factory

  /// Create the active cloud provider from saved configuration.
  func createProvider() -> CloudProvider? {
    guard let config = loadConfiguration() else {
      DiagnosticLogger.shared.log(.warning, .cloud, "Cloud provider creation skipped; configuration missing")
      return nil
    }
    // Custom uploaders have no Keychain credentials to load.
    if config.providerType == .customHTTP {
      return CustomHTTPCloudProvider(uploaderID: CustomHTTPCloudProvider.storedUploaderID())
    }
    guard let credentials = loadCredentialPair(context: "createProvider")
    else {
      DiagnosticLogger.shared.log(
        .warning,
        .cloud,
        "Cloud provider creation skipped; credentials unavailable",
        context: cloudContext(for: config)
      )
      return nil
    }

    return try? createProvider(
      config: config,
      accessKey: credentials.accessKey,
      secretKey: credentials.secretKey,
      googleAccountEmail: config.providerType == .googleDrive ? loadGoogleAccountEmail() : nil
    )
  }

  private func createProvider(
    config: CloudConfiguration,
    accessKey: String,
    secretKey: String,
    googleRefreshToken: String? = nil,
    googleAccountEmail: String? = nil
  ) throws -> CloudProvider {
    switch config.providerType {
    case .awsS3:
      return try S3CloudProvider(config: config, accessKey: accessKey, secretKey: secretKey)
    case .cloudflareR2:
      return try R2CloudProvider(config: config, accessKey: accessKey, secretKey: secretKey)
    case .googleDrive:
      let refreshToken = googleRefreshToken ?? loadGoogleRefreshToken() ?? ""
      return GoogleDriveCloudProvider(
        clientId: accessKey,
        clientSecret: secretKey,
        refreshToken: refreshToken,
        folderName: config.bucket,
        knownAccountEmail: googleAccountEmail
      )
    case .imgbb:
      return ImgbbCloudProvider(apiKey: accessKey)
    case .customHTTP:
      return CustomHTTPCloudProvider(uploaderID: CustomHTTPCloudProvider.storedUploaderID())
    }
  }

  /// Keychain items holding a provider's credentials. imgbb has a single API key, so no secret item.
  /// Custom uploaders store nothing here (`usesCloudCredentials == false`); callers skip them, and
  /// the S3 access item returned for them is never read or written.
  static func credentialItems(
    for providerType: CloudProviderType
  ) -> (access: CloudKeychainItem, secret: CloudKeychainItem?) {
    switch providerType {
    case .awsS3, .cloudflareR2:
      return (.accessKey, .secretKey)
    case .googleDrive:
      return (.googleClientId, .googleClientSecret)
    case .imgbb:
      return (.imgbbAPIKey, nil)
    case .customHTTP:
      return (.accessKey, nil)
    }
  }

  private func loadCredentialPair(context: String) -> (accessKey: String, secretKey: String)? {
    let providerType = UserDefaults.standard.string(forKey: PreferencesKeys.cloudProviderType)
      .flatMap(CloudProviderType.init(rawValue:)) ?? .awsS3
    let items = Self.credentialItems(for: providerType)

    let accessContext = "\(context).accessKey"
    let secretContext = "\(context).secretKey"
    let accessOutcome = CloudKeychainStore.read(item: items.access, context: accessContext)
    // A provider with a single key reads as an empty secret, so "missing" means the key is missing.
    let secretOutcome = items.secret.map { CloudKeychainStore.read(item: $0, context: secretContext) }
      ?? (isItemNotFound(accessOutcome) ? .itemNotFound : .success(""))

    if case .itemNotFound = accessOutcome,
      case .itemNotFound = secretOutcome,
      isConfigured
    {
      logger.error(
        "Cloud configuration references missing credentials [\(context, privacy: .public)]. Clearing stale configuration."
      )
      DiagnosticLogger.shared.log(
        .error,
        .cloud,
        "Cloud configuration references missing credentials; clearing stale configuration",
        context: ["operation": context]
      )
      clearConfiguration()
      return nil
    }

    guard let accessKey = value(from: accessOutcome, context: accessContext),
      let secretKey = value(from: secretOutcome, context: secretContext)
    else { return nil }
    return (accessKey, secretKey)
  }

  private func isItemNotFound(_ outcome: CloudKeychainReadOutcome) -> Bool {
    if case .itemNotFound = outcome { return true }
    return false
  }

  private func accessKeySummary(for accessKey: String) -> String {
    guard accessKey.count > 8 else { return DisplayStrings.storedSecurely }
    let prefix = String(accessKey.prefix(4))
    let suffix = String(accessKey.suffix(4))
    return "\(prefix)••••\(suffix)"
  }

  private func snapshotCredential(item: CloudKeychainItem, context: String) -> CredentialSnapshotState {
    switch CloudKeychainStore.read(item: item, context: context) {
    case .success(let value):
      return .value(value)
    case .itemNotFound:
      return .missing
    case .authRequired(let status):
      logger.notice("Keychain auth required (\(status, privacy: .public)) [\(context, privacy: .public)]")
      DiagnosticLogger.shared.log(
        .warning,
        .cloud,
        "Cloud keychain snapshot requires authentication",
        context: ["operation": context, "status": "\(status)"]
      )
      return .unavailable
    case .interactionNotAllowed:
      logger.notice("Keychain interaction not allowed [\(context, privacy: .public)]")
      DiagnosticLogger.shared.log(
        .warning,
        .cloud,
        "Cloud keychain snapshot interaction not allowed",
        context: ["operation": context]
      )
      return .unavailable
    case .error(let status):
      logger.error("Keychain read failed (\(status, privacy: .public)) [\(context, privacy: .public)]")
      DiagnosticLogger.shared.log(
        .error,
        .cloud,
        "Cloud keychain snapshot read failed",
        context: ["operation": context, "status": "\(status)"]
      )
      return .unavailable
    }
  }

  private func rollbackCredentialWrite(
    accessItem: CloudKeychainItem,
    secretItem: CloudKeychainItem?,
    accessKeySnapshot: CredentialSnapshotState,
    secretKeySnapshot: CredentialSnapshotState?,
    googleRefreshTokenSnapshot: CredentialSnapshotState?
  ) {
    restoreCredential(item: accessItem, snapshot: accessKeySnapshot, context: "saveConfiguration.rollback.accessKey")
    if let secretItem, let secretKeySnapshot {
      restoreCredential(item: secretItem, snapshot: secretKeySnapshot, context: "saveConfiguration.rollback.secretKey")
    }
    if let googleRefreshTokenSnapshot = googleRefreshTokenSnapshot {
      restoreCredential(item: .googleRefreshToken, snapshot: googleRefreshTokenSnapshot, context: "saveConfiguration.rollback.googleRefreshToken")
    }
  }

  private func restoreCredential(
    item: CloudKeychainItem,
    snapshot: CredentialSnapshotState,
    context: String
  ) {
    switch snapshot {
    case .value(let value):
      do {
        try saveToKeychain(item: item, value: value)
      } catch {
        logger.error(
          "Keychain rollback write failed [\(context, privacy: .public)]: \(error.localizedDescription)"
        )
        DiagnosticLogger.shared.logError(
          .cloud,
          error,
          "Cloud keychain rollback write failed",
          context: ["operation": context, "item": keychainItemName(item)]
        )
      }
    case .missing:
      deleteFromKeychain(item: item, context: context)
    case .unavailable:
      logger.notice("Keychain rollback skipped due unavailable snapshot [\(context, privacy: .public)]")
      DiagnosticLogger.shared.log(
        .warning,
        .cloud,
        "Cloud keychain rollback skipped due unavailable snapshot",
        context: ["operation": context, "item": keychainItemName(item)]
      )
    }
  }

  /// Validate credentials using in-memory values before persistence.
  /// Returns the resolved Google account email when validating Google Drive, if available.
  @discardableResult
  func validateCredentials(
    config: CloudConfiguration,
    accessKey: String,
    secretKey: String,
    googleRefreshToken: String? = nil,
    googleAccountEmail: String? = nil
  ) async throws -> String? {
    let provider = try createProvider(
      config: config,
      accessKey: accessKey,
      secretKey: secretKey,
      googleRefreshToken: googleRefreshToken,
      googleAccountEmail: googleAccountEmail
    )
    DiagnosticLogger.shared.log(
      .info,
      .cloud,
      "Cloud credential validation started",
      context: cloudContext(for: config)
    )
    do {
      try await provider.validate()
      DiagnosticLogger.shared.log(
        .info,
        .cloud,
        "Cloud credential validation succeeded",
        context: cloudContext(for: config)
      )
      return (provider as? GoogleDriveCloudProvider)?.resolvedAccountEmail
    } catch {
      DiagnosticLogger.shared.logError(
        .cloud,
        error,
        "Cloud credential validation failed",
        context: cloudContext(for: config)
      )
      throw error
    }
  }

  // MARK: - Upload

  /// Upload a file to the configured cloud provider.
  /// Updates `isUploading` and `uploadProgress` for UI binding.
  /// - Parameter existingKey: If provided, overwrites existing cloud object with same key
  func upload(fileURL: URL, existingKey: String? = nil) async throws -> CloudUploadResult {
    guard let provider = createProvider(),
      let config = loadConfiguration()
    else {
      DiagnosticLogger.shared.log(
        .warning,
        .cloud,
        "Cloud upload requested while provider is not configured",
        context: ["fileName": fileURL.lastPathComponent]
      )
      throw CloudError.notConfigured
    }
    let pinnedGoogleEmail = config.providerType == .googleDrive ? loadGoogleAccountEmail() : nil

    let contentType = mimeType(for: fileURL)
    DiagnosticLogger.shared.log(
      .info,
      .cloud,
      "Cloud upload started",
      context: cloudContext(
        for: config,
        extra: [
          "fileName": fileURL.lastPathComponent,
          "contentType": contentType,
          "hasExistingKey": existingKey == nil ? "false" : "true",
        ]
      )
    )

    isUploading = true
    uploadProgress = 0
    defer {
      isUploading = false
    }

    do {
      let result = try await provider.upload(
        fileURL: fileURL,
        contentType: contentType,
        expireTime: config.expireTime,
        existingKey: existingKey,
        progress: { [weak self] progress in
          DispatchQueue.main.async {
            self?.uploadProgress = progress
          }
        }
      )

      // Backfill Google account email once for upgraded installs lacking a cached value.
      let resolvedGoogleEmail = (provider as? GoogleDriveCloudProvider)?.resolvedAccountEmail ?? pinnedGoogleEmail
      if config.providerType == .googleDrive,
        let email = (provider as? GoogleDriveCloudProvider)?.resolvedAccountEmail,
        isConfigured,
        providerType == .googleDrive,
        loadGoogleAccountEmail() == nil
      {
        UserDefaults.standard.set(email, forKey: PreferencesKeys.cloudGoogleAccountEmail)
      }

      // Record in history
      let recordId = UUID()
      let record = CloudUploadRecord(
        id: recordId,
        fileName: fileURL.lastPathComponent,
        publicURL: result.publicURL,
        key: result.key,
        fileSize: result.fileSize,
        uploadedAt: result.uploadedAt,
        providerType: provider.providerType,
        expireTime: config.expireTime,
        contentType: contentType,
        deleteURL: result.deleteURL,
        destinationID: config.uploadDestinationID(googleAccountEmail: resolvedGoogleEmail)
      )
      CloudUploadHistoryStore.shared.add(record)

      // Generate thumbnail for image or video uploads
      if contentType.hasPrefix("image/") {
        saveThumbnail(from: fileURL, recordId: recordId)
      } else if contentType.hasPrefix("video/") {
        saveVideoThumbnail(from: fileURL, recordId: recordId)
      }

      logger.info("Upload completed: \(result.publicURL.absoluteString)")
      DiagnosticLogger.shared.log(
        .info,
        .cloud,
        "Cloud upload completed",
        context: cloudContext(
          for: config,
          extra: [
            "fileName": fileURL.lastPathComponent,
            "contentType": contentType,
            "fileSize": "\(result.fileSize)",
          ]
        )
      )
      return result
    } catch {
      logger.error("Upload failed: \(error.localizedDescription)")
      DiagnosticLogger.shared.logError(
        .cloud,
        error,
        "Cloud upload failed",
        context: cloudContext(
          for: config,
          extra: [
            "fileName": fileURL.lastPathComponent,
            "contentType": contentType,
            "hasExistingKey": existingKey == nil ? "false" : "true",
          ]
        )
      )
      throw error
    }
  }

  // MARK: - Delete

  struct BulkDeleteResult: Equatable {
    let deletedCount: Int
    let keptWebOnlyCount: Int
  }

  /// Delete a single object from cloud storage and remove local record.
  func deleteFromCloud(record: CloudUploadRecord) async throws {
    if !record.providerType.supportsRemoteDelete {
      removeRecordWithDeletePage(record)
      return
    }

    guard let config = loadConfiguration() else {
      DiagnosticLogger.shared.log(.warning, .cloud, "Cloud delete requested while provider is not configured")
      throw CloudError.notConfigured
    }

    let googleEmail = config.providerType == .googleDrive ? loadGoogleAccountEmail() : nil
    guard record.belongs(to: config, googleAccountEmail: googleEmail) else {
      DiagnosticLogger.shared.log(
        .warning,
        .cloud,
        "Cloud delete blocked; upload destination could not be verified",
        context: [
          "recordProvider": record.providerType.rawValue,
          "activeProvider": config.providerType.rawValue,
          "hasDestinationID": record.destinationID == nil ? "false" : "true",
          "fileName": record.fileName,
        ]
      )
      throw CloudError.unverifiableUploadDestination
    }

    guard let provider = createProvider() else {
      DiagnosticLogger.shared.log(.warning, .cloud, "Cloud delete requested while provider is not configured")
      throw CloudError.notConfigured
    }

    DiagnosticLogger.shared.log(
      .info,
      .cloud,
      "Cloud delete started",
      context: [
        "provider": record.providerType.rawValue,
        "fileName": record.fileName,
        "contentType": record.contentType ?? "unknown",
      ]
    )
    do {
      try await provider.delete(key: record.key)
      CloudUploadHistoryStore.shared.remove(id: record.id)
      cleanupThumbnail(recordId: record.id)
      logger.info("Deleted from cloud: \(record.key)")
      DiagnosticLogger.shared.log(
        .info,
        .cloud,
        "Cloud delete completed",
        context: ["provider": record.providerType.rawValue, "fileName": record.fileName]
      )
    } catch {
      DiagnosticLogger.shared.logError(
        .cloud,
        error,
        "Cloud delete failed",
        context: ["provider": record.providerType.rawValue, "fileName": record.fileName]
      )
      throw error
    }
  }

  /// Delete a cloud object by key only.
  /// Also removes matching records from upload history and cleans up their thumbnails.
  /// Used for background cleanup when re-uploading with a new key.
  func deleteByKey(key: String) async throws {
    guard let config = loadConfiguration() else {
      DiagnosticLogger.shared.log(.warning, .cloud, "Cloud delete-by-key requested while provider is not configured")
      throw CloudError.notConfigured
    }
    // imgbb and custom uploaders can't delete through an API, so the old upload stays online
    // after a re-upload. Keep its history row: it holds the only link to the delete page.
    guard config.providerType.supportsRemoteDelete else {
      DiagnosticLogger.shared.log(
        .info,
        .cloud,
        "Cloud delete-by-key skipped; provider has no delete API, history kept",
        context: ["provider": config.providerType.rawValue]
      )
      return
    }

    let history = CloudUploadHistoryStore.shared
    let matches = history.records(forKey: key)
    let googleEmail = config.providerType == .googleDrive ? loadGoogleAccountEmail() : nil
    guard !matches.isEmpty,
      matches.allSatisfy({ $0.belongs(to: config, googleAccountEmail: googleEmail) })
    else {
      DiagnosticLogger.shared.log(
        .warning,
        .cloud,
        "Cloud delete-by-key blocked; upload destination could not be verified",
        context: [
          "provider": config.providerType.rawValue,
          "matchCount": "\(matches.count)",
        ]
      )
      throw CloudError.unverifiableUploadDestination
    }

    guard let provider = createProvider() else {
      DiagnosticLogger.shared.log(.warning, .cloud, "Cloud delete-by-key requested while provider is not configured")
      throw CloudError.notConfigured
    }

    do {
      try await provider.delete(key: key)
      for match in matches {
        history.remove(id: match.id)
        cleanupThumbnail(recordId: match.id)
      }
      logger.info("Deleted old cloud object: \(key)")
      DiagnosticLogger.shared.log(.info, .cloud, "Cloud delete-by-key completed")
    } catch {
      DiagnosticLogger.shared.logError(.cloud, error, "Cloud delete-by-key failed")
      throw error
    }
  }

  /// Remove a single record from local history without making any remote cloud request.
  func removeFromHistoryOnly(record: CloudUploadRecord) {
    CloudUploadHistoryStore.shared.remove(id: record.id)
    cleanupThumbnail(recordId: record.id)
    DiagnosticLogger.shared.log(
      .info,
      .cloud,
      "Cloud record removed from local history only",
      context: ["provider": record.providerType.rawValue, "fileName": record.fileName]
    )
  }

  /// Clear all local cloud upload history records and their thumbnails without touching remote objects.
  func clearLocalHistory() {
    let existing = CloudUploadHistoryStore.shared.records
    for record in existing {
      cleanupThumbnail(recordId: record.id)
    }
    CloudUploadHistoryStore.shared.removeAll()
    DiagnosticLogger.shared.log(
      .info,
      .cloud,
      "Cloud upload local history cleared",
      context: ["recordCount": "\(existing.count)"]
    )
  }

  /// Pin the provider and destination for the whole operation, even if preferences change mid-flight.
  /// Removes only records whose remote delete succeeded; failures, foreign/legacy records, web-only
  /// records, and concurrent new uploads remain in history.
  @discardableResult
  func deleteAllFromCloud(records: [CloudUploadRecord]) async throws -> BulkDeleteResult {
    let remoteCandidateCount = records.filter { $0.providerType.supportsRemoteDelete }.count
    if remoteCandidateCount == 0 {
      DiagnosticLogger.shared.log(
        .info,
        .cloud,
        "Bulk cloud delete skipped; all records use web-only deletion",
        context: ["recordCount": "\(records.count)"]
      )
      return BulkDeleteResult(deletedCount: 0, keptWebOnlyCount: records.count)
    }

    guard let config = loadConfiguration() else {
      DiagnosticLogger.shared.log(.warning, .cloud, "Bulk cloud delete requested while provider is not configured")
      throw CloudError.notConfigured
    }

    let googleEmail = config.providerType == .googleDrive ? loadGoogleAccountEmail() : nil
    let hasVerifiableRecord = records.contains {
      $0.providerType.supportsRemoteDelete && $0.belongs(to: config, googleAccountEmail: googleEmail)
    }
    let provider: CloudProvider?
    if hasVerifiableRecord {
      guard let created = createProvider() else {
        DiagnosticLogger.shared.log(.warning, .cloud, "Bulk cloud delete requested while provider is not configured")
        throw CloudError.notConfigured
      }
      provider = created
    } else {
      provider = nil
    }

    DiagnosticLogger.shared.log(
      .info,
      .cloud,
      "Bulk cloud delete started",
      context: ["recordCount": "\(records.count)"]
    )

    var deletedCount = 0
    var failedCount = 0
    let keptWebOnlyCount = records.count - remoteCandidateCount
    do {
      let result = try await Self.deleteUploads(
        records,
        from: config,
        googleAccountEmail: googleEmail,
        delete: { key in
          guard let provider else { throw CloudError.notConfigured }
          try await provider.delete(key: key)
        },
        didDelete: { id in
          deletedCount += 1
          CloudUploadHistoryStore.shared.remove(id: id)
          cleanupThumbnail(recordId: id)
        },
        onItemError: { record, error in
          failedCount += 1
          logger.error("Failed to delete \(record.key): \(error.localizedDescription)")
          DiagnosticLogger.shared.logError(
            .cloud,
            error,
            "Cloud item delete failed during bulk delete",
            context: ["provider": record.providerType.rawValue, "fileName": record.fileName]
          )
        }
      )
      logger.info("Bulk delete completed: \(result.deletedCount)/\(records.count) deleted, \(result.keptWebOnlyCount) web-only kept")
      DiagnosticLogger.shared.log(
        .info,
        .cloud,
        "Bulk cloud delete completed",
        context: [
          "recordCount": "\(records.count)",
          "deletedCount": "\(result.deletedCount)",
          "failedCount": "0",
          "keptWebOnlyCount": "\(result.keptWebOnlyCount)",
        ]
      )
      return result
    } catch {
      logger.info("Bulk delete finished with errors: \(deletedCount)/\(records.count) deleted, \(failedCount) failed")
      DiagnosticLogger.shared.log(
        .warning,
        .cloud,
        "Bulk cloud delete completed with failures",
        context: [
          "recordCount": "\(records.count)",
          "deletedCount": "\(deletedCount)",
          "failedCount": "\(failedCount)",
          "keptWebOnlyCount": "\(keptWebOnlyCount)",
        ]
      )
      throw error
    }
  }

  @discardableResult
  static func deleteUploads(
    _ records: [CloudUploadRecord],
    from config: CloudConfiguration,
    googleAccountEmail: String? = nil,
    delete: (String) async throws -> Void,
    didDelete: (UUID) -> Void,
    onItemError: ((CloudUploadRecord, Error) -> Void)? = nil
  ) async throws -> BulkDeleteResult {
    var lastError: Error?
    var deletedCount = 0
    var keptWebOnlyCount = 0

    for record in records {
      try Task.checkCancellation()
      // Keep web-only uploads and their delete links. Clear History is separate.
      guard record.providerType.supportsRemoteDelete else {
        keptWebOnlyCount += 1
        continue
      }
      guard record.belongs(to: config, googleAccountEmail: googleAccountEmail) else {
        let error = CloudError.unverifiableUploadDestination
        onItemError?(record, error)
        lastError = error
        continue
      }
      do {
        try await delete(record.key)
        didDelete(record.id)
        deletedCount += 1
      } catch is CancellationError {
        throw CancellationError()
      } catch {
        onItemError?(record, error)
        lastError = error
      }
    }

    if let lastError { throw lastError }
    return BulkDeleteResult(deletedCount: deletedCount, keptWebOnlyCount: keptWebOnlyCount)
  }

  /// imgbb and custom uploaders can only delete through the web page returned at upload.
  /// Open that page (if any) so the user can confirm there, and drop the local record.
  private func removeRecordWithDeletePage(_ record: CloudUploadRecord) {
    if let deleteURL = record.deleteURL {
      NSWorkspace.shared.open(deleteURL)
    }
    CloudUploadHistoryStore.shared.remove(id: record.id)
    cleanupThumbnail(recordId: record.id)
    DiagnosticLogger.shared.log(
      .info,
      .cloud,
      "Cloud record removed; delete page opened in browser",
      context: [
        "provider": record.providerType.rawValue,
        "hasDeleteURL": record.deleteURL == nil ? "false" : "true",
      ]
    )
  }

  // MARK: - MIME Type

  private func mimeType(for url: URL) -> String {
    let ext = url.pathExtension.lowercased()
    switch ext {
    case "png": return "image/png"
    case "jpg", "jpeg": return "image/jpeg"
    case "webp": return "image/webp"
    case "heic": return "image/heic"
    case "heif": return "image/heif"
    case "avif": return "image/avif"
    case "gif": return "image/gif"
    case "tiff", "tif": return "image/tiff"
    case "bmp": return "image/bmp"
    case "mov": return "video/quicktime"
    case "mp4": return "video/mp4"
    default: return "application/octet-stream"
    }
  }

  // MARK: - Thumbnail

  private var thumbnailsDirectory: URL {
    let appSupport = FileManager.default.urls(
      for: .applicationSupportDirectory, in: .userDomainMask
    ).first!
    return appSupport
      .appendingPathComponent("Snapzy", isDirectory: true)
      .appendingPathComponent("thumbnails", isDirectory: true)
  }

  /// Generate a 200px max-dimension JPEG thumbnail for image uploads
  private func saveThumbnail(from fileURL: URL, recordId: UUID) {
    guard let image = NSImage(contentsOf: fileURL) else {
      DiagnosticLogger.shared.log(
        .warning,
        .cloud,
        "Cloud upload thumbnail skipped; image could not be loaded",
        context: ["fileName": fileURL.lastPathComponent]
      )
      return
    }
    let maxDimension: CGFloat = 200
    let size = image.size
    let scale = min(maxDimension / size.width, maxDimension / size.height, 1.0)
    let newSize = NSSize(width: size.width * scale, height: size.height * scale)

    let thumbImage = NSImage(size: newSize)
    thumbImage.lockFocus()
    image.draw(
      in: NSRect(origin: .zero, size: newSize),
      from: NSRect(origin: .zero, size: size),
      operation: .copy,
      fraction: 1.0
    )
    thumbImage.unlockFocus()

    guard let tiffData = thumbImage.tiffRepresentation,
      let bitmap = NSBitmapImageRep(data: tiffData),
      let jpegData = bitmap.representation(using: .jpeg, properties: [.compressionFactor: 0.7])
    else {
      DiagnosticLogger.shared.log(
        .warning,
        .cloud,
        "Cloud upload thumbnail encoding failed",
        context: ["fileName": fileURL.lastPathComponent]
      )
      return
    }

    let dir = thumbnailsDirectory
    do {
      try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    } catch {
      DiagnosticLogger.shared.logError(
        .cloud,
        error,
        "Cloud upload thumbnail directory creation failed",
        context: ["fileName": fileURL.lastPathComponent]
      )
      return
    }
    let thumbURL = dir.appendingPathComponent("\(recordId.uuidString).jpg")
    do {
      try jpegData.write(to: thumbURL, options: .atomic)
    } catch {
      DiagnosticLogger.shared.logError(
        .cloud,
        error,
        "Cloud upload thumbnail write failed",
        context: ["fileName": fileURL.lastPathComponent]
      )
    }
  }

  /// Generate a 200px max-dimension JPEG thumbnail for video uploads
  private func saveVideoThumbnail(from fileURL: URL, recordId: UUID) {
    let time = CMTime(seconds: 0.0, preferredTimescale: 600)
    let thumbnailsDirectory = self.thumbnailsDirectory

    DispatchQueue.global(qos: .background).async {
      do {
        let asset = AVAsset(url: fileURL)
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero

        var actualTime = CMTime.zero
        let cgImage = try generator.copyCGImage(at: time, actualTime: &actualTime)
        let nsImage = NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))

        let maxDimension: CGFloat = 200
        let size = nsImage.size
        let scale = min(maxDimension / size.width, maxDimension / size.height, 1.0)
        let newSize = NSSize(width: size.width * scale, height: size.height * scale)

        let thumbImage = NSImage(size: newSize)
        thumbImage.lockFocus()
        nsImage.draw(
          in: NSRect(origin: .zero, size: newSize),
          from: NSRect(origin: .zero, size: size),
          operation: .copy,
          fraction: 1.0
        )
        thumbImage.unlockFocus()

        guard let tiffData = thumbImage.tiffRepresentation,
              let bitmap = NSBitmapImageRep(data: tiffData),
              let jpegData = bitmap.representation(using: .jpeg, properties: [.compressionFactor: 0.7])
        else {
          return
        }

        try FileManager.default.createDirectory(at: thumbnailsDirectory, withIntermediateDirectories: true)
        let thumbURL = thumbnailsDirectory.appendingPathComponent("\(recordId.uuidString).jpg")
        try jpegData.write(to: thumbURL, options: .atomic)
      } catch {
        DiagnosticLogger.shared.logError(
          .cloud,
          error,
          "Cloud upload video thumbnail extraction failed",
          context: ["fileName": fileURL.lastPathComponent]
        )
      }
    }
  }

  /// Remove thumbnail file when a record is deleted
  private func cleanupThumbnail(recordId: UUID) {
    let thumbURL = thumbnailsDirectory.appendingPathComponent("\(recordId.uuidString).jpg")
    guard FileManager.default.fileExists(atPath: thumbURL.path) else { return }
    do {
      try FileManager.default.removeItem(at: thumbURL)
    } catch {
      DiagnosticLogger.shared.logError(
        .cloud,
        error,
        "Cloud upload thumbnail cleanup failed",
        context: ["recordId": recordId.uuidString]
      )
    }
  }

  // MARK: - Keychain Operations

  private func saveToKeychain(item: CloudKeychainItem, value: String) throws {
    try CloudKeychainStore.upsert(item: item, value: value)
  }

  private func loadFromKeychain(item: CloudKeychainItem, context: String) -> String? {
    value(from: CloudKeychainStore.read(item: item, context: context), context: context)
  }

  private func value(from outcome: CloudKeychainReadOutcome, context: String) -> String? {
    switch outcome {
    case .success(let value):
      return value
    case .itemNotFound:
      return nil
    case .authRequired(let status):
      logger.notice("Keychain auth required (\(status, privacy: .public)) [\(context, privacy: .public)]")
      DiagnosticLogger.shared.log(
        .warning,
        .cloud,
        "Cloud keychain read requires authentication",
        context: ["operation": context, "status": "\(status)"]
      )
      return nil
    case .interactionNotAllowed:
      logger.notice("Keychain interaction not allowed [\(context, privacy: .public)]")
      DiagnosticLogger.shared.log(
        .warning,
        .cloud,
        "Cloud keychain interaction not allowed",
        context: ["operation": context]
      )
      return nil
    case .error(let status):
      logger.error("Keychain read failed (\(status, privacy: .public)) [\(context, privacy: .public)]")
      DiagnosticLogger.shared.log(
        .error,
        .cloud,
        "Cloud keychain read failed",
        context: ["operation": context, "status": "\(status)"]
      )
      return nil
    }
  }

  private func deleteFromKeychain(item: CloudKeychainItem, context: String? = nil) {
    let issues = CloudKeychainStore.delete(item: item)
    guard !issues.isEmpty else { return }

    let contextLabel = context ?? "clearConfiguration"
    for issue in issues {
      logger.error(
        "Keychain delete failed (\(issue.status, privacy: .public)) [\(contextLabel, privacy: .public)] at \(issue.locationDescription, privacy: .public)"
      )
      DiagnosticLogger.shared.log(
        .error,
        .cloud,
        "Cloud keychain delete failed",
        context: [
          "operation": contextLabel,
          "item": keychainItemName(item),
          "status": "\(issue.status)",
          "location": issue.locationDescription,
        ]
      )
    }
  }

  private func cloudContext(
    for config: CloudConfiguration,
    extra: [String: String] = [:]
  ) -> [String: String] {
    var context = extra
    context["provider"] = config.providerType.rawValue
    context["expireTime"] = config.expireTime.rawValue
    context["hasEndpoint"] = config.endpoint?.isEmpty == false ? "true" : "false"
    context["hasCustomDomain"] = config.customDomain?.isEmpty == false ? "true" : "false"
    return context
  }

  private func keychainItemName(_ item: CloudKeychainItem) -> String {
    switch item {
    case .accessKey:
      return "accessKey"
    case .secretKey:
      return "secretKey"
    case .passwordHash:
      return "passwordHash"
    case .googleRefreshToken:
      return "googleRefreshToken"
    case .googleClientId:
      return "googleClientId"
    case .googleClientSecret:
      return "googleClientSecret"
    case .imgbbAPIKey:
      return "imgbbAPIKey"
    }
  }
}
