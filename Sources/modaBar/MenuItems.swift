import AppKit
import CryptoKit

struct MenuEntry: Identifiable {
    var id = UUID()
    let pid: pid_t
    let name: String
    let systemSymbol: String?
    let frame: CGRect
    let element: AXUIElement
    let isOverflow: Bool
    var inDrawer: Bool
    var key = ""
    var alwaysHidden = false
    var isSystem = false
    var canMove = false
    var detail = ""
    var reading: LiveReadingIdentity?
    var metric: String?
    var obscured = false
    var overflowExpanded = false
    var recovered = false
    // 系统空间不足时略掉的图标。只有保存的身份，没有可点击的菜单栏对象。
    var omitted = false
    var ephemeral = false
    var ambiguous = false
    // 补回的图标每次重新生成，用固定标识避免界面把它当成新图标而丢失悬停状态。
    static func stableID(_ key: String) -> UUID {
        Insecure.MD5.hash(data: Data(key.utf8)).withUnsafeBytes { UUID(uuid: $0.loadUnaligned(as: uuid_t.self)) }
    }
    var canLink: Bool {
        !key.isEmpty && !ambiguous && !isOverflow && (canMove || (isSystem && !key.hasSuffix("/")))
    }
    var section: MenuSection { alwaysHidden ? .hidden : (inDrawer ? .drawer : .visible) }
    var showsInDrawer: Bool { !alwaysHidden && (inDrawer || obscured) }

    // 缓存中只保留原始名称。应用自己的标题和系统项目在显示时按当前语言生成。
    var displayName: String {
        if let reading { return LiveReadingRegistry.shared.displayName(for: reading) }
        if isOverflow { return tr("更多图标") }
        if let systemSymbol, let title = MenuReader.systemTitle(systemSymbol) { return title }
        return isSystem && name.isEmpty ? tr("系统菜单") : name
    }

    var shortName: String {
        if let reading { return LiveReadingRegistry.shared.shortName(for: reading) }
        let title = displayName
        return title.components(separatedBy: " · ").first ?? title
    }

    var icon: NSImage? {
        guard let app = NSRunningApplication(processIdentifier: pid) else { return nil }
        return AppOwner.url(of: app).map { NSWorkspace.shared.icon(forFile: $0.path) } ?? app.icon
    }

    // MenuBarAgent 的外层分组对应实际绘制区域，内层按钮的命中区域可能越过边界。
    var artworkGroup: AXUIElement?
    var currentFrame: CGRect? { AX.frame(artworkGroup ?? element) }

    // 收起后，系统会移除外层分组，但应用自己的菜单项仍能返回实时读数。
    func liveTitle() -> String? {
        guard let title = AX.read(element, kAXTitleAttribute) as? String, !title.isEmpty else { return nil }
        return title
    }

    func drawerTarget(in entries: [MenuEntry], section expected: MenuSection = .drawer) -> MenuEntry? {
        let matches = entries.filter { $0.pid == pid && $0.key == key && $0.isOverflow == isOverflow && $0.reading == reading }
        if let exact = matches.first(where: { CFEqual($0.element, element) }) {
            return exact.section == expected ? exact : nil
        }
        // 应用可以在进程不退出时重建状态项。只有当前仍唯一的同一模块可以重新绑定。
        guard !ambiguous, !key.isEmpty, matches.count == 1, let target = matches.first, !target.ambiguous,
              target.section == expected, target.isSystem == isSystem else { return nil }
        // 有些菜单项有稳定的 AX 标识，但不支持拖动或保存全局快捷键。
        if key.hasSuffix("/") && (!canLink || !target.canLink || target.name != name) { return nil }
        return target
    }

    func resolveOmittedTarget(in entries: [MenuEntry]) -> MenuEntry? {
        let exact = entries.filter { !$0.isOverflow && $0.key == key }
        if exact.count == 1 { return exact[0] }
        guard exact.isEmpty, ephemeral, key.hasSuffix("/") else { return nil }
        guard !entries.contains(where: { $0.isOverflow && !$0.overflowExpanded }) else { return nil }
        let byPID = entries.filter { !$0.isOverflow && !$0.isSystem && $0.pid == pid && $0.key.hasPrefix(key) }
        return byPID.count == 1 ? byPID[0] : nil
    }

