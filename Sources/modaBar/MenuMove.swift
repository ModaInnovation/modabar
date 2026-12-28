import AppKit

struct MenuGeometry: Equatable {
    let region: CGRect
    let safeRegion: CGRect
    let divider: CGRect
    // 溢出时，最左边的「始终隐藏」分隔线会先被系统略掉。收纳区与常驻区之间换区用不到它。
    let hidden: CGRect?
    let anchor: CGRect

    func read(onStats: ((MenuScanStats) -> Void)? = nil) throws -> [MenuEntry] {
        try MenuReader.entries(in: region, dividerX: divider.midX, hiddenX: hidden?.midX, access: .full, onStats: onStats)
    }

    func destination(for move: LayoutMove, items: [MenuEntry]) -> CGPoint? {
        let group = items.filter { $0.key != move.key && $0.section == move.section && !$0.isOverflow }
        // 溢出时收纳区的次序只保存、不排列系统栏，放到分隔线左侧即可。
        if let next = move.before, !(move.section == .drawer && items.contains(where: \.isOverflow)) {
            guard let target = group.first(where: { $0.key == next }) else { return nil }
            guard let source = items.first(where: { $0.key == move.key }) else { return nil }
            // 向左跨过相邻图标时需越过系统的吸附范围，但不得越过分隔线或锚点落入夹缝。
            let left = source.frame.midX > target.frame.midX
            var x = max(region.minX + 1, target.frame.minX + (left ? -12 : 2))
            switch move.section {
            case .visible:
                x = min(region.maxX - 1, max(x, anchor.maxX + 2))
            case .drawer:
                x = min(x, max(region.minX + 1, divider.minX - 2))
            case .hidden:
                break
            }
            return CGPoint(x: x, y: region.midY)
        }
        let x: CGFloat
        switch move.section {
        case .hidden:
            guard let hidden else { return nil }
            x = hidden.minX + 2
        case .drawer:
            x = max(region.minX + 1, divider.minX - 2)
        case .visible:
            if let last = group.last(where: \.canMove) {
                x = min(region.maxX - 1, max(last.frame.maxX - 2, anchor.maxX + 2))
            } else {
                x = min(region.maxX - 1, anchor.maxX + 2)
            }
        }
        return CGPoint(x: x, y: region.midY)
    }
}

extension MenuGeometry {
    // 分隔线被系统略掉后，外接屏会返回菜单栏最右端的假坐标，按读不到处理。
    static func hiddenDivider(_ frame: CGRect?, leftOf divider: CGRect) -> CGRect? {
        frame.flatMap { $0.midX < divider.midX ? $0 : nil }
    }

    init?(
        display: Display,
        primaryTop: CGFloat,
        displays: [Display],
        anchorFrame: CGRect?,
        markerFrame: CGRect?,
        hiddenFrame: CGRect?,
        allowCrossDisplay: Bool = false
    ) {
        let bar = display.quartzBar(primaryTop: primaryTop)
        let pool = displays.isEmpty ? [display] : displays
        func convert(_ frame: CGRect?, maxWidth: CGFloat? = nil) -> CGRect? {
            guard let frame, !frame.isEmpty else { return nil }
            if let maxWidth, frame.width >= maxWidth { return nil }
            if frame.intersects(display.menuRegion) {
                return CGRect(x: frame.minX, y: primaryTop - frame.maxY, width: frame.width, height: frame.height)
            }
            guard allowCrossDisplay,
                  let projectedMidX = display.anchorX(frame, displays: pool) else { return nil }
            let height = min(frame.height, bar.height)
            return CGRect(x: projectedMidX - frame.width / 2, y: bar.minY, width: frame.width, height: height)
        }
        guard let divider = convert(markerFrame, maxWidth: 80),
              let anchor = convert(anchorFrame),
              divider.midX < anchor.midX else { return nil }
        self.region = bar
        self.safeRegion = display.statusRegion(primaryTop: primaryTop)
        self.divider = divider
        self.hidden = Self.hiddenDivider(convert(hiddenFrame, maxWidth: 80), leftOf: divider)
        self.anchor = anchor
    }

    @MainActor init?(
        display: Display,
        primaryTop: CGFloat,
        displays: [Display] = [],
        strip: StatusStrip,
        allowCrossDisplay: Bool = !StatusStrip.isModern
    ) {
        if StatusStrip.isModern, !strip.markerVisible { return nil }
        self.init(
            display: display,
            primaryTop: primaryTop,
            displays: displays,
            anchorFrame: strip.anchorFrame,
            markerFrame: strip.markerFrame,
            hiddenFrame: StatusStrip.isModern && !strip.hiddenVisible ? nil : strip.hiddenFrame,
            allowCrossDisplay: allowCrossDisplay
        )
    }
}

