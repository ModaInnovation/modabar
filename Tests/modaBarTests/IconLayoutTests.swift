import AppKit
import Testing
@testable import modaBar

struct IconLayoutTests {
    private func item(_ key: String, x: CGFloat, section: MenuSection) -> MenuEntry {
        MenuEntry(pid: getpid(), name: key, systemSymbol: "app", frame: CGRect(x: x, y: 0, width: 28, height: 24),
                  element: AXUIElementCreateApplication(getpid()), isOverflow: false, inDrawer: section != .visible,
                  key: key, alwaysHidden: section == .hidden, canMove: true)
    }

    @Test func initialLayoutAndNewItemDefaults() {
        let initial = [item("temperature", x: 40, section: .hidden), item("cpu", x: 80, section: .drawer),
                       item("network", x: 150, section: .visible)]
        var layout = IconLayout()
        layout.merge(initial, applyDefault: false)
        #expect(layout.keys(in: .hidden) == ["temperature"])
        let incoming = item("new", x: 190, section: .visible)
        layout.merge(initial + [incoming], applyDefault: true)
        #expect(layout.keys(in: .drawer) == ["cpu", "new"])
        #expect(layout.keys(in: .visible) == ["network"])
        #expect(!LayoutMove(key: "new", section: .drawer, before: nil).matches(initial + [incoming]))
        var duplicates = [incoming, incoming, initial[1]]
        MenuReader.markAmbiguous(&duplicates)
        #expect(duplicates.map(\.canMove) == [false, false, true])
    }

    @Test @MainActor func searchIncludesHiddenAndCountsThreeHeadings() {
        let search = MenuSearch()
        let icons = [item("disk", x: 30, section: .hidden), item("cpu", x: 80, section: .drawer),
                     item("memory", x: 150, section: .visible)]
        search.update(icons)
        #expect(search.choices.map(\.entry.section) == [.drawer, .visible, .hidden])
        let height = search.panelHeight
        search.query = "disk"
        #expect(search.filtered.first?.entry.alwaysHidden == true)
        let removedRowsAndHeaders: CGFloat = 2 * (40 + 26)
        #expect(height - search.panelHeight == removedRowsAndHeaders)
    }

