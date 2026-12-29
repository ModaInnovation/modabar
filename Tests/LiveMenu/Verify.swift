import AppKit

// 在已授权的测试 Mac 上显式运行。只向验证过的 modaBar 按钮发送事件。
enum CheckError: Error {
    case failed(String)
}

func require(_ value: Bool, _ message: String) throws {
    guard value else { throw CheckError.failed(message) }
}

func read(_ item: AXUIElement, _ key: String) -> CFTypeRef? {
    var value: CFTypeRef?
    AXUIElementCopyAttributeValue(item, key as CFString, &value)
    return value
}

func children(_ item: AXUIElement, _ key: String = kAXChildrenAttribute) -> [AXUIElement] {
    read(item, key) as? [AXUIElement] ?? []
}

func label(_ item: AXUIElement) -> String {
    read(item, kAXDescriptionAttribute) as? String ?? read(item, kAXTitleAttribute) as? String ?? ""
}

func find(_ item: AXUIElement, _ matches: (String) -> Bool) -> AXUIElement? {
    if matches(label(item)) { return item }
    for child in children(item) {
        if let found = find(child, matches) { return found }
    }
    return nil
}

func wait(_ message: String, until condition: () -> Bool) throws {
    let deadline = ProcessInfo.processInfo.systemUptime + 4
    while !condition() {
        try require(ProcessInfo.processInfo.systemUptime < deadline, message)
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.01))
    }
}

func press(_ item: AXUIElement) throws {
    try require(AXUIElementPerformAction(item, kAXPressAction as CFString) == .success, "按钮操作失败")
}

func click(_ item: AXUIElement, in pid: pid_t, right: Bool, control: Bool) throws {
    var rect = CGRect.zero
    guard let frame = read(item, "AXFrame"), AXValueGetValue(frame as! AXValue, .cgRect, &rect),
          !rect.isEmpty else { throw CheckError.failed("找不到测试按钮的位置") }
    let point = CGPoint(x: rect.midX, y: rect.midY)
    var hit: AXUIElement?
    var owner: pid_t = 0
    AXUIElementCopyElementAtPosition(AXUIElementCreateSystemWide(), Float(point.x), Float(point.y), &hit)
    guard let hit, AXUIElementGetPid(hit, &owner) == .success, owner == pid, label(hit) == label(item),
          NSEvent.pressedMouseButtons == 0 else { throw CheckError.failed("测试项被遮挡或位于可视区域外") }
    let types: [CGEventType] = right ? [.rightMouseDown, .rightMouseUp] : [.leftMouseDown, .leftMouseUp]
    for type in types {
        let event = CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: point, mouseButton: right ? .right : .left)!
        event.flags = control ? .maskControl : []
        event.setIntegerValueField(.mouseEventClickState, value: 1)
        event.post(tap: .cghidEventTap)
        if type == types.first { Thread.sleep(forTimeInterval: 0.04) }
    }
}

// 只选择测试进程弹出的单项原生菜单。窗口中心命中后，点击前再核对归属和标题。
func menuChoice(in pid: pid_t, target: Int) -> AXUIElement? {
    let windows = CGWindowListCopyWindowInfo(.optionOnScreenOnly, kCGNullWindowID) as? [[String: Any]] ?? []
    for window in windows where window[kCGWindowOwnerPID as String] as? pid_t == pid {
        guard let bounds = window[kCGWindowBounds as String] as? NSDictionary,
              let frame = CGRect(dictionaryRepresentation: bounds), !frame.isEmpty else { continue }
        var hit: AXUIElement?
        var owner: pid_t = 0
        guard AXUIElementCopyElementAtPosition(AXUIElementCreateSystemWide(), Float(frame.midX), Float(frame.midY), &hit) == .success,
              let hit, AXUIElementGetPid(hit, &owner) == .success, owner == pid,
              read(hit, kAXRoleAttribute) as? String == kAXMenuItemRole,
              label(hit) == "MBTestChoice \(target)" else { continue }
        return hit
    }
    return nil
}

