import CoreGraphics
import XCTest
@testable import Snapzy

@MainActor
final class SingleFrameEarlyCancelTests: XCTestCase {
  func testCancellationAlreadyDeliveredWhenContinuationIsInstalled() async {
    let completed = expectation(description: "An early cancellation must eventually resume the caller")
    let session = SingleFrameStreamCaptureSession()
    let operation = Task { @MainActor in
      // Exercise the order produced by a task cancelled before the handler is installed.
      withUnsafeCurrentTask { $0?.cancel() }
      do {
        let _: CGImage = try await withTaskCancellationHandler {
          try await withCheckedThrowingContinuation { continuation in
            session.arm(continuation: continuation, timeout: 0.05)
          }
        } onCancel: {
          session.cancel()
        }
        XCTFail("Unexpected image")
      } catch {
        guard case CaptureError.cancelled = error else {
          XCTFail("Expected cancellation, received \(error)")
          completed.fulfill()
          return
        }
      }
      completed.fulfill()
    }
    await fulfillment(of: [completed], timeout: 1)
    operation.cancel()
  }
}
