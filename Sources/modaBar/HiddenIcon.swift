import AppKit

/// 图标被隐藏或没放出时，应用里的按钮和菜单对象仍然有效。
/// 直接使用它们，不必先把图标放回顶部菜单栏，也就没有重排和等待。
@MainActor
final class HiddenIcon {
    static let shared = HiddenIcon()

    /// 应用怎样回应右键。直接按下按钮时应用收不到鼠标事件，一律当作左键，所以要先知道右键是否等同于左键。
    /// 没有记录的应用可能在右键时才生成菜单，仍需放出图标后真正点击。
    enum Habit: String {
        /// 菜单固定挂在图标上，左右键相同。
        case menu
        /// 只响应左键。
        case left
        /// 右键时才生成菜单，必须放出图标后真正点击。关闭后仍留着上一次的菜单，内容可能过期，不能直接读。
        case right
    }

    /// 已在真机确认的应用，首次使用也不必放出图标试探。
    nonisolated static let known: [String: Habit] = [
        "com.tencent.xinWeChat": .left, "com.electron.lark.helper": .left, "com.larksuite.larkApp.helper": .left,
        "com.youdao.YoudaoDict": .left, "com.modainnovation.modatile": .left, "com.adobe.acc.AdobeCreativeCloud": .left,
        "com.modainnovation.modapaste": .right, "com.wiheads.paste-setapp": .right, "com.wiheads.paste": .right,
        "com.google.Chrome": .right,
    ]
    private static let storageKey = "rightClickHabits.v1"

