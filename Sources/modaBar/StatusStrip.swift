import AppKit

struct StatusStripVisibility: Equatable {
    let folded: Bool
    let showingAll: Bool

    init(folded: Bool, showingAll: Bool) {
        self.folded = folded
        self.showingAll = showingAll && !folded
    }
}

enum RecompactReference: String, Equatable {
    case anchor
    case marker
}

struct StatusStripDragSnapshot: Equatable {
    let rightEdgeOffsets: [String: CGFloat]
    let preferredPositions: [String: Double]
}

struct StripSplitMeasurement: Equatable {
    let markerX: CGFloat
    let anchorX: CGFloat

    func trappedItems(in entries: [MenuEntry]) -> [MenuEntry] {
        entries.filter {
            !$0.isOverflow && !$0.omitted && !$0.frame.isEmpty
                && $0.frame.midX > markerX + 1 && $0.frame.midX < anchorX - 1
        }
    }

    // 旧系统在副屏展开时，NSStatusItem 窗口仍可属于主屏。图标只能与投影到本屏的边界比较。
    func legacyPlacement(in entries: [MenuEntry], hasGap: Bool) -> StripPlacement {
        hasGap || !trappedItems(in: entries).isEmpty ? .split(.drawer, anchorX) : .aligned
    }
}

enum DividerGroup: String {
    case drawer, hidden
}

enum StripPlacement: Equatable {
    case aligned
    case unstable
    case split(DividerGroup, CGFloat)
}

// 分隔项向同一条边界靠拢，先移内侧，再移外侧。每步都只跨过图标，不交换分隔项的次序。
struct DividerMove: Equatable {
    let index: Int
    let destinationX: CGFloat
    let expectedMinX: CGFloat

    // 夹在分隔项之间的图标，以已确认的分区决定放在哪一侧。最左侧为始终隐藏区。
    static func boundary(for group: DividerGroup, frames: [CGRect], entries: [MenuEntry],
                         layout: IconLayout, marker: CGRect, restoring: Bool = false) -> CGFloat? {
        guard let first = frames.min(by: { $0.minX < $1.minX }),
              let last = frames.max(by: { $0.maxX < $1.maxX }) else { return nil }
        let between = entries.filter { $0.frame.midX > first.midX && $0.frame.midX < last.midX }
        if group == .hidden, restoring || !between.isEmpty {
            // 换屏后整组分隔也可能错位。只有现场仍是连续的两区时才整体平移，保留手动混排。
            // AX 读数在 @2x 屏上可能比窗口边界多半个点。
            let left = entries.filter { $0.frame.maxX <= marker.minX + 1 }
            let hidden = left.filter { layout.section(of: $0.key) == .hidden }
            let drawer = left.filter { layout.section(of: $0.key) == .drawer }
            let start = drawer.map(\.frame.minX).min() ?? marker.minX
            if hidden.count + drawer.count == left.count,
               let end = hidden.map(\.frame.maxX).max(), end <= start + 1 {
                if end > last.maxX + 5 { return min(end, start) }
                if !drawer.isEmpty && start < first.minX - 5 { return start }
            }
        }
        if group == .hidden, first.minX >= marker.minX {
            // 整组越过收纳区时，把分隔放回已保存的收纳项左侧，避免逐个挪动第三方图标。
            let drawer = entries.filter { $0.frame.maxX <= marker.minX + 1 && layout.section(of: $0.key) == .drawer }
            return drawer.map(\.frame.minX).min() ?? marker.minX
        }
        guard frames.count > 1 else { return nil }
        let upper = group == .hidden ? min(last.minX, marker.minX) : last.minX
        let gap = last.maxX - first.minX - frames.reduce(0) { $0 + $1.width }
        guard !between.isEmpty || gap > max(14, CGFloat(frames.count - 1) * 5)
                || last.maxX > marker.minX && group == .hidden else { return nil }
        let right = between.filter {
            let section = layout.section(of: $0.key) ?? $0.section
            return group == .hidden ? section != .hidden : section == .visible
        }
        if !right.isEmpty && right.count == between.count { return min(first.maxX, upper) }
        return min(right.map(\.frame.minX).min() ?? upper, upper)
    }

