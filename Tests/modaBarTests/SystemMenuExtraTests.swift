import AppKit
import Testing
@testable import modaBar

struct SystemMenuExtraTests {
    private func extra(_ module: String, x: CGFloat, proxy: pid_t = 101) -> MenuEntry {
        let identifier = "com.apple.menuextra." + module
        let agent = "com.apple.MenuBarAgent"
        return MenuEntry(
            pid: 100, name: module, systemSymbol: MenuReader.systemSymbol(bundle: agent, identifier: identifier),
            frame: CGRect(x: x, y: 0, width: 26, height: 30),
            element: AXUIElementCreateApplication(proxy), isOverflow: false, inDrawer: false,
            key: agent + "/" + identifier, isSystem: true, canMove: !["clock", "controlcenter", "siri"].contains(module)
        )
    }

    @Test @MainActor func repeatedSystemExtrasDoNotReachLayoutOrSearch() throws {
        let drawer: [MenuEntry] = (0..<17).map { (index: Int) in
            let pid = pid_t(200 + index)
            let frame = CGRect(x: CGFloat(40 * index), y: 0, width: 26, height: 30)
            return MenuEntry(pid: pid, name: "App", systemSymbol: "app", frame: frame,
                             element: AXUIElementCreateApplication(pid), isOverflow: false,
                             inDrawer: true, key: "test.app\(index)/", canMove: true)
        }
        let input = MenuEntry(pid: 301, name: "Input", systemSymbol: "keyboard",
                              frame: CGRect(x: 1550, y: 0, width: 26, height: 30),
                              element: AXUIElementCreateApplication(301), isOverflow: false,
                              inDrawer: false, key: "com.apple.TextInputMenuAgent/", canMove: true)
        let modules = ["focusmode", "wifi", "battery", "siri", "controlcenter", "clock"]
        var system: [MenuEntry] = []
        for (index, module) in modules.enumerated() {
            let count = module == "siri" ? 1 : 3
            let x = CGFloat(1610 + index * 40)
            for _ in 0..<count {
                system.append(extra(module, x: x, proxy: pid_t(101 + system.count)))
            }
        }
        let original = drawer + [input] + system
        var probeCount = 0
        let entries = MenuReader.resolvedEntries(original) { _ in
            probeCount += 1
            return nil
        }
        #expect(probeCount == 5)
        #expect(original.count == 34)
        let suite = "modabar.system-extras." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let organizer = MenuOrganizer(
            preferences: PreferencesStore(defaults: defaults, screenCaptureAvailable: { false }),
            defaults: defaults, initialTopology: .external, runningBundlePIDsProvider: { [:] }
        )
        organizer.repository.update(entries: entries)
        let shown = organizer.displayItems
        #expect(shown.filter { $0.section == .visible }.count == 7)
        #expect(shown.filter { $0.section == .drawer }.map(\.id) == drawer.map(\.id))
        let extras = entries.filter(\.isSystem)
        #expect(extras.map(\.name) == modules)
        #expect(extras.allSatisfy { !$0.ambiguous && $0.canLink })
        #expect(extras.filter(\.canMove).map(\.name) == ["focusmode", "wifi", "battery"])
        let search = MenuSearch()
        search.update(shown)
        #expect(search.choices.count == 24)
        search.query = "Wi-Fi"
        #expect(search.filtered.count == 1)
        #expect(search.filtered.first?.ordinal == nil)
        let stats = MenuScanCollector().finish(entries: entries)
        #expect(stats.successCount == 24)
        let wifi = try #require(extras.first { $0.name == "wifi" })
        organizer.enqueueMove(LayoutMove(key: wifi.key, section: .drawer, before: nil))
        #expect(organizer.editorItems.last(where: { $0.section == .drawer })?.id == wifi.id)
        #expect(organizer.repository.entries(in: .drawer).map(\.id) == drawer.map(\.id))
        #expect(organizer.batchQueue.pendingCount == 1)
        organizer.discardPendingMoves()
        #expect(organizer.displayItems.map(\.id) == shown.map(\.id))
    }

