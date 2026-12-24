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

    @Test func drawerMovesDoNotNeedTheHiddenDividerInOverflow() {
        let bar = CGRect(x: 0, y: 0, width: 400, height: 24)
        let geometry = MenuGeometry(region: bar, safeRegion: bar, divider: CGRect(x: 100, y: 0, width: 5, height: 24),
                                    hidden: nil, anchor: CGRect(x: 120, y: 0, width: 16, height: 24))
        let items = [overflowControl, item("a", x: 10, section: .drawer), item("b", x: 200, section: .visible)]
        // 次序只保存在布局里，系统栏一律放到分隔线左侧。
        #expect(geometry.destination(for: LayoutMove(key: "b", section: .drawer, before: "a"), items: items)?.x == 102)
        #expect(geometry.destination(for: LayoutMove(key: "a", section: .visible, before: nil), items: items)?.x == 226)
        #expect(geometry.destination(for: LayoutMove(key: "b", section: .hidden, before: nil), items: items) == nil)
        // 外接屏上被略掉的分隔线会报告最右端的坐标。
        #expect(MenuGeometry.hiddenDivider(CGRect(x: 380, y: 0, width: 20, height: 24), leftOf: geometry.divider) == nil)
        #expect(MenuGeometry.hiddenDivider(CGRect(x: 40, y: 0, width: 9, height: 24), leftOf: geometry.divider)?.minX == 40)
        // 没有溢出时仍按相邻图标定位。
        #expect(geometry.destination(for: LayoutMove(key: "b", section: .drawer, before: "a"), items: Array(items.dropFirst()))?.x == 1)
    }

    @Test func drawerOrderIsNotComparedWithTheSystemBarInOverflow() {
        let items = [item("a", x: 10, section: .drawer), item("b", x: 40, section: .drawer), item("c", x: 200, section: .visible)]
        let move = LayoutMove(key: "b", section: .drawer, before: "a")
        #expect(!move.matches(items))
        #expect(move.matches([overflowControl] + items))
        #expect(!LayoutMove(key: "c", section: .drawer, before: nil).matches([overflowControl] + items))
        #expect(!LayoutMove(key: "a", section: .visible, before: "c").matches([overflowControl] + items))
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
                                      defaults: defaults, batchSyncDelay: .seconds(10))
        organizer.repository.update(entries: [overflowControl, item("t/live", x: 80, section: .drawer), item("t/new", x: 200, section: .visible)])
        #expect(organizer.displayItems.map(\.key) == bundles + ["t/live", "t/new"])

        organizer.enqueueMove(LayoutMove(key: "t/new", section: .drawer, before: bundles[1]))
        #expect(organizer.syncState == .pending(count: 1))
        #expect(organizer.displayItems.map(\.key) == [bundles[0], "t/new", bundles[1], "t/live"])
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
                                      defaults: defaults, batchSyncDelay: .seconds(10))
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
            hiddenFrame: hiddenOnPortrait
        ))
        #expect(geom.region == CGRect(x: 0, y: 0, width: 2560, height: 25))
        #expect(geom.divider.midX == 2162.5)
        #expect(geom.divider.minY == 0)
        #expect(geom.hidden?.midX == 2064.5)
        #expect(geom.anchor.midX == anchorOnLandscape.midX)

        // Anchor and marker both on portrait, projected to primary landscape.
        let anchorOnPortrait = CGRect(x: 3700, y: 1975, width: 16, height: 25)
        let projectedAll = try #require(MenuGeometry(
            display: externalLandscape,
            primaryTop: primaryTop,
            displays: screens,
            anchorFrame: anchorOnPortrait,
            markerFrame: markerOnPortrait,
            hiddenFrame: hiddenRightOfMarker
        ))
        #expect(projectedAll.anchor.midX == 2268)
        #expect(projectedAll.divider.midX == 2162.5)
        #expect(projectedAll.hidden == nil)

        // Collapsed 10000pt marker must be rejected.
        let collapsedMarker = CGRect(x: 2560, y: 1975, width: 10000, height: 25)
        #expect(MenuGeometry(
            display: externalLandscape,
            primaryTop: primaryTop,
            displays: screens,
            anchorFrame: anchorOnLandscape,
            markerFrame: collapsedMarker,
            hiddenFrame: nil
        ) == nil)

        // Projection onto a notched display beyond statusWidth must fail.
        let farLeftMarker = CGRect(x: 1500, y: 1415, width: 5, height: 25) // offset 1057.5 > statusWidth(666)
        #expect(MenuGeometry(
            display: notchedBuiltIn,
            primaryTop: primaryTop,
            displays: [externalLandscape, notchedBuiltIn],
            anchorFrame: anchorOnLandscape,
            markerFrame: farLeftMarker,
            hiddenFrame: nil
        ) == nil)
    }

    @Test @MainActor func waitForStabilizationIgnoresMissingAndCollapsedMarkers() async {
        let screens = [externalLandscape, externalPortrait]
        let anchorOnLandscape = CGRect(x: 2244, y: 1415, width: 16, height: 25)
        let collapsedMarker = CGRect(x: 2000, y: 1415, width: 10000, height: 25)
        let offscreenMarker = CGRect(x: 9000, y: 9000, width: 5, height: 25)
        let validMarkerOnPortrait = CGRect(x: 3600, y: 1975, width: 5, height: 25)

        let sequence: [(CGRect?, CGRect?)] = [
            (anchorOnLandscape, nil),
            (anchorOnLandscape, nil),
            (anchorOnLandscape, collapsedMarker),
            (anchorOnLandscape, collapsedMarker),
            (anchorOnLandscape, offscreenMarker),
            (anchorOnLandscape, validMarkerOnPortrait),
            (anchorOnLandscape, validMarkerOnPortrait),
            (anchorOnLandscape, validMarkerOnPortrait),
        ]
        var polls = 0
        let stable = await MenuOrganizer.waitForStabilization(
            timeout: .milliseconds(500),
            pollInterval: .milliseconds(5),
            initialDelay: .zero
        ) {
            let pair = sequence[min(polls, sequence.count - 1)]
            polls += 1
            return (pair.0, pair.1, nil, screens)
        }
        #expect(stable != nil)
        // Must wait until two consecutive valid (<80pt, on-screen) marker samples (polls 6 and 7).
        #expect(polls == 7)

        let unstabilized = await MenuOrganizer.waitForStabilization(
            timeout: .milliseconds(40),
            pollInterval: .milliseconds(10),
            initialDelay: .zero
        ) {
            (nil, validMarkerOnPortrait, nil, screens)
        }
        #expect(unstabilized == nil)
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
        #expect(fallback.result?.entries.map(\.key) == ["app/a"])
        #expect(fallback.failureReason == nil)
        #expect(scannedRegions.count == 2)
        #expect(scannedRegions.first == externalPortrait.quartzBar(primaryTop: externalLandscape.frame.maxY))
        #expect(scannedRegions.last == externalLandscape.quartzBar(primaryTop: externalLandscape.frame.maxY))

        // Read-only fallback succeeds when marker is collapsed (10000pt), projecting dividerX from anchorFrame.
        let collapsedMarker = CGRect(x: 3600, y: 1975, width: 10000, height: 25)
        var fallbackDividerX: CGFloat?
        let readOnly = MenuOrganizer.scanExpandedDisplays(
            screens: screens,
            anchorFrame: anchorOnPortrait,
            markerFrame: collapsedMarker,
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
        #expect(readOnly.result?.display.id == externalLandscape.id)
        #expect(fallbackDividerX == 2268)

        // Drag sync (allowReadOnlyFallback: false) must refuse collapsed marker without calling readFallback.
        var calledFallback = false
        let dragBlocked = MenuOrganizer.scanExpandedDisplays(
            screens: screens,
            anchorFrame: anchorOnPortrait,
            markerFrame: collapsedMarker,
            hiddenFrame: nil,
            isModern: false,
            allowReadOnlyFallback: false,
            hasOverflow: { _ in false },
            readGeometry: { _ in nil },
            readFallback: { _, _, _ in calledFallback = true; return [landscapeEntry] }
        )
        #expect(dragBlocked.result == nil)
        #expect(dragBlocked.failureReason == "markerTooWide")
        #expect(!calledFallback)

        // macOS 27 (isModern: true) keeps PR #24 overflow fallback on target display only.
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
        #expect(modernRegions.count == 1)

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