    static func plan(frames: [CGRect], boundary: CGFloat, region: CGRect, group: DividerGroup = .drawer) -> [DividerMove] {
        guard boundary.isFinite, let first = frames.first,
              frames.allSatisfy({ !$0.isEmpty && $0.width < 80 && abs($0.midY - first.midY) < 3
                  && $0.minX >= region.minX && $0.maxX <= region.maxX
                  && region.contains(CGPoint(x: $0.midX, y: $0.midY))
                  && ($0.maxX <= boundary + 1 || $0.minX >= boundary - 1) }),
              let order = StatusStrip.rightToLeft(frames),
              let right = order.first, group == .hidden || boundary <= frames[right].minX + 1,
              region.contains(CGPoint(x: boundary, y: first.midY)) else { return [] }
        var moves: [DividerMove] = []
        var edge = boundary
        for index in order where frames[index].midX < boundary {
            let frame = frames[index]
            if edge - frame.maxX > 5 {
                edge -= frame.width
                moves.append(DividerMove(index: index, destinationX: edge + frame.width - 2, expectedMinX: edge))
            } else {
                edge = frame.minX
            }
        }
        edge = boundary
        for index in order.reversed() where frames[index].midX >= boundary {
            let frame = frames[index]
            if frame.minX - edge > 5 {
                moves.append(DividerMove(index: index, destinationX: edge + 2, expectedMinX: edge))
                edge += frame.width
            } else {
                edge = frame.maxX
            }
        }
        guard moves.allSatisfy({ $0.expectedMinX >= region.minX
            && $0.expectedMinX + frames[$0.index].width <= region.maxX }) else { return [] }
        return moves
    }
}

struct RecompactGuard: Equatable {
    let cooldown: TimeInterval
    let maxAttempts: Int
    private(set) var attempts = 0
    private(set) var lastAttemptAt: TimeInterval?

    init(cooldown: TimeInterval = 5, maxAttempts: Int = 3) {
        self.cooldown = cooldown
        self.maxAttempts = maxAttempts
    }

    mutating func canAttempt(now: TimeInterval) -> Bool {
        if attempts >= maxAttempts { return false }
        if let lastAttemptAt, now - lastAttemptAt < cooldown { return false }
        attempts += 1
        lastAttemptAt = now
        return true
    }

    mutating func reset() {
        attempts = 0
        lastAttemptAt = nil
    }
}

@MainActor
final class StatusStrip: NSObject {
    private var items: [NSStatusItem] = []
    private var hiddenItems: [NSStatusItem] = []
    private var hiddenPrepared = false
    private var defaultHighlightsBy: NSCell.StyleMask?
    private var recompactGuard = RecompactGuard()
    private(set) var isAligning = false
    private var retiredNames = Set<String>()
    private(set) var lastObservedTrappedCount = 0
    private(set) var lastObservedSplit = false
    var hiddenSectionEmpty = false {
        didSet { if hiddenSectionEmpty != oldValue { draw() } }
    }
    private(set) var showingAll = false
    private var plan: DividerPlan?
    private var displays: [Display] = []
    private var menuEnds: [String: CGFloat] = [:]
    private var orderedDividers: [NSStatusItem] = []
    private(set) var folded = false
    /// 收起时可用的系统名单。为空时用宽分隔把图标挤出去。
    var allowance: (() -> MenuBarAllowance?)?
    var room = MenuBarRoom.shared
    private(set) var restricted = false
    var onRestricted: (() -> Void)?
    var panelCloseTitle: String? {
        didSet { if panelCloseTitle != oldValue { drawAnchor() } }
    }
    private(set) var anchor: NSStatusItem? {
        didSet {
            guard Self.isModern, oldValue !== anchor else { return }
            let center = NotificationCenter.default
            if let oldWindow = oldValue?.button?.window {
                center.removeObserver(self, name: nil, object: oldWindow)
            }
            guard let window = anchor?.button?.window else { return }
            for name in [NSWindow.didMoveNotification, NSWindow.didResizeNotification, NSWindow.didChangeScreenNotification] {
                center.addObserver(self, selector: #selector(anchorChanged(_:)), name: name, object: window)
            }
            resumeAnchorRead()
        }
    }
    private(set) var marker: NSStatusItem?
    var onClick: ((NSEvent?) -> Void)?
    var onMenuGeometryChanged: (() -> Void)?
    private var pendingAnchorRead: (() -> Void)?

    override init() {
        super.init()
        if Self.isModern {
            NotificationCenter.default.addObserver(self, selector: #selector(visibilityChanged(_:)),
                name: NSWindow.didChangeOcclusionStateNotification, object: nil)
        }
    }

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
        guard next != plan || self.displays != displays else { return }
        recompactGuard.reset()
        self.displays = displays
        menuEnds.removeAll()
        if next == plan {
            applyFoldedLengths()
            return
        }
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
            let occupiedNames = existingNames.union(retiredNames)
            let newNames = Self.nextAvailableNames(
                existingNames: occupiedNames,
                targetCount: occupiedNames.count + (count - items.count)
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
                let item = NSStatusBar.system.statusItem(withLength: name == "modaBar.0" ? DividerPlan.anchorLength : 2)
                item.autosaveName = name
                item.isVisible = true
                if let button = item.button {
                    if defaultHighlightsBy == nil, let cell = button.cell as? NSButtonCell {
                        defaultHighlightsBy = cell.highlightsBy
                    }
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
        // 折叠中接入显示器时，分隔窗口还在溢出区，先按已知的放置顺序关联新槽位。
        let order = Self.preferredDividerOrder(names: names, positions: preferredPositions,
            anchorIndex: selection.anchorIndex, markerIndex: selection.markerIndex)
        orderedDividers = order.map { items[$0] }
        folded = previousVisibility.folded
        showingAll = previousVisibility.showingAll
        draw()
    }

    nonisolated static func preferredDividerOrder(
        names: [String], positions: [String: Double], anchorIndex: Int?, markerIndex: Int?
    ) -> [Int] {
        let offsets = names.compactMap { positions[$0] }
        guard offsets.count == names.count, offsets.allSatisfy(\.isFinite), Set(offsets).count == names.count else { return [] }
        let order = names.indices.sorted { offsets[$0] < offsets[$1] }
        guard order.first == anchorIndex, order.last == markerIndex else { return [] }
        return Array(order.dropFirst())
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
                updates[name] = base + Double(offset)
            }
            return updates
        }
        // 已初始化状态栏增项时以当前 anchor/marker 为基准；Preferred Position 越小越靠右，
        // 新增填充槽位必须紧密贴靠 anchor 且严格落在 (anchorPos, markerPos) 内，避免散落在第三方图标之间。
        let anchorPos = anchorName.flatMap { existingPositions[$0] } ?? defaultBase
        let rawMarkerPos = (markerName != nil && markerName != anchorName)
            ? markerName.flatMap { existingPositions[$0] }
            : nil
        let validMarkerPos = rawMarkerPos.flatMap { $0 > anchorPos ? $0 : nil }
        let step: Double
        if let markerPos = validMarkerPos {
            step = min(1.0, (markerPos - anchorPos) / Double(newNames.count + 1))
        } else {
            step = 1.0
        }
        for (index, name) in newNames.enumerated() {
            updates[name] = anchorPos + step * Double(index + 1)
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
            if let button = item.button {
                if defaultHighlightsBy == nil, let cell = button.cell as? NSButtonCell {
                    defaultHighlightsBy = cell.highlightsBy
                }
                button.setAccessibilityIdentifier(name)
            }
            hiddenItems.append(item)
        }
    }

