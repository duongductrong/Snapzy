//
//  VideoEditorOFLFontInstaller.swift
//  Snapzy
//
//  Fetches, verifies, stages, and registers opt-in OFL catalog fonts, and re-verifies
//  stored catalog files at launch. Network access only reaches the pinned commit prefix
//  on `raw.githubusercontent.com` over HTTPS (no redirects); every byte must match the
//  pinned SHA-256 digest, pass the font content validator, and ship with a genuine
//  SIL OFL 1.1 license text.
//

import CryptoKit
import Foundation

nonisolated enum VideoEditorFontDownloadError: LocalizedError, Equatable, Sendable {
  case invalidURL(String)
  case disallowedHost(String)
  case redirectRefused(String)
  case httpStatus(Int)
  case fileTooLarge(maxBytes: Int)
  case checksumMismatch(fileName: String)
  case registrationFailed(String)

  var errorDescription: String? {
    switch self {
    case .invalidURL(let path):
      "Invalid font URL for \(path)."
    case .disallowedHost(let host):
      "Font download refused: \(host) is not the pinned font source."
    case .redirectRefused(let target):
      "Font download refused an unexpected redirect to \(target)."
    case .httpStatus(let code):
      "Font download failed with HTTP \(code)."
    case .fileTooLarge(let maxBytes):
      "Font file exceeded the \(maxBytes / (1024 * 1024)) MB safety limit."
    case .checksumMismatch(let fileName):
      "SHA-256 verification failed for \(fileName)."
    case .registrationFailed(let familyName):
      "CoreText could not register font family \(familyName)."
    }
  }
}

