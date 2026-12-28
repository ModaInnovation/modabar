import AppKit

enum RevealMode: String, CaseIterable {
    case automatic, inline, panel

    var title: String {
        switch self {
        case .automatic: tr("自动")
        case .inline: tr("栏内展开")
        case .panel: tr("第二菜单栏")
        }
    }
}

struct Display: Identifiable, Equatable {
    let id: String
    let name: String
    let builtIn: Bool
    let frame: CGRect
    let visibleFrame: CGRect
    let topInset: CGFloat
    let rightArea: CGRect?
    let leftArea: CGRect?

    var hasCutout: Bool {
        if topInset > 0 { return true }
        guard let leftArea, let rightArea, !leftArea.isEmpty, !rightArea.isEmpty else { return false }
        return leftArea.maxX < rightArea.minX
    }

    var barHeight: CGFloat {
        let inset = frame.maxY - visibleFrame.maxY
        let reserved = (18...64).contains(inset) ? inset : 0
        return max(reserved, topInset, 24)
    }

    var menuRegion: CGRect {
        CGRect(x: frame.minX, y: frame.maxY - barHeight, width: frame.width, height: barHeight)
    }

    var statusWidth: CGFloat {
        guard hasCutout else { return frame.width }
        if let rightArea, rightArea.width > 0 { return min(rightArea.width, frame.width / 2) }
        return max(0, frame.width / 2 - 90)
    }

    func resolve(_ mode: RevealMode, access: MenuAccess = .full, crowded: Bool = false, topHover: Bool = false) -> RevealMode {
        guard mode == .automatic else { return mode }
        return (hasCutout || crowded || topHover) && access == .full ? .panel : .inline
    }

    func statusRegion(primaryTop: CGFloat) -> CGRect {
        let bar = quartzBar(primaryTop: primaryTop)
        guard hasCutout else { return bar }
        return CGRect(x: bar.maxX - statusWidth, y: bar.minY, width: statusWidth, height: bar.height)
    }

    // 切屏后旧坐标不再可靠，使用图标宽度和本屏入口预判空间。
    func lacksInlineSpace(arrow: CGRect?, menuEnd: CGFloat?, entries: [MenuEntry]) -> Bool {
        guard let arrow, let menuEnd else { return false }
        let width = entries.filter { $0.showsInDrawer && !$0.isOverflow }.reduce(CGFloat.zero) { $0 + $1.frame.width }
        return width > 0 && arrow.minX - max(frame.maxX - statusWidth, menuEnd) < width + 30
    }

    func needsPanel(
        primaryTop: CGFloat,
        menuEnd: CGFloat?,
        entries: [MenuEntry],
        hasHiddenDivider: Bool = false,
        expectedNonHiddenCounts: [String: Int]? = [:],
        expectedItemWidths: [String: CGFloat] = [:],
        visibleHiddenDividerFrame: CGRect? = nil
    ) -> Bool {
        let overflowEntry = entries.first(where: \.isOverflow)
        let hasOverflow = overflowEntry != nil
        let hasVisibleObscured = entries.contains { !$0.isOverflow && !$0.alwaysHidden && $0.obscured }
        let hasAnyObscured = entries.contains(where: \.obscured)
        let safe = statusRegion(primaryTop: primaryTop)
        let left = max(safe.minX, menuEnd ?? safe.minX)
        let items = entries.filter { !$0.alwaysHidden && !$0.isOverflow }

        if !hasHiddenDivider {
            if hasOverflow || hasAnyObscured { return true }
            guard let first = items.map(\.frame.minX).min() else { return false }
            let required = items.reduce(CGFloat.zero) { $0 + $1.frame.width }
            return first < left + 8 || required + 8 > safe.maxX - left
        }

        if hasVisibleObscured { return true }
        guard let first = items.map(\.frame.minX).min() else { return hasOverflow }
        let required = items.reduce(CGFloat.zero) { $0 + $1.frame.width }
        if first < left + 8 || required + 8 > safe.maxX - left { return true }
        guard hasOverflow else { return false }
        guard let expectedNonHiddenCounts else { return true }

        var presentCounts: [String: Int] = [:]
        for entry in items where !entry.key.isEmpty {
            presentCounts[entry.key, default: 0] += 1
        }
        var missingKeys: [(key: String, deficit: Int)] = []
        for (key, expectedCount) in expectedNonHiddenCounts {
            let deficit = expectedCount - presentCounts[key, default: 0]
            if deficit > 0 { missingKeys.append((key, deficit)) }
        }
        if missingKeys.isEmpty { return false }

        // 物理顺序为 [alwaysHidden] [hiddenItems] [drawer] [marker |] [anchor <] [visible]：
        // 若 hiddenItems 本身在 overflow 右侧可见，说明其右侧所有 drawer/visible 项均未被系统略掉，
        // 缺失仅表示运行中应用关闭了图标，不应自锁误切第二菜单栏。
        if let overflowEntry, let divider = visibleHiddenDividerFrame {
            let edge = max(left, overflowEntry.frame.maxX) - 1
            if divider.minX >= edge && first >= edge {
                return false
            }
        }
        // 当 608pt 的 hiddenItems 自身被挤入 overflow 但已知左边界（menuEnd 或刘海）到 overflow
        // 之间仍有明显大于缺失项总宽度的空位时，同样说明仅因超宽隐藏分隔线触发溢出而非真实拥挤。
        if let overflowEntry, (menuEnd != nil || hasCutout), first >= overflowEntry.frame.maxX - 1 {
            let slack = overflowEntry.frame.minX - left
            let missingWidth = missingKeys.reduce(CGFloat.zero) { total, item in
                let width = max(expectedItemWidths[item.key] ?? 48, 36)
                return total + width * CGFloat(item.deficit)
            }
            if slack >= missingWidth + 64 { return false }
        }
        return true
    }

