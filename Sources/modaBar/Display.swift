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
        knownNonHiddenKeys: Set<String> = []
    ) -> Bool {
        let hasOverflow = entries.contains(where: \.isOverflow)
        let hasVisibleObscured = entries.contains { !$0.isOverflow && !$0.alwaysHidden && $0.obscured }
        let hasAnyObscured = entries.contains(where: \.obscured)

        if hasHiddenDivider {
            if hasVisibleObscured { return true }
            if hasOverflow && !knownNonHiddenKeys.isEmpty {
                let present = Set(entries.compactMap { entry -> String? in
                    guard !entry.isOverflow && !entry.alwaysHidden && !entry.key.isEmpty else { return nil }
                    return entry.key
                })
                if !knownNonHiddenKeys.isSubset(of: present) { return true }
            }
        } else if hasOverflow || hasAnyObscured {
            return true
        }

        let safe = statusRegion(primaryTop: primaryTop)
        let left = max(safe.minX, menuEnd ?? safe.minX)
        let items = entries.filter { !$0.alwaysHidden && !$0.isOverflow }
        guard let first = items.map(\.frame.minX).min() else { return hasOverflow }
        let required = items.reduce(CGFloat.zero) { $0 + $1.frame.width }
        return first < left + 8 || required + 8 > safe.maxX - left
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
    let modern: Bool
    let count: Int
    let length: CGFloat

    init(displays: [Display], modern: Bool) {
        // 同一组状态项会复制到各屏。27 会忽略宽度（含间距）超过半屏的单项。
        let narrow = displays.map(\.frame.width).min() ?? 1440
        let span = displays.map(\.statusWidth).max() ?? 1440
        self.modern = modern
        if modern {
            length = max(1, floor(narrow / 2) - 32)
            count = min(8, max(1, Int(ceil((span - 128) / length))))
        } else {
            length = max(10000, span + 100)
            count = 1
        }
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

    mutating func isDue(now: TimeInterval, delay: Int, busy: Bool) -> Bool {
        if busy { reset(now: now, delay: delay) }
        guard let deadline else { return false }
        return now >= deadline
    }
}
