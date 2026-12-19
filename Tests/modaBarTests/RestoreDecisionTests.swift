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
}
