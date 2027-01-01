//
//  L10n+CaptureRename.swift
//  Snapzy
//
//  Localized strings for renaming a capture file from History, Quick Access
//  and the Video Editor.
//

import Foundation

extension L10n {
  enum CaptureRename {
    nonisolated static let menuItem = L10n.string(
      "common.rename-ellipsis",
      defaultValue: "Rename…",
      comment: "Context menu item that opens a dialog to rename a capture file"
    )

    nonisolated static let title = L10n.string(
      "common.rename-capture-title",
      defaultValue: "Rename File",
      comment: "Title of the dialog that renames a capture file"
    )

    nonisolated static func message(_ fileName: String) -> String {
      L10n.format(
        "common.rename-capture-message",
        defaultValue: "Enter a new name for “%@”. The file extension stays the same.",
        comment: "Rename dialog prompt. %@ is the current file name, including its extension.",
        fileName
      )
    }

    nonisolated static let confirm = L10n.string(
      "common.rename-confirm",
      defaultValue: "Rename",
      comment: "Confirm button of the rename capture dialog"
    )

    nonisolated static let errorEmpty = L10n.string(
      "common.rename-error-empty",
      defaultValue: "Enter a name for the file.",
      comment: "Rename error when the new name is empty"
    )

    nonisolated static let errorInvalid = L10n.string(
      "common.rename-error-invalid",
      defaultValue: "File names can’t start with “.” or contain “/” or “:”.",
      comment: "Rename error when the new name has characters macOS file names do not allow"
    )

    nonisolated static let errorTooLong = L10n.string(
      "common.rename-error-too-long",
      defaultValue: "That name is too long.",
      comment: "Rename error when the new file name exceeds the file system limit"
    )

    nonisolated static let errorExists = L10n.string(
      "common.rename-error-exists",
      defaultValue: "A file with that name already exists in this folder.",
      comment: "Rename error when another file already uses the new name"
    )

    nonisolated static let errorMissing = L10n.string(
      "common.rename-error-missing",
      defaultValue: "The file can’t be found. It may have been moved or deleted.",
      comment: "Rename error when the capture file no longer exists on disk"
    )

    nonisolated static let errorOpenInEditor = L10n.string(
      "common.rename-error-open-in-editor",
      defaultValue: "Close the editor for this file, then try renaming it again.",
      comment: "Rename error when the file is open in Annotate or the Video Editor"
    )

    nonisolated static let errorBusy = L10n.string(
      "common.rename-error-busy",
      defaultValue: "Wait until Snapzy finishes processing this file, then try again.",
      comment: "Rename error while a conversion or optimization is still running on the file"
    )

    nonisolated static let errorFailed = L10n.string(
      "common.rename-error-failed",
      defaultValue: "Snapzy couldn’t rename the file.",
      comment: "Rename error for an unexpected file system failure"
    )

    nonisolated static func renamedToast(_ fileName: String) -> String {
      L10n.format(
        "common.renamed-toast",
        defaultValue: "Renamed to “%@”",
        comment: "Toast shown after a capture file was renamed. %@ is the new file name.",
        fileName
      )
    }
  }
}
