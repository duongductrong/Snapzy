//
//  AnnotateTextTypesetter.swift
//  Snapzy
//
//  Single text layout behind measuring, drawing and editing text annotations
//

import AppKit

/// Lays out annotation text in image points.
///
/// The canvas, the exporter and the inline editor must break lines and place
/// baselines identically, or text jumps when editing starts and ends. String
/// drawing, `NSLayoutManager` and `NSTextLayoutManager` all disagree by a few
/// points per line, so everything goes through TextKit 2 with these settings;
/// zoom is always applied outside of the layout because system font metrics do
/// not scale linearly with size.
nonisolated struct AnnotateTextTypesetter {
  private let contentStorage = NSTextContentStorage()
  private let layoutManager = NSTextLayoutManager()

  /// - Parameter width: Wrapping width, or `nil` to break only at newlines.
  init(text: String, font: NSFont, color: NSColor = .black, width: CGFloat?) {
    let container = NSTextContainer(
      size: CGSize(width: width ?? CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
    )
    Self.configure(layoutManager: layoutManager, container: container)
    layoutManager.textContainer = container
    contentStorage.addTextLayoutManager(layoutManager)
    contentStorage.attributedString = NSAttributedString(
      string: text,
      attributes: [.font: font, .foregroundColor: color]
    )
    layoutManager.ensureLayout(for: layoutManager.documentRange)
  }

  /// Settings shared with the inline editor's own text view.
  static func configure(layoutManager: NSTextLayoutManager, container: NSTextContainer) {
    layoutManager.usesFontLeading = false
    container.lineFragmentPadding = 0
    container.lineBreakMode = .byWordWrapping
  }

  var size: CGSize {
    layoutManager.usageBoundsForTextContainer.size
  }

  /// Draws with the first line's top-left corner at `topLeft`, in a y-up context.
  func draw(topLeft: CGPoint, in context: CGContext) {
    context.saveGState()
    context.translateBy(x: topLeft.x, y: topLeft.y)
    context.scaleBy(x: 1, y: -1)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
    layoutManager.enumerateTextLayoutFragments(from: nil, options: [.ensuresLayout]) { fragment in
      fragment.draw(at: fragment.layoutFragmentFrame.origin, in: context)
      return true
    }
    NSGraphicsContext.restoreGraphicsState()
    context.restoreGState()
  }
}
