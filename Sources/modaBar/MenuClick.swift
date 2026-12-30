import AppKit

enum ClickDispatchPath: Equatable {
    case directAXPress
    case cgEventFallback
}

enum MenuClickPolicy {
    static func preferredPath(
        intent: MenuClickIntent,
        hasValidElement: Bool,
        isOverflow: Bool,
        isVisibleInStatusBar: Bool,
        commandHeld: Bool = false
    ) -> ClickDispatchPath {
        guard !isOverflow, !intent.right, !intent.command, !commandHeld,
              intent.flags.isEmpty, hasValidElement, isVisibleInStatusBar else {
            return .cgEventFallback
        }
        return .directAXPress
    }

    static func canFallbackToAXPress(
        intent: MenuClickIntent,
        isOverflow: Bool,
        triedDirectAXPress: Bool = false,
        pressedMouseButtons: Int = 0,
        commandHeld: Bool = false
    ) -> Bool {
        !isOverflow && !intent.right && !intent.command && !commandHeld
            && intent.flags.isEmpty && !triedDirectAXPress && pressedMouseButtons == 0
    }

    /// Strict confirmation for direct AXPress: never treat `.cannotComplete` timeout as success
    /// unless a new menu/popover window actually appeared in the tracked region.
    static func didAXPressSucceed(outcome: MenuEntry.AXPressOutcome, menuAppeared: Bool) -> Bool {
        switch outcome {
        case .failed: return false
        case .cannotComplete, .succeeded: return menuAppeared
        }
    }
}

struct MenuClickOutcome: Equatable {
    let sent: Bool
    let failureReason: String?
    /// 读出并已关闭的右键菜单，由调用方在原处重新弹出。
    var menu: [MirrorItem]?
}

struct MenuClickIntent {
    let right: Bool
    let command: Bool
    let flags: CGEventFlags
    /// 菜单要弹出的位置（AppKit 坐标）。为空时沿用原应用自己的位置。
    let origin: CGPoint?

    init(right: Bool, modifiers: NSEvent.ModifierFlags = [], origin: CGPoint? = nil) {
        self.origin = origin
        self.right = right || modifiers.contains(.control)
        self.command = modifiers.contains(.command)
        var result: CGEventFlags = []
        if modifiers.contains(.option) { result.insert(.maskAlternate) }
        if modifiers.contains(.shift) { result.insert(.maskShift) }
        flags = result
    }

    func matchesHeldKeys(_ current: CGEventFlags) -> Bool {
        current.intersection([.maskAlternate, .maskShift]) == flags
    }
}

@MainActor
final class SystemOverflow {
    private var opened: CGRect?
    private var restoreTask: Task<Void, Never>?
    private var generation: UInt64 = 0
    private let accessProvider: () -> MenuAccess
    private let isExpandedProbe: @Sendable (CGRect) async -> Bool?
    private let toggleControl: @Sendable (CGRect) async -> Bool
    private let settleDelay: Duration

    var hasPendingRestoreForTesting: Bool { restoreTask != nil }

    init(
        accessProvider: @escaping () -> MenuAccess = { MenuAccess.current() },
        isExpandedProbe: @escaping @Sendable (CGRect) async -> Bool? = { region in
            await AX.runOffMain(timeout: .milliseconds(500)) {
                MenuReader.overflow(in: region)?.overflowExpanded
            } ?? nil
        },
        toggleControl: @escaping @Sendable (CGRect) async -> Bool = { region in
            await AX.runOffMain(timeout: .milliseconds(700)) {
                guard let control = MenuReader.overflow(in: region) else { return false }
                return control.activate(timeout: 0.45)
            } == true
        },
        settleDelay: Duration = .milliseconds(230)
    ) {
        self.accessProvider = accessProvider
        self.isExpandedProbe = isExpandedProbe
        self.toggleControl = toggleControl
        self.settleDelay = settleDelay
    }

    func reveal(in region: CGRect) async -> Bool {
        generation &+= 1
        let activeGeneration = generation
        if let pending = restoreTask {
            pending.cancel()
            restoreTask = nil
            await pending.value
        }
        guard !Task.isCancelled, generation == activeGeneration, accessProvider() == .full else { return false }
        guard let expanded = await isExpandedProbe(region) else { return false }
        guard !Task.isCancelled, generation == activeGeneration, accessProvider() == .full else { return false }
        if expanded { return true }
        let activated = await toggleControl(region)
        guard !Task.isCancelled, generation == activeGeneration, activated else { return false }
        opened = region
        try? await Task.sleep(for: settleDelay)
        guard !Task.isCancelled, generation == activeGeneration, accessProvider() == .full else { return false }
        return await isExpandedProbe(region) == true
    }

