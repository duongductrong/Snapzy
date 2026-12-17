//
//  ScreenMemoryStore.swift
//  Snapzy
//
//  Single source of truth for Screen Memory cards across floating desktop cards,
//  bezel-anchored edge docks, and the unified Snapzy Notes library.
//

import AppKit
import Combine
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers
import os.log

private nonisolated let logger = Logger(subsystem: "Snapzy", category: "ScreenMemoryStore")

@MainActor
final class ScreenMemoryStore: ObservableObject {
  static let shared = ScreenMemoryStore()

  /// Maximum number of unpinned image cards retained in `.library`.
  /// Text notes and pinned image cards are never auto-evicted.
  static let maxUnpinnedLibraryImages = 40

  struct UndoEntry {
    let card: MemoryCard
    let wasPermanentDelete: Bool
  }

  @Published private(set) var cards: [MemoryCard] = []
  @Published private(set) var lastUsedPalette: MemoryCardPalette = .mint

  private let storageDirectory: URL
  private let imagesDirectory: URL
  private let metadataURL: URL
  private let persistenceQueue = DispatchQueue(label: "com.trongduong.snapzy.screenmemory.io", qos: .utility)
  private let imageCache = NSCache<NSString, NSImage>()
  private var saveWorkItem: DispatchWorkItem?
  private var undoStack: [UndoEntry] = []
  private var nextZOrder: Int = 1

  init(storageDirectory: URL? = nil) {
    let root = storageDirectory ?? Self.defaultStorageDirectory()
    self.storageDirectory = root
    self.imagesDirectory = root.appendingPathComponent("images", isDirectory: true)
    self.metadataURL = root.appendingPathComponent("cards.json")

    imageCache.countLimit = 80
    imageCache.totalCostLimit = 96 * 1024 * 1024

    try? FileManager.default.createDirectory(at: imagesDirectory, withIntermediateDirectories: true)
    loadFromDisk()
  }

  // Explicit and nonisolated: see #668 (macOS 13-15 swift_task_deinitOnExecutor crash).
  deinit {}

  private static func defaultStorageDirectory() -> URL {
    let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
      ?? FileManager.default.temporaryDirectory
    return appSupport
      .appendingPathComponent("Snapzy", isDirectory: true)
      .appendingPathComponent("ScreenMemory", isDirectory: true)
  }

  // MARK: - Queries

  var floatingCards: [MemoryCard] {
    cards
      .filter { $0.placement.isFloating }
      .sorted { $0.zOrder < $1.zOrder }
  }

  var dockedCards: [MemoryCard] {
    cards
      .filter { $0.placement.isDocked }
      .sorted { $0.updatedAt > $1.updatedAt }
  }

  func dockedCards(displayID: UInt32, edge: MemoryCardEdge) -> [MemoryCard] {
    cards
      .filter { card in
        if case .docked(let d, let e, _, _) = card.placement {
          return d == displayID && e == edge
        }
        return false
      }
      .sorted { $0.updatedAt > $1.updatedAt }
  }

  var libraryCards: [MemoryCard] {
    cards
      .filter { $0.placement.isInLibrary }
      .sorted { lhs, rhs in
        if lhs.isPinnedInNotes != rhs.isPinnedInNotes {
          return lhs.isPinnedInNotes
        }
        return lhs.updatedAt > rhs.updatedAt
      }
  }

  var allNotesOrdered: [MemoryCard] {
    cards.sorted { lhs, rhs in
      if lhs.isPinnedInNotes != rhs.isPinnedInNotes {
        return lhs.isPinnedInNotes
      }
      return lhs.updatedAt > rhs.updatedAt
    }
  }

  var canUndoDismissal: Bool {
    !undoStack.isEmpty
  }

  func card(id: UUID) -> MemoryCard? {
    cards.first { $0.id == id }
  }

  // MARK: - Mutations

  func addCard(_ card: MemoryCard) {
    var inserted = card
    inserted.zOrder = allocateZOrder()
    if inserted.payload.isText {
      lastUsedPalette = inserted.palette
    }
    cards.append(inserted)
    scheduleSave()
  }

