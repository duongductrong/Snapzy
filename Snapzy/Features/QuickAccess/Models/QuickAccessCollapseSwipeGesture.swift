//
//  QuickAccessCollapseSwipeGesture.swift
//  Snapzy
//
//  Two-finger swipes on Quick Access cards (#591): touch a card and move two
//  fingers down to tuck it into the screen edge; on a peeking card, move two
//  fingers up, or sideways back out of the edge, to bring it back. Pure so it
//  is unit tested.
//

import CoreGraphics
import Foundation
import SwiftUI

enum QuickAccessVerticalSwipeHelpers {
  static let minimumDelta: CGFloat = 0.5
  /// Vertical travel must beat horizontal by this ratio to claim the gesture,
  /// so diagonal motion keeps going to the existing horizontal swipe.
  static let dominanceRatio: CGFloat = 1.35

  /// Whether a scroll sample is a deliberate vertical trackpad move.
  static func isVerticalDominant(
    scrollingDeltaX deltaX: CGFloat,
    scrollingDeltaY deltaY: CGFloat,
    hasPreciseScrollingDeltas: Bool
  ) -> Bool {
    guard hasPreciseScrollingDeltas, deltaX.isFinite, deltaY.isFinite else {
      return false
    }
    return abs(deltaY) >= minimumDelta && abs(deltaY) > abs(deltaX) * dominanceRatio
  }

  /// Physical finger movement, positive when the fingers move down, whatever
  /// the user's scroll direction ("natural" scrolling inverts `scrollingDeltaY`).
  static func fingerDeltaY(
    scrollingDeltaY deltaY: CGFloat,
    isDirectionInvertedFromDevice: Bool
  ) -> CGFloat {
    guard deltaY.isFinite else {
      return 0
    }
    return isDirectionInvertedFromDevice ? deltaY : -deltaY
  }

  static func isHorizontalDominant(
    scrollingDeltaX deltaX: CGFloat,
    scrollingDeltaY deltaY: CGFloat,
    hasPreciseScrollingDeltas: Bool
  ) -> Bool {
    guard hasPreciseScrollingDeltas, deltaX.isFinite, deltaY.isFinite else {
      return false
    }
    return abs(deltaX) >= minimumDelta && abs(deltaX) > abs(deltaY) * dominanceRatio
  }

  /// Physical finger movement, positive when the fingers move right.
  static func fingerDeltaX(
    scrollingDeltaX deltaX: CGFloat,
    isDirectionInvertedFromDevice: Bool
  ) -> CGFloat {
    guard deltaX.isFinite else {
      return 0
    }
    return isDirectionInvertedFromDevice ? deltaX : -deltaX
  }

  /// Finger travel toward the screen interior from a card tucked into the
  /// left (`isLeftSide`) or right edge: the way back out of the edge.
  static func inwardDelta(fingerDeltaX: CGFloat, isLeftSide: Bool) -> CGFloat {
    isLeftSide ? fingerDeltaX : -fingerDeltaX
  }
}

/// Accumulates one vertical (or inward edge-restore) two-finger move at 120Hz.
struct QuickAccessVerticalSwipeTracker: Equatable {
  enum Update: Equatable {
    case changed(distance: CGFloat)
    case ended(distance: CGFloat, velocity: CGFloat)
    case cancelled
  }

  /// Trailing zero-delta packets shorter than this window right before `.ended`
  /// are finger-lift artifacts and must not wipe out a live flick velocity.
  static let stationaryResetThreshold: TimeInterval = 0.045

  /// Total finger travel, positive downward.
  private(set) var distance: CGFloat = 0
  /// Latest finger velocity in points per second, positive downward.
  private(set) var velocity: CGFloat = 0
  private(set) var isTracking = false
  private var lastTimestamp: TimeInterval?

  mutating func begin(timestamp: TimeInterval) {
    distance = 0
    velocity = 0
    isTracking = true
    lastTimestamp = timestamp
  }

