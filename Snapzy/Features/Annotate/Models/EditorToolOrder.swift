//
//  EditorToolOrder.swift
//  Snapzy
//

import Foundation

/// Selection stays anchored on the left. The overflow is always the exact complement
/// of the visible buttons, even after a tool is activated via a keyboard shortcut.
struct EditorToolOrder {
  typealias Item = AnnotateToolbarCollapsibleItem
  static let defaults: [Item] = [
    .tool(.selection), .tool(.rectangle), .tool(.filledRectangle), .tool(.oval),
    .tool(.line), .tool(.arrow), .tool(.text), .tool(.blur), .tool(.spotlight),
    .tool(.counter), .tool(.pencil), .tool(.highlighter),
  ]
  static let all: [Item] = [.tool(.selection)] + Item.standardItems

  let favorites: [Item]
  let others: [Item]

  init(stored: String) {
    let ids = stored.split(separator: ",").map(String.init)
    let parsed = ids.compactMap { key in Self.all.first { $0.storageID == key } }
    if parsed.first == .tool(.selection), Set(parsed).count == parsed.count {
      favorites = parsed
    } else {
      favorites = Self.defaults
    }
    let pinned = Set(favorites)
    others = Self.all.filter { !pinned.contains($0) }
  }

  func layout(capacity: Int, showAll: Bool, active: Item?, combine: Bool) -> (visible: [Item], overflow: [Item]) {
    let ordered = favorites + others
    let limit = max(1, capacity)
    var visible = Array((showAll ? ordered : favorites).prefix(limit))
    if let active, ordered.contains(active), !visible.contains(active) {
      if visible.count < limit {
        visible.append(active)
      } else if visible.count > 1 {
        visible[visible.count - 1] = active
      }
    }
    var overflow = ordered.filter { !visible.contains($0) }
    if combine { overflow.append(.addImage) }
    return (visible, overflow)
  }
}

extension AnnotateToolbarCollapsibleItem {
  var storageID: String {
    switch self {
    case .tool(let tool): tool.rawValue
    case .backgroundCutout: "backgroundCutout"
    case .interactiveOCR: "interactiveOCR"
    case .addImage: "addImage"
    }
  }

  var editorLabel: String {
    switch self {
    case .tool(let tool): tool.displayName
    case .backgroundCutout: L10n.PreferencesCapture.removeBackground
    case .interactiveOCR: L10n.AnnotateUI.selectText
    case .addImage: L10n.Combine.pickerTitle
    }
  }

  var editorIcon: String {
    switch self {
    case .tool(.selection): "cursorarrow"
    case .tool(.rectangle): "square"
    case .tool(.filledRectangle): "square.fill"
    case .tool(.arrow): "arrow.down.left"
    case .tool(.text): "textformat.size"
    case .tool(.blur): "checkerboard.rectangle"
    case .tool(.spotlight): "rectangle.inset.filled"
    case .tool(.counter): "1.circle.fill"
    case .tool(.stamp): "seal"
    case .tool(.watermark): "drop"
    case .tool(let tool): tool.icon
    case .backgroundCutout: "wand.and.stars"
    case .interactiveOCR: "text.viewfinder"
    case .addImage: "photo.badge.plus"
    }
  }
}
