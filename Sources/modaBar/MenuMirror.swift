import AppKit

/// 从原应用读出的菜单项。菜单关闭后，这些对象仍可执行。
struct MirrorItem: Equatable, @unchecked Sendable {
    var element: AXUIElement?
    var title = ""
    var enabled = true
    var mark = ""
    var key = ""
    var modifiers = 0
    var children: [MirrorItem] = []

    var isSeparator: Bool { title.isEmpty && children.isEmpty }
}

/// 菜单窗口属于原应用，系统不允许移动。读出内容后在第二菜单栏的图标下方重新弹出，选中时交给原应用执行。
@MainActor
final class MenuMirror: NSObject {
    static let shared = MenuMirror()

    enum Response: Equatable {
        case menu([MirrorItem])
        case native
        case none
    }

    /// 上次定位用了第几份名单，写入诊断日志。
    private(set) var lastPlan = 0
    private var onPick: ((AXUIElement?) -> Void)?

    /// 直接向应用查询图标，不扫描菜单栏。多屏时系统只在当前活动的屏幕放出应用图标，它未必是第二菜单栏所在的屏幕。
    /// 没放出时请系统只显示这个应用，图标约 50 毫秒后就有对象可读。
    func locate(_ entry: MenuEntry, bars: [CGRect], room: MenuBarRoom) async -> MenuEntry? {
        guard !entry.ambiguous else { return nil }
        let bundle = entry.bundlePrefix
        let apps = NSRunningApplication.runningApplications(withBundleIdentifier: bundle)
        // 同一标识可能有多个进程，图标只属于其中一个。
        let pids = [entry.pid] + apps.map(\.processIdentifier).filter { $0 != entry.pid }
        let find: () async -> MenuEntry? = {
            await AX.runOffMain(timeout: .milliseconds(600)) { () -> MenuEntry? in
                // 不能用惰性序列取首项。它会读取两次，图标恰好在两次之间消失时会崩溃。
                for pid in pids {
                    if let found = Self.placed(entry, pid: pid, bars: bars) { return found }
                }
                return nil
            } ?? nil
        }
        let base = room.base
        // 已经放出，或正处于刚为它腾出的画面里。
        if base == nil || room.allowed.contains(bundle), let found = await find() { return found }
        guard !Task.isCancelled, MenuBarRoom.honors(apps.first?.bundleURL),
              let strict = MenuBarRoom.plans(target: bundle, visible: [], own: base == nil ? bundle : Bundle.main.bundleIdentifier ?? bundle).last
        else { return nil }
        // 收起时先在现有画面里补出目标，常驻图标保持不动。放不下时只留目标。
        var plans = [MenuBarAllowance(bundles: Set(strict))]
        if let base { plans.insert(MenuBarAllowance(bundles: base.bundles.union(strict), system: base.system), at: 0) }
        for (index, plan) in plans.enumerated() {
            lastPlan = index
            guard !Task.isCancelled, room.hold(plan) else { return nil }
            let deadline = ProcessInfo.processInfo.systemUptime + 0.8
            var previous: MenuEntry?
            while !Task.isCancelled, ProcessInfo.processInfo.systemUptime < deadline {
                try? await Task.sleep(for: .milliseconds(30))
                let found = await find()
                if let found, found.frame == previous?.frame { return found }
                if found != nil { room.arrived() }
                previous = found
            }
        }
        room.release()
        return nil
    }

    nonisolated private static func placed(_ entry: MenuEntry, pid: pid_t, bars: [CGRect]) -> MenuEntry? {
        let items = icons(of: pid).compactMap { element -> (element: AXUIElement, frame: CGRect)? in
            // 没放出的图标停在屏幕外。
            guard let frame = AX.frame(element) else { return nil }
            let center = CGPoint(x: frame.midX, y: frame.midY)
            guard bars.contains(where: { $0.contains(center) }) else { return nil }
            // 被系统隐藏后，应用仍会报告原来的坐标，需要确认那里确实是这个应用。
            var owner: pid_t = 0
            guard let hit = AX.elementAtPosition(center, timeout: AX.systemWideTimeout).1,
                  AXUIElementGetPid(hit, &owner) == .success, owner == pid else { return nil }
            return (element, frame)
        }
        let matches = items.filter {
            guard let identifier = AX.identifier($0.element) else { return false }
            return entry.matchesIdentity(identifier: identifier, title: AX.read($0.element, kAXTitleAttribute) as? String ?? "")
        }
        guard let target = matches.count == 1 ? matches[0] : (entry.key.hasSuffix("/") && items.count == 1 ? items[0] : nil) else { return nil }
        return MenuEntry(id: entry.id, pid: pid, name: entry.name, systemSymbol: entry.systemSymbol, frame: target.frame, element: target.element,
                         isOverflow: false, inDrawer: entry.inDrawer, key: entry.key, canMove: entry.canMove, reading: entry.reading)
    }

