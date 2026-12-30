//
//  CloudCoreTests.swift
//  SnapzyTests
//
//  Unit tests for cloud signing, credential transfer, and lifecycle parsing.
//

import Foundation
import XCTest
@testable import Snapzy

final class CloudCoreTests: XCTestCase {

  private let passphrase = "correct horse battery staple"

  func testAWSV4SignerSHA256Hex_knownVector() {
    XCTAssertEqual(
      AWSV4Signer.sha256Hex("abc"),
      "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
    )
  }

  func testAWSV4SignerSign_addsRequiredHeadersAndAuthorizationScope() throws {
    var request = URLRequest(url: URL(string: "https://example-bucket.s3.us-east-1.amazonaws.com/snapzy/test.png?acl=&z=last&a=first")!)
    request.httpMethod = "PUT"
    request.setValue("image/png", forHTTPHeaderField: "Content-Type")

    let payloadHash = AWSV4Signer.sha256Hex(Data("hello".utf8))
    let signed = try AWSV4Signer.sign(
      request: request,
      accessKey: "AKIATEST",
      secretKey: "SECRET",
      region: "us-east-1",
      payloadHash: payloadHash
    )

    XCTAssertEqual(signed.value(forHTTPHeaderField: "Host"), "example-bucket.s3.us-east-1.amazonaws.com")
    XCTAssertEqual(signed.value(forHTTPHeaderField: "x-amz-content-sha256"), payloadHash)

    let amzDate = try XCTUnwrap(signed.value(forHTTPHeaderField: "x-amz-date"))
    XCTAssertNotNil(amzDate.range(of: #"^\d{8}T\d{6}Z$"#, options: .regularExpression))

    let authorization = try XCTUnwrap(signed.value(forHTTPHeaderField: "Authorization"))
    XCTAssertTrue(authorization.hasPrefix("AWS4-HMAC-SHA256 "))
    XCTAssertTrue(authorization.contains("Credential=AKIATEST/\(String(amzDate.prefix(8)))/us-east-1/s3/aws4_request"))
    XCTAssertTrue(authorization.contains("SignedHeaders=content-type;host;x-amz-content-sha256;x-amz-date"))
    XCTAssertNotNil(authorization.range(of: #"Signature=[0-9a-f]{64}"#, options: .regularExpression))
  }

  func testAWSV4SignerPresignURL_includesExpectedQueryItems() throws {
    let presignedURL = try AWSV4Signer.presignURL(
      url: URL(string: "https://example-bucket.s3.us-east-1.amazonaws.com/snapzy/test.png")!,
      accessKey: "AKIATEST",
      secretKey: "SECRET",
      region: "us-east-1",
      expireSeconds: 900
    )

    let components = try XCTUnwrap(URLComponents(url: presignedURL, resolvingAgainstBaseURL: false))
    let items = Dictionary(uniqueKeysWithValues: (components.queryItems ?? []).compactMap { item in
      item.value.map { (item.name, $0) }
    })

    XCTAssertEqual(components.scheme, "https")
    XCTAssertEqual(components.host, "example-bucket.s3.us-east-1.amazonaws.com")
    XCTAssertEqual(components.path, "/snapzy/test.png")
    XCTAssertEqual(items["X-Amz-Algorithm"], "AWS4-HMAC-SHA256")
    XCTAssertEqual(items["X-Amz-Expires"], "900")
    XCTAssertEqual(items["X-Amz-SignedHeaders"], "host")
    XCTAssertTrue(items["X-Amz-Credential"]?.contains("AKIATEST/") == true)
    XCTAssertTrue(items["X-Amz-Credential"]?.contains("/us-east-1/s3/aws4_request") == true)
    XCTAssertNotNil(items["X-Amz-Date"]?.range(of: #"^\d{8}T\d{6}Z$"#, options: .regularExpression))
    XCTAssertNotNil(items["X-Amz-Signature"]?.range(of: #"^[0-9a-f]{64}$"#, options: .regularExpression))
  }

  func testAWSV4SignerPresignURL_percentEncodesSpacesInObjectKey() throws {
    // Reproduces the bug where an S3/R2 object key containing a space (e.g. a
    // custom filename template that yields "Snapzy 2024 shot.png") made
    // `presignURL` embed a raw space in the canonical URI and the final URL
    // string, so `URL(string:)` returned nil and the call threw. The canonical
    // URI must be percent-encoded exactly like `sign()` does.
    let inputURL = try XCTUnwrap(
      URL(string: "https://example-bucket.s3.us-east-1.amazonaws.com/snapzy/My%20File.png")
    )

    let presignedURL = try AWSV4Signer.presignURL(
      url: inputURL,
      accessKey: "AKIATEST",
      secretKey: "SECRET",
      region: "us-east-1",
      expireSeconds: 900
    )

    // The returned URL must stay valid and keep the space encoded (no raw
    // whitespace), matching the canonical URI the signature was computed over.
    let components = try XCTUnwrap(URLComponents(url: presignedURL, resolvingAgainstBaseURL: false))
    XCTAssertEqual(components.percentEncodedPath, "/snapzy/My%20File.png")
    XCTAssertFalse(components.percentEncodedPath.contains(" "))

    let items = Dictionary(uniqueKeysWithValues: (components.queryItems ?? []).compactMap { item in
      item.value.map { (item.name, $0) }
    })
    XCTAssertEqual(items["X-Amz-Algorithm"], "AWS4-HMAC-SHA256")
    XCTAssertEqual(items["X-Amz-Expires"], "900")
    XCTAssertNotNil(items["X-Amz-Signature"]?.range(of: #"^[0-9a-f]{64}$"#, options: .regularExpression))
  }

  func testCloudCredentialTransfer_roundTripsEncryptedPayload() throws {
    let payload = makeTransferPayload()

    let archiveData = try CloudCredentialTransferService.exportArchive(
      payload: payload,
      passphrase: passphrase
    )
    let envelope = try JSONDecoder().decode(CloudCredentialTransferEnvelope.self, from: archiveData)
    XCTAssertEqual(envelope.schemaVersion, 1)
    XCTAssertEqual(envelope.algorithm, "AES.GCM.256")
    XCTAssertEqual(envelope.kdf, "PBKDF2-SHA256")
    XCTAssertEqual(envelope.iterations, 300_000)
    XCTAssertFalse(String(data: archiveData, encoding: .utf8)?.contains(payload.secretKey) ?? true)

    let imported = try CloudCredentialTransferService.importArchive(
      from: archiveData,
      passphrase: passphrase
    )
    XCTAssertEqual(imported, payload)
  }

  func testCloudCredentialTransfer_rejectsShortOrWrongPassphrase() throws {
    XCTAssertThrowsError(
      try CloudCredentialTransferService.exportArchive(payload: makeTransferPayload(), passphrase: "too short")
    ) { error in
      guard case CloudCredentialTransferError.passphraseTooShort(let minimumLength) = error else {
        return XCTFail("Expected passphraseTooShort, got \(error)")
      }
      XCTAssertEqual(minimumLength, CloudCredentialTransferService.minimumPassphraseLength)
    }

    let archiveData = try CloudCredentialTransferService.exportArchive(
      payload: makeTransferPayload(),
      passphrase: passphrase
    )

    XCTAssertThrowsError(
      try CloudCredentialTransferService.importArchive(from: archiveData, passphrase: "wrong horse battery")
    ) { error in
      guard case CloudCredentialTransferError.unlockFailed = error else {
        return XCTFail("Expected unlockFailed, got \(error)")
      }
    }
  }

  func testCloudCredentialTransfer_roundTripsShareLinkStyle() throws {
    var payload = makeTransferPayload()
    payload.shareLinkStyle = CloudShareLinkStyle.short.rawValue
    let passphrase = "correct horse battery"

    let archiveData = try CloudCredentialTransferService.exportArchive(payload: payload, passphrase: passphrase)
    let imported = try CloudCredentialTransferService.importArchive(from: archiveData, passphrase: passphrase)

    XCTAssertEqual(imported.shareLinkStyle, "short")
    XCTAssertEqual(imported.resolvedShareLinkStyle, .short)
  }

  func testCloudCredentialTransferPayload_decodesArchivesWithoutShareLinkStyle() throws {
    // An archive written before the field existed has no `shareLinkStyle` key.
    var legacyObject = try XCTUnwrap(
      JSONSerialization.jsonObject(with: JSONEncoder().encode(makeTransferPayload())) as? [String: Any]
    )
    legacyObject.removeValue(forKey: "shareLinkStyle")
    let legacyJSON = try JSONSerialization.data(withJSONObject: legacyObject)

    let payload = try JSONDecoder().decode(CloudCredentialTransferPayload.self, from: legacyJSON)

    XCTAssertNil(payload.shareLinkStyle)
    XCTAssertNil(payload.resolvedShareLinkStyle)
  }

  func testCloudCredentialTransferPayload_ignoresUnknownStyleAndGoogleDrive() {
    var unknown = makeTransferPayload()
    unknown.shareLinkStyle = "tiny"
    XCTAssertNil(unknown.resolvedShareLinkStyle)

    let google = CloudCredentialTransferPayload(
      configuration: CloudConfiguration(
        providerType: .googleDrive,
        bucket: "Snapzy",
        region: "",
        endpoint: nil,
        customDomain: nil,
        expireTime: .permanent
      ),
      accessKey: "client",
      secretKey: "secret",
      shareLinkStyle: CloudShareLinkStyle.short.rawValue
    )
    XCTAssertNil(google.resolvedShareLinkStyle)
  }

  func testCloudManagerClearConfigurationDefaults_removesShareLinkStyleAndKeepsWindowPosition() {
    let defaults = UserDefaultsFactory.make()
    defaults.set(CloudShareLinkStyle.short.rawValue, forKey: PreferencesKeys.cloudShareLinkStyle)
    defaults.set("r2", forKey: PreferencesKeys.cloudProviderType)
    defaults.set(CloudUploadFloatingPosition.center.rawValue, forKey: PreferencesKeys.cloudUploadsFloatingPosition)

    defaults.set(true, forKey: PreferencesKeys.cloudVirtualHostedStyle)
    CloudManager.clearConfigurationDefaults(defaults)
    XCTAssertNil(defaults.object(forKey: PreferencesKeys.cloudVirtualHostedStyle))

    XCTAssertNil(defaults.string(forKey: PreferencesKeys.cloudShareLinkStyle))
    XCTAssertEqual(CloudShareLinkStyle.stored(userDefaults: defaults), .descriptive)
    XCTAssertNil(defaults.string(forKey: PreferencesKeys.cloudProviderType))
    XCTAssertFalse(defaults.bool(forKey: PreferencesKeys.cloudConfigured))
    XCTAssertEqual(CloudUploadFloatingPosition.stored(userDefaults: defaults), .center)
  }

  func testCloudCredentialTransferSuggestedArchiveFileName_sanitizesBucket() {
    let payload = CloudCredentialTransferPayload(
      configuration: CloudConfiguration(
        providerType: .cloudflareR2,
        bucket: "  My_Bucket! 2026  ",
        region: "auto",
        endpoint: "https://account.r2.cloudflarestorage.com",
        customDomain: nil,
        expireTime: .day7
      ),
      accessKey: "access",
      secretKey: "secret"
    )

    XCTAssertEqual(
      CloudCredentialTransferService.suggestedArchiveFileName(for: payload),
      "snapzy-cloud-cloudflare-r2-My-Bucket-2026.snapzycloud"
    )
  }

  func testLifecycleXMLParser_extractsRuleBlocksInOrder() {
    let xml = """
      <LifecycleConfiguration>
        <Rule><ID>snapzy-expire</ID><Status>Enabled</Status></Rule>
        <Rule><ID>other-rule</ID><Status>Disabled</Status></Rule>
      </LifecycleConfiguration>
      """

    let rules = LifecycleXMLParser.parseRules(from: Data(xml.utf8))

    XCTAssertEqual(rules.count, 2)
    XCTAssertTrue(rules[0].contains("<ID>snapzy-expire</ID>"))
    XCTAssertTrue(rules[1].contains("<ID>other-rule</ID>"))
    XCTAssertTrue(rules.allSatisfy { $0.hasPrefix("<Rule>") && $0.hasSuffix("</Rule>") })
  }

  func testCloudExpireTime_legacyValuesMapToDayBasedOptions() {
    XCTAssertEqual(CloudExpireTime(legacyRawValue: "15m"), .day1)
    XCTAssertEqual(CloudExpireTime(legacyRawValue: "5d"), .day7)
    XCTAssertEqual(CloudExpireTime(legacyRawValue: "15d"), .day14)
    XCTAssertEqual(CloudExpireTime(legacyRawValue: "24d"), .day30)
    XCTAssertEqual(CloudExpireTime(legacyRawValue: "permanent"), .permanent)
    XCTAssertEqual(CloudExpireTime(legacyRawValue: "unknown"), .day7)

    XCTAssertEqual(CloudExpireTime.day3.days, 3)
    XCTAssertEqual(CloudExpireTime.day3.seconds, 259_200)
    XCTAssertNil(CloudExpireTime.permanent.days)
    XCTAssertNil(CloudExpireTime.permanent.seconds)
    XCTAssertTrue(CloudExpireTime.permanent.isPermanent)
  }

  func testCloudConfigurationValidation_requiresProviderSpecificFields() {
    XCTAssertTrue(CloudConfiguration(
      providerType: .awsS3,
      bucket: "snapzy",
      region: "us-east-1",
      endpoint: nil,
      customDomain: nil,
      expireTime: .day7
    ).isValid)

    XCTAssertFalse(CloudConfiguration(
      providerType: .awsS3,
      bucket: "snapzy",
      region: "   ",
      endpoint: nil,
      customDomain: nil,
      expireTime: .day7
    ).isValid)

    XCTAssertTrue(CloudConfiguration(
      providerType: .cloudflareR2,
      bucket: "snapzy",
      region: "",
      endpoint: "https://account.r2.cloudflarestorage.com",
      customDomain: nil,
      expireTime: .day7
    ).isValid)

    XCTAssertFalse(CloudConfiguration(
      providerType: .cloudflareR2,
      bucket: "   ",
      region: "auto",
      endpoint: "https://account.r2.cloudflarestorage.com",
      customDomain: nil,
      expireTime: .day7
    ).isValid)
  }

  func testCloudUploadRecordExpirationAndImageType() {
    let expiredRecord = makeUploadRecord(
      uploadedAt: Date().addingTimeInterval(-2 * 86_400),
      expireTime: .day1,
      contentType: "image/png"
    )
    XCTAssertTrue(expiredRecord.isExpired)
    XCTAssertTrue(expiredRecord.isImageType)

    let permanentRecord = makeUploadRecord(
      fileName: "movie.mov",
      uploadedAt: Date().addingTimeInterval(-365 * 86_400),
      expireTime: .permanent,
      contentType: "video/quicktime"
    )
    XCTAssertFalse(permanentRecord.isExpired)
    XCTAssertFalse(permanentRecord.isImageType)

    let legacyImageRecord = makeUploadRecord(
      fileName: "capture.webp",
      uploadedAt: Date(),
      expireTime: .day7,
      contentType: nil
    )
    XCTAssertTrue(legacyImageRecord.isImageType)
  }

  private func makeTransferPayload() -> CloudCredentialTransferPayload {
    CloudCredentialTransferPayload(
      configuration: CloudConfiguration(
        providerType: .awsS3,
        bucket: "snapzy-test",
        region: "us-east-1",
        endpoint: nil,
        customDomain: "cdn.example.com",
        expireTime: .day30
      ),
      accessKey: "AKIATEST",
      secretKey: "SECRETKEY"
    )
  }

  private func makeUploadRecord(
    fileName: String = "capture.png",
    uploadedAt: Date,
    expireTime: CloudExpireTime,
    contentType: String?
  ) -> CloudUploadRecord {
    CloudUploadRecord(
      id: UUID(),
      fileName: fileName,
      publicURL: URL(string: "https://cdn.example.com/\(fileName)")!,
      key: "snapzy/\(fileName)",
      fileSize: 1_024,
      uploadedAt: uploadedAt,
      providerType: .awsS3,
      expireTime: expireTime,
      contentType: contentType
    )
  }

  // MARK: - URLSession Injection

  func testS3VirtualHostUsesBucketForRequestsAndPublicURLs() async throws {
    let data = Data("""
      {"providerType":"aws_s3","bucket":"shots","region":"custom","endpoint":"https://s3.example.test:9443//",
       "expireTime":"7d","virtualHostedStyle":true}
      """.utf8)
    let config = try JSONDecoder().decode(CloudConfiguration.self, from: data)
    let mock = MockURLSession { _ in MockURLSession.makeResponse(statusCode: 200) }
    let provider = try S3CloudProvider(config: config, accessKey: "test", secretKey: "test", session: mock)
    let host = "shots.s3.example.test:9443"
    let url = "https://\(host)/snapzy/shot.png"

    try await provider.validate()
    try await provider.delete(key: "snapzy/shot.png")
    try await provider.setExpiration(days: 7)

    XCTAssertEqual(provider.generatePublicURL(for: "snapzy/shot.png").absoluteString, url)
    XCTAssertEqual(mock.requests.map(\.httpMethod), ["HEAD", "DELETE", "GET", "PUT"])
    XCTAssertEqual(mock.requests.first { $0.httpMethod == "DELETE" }?.url?.absoluteString, url)
    for request in mock.requests {
      XCTAssertEqual(request.value(forHTTPHeaderField: "Host"), host)
      XCTAssertEqual(request.url?.path, request.httpMethod == "DELETE" ? "/snapzy/shot.png" : "/")
    }
  }

  func testS3AddressingDefaultsToPathStyleAndIgnoresR2Flag() throws {
    let data = Data("""
      {"providerType":"aws_s3","bucket":"shots","region":"us-east-1","expireTime":"7d"}
      """.utf8)
    var config = try JSONDecoder().decode(CloudConfiguration.self, from: data)
    XCTAssertEqual(try config.s3BucketURL().absoluteString, "https://s3.us-east-1.amazonaws.com/shots")
    config.virtualHostedStyle = true
    XCTAssertEqual(try config.s3BucketURL().absoluteString, "https://shots.s3.us-east-1.amazonaws.com/")

    let r2 = CloudConfiguration(
      providerType: .cloudflareR2, bucket: "shots", region: "auto",
      endpoint: "https://r2.example.test/", customDomain: nil, expireTime: .day7, virtualHostedStyle: true
    )
    XCTAssertEqual(try r2.s3BucketURL().absoluteString, "https://r2.example.test/shots")
  }

  func testVirtualHostRejectsInvalidBucketLabels() {
    for bucket in ["", "bad/name", "..", "bad..name", "-name", "bad@name", "bad:999"] {
      let config = CloudConfiguration(
        providerType: .awsS3, bucket: bucket, region: "us-east-1", endpoint: nil,
        customDomain: nil, expireTime: .day7, virtualHostedStyle: true
      )
      XCTAssertThrowsError(try config.s3BucketURL(), bucket)
    }
  }

  func testS3CloudProvider_validate_sendsHEADToBucket() async throws {
    let config = CloudConfiguration(
      providerType: .awsS3,
      bucket: "test-bucket",
      region: "us-east-1",
      endpoint: nil,
      customDomain: nil,
      expireTime: .day7
    )
    let mockSession = MockURLSession { request in
      MockURLSession.makeResponse(statusCode: 200)
    }
    let provider = try S3CloudProvider(config: config, accessKey: "AKIATEST", secretKey: "SECRET", session: mockSession)

    try await provider.validate()

    XCTAssertEqual(mockSession.requests.count, 1)
    XCTAssertEqual(mockSession.requests.first?.httpMethod, "HEAD")
    XCTAssertTrue(mockSession.requests.first?.url?.absoluteString.contains("test-bucket") == true)
  }

  func testS3CloudProvider_validate_403throwsInvalidCredentials() async throws {
    let config = CloudConfiguration(
      providerType: .awsS3,
      bucket: "test-bucket",
      region: "us-east-1",
      endpoint: nil,
      customDomain: nil,
      expireTime: .day7
    )
    let mockSession = MockURLSession { request in
      MockURLSession.makeResponse(statusCode: 403)
    }
    let provider = try S3CloudProvider(config: config, accessKey: "AKIATEST", secretKey: "SECRET", session: mockSession)

    do {
      try await provider.validate()
      XCTFail("Expected invalidCredentials error")
    } catch {
      guard case CloudError.invalidCredentials = error else {
        return XCTFail("Expected invalidCredentials, got \(error)")
      }
    }
  }

  func testS3CloudProvider_delete_sendsDELETEToObjectURL() async throws {
    let config = CloudConfiguration(
      providerType: .awsS3,
      bucket: "test-bucket",
      region: "us-east-1",
      endpoint: nil,
      customDomain: nil,
      expireTime: .day7
    )
    let mockSession = MockURLSession { request in
      MockURLSession.makeResponse(statusCode: 204)
    }
    let provider = try S3CloudProvider(config: config, accessKey: "AKIATEST", secretKey: "SECRET", session: mockSession)

    try await provider.delete(key: "snapzy/test.png")

    XCTAssertEqual(mockSession.requests.count, 1)
    XCTAssertEqual(mockSession.requests.first?.httpMethod, "DELETE")
  }

  // MARK: - Object Keys

  func testS3CloudProvider_generateObjectKey_short_isRandomAndUnderPrefix() {
    let keys = (0..<1000).map { _ in
      S3CloudProvider.generateObjectKey(fileName: "Snapzy_2026-11-04_15-27-49_181.png", style: .short)
    }

    for key in keys {
      assertKey(key, matches: #"^snapzy/[0-9A-Za-z]{12}\.png$"#)
    }
    XCTAssertEqual(Set(keys).count, keys.count)
  }

  func testS3CloudProvider_generateObjectKey_short_leavesFileNameOutOfTheKey() {
    let key = S3CloudProvider.generateObjectKey(fileName: "Résumé C# (final) ?.mp4", style: .short)

    assertKey(key, matches: #"^snapzy/[0-9A-Za-z]{12}\.mp4$"#)
  }

  func testS3CloudProvider_generateObjectKey_short_withoutExtension() {
    let key = S3CloudProvider.generateObjectKey(fileName: "capture", style: .short)

    assertKey(key, matches: #"^snapzy/[0-9A-Za-z]{12}$"#)
  }

  func testS3CloudProvider_generateObjectKey_descriptive_keepsTheFormatForOrdinaryNames() {
    let key = S3CloudProvider.generateObjectKey(fileName: "Snapzy_2026-11-04 at 15.27.49.png", style: .descriptive)

    assertKey(key, matches: #"^snapzy/[0-9]+-[0-9a-f]{8}-snapzy_2026-11-04-at-15\.27\.49\.png$"#)
  }

  func testS3CloudProvider_generateObjectKey_descriptive_sanitizesSpecialCharacters() {
    let key = S3CloudProvider.generateObjectKey(fileName: "Résumé C# (final) ?.mp4", style: .descriptive)

    assertKey(key, matches: #"^snapzy/[0-9]+-[0-9a-f]{8}-resume-c-final\.mp4$"#)
  }

  func testS3CloudProvider_generateObjectKey_descriptive_spellsOtherScriptsInASCII() {
    let vietnamese = S3CloudProvider.generateObjectKey(fileName: "Ảnh đẹp.png", style: .descriptive)
    let chinese = S3CloudProvider.generateObjectKey(fileName: "微信.png", style: .descriptive)

    assertKey(vietnamese, matches: #"^snapzy/[0-9]+-[0-9a-f]{8}-anh-dep\.png$"#)
    assertKey(chinese, matches: #"^snapzy/[0-9]+-[0-9a-f]{8}-wei-xin\.png$"#)
  }

  func testS3CloudProvider_generateObjectKey_descriptive_withoutUsableNameOrExtension() {
    let noName = S3CloudProvider.generateObjectKey(fileName: "###.png", style: .descriptive)
    let noExtension = S3CloudProvider.generateObjectKey(fileName: "capture", style: .descriptive)

    assertKey(noName, matches: #"^snapzy/[0-9]+-[0-9a-f]{8}\.png$"#)
    assertKey(noExtension, matches: #"^snapzy/[0-9]+-[0-9a-f]{8}-capture$"#)
  }

  func testS3CloudProvider_generateObjectKey_descriptive_cutsALongNameToFitTheKeyLimit() {
    // A valid 249-byte macOS file name. Each ligature is spelled out in ASCII, which made
    // the key 1,442 bytes, past the limit S3 and R2 accept.
    let fileName = String(repeating: "\u{FDFA}", count: 83) + ".png"
    let key = S3CloudProvider.generateObjectKey(fileName: fileName, style: .descriptive)

    XCTAssertLessThanOrEqual(key.utf8.count, S3CloudProvider.maxObjectKeyLength)
    XCTAssertGreaterThan(key.utf8.count, 1000)
    assertKey(key, matches: #"^snapzy/[0-9]+-[0-9a-f]{8}-[0-9a-z._-]+\.png$"#)
  }

  func testS3CloudProvider_generateObjectKey_needsNoURLEncodingInEitherStyle() throws {
    let fileNames = [
      "a#b?c%d&e=f+g.png", "100% done.png", "Résumé C# (final) ?.mp4", "微信 截图.png", "🎉.gif",
      "###.png", "capture", ".hidden", "trailing.", "weird.p#g", "two words.m p4",
    ]

    for style in CloudShareLinkStyle.allCases {
      for fileName in fileNames {
        let key = S3CloudProvider.generateObjectKey(fileName: fileName, style: style)

        assertKey(key, matches: #"^snapzy/[0-9A-Za-z_-][0-9A-Za-z._-]*$"#)
        let url = try XCTUnwrap(URL(string: "https://share.example.com/\(key)"))
        XCTAssertEqual(url.path, "/\(key)")
        XCTAssertNil(url.fragment)
        XCTAssertNil(url.query)
      }
    }
  }

  private func assertKey(
    _ key: String,
    matches pattern: String,
    file: StaticString = #filePath,
    line: UInt = #line
  ) {
    XCTAssertNotNil(key.range(of: pattern, options: .regularExpression), key, file: file, line: line)
  }

  // MARK: - Lifecycle 403 Graceful Handling

  func testS3CloudProvider_setExpiration_403getAndPut_graceful() async throws {
    let config = CloudConfiguration(
      providerType: .awsS3,
      bucket: "test-bucket",
      region: "us-east-1",
      endpoint: nil,
      customDomain: nil,
      expireTime: .day7
    )
    let mockSession = MockURLSession { request in
      MockURLSession.makeResponse(statusCode: 403, data: Data("AccessDenied".utf8))
    }
    let provider = try S3CloudProvider(config: config, accessKey: "AKIATEST", secretKey: "SECRET", session: mockSession)

    // Should not throw despite 403 on both GET and PUT lifecycle
    try await provider.setExpiration(days: 7)

    XCTAssertGreaterThanOrEqual(mockSession.requests.count, 1)
    let lifecycleRequests = mockSession.requests.filter { $0.url?.absoluteString.contains("lifecycle") == true }
    XCTAssertGreaterThanOrEqual(lifecycleRequests.count, 1)
  }

  func testS3CloudProvider_removeExpiration_403getAndDelete_graceful() async throws {
    let config = CloudConfiguration(
      providerType: .awsS3,
      bucket: "test-bucket",
      region: "us-east-1",
      endpoint: nil,
      customDomain: nil,
      expireTime: .day7
    )
    let mockSession = MockURLSession { request in
      MockURLSession.makeResponse(statusCode: 403, data: Data("AccessDenied".utf8))
    }
    let provider = try S3CloudProvider(config: config, accessKey: "AKIATEST", secretKey: "SECRET", session: mockSession)

    // Should not throw despite 403 on both GET and DELETE lifecycle
    try await provider.removeExpiration()

    XCTAssertGreaterThanOrEqual(mockSession.requests.count, 1)
    let lifecycleRequests = mockSession.requests.filter { $0.url?.absoluteString.contains("lifecycle") == true }
    XCTAssertGreaterThanOrEqual(lifecycleRequests.count, 1)
  }

  func testS3CloudProvider_setExpiration_403getAnd200put_putsFreshRule() async throws {
    let config = CloudConfiguration(
      providerType: .awsS3,
      bucket: "test-bucket",
      region: "us-east-1",
      endpoint: nil,
      customDomain: nil,
      expireTime: .day7
    )
    let mockSession = MockURLSession { request in
      MockURLSession.makeResponse(statusCode: 200)
    }
    let provider = try S3CloudProvider(config: config, accessKey: "AKIATEST", secretKey: "SECRET", session: mockSession)

    try await provider.setExpiration(days: 7)

    let putRequest = mockSession.requests.first { $0.httpMethod == "PUT" }
    XCTAssertNotNil(putRequest)
    XCTAssertTrue(putRequest?.url?.absoluteString.contains("lifecycle") == true)

    // Verify body contains the snapzy expiration rule
    if let bodyData = putRequest?.httpBody,
       let body = String(data: bodyData, encoding: .utf8) {
      XCTAssertTrue(body.contains("snapzy-auto-expire"))
      XCTAssertTrue(body.contains("<Days>7</Days>"))
    } else {
      XCTFail("PUT lifecycle request should have body data")
    }
  }

  func testS3CloudProvider_removeExpiration_onlySnapzyRule_deletesConfig() async throws {
    let config = CloudConfiguration(
      providerType: .awsS3,
      bucket: "test-bucket",
      region: "us-east-1",
      endpoint: nil,
      customDomain: nil,
      expireTime: .day7
    )
    let rulesXML = "<LifecycleConfiguration><Rule><ID>snapzy-auto-expire</ID><Status>Enabled</Status></Rule></LifecycleConfiguration>"
    let mockSession = MockURLSession { request in
      MockURLSession.makeResponse(statusCode: 200, data: Data(rulesXML.utf8))
    }
    let provider = try S3CloudProvider(config: config, accessKey: "AKIATEST", secretKey: "SECRET", session: mockSession)

    try await provider.removeExpiration()

    let deleteRequest = mockSession.requests.first { $0.httpMethod == "DELETE" }
    XCTAssertNotNil(deleteRequest)
    XCTAssertTrue(deleteRequest?.url?.absoluteString.contains("lifecycle") == true)
  }

  func testS3CloudProvider_removeExpiration_noSnapzyRule_leavesBucketUntouched() async throws {
    let config = CloudConfiguration(
      providerType: .awsS3,
      bucket: "test-bucket",
      region: "us-east-1",
      endpoint: nil,
      customDomain: nil,
      expireTime: .day7
    )
    let rulesXML = "<LifecycleConfiguration><Rule><ID>user-rule</ID><Status>Enabled</Status></Rule></LifecycleConfiguration>"
    let mockSession = MockURLSession { request in
      MockURLSession.makeResponse(statusCode: 200, data: Data(rulesXML.utf8))
    }
    let provider = try S3CloudProvider(config: config, accessKey: "AKIATEST", secretKey: "SECRET", session: mockSession)

    try await provider.removeExpiration()

    XCTAssertEqual(mockSession.requests.map(\.httpMethod), ["GET"])
  }

  /// Regression: AWSV4Signer must preserve non-standard ports (e.g. MinIO :9000) in both
  /// the Host signing header and presigned URLs.
  func testAWSV4Signer_preservesCustomPortInHostHeaderAndPresignedURL() throws {
    let endpointURL = URL(string: "http://localhost:9000/my-bucket/snapzy/shot.png")!
    var request = URLRequest(url: endpointURL)
    request.httpMethod = "PUT"

    let signed = try AWSV4Signer.sign(
      request: request,
      accessKey: "AKIAIOSFODNN7EXAMPLE",
      secretKey: "wJalrXUtnFEMI/K7MDENG/bPxRfiCYEXAMPLEKEY",
      region: "us-east-1",
      payloadHash: "UNSIGNED-PAYLOAD"
    )
    XCTAssertEqual(signed.value(forHTTPHeaderField: "Host"), "localhost:9000")

    let presigned = try AWSV4Signer.presignURL(
      url: endpointURL,
      accessKey: "AKIAIOSFODNN7EXAMPLE",
      secretKey: "wJalrXUtnFEMI/K7MDENG/bPxRfiCYEXAMPLEKEY",
      region: "us-east-1"
    )
    XCTAssertEqual(presigned.port, 9000)
    XCTAssertTrue(presigned.absoluteString.hasPrefix("http://localhost:9000/my-bucket/snapzy/shot.png?"))
  }

  /// Regression: trailing slashes in customDomain or endpoint must not produce double slashes.
  func testS3CloudProvider_trimsTrailingSlashInCustomDomainAndEndpoint() async throws {
    let mockSession = MockURLSession { _ in
      MockURLSession.makeResponse(statusCode: 200)
    }
    let configWithCustomDomain = CloudConfiguration(
      providerType: .awsS3,
      bucket: "my-bucket",
      region: "us-east-1",
      endpoint: "https://s3.us-east-1.amazonaws.com/",
      customDomain: "https://cdn.example.com/",
      expireTime: .permanent
    )
    let providerWithCustomDomain = try S3CloudProvider(
      config: configWithCustomDomain,
      accessKey: "k",
      secretKey: "s",
      session: mockSession
    )
    XCTAssertEqual(
      providerWithCustomDomain.generatePublicURL(for: "snapzy/shot.png").absoluteString,
      "https://cdn.example.com/snapzy/shot.png"
    )

    let configWithoutCustomDomain = CloudConfiguration(
      providerType: .awsS3,
      bucket: "my-bucket",
      region: "us-east-1",
      endpoint: "https://s3.us-east-1.amazonaws.com/",
      customDomain: nil,
      expireTime: .permanent
    )
    let providerWithoutCustomDomain = try S3CloudProvider(
      config: configWithoutCustomDomain,
      accessKey: "k",
      secretKey: "s",
      session: mockSession
    )
    XCTAssertEqual(
      providerWithoutCustomDomain.generatePublicURL(for: "snapzy/shot.png").absoluteString,
      "https://s3.us-east-1.amazonaws.com/my-bucket/snapzy/shot.png"
    )
  }

  /// Regression: S3 continuation tokens contain `+`, `=`, `/` which must be RFC 3986 percent-encoded.
  func testAWSV4Signer_uriEncodeEncodesContinuationTokenDelimiters() {
    XCTAssertEqual(
      AWSV4Signer.uriEncode("1/K7MDENG+bPxRfiCY=="),
      "1%2FK7MDENG%2BbPxRfiCY%3D%3D"
    )
  }

  /// Regression: an endpoint with a trailing slash (e.g. `https://minio.local:9000/`) must not
  /// produce `//bucket` in validate or lifecycle requests.
  func testS3CloudProvider_trailingSlashEndpoint_validateAndLifecycleUseSingleSlash() async throws {
    let config = CloudConfiguration(
      providerType: .awsS3,
      bucket: "test-bucket",
      region: "us-east-1",
      endpoint: " https://minio.local:9000// ",
      customDomain: nil,
      expireTime: .day7
    )
    let mockSession = MockURLSession { _ in
      MockURLSession.makeResponse(statusCode: 200)
    }
    let provider = try S3CloudProvider(config: config, accessKey: "AKIATEST", secretKey: "SECRET", session: mockSession)

    try await provider.validate()
    try await provider.removeExpiration()

    XCTAssertEqual(mockSession.requests.first?.url?.absoluteString, "https://minio.local:9000/test-bucket")
    let urls = mockSession.requests.compactMap { $0.url?.absoluteString }
    XCTAssertGreaterThan(urls.count, 1)
    for url in urls {
      XCTAssertFalse(url.contains("9000//"), "double slash in \(url)")
    }
  }
}
