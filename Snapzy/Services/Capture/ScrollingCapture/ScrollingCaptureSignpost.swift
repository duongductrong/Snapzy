import Foundation
import os

/// Local profiling for both Debug and Release. Enable at launch via
/// `perf.scrollingCaptureSignposts`. The trace contains timing and numeric IDs only.
nonisolated enum ScrollingCaptureSignpost {
  struct Context: Sendable {
    let session: Int
    let step: Int
    let frame: Int
    let revision: Int

    static let none = Context(session: 0, step: 0, frame: 0, revision: 0)

    init(session: Int = 0, step: Int = 0, frame: Int = 0, revision: Int = 0) {
      self.session = session
      self.step = step
      self.frame = frame
      self.revision = revision
    }
  }

  struct Interval {
    fileprivate let name: StaticString
    fileprivate let state: OSSignpostIntervalState
  }

  #if !SCROLL_CAPTURE_BENCHMARK
  private static let enabled = UserDefaults.standard.bool(forKey: "perf.scrollingCaptureSignposts")
  private static let poster = OSSignposter(subsystem: "com.snapzy.perf", category: "ScrollingCapture")
  #endif

  static func begin(_ name: StaticString, context: Context) -> Interval? {
    begin(
      name,
      session: context.session,
      step: context.step,
      frame: context.frame,
      revision: context.revision
    )
  }

  static func begin(
    _ name: StaticString,
    session: Int = 0,
    step: Int = 0,
    frame: Int = 0,
    revision: Int = 0
  ) -> Interval? {
    #if SCROLL_CAPTURE_BENCHMARK
    return nil
    #else
    guard enabled, poster.isEnabled else { return nil }
    let id = poster.makeSignpostID()
    let state = poster.beginInterval(
      name, id: id,
      "session=\(session, privacy: .public) step=\(step, privacy: .public) frame=\(frame, privacy: .public) revision=\(revision, privacy: .public)"
    )
    return Interval(name: name, state: state)
    #endif
  }

  static func end(_ interval: Interval?) {
    #if !SCROLL_CAPTURE_BENCHMARK
    if let interval {
      poster.endInterval(interval.name, interval.state)
    }
    #endif
  }

  static func event(
    _ name: StaticString,
    session: Int,
    step: Int = 0,
    frame: Int = 0,
    revision: Int = 0,
    sourceTime: TimeInterval = 0
  ) {
    #if !SCROLL_CAPTURE_BENCHMARK
    guard enabled, poster.isEnabled else { return }
    let observedAt = ProcessInfo.processInfo.systemUptime
    poster.emitEvent(
      name,
      "session=\(session, privacy: .public) step=\(step, privacy: .public) frame=\(frame, privacy: .public) revision=\(revision, privacy: .public) sourceUptime=\(sourceTime, privacy: .public) observedUptime=\(observedAt, privacy: .public)"
    )
    #endif
  }
}