  func updateCard(_ id: UUID, touchUpdatedAt: Bool = true, _ mutate: (inout MemoryCard) -> Void) {
    guard let idx = cards.firstIndex(where: { $0.id == id }) else { return }
    var copy = cards[idx]
    mutate(&copy)
    if touchUpdatedAt {
      copy.updatedAt = Date()
    }
    if copy.payload.isText {
      lastUsedPalette = copy.palette
    }
    cards[idx] = copy
    if copy.placement.isInLibrary && copy.payload.isImage && !copy.isPinnedInNotes {
      evictExcessUnpinnedLibraryImages()
    }
    scheduleSave()
  }

  func bringToFront(_ id: UUID) {
    guard let current = card(id: id) else { return }
    let maxFloatingZ = floatingCards.map(\.zOrder).max() ?? 0
    guard current.zOrder < maxFloatingZ else { return }
    updateCard(id, touchUpdatedAt: false) { card in
      card.zOrder = allocateZOrder()
    }
  }

  func dockCard(_ id: UUID, displayID: UInt32, edge: MemoryCardEdge, anchorY: CGFloat) {
    guard let idx = cards.firstIndex(where: { $0.id == id }) else { return }
    var card = cards[idx]
    let lastFrame = card.placement.lastKnownFloatingFrame ?? CGRect(x: 200, y: 200, width: 320, height: 240)
    card.placement = .docked(
      displayID: displayID,
      edge: edge,
      anchorY: min(max(anchorY, 0.08), 0.92),
      lastFloatingFrame: lastFrame
    )
    card.updatedAt = Date()
    cards[idx] = card
    scheduleSave()
  }

  @discardableResult
  func floatCard(
    _ id: UUID,
    on displays: [MemoryDisplayGeometry],
    preferredFrame: CGRect? = nil
  ) -> MemoryCard? {
    guard let idx = cards.firstIndex(where: { $0.id == id }) else { return nil }
    var card = cards[idx]
    let desiredFrame = preferredFrame
      ?? card.placement.lastKnownFloatingFrame
      ?? defaultCenteredFrame(for: card, on: displays)
    let resolved = resolveDisplayAndClampedFrame(for: desiredFrame, on: displays)
    card.placement = .floating(displayID: resolved.displayID, frame: resolved.frame)
    card.zOrder = allocateZOrder()
    card.updatedAt = Date()
    cards[idx] = card
    undoStack.removeAll { $0.card.id == id }
    scheduleSave()
    return card
  }

  /// Archives a card to `.library` (Snapzy Notes), preserving full editability and undo recall.
  @discardableResult
  func archiveCard(_ id: UUID) -> MemoryCard? {
    guard let idx = cards.firstIndex(where: { $0.id == id }) else { return nil }
    let previous = cards[idx]
    undoStack.append(UndoEntry(card: previous, wasPermanentDelete: false))
    if undoStack.count > 20 {
      undoStack.removeFirst(undoStack.count - 20)
    }

    var updated = previous
    updated.placement = .library(
      archivedAt: Date(),
      lastFloatingFrame: previous.placement.lastKnownFloatingFrame
    )
    updated.isLocked = false
    updated.updatedAt = Date()
    cards[idx] = updated

    evictExcessUnpinnedLibraryImages()
    scheduleSave()
    return updated
  }

  /// Permanently removes a card from Snapzy Notes and deletes any backing image asset.
  func deleteCardPermanently(_ id: UUID) {
    guard let idx = cards.firstIndex(where: { $0.id == id }) else { return }
    let removed = cards.remove(at: idx)
    if case .image(let content) = removed.payload {
      removeImageAsset(fileName: content.imageFileName)
    }
    undoStack.removeAll { $0.card.id == id }
    scheduleSave()
  }

