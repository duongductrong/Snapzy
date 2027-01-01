//
//  SmartElementQueryService.swift
//  Snapzy
//
//  Resolves the AX element under the cursor and publishes its rect in
//  AppKit bottom-left global coordinates for the AreaSelection overlay
//  to render and capture.
//
//  AX lookups and ancestor selection share a serial background queue.
//  Highlight publication stays on the main thread.
//

import AppKit
import ApplicationServices
import Combine
import Foundation

/// Resolves the AX element under the cursor and publishes its rect.
///
/// Public input methods are called on the main thread. AX work and selection
/// state are serialized off-main; cancelled sessions cannot publish late results.
final class SmartElementQueryService {
  static let shared = SmartElementQueryService()

  // Subscriptions can release the last reference on the query queue.
  nonisolated deinit {}

  // MARK: - Public Publisher

  /// Emits the detected element rect in AppKit bottom-left global coordinates.
  /// Emits nil to clear the highlight (no element, permission denied, cancelled).
  var elementDetectedPublisher: AnyPublisher<CGRect?, Never> {
    detectedSubject.eraseToAnyPublisher()
  }

  // MARK: - Dependencies

  private let snapshotProvider: AXSnapshotProviding
  private let permissionChecker: () -> Bool
  private let debounceMilliseconds: Int

  // MARK: - State

  private enum ScrollInput {
    case scroll(CGFloat, Bool, UInt64)
    case resetScroll(UInt64)
    case reset(UInt64)
  }

  private let queryQueue = DispatchQueue(label: "com.trongduong.snapzy.element-query", qos: .userInteractive)
  private let inputSubject = PassthroughSubject<(CGPoint, Int32?, UInt64), Never>()
  private let scrollSubject = PassthroughSubject<ScrollInput, Never>()
  private var inputEpoch: UInt64 = 0
  // Only touched by the serial pipelines (or the synchronous query test seam).
  private var selectionEpoch: UInt64 = 0
  private var selection: SmartElementSelection?
  private var selectionPID: Int32?
  private let detectedSubject = PassthroughSubject<CGRect?, Never>()
  private var cancellables = Set<AnyCancellable>()
  private var lastEmittedRect: CGRect?
  private var hasEmittedAtLeastOnce = false
  // Permission-denied warning is intentionally logged once per process lifetime
  // (not per selection session) to avoid flooding diagnostics while the user
  // keeps re-entering smart-element mode without granting access.
  private var hasLoggedPermissionDenied = false
  private(set) var permissionDeniedLogCount = 0

  // MARK: - Init

  init(
    snapshotProvider: AXSnapshotProviding = AXAccessibilitySnapshotProvider(),
    permissionChecker: @escaping () -> Bool = { AXIsProcessTrusted() },
    debounceMilliseconds: Int = 25
  ) {
    self.snapshotProvider = snapshotProvider
    self.permissionChecker = permissionChecker
    self.debounceMilliseconds = debounceMilliseconds
    bindPipeline()
  }

  private func bindPipeline() {
    inputSubject
      .throttle(for: .milliseconds(debounceMilliseconds), scheduler: DispatchQueue.main, latest: true)
      .receive(on: queryQueue)
      .sink { [weak self] point, pid, epoch in
        self?.queryElement(at: point, pid: pid, epoch: epoch)
      }
      .store(in: &cancellables)

    scrollSubject
      .receive(on: queryQueue)
      .sink { [weak self] input in
        guard let self else { return }
        switch input {
        case .reset(let epoch):
          _ = acceptEpoch(epoch)
        case .resetScroll(let epoch):
          guard acceptEpoch(epoch) else { return }
          selection?.resetScrollAccumulator()
        case .scroll(let delta, let precise, let epoch):
          guard acceptEpoch(epoch), permissionChecker() else { return }
          guard selection?.scroll(delta: delta, precise: precise) == true else { return }
          publishSelection(epoch: epoch)
        }
      }
      .store(in: &cancellables)
  }

  // MARK: - Public API

  /// Push the current cursor location (read here so callers never have to fetch it).
  ///
  /// Only safe when nothing else is intercepting mouse-moved events system-wide. Plain area
  /// screenshot's live-passthrough capture installs a `CGEvent` tap that consumes every
  /// mouse-moved event for its own hover tracking — with that tap active, `CGEvent(source:
  /// nil)?.location` stops advancing (it reflects the last event actually delivered through
  /// the normal dispatch path, which the tap intercepts first) and stays frozen at wherever the
  /// cursor was when the tap engaged, even though the pointer keeps moving. Callers in that
  /// situation already have a live, correct point from their own tap callback and should use
  /// `updateLocation(_:pid:)` instead.
  func updateMouseLocation(pid: Int32? = nil) {
    guard let location = CGEvent(source: nil)?.location else { return }
    updateLocation(location, pid: pid)
  }

  /// Push an explicit screen point (Quartz global coordinates, top-left origin — the same
  /// space `CGEvent.location` uses) through the debounced input pipeline, for callers that
  /// already have a live, correct cursor position and can't rely on `updateMouseLocation`'s
  /// internal re-read — see its doc comment for why that can go stale.
  func updateLocation(_ point: CGPoint, pid: Int32? = nil) {
    inputSubject.send((point, pid, inputEpoch))
  }

  /// Push an explicit point through the debounced input pipeline.
  /// Internal so tests can exercise the debounce/dedup without depending on
  /// the real cursor position. Not part of the production call surface.
  internal func pushInputForTesting(point: CGPoint, pid: Int32?) {
    updateLocation(point, pid: pid)
  }