extension LayoutMove {
    func matches(_ entries: [MenuEntry]) -> Bool {
        if section == .drawer, entries.contains(where: \.isOverflow) {
            return entries.contains { $0.key == key && $0.canMove && $0.section == .drawer }
        }
        let sectionKeys = entries.filter { $0.section == section && $0.canMove }.map(\.key)
        guard let index = sectionKeys.firstIndex(of: key) else { return false }
        return sectionKeys.dropFirst(index + 1).first == before
    }
}

// MenuBarAgent 用同一次左键手势的松开位置决定重排还是移除。它接管前后，
// 另一次按下都可能把松开事件送到别的窗口。保护仅从自己的按下到自己的松开。
final class MenuDragSession {
    enum Phase { case ready, holding, released, interrupted }
    private(set) var phase = Phase.ready
    let tag = Int64.random(in: 1...Int64.max)
    private var deadline = ContinuousClock.now

    func canDrag(at time: ContinuousClock.Instant = .now) -> Bool {
        phase == .holding && time < deadline
    }

    func allows(_ type: CGEventType, own: Bool, now: ContinuousClock.Instant = .now) -> Bool {
        guard type == .leftMouseDown || type == .leftMouseDragged || type == .leftMouseUp else { return true }
        if own {
            guard phase != .interrupted else { return false }
            if type == .leftMouseDown {
                phase = .holding
                deadline = now.advanced(by: .milliseconds(300))
            }
            if type == .leftMouseUp { phase = .released }
            return true
        }
        // 用户先按下时，原样交给用户，取消尚未发出的整组手势。
        if phase == .ready { phase = .interrupted }
        return !canDrag(at: now)
    }

    // 即使外层因换屏取消，已经排进事件队列的按下和松开也必须成对处理。
    @MainActor func waitFor(_ target: Phase) async -> Bool {
        await Task { @MainActor in
            await InteractionEngine.waitUntilOnMain(timeout: .milliseconds(80), pollInterval: .milliseconds(5)) {
                self.phase == target && NSEvent.pressedMouseButtons == (target == .holding ? 1 : 0)
            }
        }.value
    }

    // 只在主线程的本次拖动期间接收左键事件，不监听指针移动、滚轮或键盘。
    @MainActor func install() -> CFMachPort? {
        let mask = [CGEventType.leftMouseDown, .leftMouseDragged, .leftMouseUp]
            .reduce(CGEventMask(0)) { $0 | (1 << $1.rawValue) }
        guard let port = CGEvent.tapCreate(
            tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap, eventsOfInterest: mask,
            callback: { _, type, event, context in
                guard let context, type != .tapDisabledByTimeout, type != .tapDisabledByUserInput else {
                    return Unmanaged.passUnretained(event)
                }
                let session = Unmanaged<MenuDragSession>.fromOpaque(context).takeUnretainedValue()
                let own = event.getIntegerValueField(.eventSourceUserData) == session.tag
                return session.allows(type, own: own) ? Unmanaged.passUnretained(event) : nil
            }, userInfo: Unmanaged.passUnretained(self).toOpaque()
        ), let loop = CFMachPortCreateRunLoopSource(nil, port, 0) else { return nil }
        CFRunLoopAddSource(CFRunLoopGetMain(), loop, .commonModes)
        return port
    }
}

@MainActor enum MenuDrag {
    private enum Feedback { case pressed, lifted, landed }
    private(set) static var isPosting = false

    static var canBegin: Bool {
        !isPosting && !Task.isCancelled && NSEvent.pressedMouseButtons == 0
            && !CGEventSource.buttonState(.hidSystemState, button: .left)
            && !CGEventSource.keyState(.hidSystemState, key: 55)
            && !CGEventSource.keyState(.hidSystemState, key: 54)
    }