    func containsTarget(at point: CGPoint) -> Bool {
        guard !obscured, frame.contains(point), let current = AX.frame(element), current.contains(point),
              NSRunningApplication(processIdentifier: pid)?.isTerminated == false else { return false }
        if let reading {
            let bundle = NSRunningApplication(processIdentifier: pid)?.bundleIdentifier ?? ""
            let id = AX.read(element, kAXIdentifierAttribute) as? String ?? ""
            let title = liveTitle() ?? AX.read(element, kAXDescriptionAttribute) as? String ?? ""
            guard LiveReadingRegistry.shared.identify(bundleIdentifier: bundle, identifier: id, title: title) == reading else { return false }
        }
        var hit: AXUIElement?
        let result = AXUIElementCopyElementAtPosition(AXUIElementCreateSystemWide(), Float(point.x), Float(point.y), &hit)
        guard result == .success, let hit else { return false }
        if CFEqual(hit, element) || AX.children(hit).contains(where: { CFEqual($0, element) }) { return true }
        // 27 上命中测试与 MenuBarAgent 枚举可能返回不同的辅助功能代理。
        var owner: pid_t = 0
        guard AXUIElementGetPid(hit, &owner) == .success, owner == pid,
              AX.read(hit, kAXRoleAttribute) as? String == kAXMenuBarItemRole,
              let bounds = AX.frame(hit), bounds.contains(point) else { return false }
        let identifier = AX.read(hit, kAXIdentifierAttribute) as? String ?? ""
        if let reading {
            let bundle = NSRunningApplication(processIdentifier: pid)?.bundleIdentifier ?? ""
            let title = AX.read(hit, kAXTitleAttribute) as? String ?? ""
            return LiveReadingRegistry.shared.identify(bundleIdentifier: bundle, identifier: identifier, title: title) == reading
        }
        return !ambiguous && bounds == current && identifier == (AX.read(element, kAXIdentifierAttribute) as? String ?? "")
    }

    func isAXTargetValid() -> Bool {
        guard MenuAccess.current().permits(NSRunningApplication(processIdentifier: pid)?.bundleIdentifier),
              NSRunningApplication(processIdentifier: pid)?.isTerminated == false else {
            return false
        }
        var currentPID: pid_t = 0
        guard AXUIElementGetPid(element, &currentPID) == .success, currentPID == pid,
              AX.read(element, kAXRoleAttribute) != nil else { return false }
        if let reading {
            let bundle = NSRunningApplication(processIdentifier: pid)?.bundleIdentifier ?? ""
            let identifier = AX.read(element, kAXIdentifierAttribute) as? String ?? ""
            let title = liveTitle() ?? AX.read(element, kAXDescriptionAttribute) as? String ?? ""
            guard LiveReadingRegistry.shared.identify(bundleIdentifier: bundle, identifier: identifier, title: title) == reading else { return false }
        }
        return true
    }

    enum AXPressOutcome: Equatable {
        case succeeded
        case cannotComplete
        case failed
    }

    func performAXPress(timeout: CFTimeInterval = 0.45, checkValid: Bool = true) -> AXPressOutcome {
        if checkValid && !isAXTargetValid() { return .failed }
        AXUIElementSetMessagingTimeout(element, Float(timeout))
        let result = AXUIElementPerformAction(element, kAXPressAction as CFString)
        switch result {
        case .success: return .succeeded
        case .cannotComplete: return .cannotComplete
        default: return .failed
        }
    }

    func activate(timeout: CFTimeInterval = 1.5) -> Bool {
        // 有些应用会等菜单跟踪结束才响应，超时后重复点击会立即合上菜单。
        performAXPress(timeout: timeout, checkValid: true) != .failed
    }
}

