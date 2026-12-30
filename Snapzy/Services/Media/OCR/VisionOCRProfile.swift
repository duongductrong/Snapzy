//
//  VisionOCRProfile.swift
//  Snapzy
//
//  Language-aware Vision OCR profiles tuned for screenshot text.
//

import Foundation
import Vision

struct VisionOCRProfile {
  let id: String
  let recognitionLanguages: [String]
  let customWords: [String]
  let usesLanguageCorrection: Bool
  let automaticallyDetectsLanguage: Bool
  let minimumTextHeight: Float?
  let minimumAcceptableConfidence: Float
  let prefersCJKContent: Bool

  static func resolve(for request: OCRRequest, systemLanguages: [String] = []) -> VisionOCRProfile {
    if request.contentType == .code {
      return .code
    }

    switch AppLanguageManager.normalizedLanguageIdentifier(from: request.preferredLanguageIdentifier) {
    case "vi":
      return .vietnameseInterface
    case "es":
      return .spanishInterface
    case "ru":
      return .russianInterface
    case "fr":
      return .frenchInterface
    case "de":
      return .germanInterface
    case "ja":
      return .japaneseInterface
    case "ko":
      return .koreanInterface
    case "zh-Hans":
      return .simplifiedChineseInterface
    case "zh-Hant":
      return .traditionalChineseInterface
    case "en":
      return automaticInterface(systemLanguages: systemLanguages)
    default:
      return request.contentType == .denseDocument ? .denseDocument : .defaultInterface
    }
  }

  static func recoveryProfiles(for request: OCRRequest, primary primaryProfile: VisionOCRProfile) -> [VisionOCRProfile] {
    switch primaryProfile.id {
    case englishInterface.id,
         vietnameseInterface.id,
         spanishInterface.id,
         russianInterface.id,
         frenchInterface.id,
         germanInterface.id:
      return [defaultInterface, autoRecovery, cjkRecovery]
    case japaneseInterface.id, koreanInterface.id, simplifiedChineseInterface.id, traditionalChineseInterface.id:
      return [cjkRecovery, autoRecovery]
    case code.id:
      return [defaultInterface, autoRecovery]
    case defaultInterface.id:
      return [cjkRecovery, autoRecovery]
    default:
      if request.contentType == .denseDocument {
        return [cjkRecovery, autoRecovery]
      }
      return []
    }
  }

  static func enhancedRecoveryProfiles(for request: OCRRequest, primary primaryProfile: VisionOCRProfile) -> [VisionOCRProfile] {
    guard request.contentType != .code else { return [] }

    switch primaryProfile.id {
    case japaneseInterface.id, koreanInterface.id, simplifiedChineseInterface.id, traditionalChineseInterface.id:
      return [cjkRecovery, autoRecovery, defaultInterface]
    case denseDocument.id:
      return [autoRecovery, cjkRecovery, defaultInterface]
    case englishInterface.id,
         vietnameseInterface.id,
         spanishInterface.id,
         russianInterface.id,
         frenchInterface.id,
         germanInterface.id:
      return [defaultInterface, autoRecovery, cjkRecovery]
    default:
      return [cjkRecovery, autoRecovery]
    }
  }

  /// Sendable copy of the request settings, for running Vision off the main actor.
  var recognitionConfiguration: VisionRecognitionConfiguration {
    VisionRecognitionConfiguration(
      usesLanguageCorrection: usesLanguageCorrection,
      recognitionLanguages: recognitionLanguages,
      customWords: customWords,
      minimumTextHeight: minimumTextHeight,
      automaticallyDetectsLanguage: automaticallyDetectsLanguage
    )
  }

  func configure(_ request: VNRecognizeTextRequest) {
    request.recognitionLevel = .accurate
    request.usesLanguageCorrection = usesLanguageCorrection
    if !recognitionLanguages.isEmpty {
      request.recognitionLanguages = recognitionLanguages
    }
    if !customWords.isEmpty {
      request.customWords = customWords
    }
    if let minimumTextHeight {
      request.minimumTextHeight = minimumTextHeight
    }
    if #available(macOS 13.0, *) {
      request.automaticallyDetectsLanguage = automaticallyDetectsLanguage
    }
  }
}

