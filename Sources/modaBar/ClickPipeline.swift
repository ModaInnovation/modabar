import AppKit
import Foundation
import ModaDesign

/// 点击与展开管线：处理箭头点击、栏内展开、第二菜单栏打开图标和快捷键激活。
@MainActor
final class ClickPipeline {
    weak var host: BarController?

    func clicked(_ event: NSEvent?) {
        guard let host else { return }

        if event?.type == .rightMouseUp || event?.modifierFlags.contains(.control) == true {
            host.showContextMenu()
        } else if event?.modifierFlags.contains(.option) == true {
            host.togglePanel()
        } else {
            toggle()
        }
    }

    func toggle(on screen: Display? = nil) {
        guard let host else { return }

        guard host.conflict == nil else { host.showSettings(); return }
        guard let display = screen ?? host.targetDisplay else { return }
        // 从收起状态直接打开图标时，画面一直是收起的，再点箭头应当展开。
        let looksFolded = host.presentation.isActivating && host.strip.folded && !host.floatingBar.isVisible
        if looksFolded || host.presentation.shouldExpand(on: display) { expand(on: display) } else { collapse() }
    }

    func expand(on screen: Display? = nil, hoverTarget: HoverTarget? = nil) {
        guard let host else { return }

        guard let display = screen ?? host.targetDisplay else { return }
        host.refreshAccess()
        if display.resolve(host.mode(for: display), access: host.access, crowded: host.needsSecondBar(on: display),
                           topHover: hoverTarget?.zone == .top) == .panel {
            host.showDrawer(on: display, hoverTarget: hoverTarget)
        } else {
            revealInline(animatedOn: display)
        }
    }

    func revealRegion(on display: Display) -> CGRect? {
        guard let host else { return nil }

        guard let arrow = display.arrowRegion(anchor: host.strip.anchorFrame, displays: host.displays) else { return nil }
        let left = max(display.frame.maxX - display.statusWidth, host.menuEnds[display.id] ?? display.frame.minX)
        return CGRect(x: left, y: display.menuRegion.minY, width: max(0, arrow.minX - left), height: display.barHeight).integral
    }

    func revealInline(animatedOn display: Display? = nil) {
        guard let host else { return }

        guard host.conflict == nil else { return }
        host.launching?.cancel()
        guard !host.organizer.isSyncing else { return }
        if host.organizer.busy { host.organizer.cancel() }
        let manualHiddenContext = host.captureManualHiddenContext()
        host.transition(to: .inline(display))
        host.clearIndicators()
        host.scheduleFold()
        guard let display, let top = host.displays.first?.frame.maxY, host.strip.folded, let region = revealRegion(on: display) else {
            if let manualHiddenContext {
                host.runManualHiddenCheck(context: manualHiddenContext, completion: { [weak host] in
                    guard let host, case .inline = host.presentation else { return }
                    host.strip.setFolded(false)
                    if let display { host.evaluateSpace(on: display, refresh: true) }
                })
                return
            }
            host.strip.setFolded(false)
            if let display { host.evaluateSpace(on: display, refresh: true) }
            return
        }
        host.inlineReveal.start(region: region, primaryTop: top, snapshot: host.repository.snapshot, activate: { [weak host] entry, intent in
            guard let host, host.presentation == .inline(display) else { return }
            host.openFromDrawer(entry, intent: intent, on: display)
        }) { [weak host] in
            guard let host else { return }
            host.strip.setFolded(false)
            host.evaluateSpace(on: display, refresh: true)
        }
    }

