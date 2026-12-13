//
//  VideoEditorBoundedFontDataDelegate.swift
//  Snapzy
//
//  URLSession delegate for OFL catalog downloads: byte ceiling on `Content-Length` and
//  mid-stream, HTTP status check, and refusal of all HTTP redirects.
//

import Foundation

/// Bounded HTTP fetcher: enforces the byte ceiling on `Content-Length` and mid-stream, and refuses
/// all HTTP redirects (pinned `raw.githubusercontent.com` blobs must answer directly with HTTP 200).
final nonisolated class BoundedFontDataDelegate: NSObject, URLSessionDataDelegate, @unchecked Sendable {
  nonisolated deinit {}

  private let lock = NSLock()
  private let maxBytes: Int
  private var buffer = Data()
  private var terminalError: Error?
  private var continuation: CheckedContinuation<Data, Error>?

  nonisolated init(maxBytes: Int, continuation: CheckedContinuation<Data, Error>) {
    self.maxBytes = maxBytes
    self.continuation = continuation
    super.init()
  }

  /// Keeps the first failure: a refused redirect must not be overwritten by the 3xx status that follows.
  private func fail(_ error: Error) {
    lock.lock()
    if terminalError == nil { terminalError = error }
    lock.unlock()
  }

  func urlSession(
    _: URLSession,
    task _: URLSessionTask,
    willPerformHTTPRedirection _: HTTPURLResponse,
    newRequest request: URLRequest,
    completionHandler: @escaping (URLRequest?) -> Void
  ) {
    let target = request.url?.host ?? request.url?.absoluteString ?? ""
    fail(VideoEditorFontDownloadError.redirectRefused(target))
    completionHandler(nil)
  }

  func urlSession(
    _: URLSession,
    dataTask _: URLSessionDataTask,
    didReceive response: URLResponse,
    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
  ) {
    guard let http = response as? HTTPURLResponse else {
      fail(VideoEditorFontDownloadError.httpStatus(0))
      completionHandler(.cancel)
      return
    }
    guard (200 ... 299).contains(http.statusCode) else {
      fail(VideoEditorFontDownloadError.httpStatus(http.statusCode))
      completionHandler(.cancel)
      return
    }
    if response.expectedContentLength > Int64(maxBytes) {
      fail(VideoEditorFontDownloadError.fileTooLarge(maxBytes: maxBytes))
      completionHandler(.cancel)
      return
    }
    if response.expectedContentLength > 0 {
      lock.lock()
      buffer.reserveCapacity(Int(min(response.expectedContentLength, Int64(maxBytes))))
      lock.unlock()
    }
    completionHandler(.allow)
  }

  func urlSession(_: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
    lock.lock()
    if terminalError != nil {
      lock.unlock()
      return
    }
    if buffer.count + data.count > maxBytes {
      terminalError = VideoEditorFontDownloadError.fileTooLarge(maxBytes: maxBytes)
      lock.unlock()
      dataTask.cancel()
      return
    }
    buffer.append(data)
    lock.unlock()
  }

  func urlSession(_: URLSession, task _: URLSessionTask, didCompleteWithError error: Error?) {
    lock.lock()
    let cont = continuation
    continuation = nil
    let savedError = terminalError
    let resultData = buffer
    lock.unlock()

    guard let cont else { return }
    if let savedError {
      cont.resume(throwing: savedError)
    } else if let error {
      cont.resume(throwing: error)
    } else {
      cont.resume(returning: resultData)
    }
  }
}
