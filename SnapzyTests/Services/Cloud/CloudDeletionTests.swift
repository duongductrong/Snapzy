import Foundation
import GRDB
import XCTest
@testable import Snapzy

@MainActor
final class CloudDeletionTests: XCTestCase {
  private var tempDir: URL!

  override func setUpWithError() throws {
    try super.setUpWithError()
    tempDir = FileManager.default.temporaryDirectory
      .appendingPathComponent("SnapzyTests_CloudDeletion", isDirectory: true)
      .appendingPathComponent(UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
  }

  override func tearDownWithError() throws {
    if let tempDir {
      try? FileManager.default.removeItem(at: tempDir)
    }
    try super.tearDownWithError()
  }

  // MARK: - Helpers

  private func s3Destination(
    _ bucket: String,
    region: String = "us-east-1",
    endpoint: String? = nil,
    customDomain: String? = "cdn.example.com",
    expireTime: CloudExpireTime = .day7
  ) -> CloudConfiguration {
    CloudConfiguration(
      providerType: .awsS3,
      bucket: bucket,
      region: region,
      endpoint: endpoint,
      customDomain: customDomain,
      expireTime: expireTime
    )
  }

  private func r2Destination(
    _ bucket: String,
    region: String = "auto",
    endpoint: String? = "https://account123.r2.cloudflarestorage.com"
  ) -> CloudConfiguration {
    CloudConfiguration(
      providerType: .cloudflareR2,
      bucket: bucket,
      region: region,
      endpoint: endpoint,
      customDomain: "cdn.example.com",
      expireTime: .day7
    )
  }

  private func googleDestination(folder: String = "Snapzy") -> CloudConfiguration {
    CloudConfiguration(
      providerType: .googleDrive,
      bucket: folder,
      region: "",
      endpoint: nil,
      customDomain: nil,
      expireTime: .permanent
    )
  }

  private func makeRecord(
    _ key: String,
    provider: CloudProviderType = .awsS3,
    destinationID: String? = nil
  ) -> CloudUploadRecord {
    CloudUploadRecord(
      id: UUID(),
      fileName: key,
      publicURL: URL(string: "https://cdn.example.com/\(key)")!,
      key: key,
      fileSize: 1_024,
      uploadedAt: Date(),
      providerType: provider,
      expireTime: .day7,
      contentType: "image/png",
      destinationID: destinationID
    )
  }

  // MARK: - Bulk Delete Policy

  func testOnlySuccessfulDeletesInTheOriginalBucketLeaveHistory() async {
    let destA = s3Destination("a")
    let destB = s3Destination("b")

    let failed = makeRecord("failed", destinationID: destA.uploadDestinationID())
    let foreign = makeRecord("foreign", destinationID: destB.uploadDestinationID())
    let legacy = makeRecord("legacy", destinationID: nil)
    let web = makeRecord("web", provider: .imgbb, destinationID: nil)
    let success = makeRecord("saved", destinationID: destA.uploadDestinationID())
    let batch = [failed, foreign, legacy, web, success]

    var requested: [String] = []
    var removed: [UUID] = []
    var erroredKeys: [String] = []

    do {
      try await CloudManager.deleteUploads(
        batch,
        from: destA,
        delete: { key in
          requested.append(key)
          if key == "failed" { throw URLError(.timedOut) }
        },
        didDelete: { removed.append($0) },
        onItemError: { record, _ in erroredKeys.append(record.key) }
      )
      XCTFail("Expected partial failure")
    } catch {
      XCTAssertEqual(requested, ["failed", "saved"])
      XCTAssertEqual(removed, [success.id])
      XCTAssertEqual(erroredKeys, ["failed", "foreign", "legacy"])
    }
  }

  func testWebOnlyBulkDeleteKeepsRecordsAndReportsKeptCount() async throws {
    let imgbb = makeRecord("imgbb-1", provider: .imgbb)
    let custom = makeRecord("custom-1", provider: .customHTTP)
    var requested: [String] = []
    var removed: [UUID] = []

    let result = try await CloudManager.deleteUploads(
      [imgbb, custom],
      from: s3Destination("a"),
      delete: { requested.append($0) },
      didDelete: { removed.append($0) }
    )

    XCTAssertTrue(requested.isEmpty)
    XCTAssertTrue(removed.isEmpty)
    XCTAssertEqual(result, CloudManager.BulkDeleteResult(deletedCount: 0, keptWebOnlyCount: 2))
  }

  func testMixedS3AndWebOnlyBulkDeleteRemovesS3AndKeepsWebOnly() async throws {
    let destA = s3Destination("a")
    let s3Record = makeRecord("shot.png", destinationID: destA.uploadDestinationID())
    let imgbbRecord = makeRecord("ibb-1", provider: .imgbb)
    var requested: [String] = []
    var removed: [UUID] = []

    let result = try await CloudManager.deleteUploads(
      [s3Record, imgbbRecord],
      from: destA,
      delete: { requested.append($0) },
      didDelete: { removed.append($0) }
    )

    XCTAssertEqual(requested, ["shot.png"])
    XCTAssertEqual(removed, [s3Record.id])
    XCTAssertEqual(result, CloudManager.BulkDeleteResult(deletedCount: 1, keptWebOnlyCount: 1))
  }

  func testBulkDeleteCancellationStopsImmediatelyAndPreservesRemainingRecords() async {
    let destA = s3Destination("a")
    let first = makeRecord("first", destinationID: destA.uploadDestinationID())
    let second = makeRecord("second", destinationID: destA.uploadDestinationID())
    var requested: [String] = []
    var removed: [UUID] = []

    do {
      try await CloudManager.deleteUploads(
        [first, second],
        from: destA,
        delete: { key in
          requested.append(key)
          throw CancellationError()
        },
        didDelete: { removed.append($0) }
      )
      XCTFail("Expected CancellationError")
    } catch is CancellationError {
      XCTAssertEqual(requested, ["first"])
      XCTAssertTrue(removed.isEmpty)
    } catch {
      XCTFail("Expected CancellationError, got \(error)")
    }
  }

  // MARK: - Destination Fingerprint Normalization

  func testS3DestinationID_doesNotDeleteThroughADifferentRequestHost() {
    var config = s3Destination("shots", region: "us-east-1", endpoint: "https://s3.example.test")
    let legacyID = config.uploadDestinationID()
    config.virtualHostedStyle = false
    XCTAssertEqual(config.uploadDestinationID(), legacyID)
    config.virtualHostedStyle = true
    XCTAssertNotEqual(config.uploadDestinationID(), legacyID)
  }

  func testS3DestinationID_normalizesRegionCaseDefaultAndEndpointSlashes() {
    let defaultConfig = s3Destination("my-bucket", region: "us-east-1", endpoint: nil, customDomain: "cdn-a.example.com", expireTime: .day7)
    let equivalentConfig = s3Destination(" my-bucket ", region: "", endpoint: "HTTPS://S3.US-EAST-1.AMAZONAWS.COM///", customDomain: "cdn-b.example.com", expireTime: .permanent)
    let customMinioA = s3Destination("my-bucket", region: "US-EAST-1", endpoint: "http://LOCALHOST:9000/")
    let customMinioB = s3Destination("my-bucket", region: "us-east-1", endpoint: "http://localhost:9000")
    let differentBucket = s3Destination("other-bucket", region: "us-east-1", endpoint: nil)
    let differentRegion = s3Destination("my-bucket", region: "eu-west-1", endpoint: nil)

    XCTAssertNotNil(defaultConfig.uploadDestinationID())
    XCTAssertEqual(defaultConfig.uploadDestinationID(), equivalentConfig.uploadDestinationID())
    XCTAssertEqual(customMinioA.uploadDestinationID(), customMinioB.uploadDestinationID())
    XCTAssertNotEqual(defaultConfig.uploadDestinationID(), customMinioA.uploadDestinationID())
    XCTAssertNotEqual(defaultConfig.uploadDestinationID(), differentBucket.uploadDestinationID())
    XCTAssertNotEqual(defaultConfig.uploadDestinationID(), differentRegion.uploadDestinationID())
    XCTAssertNil(s3Destination("   ").uploadDestinationID())
  }

  func testR2DestinationID_ignoresStaleRegionAndNormalizesEndpoint() {
    let fromFreshForm = r2Destination("media", region: "us-east-1", endpoint: "https://acc123.r2.cloudflarestorage.com/")
    let fromSwitchedS3 = r2Destination("media", region: "eu-west-1", endpoint: "HTTPS://ACC123.R2.CLOUDFLARESTORAGE.COM")
    let canonical = r2Destination("media", region: "auto", endpoint: "https://acc123.r2.cloudflarestorage.com")
    let otherAccount = r2Destination("media", region: "auto", endpoint: "https://acc999.r2.cloudflarestorage.com")

    XCTAssertNotNil(canonical.uploadDestinationID())
    XCTAssertEqual(fromFreshForm.uploadDestinationID(), canonical.uploadDestinationID())
    XCTAssertEqual(fromSwitchedS3.uploadDestinationID(), canonical.uploadDestinationID())
    XCTAssertNotEqual(otherAccount.uploadDestinationID(), canonical.uploadDestinationID())
    XCTAssertNil(r2Destination("media", endpoint: nil).uploadDestinationID())
  }

  func testGoogleDriveDestinationID_bindsToAccountEmailNotFolderName() {
    let folderEmpty = googleDestination(folder: "")
    let folderSnapzy = googleDestination(folder: "Snapzy")
    let folderArchive = googleDestination(folder: "Screenshots")

    let idA = folderSnapzy.uploadDestinationID(googleAccountEmail: "Alice@Example.com ")
    let recordA = makeRecord("file-id-1", provider: .googleDrive, destinationID: idA)

    XCTAssertNotNil(idA)
    XCTAssertTrue(recordA.belongs(to: folderEmpty, googleAccountEmail: "alice@example.com"))
    XCTAssertTrue(recordA.belongs(to: folderArchive, googleAccountEmail: "alice@example.com"))
    XCTAssertFalse(recordA.belongs(to: folderSnapzy, googleAccountEmail: "bob@example.com"))
    XCTAssertFalse(recordA.belongs(to: folderSnapzy, googleAccountEmail: nil))

    // Missing account email must never match legacy nil destinationID
    let legacyGoogle = makeRecord("file-id-legacy", provider: .googleDrive, destinationID: nil)
    XCTAssertFalse(legacyGoogle.belongs(to: folderSnapzy, googleAccountEmail: nil))
    XCTAssertFalse(legacyGoogle.belongs(to: folderSnapzy, googleAccountEmail: "alice@example.com"))
  }

  func testWebOnlyProvidersNeverProduceDestinationIDOrMatch() {
    let imgbbConfig = CloudConfiguration(providerType: .imgbb, bucket: "", region: "", endpoint: nil, customDomain: nil, expireTime: .day7)
    let customConfig = CloudConfiguration(providerType: .customHTTP, bucket: "", region: "", endpoint: nil, customDomain: nil, expireTime: .permanent)

    XCTAssertNil(imgbbConfig.uploadDestinationID())
    XCTAssertNil(customConfig.uploadDestinationID())

    let imgbbRecord = makeRecord("1", provider: .imgbb, destinationID: nil)
    XCTAssertFalse(imgbbRecord.belongs(to: imgbbConfig))
  }

  // MARK: - SQLite Migration v4 -> v5 & Selective Removal

  func testDatabaseMigrationV5_preservesLegacyRowsAndSupportsSelectiveRemoval() throws {
    let dbURL = tempDir.appendingPathComponent("legacy-v4.db")
    let legacyPool = try DatabasePool(path: dbURL.path)

    var legacyMigrator = DatabaseMigrator()
    legacyMigrator.registerMigration("v1_createCloudUploadRecords") { db in
      try db.create(table: "cloudUploadRecord") { t in
        t.column("id", .text).primaryKey()
        t.column("fileName", .text).notNull()
        t.column("publicURL", .text).notNull()
        t.column("key", .text).notNull()
        t.column("fileSize", .integer).notNull()
        t.column("uploadedAt", .datetime).notNull()
        t.column("providerType", .text).notNull()
        t.column("expireTime", .text).notNull()
        t.column("contentType", .text)
      }
      try db.create(index: "idx_cloudUploadRecord_uploadedAt", on: "cloudUploadRecord", columns: ["uploadedAt"])
      try db.create(index: "idx_cloudUploadRecord_key", on: "cloudUploadRecord", columns: ["key"])
    }
    legacyMigrator.registerMigration("v2_createCaptureHistoryRecords") { db in
      try db.create(table: "captureHistoryRecord") { t in
        t.column("id", .text).primaryKey()
        t.column("filePath", .text).notNull()
        t.column("fileName", .text).notNull()
        t.column("captureType", .text).notNull()
        t.column("fileSize", .integer).notNull()
        t.column("capturedAt", .datetime).notNull()
        t.column("width", .integer)
        t.column("height", .integer)
        t.column("duration", .double)
        t.column("thumbnailPath", .text)
        t.column("isDeleted", .boolean).notNull().defaults(to: false)
      }
      try db.create(index: "idx_captureHistory_type", on: "captureHistoryRecord", columns: ["captureType"])
      try db.create(index: "idx_captureHistory_capturedAt", on: "captureHistoryRecord", columns: ["capturedAt"])
      try db.create(index: "idx_captureHistory_deleted", on: "captureHistoryRecord", columns: ["isDeleted"])
    }
    legacyMigrator.registerMigration("v3_addCloudUploadDeleteURL") { db in
      try db.alter(table: "cloudUploadRecord") { t in
        t.add(column: "deleteURL", .text)
      }
    }
    legacyMigrator.registerMigration("v4_addCaptureHistoryProjectLink") { db in
      try db.alter(table: "captureHistoryRecord") { t in
        t.add(column: "projectPath", .text)
        t.add(column: "projectBookmarkData", .blob)
      }
    }
    try legacyMigrator.migrate(legacyPool)

    let legacyID = UUID()
    try legacyPool.write { db in
      try db.execute(
        sql: """
          INSERT INTO cloudUploadRecord (id, fileName, publicURL, key, fileSize, uploadedAt, providerType, expireTime, contentType, deleteURL)
          VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
          """,
        arguments: [
          legacyID,
          "legacy.png",
          "https://cdn.example.com/snapzy/legacy.png",
          "snapzy/legacy.png",
          512,
          Date(timeIntervalSince1970: 1_700_000_000),
          "aws_s3",
          "7d",
          "image/png",
          nil,
        ]
      )
    }

    // Reopen through production DatabaseManager -> runs v5_addUploadDestination in place.
    let upgraded = try DatabaseManager.openDatabase(at: dbURL)
    let dest = s3Destination("bucket-a")
    let legacyRow = try XCTUnwrap(upgraded.dbPool.read { db in try CloudUploadRecord.fetchOne(db, id: legacyID) })
    XCTAssertNil(legacyRow.destinationID)
    XCTAssertFalse(legacyRow.belongs(to: dest))

    // Insert a verified record + a concurrent in-flight record, delete only the verified one by ID.
    let deletable = makeRecord("snapzy/deletable.png", destinationID: dest.uploadDestinationID())
    let concurrentNew = makeRecord("snapzy/concurrent.png", destinationID: dest.uploadDestinationID())
    try upgraded.dbPool.write { db in
      try deletable.insert(db)
      try concurrentNew.insert(db)
    }

    let queriedByKey = try upgraded.dbPool.read { db in
      try CloudUploadRecord.filter(Column("key") == "snapzy/deletable.png").fetchAll(db)
    }
    XCTAssertEqual(queriedByKey.map(\.id), [deletable.id])
    XCTAssertTrue(queriedByKey.allSatisfy { $0.belongs(to: dest) })

    let didDelete = try upgraded.dbPool.write { db in
      try CloudUploadRecord.deleteOne(db, id: deletable.id)
    }
    XCTAssertTrue(didDelete)

    let remainingIDs = try upgraded.dbPool.read { db in
      Set(try CloudUploadRecord.fetchAll(db).map(\.id))
    }
    XCTAssertEqual(remainingIDs, Set([legacyID, concurrentNew.id]))
  }

  func testClearConfigurationDefaults_clearsGoogleAccountEmail() {
    let suiteName = "CloudDeletionTests.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suiteName)!
    defer { defaults.removePersistentDomain(forName: suiteName) }

    defaults.set("alice@example.com", forKey: PreferencesKeys.cloudGoogleAccountEmail)
    CloudManager.clearConfigurationDefaults(defaults)

    XCTAssertNil(defaults.string(forKey: PreferencesKeys.cloudGoogleAccountEmail))
  }

  func testUnverifiableUploadDestinationErrorUsesLocalizedCopy() {
    XCTAssertEqual(
      CloudError.unverifiableUploadDestination.errorDescription,
      L10n.CloudOperation.unverifiableUploadDestination
    )
    XCTAssertFalse(L10n.CloudOperation.unverifiableUploadDestination.isEmpty)
  }
}
