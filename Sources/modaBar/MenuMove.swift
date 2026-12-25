import AppKit

struct MenuGeometry {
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

@MainActor enum MenuDrag {
    // 拖动之前按最新坐标重新定位，始终在菜单栏内按下和松开。
    static func perform(_ move: LayoutMove, entries: [MenuEntry], geometry: MenuGeometry) async -> Bool {
        guard let item = entries.first(where: { $0.key == move.key && $0.canMove }),
              let end = geometry.destination(for: move, items: entries),
              MenuAccess.current() == .full, !Task.isCancelled,
              NSEvent.pressedMouseButtons == 0,
              !CGEventSource.keyState(.hidSystemState, key: 55),
              !CGEventSource.keyState(.hidSystemState, key: 54) else { return false }
        let start = CGPoint(x: item.frame.midX, y: item.frame.midY)
        // 系统展开溢出区后，图标会排到刘海左侧，那里也可以拖动。
        let region = entries.contains(where: \.overflowExpanded) ? geometry.region : geometry.safeRegion
        guard region.contains(start), region.contains(end),
              !item.obscured,
              // 溢出区刚展开时，图标还在移动，按坐标暂时查不到它。
              await InteractionEngine.waitUntil(timeout: .milliseconds(700), pollInterval: .milliseconds(60),
                                                condition: { await item.containsTargetOffMain(at: start, timeout: .milliseconds(250)) }),
              // 等待期间用户可能已开始操作鼠标。
              !Task.isCancelled, NSEvent.pressedMouseButtons == 0,
              let source = CGEventSource(stateID: .combinedSessionState) else { return false }
        let owner = await AX.runOffMain(timeout: .milliseconds(200)) { () -> pid_t? in
            AX.setTimeout(item.element, seconds: 0.15)
            var pid: pid_t = 0
            return AXUIElementGetPid(item.element, &pid) == .success ? pid : nil
        } ?? nil
        guard owner == item.pid, !Task.isCancelled, NSEvent.pressedMouseButtons == 0,
              let app = NSRunningApplication(processIdentifier: item.pid), !app.isTerminated else { return false }
        let pointer = CGEvent(source: nil)?.location
        func send(_ type: CGEventType, _ point: CGPoint) {
            let event = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: point, mouseButton: .left)
            event?.flags = type == .leftMouseUp ? [] : .maskCommand
            event?.setIntegerValueField(.mouseEventClickState, value: 1)
            event?.post(tap: .cghidEventTap)
        }
        send(.leftMouseDown, start)
        var released = false
        defer { if !released { send(.leftMouseUp, start) } }
        try? await Task.sleep(for: .milliseconds(95))
        let steps = max(10, min(20, Int(abs(end.x - start.x) / 26)))
        for step in 1...steps {
            guard !Task.isCancelled, !app.isTerminated else { return false }
            let x = start.x + (end.x - start.x) * CGFloat(step) / CGFloat(steps)
            send(.leftMouseDragged, CGPoint(x: x, y: start.y))
            try? await Task.sleep(for: .milliseconds(16))
        }
        try? await Task.sleep(for: .milliseconds(130))
        guard !Task.isCancelled else { return false }
        send(.leftMouseUp, end)
        released = true
        try? await Task.sleep(for: .milliseconds(90))
        if let pointer, let current = CGEvent(source: nil)?.location,
           abs(current.x - end.x) < 3, abs(current.y - end.y) < 3 { CGWarpMouseCursorPosition(pointer) }
        return true
    }
}