    private let defaults: UserDefaults
    private var habits: [String: String]
    private var menus: [String: (pid: pid_t, element: AXUIElement)] = [:]
    /// 已经查过图标上有没有菜单的进程，不必每次扫描都查。
    private var probed: [String: pid_t] = [:]

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        habits = defaults.dictionary(forKey: Self.storageKey) as? [String: String] ?? [:]
    }

    func habit(of key: String) -> Habit? {
        habits[key].flatMap(Habit.init) ?? Self.known[String(key.prefix { $0 != "/" })]
    }

    func remember(_ habit: Habit?, for key: String) {
        guard habits[key] != habit?.rawValue else { return }
        habits[key] = habit?.rawValue
        defaults.set(habits, forKey: Self.storageKey)
    }

    func remember(menu: AXUIElement, pid: pid_t, for key: String) {
        menus[key] = (pid, menu)
        remember(.menu, for: key)
    }

    /// 图标隐藏后应用就不再列出它们，所以在展开期间记住固定挂着的菜单，之后右键可以直接读取。
    func learn(_ entries: [MenuEntry]) async {
        let pending = entries.filter { entry in
            !entry.isOverflow && !entry.ambiguous && !entry.isSystem && ![.left, .right].contains(habit(of: entry.key))
                && menus[entry.key]?.pid != entry.pid && probed[entry.key] != entry.pid
        }
        guard !pending.isEmpty else { return }
        let groups = Array(Dictionary(grouping: pending, by: \.pid))
        let found = await AX.runOffMain(timeout: .seconds(4)) { () -> [(key: String, pid: pid_t, menu: AXUIElement?)] in
            let lock = NSLock()
            nonisolated(unsafe) var found: [(key: String, pid: pid_t, menu: AXUIElement?)] = []
            // 图标随时可能被收起，同时查询，不让响应慢的应用拖住其他应用。
            DispatchQueue.concurrentPerform(iterations: groups.count) { index in
                let (pid, entries) = groups[index]
                let icons = MenuMirror.icons(of: pid)
                for entry in entries {
                    guard let icon = Self.match(entry, among: icons) else { continue }
                    let menu = MenuMirror.menu(in: icon)
                    lock.withLock { found.append((entry.key, pid, menu)) }
                }
            }
            return found
        } ?? []
        for (key, pid, menu) in found {
            probed[key] = pid
            // 查询期间可能刚确认为右键时才生成菜单。
            if let menu, habit(of: key) != .right { remember(menu: menu, pid: pid, for: key) }
        }
        guard !found.isEmpty else { return }
        DiagnosticsCenter.shared.log(category: "click", event: "hidden_icon_learned", fields: [
            "menus": String(found.filter { $0.menu != nil }.count), "probed": String(found.count), "pending": String(pending.count),
        ])
    }

    /// `mirror` 为真时读出菜单并关闭原菜单，由调用方在第二菜单栏弹出。返回 `.none` 时没有打开任何界面，可以改用其他办法。
    func open(_ entry: MenuEntry, mirror: Bool, region: CGRect) async -> MenuMirror.Response {
        let bundle = entry.bundlePrefix
        guard !entry.ambiguous, !entry.isOverflow, !["", "com.apple.MenuBarAgent", "com.apple.controlcenter"].contains(bundle) else { return .none }
        let apps = NSRunningApplication.runningApplications(withBundleIdentifier: bundle)
        if mirror, let saved = menus[entry.key] {
            if apps.contains(where: { $0.processIdentifier == saved.pid }),
               let items = await AX.runOffMain(timeout: .seconds(1), { MenuMirror.read(saved.element) }) ?? nil,
               MenuMirror.hasEnabled(items) { return .menu(items) }
            menus[entry.key] = nil
        }
        // 系统无法单独放出的图标没有别的办法，按左键处理。
        let honored = MenuBarRoom.honors(apps.first?.bundleURL)
        guard let habit = habit(of: entry.key) ?? (honored ? nil : .left), habit != .right else { return .none }
        let pids = [entry.pid] + apps.map(\.processIdentifier).filter { $0 != entry.pid }
        let located = await AX.runOffMain(timeout: .seconds(1)) { () -> (pid: pid_t, button: AXUIElement)? in
            for pid in pids {
                if let button = Self.match(entry, among: Self.buttons(of: pid)) { return (pid, button) }
            }
            return nil
        } ?? nil
        guard let (pid, button) = located, !Task.isCancelled, let watch = await MenuWatch.begin(pid: pid) else { return .none }
        defer { watch.stop() }
        let tracking = await MenuTracking.begin(pid: pid, region: region)
        let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
        guard !Task.isCancelled else { return .none }

        // 菜单打开期间应用不会回应，单独排队，避免占住其他读取。
        var status: AXError?
        Task {
            status = await AX.runOffMain(timeout: .seconds(2), operationQueue: OperationQueue()) {
                AX.setTimeout(button, seconds: 1)
                return AXUIElementPerformAction(button, kAXPressAction as CFString)
            } ?? .cannotComplete
        }
        let deadline = ProcessInfo.processInfo.systemUptime + 0.6
        var reacted = false
        while watch.menu == nil, !reacted, ProcessInfo.processInfo.systemUptime < deadline {
            try? await Task.sleep(for: .milliseconds(5))
            if let status, status != .success, status != .cannotComplete { return .none }
            if status == .success {
                let window = await tracking.hasNewMenu()
                reacted = window || MenuMirror.broughtForward(pid, from: front)
            }
        }
        if let menu = watch.menu {
            guard mirror else { return .native }
            let items = await AX.runOffMain(timeout: .seconds(2)) { () -> [MirrorItem]? in
                // 含自绘控件的菜单读不全，保留应用自己的菜单。
                guard let items = MenuMirror.read(menu) else { return nil }
                AXUIElementPerformAction(menu, kAXCancelAction as CFString)
                return items
            } ?? nil
            guard let items else { return .native }
            if habit == .menu { remember(menu: menu, pid: pid, for: entry.key) }
            return .menu(items)
        }
        // 没有反应，或菜单换成了别的界面，说明记录已过时。下次改为放出图标后重新确认。
        if !reacted || habit == .menu { remember(nil, for: entry.key) }
        // 不能再点一次，以免把刚打开的界面关掉。系统无法放出的图标之后只会显示备用菜单，不会再点。
        return !reacted && mirror && entry.omitted && !honored ? .none : .native
    }

    nonisolated static func match(_ entry: MenuEntry, among elements: [AXUIElement]) -> AXUIElement? {
        guard elements.count > 1 else { return elements.first }
        let matches = elements.filter {
            guard let identifier = AX.identifier($0) else { return false }
            return entry.matchesIdentity(identifier: identifier, title: AX.read($0, kAXTitleAttribute) as? String ?? "")
        }
        return matches.count == 1 ? matches[0] : nil
    }

    private typealias Create = @convention(c) (CFData) -> Unmanaged<AXUIElement>?
    nonisolated private static let create: Create? = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "_AXUIElementCreateWithRemoteToken")
        .map { unsafeBitCast($0, to: Create.self) }

    /// 隐藏后应用不再列出图标，但按钮对象还在，可按编号逐个找到。状态栏按钮不属于任何窗口，上级为空或菜单栏。
    /// 接口未公开，缺失时返回空，按原有流程处理。
    /// ponytail: 只查前 1024 个编号，实测图标都在 100 以内，约 20 毫秒。
    nonisolated private static func buttons(of pid: pid_t) -> [AXUIElement] {
        guard let create else { return [] }
        var result: [AXUIElement] = []
        for id in UInt64(0)..<1024 {
            guard let element = create(token(pid: pid, id: id) as CFData)?.takeRetainedValue() else { continue }
            AX.setTimeout(element)
            var role: CFTypeRef?
            let status = AXUIElementCopyAttributeValue(element, kAXRoleAttribute as CFString, &role)
            // 应用没有回应，继续查只会逐个超时。
            if status == .cannotComplete { return [] }
            guard status == .success, role as? String == kAXButtonRole,
                  AX.read(element, kAXWindowAttribute) == nil, isStatusBar(AX.read(element, kAXParentAttribute)),
                  let height = AX.frame(element)?.height, height <= 50 else { continue }
            result.append(element)
        }
        return result
    }

    nonisolated private static func isStatusBar(_ parent: CFTypeRef?) -> Bool {
        guard let parent, CFGetTypeID(parent) == AXUIElementGetTypeID() else { return parent == nil }
        return AX.read(parent as! AXUIElement, kAXRoleAttribute) as? String == kAXMenuBarRole
    }

    nonisolated static func token(pid: pid_t, id: UInt64) -> Data {
        var data = Data()
        withUnsafeBytes(of: pid) { data.append(contentsOf: $0) }
        withUnsafeBytes(of: Int32(0)) { data.append(contentsOf: $0) }
        withUnsafeBytes(of: Int32(0x636f_636f)) { data.append(contentsOf: $0) }
        withUnsafeBytes(of: id) { data.append(contentsOf: $0) }
        return data
    }
}

