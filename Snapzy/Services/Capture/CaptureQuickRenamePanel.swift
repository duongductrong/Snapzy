//
//  CaptureQuickRenamePanel.swift
//  Snapzy
//
//  After Capture "Quick Rename": a small name prompt centered on the active
//  screen, shown instead of the full Save panel when Ask Where to Save is on.
//  The name is preselected so typing replaces it; Return saves, Escape keeps
//  the generated name, "Choose Folder…" falls back to the Save panel.
//

import AppKit

enum CaptureQuickRenameResult: Equatable {
  /// Save under this base name (no extension) in the default folder.
  case save(baseName: String)
  /// Escape: save under the generated name, like Save would.
  case keepGeneratedName
  /// Open the full Save panel, prefilled with this base name.
  case chooseFolder(baseName: String)
}

@MainActor
final class CaptureQuickRenamePanel: NSObject, NSTextFieldDelegate {
  private let panel: QuickRenameWindow
  private let field = NSTextField()
  private let generatedBaseName: String
  private var continuation: CheckedContinuation<CaptureQuickRenameResult, Never>?

  /// Shows the prompt and returns once the user picks.
  static func present(for url: URL, type: CaptureType) async -> CaptureQuickRenameResult {
    let prompt = CaptureQuickRenamePanel(url: url, type: type)
    return await prompt.run()
  }

  private init(url: URL, type: CaptureType) {
    generatedBaseName = url.deletingPathExtension().lastPathComponent
    panel = QuickRenameWindow(
      contentRect: NSRect(x: 0, y: 0, width: 460, height: 120),
      styleMask: [.titled, .fullSizeContentView, .nonactivatingPanel],
      backing: .buffered,
      defer: false
    )
    super.init()
    configurePanel()
    buildContent(fileExtension: url.pathExtension, type: type)
  }

  nonisolated deinit {}

  private func run() async -> CaptureQuickRenameResult {
    await withCheckedContinuation { continuation in
      self.continuation = continuation
      centerOnActiveScreen()
      panel.makeKeyAndOrderFront(nil)
      panel.makeFirstResponder(field)
      field.currentEditor()?.selectAll(nil)
    }
  }

  // MARK: - Layout

  private func configurePanel() {
    panel.titleVisibility = .hidden
    panel.titlebarAppearsTransparent = true
    panel.isMovableByWindowBackground = true
    panel.level = .modalPanel
    panel.hidesOnDeactivate = false
    panel.isReleasedWhenClosed = false
    panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
    panel.standardWindowButton(.closeButton)?.isHidden = true
    panel.standardWindowButton(.miniaturizeButton)?.isHidden = true
    panel.standardWindowButton(.zoomButton)?.isHidden = true
    panel.onCancel = { [weak self] in self?.finish(.keepGeneratedName) }
  }

  private func buildContent(fileExtension: String, type: CaptureType) {
    let effect = NSVisualEffectView()
    effect.material = .hudWindow
    effect.blendingMode = .behindWindow
    effect.state = .active
    panel.contentView = effect

    let title = NSTextField(labelWithString: type == .screenshot
      ? L10n.AfterCapture.quickRenameTitleScreenshot
      : L10n.AfterCapture.quickRenameTitleRecording)
    title.font = .systemFont(ofSize: NSFont.smallSystemFontSize, weight: .semibold)
    title.textColor = .secondaryLabelColor

    field.stringValue = generatedBaseName
    field.font = .systemFont(ofSize: 15)
    field.bezelStyle = .roundedBezel
    field.focusRingType = .none
    field.lineBreakMode = .byTruncatingMiddle
    field.cell?.isScrollable = true
    field.delegate = self
    field.setContentHuggingPriority(.defaultLow, for: .horizontal)

    let extensionLabel = NSTextField(labelWithString: fileExtension.isEmpty ? "" : ".\(fileExtension)")
    extensionLabel.font = .systemFont(ofSize: 15)
    extensionLabel.textColor = .secondaryLabelColor
    extensionLabel.setContentHuggingPriority(.required, for: .horizontal)

    let nameRow = NSStackView(views: [field, extensionLabel])
    nameRow.orientation = .horizontal
    nameRow.spacing = 4

    let chooseFolder = NSButton(
      title: L10n.AfterCapture.quickRenameChooseFolder,
      target: self,
      action: #selector(chooseFolderPressed)
    )
    chooseFolder.bezelStyle = .rounded
    chooseFolder.controlSize = .small

    let hint = NSTextField(labelWithString: L10n.AfterCapture.quickRenameHint)
    hint.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
    hint.textColor = .tertiaryLabelColor

    let footer = NSStackView(views: [hint, NSView(), chooseFolder])
    footer.orientation = .horizontal

    let stack = NSStackView(views: [title, nameRow, footer])
    stack.orientation = .vertical
    stack.alignment = .leading
    stack.spacing = 8
    stack.translatesAutoresizingMaskIntoConstraints = false
    effect.addSubview(stack)

    NSLayoutConstraint.activate([
      stack.leadingAnchor.constraint(equalTo: effect.leadingAnchor, constant: 16),
      stack.trailingAnchor.constraint(equalTo: effect.trailingAnchor, constant: -16),
      stack.topAnchor.constraint(equalTo: effect.topAnchor, constant: 14),
      stack.bottomAnchor.constraint(equalTo: effect.bottomAnchor, constant: -14),
      nameRow.widthAnchor.constraint(equalTo: stack.widthAnchor),
      footer.widthAnchor.constraint(equalTo: stack.widthAnchor),
    ])
  }

  /// The screen under the pointer: where the capture just happened.
  private func centerOnActiveScreen() {
    let mouse = NSEvent.mouseLocation
    let screen = NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main
    guard let visible = screen?.visibleFrame else {
      panel.center()
      return
    }
    let size = panel.frame.size
    panel.setFrameOrigin(NSPoint(
      x: visible.midX - size.width / 2,
      y: visible.midY - size.height / 2
    ))
  }

  // MARK: - Actions

  func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
    switch selector {
    case #selector(NSResponder.insertNewline(_:)):
      finish(.save(baseName: typedBaseName))
      return true
    case #selector(NSResponder.cancelOperation(_:)):
      finish(.keepGeneratedName)
      return true
    default:
      return false
    }
  }

  @objc private func chooseFolderPressed() {
    finish(.chooseFolder(baseName: typedBaseName))
  }

  /// The typed name, or the generated one when left empty.
  private var typedBaseName: String {
    let trimmed = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
    return trimmed.isEmpty ? generatedBaseName : trimmed
  }

  private func finish(_ result: CaptureQuickRenameResult) {
    guard let continuation else { return }
    self.continuation = nil
    panel.orderOut(nil)
    continuation.resume(returning: result)
  }
}

/// Becomes key without activating Snapzy, so typing works right after the
/// capture whichever app is in front.
private final class QuickRenameWindow: NSPanel {
  var onCancel: (() -> Void)?

  override var canBecomeKey: Bool { true }
  override var canBecomeMain: Bool { false }

  override func cancelOperation(_ sender: Any?) {
    onCancel?()
  }
}
