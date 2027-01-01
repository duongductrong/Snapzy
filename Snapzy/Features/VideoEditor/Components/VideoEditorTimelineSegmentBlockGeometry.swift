//
//  VideoEditorTimelineSegmentBlockGeometry.swift
//  Snapzy
//
//  Pixel geometry for zoom/speed timeline blocks, derived from their true time span.
//

import CoreGraphics
import Foundation

/// Where a zoom or speed block sits on its track.
///
/// The drawn block always matches the segment's real duration. Short blocks get
/// a small floor so they stay visible, centred on the true span. Grab tolerance
/// is an invisible hit area, so making a block easy to grab never makes it look
/// longer than it is.
struct TimelineSegmentBlockGeometry: Equatable {
  enum Zone: Equatable {
    case startEdge
    case endEdge
    case body
  }

  /// Smallest drawn width, so a very short segment stays visible.
  static let minDrawWidth: CGFloat = 4
  /// Smallest grab area, so a very short segment stays usable.
  static let minHitWidth: CGFloat = 18
  /// Resize zone inside each true edge.
  static let handleWidth: CGFloat = 8
  /// Extra resize tolerance outside each true edge.
  static let edgeOutsideSlop: CGFloat = 4

  /// True pixel edges of the segment.
  let startX: CGFloat
  let endX: CGFloat
  /// Drawn block.
  let drawStartX: CGFloat
  let drawWidth: CGFloat
  /// Grab area.
  let hitStartX: CGFloat
  let hitEndX: CGFloat

  var width: CGFloat { endX - startX }
  var centerX: CGFloat { (startX + endX) / 2 }

  init?(span: ClosedRange<TimeInterval>, timelineDuration: TimeInterval, trackWidth: CGFloat) {
    guard timelineDuration > 0, trackWidth > 0 else { return nil }
    let scale = trackWidth / CGFloat(timelineDuration)
    startX = CGFloat(span.lowerBound) * scale
    endX = CGFloat(span.upperBound) * scale
    let center = (startX + endX) / 2

    drawWidth = min(trackWidth, max(Self.minDrawWidth, endX - startX))
    drawStartX = min(max(0, center - drawWidth / 2), max(0, trackWidth - drawWidth))

    hitStartX = min(center - Self.minHitWidth / 2, startX - Self.edgeOutsideSlop)
    hitEndX = max(center + Self.minHitWidth / 2, endX + Self.edgeOutsideSlop)
  }

  func contains(x: CGFloat) -> Bool {
    x >= hitStartX && x <= hitEndX
  }

  func containsTrueSpan(x: CGFloat) -> Bool {
    width > 0.01 && x >= startX && x <= endX
  }

  /// The part of the block under `x`. Edge zones are capped at a third of the
  /// grab area, so even a tiny block keeps a middle you can move it by.
  func zone(atX x: CGFloat) -> Zone? {
    guard contains(x: x) else { return nil }
    let edge = min((hitEndX - hitStartX) / 3, Self.handleWidth + Self.edgeOutsideSlop)
    if x <= hitStartX + edge { return .startEdge }
    if x >= hitEndX - edge { return .endEdge }
    return .body
  }
}
