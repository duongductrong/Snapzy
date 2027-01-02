//
//  VisionAccurateStallMonitor.swift
//  Snapzy
//
//  Tracks `.accurate` Vision calls that ran past their deadline, i.e. are waiting on a
//  Neural Engine model compile.
//

import Foundation

/// While any `.accurate` call is past its deadline, a new one would queue behind it in
/// this process, so recognition goes straight to the fast helper instead of waiting out
/// another deadline. A stalled call is never cancelled: finishing it warms the cache.
@MainActor
final class VisionAccurateStallMonitor {
  static let shared = VisionAccurateStallMonitor()

  /// Explicit and nonisolated: the synthesized main-actor deinit hops through the
  /// back-deployed swift_task_deinitOnExecutor, which aborts on macOS 13-15 (#668).
  nonisolated deinit {}

  private var stalledCalls = 0

  var isStalled: Bool { stalledCalls > 0 }

  /// Waits for `task` for at most `deadline`. Past it, returns nil and counts the task as
  /// stalled until it ends.
  func result<T: Sendable>(
    of task: Task<T, Error>,
    within deadline: TimeInterval
  ) async -> Result<T, Error>? {
    if let result = await Self.result(of: task, within: deadline) {
      return result
    }
    stalledCalls += 1
    Task { @MainActor [weak self] in
      _ = await task.result
      self?.stalledCalls -= 1
    }
    return nil
  }

  /// `task`'s result if it ends within `deadline`, else nil. The task keeps running.
  nonisolated static func result<T: Sendable>(
    of task: Task<T, Error>,
    within deadline: TimeInterval
  ) async -> Result<T, Error>? {
    await withCheckedContinuation { continuation in
      let gate = ResumeGate()
      let timer = Task {
        try? await Task.sleep(nanoseconds: UInt64(max(deadline, 0) * 1_000_000_000))
        if gate.claim() { continuation.resume(returning: nil) }
      }
      Task {
        let result = await task.result
        timer.cancel()
        if gate.claim() { continuation.resume(returning: result) }
      }
    }
  }
}

private final nonisolated class ResumeGate: @unchecked Sendable {
  private let lock = NSLock()
  private var claimed = false

  /// True for the first caller only.
  func claim() -> Bool {
    lock.withLock {
      defer { claimed = true }
      return !claimed
    }
  }
}