nonisolated enum VideoEditorOFLFontInstaller {
  private static let failureLock = NSLock()
  private nonisolated(unsafe) static var integrityFailureIds: Set<String> = []

  static func sha256Hex(of data: Data) -> String {
    SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
  }

  /// HTTPS on the pinned host (default port) and exact pinned `google/fonts` commit prefix only.
  static func isAllowedSource(_ url: URL?) -> Bool {
    guard let url,
          url.scheme?.lowercased() == "https",
          url.host?.lowercased() == VideoEditorFontManager.pinnedGoogleFontsHost,
          url.port == nil
    else { return false }
    return url.standardized.absoluteString.hasPrefix(VideoEditorFontManager.pinnedGoogleFontsBaseURL)
  }

  /// Ephemeral session: no cookies, no URL cache, no credential storage.
  static func defaultSessionConfiguration() -> URLSessionConfiguration {
    let config = URLSessionConfiguration.ephemeral
    config.timeoutIntervalForRequest = 30
    config.timeoutIntervalForResource = 60
    config.waitsForConnectivity = false
    config.httpShouldSetCookies = false
    config.httpCookieAcceptPolicy = .never
    config.urlCache = nil
    config.urlCredentialStorage = nil
    config.requestCachePolicy = .reloadIgnoringLocalCacheData
    return config
  }

  // MARK: - Download & install

  static func install(
    family: VideoEditorCatalogFontFamily,
    storageRootURL: URL,
    sessionConfiguration: URLSessionConfiguration,
    maxBytes: Int
  ) async throws {
    var verified: [(fileName: String, data: Data)] = []
    for asset in family.files + [family.licenseAsset] {
      guard let url = asset.downloadURL else { throw VideoEditorFontDownloadError.invalidURL(asset.relativePath) }
      guard isAllowedSource(url) else { throw VideoEditorFontDownloadError.disallowedHost(url.host ?? "") }
      let data = try await fetchBoundedData(from: url, sessionConfiguration: sessionConfiguration, maxBytes: maxBytes)
      guard sha256Hex(of: data) == asset.sha256.lowercased() else {
        throw VideoEditorFontDownloadError.checksumMismatch(fileName: asset.fileName)
      }
      let safeName = URL(fileURLWithPath: asset.fileName).lastPathComponent
      if asset == family.licenseAsset {
        try VideoEditorFontFileValidator.validateOFLLicense(data, fileName: safeName)
      } else {
        try VideoEditorFontFileValidator.validateFont(data, fileName: safeName)
      }
      verified.append((safeName, data))
    }
    try commit(verified, family: family, storageRootURL: storageRootURL)
    clearIntegrityFailure(family.id)
  }

  /// Writes verified bytes to staging, swaps them into `<root>/<family.id>` with backup/rollback,
  /// and registers the faces. Synchronous so the shared storage lock is never held across `await`.
  private static func commit(
    _ files: [(fileName: String, data: Data)],
    family: VideoEditorCatalogFontFamily,
    storageRootURL: URL
  ) throws {
    let fileManager = FileManager.default
    try fileManager.createDirectory(at: storageRootURL, withIntermediateDirectories: true)
    let safeId = URL(fileURLWithPath: family.id).lastPathComponent
    let stagingDir = storageRootURL.appendingPathComponent(".staging-\(safeId)-\(UUID().uuidString)", isDirectory: true)
    let destDir = storageRootURL.appendingPathComponent(safeId, isDirectory: true)
    let backupDir = storageRootURL.appendingPathComponent(".backup-\(safeId)", isDirectory: true)
    try fileManager.createDirectory(at: stagingDir, withIntermediateDirectories: true)
    defer { try? fileManager.removeItem(at: stagingDir) }
    for file in files {
      try file.data.write(to: stagingDir.appendingPathComponent(file.fileName), options: .atomic)
    }

    VideoEditorFontManager.importLock.lock()
    defer { VideoEditorFontManager.importLock.unlock() }

    var movedExistingToBackup = false
    if fileManager.fileExists(atPath: destDir.path) {
      if fileManager.fileExists(atPath: backupDir.path) { try fileManager.removeItem(at: backupDir) }
      try fileManager.moveItem(at: destDir, to: backupDir)
      movedExistingToBackup = true
    }
    var committed = false
    defer {
      if committed {
        if movedExistingToBackup { try? fileManager.removeItem(at: backupDir) }
      } else {
        if fileManager.fileExists(atPath: destDir.path) { try? fileManager.removeItem(at: destDir) }
        if movedExistingToBackup { try? fileManager.moveItem(at: backupDir, to: destDir) }
      }
    }
    try fileManager.moveItem(at: stagingDir, to: destDir)
    let fontURLs = family.files
      .map { destDir.appendingPathComponent(URL(fileURLWithPath: $0.fileName).lastPathComponent) }
    guard VideoEditorFontResolver.registerFontFiles(urls: fontURLs, forFamilyId: family.id) != nil else {
      throw VideoEditorFontDownloadError.registrationFailed(family.displayName)
    }
    committed = true
  }

  private static func fetchBoundedData(
    from url: URL,
    sessionConfiguration: URLSessionConfiguration,
    maxBytes: Int
  ) async throws -> Data {
    try await withCheckedThrowingContinuation { continuation in
      let delegate = BoundedFontDataDelegate(maxBytes: maxBytes, continuation: continuation)
      let session = URLSession(configuration: sessionConfiguration, delegate: delegate, delegateQueue: nil)
      var request = URLRequest(url: url)
      request.cachePolicy = .reloadIgnoringLocalCacheData
      request.httpShouldHandleCookies = false
      session.dataTask(with: request).resume()
      session.finishTasksAndInvalidate()
    }
  }

  // MARK: - Launch-time integrity check

  /// Registers only catalog families whose every stored file still matches its pinned SHA-256.
  /// A family that fails is not loaded and its directory is removed (like a package manager
  /// discarding a corrupt cache entry); its id is recorded so the UI can warn and offer a re-download.
  /// Unknown directories are never registered from here.
  @discardableResult
  static func registerVerifiedCatalogFonts(
    under root: URL,
    catalog: [VideoEditorCatalogFontFamily] = VideoEditorFontManager.curatedCatalog
  ) -> [String] {
    let fileManager = FileManager.default
    var failed: [String] = []
    for family in catalog {
      let dir = root.appendingPathComponent(URL(fileURLWithPath: family.id).lastPathComponent, isDirectory: true)
      guard fileManager.fileExists(atPath: dir.path) else { continue }
      let intact = (family.files + [family.licenseAsset]).allSatisfy { asset in
        let url = dir.appendingPathComponent(URL(fileURLWithPath: asset.fileName).lastPathComponent)
        guard let data = try? VideoEditorFontResolver.readBoundedData(
          from: url,
          maxBytes: VideoEditorFontManager.maxDownloadAssetBytes
        ) else { return false }
        return sha256Hex(of: data) == asset.sha256.lowercased()
      }
      guard intact else {
        VideoEditorFontResolver.unregisterFamily(family.id)
        try? fileManager.removeItem(at: dir)
        failed.append(family.id)
        continue
      }
      let fontURLs = family.files
        .map { dir.appendingPathComponent(URL(fileURLWithPath: $0.fileName).lastPathComponent) }
      VideoEditorFontResolver.registerFontFiles(urls: fontURLs, forFamilyId: family.id)
    }
    if !failed.isEmpty {
      failureLock.lock()
      integrityFailureIds.formUnion(failed)
      failureLock.unlock()
    }
    return failed
  }

  static func integrityFailures() -> Set<String> {
    failureLock.lock()
    defer { failureLock.unlock() }
    return integrityFailureIds
  }

  static func clearIntegrityFailure(_ familyId: String) {
    failureLock.lock()
    integrityFailureIds.remove(familyId)
    failureLock.unlock()
  }
}
