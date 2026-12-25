import AppKit
import Foundation
import Testing
@testable import modaBar

private final class FakeSpacingStorage: MenuBarSpacingStorage {
    var values: [String: Int] = [:]
    var writtenKeys: [String] = []

    func integer(forKey key: String) -> Int? {
        values[key]
    }

    func set(_ value: Int?, forKey key: String) {
        writtenKeys.append(key)
        if let value {
            values[key] = value
        } else {
            values.removeValue(forKey: key)
        }
    }
}

struct Wave3BTests {
    private func makeEntry(
        _ key: String,
        section: MenuSection = .drawer,
        x: CGFloat = 100,
        canMove: Bool = true,
        isOverflow: Bool = false
    ) -> MenuEntry {
        MenuEntry(
            pid: getpid(),
            name: key,
            systemSymbol: isOverflow ? "chevron.left.2" : "app",
            frame: CGRect(x: x, y: 0, width: 24, height: 24),
            element: AXUIElementCreateApplication(getpid()),
            isOverflow: isOverflow,
            inDrawer: section != .visible,
            key: key,
            alwaysHidden: section == .hidden,
            canMove: canMove
        )
    }

    // MARK: - 1. Off-Main-Thread AX & Explicit Timeouts

    @Test func axTimeoutClampingAndSystemWideElement() {
        #expect(AX.clampedTimeout(-1) == AX.defaultTimeout)
        #expect(AX.clampedTimeout(0) == AX.defaultTimeout)
        #expect(AX.clampedTimeout(.nan) == AX.defaultTimeout)
        #expect(AX.clampedTimeout(.infinity) == AX.defaultTimeout)
        #expect(AX.clampedTimeout(0.01) == AX.minTimeout)
        #expect(AX.clampedTimeout(5.0) == AX.maxTimeout)
        #expect(abs(AX.clampedTimeout(0.35) - 0.35) < 0.001)

        let systemWide = AX.systemWide(timeout: 0.3)
        let appElement = AXUIElementCreateApplication(getpid())
        #expect(AX.setTimeout(appElement, seconds: 0.15) == .success)
        #expect(CFGetTypeID(systemWide) == AXUIElementGetTypeID())
    }

