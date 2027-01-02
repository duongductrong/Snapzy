//
//  VideoEditorFreezeFrame.swift
//  Snapzy
//

import CoreMedia
import Foundation

/// The original sample stays in the project media. The enclosing timeline clip
/// determines how long the sample plays, even after a trim, cut or duplication.
nonisolated struct VideoEditorFreezeFrame: Equatable, Hashable, Codable {
  let id: UUID
  /// Keep the rational timestamp. A trip through Double can round an exact
  /// frame boundary (e.g. 440/600) down by one tick to the preceding frame.
  let sampleValue: CMTimeValue
  let sampleScale: CMTimeScale
  let mediaDuration: TimeInterval

  var sampleTime: CMTime { CMTime(value: sampleValue, timescale: sampleScale) }
  var time: TimeInterval { sampleTime.seconds }

  var isValid: Bool {
    sampleScale > 0 && sampleValue >= 0 && mediaDuration.isFinite && time < mediaDuration
      && mediaDuration <= TimelineClip.maxDurationSeconds
  }
}
