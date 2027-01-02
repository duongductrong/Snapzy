import Foundation

/// Coordinates managed image writes/pins with destructive cache cleanup.
/// All admissions run on main so a cache sweep cannot use a stale protection snapshot.
@MainActor
final class CaptureFileLifetime {
  static let shared = CaptureFileLifetime()

  private var writes = 0
  private var references: [URL: Int] = [:]
  private var pendingDeletions: [URL: () -> Void] = [:]
  private var clearingCache = false

  nonisolated deinit {}

  func beginWrite() -> Bool {
    guard !clearingCache else { return false }
    writes += 1
    return true
  }

  func endWrite() {
    precondition(writes > 0)
    writes -= 1
  }

  func retain(_ url: URL) -> Bool {
    guard !clearingCache else { return false }
    references[url.standardizedFileURL, default: 0] += 1
    return true
  }

  func release(_ url: URL) {
    let key = url.standardizedFileURL
    guard let count = references[key] else { return }
    references[key] = count > 1 ? count - 1 : nil
    if count == 1 {
      let pending = pendingDeletions.removeValue(forKey: key)
      pending?()
    }
  }

  func isProtected(_ url: URL) -> Bool {
    references[url.standardizedFileURL] != nil
  }

  /// An explicit delete may arrive while a pin's exit animation still owns the file.
  func whenUnprotected(_ url: URL, perform action: @escaping () -> Void) {
    if isProtected(url) {
      pendingDeletions[url.standardizedFileURL] = action
    } else {
      action()
    }
  }

  /// While the sweep is suspended off-main, new writes and pins cannot be admitted.
  func beginCacheCleanup() -> Set<URL>? {
    guard writes == 0, !clearingCache else { return nil }
    clearingCache = true
    return Set(references.keys)
  }

  func endCacheCleanup() {
    clearingCache = false
  }

  nonisolated static func protects(_ candidate: URL, references: Set<URL>) -> Bool {
    let path = candidate.standardizedFileURL.path
    return references.contains {
      let reference = $0.standardizedFileURL.path
      return reference == path || reference.hasPrefix(path + "/")
    }
  }
}
