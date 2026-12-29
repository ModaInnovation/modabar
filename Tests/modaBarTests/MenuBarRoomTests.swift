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
        // 同一名单重复请求时沿用现有限制，避免图标再次闪动。
        #expect(room.hold(["a", "me"]))
        #expect(locks.count == 1)
        // 换一组放行名单时，旧限制必须先释放。
        #expect(room.hold(["me"]))
        #expect(locks.map(\.count) == [1, 0])
        room.release()
        room.release()
        #expect(locks.map(\.count) == [1, 1])
        #expect(!room.isHeld && room.settling > .milliseconds(600) && room.warming == .zero)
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