    func remove() {
        restricted = false
        room.unfold()
        pendingAnchorRead = nil
        for item in items + hiddenItems { NSStatusBar.system.removeStatusItem(item) }
        items.removeAll()
        hiddenItems.removeAll()
        hiddenPrepared = false
        showingAll = false
        anchor = nil
        marker = nil
        folded = false
        plan = nil
        displays.removeAll()
        menuEnds.removeAll()
        orderedDividers.removeAll()
        recompactGuard.reset()
        lastObservedTrappedCount = 0
        lastObservedSplit = false
    }

    func recordObservedSplit(trappedCount: Int, split: Bool) {
        lastObservedTrappedCount = trappedCount
        lastObservedSplit = split
        if !split { recompactGuard.reset() }
    }

    func observeSplit(_ bounds: StripSplitMeasurement, entries: [MenuEntry], layout: IconLayout,
                      restoring: Bool = false) -> StripPlacement {
        guard let markerFrame, let main = measurableFrames(.drawer) else { return .unstable }
        let trapped = bounds.trappedItems(in: entries)
        if !Self.isModern {
            let placement = bounds.legacyPlacement(in: entries, hasGap: hasTrappedGap())
            recordObservedSplit(trappedCount: trapped.count, split: placement != .aligned)
            return placement
        }
        let hidden: [CGRect]
        if showingAll && !hiddenItems.isEmpty {
            guard let frames = measurableFrames(.hidden) else { return .unstable }
            hidden = frames
        } else {
            hidden = []
        }
        // 展开和换屏时，AX 分组与窗口可能分别属于前后两帧。重叠的读数不能用于排序。
        let frames = main + hidden
        guard Self.rightToLeft(frames) != nil,
              !entries.contains(where: { item in
                  frames.contains { min($0.maxX, item.frame.maxX) - max($0.minX, item.frame.minX) > 1 }
              }) else { return .unstable }
        for (group, frames) in [(DividerGroup.hidden, hidden), (.drawer, main)] {
            if let edge = DividerMove.boundary(for: group, frames: frames, entries: entries, layout: layout,
                                               marker: markerFrame, restoring: restoring) {
                recordObservedSplit(trappedCount: trapped.count, split: true)
                return .split(group, edge)
            }
        }
        recordObservedSplit(trappedCount: 0, split: false)
        return .aligned
    }

    func resetRecompactGuard() {
        recompactGuard.reset()
    }

    nonisolated static func rightEdgeOffset(of frame: CGRect?, displays: [Display]) -> CGFloat? {
        guard let frame, !frame.isEmpty,
              let display = displays.first(where: { $0.menuRegion.intersects(frame) }) else { return nil }
        return display.frame.maxX - frame.midX
    }

