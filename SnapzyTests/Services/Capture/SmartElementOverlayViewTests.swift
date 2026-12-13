import AppKit
import QuartzCore
import XCTest
@testable import Snapzy

@MainActor
final class SmartElementOverlayViewTests: XCTestCase {
  func testHighlightAnimatesBorderAndCutoutWhileCaptureRectUpdatesImmediately() throws {
    let (window, view) = makeHostedOverlayView()
    defer { window.close() }
    view.reduceMotionProvider = { false }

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

  func testReduceMotionDisablesHighlightAnimations() throws {
    let (window, view) = makeHostedOverlayView()
    defer { window.close() }
    view.reduceMotionProvider = { true }

    let initial = CGRect(x: 20, y: 20, width: 80, height: 40)
    let target = CGRect(x: 10, y: 10, width: 300, height: 200)
    view.updateHighlight(initial)
    let border = try XCTUnwrap(view.layer?.sublayers?.compactMap { $0 as? CAShapeLayer }.first)
    let cutout = try XCTUnwrap(view.layer?.sublayers?.first?.mask as? CAShapeLayer)

    view.updateHighlight(target)
    XCTAssertEqual(view.currentHighlightRect, target)
    XCTAssertEqual(border.path?.boundingBoxOfPath, target)
    XCTAssertNil(border.animation(forKey: "highlightPath"))
    XCTAssertNil(cutout.animation(forKey: "highlightPath"))
  }

  func testLayoutClearsActiveHighlightAnimations() throws {
    let (window, view) = makeHostedOverlayView()
    defer { window.close() }
    view.reduceMotionProvider = { false }

    view.updateHighlight(CGRect(x: 20, y: 20, width: 80, height: 40))
    view.updateHighlight(CGRect(x: 10, y: 10, width: 300, height: 200))
    let border = try XCTUnwrap(view.layer?.sublayers?.compactMap { $0 as? CAShapeLayer }.first)
    let cutout = try XCTUnwrap(view.layer?.sublayers?.first?.mask as? CAShapeLayer)
    XCTAssertNotNil(border.animation(forKey: "highlightPath"))
    XCTAssertNotNil(cutout.animation(forKey: "highlightPath"))

    view.layout()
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
    XCTAssertEqual(delegate.resetCount, 0)
  }

  func testScrollWheelIgnoresMomentumAndHorizontalSwipesAndResetsOnGestureBoundaries() {
    let view = SmartElementOverlayView(frame: CGRect(x: 0, y: 0, width: 300, height: 200))
    let delegate = ScrollDelegate()
    view.delegate = delegate

    // Momentum events must be ignored completely.
    view.scrollWheel(with: SyntheticScrollWheelEvent(deltaY: 12, precise: true, momentumPhase: .changed))
    XCTAssertTrue(delegate.deltas.isEmpty)
    XCTAssertEqual(delegate.resetCount, 0)

    // Gesture start resets accumulator; horizontal-dominant swipe is ignored.
    view.scrollWheel(with: SyntheticScrollWheelEvent(deltaX: 20, deltaY: 4, precise: true, phase: .began))
    XCTAssertTrue(delegate.deltas.isEmpty)
    XCTAssertEqual(delegate.resetCount, 1)

    // Vertical-dominant scroll is forwarded.
    view.scrollWheel(with: SyntheticScrollWheelEvent(deltaX: 2, deltaY: 12, precise: true, phase: .changed))
    XCTAssertEqual(delegate.deltas, [12])
    XCTAssertEqual(delegate.resetCount, 1)

    // Gesture end/cancel resets accumulator even when delta is 0.
    view.scrollWheel(with: SyntheticScrollWheelEvent(deltaY: 0, precise: true, phase: .ended))
    view.scrollWheel(with: SyntheticScrollWheelEvent(deltaY: 0, precise: true, phase: .cancelled))
    XCTAssertEqual(delegate.deltas, [12])
    XCTAssertEqual(delegate.resetCount, 3)
  }

  private func makeHostedOverlayView() -> (NSWindow, SmartElementOverlayView) {
    let window = NSWindow(
      contentRect: CGRect(x: 0, y: 0, width: 600, height: 400),
      styleMask: .borderless,
      backing: .buffered,
      defer: false
    )
    window.isReleasedWhenClosed = false
    let view = SmartElementOverlayView(frame: CGRect(origin: .zero, size: window.frame.size))
    window.contentView = view
    view.layoutSubtreeIfNeeded()
    return (window, view)
  }
}

@MainActor
private final class ScrollDelegate: SmartElementOverlayViewDelegate {
  nonisolated deinit {}
  var deltas: [CGFloat] = []
  var resetCount = 0
  func smartElementOverlayView(_ view: SmartElementOverlayView, mouseMovedAt point: CGPoint) {}
  func smartElementOverlayView(_ view: SmartElementOverlayView, mouseDownAt point: CGPoint) {}
  func smartElementOverlayViewDidCancel(_ view: SmartElementOverlayView) {}
  func smartElementOverlayViewDidResetScrollGesture(_ view: SmartElementOverlayView) {
    resetCount += 1
  }
  func smartElementOverlayView(_ view: SmartElementOverlayView, scrolledBy delta: CGFloat,
                               hasPreciseScrollingDeltas: Bool) {
    deltas.append(delta)
  }
}

private final class SyntheticScrollWheelEvent: NSEvent {
  private let eventDeltaX: CGFloat
  private let eventDeltaY: CGFloat
  private let precise: Bool
  private let eventPhase: NSEvent.Phase
  private let eventMomentumPhase: NSEvent.Phase

  init(
    deltaX: CGFloat = 0,
    deltaY: CGFloat = 0,
    precise: Bool = false,
    phase: NSEvent.Phase = [],
    momentumPhase: NSEvent.Phase = []
  ) {
    eventDeltaX = deltaX
    eventDeltaY = deltaY
    self.precise = precise
    eventPhase = phase
    eventMomentumPhase = momentumPhase
    super.init()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  override var type: NSEvent.EventType { .scrollWheel }
  override var scrollingDeltaX: CGFloat { eventDeltaX }
  override var scrollingDeltaY: CGFloat { eventDeltaY }
  override var deltaX: CGFloat { eventDeltaX }
  override var deltaY: CGFloat { eventDeltaY }
  override var hasPreciseScrollingDeltas: Bool { precise }
  override var phase: NSEvent.Phase { eventPhase }
  override var momentumPhase: NSEvent.Phase { eventMomentumPhase }
}
