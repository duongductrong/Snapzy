import AppKit
import QuartzCore
import XCTest
@testable import Snapzy

@MainActor
final class SmartElementOverlayViewTests: XCTestCase {
  func testHighlightAnimatesBorderAndCutoutWhileCaptureRectUpdatesImmediately() throws {
    guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
      throw XCTSkip("Animations are disabled by the system Reduce Motion setting.")
    }
    let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 600, height: 400),
                          styleMask: .borderless, backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    defer { window.close() }
    let view = SmartElementOverlayView(frame: CGRect(origin: .zero, size: window.frame.size))
    window.contentView = view
    view.layoutSubtreeIfNeeded()
    let initial = CGRect(x: 20, y: 20, width: 80, height: 40)
    let target = CGRect(x: 10, y: 10, width: 300, height: 200)
    view.updateHighlight(initial)
    let border = try XCTUnwrap(view.layer?.sublayers?.compactMap { $0 as? CAShapeLayer }.first)
    let cutout = try XCTUnwrap(view.layer?.sublayers?.first?.mask as? CAShapeLayer)
    XCTAssertNil(border.animation(forKey: "highlightPath"))

    view.updateHighlight(target)
    XCTAssertEqual(view.currentHighlightRect, target)
    XCTAssertEqual(border.path?.boundingBoxOfPath, target)
    let borderAnimation = try XCTUnwrap(border.animation(forKey: "highlightPath") as? CABasicAnimation)
    let cutoutAnimation = try XCTUnwrap(cutout.animation(forKey: "highlightPath") as? CABasicAnimation)
    XCTAssertEqual(borderAnimation.duration, cutoutAnimation.duration)
    XCTAssertGreaterThan(borderAnimation.duration, 0)
    let fromPath = try XCTUnwrap(borderAnimation.fromValue) as! CGPath
    XCTAssertEqual(fromPath.boundingBoxOfPath, initial)
    let toPath = try XCTUnwrap(borderAnimation.toValue) as! CGPath
    XCTAssertEqual(toPath.boundingBoxOfPath, target)

    view.updateHighlight(nil)
    XCTAssertNil(view.currentHighlightRect)
    XCTAssertNil(border.path)
    XCTAssertNil(cutout.path)
    XCTAssertNil(border.animation(forKey: "highlightPath"))
    XCTAssertNil(cutout.animation(forKey: "highlightPath"))
  }

  func testWheelEventIsForwardedToDelegate() throws {
    let view = SmartElementOverlayView(frame: CGRect(x: 0, y: 0, width: 300, height: 200))
    let delegate = ScrollDelegate()
    view.delegate = delegate
    let event = try XCTUnwrap(CGEvent(scrollWheelEvent2Source: nil, units: .line,
                                     wheelCount: 1, wheel1: 1, wheel2: 0, wheel3: 0))
    view.scrollWheel(with: try XCTUnwrap(NSEvent(cgEvent: event)))
    XCTAssertEqual(delegate.deltas, [1])
  }
}

@MainActor
private final class ScrollDelegate: SmartElementOverlayViewDelegate {
  nonisolated deinit {}
  var deltas: [CGFloat] = []
  func smartElementOverlayView(_ view: SmartElementOverlayView, mouseMovedAt point: CGPoint) {}
  func smartElementOverlayView(_ view: SmartElementOverlayView, mouseDownAt point: CGPoint) {}
  func smartElementOverlayViewDidCancel(_ view: SmartElementOverlayView) {}
  func smartElementOverlayView(_ view: SmartElementOverlayView, scrolledBy delta: CGFloat,
                               hasPreciseScrollingDeltas: Bool) {
    deltas.append(delta)
  }
}