    func restore() {
        guard let region = opened else { return }
        opened = nil
        generation &+= 1
        let restoreGeneration = generation
        restoreTask?.cancel()
        restoreTask = nil
        guard accessProvider() == .full else { return }
        let access = accessProvider
        let probe = isExpandedProbe
        let toggle = toggleControl
        restoreTask = Task { @MainActor [weak self] in
            defer {
                if let self, self.generation == restoreGeneration {
                    self.restoreTask = nil
                }
            }
            guard !Task.isCancelled, (self.map { $0.generation == restoreGeneration } ?? true), access() == .full else { return }
            guard await probe(region) == true else { return }
            guard !Task.isCancelled, (self.map { $0.generation == restoreGeneration } ?? true), access() == .full else { return }
            _ = await toggle(region)
        }
    }
}

struct MenuTracking {
    let pid: pid_t
    let region: CGRect
    private let existing: Set<CGWindowID>
    private let sampler: WindowListSampler

    private init(pid: pid_t, region: CGRect, existing: Set<CGWindowID>, sampler: WindowListSampler) {
        self.pid = pid
        self.region = region
        self.existing = existing
        self.sampler = sampler
    }

    static func begin(
        pid: pid_t,
        region: CGRect,
        sampler: WindowListSampler = .shared
    ) async -> MenuTracking {
        let windows = await sampler.snapshot().windows
        return MenuTracking(
            pid: pid,
            region: region,
            existing: menuWindowIDs(pid: pid, region: region, windows: windows),
            sampler: sampler
        )
    }

    // iStat 等应用使用自绘面板，普通菜单则可能由系统进程托管。
    static func isMenu(layer: Int, owner: pid_t, target: pid_t, frame: CGRect, region: CGRect) -> Bool {
        guard owner != getpid(), frame.width > 5, frame.height > 5 else { return false }
        if layer == NSWindow.Level.popUpMenu.rawValue { return true }
        guard owner == target, frame.maxX > region.minX, frame.minX < region.maxX else { return false }
        return frame.height > region.height && abs(frame.minY - region.maxY) < 80
    }

    private static let popoverLayers = NSWindow.Level.mainMenu.rawValue...NSWindow.Level.statusBar.rawValue

    private static func isOpenMenuWindow(
        _ window: [String: Any],
        owners: Set<pid_t>,
        region: CGRect,
        displayFrame: CGRect? = nil,
        containing point: CGPoint? = nil,
        maxPopoverOffset: CGFloat = 24
    ) -> Bool {
        guard let owner = window[kCGWindowOwnerPID as String] as? pid_t,
              let layer = window[kCGWindowLayer as String] as? Int,
              let bounds = window[kCGWindowBounds as String] as? NSDictionary,
              let frame = CGRect(dictionaryRepresentation: bounds),
              frame.minY > region.midY else { return false }
        if let alpha = (window[kCGWindowAlpha as String] as? NSNumber)?.doubleValue, alpha <= 0.01 {
            return false
        }
        if let point, !frame.contains(point) { return false }
        if layer == NSWindow.Level.popUpMenu.rawValue {
            return isMenu(layer: layer, owner: owner, target: 0, frame: frame, region: region)
        }
        guard popoverLayers.contains(layer) else { return false }
        guard frame.minY - region.maxY <= maxPopoverOffset else { return false }
        guard frame.width < region.width * 0.8 else { return false }
        if let displayFrame, frame.height >= displayFrame.height * 0.9 { return false }
        return isMenu(layer: layer, owner: owner, target: owners.contains(owner) ? owner : 0, frame: frame, region: region)
    }

    // 指针使用 AppKit 坐标，窗口列表使用 Quartz 坐标，换算以主屏顶部为准。
    static func menuContains(pointer: CGPoint, displays: [Display], windows: [[String: Any]], owners: Set<pid_t>) -> Bool {
        guard let top = displays.first?.frame.maxY,
              let display = displays.first(where: { $0.frame.containsPointer(pointer) }) else { return false }
        return menuContains(CGPoint(x: pointer.x, y: top - pointer.y), windows: windows, owners: owners,
                            region: display.quartzBar(primaryTop: top),
                            displayFrame: display.quartzFrame(primaryTop: top))
    }

    // 判断点击是否落在菜单栏图标打开的菜单或弹窗里，坐标均为 Quartz 坐标。
    // 普通窗口（层级 0）以及从屏幕顶部盖住菜单栏的透明浮层不算，否则在菜单栏外点击会无法收起。
    static func menuContains(_ point: CGPoint, windows: [[String: Any]], owners: Set<pid_t>, region: CGRect,
                             displayFrame: CGRect? = nil) -> Bool {
        windows.contains {
            isOpenMenuWindow($0, owners: owners, region: region, displayFrame: displayFrame,
                             containing: point, maxPopoverOffset: 80)
        }
    }