private extension VisionOCRProfile {
  static let sharedProductWords = [
    "Snapzy",
    "OCR",
    "Quick Access",
    "Annotate",
    "Preferences",
    "Export",
    "Shortcut",
    "Screenshot"
  ]

  static let defaultInterface = automaticInterface(systemLanguages: [])

  static func automaticInterface(systemLanguages: [String]) -> VisionOCRProfile {
    var hints: [String] = []
    for identifier in systemLanguages {
      let language = Locale.Language(identifier: identifier)
      let hint: String
      switch language.languageCode?.identifier {
      case "zh": hint = language.script?.identifier == "Hant" ? "zh-Hant" : "zh-Hans"
      case "ja": hint = "ja-JP"
      case "ko": hint = "ko-KR"
      default: continue
      }
      if !hints.contains(hint) { hints.append(hint) }
    }

    // Keep automatic detection and English first. Forcing Chinese or Japanese
    // first can turn Hangul into unrelated characters on mixed screenshots.
    return VisionOCRProfile(
      id: "default-interface",
      recognitionLanguages: hints.isEmpty ? [] : ["en-US"] + hints,
      customWords: sharedProductWords,
      usesLanguageCorrection: true,
      automaticallyDetectsLanguage: true,
      minimumTextHeight: 0.008,
      minimumAcceptableConfidence: 0.58,
      prefersCJKContent: false
    )
  }

  static let englishInterface = VisionOCRProfile(
    id: "english-interface",
    recognitionLanguages: ["en-US"],
    customWords: sharedProductWords,
    usesLanguageCorrection: true,
    automaticallyDetectsLanguage: false,
    minimumTextHeight: 0.008,
    minimumAcceptableConfidence: 0.62,
    prefersCJKContent: false
  )

  static let vietnameseInterface = VisionOCRProfile(
    id: "vietnamese-interface",
    recognitionLanguages: ["vi-VT", "en-US"],
    customWords: sharedProductWords + [
      "Tài sản",
      "Cài đặt",
      "Sao chép",
      "Ghi chú",
      "Hướng dẫn",
      "Nội bộ",
      "Chỉnh sửa",
      "Thủ công",
      "Màn hình",
      "Phím tắt",
      "Văn bản",
      "Trích xuất",
      "Chính xác"
    ],
    usesLanguageCorrection: true,
    automaticallyDetectsLanguage: false,
    minimumTextHeight: 0.006,
    minimumAcceptableConfidence: 0.50,
    prefersCJKContent: false
  )

  static let spanishInterface = VisionOCRProfile(
    id: "spanish-interface",
    recognitionLanguages: ["es-ES", "en-US"],
    customWords: sharedProductWords + ["captura", "rápido", "fiable", "párrafos", "documentación"],
    usesLanguageCorrection: true,
    automaticallyDetectsLanguage: false,
    minimumTextHeight: 0.006,
    minimumAcceptableConfidence: 0.52,
    prefersCJKContent: false
  )

  static let russianInterface = VisionOCRProfile(
    id: "russian-interface",
    recognitionLanguages: ["ru-RU", "en-US"],
    customWords: sharedProductWords + ["скриншот", "заметки", "заголовки", "настройки", "документация"],
    usesLanguageCorrection: true,
    automaticallyDetectsLanguage: false,
    minimumTextHeight: 0.006,
    minimumAcceptableConfidence: 0.52,
    prefersCJKContent: false
  )

  static let frenchInterface = VisionOCRProfile(
    id: "french-interface",
    recognitionLanguages: ["fr-FR", "en-US"],
    customWords: sharedProductWords + ["captures", "écran", "préférences", "raccourcis", "documentation"],
    usesLanguageCorrection: true,
    automaticallyDetectsLanguage: false,
    minimumTextHeight: 0.006,
    minimumAcceptableConfidence: 0.52,
    prefersCJKContent: false
  )

  static let germanInterface = VisionOCRProfile(
    id: "german-interface",
    recognitionLanguages: ["de-DE", "en-US"],
    customWords: sharedProductWords + ["Bildschirmfoto", "Einstellungen", "Überschriften", "Dokumentation", "zuverlässig"],
    usesLanguageCorrection: true,
    automaticallyDetectsLanguage: false,
    minimumTextHeight: 0.006,
    minimumAcceptableConfidence: 0.52,
    prefersCJKContent: false
  )