  /// Positive wheel deltas choose a larger ancestor; negative deltas walk back
  /// toward the original hit element. No AX hit-test is repeated while scrolling.
  func handleScroll(delta: CGFloat, hasPreciseScrollingDeltas: Bool) {
    scrollSubject.send(.scroll(delta, hasPreciseScrollingDeltas, inputEpoch))
  }

  /// Discard any sub-threshold trackpad scroll remainder when a gesture begins or ends.
  func resetScrollGesture() {
    scrollSubject.send(.resetScroll(inputEpoch))
  }

  /// Clear the current highlight and forget the last emission so the next query
  /// will always emit (even if it matches the previous rect).
  func cancelPendingQueries() {
    inputEpoch += 1
    scrollSubject.send(.reset(inputEpoch))
    lastEmittedRect = nil
    hasEmittedAtLeastOnce = false
    detectedSubject.send(nil)
  }

  /// Prompt the user for Accessibility permission if not already granted.
  /// Returns `true` if permission is already granted at call time.
  ///
  /// Deliberately calls `AXIsProcessTrusted()` directly (not the injected
  /// `permissionChecker`) — the system prompt must reflect real TCC trust,
  /// not a test fake. Tests that need to assert prompt behavior should
  /// instead exercise the `queryElement` path, which uses the injectable
  /// checker.
  @discardableResult
  func ensureAccessibilityPermission() -> Bool {
    if AXIsProcessTrusted() { return true }
    let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
    _ = AXIsProcessTrustedWithOptions(options)
    DiagnosticLogger.shared.log(
      .warning,
      .capture,
      "Smart element capture: accessibility prompt shown"
    )
    return false
  }

  // MARK: - Query

  /// Direct query entry point. Public to the test target via `@testable import`;
  /// production callers go through `updateMouseLocation(pid:)` so the input is
  /// debounced. Tests may call this directly to bypass timing while remaining
  /// serialized with `queryQueue`.
  internal func queryElement(at point: CGPoint, pid: Int32?) {
    let epoch = inputEpoch
    queryQueue.sync {
      queryElement(at: point, pid: pid, epoch: epoch)
    }
  }

  private func queryElement(at point: CGPoint, pid: Int32?, epoch: UInt64) {
    guard acceptEpoch(epoch) else { return }
    guard permissionChecker() else {
      selection = nil
      logPermissionDeniedOnce()
      emitAXRect(nil, epoch: epoch)
      return
    }

    DiagnosticLogger.shared.log(.debug, .capture, "queryElement(at: \(point), pid: \(pid ?? -1))")

    guard let raw = snapshotProvider.snapshot(at: point, pid: pid) else {
      selection = nil
      DiagnosticLogger.shared.log(.debug, .capture, "snapshotProvider.snapshot returned nil")
      emitAXRect(nil, epoch: epoch)
      return
    }

    DiagnosticLogger.shared.log(.debug, .capture, "snapshot returned element: role=\(raw.role ?? "nil") size=\(raw.size)")

    guard let meaningful = AXElementInspector.findMeaningful(raw) else {
      selection = nil
      DiagnosticLogger.shared.log(
        .debug,
        .capture,
        "Smart element capture: no meaningful element after walk",
        context: ["rawRole": raw.role ?? "nil", "rawSize": "\(raw.size)"]
      )
      emitAXRect(nil, epoch: epoch)
      return
    }

    if selection?.anchorRect != meaningful.rect || selection?.anchorRole != meaningful.role || selectionPID != pid {
      selection = SmartElementSelection(element: meaningful)
      selectionPID = pid
    }
    publishSelection(epoch: epoch)
  }

  private func acceptEpoch(_ epoch: UInt64) -> Bool {
    guard epoch >= selectionEpoch else { return false }
    if epoch > selectionEpoch {
      selection = nil
      selectionPID = nil
      selectionEpoch = epoch
    }
    return true
  }

  private func publishSelection(epoch: UInt64) {
    emitAXRect(selection?.rect, epoch: epoch)
  }

  private func emitAXRect(_ axRect: CGRect?, epoch: UInt64) {
    let block = { [weak self] in
      guard let self = self else { return }
      guard epoch == self.inputEpoch else { return }
      let rect: CGRect?
      if let axRect {
        if let flippedRect = AXElementInspector.screenRect(forTopLeftRect: axRect) {
          rect = flippedRect
        } else {
          DiagnosticLogger.shared.log(
            .warning,
            .capture,
            "Smart element capture: no screen contains AX rect",
            context: ["axRect": "\(axRect)"]
          )
          rect = nil
        }
      } else {
        rect = nil
      }
      if self.hasEmittedAtLeastOnce && rect == self.lastEmittedRect { return }
      self.hasEmittedAtLeastOnce = true
      self.lastEmittedRect = rect
      self.detectedSubject.send(rect)
    }
    if Thread.isMainThread {
      block()
    } else {
      DispatchQueue.main.async(execute: block)
    }
  }

  private func logPermissionDeniedOnce() {
    guard !hasLoggedPermissionDenied else { return }
    hasLoggedPermissionDenied = true
    permissionDeniedLogCount += 1
    DiagnosticLogger.shared.log(
      .warning,
      .capture,
      "Smart element capture: accessibility not trusted; emitting nil"
    )
  }
}
