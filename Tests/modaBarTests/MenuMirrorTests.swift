import AppKit
import Testing
@testable import modaBar

@MainActor
struct MenuMirrorTests {
    @Test func rebuildsTheOriginalMenu() {
        let element = AXUIElementCreateApplication(1)
        let menu = MenuMirror.shared.menu([
            MirrorItem(),
            MirrorItem(element: element, title: "显示", mark: "✓", key: "S", modifiers: 1),
            MirrorItem(element: element, title: "停用", enabled: false, modifiers: 8),
            MirrorItem(), MirrorItem(),
            MirrorItem(title: "更多", children: [MirrorItem(element: element, title: "退出")]),
            MirrorItem(),
        ])
        #expect(menu.items.map(\.title) == ["显示", "停用", "", "更多"])
        #expect(menu.items.map(\.isSeparatorItem) == [false, false, true, false])
        #expect(menu.items[0].state == .on && menu.items[0].keyEquivalent == "s")
        #expect(menu.items[0].keyEquivalentModifierMask == [.command, .shift])
        #expect(!menu.items[1].isEnabled && menu.items[1].keyEquivalentModifierMask == [])
        #expect(menu.items[3].submenu?.items.map(\.title) == ["退出"])
        #expect(menu.items[3].submenu?.items.first?.representedObject != nil)
    }

    @Test func ignoresLeftoverMenusWithoutWorkingCommands() {
        let off = MirrorItem(title: "旧命令", enabled: false)
        #expect(!MenuMirror.hasEnabled([off, MirrorItem(), MirrorItem(title: "更多", children: [off])]))
        #expect(MenuMirror.hasEnabled([off, MirrorItem(title: "更多", children: [MirrorItem(title: "退出")])]))
    }

    @Test func onlyRequestsRoomForAppsTheSystemRecognizes() {
        let home = "/Users/me"
        #expect(MenuBarRoom.honors(URL(fileURLWithPath: "/Applications/WeChat.app"), home: home))
        #expect(MenuBarRoom.honors(nil, home: home))
        #expect(!MenuBarRoom.honors(URL(fileURLWithPath: "/Users/me/Library/Application Support/iStat Menus 7/iStat Menus Menubar.app"), home: home))
        #expect(MenuBarRoom.honors(URL(fileURLWithPath: "/Users/meow/A.app"), home: home))
    }

    @Test func contextMenuKeepsItsOriginOnlyWhenOpenedFromTheSecondBar() {
        #expect(MenuClickIntent(right: true).origin == nil)
        #expect(FloatingBarClickPolicy.originalMenuIntent(origin: CGPoint(x: 3, y: 4)).origin == CGPoint(x: 3, y: 4))
    }

    @Test func panelStaysOnlyWhileRequested() {
        let suite = "modaBar.mirror.\(UUID().uuidString)"
        defer { UserDefaults().removePersistentDomain(forName: suite) }
        let bar = BarController(preferences: PreferencesStore(defaults: UserDefaults(suiteName: suite)!, screenCaptureAvailable: { false }), accessProvider: { .full })
        bar.floatingBar.orderFrontRegardless()
        bar.keepingPanel { bar.transitionForTesting(to: .folded) }
        #expect(bar.floatingBar.isVisible)
        bar.transitionForTesting(to: .folded)
        #expect(!bar.floatingBar.isVisible)
    }
}
