import AppKit

struct MenuGeometry: Equatable {
    let region: CGRect
    let safeRegion: CGRect
    let divider: CGRect
    // 溢出时，最左边的「始终隐藏」分隔线会先被系统略掉。收纳区与常驻区之间换区用不到它。
    let hidden: CGRect?
    let anchor: CGRect

    func read(onStats: ((MenuScanStats) -> Void)? = nil) throws -> [MenuEntry] {
        try MenuReader.entries(in: region, dividerX: divider.midX, hiddenX: hidden?.midX,
                               access: .full, requireComplete: true, onStats: onStats)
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
        guard !entries.contains(where: { $0.obscured || ($0.isOverflow && !$0.overflowExpanded) }) else { return false }
        if section == .drawer, entries.contains(where: \.isOverflow) {
            return entries.contains { $0.key == key && $0.canMove && $0.section == .drawer }
        }
        let sectionKeys = entries.filter { $0.section == section && $0.canMove }.map(\.key)
        guard let index = sectionKeys.firstIndex(of: key) else { return false }
        return sectionKeys.dropFirst(index + 1).first == before
    }
}

// MenuBarAgent 异步接管拖动。接管前提前松开，下一次用户松开就可能变成重排的落点。
// 在同一事件流中按先后顺序提交完整的左键手势，保留用户原有的坐标、时间戳和修饰键。
@MainActor final class MenuDragSession {
    enum Phase { case ready, holding, released, interrupted }
    private(set) var phase = Phase.ready
    let tag = Int64.random(in: 1...Int64.max)
    private(set) var deadline = ContinuousClock.now
    private(set) var userPressed = false
    private var userPosition: CGPoint?
    private var userHolding = false
    private var pending: [CGEvent] = []

    func canDrag(at time: ContinuousClock.Instant = .now) -> Bool {
        phase == .holding && time < deadline
    }

    func forward(_ event: CGEvent, at time: ContinuousClock.Instant = .now, post: (CGEvent) -> Void) -> Bool {
        let type = event.type
        guard type == .mouseMoved || type == .leftMouseDown || type == .leftMouseDragged || type == .leftMouseUp else {
            return true
        }
        if event.getIntegerValueField(.eventSourceUserData) != tag {
            userPosition = event.location
            if type == .mouseMoved { return true }
            userPressed = true
            userHolding = type != .leftMouseUp
            guard phase == .holding else { return true }
            pending.append(event.copy() ?? event)
            return false
        }
        switch type {
        case .leftMouseDown where phase == .ready:
            // 用户先按下时，必须等程序自己的按下到达这里并被拦住，才能停用端口。
            guard !userPressed else {
                phase = .interrupted
                return false
            }
            phase = .holding
            deadline = time.advanced(by: .milliseconds(300))
            return true
        case .leftMouseDragged:
            return canDrag(at: time)
        case .leftMouseUp where phase == .holding:
            phase = .released
            guard !pending.isEmpty else { return true }
            post(event)
            flush(post)
            return false
        default:
            return false
        }
    }

    private func flush(_ post: (CGEvent) -> Void) {
        pending.forEach(post)
        pending.removeAll()
    }

    // tapPostEvent 会把原事件送到用户的窗口，但不会把全局指针从菜单栏移回去。
    // 仅在指针还停在本次落点时复位，后来发生的移动始终优先。
    func restorePoint(original: CGPoint, release: CGPoint, cursor: CGPoint) -> CGPoint? {
        guard phase == .released, !userHolding, abs(cursor.x - release.x) < 3, abs(cursor.y - release.y) < 3 else { return nil }
        return userPosition ?? original
    }

