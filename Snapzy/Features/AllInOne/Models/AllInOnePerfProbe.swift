//
//  AllInOnePerfProbe.swift
//  Snapzy
//
//  DEBUG-only counters for the All-in-One drag benchmark (`AllInOneDragPerfHarness`).
//  Every call compiles to a no-op outside DEBUG, so the probes cost nothing in Release.
//

import Foundation

@MainActor
enum AllInOnePerfProbe {
  #if DEBUG || SNAPZY_DRAG_PERF_BENCH
  /// Counts are collected only while the harness runs.
  static var isEnabled = false
  private(set) static var counts: [String: Int] = [:]

  static func reset() {
    counts.removeAll(keepingCapacity: true)
  }
  #endif

  /// Records one event under `key` (a SwiftUI `body` evaluation, a live geometry apply, …).
  /// Call from a view body as `let _ = AllInOnePerfProbe.record("hud.root")`.
  @inline(__always)
  static func record(_ key: String) {
    #if DEBUG || SNAPZY_DRAG_PERF_BENCH
    guard isEnabled else { return }
    counts[key, default: 0] += 1
    #endif
  }
}