/// 后台辅助进程（例如 Lark Helper）归到包含它的 App，向用户显示主 App 的名称和图标。
enum AppOwner {
    static func enclosingApp(of url: URL) -> URL? {
        let parts = url.pathComponents
        guard let index = parts.firstIndex(where: { $0.lowercased().hasSuffix(".app") }), index < parts.count - 1 else { return nil }
        return URL(fileURLWithPath: NSString.path(withComponents: Array(parts[...index])), isDirectory: true)
    }

    // 内嵌但独立运行的普通 App 保留自己的身份。
    static func url(of app: NSRunningApplication) -> URL? {
        app.activationPolicy == .regular ? nil : app.bundleURL.flatMap(enclosingApp)
    }

    static func name(of app: NSRunningApplication) -> String? {
        url(of: app).map(name) ?? app.localizedName
    }

    static func name(of url: URL) -> String {
        let url = enclosingApp(of: url) ?? url
        if let id = Bundle(url: url)?.bundleIdentifier,
           let name = NSRunningApplication.runningApplications(withBundleIdentifier: id).first?.localizedName { return name }
        let name = FileManager.default.displayName(atPath: url.path)
        return name.hasSuffix(".app") ? String(name.dropLast(4)) : name
    }
}

private enum AX {
    static func read(_ element: AXUIElement, _ attribute: String, collector: MenuScanCollector? = nil) -> CFTypeRef? {
        var result: CFTypeRef?
        let status = AXUIElementCopyAttributeValue(element, attribute as CFString, &result)
        guard status == .success else {
            collector?.recordAXError(status)
            return nil
        }
        return result
    }

    static func children(_ element: AXUIElement, _ attribute: String = kAXChildrenAttribute, collector: MenuScanCollector? = nil) -> [AXUIElement] {
        read(element, attribute, collector: collector) as? [AXUIElement] ?? []
    }

    static func frame(_ element: AXUIElement, collector: MenuScanCollector? = nil) -> CGRect? {
        guard let value = read(element, "AXFrame", collector: collector), CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
        var frame = CGRect.zero
        guard AXValueGetValue(value as! AXValue, .cgRect, &frame), !frame.isEmpty else { return nil }
        return frame
    }

    static func supportsPress(_ element: AXUIElement, collector: MenuScanCollector? = nil) -> Bool {
        var actions: CFArray?
        let status = AXUIElementCopyActionNames(element, &actions)
        if status != .success { collector?.recordAXError(status) }
        return (actions as? [String])?.contains(kAXPressAction) == true
    }
}

