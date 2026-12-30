import AppKit
import Testing
@testable import modaBar

@MainActor
struct HiddenIconTests {
    private func withDefaults(_ body: (UserDefaults) -> Void) {
        let suite = "modaBar.hiddenIcon.\(UUID().uuidString)"
        defer { UserDefaults().removePersistentDomain(forName: suite) }
        body(UserDefaults(suiteName: suite)!)
    }

    @Test func remembersHowAppsAnswerRightClicksAcrossLaunches() {
        withDefaults { defaults in
            let first = HiddenIcon(defaults: defaults)
            #expect(first.habit(of: "com.example.app/") == nil)
            #expect(first.habit(of: "com.tencent.xinWeChat/") == .left)
            #expect(first.habit(of: "com.modainnovation.modapaste/") == .right)
            first.remember(.left, for: "com.example.app/")
            first.remember(menu: AXUIElementCreateApplication(1), pid: 1, for: "com.example.menu/")
            let second = HiddenIcon(defaults: defaults)
            #expect(second.habit(of: "com.example.app/") == .left)
            #expect(second.habit(of: "com.example.menu/") == .menu)
            second.remember(nil, for: "com.example.app/")
            #expect(HiddenIcon(defaults: defaults).habit(of: "com.example.app/") == nil)
        }
    }

    @Test func leavesUnknownAndSystemIconsToTheRegularPath() async {
        let hidden = HiddenIcon(defaults: UserDefaults(suiteName: "modaBar.hiddenIcon.\(UUID().uuidString)")!)
        for key in ["com.example.unknown/", "com.modainnovation.modapaste/", "com.apple.MenuBarAgent/com.apple.menuextra.clock", "/"] {
            let entry = MenuEntry(pid: getpid(), name: "", systemSymbol: nil, frame: .zero, element: AXUIElementCreateApplication(getpid()),
                                  isOverflow: false, inDrawer: true, key: key)
            #expect(await hidden.open(entry, mirror: true, region: .zero) == .none)
        }
    }

    @Test func encodesElementTokensInTheSystemLayout() {
        let token = HiddenIcon.token(pid: 0x0102, id: 42)
        #expect(Array(token) == [2, 1, 0, 0, 0, 0, 0, 0, 0x6f, 0x63, 0x6f, 0x63, 42, 0, 0, 0, 0, 0, 0, 0])
    }
}