  /// Restores the most recently archived card to its previous placement (clamped to live displays).
  @discardableResult
  func undoLastDismissal(on displays: [MemoryDisplayGeometry]) -> MemoryCard? {
    guard let entry = undoStack.popLast() else { return nil }
    guard let idx = cards.firstIndex(where: { $0.id == entry.card.id }) else { return nil }

    var restored = cards[idx]
    switch entry.card.placement {
    case .floating(_, let frame):
      let resolved = resolveDisplayAndClampedFrame(for: frame, on: displays)
      restored.placement = .floating(displayID: resolved.displayID, frame: resolved.frame)
    case .docked(let displayID, let edge, let anchorY, let lastFrame):
      if let display = displays.first(where: { $0.displayID == displayID }),
         MemoryDockLayout.outerBezelEdges(for: display, among: displays).contains(edge) {
        restored.placement = .docked(
          displayID: displayID,
          edge: edge,
          anchorY: anchorY,
          lastFloatingFrame: lastFrame
        )
      } else {
        let resolved = resolveDisplayAndClampedFrame(for: lastFrame, on: displays)
        restored.placement = .floating(displayID: resolved.displayID, frame: resolved.frame)
      }
    case .library(_, let lastFrame):
      let frame = lastFrame ?? defaultCenteredFrame(for: restored, on: displays)
      let resolved = resolveDisplayAndClampedFrame(for: frame, on: displays)
      restored.placement = .floating(displayID: resolved.displayID, frame: resolved.frame)
    }
    restored.zOrder = allocateZOrder()
    restored.updatedAt = Date()
    cards[idx] = restored
    scheduleSave()
    return restored
  }

  /// Ensures every floating or docked card lives on a currently connected display and outer bezel.
  func reconcileDisplays(_ displays: [MemoryDisplayGeometry]) {
    guard !displays.isEmpty else { return }
    let byID = Dictionary(displays.map { ($0.displayID, $0) }, uniquingKeysWith: { first, _ in first })
    let fallback = displays[0]
    var didChange = false

    for idx in cards.indices {
      switch cards[idx].placement {
      case .floating(let displayID, let frame):
        let target = byID[displayID] ?? fallback
        let clamped = MemoryThrowPhysics.clampFrame(frame, inside: target.visibleFrame)
        if target.displayID != displayID || clamped != frame {
          cards[idx].placement = .floating(displayID: target.displayID, frame: clamped)
          didChange = true
        }
      case .docked(let displayID, let edge, let anchorY, let lastFrame):
        if let target = byID[displayID],
           MemoryDockLayout.outerBezelEdges(for: target, among: displays).contains(edge) {
          continue
        }
        if let resolved = Self.resolveOuterBezelTarget(preferredDisplayID: displayID, preferredEdge: edge, in: displays) {
          let clampedLast = MemoryThrowPhysics.clampFrame(lastFrame, inside: resolved.display.visibleFrame)
          cards[idx].placement = .docked(
            displayID: resolved.display.displayID,
            edge: resolved.edge,
            anchorY: anchorY,
            lastFloatingFrame: clampedLast
          )
        } else {
          let clamped = MemoryThrowPhysics.clampFrame(lastFrame, inside: fallback.visibleFrame)
          cards[idx].placement = .floating(displayID: fallback.displayID, frame: clamped)
        }
        didChange = true
      case .library:
        continue
      }
    }

    if didChange {
      scheduleSave()
    }
  }

  /// Resolves a valid `(display, outerBezelEdge)` pair so a middle monitor on a 3+ display
  /// setup never docks onto an unreachable internal seam.
  static func resolveOuterBezelTarget(
    preferredDisplayID: UInt32,
    preferredEdge: MemoryCardEdge,
    in displays: [MemoryDisplayGeometry]
  ) -> (display: MemoryDisplayGeometry, edge: MemoryCardEdge)? {
    if let preferred = displays.first(where: { $0.displayID == preferredDisplayID }) {
      let edges = MemoryDockLayout.outerBezelEdges(for: preferred, among: displays)
      if edges.contains(preferredEdge) {
        return (preferred, preferredEdge)
      }
      if let alt = edges.first {
        return (preferred, alt)
      }
    }
    // Prefer a display that owns the requested outer edge (e.g. rightmost monitor for .right).
    if let match = displays.first(where: {
      MemoryDockLayout.outerBezelEdges(for: $0, among: displays).contains(preferredEdge)
    }) {
      return (match, preferredEdge)
    }
    for display in displays {
      if let anyEdge = MemoryDockLayout.outerBezelEdges(for: display, among: displays).first {
        return (display, anyEdge)
      }
    }
    return nil
  }

