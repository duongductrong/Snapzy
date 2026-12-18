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
  /// Legacy rows do not identify a bucket and cannot authorize a remote deletion.
  var destinationID: String? = nil

  func belongs(to config: CloudConfiguration) -> Bool {
    providerType == config.providerType && destinationID == config.uploadDestinationID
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
  /// Public links can use the same CDN across buckets. Bind deletes to the storage
  /// destination captured at upload time, independently of link style or expiration.
  var uploadDestinationID: String {
    let fields = [providerType.rawValue, bucket, region, endpoint ?? ""]
    let data = Data(fields.map { "\($0.utf8.count):\($0)" }.joined().utf8)
    return Data(SHA256.hash(data: data)).base64EncodedString()
  }
}
