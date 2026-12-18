import AppKit

struct MenuTracking {
    let pid: pid_t
    let region: CGRect
    private let existing: Set<CGWindowID>

    init(pid: pid_t, region: CGRect) {
        self.pid = pid
        self.region = region
        existing = Self.windows(pid: pid, region: region)
    }

    // iStat 等应用使用自绘面板，普通菜单则可能由系统进程托管。
    static func isMenu(layer: Int, owner: pid_t, target: pid_t, frame: CGRect, region: CGRect) -> Bool {
        guard owner != getpid(), frame.width > 5, frame.height > 5 else { return false }
        if layer == NSWindow.Level.popUpMenu.rawValue { return true }
        guard owner == target, frame.maxX > region.minX, frame.minX < region.maxX else { return false }
        return frame.height > region.height && abs(frame.minY - region.maxY) < 80
    }

    private static func windows(pid: pid_t, region: CGRect) -> Set<CGWindowID> {
        let info = CGWindowListCopyWindowInfo(.optionOnScreenOnly, kCGNullWindowID) as? [[String: Any]] ?? []
        return Set(info.compactMap { window in
            guard let owner = window[kCGWindowOwnerPID as String] as? pid_t,
                  let layer = window[kCGWindowLayer as String] as? Int,
                  let bounds = window[kCGWindowBounds as String] as? NSDictionary,
                  let frame = CGRect(dictionaryRepresentation: bounds),
                  isMenu(layer: layer, owner: owner, target: pid, frame: frame, region: region) else { return nil }
            return window[kCGWindowNumber as String] as? CGWindowID
        })
    }

    func waitForDismissal() async {
        let start = ProcessInfo.processInfo.systemUptime
        var quietSince = start
        while !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(150))
            let now = ProcessInfo.processInfo.systemUptime
            if !Self.windows(pid: pid, region: region).isSubset(of: existing) || NSEvent.pressedMouseButtons != 0 {
                quietSince = now
            } else if now - start >= 0.9 && now - quietSince >= 0.28 { return }
        }
    }
}

@MainActor
enum MenuClick {
    static func perform(_ item: MenuEntry, right: Bool, region: CGRect) async -> Bool {
        let point = CGPoint(x: item.frame.midX, y: item.frame.midY)
        guard region.contains(point), MenuAccess.current() == .full else { return false }
        let tracking = MenuTracking(pid: item.pid, region: region)
        guard !Task.isCancelled, MenuAccess.current() == .full, NSEvent.pressedMouseButtons == 0,
              !NSEvent.modifierFlags.contains(.command),
              let source = CGEventSource(stateID: .combinedSessionState),
              let down = CGEvent(mouseEventSource: source, mouseType: right ? .rightMouseDown : .leftMouseDown,
                                 mouseCursorPosition: point, mouseButton: right ? .right : .left),
              let up = CGEvent(mouseEventSource: source, mouseType: right ? .rightMouseUp : .leftMouseUp,
                               mouseCursorPosition: point, mouseButton: right ? .right : .left) else { return false }
        let pointer = CGEvent(source: nil)?.location
        for event in [down, up] {
            event.flags = []
            event.setIntegerValueField(.mouseEventClickState, value: 1)
            event.post(tap: .cghidEventTap)
        }
        try? await Task.sleep(for: .milliseconds(65))
        if let pointer, let current = CGEvent(source: nil)?.location,
           abs(current.x - point.x) < 3, abs(current.y - point.y) < 3 { CGWarpMouseCursorPosition(pointer) }
        await tracking.waitForDismissal()
        return true
    }
}