  // MARK: - Image Asset Management

  func saveImageAsset(_ cgImage: CGImage, for cardID: UUID) -> String? {
    let fileName = "\(cardID.uuidString).png"
    let destinationURL = imagesDirectory.appendingPathComponent(fileName)
    let dir = imagesDirectory

    // Warm in-memory cache immediately so the UI renders with zero main-thread I/O wait.
    let cachedImage = NSImage(
      cgImage: cgImage,
      size: NSSize(width: cgImage.width, height: cgImage.height)
    )
    imageCache.setObject(
      cachedImage,
      forKey: fileName as NSString,
      cost: max(cgImage.width * cgImage.height * 4, 1)
    )

    // Encode and write PNG off the main actor on the serial persistence queue.
    persistenceQueue.async {
      Self.writePNGAsset(cgImage, to: destinationURL, directory: dir)
    }
    return fileName
  }

  /// Ensures any queued background PNG writes have landed on disk (used before external handoffs).
  func ensureImageAssetsWritten() {
    persistenceQueue.sync {}
  }

  private nonisolated static func writePNGAsset(_ cgImage: CGImage, to url: URL, directory: URL) {
    try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    guard let dest = CGImageDestinationCreateWithURL(
      url as CFURL,
      UTType.png.identifier as CFString,
      1,
      nil
    ) else {
      logger.error("ScreenMemory: failed to create PNG destination for \(url.lastPathComponent)")
      return
    }
    CGImageDestinationAddImage(dest, cgImage, nil)
    if !CGImageDestinationFinalize(dest) {
      logger.error("ScreenMemory: failed to write PNG asset for \(url.lastPathComponent)")
    }
  }

  func imageURL(for fileName: String) -> URL {
    imagesDirectory.appendingPathComponent(fileName)
  }

  func loadImage(for fileName: String) -> NSImage? {
    let key = fileName as NSString
    if let cached = imageCache.object(forKey: key) {
      return cached
    }
    let url = imageURL(for: fileName)
    guard let image = NSImage(contentsOf: url) else { return nil }
    let cost = max(Int(image.size.width * image.size.height * 4), 1)
    imageCache.setObject(image, forKey: key, cost: cost)
    return image
  }

  func cachedImage(for fileName: String) -> NSImage? {
    imageCache.object(forKey: fileName as NSString)
  }

  func loadImageAsync(for fileName: String, completion: @escaping @MainActor (NSImage?) -> Void) {
    let key = fileName as NSString
    if let cached = imageCache.object(forKey: key) {
      completion(cached)
      return
    }
    let url = imageURL(for: fileName)
    persistenceQueue.async { [weak self] in
      let loaded = NSImage(contentsOf: url)
      Task { @MainActor [weak self] in
        if let loaded, let self {
          let cost = max(Int(loaded.size.width * loaded.size.height * 4), 1)
          self.imageCache.setObject(loaded, forKey: key, cost: cost)
        }
        completion(loaded)
      }
    }
  }

  private func removeImageAsset(fileName: String) {
    imageCache.removeObject(forKey: fileName as NSString)
    let url = imageURL(for: fileName)
    // Run on serial persistenceQueue so delete never races ahead of an in-flight write.
    persistenceQueue.async {
      try? FileManager.default.removeItem(at: url)
    }
  }

  // MARK: - Persistence

  func flushNow() {
    saveWorkItem?.cancel()
    saveWorkItem = nil
    let snapshot = cards
    let url = metadataURL
    let dir = storageDirectory
    persistenceQueue.sync {
      Self.writeSnapshot(snapshot, to: url, directory: dir)
    }
  }

