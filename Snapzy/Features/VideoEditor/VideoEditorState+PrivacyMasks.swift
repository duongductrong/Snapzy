//
//  VideoEditorState+PrivacyMasks.swift
//  Snapzy
//

import CoreMedia
import Foundation

extension VideoEditorState {
  var selectedPrivacyMask: VideoEditorPrivacyMask? {
    privacyMasks.first { $0.id == selectedPrivacyMaskID }
  }

  private func clearSelectionForMask() {
    selectClip(id: nil)
    selectTextOverlay(id: nil)
    selectCaption(id: nil)
    selectAudioClip(id: nil)
    selectedAudioClipIds = []
    selectedZoomId = nil
    selectedSpeedId = nil
  }

  func startDrawingMask(_ style: VideoEditorPrivacyMask.Style) {
    guard !isGIF, !clips.isEmpty else { return }
    pause()
    clearSelectionForMask()
    selectedPrivacyMaskID = nil
    drawingPrivacyMask = drawingPrivacyMask == style ? nil : style
  }

  func selectPrivacyMask(_ mask: VideoEditorPrivacyMask) {
    pause()
    drawingPrivacyMask = nil
    clearSelectionForMask()
    selectedPrivacyMaskID = mask.id
    leftSidebarPanel = .effects
    isLeftSidebarVisible = true
    if !mask.contains(currentTime.seconds) {
      seek(to: CMTime(seconds: mask.startTime, preferredTimescale: 600))
    }
  }

  @discardableResult
  func addPrivacyMask(
    _ style: VideoEditorPrivacyMask.Style, rect: CGRect, duration: TimeInterval = 3
  ) -> UUID? {
    guard !isGIF, !clips.isEmpty else { return nil }
    let length = TimelineSequence.duration(clips)
    let time = min(currentTime.seconds, max(0, length - VideoEditorPrivacyMask.minimumDuration))
    guard let mask = VideoEditorPrivacyMask(
      style: style, rect: rect, startTime: time, duration: duration
    ).clamped(to: length) else { return nil }
    replacePrivacyMasks(privacyMasks + [mask])
    selectPrivacyMask(mask)
    return mask.id
  }

  func updatePrivacyMask(_ mask: VideoEditorPrivacyMask) {
    guard let index = privacyMasks.firstIndex(where: { $0.id == mask.id }),
          let updated = mask.clamped(to: TimelineSequence.duration(clips)) else { return }
    var next = privacyMasks
    next[index] = updated
    replacePrivacyMasks(next)
  }

  func removePrivacyMask(id: UUID) {
    replacePrivacyMasks(privacyMasks.filter { $0.id != id })
  }

  /// Use the existing cancellable progress overlay to keep the timeline
  /// stable. A cancelled pass never commits an incomplete path.
  func trackSelectedMask() {
    guard let mask = selectedPrivacyMask, !isExporting, !isGIF, maskTrackingTask == nil else { return }
    pause()
    let anchor = currentTime.seconds
    let timeline = placements
    let source = editingSourceURL
    maskTrackingFailed = false
    progressOperation = .trackObject
    exportStatusMessage = progressOperation.initialStatusMessage
    exportProgress = 0
    isExporting = true
    maskTrackingTask = Task { @MainActor [weak self] in
      do {
        let result = try await VideoEditorObjectTracker().track(
          mask: mask, at: anchor, timeline: timeline, primaryURL: source
        ) { [weak self] progress in
          guard !Task.isCancelled else { return }
          self?.exportProgress = Float(progress)
        }
        try Task.checkCancellation()
        guard let self else { return }
        defer { finishMaskTracking() }
        guard selectedPrivacyMask == mask, placements == timeline, editingSourceURL == source else { return }
        var updated = mask
        updated.motion = result
        updatePrivacyMask(updated)
      } catch {
        // A previous cancelled task can finish after a new pass started.
        guard !Task.isCancelled else { return }
        self?.maskTrackingFailed = true
        self?.finishMaskTracking()
      }
    }
  }

  func cancelMaskTracking() {
    guard let task = maskTrackingTask else { return }
    task.cancel()
    finishMaskTracking()
  }

  private func finishMaskTracking() {
    maskTrackingTask = nil
    if progressOperation == .trackObject { isExporting = false }
  }

  func removeMaskTracking() {
    guard var mask = selectedPrivacyMask, let motion = mask.motion else { return }
    if let position = motion.position(at: currentTime.seconds) { mask.rect = position }
    mask.motion = nil
    maskTrackingFailed = false
    updatePrivacyMask(mask)
  }

  func showTrackingLoss() {
    guard let mask = selectedPrivacyMask, let time = mask.firstTrackingLoss else { return }
    pause()
    seek(to: CMTime(seconds: min(time + 1.0 / 600, mask.endTime - 0.0001), preferredTimescale: 600))
  }

  private func replacePrivacyMasks(_ next: [VideoEditorPrivacyMask]) {
    let old = privacyMasks
    guard old != next else { return }
    privacyMasks = next
    recordAction(.replacePrivacyMasks(old: old, new: next))
  }
}
