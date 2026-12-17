//
//  ScrollingCaptureCommitScheduler.swift
//  Snapzy
//
//  Coalesces stitch-lane refresh work so only the latest pending request is committed.
//

import Foundation

@MainActor
final class ScrollingCaptureCommitScheduler {
  /// Explicit nonisolated deinit avoids back-deployed main-actor executor abort on macOS 13–15 (#668).
  nonisolated deinit {}

  struct Request {
    let sequenceNumber: Int
    let reason: String
    let expectedSignedDeltaPixels: Int?
    let requestedAt: TimeInterval
    let commitPlan: ScrollingCaptureCommitPlan?
  }

  private let onRequestCoalesced: () -> Void
  // Not `nonisolated(nonsending)` on purpose: storing a nonsending async closure type
  // generically needs `swift_getExtendedFunctionTypeMetadata` (macOS 15+ runtime), which
  // Release builds call without a fallback -> launch crash on macOS 13/14 (#725).
  private let operation: @MainActor (Request) async -> Void

  private var runnerTask: Task<Void, Never>?
  private var currentRequest: Request?
  private var pendingRequest: Request?
  private var nextSequenceNumber = 0

  init(
    onRequestCoalesced: @escaping () -> Void = {},
    operation: @escaping @MainActor (Request) async -> Void
  ) {
    self.onRequestCoalesced = onRequestCoalesced
    self.operation = operation
  }

  var isRunning: Bool {
    currentRequest != nil
  }

  var hasPendingWork: Bool {
    currentRequest != nil || pendingRequest != nil || runnerTask != nil
  }

  var activeRequestCount: Int {
    var count = 0
    if currentRequest != nil {
      count += 1
    }
    if pendingRequest != nil {
      count += 1
    }
    return count
  }

  @discardableResult
  func schedule(
    reason: String,
    expectedSignedDeltaPixels: Int?,
    commitPlan: ScrollingCaptureCommitPlan? = nil
  ) -> Request {
    nextSequenceNumber += 1
    let request = Request(
      sequenceNumber: nextSequenceNumber,
      reason: reason,
      expectedSignedDeltaPixels: expectedSignedDeltaPixels,
      requestedAt: ProcessInfo.processInfo.systemUptime,
      commitPlan: commitPlan
    )

    if pendingRequest != nil {
      onRequestCoalesced()
    }
    pendingRequest = request
    startRunnerIfNeeded()
    return request
  }

  func discardPendingRequest() {
    pendingRequest = nil
  }

  func cancel() {
    runnerTask?.cancel()
    runnerTask = nil
    currentRequest = nil
    pendingRequest = nil
  }

  func waitForIdle() async {
    while hasPendingWork {
      try? await Task.sleep(nanoseconds: 20_000_000)
    }
  }

  private func startRunnerIfNeeded() {
    guard runnerTask == nil else { return }

    runnerTask = Task { @MainActor [weak self] in
      await self?.runLoop()
    }
  }

  private func runLoop() async {
    defer {
      runnerTask = nil
      currentRequest = nil
      if Task.isCancelled {
        pendingRequest = nil
      }
    }

    while !Task.isCancelled {
      guard let request = pendingRequest else { return }
      pendingRequest = nil
      currentRequest = request
      await operation(request)
      currentRequest = nil
    }
  }
}
