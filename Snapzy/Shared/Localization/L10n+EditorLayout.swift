//
//  L10n+EditorLayout.swift
//  Snapzy
//

import Foundation

extension L10n {
  nonisolated enum EditorLayout {
    static let presets = string(
      "annotate.layout.presets",
      defaultValue: "Presets…",
      comment: "Annotation editor, Presets…"
    )
    static let removeBackground = string(
      "annotate.layout.remove-background",
      defaultValue: "Clear the background and keep the layout",
      comment: "Annotation editor, Clear the background and keep the layout"
    )
    static let resetStyle = string(
      "annotate.layout.reset-style",
      defaultValue: "Reset style",
      comment: "Annotation editor, Reset style"
    )
    static let images = string(
      "annotate.layout.images",
      defaultValue: "Images",
      comment: "Annotation editor, Images"
    )
    static let addImage = string(
      "annotate.layout.add-image",
      defaultValue: "Add an image from this Mac…",
      comment: "Annotation editor, Add an image from this Mac…"
    )
    static let plainColor = string(
      "annotate.layout.plain-color",
      defaultValue: "Plain color",
      comment: "Annotation editor, Plain color"
    )
    static let ratio = string(
      "annotate.layout.ratio",
      defaultValue: "Ratio",
      comment: "Annotation editor, Ratio"
    )
    static let more = string(
      "annotate.layout.more",
      defaultValue: "Show more",
      comment: "Annotation editor, Show more"
    )
    static let less = string(
      "annotate.layout.less",
      defaultValue: "Show less",
      comment: "Annotation editor, Show less"
    )
    static let all = string(
      "annotate.layout.all",
      defaultValue: "All",
      comment: "Annotation editor, All"
    )
    static let builtIn = string(
      "annotate.layout.built-in",
      defaultValue: "Built-in",
      comment: "Annotation editor, Built-in"
    )
    static let mine = string(
      "annotate.layout.mine",
      defaultValue: "Mine",
      comment: "Annotation editor, Mine"
    )
    static let newGradient = string(
      "annotate.layout.new-gradient",
      defaultValue: "New gradient",
      comment: "Annotation editor, New gradient"
    )
    static let addGradient = string(
      "annotate.layout.add-gradient",
      defaultValue: "Add gradient",
      comment: "Annotation editor, Add gradient"
    )
    static let from = string(
      "annotate.layout.from",
      defaultValue: "From",
      comment: "Annotation editor, From"
    )
    static let to = string(
      "annotate.layout.to",
      defaultValue: "To",
      comment: "Annotation editor, To"
    )
    static let angle = string(
      "annotate.layout.angle",
      defaultValue: "Angle",
      comment: "Annotation editor, Angle"
    )
    static let moreTools = string(
      "annotate.layout.more-tools",
      defaultValue: "More tools",
      comment: "Annotation editor, More tools"
    )
    static let ask = string(
      "annotate.layout.ask",
      defaultValue: "Ask AI…",
      comment: "Annotation editor, Ask AI…"
    )
    static let customize = string(
      "annotate.layout.customize",
      defaultValue: "Customize toolbar…",
      comment: "Annotation editor, Customize toolbar…"
    )
    static let customizeHint = string(
      "annotate.layout.customize-hint",
      defaultValue: "Choose and reorder your favorite tools. The rest stay in the More menu.",
      comment: "Annotation editor, Choose and reorder your favorite tools. The rest stay in the More menu."
    )
    static let showAll = string(
      "annotate.layout.show-all",
      defaultValue: "Show all 18 tools",
      comment: "Annotation editor, Show all 18 tools"
    )
    static let moveUp = string(
      "annotate.layout.move-up",
      defaultValue: "Move up",
      comment: "Annotation editor, Move up"
    )
    static let moveDown = string(
      "annotate.layout.move-down",
      defaultValue: "Move down",
      comment: "Annotation editor, Move down"
    )
    static let saveOptions = string(
      "annotate.layout.save-options",
      defaultValue: "Save options",
      comment: "Annotation editor, Save options"
    )
    static let saveAndClose = string(
      "annotate.layout.save-and-close",
      defaultValue: "Save & Close",
      comment: "Annotation editor, Save & Close"
    )
    static let path = string(
      "annotate.layout.path",
      defaultValue: "Path",
      comment: "Annotation editor, Path"
    )
    static let mode = string(
      "annotate.layout.mode",
      defaultValue: "Editor mode",
      comment: "Annotation editor, Editor mode"
    )
    static let moreActions = string(
      "annotate.layout.more-actions",
      defaultValue: "More actions",
      comment: "Annotation editor, More actions"
    )
  }
}