  static let japaneseInterface = VisionOCRProfile(
    id: "japanese-interface",
    recognitionLanguages: ["ja-JP", "en-US"],
    customWords: sharedProductWords + ["設定", "ショートカット", "書き出し", "画面", "選択"],
    usesLanguageCorrection: true,
    automaticallyDetectsLanguage: false,
    minimumTextHeight: 0.006,
    minimumAcceptableConfidence: 0.55,
    prefersCJKContent: true
  )

  static let koreanInterface = VisionOCRProfile(
    id: "korean-interface",
    recognitionLanguages: ["ko-KR", "en-US"],
    customWords: sharedProductWords + ["환경설정", "단축키", "내보내기", "화면", "선택"],
    usesLanguageCorrection: true,
    automaticallyDetectsLanguage: false,
    minimumTextHeight: 0.006,
    minimumAcceptableConfidence: 0.55,
    prefersCJKContent: true
  )

  static let simplifiedChineseInterface = VisionOCRProfile(
    id: "simplified-chinese-interface",
    recognitionLanguages: ["zh-Hans", "en-US"],
    customWords: sharedProductWords + ["偏好设置", "快捷键", "导出", "屏幕", "选区"],
    usesLanguageCorrection: true,
    automaticallyDetectsLanguage: false,
    minimumTextHeight: 0.006,
    minimumAcceptableConfidence: 0.55,
    prefersCJKContent: true
  )

  static let traditionalChineseInterface = VisionOCRProfile(
    id: "traditional-chinese-interface",
    recognitionLanguages: ["zh-Hant", "en-US"],
    customWords: sharedProductWords + ["偏好設定", "快捷鍵", "匯出", "螢幕", "選取"],
    usesLanguageCorrection: true,
    automaticallyDetectsLanguage: false,
    minimumTextHeight: 0.006,
    minimumAcceptableConfidence: 0.55,
    prefersCJKContent: true
  )

  static let denseDocument = VisionOCRProfile(
    id: "dense-document",
    recognitionLanguages: [],
    customWords: sharedProductWords,
    usesLanguageCorrection: true,
    automaticallyDetectsLanguage: true,
    minimumTextHeight: 0.005,
    minimumAcceptableConfidence: 0.52,
    prefersCJKContent: false
  )

  static let cjkRecovery = VisionOCRProfile(
    id: "cjk-recovery",
    recognitionLanguages: ["zh-Hans", "zh-Hant", "ja-JP", "ko-KR", "en-US"],
    customWords: sharedProductWords + [
      "偏好设置",
      "偏好設定",
      "快捷键",
      "快捷鍵",
      "导出",
      "匯出",
      "設定",
      "環境設定",
      "환경설정"
    ],
    usesLanguageCorrection: true,
    automaticallyDetectsLanguage: false,
    minimumTextHeight: 0.004,
    minimumAcceptableConfidence: 0.42,
    prefersCJKContent: true
  )

  static let autoRecovery = VisionOCRProfile(
    id: "auto-recovery",
    recognitionLanguages: [],
    customWords: sharedProductWords + [
      "偏好设置",
      "偏好設定",
      "快捷键",
      "快捷鍵",
      "复制",
      "貼上",
      "粘贴",
      "設定",
      "환경설정"
    ],
    usesLanguageCorrection: true,
    automaticallyDetectsLanguage: true,
    minimumTextHeight: 0.004,
    minimumAcceptableConfidence: 0.38,
    prefersCJKContent: false
  )

  static let code = VisionOCRProfile(
    id: "code",
    recognitionLanguages: ["en-US"],
    customWords: [
      "Snapzy",
      "OCRService",
      "QuickAccessSound",
      "captureOCR",
      "CGImage",
      "NSImage"
    ],
    usesLanguageCorrection: false,
    automaticallyDetectsLanguage: false,
    minimumTextHeight: 0.01,
    minimumAcceptableConfidence: 0.42,
    prefersCJKContent: false
  )
}
