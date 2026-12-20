//
//  ScreenMemoryDisplayLink.swift
//  Snapzy
//
//  Display-synced 120Hz tick driver (CADisplayLink on macOS 14+, high-rate
//  RunLoop fallback on macOS 13) for smooth Screen Memory physics flights.
//

import AppKit
import QuartzCore

@MainActor
final class ScreenMemoryDisplayLink {
  private var caDisplayLinkStorage: AnyObject?
  private var fallbackTimer: Timer?
  private var lastTimestamp: CFTimeInterval = 0
  private var tickHandler: ((CFTimeInterval) -> Void)?

  init() {}

  // Explicit and nonisolated: see #668.
  deinit {}

  var isRunning: Bool {
    caDisplayLinkStorage != nil || fallbackTimer != nil
  }

  func start(on screen: NSScreen? = nil, tick: @escaping (CFTimeInterval) -> Void) {
    stop()
    tickHandler = tick
    lastTimestamp = CACurrentMediaTime()

    if #available(macOS 14.0, *),
       let targetScreen = screen ?? NSScreen.main ?? NSScreen.screens.first {
      let link = targetScreen.displayLink(target: self, selector: #selector(handleCADisplayLink(_:)))
      link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
      link.add(to: .main, forMode: .common)
      caDisplayLinkStorage = link
      return
    }

    let timer = Timer(timeInterval: 1.0 / 120.0, repeats: true) { [weak self] _ in
      MainActor.assumeIsolated {
        self?.fireTick(now: CACurrentMediaTime())
      }
    }
    RunLoop.main.add(timer, forMode: .common)
    fallbackTimer = timer
  }

  func stop() {
    if #available(macOS 14.0, *), let link = caDisplayLinkStorage as? CADisplayLink {
      link.invalidate()
    }
    caDisplayLinkStorage = nil
    fallbackTimer?.invalidate()
    fallbackTimer = nil
    tickHandler = nil
  }

  @available(macOS 14.0, *)
  @objc private func handleCADisplayLink(_ link: CADisplayLink) {
    fireTick(now: link.timestamp)
  }

  private func fireTick(now: CFTimeInterval) {
    let dt = max(1.0 / 240.0, min(now - lastTimestamp, 1.0 / 30.0))
    lastTimestamp = now
    tickHandler?(dt)
  }
}
