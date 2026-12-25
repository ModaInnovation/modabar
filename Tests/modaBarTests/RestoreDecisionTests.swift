import AppKit
import Testing
@testable import modaBar

struct RestoreDecisionTests {
    private func item(_ pid: pid_t, _ key: String, _ section: MenuSection, x: CGFloat,
                      obscured: Bool = false) -> MenuEntry {
        var item = MenuEntry(pid: pid, name: key, systemSymbol: nil,
                             frame: CGRect(x: x, y: 0, width: 40, height: 24),
                             element: AXUIElementCreateApplication(pid), isOverflow: false,
                             inDrawer: section != .visible, key: key, canMove: true,
                             obscured: obscured)
        item.alwaysHidden = section == .hidden
        return item
    }

    private var arrangedLayout: IconLayout {
        var layout = IconLayout()
        layout.order = [.drawer: ["com.example/one", "com.example/two"]]
        layout.arranged = ["com.example/one", "com.example/two"]
        return layout
    }

    @Test
    func unchangedCollapsedReadSkipsRestore() {
        let layout = arrangedLayout
        let entries = [item(10, "com.example/one", .drawer, x: 100),
                       item(10, "com.example/two", .drawer, x: 200)]
        #expect(!RestoreDecision.needsRestore(entries, knownEntries: entries, layout: layout, owners: nil))
    }

    @Test
    func reorderedCollapsedReadStillRestores() {
        let layout = arrangedLayout
        let entries = [item(10, "com.example/two", .drawer, x: 100),
                       item(10, "com.example/one", .drawer, x: 200)]
        #expect(RestoreDecision.needsRestore(entries, knownEntries: entries, layout: layout, owners: nil))
    }

