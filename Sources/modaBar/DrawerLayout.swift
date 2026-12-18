import Foundation

struct DrawerLayout: Equatable {
    static let range = 2...16
    var multiline: Bool
    var count: Int
    var columns: Int? { multiline ? count : nil }

    // 以负值记住单行模式下上次选择的列数。
    var stored: Int { multiline ? count : -count }

    init(stored: Int?) {
        let value = stored ?? -5
        multiline = value > 0
        let width = Int(clamping: value.magnitude)
        count = Self.range.contains(width) ? width : 5
    }
}

struct DrawerGrid {
    static let rowHeight: CGFloat = 60
    static let footer: CGFloat = 40
    static let padding: CGFloat = 8
    let columns: Int
    let count: Int
    let cellWidth: CGFloat
    let rows: Int
    let visibleRows: Int
    let pinnedRows: Int

    init(count: Int, columns: Int, favorites: Int, bounds: CGSize) {
        self.count = count
        let available = max(1, bounds.width - 2 * Self.padding)
        self.columns = max(1, min(columns, Int(available / 72)))
        cellWidth = min(86, floor(available / CGFloat(self.columns)))
        rows = (count + self.columns - 1) / self.columns
        visibleRows = min(rows, max(1, Int((bounds.height - Self.footer - Self.padding) / Self.rowHeight)))
        pinnedRows = rows > visibleRows ? min((favorites + self.columns - 1) / self.columns, visibleRows - 1) : 0
    }

    var size: CGSize {
        CGSize(width: cellWidth * CGFloat(columns) + 2 * Self.padding,
               height: CGFloat(visibleRows) * Self.rowHeight + Self.footer + Self.padding)
    }

    func cell(_ index: Int) -> CGRect {
        let row = index / columns
        let offset = row < pinnedRows ? 0 : pinnedRows
        return CGRect(x: CGFloat(index % columns) * cellWidth, y: CGFloat(row - offset) * Self.rowHeight,
                      width: cellWidth, height: Self.rowHeight)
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