  mutating func add(fingerDelta: CGFloat, timestamp: TimeInterval) -> Update? {
    guard isTracking else {
      return nil
    }
    let delta = fingerDelta.isFinite ? fingerDelta : 0
    distance += delta

    if let lastTimestamp, timestamp > lastTimestamp {
      let elapsed = timestamp - lastTimestamp
      if delta != 0 {
        velocity = delta / CGFloat(elapsed)
        self.lastTimestamp = timestamp
      } else if elapsed > Self.stationaryResetThreshold {
        velocity = 0
        self.lastTimestamp = timestamp
      }
    } else if lastTimestamp == nil {
      lastTimestamp = timestamp
    }

    return .changed(distance: distance)
  }

  /// Ends the move. A cancel (system interruption) never commits.
  mutating func finish(cancelled: Bool) -> Update? {
    guard isTracking else {
      return nil
    }
    let update: Update = cancelled ? .cancelled : .ended(distance: distance, velocity: velocity)
    reset()
    return update
  }

  mutating func reset() {
    distance = 0
    velocity = 0
    isTracking = false
    lastTimestamp = nil
  }
}

enum QuickAccessCollapseSwipePolicy {
  /// Finger travel that commits on release.
  static let commitDistance: CGFloat = 60
  /// Hysteresis distance below `commitDistance` required before the haptic gate re-arms.
  static let rearmDistance: CGFloat = 46
  /// A shorter flick commits when it is at least this fast.
  static let commitVelocity: CGFloat = 450
  /// A flick still has to travel this far, so a twitch never commits.
  static let minimumFlickDistance: CGFloat = 12
  /// Finger travel that maps to the end of the follow-the-fingers motion.
  static let fullTravel: CGFloat = 120
  /// Time allowed for the card to dive past the corner bezel before stack removal
  /// so the outgoing card is already off-screen when sibling cards reflow.
  static let bezelHandoffDelay: TimeInterval = 0.11

  /// 0...1 progress of a move down (collapse).
  static func collapseProgress(distance: CGFloat) -> CGFloat {
    clamp(distance / fullTravel)
  }

  /// 0...1 progress of a move up (restore).
  static func restoreProgress(distance: CGFloat) -> CGFloat {
    clamp(-distance / fullTravel)
  }

  static func shouldCollapse(distance: CGFloat, velocity: CGFloat) -> Bool {
    commits(travel: distance, speed: velocity)
  }

  static func shouldRestore(distance: CGFloat, velocity: CGFloat) -> Bool {
    commits(travel: -distance, speed: -velocity)
  }

  private static func commits(travel: CGFloat, speed: CGFloat) -> Bool {
    guard travel.isFinite, speed.isFinite else {
      return false
    }
    if travel >= commitDistance {
      return true
    }
    return travel >= minimumFlickDistance && speed >= commitVelocity
  }

  // MARK: - Card motion while moving down

  /// Card scale at the end of the nominal travel.
  static let collapsedScale: CGFloat = 0.9
  /// How far the card follows the fingers down over nominal travel.
  static let maxDrop: CGFloat = 44
  /// How far the card drifts toward its edge over nominal travel.
  static let edgeDrift: CGFloat = 36

  static func cardScale(progress: CGFloat) -> CGFloat {
    1 - (1 - collapsedScale) * clamp(progress)
  }

  static func cardDrop(progress: CGFloat) -> CGFloat {
    maxDrop * clamp(progress)
  }

  static func cardDrift(progress: CGFloat, edgeDirection: CGFloat) -> CGFloat {
    edgeDrift * clamp(progress) * edgeDirection
  }

  // MARK: - Continuous 120Hz Interactive Curves (with subtle over-travel & upward resistance)

  /// Continuous scale that keeps breathing past `fullTravel` via `tanh` instead
  /// of hitting a hard stop at 120pt.
  static func interactiveCardScale(distance: CGFloat) -> CGFloat {
    guard distance.isFinite else {
      return 1
    }
    if distance <= 0 {
      return 1 + 0.008 * CGFloat(tanh(Double(-distance / 60)))
    }
    let primary = clamp(distance / fullTravel)
    let overTravel = distance > fullTravel
      ? 0.035 * CGFloat(tanh(Double((distance - fullTravel) / 90)))
      : 0
    return max(0.84, 1 - (1 - collapsedScale) * primary - overTravel)
  }

