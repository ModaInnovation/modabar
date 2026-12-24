import AppKit

struct StatusStripVisibility: Equatable {
    let folded: Bool
    let showingAll: Bool

    init(folded: Bool, showingAll: Bool) {
        self.folded = folded
        self.showingAll = showingAll && !folded
    }
}

@MainActor
final class StatusStrip: NSObject {
    private var items: [NSStatusItem] = []
    private var hiddenItems: [NSStatusItem] = []
    private var hiddenPrepared = false
    var hiddenSectionEmpty = false {
        didSet { if hiddenSectionEmpty != oldValue { draw() } }
    }
    private(set) var showingAll = false
    private var plan: DividerPlan?
    private(set) var folded = false
    var panelCloseTitle: String? {
        didSet { if panelCloseTitle != oldValue { drawAnchor() } }
    }
    private(set) var anchor: NSStatusItem?
    private var marker: NSStatusItem?
    var onClick: ((NSEvent?) -> Void)?

    var anchorFrame: CGRect? { anchor?.button?.window?.frame }
    var markerFrame: CGRect? { marker?.button?.window?.frame }
    var markerVisible: Bool { marker?.button?.window?.occlusionState.contains(.visible) == true }
    var hiddenFrame: CGRect? { hiddenItems.compactMap { $0.button?.window?.frame }.min { $0.minX < $1.minX } }
    var hiddenVisible: Bool {
        hiddenItems.compactMap { $0.button?.window }
            .min { $0.frame.minX < $1.frame.minX }?
            .occlusionState.contains(.visible) == true
    }

    func prepare(displays: [Display]) {
        let previousVisibility = StatusStripVisibility(folded: folded, showingAll: showingAll)
        let next = DividerPlan(displays: displays, modern: Self.isModern)
        guard next != plan else { return }
        plan = next
        let count = next.count + 1
        if items.count > count {
            for item in items.dropFirst(count) { NSStatusBar.system.removeStatusItem(item) }
            items.removeLast(items.count - count)
        }
        while items.count < count {
            let index = items.count
            let name = "modaBar.\(index)"
            let key = "NSStatusItem Preferred Position " + name
            if UserDefaults.standard.object(forKey: key) == nil {
                // 只写本应用首次放置的参考位置。后续 ⌘ 拖动由系统保存。
                let initial = UserDefaults.standard.object(forKey: "NSStatusItem Preferred Position modaBar.0") as? Int
                    ?? (displays.contains(where: \.hasCutout) ? 278 : 405)
                UserDefaults.standard.set(initial + index, forKey: key)
            }
            let item = NSStatusBar.system.statusItem(withLength: index == 0 ? 16 : 2)
            item.autosaveName = name
            item.isVisible = true
            if let button = item.button {
                button.target = self
                button.action = #selector(click)
                button.sendAction(on: [.leftMouseUp, .rightMouseUp])
                button.setAccessibilityIdentifier(name)
            }
            items.append(item)
        }
        // 用户可能调过次序，换屏时沿用原来的入口。
        if !items.contains(where: { $0 === anchor }) { anchor = items.first }
        marker = items.last { $0 !== anchor }
        folded = previousVisibility.folded
        showingAll = previousVisibility.showingAll
        draw()
    }

    func prepareHidden() {
        hiddenPrepared = true
        draw()
    }

    private func syncHidden(_ plan: DividerPlan) {
        guard hiddenPrepared else { return }
        guard plan.needsHiddenDivider(showingAll: showingAll, sectionEmpty: hiddenSectionEmpty) else {
            for (index, item) in hiddenItems.enumerated() {
                NSStatusBar.system.removeStatusItem(item)
                // 区内没有图标，下次放回最左侧，不沿用旧位置。
                UserDefaults.standard.removeObject(forKey: "NSStatusItem Preferred Position modaBar.hidden.\(index)")
            }
            hiddenItems.removeAll()
            return
        }
        while hiddenItems.count > plan.count {
            NSStatusBar.system.removeStatusItem(hiddenItems.removeLast())
        }
        while hiddenItems.count < plan.count {
            let index = hiddenItems.count
            let name = "modaBar.hidden.\(index)"
            let key = "NSStatusItem Preferred Position " + name
            if UserDefaults.standard.object(forKey: key) == nil {
                UserDefaults.standard.set(16000 + index, forKey: key)
            }
            let item = NSStatusBar.system.statusItem(withLength: 4)
            item.autosaveName = name
            item.isVisible = true
            item.button?.setAccessibilityIdentifier(name)
            item.button?.target = self
            item.button?.action = #selector(click)
            hiddenItems.append(item)
        }
    }

