//
//  HiddenWindowSessionSpacePreservationTests.swift
//  SnapzyTests
//
//  Regression tests for PR #967: non-presentation ordering (capture hide/restore
//  and drag-source restore) must never migrate an editor across Spaces through
//  `.moveToActiveSpace`.
//

import AppKit
@testable import Snapzy
import XCTest

@MainActor
final class HiddenWindowSessionSpacePreservationTests: XCTestCase {
  private static let editorCollectionBehavior: NSWindow.CollectionBehavior = [
    .managed,
    .participatesInCycle,
    .moveToActiveSpace,
    .fullScreenAuxiliary,
  ]
  private static let strippedEditorCollectionBehavior: NSWindow.CollectionBehavior = [
    .managed,
    .participatesInCycle,
    .fullScreenAuxiliary,
  ]

  // MARK: - Shared ordering helper

  func testWithoutSpaceMigrationStripsMoveToActiveSpaceForOrderingScopeAndRestoresExactBehavior() {
    let plainBehavior: NSWindow.CollectionBehavior = [.managed, .fullScreenAuxiliary]
    let editorProbe = OrderProbeWindow(collectionBehavior: Self.editorCollectionBehavior)
    let plainProbe = OrderProbeWindow(collectionBehavior: plainBehavior)
    defer {
      editorProbe.orderOut(nil)
      plainProbe.orderOut(nil)
    }

    var behaviorAfterReactivation: NSWindow.CollectionBehavior?
    NSWindow.withoutSpaceMigration(for: [editorProbe, plainProbe]) {
      editorProbe.orderFront(nil)
      plainProbe.orderFront(nil)
      NSApp.activate(ignoringOtherApps: true)
      behaviorAfterReactivation = editorProbe.collectionBehavior
    }

    XCTAssertEqual(
      editorProbe.orderCalls,
      [OrderCall(action: "orderFront", collectionBehavior: Self.strippedEditorCollectionBehavior)],
      "Only `.moveToActiveSpace` may be removed while ordering"
    )
    XCTAssertEqual(
      plainProbe.orderCalls,
      [OrderCall(action: "orderFront", collectionBehavior: plainBehavior)],
      "Windows without `.moveToActiveSpace` must keep their exact behavior"
    )
    XCTAssertEqual(
      behaviorAfterReactivation,
      Self.strippedEditorCollectionBehavior,
      "`.moveToActiveSpace` must stay removed through reactivation inside the scope"
    )
    XCTAssertEqual(editorProbe.collectionBehavior, Self.editorCollectionBehavior)
    XCTAssertEqual(plainProbe.collectionBehavior, plainBehavior)
  }

  func testSingleWindowWithoutSpaceMigrationStripsMoveToActiveSpaceDuringOrderBack() {
    let probe = OrderProbeWindow(collectionBehavior: Self.editorCollectionBehavior)
    defer { probe.orderOut(nil) }

    probe.withoutSpaceMigration {
      probe.orderBack(nil)
    }

    XCTAssertEqual(
      probe.orderCalls,
      [OrderCall(action: "orderBack", collectionBehavior: Self.strippedEditorCollectionBehavior)]
    )
    XCTAssertEqual(probe.collectionBehavior, Self.editorCollectionBehavior)
  }

  // MARK: - Capture hide/restore

  func testHiddenWindowSessionRestoreStripsMoveToActiveSpaceFromEveryOrderCallAndRestoresBehavior() {
    let plainBehavior: NSWindow.CollectionBehavior = [.managed, .fullScreenAuxiliary]
    let background = OrderProbeWindow(collectionBehavior: Self.editorCollectionBehavior)
    let plain = OrderProbeWindow(collectionBehavior: plainBehavior)
    let key = OrderProbeWindow(collectionBehavior: Self.editorCollectionBehavior)
    defer { [background, plain, key].forEach { $0.orderOut(nil) } }

    let session = ScreenCaptureViewModel.HiddenWindowSession(
      windows: [background, plain, key],
      keyWindow: key,
      mainWindow: nil,
      shouldReactivateApp: false
    )
    session.restore()

    XCTAssertEqual(
      background.orderCalls,
      [OrderCall(action: "orderFront", collectionBehavior: Self.strippedEditorCollectionBehavior)]
    )
    XCTAssertEqual(
      plain.orderCalls,
      [OrderCall(action: "orderFront", collectionBehavior: plainBehavior)]
    )
    XCTAssertEqual(
      key.orderCalls,
      [
        OrderCall(action: "orderFront", collectionBehavior: Self.strippedEditorCollectionBehavior),
        OrderCall(action: "makeKeyAndOrderFront", collectionBehavior: Self.strippedEditorCollectionBehavior),
      ]
    )
    for window in [background, plain, key] {
      for call in window.orderCalls {
        XCTAssertFalse(
          call.collectionBehavior.contains(.moveToActiveSpace),
          "\(call.action) must not run with `.moveToActiveSpace` active"
        )
        XCTAssertTrue(call.collectionBehavior.contains(.managed))
        XCTAssertTrue(call.collectionBehavior.contains(.fullScreenAuxiliary))
      }
    }
    XCTAssertEqual(background.collectionBehavior, Self.editorCollectionBehavior)
    XCTAssertEqual(plain.collectionBehavior, plainBehavior)
    XCTAssertEqual(key.collectionBehavior, Self.editorCollectionBehavior)
  }

