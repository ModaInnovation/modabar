import AppKit
import Combine
import Foundation
import Testing
@testable import modaBar

private struct MockLiveReadingProvider: LiveReadingProvider {
    let id = "com.example.mockmonitor"
    let channels = ["com.example.mockmonitor"]

    func supports(bundleIdentifier: String) -> Bool {
        bundleIdentifier == id
    }

    func identify(bundleIdentifier: String, identifier: String, title: String) -> LiveReadingIdentity? {
        guard supports(bundleIdentifier: bundleIdentifier), identifier == "fps" else { return nil }
        return LiveReadingIdentity(
            providerID: id,
            providerName: "MockMon",
            token: "fps",
            labelKey: "FPS",
            symbol: "speedometer",
            displayWidth: 72,
            isCombined: false
        )
    }

    func reading(for identity: LiveReadingIdentity, from title: String) -> String {
        title.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

@MainActor
struct Wave4Batch2Tests {
    private func makeEntry(
        _ name: String,
        key: String? = nil,
        section: MenuSection = .drawer,
        canMove: Bool = true,
        pid: pid_t = getpid(),
        reading: LiveReadingIdentity? = nil
    ) -> MenuEntry {
        MenuEntry(
            pid: pid,
            name: name,
            systemSymbol: "app",
            frame: CGRect(x: 100, y: 0, width: 28, height: 24),
            element: AXUIElementCreateApplication(pid),
            isOverflow: false,
            inDrawer: section != .visible,
            key: key ?? "com.test/\(name)",
            alwaysHidden: section == .hidden,
            canMove: canMove,
            reading: reading
        )
    }

    private func makeDisplay(_ id: String, name: String = "Test Display") -> Display {
        let frame = CGRect(x: 0, y: 0, width: 1440, height: 900)
        return Display(id: id, name: name, builtIn: true, frame: frame, visibleFrame: frame, topInset: 0, rightArea: nil, leftArea: nil)
    }

    // MARK: - PreferencesStore

    @Test func preferencesStorePersistsLegacyCompatibleKeysAndDisplayScopes() throws {
        let suite = "modabar.prefs." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        // Seed legacy keys to verify backward compatibility on load.
        defaults.set(30, forKey: "delay")
        defaults.set(true, forKey: "hover")
        defaults.set(500, forKey: "hoverDelay")
        defaults.set(1000, forKey: "leaveDelay")
        defaults.set(false, forKey: "pauseFullScreen")
        defaults.set(false, forKey: "foldAtLaunch")
        defaults.set(["d1": RevealMode.panel.rawValue], forKey: "modes")
        defaults.set(["d1": 6], forKey: "drawerLayouts")
        defaults.set(["d1": true], forKey: "compactGrids")
        defaults.set(MenuIconStyle.application.rawValue, forKey: "menuIconStyle")
        let seededHover = HoverSettings(source: .both, style: .handle, policy: .split)
        defaults.set(try JSONEncoder().encode(["d1": seededHover]), forKey: "hoverOptions")

        let store = PreferencesStore(defaults: defaults, screenCaptureAvailable: { true })
        #expect(store.delay == 30)
        #expect(store.hover == true)
        #expect(store.hoverDelay == 500)
        #expect(store.leaveDelay == 1000)
        #expect(store.pauseFullScreen == false)
        #expect(store.foldAtLaunch == false)
        #expect(store.iconStyle == .application)

        let d1 = makeDisplay("d1")
        let d2 = makeDisplay("d2")
        #expect(store.mode(for: d1) == .panel)
        #expect(store.mode(for: d2) == .automatic)
        #expect(store.drawerLayout(for: d1) == DrawerLayout(stored: 6, compact: true))
        #expect(store.hoverSettings(for: d1) == seededHover)

        var modeCallbackID: String?
        store.onModeChanged = { id, _ in modeCallbackID = id }
        store.setMode(.inline, for: d2)
        store.setDrawerLayout(DrawerLayout(stored: -8, compact: false), for: d2)
        let customHover = HoverSettings(source: .arrow, style: .notch, policy: .automatic)
        store.setHoverSettings(customHover, for: d2)
        store.iconStyle = .menuBar
        store.delay = 10

        #expect(modeCallbackID == "d2")

        // Reload from same UserDefaults suite and verify persistence under exact legacy keys.
        let reloaded = PreferencesStore(defaults: defaults, screenCaptureAvailable: { false })
        #expect(reloaded.delay == 10)
        #expect(reloaded.iconStyle == .menuBar)
        #expect(reloaded.mode(for: d1) == .panel)
        #expect(reloaded.mode(for: d2) == .inline)
        #expect(reloaded.drawerLayout(for: d2).multiline == false)
        #expect(reloaded.drawerLayout(for: d2).count == 8)
        #expect(reloaded.hoverSettings(for: d2) == customHover)
    }

    // MARK: - MenuBarRepository & LiveReadingProvider

    @Test func menuBarRepositoryMaintainsSingleSnapshotAcrossUpdatesAndOptimisticMoves() {
        let repo = MenuBarRepository()
        let visible = makeEntry("Wi-Fi", key: "sys/wifi", section: .visible)
        let drawer = makeEntry("Paste", key: "app/paste", section: .drawer)
        let hidden = makeEntry("Helper", key: "app/helper", section: .hidden)
        let duplicate = makeEntry("PasteCopy", key: "app/paste", section: .drawer)

        repo.update(entries: [visible, drawer, hidden, duplicate], includesHidden: true)
        #expect(repo.entries.count == 4)
        #expect(repo.hasCurrentPositions)
        #expect(repo.entries(in: .hidden).map(\.key) == ["app/helper"])
        #expect(repo.linkableEntries().count == 3)

        // Updating without hidden entries keeps existing hidden items intact.
        repo.update(entries: [visible, drawer], includesHidden: false)
        #expect(repo.entries(in: .hidden).map(\.key) == ["app/helper"])

        // Optimistic move updates section instantly and bumps snapshotVersion.
        let beforeVersion = repo.snapshotVersion
        var moved = drawer
        moved.inDrawer = false
        moved.alwaysHidden = false
        repo.applyOptimisticEntries([visible, moved, hidden])
        #expect(repo.snapshotVersion == beforeVersion + 1)
        #expect(repo.entries(in: .visible).map(\.key) == ["sys/wifi", "app/paste"])
        #expect(repo.entries(in: .drawer).isEmpty)

        // Exited process pruning removes entries of dead PIDs.
        let exited = makeEntry("Dead", key: "app/dead", section: .drawer, pid: 999999)
        repo.update(entries: [visible, exited, hidden], includesHidden: true)
        #expect(repo.removeExitedProcesses([getpid()]))
        #expect(!repo.entries.contains(where: { $0.key == "app/dead" }))
    }

    @Test func liveReadingRegistrySupportsPluggableCustomProvider() {
        let registry = LiveReadingRegistry(providers: [IStatMenusReadingProvider()])
        let custom = MockLiveReadingProvider()
        registry.register(custom)

        let id = registry.identify(bundleIdentifier: "com.example.mockmonitor", identifier: "fps", title: "120 fps")
        #expect(id != nil)
        #expect(id?.providerName == "MockMon")
        #expect(id?.symbol == "speedometer")
        #expect(registry.reading(for: id!, from: " 120 fps ") == "120 fps")
        #expect(registry.displayName(for: id!) == "MockMon · FPS")

        // Built-in iStat Menus provider stays decoupled and functional.
        let cpuID = registry.identify(bundleIdentifier: "com.bjango.istatmenus.status", identifier: "com.bjango.istatmenus.cpu", title: "CPU 42%")
        #expect(cpuID != nil)
        #expect(registry.reading(for: cpuID!, from: "CPU 42%") == "42%")
        #expect(registry.alternateKey(for: "com.bjango.istatmenus.status/cpu") == "com.bjango.istatmenus-setapp.status/cpu")
    }

    // MARK: - InteractionEngine Condition Polling

    @Test func waitUntilReturnsEarlyWhenConditionSatisfiedAndTimesOutOtherwise() async {
        final class Counter: @unchecked Sendable {
            private let lock = NSLock()
            private var value = 0
            func next() -> Int { lock.withLock { value += 1; return value } }
            func get() -> Int { lock.withLock { value } }
        }

        let counter = Counter()
        let clock = ContinuousClock()
        let start = clock.now
        let satisfied = await InteractionEngine.waitUntil(
            timeout: .seconds(5),
            pollInterval: .milliseconds(15)
        ) {
            counter.next() >= 3
        }
        let elapsed = start.duration(to: clock.now)
        #expect(satisfied)
        #expect(counter.get() == 3)
        #expect(elapsed < .seconds(2))

        let timeoutCounter = Counter()
        let timedOut = await InteractionEngine.waitUntil(
            timeout: .milliseconds(60),
            pollInterval: .milliseconds(15)
        ) {
            _ = timeoutCounter.next()
            return false
        }
        #expect(!timedOut)
        #expect(timeoutCounter.get() >= 1)
    }

    @Test func waitUntilStableReturnsAsSoonAsConsecutiveValuesMatch() async {
        let samples = [10, 14, 18, 18, 18]
        var index = 0
        let clock = ContinuousClock()
        let start = clock.now
        let stable = await InteractionEngine.waitUntilStable(
            timeout: .seconds(5),
            pollInterval: .milliseconds(15),
            requiredMatches: 2
        ) {
            defer { index += 1 }
            return index < samples.count ? samples[index] : samples.last
        }
        let elapsed = start.duration(to: clock.now)
        #expect(stable == 18)
        // Stops immediately after the 4th sample (two consecutive 18s), never reading the 5th.
        #expect(index == 4)
        #expect(elapsed < .seconds(2))
    }

    // MARK: - LayoutBatchQueue Optimistic Diff & Undo

    @Test func optimisticBatchQueueCoalescesMovesCancelsRoundTripsAndUndoesLocally() {
        let a = makeEntry("A", key: "k/a", section: .visible)
        let b = makeEntry("B", key: "k/b", section: .visible)
        let c = makeEntry("C", key: "k/c", section: .drawer)
        let d = makeEntry("D", key: "k/d", section: .hidden)

        var queue = LayoutBatchQueue()
        queue.syncBaseline([a, b, c, d])
        #expect(!queue.isDirty)
        #expect(queue.pendingCount == 0)

        // Move A to drawer, then B to drawer: 0ms optimistic state reflects both immediately.
        let afterA = queue.enqueue(LayoutMove(key: "k/a", section: .drawer, before: "k/c"))
        #expect(afterA != nil)
        #expect(queue.optimisticEntries.filter { $0.section == .drawer }.map(\.key) == ["k/a", "k/c"])
        #expect(queue.isDirty)
        #expect(queue.canUndoLocally)

        let afterB = queue.enqueue(LayoutMove(key: "k/b", section: .drawer, before: "k/a"))
        #expect(afterB != nil)
        #expect(queue.optimisticEntries.filter { $0.section == .drawer }.map(\.key) == ["k/b", "k/a", "k/c"])

        // Right-to-left minimal diff puts k/a before k/c, then k/b before k/a.
        let diff = queue.pendingDiffMoves()
        #expect(diff == [
            LayoutMove(key: "k/a", section: .drawer, before: "k/c"),
            LayoutMove(key: "k/b", section: .drawer, before: "k/a"),
        ])

        // Undo reverts B immediately.
        queue.undoLast()
        #expect(queue.optimisticEntries.filter { $0.section == .visible }.map(\.key) == ["k/b"])
        #expect(queue.optimisticEntries.filter { $0.section == .drawer }.map(\.key) == ["k/a", "k/c"])

        // Move A back to its exact original slot: net diff becomes empty!
        queue.enqueue(LayoutMove(key: "k/a", section: .visible, before: "k/b"))
        #expect(!queue.isDirty)
        #expect(queue.pendingDiffMoves().isEmpty)

        // Move C to hidden then discard restores baseline.
        queue.enqueue(LayoutMove(key: "k/c", section: .hidden, before: nil))
        #expect(queue.isDirty)
        queue.discardAll()
        #expect(!queue.isDirty)
        #expect(queue.optimisticEntries.map(\.key) == ["k/a", "k/b", "k/c", "k/d"])
    }

