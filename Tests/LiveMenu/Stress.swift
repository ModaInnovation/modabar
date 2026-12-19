import AppKit

// 使用屏幕外的真实 AppKit 面板，不向用户应用发送压力测试事件。
@main
struct Stress {
    private static let modules: [StatModule] = [.cpu, .memory, .network, .sensors, .weather, .battery, .disks, .combined]

    private static func items(_ sample: Int) -> [MenuEntry] {
        modules.enumerated().map { index, module in
            let x = sample % 50 + index * 48
            let element = AXUIElementCreateApplication(pid_t(2000 + sample + index))
            return MenuEntry(pid: getpid(), name: "iStat Menus", systemSymbol: module.symbol,
                             frame: CGRect(x: x, y: 0, width: 45, height: 30), element: element,
                             isOverflow: false, inDrawer: true, key: "test/" + module.rawValue,
                             canMove: true, detail: "CPU \(sample % 100)%", stat: module)
        }
    }

    @MainActor static func main() {
        NSApplication.shared.setActivationPolicy(.accessory)
        let panel = DrawerPanel()
        let frame = CGRect(x: -90000, y: -90000, width: 1200, height: 900)
        precondition(!NSScreen.screens.contains { $0.frame.intersects(frame) })
        let display = Display(id: "test", name: "Test", builtIn: false, frame: frame, visibleFrame: frame,
                              topInset: 0, rightArea: nil, leftArea: nil)
        let layouts = [DrawerLayout(stored: -5), DrawerLayout(stored: 5), DrawerLayout(stored: 10, compact: true)]
        let original = items(0)
        var activations = 0
        var state = BarPresentation.folded

        @MainActor func key(_ code: UInt16, flags: NSEvent.ModifierFlags = []) {
            let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
                                         windowNumber: panel.windowNumber, context: nil, characters: "",
                                         charactersIgnoringModifiers: "", isARepeat: false, keyCode: code)!
            panel.sendEvent(event)
        }

        for iteration in 0..<1000 {
            autoreleasepool {
                precondition(state.shouldExpand(on: display))
                state = .drawer(display)
                let index = iteration % modules.count
                let right = iteration % 3 == 1
                let option = iteration % 5 == 0
                let updated = Array(items(iteration + 100).reversed())
                panel.activate = { entry, intent in
                    guard let target = entry.drawerTarget(in: updated) else { fatalError("失去目标") }
                    precondition(intent.right == right && intent.flags.contains(.maskAlternate) == option)
                    precondition(entry.stat == modules[index] && target.stat == modules[index])
                    precondition(target.id == updated[modules.count - 1 - index].id)
                    precondition(!state.shouldExpand(on: display))
                    activations += 1
                }
                panel.present(on: display, anchorX: frame.midX, entries: original, passive: true,
                              layout: layouts[iteration % layouts.count])
                precondition(panel.isVisible && !NSScreen.screens.contains { $0.frame.intersects(panel.frame) })
                for _ in 0...index { key(124) }
                var flags: NSEvent.ModifierFlags = right ? .control : []
                if option { flags.insert(.option) }
                key(36, flags: flags)
                precondition(activations == iteration + 1)
                panel.hide()
                precondition(!panel.isVisible)
                state = .folded
            }
        }
        print("AppKit 面板收放、按键和动态重排匹配共通过 \(activations) 次。")
    }
}