    func collapse(deferFoldForManualHidden: Bool = true) {
        guard let host else { return }

        guard host.conflict == nil else { return }
        host.launching?.cancel()
        guard !host.organizer.isSyncing else { return }
        if host.organizer.busy { host.organizer.cancel() }
        let manualHiddenContext = deferFoldForManualHidden ? host.captureManualHiddenContext() : nil
        host.transition(to: .folded)
        host.hoverTracker.suppress(host.currentHoverTarget())
        // 同一进程切换文档时菜单可能变长，快速收起又会取消展开时尚未完成的测量。
        if StatusStrip.isModern, host.access == .full {
            host.refreshHoverEnvironment()
        } else {
            host.updateIndicators()
        }
        if let manualHiddenContext {
            host.runManualHiddenCheck(context: manualHiddenContext, completion: { [weak host] in
                guard let host, host.folded else { return }
                host.strip.setFolded(true)
            })
        } else {
            host.strip.setFolded(true)
        }
    }

    func openShortcut(_ key: String) {
        guard let host else { return }

        guard host.conflict == nil, let display = host.targetDisplay, !host.organizer.busy,
              !host.contextMenuVisible, !host.presentation.isActivating else { return }
        host.refreshAccess()
        guard host.access == .full else { host.showPanel(on: display, guideOnly: true); return }
        host.shortcutWait?.cancel()
        host.shortcutWait = Task { [weak host] in
            // 等组合键释放，避免把快捷键修饰符带到目标菜单。
            let released = await InteractionEngine.waitUntilOnMain(
                timeout: .milliseconds(1200),
                pollInterval: .milliseconds(20)
            ) {
                NSEvent.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty
            }
            guard released, let host, !Task.isCancelled, host.targetDisplay == display, host.conflict == nil,
                  NSEvent.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty,
                  NSEvent.pressedMouseButtons == 0, !(await host.menuIsOpen()) else { return }
            guard host.accessProvider() == .full else { host.refreshAccess(); return }
            host.shortcutWait = nil
            host.collapse()
            host.openFromDrawer(nil, intent: MenuClickIntent(right: false), shortcutKey: key, on: display)
        }
    }

    func clickTargets(on display: Display, retry: Bool = false, all: Bool = false) async -> (entries: [MenuEntry], region: CGRect)? {
        guard let host else { return nil }

        guard let primary = host.displays.first, !Task.isCancelled else { return nil }
        guard host.accessProvider() == .full else { host.refreshAccess(); return nil }
        host.strip.setFolded(false, revealHidden: all)
        await host.organizer.waitForBarStabilization(timeout: .milliseconds(retry ? 280 : 220))
        guard !Task.isCancelled else { return nil }
        host.strip.syncOrder()
        let region = display.quartzBar(primaryTop: primary.frame.maxY)
        let boundary = display.anchorX(host.strip.markerFrame, displays: host.displays)
        let hidden = all ? MenuSection.validHidden(display.anchorX(host.strip.hiddenFrame, displays: host.displays), leftOf: boundary) : nil
        let prior = host.repository.entries
        ScanSession.shared.beginCycle()
        defer { ScanSession.shared.endCycle() }
        let result = await ScanSession.shared.scanEntries(
            in: region,
            dividerX: boundary,
            hiddenX: hidden,
            access: .full,
            remembered: prior,
            source: "clickTargets",
            force: retry
        )
        guard !Task.isCancelled else { return nil }
        guard host.accessProvider() == .full else { host.refreshAccess(); return nil }
        guard let result, !result.isEmpty else {
            return retry ? nil : await clickTargets(on: display, retry: true, all: all)
        }
        let resolved = host.organizer.layout.resolved(result)
        if !retry, !resolved.contains(where: \.showsInDrawer),
           prior.contains(where: \.showsInDrawer) || !host.organizer.layout.keys(in: .drawer).isEmpty {
            return await clickTargets(on: display, retry: true, all: all)
        }
        // 点击时只展开目标所在的区域。即使命中目标，其他图标的分区也可能不完整。
        // 布局和快捷方式由整理页或面板的完整读取更新。
        return (resolved, region)
    }

