import AppKit
import Testing
@testable import modaBar

struct IconLayoutTests {
    private func item(_ key: String, x: CGFloat, section: MenuSection) -> MenuEntry {
        MenuEntry(pid: getpid(), name: key, systemSymbol: "app", frame: CGRect(x: x, y: 0, width: 28, height: 24),
                  element: AXUIElementCreateApplication(getpid()), isOverflow: false, inDrawer: section != .visible,
                  key: key, alwaysHidden: section == .hidden, canMove: true)
    }

    @Test func initialLayoutAndNewItemDefaults() {
        let initial = [item("temperature", x: 40, section: .hidden), item("cpu", x: 80, section: .drawer),
                       item("network", x: 150, section: .visible)]
        var layout = IconLayout()
        layout.merge(initial, applyDefault: false)
        #expect(layout.keys(in: .hidden) == ["temperature"])
        let incoming = item("new", x: 190, section: .visible)
        layout.merge(initial + [incoming], applyDefault: true)
        #expect(layout.keys(in: .drawer) == ["cpu", "new"])
        #expect(layout.keys(in: .visible) == ["network"])
        #expect(!LayoutMove(key: "new", section: .drawer, before: nil).matches(initial + [incoming]))
        var duplicates = [incoming, incoming, initial[1]]
        MenuReader.markAmbiguous(&duplicates)
        #expect(duplicates.map(\.canMove) == [false, false, true])
    }

    @Test @MainActor func searchIncludesHiddenAndCountsThreeHeadings() {
        let search = MenuSearch()
        let icons = [item("disk", x: 30, section: .hidden), item("cpu", x: 80, section: .drawer),
                     item("memory", x: 150, section: .visible)]
        search.update(icons)
        #expect(search.choices.map(\.entry.section) == [.drawer, .visible, .hidden])
        let height = search.panelHeight
        search.query = "disk"
        #expect(search.filtered.first?.entry.alwaysHidden == true)
        let removedRowsAndHeaders: CGFloat = 2 * (40 + 26)
        #expect(height - search.panelHeight == removedRowsAndHeaders)
    }

    @Test func statModulesDoNotFollowChangingReadings() {
        let samples: [StatModule: [String]] = [
            .cpu: ["CPU 12%", "CPU 89%"], .sensors: ["CPU 60°", "CPU 42°C"],
            .battery: ["Battery: 80%, Not Charging. Magic Trackpad: 100%.", "电池 67%"],
            .combined: ["Combined", "综合"], .memory: ["Memory Pressure 48%", "内存压力 35%"],
            .disks: ["Macintosh HD. 231.3 GB available", "磁盘 120 GB 可用"],
            .network: ["Upload 12 KB/s, Download 98 KB/s", "上传 1 MB/s，下载 0 KB/s"],
            .weather: ["Currently 19° and 小雨. High of 20°. Low of 14°.", "天气 31°C"]
        ]
        for (module, titles) in samples {
            for title in titles { #expect(StatModule.identify(identifier: "", title: title) == module) }
        }
        #expect(StatModule.identify(identifier: "com.bjango.istatmenus.network", title: "") == .network)
        #expect(StatModule.identify(identifier: "", title: "") == nil)
    }

    @Test func stripBoundariesAreOrdered() {
        #expect(MenuSection.location(x: 10, divider: 70, hidden: 30) == .hidden)
        #expect(MenuSection.location(x: 40, divider: 70, hidden: 30) == .drawer)
        #expect(MenuSection.location(x: 99, divider: 70, hidden: 30) == .visible)
        #expect(MenuSection.location(x: 10, divider: 70, hidden: nil) == .drawer)
    }

    @Test func moveAndRestoreKeepOfflineIcons() throws {
        var layout = IconLayout()
        layout.remember(LayoutMove(key:"cpu", section:.visible, before:nil))
        layout.remember(LayoutMove(key:"memory", section:.visible, before:"cpu"))
        layout.remember(LayoutMove(key:"disk", section:.visible, before:"memory"))
        let restored = try JSONDecoder().decode(IconLayout.self, from: JSONEncoder().encode(layout))
        #expect(restored.placement(of:"disk", available:["disk", "cpu"])?.before == "cpu")
        #expect(restored.keys(in:.visible) == ["disk", "memory", "cpu"])
        layout.remember(LayoutMove(key:"memory", section:.hidden, before:nil))
        #expect(layout.keys(in:.hidden) == ["memory"])
        #expect(layout.keys(in:.visible) == ["disk", "cpu"])
    }
}