    func remove() {
        for item in items + hiddenItems { NSStatusBar.system.removeStatusItem(item) }
        items.removeAll()
        hiddenItems.removeAll()
        hiddenPrepared = false
        showingAll = false
        anchor = nil
        marker = nil
        folded = false
        plan = nil
    }

    // 所有分隔项都可以 ⌘ 拖动，始终保留最右一项作为重新展开的入口。
    func syncOrder() {
        guard !folded, !items.isEmpty else { return }
        let placed = items.compactMap { item -> (NSStatusItem, CGRect)? in
            guard let window = item.button?.window, window.screen != nil, window.frame.width > 0 else { return nil }
            return (item, window.frame)
        }
        guard placed.count == items.count, let first = placed.first,
              placed.allSatisfy({ abs($0.1.midY - first.1.midY) < 3 }) else { return }
        let shown = placed.map { !Self.isModern || $0.0.button?.window?.occlusionState.contains(.visible) == true }
        guard let order = Self.rightToLeft(placed.map(\.1), shown: shown), let right = order.first, let left = order.last else { return }
        if anchor !== placed[right].0 || marker !== placed[left].0 {
            anchor = placed[right].0
            marker = placed[left].0
            draw()
        }
    }

    nonisolated static var isModern: Bool {
        if #available(macOS 27, *) { true } else { false }
    }

    // 空间不足时，27 会把状态项叠在溢出按钮下，坐标不再反映真实次序。此时沿用已有的入口，否则收起后入口会被加宽的分隔项挤掉。
    // 27 也不更新没放出来的状态项的坐标。唤醒或换屏后旧坐标可能落在入口右侧，同样不能采信。
    static func rightToLeft(_ frames: [CGRect], shown: [Bool] = []) -> [Int]? {
        guard shown.allSatisfy({ $0 }) else { return nil }
        let order = frames.indices.sorted { frames[$0].midX > frames[$1].midX }
        guard zip(order, order.dropFirst()).allSatisfy({ frames[$0].minX >= frames[$1].maxX - 1 }) else { return nil }
        return order
    }

    func setFolded(_ value: Bool, revealHidden: Bool = false) {
        let all = !value && revealHidden
        guard !items.isEmpty, value != folded || all != showingAll else { return }
        if value { syncOrder() }
        folded = value
        showingAll = all
        draw()
    }

    func refreshLanguage() { draw() }

    private func draw() {
        guard let plan else { return }
        syncHidden(plan)
        for (index, item) in hiddenItems.enumerated() {
            item.button?.setAccessibilityLabel(tr("始终隐藏分隔线"))
            item.button?.toolTip = tr("始终隐藏区在双竖线左侧")
            if showingAll {
                item.length = index == 0 ? 9 : 2
                item.button?.image = index == 0 ? NSImage(systemSymbolName: "pause.fill", accessibilityDescription: tr("始终隐藏分隔线")) : Self.separator(edge: false)
            } else {
                item.button?.image = nil
                item.length = folded ? 1 : plan.length
            }
        }
        for item in items {
            guard let button = item.button else { continue }
            let title: String
            if item === anchor {
                item.length = 16
                drawAnchor()
                continue
            } else if folded {
                title = tr("展开收纳区")
                button.image = nil
                button.toolTip = nil
                item.length = plan.length
            } else {
                let edge = item === marker
                title = edge ? tr("收纳区分隔线，按住 ⌘ 拖动图标到左边") : tr("分隔点")
                item.length = edge ? 5 : 2
                button.image = Self.separator(edge: edge)
                button.toolTip = title
            }
            button.setAccessibilityLabel(title)
        }
    }

    private func drawAnchor() {
        guard let button = anchor?.button else { return }
        let title = panelCloseTitle ?? (folded ? tr("展开收纳区") : tr("收起左侧图标"))
        let symbol = panelCloseTitle != nil ? "chevron.up" : (folded ? "chevron.left" : "chevron.right")
        let image = NSImage(systemSymbolName: symbol, accessibilityDescription: title)
        button.image = image?.withSymbolConfiguration(.init(pointSize: 12, weight: .bold))
        button.toolTip = tr("modaBar · %@，右键打开菜单", title)
        button.setAccessibilityLabel(title)
    }

    private static func separator(edge: Bool) -> NSImage {
        let size = NSSize(width: 2, height: edge ? 14 : 2)
        let image = NSImage(size: size, flipped: false) { rect in
            NSColor.black.withAlphaComponent(edge ? 0.75 : 0.45).setFill()
            NSBezierPath(roundedRect: rect, xRadius: 1, yRadius: 1).fill()
            return true
        }
        image.isTemplate = true
        return image
    }

    @objc private func click() {
        let event = NSApp.currentEvent
        if event?.modifierFlags.contains(.command) == true { return }
        onClick?(event)
    }
}