    static func hasOpenMenu(windows: [[String: Any]], owners: Set<pid_t>, region: CGRect,
                            displayFrame: CGRect? = nil) -> Bool {
        windows.contains {
            isOpenMenuWindow($0, owners: owners, region: region, displayFrame: displayFrame,
                             maxPopoverOffset: 24)
        }
    }

    static func hasOpenMenu(displays: [Display], windows: [[String: Any]], owners: Set<pid_t>) -> Bool {
        guard let top = displays.first?.frame.maxY else { return false }
        let regions = displays.map { (frame: $0.quartzFrame(primaryTop: top), bar: $0.quartzBar(primaryTop: top)) }
        return windows.contains { window in
            guard let bounds = window[kCGWindowBounds as String] as? NSDictionary,
                  let frame = CGRect(dictionaryRepresentation: bounds) else { return false }
            let anchor = CGPoint(x: frame.midX, y: frame.minY + min(frame.height / 2, 16))
            guard let match = regions.first(where: { $0.frame.contains(anchor) })
                ?? regions.first(where: { $0.frame.intersects(frame) }) else {
                return false
            }
            return isOpenMenuWindow(window, owners: owners, region: match.bar,
                                    displayFrame: match.frame, maxPopoverOffset: 24)
        }
    }

    static func menuWindowIDs(pid: pid_t, region: CGRect, windows: [[String: Any]]) -> Set<CGWindowID> {
        Set(windows.compactMap { window in
            guard let owner = window[kCGWindowOwnerPID as String] as? pid_t,
                  let layer = window[kCGWindowLayer as String] as? Int,
                  let bounds = window[kCGWindowBounds as String] as? NSDictionary,
                  let frame = CGRect(dictionaryRepresentation: bounds),
                  isMenu(layer: layer, owner: owner, target: pid, frame: frame, region: region) else { return nil }
            return window[kCGWindowNumber as String] as? CGWindowID
        })
    }

    func hasNewMenu() async -> Bool {
        let windows = await sampler.snapshot().windows
        return !Self.menuWindowIDs(pid: pid, region: region, windows: windows).isSubset(of: existing)
    }

    func waitForNewMenu(timeout: TimeInterval = 0.18, pollInterval: TimeInterval = 0.03) async -> Bool {
        let start = ProcessInfo.processInfo.systemUptime
        while !Task.isCancelled {
            if await hasNewMenu() { return true }
            if ProcessInfo.processInfo.systemUptime - start >= timeout { return false }
            let nanos = UInt64(max(0.01, pollInterval) * 1_000_000_000)
            try? await Task.sleep(nanoseconds: nanos)
        }
        return false
    }

    func waitForDismissal() async {
        let start = ProcessInfo.processInfo.systemUptime
        var lastVisible: TimeInterval?
        while !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(75))
            guard !Task.isCancelled else { return }
            let now = ProcessInfo.processInfo.systemUptime
            let windows = await sampler.snapshot().windows
            if !Self.menuWindowIDs(pid: pid, region: region, windows: windows).isSubset(of: existing) || NSEvent.pressedMouseButtons != 0 {
                lastVisible = now
            } else if let lastVisible {
                if now - lastVisible >= 0.20 { return }
            } else if now - start >= 0.6 { return }
        }
    }
}

@MainActor
enum MenuClick {
    /// 微信、飞书等应用只响应左键，右键它们的原图标同样没有反应。连续两次如此才不再先试右键，避免应用偶尔响应慢时误判。
    private static var ignoredRight: [String: Int] = [:]

