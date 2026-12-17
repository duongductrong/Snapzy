//
//  MemoryShakeDetector.swift
//  Snapzy
//
//  Deterministic state machine for "Shake to Drop" while dragging a Memory Card.
//  Requires rapid intentional horizontal direction reversals and automatically
//  disarms when the user pauses, preventing accidental dismissals.
//

import CoreGraphics
import Foundation

nonisolated struct MemoryShakeDetector: Equatable, Sendable {
  enum State: Equatable, Sendable {
    case idle
    case tracking(reversals: Int)
    case armed
    case triggered
  }

  /// Minimum horizontal travel in points per shake leg before a flip counts as a reversal.
  static let minimumLegDistance: CGFloat = 44
  /// Maximum elapsed time between consecutive reversals to stay in one shake gesture.
  static let maxReversalInterval: TimeInterval = 0.45
  /// Calm duration after arming before returning cleanly to `.idle`.
  static let disarmPauseDuration: TimeInterval = 0.35
  /// Number of reversals required to arm dismissal (triggering on release).
  static let armedReversalThreshold: Int = 3
  /// Number of reversals that dismiss immediately without waiting for mouse-up.
  static let immediateTriggerThreshold: Int = 4

  private(set) var state: State = .idle
  private var lastX: CGFloat?
  private var legStartX: CGFloat?
  private var currentDirection: Int = 0 // -1 left, +1 right, 0 undecided
  private var reversals: Int = 0
  private var lastReversalTimestamp: TimeInterval?
  private var lastMoveTimestamp: TimeInterval?

  mutating func reset() {
    state = .idle
    lastX = nil
    legStartX = nil
    currentDirection = 0
    reversals = 0
    lastReversalTimestamp = nil
    lastMoveTimestamp = nil
  }

  /// Feeds the current drag X coordinate and monotonic uptime timestamp.
  @discardableResult
  mutating func update(x: CGFloat, timestamp: TimeInterval) -> State {
    if state == .triggered {
      return .triggered
    }

    // Disarm cleanly if the user paused moving while still holding the mouse button.
    if let lastReversal = lastReversalTimestamp,
       timestamp - lastReversal > Self.disarmPauseDuration,
       let prevMove = lastMoveTimestamp,
       timestamp - prevMove > Self.disarmPauseDuration {
      disarm(at: x, timestamp: timestamp)
      return state
    }

    guard let prevX = lastX else {
      lastX = x
      legStartX = x
      lastMoveTimestamp = timestamp
      return state
    }

    let dx = x - prevX
    lastX = x
    if abs(dx) >= 1.0 {
      lastMoveTimestamp = timestamp
    }

    // If too much time passed since the last reversal, reset reversal count.
    if let lastRev = lastReversalTimestamp,
       timestamp - lastRev > Self.maxReversalInterval {
      reversals = 0
      lastReversalTimestamp = nil
      state = .idle
    }

    guard abs(dx) >= 2.0 else {
      // Check calm timeout while jittering in place after arming.
      if state == .armed,
         let lastRev = lastReversalTimestamp,
         timestamp - lastRev > Self.disarmPauseDuration {
        disarm(at: x, timestamp: timestamp)
      }
      return state
    }

    let stepDir = dx > 0 ? 1 : -1

    if currentDirection == 0 {
      currentDirection = stepDir
      legStartX = prevX
      return state
    }

    if stepDir != currentDirection {
      let legTravel = abs(prevX - (legStartX ?? prevX))
      if legTravel >= Self.minimumLegDistance {
        if let lastRev = lastReversalTimestamp,
           timestamp - lastRev > Self.maxReversalInterval {
          reversals = 1
        } else {
          reversals += 1
        }
        lastReversalTimestamp = timestamp
        currentDirection = stepDir
        legStartX = prevX

        if reversals >= Self.immediateTriggerThreshold {
          state = .triggered
        } else if reversals >= Self.armedReversalThreshold {
          state = .armed
        } else {
          state = .tracking(reversals: reversals)
        }
      } else {
        // Too short to count as a reversal leg; restart leg measurement in new direction.
        currentDirection = stepDir
        legStartX = prevX
      }
    }

    return state
  }

  /// Called on mouse-up at the end of a card drag. Returns `true` if the card should dismiss.
  mutating func endDrag(timestamp: TimeInterval) -> Bool {
    defer { reset() }
    if state == .triggered {
      return true
    }
    if state == .armed,
       let lastRev = lastReversalTimestamp,
       timestamp - lastRev <= Self.disarmPauseDuration {
      return true
    }
    return false
  }

  private mutating func disarm(at x: CGFloat, timestamp: TimeInterval) {
    reversals = 0
    lastReversalTimestamp = nil
    currentDirection = 0
    legStartX = x
    lastX = x
    lastMoveTimestamp = timestamp
    state = .idle
  }
}