  // MARK: - Annotate drag-source restore

  func testAnnotateDragForegroundRestoreOrdersWithoutMoveToActiveSpaceAndRestoresBehavior() throws {
    let controller = AnnotateWindowController(screen: NSScreen.screens.first)
    let originalWindow = try XCTUnwrap(controller.window)
    defer { originalWindow.close() }

    let probe = OrderProbeWindow(collectionBehavior: Self.editorCollectionBehavior)
    defer { probe.orderOut(nil) }
    controller.window = probe

    NotificationCenter.default.post(name: .annotateDragStarted, object: originalWindow)
    NotificationCenter.default.post(
      name: .annotateDragEnded,
      object: originalWindow,
      userInfo: ["success": false]
    )

    XCTAssertEqual(
      probe.orderCalls,
      [OrderCall(action: "makeKeyAndOrderFront", collectionBehavior: Self.strippedEditorCollectionBehavior)]
    )
    XCTAssertEqual(probe.collectionBehavior, Self.editorCollectionBehavior)
  }

  func testAnnotateDragBackgroundRestoreOrdersBackWithoutMoveToActiveSpaceAndRestoresBehavior() throws {
    let defaults = UserDefaults.standard
    let previousCloseAfterDrag = defaults.object(forKey: PreferencesKeys.annotateCloseAfterDrag)
    let previousBringForward = defaults.object(forKey: PreferencesKeys.annotateBringForwardAfterDrag)
    defaults.set(false, forKey: PreferencesKeys.annotateCloseAfterDrag)
    defaults.set(false, forKey: PreferencesKeys.annotateBringForwardAfterDrag)
    defer {
      if let previousCloseAfterDrag {
        defaults.set(previousCloseAfterDrag, forKey: PreferencesKeys.annotateCloseAfterDrag)
      } else {
        defaults.removeObject(forKey: PreferencesKeys.annotateCloseAfterDrag)
      }
      if let previousBringForward {
        defaults.set(previousBringForward, forKey: PreferencesKeys.annotateBringForwardAfterDrag)
      } else {
        defaults.removeObject(forKey: PreferencesKeys.annotateBringForwardAfterDrag)
      }
    }

    let controller = AnnotateWindowController(screen: NSScreen.screens.first)
    let originalWindow = try XCTUnwrap(controller.window)
    defer { originalWindow.close() }

    let probe = OrderProbeWindow(collectionBehavior: Self.editorCollectionBehavior)
    defer { probe.orderOut(nil) }
    controller.window = probe

    NotificationCenter.default.post(name: .annotateDragStarted, object: originalWindow)
    NotificationCenter.default.post(
      name: .annotateDragEnded,
      object: originalWindow,
      userInfo: ["success": true]
    )

    XCTAssertEqual(
      probe.orderCalls,
      [OrderCall(action: "orderBack", collectionBehavior: Self.strippedEditorCollectionBehavior)]
    )
    XCTAssertEqual(probe.collectionBehavior, Self.editorCollectionBehavior)
  }
}

// MARK: - Fixtures

private struct OrderCall: Equatable {
  let action: String
  let collectionBehavior: NSWindow.CollectionBehavior
}

/// Records the window's `collectionBehavior` at the moment an ordering method runs,
/// before AppKit performs the actual order.
private final class OrderProbeWindow: NSWindow {
  private(set) var orderCalls: [OrderCall] = []

  convenience init(collectionBehavior: NSWindow.CollectionBehavior) {
    self.init(
      contentRect: NSRect(x: 0, y: 0, width: 240, height: 160),
      styleMask: [.titled, .closable],
      backing: .buffered,
      defer: false
    )
    isReleasedWhenClosed = false
    self.collectionBehavior = collectionBehavior
  }

  override func orderFront(_ sender: Any?) {
    orderCalls.append(OrderCall(action: "orderFront", collectionBehavior: collectionBehavior))
    super.orderFront(sender)
  }

  override func orderBack(_ sender: Any?) {
    orderCalls.append(OrderCall(action: "orderBack", collectionBehavior: collectionBehavior))
    super.orderBack(sender)
  }

  override func makeKeyAndOrderFront(_ sender: Any?) {
    orderCalls.append(OrderCall(action: "makeKeyAndOrderFront", collectionBehavior: collectionBehavior))
    super.makeKeyAndOrderFront(sender)
  }
}
