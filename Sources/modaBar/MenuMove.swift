import AppKit

struct MenuGeometry {
    let region: CGRect
    let safeRegion: CGRect
    let divider: CGRect
    let hidden: CGRect
    let anchor: CGRect

    @MainActor init?(display: Display, primaryTop: CGFloat, strip: StatusStrip) {
        func convert(_ frame: CGRect?) -> CGRect? {
            guard let frame, frame.intersects(display.menuRegion), !frame.isEmpty else { return nil }
            return CGRect(x: frame.minX, y: primaryTop - frame.maxY, width: frame.width, height: frame.height)
        }
        guard let divider = convert(strip.markerFrame), let anchor = convert(strip.anchorFrame),
              let hidden = convert(strip.hiddenFrame), hidden.midX < divider.midX else { return nil }
        self.region = display.quartzBar(primaryTop: primaryTop)
        self.safeRegion = display.statusRegion(primaryTop: primaryTop)
        self.divider = divider
        self.hidden = hidden
        self.anchor = anchor
    }

    func read() throws -> [MenuEntry] {
        try MenuReader.entries(in: region, dividerX: divider.midX, hiddenX: hidden.midX, access: .full)
    }

    func destination(for move: LayoutMove, items: [MenuEntry]) -> CGPoint? {
        let group = items.filter { $0.key != move.key && $0.section == move.section && !$0.isOverflow }
        if let next = move.before {
            guard let target = group.first(where: { $0.key == next }) else { return nil }
            guard let source = items.first(where: { $0.key == move.key }) else { return nil }
            // 向左跨过相邻图标时需越过系统的吸附范围。
            let left = source.frame.midX > target.frame.midX
            return CGPoint(x: max(region.minX + 1, target.frame.minX + (left ? -12 : 2)), y: region.midY)
        }
        let x: CGFloat
        switch move.section {
        case .hidden: x = hidden.minX + 2
        case .drawer: x = divider.minX + 2
        case .visible:
            if let last = group.last(where: \.canMove) { x = last.frame.maxX - 2 }
            else { x = anchor.maxX - 2 }
        }
        return CGPoint(x: x, y: region.midY)
    }
}

extension LayoutMove {
    func matches(_ entries: [MenuEntry]) -> Bool {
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
        guard geometry.safeRegion.contains(start), geometry.safeRegion.contains(end),
              !item.obscured, item.containsTarget(at: start),
              let source = CGEventSource(stateID: .combinedSessionState) else { return false }
        var owner: pid_t = 0
        guard AXUIElementGetPid(item.element, &owner) == .success, owner == item.pid,
              let app = NSRunningApplication(processIdentifier: owner), !app.isTerminated else { return false }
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
