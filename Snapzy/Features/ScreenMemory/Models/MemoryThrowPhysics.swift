//
//  MemoryThrowPhysics.swift
//  Snapzy
//
//  Pure value-type physics for two-finger trackpad throws, Apple exponential
//  momentum projection, outer-bezel vs. cross-display resolution, and 120Hz
//  interruptible 2D spring trajectories.
//

import CoreGraphics
import Foundation

nonisolated struct MemoryDisplayGeometry: Equatable, Sendable {
  let displayID: UInt32
  let frame: CGRect
  let visibleFrame: CGRect

  init(displayID: UInt32, frame: CGRect, visibleFrame: CGRect? = nil) {
    self.displayID = displayID
    self.frame = frame
    self.visibleFrame = visibleFrame ?? frame
  }
}

nonisolated enum MemoryThrowPhysics {
  /// Exponential deceleration tuned for macOS trackpad flicks (Apple Fluid Interfaces).
  static let decelerationRate: CGFloat = 0.992
  /// Distance inside an outer physical bezel where a projected throw commits to docking.
  static let dockCaptureMargin: CGFloat = 60
  /// Minimum velocity (pt/s) toward an outer bezel that commits even on short throws.
  static let fastThrowVelocityThreshold: CGFloat = 950
  /// Horizontal-to-vertical ratio required to steal a trackpad scroll when vertical scroll exists.
  static let horizontalDominanceRatio: CGFloat = 1.15
  /// Maximum subtle aerodynamic tilt during active two-finger slide.
  static let maxTiltDegrees: CGFloat = 4.0

  enum ReleaseOutcome: Equatable, Sendable {
    case dock(displayID: UInt32, edge: MemoryCardEdge, anchorY: CGFloat)
    case settle(displayID: UInt32, frame: CGRect)
  }

  /// Apple's exponential-decay momentum projection: `current + (v / 1000) * d / (1 - d)`.
  static func project(velocity: CGFloat, decelerationRate: CGFloat = decelerationRate) -> CGFloat {
    guard velocity.isFinite, decelerationRate > 0, decelerationRate < 1 else { return 0 }
    return (velocity / 1_000.0) * decelerationRate / (1.0 - decelerationRate)
  }

  /// Decides whether a precise two-finger scroll delta belongs to horizontal card throwing
  /// rather than normal vertical text/document scrolling.
  static func shouldClaimHorizontalThrow(
    deltaX: CGFloat,
    deltaY: CGFloat,
    hasVerticalScrollOverflow: Bool
  ) -> Bool {
    let absX = abs(deltaX)
    let absY = abs(deltaY)
    guard absX >= 1.5 || absY >= 1.5 else { return false }
    if !hasVerticalScrollOverflow {
      return absX >= absY * 0.65 && absX >= 2.0
    }
    return absX > absY * horizontalDominanceRatio && absX >= 2.5
  }

  static func aerodynamicTiltDegrees(velocityX: CGFloat) -> CGFloat {
    guard velocityX.isFinite else { return 0 }
    return min(max(velocityX / 3_200.0 * maxTiltDegrees, -maxTiltDegrees), maxTiltDegrees)
  }

  /// Rolling 60ms sample window for smooth, outlier-resistant release velocity.
  struct VelocityBuffer: Equatable, Sendable {
    private struct Sample: Equatable, Sendable {
      let timestamp: TimeInterval
      let dx: CGFloat
      let dy: CGFloat
    }

    private let windowDuration: TimeInterval = 0.060
    private var samples: [Sample] = []

    mutating func append(dx: CGFloat, dy: CGFloat, timestamp: TimeInterval) {
      samples.append(Sample(timestamp: timestamp, dx: dx, dy: dy))
      prune(olderThan: timestamp - windowDuration)
    }

    func velocity(at now: TimeInterval) -> CGVector {
      let cutoff = now - windowDuration
      let active = samples.filter { $0.timestamp >= cutoff }
      guard !active.isEmpty else { return .zero }

      var sumX: CGFloat = 0
      var sumY: CGFloat = 0
      for sample in active {
        sumX += sample.dx
        sumY += sample.dy
      }

      let earliest = active.first?.timestamp ?? now
      let span = max(now - earliest, 1.0 / 120.0)
      return CGVector(dx: sumX / CGFloat(span), dy: sumY / CGFloat(span))
    }

    mutating func reset() {
      samples.removeAll(keepingCapacity: true)
    }

    private mutating func prune(olderThan cutoff: TimeInterval) {
      samples.removeAll { $0.timestamp < cutoff }
    }
  }

  /// Resolves where a released card lands:
  /// - Outer physical bezels capture projected throws and dock the card.
  /// - Internal seams between adjacent displays let the card fly cleanly onto the neighbor display.
  static func resolveRelease(
    currentFrame: CGRect,
    velocity: CGVector,
    displays: [MemoryDisplayGeometry]
  ) -> ReleaseOutcome {
    guard !displays.isEmpty else {
      return .settle(displayID: 0, frame: currentFrame)
    }

    let currentCenter = CGPoint(x: currentFrame.midX, y: currentFrame.midY)
    let originDisplay = displayContaining(point: currentCenter, in: displays) ?? displays[0]

    let projectedCenter = CGPoint(
      x: currentCenter.x + project(velocity: velocity.dx),
      y: currentCenter.y + project(velocity: velocity.dy)
    )

    // If the projected center lands on a DIFFERENT display (across an internal seam),
    // carry the card onto that display instead of docking on the internal seam.
    if let neighborDisplay = displayContaining(point: projectedCenter, in: displays),
       neighborDisplay.displayID != originDisplay.displayID {
      let neighborOuterEdges = MemoryDockLayout.outerBezelEdges(for: neighborDisplay, among: displays)
      if let docked = checkOuterBezelDock(
        projectedCenter: projectedCenter,
        velocity: velocity,
        display: neighborDisplay,
        outerEdges: neighborOuterEdges,
        allowVelocityShortcut: false
      ) {
        return docked
      }
      let settled = clampFrame(
        CGRect(
          x: projectedCenter.x - currentFrame.width / 2,
          y: projectedCenter.y - currentFrame.height / 2,
          width: currentFrame.width,
          height: currentFrame.height
        ),
        inside: neighborDisplay.visibleFrame
      )
      return .settle(displayID: neighborDisplay.displayID, frame: settled)
    }

    let outerEdges = MemoryDockLayout.outerBezelEdges(for: originDisplay, among: displays)
    if let docked = checkOuterBezelDock(
      projectedCenter: projectedCenter,
      velocity: velocity,
      display: originDisplay,
      outerEdges: outerEdges
    ) {
      return docked
    }

    // Even if projectedCenter overshot past an internal seam (beyond all displays vertically or horizontally),
    // prefer the nearest display along the throw direction rather than docking on an internal seam.
    let targetDisplay = nearestDisplay(to: projectedCenter, in: displays) ?? originDisplay
    let targetOuterEdges = MemoryDockLayout.outerBezelEdges(for: targetDisplay, among: displays)
    if targetDisplay.displayID != originDisplay.displayID,
       let docked = checkOuterBezelDock(
         projectedCenter: projectedCenter,
         velocity: velocity,
         display: targetDisplay,
         outerEdges: targetOuterEdges,
         allowVelocityShortcut: false
       ) {
      return docked
    }

    let settled = clampFrame(
      CGRect(
        x: projectedCenter.x - currentFrame.width / 2,
        y: projectedCenter.y - currentFrame.height / 2,
        width: currentFrame.width,
        height: currentFrame.height
      ),
      inside: targetDisplay.visibleFrame
    )
    return .settle(displayID: targetDisplay.displayID, frame: settled)
  }

  private static func checkOuterBezelDock(
    projectedCenter: CGPoint,
    velocity: CGVector,
    display: MemoryDisplayGeometry,
    outerEdges: Set<MemoryCardEdge>,
    allowVelocityShortcut: Bool = true
  ) -> ReleaseOutcome? {
    let clampedY = min(max(projectedCenter.y, display.visibleFrame.minY), display.visibleFrame.maxY)
    let anchorY: CGFloat = display.visibleFrame.height > 0
      ? (clampedY - display.visibleFrame.minY) / display.visibleFrame.height
      : 0.5

    if outerEdges.contains(.left) {
      let reachesLeft = velocity.dx <= 0 && projectedCenter.x <= display.frame.minX + dockCaptureMargin
      let fastLeft = allowVelocityShortcut && velocity.dx <= -fastThrowVelocityThreshold
      if reachesLeft || fastLeft {
        return .dock(displayID: display.displayID, edge: .left, anchorY: min(max(anchorY, 0.08), 0.92))
      }
    }

    if outerEdges.contains(.right) {
      let reachesRight = velocity.dx >= 0 && projectedCenter.x >= display.frame.maxX - dockCaptureMargin
      let fastRight = allowVelocityShortcut && velocity.dx >= fastThrowVelocityThreshold
      if reachesRight || fastRight {
        return .dock(displayID: display.displayID, edge: .right, anchorY: min(max(anchorY, 0.08), 0.92))
      }
    }

    return nil
  }

  static func clampFrame(_ frame: CGRect, inside visibleFrame: CGRect, inset: CGFloat = 12) -> CGRect {
    let minX = visibleFrame.minX + inset
    let maxX = max(minX, visibleFrame.maxX - frame.width - inset)
    let minY = visibleFrame.minY + inset
    let maxY = max(minY, visibleFrame.maxY - frame.height - inset)
    return CGRect(
      x: min(max(frame.minX, minX), maxX),
      y: min(max(frame.minY, minY), maxY),
      width: frame.width,
      height: frame.height
    )
  }

  private static func displayContaining(point: CGPoint, in displays: [MemoryDisplayGeometry]) -> MemoryDisplayGeometry? {
    displays.first { $0.frame.contains(point) }
  }

  private static func nearestDisplay(to point: CGPoint, in displays: [MemoryDisplayGeometry]) -> MemoryDisplayGeometry? {
    displays.min { lhs, rhs in
      squaredDistance(from: point, to: lhs.frame) < squaredDistance(from: point, to: rhs.frame)
    }
  }

  private static func squaredDistance(from point: CGPoint, to rect: CGRect) -> CGFloat {
    let dx = max(rect.minX - point.x, 0, point.x - rect.maxX)
    let dy = max(rect.minY - point.y, 0, point.y - rect.maxY)
    return dx * dx + dy * dy
  }

  // MARK: - 120Hz Interruptible 2D Spring Integrator

  struct Spring2D: Equatable, Sendable {
    var position: CGPoint
    var velocity: CGVector
    var target: CGPoint
    var response: CGFloat
    var dampingRatio: CGFloat

    init(
      position: CGPoint,
      velocity: CGVector = .zero,
      target: CGPoint,
      response: CGFloat = 0.34,
      dampingRatio: CGFloat = 0.84
    ) {
      self.position = position
      self.velocity = velocity
      self.target = target
      self.response = max(response, 0.05)
      self.dampingRatio = max(dampingRatio, 0.2)
    }

    /// Steps the independent X and Y springs forward using semi-implicit Euler substepping
    /// for unconditional stability at 60Hz-120Hz. Returns `true` when settled.
    @discardableResult
    mutating func step(dt: TimeInterval) -> Bool {
      let clampedDT = min(max(dt, 1.0 / 240.0), 1.0 / 30.0)
      let substeps = 2
      let h = CGFloat(clampedDT) / CGFloat(substeps)
      let omega = (2.0 * CGFloat.pi) / response
      let stiffness = omega * omega
      let damping = 2.0 * dampingRatio * omega

      for _ in 0..<substeps {
        let ax = -stiffness * (position.x - target.x) - damping * velocity.dx
        let ay = -stiffness * (position.y - target.y) - damping * velocity.dy
        velocity.dx += ax * h
        velocity.dy += ay * h
        position.x += velocity.dx * h
        position.y += velocity.dy * h
      }

      let distSq = pow(position.x - target.x, 2) + pow(position.y - target.y, 2)
      let speedSq = velocity.dx * velocity.dx + velocity.dy * velocity.dy
      if distSq < 0.25 && speedSq < 4.0 {
        position = target
        velocity = .zero
        return true
      }
      return false
    }
  }
}
