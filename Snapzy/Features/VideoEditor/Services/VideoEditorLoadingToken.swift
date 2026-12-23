//
//  VideoEditorLoadingToken.swift
//  Snapzy
//
//  Stops thumbnail and waveform decoding when its editor closes. The decoding loops run on
//  a dispatch queue, where `Task.isCancelled` says nothing.
//

import Foundation

final nonisolated class VideoEditorLoadingToken: @unchecked Sendable {
  private let lock = NSLock()
  private var cancelled = false

  var isCancelled: Bool {
    lock.withLock { cancelled }
  }

  func cancel() {
    lock.withLock { cancelled = true }
  }
}