    @Test func organizerEditsStayOnCanvasUntilApplied() throws {
        let suite = "modabar.org." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let prefs = PreferencesStore(defaults: defaults, screenCaptureAvailable: { false })
        let repo = MenuBarRepository()
        let organizer = MenuOrganizer(
            preferences: prefs,
            repository: repo,
            defaults: defaults
        )
        let a = makeEntry("Alpha", key: "k/alpha", section: .visible)
        let b = makeEntry("Beta", key: "k/beta", section: .drawer)
        repo.update(entries: [a, b], includesHidden: true)

        organizer.enqueueMove(LayoutMove(key: "k/alpha", section: .drawer, before: "k/beta"))
        #expect(!organizer.busy)
        organizer.leaveEditor()
        organizer.prepareCanvas()
        #expect(organizer.syncState == .pending(count: 1))
        #expect(organizer.editorItems.filter { $0.section == .drawer }.map(\.key) == ["k/alpha", "k/beta"])
        #expect(repo.entries(in: .drawer).map(\.key) == ["k/beta"])

        organizer.cancel(preservingDraft: true)
        #expect(organizer.syncState == .pending(count: 1))
        #expect(organizer.batchQueue.pendingCount == 1)
        organizer.undo()
        #expect(organizer.syncState == .idle)
        #expect(repo.entries(in: .visible).map(\.key) == ["k/alpha"])
        organizer.cancel()
    }

