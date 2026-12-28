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

    // 分隔归位、应用启停会改变其他图标的现场分区。只在新快照中重放用户的操作。
    // 任一源或落点暂时消失时保留整份草稿，不能把缺失的落点当成「移到末尾」。
    @discardableResult
    mutating func rebaseBaseline(_ confirmed: [MenuEntry]) -> Bool {
        var next = Self()
        next.syncBaseline(confirmed)
        for move in pendingDiffMoves() where !move.matches(next.optimisticEntries) {
            guard next.enqueue(move, beforeOmitted: omittedTargets[move.key]) != nil else { return false }
        }
        self = next
        return true
    }

    // 系统可能在换屏途中关闭某个 App 的菜单栏项。只有完整读数才能区分缺失和溢出。
    func missingApp(in entries: [MenuEntry]) -> String? {
        guard !entries.contains(where: { $0.isOverflow || $0.obscured }) else { return nil }
        let present = Set(entries.map(\.key))
        for move in pendingDiffMoves() {
            for key in [move.key, move.before].compactMap({ $0 }) where !present.contains(key) {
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