    @Test func statModulesDoNotFollowChangingReadings() {
        let samples: [StatModule: [String]] = [
            .cpu: ["CPU 12%", "CPU 89%"], .sensors: ["CPU 60°", "CPU 42°C"],
            .battery: ["Battery: 80%, Not Charging. Magic Trackpad: 100%.", "电池 67%"],
            .combined: ["Combined", "综合"], .memory: ["Memory Pressure 48%", "内存压力 35%"],
            .disks: ["Macintosh HD. 231.3 GB available", "磁盘 120 GB 可用"],
            .network: ["Upload 12 KB/s, Download 98 KB/s", "上传 1 MB/s，下载 0 KB/s"],
            .weather: ["Currently 19° and 小雨. High of 20°. Low of 14°.", "天气 31°C"]
        ]
        for (module, titles) in samples {
            for title in titles { #expect(StatModule.identify(identifier: "", title: title) == module) }
        }
        #expect(StatModule.identify(identifier: "com.bjango.istatmenus.network", title: "") == .network)
        #expect(StatModule.identify(identifier: "", title: "") == nil)
    }

    private var overflowControl: MenuEntry {
        MenuEntry(pid: getpid(), name: "", systemSymbol: nil, frame: CGRect(x: 60, y: 0, width: 18, height: 24),
                  element: AXUIElementCreateApplication(getpid()), isOverflow: true, inDrawer: true)
    }

    @Test func overflowMustRevealActiveHiddenItemsBeforeReordering() {
        var layout = IconLayout()
        layout.order = [.hidden: ["live/hidden", "quit/hidden"]]
        var control = overflowControl
        let visible = item("app/icon", x: 120, section: .visible)
        var hidden = item("live/hidden", x: 20, section: .hidden)
        func allows(_ items: [MenuEntry]) -> Bool {
            MenuOrganizer.canReorderOverflow([control, visible] + items, layout: layout, running: ["live": getpid()])
        }
        #expect(!allows([hidden]))
        control.overflowExpanded = true
        #expect(!allows([]))
        #expect(!allows([item("live/hidden", x: 180, section: .visible)]))
        #expect(allows([hidden]))
        hidden.obscured = true
        #expect(!allows([hidden]))
    }

    @Test func drawerMovesDoNotNeedTheHiddenDividerInOverflow() {
        let bar = CGRect(x: 0, y: 0, width: 400, height: 24)
        let geometry = MenuGeometry(region: bar, safeRegion: bar, divider: CGRect(x: 100, y: 0, width: 5, height: 24),
                                    hidden: nil, anchor: CGRect(x: 120, y: 0, width: 16, height: 24))
        let items = [overflowControl, item("a", x: 10, section: .drawer), item("b", x: 200, section: .visible)]
        // 次序只保存在布局里，系统栏一律放到分隔线左侧。
        #expect(geometry.destination(for: LayoutMove(key: "b", section: .drawer, before: "a"), items: items)?.x == 98)
        #expect(geometry.destination(for: LayoutMove(key: "a", section: .visible, before: nil), items: items)?.x == 226)
        #expect(geometry.destination(for: LayoutMove(key: "b", section: .hidden, before: nil), items: items) == nil)
        // 外接屏上被略掉的分隔线会报告最右端的坐标。
        #expect(MenuGeometry.hiddenDivider(CGRect(x: 380, y: 0, width: 20, height: 24), leftOf: geometry.divider) == nil)
        #expect(MenuGeometry.hiddenDivider(CGRect(x: 40, y: 0, width: 9, height: 24), leftOf: geometry.divider)?.minX == 40)
        // 没有溢出时仍按相邻图标定位。
        #expect(geometry.destination(for: LayoutMove(key: "b", section: .drawer, before: "a"), items: Array(items.dropFirst()))?.x == 1)
    }

    @Test func destinationClampsVisibleAndDrawerMovesOutOfStripGap() {
        let bar = CGRect(x: 0, y: 0, width: 500, height: 24)
        let geometry = MenuGeometry(
            region: bar,
            safeRegion: bar,
            divider: CGRect(x: 100, y: 0, width: 5, height: 24),
            hidden: nil,
            anchor: CGRect(x: 120, y: 0, width: 16, height: 24)
        )
        let items = [
            item("d1", x: 60, section: .drawer),
            item("d2", x: 103, section: .drawer),
            item("v1", x: 138, section: .visible),
            item("v2", x: 180, section: .visible),
        ]
        // Moving v2 left before v1 (target.minX - 12 = 126 < anchor.maxX = 136) must clamp to anchor.maxX + 2.
        #expect(geometry.destination(for: LayoutMove(key: "v2", section: .visible, before: "v1"), items: items)?.x == 138)
        // Moving to empty .visible section clamps right of anchor.maxX.
        let drawerOnly = [item("d1", x: 60, section: .drawer)]
        #expect(geometry.destination(for: LayoutMove(key: "d1", section: .visible, before: nil), items: drawerOnly)?.x == 138)
        // Moving into .drawer never exceeds divider.minX - 2 (leftward 103 - 12 = 91 stays 91; rightward 103 + 2 = 105 clamps to 98).
        #expect(geometry.destination(for: LayoutMove(key: "v1", section: .drawer, before: "d2"), items: items)?.x == 91)
        #expect(geometry.destination(for: LayoutMove(key: "d1", section: .drawer, before: "d2"), items: items)?.x == 98)
        #expect(geometry.destination(for: LayoutMove(key: "v1", section: .drawer, before: nil), items: items)?.x == 98)
    }

    @Test func drawerOrderIsNotComparedWithTheSystemBarInOverflow() {
        let items = [item("a", x: 10, section: .drawer), item("b", x: 40, section: .drawer), item("c", x: 200, section: .visible)]
        let move = LayoutMove(key: "b", section: .drawer, before: "a")
        #expect(!move.matches(items))
        #expect(!move.matches([overflowControl] + items))
        var expanded = overflowControl
        expanded.overflowExpanded = true
        #expect(move.matches([expanded] + items))
        var covered = items
        covered[1].obscured = true
        #expect(!move.matches([expanded] + covered))
        #expect(!LayoutMove(key: "c", section: .drawer, before: nil).matches([overflowControl] + items))
        #expect(!LayoutMove(key: "a", section: .visible, before: "c").matches([overflowControl] + items))
    }

    @Test func aMissingNeighborCannotProveThatAnIconIsLast() {
        let a = item("a", x: 100, section: .visible), b = item("b", x: 140, section: .visible)
        let end = LayoutMove(key: "a", section: .visible, before: nil)
        var draft = LayoutBatchQueue()
        draft.syncBaseline([a, b])
        draft.enqueue(end)
        let complete = draft.rebaseBaseline([a])
        #expect(!complete)
        #expect(draft.pendingDiffMoves() == [end])
        #expect(draft.missingApp(in: [a]) == b.shortName)
    }

    @Test func aDrawerReorderInOverflowSurvivesThePreviousCrossSectionMove() {
        let a = item("a", x: 100, section: .drawer), b = item("b", x: 140, section: .drawer)
        let x = item("x", x: 200, section: .visible)
        var expanded = overflowControl
        expanded.overflowExpanded = true
        var draft = LayoutBatchQueue()
        draft.syncBaseline([expanded, a, b, x])
        let reorder = LayoutMove(key: "b", section: .drawer, before: "a")
        draft.enqueue(LayoutMove(key: "x", section: .drawer, before: nil))
        draft.enqueue(reorder)
        let complete = draft.rebaseBaseline([expanded, a, b, item("x", x: 180, section: .drawer)])
        #expect(complete)
        #expect(draft.pendingDiffMoves() == [reorder])
        #expect(draft.optimisticEntries.filter(\.canMove).map(\.key) == ["b", "a", "x"])
    }

    @MainActor private func organizer(_ entries: [MenuEntry], defaults: UserDefaults,
                                      access: @escaping () -> MenuAccess = { .full }) -> MenuOrganizer {
        let prefs = PreferencesStore(defaults: defaults, screenCaptureAvailable: { false })
        prefs.iconStyle = .application
        var layout = IconLayout()
        layout.adopt(entries)
        prefs.saveIconLayout(layout, for: .external, slot: .current)
        prefs.saveIconLayout(layout, for: .external, slot: .checkpoint)
        let editor = MenuOrganizer(preferences: prefs, defaults: defaults, initialTopology: .external,
                                   unseenOmittedProvider: { _, _, _ in [] }, accessProvider: access,
                                   runningBundlePIDsProvider: { [:] })
        editor.repository.update(entries: entries)
        return editor
    }

    @Test @MainActor func aLostItemKeepsOnlyTheUnconfirmedMoveAndTheLastCheckpoint() async throws {
        let a = item("a", x: 100, section: .drawer)
        let x = item("x", x: 200, section: .visible), y = item("y", x: 240, section: .visible)
        let movedX = item("x", x: 140, section: .drawer), movedY = item("y", x: 60, section: .drawer)
        let putX = LayoutMove(key: "x", section: .drawer, before: nil)
        let putY = LayoutMove(key: "y", section: .drawer, before: "a")
        for missingFirst in [true, false] {
            let suite = "modabar.batch." + UUID().uuidString
            let defaults = try #require(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }
            let editor = organizer([a, x, y], defaults: defaults)
            let checkpoint = editor.checkpoint
            editor.enqueueMove(putY)
            editor.enqueueMove(putX)
            var attempted = [LayoutMove]()
            await editor.commitBatch(from: [a, x, y]) { move in
                attempted.append(move)
                if move == putX { return missingFirst ? [a, movedX] : [a, movedX, y] }
                return [movedY, a]
            }
            let missing = missingFirst ? putY : putX
            #expect(attempted == (missingFirst ? [putX] : [putX, putY]))
            #expect(editor.batchQueue.pendingDiffMoves() == [missing])
            guard case .failed(_, 1, let app) = editor.syncState else {
                Issue.record("漏读后必须保留重试入口")
                continue
            }
            #expect(app == missing.key)
            #expect(editor.checkpoint == checkpoint)
            #expect(editor.preferences.iconLayout(for: .external, slot: .checkpoint) == checkpoint)
            let pendingLayout = editor.preferences.iconLayout(for: .external)
            #expect(pendingLayout?.keys(in: .drawer) == (missingFirst ? ["a", "x"] : ["y", "a", "x"]))
            if missingFirst {
                editor.undo()
                #expect(editor.batchQueue.pendingCount == 0)
                #expect(editor.editorItems.first { $0.key == "x" }?.section == .drawer)
            } else {
                await editor.commitBatch(from: [movedY, a, movedX]) { _ in
                    Issue.record("完整回读已确认位置，不应重放手势")
                    return nil
                }
                #expect(editor.syncState == .idle)
                #expect(editor.checkpoint?.keys(in: .drawer) == ["y", "a", "x"])
            }
        }
    }

    @Test @MainActor func aLaterReorderCannotHideTheLossOfAnEarlierEndPosition() async throws {
        let suite = "modabar.batch." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        func row(_ keys: [String]) -> [MenuEntry] {
            keys.enumerated().map { item($1, x: CGFloat(100 + $0 * 40), section: .visible) }
        }
        let initial = row(["a", "b", "c", "d"])
        let editor = organizer(initial, defaults: defaults)
        let end = LayoutMove(key: "c", section: .visible, before: nil)
        let beforeB = LayoutMove(key: "d", section: .visible, before: "b")
        editor.enqueueMove(end)
        editor.enqueueMove(beforeB)
        let displaced = row(["c", "a", "d", "b"])
        await editor.commitBatch(from: initial) { move in
            move == end ? row(["a", "b", "d", "c"]) : displaced
        }
        #expect(editor.batchQueue.pendingDiffMoves() == [end])
        #expect(editor.diagnosticSyncState == "failed(1)")
        #expect(editor.checkpoint?.keys(in: .visible) == ["a", "b", "c", "d"])
        var retried = [LayoutMove]()
        await editor.commitBatch(from: displaced) { move in
            retried.append(move)
            return row(["a", "d", "b", "c"])
        }
        #expect(retried == [end])
        #expect(editor.syncState == .idle)
        #expect(editor.checkpoint?.keys(in: .visible) == ["a", "d", "b", "c"])
    }

    @Test @MainActor func batchSavesPreviewOrderInOverflowAndRejectsObscuredResults() async throws {
        let a = item("a", x: 100, section: .drawer), b = item("b", x: 140, section: .drawer)
        let x = item("x", x: 240, section: .visible)
        var control = overflowControl
        control.overflowExpanded = true
        let initial = [control, a, b, x]
        for covered in [true, false] {
            let suite = "modabar.batch." + UUID().uuidString
            let defaults = try #require(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }
            let editor = organizer(initial, defaults: defaults)
            let original = editor.layout
            editor.enqueueMove(LayoutMove(key: "x", section: .drawer, before: nil))
            editor.enqueueMove(LayoutMove(key: "b", section: .drawer, before: "a"))
            #expect(editor.editorItems.map(\.key) == ["b", "a", "x"])
            var attempted = [String]()
            await editor.commitBatch(from: initial) { move in
                attempted.append(move.key)
                var moved = item("x", x: 180, section: .drawer)
                moved.obscured = covered
                return [covered ? overflowControl : control, a, b, moved]
            }
            #expect(attempted == ["x"])
            #expect(editor.checkpoint == original)
            if covered {
                #expect(editor.layout == original)
                #expect(editor.batchQueue.pendingCount == 2)
            } else {
                #expect(editor.syncState == .idle)
                #expect(editor.layout.keys(in: .drawer) == ["b", "a", "x"])
                #expect(editor.displayItems.map(\.key) == ["b", "a", "x"])
            }
        }
    }

    @Test @MainActor func staleScanCannotWriteAfterSwitchingDisplaysOrLosingAccess() async throws {
        let x = item("x", x: 240, section: .visible)
        for changeDisplay in [true, false] {
            let suite = "modabar.batch." + UUID().uuidString
            let defaults = try #require(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }
            var access = MenuAccess.full
            let editor = organizer([x], defaults: defaults, access: { access })
            let context = editor.scanContext
            let previous = editor.layout
            let other = IconLayout(order: [.drawer: ["local"]])
            editor.preferences.saveIconLayout(other, for: .builtIn, slot: .current)
            editor.onAccessRevoked = { [weak editor] in editor?.clearOnAccessRevoked() }
            editor.enqueueMove(LayoutMove(key: "x", section: .drawer, before: nil))
            await editor.commitBatch(from: [x]) { _ in
                await Task.yield()
                if changeDisplay {
                    editor.switchTopology(to: .builtIn)
                } else {
                    access = .basic
                }
                return [item("x", x: 140, section: .drawer)]
            }
            #expect(!editor.isCurrent(context))
            #expect(editor.preferences.iconLayout(for: .external) == previous)
            #expect(editor.preferences.iconLayout(for: .builtIn) == other)
            #expect(editor.syncState == .idle)
        }
    }

    @Test func iconMissingFromOneSnapshotDoesNotQueueAnExtraDrag() {
        let a = item("a", x: 100, section: .visible), b = item("b", x: 140, section: .visible), c = item("c", x: 180, section: .visible)
        var queue = LayoutBatchQueue()
        queue.syncBaseline([a, b, c])
        queue.rebaseBaseline([b, c])
        queue.rebaseBaseline([a, b, c])
        #expect(queue.optimisticEntries.map(\.key) == ["a", "b", "c"])
        #expect(queue.pendingDiffMoves().isEmpty)
    }

    @Test func draftSettlesMovingTargetsFirstWithoutDraggingUntouchedItems() {
        let a = item("a", x: 100, section: .drawer), b = item("b", x: 140, section: .drawer)
        let m = item("m", x: 240, section: .visible), r = item("r", x: 280, section: .visible)
        var queue = LayoutBatchQueue()
        queue.syncBaseline([a, b, m, r])
        let first = LayoutMove(key: "b", section: .drawer, before: "a")
        let second = LayoutMove(key: "m", section: .drawer, before: "b")
        queue.enqueue(first)
        queue.enqueue(second)
        #expect(queue.pendingDiffMoves() == [first, second])
        let missingSource = queue.rebaseBaseline([a, b, r])
        let missingTarget = queue.rebaseBaseline([a, m, r])
        #expect(!missingSource && !missingTarget)
        #expect(queue.missingApp(in: [a, b, r]) == m.shortName)
        #expect(queue.missingApp(in: [b, m, r]) == a.shortName)
        #expect(queue.missingApp(in: [overflowControl, a, b, r]) == nil)
        #expect(queue.missingApp(in: [a, b, m, r]) == nil)
        #expect(queue.pendingDiffMoves() == [first, second])
        let fresh = item("new", x: 10, section: .hidden)
        let resumed = queue.rebaseBaseline([fresh, b, a, m, r])
        #expect(resumed)
        #expect(queue.pendingDiffMoves() == [second])
        #expect(queue.optimisticEntries.map(\.key) == ["new", "m", "b", "a", "r"])
        queue.undoLast()
        #expect(!queue.isDirty)
        #expect(queue.optimisticEntries.map(\.key) == ["new", "b", "a", "m", "r"])
    }

    @Test func undoAfterPartialApplyKeepsRemainingOmittedTargets() {
        let a = item("a", x: 140, section: .drawer), m = item("m", x: 200, section: .visible)
        let r = item("r", x: 260, section: .visible), t = item("t", x: 300, section: .visible)
        var queue = LayoutBatchQueue()
        queue.syncBaseline([a, m, r, t])
        queue.enqueue(LayoutMove(key: "m", section: .drawer, before: nil))
        queue.enqueue(LayoutMove(key: "r", section: .drawer, before: "m"), beforeOmitted: "first")
        queue.enqueue(LayoutMove(key: "t", section: .drawer, before: "r"), beforeOmitted: "second")
        let resumed = queue.rebaseBaseline([a, item("m", x: 180, section: .drawer), r, t])
        #expect(resumed)
        #expect(queue.pendingCount == 2)
        queue.undoLast()
        #expect(queue.omittedTargets == ["r": "first"])
        queue.undoLast()
        #expect(queue.omittedTargets.isEmpty && !queue.isDirty)
    }

    @Test @MainActor func movingBeforeAnOmittedIconKeepsTheRequestedPosition() throws {
        let suite = "modabar.omitted." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let bundles = Array(Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier))
            .subtracting(["com.apple.MenuBarAgent", "com.apple.controlcenter"])).sorted().prefix(2).map { $0 + "/" }
        try #require(bundles.count == 2)
        var layout = IconLayout()
        layout.order = [.drawer: bundles + ["t/live"], .visible: ["t/new"]]
        defaults.set(try JSONEncoder().encode(layout), forKey: "iconLayout.v1")
        let organizer = MenuOrganizer(preferences: PreferencesStore(defaults: defaults, screenCaptureAvailable: { false }),
                                      defaults: defaults,
                                      unseenOmittedProvider: { _, _, _ in [] })
        organizer.repository.update(entries: [overflowControl, item("t/live", x: 80, section: .drawer), item("t/new", x: 200, section: .visible)])
        #expect(organizer.displayItems.map(\.key) == bundles + ["t/live", "t/new"])

