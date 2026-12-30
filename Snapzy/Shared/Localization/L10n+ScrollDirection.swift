//
//  L10n+ScrollDirection.swift
//  Snapzy
//

import Foundation

extension L10n {
  nonisolated enum ScrollDirection {
    static let automatic = string(
      "scrolling-capture.direction.automatic",
      defaultValue: "Auto",
      comment: "Detect the direction of a scrolling capture automatically"
    )
    static let hint = string(
      "scrolling-capture.direction.hint",
      defaultValue: "Scroll down or right once to set the direction. Auto Scroll starts down by default.",
      comment: "How to let Snapzy choose the scroll direction"
    )
    static let instruction = string(
      "scrolling-capture.direction.instruction",
      defaultValue: "Scroll down or right",
      comment: "Direction guidance before a manual scroll has been verified"
    )
  }
}
