import Foundation

// 第二栏只借用图标身份和图像。重新枚举后，只有同进程、同一可区分项目可以沿用原图。
struct DrawerSnapshot {
    private(set) var entries: [MenuEntry] = []
    private(set) var images: [UUID: MenuArtwork] = [:]
    private(set) var hasCurrentPositions = false

    mutating func update(_ items: [MenuEntry], images captured: [UUID: MenuArtwork] = [:], includesHidden: Bool = true) {
        guard !items.isEmpty else { return }
        hasCurrentPositions = !items.contains { $0.isOverflow || $0.obscured }
        // 行内读取看不到始终隐藏区。保留该区，避免一次普通点击让搜索结果丢失。
        let seen = Set(items.map(\.key))
        let hidden = includesHidden ? [] : entries.filter { $0.alwaysHidden && !seen.contains($0.key) }
        let updated = hidden.isEmpty ? items : MenuReader.coalescingSystemExtras(items + hidden)
        images = artwork(for: updated).merging(captured) { _, fresh in fresh }
        entries = updated
    }

    func artwork(for items: [MenuEntry]) -> [UUID: MenuArtwork] {
        var result: [UUID: MenuArtwork] = [:]
        for item in items {
            if let exact = images[item.id] {
                result[item.id] = exact
                continue
            }
            let candidates = entries.filter {
                $0.pid == item.pid && $0.key == item.key && $0.reading == item.reading && $0.isSystem == item.isSystem
            }
            if let old = candidates.first(where: { CFEqual($0.element, item.element) }) {
                result[item.id] = images[old.id]
            } else if item.canLink, candidates.count == 1, let old = candidates.first, old.canLink,
                      !item.key.hasSuffix("/") || old.name == item.name {
                result[item.id] = images[old.id]
            }
        }
        return result
    }

    mutating func clearImages() { images.removeAll() }

    mutating func replace(entries newEntries: [MenuEntry], images newImages: [UUID: MenuArtwork], hasCurrentPositions current: Bool) {
        entries = newEntries
        images = newImages
        hasCurrentPositions = current
    }

    mutating func removeExitedProcesses(_ live: Set<pid_t>) -> Bool {
        let remaining = entries.filter { live.contains($0.pid) }
        guard remaining.count != entries.count else { return false }
        // 退出的图标会让左侧整组平移。等下次读回位置后再用快照绘制行内过渡。
        hasCurrentPositions = false
        let ids = Set(remaining.map(\.id))
        images = images.filter { ids.contains($0.key) }
        entries = remaining
        return true
    }
}

struct DrawerLayout: Equatable {
    static let range = 2...16
    var multiline: Bool
    var count: Int
    var compact: Bool
    var columns: Int? { multiline ? count : nil }

    // 以负值记住单行模式下上次选择的列数。
    var stored: Int { multiline ? count : -count }

    init(stored: Int?, compact: Bool = false) {
        self.compact = compact
        let value = stored ?? -5
        multiline = value > 0
        let width = Int(clamping: value.magnitude)
        count = Self.range.contains(width) ? width : 5
    }

    // 单行放不下时换行显示，不把图标藏进横向滚动。
    func fitting(rowWidth: CGFloat, in available: CGFloat) -> DrawerLayout {
        guard !multiline, rowWidth > available else { return self }
        var next = self
        next.multiline = true
        next.count = 12
        return next
    }
}

struct DrawerGrid {
    let compact: Bool
    let rowHeight: CGFloat
    static let footer: CGFloat = 40
    static let padding: CGFloat = 8
    let columns: Int
    let count: Int
    let cellWidth: CGFloat
    let rows: Int
    let visibleRows: Int
    let pinnedRows: Int

    init(count: Int, columns: Int, favorites: Int, bounds: CGSize, compact: Bool = false) {
        self.count = count
        self.compact = compact
        rowHeight = compact ? 44 : 60
        let available = max(1, bounds.width - 2 * Self.padding)
        let minimumWidth: CGFloat = compact ? 42 : 72
        self.columns = max(1, min(columns, Int(available / minimumWidth)))
        cellWidth = min(compact ? 48 : 86, floor(available / CGFloat(self.columns)))
        rows = (count + self.columns - 1) / self.columns
        visibleRows = min(rows, max(1, Int((bounds.height - Self.footer - Self.padding) / rowHeight)))
        pinnedRows = rows > visibleRows ? min((favorites + self.columns - 1) / self.columns, visibleRows - 1) : 0
    }

    var size: CGSize {
        CGSize(width: cellWidth * CGFloat(columns) + 2 * Self.padding,
               height: CGFloat(visibleRows) * rowHeight + Self.footer + Self.padding)
    }

    func cell(_ index: Int) -> CGRect {
        let row = index / columns
        let offset = row < pinnedRows ? 0 : pinnedRows
        return CGRect(x: CGFloat(index % columns) * cellWidth, y: CGFloat(row - offset) * rowHeight,
                      width: cellWidth, height: rowHeight)
    }

    func neighbor(_ index: Int?, key: UInt16) -> Int? {
        guard count > 0 else { return nil }
        guard let index else { return key == 123 || key == 126 ? count - 1 : 0 }
        switch key {
        case 123: return (index + count - 1) % count
        case 124: return (index + 1) % count
        case 125: return index / columns == rows - 1 ? index % columns : min(count - 1, index + columns)
        case 126: return index >= columns ? index - columns : ((count - 1 - index) / columns) * columns + index
        default: return nil
        }
    }
}
