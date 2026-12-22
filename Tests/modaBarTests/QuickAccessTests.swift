import AppKit
import Carbon.HIToolbox
import ModaAppCore
import ModaDiagnostics
import ModaHotKey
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

    @Test func helpersAndSystemAgentsUseReadableNames() {
        let helper = URL(fileURLWithPath: "/Applications/Lark.app/Contents/Frameworks/Lark Framework.framework/Helpers/Lark Helper.app")
        #expect(AppOwner.enclosingApp(of: helper)?.path == "/Applications/Lark.app")
        #expect(AppOwner.enclosingApp(of: URL(fileURLWithPath: "/Applications/Lark.app")) == nil)
        #expect(AppOwner.enclosingApp(of: URL(fileURLWithPath: "/usr/libexec/tool")) == nil)

        let input = "com.apple.TextInputMenuAgent/"
        #expect(ItemLink.title(input) == modaBar.tr("输入法"))
        #expect(Action.item(input).symbol == "keyboard")
        #expect(ItemLink.title("com.apple.controlcenter/com.apple.menuextra.battery") == modaBar.tr("电池"))
        #expect(MenuReader.systemSymbol(bundle: "com.example.app", identifier: "battery") == nil)
        let entry = MenuEntry(pid: getpid(), name: "TextInputMenuAgent", systemSymbol: "keyboard", frame: .zero,
                              element: AXUIElementCreateApplication(getpid()), isOverflow: false, inDrawer: true)
        #expect(entry.displayName == modaBar.tr("输入法"))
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
        let keys = Shortcuts.makeModaBar(defaults: defaults)
        let quick = QuickAccess(defaults: defaults)
        let dual = ItemLink.channelChanges(entries: [current], running: Set(StatModule.channels))
        #expect(dual.isEmpty)
        let changes = ItemLink.channelChanges(entries: [current], running: [StatModule.channels[0]])
        quick.migrate(changes)
        keys.migrate(changes)
        #expect(QuickAccess(defaults: defaults).favorites == [current.key])
        #expect(Shortcuts.makeModaBar(defaults: defaults).bindings == [.item(current.key): Action.find.standard])
    }

    @Test func legacyBindingsAndPerItemConflicts() throws {
        let suite = "modabar.keys." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let old = #"["toggle",{"name":"B","code":11,"modifiers":6144}]"#
        defaults.set(Data(old.utf8), forKey: "shortcuts")
        let keys = Shortcuts.makeModaBar(defaults: defaults)
        #expect(keys.bindings[.toggle] == Action.toggle.standard)
        #expect(keys.bindings[.find] == nil)
        let cpu = Action.item(item(.cpu).key)
        let network = Action.item(item(.network).key)
        keys.assign(Action.toggle.standard, to: cpu)
        #expect(!keys.message.isEmpty && keys.bindings[cpu] == nil)
        let saved = [cpu: Action.find.standard, network: Action.toggle.standard]
        defaults.set(try JSONEncoder().encode(saved), forKey: "shortcuts")
        let restored = Shortcuts.makeModaBar(defaults: defaults)
        restored.assign(Action.find.standard, to: network)
        #expect(restored.bindings == saved)
        restored.assign(nil, to: cpu)
        #expect(Shortcuts.makeModaBar(defaults: defaults).bindings == [network: Action.toggle.standard])
    }

    @Test func legacySpaceNormalizationAndBuiltinResetPreserveItemShortcuts() throws {
        let suite = "modabar.keys.compat." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let cpuKey = item(.cpu).key
        let legacyJSON = """
        ["toggle",{"code":\(kVK_Space),"modifiers":\(controlKey | optionKey),"name":"空格"},"\(cpuKey)",{"code":\(kVK_ANSI_B),"modifiers":\(controlKey | optionKey),"name":""}]
        """
        defaults.set(Data(legacyJSON.utf8), forKey: "shortcuts")

        let keys = Shortcuts.makeModaBar(defaults: defaults)
        let toggleCombo = try #require(keys.bindings[.toggle])
        #expect(toggleCombo.code == UInt32(kVK_Space))
        #expect(toggleCombo.name == "Space")

        let zhLocale = ModaLocale(defaults: defaults, preferredLanguages: { ["zh-Hans"] })
        let enLocale = ModaLocale(defaults: defaults, preferredLanguages: { ["en"] })
        #expect(toggleCombo.display(in: zhLocale) == "⌃⌥空格")
        #expect(toggleCombo.display(in: enLocale) == "⌃⌥Space")

        let cpuCombo = try #require(keys.bindings[.item(cpuKey)])
        #expect(cpuCombo == Action.toggle.standard)
        #expect(cpuCombo.name == "B")

        // 恢复默认只重置内置快捷键，保留已配置的图标快捷键，且不与图标快捷键冲突。
        keys.resetBuiltins()
        #expect(keys.bindings[.item(cpuKey)] == Action.toggle.standard)
        #expect(keys.bindings[.toggle] == nil)
        #expect(keys.bindings[.find] == Action.find.standard)

        let reloaded = Shortcuts.makeModaBar(defaults: defaults)
        #expect(reloaded.bindings[.item(cpuKey)] == Action.toggle.standard)
        #expect(reloaded.bindings[.find] == Action.find.standard)
    }

    @Test func shortcutFailuresRecordSanitizedDiagnostics() throws {
        final class FailingBackend: HotKeyRegistrationBackend {
            var installStatus: OSStatus = noErr
            var reservedCodes: Set<UInt32> = []
            var failRegisterCodes: Set<UInt32> = []

            @MainActor func installHandler(onHotKey: @escaping @MainActor (UInt32) -> Void) -> OSStatus {
                installStatus
            }
            @MainActor func removeHandler() {}
            @MainActor func isReservedBySystem(_ combo: KeyCombo) -> Bool {
                reservedCodes.contains(combo.code)
            }
            @MainActor func register(_ combo: KeyCombo) -> Result<HotKeyRegistrationToken, HotKeyFailureReason> {
                if failRegisterCodes.contains(combo.code) {
                    return .failure(.registrationFailed(-9878))
                }
                return .success(HotKeyRegistrationToken(rawValue: UInt64(combo.id)))
            }
            @MainActor func unregister(_ token: HotKeyRegistrationToken) {}
        }

        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("modaBar-shortcut-diag-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let suite = "modabar.keys.diag." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let diagnostics = DiagnosticsCenter(center: DiagnosticCenter(directoryURL: dir, appName: "modaBar"))
        let backend = FailingBackend()
        backend.reservedCodes = [Action.toggle.standard.code]
        backend.failRegisterCodes = [Action.find.standard.code]

        let keys = Shortcuts.makeModaBar(defaults: defaults, backend: backend, diagnostics: diagnostics)
        keys.start()
        #expect(keys.failed == Set([Action.toggle, Action.find]))

        let logs = diagnostics.center.recentLogs()
        #expect(logs.contains(#""category":"shortcuts""#))
        #expect(logs.contains(#""event":"hotkey_register_failed""#))
        #expect(logs.contains(#""action":"toggle""#))
        #expect(logs.contains(#""reservedBySystem":"true""#))
        #expect(logs.contains(#""action":"find""#))
        #expect(logs.contains(#""reservedBySystem":"false""#))
        keys.stop()
    }
}
