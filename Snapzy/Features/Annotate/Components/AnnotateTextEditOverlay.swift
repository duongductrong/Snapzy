//
//  TextEditOverlay.swift
//  Snapzy
//
//  SwiftUI overlay for inline text annotation editing
//

import AppKit
import SwiftUI

/// Overlay for editing text annotations inline on the canvas.
///
/// Must be given the same frame as the drawing canvas: the editor maps image
/// points to the screen exactly like the canvas does, so text stays put when
/// editing starts and ends.
struct TextEditOverlay: View {
  @ObservedObject var state: AnnotateState
  let scale: CGFloat
  let canvasBounds: CGRect
  var interactionBridge: CanvasInteractionBridge?

  var body: some View {
    if let editingId = state.editingTextAnnotationId,
       let annotation = state.annotations.first(where: { $0.id == editingId }),
       case .text(let text) = annotation.type {
      InlineAnnotationTextEditor(
        editingId: editingId,
        text: text,
        textBox: annotation.bounds.standardized,
        properties: annotation.properties,
        scale: scale,
        canvasBounds: canvasBounds,
        onTextChange: { state.updateAnnotationText(id: editingId, text: $0) },
        onCommit: { commitEdit(id: editingId) },
        onCancel: cancelEdit,
        onUndo: { state.undo() },
        onRedo: { state.redo() },
        interactionBridge: interactionBridge
      )
    }
  }

  private func commitEdit(id: UUID) {
    if state.editingTextAnnotationId == id {
      state.commitTextEditing()
    }
  }

  private func cancelEdit() {
    // If it was a new annotation with empty text, delete it
    if let editingId = state.editingTextAnnotationId,
       let annotation = state.annotations.first(where: { $0.id == editingId }),
       case .text(let text) = annotation.type,
       text.isEmpty {
      state.annotations.removeAll { $0.id == editingId }
      state.selectedAnnotationId = nil
    }
    state.finishTextEditing()
  }
}

struct InlineAnnotationTextEditor: NSViewRepresentable {
  let editingId: UUID
  let text: String
  let textBox: CGRect
  let properties: AnnotationProperties
  let scale: CGFloat
  let canvasBounds: CGRect
  let onTextChange: (String) -> Void
  let onCommit: () -> Void
  let onCancel: () -> Void
  let onUndo: () -> Void
  let onRedo: () -> Void
  var interactionBridge: CanvasInteractionBridge?

  func makeCoordinator() -> Coordinator {
    Coordinator(onTextChange: onTextChange)
  }

  func makeNSView(context: Context) -> ImageSpaceEditorView {
    let hostView = ImageSpaceEditorView()
    let textView = hostView.textView
    textView.delegate = context.coordinator

    textView.drawsBackground = false
    textView.backgroundColor = .clear
    textView.isRichText = false
    textView.importsGraphics = false
    textView.allowsUndo = false
    textView.isEditable = true
    textView.isSelectable = true

    update(hostView, coordinator: context.coordinator)
    return hostView
  }

  func updateNSView(_ hostView: ImageSpaceEditorView, context: Context) {
    update(hostView, coordinator: context.coordinator)
  }

  private func update(_ hostView: ImageSpaceEditorView, coordinator: Coordinator) {
    let textView = hostView.textView
    coordinator.onTextChange = onTextChange
    textView.onCommit = onCommit
    textView.onCancel = onCancel
    textView.onUndo = onUndo
    textView.onRedo = onRedo
    textView.interactionBridge = interactionBridge
    interactionBridge?.textEditor = textView

    if textView.string != text {
      coordinator.isApplyingExternalText = true
      textView.string = text
      coordinator.isApplyingExternalText = false
    }
    let font = AnnotateTextLayout.font(size: properties.fontSize, fontName: properties.fontName)
    if textView.font != font {
      textView.font = font
    }
    let textColor = NSColor(properties.strokeColor)
    if textView.textColor != textColor {
      textView.textColor = textColor
    }

    hostView.updateLayout(
      textBox: textBox,
      textRect: AnnotateTextLayout.textRect(
        for: text,
        font: font,
        in: textBox,
        presentation: properties.textPresentation
      ),
      properties: properties,
      scale: scale,
      canvasBounds: canvasBounds
    )

    if coordinator.focusedEditingId != editingId {
      coordinator.focusedEditingId = editingId
      textView.requestInitialFocus()
    }

    // The annotation can grow or move while an IME composition is active.
    // Tell AppKit to ask for the caret rectangle again after this layout pass,
    // so its candidate window follows the current character rather than an
    // earlier position in the text.
    textView.refreshInputMethodPlacement()
  }

