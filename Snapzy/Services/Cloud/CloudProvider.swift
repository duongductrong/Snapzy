//
//  CloudProvider.swift
//  Snapzy
//
//  Strategy protocol for cloud storage providers (S3, R2, etc.)
//

import Foundation

// MARK: - Provider Type

/// Supported cloud storage provider types
nonisolated enum CloudProviderType: String, Codable, CaseIterable {
  case awsS3 = "aws_s3"
  case cloudflareR2 = "cloudflare_r2"
  case googleDrive = "google_drive"
  case imgbb = "imgbb"
  case customHTTP = "custom_http"

  var displayName: String {
    switch self {
    case .awsS3: return L10n.CloudProvider.awsS3
    case .cloudflareR2: return L10n.CloudProvider.cloudflareR2
    case .googleDrive: return L10n.CloudProvider.googleDrive
    case .imgbb: return L10n.CloudProvider.imgbb
    case .customHTTP: return L10n.CloudProvider.customHTTP
    }
  }

  /// Providers that can't write bucket lifecycle rules, list usage, or name objects.
  /// imgbb sets expiration per upload instead; Google Drive and custom uploaders have none at all.
  var usesObjectStorage: Bool {
    switch self {
    case .awsS3, .cloudflareR2: return true
    case .googleDrive, .imgbb, .customHTTP: return false
    }
  }

  /// False for providers that store nothing in the Keychain (custom uploaders keep their
  /// definitions in UserDefaults and their secrets in the automation secret store).
  var usesCloudCredentials: Bool {
    self != .customHTTP
  }

  /// False for hosts with no delete API. Deleting their history row opens the delete page
  /// returned at upload (if any) instead, and replaced uploads are left online.
  var supportsRemoteDelete: Bool {
    switch self {
    case .awsS3, .cloudflareR2, .googleDrive: return true
    case .imgbb, .customHTTP: return false
    }
  }
}

// MARK: - Upload Result

/// Result of a successful cloud upload
struct CloudUploadResult {
  let publicURL: URL
  let key: String
  let fileSize: Int64
  let uploadedAt: Date
  /// Web page that deletes the upload, for providers with no delete API (imgbb).
  var deleteURL: URL? = nil
}

// MARK: - Cloud Provider Protocol

/// Strategy interface for cloud storage operations.
/// Implement this protocol to add support for new cloud providers.
protocol CloudProvider {
  var providerType: CloudProviderType { get }

  /// Upload a file to cloud storage.
  /// - Parameters:
  ///   - fileURL: Local file URL to upload
  ///   - contentType: MIME type of the file (e.g. "image/png")
  ///   - expireTime: Expiration time for the uploaded file
  ///   - existingKey: If provided, overwrites the existing object with this key
  ///   - progress: Progress callback (0.0 to 1.0)
  /// - Returns: Upload result with public URL and metadata
  func upload(
    fileURL: URL,
    contentType: String,
    expireTime: CloudExpireTime,
    existingKey: String?,
    progress: @escaping @Sendable (Double) -> Void
  ) async throws -> CloudUploadResult

  /// Generate a public URL for an uploaded object key.
  func generatePublicURL(for key: String) -> URL

  /// Delete an object from cloud storage by its key.
  func delete(key: String) async throws

  /// Set a lifecycle expiration rule on the bucket for objects with `snapzy/` prefix.
  /// - Parameter days: Number of days after which objects expire
  func setExpiration(days: Int) async throws

  /// Remove the Snapzy lifecycle expiration rule from the bucket.
  func removeExpiration() async throws

  /// Validate the provider credentials and configuration.
  func validate() async throws
}

// MARK: - Cloud Errors

/// Errors that can occur during cloud operations
nonisolated enum CloudError: LocalizedError {
  case notConfigured
  case invalidCredentials
  /// Google rejected the stored refresh token (revoked, expired, or missing); the user must reconnect.
  case googleDriveAuthExpired
  /// Record's stored upload destination does not match the active cloud destination (or is missing on legacy rows).
  case unverifiableUploadDestination
  case uploadFailed(statusCode: Int, message: String)
  case networkError(Error)
  case fileNotFound(URL)
  case signingFailed(String)
  case invalidResponse
  case keychainError(String)
  case unsupportedFileType(provider: String)
  case fileTooLarge(provider: String, limitBytes: Int64)

  var errorDescription: String? {
    switch self {
    case .notConfigured:
      return L10n.CloudOperation.notConfigured
    case .invalidCredentials:
      return L10n.CloudOperation.invalidCredentials
    case .googleDriveAuthExpired:
      return L10n.CloudOperation.googleDriveAuthExpired
    case .unverifiableUploadDestination:
      return L10n.CloudOperation.unverifiableUploadDestination
    case .uploadFailed(let code, let message):
      return L10n.CloudOperation.uploadFailed(code, message: message)
    case .networkError(let error):
      return L10n.CloudOperation.networkError(error.localizedDescription)
    case .fileNotFound(let url):
      return L10n.CloudOperation.fileNotFound(url.lastPathComponent)
    case .signingFailed(let reason):
      return L10n.CloudOperation.signingFailed(reason)
    case .invalidResponse:
      return L10n.CloudOperation.invalidResponse
    case .keychainError(let reason):
      return L10n.CloudOperation.keychainError(reason)
    case .unsupportedFileType(let provider):
      return L10n.CloudOperation.unsupportedFileType(provider)
    case .fileTooLarge(let provider, let limitBytes):
      return L10n.CloudOperation.fileTooLarge(
        provider,
        limit: ByteCountFormatter.string(fromByteCount: limitBytes, countStyle: .file)
      )
    }
  }
}