    /// 腾出位置后图标会滑入，等目标应用的图标连续两次停在同一位置再点击。
    private func settledTargets(for bundle: String, on display: Display, retry: Bool,
                                all: Bool) async -> (entries: [MenuEntry], region: CGRect)? {
        guard let host else { return nil }
        guard host.room.isHeld else { return await clickTargets(on: display, retry: retry, all: all) }
        let deadline = ProcessInfo.processInfo.systemUptime + 1.2
        var previous: [CGRect] = []
        while !Task.isCancelled {
            if let result = await clickTargets(on: display, retry: true, all: all) {
                let entries = host.room.present(result.entries)
                let frames = entries.filter { $0.bundlePrefix == bundle && !$0.obscured }.map(\.frame)
                if ProcessInfo.processInfo.systemUptime >= deadline || (!frames.isEmpty && frames == previous) {
                    return (entries, result.region)
                }
                previous = frames
            }
            guard ProcessInfo.processInfo.systemUptime < deadline else { return nil }
            try? await Task.sleep(for: .milliseconds(40))
        }
        return nil
    }

    func openFromDrawer(_ entry: MenuEntry?, intent: MenuClickIntent, fromSearch: Bool = false,
                                shortcutKey: String? = nil, on screen: Display? = nil) {
        guard let host else { return }

        guard !host.organizer.isSyncing, let display = screen ?? host.panelDisplay, let primary = host.displays.first,
              screen != nil || host.floatingBar.isVisible else { return }
        let fromFloatingBar = screen == nil && host.floatingBar.isVisible
        let region = display.quartzBar(primaryTop: primary.frame.maxY)
        if entry?.isOverflow == true {
            revealInline()
            host.startPendingScan { [weak host] in
                _ = await InteractionEngine.waitUntilOnMain(
                    timeout: .milliseconds(260),
                    pollInterval: .milliseconds(25),
                    initialDelay: .milliseconds(40)
                ) { [weak host] in
                    host?.strip.markerFrame.map { $0.width < 80 } ?? false
                }
                guard let host, !Task.isCancelled else { return }
                _ = await host.overflow.reveal(in: region)
            }
            return
        }
        let savedHover = host.activeHover
        if host.organizer.busy { host.organizer.cancel() }
        // 右键菜单会在第二菜单栏原处弹出，期间面板保持显示。
        let inPlace = intent.right && intent.origin != nil && fromFloatingBar
        if inPlace {
            host.keepingPanel { host.transition(to: .activating(display)) }
        } else {
            host.transition(to: .activating(display))
        }
        host.startPendingScan { [weak self, weak host] in
            guard let self, let host else { return }
            var sent = false
            var selected: MenuEntry?
            var mirrored: [MirrorItem]?
            var triedDirectAXPress = false
            // 仅当未折叠且实时 AXFrame 确认位于可见状态栏区域内时，才允许直连 AXPress 并校验弹窗确实出现。
            let statusRegion = display.statusRegion(primaryTop: primary.frame.maxY)
            if let entry, shortcutKey == nil, !host.strip.folded, !entry.obscured, !entry.alwaysHidden,
               NSEvent.pressedMouseButtons == 0, !NSEvent.modifierFlags.contains(.command) {
                let tracking = await MenuTracking.begin(pid: entry.pid, region: region)
                let directOutcome = await AX.runOffMain(timeout: .milliseconds(800)) { () -> (attempted: Bool, result: MenuEntry.AXPressOutcome)? in
                    guard let liveFrame = entry.currentFrame else { return nil }
                    let mid = CGPoint(x: liveFrame.midX, y: liveFrame.midY)
                    let isVisible = statusRegion.contains(mid)
                    guard MenuClickPolicy.preferredPath(
                        intent: intent,
                        hasValidElement: true,
                        isOverflow: entry.isOverflow,
                        isVisibleInStatusBar: isVisible,
                        commandHeld: false
                    ) == .directAXPress else { return nil }
                    guard entry.isAXTargetValid() else { return (false, .failed) }
                    return (true, entry.performAXPress(timeout: 0.45, checkValid: false))
                } ?? nil
                guard !Task.isCancelled else { return }
                if let directOutcome, directOutcome.attempted { triedDirectAXPress = true }
                if let pressResult = directOutcome?.result, pressResult != .failed {
                    let appeared = await tracking.waitForNewMenu(timeout: 0.18)
                    guard !Task.isCancelled else { return }
                    if MenuClickPolicy.didAXPressSucceed(outcome: pressResult, menuAppeared: appeared) {
                        sent = true
                        selected = entry
                    }
                }
            }
            // 带修饰键、右键透传或 AXPress 失败/不支持时，降级走展开 + CGEvent 精确点击兜底。
            var lastFailureReason: String?
            var attemptsRun = 0
            var sawOverflow = false
            var overflowWasExpanded = false
            var axFallbackState = "skipped"
            // 图标隐藏时应用仍能响应，直接触发，顶部菜单栏不变。
            if inPlace || host.strip.restricted, intent.flags.isEmpty, let entry {
                let started = ProcessInfo.processInfo.systemUptime
                let response = await HiddenIcon.shared.open(entry, right: intent.right, mirror: inPlace, region: region)
                if response != .none {
                    sent = true
                    selected = entry
                    if case .menu(let items) = response { mirrored = items }
                    host.diagnostics.log(category: "click", event: "drawer_hidden_open", fields: [
                        "result": mirrored != nil ? "mirrored" : "native",
                        "durationMs": String(Int((ProcessInfo.processInfo.systemUptime - started) * 1000)),
                        "rightClick": String(intent.right),
                    ])
                }
                guard !Task.isCancelled else { return }
            }
            // 首次使用或右键时才生成菜单的应用，需要补出图标后点击，不必展开整排。
            if !sent, inPlace || host.strip.restricted, let entry {
                let started = ProcessInfo.processInfo.systemUptime
                var located = started
                defer {
                    host.diagnostics.log(category: "click", event: "drawer_direct_open", fields: [
                        "result": mirrored != nil ? "mirrored" : (sent ? "native" : lastFailureReason ?? "notLocated"),
                        "durationMs": String(Int((ProcessInfo.processInfo.systemUptime - started) * 1000)),
                        "plan": String(MenuMirror.shared.lastPlan),
                        "locateMs": String(Int((located - started) * 1000)),
                        "rightClick": String(intent.right),
                        "restricted": String(host.strip.restricted),
                        "held": String(host.room.isHeld),
                    ])
                }
                let bars = host.displays.map { $0.quartzBar(primaryTop: primary.frame.maxY) }
                let found = await MenuMirror.shared.locate(entry, bars: bars, room: host.room)
                located = ProcessInfo.processInfo.systemUptime
                if let target = found {
                    var response = MenuMirror.Response.none
                    if inPlace, intent.flags.isEmpty, await MenuMirror.shared.isFixed(target) {
                        response = await HiddenIcon.shared.open(entry, right: true, mirror: true, region: region)
                    }
                    guard !Task.isCancelled else { return }
                    if response != .none {
                        sent = true
                        if case .menu(let items) = response { mirrored = items }
                    } else if let bar = bars.first(where: { $0.contains(CGPoint(x: target.frame.midX, y: target.frame.midY)) }) {
                        let warming = host.room.warming
                        try? await Task.sleep(for: warming)
                        // 其他图标陆续就位时，目标可能又移动过。
                        let settled = warming > .zero ? await MenuMirror.shared.locate(entry, bars: bars, room: host.room) : target
                        guard !Task.isCancelled else { return }
                        let outcome = await MenuClick.perform(settled ?? target, intent: intent, region: bar, waitForTarget: true,
                                                              onNative: { if inPlace { host.floatingBar.hide() } })
                        (sent, mirrored, lastFailureReason) = (outcome.sent, outcome.menu, outcome.failureReason)
                    }
                    if sent { selected = entry }
                }
                guard !Task.isCancelled else { return }
            }
            // 上次展开时就没放出，系统又不能单独显示它，再展开一次也不会出现。
            let hopeless = inPlace && entry?.omitted == true && !MenuBarRoom.honors(
                entry.flatMap { NSRunningApplication(processIdentifier: $0.pid)?.bundleURL })
            if hopeless { lastFailureReason = "unsupportedLocation" }
            if !sent, !hopeless {
                var revealAll = fromSearch || shortcutKey != nil || entry?.alwaysHidden == true
                // 系统没放出的图标没有可点的对象，先请系统腾出位置。其他图标在常规查找失败后再试。
                let bundle = entry?.bundlePrefix ?? shortcutKey.map { String($0.prefix { $0 != "/" }) } ?? ""
                let owner = NSRunningApplication.runningApplications(withBundleIdentifier: bundle).first
                // 原处弹出的菜单在前面已经试过腾出位置。
                let plans = inPlace || entry?.isSystem == true || !MenuBarRoom.honors(owner?.bundleURL) ? [] : MenuBarRoom.plans(
                    target: bundle, visible: host.repository.entries, own: Bundle.main.bundleIdentifier ?? "")
                // 同一应用的图标很多时，单独放行也排不下。末尾再留一次，用来读取展开系统溢出区后的结果。
                let room = plans + plans.suffix(1)
                let regular = [[String]](repeating: [], count: 3)
                var missing = entry?.omitted == true
                for (attempt, plan) in (missing ? room + regular : regular + room).enumerated() {
                    guard !Task.isCancelled else { return }
                    if plan.isEmpty {
                        host.room.release()
                    } else {
                        guard missing, host.room.hold(plan) else { continue }
                    }
                    attemptsRun = attempt + 1
                    guard let result = await self.settledTargets(for: bundle, on: display, retry: attempt > 0, all: revealAll) else {
                        lastFailureReason = "clickTargetsEmpty"
                        continue
                    }
                    guard !Task.isCancelled else { return }
                    if result.entries.contains(where: \.isOverflow) { sawOverflow = true }
                    if result.entries.contains(where: { $0.isOverflow && $0.overflowExpanded }) { overflowWasExpanded = true }
                    let match: MenuEntry?
                    if let shortcutKey {
                        let running = Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier))
                        let resolved = ItemLink.resolve(shortcutKey, in: result.entries, running: running)
                        if let resolved, resolved.key != shortcutKey, host.shortcuts.bindings[.item(shortcutKey)] != nil,
                           host.shortcuts.bindings[.item(resolved.key)] != nil { break }
                        match = resolved
                    } else if let entry, entry.omitted {
                        match = entry.resolveOmittedTarget(in: result.entries)
                    } else if let entry {
                        var resolved = entry.drawerTarget(
                            in: result.entries,
                            section: entry.section,
                            knownLayout: host.organizer.layout,
                            appStatusItemCount: nil
                        )
                        let hasCollapsedOverflow = result.entries.contains { $0.isOverflow && !$0.overflowExpanded }
                        let isTruncated = result.entries.contains { $0.isOverflow || $0.obscured }
                        if resolved == nil, isTruncated, !hasCollapsedOverflow,
                           entry.key.hasSuffix("/"), !entry.isSystem, entry.reading == nil {
                            let count = await AX.runOffMain(timeout: .milliseconds(350)) {
                                MenuReader.extrasItemCount(of: entry.pid)
                            } ?? nil
                            guard !Task.isCancelled else { return }
                            resolved = entry.drawerTarget(
                                in: result.entries,
                                section: entry.section,
                                knownLayout: host.organizer.layout,
                                appStatusItemCount: count
                            )
                        }
                        match = resolved
                    } else {
                        match = nil
                    }
                    let truncated = result.entries.contains { $0.isOverflow || $0.obscured }
                    // 腾出位置后仍没出现，且已没有图标被挤掉，说明应用不受这项限制管理，不必再收紧。
                    missing = (match == nil || match?.obscured == true) && truncated
                    if host.room.isHeld, match == nil || match?.obscured == true {
                        lastFailureReason = "roomNotFound"
                        if plan == plans.last, result.entries.contains(where: { $0.isOverflow && !$0.overflowExpanded }) {
                            _ = await host.overflow.reveal(in: region)
                        }
                        continue
                    }
                    if (match == nil || match?.obscured == true),
                       result.entries.contains(where: { $0.isOverflow && !$0.overflowExpanded }) {
                        _ = await host.overflow.reveal(in: region)
                        continue
                    }
                    // 展开后仍没有，说明这块屏幕放不下，再试也不会出现。
                    if match == nil, entry?.omitted == true {
                        lastFailureReason = "omittedNotFound"
                        break
                    }
                    guard let target = match else {
                        // 隐藏分隔之间夹着新图标时，局部展开会漏读它，或把它归到始终隐藏区。
                        // 下一轮按刷新面板时的完整范围核对，仍要求进程、标识和分区匹配。
                        if entry?.section == .drawer, host.strip.hasExpandedHiddenDivider {
                            revealAll = true
                        }
                        lastFailureReason = "drawerTargetNil"
                        continue
                    }
                    selected = target
                    if target.recovered, MenuClickPolicy.canFallbackToAXPress(
                        intent: intent,
                        isOverflow: target.isOverflow,
                        triedDirectAXPress: triedDirectAXPress,
                        pressedMouseButtons: NSEvent.pressedMouseButtons,
                        commandHeld: NSEvent.modifierFlags.contains(.command)
                    ) {
                        let tracking = await MenuTracking.begin(pid: target.pid, region: region)
                        sent = await AX.runOffMain(timeout: .seconds(2)) { target.activate() } == true
                        if sent { await tracking.waitForDismissal() }
                        break
                    }
                    guard !target.obscured else {
                        lastFailureReason = "obscured"
                        continue
                    }
                    let point = CGPoint(x: target.frame.midX, y: target.frame.midY)
                    // 系统展开溢出区后，图标会排到刘海左侧。点击前仍会核对命中的目标。
                    let expanded = result.entries.contains { $0.isOverflow && $0.overflowExpanded }
                    guard (expanded ? region : display.statusRegion(primaryTop: primary.frame.maxY)).contains(point) else {
                        lastFailureReason = "outsideRegion"
                        continue
                    }
                    guard !result.entries.contains(where: { $0.id != target.id && !$0.obscured && $0.frame.contains(point) }) else {
                        lastFailureReason = "overlap"
                        continue
                    }
                    try? await Task.sleep(for: host.room.warming)
                    guard !Task.isCancelled else { return }
                    let outcome = await MenuClick.perform(target, intent: intent, region: result.region,
                                                          waitForTarget: expanded || host.room.isHeld,
                                                          onNative: { if inPlace { host.floatingBar.hide() } })
                    sent = outcome.sent
                    mirrored = outcome.menu
                    if !sent { lastFailureReason = outcome.failureReason ?? "cgEventRejected" }
                    if sent || !intent.matchesHeldKeys(CGEventSource.flagsState(.hidSystemState)) { break }
                }
            }
            guard !Task.isCancelled else { return }
            if !sent, let fallbackTarget = selected, !fallbackTarget.recovered,
               MenuClickPolicy.canFallbackToAXPress(
                   intent: intent,
                   isOverflow: fallbackTarget.isOverflow,
                   triedDirectAXPress: triedDirectAXPress,
                   pressedMouseButtons: NSEvent.pressedMouseButtons,
                   commandHeld: NSEvent.modifierFlags.contains(.command)
               ),
               intent.matchesHeldKeys(CGEventSource.flagsState(.hidSystemState)) {
                let tracking = await MenuTracking.begin(pid: fallbackTarget.pid, region: region)
                let pressResult = await AX.runOffMain(timeout: .milliseconds(800)) {
                    fallbackTarget.performAXPress(timeout: 0.45, checkValid: true)
                } ?? .failed
                guard !Task.isCancelled else { return }
                if pressResult != .failed {
                    let appeared = await tracking.waitForNewMenu(timeout: 0.25)
                    guard !Task.isCancelled else { return }
                    if MenuClickPolicy.didAXPressSucceed(outcome: pressResult, menuAppeared: appeared) {
                        sent = true
                        axFallbackState = "succeeded"
                        host.diagnostics.log(
                            category: "click",
                            event: "drawer_ax_fallback",
                            fields: [
                                "reason": lastFailureReason ?? "unknown",
                                "attempts": String(attemptsRun),
                                "hasOverflow": String(sawOverflow),
                                "overflowExpanded": String(overflowWasExpanded),
                                "axFallback": "succeeded",
                            ]
                        )
                        await tracking.waitForDismissal()
                    } else {
                        axFallbackState = "failed"
                    }
                } else {
                    axFallbackState = "failed"
                }
            }
            guard !Task.isCancelled else { return }
            if sent, let mirrored, let origin = intent.origin {
                if let selected { host.quick.record(selected) }
                host.keepingPanel { host.showDrawer(on: display, hoverTarget: savedHover) }
                self.popUp(mirrored, at: origin)
                return
            }
            if sent {
                host.collapse()
                if let selected { host.quick.record(selected) }
                return
            }
            // 只有左键才可退回到打开应用。右键需要原图标的上下文菜单。
            if !intent.right, let entry, entry.omitted, selected == nil, entry.reading == nil,
               let app = NSRunningApplication(processIdentifier: entry.pid), let url = AppOwner.url(of: app) ?? app.bundleURL {
                host.collapse()
                _ = try? await NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
                return
            }
            let resolvedReason = !intent.matchesHeldKeys(CGEventSource.flagsState(.hidSystemState))
                ? "modifiersReleased"
                : (lastFailureReason ?? "unknown")
            host.diagnostics.log(
                level: .warning,
                category: "click",
                event: "drawer_open_failed",
                fields: [
                    "reason": resolvedReason,
                    "attempts": String(attemptsRun),
                    "hasOverflow": String(sawOverflow),
                    "overflowExpanded": String(overflowWasExpanded),
                    "fromFloatingBar": String(fromFloatingBar),
                    "rightClick": String(intent.right),
                    "hasModifiers": String(!intent.flags.isEmpty),
                    "omitted": String(entry?.omitted == true),
                    "recovered": String(selected?.recovered == true),
                    "axFallback": axFallbackState,
                ]
            )
            let message: String
            if !intent.matchesHeldKeys(CGEventSource.flagsState(.hidSystemState)) {
                message = tr("修饰键已松开，本次点击已取消")
            } else if let shortcutKey {
                message = tr("未能确认「%@」的位置，请确认应用已运行。", ItemLink.title(shortcutKey))
            } else if entry?.omitted == true, selected == nil {
                message = tr("屏幕空间不足，macOS 暂时没有显示这个图标。")
            } else {
                message = tr("这个图标已移动或暂时无法打开，已为你刷新。")
            }
            if inPlace, let entry, let origin = intent.origin,
               intent.matchesHeldKeys(CGEventSource.flagsState(.hidSystemState)) {
                let app = AppOwner.host(of: entry.pid)
                host.keepingPanel { host.showDrawer(on: display, hoverTarget: savedHover) }
                self.popUp([MirrorItem(title: message, enabled: false), MirrorItem(),
                            MirrorItem(title: tr("打开「%@」", app?.name ?? entry.displayName), enabled: app != nil)],
                           at: origin, app: app?.url)
                return
            }
            // 激活失败时使用浮层内联 2 秒提示或 ModaHUD，并静默刷新快照，绝不再突然弹出搜索框报错。
            if fromFloatingBar, host.access == .full {
                host.showDrawer(on: display, hoverTarget: savedHover)
                host.floatingBar.model.showNotice(message, tone: .warning, duration: 2.0)
                if !host.floatingBar.model.isRefreshing {
                    host.silentRefreshSnapshot(on: display)
                }
            } else {
                host.collapse()
                ModaHUD.shared.show(message: message, tone: .warning, duration: 2.2)
                host.silentRefreshSnapshot(on: display)
            }
        }
    }

    /// 在第二菜单栏原处弹出菜单。选中后收起面板，再由原应用执行，或打开 `app`。
    private func popUp(_ items: [MirrorItem], at origin: CGPoint, app: URL? = nil) {
        // 离开当前任务再弹出，避免菜单打开期间主队列无法处理其他事件。
        RunLoop.main.perform(inModes: [.common]) { [weak host] in
            MainActor.assumeIsolated {
                guard let host, host.floatingBar.isVisible else { return }
                host.contextMenuVisible = true
                defer { host.contextMenuVisible = false }
                MenuMirror.shared.popUp(items, at: origin) { [weak host] element in
                    // 先执行再收起，避免排在收起后的扫描后面。
                    defer { host?.collapse() }
                    guard let element else {
                        if let app { NSWorkspace.shared.openApplication(at: app, configuration: NSWorkspace.OpenConfiguration()) }
                        return
                    }
                    let press = OperationQueue()
                    Task {
                        let status = await AX.runOffMain(timeout: .seconds(3), operationQueue: press) {
                            AXUIElementPerformAction(element, kAXPressAction as CFString)
                        } ?? .cannotComplete
                        // 命令弹出对话框时，应用会等它关闭才回应，超时不算失败。
                        guard status != .success, status != .cannotComplete else { return }
                        DiagnosticsCenter.shared.log(level: .warning, category: "click", event: "mirror_pick_failed",
                                                     fields: ["reason": String(status.rawValue)])
                        ModaHUD.shared.show(message: tr("这个图标已移动或暂时无法打开，已为你刷新。"), tone: .warning, duration: 2.2)
                    }
                }
            }
        }
    }

    func open(_ entry: MenuEntry, rightClick: Bool = false) {
        guard let host else { return }

        guard let display = host.panelDisplay else { return }
        guard host.access == host.accessProvider() else { host.refreshAccess(); return }
        if host.access == .full {
            if rightClick {
                host.shortcutWait?.cancel()
                host.shortcutWait = Task { [weak host] in
                    defer { host?.shortcutWait = nil }
                    let released = await InteractionEngine.waitUntilOnMain(timeout: .milliseconds(700), pollInterval: .milliseconds(20)) {
                        NSEvent.modifierFlags.intersection([.command, .option, .control]).isEmpty
                    }
                    guard released, let host, !Task.isCancelled, host.panelDisplay == display, host.conflict == nil,
                          NSEvent.modifierFlags.intersection([.command, .option, .control]).isEmpty else { return }
                    guard host.accessProvider() == .full else { host.refreshAccess(); return }
                    host.openFromDrawer(entry, intent: MenuClickIntent(right: true), fromSearch: true)
                }
            } else {
                openFromDrawer(entry, intent: MenuClickIntent(right: false), fromSearch: true)
            }
            return
        }
        if rightClick {
            host.floatingBar.model.showNotice(tr("需要完整授权才能打开右键菜单。"), tone: .warning, duration: 2.0)
            return
        }
        host.transition(to: .activating(display))
        host.startPendingScan { [weak host] in
            guard let host, !Task.isCancelled else { return }
            host.strip.setFolded(false)
            try? await Task.sleep(for: .milliseconds(150))
            guard !Task.isCancelled else { return }
            guard host.access == host.accessProvider() else { host.refreshAccess(); return }
            let success = await AX.runOffMain(timeout: .seconds(2)) { entry.activate() } == true
            guard !Task.isCancelled else { return }
            host.collapse()
            if !success {
                ModaHUD.shared.show(message: tr("这个图标已移动或暂时无法打开，已为你刷新。"), tone: .warning, duration: 2.2)
            }
        }
    }


}