  static func dismantleNSView(_ hostView: ImageSpaceEditorView, coordinator: Coordinator) {
    let textView = hostView.textView
    if textView.interactionBridge?.textEditor === textView {
      textView.interactionBridge?.textEditor = nil
    }
    textView.interactionBridge = nil
    textView.onCommit = nil
    textView.onCancel = nil
    textView.onUndo = nil
    textView.onRedo = nil
    textView.delegate = nil
    textView.undoManager?.removeAllActions()
  }

  final class Coordinator: NSObject, NSTextViewDelegate {
    var onTextChange: (String) -> Void
    var isApplyingExternalText = false
    var focusedEditingId: UUID?

    init(onTextChange: @escaping (String) -> Void) {
      self.onTextChange = onTextChange
    }

    func textDidChange(_ notification: Notification) {
      guard !isApplyingExternalText,
            let textView = notification.object as? NSTextView else { return }
      onTextChange(textView.string)
    }

    func textViewDidChangeSelection(_ notification: Notification) {
      (notification.object as? UndoIsolatedTextView)?.refreshInputMethodPlacement()
    }

    func textDidEndEditing(_ notification: Notification) {
      guard let textView = notification.object as? UndoIsolatedTextView else { return }
      textView.onCommit?()
    }
  }

  /// Covers the canvas and uses image points as its coordinate system, so the
  /// text view inside lays out unscaled and is only zoomed when composited.
  /// Scaling the font instead changes its metrics, and with them the line breaks.
  final class ImageSpaceEditorView: NSView {
    let textView = UndoIsolatedTextView.make()
    private var textBox: CGRect = .zero
    private var properties: AnnotationProperties?
    private var scale: CGFloat = 1
    private var canvasBounds: CGRect = .zero

    init() {
      super.init(frame: .zero)
      addSubview(textView)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
      fatalError("init(coder:) has not been implemented")
    }

    func updateLayout(
      textBox: CGRect,
      textRect: CGRect,
      properties: AnnotationProperties,
      scale: CGFloat,
      canvasBounds: CGRect
    ) {
      self.textBox = textBox
      self.properties = properties
      self.scale = max(scale, 0.0001)
      self.canvasBounds = canvasBounds
      updateCoordinateSystem()

      textView.textOriginInSuperview = CGPoint(x: textRect.minX, y: textRect.maxY)
      let containerSize = CGSize(width: textRect.width, height: .greatestFiniteMagnitude)
      if textView.textContainer?.size != containerSize {
        textView.textContainer?.size = containerSize
      }
      // The box itself can be shorter or narrower than its text.
      let frame = textBox.union(textRect)
      if textView.frame != frame {
        textView.frame = frame
      }
      needsDisplay = true
    }

    override func setFrameSize(_ newSize: NSSize) {
      super.setFrameSize(newSize)
      updateCoordinateSystem()
    }

    /// Same transform as the drawing canvas: scale, then the canvas origin.
    private func updateCoordinateSystem() {
      let newBounds = CGRect(
        x: canvasBounds.minX,
        y: canvasBounds.minY,
        width: frame.width / scale,
        height: frame.height / scale
      )
      if bounds != newBounds, !newBounds.isEmpty {
        bounds = newBounds
      }
    }

    override func draw(_: NSRect) {
      guard let properties, let context = NSGraphicsContext.current?.cgContext else { return }
      AnnotationRenderer.drawTextBubble(in: textBox, properties: properties, context: context)
    }

    /// Only the text itself takes clicks; the rest belongs to the canvas below.
    override func hitTest(_ point: NSPoint) -> NSView? {
      let hit = super.hitTest(point)
      return hit === self ? nil : hit
    }
  }

