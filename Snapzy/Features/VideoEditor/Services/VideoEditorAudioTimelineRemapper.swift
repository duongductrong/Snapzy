//
//  VideoEditorAudioTimelineRemapper.swift
//  Snapzy
//
//  Keeps the recording's audio with its video when clips are reordered, inserted, or
//  duplicated. Imported audio files are placed by hand, so they stay where they are.
//

import Foundation

nonisolated enum VideoEditorAudioTimelineRemapper {
  /// One audio clip per recording clip that still plays its own audio, on one lane per
  /// audio track: the lanes an untouched edit would have produced.
  static func primaryLanes(
    for placements: [TimelineSequence.Placement],
    name: String,
    trackCount: Int
  ) -> [AudioTimelineClip] {
    separated(primaryLane(for: placements, name: name), trackCount: trackCount)
  }

  /// Give every audio track of the recording its own clip on its own lane. Clips that
  /// already play a single track, and imported audio, stay as they are.
  static func separated(_ audioClips: [AudioTimelineClip], trackCount: Int) -> [AudioTimelineClip] {
    guard trackCount > 1 else { return audioClips }
    var result = audioClips
    // The first track keeps the clip and its lane; the others go to the nearest free lanes.
    for index in result.indices where result[index].isPrimary && result[index].sourceTrack == nil {
      result[index].sourceTrack = 0
    }
    let combined = zip(audioClips, result).filter { $0.0 != $0.1 }.map(\.1)
    for track in 1 ..< min(trackCount, AudioTimelineClip.maxTrackCount) {
      let lane = (0 ..< AudioTimelineClip.maxTrackCount).first { lane in
        !result.contains { $0.trackIndex == lane }
      }
      for clip in combined {
        var copy = AudioTimelineClip(
          source: clip.source,
          name: clip.name,
          timelineStart: clip.timelineStart,
          sourceDuration: clip.sourceDuration,
          sourceStart: clip.sourceStart,
          sourceEnd: clip.sourceEnd,
          volume: clip.volume,
          isMuted: clip.isMuted,
          fadeIn: clip.fadeIn,
          fadeOut: clip.fadeOut,
          sourceTrack: track
        )
        copy.sourceEnd = clip.sourceEnd
        copy.trackIndex = AudioTimelineLaneLayout.resolvedTrackIndex(for: copy, in: result, preferredTrack: lane)
        result.append(copy)
      }
    }
    return result
  }

  private static func primaryLane(
    for placements: [TimelineSequence.Placement],
    name: String
  ) -> [AudioTimelineClip] {
    placements
      .filter { $0.clip.isPrimary && !$0.clip.isAudioDetached && $0.clip.duration >= AudioTimelineClip.minDuration }
      .map { placement in
        AudioTimelineClip(
          source: .primary,
          name: name,
          timelineStart: placement.activeStart,
          sourceDuration: placement.clip.sourceDuration,
          sourceStart: placement.clip.sourceStart,
          sourceEnd: placement.clip.sourceEnd
        )
      }
  }

  /// Move the recording's audio from the `old` clip layout to the `new` one.
  /// `copies` maps a duplicated clip's id to the clip it was copied from.
  static func remap(
    _ audioClips: [AudioTimelineClip],
    from old: [TimelineSequence.Placement],
    to new: [TimelineSequence.Placement],
    copies: [UUID: UUID] = [:]
  ) -> [AudioTimelineClip] {
    guard audioClips.contains(where: \.isPrimary) else { return audioClips }

    let spans = movedSpans(from: old, to: new, copies: copies)
    return settlingLanes(audioClips.flatMap { $0.isPrimary ? move($0, along: spans) : [$0] })
  }

  private static func settlingLanes(_ remapped: [AudioTimelineClip]) -> [AudioTimelineClip] {
    // Audio the user placed by hand keeps its lane; only moved pieces change lanes.
    var placed = remapped.filter { !$0.isPrimary }
    return remapped.map { clip in
      guard clip.isPrimary else { return clip }
      var resolved = clip
      resolved.trackIndex = AudioTimelineLaneLayout.resolvedTrackIndex(
        for: clip,
        in: placed,
        preferredTrack: clip.trackIndex
      )
      placed.append(resolved)
      return resolved
    }
  }

  // MARK: - Linked audio

  /// True while a recording audio clip still lines up with the picture of `placement`.
  static func isInSync(_ clip: AudioTimelineClip, with placement: TimelineSequence.Placement) -> Bool {
    clip.isPrimary && placement.clip.isPrimary && !placement.clip.isAudioDetached
      && abs((clip.timelineStart - clip.sourceStart) - (placement.start - placement.sourceAxisStart)) <= 0.02
  }

  /// Move audio that is in sync with a clip along with that clip after it was dragged on the
  /// timeline. Audio the user detached or moved by hand stays where it is.
  static func following(
    _ audioClips: [AudioTimelineClip],
    from old: [TimelineSequence.Placement],
    to new: [TimelineSequence.Placement]
  ) -> [AudioTimelineClip] {
    let moved = audioClips.flatMap { clip -> [AudioTimelineClip] in
      var spans: [MovedSpan] = []
      var cursor: TimeInterval = 0
      for placement in old where isInSync(clip, with: placement) {
        guard let target = new.first(where: { $0.clip.id == placement.clip.id }) else { continue }
        let offset = (target.start - target.sourceAxisStart) - (placement.start - placement.sourceAxisStart)
        if placement.start > cursor {
          spans.append(MovedSpan(start: cursor, end: placement.start, offset: 0))
        }
        // A slot that shrank gave up its trimmed footage.
        spans.append(MovedSpan(
          start: max(placement.start, target.start - offset),
          end: min(placement.end, target.end - offset),
          offset: offset
        ))
        cursor = placement.end
      }
      guard !spans.isEmpty else { return [clip] }
      spans.append(MovedSpan(start: cursor, end: .infinity, offset: 0))
      return move(clip, along: spans)
    }
    return moved == audioClips ? audioClips : settlingLanes(moved)
  }

  /// Extend audio that reached the edge of its clip's slot when the clip grew past it.
  static func extending(
    _ audioClips: [AudioTimelineClip],
    from old: [TimelineSequence.Placement],
    to new: [TimelineSequence.Placement]
  ) -> [AudioTimelineClip] {
    var result = audioClips
    for index in result.indices {
      let clip = result[index]
      for placement in old where isInSync(clip, with: placement) {
        guard let target = new.first(where: { $0.clip.id == placement.clip.id }) else { continue }
        var grown = clip
        if target.sourceAxisStart < placement.sourceAxisStart - 0.001,
           abs(clip.sourceStart - placement.sourceAxisStart) < 0.05 {
          grown.timelineStart -= clip.sourceStart - target.sourceAxisStart
          grown.sourceStart = target.sourceAxisStart
        }
        if target.sourceAxisEnd > placement.sourceAxisEnd + 0.001,
           abs(clip.sourceEnd - placement.sourceAxisEnd) < 0.05 {
          grown.sourceEnd = min(clip.sourceDuration, target.sourceAxisEnd)
        }
        guard grown != clip, grown.timelineStart >= 0, AudioTimelineLaneLayout.isLaneFree(
          clip.trackIndex,
          timelineStart: grown.timelineStart,
          timelineEnd: grown.timelineEnd,
          excludingClipId: clip.id,
          in: result
        ) else { continue }
        result[index] = grown
      }
    }
    return result
  }

  // MARK: - Spans

  /// A stretch of the old timeline and how far it moved.
  private struct MovedSpan {
    let start: TimeInterval
    let end: TimeInterval
    let offset: TimeInterval
  }

  private static func movedSpans(
    from old: [TimelineSequence.Placement],
    to new: [TimelineSequence.Placement],
    copies: [UUID: UUID]
  ) -> [MovedSpan] {
    var spans: [MovedSpan] = []
    var oldCursor: TimeInterval = 0
    for placement in old {
      for target in new where target.clip.id == placement.clip.id || copies[target.clip.id] == placement.clip.id {
        // Both layouts address the same source, so match them on source time.
        let offset = (target.start - target.sourceAxisStart) - (placement.start - placement.sourceAxisStart)
        let isCopy = target.clip.id != placement.clip.id
        // A black gap travels with the clip that follows it.
        let start = isCopy ? placement.start : oldCursor
        spans.append(MovedSpan(
          start: max(start, isCopy ? target.start - offset : start, -offset),
          end: min(placement.end, target.end - offset),
          offset: offset
        ))
      }
      oldCursor = placement.end
    }
    // Audio running past the last clip stays the same distance past it.
    spans.append(MovedSpan(start: oldCursor, end: .infinity, offset: (new.last?.end ?? oldCursor) - oldCursor))
    return spans
  }

  private static func move(_ clip: AudioTimelineClip, along spans: [MovedSpan]) -> [AudioTimelineClip] {
    var pieces: [AudioTimelineClip] = spans.compactMap { span in
      let start = max(clip.timelineStart, span.start)
      let end = min(clip.timelineEnd, span.end)
      guard end - start > 0.001 else { return nil }

      var piece = AudioTimelineClip(
        source: clip.source,
        name: clip.name,
        timelineStart: start + span.offset,
        sourceDuration: clip.sourceDuration,
        sourceStart: clip.sourceStart + start - clip.timelineStart,
        sourceEnd: clip.sourceStart + end - clip.timelineStart,
        volume: clip.volume,
        isMuted: clip.isMuted,
        fadeIn: start - clip.timelineStart < 0.001 ? clip.fadeIn : 0,
        fadeOut: clip.timelineEnd - end < 0.001 ? clip.fadeOut : 0,
        trackIndex: clip.trackIndex,
        sourceTrack: clip.sourceTrack
      )
      // The initializer stretches short clips to `minDuration`, which would spill past the cut.
      piece.sourceEnd = clip.sourceStart + end - clip.timelineStart
      return piece
    }
    pieces.sort { $0.timelineStart < $1.timelineStart }

    // Rejoin pieces that are still continuous, so an untouched clip stays one clip.
    var joined: [AudioTimelineClip] = []
    for piece in pieces {
      if var last = joined.last,
         abs(last.timelineEnd - piece.timelineStart) < 0.001,
         abs(last.sourceEnd - piece.sourceStart) < 0.001 {
        last.sourceEnd = piece.sourceEnd
        last.fadeOut = piece.fadeOut
        joined[joined.count - 1] = last
      } else {
        joined.append(piece)
      }
    }

    // The first piece keeps the original identity, so selection survives the edit.
    guard let first = joined.first else { return [] }
    joined[0] = AudioTimelineClip(
      id: clip.id,
      source: first.source,
      name: first.name,
      timelineStart: first.timelineStart,
      sourceDuration: first.sourceDuration,
      sourceStart: first.sourceStart,
      sourceEnd: first.sourceEnd,
      volume: first.volume,
      isMuted: first.isMuted,
      fadeIn: first.fadeIn,
      fadeOut: first.fadeOut,
      trackIndex: first.trackIndex,
      sourceTrack: first.sourceTrack
    )
    joined[0].sourceEnd = first.sourceEnd
    return joined
  }
}
