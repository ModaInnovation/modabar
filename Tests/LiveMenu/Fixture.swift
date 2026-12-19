import AppKit

final class Fixture: NSObject {
    var items: [NSStatusItem] = []
    let events = URL(fileURLWithPath: "events")
    var updates = 0
    var rebuilt = false

    func add(_ index: Int) {
        let name = index == 0 ? "MBTestA" : "MBTestB"
        UserDefaults.standard.register(defaults: ["NSStatusItem Preferred Position " + name: 728 + index])
        let item = NSStatusBar.system.statusItem(withLength: 46)
        item.autosaveName = NSStatusItem.AutosaveName(name)
        let button = item.button!
        button.title = index == 0 ? "A" : "B"
        button.tag = index
        button.setAccessibilityIdentifier(name)
        button.setAccessibilityLabel(name)
        button.target = self
        button.action = #selector(clicked)
        button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        items.append(item)
    }

    @objc func clicked(_ sender: NSStatusBarButton) {
        let event = NSApp.currentEvent!
        let flags = event.modifierFlags.intersection([.control, .option, .shift, .command]).rawValue
        let record = String(sender.tag) + " " + (event.type == .rightMouseUp ? "R" : "L") + " " + String(flags) + "\n"
        if let handle = try? FileHandle(forWritingTo: events) {
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: Data(record.utf8))
            try? handle.close()
        }
    }

    func tick() {
        updates += 1
        if FileManager.default.fileExists(atPath: "rebuild") && !rebuilt {
            rebuilt = true
            NSStatusBar.system.removeStatusItem(items.removeLast())
            add(1)
            try? Data().write(to: URL(fileURLWithPath: "rebuilt"))
        }
        items[0].button?.title = String(updates % 100) + "%"
        if getppid() == 1 { NSApp.terminate(nil) }
    }
}

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let fixture = Fixture()
try Data().write(to: fixture.events)
fixture.add(0)
fixture.add(1)
Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { _ in fixture.tick() }
app.run()