    @Test func rebaseBaselinePreservesMidSyncEditsAndComputesOnlyRemainingDiff() {
        let a = makeEntry("A", key: "k/a", section: .visible)
        let b = makeEntry("B", key: "k/b", section: .visible)
        let c = makeEntry("C", key: "k/c", section: .drawer)
        let d = makeEntry("D", key: "k/d", section: .hidden)

        var queue = LayoutBatchQueue()
        queue.syncBaseline([a, b, c, d])

        // Initial batch: move A and B to drawer.
        queue.enqueue(LayoutMove(key: "k/a", section: .drawer, before: "k/c"))
        queue.enqueue(LayoutMove(key: "k/b", section: .drawer, before: "k/a"))

        // Mid-sync: user drags a 4th item (C -> hidden) before batch finishes.
        queue.enqueue(LayoutMove(key: "k/c", section: .hidden, before: "k/d"))

        // Simulate physical snapshot after A and B completed (with brand-new UUIDs as AX rescan produces).
        let freshA = makeEntry("A", key: "k/a", section: .drawer)
        let freshB = makeEntry("B", key: "k/b", section: .drawer)
        let freshC = makeEntry("C", key: "k/c", section: .drawer)
        let freshD = makeEntry("D", key: "k/d", section: .hidden)
        queue.rebaseBaseline([freshB, freshA, freshC, freshD])

        // UUIDs updated from live snapshot while keeping C's optimistic hidden placement.
        #expect(queue.optimisticEntries.first(where: { $0.key == "k/a" })?.id == freshA.id)
        #expect(queue.optimisticEntries.first(where: { $0.key == "k/c" })?.section == .hidden)

        // Only the unapplied move (C -> hidden before D) remains; A and B are NOT repeated.
        let remaining = queue.pendingDiffMoves()
        #expect(remaining == [LayoutMove(key: "k/c", section: .hidden, before: "k/d")])

        // Discard after partial failure reverts cleanly to the true physical baseline.
        let reverted = queue.discardAll()
        #expect(reverted.filter { $0.section == .drawer }.map(\.key) == ["k/b", "k/a", "k/c"])
        #expect(reverted.filter { $0.section == .hidden }.map(\.key) == ["k/d"])
        #expect(!queue.isDirty)
    }

