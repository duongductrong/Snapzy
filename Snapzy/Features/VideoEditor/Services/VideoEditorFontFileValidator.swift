//
//  VideoEditorFontFileValidator.swift
//  Snapzy
//
//  Content checks run on font bytes in memory BEFORE they are written to disk or
//  registered with CoreText: container magic bytes, a CoreText dry-run parse, a face
//  count cap, and (for catalog downloads) proof that the license is SIL OFL 1.1.
//

import CoreText
import Foundation

nonisolated enum VideoEditorFontFileValidator {
  enum ValidationError: LocalizedError, Equatable {
    case unsupportedContainer(fileName: String)
    case extensionMismatch(fileName: String)
    case unparsable(fileName: String)
    case tooManyFaces(fileName: String, count: Int)
    case licenseNotOFL(fileName: String)

    var errorDescription: String? {
      switch self {
      case .unsupportedContainer(let name):
        "\(name) is not a TrueType, OpenType, or TrueType Collection font."
      case .extensionMismatch(let name):
        "\(name) has a file extension that does not match its font format."
      case .unparsable(let name):
        "CoreText could not read any font face from \(name)."
      case .tooManyFaces(let name, let count):
        "\(name) contains \(count) font faces, more than the \(maxFaceCount) allowed."
      case .licenseNotOFL(let name):
        "\(name) is not the SIL Open Font License 1.1."
      }
    }
  }

  /// A `.ttc` with more faces than this is rejected (real collections ship far fewer).
  static let maxFaceCount = 64

  private static let trueType: [UInt8] = [0x00, 0x01, 0x00, 0x00]
  private static let openTypeCFF = Array("OTTO".utf8)
  private static let appleTrueType = Array("true".utf8)
  private static let collection = Array("ttcf".utf8)

  /// Validates font bytes: allowed container, extension consistent with it, and a CoreText
  /// parse that yields `1 ... maxFaceCount` faces. Never touches disk or the font registry.
  static func validateFont(_ data: Data, fileName: String) throws {
    let magic = Array(data.prefix(4))
    let ext = (fileName as NSString).pathExtension.lowercased()
    let isCollection = magic == collection
    guard isCollection || magic == trueType || magic == openTypeCFF || magic == appleTrueType else {
      throw ValidationError.unsupportedContainer(fileName: fileName)
    }
    let extensionMatches = isCollection ? ext == "ttc" : (ext == "ttf" || ext == "otf")
    guard extensionMatches else { throw ValidationError.extensionMismatch(fileName: fileName) }

    guard let descriptors = CTFontManagerCreateFontDescriptorsFromData(data as CFData) as? [CTFontDescriptor],
          !descriptors.isEmpty
    else {
      throw ValidationError.unparsable(fileName: fileName)
    }
    guard descriptors.count <= maxFaceCount else {
      throw ValidationError.tooManyFaces(fileName: fileName, count: descriptors.count)
    }
  }

  /// True when the text is the SIL Open Font License, Version 1.1.
  static func isOFL11License(_ data: Data) -> Bool {
    guard let text = String(data: data, encoding: .utf8)?.lowercased() else { return false }
    let compact = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    return compact.contains("sil open font license") && compact.contains("version 1.1")
  }

  static func validateOFLLicense(_ data: Data, fileName: String) throws {
    guard isOFL11License(data) else { throw ValidationError.licenseNotOFL(fileName: fileName) }
  }
}