    func captureDragSnapshot(displays: [Display], defaults: UserDefaults = .standard) -> StatusStripDragSnapshot {
        var offsets: [String: CGFloat] = [:]
        var preferredPositions: [String: Double] = [:]
        for item in items {
            guard let name = item.autosaveName, !name.isEmpty else { continue }
            if let window = item.button?.window, window.screen != nil,
               let offset = Self.rightEdgeOffset(of: window.frame, displays: displays) {
                offsets[name] = offset
            }
            let key = "NSStatusItem Preferred Position " + name
            if let number = defaults.object(forKey: key) as? NSNumber {
                preferredPositions[name] = number.doubleValue
            }
        }
        return StatusStripDragSnapshot(rightEdgeOffsets: offsets, preferredPositions: preferredPositions)
    }

    static func configureButtonInteraction(
        _ button: NSButton,
        clickable: Bool,
        target: AnyObject?,
        action: Selector?,
        defaultHighlightsBy: NSCell.StyleMask? = nil
    ) {
        button.isEnabled = true
        if clickable {
            button.target = target
            button.action = action
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
            if let cell = button.cell as? NSButtonCell {
                cell.highlightsBy = defaultHighlightsBy ?? [.contentsCellMask, .changeBackgroundCellMask]
            }
        } else {
            button.target = nil
            button.action = nil
            if let cell = button.cell as? NSButtonCell {
                cell.highlightsBy = []
            }
        }
    }

    static func shouldHandleClick(sender: Any?, anchorButton: NSButton?) -> Bool {
        guard let anchorButton, let button = sender as? NSButton else { return false }
        return button === anchorButton
    }

    nonisolated static func hasTrappedGap(
        frames: [CGRect],
        anchorIndex: Int,
        markerIndex: Int,
        shown: [Bool] = [],
        screenIDs: [String] = [],
        perGapTolerance: CGFloat = 5
    ) -> Bool {
        guard frames.count >= 2,
              frames.indices.contains(anchorIndex),
              frames.indices.contains(markerIndex),
              anchorIndex != markerIndex else { return false }
        if !shown.isEmpty {
            guard shown.count == frames.count, shown.allSatisfy({ $0 }) else { return false }
        }
        if !screenIDs.isEmpty {
            guard screenIDs.count == frames.count,
                  let firstScreenID = screenIDs.first,
                  !firstScreenID.isEmpty,
                  screenIDs.allSatisfy({ $0 == firstScreenID }) else { return false }
        }
        guard frames.allSatisfy({ !$0.isEmpty && $0.width < 80 }),
              let first = frames.first,
              frames.allSatisfy({ abs($0.midY - first.midY) < 3 }) else { return false }
        let anchor = frames[anchorIndex]
        let marker = frames[markerIndex]
        guard marker.maxX <= anchor.minX + 1 else { return false }
        let betweenFillers = frames.indices.filter {
            $0 != anchorIndex && $0 != markerIndex
                && frames[$0].midX > marker.midX && frames[$0].midX < anchor.midX
        }
        let fillerWidth = betweenFillers.reduce(CGFloat.zero) { $0 + frames[$1].width }
        let tolerance = max(14, CGFloat(betweenFillers.count + 1) * perGapTolerance)
        return anchor.minX - marker.maxX > fillerWidth + tolerance
    }

    private func measurableFrames(_ group: DividerGroup) -> [CGRect]? {
        let buttons = group == .drawer ? items : hiddenItems
        guard !folded, !buttons.isEmpty, let screen = anchor?.button?.window?.screen,
              let anchorFrame, let markerFrame, markerFrame.maxX <= anchorFrame.minX + 1 else { return nil }
        var frames: [CGRect] = []
        for item in buttons {
            guard let window = item.button?.window, window.screen === screen,
                  !window.frame.isEmpty, window.frame.width < 80, abs(window.frame.midY - anchorFrame.midY) < 3,
                  !Self.isModern || window.occlusionState.contains(.visible) else { return nil }
            frames.append(window.frame)
        }
        guard Self.rightToLeft(frames) != nil else { return nil }
        return frames
    }

    func hasValidGeometryForSplitCheck() -> Bool {
        measurableFrames(.drawer) != nil
    }

    func hasMoveBoundaries(needsHidden: Bool) -> Bool {
        guard let markerFrame, hasValidGeometryForSplitCheck(), !hasTrappedGap() else { return false }
        guard needsHidden else { return true }
        guard let hidden = measurableFrames(.hidden) else { return false }
        return hidden.allSatisfy { $0.maxX <= markerFrame.minX + 1 }
            && DividerMove.boundary(for: .hidden, frames: hidden, entries: [], layout: IconLayout(), marker: markerFrame) == nil
    }

    func hasTrappedGap() -> Bool {
        guard let frames = measurableFrames(.drawer),
              let right = items.firstIndex(where: { $0 === anchor }),
              let left = items.firstIndex(where: { $0 === marker }) else { return false }
        return Self.hasTrappedGap(frames: frames, anchorIndex: right, markerIndex: left)
    }