    // 拖动之前按最新坐标重新定位，始终在菜单栏内按下和松开。
    static func perform(_ move: LayoutMove, entries: [MenuEntry], geometry: MenuGeometry,
                        stillCurrent: () -> Bool) async -> Bool {
        guard let item = entries.first(where: { $0.key == move.key && $0.canMove }),
              let end = geometry.destination(for: move, items: entries),
              MenuAccess.current() == .full, canBegin, stillCurrent() else { return false }
        let start = CGPoint(x: item.frame.midX, y: item.frame.midY)
        // 系统展开溢出区后，图标会排到刘海左侧，那里也可以拖动。
        let region = entries.contains(where: \.overflowExpanded) ? geometry.region : geometry.safeRegion
        guard region.contains(start), region.contains(end),
              !item.obscured,
              // 溢出区刚展开时，图标还在移动，按坐标暂时查不到它。
              await InteractionEngine.waitUntil(timeout: .milliseconds(700), pollInterval: .milliseconds(60),
                                                condition: { await item.containsTargetOffMain(at: start, timeout: .milliseconds(250)) }),
              // 等待期间用户可能已开始操作鼠标。
              canBegin, stillCurrent() else { return false }
        let owner = await AX.runOffMain(timeout: .milliseconds(200)) { () -> pid_t? in
            AX.setTimeout(item.element, seconds: 0.15)
            var pid: pid_t = 0
            return AXUIElementGetPid(item.element, &pid) == .success ? pid : nil
        } ?? nil
        guard owner == item.pid, let app = NSRunningApplication(processIdentifier: item.pid),
              stillCurrent() else { return false }
        let neighbor = move.before.flatMap { key in entries.first { $0.key == key } }
        let crossed = entries.first {
            $0.artworkGroup != nil && !$0.obscured && !$0.isOverflow
                && $0.frame.midX > min(start.x, end.x) && $0.frame.midX < max(start.x, end.x)
        }
        return await drag(from: start, to: end, owner: app, stillCurrent: stillCurrent) { phase in
            await AX.runOffMain(timeout: .milliseconds(80)) {
                switch phase {
                case .pressed:
                    guard item.containsTarget(at: start), item.currentFrame == item.frame else { return false }
                    return neighbor.map { $0.currentFrame == $0.frame && $0.isAXTargetValid(timeout: 0.05) } ?? true
                case .lifted:
                    // 系统可能先移动按钮，也可能先把被跨过的图标平移一个槽位。
                    if let button = AX.frame(item.element, timeout: 0.03),
                       button.contains(end), abs(button.midX - start.x) > 1 { return true }
                    guard let crossed, let group = crossed.artworkGroup,
                          let current = AX.frame(group, timeout: 0.03) else { return false }
                    let shift = start.x > end.x ? item.frame.width : -item.frame.width
                    return current == crossed.frame.offsetBy(dx: shift, dy: 0)
                case .landed:
                    guard let group = item.currentFrame, let button = AX.frame(item.element, timeout: 0.03) else { return false }
                    return abs(group.midX - start.x) > 1 && abs(group.midX - button.midX) <= 1 && region.contains(CGPoint(x: group.midX, y: group.midY))
                }
            } == true
        }
    }

    // 系统命中的必须是当前进程中同一个分隔按钮。访问本进程的 AX 对象时也要让出主线程。
    static func moveDivider(named name: String, from start: CGPoint, to end: CGPoint, expectedMinX: CGFloat,
                            window: NSWindow, stillCurrent: () -> Bool) async {
        guard canBegin, MenuAccess.current() == .full, !name.isEmpty else { return }
        let hit = await AX.runOffMain(timeout: .milliseconds(300)) {
            var pid: pid_t = 0
            let (error, target) = AX.elementAtPosition(start)
            guard error == .success, let target, AXUIElementGetPid(target, &pid) == .success,
                  pid == getpid(), AX.read(target, kAXIdentifierAttribute) as? String == name,
                  AX.frame(target)?.contains(start) == true else { return false }
            return true
        }
        guard hit == true, stillCurrent() else { return }
        _ = await drag(from: start, to: end, owner: .current, stillCurrent: stillCurrent) { phase in
            switch phase {
            case .pressed: abs(window.frame.midX - start.x) <= 1
            case .lifted: abs(window.frame.midX - start.x) > 1
            case .landed: abs(window.frame.minX - expectedMinX) <= 2
            }
        }
    }

    // 拔屏时原坐标可能已在桌面上。取消也必须在仍可用的菜单栏内松开。
    static func cancelPoint(_ start: CGPoint, from displays: [Display], to current: [Display]) -> CGPoint {
        guard let primary = current.first, let oldTop = displays.first?.frame.maxY,
              let old = displays.first(where: { $0.quartzBar(primaryTop: oldTop).contains(start) }) else { return start }
        let screen = current.first { $0.id == old.id } ?? primary
        let bar = screen.statusRegion(primaryTop: primary.frame.maxY)
        let offset = old.frame.maxX - start.x
        let x = min(bar.maxX - 1, max(bar.minX + 1, bar.maxX - offset))
        return CGPoint(x: x, y: bar.midY)
    }

