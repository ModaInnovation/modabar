import AppKit
import Carbon.HIToolbox
import ModaAppCore
import ModaHotKey
import ModaPermissions
import Testing
@testable import modaBar

@MainActor
struct MenuSearchTests {
    private func entry(_ name: String, drawer: Bool) -> MenuEntry {
        MenuEntry(pid: getpid(), name: name, systemSymbol: "app", frame: .zero,
            element: AXUIElementCreateApplication(getpid()), isOverflow: false, inDrawer: drawer)
    }

    @Test func scopedTrustIsNotFullAccess() {
        #expect(MenuAccess.resolve(trusted: false, allApps: false) == .basic)
        #expect(MenuAccess.resolve(trusted: true, allApps: false) == .limited)
        #expect(MenuAccess.resolve(trusted: true, allApps: true) == .full)
        #expect(MenuAccess.resolve(trusted: true, allApps: nil) == .full)
        #expect(MenuAccess.resolve(trusted: false, allApps: nil) == .basic)
        #expect(!MenuAccess.basic.permits("com.apple.MenuBarAgent"))
        #expect(!MenuAccess.limited.permits(nil))
    }

    @Test func guideClearsStaleResultsAndRestoresQuery() {
        let model = MenuSearch()
        let paste = entry("Paste", drawer: true)
        model.prepare(access: .limited, guideOnly: false, query: "paste")
        model.update([paste])
        #expect(!model.showingGuide)
        #expect(model.filtered.count == 1)
        model.prepare(access: .basic, guideOnly: false, query: model.query)
        #expect(model.showingGuide && !model.busy && model.choices.isEmpty)
        model.prepare(access: .limited, guideOnly: false, query: model.query)
        model.update([])
        #expect(model.showingGuide)
        model.awaitingGrant = true
        model.prepare(access: .full, guideOnly: false, query: model.query)
        #expect(!model.showingGuide && !model.awaitingGrant && model.busy)
        #expect(model.query == "paste")
        model.update([paste])
        #expect(model.filtered.first?.id == paste.id)
        model.prepare(access: .limited, guideOnly: true, query: "")
        #expect(model.showingGuide)
    }

    @Test func findMultipleItemsOfOneApp() {
        let model = MenuSearch()
        let first = entry("iStat", drawer: true)
        let second = entry("iStat", drawer: false)
        model.update([entry("Paste", drawer: false), first, second])
        #expect(model.filtered.first?.id == first.id)
        model.query = "  istat "
        let titles = AppLocale.shared.language == .english ? ["iStat (1)", "iStat (2)"] : ["iStat（1）", "iStat（2）"]
        #expect(model.filtered.map(\.title) == titles)
        var chosen: UUID?
        model.activate = { chosen = $0.id }
        model.move(by: -1)
        model.choose()
        #expect(chosen == second.id)
        model.query = "不存在"
        model.choose()
        #expect(chosen == second.id)
        #expect(model.filtered.isEmpty)
        model.query = "paste"
        #expect(model.selected == 0)
        #expect(model.filtered.count == 1)
    }

    @Test func filteredPanelFollowsVisibleGroupsAndSelection() {
        let model = MenuSearch()
        model.access = .full
        let paste = entry("Paste", drawer: true)
        let others = (1...6).map { entry("Tool \($0)", drawer: false) }
        model.update([paste] + others)
        let twoGroups = model.panelHeight
        model.move(by: -1)
        var selected: UUID?
        model.activate = { selected = $0.id }
        model.query = "paste"
        model.choose()
        #expect(selected == paste.id)
        let singleResult = model.panelHeight
        model.query = "Tool"
        #expect(singleResult < model.panelHeight)
        #expect(model.panelHeight < twoGroups)
        let sixRows = model.panelHeight
        model.update(others + [entry("Tool 7", drawer: false)])
        #expect(model.panelHeight == sixRows)
        model.query = "无结果"
        selected = nil
        model.choose()
        #expect(selected == nil)
    }

    @Test func findStatModuleInEitherLanguage() {
        let model = MenuSearch()
        var network = entry("iStat Menus", drawer: true)
        network.stat = .network
        network.key = "com.bjango.istatmenus-setapp.status/network"
        var weather = entry("iStat Menus", drawer: true)
        weather.stat = .weather
        model.update([network, weather, entry("Paste", drawer: false)])
        for query in ["网络", "Network", "network"] {
            model.query = query
            #expect(model.filtered.map(\.id) == [network.id])
            #expect(model.filtered.first?.entry.key == network.key)
        }
        model.query = "天气"
        #expect(model.filtered.map(\.id) == [weather.id])
        #expect(model.filtered.first?.title == "iStat Menus · " + StatModule.weather.label)
    }

    @Test func terminatedItemsDisappearWhileSearchingAndErrorsBlockReturn() {
        let model = MenuSearch()
        let live = entry("Stay", drawer: true)
        let gone = MenuEntry(pid: 12345, name: "Gone", systemSymbol: nil, frame: .zero,
                             element: AXUIElementCreateApplication(12345), isOverflow: false, inDrawer: true)
        model.update([gone, live])
        model.move(by: 1)
        model.removeExitedProcesses([live.pid])
        #expect(model.filtered.map(\.id) == [live.id])
        #expect(model.selected == 0)
        var chosen: UUID?
        model.activate = { chosen = $0.id }
        model.message = "请刷新后重试。"
        model.choose()
        #expect(chosen == nil)
    }

    @Test func duplicateShortcutDoesNotReplaceBinding() throws {
        let suite = "modabar.tests." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let keys = Shortcuts.makeModaBar(defaults: defaults)
        keys.assign(Action.find.standard, to: .toggle)
        #expect(!keys.message.isEmpty)
        #expect(keys.bindings[.toggle] == Action.toggle.standard)
        keys.assign(nil, to: .toggle)
        let restored = Shortcuts.makeModaBar(defaults: defaults)
        #expect(restored.bindings[.toggle] == nil)
        #expect(restored.bindings[.find] == Action.find.standard)
    }
}