/// 等待应用报告菜单已打开，从通知里得到菜单对象。
@MainActor
private final class MenuWatch {
    private(set) var menu: AXUIElement?
    private let observer: AXObserver

    private init(observer: AXObserver) { self.observer = observer }

    static func begin(pid: pid_t) async -> MenuWatch? {
        var observer: AXObserver?
        let callback: AXObserverCallback = { _, element, _, context in
            guard let context else { return }
            let watch = Unmanaged<MenuWatch>.fromOpaque(context).takeUnretainedValue()
            // 子菜单也会通知，只取第一个。
            MainActor.assumeIsolated { if watch.menu == nil { watch.menu = element } }
        }
        guard AXObserverCreate(pid, callback, &observer) == .success, let observer else { return nil }
        let watch = MenuWatch(observer: observer)
        let context = UInt(bitPattern: Unmanaged.passUnretained(watch).toOpaque())
        let added = await AX.runOffMain(timeout: .milliseconds(600)) {
            let app = AXUIElementCreateApplication(pid)
            AX.setTimeout(app)
            return AXObserverAddNotification(observer, app, kAXMenuOpenedNotification as CFString, UnsafeMutableRawPointer(bitPattern: context))
        }
        guard added == .success else { return nil }
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
        return watch
    }

    func stop() { CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes) }
}
