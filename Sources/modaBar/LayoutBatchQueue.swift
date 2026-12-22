import Foundation

/// Pure state model backing optimistic drag-and-drop reordering on the 3-section organizer canvas.
/// Applies visual moves in 0ms and computes the minimal ordered diff queue for batched system sync.
struct LayoutBatchQueue {
    private(set) var baselineEntries: [MenuEntry] = []
    private(set) var optimisticEntries: [MenuEntry] = []
    private(set) var undoStack: [[MenuEntry]] = []

    var isDirty: Bool { !pendingDiffMoves().isEmpty }
    var pendingCount: Int { pendingDiffMoves().count }
    var canUndoLocally: Bool { !undoStack.isEmpty }

    mutating func syncBaseline(_ entries: [MenuEntry]) {
        baselineEntries = entries
        optimisticEntries = entries
        undoStack.removeAll()
    }

    /// Updates `baselineEntries` to the latest confirmed live snapshot (matching fresh `UUID`/frame/element)
    /// while strictly preserving the user's optimistic section assignments and order.
    /// This prevents mid-sync edits from being overwritten and ensures only unapplied moves remain in the diff.
    mutating func rebaseBaseline(_ confirmed: [MenuEntry]) {
        baselineEntries = confirmed
        let confirmedByKey = Dictionary(grouping: confirmed, by: \.key)
        var usedIDs = Set<UUID>()
        var merged: [MenuEntry] = []

        for existing in optimisticEntries {
            if let candidates = confirmedByKey[existing.key],
               let fresh = candidates.first(where: { !usedIDs.contains($0.id) }) {
                var updated = fresh
                updated.inDrawer = existing.inDrawer
                updated.alwaysHidden = existing.alwaysHidden
                usedIDs.insert(updated.id)
                merged.append(updated)
            } else if !existing.canMove {
                // Keep non-movable entries only when still present in confirmed snapshot.
                continue
            }
        }

        // Insert newly discovered live entries at their live position. An icon can drop out of one snapshot while the
        // bar animates; appending it at the end would queue a drag the user never asked for.
        for (index, item) in confirmed.enumerated().reversed() where !usedIDs.contains(item.id) {
            let following = Set(confirmed[(index + 1)...].filter { $0.section == item.section }.map(\.id))
            let target = merged.firstIndex { following.contains($0.id) && $0.section == item.section }
            merged.insert(item, at: target ?? merged.endIndex)
            usedIDs.insert(item.id)
        }

        optimisticEntries = merged
    }

    /// Reorders `move.key` immediately in `optimisticEntries` without touching the system menu bar.
    /// Returns the updated optimistic list, or `nil` if the move is a no-op or invalid.
    @discardableResult
    mutating func enqueue(_ move: LayoutMove) -> [MenuEntry]? {
        guard move.key != move.before,
              let sourceIndex = optimisticEntries.firstIndex(where: { $0.key == move.key && $0.canMove }) else {
            return nil
        }

        var next = optimisticEntries
        var moving = next.remove(at: sourceIndex)
        moving.inDrawer = move.section != .visible
        moving.alwaysHidden = move.section == .hidden

        // Compute insertion index while keeping sections ordered cleanly in the array.
        if let beforeKey = move.before,
           let targetIndex = next.firstIndex(where: { $0.key == beforeKey && $0.section == move.section }) {
            next.insert(moving, at: targetIndex)
        } else if let lastInSection = next.lastIndex(where: { $0.section == move.section }) {
            next.insert(moving, at: lastInSection + 1)
        } else {
            // Empty target section: insert relative to section order (hidden < drawer < visible).
            let sectionOrder: [MenuSection] = [.hidden, .drawer, .visible]
            let targetRank = sectionOrder.firstIndex(of: move.section) ?? 0
            let insertAt = next.firstIndex { item in
                (sectionOrder.firstIndex(of: item.section) ?? 0) > targetRank
            } ?? next.endIndex
            next.insert(moving, at: insertAt)
        }

        guard next.map(\.id) != optimisticEntries.map(\.id)
                || zip(next, optimisticEntries).contains(where: { $0.section != $1.section }) else {
            return nil
        }

        undoStack.append(optimisticEntries)
        optimisticEntries = next
        return optimisticEntries
    }

    /// Reverts the most recent optimistic drag edit in 0ms.
    @discardableResult
    mutating func undoLast() -> [MenuEntry]? {
        guard let previous = undoStack.popLast() else { return nil }
        optimisticEntries = previous
        return optimisticEntries
    }

    /// Discards all uncommitted edits and restores the last confirmed baseline order.
    @discardableResult
    mutating func discardAll() -> [MenuEntry] {
        optimisticEntries = baselineEntries
        undoStack.removeAll()
        return optimisticEntries
    }

    /// Computes the minimal sequence of `LayoutMove` operations required to turn `baselineEntries`
    /// into `optimisticEntries`, ordered right-to-left within each section so anchor items settle first.
    func pendingDiffMoves() -> [LayoutMove] {
        var simulated = baselineEntries
        var moves: [LayoutMove] = []

        func movableKeys(in list: [MenuEntry], section: MenuSection) -> [String] {
            list.filter { $0.section == section && $0.canMove }.map(\.key)
        }

        // First move items whose target section changed (walking right-to-left so anchors land first).
        // This prevents items leaving a section (e.g. drawer -> hidden) from causing redundant drags in the source section.
        for section in MenuSection.allCases {
            let desired = movableKeys(in: optimisticEntries, section: section)
            for (index, key) in desired.enumerated().reversed() {
                let currentSection = simulated.first(where: { $0.key == key && $0.canMove })?.section
                guard currentSection != nil, currentSection != section else { continue }
                let before = desired.dropFirst(index + 1).first { candidate in
                    simulated.first(where: { $0.key == candidate && $0.canMove })?.section == section
                }
                let move = LayoutMove(key: key, section: section, before: before)
                moves.append(move)
                simulated = Self.applying(move, to: simulated)
            }
        }

        // Then reconcile intra-section ordering right-to-left, emitting only moves that still do not match.
        for section in MenuSection.allCases {
            let desired = movableKeys(in: optimisticEntries, section: section)
            for (index, key) in desired.enumerated().reversed() {
                let before = index + 1 < desired.count ? desired[index + 1] : nil
                let move = LayoutMove(key: key, section: section, before: before)
                if move.matches(simulated) { continue }
                moves.append(move)
                simulated = Self.applying(move, to: simulated)
            }
        }
        return moves
    }

    private static func applying(_ move: LayoutMove, to entries: [MenuEntry]) -> [MenuEntry] {
        guard let idx = entries.firstIndex(where: { $0.key == move.key && $0.canMove }) else { return entries }
        var next = entries
        var item = next.remove(at: idx)
        item.inDrawer = move.section != .visible
        item.alwaysHidden = move.section == .hidden
        if let beforeKey = move.before,
           let target = next.firstIndex(where: { $0.key == beforeKey && $0.section == move.section }) {
            next.insert(item, at: target)
        } else if let last = next.lastIndex(where: { $0.section == move.section }) {
            next.insert(item, at: last + 1)
        } else {
            next.append(item)
        }
        return next
    }
}