    @Test func liveScanKeepsTheHitProxyInItsOwnPosition() {
        var stale = extra("wifi", x: 50)
        stale.inDrawer = true
        let neighbor = extra("battery", x: 120, proxy: 105)
        let copy = extra("wifi", x: 170, proxy: 102)
        var live = extra("wifi", x: 170, proxy: 103)
        live.artworkGroup = AXUIElementCreateApplication(104)
        for target in [live.element, live.artworkGroup] {
            var points: [CGPoint] = []
            let entries = MenuReader.resolvedEntries([stale, neighbor, copy, live]) { point in
                points.append(point)
                return point.x == live.frame.midX ? target : neighbor.element
            }
            #expect(points.map(\.x) == [stale.frame.midX, live.frame.midX])
            #expect(entries.map(\.id) == [neighbor.id, live.id])
            #expect(entries.last?.section == .visible)
            #expect(ItemLink.resolve(live.key, in: entries, running: [])?.id == live.id)
            #expect(stale.drawerTarget(in: entries, section: .visible)?.id == live.id)
        }
    }

    @Test func obscuredCopiesDoNotStealTheVisibleItemOrTriggerHitTests() {
        var covered = extra("battery", x: 50)
        covered.obscured = true
        covered.inDrawer = true
        let visible = extra("battery", x: 160, proxy: 102)
        let unique = extra("clock", x: 200)
        let entries = MenuReader.resolvedEntries([covered, visible, unique]) { _ in
            Issue.record("只有一个可见副本时无需命中测试。")
            return nil
        }
        #expect(entries.map(\.id) == [visible.id, unique.id])
        var second = covered
        second.id = UUID()
        let folded = MenuReader.resolvedEntries([covered, second]) { _ in
            Issue.record("折叠的项目不能按重叠坐标选择。")
            return nil
        }
        #expect(folded.map(\.id) == [covered.id])
        var saved = IconLayout()
        saved.order = [.hidden: [covered.key]]
        #expect(saved.resolved(folded).first?.section == .hidden)
    }

    @Test func identicalLabelsAndSharedCoordinatesDoNotCollapseRealItems() {
        let wifi = extra("wifi", x: 80)
        var app = extra("wifi", x: 80, proxy: 102)
        app.isSystem = false
        app.key = "example.app/com.apple.menuextra.wifi"
        var sibling = app
        sibling.id = UUID()
        var unnamed = extra("wifi", x: 80, proxy: 103)
        unnamed.key = "com.apple.MenuBarAgent/"
        var other = unnamed
        other.id = UUID()
        let entries = [wifi, app, sibling, unnamed, other, extra("custom.wifi", x: 80), extra("sound", x: 80)]
        let result = MenuReader.resolvedEntries(entries) { _ in
            Issue.record("不同的模块和普通应用无需命中测试。")
            return nil
        }
        #expect(result.map(\.id) == entries.map(\.id))
        #expect(result.dropFirst().prefix(4).allSatisfy { $0.ambiguous && !$0.canLink && !$0.canMove })
        #expect(result.first?.canMove == true)
    }

    @Test func supplementalAndCachedCopiesCannotReplaceCurrentDisplay() {
        var primary = extra("wifi", x: -120)
        primary.inDrawer = true
        primary.obscured = true
        let fallback = MenuEntry(
            pid: 102, name: "Wi-Fi", systemSymbol: "wifi", frame: CGRect(x: 1700, y: 0, width: 26, height: 30),
            element: AXUIElementCreateApplication(102), isOverflow: false, inDrawer: true,
            key: "com.apple.controlcenter/wifi", alwaysHidden: true, isSystem: true, canMove: true
        )
        let battery = extra("battery", x: 1750)
        let wide = [fallback, battery]
        let supplemented = MenuReader.mergeSupplementaryEntries(primary: [primary], supplementary: wide)
        #expect(supplemented.map(\.id) == [primary.id, battery.id])
        #expect(supplemented.last?.obscured == true)
        let expanded = MenuReader.mergeExpandedEntries(expanded: [primary], fallback: wide)
        #expect(expanded.map(\.id) == [primary.id, battery.id])
        let degraded = MenuOrganizer.mergeDegradedEntries([primary], preserving: wide)
        #expect(degraded.map(\.id) == [primary.id])
        var snapshot = DrawerSnapshot()
        snapshot.update(wide)
        snapshot.update([primary], includesHidden: false)
        #expect(snapshot.entries.map(\.id) == [primary.id])
    }
}