    nonisolated static func validatedSplitBoundaries(
        entries: [MenuEntry],
        channel: MenuScanChannel?,
        isModern: Bool,
        stripFolded: Bool,
        display: Display,
        displays: [Display],
        markerFrame: CGRect?,
        anchorFrame: CGRect?,
        markerVisible: Bool
    ) -> StripSplitMeasurement? {
        guard !stripFolded else { return nil }
        guard RestoreDecision.canUpdateCacheFromInlineScan(entries, channel: channel, isModern: isModern) else {
            return nil
        }
        guard let markerFrame, let anchorFrame,
              !markerFrame.isEmpty, !anchorFrame.isEmpty,
              markerFrame.width < 80, anchorFrame.width < 80 else {
            return nil
        }
        if isModern {
            guard markerVisible,
                  let markerDisplay = displays.first(where: { $0.menuRegion.intersects(markerFrame) }),
                  let anchorDisplay = displays.first(where: { $0.menuRegion.intersects(anchorFrame) }),
                  markerDisplay.id == display.id,
                  anchorDisplay.id == display.id else {
                return nil
            }
        }
        guard let markerX = display.anchorX(markerFrame, displays: displays),
              let anchorX = display.anchorX(anchorFrame, displays: displays),
              markerX < anchorX else {
            return nil
        }
        return StripSplitMeasurement(markerX: markerX, anchorX: anchorX)
    }

    nonisolated static func trappedItemCount(entries: [MenuEntry], markerX: CGFloat?, anchorX: CGFloat?) -> Int {
        guard let markerX, let anchorX, markerX < anchorX else { return 0 }
        return StripSplitMeasurement(markerX: markerX, anchorX: anchorX).trappedItems(in: entries).count
    }

    nonisolated static func recompactedPositions(
        names: [String],
        anchorName: String,
        markerName: String,
        reference: RecompactReference,
        existingPositions: [String: Double],
        defaultBase: Double
    ) -> [String: Double] {
        guard anchorName != markerName else { return [:] }
        let fillers = names.filter { $0 != anchorName && $0 != markerName }
        let ordered = [anchorName] + fillers + [markerName]
        let step = 0.1
        let base = existingPositions[reference == .anchor ? anchorName : markerName] ?? defaultBase
        let anchorBase = reference == .anchor
            ? max(0, base)
            : max(0, base - step * Double(ordered.count - 1))
        var updates: [String: Double] = [:]
        for (index, name) in ordered.enumerated() {
            updates[name] = anchorBase + step * Double(index)
        }
        return updates
    }

    nonisolated static func recompactReferenceAfterDrag(
        preOffsets: [String: CGFloat],
        anchorName: String?,
        anchorOffset: CGFloat?,
        markerName: String?,
        markerOffset: CGFloat?,
        threshold: CGFloat = 6
    ) -> RecompactReference {
        let anchorMove = anchorName.flatMap { name in
            guard let before = preOffsets[name], let after = anchorOffset else { return nil }
            return abs(after - before)
        } ?? 0
        let markerMove = markerName.flatMap { name in
            guard let before = preOffsets[name], let after = markerOffset else { return nil }
            return abs(after - before)
        } ?? 0
        if markerMove > threshold && markerMove > anchorMove { return .marker }
        return .anchor
    }

    nonisolated static func calibratedPreferredPosition(
        currentPref: Double?,
        preDragPref: Double?,
        preDragOffset: CGFloat?,
        liveOffset: CGFloat?,
        fallbackBase: Double
    ) -> Double {
        if let currentPref, let preDragPref, abs(currentPref - preDragPref) > 1 {
            return max(0, currentPref)
        }
        if let basePref = preDragPref ?? currentPref, let preDragOffset, let liveOffset {
            return max(0, basePref + Double(liveOffset - preDragOffset))
        }
        if let currentPref { return max(0, currentPref) }
        if let liveOffset { return max(0, Double(liveOffset)) }
        return fallbackBase
    }