  final class UndoIsolatedTextView: NSTextView {
    /// Top-left corner of the first line, in the superview's coordinates.
    var textOriginInSuperview: CGPoint = .zero {
      didSet {
        guard oldValue != textOriginInSuperview else { return }
        invalidateTextContainerOrigin()
        needsLayout = true
        needsDisplay = true
      }
    }

    static func make() -> UndoIsolatedTextView {
      let textView = UndoIsolatedTextView(usingTextLayoutManager: true)
      textView.isHorizontallyResizable = false
      textView.isVerticallyResizable = false
      textView.autoresizingMask = []
      textView.textContainerInset = .zero
      if let layoutManager = textView.textLayoutManager, let container = textView.textContainer {
        container.widthTracksTextView = false
        container.heightTracksTextView = false
        AnnotateTextTypesetter.configure(layoutManager: layoutManager, container: container)
      }
      return textView
    }

    /// AppKit rounds the view's frame to device pixels. Measuring from the
    /// superview cancels that, so the text does not move by the rounding error.
    override var textContainerOrigin: NSPoint {
      guard let superview else { return super.textContainerOrigin }
      return convert(textOriginInSuperview, from: superview)
    }

    var onCommit: (() -> Void)?
    var onCancel: (() -> Void)?
    var onUndo: (() -> Void)?
    var onRedo: (() -> Void)?
    weak var interactionBridge: CanvasInteractionBridge?
    private var wantsInitialFocus = false
    private var hasPendingInputMethodPlacementRefresh = false

    override var undoManager: UndoManager? { nil }
    override var acceptsFirstResponder: Bool { true }

    override func didChangeText() {
      super.didChangeText()
      refreshInputMethodPlacement()
    }

    /// Inline annotation text changes its frame as the user types. Input
    /// methods cache character coordinates, so refresh them on the next run
    /// loop after AppKit has applied the new frame and layout.
    func refreshInputMethodPlacement() {
      guard !hasPendingInputMethodPlacementRefresh else { return }
      hasPendingInputMethodPlacementRefresh = true

      DispatchQueue.main.async { [weak self] in
        guard let self else { return }
        self.hasPendingInputMethodPlacementRefresh = false
        // Never touch `layoutManager` here: it switches the view to TextKit 1,
        // whose line metrics differ from the canvas.
        if let textLayoutManager = self.textLayoutManager {
          textLayoutManager.ensureLayout(for: textLayoutManager.documentRange)
        }
        self.inputContext?.invalidateCharacterCoordinates()
      }
    }

    func requestInitialFocus() {
      wantsInitialFocus = true
      focusWhenReady(attempt: 0)
    }

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      if wantsInitialFocus {
        focusWhenReady(attempt: 0)
      }
    }

    private func focusWhenReady(attempt: Int) {
      let delay = attempt == 0 ? 0 : 0.01
      DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
        guard let self, self.wantsInitialFocus else { return }

        if let window = self.window {
          if !window.isKeyWindow {
            window.makeKey()
          }
          window.makeFirstResponder(self)
          if window.firstResponder === self {
            let endLocation = (self.string as NSString).length
            self.setSelectedRange(NSRange(location: endLocation, length: 0))
            self.wantsInitialFocus = false
            return
          }
        }

        if attempt < 8 {
          self.focusWhenReady(attempt: attempt + 1)
        }
      }
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
      guard event.type == .keyDown else {
        return super.performKeyEquivalent(with: event)
      }

      let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
      if event.keyCode == 6 && flags == .command {
        onUndo?()
        return true
      }
      if event.keyCode == 6 && flags == [.command, .shift] {
        onRedo?()
        return true
      }

      return super.performKeyEquivalent(with: event)
    }

    override func keyDown(with event: NSEvent) {
      let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
      if (event.keyCode == 36 || event.keyCode == 76), flags == .command {
        onCommit?()
        return
      }
      if event.keyCode == 53 {
        onCancel?()
        return
      }
      super.keyDown(with: event)
    }
  }
}
