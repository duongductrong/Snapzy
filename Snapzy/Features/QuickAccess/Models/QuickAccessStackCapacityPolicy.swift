//
//  QuickAccessStackCapacityPolicy.swift
//  Snapzy
//
//  Separates active panel capacity from parked Edge Peek capacity (#591) and
//  orders collapsed cards so each newly collapsed card enters at the corner
//  head slot and smoothly pushes previously parked cards upward.
//

import Foundation

enum QuickAccessStackCapacityPolicy {
  /// Maximum active (uncollapsed) cards shown in the floating Quick Access stack.
  static let defaultMaxVisibleItems = 5

  /// Maximum collapsed cards parked along the screen edge via Edge Peek.
  static let defaultMaxCollapsedItems = 16

  /// Returns the oldest active (uncollapsed) item ID to evict before inserting a
  /// new active capture. Collapsed cards parked on the screen edge are never
  /// counted against the active stack limit, and cards selected for a drag go last.
  static func activeItemIDToEvictBeforeInsert(
    in items: [QuickAccessItem],
    selectedIDs: Set<UUID> = [],
    maxVisibleItems: Int = defaultMaxVisibleItems
  ) -> UUID? {
    let limit = max(1, maxVisibleItems)
    let activeItems = items.filter { !$0.isCollapsed }
    guard activeItems.count >= limit else {
      return nil
    }
    return (activeItems.last { !selectedIDs.contains($0.id) } ?? activeItems.last)?.id
  }

  /// Returns the oldest collapsed item ID to evict before parking another card
  /// when the Edge Peek deck is already at `maxCollapsedItems`.
  static func collapsedItemIDToEvictBeforeCollapse(
    in items: [QuickAccessItem],
    collapsingID: UUID,
    maxCollapsedItems: Int = defaultMaxCollapsedItems
  ) -> UUID? {
    let limit = max(1, maxCollapsedItems)
    let collapsedItems = items.filter { $0.isCollapsed && $0.id != collapsingID }
    guard collapsedItems.count >= limit else {
      return nil
    }
    if collapsedItems.contains(where: { $0.collapsedSequence != nil }) {
      return collapsedItems.min {
        ($0.collapsedSequence ?? 0) < ($1.collapsedSequence ?? 0)
      }?.id
    }
    return collapsedItems.last?.id
  }

  /// When restoring a collapsed card while the active stack already holds
  /// `maxVisibleItems` uncollapsed cards, returns the oldest active card ID to
  /// automatically tuck onto the edge so the panel never overflows and no
  /// capture is lost. Cards the user just restored (`restoredIDs`, oldest restore
  /// first) go last, so restoring two old cards in a row never swaps them out for
  /// each other. Cards selected for a drag are spared when possible.
  static func activeItemIDToAutoCollapseOnRestore(
    in items: [QuickAccessItem],
    restoringID: UUID,
    restoredIDs: [UUID] = [],
    selectedIDs: Set<UUID> = [],
    maxVisibleItems: Int = defaultMaxVisibleItems
  ) -> UUID? {
    let limit = max(1, maxVisibleItems)
    let activeItems = items.filter { !$0.isCollapsed && $0.id != restoringID }
    guard activeItems.count >= limit else {
      return nil
    }
    let unselected = activeItems.filter { !selectedIDs.contains($0.id) }
    let candidates = unselected.isEmpty ? activeItems : unselected
    if let neverRestored = candidates.last(where: { !restoredIDs.contains($0.id) }) {
      return neverRestored.id
    }
    return restoredIDs.first { id in candidates.contains { $0.id == id } }
  }

  /// Parked cards "Restore (N)" brings back, in drawer order: as many as there are
  /// free stack slots, or the newest one (swapped in) when the stack is full.
  static func itemIDsToRestoreAll(
    in items: [QuickAccessItem],
    maxVisibleItems: Int = defaultMaxVisibleItems
  ) -> [UUID] {
    let freeSlots = maxVisibleItems - items.filter { !$0.isCollapsed }.count
    return orderedSidebarItems(items).prefix(max(1, freeSlots)).map(\.id)
  }

  /// Orders collapsed items for `QuickAccessEdgePeekLayout.stripFrames` (where
  /// `index 0` is the top-most strip and `index count - 1` is the bottom-most strip):
  /// - For `.bottomLeft` / `.bottomRight`: ascending `collapsedSequence` so the
  ///   newest collapsed card always lands at the bottom entry slot (`count - 1`),
  ///   pushing older parked cards smoothly upward toward `index 0`.
  /// - For `.topLeft` / `.topRight`: descending `collapsedSequence` so the newest
  ///   collapsed card lands at the top corner anchor (`index 0`), pushing older
  ///   cards smoothly downward.
  /// - Falls back to array order when no item carries a `collapsedSequence`.
  static func orderedEdgeStripItems(
    _ items: [QuickAccessItem],
    position: QuickAccessPosition
  ) -> [QuickAccessItem] {
    let collapsed = items.filter(\.isCollapsed)
    guard collapsed.contains(where: { $0.collapsedSequence != nil }) else {
      return collapsed
    }

    let enumerated = Array(collapsed.enumerated())
    let isBottomCorner = position == .bottomLeft || position == .bottomRight

    return enumerated.sorted { lhs, rhs in
      let lSeq = lhs.element.collapsedSequence ?? 0
      let rSeq = rhs.element.collapsedSequence ?? 0
      if lSeq != rSeq {
        return isBottomCorner ? (lSeq < rSeq) : (lSeq > rSeq)
      }
      return lhs.offset < rhs.offset
    }.map(\.element)
  }

  /// Orders collapsed items for the expanded Edge Blade drawer: newest parked
  /// capture always appears first (`#1`).
  static func orderedSidebarItems(_ items: [QuickAccessItem]) -> [QuickAccessItem] {
    let collapsed = items.filter(\.isCollapsed)
    guard collapsed.contains(where: { $0.collapsedSequence != nil }) else {
      return collapsed
    }
    return collapsed.enumerated().sorted { lhs, rhs in
      let lSeq = lhs.element.collapsedSequence ?? 0
      let rSeq = rhs.element.collapsedSequence ?? 0
      if lSeq != rSeq {
        return lSeq > rSeq
      }
      return lhs.offset < rhs.offset
    }.map(\.element)
  }
}