    // MenuBarAgent 会在应用重启后沿用系统排序。只移动自己的按钮，逐步按实际窗口回读确认。
    func align(_ group: DividerGroup, at boundary: CGFloat, displays: [Display], source: String) async -> Bool {
        if !Self.isModern {
            guard group == .drawer, recompactGuard.canAttempt(now: ProcessInfo.processInfo.systemUptime) else { return false }
            return recreateFromPreferredPositions(around: .anchor, displays: displays)
        }
        guard !isAligning, MenuDrag.canBegin, MenuAccess.current() == .full,
              let top = displays.first?.frame.maxY, var frames = measurableFrames(group),
              let display = displays.first(where: { $0.menuRegion.intersects(frames[0]) }) else { return false }
        let region = display.statusRegion(primaryTop: top)
        let buttons = group == .drawer ? items : hiddenItems
        let quartzFrames = frames.map { CGRect(x: $0.minX, y: top - $0.maxY, width: $0.width, height: $0.height) }
        let moves = DividerMove.plan(frames: quartzFrames, boundary: boundary, region: region, group: group)
        guard !moves.isEmpty, recompactGuard.canAttempt(now: ProcessInfo.processInfo.systemUptime) else { return false }
        isAligning = true
        var completed = 0
        var confirmed = false
        defer {
            isAligning = false
            ScanSession.shared.invalidate(.geometryChanged)
            DiagnosticsCenter.shared.log(category: "strip", event: "strip_alignment", fields: [
                "source": source, "trappedCount": String(lastObservedTrappedCount),
                "group": group.rawValue, "planned": String(moves.count), "completed": String(completed),
                "confirmed": String(confirmed),
            ])
        }
        for move in moves {
            guard !Task.isCancelled, frames == measurableFrames(group),
                  let name = buttons[move.index].autosaveName,
                  let window = buttons[move.index].button?.window else { return false }
            let frame = frames[move.index]
            let start = CGPoint(x: frame.midX, y: top - frame.midY)
            let end = CGPoint(x: move.destinationX, y: start.y)
            guard region.contains(end) else { return false }
            await MenuDrag.moveDivider(named: name, from: start, to: end, expectedMinX: move.expectedMinX, window: window) {
                self.measurableFrames(group) == frames && Display.current() == displays
            }
            // 系统能先完成排序，再通知本进程的按钮窗口。只用松开后稳定的实际位置确认此步。
            frames[move.index].origin.x = move.expectedMinX
            guard let observed = await InteractionEngine.waitUntilStable(timeout: .milliseconds(650), read: { () -> [CGRect]? in
                guard let current = self.measurableFrames(group), current.count == frames.count,
                      zip(current, frames).allSatisfy({ abs($0.minX - $1.minX) <= 2 && $0.size == $1.size
                          && $0.minY == $1.minY }) else { return nil }
                return current
            }), observed == measurableFrames(group), Display.current() == displays else { return false }
            frames = observed
            completed += 1
        }
        syncOrder()
        guard let current = measurableFrames(group), let markerFrame else { return false }
        confirmed = DividerMove.boundary(for: group, frames: current, entries: [], layout: IconLayout(), marker: markerFrame) == nil
        if confirmed { recompactGuard.reset() }
        return confirmed
    }

    // 旧版 AppKit 使用原有的放置提示。27 上仅供基础模式在手动拖动后使用。
    func recreateFromPreferredPositions(
        around reference: RecompactReference,
        displays: [Display],
        preDrag: StatusStripDragSnapshot? = nil,
        defaults: UserDefaults = .standard
    ) -> Bool {
        guard !folded,
              items.count >= 2,
              let anchor,
              let marker,
              anchor !== marker,
              let anchorName = anchor.autosaveName, !anchorName.isEmpty,
              let markerName = marker.autosaveName, !markerName.isEmpty else { return false }
        let names = items.compactMap(\.autosaveName).filter { !$0.isEmpty }
        guard names.count == items.count else { return false }
        var existingPositions: [String: Double] = [:]
        for name in names {
            let key = "NSStatusItem Preferred Position " + name
            if let number = defaults.object(forKey: key) as? NSNumber {
                existingPositions[name] = number.doubleValue
            }
        }
        let refItem = reference == .anchor ? anchor : marker
        let refName = reference == .anchor ? anchorName : markerName
        let refFrame = refItem.button?.window?.frame
        let refLiveOffset = Self.rightEdgeOffset(of: refFrame, displays: displays)
        let defaultBase = Double(displays.contains(where: \.hasCutout) ? 278 : 405)
        let refPos = Self.calibratedPreferredPosition(
            currentPref: existingPositions[refName],
            preDragPref: preDrag?.preferredPositions[refName],
            preDragOffset: preDrag?.rightEdgeOffsets[refName],
            liveOffset: refLiveOffset,
            fallbackBase: defaultBase
        )
        // macOS 27 MenuBarAgent caches positions for previously dragged autosaveNames within a session
        // and does not flush dragged sort keys to UserDefaults; recreate all items with fresh slot names
        // so updated Preferred Positions take effect live without stranding icons against a cached item.
        let occupied = Set(names).union(retiredNames)
        let freshNames = Self.nextAvailableNames(
            existingNames: occupied,
            targetCount: occupied.count + names.count
        )
        guard freshNames.count == names.count else { return false }
        let newAnchorName = freshNames[0]
        let newMarkerName = freshNames[freshNames.count - 1]
        let updates = Self.recompactedPositions(
            names: freshNames,
            anchorName: newAnchorName,
            markerName: newMarkerName,
            reference: reference,
            existingPositions: [reference == .anchor ? newAnchorName : newMarkerName: refPos],
            defaultBase: defaultBase
        )
        guard updates.count == freshNames.count else { return false }
        for item in items {
            if let oldName = item.autosaveName, !oldName.isEmpty {
                retiredNames.insert(oldName)
                defaults.removeObject(forKey: "NSStatusItem Preferred Position " + oldName)
            }
            NSStatusBar.system.removeStatusItem(item)
        }
        // Persist contiguous canonical slots so the next launch boots directly at the healed strip.
        for (index, name) in freshNames.enumerated() {
            if let pos = updates[name] {
                defaults.set(pos, forKey: "NSStatusItem Preferred Position modaBar.\(index)")
                defaults.set(pos, forKey: "NSStatusItem Preferred Position " + name)
            }
        }
        var nextItems: [NSStatusItem] = []
        for name in freshNames {
            let item = NSStatusBar.system.statusItem(withLength: name == newAnchorName ? DividerPlan.anchorLength : 2)
            item.autosaveName = name
            item.isVisible = true
            if let button = item.button {
                if defaultHighlightsBy == nil, let cell = button.cell as? NSButtonCell {
                    defaultHighlightsBy = cell.highlightsBy
                }
                button.setAccessibilityIdentifier(name)
            }
            nextItems.append(item)
        }
        items = nextItems
        orderedDividers = Array(nextItems.dropFirst())
        self.anchor = nextItems.first { $0.autosaveName == newAnchorName }
        self.marker = nextItems.first { $0.autosaveName == newMarkerName }
        draw()
        return true
    }

