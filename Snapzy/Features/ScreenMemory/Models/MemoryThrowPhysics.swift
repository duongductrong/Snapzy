//
//  MemoryThrowPhysics.swift
//  Snapzy
//
//  Pure-math 120Hz throw projection, axis disambiguation, aerodynamic tilt,
//  multi-display desktop settling, and interruptible 2D spring integration for
//  floating Screen Memory cards.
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
  /// Apple UIScrollView-equivalent exponential deceleration rate for desktop card throws.
  static let decelerationRate: CGFloat = 0.992
  /// Horizontal-to-vertical ratio needed to claim a horizontal throw when text can scroll vertically.
  static let horizontalAxisClaimRatio: CGFloat = 1.15
  /// Minimum delta magnitude (pt) before committing a throw gesture.
  static let minimumClaimDelta: CGFloat = 2.0
  /// Rolling velocity window (seconds) for smooth release inertia.
  static let velocityWindowSeconds: TimeInterval = 0.060
  /// Maximum subtle aerodynamic card tilt (degrees) during fast horizontal glide.
  static let maxAerodynamicTiltDegrees: CGFloat = 4.0

  enum ReleaseOutcome: Equatable, Sendable {
    case settle(displayID: UInt32, frame: CGRect)
  }

  /// Apple WWDC "Designing Fluid Interfaces" exponential projection formula.
  static func project(velocity: CGFloat, decelerationRate: CGFloat = decelerationRate) -> CGFloat {
    guard velocity.isFinite, decelerationRate > 0, decelerationRate < 1 else { return 0 }
    return (velocity / 1000.0) * decelerationRate / (1.0 - decelerationRate)
  }

  /// Protects vertical text scrolling inside long Text Cards from accidental horizontal throws.
  static func shouldClaimHorizontalThrow(
    deltaX: CGFloat,
    deltaY: CGFloat,
    hasVerticalScrollOverflow: Bool
  ) -> Bool {
    let absX = abs(deltaX)
    let absY = abs(deltaY)
    guard absX >= minimumClaimDelta else { return false }
    if hasVerticalScrollOverflow {
      return absX > absY * horizontalAxisClaimRatio
    }
    return absX >= absY * 0.85
  }

  /// Subtle tilt proportional to horizontal velocity, clamped to `[-4, 4]` degrees.
  static func aerodynamicTiltDegrees(velocityX: CGFloat) -> CGFloat {
    guard velocityX.isFinite else { return 0 }
    let raw = velocityX / 600.0
    return min(max(raw, -maxAerodynamicTiltDegrees), maxAerodynamicTiltDegrees)
  }

  /// Rolling 60ms sample buffer for accurate two-finger release velocity.
  struct VelocityBuffer: Sendable {
    private struct Sample: Sendable {
      let dx: CGFloat
      let dy: CGFloat
      let timestamp: TimeInterval
    }

    private var samples: [Sample] = []

    init() {}

    mutating func append(dx: CGFloat, dy: CGFloat, timestamp: TimeInterval) {
      samples.append(Sample(dx: dx, dy: dy, timestamp: timestamp))
      prune(olderThan: timestamp - MemoryThrowPhysics.velocityWindowSeconds)
    }

    func velocity(at now: TimeInterval) -> CGVector {
      let cutoff = now - MemoryThrowPhysics.velocityWindowSeconds
      let recent = samples.filter { $0.timestamp >= cutoff }
      guard let first = recent.first, let last = recent.last else { return .zero }

      var sumX: CGFloat = 0
      var sumY: CGFloat = 0
      for sample in recent {
        sumX += sample.dx
        sumY += sample.dy
      }
      let span = max(last.timestamp - first.timestamp, 1.0 / 120.0)
      return CGVector(dx: sumX / span, dy: sumY / span)
    }

    mutating func reset() {
      samples.removeAll(keepingCapacity: true)
    }

    private mutating func prune(olderThan cutoff: TimeInterval) {
      if let firstValid = samples.firstIndex(where: { $0.timestamp >= cutoff }) {
        if firstValid > 0 {
          samples.removeFirst(firstValid)
        }
      } else {
        samples.removeAll(keepingCapacity: true)
      }
    }
  }

  /// Resolves a released two-finger card throw across one or more displays,
  /// gliding smoothly across internal monitor seams and settling clamped inside
  /// the target display's `visibleFrame`.
  static func resolveRelease(
    currentFrame: CGRect,
    velocity: CGVector,
    displays: [MemoryDisplayGeometry]
  ) -> ReleaseOutcome {
    guard !displays.isEmpty else {
      return .settle(displayID: 0, frame: currentFrame)
    }

    let currentCenter = CGPoint(x: currentFrame.midX, y: currentFrame.midY)
    let originDisplay = displayContaining(point: currentCenter, in: displays)
      ?? nearestDisplay(to: currentCenter, in: displays)
      ?? displays[0]

    let projectedCenter = CGPoint(
      x: currentCenter.x + project(velocity: velocity.dx),
      y: currentCenter.y + project(velocity: velocity.dy)
    )

    let targetDisplay = displayContaining(point: projectedCenter, in: displays)
      ?? nearestDisplay(to: projectedCenter, in: displays)
      ?? originDisplay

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
      dampingRatio: CGFloat = 0.86
    ) {
      self.position = position
      self.velocity = velocity
      self.target = target
      self.response = max(response, 0.05)
      self.dampingRatio = max(dampingRatio, 0.2)
    }

    /// Advances the spring by `dt` seconds using sub-stepped semi-implicit Euler
    /// for unconditional stability at 60-120Hz. Returns `true` when settled.
    @discardableResult
    mutating func step(dt: CGFloat, positionEpsilon: CGFloat = 0.4, velocityEpsilon: CGFloat = 4.0) -> Bool {
      let clampedDT = min(max(dt, 1.0 / 240.0), 1.0 / 30.0)
      let substeps = 2
      let h = clampedDT / CGFloat(substeps)
      let omega = (2.0 * .pi) / response
      let stiffness = omega * omega
      let damping = 2.0 * dampingRatio * omega

      for _ in 0..<substeps {
        let ax = stiffness * (target.x - position.x) - damping * velocity.dx
        let ay = stiffness * (target.y - position.y) - damping * velocity.dy
        velocity.dx += ax * h
        velocity.dy += ay * h
        position.x += velocity.dx * h
        position.y += velocity.dy * h
      }

      let dist = hypot(target.x - position.x, target.y - position.y)
      let speed = hypot(velocity.dx, velocity.dy)
      if dist <= positionEpsilon && speed <= velocityEpsilon {
        position = target
        velocity = .zero
        return true
      }
      return false
    }
  }
}
