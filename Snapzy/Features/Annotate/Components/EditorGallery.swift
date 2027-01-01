//
//  EditorGallery.swift
//  Snapzy
//

import SwiftUI

enum EditorGalleryLayout {
  static let gap: CGFloat = 10
  static let columns = Array(repeating: GridItem(.flexible(), spacing: gap), count: 5)
  static let limit = 14 // The last cell in the third row is always the add button.

  enum Scope: CaseIterable {
    case all, builtIn, mine

    var title: String {
      switch self {
      case .all: L10n.EditorLayout.all
      case .builtIn: L10n.EditorLayout.builtIn
      case .mine: L10n.EditorLayout.mine
      }
    }
  }

  static func items<Item>(
    builtIn: [Item], mine: [Item], expanded: Bool, scope: Scope, isSelected: (Item) -> Bool
  ) -> [Item] {
    if expanded {
      switch scope {
      case .all: return mine + builtIn
      case .builtIn: return builtIn
      case .mine: return mine
      }
    }

    // Keep a chosen or newly imported background visible without moving all the other tiles.
    let all = mine + builtIn
    var result = Array(all.prefix(limit))
    if !result.contains(where: isSelected), let selected = all.dropFirst(limit).first(where: isSelected) {
      result[limit - 1] = selected
    }
    return result
  }
}

struct EditorGalleryHeading: View {
  let title: String

  var body: some View {
    Text(title)
      .font(.system(size: 12, weight: .semibold))
      .foregroundStyle(.secondary)
      .accessibilityAddTraits(.isHeader)
  }
}

struct EditorGallery<Item: Identifiable, Tile: View, Add: View>: View {
  let title: String
  let builtIn: [Item]
  let mine: [Item]
  let isSelected: (Item) -> Bool
  @ViewBuilder let tile: (Item, Bool) -> Tile
  @ViewBuilder let add: () -> Add

  @State private var expanded = false
  @State private var scope = EditorGalleryLayout.Scope.all

  var body: some View {
    let items = EditorGalleryLayout.items(
      builtIn: builtIn, mine: mine, expanded: expanded, scope: scope, isSelected: isSelected
    )
    VStack(alignment: .leading, spacing: 8) {
      HStack {
        EditorGalleryHeading(title: title)
        Spacer(minLength: 2)
        Button {
          expanded.toggle()
        } label: {
          HStack(spacing: 3) {
            Text(expanded ? L10n.EditorLayout.less : L10n.EditorLayout.more)
            Image(systemName: expanded ? "chevron.up" : "chevron.down")
              .font(.system(size: 9, weight: .medium))
          }
          .font(.system(size: 12))
          .foregroundStyle(.secondary)
        }
        .buttonStyle(.plain)
      }
      if expanded {
        Picker(title, selection: $scope) {
          ForEach(EditorGalleryLayout.Scope.allCases, id: \.self) { filter in
            Text(filter.title).tag(filter)
          }
        }
        .labelsHidden()
        .pickerStyle(.segmented)
        .controlSize(.small)
      }

      LazyVGrid(columns: EditorGalleryLayout.columns, spacing: EditorGalleryLayout.gap) {
        ForEach(items) { item in
          tile(item, mine.contains { $0.id == item.id })
            .accessibilityAddTraits(isSelected(item) ? .isSelected : [])
        }
        add()
      }
    }
    .onChange(of: mine.map(\.id)) { ids in
      if expanded, scope == .builtIn, !ids.isEmpty { scope = .mine }
    }
  }
}

struct EditorAddTile: View {
  let title: String
  let action: () -> Void

  var body: some View {
    Button(action: action) {
      Radius.rect(Radius.tile)
        .fill(Color.accentColor.opacity(0.06))
        .overlay {
          Radius.rect(Radius.tile)
            .strokeBorder(Color.accentColor.opacity(0.55), style: StrokeStyle(lineWidth: 1, dash: [3, 2]))
        }
        .aspectRatio(1, contentMode: .fit)
        .overlay {
          Image(systemName: "plus")
            .font(.system(size: 14, weight: .medium))
            .foregroundStyle(Color.accentColor)
        }
    }
    .buttonStyle(.plain)
    .accessibilityLabel(title)
    .help(title)
  }
}

struct EditorGradientGallery: View {
  let state: AnnotateState
  let selection: BackgroundStyle
  @AppStorage(PreferencesKeys.editorCustomGradients) private var saved = ""
  @State private var adding = false

  private var custom: [GradientPreset] {
    saved.split(separator: ",").compactMap { GradientPreset(rawValue: String($0)) }
  }

  var body: some View {
    EditorGallery(
      title: L10n.Common.gradients, builtIn: GradientPreset.editorPresets, mine: custom,
      isSelected: { selection == .gradient($0) }
    ) { preset, isCustom in
      Button {
        select(preset)
      } label: {
        preset.background
          .sidebarItemStyle(isSelected: selection == .gradient(preset), cornerRadius: Radius.tile)
      }
      .buttonStyle(.plain)
      .accessibilityLabel(preset.rawValue.replacingOccurrences(of: "-", with: " "))
      .help(preset.rawValue.replacingOccurrences(of: "-", with: " ").capitalized)
      .contextMenu {
        if isCustom {
          Button(L10n.Common.deleteAction, role: .destructive) {
            saved = custom.filter { $0 != preset }.map(\.rawValue).joined(separator: ",")
          }
        }
      }
    } add: {
      EditorAddTile(title: L10n.EditorLayout.newGradient) { adding = true }
        .popover(isPresented: $adding, arrowEdge: .trailing) {
          NewGradientView { preset in
            if !custom.contains(preset) {
              saved = ([preset] + custom).map(\.rawValue).joined(separator: ",")
            }
            select(preset)
            adding = false
          }
        }
    }
  }

  private func select(_ preset: GradientPreset) {
    if state.padding <= 0 { state.padding = 24 }
    state.backgroundStyle = .gradient(preset)
  }
}

private struct NewGradientView: View {
  let add: (GradientPreset) -> Void
  @Environment(\.dismiss) private var dismiss
  @State private var from = Color(editorRGB: 0x722BDC)
  @State private var to = Color(editorRGB: 0xFF9056)
  @State private var angle = 135.0

  var body: some View {
    let preset = GradientPreset(from: from, to: to, angle: Int(angle))
    VStack(alignment: .leading, spacing: 14) {
      Text(L10n.EditorLayout.newGradient).font(.headline)
      preset?.background
        .frame(height: 114)
        .clipShape(Radius.rect(Radius.tile))
      HStack {
        ColorPicker(L10n.EditorLayout.from, selection: $from, supportsOpacity: false)
        Spacer()
        ColorPicker(L10n.EditorLayout.to, selection: $to, supportsOpacity: false)
      }
      HStack {
        // A stepped macOS slider draws a tick for every degree.
        Slider(value: Binding(get: { angle }, set: { angle = $0.rounded() }), in: 0 ... 359) {
          Text(L10n.EditorLayout.angle)
        }
        Text("\(Int(angle))°").monospacedDigit().frame(width: 36, alignment: .trailing)
      }
      HStack {
        Spacer()
        Button(L10n.Common.cancel) { dismiss() }
          .keyboardShortcut(.cancelAction)
        Button(L10n.EditorLayout.addGradient) {
          if let preset { add(preset) }
        }
        .disabled(preset == nil)
        .keyboardShortcut(.defaultAction)
      }
    }
    .frame(width: 250)
    .padding(16)
  }
}