    nonisolated static func icons(of pid: pid_t) -> [AXUIElement] {
        guard let bar = AX.read(AXUIElementCreateApplication(pid), kAXExtrasMenuBarAttribute),
              CFGetTypeID(bar) == AXUIElementGetTypeID() else { return [] }
        return AX.children(bar as! AXUIElement)
    }

    /// 菜单一直挂在图标上时直接读出，不需要点击，原菜单也不会出现。
    func attached(to item: MenuEntry) async -> [MirrorItem]? {
        guard HiddenIcon.shared.habit(of: item.key) != .right else { return nil }
        // `locate` 返回的就是应用自己的图标对象。
        let icon = item.element
        let result = await AX.runOffMain(timeout: .seconds(3)) { () -> (alive: Bool, menu: AXUIElement?, items: [MirrorItem]?) in
            guard let menu = Self.menu(in: icon) else { return (AX.identifier(icon) != nil, nil, nil) }
            return (true, menu, Self.read(menu))
        }
        if let menu = result?.menu {
            HiddenIcon.shared.remember(menu: menu, pid: item.pid, for: item.key)
        } else if result?.alive == true {
            HiddenIcon.shared.remember(.right, for: item.key)
        }
        // 应用换过菜单后，旧菜单项找不到执行对象，会全部变成停用。
        guard let items = result?.items, Self.hasEnabled(items) else { return nil }
        return items
    }

    nonisolated static func hasEnabled(_ items: [MirrorItem]) -> Bool {
        items.contains { !$0.isSeparator && $0.enabled && ($0.children.isEmpty || hasEnabled($0.children)) }
    }

    /// 点击后等应用回应。`mirror` 为真且内容能完整读出时，关闭原菜单并返回内容，否则保留原应用自己的界面。
    static func response(to item: MenuEntry, tracking: MenuTracking, front: pid_t?, mirror: Bool,
                         timeout: TimeInterval = 0.6) async -> Response {
        var deadline = ProcessInfo.processInfo.systemUptime + timeout
        var appeared = false
        while !Task.isCancelled {
            let pid = item.pid, frame = item.frame
            let opened = await AX.runOffMain(timeout: .seconds(3)) { () -> (open: Bool, items: [MirrorItem]?) in
                guard let menu = menu(of: pid, at: frame), (AX.frame(menu)?.height ?? 0) > 1 else { return (false, nil) }
                guard mirror, let items = read(menu) else { return (true, nil) }
                AXUIElementPerformAction(menu, kAXCancelAction as CFString)
                return (true, items)
            }
            if let opened, opened.open { return opened.items.map(Response.menu) ?? .native }
            if !appeared {
                let window = await tracking.hasNewMenu()
                if window || broughtForward(item.pid, from: front) {
                    // 窗口先于辅助功能对象出现，再给菜单一点时间。
                    appeared = true
                    deadline = ProcessInfo.processInfo.systemUptime + 0.25
                }
            }
            guard ProcessInfo.processInfo.systemUptime < deadline else { return appeared ? .native : .none }
            try? await Task.sleep(for: .milliseconds(15))
        }
        return .none
    }

    /// 点击后切到了图标所属的应用。其他应用恰好来到前台不算。
    static func broughtForward(_ pid: pid_t, from previous: pid_t?) -> Bool {
        guard let front = NSWorkspace.shared.frontmostApplication?.processIdentifier, front != previous else { return false }
        return front == pid || AppOwner.host(of: front)?.url == AppOwner.host(of: pid)?.url
    }

