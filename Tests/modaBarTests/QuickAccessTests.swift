import AppKit
import Testing
@testable import modaBar

@MainActor
struct QuickAccessTests {
    private func item(_ module: StatModule, channel: String = StatModule.channels[0]) -> MenuEntry {
        MenuEntry(pid: getpid(), name: "iStat Menus", systemSymbol: module.symbol, frame: .zero,
                  element: AXUIElementCreateApplication(getpid()), isOverflow: false, inDrawer: true,
                  key: channel + "/" + module.rawValue, canMove: true, stat: module)
    }

    @Test func favoritesStayOrderedWithoutDuplicatingOrExposingHiddenItems() throws {
        let suite = "modabar.quick." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let quick = QuickAccess(defaults: defaults)
        let cpu = item(.cpu)
        let network = item(.network)
        var visible = item(.memory)
        visible.inDrawer = false
        var secret = item(.battery)
        secret.alwaysHidden = true
        for key in [cpu.key, network.key, visible.key, secret.key] { quick.toggle(key) }
        quick.move(network.key, by: -1)
        let items = [cpu, network, visible, secret, item(.weather)]
        let groups = QuickAccess(defaults: defaults).sections(items)
        #expect(groups.favorites.map(\.id) == [network.id, cpu.id, visible.id])
        #expect(groups.other.map(\.stat) == [.weather])
        quick.toggle(cpu.key)
        quick.showRecent = true
        quick.record(cpu)
        quick.record(cpu)
        quick.record(secret)
        #expect(quick.sections(items).recent.map(\.id) == [cpu.id])
        #expect(quick.sections(items).other.map(\.stat) == [.weather])
        quick.showRecent = false
        #expect(quick.recent.isEmpty)
    }

    @Test func bindOnlyUnambiguousModulesAndMigrateChannels() {
        let cpu = item(.cpu)
        let network = item(.network)
        let old = item(.cpu, channel: StatModule.channels[1])
        #expect(ItemLink.resolve(cpu.key, in: [network, cpu], running: [])?.id == cpu.id)
        #expect(ItemLink.resolve(old.key, in: [network, cpu], running: [])?.id == cpu.id)
        #expect(ItemLink.resolve(old.key, in: [cpu], running: Set(StatModule.channels)) == nil)
        #expect(ItemLink.resolve(old.key, in: [cpu, old], running: Set(StatModule.channels))?.id == old.id)
        #expect(ItemLink.resolve(cpu.key, in: [cpu, item(.cpu)], running: []) == nil)
        #expect(ItemLink.resolve(cpu.key, in: [network], running: []) == nil)
    }

    @Test func phoneticQueriesFindIndividualModules() {
        let search = MenuSearch()
        search.update([item(.network), item(.cpu), item(.weather), item(.memory)])
        for term in ["wangluo", "WL", "wang luo"] {
            search.query = term
            #expect(search.filtered.map(\.entry.stat) == [.network])
        }
        search.query = "ncyl"
        #expect(search.filtered.map(\.entry.stat) == [.memory])
    }

    @Test func migratingFavoritesAlsoMovesTheRegisteredAction() throws {
        let suite = "modabar.migrate." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let old = item(.network, channel: StatModule.channels[1])
        let current = item(.network)
        defaults.set([old.key], forKey: "favorites")
        defaults.set(try JSONEncoder().encode([Action.item(old.key): Action.find.standard]), forKey: "shortcuts")
        let keys = Shortcuts(defaults: defaults)
        let quick = QuickAccess(defaults: defaults)
        let dual = ItemLink.channelChanges(entries: [current], running: Set(StatModule.channels))
        #expect(dual.isEmpty)
        let changes = ItemLink.channelChanges(entries: [current], running: [StatModule.channels[0]])
        quick.migrate(changes)
        keys.migrate(changes)
        #expect(QuickAccess(defaults: defaults).favorites == [current.key])
        #expect(Shortcuts(defaults: defaults).bindings == [.item(current.key): Action.find.standard])
    }

    @Test func legacyBindingsAndPerItemConflicts() throws {
        let suite = "modabar.keys." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let old = #"["toggle",{"name":"B","code":11,"modifiers":6144}]"#
        defaults.set(Data(old.utf8), forKey: "shortcuts")
        let keys = Shortcuts(defaults: defaults)
        #expect(keys.bindings[.toggle] == Action.toggle.standard)
        #expect(keys.bindings[.find] == nil)
        let cpu = Action.item(item(.cpu).key)
        let network = Action.item(item(.network).key)
        keys.assign(Action.toggle.standard, to: cpu)
        #expect(!keys.message.isEmpty && keys.bindings[cpu] == nil)
        let saved = [cpu: Action.find.standard, network: Action.toggle.standard]
        defaults.set(try JSONEncoder().encode(saved), forKey: "shortcuts")
        let restored = Shortcuts(defaults: defaults)
        restored.assign(Action.find.standard, to: network)
        #expect(restored.bindings == saved)
        restored.assign(nil, to: cpu)
        #expect(Shortcuts(defaults: defaults).bindings == [network: Action.toggle.standard])
    }
}