    func anchorX(_ anchor: CGRect?, displays: [Display]) -> CGFloat? {
        guard let anchor, !anchor.isEmpty,
              let source = displays.first(where: { $0.menuRegion.intersects(anchor) }),
              !source.hasCutout || anchor.midX >= source.frame.maxX - source.statusWidth else { return nil }
        let x = frame.maxX - (source.frame.maxX - anchor.midX)
        return x >= frame.maxX - statusWidth && x < frame.maxX ? x : nil
    }

    // 辅助功能坐标以主屏左上为原点，AppKit 坐标以主屏左下为原点。
    func quartzBar(primaryTop: CGFloat) -> CGRect {
        CGRect(x: frame.minX, y: primaryTop - frame.maxY, width: frame.width, height: barHeight)
    }

    func quartzFrame(primaryTop: CGFloat) -> CGRect {
        CGRect(x: frame.minX, y: primaryTop - frame.maxY, width: frame.width, height: frame.height)
    }

    func panelFrame(size: CGSize, anchorX: CGFloat?, besideNotch: Bool = false) -> CGRect {
        let bounds = visibleFrame.insetBy(dx: 10, dy: 8)
        let left = besideNotch ? splitRegion.minX : bounds.minX
        let width = min(size.width, bounds.maxX - left)
        let targetX = hasCutout && !besideNotch ? notchRegion.midX : anchorX ?? bounds.maxX - width / 2
        let x = min(max(targetX - width / 2, left), bounds.maxX - width)
        let top = min(bounds.maxY, menuRegion.minY - 8)
        let height = min(size.height, top - bounds.minY)
        return CGRect(x: x, y: top - height, width: width, height: height).integral
    }

    static func widestSupplementary(excluding source: Display, in displays: [Display]) -> Display? {
        displays
            .filter { $0.id != source.id && $0.statusWidth > source.statusWidth }
            .max { $0.statusWidth < $1.statusWidth }
    }

    static func current() -> [Display] {
        NSScreen.screens.map { screen in
            let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? UInt32 ?? 0
            let builtin = CGDisplayIsBuiltin(number) != 0
            let uuid = CGDisplayCreateUUIDFromDisplayID(number)?.takeRetainedValue()
            let identity = uuid.map { CFUUIDCreateString(nil, $0) as String } ?? String(number)
            return Display(
                id: builtin ? "builtin" : identity, name: screen.localizedName, builtIn: builtin,
                frame: screen.frame, visibleFrame: screen.visibleFrame, topInset: screen.safeAreaInsets.top,
                rightArea: screen.auxiliaryTopRightArea, leftArea: screen.auxiliaryTopLeftArea)
        }
    }
}

struct DividerPlan: Equatable {
    static let anchorLength: CGFloat = 16
    static let maximumPadding: CGFloat = 32
    let modern: Bool
    let count: Int
    let length: CGFloat

    init(displays: [Display], modern: Bool) {
        // 同一组状态项会复制到各屏。27 会忽略宽度（含间距）超过半屏的单项。
        let narrow = displays.map(\.frame.width).min() ?? 1440
        let span = displays.map(\.statusWidth).max() ?? 1440
        self.modern = modern
        if modern {
            length = max(1, floor(narrow / 2) - Self.maximumPadding)
            count = min(8, max(1, Int(ceil((span - 128) / length))))
        } else {
            length = max(10000, span + 100)
            count = 1
        }
    }