  private func scheduleSave() {
    saveWorkItem?.cancel()
    let snapshot = cards
    let url = metadataURL
    let dir = storageDirectory
    let workItem = DispatchWorkItem {
      Self.writeSnapshot(snapshot, to: url, directory: dir)
    }
    saveWorkItem = workItem
    persistenceQueue.asyncAfter(deadline: .now() + 0.25, execute: workItem)
  }

  private nonisolated static func writeSnapshot(_ cards: [MemoryCard], to url: URL, directory: URL) {
    do {
      try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
      let encoder = JSONEncoder()
      encoder.outputFormatting = [.sortedKeys]
      encoder.dateEncodingStrategy = .iso8601
      let data = try encoder.encode(cards)
      try data.write(to: url, options: .atomic)
    } catch {
      logger.error("ScreenMemory: failed to persist cards.json: \(error.localizedDescription)")
    }
  }

  private func loadFromDisk() {
    guard let data = try? Data(contentsOf: metadataURL) else { return }
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    guard let decoded = try? decoder.decode([MemoryCard].self, from: data) else {
      logger.warning("ScreenMemory: could not decode cards.json; starting with empty store")
      return
    }
    cards = decoded.map { card in
      var clean = card
      if case .text(var doc) = clean.payload, doc.isOCRLoading {
        doc.isOCRLoading = false
        clean.payload = .text(doc)
      }
      return clean
    }
    nextZOrder = (cards.map(\.zOrder).max() ?? 0) + 1
  }

  // MARK: - Helpers

  private func allocateZOrder() -> Int {
    defer { nextZOrder += 1 }
    return nextZOrder
  }

  private func evictExcessUnpinnedLibraryImages() {
    let candidates = cards
      .filter { $0.placement.isInLibrary && $0.payload.isImage && !$0.isPinnedInNotes }
      .sorted { $0.updatedAt > $1.updatedAt }

    guard candidates.count > Self.maxUnpinnedLibraryImages else { return }
    let evicted = candidates.dropFirst(Self.maxUnpinnedLibraryImages)
    let evictedIDs = Set(evicted.map(\.id))

    for card in evicted {
      if case .image(let content) = card.payload {
        removeImageAsset(fileName: content.imageFileName)
      }
    }
    cards.removeAll { evictedIDs.contains($0.id) }
    undoStack.removeAll { evictedIDs.contains($0.card.id) }
  }

  private func defaultCenteredFrame(for card: MemoryCard, on displays: [MemoryDisplayGeometry]) -> CGRect {
    let display = displays.first ?? MemoryDisplayGeometry(displayID: 0, frame: CGRect(x: 0, y: 0, width: 1440, height: 900))
    let size: CGSize = {
      switch card.payload {
      case .text:
        return CGSize(width: 340, height: 280)
      case .image(let content):
        let logical = content.logicalSize
        let maxW = display.visibleFrame.width * 0.45
        let maxH = display.visibleFrame.height * 0.45
        let scale = min(1.0, min(maxW / max(logical.width, 1), maxH / max(logical.height, 1)))
        return CGSize(
          width: max(180, logical.width * scale),
          height: max(120, logical.height * scale)
        )
      }
    }()
    return CGRect(
      x: display.visibleFrame.midX - size.width / 2,
      y: display.visibleFrame.midY - size.height / 2,
      width: size.width,
      height: size.height
    )
  }

  private func resolveDisplayAndClampedFrame(
    for frame: CGRect,
    on displays: [MemoryDisplayGeometry]
  ) -> (displayID: UInt32, frame: CGRect) {
    guard !displays.isEmpty else { return (0, frame) }
    let center = CGPoint(x: frame.midX, y: frame.midY)
    let target = displays.first(where: { $0.frame.contains(center) }) ?? displays[0]
    let clamped = MemoryThrowPhysics.clampFrame(frame, inside: target.visibleFrame)
    return (target.displayID, clamped)
  }
}