    @Test func cancelDiscardsTheDraftAndClearsSyncState() throws {
        let suite = "modabar.cancel." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let prefs = PreferencesStore(defaults: defaults, screenCaptureAvailable: { false })
        let repo = MenuBarRepository()
        let organizer = MenuOrganizer(
            preferences: prefs,
            repository: repo,
            defaults: defaults
        )
        let a = makeEntry("Alpha", key: "k/alpha", section: .visible)
        let b = makeEntry("Beta", key: "k/beta", section: .drawer)
        repo.update(entries: [a, b], includesHidden: true)

        organizer.enqueueMove(LayoutMove(key: "k/alpha", section: .drawer, before: "k/beta"))
        #expect(organizer.syncState == .pending(count: 1))
        #expect(organizer.editorItems.filter { $0.section == .drawer }.map(\.key) == ["k/alpha", "k/beta"])
        #expect(repo.entries(in: .drawer).map(\.key) == ["k/beta"])

        organizer.cancel()
        #expect(organizer.syncState == .idle)
        #expect(!organizer.batchQueue.isDirty)
        #expect(repo.entries(in: .visible).map(\.key) == ["k/alpha"])
        #expect(repo.entries(in: .drawer).map(\.key) == ["k/beta"])
    }

    @Test func barControllerPublishesPresentationWithoutHoverOrPreferenceNoise() {
        let bar = BarController()
        var changeCount = 0
        let cancellable = bar.objectWillChange.sink { _ in
            changeCount += 1
        }
        defer { cancellable.cancel() }

        let originalHoverDelay = bar.preferences.hoverDelay
        bar.preferences.hoverDelay = originalHoverDelay == 250 ? 400 : 250
        bar.preferences.hoverDelay = originalHoverDelay
        #expect(changeCount == 0)

        bar.coordinator.setHover(HoverTarget(displayID: "test", zone: .arrow, region: CGRect(x: 0, y: 0, width: 10, height: 10)))
        #expect(changeCount == 0)

        bar.coordinator.setPresentation(.folded)
        #expect(changeCount > 0)
    }