    private static func drag(from start: CGPoint, to end: CGPoint, owner: NSRunningApplication,
                             stillCurrent: () -> Bool, feedback: (Feedback) async -> Bool) async -> Bool {
        guard canBegin, !owner.isTerminated, MenuAccess.current() == .full,
              let source = CGEventSource(stateID: StatusStrip.isModern ? .privateState : .combinedSessionState) else { return false }
        isPosting = true
        defer { isPosting = false }
        func event(_ type: CGEventType, _ point: CGPoint) -> CGEvent? {
            guard let event = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: point,
                                      mouseButton: .left) else { return nil }
            event.flags = type == .leftMouseDown || type == .leftMouseDragged ? .maskCommand : []
            event.setIntegerValueField(.mouseEventClickState, value: 1)
            return event
        }
        guard let pointer = CGEvent(source: nil)?.location else { return false }
        if StatusStrip.isModern {
            // MenuBarAgent 异步接管拖动。提前松开会让下一次用户手势成为本次的落点。
            let session = MenuDragSession()
            source.userData = session.tag
            guard let down = event(.leftMouseDown, start), let drag = event(.leftMouseDragged, end),
                  let up = event(.leftMouseUp, end), let port = session.install() else { return false }
            defer { withExtendedLifetime(session) { CFMachPortInvalidate(port) } }
            let displays = Display.current()
            let main = CGMainDisplayID()
            func sameScreens() -> Bool {
                CGMainDisplayID() == main && Display.current() == displays
            }
            guard NSEvent.pressedMouseButtons == 0, !CGEventSource.buttonState(.hidSystemState, button: .left),
                  stillCurrent() else { return false }
            down.post(tap: .cgSessionEventTap)
            let pressed = await session.waitFor(.holding)
            guard session.phase != .interrupted else { return false }

            func observed(_ phase: Feedback) async -> Bool {
                let limit = ContinuousClock.now.advanced(by: .milliseconds(180))
                while !Task.isCancelled, !owner.isTerminated, ContinuousClock.now < limit, sameScreens() {
                    if await feedback(phase) { return true }
                    try? await Task.sleep(for: .milliseconds(10))
                }
                return false
            }

            // 按下尚未引起系统排序。跨进程核实目标、右邻和屏幕后才能发出第一次拖动。
            let submitted: Bool
            if pressed, !Task.isCancelled, sameScreens(), await feedback(.pressed),
               !Task.isCancelled, !owner.isTerminated, stillCurrent(), sameScreens(),
               session.canDrag(), CGEvent.tapIsEnabled(tap: port) {
                submitted = true
                drag.post(tap: .cgSessionEventTap)
                if await observed(.lifted), !Task.isCancelled, !owner.isTerminated, sameScreens(),
                   session.canDrag(), CGEvent.tapIsEnabled(tap: port) {
                    drag.post(tap: .cgSessionEventTap)
                }
            } else {
                submitted = false
            }
            if !submitted || Task.isCancelled || owner.isTerminated || !sameScreens() {
                up.location = cancelPoint(start, from: displays, to: Display.current())
            }
            up.post(tap: .cgSessionEventTap)
            let released = await session.waitFor(.released)
            // 事件已投递不等于系统已完成重排。按钮和外层分组归位后才可复位指针。
            guard released, sameScreens() else { return submitted }
            let settled = submitted ? await observed(.landed) : true
            if settled, sameScreens(),
               NSEvent.pressedMouseButtons == 0, !CGEventSource.buttonState(.hidSystemState, button: .left),
               let cursor = CGEvent(source: nil)?.location,
               abs(cursor.x - up.location.x) < 3, abs(cursor.y - up.location.y) < 3 {
                CGWarpMouseCursorPosition(pointer)
            }
            return submitted
        }
        guard let down = event(.leftMouseDown, start), let up = event(.leftMouseUp, end) else { return false }
        down.post(tap: .cghidEventTap)
        var released = false
        defer { if !released { event(.leftMouseUp, start)?.post(tap: .cghidEventTap) } }
        try? await Task.sleep(for: .milliseconds(95))
        let steps = max(10, min(20, Int(abs(end.x - start.x) / 26)))
        for step in 1...steps {
            guard !Task.isCancelled, !owner.isTerminated else { return false }
            let x = start.x + (end.x - start.x) * CGFloat(step) / CGFloat(steps)
            event(.leftMouseDragged, CGPoint(x: x, y: start.y))?.post(tap: .cghidEventTap)
            try? await Task.sleep(for: .milliseconds(16))
        }
        try? await Task.sleep(for: .milliseconds(130))
        guard !Task.isCancelled else { return false }
        up.post(tap: .cghidEventTap)
        released = true
        try? await Task.sleep(for: .milliseconds(90))
        if let current = CGEvent(source: nil)?.location,
           abs(current.x - end.x) < 3, abs(current.y - end.y) < 3 { CGWarpMouseCursorPosition(pointer) }
        return true
    }
}
