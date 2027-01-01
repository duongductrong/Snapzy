//
//  WorkspaceMenuPreview.swift
//  Snapzy
//

import SwiftUI

struct WorkspaceMenuPreview: View {
  let items: [NSMenuItem]
  let icon: MenuBarIconStyle
  let maxHeight: CGFloat

  private var visible: [NSMenuItem] { items.filter { !$0.isHidden } }
  private var rowsHeight: CGFloat {
    visible.reduce(0) { $0 + ($1.isSeparatorItem ? 10 : 21) } + 12
  }

  var body: some View {
    VStack(spacing: 4) {
      HStack(spacing: 9) {
        if let image = MenuBarIconRenderer.shared.statusImage(for: icon) {
          Image(nsImage: image).resizable().scaledToFit()
            .frame(width: 16, height: 16)
            .foregroundStyle(.primary)
        }
        Spacer()
        Image(systemName: "wifi")
        Image(systemName: "battery.75percent")
        Text(Date.now.formatted(.dateTime.weekday().day().month(.abbreviated)))
      }
      .font(.system(size: 11, weight: .medium))
      .padding(.horizontal, 16)
      .frame(height: 26)
      .background(.ultraThinMaterial)
      ScrollView {
        VStack(spacing: 0) {
          ForEach(Array(visible.enumerated()), id: \.offset) { _, item in
            if item.isSeparatorItem {
              Divider().frame(height: 10)
            } else {
              menuRow(item)
            }
          }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
      }
      .frame(height: min(rowsHeight, maxHeight - 42))
      .background(.regularMaterial)
      .clipShape(Radius.rect(Radius.controlM))
      .shadow(color: .black.opacity(0.13), radius: 5, y: 2)
      .padding(.horizontal, 16)
      .padding(.bottom, 12)
    }
    .background(
      LinearGradient(
        colors: [Color(red: 0.21, green: 0.52, blue: 0.94), .cyan.opacity(0.4), .indigo.opacity(0.43)],
        startPoint: .topLeading, endPoint: .bottomTrailing
      )
    )
    .clipShape(Radius.rect(Radius.controlL))
  }

  private func menuRow(_ item: NSMenuItem) -> some View {
    HStack(spacing: 4) {
      Image(systemName: "checkmark")
        .font(.system(size: 10, weight: .bold))
        .frame(width: 10)
        .opacity(item.state == .on ? 1 : 0)
      if let image = item.image {
        Image(nsImage: image).resizable().scaledToFit().frame(width: 14, height: 14)
      }
      Text(item.title).lineLimit(1).minimumScaleFactor(0.85)
      Spacer(minLength: 0)
      if item.hasSubmenu {
        Image(systemName: "chevron.right").font(.system(size: 10, weight: .semibold))
      } else if !item.keyEquivalent.isEmpty {
        Text(Self.shortcut(for: item))
          .foregroundStyle(.secondary)
          .fixedSize()
      }
    }
    .font(.system(size: 12))
    .frame(height: 21)
    .opacity(item.isEnabled ? 1 : 0.5)
    .help(item.title)
    .accessibilityElement(children: .combine)
  }

  static func shortcut(for item: NSMenuItem) -> String {
    let key = item.keyEquivalent
    guard let scalar = key.unicodeScalars.first else { return "" }
    let modifiers: [(NSEvent.ModifierFlags, String)] = [
      (.control, "⌃"), (.option, "⌥"), (.shift, "⇧"), (.command, "⌘"),
    ]
    let prefix = modifiers.compactMap { item.keyEquivalentModifierMask.contains($0.0) ? $0.1 : nil }.joined()
    let glyph: String = switch Int(scalar.value) {
    case NSLeftArrowFunctionKey: "←"
    case NSRightArrowFunctionKey: "→"
    case NSUpArrowFunctionKey: "↑"
    case NSDownArrowFunctionKey: "↓"
    case NSF1FunctionKey ... NSF35FunctionKey: "F\(Int(scalar.value) - NSF1FunctionKey + 1)"
    case 0x20: "␣"
    case 0x0D: "↩"
    case 0x09: "⇥"
    case 0x7F: "⌫"
    case 0x1B: "⎋"
    default: key.uppercased()
    }
    return prefix + glyph
  }
}