enum MenuReader {
    static func menuEnd(pid: pid_t, region: CGRect) -> CGFloat? {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.12)
        guard let menu = AX.read(app, kAXMenuBarAttribute), CFGetTypeID(menu) == AXUIElementGetTypeID() else { return nil }
        return AX.children(menu as! AXUIElement).compactMap { AX.frame($0) }
            .filter { !$0.isEmpty && $0.intersects(region) }.map(\.maxX).max()
    }

    static func overflow(in region: CGRect) -> MenuEntry? {
        guard let pid = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.MenuBarAgent").first?.processIdentifier else { return nil }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.12)
        for window in AX.children(app, kAXWindowsAttribute) {
            guard let frame = AX.frame(window), frame.intersects(region), frame.height <= 72 else { continue }
            for group in AX.children(window) {
                guard let name = AX.read(group, kAXIdentifierAttribute) as? String,
                      name.hasPrefix("menu-bar-overflow-indicator"), let rect = AX.frame(group),
                      region.contains(CGPoint(x: rect.midX, y: rect.midY)) else { continue }
                return overflowEntry(pid: pid, element: group, name: name, rect: rect)
            }
        }
        return nil
    }

    // 始终隐藏分隔线左侧有没有其他应用的图标。有溢出时坐标不可靠，返回 nil。
    static func hasItem(leftOf x: CGFloat, in region: CGRect) -> Bool? {
        guard overflow(in: region) == nil,
              let pid = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.MenuBarAgent").first?.processIdentifier else { return nil }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.12)
        guard let window = AX.children(app, kAXWindowsAttribute).first(where: {
            AX.frame($0).map { $0.intersects(region) && $0.height <= 72 } == true
        }) else { return nil }
        return AX.children(window).contains { group in
            // 系统胶囊不在分组里，不算图标。
            guard let rect = AX.frame(group), rect.midX < x,
                  AX.read(group, kAXRoleAttribute) as? String == kAXGroupRole,
                  let child = AX.children(group).first else { return false }
            var owner: pid_t = 0
            return AXUIElementGetPid(child, &owner) == .success && owner != getpid()
        }
    }

    private static func overflowEntry(pid: pid_t, element: AXUIElement, name: String, rect: CGRect) -> MenuEntry {
        MenuEntry(pid: pid, name: "更多图标", systemSymbol: "chevron.left.2", frame: rect,
                  element: element, isOverflow: true, inDrawer: true, overflowExpanded: name.hasSuffix("-expanded"))
    }

    enum ReadError: Error { case accessDenied }

    static func hasMenu(in pid: pid_t) -> Bool {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.1)
        guard let menu = AX.read(app, kAXExtrasMenuBarAttribute), CFGetTypeID(menu) == AXUIElementGetTypeID() else { return false }
        let extrasBar = menu as! AXUIElement
        AXUIElementSetMessagingTimeout(extrasBar, 0.1)
        return !AX.children(extrasBar).isEmpty
    }

    static func entries(in region: CGRect, dividerX: CGFloat?, hiddenX: CGFloat? = nil, access: MenuAccess,
                        remembered: [MenuEntry] = [], probeOwners: Set<pid_t> = [],
                        probeUnrecordedInOverflow: Bool = false,
                        onStats: ((MenuScanStats) -> Void)? = nil) throws -> [MenuEntry] {
        let collector = onStats != nil ? MenuScanCollector() : nil
        do {
            var items = try read(in: region, dividerX: dividerX, hiddenX: hiddenX, access: access, collector: collector)
            if access == .full {
                // 代理折叠时可能省略外层分组。仅查询缓存中缺失的应用，避免用部分结果覆盖有效身份。
                let live = Set(items.map(\.key))
                let livePIDs = Set(items.map(\.pid))
                let missingBundles = Set(remembered.compactMap { item -> String? in
                    guard !live.contains(item.key) else { return nil }
                    return item.key.split(separator: "/").first.map(String.init)
                })
                var recoveredOwners = Set(NSWorkspace.shared.runningApplications.compactMap { app in
                    guard !app.isTerminated, let bundle = app.bundleIdentifier,
                          missingBundles.contains(bundle) else { return nil }
                    return app.processIdentifier
                }).union(probeOwners)
                if probeUnrecordedInOverflow && items.contains(where: { $0.isOverflow || $0.obscured }) {
                    let unrecorded = NSWorkspace.shared.runningApplications.compactMap { app -> pid_t? in
                        guard !app.isTerminated, app.activationPolicy != .prohibited,
                              app.processIdentifier != getpid(),
                              let bundle = app.bundleIdentifier,
                              !bundle.hasPrefix("com.apple."),
                              bundle != "com.modainnovation.modabar",
                              !livePIDs.contains(app.processIdentifier) else { return nil }
                        return app.processIdentifier
                    }
                    recoveredOwners.formUnion(unrecorded)
                }
                if !recoveredOwners.isEmpty {
                    var recovered = applicationEntries(Array(recoveredOwners), region: region,
                                                       dividerX: dividerX, hiddenX: hiddenX,
                                                       collector: collector)
                    applyOverflowState(&recovered, overflow: items.first(where: \.isOverflow), dividerX: dividerX)
                    let existing = Set(items.map { "\($0.pid)|\($0.key)|\($0.reading?.token ?? "")" })
                    items.append(contentsOf: recovered.filter {
                        !existing.contains("\($0.pid)|\($0.key)|\($0.reading?.token ?? "")")
                    })
                }
            }
            if access == .full, let overflow = items.first(where: \.isOverflow), !remembered.isEmpty {
                let live = Set(items.map(\.key))
                // 极窄屏会连溢出栈内的对象也省略。只复用同一进程内仍可查询的原生对象，不复用旧坐标。
                for old in remembered where old.canMove && !old.isSystem && !live.contains(old.key) {
                    guard !Task.isCancelled, let app = NSRunningApplication(processIdentifier: old.pid),
                          !app.isTerminated, let bundle = app.bundleIdentifier, old.key.hasPrefix(bundle + "/"),
                          var item = entry(for: old.element, frame: overflow.frame, boundary: nil, agent: nil, collector: collector),
                          item.pid == old.pid, item.key == old.key, item.reading == old.reading else { continue }
                    item.obscured = true
                    item.recovered = true
                    item.inDrawer = old.inDrawer
                    item.alwaysHidden = old.alwaysHidden
                    items.append(item)
                }
            }
            markAmbiguous(&items)
            let safeHiddenX = MenuSection.validHidden(hiddenX, leftOf: dividerX)
            for index in items.indices {
                if items[index].inDrawer, let safeHiddenX, items[index].frame.midX < safeHiddenX {
                    items[index].alwaysHidden = true
                }
            }
            if let collector { onStats?(collector.finish(entries: items)) }
            return items
        } catch ReadError.accessDenied {
            if let collector {
                collector.markAccessDenied()
                onStats?(collector.finish(entries: []))
            }
            throw ReadError.accessDenied
        } catch {
            if let collector { onStats?(collector.finish(entries: [])) }
            throw error
        }
    }

    static func applyOverflowState(_ entries: inout [MenuEntry], overflow: MenuEntry?, dividerX: CGFloat?) {
        guard let overflow else { return }
        for index in entries.indices {
            entries[index].obscured = entries[index].frame.intersects(overflow.frame)
                || (!overflow.overflowExpanded && entries[index].frame.minX < overflow.frame.maxX)
            if entries[index].obscured || dividerX == nil {
                entries[index].inDrawer = true
            }
        }
    }

    static func mergeExpandedEntries(expanded: [MenuEntry], fallback: [MenuEntry]) -> [MenuEntry] {
        let existing = Set(expanded.map { "\($0.pid)|\($0.key)|\($0.reading?.token ?? "")" })
        let hasOverflow = expanded.contains(where: \.isOverflow)
        var merged = expanded
        for var item in fallback where !item.isOverflow {
            let identity = "\(item.pid)|\(item.key)|\(item.reading?.token ?? "")"
            guard !existing.contains(identity) else { continue }
            if hasOverflow { item.obscured = true }
            merged.append(item)
        }
        markAmbiguous(&merged)
        return merged
    }

    static func mergeSupplementaryEntries(primary: [MenuEntry], supplementary: [MenuEntry]) -> [MenuEntry] {
        let existingIDs = Set(primary.map { "\($0.pid)|\($0.key)|\($0.reading?.token ?? "")" })
        let existingKeys = Set(primary.compactMap { $0.key.isEmpty ? nil : $0.key })
        var merged = primary
        for var item in supplementary where !item.isOverflow {
            let identity = "\(item.pid)|\(item.key)|\(item.reading?.token ?? "")"
            if existingIDs.contains(identity) { continue }
            if !item.key.isEmpty && !item.ambiguous && existingKeys.contains(item.key) { continue }
            item.obscured = true
            merged.append(item)
        }
        markAmbiguous(&merged)
        return merged
    }

    static func markAmbiguous(_ items: inout [MenuEntry]) {
        let groups = Dictionary(grouping: items, by: \.key)
        for index in items.indices {
            let key = items[index].key
            if key.isEmpty || groups[key]?.count != 1 {
                items[index].ambiguous = true
                items[index].canMove = false
            }
        }
    }

    private static func read(in region: CGRect, dividerX: CGFloat?, hiddenX: CGFloat?, access: MenuAccess,
                             collector: MenuScanCollector? = nil) throws -> [MenuEntry] {
        guard access != .basic else {
            collector?.setChannel(.denied)
            throw ReadError.accessDenied
        }
        let agentID = "com.apple.MenuBarAgent"
        if let agent = NSRunningApplication.runningApplications(withBundleIdentifier: agentID).first {
            if access.permits(agentID) {
                collector?.setChannel(.menuBarAgent)
                let entries = try agentEntries(pid: agent.processIdentifier, region: region, dividerX: dividerX, hiddenX: hiddenX, access: access, collector: collector)
                if !entries.isEmpty { return entries }
            }
            // 切换空间、自动隐藏菜单栏时，系统菜单栏窗口可能暂时没有尺寸。
            collector?.resetForFallback(channel: .applicationFallback)
            let owners = NSWorkspace.shared.runningApplications.filter {
                $0.activationPolicy != .prohibited && $0.bundleIdentifier != agentID && access.permits($0.bundleIdentifier)
            }
            return applicationEntries(owners.map(\.processIdentifier), region: region, dividerX: dividerX,
                                      hiddenX: hiddenX, collector: collector)
        }
        collector?.setChannel(.windowList)
        let windows = CGWindowListCopyWindowInfo(.optionAll, kCGNullWindowID) as? [[String: Any]] ?? []
        collector?.addCandidateWindows(windows.count)
        let owners = Set(windows.compactMap { window -> pid_t? in
            guard window[kCGWindowLayer as String] as? Int == NSWindow.Level.statusBar.rawValue else { return nil }
            return window[kCGWindowOwnerPID as String] as? pid_t
        })
        let permitted = owners.filter { access.permits(NSRunningApplication(processIdentifier: $0)?.bundleIdentifier) }
        return applicationEntries(Array(permitted), region: region, dividerX: dividerX,
                                  hiddenX: hiddenX, collector: collector)
    }

    private static func agentEntries(pid: pid_t, region: CGRect, dividerX: CGFloat?, hiddenX: CGFloat?, access: MenuAccess,
                                     collector: MenuScanCollector? = nil) throws -> [MenuEntry] {
        let root = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(root, 0.35)
        var value: CFTypeRef?
        let status = AXUIElementCopyAttributeValue(root, kAXWindowsAttribute as CFString, &value)
        if status != .success { collector?.recordAXError(status) }
        if status == .apiDisabled && access == .full { throw ReadError.accessDenied }
        let windows = value as? [AXUIElement] ?? []
        collector?.addCandidateWindows(windows.count)
        var candidates: [(element: AXUIElement, group: AXUIElement, rect: CGRect)] = []
        var overflow: MenuEntry?
        var boundary = dividerX
        var hiddenBoundary = MenuSection.validHidden(hiddenX, leftOf: dividerX)
        for window in windows {
            guard let frame = AX.frame(window, collector: collector), frame.height <= 72, frame.intersects(region) else { continue }
            for group in AX.children(window, collector: collector) {
                collector?.addCandidateItems(1)
                guard let rect = AX.frame(group, collector: collector) else { continue }
                guard region.contains(CGPoint(x: rect.midX, y: rect.midY)) else {
                    collector?.addRegionDropped()
                    continue
                }
                let identifier = AX.read(group, kAXIdentifierAttribute, collector: collector) as? String ?? ""
                if identifier.hasPrefix("menu-bar-overflow-indicator") {
                    overflow = overflowEntry(pid: pid, element: group, name: identifier, rect: rect)
                    continue
                }
                guard AX.read(group, kAXRoleAttribute, collector: collector) as? String == kAXGroupRole,
                      let child = AX.children(group, collector: collector).first else { continue }
                var owner: pid_t = 0
                let ownerStatus = AXUIElementGetPid(child, &owner)
                guard ownerStatus == .success else {
                    collector?.recordAXError(ownerStatus)
                    continue
                }
                if owner == getpid() {
                    let key = AX.read(child, kAXIdentifierAttribute) as? String ?? ""
                    if key.hasPrefix("modaBar.hidden.") {
                        if hiddenX == nil { hiddenBoundary = min(hiddenBoundary ?? rect.midX, rect.midX) }
                    } else if dividerX == nil && key.hasPrefix("modaBar.") {
                        boundary = min(boundary ?? rect.midX, rect.midX)
                    }
                    continue
                }
                if owner == pid {
                    guard let control = AX.children(child).first,
                          AX.read(control, kAXRoleAttribute) as? String == kAXMenuBarItemRole else { continue }
                    candidates.append((control, group, rect))
                } else if access == .full || access.permits(NSRunningApplication(processIdentifier: owner)?.bundleIdentifier) {
                    candidates.append((child, group, rect))
                }
            }
        }
        // 折叠时多个图标可能共用坐标。保留各自的辅助功能对象，展开核实后才能点击。
        hiddenBoundary = MenuSection.validHidden(hiddenBoundary, leftOf: boundary)
        var result = candidates.compactMap { element, group, rect -> MenuEntry? in
            guard var item = entry(for: element, frame: rect, boundary: boundary, agent: pid, collector: collector) else { return nil }
            item.artworkGroup = group
            item.alwaysHidden = MenuSection.location(x: rect.midX, divider: boundary, hidden: hiddenBoundary) == .hidden
            if let overflow {
                item.obscured = rect.intersects(overflow.frame) || (!overflow.overflowExpanded && rect.minX < overflow.frame.maxX)
                if item.obscured || boundary == nil { item.inDrawer = true }
            }
            return item
        }
        result.sort { $0.frame.minX < $1.frame.minX }
        if let overflow { result.insert(overflow, at: 0) }
        return result
    }

    static func applicationEntries(_ candidates: [pid_t], region: CGRect, dividerX: CGFloat?, hiddenX: CGFloat?,
                                   collector: MenuScanCollector? = nil) -> [MenuEntry] {
        // 系统代理只能由 agentEntries 读取。按普通 App 枚举只会得到溢出按钮和临时胶囊，它们不能拖动。
        let agents = Set(NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.MenuBarAgent").map(\.processIdentifier))
        let owners = candidates.filter { !agents.contains($0) && $0 != getpid() }
        collector?.addCandidateApps(owners.count)
        guard !owners.isEmpty else { return [] }
        var result: [MenuEntry] = []
        // 每组串行查询，限制并发，避免一个无响应的进程挡住后面的菜单项。
        let lock = NSLock()
        let groups = min(6, owners.count)
        DispatchQueue.concurrentPerform(iterations: groups) { group in
            var found: [MenuEntry] = []
            for index in stride(from: group, to: owners.count, by: groups) {
                let pid = owners[index]
                found += items(of: pid, in: region, dividerX: dividerX, hiddenX: hiddenX, collector: collector)
            }
            lock.withLock { result.append(contentsOf: found) }
        }
        return result.sorted { $0.frame.minX < $1.frame.minX }
    }

    private static func items(of pid: pid_t, in region: CGRect, dividerX: CGFloat?, hiddenX: CGFloat?,
                              collector: MenuScanCollector? = nil) -> [MenuEntry] {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.07)
        guard let extras = AX.read(app, kAXExtrasMenuBarAttribute, collector: collector), CFGetTypeID(extras) == AXUIElementGetTypeID()
        else { return [] }
        let extrasBar = extras as! AXUIElement
        AXUIElementSetMessagingTimeout(extrasBar, 0.07)
        let children = AX.children(extrasBar, collector: collector)
        collector?.addCandidateItems(children.count)
        let safeHiddenX = MenuSection.validHidden(hiddenX, leftOf: dividerX)
        return children.compactMap { item in
            guard let frame = AX.frame(item, collector: collector) else { return nil }
            guard frame.intersects(region) else {
                collector?.addRegionDropped()
                return nil
            }
            guard var result = entry(for: item, frame: frame, boundary: dividerX, agent: nil, collector: collector) else { return nil }
            result.alwaysHidden = MenuSection.location(x: frame.midX, divider: dividerX, hidden: safeHiddenX) == .hidden
            return result
        }
    }

    private static func entry(for element: AXUIElement, frame: CGRect, boundary: CGFloat?, agent: pid_t?,
                              collector: MenuScanCollector? = nil) -> MenuEntry? {
        var pid: pid_t = 0
        let pidStatus = AXUIElementGetPid(element, &pid)
        guard pidStatus == .success else {
            collector?.recordAXError(pidStatus)
            return nil
        }
        guard pid != getpid() else { return nil }
        AXUIElementSetMessagingTimeout(element, 0.18)
        guard AX.supportsPress(element, collector: collector) else {
            collector?.addSupportsPressDropped()
            return nil
        }
        guard let app = NSRunningApplication(processIdentifier: pid),
              app.bundleIdentifier != "com.modainnovation.modabar" else { return nil }
        let system = pid == agent || app.bundleIdentifier == "com.apple.controlcenter"
        let identifier = AX.read(element, kAXIdentifierAttribute) as? String ?? ""
        let label = AX.read(element, kAXDescriptionAttribute) as? String
        let bundle = app.bundleIdentifier ?? ""
        let readingProvider = LiveReadingRegistry.shared.provider(forBundleIdentifier: bundle)
        let title = AX.read(element, kAXTitleAttribute) as? String ?? ""
        let readingIdentity = readingProvider?.identify(
            bundleIdentifier: bundle,
            identifier: identifier,
            title: title.isEmpty ? label ?? "" : title
        )
        let appName = AppOwner.name(of: app) ?? app.bundleIdentifier ?? tr("菜单栏项目")
        let name: String
        if let readingIdentity {
            name = readingIdentity.providerName
        } else if system {
            name = label?.prefix { !"，,\n".contains($0) }.description ?? ""
        } else if let label, !label.isEmpty, label.count < 32, label != appName, label != app.localizedName, !label.contains("\n") {
            name = appName + " · " + label
        } else {
            name = appName
        }
        let symbol = system ? systemSymbol(identifier) : systemSymbol(bundle: bundle, identifier: identifier) ?? readingIdentity?.symbol
        let fixed = ["clock", "controlcenter", "siri", "notificationcenter"]
        let movable = !bundle.isEmpty && (!system || (!identifier.isEmpty && !fixed.contains(String(identifier.split(separator: ".").last ?? ""))))
        let key = bundle + "/" + (readingIdentity?.token ?? identifier)
        return MenuEntry(pid: pid, name: name, systemSymbol: symbol, frame: frame, element: element,
                         isOverflow: false, inDrawer: boundary.map { frame.midX < $0 } ?? false,
                         key: key, isSystem: system, canMove: movable && (readingProvider == nil || readingIdentity != nil),
                         detail: readingIdentity != nil ? title : "", reading: readingIdentity,
                         metric: readingIdentity != nil || system ? nil : LiveReading.metric(title))
    }

    /// 系统代理进程没有可读的名称和图标，统一按标识映射。普通 App 返回 nil。
    static func systemSymbol(bundle: String, identifier: String) -> String? {
        switch bundle {
        case "com.apple.TextInputMenuAgent": "keyboard"
        case "com.apple.controlcenter", "com.apple.MenuBarAgent": systemSymbol(identifier)
        default: nil
        }
    }

    static func systemTitle(_ symbol: String) -> String? {
        switch symbol {
        case "battery.75percent": tr("电池")
        case "wifi": "Wi-Fi"
        case "switch.2": tr("控制中心")
        case "speaker.wave.2": tr("声音")
        case "moon": tr("专注模式")
        case "point.3.connected.trianglepath.dotted": tr("蓝牙")
        case "display": tr("显示器")
        case "clock": tr("时钟")
        case "keyboard": tr("输入法")
        default: nil
        }
    }

    private static func systemSymbol(_ identifier: String) -> String {
        switch identifier.split(separator: ".").last {
        case "battery": "battery.75percent"
        case "wifi": "wifi"
        case "clock": "clock"
        case "controlcenter": "switch.2"
        case "sound": "speaker.wave.2"
        case "focusmode": "moon"
        case "bluetooth": "point.3.connected.trianglepath.dotted"
        case "display": "display"
        default: "menubar.rectangle"
        }
    }
}
