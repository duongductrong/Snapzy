//
//  CloudConfiguration.swift
//  Snapzy
//
//  Data model for cloud storage configuration and expire time options
//

import Foundation

// MARK: - Cloud Expire Time

/// Expiration time options for uploaded files.
/// Aligned with AWS S3 / Cloudflare R2 lifecycle rule granularity (days).
enum CloudExpireTime: String, Codable, CaseIterable {
  case day1 = "1d"
  case day3 = "3d"
  case day7 = "7d"
  case day14 = "14d"
  case day30 = "30d"
  case day60 = "60d"
  case day90 = "90d"
  case permanent = "permanent"

  var displayName: String {
    switch self {
    case .day1: return L10n.CloudExpire.day1
    case .day3: return L10n.CloudExpire.day3
    case .day7: return L10n.CloudExpire.day7
    case .day14: return L10n.CloudExpire.day14
    case .day30: return L10n.CloudExpire.day30
    case .day60: return L10n.CloudExpire.day60
    case .day90: return L10n.CloudExpire.day90
    case .permanent: return L10n.CloudExpire.permanent
    }
  }

  /// Number of days for S3/R2 lifecycle Expiration.Days, nil for permanent
  var days: Int? {
    switch self {
    case .day1: return 1
    case .day3: return 3
    case .day7: return 7
    case .day14: return 14
    case .day30: return 30
    case .day60: return 60
    case .day90: return 90
    case .permanent: return nil
    }
  }

  /// Duration in seconds, nil for permanent. Used for local isExpired check and Cache-Control.
  var seconds: Int? {
    guard let d = days else { return nil }
    return d * 86400
  }

  var isPermanent: Bool { self == .permanent }

  /// Decode legacy values (15m, 30m, 1h, etc.) by mapping to nearest day-based option
  init(legacyRawValue: String) {
    switch legacyRawValue {
    case "15m", "30m", "1h", "2h", "3h", "5h", "8h", "12h":
      self = .day1
    case "5d":
      self = .day7
    case "15d":
      self = .day14
    case "24d":
      self = .day30
    default:
      self = CloudExpireTime(rawValue: legacyRawValue) ?? .day7
    }
  }
}

// MARK: - Cloud Configuration

/// Non-sensitive cloud storage configuration stored in UserDefaults
struct CloudConfiguration: Codable, Equatable {
  let providerType: CloudProviderType
  let bucket: String
  let region: String
  let endpoint: String?
  let customDomain: String?
  let expireTime: CloudExpireTime

  // Older credential archives omit this field. R2 always uses path-style requests.
  var virtualHostedStyle: Bool? = nil

  nonisolated var usesVirtualHostedStyle: Bool {
    providerType == .awsS3 && virtualHostedStyle == true
  }

  nonisolated var s3Region: String {
    if providerType == .cloudflareR2 { return "auto" }
    let value = region.trimmingCharacters(in: .whitespacesAndNewlines)
    return value.isEmpty ? "us-east-1" : value
  }

  /// Resolve once, before signing, so object, lifecycle and usage requests agree.
  nonisolated func s3BucketURL() throws -> URL {
    var base = endpoint?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    if base.isEmpty { base = "https://s3.\(s3Region).amazonaws.com" }
    if !base.contains("://") { base = "https://" + base }
    guard var parts = URLComponents(string: S3CloudProvider.trimmingTrailingSlashes(base)),
      let host = parts.host, !host.isEmpty, ["http", "https"].contains(parts.scheme?.lowercased() ?? ""),
      parts.user == nil, parts.password == nil, parts.query == nil, parts.fragment == nil
    else { throw URLError(.badURL) }

    if usesVirtualHostedStyle {
      let labels = bucket.split(separator: ".", omittingEmptySubsequences: false)
      guard labels.allSatisfy({ label in
        (1...63).contains(label.count) && label.first != "-" && label.last != "-"
          && label.allSatisfy { $0.isASCII && ($0.isLowercase || $0.isNumber || $0 == "-") }
      }), !host.contains(":"), bucket.count + host.count + 1 <= 253
      else { throw URLError(.badURL) }
      parts.host = "\(bucket).\(host)"
      if parts.path.isEmpty { parts.path = "/" }
    }
    guard let url = parts.url else { throw URLError(.badURL) }
    return usesVirtualHostedStyle ? url : url.appendingPathComponent(bucket)
  }

  /// Validate that required fields are present
  var isValid: Bool {
    switch providerType {
    case .awsS3:
      return !bucket.trimmingCharacters(in: .whitespaces).isEmpty
        && !region.trimmingCharacters(in: .whitespaces).isEmpty
        && (!usesVirtualHostedStyle || (try? s3BucketURL()) != nil)
    case .cloudflareR2:
      return !bucket.trimmingCharacters(in: .whitespaces).isEmpty
        && !(endpoint ?? "").trimmingCharacters(in: .whitespaces).isEmpty
    case .googleDrive:
      // googleDrive doesn't require bucket/region/endpoint fields to be validated here,
      // and default folder name "Snapzy" is used if bucket is empty.
      return true
    case .imgbb:
      // imgbb needs only the API key, which lives in the Keychain.
      return true
    case .customHTTP:
      // The uploader is chosen by `cloud.customUploaderID`; nothing to check here.
      return true
    }
  }
}
