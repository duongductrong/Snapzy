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

  private func replacePrivacyMasks(_ next: [VideoEditorPrivacyMask]) {
    let old = privacyMasks
    guard old != next else { return }
    privacyMasks = next
    recordAction(.replacePrivacyMasks(old: old, new: next))
  }
}
