//
//  CloudUploadRecord.swift
//  Snapzy
//
//  Model for persisted cloud upload history entries
//

import CryptoKit
import Foundation
import GRDB

/// Record of a file uploaded to cloud storage, persisted locally
struct CloudUploadRecord: Identifiable, Codable, Equatable, FetchableRecord, PersistableRecord {
  let id: UUID
  let fileName: String
  let publicURL: URL
  let key: String
  let fileSize: Int64
  let uploadedAt: Date
  let providerType: CloudProviderType
  let expireTime: CloudExpireTime
  /// MIME type of the uploaded file (e.g. "image/png"). Optional for backward compatibility.
  let contentType: String?
  /// Web page that deletes the upload (imgbb). Nil for providers deleted through their API.
  var deleteURL: URL? = nil
  /// Destination fingerprint captured at upload time. Legacy rows without one cannot authorize a remote delete.
  var destinationID: String? = nil

  func belongs(to config: CloudConfiguration, googleAccountEmail: String? = nil) -> Bool {
    guard providerType == config.providerType,
      let destinationID,
      let expectedDestinationID = config.uploadDestinationID(googleAccountEmail: googleAccountEmail)
    else {
      return false
    }
    return destinationID == expectedDestinationID
  }

  /// Human-readable file size
  var formattedFileSize: String {
    ByteCountFormatter.string(fromByteCount: fileSize, countStyle: .file)
  }

  /// Whether this upload has expired based on its expire time
  var isExpired: Bool {
    guard let seconds = expireTime.seconds else { return false }
    return Date().timeIntervalSince(uploadedAt) > TimeInterval(seconds)
  }

  /// Formatted upload date
  var formattedDate: String {
    let formatter = DateFormatter()
    formatter.dateStyle = .medium
    formatter.timeStyle = .short
    return formatter.string(from: uploadedAt)
  }

  /// Whether the uploaded file is an image type
  var isImageType: Bool {
    if let ct = contentType {
      return ct.hasPrefix("image/")
    }
    // Fallback: infer from file extension
    let ext = (fileName as NSString).pathExtension.lowercased()
    return ["png", "jpg", "jpeg", "webp", "heic", "heif", "avif", "gif", "tiff", "tif", "bmp"].contains(ext)
  }

  /// Local thumbnail URL in App Support, if the thumbnail file exists
  var thumbnailURL: URL? {
    let appSupport = FileManager.default.urls(
      for: .applicationSupportDirectory, in: .userDomainMask
    ).first!
    let thumbURL = appSupport
      .appendingPathComponent("Snapzy", isDirectory: true)
      .appendingPathComponent("thumbnails", isDirectory: true)
      .appendingPathComponent("\(id.uuidString).jpg")
    return FileManager.default.fileExists(atPath: thumbURL.path) ? thumbURL : nil
  }
}

extension CloudConfiguration {
  /// Public links can share a CDN across buckets. Bind remote deletes to the storage
  /// destination captured at upload time, independent of link style or expiration.
  /// Returns `nil` for web-only providers or when destination identity is incomplete.
  func uploadDestinationID(googleAccountEmail: String? = nil) -> String? {
    let fields: [String]
    switch providerType {
    case .awsS3:
      let normalizedBucket = bucket.trimmingCharacters(in: .whitespacesAndNewlines)
      guard !normalizedBucket.isEmpty else { return nil }
      let trimmedRegion = region.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
      let normalizedRegion = trimmedRegion.isEmpty ? "us-east-1" : trimmedRegion
      let normalizedEndpoint = Self.normalizedEndpoint(endpoint)
        ?? "https://s3.\(normalizedRegion).amazonaws.com"
      // Switching the request host can route to a different store behind a custom endpoint.
      // Preserve the identifier of every existing path-style upload.
      fields = [providerType.rawValue, normalizedBucket, normalizedRegion, normalizedEndpoint]
        + (usesVirtualHostedStyle ? ["virtual"] : [])
    case .cloudflareR2:
      let normalizedBucket = bucket.trimmingCharacters(in: .whitespacesAndNewlines)
      guard !normalizedBucket.isEmpty,
        let normalizedEndpoint = Self.normalizedEndpoint(endpoint)
      else {
        return nil
      }
      // R2CloudProvider always signs with region "auto", ignoring any stale region value.
      fields = [providerType.rawValue, normalizedBucket, "auto", normalizedEndpoint]
    case .googleDrive:
      // Google Drive deletes by global file ID rather than folder, so bind to the signed-in account.
      guard let normalizedEmail = googleAccountEmail?
        .trimmingCharacters(in: .whitespacesAndNewlines)
        .lowercased(),
        !normalizedEmail.isEmpty
      else {
        return nil
      }
      fields = [providerType.rawValue, normalizedEmail]
    case .imgbb, .customHTTP:
      return nil
    }

    let data = Data(fields.map { "\($0.utf8.count):\($0)" }.joined().utf8)
    return Data(SHA256.hash(data: data)).base64EncodedString()
  }

  private static func normalizedEndpoint(_ raw: String?) -> String? {
    guard let raw else { return nil }
    let trimmed = S3CloudProvider.trimmingTrailingSlashes(
      raw.trimmingCharacters(in: .whitespacesAndNewlines)
    )
    guard !trimmed.isEmpty else { return nil }
    if var components = URLComponents(string: trimmed) {
      components.scheme = components.scheme?.lowercased()
      components.host = components.host?.lowercased()
      if let normalized = components.string {
        return S3CloudProvider.trimmingTrailingSlashes(normalized)
      }
    }
    return trimmed.lowercased()
  }
}