    static func perform(_ item: MenuEntry, intent: MenuClickIntent, region: CGRect, waitForTarget: Bool = false,
                        onNative: () -> Void = {}) async -> MenuClickOutcome {
        let right = intent.right
        let point = CGPoint(x: item.frame.midX, y: item.frame.midY)
        guard region.contains(point) else { return MenuClickOutcome(sent: false, failureReason: "outsideRegion") }
        guard MenuAccess.current() == .full else { return MenuClickOutcome(sent: false, failureReason: "accessDenied") }
        let tracking = await MenuTracking.begin(pid: item.pid, region: region)
        var check = await item.verifyTargetOffMain(at: point, timeout: .milliseconds(350)) ?? .hitTestFailed(AXError.cannotComplete.rawValue)
        if waitForTarget, check != .matched, check.isTransientForOverflow {
            let deadline = ProcessInfo.processInfo.systemUptime + 0.36
            while !Task.isCancelled
                && NSEvent.pressedMouseButtons == 0
                && !NSEvent.modifierFlags.contains(.command)
                && intent.matchesHeldKeys(CGEventSource.flagsState(.hidSystemState))
                && ProcessInfo.processInfo.systemUptime < deadline {
                try? await Task.sleep(for: .milliseconds(45))
                guard !Task.isCancelled else { return MenuClickOutcome(sent: false, failureReason: "cgEventRejected") }
                guard intent.matchesHeldKeys(CGEventSource.flagsState(.hidSystemState)) else {
                    return MenuClickOutcome(sent: false, failureReason: "modifiersReleased")
                }
                guard NSEvent.pressedMouseButtons == 0, !NSEvent.modifierFlags.contains(.command) else {
                    return MenuClickOutcome(sent: false, failureReason: "cgEventRejected")
                }
                check = await item.verifyTargetOffMain(at: point, timeout: .milliseconds(350)) ?? .hitTestFailed(AXError.cannotComplete.rawValue)
                if check == .matched || !check.isTransientForOverflow { break }
            }
        }
        guard intent.matchesHeldKeys(CGEventSource.flagsState(.hidSystemState)) else {
            return MenuClickOutcome(sent: false, failureReason: "modifiersReleased")
        }
        guard check == .matched else { return MenuClickOutcome(sent: false, failureReason: check.diagnosticReason) }
        let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let skipsRight = right && intent.flags.isEmpty && HiddenIcon.shared.habit(of: item.key) == .left
        if let reason = await post(right: right && !skipsRight, at: point, intent: intent) {
            return MenuClickOutcome(sent: false, failureReason: reason)
        }
        if right {
            var response = await MenuMirror.response(to: item, tracking: tracking, front: front, mirror: intent.origin != nil)
            if response == .none, !skipsRight, !Task.isCancelled, intent.flags.isEmpty,
               await item.verifyTargetOffMain(at: point, timeout: .milliseconds(350)) == .matched,
               await post(right: false, at: point, intent: intent) == nil {
                response = await MenuMirror.response(to: item, tracking: tracking, front: front, mirror: intent.origin != nil)
                if response != .none {
                    ignoredRight[item.key, default: 0] += 1
                    if ignoredRight[item.key, default: 0] >= 2 { HiddenIcon.shared.remember(.left, for: item.key) }
                }
            } else if !skipsRight, response != .none {
                ignoredRight[item.key] = nil
            }
            if case .menu(let items) = response { return MenuClickOutcome(sent: true, failureReason: nil, menu: items) }
            guard !Task.isCancelled else { return MenuClickOutcome(sent: true, failureReason: nil) }
            onNative()
        }
        await tracking.waitForDismissal()
        return MenuClickOutcome(sent: true, failureReason: nil)
    }

    /// 成功时返回空值，否则返回原因。
    private static func post(right: Bool, at point: CGPoint, intent: MenuClickIntent) async -> String? {
        guard !Task.isCancelled, MenuAccess.current() == .full, NSEvent.pressedMouseButtons == 0,
              !NSEvent.modifierFlags.contains(.command),
              let source = CGEventSource(stateID: .combinedSessionState),
              let down = CGEvent(mouseEventSource: source, mouseType: right ? .rightMouseDown : .leftMouseDown,
                                 mouseCursorPosition: point, mouseButton: right ? .right : .left),
              let up = CGEvent(mouseEventSource: source, mouseType: right ? .rightMouseUp : .leftMouseUp,
                               mouseCursorPosition: point, mouseButton: right ? .right : .left) else { return "cgEventRejected" }
        let pointer = CGEvent(source: nil)?.location
        // 27 的系统栏代理会重新读取当前键盘状态，提前松开修饰键时不能降级为普通点击。
        guard intent.matchesHeldKeys(CGEventSource.flagsState(.hidSystemState)) else { return "modifiersReleased" }
        for event in [down, up] {
            event.flags = intent.flags
            event.setIntegerValueField(.mouseEventClickState, value: 1)
        }
        down.post(tap: .cghidEventTap)
        if right {
            // 有些状态项在处理按下事件时查询实时按键。连续投递会让它只读到松开的状态。
            // 即使等待期间取消，也要送出已配对的松开事件。
            try? await Task.sleep(for: .milliseconds(55))
            up.timestamp = DispatchTime.now().uptimeNanoseconds
        }
        up.post(tap: .cghidEventTap)
        try? await Task.sleep(for: .milliseconds(65))
        if let pointer, let current = CGEvent(source: nil)?.location,
           abs(current.x - point.x) < 3, abs(current.y - point.y) < 3 { CGWarpMouseCursorPosition(pointer) }
        return nil
    }
}
