//
//  PreferencesAfterCaptureSaveConflict.swift
//  Snapzy
//
//  After Capture Save vs "Ask where to save" (#822): turning one on while the
//  other is on asks first; confirming turns the other off.
//

import Foundation

/// Save and Ask where to save can't both be on for one capture type.
enum AfterCaptureSaveConflict {
  case turnOnAsk(CaptureType)
  case turnOnSave(CaptureType)

  var title: String {
    switch self {
    case .turnOnAsk(let type): L10n.AfterCapture.turnOffSaveTitle(type.displayName)
    case .turnOnSave(let type): L10n.AfterCapture.turnOffAskTitle(type.displayName)
    }
  }

  var message: String {
    switch self {
    case .turnOnAsk: L10n.AfterCapture.turnOnAskMessage
    case .turnOnSave: L10n.AfterCapture.turnOnSaveMessage
    }
  }

  var confirmTitle: String {
    switch self {
    case .turnOnAsk: L10n.AfterCapture.turnOnAskConfirm
    case .turnOnSave: L10n.AfterCapture.turnOnSaveConfirm
    }
  }
}
