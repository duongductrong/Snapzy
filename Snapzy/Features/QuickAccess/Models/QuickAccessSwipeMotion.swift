//
//  QuickAccessSwipeMotion.swift
//  Snapzy
//
//  Pure horizontal rail kinematics, optical fade curve, velocity-seeded springs,
//  and threshold haptic hysteresis for Quick Access card swipes.
//

import CoreGraphics
import Foundation
import SwiftUI

enum QuickAccessSwipeMotion {
  /// Initial drag region where the card stays at 100% opacity so small movements
  /// remain crisp and solid.
  static let opacityDeadband: CGFloat = 22

  /// Distance threshold where a release commits the swipe action.
  static let armThreshold: CGFloat = QuickAccessCardDragPolicy.dismissDistanceThreshold

  /// Hysteresis distance below `armThreshold` required before the haptic gate can re-arm.
  static let rearmThreshold: CGFloat = 64

  /// Duration given to the velocity-seeded throw animation to clear visually
  /// before mutating stack membership.
  static let throwCommitDelay: TimeInterval = 0.13

  /// Target horizontal travel when throwing a card out through the panel runway.
  static func throwDistance(cardWidth: CGFloat) -> CGFloat {
    max(cardWidth, 1) + 40
  }

  /// Target horizontal travel when collapsing a card into its screen edge.
  static func collapseTargetOffset(cardWidth: CGFloat) -> CGFloat {
    max(cardWidth, 1) + 40
  }

  /// Maps raw live gesture translation into visual card offset:
  /// - Enabled actions track 1:1 well past the 80pt commit threshold, then
  ///   asymptotically glide with C1 continuity so extreme trackpad drags stay
  ///   strictly inside the unclipped panel runway.
  /// - Disabled actions (e.g. Pin on a video) respond with taut rubber-band
  ///   resistance so the user immediately feels it will snap back.
  static func visualOffset(
    forLiveTranslation translation: CGFloat,
    cardWidth: CGFloat,
    isActionEnabled: Bool
  ) -> CGFloat {
    guard translation.isFinite, translation != 0 else {
      return 0
    }
    let sign: CGFloat = translation >= 0 ? 1 : -1
    let distance = abs(translation)

    guard isActionEnabled else {
      let maxResistanceTravel: CGFloat = 28
      return sign * maxResistanceTravel * CGFloat(tanh(Double(distance) / 70.0))
    }

    let safeWidth = max(cardWidth, 1)
    let freeTravel = max(safeWidth * 0.8, armThreshold + 20)
    guard distance > freeTravel else {
      return translation
    }

    let maxLiveTravel = max(safeWidth + 32, freeTravel + 32)
    let headroom = max(maxLiveTravel - freeTravel, 1)
    let excess = distance - freeTravel
    return sign * (freeTravel + headroom * CGFloat(tanh(Double(excess / headroom))))
  }

  /// Smooth non-linear optical opacity curve keeping the preview crisp during
  /// initial tracking and dissolving effortlessly during the throw.
  static func cardOpacity(
    offset: CGFloat,
    cardWidth: CGFloat,
    isDismissing: Bool,
    isCollapseMotion: Bool,
    isDragging: Bool,
    reduceMotion: Bool
  ) -> Double {
    if isDragging {
      return 0.6
    }
    if isDismissing {
      return 0.0
    }
    if reduceMotion || isCollapseMotion {
      return 1.0
    }

    let distance = abs(offset)
    guard distance > opacityDeadband else {
      return 1.0
    }

    let span = max(throwDistance(cardWidth: cardWidth) - opacityDeadband, 1)
    let progress = min(1, max(0, Double((distance - opacityDeadband) / span)))
    return max(0.08, 1.0 - pow(progress, 1.35) * 0.92)
  }

  /// Subtle micro-scale giving physical depth without crooked rotation.
  static func cardScale(offset: CGFloat, cardWidth: CGFloat, isDismissing: Bool) -> CGFloat {
    if isDismissing {
      return 0.95
    }
    let progress = min(1, abs(offset) / max(cardWidth, 1))
    return 1.0 - 0.016 * progress
  }

  /// Normalized initial spring velocity for a forward throw.
  static func normalizedThrowVelocity(
    releaseVelocity: CGFloat,
    currentOffset: CGFloat,
    targetOffset: CGFloat
  ) -> Double {
    guard releaseVelocity.isFinite, currentOffset.isFinite, targetOffset.isFinite else {
      return 0
    }
    let remaining = targetOffset - currentOffset
    let distance = max(abs(remaining), 36)
    let forwardVelocity = (remaining >= 0 ? releaseVelocity : -releaseVelocity) / distance
    return Double(min(18, max(0, forwardVelocity)))
  }

  /// High-response, zero-overshoot velocity-seeded spring for throwing a card off.
  static func throwSpring(
    releaseVelocity: CGFloat,
    currentOffset: CGFloat,
    targetOffset: CGFloat
  ) -> Animation {
    let initialVelocity = normalizedThrowVelocity(
      releaseVelocity: releaseVelocity,
      currentOffset: currentOffset,
      targetOffset: targetOffset
    )
    return .interpolatingSpring(
      mass: 1.0,
      stiffness: 400,
      damping: 33,
      initialVelocity: initialVelocity
    )
  }

  /// Critically-damped velocity-seeded spring returning a card to rest without wobble.
  static func snapBackSpring(
    releaseVelocity: CGFloat,
    currentOffset: CGFloat
  ) -> Animation {
    guard releaseVelocity.isFinite, currentOffset.isFinite, currentOffset != 0 else {
      return .interpolatingSpring(mass: 1.0, stiffness: 440, damping: 34, initialVelocity: 0)
    }
    let distance = max(abs(currentOffset), 28)
    let towardRestVelocity = (currentOffset >= 0 ? -releaseVelocity : releaseVelocity) / distance
    let clamped = Double(min(14, max(-10, towardRestVelocity)))
    return .interpolatingSpring(
      mass: 1.0,
      stiffness: 440,
      damping: 34,
      initialVelocity: clamped
    )
  }
}

/// Hysteresis state machine that triggers a single alignment haptic tick when a live
/// swipe crosses `armThreshold`, and re-arms only after dropping below `rearmThreshold`
/// or reversing direction.
struct QuickAccessSwipeHapticGate: Equatable {
  private(set) var armedDirection: QuickAccessSwipeDirection?

  mutating func update(offset: CGFloat, isActionEnabled: Bool) -> Bool {
    guard offset.isFinite, isActionEnabled else {
      if abs(offset) < QuickAccessSwipeMotion.rearmThreshold || !isActionEnabled {
        armedDirection = nil
      }
      return false
    }

    let distance = abs(offset)
    if distance < QuickAccessSwipeMotion.rearmThreshold {
      armedDirection = nil
      return false
    }

    let currentDirection: QuickAccessSwipeDirection = offset >= 0 ? .right : .left
    if let armed = armedDirection, armed != currentDirection {
      armedDirection = nil
    }

    if armedDirection == nil, distance > QuickAccessSwipeMotion.armThreshold {
      armedDirection = currentDirection
      return true
    }

    return false
  }

  mutating func reset() {
    armedDirection = nil
  }
}
