import AppKit
import Testing
@testable import modaBar

@MainActor
struct MenuBarRoomTests {
    private func entry(_ key: String, drawer: Bool = false, system: Bool = false, overflow: Bool = false) -> MenuEntry {
        MenuEntry(pid: 1, name: key, systemSymbol: nil, frame: CGRect(x: 0, y: 0, width: 24, height: 24),
                  element: AXUIElementCreateApplication(1), isOverflow: overflow, inDrawer: drawer, key: key, isSystem: system)
    }

    @Test func keepsVisibleAppsFirstThenOnlyTheTarget() {
        let entries = [entry("a.target/", drawer: true), entry("b.drawer/", drawer: true), entry("c.shown/x"), entry("c.shown/y")]
        let owner: (String) -> String? = { $0 == "c.shown" ? "c.main" : nil }
        #expect(MenuBarRoom.plans(target: "a.target", visible: entries, own: "me", owner: owner)
            == [["a.target", "c.main", "c.shown", "me"], ["a.target", "me"]])
        #expect(MenuBarRoom.plans(target: "c.shown", visible: [], own: "me", owner: owner) == [["c.main", "c.shown", "me"]])
        #expect(MenuBarRoom.plans(target: "", visible: entries, own: "me", owner: owner).isEmpty)
        #expect(MenuBarRoom.plans(target: "com.apple.controlcenter", visible: entries, own: "me", owner: owner).isEmpty)
    }

    @Test func releasesOnceAndReportsSettling() {
        final class Lock: NSObject { var count = 0; @objc func invalidate() { count += 1 } }
        var time: TimeInterval = 10
        var locks: [Lock] = []
        let room = MenuBarRoom(activate: { _ in locks.append(Lock()); return locks.last }, now: { time })
        #expect(room.settling == .zero)
        #expect(room.hold(["me", "a"]))
        #expect(room.isHeld && room.settling == .zero)
        #expect(room.warming == .seconds(1))
        time += 0.75
        #expect(room.warming == .milliseconds(250))
        room.arrived()
        #expect(room.warming == .seconds(1))
        // 同一名单重复请求时沿用现有限制，避免图标再次闪动。
        #expect(room.hold(["a", "me"]))
        #expect(locks.count == 1)
        // 换一组放行名单时，旧限制必须先释放。
        #expect(room.hold(["me"]))
        #expect(locks.map(\.count) == [1, 0])
        room.release()
        room.release()
        #expect(locks.map(\.count) == [1, 1])
        #expect(!room.isHeld && room.settling > .milliseconds(600) && room.warming == .seconds(1))
        time += 1
        #expect(room.settling == .zero)
    }

    @Test func ignoresStaleFramesOnlyWhileHeld() {
        let room = MenuBarRoom(activate: { _ in NSObject() })
        let entries = [entry("a.target/"), entry("b.gone/"), entry("com.apple.MenuBarAgent/clock", system: true), entry("", overflow: true)]
        #expect(room.present(entries).count == 4)
        #expect(room.hold(["me", "a.target"]))
        #expect(room.present(entries).map(\.key) == ["a.target/", "com.apple.MenuBarAgent/clock", ""])
        room.release()
        #expect(room.present(entries).count == 4)
    }

    @Test func staysUnavailableWhenSystemRefuses() {
        let room = MenuBarRoom(activate: { _ in nil })
        #expect(!room.hold(["me"]))
        #expect(!room.isHeld && room.settling == .zero)
    }

    private func app(_ path: String) -> URL? { URL(fileURLWithPath: path) }

    @Test func foldedAllowanceHidesExactlyTheDrawer() {
        let agent = "com.apple.MenuBarAgent/com.apple.menuextra."
        let entries = [entry("a.shown/"), entry("b.drawer/", drawer: true), entry(agent + "wifi", system: true),
                       entry(agent + "battery", drawer: true, system: true), entry(agent + "focusmode", drawer: true, system: true)]
        let running = ["a.shown": app("/Applications/A.app"), "b.drawer": app("/Users/me/Library/B.app"), "b.main": app("/Applications/B.app"),
                       "c.dock": app("/Applications/C.app")]
        let layout = IconLayout(order: [.visible: ["a.shown/", "d.quit/"], .drawer: ["e.later/"], .hidden: []])
        let result = try? MenuBarAllowance.folded(entries: entries, layout: layout, running: running, own: "me") { $0 == "b.drawer" ? "b.main" : nil }
        // 收纳的应用连同主应用一起隐藏，常驻、无关和重新打开的应用都要显示。
        #expect(result?.bundles == ["a.shown", "c.dock", "d.quit", "me"])
        #expect(result?.system == [1, 2, 3, 4, 5, 6, 7, 8])
        // 手动拖到常驻区后，以实际位置为准。被挤掉的图标没有可靠位置，才看布局。
        let moved = IconLayout(order: [.visible: [], .drawer: ["a.shown/"], .hidden: []])
        let regrouped = try? MenuBarAllowance.folded(entries: entries, layout: moved, running: running, own: "me") { _ in nil }
        #expect(regrouped?.bundles.contains("a.shown") == true)
        var crowded = entries
        crowded[0].obscured = true
        let covered = try? MenuBarAllowance.folded(entries: crowded, layout: moved, running: running, own: "me") { _ in nil }
        #expect(covered?.bundles.contains("a.shown") == false)
    }

    @Test func fallsBackWhenTheSystemCannotHidePrecisely() {
        let running = ["a": app("/Applications/A.app"), "h": app("/Users/me/Applications/H.app")]
        func fold(_ entries: [MenuEntry]) -> FoldRefusal? {
            do {
                _ = try MenuBarAllowance.folded(entries: entries, layout: IconLayout(), running: running, own: "me") { _ in nil }
                return nil
            } catch { return error }
        }
        #expect(fold([]) == .noEntries)
        #expect(fold([entry("a/")]) == nil)
        // 常驻图标不受系统识别，会被误藏。
        #expect(fold([entry("a/"), entry("h/")]) == .unrecognizedApp)
        #expect(fold([entry("a/"), entry("h/", drawer: true)]) == nil)
        // 同一应用跨两个分区，无法只藏一个。
        #expect(fold([entry("a/1"), entry("a/2", drawer: true)]) == .sharedApp)
        // 没有编号的常驻系统图标。
        #expect(fold([entry("a/"), entry("com.apple.MenuBarAgent/com.apple.menuextra.focusmode", system: true)]) == .unnumberedSystemItem)
    }

    @Test func clickingWhileFoldedReturnsToTheFoldedAllowance() {
        final class Lock: NSObject { let list: MenuBarAllowance; var live = true; init(_ l: MenuBarAllowance) { list = l }; @objc func invalidate() { live = false } }
        var locks: [Lock] = []
        var refuse = false
        let room = MenuBarRoom(activate: { guard !refuse else { return nil }; locks.append(Lock($0)); return locks.last })
        let base = MenuBarAllowance(bundles: ["me", "a"], system: [2, 8])
        var live: [MenuBarAllowance] { locks.filter(\.live).map(\.list) }
        #expect(room.fold(base) && !room.isHeld && live == [base])
        #expect(room.fold(base) && locks.count == 1)
        #expect(room.hold(["t"]) && room.isHeld && live == [MenuBarAllowance(bundles: ["t"])])
        room.release()
        #expect(!room.isHeld && live == [base] && room.settling == .zero)
        // 点击期间展开，结束后不能再回到收起名单。
        #expect(room.hold(["t"]))
        room.unfold()
        #expect(room.isHeld)
        room.release()
        #expect(live.isEmpty && room.base == nil && room.settling > .zero)
        refuse = true
        #expect(!room.fold(base) && room.base == nil && live.isEmpty)
    }

    @Test func closingThePanelReleasesTheRoom() {
        let suite = "modaBar.room.\(UUID().uuidString)"
        defer { UserDefaults().removePersistentDomain(forName: suite) }
        let bar = BarController(preferences: PreferencesStore(defaults: UserDefaults(suiteName: suite)!, screenCaptureAvailable: { false }), accessProvider: { .full })
        bar.room = MenuBarRoom(activate: { _ in NSObject() })
        #expect(bar.room.hold(["me"]))
        bar.transitionForTesting(to: .folded)
        #expect(!bar.room.isHeld)
    }
}