    /// 扫描到的是系统菜单栏里的代理，菜单挂在应用自己的图标对象上，两者按位置对应。
    /// 有些应用的菜单对象一直存在，关闭时尺寸为零。
    nonisolated private static func menu(of pid: pid_t, at frame: CGRect) -> AXUIElement? {
        for icon in icons(of: pid) where AX.frame(icon).map({ abs($0.midX - frame.midX) <= 4 }) == true {
            if let menu = menu(in: icon) { return menu }
        }
        return nil
    }

    nonisolated static func menu(in icon: AXUIElement) -> AXUIElement? {
        AX.children(icon).first { AX.read($0, kAXRoleAttribute) as? String == kAXMenuRole }
    }

    /// 含自绘控件的菜单无法完整重现，返回空值。
    nonisolated static func read(_ menu: AXUIElement, depth: Int = 0) -> [MirrorItem]? {
        var result: [MirrorItem] = []
        let elements = AX.children(menu)
        for (index, element) in elements.enumerated() {
            guard AX.read(element, kAXRoleAttribute) as? String == kAXMenuItemRole else { return nil }
            var item = MirrorItem(element: element)
            item.title = AX.read(element, kAXTitleAttribute) as? String ?? ""
            let children = AX.children(element)
            if item.title.isEmpty {
                // 分隔线总是停用，自绘控件则是启用或带有子对象。上下文菜单末尾有一个系统占位项，不显示。
                guard children.isEmpty,
                      index == elements.count - 1 || AX.read(element, kAXEnabledAttribute) as? Bool == false else { return nil }
            } else {
                item.enabled = AX.read(element, kAXEnabledAttribute) as? Bool ?? true
                item.mark = AX.read(element, kAXMenuItemMarkCharAttribute) as? String ?? ""
                item.key = AX.read(element, kAXMenuItemCmdCharAttribute) as? String ?? ""
                item.modifiers = AX.read(element, kAXMenuItemCmdModifiersAttribute) as? Int ?? 0
                if depth < 4, let submenu = children.first(where: { AX.read($0, kAXRoleAttribute) as? String == kAXMenuRole }) {
                    item.children = read(submenu, depth: depth + 1) ?? []
                }
            }
            result.append(item)
        }
        return result.contains { !$0.isSeparator } ? result : nil
    }

    func menu(_ items: [MirrorItem]) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        for (index, source) in items.enumerated() {
            if source.isSeparator {
                // 末尾和连续的空项是系统占位，不显示。
                if index + 1 < items.count, let last = menu.items.last, !last.isSeparatorItem { menu.addItem(.separator()) }
                continue
            }
            let item = menu.addItem(withTitle: source.title, action: #selector(pick(_:)), keyEquivalent: source.key.lowercased())
            item.target = self
            item.isEnabled = source.enabled
            item.representedObject = source.element
            switch source.mark {
            case "": item.state = .off
            case "-", "–", "•": item.state = .mixed
            default: item.state = .on
            }
            // 辅助功能用 1、2、4 表示 Shift、Option、Control，8 表示没有 Command。
            var flags: NSEvent.ModifierFlags = source.modifiers & 8 == 0 ? .command : []
            if source.modifiers & 1 != 0 { flags.insert(.shift) }
            if source.modifiers & 2 != 0 { flags.insert(.option) }
            if source.modifiers & 4 != 0 { flags.insert(.control) }
            item.keyEquivalentModifierMask = flags
            if !source.children.isEmpty {
                item.action = nil
                item.submenu = self.menu(source.children)
            }
        }
        if menu.items.last?.isSeparatorItem == true { menu.removeItem(at: menu.items.count - 1) }
        return menu
    }

    /// 阻塞到菜单关闭。
    func popUp(_ items: [MirrorItem], at point: CGPoint, onPick: @escaping (AXUIElement?) -> Void) {
        self.onPick = onPick
        menu(items).popUp(positioning: nil, at: point, in: nil)
    }

    @objc private func pick(_ sender: NSMenuItem) {
        onPick?(sender.representedObject.map { $0 as! AXUIElement })
        onPick = nil
    }
}