    // 事件进入队列后，即使换屏取消也要等本端口收到它。按钮状态可能先变，不能用来代替回执。
    func post(_ event: CGEvent, through port: CFMachPort) async -> Bool {
        let target: Phase = event.type == .leftMouseDown ? .holding : .released
        event.post(tap: .cgSessionEventTap)
        return await Task { @MainActor in
            // 仅在上游丢弃事件或停用端口时放弃等待，避免永久拦住用户输入。
            let delivered = await InteractionEngine.waitUntilOnMain(timeout: .seconds(1), pollInterval: .milliseconds(5)) {
                self.phase == target || self.phase == .interrupted || !CGEvent.tapIsEnabled(tap: port)
            }
            guard delivered, self.phase == target else { return false }
            return await InteractionEngine.waitUntilOnMain(timeout: .milliseconds(80), pollInterval: .milliseconds(5)) {
                if target == .released && self.userHolding { return true }
                return NSEvent.pressedMouseButtons == (target == .holding ? 1 : 0)
            }
        }.value
    }

    // 销毁端口会丢掉已排队、尚未回调的用户事件。复用端口，手势结束即停用。
    private static var port: CFMachPort?
    private static var active: MenuDragSession?
    private static let endOfStreamTag = Int64.random(in: Int64.min ... -1)
    private var afterRelease: ((MenuDragSession) -> Void)?

    // 系统拖动结束时，用户可能仍按着鼠标。这时复位指针会打断其点击。
    // 等原手势松开再复位。用户继续移动时直接让出，不再接管指针。
    func whenReleased(_ restore: @escaping (MenuDragSession) -> Void) {
        if userHolding { afterRelease = restore } else { restore(self) }
    }

    private func finishGesture(on type: CGEventType) {
        guard let restore = afterRelease else { return }
        afterRelease = nil
        Task { @MainActor in
            defer { stop() }
            guard type == .leftMouseUp else { return }
            let released = await InteractionEngine.waitUntilOnMain(timeout: .milliseconds(80), pollInterval: .milliseconds(5)) {
                NSEvent.pressedMouseButtons == 0 && !CGEventSource.buttonState(.hidSystemState, button: .left)
            }
            if released, Self.active === self { restore(self) }
        }
    }

    func install() -> CFMachPort? {
        // 新手势只会在所有按键松开后开始，旧手势的复位请求随之失效。
        if let previous = Self.active {
            guard previous.phase == .released else { return nil }
            previous.stop()
        }
        if let port = Self.port, CFMachPortIsValid(port) {
            CGEvent.tapEnable(tap: port, enable: true)
            guard CGEvent.tapIsEnabled(tap: port) else { return nil }
            Self.active = self
            return port
        }
        let mask = [CGEventType.null, .mouseMoved, .leftMouseDown, .leftMouseDragged, .leftMouseUp]
            .reduce(CGEventMask(0)) { $0 | (1 << $1.rawValue) }
        guard let port = CGEvent.tapCreate(
            tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap, eventsOfInterest: mask,
            callback: { proxy, type, event, _ in
                let pass = MainActor.assumeIsolated {
                    if type == .null {
                        guard event.getIntegerValueField(.eventSourceUserData) == MenuDragSession.endOfStreamTag else { return true }
                        if MenuDragSession.active == nil, let port = MenuDragSession.port {
                            CGEvent.tapEnable(tap: port, enable: false)
                        }
                        return false
                    }
                    guard let session = MenuDragSession.active else { return true }
                    defer { session.finishGesture(on: type) }
                    guard type != .tapDisabledByTimeout, type != .tapDisabledByUserInput else { return false }
                    return session.forward(event) { $0.tapPostEvent(proxy) }
                }
                return pass ? Unmanaged.passUnretained(event) : nil
            }, userInfo: nil
        ), let loop = CFMachPortCreateRunLoopSource(nil, port, 0) else { return nil }
        Self.port = port
        Self.active = self
        CFRunLoopAddSource(CFRunLoopGetMain(), loop, .commonModes)
        return port
    }

    func finish() {
        if afterRelease == nil { stop() }
    }

