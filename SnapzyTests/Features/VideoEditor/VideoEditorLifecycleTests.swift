//
//  VideoEditorLifecycleTests.swift
//  SnapzyTests
//
//  Closing an editor window must release the editor: its state holds the player, the
//  thumbnails and the decoded video, so a leaked one costs over 100 MB.
//

import AVFoundation
@testable import Snapzy
import XCTest

@MainActor
final class VideoEditorLifecycleTests: XCTestCase {
  private var directory: URL!

  override func setUpWithError() throws {
    directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("VideoEditorLifecycleTests-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
  }

  override func tearDownWithError() throws {
    try? FileManager.default.removeItem(at: directory)
  }

  func testClosingEditorReleasesStateAndWindow() throws {
    let url = try makeVideo()
    weak var weakState: VideoEditorState?
    weak var weakWindow: NSWindow?

    // The app drains an autorelease pool per event, but XCTest keeps one for the whole test, so
    // AppKit's autoreleased window would look leaked. Everything runs inside this pool instead.
    try autoreleasepool {
      let controller = VideoEditorWindowController(url: url)
      let state = try XCTUnwrap(controller.editorState)
      weakState = state
      weakWindow = controller.window
      controller.showWindow(nil)
      spin(1)
      state.play()
      spin(0.5)
      controller.window?.close()
      spin(0.5)
    }
    let deadline = Date().addingTimeInterval(5)
    while weakState != nil || weakWindow != nil, Date() < deadline {
      autoreleasepool { spin(0.05) }
    }
    if ProcessInfo.processInfo.environment["SNAPZY_VE_LEAK_HOLD"] == "1", weakState != nil || weakWindow != nil {
      let state = weakState.map { "\(Unmanaged.passUnretained($0).toOpaque())" } ?? "nil"
      let window = weakWindow.map { "\(Unmanaged.passUnretained($0).toOpaque())" } ?? "nil"
      print("LEAK-HOLD state=\(state) window=\(window)")
      spin(60)
    }
    XCTAssertNil(weakState, "The editor state must be released when its window closes")
    XCTAssertNil(weakWindow, "The editor window must be released when it closes")
  }

  private func spin(_ seconds: TimeInterval) {
    let end = Date().addingTimeInterval(seconds)
    while Date() < end {
      RunLoop.main.run(mode: .default, before: min(end, Date().addingTimeInterval(0.02)))
    }
  }

  private func makeVideo() throws -> URL {
    let made = expectation(description: "video")
    var result: Result<URL, Error>?
    let directory: URL = directory
    Task {
      do {
        result = try await .success(VideoEditorProjectMediaFixtures.makeVideo(
          in: directory,
          name: "clip.mov",
          seconds: 4
        ))
      } catch {
        result = .failure(error)
      }
      made.fulfill()
    }
    wait(for: [made], timeout: 20)
    return try XCTUnwrap(result).get()
  }
}
