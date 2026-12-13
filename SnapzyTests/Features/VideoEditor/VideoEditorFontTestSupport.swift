//
//  VideoEditorFontTestSupport.swift
//  SnapzyTests
//
//  Shared fixtures for Video Editor font tests: a recording URLProtocol that serves
//  scripted responses (or redirects) instead of the network, and real system font bytes.
//

import Foundation
@testable import Snapzy
import XCTest

final class MockOFLFontURLProtocol: URLProtocol {
  /// Response and body chunks for a request.
  nonisolated(unsafe) static var responder: ((URLRequest) throws -> (HTTPURLResponse, [Data]))?
  /// When it returns a URL, the request is answered with a 302 redirect to it.
  nonisolated(unsafe) static var redirector: ((URLRequest) -> URL?)?
  private static let lock = NSLock()
  private nonisolated(unsafe) static var recordedURLsStorage: [URL] = []

  static func reset() {
    lock.lock()
    responder = nil
    redirector = nil
    recordedURLsStorage = []
    lock.unlock()
  }

  static var recordedURLs: [URL] {
    lock.lock()
    defer { lock.unlock() }
    return recordedURLsStorage
  }

  static func sessionConfiguration() -> URLSessionConfiguration {
    let config = VideoEditorOFLFontInstaller.defaultSessionConfiguration()
    config.protocolClasses = [MockOFLFontURLProtocol.self]
    return config
  }

  override class func canInit(with _: URLRequest) -> Bool {
    true
  }

  override class func canonicalRequest(for request: URLRequest) -> URLRequest {
    request
  }

  override func startLoading() {
    guard let url = request.url else {
      client?.urlProtocol(self, didFailWithError: URLError(.badURL))
      return
    }
    Self.lock.lock()
    Self.recordedURLsStorage.append(url)
    Self.lock.unlock()

    if let target = Self.redirector?(request),
       let redirect = HTTPURLResponse(
         url: url,
         statusCode: 302,
         httpVersion: "HTTP/1.1",
         headerFields: ["Location": target.absoluteString]
       ) {
      client?.urlProtocol(self, wasRedirectedTo: URLRequest(url: target), redirectResponse: redirect)
      client?.urlProtocolDidFinishLoading(self)
      return
    }
    guard let handler = Self.responder else {
      client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
      return
    }
    do {
      let (response, chunks) = try handler(request)
      client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
      for chunk in chunks {
        client?.urlProtocol(self, didLoad: chunk)
      }
      client?.urlProtocolDidFinishLoading(self)
    } catch {
      client?.urlProtocol(self, didFailWithError: error)
    }
  }

  override func stopLoading() {}

  /// Serves `body(url)` with HTTP 200 and a matching `Content-Length`.
  static func serve(_ body: @escaping (URL) -> Data) {
    responder = { request in
      let url = try XCTUnwrap(request.url)
      let data = body(url)
      let response = try XCTUnwrap(HTTPURLResponse(
        url: url,
        statusCode: 200,
        httpVersion: "HTTP/1.1",
        headerFields: ["Content-Length": "\(data.count)"]
      ))
      return (response, [data])
    }
  }
}

enum VideoEditorFontFixtures {
  static let oflLicenseText = """
  Copyright 2026 Test Foundry Project Authors
  This Font Software is licensed under the SIL Open Font License, Version 1.1.
  """

  /// Bytes of a small TrueType font that ships with macOS.
  static func systemTrueTypeData() throws -> Data {
    let candidates = [
      "/System/Library/Fonts/Keyboard.ttf",
      "/System/Library/Fonts/Monaco.ttf",
      "/System/Library/Fonts/Geneva.ttf",
      "/System/Library/Fonts/Apple Braille.ttf",
    ]
    let url = try XCTUnwrap(
      candidates.map(URL.init(fileURLWithPath:)).first { FileManager.default.fileExists(atPath: $0.path) }
    )
    return try Data(contentsOf: url)
  }

  /// A one-file catalog family whose digests match `fontData` and `licenseData`.
  static func family(id: String, fontData: Data, licenseData: Data) -> VideoEditorCatalogFontFamily {
    VideoEditorCatalogFontFamily(
      id: id,
      displayName: "Test OFL Family",
      categoryLabel: "Sans",
      files: [
        VideoEditorCatalogFontAsset(
          relativePath: "testfamily/TestFamily-Regular.ttf",
          fileName: "TestFamily-Regular.ttf",
          sha256: VideoEditorFontManager.sha256Hex(of: fontData)
        ),
      ],
      licenseAsset: VideoEditorCatalogFontAsset(
        relativePath: "testfamily/OFL.txt",
        fileName: "OFL.txt",
        sha256: VideoEditorFontManager.sha256Hex(of: licenseData)
      )
    )
  }
}
