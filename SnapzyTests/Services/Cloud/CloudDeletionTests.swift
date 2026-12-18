import XCTest
@testable import Snapzy

@MainActor
final class CloudDeletionTests: XCTestCase {
  private func destination(_ bucket: String) -> CloudConfiguration {
    CloudConfiguration(providerType: .awsS3, bucket: bucket, region: "us-east-1",
                       endpoint: nil, customDomain: "cdn.example.com", expireTime: .day7)
  }

  private func record(_ key: String, bucket: String?, provider: CloudProviderType = .awsS3) -> CloudUploadRecord {
    CloudUploadRecord(id: UUID(), fileName: key, publicURL: URL(fileURLWithPath: "/test"),
                      key: key, fileSize: 1, uploadedAt: Date(), providerType: provider,
                      expireTime: .day7, contentType: nil,
                      destinationID: bucket.map { destination($0).uploadDestinationID })
  }

  func testOnlySuccessfulDeletesInTheOriginalBucketLeaveHistory() async {
    let success = record("saved", bucket: "a")
    let web = record("web", bucket: nil, provider: .imgbb)
    let batch = [record("failed", bucket: "a"), record("foreign", bucket: "b"),
                 record("legacy", bucket: nil), web, success]
    var requested: [String] = []
    var removed: [UUID] = []
    do {
      try await CloudManager.deleteUploads(batch, from: destination("a"), delete: { key in
        requested.append(key)
        if key == "failed" { throw URLError(.timedOut) }
      }, didDelete: { removed.append($0) })
      XCTFail("Expected partial failure")
    } catch {
      XCTAssertEqual(requested, ["failed", "saved"])
      XCTAssertEqual(removed, [success.id])
    }
  }
}