    // 27 从右向左排版。每个放得下的透明项都会把「更多图标」和实时活动向左推。
    // 让一项刚好放不下，只有剩余空间超过半屏时，才在它前面补一小段。
    func foldedLengths(displays: [Display], anchor: CGRect?, menuEnds: [String: CGFloat]) -> [CGFloat] {
        let fallback = Array(repeating: length, count: count)
        guard modern, count >= 2, let anchor, !anchor.isEmpty,
              let source = displays.first(where: { $0.menuRegion.contains(CGPoint(x: anchor.midX, y: anchor.midY)) }),
              let widest = displays.max(by: { $0.statusWidth < $1.statusWidth }) else { return fallback }
        let padding = anchor.width - Self.anchorLength
        let inset = source.frame.maxX - anchor.minX
        guard (0...Self.maximumPadding).contains(padding), inset >= anchor.width, inset < source.statusWidth else { return fallback }

        func availableSpace(on display: Display) -> CGFloat? {
            if display.hasCutout { return display.statusWidth - inset }
            guard let end = menuEnds[display.id], end > display.frame.minX, end < display.frame.maxX else { return nil }
            return display.frame.maxX - inset - end
        }

        // 同尺寸的两屏也可能显示不同的菜单。按余量较大的一屏计算，避免换焦点后大段在另一屏露出。
        let wideScreens = displays.filter { $0.statusWidth == widest.statusWidth }
        let standard = length + padding
        guard let room = wideScreens.compactMap(availableSpace).max(), room >= standard else { return fallback }

        // 窄屏会跳过超过半屏的项。试各屏能接受的最大宽度，在取整边界留一点余量。
        let limits = Set(displays.map { floor($0.frame.width / 2) - 1 })
        var best = fallback
        var bestGap = floor(room / standard) * standard
        for limit in limits.sorted(by: >) where limit > padding && limit <= widest.frame.width / 2 {
            var widths = Array(repeating: standard, count: count)
            var gap: CGFloat = 0
            if room < limit {
                widths[0] = limit
            } else {
                widths[1] = limit
                gap = max(padding + 1, ceil(room - limit) + 1)
                for display in displays {
                    let rest = widths.dropFirst().filter { $0 <= display.frame.width / 2 }.reduce(0, +)
                    gap = max(gap, ceil(display.statusWidth - inset - rest) + 1)
                    // 刘海屏和当前操作的屏幕原本能完全收紧时，补的这一段也应一起溢出。
                    if display.hasCutout || display.id == source.id,
                       let space = availableSpace(on: display), space < standard {
                        gap = max(gap, ceil(space) + 1)
                    }
                }
                widths[0] = gap
            }
            // 用最终尺寸逐屏复核。即使应用暂时撤掉整个菜单，收纳图标也不能漏出来。
            guard gap < bestGap, gap <= limit, displays.allSatisfy({ display in
                let covered = widths.filter { $0 <= display.frame.width / 2 }.reduce(0, +)
                return covered > display.statusWidth - inset
            }) else { continue }
            best = widths.map { $0 - padding }
            bestGap = gap
            if gap == 0 { break }
        }
        return best
    }

    // 27 会给放不下的超宽分隔项预留溢出按钮的位置，栏内展开时留下一段空白。
    // 宽度设为 0 仍占 16，所以始终隐藏区为空时整项移除，显示全部图标时再放回来。
    func needsHiddenDivider(showingAll: Bool, sectionEmpty: Bool) -> Bool {
        !modern || showingAll || !sectionEmpty
    }
}

struct AutoFold {
    var deadline: TimeInterval?

    mutating func reset(now: TimeInterval, delay: Int) {
        deadline = delay > 0 ? now + Double(delay) : nil
    }

    mutating func refreshIfPending(now: TimeInterval, delay: Int) {
        guard let deadline, now < deadline else { return }
        reset(now: now, delay: delay)
    }

    mutating func isDue(
        now: TimeInterval,
        delay: Int,
        busy: Bool,
        deferred: Bool = false,
        menuOpen: @autoclosure () -> Bool = false
    ) -> Bool {
        if busy { reset(now: now, delay: delay) }
        guard let deadline, now >= deadline else { return false }
        if deferred { return false }
        return !menuOpen()
    }
}
