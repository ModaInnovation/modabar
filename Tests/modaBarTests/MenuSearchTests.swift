import AppKit
import Testing
@testable import modaBar

@MainActor
struct MenuSearchTests {
    private func entry(_ name: String, drawer: Bool) -> MenuEntry {
        MenuEntry(pid: getpid(), name: name, systemSymbol: "app", frame: .zero,
            element: AXUIElementCreateApplication(getpid()), isOverflow: false, inDrawer: drawer)
    }

    @Test func findMultipleItemsOfOneApp() {
        let model = MenuSearch()
        let first = entry("iStat", drawer: true)
        let second = entry("iStat", drawer: false)
        model.update([entry("Paste", drawer: false), first, second])
        #expect(model.filtered.first?.id == first.id)
        model.query = "  istat "
        #expect(model.filtered.map(\.title) == ["iStat（1）", "iStat（2）"])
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

    @Test func duplicateShortcutDoesNotReplaceBinding() throws {
        let suite = "modabar.tests." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let keys = Shortcuts(defaults: defaults)
        keys.assign(Action.find.standard, to: .toggle)
        #expect(!keys.message.isEmpty)
        #expect(keys.bindings[.toggle] == Action.toggle.standard)
        keys.assign(nil, to: .toggle)
        let restored = Shortcuts(defaults: defaults)
        #expect(restored.bindings[.toggle] == nil)
        #expect(restored.bindings[.find] == Action.find.standard)
    }
}