  /// Continuous vertical offset with taut upward micro-resistance and expressive
  /// downward travel toward the corner dock slot.
  static func interactiveCardDrop(distance: CGFloat) -> CGFloat {
    guard distance.isFinite else {
      return 0
    }
    if distance < 0 {
      return -4.5 * CGFloat(tanh(Double(-distance / 45)))
    }
    if distance <= fullTravel {
      return maxDrop * (distance / fullTravel)
    }
    let excess = distance - fullTravel
    return maxDrop + 11 * CGFloat(tanh(Double(excess / 80)))
  }

  /// Parabolic horizontal glide that curves magnetically toward the screen bezel
  /// as fingers pull the card downward.
  static func interactiveCardDrift(distance: CGFloat, edgeDirection: CGFloat) -> CGFloat {
    guard distance.isFinite, distance > 0 else {
      return 0
    }
    let curvedProgress: CGFloat
    if distance <= fullTravel {
      let linear = distance / fullTravel
      curvedProgress = CGFloat(pow(Double(linear), 1.3))
    } else {
      curvedProgress = 1 + 0.5 * CGFloat(tanh(Double((distance - fullTravel) / 80)))
    }
    return edgeDrift * curvedProgress * edgeDirection
  }

  /// Subtle optical softening once past the commit threshold so the card feels
  /// poised to dock into the edge without washing out.
  static func interactiveCardOpacity(distance: CGFloat) -> Double {
    guard distance.isFinite, distance > commitDistance else {
      return 1.0
    }
    let postThreshold = min(1, Double((distance - commitDistance) / max(fullTravel, 1)))
    return 1.0 - 0.12 * postThreshold
  }

  /// Velocity-seeded spring driving a committed card cleanly behind the screen bezel.
  static func bezelTuckSpring(releaseVelocity: CGFloat, remainingDistance: CGFloat) -> Animation {
    let safeDistance = max(abs(remainingDistance), 36)
    let normalized = releaseVelocity.isFinite ? max(0, min(20, releaseVelocity / safeDistance)) : 0
    return .interpolatingSpring(
      mass: 1.0,
      stiffness: 600,
      damping: 45,
      initialVelocity: Double(normalized)
    )
  }

  /// Critically-damped spring returning an uncommitted vertical pull back to rest.
  static func snapBackSpring(releaseVelocity: CGFloat, currentDrop: CGFloat) -> Animation {
    let safeDistance = max(abs(currentDrop), 20)
    let towardRest = releaseVelocity.isFinite ? -releaseVelocity / safeDistance : 0
    let clamped = max(-10, min(12, towardRest))
    return .interpolatingSpring(
      mass: 1.0,
      stiffness: 480,
      damping: 38,
      initialVelocity: Double(clamped)
    )
  }

  private static func clamp(_ value: CGFloat) -> CGFloat {
    guard value.isFinite else {
      return 0
    }
    return min(1, max(0, value))
  }
}

/// Hysteresis gate firing a single trackpad alignment haptic tick when a live
/// collapse (`positive`) or restore (`negative`) gesture crosses `commitDistance`.
struct QuickAccessCollapseHapticGate: Equatable {
  private(set) var isArmed = false

  /// Evaluates positive travel toward the commit threshold (pass `distance` for
  /// collapse-down, or `-distance` for restore-up/inward).
  mutating func update(travelTowardCommit travel: CGFloat) -> Bool {
    guard travel.isFinite else {
      return false
    }
    if travel < QuickAccessCollapseSwipePolicy.rearmDistance {
      isArmed = false
      return false
    }
    if !isArmed, travel >= QuickAccessCollapseSwipePolicy.commitDistance {
      isArmed = true
      return true
    }
    return false
  }

  mutating func reset() {
    isArmed = false
  }
}