    // 所有分隔项都可以 ⌘ 拖动，始终保留最右一项作为重新展开的入口。
    func syncOrder() {
        guard !folded, !items.isEmpty else { return }
        let placed = items.compactMap { item -> (NSStatusItem, CGRect, NSScreen)? in
            guard let window = item.button?.window, let screen = window.screen, window.frame.width > 0 else { return nil }
            return (item, window.frame, screen)
        }
        guard placed.count == items.count, let first = placed.first,
              placed.allSatisfy({ $0.2 === first.2 && abs($0.1.midY - first.1.midY) < 3 }) else { return }
        let shown = placed.map { !Self.isModern || $0.0.button?.window?.occlusionState.contains(.visible) == true }
        guard let order = Self.rightToLeft(placed.map(\.1), shown: shown), let right = order.first, let left = order.last else { return }
        if Self.isModern {
            // 刚展开时窗口可能仍报告上一次收起的宽度，等实际尺寸更新后再认定顺序。
            guard placed.allSatisfy({ $0.1.width <= $0.0.length + DividerPlan.maximumPadding }) else { return }
            let split = Self.hasTrappedGap(frames: placed.map(\.1), anchorIndex: right, markerIndex: left)
            orderedDividers = split ? [] : order.dropFirst().map { placed[$0].0 }
        }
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
    nonisolated static func rightToLeft(_ frames: [CGRect], shown: [Bool] = []) -> [Int]? {
        guard shown.allSatisfy({ $0 }) else { return nil }
        let order = frames.indices.sorted { frames[$0].midX > frames[$1].midX }
        guard zip(order, order.dropFirst()).allSatisfy({ frames[$0].minX >= frames[$1].maxX - 1 }) else { return nil }
        return order
    }

    func setFolded(_ value: Bool, revealHidden: Bool = false) {
        let all = !value && revealHidden
        guard !items.isEmpty else { return }
        guard value != folded || all != showingAll else {
            // 名单可能在上次收起后变化，如首次读取完成或打开了新应用。
            if folded, updateRestriction() { draw() }
            return
        }
        if value { syncOrder() }
        folded = value
        showingAll = all
        updateRestriction()
        draw()
    }

    /// 返回收起方式是否改变。
    @discardableResult
    private func updateRestriction() -> Bool {
        let previous = restricted
        restricted = folded && (allowance?()).map(room.fold) == true
        if !restricted { room.unfold() }
        if restricted { onRestricted?() }
        return restricted != previous
    }

    /// 系统拒绝限制时改用宽分隔，本次运行不再尝试。
    func abandonRestriction() {
        allowance = nil
        if folded, updateRestriction() { draw() }
    }

    func refreshLanguage() { draw() }

    // 首次授权或切换屏幕时，窗口可能已创建但尚未进入任何菜单栏。
    func whenAnchorVisible(_ read: @escaping () -> Void) {
        pendingAnchorRead = read
        resumeAnchorRead()
    }

    private func resumeAnchorRead() {
        guard let read = pendingAnchorRead, let window = anchor?.button?.window,
              window.occlusionState.contains(.visible),
              displays.contains(where: { $0.menuRegion.intersects(window.frame) }) else { return }
        pendingAnchorRead = nil
        Task { @MainActor in read() }
    }

    @objc private func anchorChanged(_ notification: Notification) {
        guard let window = notification.object as? NSWindow, window === anchor?.button?.window else { return }
        // 同一个应用在两屏之间切换时不会再次激活，菜单坐标却已换屏。
        if notification.name == NSWindow.didChangeScreenNotification { onMenuGeometryChanged?() }
        guard window.occlusionState.contains(.visible) else { return }
        resumeAnchorRead()
        applyFoldedLengths()
    }

    @objc private func visibilityChanged(_ notification: Notification) {
        guard let window = notification.object as? NSWindow, window.occlusionState.contains(.visible) else { return }
        if window === anchor?.button?.window {
            resumeAnchorRead()
            if folded { applyFoldedLengths() }
        } else if folded, !restricted, let plan,
                  orderedDividers.prefix(2).contains(where: { $0.button?.window === window && $0.length >= plan.length }) {
            // 同一应用切换文档也可能缩短菜单。大段重新露出时复用已有的防抖测量。
            onMenuGeometryChanged?()
        }
    }

    func updateMenuEnds(_ ends: [String: CGFloat], on screens: [Display]) {
        guard screens == displays else { return }
        // 辅助功能通常只返回当前活动屏的菜单，其他屏仍显示各自的应用菜单。
        if ends.isEmpty {
            menuEnds.removeAll()
        } else {
            menuEnds.merge(ends) { _, new in new }
        }
        applyFoldedLengths()
    }

    private func applyFoldedLengths() {
        guard folded, !restricted, let plan else { return }
        let canMeasure = orderedDividers.count == plan.count
            && anchor?.button?.window?.occlusionState.contains(.visible) == true
        let dividers = canMeasure ? orderedDividers : items.filter { $0 !== anchor }
        let lengths = plan.foldedLengths(displays: displays, anchor: canMeasure ? anchorFrame : nil, menuEnds: menuEnds)
        // 先让靠近收纳区的分隔项生效，避免逐个把图标推过整行。
        for (item, length) in zip(dividers, lengths).reversed() where item.length != length {
            item.length = length
        }
    }

    private func draw() {
        guard let plan else { return }
        syncHidden(plan)
        for (index, item) in hiddenItems.enumerated() {
            if let button = item.button {
                Self.configureButtonInteraction(
                    button,
                    clickable: false,
                    target: nil,
                    action: nil,
                    defaultHighlightsBy: defaultHighlightsBy
                )
            }
            item.button?.setAccessibilityLabel(tr("始终隐藏分隔线"))
            item.button?.toolTip = tr("始终隐藏区在双竖线左侧")
            if showingAll {
                item.length = index == 0 ? 9 : 2
                item.button?.image = index == 0 ? NSImage(systemSymbolName: "pause.fill", accessibilityDescription: tr("始终隐藏分隔线")) : Self.separator(edge: false)
            } else {
                item.button?.image = nil
                item.length = folded ? 1 : plan.length
            }
            Self.show(item, !(folded && restricted))
        }
        for item in items {
            guard let button = item.button else { continue }
            let title: String
            if item === anchor {
                item.length = DividerPlan.anchorLength
                Self.configureButtonInteraction(
                    button,
                    clickable: true,
                    target: self,
                    action: #selector(click(_:)),
                    defaultHighlightsBy: defaultHighlightsBy
                )
                drawAnchor()
                continue
            }
            Self.configureButtonInteraction(
                button,
                clickable: false,
                target: nil,
                action: nil,
                defaultHighlightsBy: defaultHighlightsBy
            )
            if folded {
                title = tr("分隔点")
                button.image = nil
                button.toolTip = nil
                if restricted { item.length = 1 }
            } else {
                let edge = item === marker
                title = edge ? tr("收纳区分隔线，按住 ⌘ 拖动图标到左边") : tr("分隔点")
                item.length = edge ? 5 : 2
                button.image = Self.separator(edge: edge)
                button.toolTip = title
            }
            button.setAccessibilityLabel(title)
            // 27 给每一项至少留 17 点。图标已由系统隐藏时撤掉分隔，否则箭头左侧留白，窄屏上还会把箭头挤进「更多图标」。
            Self.show(item, !(folded && restricted))
        }
        applyFoldedLengths()
    }

    /// 系统隐藏状态项时会删掉它的位置记录，再显示时放到最左侧。写回记录后，⌘ 拖动过的次序也能原样恢复。
    /// 隐藏标记也要清掉，否则收起时退出，下次启动创建状态项时系统会再删一次位置，箭头和分隔的次序就乱了。
    static func show(_ item: NSStatusItem, _ shown: Bool, defaults: UserDefaults = .standard) {
        guard item.isVisible != shown else { return }
        guard !shown else { item.isVisible = true; return }
        let name = item.autosaveName ?? ""
        let key = "NSStatusItem Preferred Position " + name
        guard let position = defaults.object(forKey: key) else { return }
        item.isVisible = false
        defaults.set(position, forKey: key)
        for flag in ["NSStatusItem Visible ", "NSStatusItem VisibleCC "] { defaults.removeObject(forKey: flag + name) }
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

    @objc private func click(_ sender: Any?) {
        guard let button = sender as? NSStatusBarButton,
              Self.shouldHandleClick(sender: button, anchorButton: anchor?.button) else { return }
        let event = NSApp.currentEvent
        if event?.modifierFlags.contains(.command) == true { return }
        onClick?(event)
    }
}