    // MARK: - ShortcutIconPickerModel

    @Test func shortcutIconPickerFiltersDeduplicatesAndTracksBoundKeys() {
        let wifi = makeEntry("Wi-Fi", key: "sys/wifi", section: .visible)
        let paste = makeEntry("Paste", key: "com.modapaste/main", section: .drawer)
        let pasteDup = makeEntry("Paste", key: "com.modapaste/main", section: .drawer)
        let unmovable = makeEntry("Fixed", key: "", section: .visible, canMove: false)
        let cpu = MenuEntry(
            pid: getpid(),
            name: "iStat Menus",
            systemSymbol: StatModule.cpu.symbol,
            frame: .zero,
            element: AXUIElementCreateApplication(getpid()),
            isOverflow: false,
            inDrawer: true,
            key: "com.bjango.istatmenus.status/cpu",
            canMove: true,
            stat: .cpu
        )

        let model = ShortcutIconPickerModel(
            entries: [wifi, paste, pasteDup, unmovable, cpu],
            boundKeys: ["com.modapaste/main"]
        )
        #expect(model.entries.count == 3)
        #expect(model.isBound("com.modapaste/main"))
        #expect(!model.isBound("sys/wifi"))

        #expect(model.filtered(query: "").count == 3)
        #expect(model.filtered(query: "paste").map(\.key) == ["com.modapaste/main"])
        #expect(model.filtered(query: "CPU").map(\.key) == ["com.bjango.istatmenus.status/cpu"])
        #expect(model.filtered(query: "nonexistent").isEmpty)
    }
}
