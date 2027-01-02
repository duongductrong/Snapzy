//
//  VideoEditorState+FreezeFrames.swift
//  Snapzy
//

import AVFoundation

private enum FreezeFrameError: Error { case invalidDuration, unavailableFrame }

extension VideoEditorState {
  /// Insert the frame at the playhead without consuming any source footage.
  /// A cut too close to an edge uses the adjacent seam instead of creating
  /// a clip shorter than the editor permits.
  @discardableResult
  func insertFreezeFrame(duration: TimeInterval) async throws -> UUID {
    guard !isGIF, duration.isFinite, duration >= TimelineClip.minDuration,
          duration <= TimelineClip.maxDurationSeconds else { throw FreezeFrameError.invalidDuration }
    if isPlaying { pause() }
    let time = currentTime.seconds
    guard time.isFinite,
          let placement = TimelineSequence.activePlacement(at: time, in: placements),
          placement.clip.freezeFrame == nil else { throw FreezeFrameError.unavailableFrame }

    let original = clips
    let still = try await freezeFrames.makeStill(
      in: placement.clip, from: clipAsset(for: placement.clip),
      at: placement.sourceTime(at: time), duration: duration
    )
    try Task.checkCancellation()
    // The player's time observer may settle on a nearby tick while the
    // sample is decoded. Commit at the original playhead position.
    guard clips == original, !isPlaying else { throw CancellationError() }

    beginUndoGroup()
    defer { endUndoGroup() }
    let index: Int
    let insertion: TimeInterval
    if splitClip(atTimeline: time) != nil {
      index = placement.index + 1
      insertion = time
    } else if time - placement.activeStart <= placement.activeEnd - time {
      index = placement.index
      insertion = placement.start
    } else {
      index = placement.index + 1
      insertion = placement.end
    }

    var updated = clips
    var inserted = still
    if index == placement.index {
      inserted.leadingGap = updated[index].leadingGap
      inserted.leadingTransition = updated[index].leadingTransition
      updated[index].leadingGap = 0
      updated[index].leadingTransition = nil
    }
    updated.insert(inserted, at: index)
    applyFreezeFrameEdit(updated, id: still.id, at: insertion, delta: duration, holding: time)
    return still.id
  }

  func resizeFreezeFrame(id: UUID, duration: TimeInterval) {
    guard duration.isFinite, duration >= TimelineClip.minDuration,
          duration <= TimelineClip.maxDurationSeconds,
          let placement = placements.first(where: { $0.id == id }),
          let frame = placement.clip.freezeFrame else { return }
    let clip = placement.clip
    let delta = duration - clip.duration
    guard abs(delta) > 0.0001, clip.slotDuration + delta <= TimelineClip.maxDurationSeconds else { return }
    pause()
    beginUndoGroup()
    defer { endUndoGroup() }
    var updated = clips
    // A split still can start part-way through its original silent asset.
    // Normalize its slot while preserving any inactive trim handles.
    let start = clip.sourceStart - clip.slotStart
    updated[placement.index] = TimelineClip(
      id: id, source: clip.source, sourceDuration: clip.slotDuration + delta,
      sourceStart: start, sourceEnd: start + duration,
      slotStart: 0, slotEnd: clip.slotDuration + delta,
      leadingGap: clip.leadingGap, leadingTransition: clip.leadingTransition, freezeFrame: frame
    )
    guard freezeFrames.composition(for: updated[placement.index], url: clip.url ?? assetURL) != nil else { return }
    applyFreezeFrameEdit(
      updated, id: id, at: placement.activeEnd, delta: delta, holding: placement.activeEnd - 0.0001
    )
  }

  /// Add a silent interval to every lane. Effects over the frozen frame
  /// stay active until playback resumes, including masks that start on it.
  func insertFrozenTime(at time: TimeInterval, duration: TimeInterval, holding referenceTime: TimeInterval) {
    let ripple = FrozenTime(time: time, duration: duration, referenceTime: referenceTime)
    let audio = audioClips.flatMap(ripple.insertSilence)
    if audio != audioClips {
      recordAction(.replaceAudioClips(old: audioClips, new: audio))
      audioClips = audio
    }
    let masks = ripple.extending(privacyMasks).map { mask in
      var adjusted = mask
      adjusted.motion = mask.motion?.insertingHold(at: time, duration: duration, reference: referenceTime)
      return adjusted
    }
    if masks != privacyMasks {
      recordAction(.replacePrivacyMasks(old: privacyMasks, new: masks))
      privacyMasks = masks
    }
    let text = ripple.extending(textOverlays)
    if text != textOverlays {
      recordAction(.replaceTextOverlays(old: textOverlays, new: text))
      textOverlays = text
    }
    let zooms = ripple.extending(zoomSegments)
    if zooms != zoomSegments {
      recordAction(.replaceZooms(old: zoomSegments, new: zooms))
      zoomSegments = zooms
    }
    let speeds = ripple.extending(speedSegments)
    if speeds != speedSegments {
      recordAction(.replaceSpeeds(old: speedSegments, new: speeds))
      speedSegments = speeds
    }
    let bookmarks = timelineBookmarks.map { $0 >= time ? $0 + duration : $0 }
    if bookmarks != timelineBookmarks {
      recordAction(.replaceTimelineBookmarks(old: timelineBookmarks, new: bookmarks))
      timelineBookmarks = bookmarks
    }
  }
}

private protocol FreezeTimedEffect {
  var startTime: TimeInterval { get set }
  var duration: TimeInterval { get set }
}

extension VideoEditorPrivacyMask: FreezeTimedEffect {}
extension VideoEditorTextOverlay: FreezeTimedEffect {}
extension ZoomSegment: FreezeTimedEffect {}
extension SpeedSegment: FreezeTimedEffect {}

private struct FrozenTime {
  let time: TimeInterval
  let duration: TimeInterval
  let referenceTime: TimeInterval

  func extending<Effect: FreezeTimedEffect>(_ effects: [Effect]) -> [Effect] {
    effects.map { effect in
      var adjusted = effect
      let end = effect.startTime + effect.duration
      if end <= min(time, referenceTime) { return effect }
      var shiftedEnd = end > time ? end + duration : end
      if effect.startTime >= time { adjusted.startTime += duration }
      // Include the held sample even if a sub-minimum edge snapped the
      // insertion to a nearby seam or a mask ended exactly on a resized hold.
      if effect.startTime <= referenceTime, referenceTime < end {
        adjusted.startTime = min(time, adjusted.startTime)
        shiftedEnd = max(time + duration, shiftedEnd)
      }
      adjusted.duration = shiftedEnd - adjusted.startTime
      return adjusted
    }
  }

  func insertSilence(in audio: AudioTimelineClip) -> [AudioTimelineClip] {
    if audio.timelineEnd <= time { return [audio] }
    if audio.timelineStart >= time { return [audio.moved(to: audio.timelineStart + duration)] }
    guard let (left, right) = audio.split(at: time, preservingShortFragments: true) else { return [audio] }
    return [left, right.moved(to: time + duration)]
  }
}
