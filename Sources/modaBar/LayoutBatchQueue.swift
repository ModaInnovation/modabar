import Foundation

/// 整理页的草稿。真实菜单栏和第二菜单栏只读取已确认的布局。
struct LayoutBatchQueue {
    private(set) var baselineEntries: [MenuEntry] = []
    private(set) var optimisticEntries: [MenuEntry] = []
    private(set) var omittedTargets: [String: String] = [:]
    private var undoStack: [(key: String, entries: [MenuEntry], omittedTarget: String?)] = []

    var isDirty: Bool { !pendingDiffMoves().isEmpty }
    var pendingCount: Int { pendingDiffMoves().count }
    var canUndoLocally: Bool { !undoStack.isEmpty }

    mutating func syncBaseline(_ entries: [MenuEntry]) {
        baselineEntries = entries
        optimisticEntries = entries
        omittedTargets.removeAll()
        undoStack.removeAll()
    }

    // 确认「移到末尾」也需要原来的相邻项。漏读最后一项时，前一项看起来恰好就在末尾。
    private func requiredKeys(for move: LayoutMove) -> [String] {
        var keys = [move.key]
        if let before = move.before { keys.append(before) }
        keys += baselineEntries.filter {
            $0.section == move.section && $0.canMove && !$0.omitted && !$0.obscured
        }.map(\.key)
        return keys
    }

    func canVerify(_ move: LayoutMove, in entries: [MenuEntry]) -> Bool {
        let available = Set(entries.filter { $0.canMove && !$0.omitted && !$0.obscured }.map(\.key))
        return requiredKeys(for: move).allSatisfy(available.contains)
    }

    // 系统溢出时只确认分区，草稿仍须逐项重放收纳区内的本地次序。
    @discardableResult
    mutating func rebaseBaseline(_ confirmed: [MenuEntry]) -> Bool {
        var next = Self()
        next.syncBaseline(confirmed)
        for move in pendingDiffMoves() {
            guard canVerify(move, in: confirmed) else { return false }
            if next.enqueue(move, beforeOmitted: omittedTargets[move.key]) == nil,
               !move.matches(next.optimisticEntries) { return false }
        }
        self = next
        return true
    }

    // 后续移动可能再次挤动前一项。优先按现场重算，漏读时仅把已确认的移动计入撤销基线。
    func remaining(after verified: Set<String>, in entries: [MenuEntry]) -> Self {
        guard !verified.isEmpty else { return self }
        let moves = pendingDiffMoves()
        let required = Set(moves.map(\.key)).subtracting(verified)
        var pending = self
        if pending.rebaseBaseline(entries), required.isSubset(of: pending.pendingDiffMoves().map(\.key)) {
            return pending
        }
        var baseline = baselineEntries
        for move in moves where verified.contains(move.key) {
            baseline = Self.applying(move, to: baseline)
        }
        pending = self
        guard pending.rebaseBaseline(baseline), required.isSubset(of: pending.pendingDiffMoves().map(\.key)) else {
            return self
        }
        return pending
    }

    // 系统可能在换屏途中关闭某个 App 的菜单栏项。只有完整读数才能区分缺失和溢出。
    func missingApp(in entries: [MenuEntry]) -> String? {
        guard !entries.contains(where: { $0.isOverflow || $0.obscured }) else { return nil }
        let present = Set(entries.map(\.key))
        for move in pendingDiffMoves() {
            for key in requiredKeys(for: move) where !present.contains(key) {
                if let item = baselineEntries.first(where: { $0.key == key && !$0.isSystem && !$0.omitted }),
                   !item.shortName.isEmpty { return item.shortName }
            }
        }
        return nil
    }

    /// Reorders `move.key` immediately in `optimisticEntries` without touching the system menu bar.
    /// Returns the updated optimistic list, or `nil` if the move is a no-op or invalid.
    @discardableResult
    mutating func enqueue(_ move: LayoutMove, beforeOmitted: String? = nil) -> [MenuEntry]? {
        guard move.key != move.before else { return nil }
        if let before = move.before,
           !optimisticEntries.contains(where: { $0.key == before && $0.canMove && $0.section == move.section }) {
            return nil
        }
        let next = Self.applying(move, to: optimisticEntries)
        guard next.map(\.id) != optimisticEntries.map(\.id)
                || zip(next, optimisticEntries).contains(where: { $0.section != $1.section }) else {
            return nil
        }

        undoStack.append((move.key, optimisticEntries, omittedTargets[move.key]))
        omittedTargets[move.key] = beforeOmitted
        optimisticEntries = next
        return optimisticEntries
    }

    /// 恢复上一次拖放前的草稿及其溢出区落点。
    @discardableResult
    mutating func undoLast() -> [MenuEntry]? {
        guard let previous = undoStack.popLast() else { return nil }
        optimisticEntries = previous.entries
        omittedTargets[previous.key] = previous.omittedTarget
        return optimisticEntries
    }

    /// Discards all uncommitted edits and restores the last confirmed baseline order.
    @discardableResult
    mutating func discardAll() -> [MenuEntry] {
        syncBaseline(baselineEntries)
        return optimisticEntries
    }

    // 先排除即将离区的图标，再从右往左放置。每次的右邻都已就位，每个编辑项最多移动一次。
    func pendingDiffMoves() -> [LayoutMove] {
        guard !undoStack.isEmpty else { return [] }
        let edited = Set(undoStack.map(\.key))
        var moves: [LayoutMove] = []
        for section in MenuSection.allCases {
            let desired = optimisticEntries.filter { $0.section == section && $0.canMove }.map(\.key)
            let retained = Set(desired)
            var current = baselineEntries.filter { $0.section == section && $0.canMove && retained.contains($0.key) }.map(\.key)
            for index in desired.indices.reversed() where edited.contains(desired[index]) {
                let key = desired[index]
                let before = desired.dropFirst(index + 1).first
                if let old = current.firstIndex(of: key) {
                    if current.dropFirst(old + 1).first == before { continue }
                    current.remove(at: old)
                }
                current.insert(key, at: before.flatMap { current.firstIndex(of: $0) } ?? current.endIndex)
                moves.append(LayoutMove(key: key, section: section, before: before))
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
            let order: [MenuSection] = [.hidden, .drawer, .visible]
            let rank = order.firstIndex(of: move.section) ?? 0
            let index = next.firstIndex { (order.firstIndex(of: $0.section) ?? 0) > rank }
            next.insert(item, at: index ?? next.endIndex)
        }
        return next
    }
}