    private func stop() {
        guard Self.active === self else { return }
        afterRelease = nil
        Self.active = nil
        // 端口被系统停用时，松开已投递但可能没有回调。
        flush { $0.post(tap: .cgSessionEventTap) }
        // 直接停用会让后来的松开绕过端口，抢在排队的按下之前送达。
        // 在同一个事件流里放置空事件，等前面的输入通过后再停用。
        guard let port = Self.port, CGEvent.tapIsEnabled(tap: port), let end = CGEvent(source: nil) else { return }
        end.type = .null
        end.setIntegerValueField(.eventSourceUserData, value: Self.endOfStreamTag)
        end.post(tap: .cgSessionEventTap)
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
        return await drag(from: start, to: end, owner: app, stillCurrent: stillCurrent) { phase, budget in
            await AX.runOffMain(timeout: min(.milliseconds(80), budget)) {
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
        _ = await drag(from: start, to: end, owner: .current, stillCurrent: stillCurrent) { phase, _ in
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
                             stillCurrent: () -> Bool, feedback: (Feedback, Duration) async -> Bool) async -> Bool {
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
            let displays = Display.current()
            let main = CGMainDisplayID()
            guard let down = event(.leftMouseDown, start), let drag = event(.leftMouseDragged, end),
                  let up = event(.leftMouseUp, end), let port = session.install() else { return false }
            defer { session.finish() }
            func sameScreens() -> Bool {
                CGMainDisplayID() == main && Display.current() == displays
            }
            guard NSEvent.pressedMouseButtons == 0, !CGEventSource.buttonState(.hidSystemState, button: .left),
                  stillCurrent() else { return false }
            let pressed = await session.post(down, through: port)
            guard session.phase != .interrupted else { return false }

            func observed(_ phase: Feedback) async -> Bool {
                let limit = ContinuousClock.now.advanced(by: .milliseconds(180))
                let deadline = phase == .landed ? limit : min(limit, session.deadline)
                while !Task.isCancelled, !owner.isTerminated, session.phase != .interrupted, sameScreens() {
                    let budget = ContinuousClock.now.duration(to: deadline)
                    guard budget > .zero else { break }
                    if await feedback(phase, budget) { return true }
                    try? await Task.sleep(until: min(deadline, .now.advanced(by: .milliseconds(10))))
                }
                return false
            }

            // 按下尚未引起系统排序。跨进程核实目标、右邻和屏幕后才能发出第一次拖动。
            let submitted: Bool
            if pressed, !Task.isCancelled, sameScreens(), session.canDrag(),
               await feedback(.pressed, ContinuousClock.now.duration(to: session.deadline)),
               !Task.isCancelled, !owner.isTerminated, stillCurrent(), sameScreens(),
               !session.userPressed, session.canDrag(), CGEvent.tapIsEnabled(tap: port) {
                submitted = true
                drag.post(tap: .cgSessionEventTap)
                if await observed(.lifted), !Task.isCancelled, !owner.isTerminated, sameScreens(),
                   session.canDrag(), CGEvent.tapIsEnabled(tap: port) {
                    drag.post(tap: .cgSessionEventTap)
                }
            } else {
                submitted = false
            }
            guard session.phase != .interrupted else { return false }
            if !submitted || Task.isCancelled || owner.isTerminated || !sameScreens() {
                up.location = cancelPoint(start, from: displays, to: Display.current())
            }
            let released = await session.post(up, through: port)
            // 事件已投递不等于系统已完成重排。按钮和外层分组归位后才可复位指针。
            guard released, sameScreens() else { return submitted && session.phase == .released }
            let settled = submitted ? await observed(.landed) : true
            if settled {
                let release = up.location
                session.whenReleased { completed in
                    guard sameScreens(), NSEvent.pressedMouseButtons == 0,
                          !CGEventSource.buttonState(.hidSystemState, button: .left),
                          let cursor = CGEvent(source: nil)?.location,
                          let target = completed.restorePoint(original: pointer, release: release, cursor: cursor) else { return }
                    CGWarpMouseCursorPosition(target)
                }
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