    @Test
    func partialReadCannotReplaceKnownCache() {
        let layout = arrangedLayout
        let known = [item(10, "com.example/one", .drawer, x: 100),
                     item(10, "com.example/two", .drawer, x: 200)]
        #expect(RestoreDecision.needsRestore([known[0]], knownEntries: known, layout: layout, owners: nil,
                                             runningBundles: ["com.example"]))
    }

    @Test
    func restartedProcessWithSameKeySkipsUnneededRestore() {
        let layout = arrangedLayout
        let old = [item(10, "com.example/one", .drawer, x: 100),
                   item(10, "com.example/two", .drawer, x: 200)]
        let current = [item(20, "com.example/one", .drawer, x: 100),
                       item(20, "com.example/two", .drawer, x: 200)]
        #expect(!RestoreDecision.needsRestore(current, knownEntries: old, layout: layout, owners: [20]))
    }

    @Test
    func newOwnerInWrongSectionStillRestores() {
        var layout = arrangedLayout
        layout.newItems = .drawer
        let entries = [item(10, "com.example/one", .drawer, x: 100),
                       item(30, "com.example/new", .visible, x: 200)]
        #expect(RestoreDecision.needsRestore(entries, knownEntries: [entries[0]], layout: layout, owners: [30]))
    }

    @Test
    func obscuredReadRequiresExpandedVerification() {
        let layout = arrangedLayout
        let entries = [item(10, "com.example/one", .drawer, x: 100, obscured: true),
                       item(10, "com.example/two", .drawer, x: 200)]
        #expect(RestoreDecision.needsRestore(entries, knownEntries: entries, layout: layout, owners: nil))
    }

    @Test
    func firstUnconfiguredScanStillBuildsFullCache() {
        let entries = [item(10, "com.example/one", .drawer, x: 100)]
        #expect(RestoreDecision.needsRestore(entries, knownEntries: [], layout: IconLayout(), owners: nil))
    }

    @Test
    func exitedSavedAppDoesNotExpandOnEveryStableEvent() {
        var layout = arrangedLayout
        layout.order[.drawer]?.append("com.long/gone")
        let current = [item(10, "com.example/one", .drawer, x: 100)]
        let known = [current[0], item(99, "com.long/gone", .drawer, x: 200)]
        for _ in 0..<3 {
            #expect(!RestoreDecision.needsRestore(current, knownEntries: known, layout: layout,
                                                  owners: nil, runningBundles: []))
        }
    }

    @Test
    func stablePartialReadExpandsOnceThenReusesKnownCache() {
        let layout = arrangedLayout
        let known = [item(10, "com.example/one", .drawer, x: 100),
                     item(10, "com.example/two", .drawer, x: 200)]
        let partial = [known[0]]
        var expansions = 0
        for round in 0..<3 {
            let expand = RestoreDecision.needsRestore(partial, knownEntries: known, layout: layout,
                                                      owners: nil, runningBundles: ["com.example"],
                                                      stableCollapsed: round > 0)
            if expand { expansions += 1 }
        }
        #expect(expansions == 1)
    }

    @Test
    func stableObscuredReadExpandsOnceThenReusesKnownCache() {
        let layout = arrangedLayout
        let known = [item(10, "com.example/one", .drawer, x: 100),
                     item(10, "com.example/two", .drawer, x: 200)]
        let obscured = [item(10, "com.example/one", .drawer, x: 100, obscured: true), known[1]]
        var expansions = 0
        for round in 0..<3 {
            let expand = RestoreDecision.needsRestore(obscured, knownEntries: known, layout: layout,
                                                      owners: nil, runningBundles: ["com.example"],
                                                      stableCollapsed: round > 0)
            if expand { expansions += 1 }
        }
        #expect(expansions == 1)
    }

    @Test
    func newPidStillForcesRestoreAfterStableMissingSnapshot() {
        let layout = arrangedLayout
        let known = [item(10, "com.example/one", .drawer, x: 100),
                     item(10, "com.example/two", .drawer, x: 200)]
        let partial = [item(20, "com.example/one", .drawer, x: 100)]
        #expect(RestoreDecision.needsRestore(partial, knownEntries: known, layout: layout,
                                             owners: [20], runningBundles: ["com.example"],
                                             stableCollapsed: false))
    }

    @Test
    func partialCollapsedReadDoesNotOverwriteCompleteCache() {
        let layout = arrangedLayout
        let known = [item(10, "com.example/one", .drawer, x: 100),
                     item(10, "com.example/two", .drawer, x: 200)]
        let partial = [item(10, "com.example/one", .drawer, x: 100)]
        #expect(!RestoreDecision.canUpdateCacheFromCollapsed(partial, knownEntries: known, layout: layout,
                                                             runningBundles: ["com.example"]))
        let obscured = [item(10, "com.example/one", .drawer, x: 100, obscured: true), known[1]]
        #expect(!RestoreDecision.canUpdateCacheFromCollapsed(obscured, knownEntries: known, layout: layout,
                                                             runningBundles: ["com.example"]))
        let overflow = MenuEntry(pid: 10, name: "更多图标", systemSymbol: "chevron.left.2",
                                 frame: CGRect(x: 50, y: 0, width: 20, height: 24),
                                 element: AXUIElementCreateApplication(10), isOverflow: true, inDrawer: true)
        #expect(!RestoreDecision.canUpdateCacheFromCollapsed([overflow] + known, knownEntries: known, layout: layout,
                                                             runningBundles: ["com.example"]))
        #expect(!RestoreDecision.canUpdateCacheFromCollapsed([], knownEntries: known, layout: layout,
                                                             runningBundles: ["com.example"]))
        #expect(RestoreDecision.canUpdateCacheFromCollapsed(known, knownEntries: known, layout: layout,
                                                            runningBundles: ["com.example"]))
        #expect(RestoreDecision.canUpdateCacheFromCollapsed(partial, knownEntries: [], layout: layout,
                                                            runningBundles: ["com.example"]))
    }

    @Test
    @MainActor
    func menuOrganizerStableCollapsedPreservesExistingDrawerCache() async throws {
        let suite = "modabar.restore.cache." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        var savedLayout = IconLayout()
        savedLayout.order = [.drawer: ["com.example.orca/", "com.example.alpha/", "com.example.beta/"]]
        savedLayout.arranged = ["com.example.orca/", "com.example.alpha/", "com.example.beta/"]
        defaults.set(try JSONEncoder().encode(savedLayout), forKey: "iconLayout.v1")

        let repository = MenuBarRepository()
        let organizer = MenuOrganizer(repository: repository, defaults: defaults, accessProvider: { .full })
        let orca = item(10, "com.example.orca/", .drawer, x: 300)
        let alpha = item(11, "com.example.alpha/", .drawer, x: 200)
        let beta = item(12, "com.example.beta/", .drawer, x: 100)
        let overflow = MenuEntry(pid: 1, name: "更多图标", systemSymbol: "chevron.left.2",
                                 frame: CGRect(x: 80, y: 0, width: 20, height: 24),
                                 element: AXUIElementCreateApplication(1), isOverflow: true, inDrawer: true)
        repository.update(entries: [overflow, beta, alpha, orca], includesHidden: true)

        let running: Set<String> = ["com.example.orca", "com.example.alpha", "com.example.beta"]
        let updatedPartial = await organizer.handleCollapsedRead([orca], runningBundles: running, captureArtwork: false)
        #expect(!updatedPartial)
        #expect(repository.entries.map(\.key) == [overflow.key, beta.key, alpha.key, orca.key])

        let updatedComplete = await organizer.handleCollapsedRead([beta, alpha, orca], runningBundles: running, captureArtwork: false)
        #expect(updatedComplete)
        #expect(repository.entries.map(\.key) == [beta.key, alpha.key, orca.key])
    }

    @Test
    @MainActor
    func forceExpandBypassesStableCollapsedAndSilentRestore() {
        let layout = arrangedLayout
        let known = [item(10, "com.example/one", .drawer, x: 100),
                     item(10, "com.example/two", .drawer, x: 200)]
        let partial = [item(10, "com.example/one", .drawer, x: 100)]
        #expect(!RestoreDecision.needsRestore(partial, knownEntries: known, layout: layout,
                                              owners: nil, runningBundles: ["com.example"],
                                              stableCollapsed: true))
        #expect(RestoreDecision.needsRestore(partial, knownEntries: known, layout: layout,
                                             owners: nil, runningBundles: ["com.example"],
                                             stableCollapsed: true, forceExpand: true))
        #expect(MenuOrganizer.shouldAttemptSilentRestore(folded: true, editing: false, forceExpand: false))
        #expect(!MenuOrganizer.shouldAttemptSilentRestore(folded: true, editing: false, forceExpand: true))
        #expect(!MenuOrganizer.shouldAttemptSilentRestore(folded: true, editing: true, forceExpand: false))
        #expect(!MenuOrganizer.shouldAttemptSilentRestore(folded: false, editing: false, forceExpand: false))
    }

    @Test
    @MainActor
    func unconfiguredRunningAppInRepositoryIsProtectedFromCollapsedOverwrite() async throws {
        let suite = "modabar.restore.unconfigured." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let repository = MenuBarRepository()
        let organizer = MenuOrganizer(repository: repository, defaults: defaults, accessProvider: { .full })
        let alpha = item(11, "com.example.alpha/", .drawer, x: 200)
        let newlyDiscovered = item(22, "com.example.fresh/", .drawer, x: 100)
        repository.update(entries: [newlyDiscovered, alpha], includesHidden: true)

        let runningApps = [
            RunningAppInfo(pid: 11, bundleIdentifier: "com.example.alpha", bundleURL: nil, activationPolicy: .accessory, isTerminated: false),
            RunningAppInfo(pid: 22, bundleIdentifier: "com.example.fresh", bundleURL: nil, activationPolicy: .accessory, isTerminated: false),
        ]
        let activeBundles = MenuOrganizer.runningTrackedBundles(
            layout: organizer.layout,
            knownEntries: repository.entries,
            probeOwners: [],
            runningApps: runningApps
        )
        #expect(activeBundles == ["com.example.alpha", "com.example.fresh"])

        let rejected = await organizer.handleCollapsedRead([alpha], runningBundles: activeBundles, captureArtwork: false)
        #expect(!rejected)
        #expect(repository.entries.map(\.key) == [newlyDiscovered.key, alpha.key])

        let afterExit = [
            RunningAppInfo(pid: 11, bundleIdentifier: "com.example.alpha", bundleURL: nil, activationPolicy: .accessory, isTerminated: false),
            RunningAppInfo(pid: 22, bundleIdentifier: "com.example.fresh", bundleURL: nil, activationPolicy: .accessory, isTerminated: true),
        ]
        let remainingBundles = MenuOrganizer.runningTrackedBundles(
            layout: organizer.layout,
            knownEntries: repository.entries,
            probeOwners: [],
            runningApps: afterExit
        )
        #expect(remainingBundles == ["com.example.alpha"])

        let updated = await organizer.handleCollapsedRead([alpha], runningBundles: remainingBundles, captureArtwork: false)
        #expect(updated)
        #expect(repository.entries.map(\.key) == [alpha.key])
    }

    @Test
    func inlineScanCacheGuardRespectsChannelAndOverflowAcrossMacOSVersions() {
        let clean = [item(10, "com.example/one", .visible, x: 200)]
        let obscured = [item(10, "com.example/one", .drawer, x: 100, obscured: true)]
        let overflow = MenuEntry(
            pid: 1, name: "更多图标", systemSymbol: "chevron.left.2",
            frame: CGRect(x: 80, y: 0, width: 20, height: 24),
            element: AXUIElementCreateApplication(1), isOverflow: true, inDrawer: true
        )

        #expect(!RestoreDecision.canUpdateCacheFromInlineScan([], channel: .menuBarAgent, isModern: true))
        #expect(!RestoreDecision.canUpdateCacheFromInlineScan(clean, channel: .denied, isModern: true))
        #expect(!RestoreDecision.canUpdateCacheFromInlineScan(clean, channel: .applicationFallback, isModern: true))
        #expect(!RestoreDecision.canUpdateCacheFromInlineScan(clean, channel: .windowList, isModern: true))
        #expect(!RestoreDecision.canUpdateCacheFromInlineScan(clean, channel: nil, isModern: true))
        #expect(RestoreDecision.canUpdateCacheFromInlineScan(clean, channel: .applicationFallback, isModern: false))
        #expect(RestoreDecision.canUpdateCacheFromInlineScan(clean, channel: .windowList, isModern: false))
        #expect(RestoreDecision.canUpdateCacheFromInlineScan(clean, channel: nil, isModern: false))
        #expect(RestoreDecision.canUpdateCacheFromInlineScan(clean, channel: .menuBarAgent, isModern: true))
        #expect(!RestoreDecision.canUpdateCacheFromInlineScan([overflow] + clean, channel: .menuBarAgent, isModern: true))
        #expect(!RestoreDecision.canUpdateCacheFromInlineScan(obscured, channel: .menuBarAgent, isModern: true))
        #expect(!RestoreDecision.canUpdateCacheFromInlineScan([overflow] + clean, channel: .windowList, isModern: false))
        #expect(!RestoreDecision.canUpdateCacheFromInlineScan(obscured, channel: .applicationFallback, isModern: false))
    }

    @Test
    func expectedNonHiddenCountsHandlesBaselinesSystemItemsDuplicatesAndEmptyBundlePrefix() {
        var layout = IconLayout()
        layout.order = [
            .visible: ["com.example.vis/", "com.example.disabled/", "/com.example.app"],
            .drawer: ["com.example.drw/", "com.apple.controlcenter/wifi"],
            .hidden: ["com.example.hid/"],
        ]
        let vis = item(10, "com.example.vis/", .visible, x: 500)
        let drw1 = item(11, "com.example.drw/", .drawer, x: 420)
        let drw2 = item(11, "com.example.drw/", .drawer, x: 390)
        let hid = item(12, "com.example.hid/", .hidden, x: 300)
        let emptyBundle = item(14, "/com.example.app", .visible, x: 540)
        let movableSys = MenuEntry(
            pid: 13, name: "Wi-Fi", systemSymbol: "wifi",
            frame: CGRect(x: 580, y: 0, width: 24, height: 24),
            element: AXUIElementCreateApplication(13), isOverflow: false, inDrawer: true,
            key: "com.apple.controlcenter/wifi", isSystem: true, canMove: true
        )
        let fixedSys = MenuEntry(
            pid: 13, name: "控制中心", systemSymbol: "switch.2",
            frame: CGRect(x: 620, y: 0, width: 24, height: 24),
            element: AXUIElementCreateApplication(13), isOverflow: false, inDrawer: false,
            key: "com.apple.controlcenter/controlcenter", isSystem: true, canMove: false
        )
        let overflow = MenuEntry(
            pid: 1, name: "更多图标", systemSymbol: "chevron.left.2",
            frame: CGRect(x: 80, y: 0, width: 20, height: 24),
            element: AXUIElementCreateApplication(1), isOverflow: true, inDrawer: true
        )
        let running: Set<String> = [
            "com.example.vis", "com.example.drw", "com.example.hid",
            "com.example.disabled", "com.example.app", "com.apple.controlcenter", "com.apple.MenuBarAgent",
        ]

        // Empty cache + empty layout returns nil (no reliable baseline).
        #expect(RestoreDecision.expectedNonHiddenCounts(
            knownEntries: [], layout: IconLayout(), runningBundles: running
        ) == nil)
        #expect(RestoreDecision.expectedNonHiddenCounts(
            knownEntries: [overflow, hid], layout: IconLayout(), runningBundles: running
        ) == nil)

        // Complete cache keeps movable system items, counts duplicates, ignores fixed system items, empty bundle prefix, and stale layout keys.
        #expect(RestoreDecision.expectedNonHiddenCounts(
            knownEntries: [vis, drw1, drw2, hid, emptyBundle, movableSys, fixedSys],
            layout: layout,
            runningBundles: running
        ) == ["com.example.vis/": 1, "com.example.drw/": 2, "com.apple.controlcenter/wifi": 1])

        // Non-empty overflow-marked cache does NOT union historical layout keys (prevents dual-display supplement self-lock).
        let truncated = [overflow, item(10, "com.example.vis/", .visible, x: 500, obscured: true)]
        #expect(RestoreDecision.expectedNonHiddenCounts(
            knownEntries: truncated, layout: layout, runningBundles: running
        ) == ["com.example.vis/": 1])

        // Empty cache with non-empty layout falls back to .visible/.drawer and excludes .hidden, system agents, and empty bundle prefix.
        #expect(RestoreDecision.expectedNonHiddenCounts(
            knownEntries: [], layout: layout, runningBundles: running
        ) == ["com.example.vis/": 1, "com.example.drw/": 1, "com.example.disabled/": 1])
    }
}