        organizer.enqueueMove(LayoutMove(key: "t/new", section: .drawer, before: bundles[1]))
        #expect(organizer.syncState == .pending(count: 1))
        #expect(organizer.editorItems.map(\.key) == [bundles[0], "t/new", bundles[1], "t/live"])
        #expect(organizer.displayItems.map(\.key) == bundles + ["t/live", "t/new"])
        organizer.undo()
        #expect(organizer.displayItems.map(\.key) == bundles + ["t/live", "t/new"])
    }

    @Test func stripBoundariesAreOrdered() {
        #expect(MenuSection.location(x: 10, divider: 70, hidden: 30) == .hidden)
        #expect(MenuSection.location(x: 40, divider: 70, hidden: 30) == .drawer)
        #expect(MenuSection.location(x: 99, divider: 70, hidden: 30) == .visible)
        #expect(MenuSection.location(x: 10, divider: 70, hidden: nil) == .drawer)
    }

    @Test func sameCoordinateDoesNotMergeModulesOrExposeHiddenItems() throws {
        let original = [item("weather", x: 30, section: .hidden), item("cpu", x: 80, section: .drawer),
                        item("memory", x: 110, section: .drawer), item("network", x: 150, section: .visible)]
        var layout = IconLayout()
        layout.merge(original, applyDefault: false)
        var stacked = [MenuEntry]()
        for key in ["network", "memory", "weather", "cpu"] {
            var entry = item(key, x: 384, section: .drawer)
            entry.obscured = true
            stacked.append(entry)
        }
        let resolved = layout.resolved(stacked)
        #expect(resolved.filter { $0.section == .drawer }.map(\.key) == ["cpu", "memory"])
        #expect(resolved.filter { $0.section == .hidden }.map(\.key) == ["weather"])
        #expect(resolved.filter { $0.section == .visible }.map(\.key) == ["network"])
        #expect(resolved.filter(\.showsInDrawer).map(\.key) == ["network", "cpu", "memory"])
        #expect(original.filter(\.showsInDrawer).map(\.key) == ["cpu", "memory"])
        let cpu = try #require(resolved.first { $0.key == "cpu" })
        #expect(!cpu.containsTarget(at: CGPoint(x: 394, y: 12)))
        #expect(layout.resolved(original).map(\.key) == original.map(\.key))
    }

    @Test func migratesOnlyTheSameModuleWhenOneChannelLeaves() {
        var layout = IconLayout()
        let setapp = "com.bjango.istatmenus-setapp.status/"
        let direct = "com.bjango.istatmenus.status/"
        let old = item(setapp + "network", x: 180, section: .visible)
        layout.merge([old, item(setapp + "weather", x: 30, section: .hidden)], applyDefault: false)
        layout.arranged.insert(old.key)
        var network = item(direct + "network", x: 80, section: .drawer)
        network.stat = .network
        var both = layout
        both.merge([old, network], applyDefault: true)
        #expect(both.section(of: old.key) == .visible)
        #expect(both.section(of: network.key) == .drawer)
        layout.merge([network], applyDefault: true)
        #expect(layout.keys(in: .visible) == [network.key])
        #expect(layout.arranged == [network.key])
        #expect(layout.section(of: setapp + "weather") == .hidden)
        #expect(layout.section(of: old.key) == nil)
    }

    @Test func moveAndRestoreKeepOfflineIcons() throws {
        var layout = IconLayout()
        layout.remember(LayoutMove(key:"cpu", section:.visible, before:nil))
        layout.remember(LayoutMove(key:"memory", section:.visible, before:"cpu"))
        layout.remember(LayoutMove(key:"disk", section:.visible, before:"memory"))
        let restored = try JSONDecoder().decode(IconLayout.self, from: JSONEncoder().encode(layout))
        #expect(restored.placement(of:"disk", available:["disk", "cpu"])?.before == "cpu")
        #expect(restored.keys(in:.visible) == ["disk", "memory", "cpu"])
        layout.remember(LayoutMove(key:"memory", section:.hidden, before:nil))
        #expect(layout.keys(in:.hidden) == ["memory"])
        #expect(layout.keys(in:.visible) == ["disk", "cpu"])
    }

    @Test func fillsIconsDroppedBySystemOverflowFromTheSavedLayout() {
        func entry(_ key: String, overflow: Bool = false) -> MenuEntry {
            MenuEntry(pid: getpid(), name: key, systemSymbol: nil, frame: .zero, element: AXUIElementCreateApplication(getpid()),
                      isOverflow: overflow, inDrawer: true, key: key, canMove: true)
        }
        var layout = IconLayout()
        layout.order = [.drawer: ["app.a/", "app.quit/", "com.bjango.istatmenus-setapp.status/cpu", "com.apple.MenuBarAgent/pill", "app.b/"],
                        .visible: ["app.c/"]]
        let running: [String: pid_t] = ["app.a": getpid(), "app.b": getpid(), "app.c": getpid(),
                                        "com.apple.MenuBarAgent": getpid(), "com.bjango.istatmenus-setapp.status": getpid()]
        let filled = layout.omitted(from: [entry("app.b/"), entry("", overflow: true)], running: running)
        #expect(filled.map(\.key) == ["app.a/", "com.bjango.istatmenus-setapp.status/cpu"])
        #expect(filled.allSatisfy { $0.omitted && $0.showsInDrawer })
        #expect(filled.last?.stat == .cpu)
        // 每次重新生成时标识不变，否则整理页会丢失悬停状态。
        #expect(layout.omitted(from: [entry("", overflow: true)], running: running).first?.id == filled.first?.id)
        #expect(Set(filled.map(\.id)).count == filled.count)
        // 没有溢出时，缺少的图标是应用自己关闭的。
        #expect(layout.omitted(from: [entry("app.b/")], running: running).isEmpty)
    }

    @Test func singleRowWrapsOnlyWhenItCannotFit() {
        let layout = DrawerLayout(stored: nil)
        #expect(layout.fitting(rowWidth: 800, in: 1400).columns == nil)
        #expect(layout.fitting(rowWidth: 1600, in: 1400).columns == 12)
        #expect(DrawerLayout(stored: 5).fitting(rowWidth: 1600, in: 1400).columns == 5)
    }

    @Test @MainActor func reorderingInOverflowOnlySavesOrderAndCanBeUndone() throws {
        let suite = "modabar.order." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        func entry(_ key: String, overflow: Bool = false) -> MenuEntry {
            MenuEntry(pid: getpid(), name: key, systemSymbol: nil, frame: .zero, element: AXUIElementCreateApplication(getpid()),
                      isOverflow: overflow, inDrawer: true, key: key, canMove: !overflow)
        }
        var layout = IconLayout()
        layout.order = [.drawer: ["t/a", "t/b", "t/c"]]
        defaults.set(try JSONEncoder().encode(layout), forKey: "iconLayout.v1")
        let organizer = MenuOrganizer(preferences: PreferencesStore(defaults: defaults, screenCaptureAvailable: { false }),
                                      defaults: defaults,
                                      unseenOmittedProvider: { _, _, _ in [] })
        organizer.repository.update(entries: [entry("", overflow: true), entry("t/a"), entry("t/b"), entry("t/c")])

        organizer.enqueueMove(LayoutMove(key: "t/c", section: .drawer, before: "t/a"))
        #expect(organizer.syncState == .idle)
        #expect(!organizer.batchQueue.isDirty)
        #expect(organizer.displayItems.map(\.key) == ["t/c", "t/a", "t/b"])
        let saved = try JSONDecoder().decode(IconLayout.self, from: try #require(defaults.data(forKey: "iconLayout.v1")))
        #expect(saved.keys(in: .drawer) == ["t/c", "t/a", "t/b"])

        organizer.undo()
        #expect(organizer.displayItems.map(\.key) == ["t/a", "t/b", "t/c"])
        // 换区仍需真正移动系统图标。
        organizer.enqueueMove(LayoutMove(key: "t/a", section: .visible, before: nil))
        #expect(organizer.syncState == .pending(count: 1))
    }

    @Test @MainActor func savedSystemPillsAreRemovedOnLoad() throws {
        let suite = "modabar.transient." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let agent = "com.apple.MenuBarAgent/"
        let junk = [agent + "menu-bar-overflow-indicator", agent + "live-activity-pill-x", agent + "av-module-pill-1"]
        let wifi = agent + "com.apple.menuextra.wifi"
        var layout = IconLayout()
        layout.order = [.drawer: ["t/a", junk[0], wifi, junk[1], "t/b", junk[2]], .visible: ["t/c"]]
        layout.arranged = Set(junk + ["t/a", wifi])
        let keys = ["iconLayout.v1", "previousLayout.v1", "originalLayout.v1", "confirmedLayout.v1"]
        for key in keys { defaults.set(try JSONEncoder().encode(layout), forKey: key) }

        _ = MenuOrganizer(preferences: PreferencesStore(defaults: defaults, screenCaptureAvailable: { false }), defaults: defaults)
        for key in keys {
            let saved = try JSONDecoder().decode(IconLayout.self, from: try #require(defaults.data(forKey: key)))
            #expect(saved.keys(in: .drawer) == ["t/a", wifi, "t/b"])
            #expect(saved.keys(in: .visible) == ["t/c"])
            #expect(saved.arranged == ["t/a", wifi])
        }
    }

    @Test func omittedIconsReturnToTheirSavedPositions() {
        func entry(_ key: String, overflow: Bool = false) -> MenuEntry {
            MenuEntry(pid: getpid(), name: key, systemSymbol: nil, frame: .zero, element: AXUIElementCreateApplication(getpid()),
                      isOverflow: overflow, inDrawer: true, key: key, canMove: true)
        }
        var layout = IconLayout()
        layout.order = [.drawer: ["a/", "b/", "c/", "d/"]]
        let running: [String: pid_t] = ["a": getpid(), "b": getpid(), "c": getpid(), "d": getpid()]
        #expect(layout.completed([entry("", overflow: true), entry("b/"), entry("c/")], running: running).map(\.key) == ["a/", "b/", "c/", "d/"])
    }

    private let externalLandscape = Display(
        id: "ext-1", name: "External 1", builtIn: false,
        frame: CGRect(x: 0, y: 0, width: 2560, height: 1440),
        visibleFrame: CGRect(x: 0, y: 0, width: 2502, height: 1415),
        topInset: 0, rightArea: nil, leftArea: nil
    )
    private let externalPortrait = Display(
        id: "ext-2", name: "External 2", builtIn: false,
        frame: CGRect(x: 2560, y: -560, width: 1440, height: 2560),
        visibleFrame: CGRect(x: 2560, y: -560, width: 1440, height: 2535),
        topInset: 0, rightArea: nil, leftArea: nil
    )
    private let notchedBuiltIn = Display(
        id: "builtin", name: "Built-in", builtIn: true,
        frame: CGRect(x: -1512, y: 640, width: 1512, height: 982),
        visibleFrame: CGRect(x: -1512, y: 640, width: 1512, height: 945),
        topInset: 37, rightArea: CGRect(x: -666, y: 1585, width: 666, height: 37),
        leftArea: CGRect(x: -1512, y: 1585, width: 666, height: 37)
    )

    @Test func dualDisplayGeometryProjectsCrossScreenFrames() throws {
        let screens = [externalLandscape, externalPortrait]
        let primaryTop = externalLandscape.frame.maxY // 1440
        let anchorOnLandscape = CGRect(x: 2244, y: 1415, width: 16, height: 25)
        let markerOnPortrait = CGRect(x: 3600, y: 1975, width: 5, height: 25) // offset from maxX(4000) is 397.5 -> landscape midX = 2162.5
        let hiddenOnPortrait = CGRect(x: 3500, y: 1975, width: 9, height: 25) // offset 495.5 -> landscape midX = 2064.5
        let hiddenRightOfMarker = CGRect(x: 3800, y: 1975, width: 9, height: 25)

        let geom = try #require(MenuGeometry(
            display: externalLandscape,
            primaryTop: primaryTop,
            displays: screens,
            anchorFrame: anchorOnLandscape,
            markerFrame: markerOnPortrait,
            hiddenFrame: hiddenOnPortrait,
            allowCrossDisplay: true
        ))
        #expect(geom.region == CGRect(x: 0, y: 0, width: 2560, height: 25))
        #expect(geom.divider.midX == 2162.5)
        #expect(geom.divider.minY == 0)
        #expect(geom.hidden?.midX == 2064.5)
        #expect(geom.anchor.midX == anchorOnLandscape.midX)

        // macOS 27 (allowCrossDisplay: false) must reject cross-screen markerFrame.
        #expect(MenuGeometry(
            display: externalLandscape,
            primaryTop: primaryTop,
            displays: screens,
            anchorFrame: anchorOnLandscape,
            markerFrame: markerOnPortrait,
            hiddenFrame: hiddenOnPortrait,
            allowCrossDisplay: false
        ) == nil)

        // Anchor and marker both on portrait, projected to primary landscape.
        let anchorOnPortrait = CGRect(x: 3700, y: 1975, width: 16, height: 25)
        let projectedAll = try #require(MenuGeometry(
            display: externalLandscape,
            primaryTop: primaryTop,
            displays: screens,
            anchorFrame: anchorOnPortrait,
            markerFrame: markerOnPortrait,
            hiddenFrame: hiddenRightOfMarker,
            allowCrossDisplay: true
        ))
        #expect(projectedAll.anchor.midX == 2268)
        #expect(projectedAll.divider.midX == 2162.5)
        #expect(projectedAll.hidden == nil)

        // Reject divider at or right of anchor (same-screen and cross-screen).
        let reversedMarker = CGRect(x: 2300, y: 1415, width: 5, height: 25)
        #expect(MenuGeometry(
            display: externalLandscape,
            primaryTop: primaryTop,
            displays: screens,
            anchorFrame: anchorOnLandscape,
            markerFrame: reversedMarker,
            hiddenFrame: nil,
            allowCrossDisplay: true
        ) == nil)
        let reversedCrossMarker = CGRect(x: 3900, y: 1975, width: 5, height: 25) // projects to 2457.5 > 2252
        #expect(MenuGeometry(
            display: externalLandscape,
            primaryTop: primaryTop,
            displays: screens,
            anchorFrame: anchorOnLandscape,
            markerFrame: reversedCrossMarker,
            hiddenFrame: nil,
            allowCrossDisplay: true
        ) == nil)

        // Collapsed 10000pt marker must be rejected.
        let collapsedMarker = CGRect(x: 2560, y: 1975, width: 10000, height: 25)
        #expect(MenuGeometry(
            display: externalLandscape,
            primaryTop: primaryTop,
            displays: screens,
            anchorFrame: anchorOnLandscape,
            markerFrame: collapsedMarker,
            hiddenFrame: nil,
            allowCrossDisplay: true
        ) == nil)

        // Projection onto a notched display beyond statusWidth must fail.
        let farLeftMarker = CGRect(x: 1500, y: 1415, width: 5, height: 25) // offset 1057.5 > statusWidth(666)
        #expect(MenuGeometry(
            display: notchedBuiltIn,
            primaryTop: primaryTop,
            displays: [externalLandscape, notchedBuiltIn],
            anchorFrame: anchorOnLandscape,
            markerFrame: farLeftMarker,
            hiddenFrame: nil,
            allowCrossDisplay: true
        ) == nil)

        // Projection from left of notch on a notched source display must fail; right of notch succeeds.
        let notchLeftMarker = CGRect(x: -1000, y: 1585, width: 5, height: 37) // < -666
        #expect(MenuGeometry(
            display: externalLandscape,
            primaryTop: primaryTop,
            displays: [externalLandscape, notchedBuiltIn],
            anchorFrame: anchorOnLandscape,
            markerFrame: notchLeftMarker,
            hiddenFrame: nil,
            allowCrossDisplay: true
        ) == nil)
        let notchRightMarker = CGRect(x: -500, y: 1585, width: 5, height: 37) // offset 497.5 -> 2062.5 < 2252
        let fromNotchRight = try #require(MenuGeometry(
            display: externalLandscape,
            primaryTop: primaryTop,
            displays: [externalLandscape, notchedBuiltIn],
            anchorFrame: anchorOnLandscape,
            markerFrame: notchRightMarker,
            hiddenFrame: nil,
            allowCrossDisplay: true
        ))
        #expect(fromNotchRight.divider.midX == 2062.5)
    }

    @Test @MainActor func waitForStabilizationIgnoresMissingAndCollapsedMarkers() async {
        let screens = [externalLandscape, externalPortrait]
        let anchorOnLandscape = CGRect(x: 2244, y: 1415, width: 16, height: 25)
        let collapsedMarker = CGRect(x: 2000, y: 1415, width: 10000, height: 25)
        let offscreenMarker = CGRect(x: 9000, y: 9000, width: 5, height: 25)
        let validMarkerOnPortrait = CGRect(x: 3600, y: 1975, width: 5, height: 25)
        let collapsedHidden = CGRect(x: 1900, y: 1415, width: 10000, height: 25)
        let validHidden = CGRect(x: 1900, y: 1415, width: 9, height: 25)

        let sequence: [(CGRect?, CGRect?, CGRect?)] = [
            (anchorOnLandscape, nil, nil),
            (anchorOnLandscape, nil, nil),
            (anchorOnLandscape, collapsedMarker, nil),
            (anchorOnLandscape, collapsedMarker, nil),
            (anchorOnLandscape, offscreenMarker, nil),
            (anchorOnLandscape, validMarkerOnPortrait, collapsedHidden),
            (anchorOnLandscape, validMarkerOnPortrait, validHidden),
            (anchorOnLandscape, validMarkerOnPortrait, validHidden),
        ]
        var polls = 0
        let stable = await MenuOrganizer.waitForStabilization(
            timeout: .seconds(5),
            pollInterval: .milliseconds(5),
            initialDelay: .zero,
            isModern: false
        ) {
            let triple = sequence[min(polls, sequence.count - 1)]
            polls += 1
            return MenuOrganizer.StabilizationSnapshot(
                anchor: triple.0, marker: triple.1, hidden: triple.2, displays: screens
            )
        }
        #expect(stable != nil)
        // Must wait past nil/10000pt/offscreen markers and 10000pt hidden divider (polls 7 and 8).
        #expect(polls == 8)

        let unstabilized = await MenuOrganizer.waitForStabilization(
            timeout: .milliseconds(40),
            pollInterval: .milliseconds(10),
            initialDelay: .zero,
            isModern: false
        ) {
            MenuOrganizer.StabilizationSnapshot(
                anchor: nil, marker: validMarkerOnPortrait, hidden: nil, displays: screens
            )
        }
        #expect(unstabilized == nil)

        // macOS 27 requires marker to be visible and on the same screen as anchor; occluded hidden divider is allowed.
        let sameScreenMarker = CGRect(x: 2100, y: 1415, width: 5, height: 25)
        let occludedWideHidden = CGRect(x: 1200, y: 1415, width: 688, height: 25)
        #expect(MenuOrganizer.stabilizationSample(
            anchor: anchorOnLandscape, marker: anchorOnLandscape, hidden: nil,
            displays: screens, isModern: true
        ) == nil)
        #expect(MenuOrganizer.stabilizationSample(
            anchor: CGRect(x: 2150, y: 1415, width: 300, height: 25), marker: sameScreenMarker,
            hidden: nil, displays: screens, isModern: true
        ) == nil)
        #expect(MenuOrganizer.stabilizationSample(
            anchor: anchorOnLandscape, marker: sameScreenMarker, hidden: nil,
            displays: screens, isModern: true, markerVisible: false
        ) == nil)
        #expect(MenuOrganizer.stabilizationSample(
            anchor: anchorOnLandscape, marker: validMarkerOnPortrait, hidden: nil,
            displays: screens, isModern: true, markerVisible: true
        ) == nil)
        #expect(MenuOrganizer.stabilizationSample(
            anchor: anchorOnLandscape, marker: sameScreenMarker, hidden: occludedWideHidden,
            displays: screens, isModern: true, markerVisible: true, hiddenVisible: false
        ) == [2244, 1415, 2100, 1415, -1])
    }

    @Test func macOS15ExpandedScanFallsBackAcrossDisplaysAndReadOnlyMode() throws {
        let screens = [externalLandscape, externalPortrait]
        let anchorOnPortrait = CGRect(x: 3700, y: 1975, width: 16, height: 25)
        let markerOnPortrait = CGRect(x: 3600, y: 1975, width: 5, height: 25)
        let landscapeEntry = item("app/a", x: 2000, section: .visible)

        // Anchor on portrait returns [], macOS 15 falls back to primary landscape with projected geometry.
        var scannedRegions: [CGRect] = []
        let fallback = MenuOrganizer.scanExpandedDisplays(
            screens: screens,
            anchorFrame: anchorOnPortrait,
            markerFrame: markerOnPortrait,
            hiddenFrame: nil,
            isModern: false,
            allowReadOnlyFallback: false,
            hasOverflow: { _ in false },
            readGeometry: { geom in
                scannedRegions.append(geom.region)
                return geom.region.origin == .zero ? [landscapeEntry] : []
            },
            readFallback: { _, _, _ in nil }
        )
        #expect(fallback.result?.display.id == externalLandscape.id)
        #expect(fallback.result?.isDegraded == false)
        #expect(fallback.result?.entries.map(\.key) == ["app/a"])
        #expect(fallback.failureReason == nil)
        #expect(scannedRegions.count == 2)
        #expect(scannedRegions.first == externalPortrait.quartzBar(primaryTop: externalLandscape.frame.maxY))
        #expect(scannedRegions.last == externalLandscape.quartzBar(primaryTop: externalLandscape.frame.maxY))

        // Collapsed 10000pt marker MUST refuse even allowReadOnlyFallback and never call readFallback.
        let collapsedMarker = CGRect(x: 3600, y: 1975, width: 10000, height: 25)
        var calledFallbackForWide = false
        let blockedWide = MenuOrganizer.scanExpandedDisplays(
            screens: screens,
            anchorFrame: anchorOnPortrait,
            markerFrame: collapsedMarker,
            hiddenFrame: nil,
            isModern: false,
            allowReadOnlyFallback: true,
            hasOverflow: { _ in false },
            readGeometry: { _ in nil },
            readFallback: { _, _, _ in calledFallbackForWide = true; return [landscapeEntry] }
        )
        #expect(blockedWide.result == nil)
        #expect(blockedWide.failureReason == "markerTooWide")
        #expect(!calledFallbackForWide)

        // Missing marker allows non-destructive degraded fallback on read-only paths only.
        var fallbackDividerX: CGFloat?
        let readOnlyMissing = MenuOrganizer.scanExpandedDisplays(
            screens: screens,
            anchorFrame: anchorOnPortrait,
            markerFrame: nil,
            hiddenFrame: nil,
            isModern: false,
            allowReadOnlyFallback: true,
            hasOverflow: { _ in false },
            readGeometry: { _ in nil },
            readFallback: { region, dividerX, _ in
                guard region.origin == .zero else { return nil }
                fallbackDividerX = dividerX
                return [landscapeEntry]
            }
        )
        #expect(readOnlyMissing.result?.display.id == externalLandscape.id)
        #expect(readOnlyMissing.result?.isDegraded == true)
        #expect(fallbackDividerX == 2268)

        var calledFallbackMissing = false
        let dragMissing = MenuOrganizer.scanExpandedDisplays(
            screens: screens,
            anchorFrame: anchorOnPortrait,
            markerFrame: nil,
            hiddenFrame: nil,
            isModern: false,
            allowReadOnlyFallback: false,
            hasOverflow: { _ in false },
            readGeometry: { _ in nil },
            readFallback: { _, _, _ in calledFallbackMissing = true; return [landscapeEntry] }
        )
        #expect(dragMissing.result == nil)
        #expect(dragMissing.failureReason == "markerMissing")
        #expect(!calledFallbackMissing)

        var scan = MenuOrganizer.ExpandedSnapshotResult(entries: [], display: externalLandscape)
        #expect(!scan.canConfirmLayout(isModern: true))
        scan.channel = .applicationFallback
        #expect(!scan.canConfirmLayout(isModern: true))
        scan.channel = .windowList
        #expect(scan.canConfirmLayout(isModern: false))
        scan.channel = .menuBarAgent
        #expect(scan.canConfirmLayout(isModern: true))
        scan.isDegraded = true
        #expect(!scan.canConfirmLayout(isModern: false))

        // macOS 27 (isModern: true) keeps PR #24 overflow fallback on target display only and never projects cross-display.
        var modernRegions: [CGRect] = []
        let modernOverflow = MenuOrganizer.scanExpandedDisplays(
            screens: screens,
            anchorFrame: anchorOnPortrait,
            markerFrame: collapsedMarker,
            hiddenFrame: nil,
            isModern: true,
            allowReadOnlyFallback: false,
            hasOverflow: { _ in true },
            readGeometry: { _ in nil },
            readFallback: { region, _, _ in
                modernRegions.append(region)
                return [landscapeEntry]
            }
        )
        #expect(modernOverflow.result?.display.id == externalPortrait.id)
        #expect(modernOverflow.result?.isDegraded == false)
        #expect(modernRegions.count == 1)

        let anchorOnLandscape = CGRect(x: 2244, y: 1415, width: 16, height: 25)
        let modernCross = MenuOrganizer.scanExpandedDisplays(
            screens: screens,
            anchorFrame: anchorOnLandscape,
            markerFrame: markerOnPortrait,
            hiddenFrame: nil,
            isModern: true,
            allowReadOnlyFallback: true,
            markerVisible: true,
            hasOverflow: { _ in false },
            readGeometry: { _ in [landscapeEntry] },
            readFallback: { _, _, _ in [landscapeEntry] }
        )
        #expect(modernCross.result == nil)
        #expect(modernCross.failureReason == "crossDisplay")

        let sameScreenMarker = CGRect(x: 2100, y: 1415, width: 5, height: 25)
        let modernOccluded = MenuOrganizer.scanExpandedDisplays(
            screens: screens,
            anchorFrame: anchorOnLandscape,
            markerFrame: sameScreenMarker,
            hiddenFrame: nil,
            isModern: true,
            allowReadOnlyFallback: true,
            markerVisible: false,
            hasOverflow: { _ in false },
            readGeometry: { _ in [landscapeEntry] },
            readFallback: { _, _, _ in [landscapeEntry] }
        )
        #expect(modernOccluded.result == nil)
        #expect(modernOccluded.failureReason == "markerOffscreen")

        let modernNoOverflow = MenuOrganizer.scanExpandedDisplays(
            screens: screens,
            anchorFrame: anchorOnPortrait,
            markerFrame: collapsedMarker,
            hiddenFrame: nil,
            isModern: true,
            allowReadOnlyFallback: true,
            hasOverflow: { _ in false },
            readGeometry: { _ in nil },
            readFallback: { _, _, _ in [landscapeEntry] }
        )
        #expect(modernNoOverflow.result == nil)
        #expect(modernNoOverflow.failureReason == "markerTooWide")

        // Degraded read-only snapshots preserve existing drawer and always-hidden entries.
        let existingDrawer = item("app/drawer", x: 1900, section: .drawer)
        let existingHidden = item("app/hidden", x: 1800, section: .hidden)
        let merged = MenuOrganizer.mergeDegradedEntries(
            [landscapeEntry],
            preserving: [existingHidden, existingDrawer, landscapeEntry]
        )
        #expect(merged.map(\.key) == ["app/a", "app/hidden", "app/drawer"])

        // Preferred display favors lastScanDisplayID, then entries' screen, then anchorFrame screen, then primary.
        #expect(MenuOrganizer.preferredDisplay(
            screens: screens, lastScanDisplayID: externalLandscape.id, entries: [landscapeEntry], anchorFrame: anchorOnPortrait
        )?.id == externalLandscape.id)
        #expect(MenuOrganizer.preferredDisplay(
            screens: screens, lastScanDisplayID: nil, entries: [landscapeEntry], anchorFrame: anchorOnPortrait
        )?.id == externalLandscape.id)
        #expect(MenuOrganizer.preferredDisplay(
            screens: screens, lastScanDisplayID: nil, entries: [], anchorFrame: anchorOnPortrait
        )?.id == externalPortrait.id)
        #expect(MenuOrganizer.preferredDisplay(
            screens: screens, lastScanDisplayID: nil, entries: [], anchorFrame: nil
        )?.id == externalLandscape.id)
    }
}
