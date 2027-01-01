//
//  EditorPropertyButtons.swift
//  Snapzy
//

import SwiftUI

/// Direct access to the two most common changes. Everything else uses the same
/// bindings and capability checks as the classic quick properties bar.
struct EditorPropertyButtons: View {
  @ObservedObject var state: AnnotateState
  let compact: Bool
  @State private var showingColor = false
  @State private var showingStroke = false
  @State private var showingInspector = false

  var body: some View {
    if state.showsQuickPropertiesBar || state.quickPropertiesShowsSelectionStyle {
      HStack(spacing: AnnotateToolbarCollapseLayout.itemSpacing) {
        if !compact && state.quickPropertiesSupportsStrokeColor {
          colorButton
        }
        if !compact && state.quickPropertiesSupportsStrokeWidth {
          widthButton
        }
        pod(title: state.quickPropertiesContextTitle, presented: $showingInspector) {
          Image(systemName: "slider.horizontal.3")
            .font(.system(size: 14, weight: .medium))
        }
        .popover(isPresented: $showingInspector, arrowEdge: .bottom) {
          AnnotateQuickPropertiesBar(state: state, inspector: true, hasPrimaryButtons: !compact)
        }
      }
      .fixedSize()
      .overlay(alignment: .leading) {
        Divider().frame(height: 18)
          .offset(x: -EditorToolStripLayout.groupSpacing / 2)
      }
    }
  }

  private func pod<Content: View>(
    title: String, presented: Binding<Bool>, @ViewBuilder label: () -> Content
  ) -> some View {
    Button {
      presented.wrappedValue.toggle()
    } label: {
      HStack(spacing: 4) {
        label().frame(width: 18, height: 18)
        EditorChevron().foregroundStyle(.secondary)
      }
      .frame(width: EditorToolStripLayout.propertyWidth, height: ControlMetrics.toolbarButton)
      .liquidGlassControl(
        isActive: presented.wrappedValue,
        in: Radius.controlRect(forHeight: ControlMetrics.toolbarButton),
        activeGlassTint: nil
      )
    }
    .buttonStyle(.plain)
    .accessibilityLabel(title)
    .help(title)
  }

  private var colorButton: some View {
    let color = state.quickStrokeColorBinding
    let title = state.quickPropertiesTool == .text ? L10n.Common.text : L10n.Common.color
    return pod(title: title, presented: $showingColor) {
      Circle()
        .fill(color.wrappedValue)
        .overlay { Circle().strokeBorder(.primary.opacity(0.15)) }
        .overlay {
          if AnnotateColorPaletteStore.isClear(color.wrappedValue) {
            Image(systemName: "circle.slash").foregroundStyle(.secondary)
          }
        }
    }
    .popover(isPresented: $showingColor, arrowEdge: .bottom) {
      QuickPropertiesColorPopover(
        title: title, selectedColor: color,
        colors: AnnotateQuickPropertiesBar.strokeColors(for: state.quickPropertiesTool),
        role: .annotationStroke
      ) { showingColor = false }
    }
  }

  private var widthButton: some View {
    pod(title: state.quickStrokeWidthLabel, presented: $showingStroke) {
      Capsule()
        .frame(width: 15, height: min(8, max(1.5, state.quickStrokeWidthBinding.wrappedValue)))
        .rotationEffect(.degrees(-45))
    }
    .popover(isPresented: $showingStroke, arrowEdge: .bottom) {
      QuickStrokeWidthControl(
        title: state.quickStrokeWidthLabel, iconName: state.quickStrokeWidthIcon,
        value: state.quickStrokeWidthBinding, displayText: state.quickStrokeWidthDisplayText,
        sliderWidth: 125, groupSpacing: 8, onEditingChanged: state.setQuickPropertiesControlEditing
      )
      .padding(14)
      .onDisappear { state.setQuickPropertiesControlEditing(false) }
    }
  }
}

struct EditorArrowControls: View {
  @ObservedObject var state: AnnotateState

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      preview
      group(L10n.EditorLayout.path, selection: state.quickArrowStyleBinding, names: \.displayName)
      if state.quickPropertiesSupportsArrowBendDirection {
        Toggle(L10n.AnnotateUI.flipArrowBend, isOn: Binding(
          get: { state.quickArrowBendDirectionBinding.wrappedValue == .alternate },
          set: { state.quickArrowBendDirectionBinding.wrappedValue = $0 ? .alternate : .primary }
        ))
      }
      group(L10n.Common.display, selection: state.quickArrowTypeBinding, names: \.displayName)
      if state.quickPropertiesSupportsLineStyle {
        group(L10n.AnnotateUI.lineStyle, selection: state.quickLineStyleBinding, names: \.displayName)
      }
      if state.quickPropertiesSupportsArrowEndpoints {
        group(L10n.AnnotateUI.arrowStartHead, selection: state.quickArrowStartHeadBinding, names: \.displayName)
        group(L10n.AnnotateUI.arrowEndHead, selection: state.quickArrowEndHeadBinding, names: \.displayName)
      }
    }
    .frame(width: 278)
  }

  private func group<T: CaseIterable & Hashable>(
    _ title: String, selection: Binding<T>, names: KeyPath<T, String>
  ) -> some View {
    VStack(alignment: .leading, spacing: 4) {
      EditorGalleryHeading(title: title)
      Picker(title, selection: selection) {
        ForEach(Array(T.allCases), id: \.self) { value in
          Text(value[keyPath: names]).tag(value)
        }
      }
      .labelsHidden()
      .pickerStyle(.segmented)
      .controlSize(.small)
      .frame(maxWidth: .infinity)
    }
  }

  private var preview: some View {
    let geometry = ArrowGeometry(
      start: CGPoint(x: 240, y: 22), end: CGPoint(x: 34, y: 50),
      style: state.quickArrowStyleBinding.wrappedValue,
      bendDirection: state.quickArrowBendDirectionBinding.wrappedValue,
      arrowType: state.quickArrowTypeBinding.wrappedValue,
      startHead: state.quickArrowStartHeadBinding.wrappedValue,
      endHead: state.quickArrowEndHeadBinding.wrappedValue
    )
    let properties = AnnotationProperties(
      strokeColor: state.quickStrokeColorBinding.wrappedValue,
      strokeWidth: min(state.quickStrokeWidthBinding.wrappedValue, 6),
      lineStyle: state.quickLineStyleBinding.wrappedValue
    )
    return Canvas { context, size in
      let item = AnnotationItem(
        type: .arrow(geometry), bounds: CGRect(origin: .zero, size: size), properties: properties
      )
      context.withCGContext { AnnotationRenderer(context: $0).draw(item) }
    }
    .frame(height: 78)
    .background(.primary.opacity(0.06), in: Radius.rect(Radius.controlS))
    .clipped()
  }
}
