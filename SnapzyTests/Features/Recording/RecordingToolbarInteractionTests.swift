//
//  RecordingToolbarInteractionTests.swift
//  SnapzyTests
//
//  Regression coverage for recording toolbar hit targets.
//

import AppKit
@testable import Snapzy
import SwiftUI
import XCTest

@MainActor
final class RecordingToolbarInteractionTests: XCTestCase {
  func testRecordButton_dispatchesFromPaddedSurface() throws {
    try skipIfRunningInCI("Requires an onscreen hosting window and synthetic mouse events")
    var didRecord = false
    let state = RecordingToolbarState()
    let host = NSHostingView(
      rootView: ToolbarRecordSplitButton(state: state, onRecord: { didRecord = true })
    )
    host.frame = NSRect(origin: .zero, size: host.fittingSize)
    let window = NSWindow(
      contentRect: host.frame,
      styleMask: [.borderless],
      backing: .buffered,
      defer: false
    )
    window.isReleasedWhenClosed = false
    window.contentView = host
    window.orderFrontRegardless()
    window.makeKey()
    defer { window.close() }

    host.layoutSubtreeIfNeeded()
    RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.2))

    let clickPoint = CGPoint(x: 2, y: host.bounds.midY)
    try window.sendEvent(XCTUnwrap(mouseEvent(.leftMouseDown, at: clickPoint, window: window)))
    try window.sendEvent(XCTUnwrap(mouseEvent(.leftMouseUp, at: clickPoint, window: window)))

    XCTAssertTrue(didRecord)
  }

  /// The toolbar window is sized once, so switching the type must not change the button's width.
  func testRecordSplitButton_keepsWidthAcrossOutputModes() {
    let state = RecordingToolbarState()
    let originalMode = state.outputMode
    defer { state.outputMode = originalMode }

    for style in RecordingToolbarDisplayStyle.allCases {
      let widths = RecordingOutputMode.allCases.map { mode -> CGFloat in
        state.outputMode = mode
        return NSHostingView(
          rootView: ToolbarRecordSplitButton(state: state, onRecord: {})
            .environment(\.recordingToolbarDisplayStyle, style)
        ).fittingSize.width
      }
      XCTAssertEqual(Set(widths).count, 1, "\(style) width changes with the output mode: \(widths)")
    }
  }

  func testRecordSplitButton_chevronSwitchesOutputModeWithoutRecording() throws {
    try skipIfRunningInCI("Requires an onscreen hosting window and synthetic mouse events")
    let defaults = UserDefaults.standard
    let savedMode = defaults.string(forKey: PreferencesKeys.recordingOutputMode)
    defer { defaults.set(savedMode, forKey: PreferencesKeys.recordingOutputMode) }

    var didRecord = false
    let state = RecordingToolbarState()
    state.outputMode = .video
    let host = NSHostingView(
      rootView: ToolbarRecordSplitButton(state: state, onRecord: { didRecord = true })
    )
    host.frame = NSRect(origin: .zero, size: host.fittingSize)
    let window = NSWindow(
      contentRect: host.frame.offsetBy(dx: 300, dy: 400),
      styleMask: [.borderless],
      backing: .buffered,
      defer: false
    )
    window.isReleasedWhenClosed = false
    window.contentView = host
    window.orderFrontRegardless()
    defer { window.close() }
    RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.2))

    try click(at: CGPoint(x: host.bounds.maxX - 6, y: host.bounds.midY), in: window)
    RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.6))
    let popover = try XCTUnwrap(window.childWindows?.first, "Chevron should open the type popover")

    // GIF is the last row, so it sits in the lower part of the popover content.
    let content = try XCTUnwrap(popover.contentView)
    let frame = content.convert(content.bounds, to: nil)
    try click(at: CGPoint(x: frame.midX, y: frame.minY + frame.height * 0.3), in: popover)
    RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.8))

    XCTAssertEqual(state.outputMode, .gif)
    XCTAssertEqual(defaults.string(forKey: PreferencesKeys.recordingOutputMode), RecordingOutputMode.gif.rawValue)
    XCTAssertFalse(popover.isVisible, "Choosing a type should close the popover")
    XCTAssertFalse(didRecord)
  }

  func testDevicePopover_rowSelectsDevice() throws {
    try skipIfRunningInCI("Requires an onscreen hosting window and synthetic mouse events")
    var selected: [String] = []
    var toggles: [Bool] = []
    let host = NSHostingView(
      rootView: RecordingToolbarDevicePopover(
        title: "Microphone",
        isOn: false,
        selectedDeviceID: "a",
        loadDevices: {
          [
            RecordingToolbarDeviceItem(id: "a", title: "A", systemImage: "mic.fill"),
            RecordingToolbarDeviceItem(id: "b", title: "B", systemImage: "mic.fill"),
          ]
        },
        onToggle: { toggles.append($0) },
        onSelect: { selected.append($0) },
        settings: { EmptyView() }
      )
    )
    let window = NSWindow(
      contentRect: NSRect(x: 300, y: 400, width: 292, height: 140),
      styleMask: [.borderless],
      backing: .buffered,
      defer: false
    )
    window.isReleasedWhenClosed = false
    window.contentView = host
    window.orderFrontRegardless()
    window.makeKey()
    defer { window.close() }
    RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.3))
    window.setContentSize(host.fittingSize)
    RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.2))

    // Rows are 34pt tall, stacked up from the 12pt bottom padding; "B" is the last one.
    try click(at: CGPoint(x: 200, y: 12 + 17), in: window)
    RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.2))
    XCTAssertEqual(selected, ["b"])
    XCTAssertEqual(toggles, [])
  }

  func testCameraSettings_keepPopoverHeightWhenCameraTurnsOff() {
    let state = RecordingToolbarState()
    let heights = [true, false].map { isOn -> CGFloat in
      state.captureCamera = isOn
      return NSHostingView(rootView: RecordingToolbarCameraSettings(state: state).frame(width: 268)).fittingSize.height
    }
    XCTAssertEqual(heights[0], heights[1])
  }

  private func click(at location: CGPoint, in window: NSWindow) throws {
    try window.sendEvent(XCTUnwrap(mouseEvent(.leftMouseDown, at: location, window: window)))
    try window.sendEvent(XCTUnwrap(mouseEvent(.leftMouseUp, at: location, window: window)))
  }

  private func mouseEvent(
    _ type: NSEvent.EventType,
    at location: CGPoint,
    window: NSWindow
  ) -> NSEvent? {
    NSEvent.mouseEvent(
      with: type,
      location: location,
      modifierFlags: [],
      timestamp: 0,
      windowNumber: window.windowNumber,
      context: nil,
      eventNumber: 0,
      clickCount: 1,
      pressure: 1
    )
  }
}