func verify() throws {
    let count = Int(CommandLine.arguments.dropFirst().first ?? "8") ?? 0
    try require(count >= 6 && AXIsProcessTrusted(), "请在已授权辅助功能的终端运行，至少测试 6 次。")
    try require(NSEvent.pressedMouseButtons == 0 && NSEvent.modifierFlags.intersection([.shift, .option, .control, .command]).isEmpty,
                "请松开鼠标按钮和修饰键后再运行。")
    guard let pid = NSRunningApplication.runningApplications(withBundleIdentifier: "com.modainnovation.modabar").first?.processIdentifier else {
        throw CheckError.failed("请启动 modaBar，并选择第二菜单栏。")
    }
    let app = AXUIElementCreateApplication(pid)
    // macOS 收放图标时，之前的 AX 代理可能已指向相邻的分隔项。
    func arrow() -> AXUIElement? {
        guard let extras = read(app, kAXExtrasMenuBarAttribute) else { return nil }
        return children(extras as! AXUIElement).first { item in
            guard let name = read(item, kAXIdentifierAttribute) as? String, name.hasPrefix("modaBar."),
                  let frame = read(item, "AXFrame") else { return false }
            var rect = CGRect.zero
            return AXValueGetValue(frame as! AXValue, .cgRect, &rect) && rect.width > 0 && rect.width < 64
                && ["展开收纳区", "Show Hidden Icons", "收起第二菜单栏", "Close Second Menu Bar", "关闭并收起", "Close and Hide Icons"].contains(label(item))
        }
    }
    func pressArrow() throws {
        // 收放动画中代理可能短暂消失。只等待目标可读，按压始终只发送一次。
        var target: AXUIElement?
        try wait("未找到展开按钮") {
            target = arrow()
            return target != nil
        }
        guard let item = target else { throw CheckError.failed("未找到展开按钮") }
        try press(item)
    }
    func folded() -> Bool {
        guard let item = arrow() else { return false }
        return ["展开收纳区", "Show Hidden Icons"].contains(label(item))
    }
    func drawer() -> AXUIElement? {
        children(app, kAXWindowsAttribute).first { ["modaBar 第二菜单栏", "modaBar Second Menu Bar"].contains(label($0)) }
    }
    func otherButtons(in node: AXUIElement) -> [String] {
        if read(node, kAXRoleAttribute) as? String == kAXButtonRole {
            let title = label(node)
            guard !title.isEmpty, !title.contains("BarFixture") else { return [] }
            // 溢出项目重新露出时，名称会从应用名变成具体模块名。用稳定标识核对次序。
            let key = read(node, kAXIdentifierAttribute) as? String ?? ""
            return [key.isEmpty ? title : key]
        }
        return children(node).flatMap { otherButtons(in: $0) }
    }
    try require(drawer() == nil && folded(), "请先收起菜单栏，确认可以访问 modaBar 箭头。")
    let fixture = Process()
    fixture.executableURL = URL(fileURLWithPath: "BarFixture")
    try fixture.run()
    defer {
        if drawer() != nil { try? pressArrow() }
        if fixture.isRunning {
            fixture.terminate()
            fixture.waitUntilExit()
        }
    }
    try wait("测试程序启动失败") { FileManager.default.fileExists(atPath: "events") }
    Thread.sleep(forTimeInterval: 0.55)
    try pressArrow()
    try wait("请在当前屏幕选择第二菜单栏") { drawer() != nil }
    guard let panel = drawer(), let refresh = find(panel, { ["刷新图标", "Refresh Icons"].contains($0) }) else {
        throw CheckError.failed("请安装支持刷新功能的版本。")
    }
    try press(refresh)
    func button(_ name: String) -> AXUIElement? {
        drawer().flatMap { find($0) { $0.contains("BarFixture") && $0.hasSuffix(name) } }
    }
    try wait("未读取到同进程的两个测试项") { button("MBTestA") != nil && button("MBTestB") != nil }
    guard let refreshed = drawer() else { throw CheckError.failed("刷新后第二栏已关闭") }
    let existingButtons = otherButtons(in: refreshed)
    let firstValue = button("MBTestA").flatMap { read($0, kAXValueAttribute) as? String }
    try wait("动态读数没有刷新") {
        guard let a = button("MBTestA"), let value = read(a, kAXValueAttribute) as? String else { return false }
        return !value.isEmpty && value != firstValue
    }
    try pressArrow()
    try wait("再次按下未收起") { drawer() == nil }
    try pressArrow()
    try wait("无法再次打开第二栏") { drawer() != nil }
    let labels = ["搜索图标", "搜索菜单栏图标", "Search icons", "Search Menu Bar Icons"]
    guard let window = drawer(), let search = find(window, { labels.contains($0) }) else {
        throw CheckError.failed("未找到搜索入口")
    }
    try press(search)
    try wait("搜索未复用第二栏图标") {
        guard let panel = drawer() else { return false }
        return find(panel, { ["返回图标栏", "Back to Icons"].contains($0) }) != nil
            && button("MBTestA") != nil && button("MBTestB") != nil
    }
    func escape() {
        for down in [true, false] {
            let event = CGEvent(keyboardEventSource: nil, virtualKey: 53, keyDown: down)!
            event.flags = []
            event.postToPid(pid)
        }
    }
    escape()
    try wait("Esc 未返回第二栏") {
        guard let panel = drawer() else { return false }
        return find(panel, { labels.contains($0) }) != nil && button("MBTestA") != nil && button("MBTestB") != nil
    }
    escape()
    try wait("Esc 未收起第二栏") { drawer() == nil && folded() }
    var expected = ""
    var durations: [Double] = []
    func received() -> String { (try? String(contentsOfFile: "events", encoding: .utf8)) ?? "" }
    for index in 0..<count {
        let target = index % 2
        let right = index % 6 == 1 || index % 6 == 4
        let control = index % 6 == 2 || index % 6 == 5
        if index == 3 {
            try Data().write(to: URL(fileURLWithPath: "rebuild"))
            try wait("测试项未重建") { FileManager.default.fileExists(atPath: "rebuilt") }
            Thread.sleep(forTimeInterval: 0.35)
        }
        let start = ProcessInfo.processInfo.systemUptime
        try pressArrow()
        try wait("第二栏未打开") { drawer() != nil }
        durations.append((ProcessInfo.processInfo.systemUptime - start) * 1000)
        try wait("点击后收纳区的图标或顺序发生变化") {
            guard let current = drawer() else { return false }
            return otherButtons(in: current) == existingButtons
        }
        guard let item = button(target == 0 ? "MBTestA" : "MBTestB") else { throw CheckError.failed("测试项丢失") }
        try click(item, in: pid, right: right, control: control)
        expected += String(target) + (right || control ? " R 0\n" : " L 0\n")
        try wait("第 \(index + 1) 次没有收到事件") { received().count >= expected.count }
        try require(received() == expected, "第 \(index + 1) 次错投或重复投递。")
        if right || control {
            let owner = fixture.processIdentifier
            try wait("原应用的右键菜单没有弹出") { menuChoice(in: owner, target: target) != nil }
            Thread.sleep(forTimeInterval: 0.75)
            guard let choice = menuChoice(in: owner, target: target) else { throw CheckError.failed("右键菜单提前关闭") }
            try click(choice, in: owner, right: false, control: false)
            expected += "chosen \(target)\n"
            try wait("右键菜单项未执行") { received() == expected }
        }
        try wait("操作后未归位") { drawer() == nil && folded() }
    }
    try require(received() == expected, "收起时发生重复投递。")
    // 局部展开可能读到正确的点击目标，却把原有的收纳图标误判到常驻区。
    fixture.terminate()
    fixture.waitUntilExit()
    try pressArrow()
    try wait("测试程序退出后，收纳布局发生变化或测试图标残留") {
        guard let reopened = drawer(), button("MBTestA") == nil, button("MBTestB") == nil else { return false }
        return otherButtons(in: reopened) == existingButtons
    }
    try pressArrow()
    try wait("测试完成后未收起第二栏") { drawer() == nil && folded() }
    let p95 = durations.sorted()[Int(ceil(Double(count) * 0.95)) - 1]
    print("已验证 \(count) 次实机投递，从发出 AXPress 至第二栏可读的 P95 为 \(Int(p95)) 毫秒。")
}

do { try verify() } catch { print(error); exit(1) }
