import AppKit
import Foundation

/// 悬停展开与自动折叠追踪：持有计时器、指针监视和菜单探测，避免这些状态堆在总控里。
@MainActor
final class HoverFoldController {
    weak var host: BarController?

    var hoverTimer: Timer?
    var movementMonitor: Any?
    var localMovement: Any?
    var hoverTracker = HoverTracker()
    var hoverMenuProbe: Task<Void, Never>?
    var foldMenuProbe: Task<Void, Never>?
    var pendingHoverMenuApply: [(Bool) -> Void] = []
    var fullScreenDisplays = Set<String>()
    var menuEnds: [String: CGFloat] = [:]
    private var transientStarts: [String: CGFloat] = [:]
    private var measuredFrames: [String: CGRect] = [:]
    var indicators: [String: TopIndicator] = [:]
    var environmentCheck: Task<Void, Never>?
    var foldTimer: Timer?
    var autoFold = AutoFold()

    var hasActiveHoverTimer: Bool { hoverTimer != nil }

    func scheduleFold() {
        guard let host else { return }
        foldTimer?.invalidate()
        foldMenuProbe?.cancel()
        foldMenuProbe = nil
        guard !host.folded, host.foldDelay > 0, host.conflict == nil, host.activeHover == nil else { return }
        autoFold.reset(now: host.now, delay: host.foldDelay)
        host.windowSampler.prefetch(maxAge: WindowListSampler.hoverFoldReuseInterval)
        let timer = Timer(timeInterval: 0.45, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.checkFold() }
        }
        timer.tolerance = 0.1
        RunLoop.main.add(timer, forMode: .common)
        foldTimer = timer
    }

    func checkFold() {
        guard let host else { return }
        let state = host.foldBusyState()
        if let menuOpen = host.cachedMenuIsOpen() {
            if autoFold.isDue(
                now: host.now,
                delay: host.foldDelay,
                busy: state.busy,
                deferred: state.deferred,
                menuOpen: menuOpen
            ) {
                host.collapse()
            }
            return
        }
        _ = autoFold.isDue(
            now: host.now,
            delay: host.foldDelay,
            busy: state.busy,
            deferred: state.deferred,
            menuOpen: true
        )
        guard !state.busy, !state.deferred, let deadline = autoFold.deadline, host.now >= deadline else { return }
        host.windowSampler.prefetch(maxAge: WindowListSampler.hoverFoldReuseInterval)
        guard foldMenuProbe == nil else { return }
        foldMenuProbe = Task { @MainActor [weak self] in
            defer { self?.foldMenuProbe = nil }
            guard let self, let host = self.host, !Task.isCancelled else { return }
            let menuOpen = await host.menuIsOpen(maxAge: WindowListSampler.hoverFoldReuseInterval)
            guard !Task.isCancelled else { return }
            self.applyFoldDecision(menuOpen: menuOpen)
        }
    }

    func applyFoldDecision(menuOpen: Bool) {
        guard let host else { return }
        let state = host.foldBusyState()
        if autoFold.isDue(
            now: host.now,
            delay: host.foldDelay,
            busy: state.busy,
            deferred: state.deferred,
            menuOpen: menuOpen
        ) {
            host.collapse()
        }
    }

    func resolveMenuOpenForHover(_ apply: @escaping (Bool) -> Void) {
        guard let host else { return }
        if let menuOpen = host.cachedMenuIsOpen() {
            apply(menuOpen)
            return
        }
        pendingHoverMenuApply.append(apply)
        guard hoverMenuProbe == nil else { return }
        hoverMenuProbe = Task { @MainActor [weak self] in
            guard let self, let host = self.host else { return }
            let menuOpen = await host.menuIsOpen(maxAge: WindowListSampler.hoverFoldReuseInterval)
            let callbacks = self.pendingHoverMenuApply
            self.pendingHoverMenuApply.removeAll()
            self.hoverMenuProbe = nil
            guard !Task.isCancelled else { return }
            for callback in callbacks { callback(menuOpen) }
        }
    }

    func cancelMenuProbes() {
        hoverMenuProbe?.cancel()
        hoverMenuProbe = nil
        pendingHoverMenuApply.removeAll()
        foldMenuProbe?.cancel()
        foldMenuProbe = nil
    }

    func stopHoverTimer() {
        hoverTimer?.invalidate()
        hoverTimer = nil
        hoverMenuProbe?.cancel()
        hoverMenuProbe = nil
        pendingHoverMenuApply.removeAll()
    }

    func stopHover() {
        stopHoverTimer()
        if let movementMonitor { NSEvent.removeMonitor(movementMonitor) }
        if let localMovement { NSEvent.removeMonitor(localMovement) }
        movementMonitor = nil
        localMovement = nil
    }

    func startHoverTimerIfNeeded() {
        guard hoverTimer == nil, let host else { return }
        let timer = Timer(timeInterval: 0.05, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.checkHover()
                self.syncHoverTimer()
            }
        }
        timer.tolerance = 0.01
        RunLoop.main.add(timer, forMode: .common)
        hoverTimer = timer
        host.windowSampler.prefetch(maxAge: WindowListSampler.hoverFoldReuseInterval)
    }

    func syncHoverTimer() {
        guard let host else { return }
        let shouldRun = BarController.shouldRunHoverTimer(
            hoverEnabled: host.hover,
            hasConflict: host.conflict != nil,
            activeHover: host.activeHover != nil,
            pinned: host.pinned,
            leaveDelay: host.leaveDelay,
            folded: host.folded,
            hasTarget: host.activeHover != nil ? false : currentHoverTarget() != nil
        )
        if shouldRun {
            startHoverTimerIfNeeded()
        } else {
            stopHoverTimer()
            if host.activeHover == nil && (!host.folded || currentHoverTarget() == nil) {
                hoverTracker = HoverTracker()
            }
        }
    }

    func monitorHover() {
        guard let host else { return }
        stopHover()
        if host.activeHover != nil { host.collapse() }
        hoverTracker = HoverTracker()
        refreshHoverEnvironment()
        guard host.hover, host.conflict == nil else { return }
        movementMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged]) { [weak self] _ in
            self?.trackPointer()
        }
        localMovement = NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged]) { [weak self] event in
            self?.trackPointer()
            return event
        }
        trackPointer()
    }

    func trackPointer() {
        guard let host else { return }
        guard BarController.shouldHandlePointerMovement(
            hoverEnabled: host.hover,
            hasConflict: host.conflict != nil,
            hoverTimerRunning: hoverTimer != nil,
            activeHover: host.activeHover != nil,
            pinned: host.pinned,
            leaveDelay: host.leaveDelay,
            folded: host.folded
        ) else {
            if hoverTimer == nil, host.activeHover == nil { hoverTracker = HoverTracker() }
            return
        }
        let hasTarget = host.activeHover == nil ? currentHoverTarget() != nil : false
        guard BarController.shouldRunHoverTimer(
            hoverEnabled: host.hover,
            hasConflict: host.conflict != nil,
            activeHover: host.activeHover != nil,
            pinned: host.pinned,
            leaveDelay: host.leaveDelay,
            folded: host.folded,
            hasTarget: hasTarget
        ) else {
            if host.activeHover == nil { hoverTracker = HoverTracker() }
            return
        }
        host.windowSampler.prefetch(maxAge: WindowListSampler.hoverFoldReuseInterval)
        checkHover()
        syncHoverTimer()
    }

    func clearIndicators() {
        for indicator in indicators.values { indicator.orderOut(nil) }
        indicators.removeAll()
    }

    func updateIndicators() {
        guard let host else { return }
        guard host.hover, host.conflict == nil, host.folded || host.usingDrawer else { clearIndicators(); return }
        var previous = indicators
        for display in host.displays where !fullScreenDisplays.contains(display.id) {
            let options = host.hoverSettings(for: display)
            guard let base = options.topRegion(on: display, otherApp: host.notchApp != nil),
                  let region = display.freeTopRegion(base, menuEnd: menuEnds[display.id],
                                                     arrowX: display.anchorX(host.strip.anchorFrame, displays: host.displays),
                                                     transientX: transientStarts[display.id])
            else { continue }
            let style: TopStyle = options.policy == .split ? .handle : options.style
            guard style != .invisible, !display.hasCutout || options.policy == .split else { continue }
            // 还没用过的屏幕读不到菜单宽度，画出来可能压在菜单上。悬停仍可用，点过这块屏后显示。
            guard host.access != .full || menuEnds[display.id] != nil else { continue }
            let indicator = previous.removeValue(forKey: display.id) ?? TopIndicator()
            indicator.show(region: region, style: style)
            indicators[display.id] = indicator
        }
        for (id, indicator) in previous {
            indicator.orderOut(nil)
            indicators[id] = nil
        }
    }

    func refreshHoverEnvironment() {
        guard let host else { return }
        environmentCheck?.cancel()
        updateIndicators()
        guard host.conflict == nil, let primary = host.displays.first else { return }
        let screens = host.displays
        let pid = host.access == .full ? NSWorkspace.shared.frontmostApplication?.processIdentifier : nil
        let pause = host.hover && host.pauseFullScreen
        let frames = Dictionary(screens.map { ($0.id, $0.frame) }, uniquingKeysWith: { first, _ in first })
        if measuredFrames != frames {
            measuredFrames = frames
            menuEnds.removeAll()
            transientStarts.removeAll()
        }
        environmentCheck = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(120))
            await self?.measureHoverEnvironment(screens: screens, primaryTop: primary.frame.maxY, pid: pid, pause: pause)
            // 收起后胶囊会滑到箭头旁边或消失，接入屏幕时要一秒多才停稳，期间再量两次。
            for wait in [700, 1500] {
                try? await Task.sleep(for: .milliseconds(wait))
                guard !Task.isCancelled, self?.host?.folded == true else { return }
                await self?.measureHoverEnvironment(screens: screens, primaryTop: primary.frame.maxY, pid: pid, pause: pause)
            }
        }
    }

    private func measureHoverEnvironment(screens: [Display], primaryTop: CGFloat, pid: pid_t?, pause: Bool) async {
        guard !Task.isCancelled else { return }
        // 设置窗口在前台时，进程内 AX 查询会返回空值。直接读取 AppKit 的全局坐标。
        let ownMenu = pid == getpid() ? NSApp.mainMenu?.items.map { $0.accessibilityFrame() } : nil
        let result = await AX.runOffMain(timeout: .seconds(2)) {
            let windows = pause ? CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements],
                kCGNullWindowID) as? [[String: Any]] ?? [] : []
            var full = Set<String>()
            var ends: [String: CGFloat] = [:]
            var starts: [String: CGFloat] = [:]
            for display in screens {
                let bar = display.quartzBar(primaryTop: primaryTop)
                if display.coveredByFullScreen(windows, primaryTop: primaryTop) { full.insert(display.id) }
                if let ownMenu {
                    ends[display.id] = ownMenu.filter { !$0.isEmpty && $0.intersects(display.menuRegion) }.map(\.maxX).max()
                } else if let pid {
                    ends[display.id] = MenuReader.menuEnd(pid: pid, region: bar)
                }
                if pid != nil { starts[display.id] = MenuReader.transientStart(in: bar) }
            }
            return (full, ends, starts)
        }
        guard let host, !Task.isCancelled else { return }
        guard let (full, ends, starts) = result else {
            host.strip.updateMenuEnds([:], on: screens)
            return
        }
        fullScreenDisplays = full
        // 只读得到当前活动屏的菜单。其他屏仍显示各自的应用菜单，沿用上次的读数。
        menuEnds.merge(ends) { _, new in new }
        transientStarts = starts
        host.strip.updateMenuEnds(ends, on: screens)
        if let active = host.activeHover, full.contains(active.displayID) { host.collapse(); return }
        updateIndicators()
    }

    func currentHoverTarget() -> HoverTarget? {
        guard let host else { return nil }
        let point = NSEvent.mouseLocation
        guard host.hover, let display = host.displays.first(where: { $0.frame.containsPointer(point) }),
              !fullScreenDisplays.contains(display.id), point.y >= display.menuRegion.minY - 5 else { return nil }
        return display.hoverTarget(at: point, anchor: host.strip.anchorFrame, displays: host.displays,
                                   settings: host.hoverSettings(for: display), otherApp: host.notchApp != nil,
                                   menuEnd: menuEnds[display.id], transientX: transientStarts[display.id])
    }

    func checkHover() {
        guard let host else { return }
        let busy = host.contextMenuVisible || NSEvent.pressedMouseButtons != 0 || NSEvent.modifierFlags.contains(.command)
        if let activeHover = host.activeHover {
            let inside = busy || host.pinned || activeHover.contains(NSEvent.mouseLocation, drawer: host.floatingBar.frame)
            if hoverTracker.shouldClose(inside: inside, now: host.now, delay: host.leaveDelay) {
                resolveMenuOpenForHover { [weak self] menuOpen in
                    guard let self, let host = self.host, let activeHover = host.activeHover else { return }
                    let busy = host.contextMenuVisible || NSEvent.pressedMouseButtons != 0 || NSEvent.modifierFlags.contains(.command)
                    let inside = busy || host.pinned || activeHover.contains(NSEvent.mouseLocation, drawer: host.floatingBar.frame)
                    if menuOpen {
                        self.hoverTracker.suppress(nil)
                    } else if !inside {
                        host.collapse()
                        self.hoverTracker = HoverTracker()
                    }
                }
            }
            return
        }
        guard host.folded, host.panelDisplay == nil, !host.organizer.busy else { return }
        let target = currentHoverTarget()
        if target != nil {
            host.windowSampler.prefetch(maxAge: WindowListSampler.hoverFoldReuseInterval)
        }
        if busy { hoverTracker.suppress(target); return }
        guard hoverTracker.shouldOpen(target, now: host.now, delay: host.hoverDelay), let target else { return }
        resolveMenuOpenForHover { [weak self] menuOpen in
            guard let self, let host = self.host, !menuOpen, host.folded, host.panelDisplay == nil, !host.organizer.busy else { return }
            guard self.currentHoverTarget()?.zoneKey == target.zoneKey else { return }
            host.expand(hoverTarget: target)
        }
    }
}
