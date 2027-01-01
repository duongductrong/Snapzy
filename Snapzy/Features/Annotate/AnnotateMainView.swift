//
//  AnnotateMainView.swift
//  Snapzy
//
//  Main container view for annotation window
//

import SwiftUI

extension Color {
  static let editorChrome = Color(nsColor: NSColor(name: nil) { appearance in
    let dark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
    return NSColor(white: dark ? 0.146 : 0.948, alpha: 1)
  })
}

/// Main container for annotation window layout
struct AnnotateMainView: View {
  @StateObject var state: AnnotateState
  let eventRouter: AnnotateWindowEventRouter
  @ObservedObject private var themeManager = ThemeManager.shared
  @AppStorage(PreferencesKeys.useNewDesign) private var useNewDesign = false
  private let quickPropertiesBarHeight: CGFloat = 48

  var body: some View {
    VStack(spacing: 0) {
      // Hide toolbar in preview mode
      if state.editorMode != .preview {
        AnnotateToolbarView(state: state, useNewDesign: useNewDesign)
          .padding(.top, 0) // Add top padding for traffic lights

        Divider()
          .background(Color(nsColor: .separatorColor))

        if !useNewDesign {
          AnnotateQuickPropertiesBar(state: state)
            .frame(height: quickPropertiesBarHeight)

          Divider()
            .background(Color(nsColor: .separatorColor))
        }
      }

      HStack(spacing: 0) {
        // Hide sidebar in preview mode
        if state.showSidebar && state.editorMode != .preview {
          AnnotateSidebarView(state: state, useNewDesign: useNewDesign)
            .equatable()
            .frame(width: useNewDesign ? 250 : 240)
            .transition(.move(edge: .leading))

          Divider()
            .background(Color.white.opacity(0.1))
        }

        AnnotateCanvasView(state: state, eventRouter: eventRouter)
          .frame(maxWidth: .infinity, maxHeight: .infinity)
          .background(useNewDesign ? Color(nsColor: .textBackgroundColor) : Color.clear)
          .contentShape(Rectangle()) // Constrain hit-test area to frame bounds
          .clipped() // Prevent canvas content from overlapping toolbar/bottombar
      }

      Divider()
        .background(Color(nsColor: .separatorColor))

      AnnotateBottomBarView(state: state, eventRouter: eventRouter, useNewDesign: useNewDesign)
        .background(useNewDesign ? Color.editorChrome : Color.clear)
    }
    .preferredColorScheme(themeManager.systemAppearance)
    .ignoresSafeArea(.all, edges: .top) // Extend background behind title bar
    .animation(.easeInOut(duration: 0.14), value: state.showsQuickPropertiesBar)
    .modifier(AnnotateAppleTranslationHost(state: state))
  }
}