    @Test func axRunOffMainExecutesOffMainAndRespectsTimeoutAndCancellation() async {
        let queue = OperationQueue()
        queue.name = "modabar.tests.ax"
        queue.maxConcurrentOperationCount = 2

        let result = await AX.runOffMain(timeout: .milliseconds(500), operationQueue: queue) {
            (Thread.isMainThread, 42)
        }
        #expect(result?.0 == false)
        #expect(result?.1 == 42)

        // Timeout returns nil promptly without waiting for a hung call.
        let gate = DispatchSemaphore(value: 0)
        let clock = ContinuousClock()
        let timeoutStart = clock.now
        let timedOut: Int? = await AX.runOffMain(timeout: .milliseconds(60), operationQueue: queue) {
            _ = gate.wait(timeout: .now() + 2)
            return 99
        }
        let elapsed = timeoutStart.duration(to: clock.now)
        gate.signal()
        #expect(timedOut == nil)
        #expect(elapsed < .milliseconds(500))

        // Task cancellation returns nil promptly.
        let cancelGate = DispatchSemaphore(value: 0)
        let started = DispatchSemaphore(value: 0)
        let task = Task<Int?, Never> {
            await AX.runOffMain(timeout: .seconds(5), operationQueue: queue) {
                started.signal()
                _ = cancelGate.wait(timeout: .now() + 2)
                return 7
            }
        }
        _ = await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(returning: started.wait(timeout: .now() + 1) == .success)
            }
        }
        let cancelStart = clock.now
        task.cancel()
        let cancelledValue = await task.value
        let cancelElapsed = cancelStart.duration(to: clock.now)
        cancelGate.signal()
        #expect(cancelledValue == nil)
        #expect(cancelElapsed < .milliseconds(500))
    }

    // MARK: - 2. Space-Switch Fast Path, Hover Timer Gating, Revocation & Leak Cleanup

    @Test func spaceSwitchUnchangedTopologyRefreshesFullScreenOnly() {
        let primary = Display(
            id: "external-1", name: "External", builtIn: false,
            frame: CGRect(x: 0, y: 0, width: 1920, height: 1080),
            visibleFrame: CGRect(x: 0, y: 78, width: 1920, height: 972),
            topInset: 0, rightArea: nil, leftArea: nil
        )
        let visibleFrameOnly = Display(
            id: "external-1", name: "External", builtIn: false,
            frame: CGRect(x: 0, y: 0, width: 1920, height: 1080),
            visibleFrame: CGRect(x: 0, y: 0, width: 1920, height: 1080),
            topInset: 0, rightArea: nil, leftArea: nil
        )
        let resized = Display(
            id: "external-1", name: "External", builtIn: false,
            frame: CGRect(x: 0, y: 0, width: 2560, height: 1440),
            visibleFrame: CGRect(x: 0, y: 0, width: 2560, height: 1410),
            topInset: 0, rightArea: nil, leftArea: nil
        )
        let builtin = Display(
            id: "builtin", name: "Built-in", builtIn: true,
            frame: CGRect(x: -1280, y: 0, width: 1280, height: 832),
            visibleFrame: CGRect(x: -1280, y: 0, width: 1280, height: 803),
            topInset: 28, rightArea: nil, leftArea: nil
        )
        let cutoutChanged = Display(
            id: "external-1", name: "External", builtIn: false,
            frame: CGRect(x: 0, y: 0, width: 1920, height: 1080),
            visibleFrame: CGRect(x: 0, y: 78, width: 1920, height: 972),
            topInset: 28, rightArea: nil, leftArea: nil
        )

        #expect(BarController.screenChangeAction(trigger: .activeSpace, previousDisplays: [primary], updatedDisplays: [primary]) == .refreshFullScreenOnly)
        #expect(BarController.screenChangeAction(trigger: .activeSpace, previousDisplays: [primary], updatedDisplays: [visibleFrameOnly]) == .refreshFullScreenOnly)
        #expect(BarController.screenChangeAction(trigger: .activeSpace, previousDisplays: [primary], updatedDisplays: [primary, builtin]) == .fullRecovery)
        #expect(BarController.screenChangeAction(trigger: .activeSpace, previousDisplays: [primary], updatedDisplays: [resized]) == .fullRecovery)
        #expect(BarController.screenChangeAction(trigger: .activeSpace, previousDisplays: [primary], updatedDisplays: [cutoutChanged]) == .fullRecovery)
        #expect(BarController.screenChangeAction(trigger: .wake, previousDisplays: [primary], updatedDisplays: [primary]) == .fullRecovery)
        #expect(BarController.screenChangeAction(trigger: .screenParameters, previousDisplays: [primary], updatedDisplays: [primary]) == .fullRecovery)
    }

    @Test @MainActor func hoverTimerGatingStopsWhenPinnedOrLeaveDelayIsZero() throws {
        #expect(!BarController.shouldRunHoverTimer(hoverEnabled: false, hasConflict: false, activeHover: true, pinned: false, leaveDelay: 400, folded: true, hasTarget: true))
        #expect(!BarController.shouldRunHoverTimer(hoverEnabled: true, hasConflict: true, activeHover: true, pinned: false, leaveDelay: 400, folded: true, hasTarget: true))
        #expect(!BarController.shouldRunHoverTimer(hoverEnabled: true, hasConflict: false, activeHover: true, pinned: true, leaveDelay: 400, folded: false, hasTarget: false))
        #expect(!BarController.shouldRunHoverTimer(hoverEnabled: true, hasConflict: false, activeHover: true, pinned: false, leaveDelay: 0, folded: false, hasTarget: false))
        #expect(BarController.shouldRunHoverTimer(hoverEnabled: true, hasConflict: false, activeHover: true, pinned: false, leaveDelay: 400, folded: false, hasTarget: false))
        #expect(BarController.shouldRunHoverTimer(hoverEnabled: true, hasConflict: false, activeHover: false, pinned: false, leaveDelay: 0, folded: true, hasTarget: true))
        #expect(!BarController.shouldRunHoverTimer(hoverEnabled: true, hasConflict: false, activeHover: false, pinned: false, leaveDelay: 400, folded: false, hasTarget: true))
        #expect(!BarController.shouldRunHoverTimer(hoverEnabled: true, hasConflict: false, activeHover: false, pinned: false, leaveDelay: 400, folded: true, hasTarget: false))

        let suite = "modabar.wave3b.hover." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let prefs = PreferencesStore(defaults: defaults, screenCaptureAvailable: { false })
        prefs.hover = true
        prefs.leaveDelay = 400
        let bar = BarController(preferences: prefs, accessProvider: { .full })
        defer { bar.coordinator.setHover(nil); bar.syncHoverTimer() }

        let target = HoverTarget(displayID: "d1", zone: .arrow, region: CGRect(x: 100, y: 800, width: 32, height: 24))
        bar.coordinator.setHover(target)
        bar.coordinator.setPinned(false)
        bar.syncHoverTimer()
        #expect(bar.hasActiveHoverTimerForTesting)

        bar.coordinator.setPinned(true)
        bar.syncHoverTimer()
        #expect(!bar.hasActiveHoverTimerForTesting)

        bar.coordinator.setPinned(false)
        bar.syncHoverTimer()
        #expect(bar.hasActiveHoverTimerForTesting)

        prefs.leaveDelay = 0
        #expect(!bar.hasActiveHoverTimerForTesting)

        prefs.leaveDelay = 400
        #expect(bar.hasActiveHoverTimerForTesting)
    }

    @Test @MainActor func permissionRevocationCleansHandlesAndPendingScanTracksLifecycle() async throws {
        let suite = "modabar.wave3b.revocation." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let prefs = PreferencesStore(defaults: defaults, screenCaptureAvailable: { false })
        let bar = BarController(preferences: prefs, accessProvider: { .full })
        defer { bar.cancelPendingScan() }

        // Pending scan clears on natural completion and old scan completion does not clear newer scan.
        bar.startPendingScan { try? await Task.sleep(for: .milliseconds(30)) }
        #expect(bar.hasPendingScanForTesting)
        let cleared = await InteractionEngine.waitUntilOnMain(timeout: .seconds(2), pollInterval: .milliseconds(10)) {
            !bar.hasPendingScanForTesting
        }
        #expect(cleared)

        bar.startPendingScan { try? await Task.sleep(for: .milliseconds(10)) }
        bar.startPendingScan { try? await Task.sleep(for: .seconds(5)) }
        try? await Task.sleep(for: .milliseconds(40))
        #expect(bar.hasPendingScanForTesting)
        bar.cancelPendingScan()
        #expect(!bar.hasPendingScanForTesting)

        // Seed state across repository, organizer queue, omittedTargets, and pendingScan, then revoke to .limited and .basic.
        for revoked in [MenuAccess.limited, .basic] {
            let iterSuite = "modabar.wave3b.revocation.\(revoked)." + UUID().uuidString
            let iterDefaults = try #require(UserDefaults(suiteName: iterSuite))
            defer { iterDefaults.removePersistentDomain(forName: iterSuite) }
            var iterAccess: MenuAccess = .full
            let iterPrefs = PreferencesStore(defaults: iterDefaults, screenCaptureAvailable: { false })
            let iterBar = BarController(preferences: iterPrefs, accessProvider: { iterAccess })
            defer { iterBar.cancelPendingScan() }
            let bundles = Array(Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier))
                .subtracting(["com.apple.MenuBarAgent", "com.apple.controlcenter"])).sorted().prefix(1).map { $0 + "/" }
            try #require(!bundles.isEmpty)
            var layout = IconLayout()
            layout.order = [.drawer: bundles + ["t/live"], .visible: ["t/new"]]
            let otherTopology: DisplayTopology = iterBar.organizer.activeTopology == .builtIn ? .external : .builtIn
            iterPrefs.saveIconLayout(layout, for: otherTopology, slot: .current, mirrorLegacy: true)
            iterBar.organizer.switchTopology(to: otherTopology)
            iterBar.repository.update(entries: [
                makeEntry("", canMove: false, isOverflow: true),
                makeEntry("t/live", section: .drawer, x: 80),
                makeEntry("t/new", section: .visible, x: 200),
            ])
            iterBar.organizer.enqueueMove(LayoutMove(key: "t/new", section: .drawer, before: bundles[0]))
            iterBar.startPendingScan { try? await Task.sleep(for: .seconds(5)) }
            #expect(!iterBar.organizer.omittedTargets.isEmpty)
            #expect(iterBar.hasPendingScanForTesting)

            iterAccess = revoked
            iterBar.refreshAccess(reopenPanel: false)
            #expect(iterBar.access == revoked)
            #expect(iterBar.repository.entries.isEmpty)
            #expect(!iterBar.organizer.batchQueue.isDirty)
            #expect(iterBar.organizer.omittedTargets.isEmpty)
            #expect(iterBar.organizer.cachedUnseenOmitted.isEmpty)
            #expect(!iterBar.hasPendingScanForTesting)
        }
    }

    @Test @MainActor func omittedTargetsCleanUpOnCancelDiscardUndoAndTopologySwitch() throws {
        let suite = "modabar.wave3b.omitted." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let bundles = Array(Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier))
            .subtracting(["com.apple.MenuBarAgent", "com.apple.controlcenter"])).sorted().prefix(1).map { $0 + "/" }
        try #require(!bundles.isEmpty)
        var layout = IconLayout()
        layout.order = [.drawer: bundles + ["t/live"], .visible: ["t/new"]]
        defaults.set(try JSONEncoder().encode(layout), forKey: PreferencesStore.Keys.legacyIconLayout)

        let organizer = MenuOrganizer(
            preferences: PreferencesStore(defaults: defaults, screenCaptureAvailable: { false }),
            defaults: defaults,
            batchSyncDelay: .seconds(10),
            initialTopology: .builtIn,
            unseenOmittedProvider: { _, _, _ in [] }
        )
        let entries = [
            makeEntry("", canMove: false, isOverflow: true),
            makeEntry("t/live", section: .drawer, x: 80),
            makeEntry("t/new", section: .visible, x: 200),
        ]
        organizer.repository.update(entries: entries)

        organizer.enqueueMove(LayoutMove(key: "t/new", section: .drawer, before: bundles[0]))
        #expect(organizer.omittedTargets["t/new"] == bundles[0])
        organizer.cancel()
        #expect(organizer.omittedTargets.isEmpty)
        // Re-enqueueing a no-op move must not leave a stale omittedTargets entry.
        organizer.enqueueMove(LayoutMove(key: "t/new", section: .drawer, before: bundles[0]))
        #expect(organizer.omittedTargets.isEmpty)

        organizer.repository.update(entries: entries)
        organizer.cancel()
        organizer.enqueueMove(LayoutMove(key: "t/new", section: .drawer, before: bundles[0]))
        #expect(!organizer.omittedTargets.isEmpty)
        organizer.discardPendingMoves()
        #expect(organizer.omittedTargets.isEmpty)

        organizer.enqueueMove(LayoutMove(key: "t/new", section: .drawer, before: bundles[0]))
        #expect(!organizer.omittedTargets.isEmpty)
        organizer.undo()
        #expect(organizer.omittedTargets.isEmpty)

        organizer.enqueueMove(LayoutMove(key: "t/new", section: .drawer, before: bundles[0]))
        #expect(!organizer.omittedTargets.isEmpty)
        #expect(organizer.switchTopology(to: .external))
        #expect(organizer.omittedTargets.isEmpty)
    }

    // MARK: - 3. NSStatusItemSpacing Presets (Isolated Storage Only)

    @Test @MainActor func spacingPresetsAndResetNeverTouchUnrelatedKeys() throws {
        let fake = FakeSpacingStorage()
        fake.values["unrelated.key"] = 123
        let controller = MenuBarSpacingController(storage: fake)
        #expect(controller.selectedPreset == .systemDefault)
        #expect(controller.isSystemDefault)
        #expect(!controller.hasPendingChanges)

        controller.apply(.compact)
        #expect(fake.values[MenuBarSpacingKeys.spacing] == 8)
        #expect(fake.values[MenuBarSpacingKeys.selectionPadding] == 6)
        #expect(controller.selectedPreset == .compact)
        #expect(controller.hasPendingChanges)

        controller.apply(.tight)
        #expect(fake.values[MenuBarSpacingKeys.spacing] == 4)
        #expect(fake.values[MenuBarSpacingKeys.selectionPadding] == 4)
        #expect(controller.selectedPreset == .tight)

        fake.values[MenuBarSpacingKeys.spacing] = 12
        fake.values[MenuBarSpacingKeys.selectionPadding] = 9
        controller.refresh()
        #expect(controller.isCustomOverride)
        #expect(controller.selectedPreset == nil)

        controller.resetToSystemDefault()
        #expect(fake.values[MenuBarSpacingKeys.spacing] == nil)
        #expect(fake.values[MenuBarSpacingKeys.selectionPadding] == nil)
        #expect(controller.isSystemDefault)
        #expect(controller.selectedPreset == .systemDefault)
        #expect(fake.values["unrelated.key"] == 123)
        #expect(Set(fake.writtenKeys).isSubset(of: MenuBarSpacingKeys.allowed))

        // Verify UserDefaultsSpacingStorage enforces the allowed-keys boundary.
        let suite = "modabar.wave3b.spacing." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(99, forKey: "unrelated.domainKey")
        let storage = UserDefaultsSpacingStorage(defaults: defaults)
        storage.set(5, forKey: "unrelated.domainKey")
        #expect(defaults.integer(forKey: "unrelated.domainKey") == 99)
        let isolated = MenuBarSpacingController(storage: storage)
        isolated.apply(.compact)
        #expect(defaults.integer(forKey: MenuBarSpacingKeys.spacing) == 8)
        #expect(defaults.integer(forKey: MenuBarSpacingKeys.selectionPadding) == 6)
        isolated.resetToSystemDefault()
        #expect(defaults.object(forKey: MenuBarSpacingKeys.spacing) == nil)
        #expect(defaults.object(forKey: MenuBarSpacingKeys.selectionPadding) == nil)
    }

    // MARK: - 4. Search Action Shortcuts

    @Test @MainActor func searchReturnActionResolvesAndDispatchesAllThreeShortcuts() {
        #expect(SearchReturnAction.resolve(keyCode: 36, modifiers: []) == .openLeftClick)
        #expect(SearchReturnAction.resolve(keyCode: 76, modifiers: []) == .openLeftClick)
        #expect(SearchReturnAction.resolve(keyCode: 36, modifiers: [.command]) == .openContextMenu)
        #expect(SearchReturnAction.resolve(keyCode: 76, modifiers: [.command]) == .openContextMenu)
        #expect(SearchReturnAction.resolve(keyCode: 36, modifiers: [.option]) == .toggleVisibility)
        #expect(SearchReturnAction.resolve(keyCode: 76, modifiers: [.option]) == .toggleVisibility)
        #expect(SearchReturnAction.resolve(keyCode: 36, modifiers: [.command, .option]) == nil)
        #expect(SearchReturnAction.resolve(keyCode: 36, modifiers: [.control]) == nil)
        #expect(SearchReturnAction.resolve(keyCode: 49, modifiers: []) == nil)

        #expect(MenuSearch.toggledSection(for: .visible) == .drawer)
        #expect(MenuSearch.toggledSection(for: .drawer) == .visible)
        #expect(MenuSearch.toggledSection(for: .hidden) == .visible)

        let search = MenuSearch()
        let entry = makeEntry("com.example/tool", section: .drawer)
        search.update([entry])
        var events: [(String, SearchReturnAction)] = []
        search.activateWithAction = { item, action in events.append((item.key, action)) }

        #expect(search.choose(.openLeftClick))
        #expect(search.choose(.openContextMenu))
        #expect(search.choose(.toggleVisibility))
        #expect(events.map(\.1) == [.openLeftClick, .openContextMenu, .toggleVisibility])
        #expect(events.allSatisfy { $0.0 == "com.example/tool" })

        search.isComposingText = { true }
        #expect(!search.choose(.openContextMenu))
        #expect(events.count == 3)
        search.isComposingText = { false }

        // Backward compatibility with plain activate callback.
        search.activateWithAction = nil
        var legacyCalled = false
        search.activate = { _ in legacyCalled = true }
        #expect(!search.choose(.openContextMenu))
        #expect(!legacyCalled)
        #expect(search.choose(.openLeftClick))
        #expect(legacyCalled)
    }

    // MARK: - 5. Dual Display-Topology Layouts

    @Test @MainActor func dualTopologyMigrationIsOneTimeAndLayoutsStayIndependent() throws {
        let builtin = Display(
            id: "builtin", name: "Built-in", builtIn: true,
            frame: CGRect(x: 0, y: 0, width: 1512, height: 982),
            visibleFrame: CGRect(x: 0, y: 0, width: 1512, height: 945),
            topInset: 37, rightArea: nil, leftArea: nil
        )
        let external = Display(
            id: "ext-1", name: "External", builtIn: false,
            frame: CGRect(x: 1512, y: 0, width: 2560, height: 1440),
            visibleFrame: CGRect(x: 1512, y: 0, width: 2560, height: 1410),
            topInset: 0, rightArea: nil, leftArea: nil
        )
        #expect(DisplayTopology.current(for: [builtin]) == .builtIn)
        #expect(DisplayTopology.current(for: [builtin, external]) == .external)
        #expect(DisplayTopology.current(for: [external]) == .external)

        let suite = "modabar.wave3b.topology." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        var legacy = IconLayout()
        legacy.order = [.visible: ["a/"], .drawer: ["b/", "c/"], .hidden: ["d/"]]
        legacy.arranged = ["a/", "b/", "c/", "d/"]
        defaults.set(try JSONEncoder().encode(legacy), forKey: PreferencesStore.Keys.legacyIconLayout)

        let prefs = PreferencesStore(defaults: defaults, screenCaptureAvailable: { false })
        #expect(prefs.migrateLegacyLayoutsIfNeeded())
        #expect(!prefs.migrateLegacyLayoutsIfNeeded())
        #expect(prefs.iconLayout(for: .builtIn) == legacy)
        #expect(prefs.iconLayout(for: .external) == legacy)

        // Mutate built-in layout independently and verify external stays untouched.
        var builtInCustom = legacy
        builtInCustom.remember(LayoutMove(key: "c/", section: .visible, before: nil))
        prefs.saveIconLayout(builtInCustom, for: .builtIn, slot: .current, mirrorLegacy: false)
        #expect(prefs.iconLayout(for: .builtIn) == builtInCustom)
        #expect(prefs.iconLayout(for: .external) == legacy)

        // Re-running migration must NOT overwrite per-topology customizations.
        #expect(!prefs.migrateLegacyLayoutsIfNeeded())
        #expect(prefs.iconLayout(for: .builtIn) == builtInCustom)

        // Organizer switches cleanly between saved layouts across relaunches.
        let organizer = MenuOrganizer(preferences: prefs, defaults: defaults, initialTopology: .builtIn)
        #expect(organizer.layout == builtInCustom)
        #expect(organizer.switchTopology(to: .external))
        #expect(organizer.layout == legacy)
        #expect(!organizer.switchTopology(to: .external))
        #expect(organizer.switchTopology(to: .builtIn))
        #expect(organizer.layout == builtInCustom)

        // Switching to a never-configured second topology preserves existing items instead of dropping them.
        let freshSuite = "modabar.wave3b.topology.fresh." + UUID().uuidString
        let freshDefaults = try #require(UserDefaults(suiteName: freshSuite))
        defer { freshDefaults.removePersistentDomain(forName: freshSuite) }
        let freshPrefs = PreferencesStore(defaults: freshDefaults, screenCaptureAvailable: { false })
        freshPrefs.saveIconLayout(legacy, for: .builtIn, slot: .current, mirrorLegacy: true)
        let freshOrg = MenuOrganizer(preferences: freshPrefs, defaults: freshDefaults, initialTopology: .builtIn)
        #expect(freshPrefs.iconLayout(for: .external) == nil)
        #expect(freshOrg.switchTopology(to: .external))
        #expect(freshOrg.layout == legacy)
        #expect(freshPrefs.iconLayout(for: .external) == legacy)
    }

    // MARK: - Blind Review Regression Tests (P0-1, P1-1..P1-4, P2-1..P2-5)

    @Test @MainActor func organizerBusyBlocksOutsideClickDismissalAndSearchConsumesUnsupportedReturn() {
        #expect(BarController.shouldDismissOnOutsideClick(pinned: false, contextMenuVisible: false, awaitingGrant: false, organizerBusy: false))
        #expect(!BarController.shouldDismissOnOutsideClick(pinned: false, contextMenuVisible: false, awaitingGrant: false, organizerBusy: true))
        #expect(!PresentationCoordinator.shouldDismissOnOutsideClick(pinned: false, contextMenuVisible: false, awaitingGrant: false, organizerBusy: true))

        // P2-3: Return/numpad Enter key events are always consumed in search mode even for unsupported modifiers.
        #expect(SearchReturnAction.shouldConsumeKeyEvent(keyCode: 36))
        #expect(SearchReturnAction.shouldConsumeKeyEvent(keyCode: 76))
        #expect(!SearchReturnAction.shouldConsumeKeyEvent(keyCode: 49))
        #expect(SearchReturnAction.resolve(keyCode: 36, modifiers: [.command, .option]) == nil)
    }

    @Test @MainActor func manualHiddenCheckGuardsStateAndDefersCompletionUntilDone() async throws {
        #expect(BarController.shouldApplyManualHiddenResult(cancelled: false, generationMatches: true, hasFullAccess: true, stripShowingAll: true, stripFolded: false))
        #expect(!BarController.shouldApplyManualHiddenResult(cancelled: true, generationMatches: true, hasFullAccess: true, stripShowingAll: true, stripFolded: false))
        #expect(!BarController.shouldApplyManualHiddenResult(cancelled: false, generationMatches: false, hasFullAccess: true, stripShowingAll: true, stripFolded: false))
        #expect(!BarController.shouldApplyManualHiddenResult(cancelled: false, generationMatches: true, hasFullAccess: false, stripShowingAll: true, stripFolded: false))
        #expect(!BarController.shouldApplyManualHiddenResult(cancelled: false, generationMatches: true, hasFullAccess: true, stripShowingAll: false, stripFolded: false))
        #expect(!BarController.shouldApplyManualHiddenResult(cancelled: false, generationMatches: true, hasFullAccess: true, stripShowingAll: true, stripFolded: true))

        let suite = "modabar.wave3b.manualhidden." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        var layout = IconLayout()
        layout.order = [.drawer: ["a/"], .hidden: []]
        defaults.set(try JSONEncoder().encode(layout), forKey: PreferencesStore.Keys.legacyIconLayout)

        let prefs = PreferencesStore(defaults: defaults, screenCaptureAvailable: { false })
        let bar = BarController(preferences: prefs, accessProvider: { .full })
        let context = BarController.ManualHiddenContext(hidden: 200, region: CGRect(x: 0, y: 0, width: 1440, height: 30))

        final class Gate {
            var continuation: CheckedContinuation<Bool?, Never>?
        }
        var events: [String] = []
        let gate = Gate()
        bar.runManualHiddenCheck(
            context: context,
            probe: { _, _ in
                await withCheckedContinuation { continuation in
                    Task { @MainActor in
                        gate.continuation = continuation
                    }
                }
            },
            stripShowingAll: { true },
            stripFolded: { false },
            completion: { events.append("folded") }
        )
        let started = await InteractionEngine.waitUntilOnMain(timeout: .seconds(1), pollInterval: .milliseconds(5)) {
            gate.continuation != nil
        }
        #expect(started)
        #expect(events.isEmpty)
        gate.continuation?.resume(returning: true)
        let finished = await InteractionEngine.waitUntilOnMain(timeout: .seconds(1), pollInterval: .milliseconds(5)) {
            events == ["folded"]
        }
        #expect(finished)
        #expect(defaults.bool(forKey: "manualHidden.v1"))

        // If strip already folded before result arrives, noteManualHidden must NOT be overwritten.
        defaults.set(false, forKey: "manualHidden.v1")
        var completed = false
        bar.runManualHiddenCheck(
            context: context,
            probe: { _, _ in true },
            stripShowingAll: { false },
            stripFolded: { true },
            completion: { completed = true }
        )
        let guardDone = await InteractionEngine.waitUntilOnMain(timeout: .seconds(1), pollInterval: .milliseconds(5)) {
            completed
        }
        #expect(guardDone)
        #expect(!defaults.bool(forKey: "manualHidden.v1"))
    }

    @Test @MainActor func systemOverflowCancelsStaleRestoreBeforeReveal() async {
        final class State {
            var expanded = false
            var toggleCount = 0
            var probeCount = 0
            var firstRestoreGate: CheckedContinuation<Bool?, Never>?
        }
        let state = State()
        let region = CGRect(x: 0, y: 0, width: 1440, height: 30)
        let overflow = SystemOverflow(
            accessProvider: { .full },
            isExpandedProbe: { _ in
                let shouldBlock = await MainActor.run {
                    state.probeCount += 1
                    return state.probeCount == 3
                }
                if shouldBlock {
                    return await withCheckedContinuation { continuation in
                        Task { @MainActor in
                            state.firstRestoreGate = continuation
                        }
                    }
                }
                return await MainActor.run { state.expanded }
            },
            toggleControl: { _ in
                await MainActor.run {
                    state.toggleCount += 1
                    state.expanded.toggle()
                    return true
                }
            },
            settleDelay: .milliseconds(5)
        )

        #expect(await overflow.reveal(in: region))
        #expect(state.expanded)
        #expect(state.toggleCount == 1)

        // Start a restore and block its probe, then call reveal again: stale restore must cancel without toggling closed.
        overflow.restore()
        #expect(overflow.hasPendingRestoreForTesting)
        let probeBlocked = await InteractionEngine.waitUntilOnMain(timeout: .seconds(1), pollInterval: .milliseconds(5)) {
            state.firstRestoreGate != nil
        }
        #expect(probeBlocked)

        let revealTask = Task { @MainActor in
            await overflow.reveal(in: region)
        }
        try? await Task.sleep(for: .milliseconds(20))
        state.firstRestoreGate?.resume(returning: true)
        let reopened = await revealTask.value
        #expect(reopened)
        #expect(state.expanded)
        #expect(state.toggleCount == 1)
        #expect(!overflow.hasPendingRestoreForTesting)
    }

    @Test @MainActor func ephemeralSystemOverflowStillCollapsesAfterDeallocation() async {
        final class State {
            var expanded = false
            var toggleCount = 0
            var probeCount = 0
        }
        let state = State()
        let region = CGRect(x: 0, y: 0, width: 1440, height: 30)
        weak var weakOverflow: SystemOverflow?

        func runEphemeral() async -> Bool {
            let overflow = SystemOverflow(
                accessProvider: { .full },
                isExpandedProbe: { _ in
                    await MainActor.run {
                        state.probeCount += 1
                        return state.expanded
                    }
                },
                toggleControl: { _ in
                    await MainActor.run {
                        state.toggleCount += 1
                        state.expanded.toggle()
                        return true
                    }
                },
                settleDelay: .milliseconds(5)
            )
            weakOverflow = overflow
            defer { overflow.restore() }
            return await overflow.reveal(in: region)
        }

        let revealed = await runEphemeral()
        #expect(revealed)
        #expect(weakOverflow == nil)
        #expect(state.expanded)
        #expect(state.toggleCount == 1)

        let collapsed = await InteractionEngine.waitUntilOnMain(timeout: .seconds(1), pollInterval: .milliseconds(5)) {
            !state.expanded && state.toggleCount == 2
        }
        #expect(collapsed)
        #expect(state.probeCount >= 3)
    }

    @Test @MainActor func transitionWithHoverTargetRestartsHoverTimer() throws {
        let suite = "modabar.wave3b.hovertransition." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let prefs = PreferencesStore(defaults: defaults, screenCaptureAvailable: { false })
        prefs.hover = true
        prefs.leaveDelay = 400
        let bar = BarController(preferences: prefs, accessProvider: { .full })
        defer { bar.transitionForTesting(to: .folded, hover: nil) }

        let display = Display(
            id: "d1", name: "D1", builtIn: true,
            frame: CGRect(x: 0, y: 0, width: 1440, height: 900),
            visibleFrame: CGRect(x: 0, y: 0, width: 1440, height: 876),
            topInset: 24, rightArea: nil, leftArea: nil
        )
        let target = HoverTarget(displayID: "d1", zone: .arrow, region: CGRect(x: 1000, y: 876, width: 32, height: 24))

        bar.transitionForTesting(to: .drawer(display), hover: target)
        #expect(bar.hasActiveHoverTimerForTesting)

        prefs.leaveDelay = 0
        bar.transitionForTesting(to: .drawer(display), hover: target)
        #expect(!bar.hasActiveHoverTimerForTesting)

        prefs.leaveDelay = 400
        bar.transitionForTesting(to: .drawer(display), hover: nil)
        #expect(!bar.hasActiveHoverTimerForTesting)
    }

    @Test @MainActor func topologySwitchQueuesUnarrangedDiffKeysAndSettingsRestoreAction() throws {
        let suite = "modabar.wave3b.p14." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        var builtIn = IconLayout()
        builtIn.order = [.visible: ["a/"], .drawer: ["b/"]]
        builtIn.arranged = [] // unarranged keys must still be reconciled on topology switch
        var external = IconLayout()
        external.order = [.visible: ["b/"], .drawer: ["a/"]]
        external.arranged = []

        let prefs = PreferencesStore(defaults: defaults, screenCaptureAvailable: { false })
        prefs.saveIconLayout(builtIn, for: .builtIn, slot: .current)
        prefs.saveIconLayout(external, for: .external, slot: .current)

        let organizer = MenuOrganizer(preferences: prefs, defaults: defaults, initialTopology: .builtIn)
        #expect(!organizer.needsTopologyRestore)
        #expect(organizer.switchTopology(to: .external))
        #expect(organizer.pendingTopologyRestoreKeys.contains("a/"))
        #expect(organizer.pendingTopologyRestoreKeys.contains("b/"))

        let entries = [
            makeEntry("a/", section: .visible, x: 200),
            makeEntry("b/", section: .drawer, x: 100),
        ]
        #expect(!RestoreDecision.needsRestore(entries, knownEntries: entries, layout: external, owners: nil))
        #expect(RestoreDecision.needsRestore(entries, knownEntries: entries, layout: external, owners: nil, forcedKeys: organizer.pendingTopologyRestoreKeys))

        #expect(BarController.displayRecoveryAction(
            canRefreshInSettings: true, organizerConfigured: true, hasRestorableKeys: true,
            topologyChanged: true, menuOpen: false, pressedMouseButtons: 0
        ) == .restoreForSettings(forceExpand: true))
        #expect(BarController.displayRecoveryAction(
            canRefreshInSettings: true, organizerConfigured: true, hasRestorableKeys: false,
            topologyChanged: false, menuOpen: false, pressedMouseButtons: 0
        ) == .refreshOrganizer)
        #expect(BarController.displayRecoveryAction(
            canRefreshInSettings: false, organizerConfigured: true, hasRestorableKeys: true,
            topologyChanged: true, menuOpen: false, pressedMouseButtons: 0
        ) == .restoreBar(forceExpand: true))
    }

    @Test @MainActor func relaunchGuardAndPartialOmittedUndoAndMigrationShortCircuit() throws {
        // P2-1
        struct DummyError: Error {}
        #expect(BarController.shouldTerminateAfterRelaunch(launched: true, error: nil))
        #expect(!BarController.shouldTerminateAfterRelaunch(launched: false, error: nil))
        #expect(!BarController.shouldTerminateAfterRelaunch(launched: true, error: DummyError()))
        #expect(!BarController.shouldTerminateAfterRelaunch(launched: false, error: DummyError()))

        // P2-5a: partial undo restores previous omittedTargets map without dropping unrelated keys or leaking reverted ones.
        let suite = "modabar.wave3b.p25." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let bundles = Array(Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier))
            .subtracting(["com.apple.MenuBarAgent", "com.apple.controlcenter"])).sorted().prefix(2).map { $0 + "/" }
        try #require(bundles.count >= 1)
        let omittedKey = bundles[0]
        var layout = IconLayout()
        layout.order = [.drawer: [omittedKey, "t/live"], .visible: ["t/one", "t/two"]]
        defaults.set(try JSONEncoder().encode(layout), forKey: PreferencesStore.Keys.legacyIconLayout)

        let organizer = MenuOrganizer(
            preferences: PreferencesStore(defaults: defaults, screenCaptureAvailable: { false }),
            defaults: defaults,
            batchSyncDelay: .seconds(10),
            initialTopology: .builtIn,
            unseenOmittedProvider: { _, _, _ in [] }
        )
        organizer.repository.update(entries: [
            makeEntry("", canMove: false, isOverflow: true),
            makeEntry("t/live", section: .drawer, x: 80),
            makeEntry("t/one", section: .visible, x: 180),
            makeEntry("t/two", section: .visible, x: 220),
        ])
        organizer.enqueueMove(LayoutMove(key: "t/one", section: .drawer, before: omittedKey))
        #expect(organizer.omittedTargets == ["t/one": omittedKey])
        organizer.enqueueMove(LayoutMove(key: "t/two", section: .drawer, before: "t/live"))
        #expect(organizer.omittedTargets == ["t/one": omittedKey])
        organizer.enqueueMove(LayoutMove(key: "t/one", section: .visible, before: nil))
        #expect(organizer.omittedTargets.isEmpty)
        organizer.undo()
        #expect(organizer.omittedTargets == ["t/one": omittedKey])
        organizer.undo()
        #expect(organizer.omittedTargets == ["t/one": omittedKey])
        organizer.undo()
        #expect(organizer.omittedTargets.isEmpty)

        // P2-5b: once migrated flag is set, migrateLegacyLayoutsIfNeeded short-circuits without decoding/modifying legacy keys.
        let migSuite = "modabar.wave3b.migshort." + UUID().uuidString
        let migDefaults = try #require(UserDefaults(suiteName: migSuite))
        defer { migDefaults.removePersistentDomain(forName: migSuite) }
        var dirty = IconLayout()
        dirty.order = [.drawer: ["com.apple.MenuBarAgent/menu-bar-overflow-indicator", "t/a"]]
        let dirtyData = try JSONEncoder().encode(dirty)
        migDefaults.set(true, forKey: PreferencesStore.Keys.topologyLayoutsMigrated)
        migDefaults.set(dirtyData, forKey: PreferencesStore.Keys.legacyIconLayout)
        let migPrefs = PreferencesStore(defaults: migDefaults, screenCaptureAvailable: { false })
        #expect(!migPrefs.migrateLegacyLayoutsIfNeeded())
        #expect(migDefaults.data(forKey: PreferencesStore.Keys.legacyIconLayout) == dirtyData)
    }
}
