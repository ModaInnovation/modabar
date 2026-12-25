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
    var hasExpandedHiddenDivider: Bool {
        Self.isModern && !folded && !showingAll && !hiddenItems.isEmpty
    }

    func rightmostVisibleHiddenFrame(on display: Display, primaryTop: CGFloat) -> CGRect? {
        hiddenItems.compactMap { item -> CGRect? in
            guard let window = item.button?.window,
                  !Self.isModern || window.occlusionState.contains(.visible),
                  !window.frame.isEmpty,
                  window.frame.intersects(display.menuRegion) else { return nil }
            return CGRect(
                x: window.frame.minX,
                y: primaryTop - window.frame.maxY,
                width: window.frame.width,
                height: window.frame.height
            )
        }.max { $0.minX < $1.minX }
    }

    func prepare(displays: [Display]) {
        let previousVisibility = StatusStripVisibility(folded: folded, showingAll: showingAll)
        let next = DividerPlan(displays: displays, modern: Self.isModern)
        guard next != plan else { return }
        plan = next
        let isColdStart = anchor == nil && items.isEmpty
        let count = next.count + 1
        if items.count > count {
            let anchorIndex = items.firstIndex(where: { $0 === anchor })
            let markerIndex = items.firstIndex(where: { $0 === marker })
            let toRemove = Self.indicesToRemove(
                count: items.count,
                targetCount: count,
                anchorIndex: anchorIndex,
                markerIndex: markerIndex
            )
            for index in toRemove {
                NSStatusBar.system.removeStatusItem(items.remove(at: index))
            }
        }
        if items.count < count {
            let existingNames = Set(items.compactMap(\.autosaveName))
            let newNames = Self.nextAvailableNames(
                existingNames: existingNames,
                targetCount: existingNames.count + (count - items.count)
            )
            let anchorName = anchor?.autosaveName
            let markerName = (marker !== anchor ? marker?.autosaveName : nil)
            var existingPositions: [String: Double] = [:]
            var lookupNames = Set(newNames)
            lookupNames.insert("modaBar.0")
            if let anchorName, !anchorName.isEmpty { lookupNames.insert(anchorName) }
            if let markerName, !markerName.isEmpty { lookupNames.insert(markerName) }
            for name in lookupNames {
                let key = "NSStatusItem Preferred Position " + name
                if let number = UserDefaults.standard.object(forKey: key) as? NSNumber {
                    existingPositions[name] = number.doubleValue
                }
            }
            let positionUpdates = Self.resolvePositionsForAddedNames(
                newNames,
                isColdStart: isColdStart,
                anchorName: anchorName,
                markerName: markerName,
                existingPositions: existingPositions,
                defaultBase: Double(displays.contains(where: \.hasCutout) ? 278 : 405)
            )
            for name in newNames {
                let key = "NSStatusItem Preferred Position " + name
                if let pos = positionUpdates[name] {
                    UserDefaults.standard.set(pos, forKey: key)
                }
                let item = NSStatusBar.system.statusItem(withLength: name == "modaBar.0" ? 16 : 2)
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
        }
        // 用户可能调过次序，换屏或缩减项数时沿用原来的入口。
        let names = items.map { $0.autosaveName ?? "" }
        let anchorIndex = items.firstIndex(where: { $0 === anchor })
        let markerIndex = items.firstIndex(where: { $0 === marker })
        var preferredPositions: [String: Double] = [:]
        for name in names where !name.isEmpty {
            let key = "NSStatusItem Preferred Position " + name
            if let number = UserDefaults.standard.object(forKey: key) as? NSNumber {
                preferredPositions[name] = number.doubleValue
            }
        }
        let selection = Self.selectAnchorAndMarker(
            names: names,
            currentAnchorIndex: anchorIndex,
            currentMarkerIndex: markerIndex,
            preferredPositions: preferredPositions
        )
        anchor = selection.anchorIndex.map { items[$0] }
        marker = selection.markerIndex.map { items[$0] }
        folded = previousVisibility.folded
        showingAll = previousVisibility.showingAll
        draw()
    }

    nonisolated static func indicesToRemove(
        count itemCount: Int,
        targetCount: Int,
        anchorIndex: Int?,
        markerIndex: Int?
    ) -> [Int] {
        guard itemCount > targetCount else { return [] }
        let needed = itemCount - max(0, targetCount)
        var removed: [Int] = []
        for index in stride(from: itemCount - 1, through: 0, by: -1) {
            guard removed.count < needed else { break }
            if index == anchorIndex || index == markerIndex { continue }
            removed.append(index)
        }
        if removed.count < needed, let markerIndex, (0..<itemCount).contains(markerIndex), markerIndex != anchorIndex {
            removed.append(markerIndex)
        }
        if removed.count < needed, let anchorIndex, (0..<itemCount).contains(anchorIndex) {
            removed.append(anchorIndex)
        }
        return removed.sorted(by: >)
    }

    nonisolated static func nextAvailableNames(
        existingNames: Set<String>,
        targetCount: Int,
        prefix: String = "modaBar."
    ) -> [String] {
        guard existingNames.count < targetCount else { return [] }
        var names: [String] = []
        var slot = 0
        while existingNames.count + names.count < targetCount {
            let candidate = "\(prefix)\(slot)"
            if !existingNames.contains(candidate) {
                names.append(candidate)
            }
            slot += 1
        }
        return names
    }

    nonisolated static func resolvePositionsForAddedNames(
        _ newNames: [String],
        isColdStart: Bool,
        anchorName: String?,
        markerName: String?,
        existingPositions: [String: Double],
        defaultBase: Double
    ) -> [String: Double] {
        guard !newNames.isEmpty else { return [:] }
        var updates: [String: Double] = [:]
        if isColdStart {
            let base = existingPositions["modaBar.0"] ?? defaultBase
            for (offset, name) in newNames.enumerated() {
                guard existingPositions[name] == nil else { continue }
                let slotIndex = Int(name.split(separator: ".").last ?? "") ?? offset
                updates[name] = base + Double(slotIndex)
            }
            return updates
        }
        // 已初始化状态栏增项时以当前 anchor/marker 为基准；Preferred Position 越小越靠右，
        // 填充槽位必须严格落在 (anchorPos, markerPos) 内，否则会顶出 < 或被 syncOrder() 劫持。
        let anchorPos = anchorName.flatMap { existingPositions[$0] } ?? defaultBase
        let rawMarkerPos = (markerName != nil && markerName != anchorName)
            ? markerName.flatMap { existingPositions[$0] }
            : nil
        let validMarkerPos = rawMarkerPos.flatMap { $0 > anchorPos ? $0 : nil }
        let total = newNames.count
        for (index, name) in newNames.enumerated() {
            if let existing = existingPositions[name] {
                let insideLower = existing > anchorPos
                let insideUpper = validMarkerPos.map { existing < $0 } ?? true
                if insideLower && insideUpper { continue }
            }
            if let markerPos = validMarkerPos {
                updates[name] = anchorPos + (markerPos - anchorPos) * Double(index + 1) / Double(total + 1)
            } else {
                updates[name] = anchorPos + Double(index + 1)
            }
        }
        return updates
    }

    nonisolated static func selectAnchorAndMarker(
        names: [String],
        currentAnchorIndex: Int?,
        currentMarkerIndex: Int?,
        preferredPositions: [String: Double]
    ) -> (anchorIndex: Int?, markerIndex: Int?) {
        guard !names.isEmpty else { return (nil, nil) }
        let resolvedAnchor: Int
        if let currentAnchorIndex, names.indices.contains(currentAnchorIndex) {
            resolvedAnchor = currentAnchorIndex
        } else {
            // NSStatusItem Preferred Position 越小越靠右，优先选最右端作为展开入口。
            resolvedAnchor = names.indices.min { lhs, rhs in
                switch (preferredPositions[names[lhs]], preferredPositions[names[rhs]]) {
                case (let l?, let r?): l == r ? lhs < rhs : l < r
                case (_?, nil): true
                case (nil, _?): false
                case (nil, nil): lhs < rhs
                }
            } ?? 0
        }
        let resolvedMarker: Int?
        if let currentMarkerIndex, names.indices.contains(currentMarkerIndex), currentMarkerIndex != resolvedAnchor {
            resolvedMarker = currentMarkerIndex
        } else {
            resolvedMarker = names.indices.filter { $0 != resolvedAnchor }.max { lhs, rhs in
                switch (preferredPositions[names[lhs]], preferredPositions[names[rhs]]) {
                case (let l?, let r?): l == r ? lhs < rhs : l < r
                case (_?, nil): false
                case (nil, _?): true
                case (nil, nil): lhs < rhs
                }
            }
        }
        return (resolvedAnchor, resolvedMarker)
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
