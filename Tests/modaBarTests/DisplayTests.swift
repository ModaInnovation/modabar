import AppKit
import Testing
@testable import modaBar

struct DisplayTests {
    private let desktop = Display(id: "dell", name: "DELL", builtIn: false,
        frame: CGRect(x: 0, y: 0, width: 2560, height: 1440),
        visibleFrame: CGRect(x: 0, y: 63, width: 2560, height: 1347),
        topInset: 0, rightArea: nil, leftArea: nil)
    private let notebook = Display(id: "builtin", name: "内建", builtIn: true,
        frame: CGRect(x: -1512, y: 640, width: 1512, height: 982),
        visibleFrame: CGRect(x: -1512, y: 640, width: 1512, height: 945),
        topInset: 37, rightArea: CGRect(x: -666, y: 1585, width: 666, height: 37),
        leftArea: CGRect(x: -1512, y: 1585, width: 666, height: 37))

    @Test func switchingDisplaysAndCancellingUsesOnePresentation() {
        #expect(BarPresentation.folded.shouldExpand(on: desktop))
        for state in [BarPresentation.inline(desktop), .all(desktop), .drawer(desktop), .search(desktop), .guide(desktop), .activating(desktop)] {
            #expect(!state.shouldExpand(on: desktop))
        }
        #expect(BarPresentation.drawer(desktop).shouldExpand(on: notebook))
        #expect(!BarPresentation.activating(desktop).shouldExpand(on: notebook))
        #expect(BarPresentation.all(desktop).showsAll)
        #expect(!BarPresentation.all(desktop).isDrawer)
        #expect(BarPresentation.search(desktop).panelDisplay == desktop)
    }

    @Test func availableSpaceIsCheckedBeforeExpanding() {
        let arrow = CGRect(x: 2016, y: 1410, width: 32, height: 30)
        let icon = MenuEntry(pid: getpid(), name: "测试", systemSymbol: nil,
                             frame: CGRect(x: -888, y: -182, width: 60, height: 37),
                             element: AXUIElementCreateApplication(getpid()), isOverflow: false, inDrawer: true)
        var hidden = icon
        hidden.alwaysHidden = true
        #expect(!desktop.lacksInlineSpace(arrow: arrow, menuEnd: 1920, entries: [icon, hidden]))
        #expect(desktop.lacksInlineSpace(arrow: arrow, menuEnd: 1920, entries: [icon, icon]))
        #expect(!desktop.lacksInlineSpace(arrow: nil, menuEnd: 1920, entries: [icon]))
        #expect(!desktop.lacksInlineSpace(arrow: arrow, menuEnd: nil, entries: [icon]))
    }

    @Test func testRoutingFollowsHardware() {
        #expect(desktop.resolve(.automatic) == .inline)
        #expect(notebook.resolve(.automatic) == .panel)
        #expect(notebook.resolve(.automatic, access: .basic) == .inline)
        #expect(notebook.resolve(.automatic, access: .limited) == .inline)
        #expect(notebook.resolve(.panel, access: .basic) == .panel)
        #expect(desktop.resolve(.panel) == .panel)
        #expect(notebook.resolve(.inline) == .inline)
        #expect(notebook.resolve(.inline, crowded: true, topHover: true) == .inline)
        #expect(desktop.resolve(.automatic, topHover: true) == .panel)
        #expect(desktop.resolve(.inline, topHover: true) == .inline)
        #expect(desktop.resolve(.automatic, access: .limited, topHover: true) == .inline)
        let flat = Display(id: "b", name: "内建", builtIn: true, frame: desktop.frame,
            visibleFrame: desktop.visibleFrame, topInset: 0, rightArea: nil, leftArea: nil)
        #expect(flat.resolve(.automatic) == .inline)
        #expect(notebook.quartzBar(primaryTop: 1440) == CGRect(x: -1512, y: -182, width: 1512, height: 37))
        #expect(desktop.quartzBar(primaryTop: 1440) == CGRect(x: 0, y: 0, width: 2560, height: 30))
    }

    @Test func testPanelClearsCameraAndStaysOnSelectedDisplay() {
        let size = CGSize(width: 380, height: 345)
        let frame = notebook.panelFrame(size: size, anchorX: 1980)
        #expect(frame.maxY <= notebook.frame.maxY - 37)
        #expect(frame.midX == notebook.frame.midX)
        #expect(notebook.visibleFrame.contains(frame))
        for x in [-1800.0, 1500, 2560] {
            let box = desktop.panelFrame(size: size, anchorX: x)
            #expect(desktop.visibleFrame.contains(box))
            #expect(box.maxY <= desktop.menuRegion.minY)
        }
    }

    @Test func autoModeReactsToAvailableSpaceButKeepsOverrides() {
        let item = MenuEntry(pid: getpid(), name: "测试", systemSymbol: nil,
                             frame: CGRect(x: 450, y: 0, width: 48, height: 30),
                             element: AXUIElementCreateApplication(getpid()), isOverflow: false, inDrawer: true)
        #expect(!desktop.needsPanel(primaryTop: 1440, menuEnd: 400, entries: [item]))
        #expect(desktop.needsPanel(primaryTop: 1440, menuEnd: 448, entries: [item]))
        var blocked = item
        blocked.obscured = true
        #expect(desktop.needsPanel(primaryTop: 1440, menuEnd: nil, entries: [blocked]))
        #expect(desktop.resolve(.automatic, crowded: true) == .panel)
        #expect(desktop.resolve(.automatic, access: .limited, crowded: true) == .inline)
        #expect(desktop.resolve(.inline, crowded: true) == .inline)
    }

    @Test func hiddenDividerOverflowDoesNotForcePanelOnWideDisplayButKeepsRealCrowding() {
        let external = Display(
            id: "external-1", name: "外接屏", builtIn: false,
            frame: CGRect(x: 0, y: 0, width: 1920, height: 1080),
            visibleFrame: CGRect(x: 0, y: 78, width: 1920, height: 972),
            topInset: 0, rightArea: nil, leftArea: nil
        )
        let builtin = Display(
            id: "builtin", name: "内建", builtIn: true,
            frame: CGRect(x: -1280, y: 0, width: 1280, height: 832),
            visibleFrame: CGRect(x: -1280, y: 0, width: 1280, height: 803),
            topInset: 28,
            rightArea: CGRect(x: -562, y: 803, width: 562, height: 29),
            leftArea: CGRect(x: -1280, y: 803, width: 562, height: 29)
        )
        let element = AXUIElementCreateApplication(getpid())
        let overflow = MenuEntry(
            pid: getpid(), name: "更多图标", systemSymbol: "chevron.left.2",
            frame: CGRect(x: 380, y: 0, width: 20, height: 30),
            element: element, isOverflow: true, inDrawer: true
        )
        var hidden = MenuEntry(
            pid: getpid(), name: "Hidden", systemSymbol: nil,
            frame: CGRect(x: 360, y: 0, width: 24, height: 30),
            element: element, isOverflow: false, inDrawer: true,
            key: "com.example.hidden/", canMove: true, obscured: true
        )
        hidden.alwaysHidden = true
        let visibleA = MenuEntry(
            pid: getpid(), name: "A", systemSymbol: nil,
            frame: CGRect(x: 1500, y: 0, width: 24, height: 30),
            element: element, isOverflow: false, inDrawer: false,
            key: "com.example.a/", canMove: true
        )
        let visibleB = MenuEntry(
            pid: getpid(), name: "B", systemSymbol: nil,
            frame: CGRect(x: 1530, y: 0, width: 24, height: 30),
            element: element, isOverflow: false, inDrawer: true,
            key: "com.example.b/", canMove: true
        )
        // Wide external display with active hidden divider, overflow indicator near menuEnd, and only alwaysHidden obscured stays inline.
        #expect(!external.needsPanel(
            primaryTop: 1080, menuEnd: 380,
            entries: [overflow, hidden, visibleA, visibleB],
            hasHiddenDivider: true,
            expectedNonHiddenCounts: ["com.example.a/": 1, "com.example.b/": 1]
        ))
        // Non-alwaysHidden obscured item still triggers the panel even when hidden divider is active.
        var obscuredVisible = visibleB
        obscuredVisible.obscured = true
        #expect(external.needsPanel(
            primaryTop: 1080, menuEnd: 380,
            entries: [overflow, hidden, visibleA, obscuredVisible],
            hasHiddenDivider: true,
            expectedNonHiddenCounts: ["com.example.a/": 1, "com.example.b/": 1]
        ))
        // (a) Missing baseline (nil) with hidden divider + overflow fails safe to panel.
        #expect(external.needsPanel(
            primaryTop: 1080, menuEnd: 380,
            entries: [overflow, hidden, visibleA, visibleB],
            hasHiddenDivider: true,
            expectedNonHiddenCounts: nil
        ))
        // (b) Movable system item dropped on narrow/notched display triggers panel.
        let builtinOverflow = MenuEntry(
            pid: getpid(), name: "更多图标", systemSymbol: "chevron.left.2",
            frame: CGRect(x: -540, y: 248, width: 20, height: 29),
            element: element, isOverflow: true, inDrawer: true
        )
        let builtinA = MenuEntry(
            pid: getpid(), name: "A", systemSymbol: nil,
            frame: CGRect(x: -200, y: 248, width: 24, height: 29),
            element: element, isOverflow: false, inDrawer: false,
            key: "com.example.a/", canMove: true
        )
        #expect(builtin.needsPanel(
            primaryTop: 1080, menuEnd: nil,
            entries: [builtinOverflow, builtinA],
            hasHiddenDivider: true,
            expectedNonHiddenCounts: ["com.example.a/": 1, "com.apple.controlcenter/wifi": 1]
        ))
        // (c) Multi-icon duplicate key dropped on narrow/notched display triggers panel.
        let multiOne = MenuEntry(
            pid: getpid(), name: "Multi", systemSymbol: nil,
            frame: CGRect(x: -240, y: 248, width: 24, height: 29),
            element: element, isOverflow: false, inDrawer: true,
            key: "com.example.multi/", canMove: true
        )
        #expect(builtin.needsPanel(
            primaryTop: 1080, menuEnd: nil,
            entries: [builtinOverflow, builtinA, multiOne],
            hasHiddenDivider: true,
            expectedNonHiddenCounts: ["com.example.a/": 1, "com.example.multi/": 2]
        ))
        // (e1) Wide external-1 with hiddenItems visible right of overflow does NOT self-lock when a running app disables its icon.
        #expect(!external.needsPanel(
            primaryTop: 1080, menuEnd: 380,
            entries: [overflow, hidden, visibleA],
            hasHiddenDivider: true,
            expectedNonHiddenCounts: ["com.example.a/": 1, "com.example.disabled/": 1],
            visibleHiddenDividerFrame: CGRect(x: 900, y: 0, width: 608, height: 30)
        ))
        // (e2) Wide external-1 with 608pt hiddenItems itself overflowed, but large slack left of overflow, does NOT self-lock.
        let wideOverflow = MenuEntry(
            pid: getpid(), name: "更多图标", systemSymbol: "chevron.left.2",
            frame: CGRect(x: 900, y: 0, width: 20, height: 30),
            element: element, isOverflow: true, inDrawer: true
        )
        #expect(!external.needsPanel(
            primaryTop: 1080, menuEnd: 550,
            entries: [wideOverflow, hidden, visibleA],
            hasHiddenDivider: true,
            expectedNonHiddenCounts: ["com.example.a/": 1, "com.example.disabled/": 1],
            expectedItemWidths: ["com.example.disabled/": 32],
            visibleHiddenDividerFrame: nil
        ))
        // Without menuEnd or visibleHiddenDividerFrame on non-notched display, stay conservative and trigger panel.
        #expect(external.needsPanel(
            primaryTop: 1080, menuEnd: nil,
            entries: [wideOverflow, hidden, visibleA],
            hasHiddenDivider: true,
            expectedNonHiddenCounts: ["com.example.a/": 1, "com.example.disabled/": 1],
            expectedItemWidths: ["com.example.disabled/": 32],
            visibleHiddenDividerFrame: nil
        ))
        // (f) Narrow/notched builtin (562pt) with hiddenItems hidden behind overflow and minimal slack still triggers panel.
        #expect(builtin.needsPanel(
            primaryTop: 1080, menuEnd: nil,
            entries: [builtinOverflow, builtinA],
            hasHiddenDivider: true,
            expectedNonHiddenCounts: ["com.example.a/": 1, "com.example.b/": 1],
            expectedItemWidths: ["com.example.b/": 28],
            visibleHiddenDividerFrame: nil
        ))
        // Empty non-hidden items alongside overflow fails safe to panel.
        #expect(external.needsPanel(
            primaryTop: 1080, menuEnd: 380,
            entries: [overflow, hidden],
            hasHiddenDivider: true,
            expectedNonHiddenCounts: [:]
        ))
        // When hasHiddenDivider is false, existing overflow / obscured behavior is preserved.
        #expect(external.needsPanel(
            primaryTop: 1080, menuEnd: 380,
            entries: [overflow, visibleA],
            hasHiddenDivider: false
        ))
        #expect(external.needsPanel(
            primaryTop: 1080, menuEnd: 380,
            entries: [hidden, visibleA],
            hasHiddenDivider: false
        ))
    }

    @Test func mirrorAndCutoutUseGlobalCoordinates() {
        let screens = [desktop, notebook]
        let region = notebook.statusRegion(primaryTop: 1440)
        #expect(region == CGRect(x: -666, y: -182, width: 666, height: 37))
        #expect(!region.contains(CGPoint(x: -756, y: -164)))
        let anchor = CGRect(x: 2244, y: 1410, width: 32, height: 30)
        #expect(notebook.anchorX(anchor, displays: screens) == -300)
        #expect(notebook.anchorX(anchor.offsetBy(dx: -456, dy: 0), displays: screens) == nil)
        #expect(desktop.anchorX(anchor, displays: [desktop]) == 2260)
        #expect(desktop.anchorX(anchor, displays: [notebook]) == nil)
        // Cutout source display rejects coordinates left of the notch while keeping right-of-notch projection.
        let leftOfNotch = CGRect(x: -1000, y: 1585, width: 16, height: 37)
        #expect(desktop.anchorX(leftOfNotch, displays: screens) == nil)
        let rightOfNotch = CGRect(x: -500, y: 1585, width: 16, height: 37)
        #expect(desktop.anchorX(rightOfNotch, displays: screens) == 2068)
    }

    @Test @MainActor func checkFoldOnlyTreatsVisibleMenuBarPageAsDirtyEditing() {
        #expect(BarController.isOrganizerEditingActive(
            organizerBusy: true, hasPendingMoves: false,
            settingsVisible: false, settingsMiniaturized: true, appHidden: true, page: .general
        ))
        #expect(BarController.isOrganizerEditingActive(
            organizerBusy: false, hasPendingMoves: true,
            settingsVisible: true, settingsMiniaturized: false, appHidden: false, page: .menuBar
        ))
        #expect(!BarController.isOrganizerEditingActive(
            organizerBusy: false, hasPendingMoves: true,
            settingsVisible: false, settingsMiniaturized: false, appHidden: false, page: .menuBar
        ))
        #expect(!BarController.isOrganizerEditingActive(
            organizerBusy: false, hasPendingMoves: true,
            settingsVisible: true, settingsMiniaturized: true, appHidden: false, page: .menuBar
        ))
        #expect(!BarController.isOrganizerEditingActive(
            organizerBusy: false, hasPendingMoves: true,
            settingsVisible: true, settingsMiniaturized: false, appHidden: true, page: .menuBar
        ))
        #expect(!BarController.isOrganizerEditingActive(
            organizerBusy: false, hasPendingMoves: true,
            settingsVisible: true, settingsMiniaturized: false, appHidden: false, page: .general
        ))
    }

    @Test func testSpacerLimitDuringDocking() {
        let mixed = DividerPlan(displays: [notebook, desktop], modern: true)
        #expect(mixed.length + 16 < notebook.frame.width / 2)
        #expect(CGFloat(mixed.count) * mixed.length >= desktop.frame.width - 128)
        #expect(DividerPlan(displays: [desktop], modern: true).count == 2)
        #expect(DividerPlan(displays: [notebook], modern: true).count == 1)
        #expect(DividerPlan(displays: [desktop], modern: false).length > desktop.frame.width)
    }

    // 27 忽略超过半屏的单项，从右往左放到第一项放不下为止。全部放得下就会露出收纳图标。
    private func foldedGap(_ widths: [CGFloat], on screen: Display, room: CGFloat) -> CGFloat? {
        var gap: CGFloat = 0
        for width in widths where width <= screen.frame.width / 2 {
            if gap + width > room { return gap }
            gap += width
        }
        return nil
    }

    @Test func foldedStripKeepsSystemControlsNearArrowOnDockedDisplay() {
        let external = Display(id: "external", name: "外接屏", builtIn: false,
            frame: CGRect(x: 0, y: 0, width: 1920, height: 1080),
            visibleFrame: CGRect(x: 0, y: 81, width: 1920, height: 969),
            topInset: 0, rightArea: nil, leftArea: nil)
        let builtin = Display(id: "builtin", name: "内建", builtIn: true,
            frame: CGRect(x: -1280, y: 248, width: 1280, height: 832),
            visibleFrame: CGRect(x: -1280, y: 248, width: 1280, height: 803),
            topInset: 28, rightArea: CGRect(x: -562, y: 1051, width: 562, height: 29), leftArea: nil)
        let screens = [external, builtin]
        let plan = DividerPlan(displays: screens, modern: true)
        let arrow = CGRect(x: 1491, y: 1050, width: 32, height: 30)
        let original = Array(repeating: plan.length + 16, count: plan.count)
        #expect(foldedGap(original, on: external, room: arrow.minX - 392) == 624)

        for end: CGFloat in [392, 430, 455, 540, 900] {
            let room = arrow.minX - end
            let lengths = plan.foldedLengths(displays: screens, anchor: arrow, menuEnds: [external.id: end])
            let widths = lengths.map { $0 + 16 }
            #expect(foldedGap(widths, on: external, room: room) == (room < 959 ? 0 : max(134, room - 958)))
            #expect(foldedGap(widths, on: builtin, room: 562 - 429) == 0)
            #expect(foldedGap(widths, on: external, room: arrow.minX) != nil)
            let onNotebook = arrow.offsetBy(dx: -1920, dy: 0)
            #expect(plan.foldedLengths(displays: screens, anchor: onNotebook, menuEnds: [external.id: end]) == lengths)
        }
        // 常驻项变宽后，一段就能溢出。移除后仍按原来的菜单和入口计算。
        for x: CGFloat in [1491, 1295, 1491] {
            let moved = arrow.offsetBy(dx: x - arrow.minX, dy: 0)
            let lengths = plan.foldedLengths(displays: screens, anchor: moved, menuEnds: [external.id: 392])
            #expect(foldedGap(lengths.map { $0 + 16 }, on: external, room: x - 392) == (x == 1491 ? 141 : 0))
        }
    }

    @Test func foldedStripCoversEveryDisplayEvenWhenMenusDisappear() {
        func screen(_ name: String, x: CGFloat, width: CGFloat) -> Display {
            let frame = CGRect(x: x, y: 0, width: width, height: 1080)
            return Display(id: name, name: name, builtIn: false, frame: frame,
                visibleFrame: frame.insetBy(dx: 0, dy: 30), topInset: 0, rightArea: nil, leftArea: nil)
        }
        let left = screen("left", x: -1920, width: 1920)
        let mid = screen("mid", x: 0, width: 1800)
        let right = screen("right", x: 1800, width: 1280)
        for screens in [[left], [left, right], [left, mid, right], [right, mid, left]] {
            let plan = DividerPlan(displays: screens, modern: true)
            for padding: CGFloat in [8, 16, 24] {
                let arrow = CGRect(x: -429, y: 1050, width: 16 + padding, height: 30)
                let lengths = plan.foldedLengths(displays: screens, anchor: arrow, menuEnds: [left.id: -1528])
                let widths = lengths.map { $0 + padding }
                #expect(lengths.count == plan.count && lengths.allSatisfy { $0 > 0 })
                for screen in screens {
                    #expect(foldedGap(widths, on: screen, room: screen.statusWidth - 429) != nil)
                }
                #expect((foldedGap(widths, on: left, room: 1099) ?? 1099) < plan.length + padding)
            }
        }
        let screens = [left, right]
        let plan = DividerPlan(displays: screens, modern: true)
        let arrow = CGRect(x: right.frame.maxX - 429, y: 1050, width: 32, height: 30)
        let ends = [left.id: -1528, right.id: right.frame.minX + 392]
        let widths = plan.foldedLengths(displays: screens, anchor: arrow, menuEnds: ends).map { $0 + 16 }
        #expect(foldedGap(widths, on: right, room: 1280 - 429 - 392) == 0)

        // 两块外接屏同宽，焦点移到长菜单的一屏后，短菜单的一屏仍需挡住大分隔。
        let peer = screen("peer", x: 0, width: 1920)
        let peers = [left, peer, screen("small", x: 1920, width: 1280)]
        let peerPlan = DividerPlan(displays: peers, modern: true)
        let menuEnds: [String: CGFloat] = [left.id: -1528, peer.id: 744]
        for x: CGFloat in [-429, 1491] {
            let active = CGRect(x: x, y: 1050, width: 32, height: 30)
            let sizes = peerPlan.foldedLengths(displays: peers, anchor: active, menuEnds: menuEnds).map { $0 + 16 }
            #expect(foldedGap(sizes, on: left, room: 1099) == 228)
            #expect(foldedGap(sizes, on: peer, room: 747) == 228)
        }
    }

    @Test func foldedStripRejectsStaleOrUnusableMeasurements() {
        let screens = [notebook, desktop]
        let plan = DividerPlan(displays: screens, modern: true)
        let fallback = Array(repeating: plan.length, count: plan.count)
        let arrow = CGRect(x: 2120, y: 1410, width: 32, height: 30)
        for invalid: CGRect? in [nil, .zero, arrow.offsetBy(dx: 0, dy: -100), arrow.insetBy(dx: -40, dy: 0)] {
            #expect(plan.foldedLengths(displays: screens, anchor: invalid, menuEnds: [desktop.id: 392]) == fallback)
        }
        for ends: [String: CGFloat] in [[:], ["old": 392], [desktop.id: -3], [desktop.id: .infinity]] {
            #expect(plan.foldedLengths(displays: screens, anchor: arrow, menuEnds: ends) == fallback)
        }
        let legacy = DividerPlan(displays: screens, modern: false)
        #expect(legacy.foldedLengths(displays: screens, anchor: arrow, menuEnds: [desktop.id: 392]) == [legacy.length])
    }

    @Test func multipleDisplayPositionsAndScaleFactors() {
        let origins = [CGPoint(x: -2056, y: 0), CGPoint(x: 2560, y: 240), CGPoint(x: 0, y: 1440),
                       CGPoint(x: 120, y: -1400), CGPoint(x: -2056, y: -120), CGPoint(x: 2560, y: -560)]
        for origin in origins {
            for width: CGFloat in [1280, 1440, 1512, 1728, 2056] {
                let frame = CGRect(origin: origin, size: CGSize(width: width, height: width * 0.65))
                let right = CGRect(x: frame.midX + 88, y: frame.maxY - 37, width: width / 2 - 88, height: 37)
                let screen = Display(id: "builtin", name: "笔记本", builtIn: true, frame: frame,
                                     visibleFrame: frame.insetBy(dx: 0, dy: 37), topInset: 37, rightArea: right, leftArea: nil)
                let safe = screen.statusRegion(primaryTop: desktop.frame.maxY)
                #expect(safe.minX == right.minX)
                #expect(safe.minY == desktop.frame.maxY - frame.maxY)
                let panel = screen.panelFrame(size: CGSize(width: 2400, height: 46), anchorX: desktop.frame.midX)
                #expect(screen.visibleFrame.contains(panel))
                #expect(panel.maxY < screen.menuRegion.minY)
                #expect(abs(panel.midX - frame.midX) <= 1)
                #expect(screen.resolve(.automatic) == .panel)
                #expect(desktop.resolve(.automatic) == .inline)
            }
        }
    }

    @Test func arrowClickIsNotAnOutsideClickEvenWithoutHover() throws {
        let screens = [desktop, notebook]
        let anchor = CGRect(x: 2252, y: 1410, width: 16, height: 30)
        let onDesktop = try #require(desktop.arrowRegion(anchor: anchor, displays: screens))
        let onNotebook = try #require(notebook.arrowRegion(anchor: anchor, displays: screens))
        #expect(onDesktop.containsPointer(CGPoint(x: 2245, y: 1440)))
        #expect(onNotebook.containsPointer(CGPoint(x: -300, y: 1612)))
        #expect(!onDesktop.containsPointer(CGPoint(x: 2290, y: 1425)))
        #expect(!onDesktop.containsPointer(CGPoint(x: 2260, y: 1409)))
        #expect(desktop.arrowRegion(anchor: nil, displays: screens) == nil)
    }

    @Test func hoverTracksRightEdgeOrCamera() {
        let screens = [desktop, notebook]
        let anchor = CGRect(x: 2244, y: 1410, width: 32, height: 30)
        func zone(_ screen: Display, _ x: CGFloat, _ y: CGFloat, source: HoverSource = .both) -> HoverZone? {
            screen.hoverTarget(at: CGPoint(x: x, y: y), anchor: anchor, displays: screens,
                               settings: HoverSettings(source: source), otherApp: false)?.zone
        }
        #expect(zone(desktop, 2260, 1425) == .arrow)
        #expect(zone(notebook, -300, 1600) == .arrow)
        #expect(zone(notebook, -756, 1583) == .top)
        #expect(zone(notebook, -756, 1621.9) == .top)
        #expect(zone(notebook, -756, 1622) == .top)
        #expect(zone(desktop, 1280, 1440) == .top)
        let edge = CGPoint(x: 1280, y: 1440)
        #expect(desktop.frame.containsPointer(edge))
        #expect(!desktop.frame.offsetBy(dx: 0, dy: 1440).containsPointer(edge))
        let trigger = HoverTarget(displayID: desktop.id, zone: .top, region: desktop.notchRegion)
        #expect(trigger.contains(edge, drawer: .zero))
        #expect(zone(notebook, -667, 1600) == .top)
        #expect(zone(notebook, -665, 1600) == nil)
        #expect(zone(desktop, 1280, 1408) == nil)
        #expect(zone(notebook, -300, 1400) == nil)
        #expect(zone(desktop, 1280, 1439) == .top)
        #expect(zone(desktop, 1280, 1439, source: .arrow) == nil)
        #expect(zone(desktop, 2260, 1425, source: .top) == nil)
        #expect(zone(desktop, 1280, 1439, source: .off) == nil)
        #expect(zone(desktop, 2260, 1425, source: .off) == nil)
    }

    @Test func notchCoexistenceAndIndependentPreferences() throws {
        let screens = [desktop, notebook]
        let options = [desktop.id: HoverSettings(style: .notch), notebook.id: HoverSettings(policy: .split)]
        let saved = try JSONEncoder().encode(options)
        #expect(try JSONDecoder().decode([String: HoverSettings].self, from: saved) == options)
        for screen in screens {
            let anchor = CGRect(x: 2244, y: 1410, width: 32, height: 30)
            let arrow = CGPoint(x: screen.frame.maxX - 300, y: screen.frame.maxY - 10)
            let top = CGPoint(x: screen.frame.midX, y: screen.frame.maxY - 1)
            func zone(_ point: CGPoint, policy: NotchPolicy) -> HoverZone? {
                screen.hoverTarget(at: point, anchor: anchor, displays: screens,
                                   settings: HoverSettings(policy: policy), otherApp: true)?.zone
            }
            #expect(zone(top, policy: .automatic) == nil)
            #expect(zone(arrow, policy: .automatic) == .arrow)
            #expect(zone(top, policy: .always) == .top)
            #expect(zone(top, policy: .split) == nil)
            #expect(zone(CGPoint(x: screen.splitRegion.midX, y: top.y), policy: .split) == .top)
            let panel = screen.panelFrame(size: CGSize(width: 2000, height: 46), anchorX: top.x, besideNotch: true)
            #expect(panel.minX >= screen.notchRegion.maxX)
            #expect(screen.visibleFrame.contains(panel))
        }
        #expect(NotchApp.matches(bundleID: "theboringteam.boringnotch", name: nil))
        #expect(NotchApp.matches(bundleID: "iordv.Droppy", name: nil))
        #expect(NotchApp.matches(bundleID: nil, name: "OneNotch"))
        #expect(!NotchApp.matches(bundleID: "theboringteam.boringnotch.helper", name: "BoringNotch Helper"))
        #expect(!NotchApp.matches(bundleID: nil, name: "modaBar"))
    }

    @Test func hoverDwellAndLeaveAreIndependentOfCrossingsAndReentry() {
        var tracker = HoverTracker()
        let first = HoverTarget(displayID: desktop.id, zone: .top, region: desktop.notchRegion)
        let second = HoverTarget(displayID: notebook.id, zone: .top, region: notebook.notchRegion)
        func opens(_ target: HoverTarget?, at now: Double) -> Bool {
            tracker.shouldOpen(target, now: now, delay: 250)
        }
        func closes(inside: Bool, at now: Double, delay: Int = 400) -> Bool {
            tracker.shouldClose(inside: inside, now: now, delay: delay)
        }
        #expect(!opens(first, at: 0))
        #expect(!opens(second, at: 0.2))
        #expect(!opens(second, at: 0.4))
        #expect(opens(second, at: 0.5))
        #expect(!opens(second, at: 1))
        tracker.suppress(second)
        #expect(!opens(second, at: 2))
        #expect(!opens(nil, at: 3))
        #expect(!opens(second, at: 4))
        #expect(opens(second, at: 4.3))
        let panel = notebook.panelFrame(size: CGSize(width: 400, height: 46), anchorX: nil)
        #expect(second.contains(CGPoint(x: panel.midX, y: panel.maxY + 2), drawer: panel))
        #expect(!second.contains(CGPoint(x: panel.maxX + 2, y: panel.maxY + 2), drawer: panel))
        #expect(!closes(inside: false, at: 5))
        #expect(!closes(inside: true, at: 5.3))
        #expect(!closes(inside: false, at: 5.7))
        #expect(closes(inside: false, at: 6.2))
        #expect(!closes(inside: false, at: 8, delay: 0))
    }

    @Test func hoverSuppressionSurvivesSmallArrowRegionJitter() {
        var tracker = HoverTracker()
        func opens(_ target: HoverTarget?, at now: Double) -> Bool {
            tracker.shouldOpen(target, now: now, delay: 250)
        }
        let arrowA = HoverTarget(displayID: desktop.id, zone: .arrow, region: CGRect(x: 2240, y: 1410, width: 32, height: 30))
        let arrowShifted = HoverTarget(displayID: desktop.id, zone: .arrow, region: CGRect(x: 2244, y: 1410, width: 32, height: 30))
        let topZone = HoverTarget(displayID: desktop.id, zone: .top, region: desktop.notchRegion)
        let otherDisplayArrow = HoverTarget(displayID: notebook.id, zone: .arrow, region: CGRect(x: -300, y: 1585, width: 32, height: 37))

        tracker.suppress(arrowA)
        #expect(!opens(arrowShifted, at: 1.0))
        #expect(!opens(arrowShifted, at: 5.0))
        // Moving to a different zone or display still starts a fresh dwell timer.
        #expect(!opens(topZone, at: 5.1))
        #expect(opens(topZone, at: 5.4))
        tracker.suppress(arrowA)
        #expect(!opens(otherDisplayArrow, at: 6.0))
        #expect(opens(otherDisplayArrow, at: 6.3))
        // Leaving and re-entering re-arms normally.
        tracker.suppress(arrowA)
        #expect(!opens(nil, at: 7.0))
        #expect(!opens(arrowShifted, at: 7.1))
        #expect(opens(arrowShifted, at: 7.4))
    }

    @Test func fullScreenScopeUsesQuartzCoordinates() {
        let bounds = CGRect(x: -1512, y: -182, width: 1512, height: 982)
        var window: [String: Any] = [kCGWindowLayer as String: 0, kCGWindowBounds as String: bounds.dictionaryRepresentation]
        #expect(notebook.coveredByFullScreen([window], primaryTop: 1440))
        #expect(!desktop.coveredByFullScreen([window], primaryTop: 1440))
        window[kCGWindowLayer as String] = 25
        #expect(!notebook.coveredByFullScreen([window], primaryTop: 1440))
    }

    @Test func testAutoFoldRestartsAfterInteraction() {
        var timer = AutoFold()
        timer.reset(now: 1, delay: 15)
        let duringInteraction = timer.isDue(now: 20, delay: 15, busy: true)
        let beforeDeadline = timer.isDue(now: 34, delay: 15, busy: false)
        let atDeadline = timer.isDue(now: 35, delay: 15, busy: false)
        #expect(!duringInteraction)
        #expect(!beforeDeadline)
        #expect(atDeadline)
        timer.reset(now: 35, delay: 0)
        let disabled = timer.isDue(now: 500, delay: 0, busy: false)
        #expect(!disabled)
    }

    @Test func autoFoldDefersWhilePopoverIsOpenAndCollapsesPromptlyAfterClose() {
        let display = Display(
            id: "primary",
            name: "Primary",
            builtIn: false,
            frame: CGRect(x: 0, y: 0, width: 1440, height: 900),
            visibleFrame: CGRect(x: 0, y: 0, width: 1440, height: 876),
            topInset: 0,
            rightArea: nil,
            leftArea: nil
        )
        let owner = getpid() + 42
        let popover: [String: Any] = [
            kCGWindowLayer as String: 25,
            kCGWindowOwnerPID as String: owner,
            kCGWindowBounds as String: CGRect(x: 900, y: 24, width: 260, height: 280).dictionaryRepresentation,
        ]
        var timer = AutoFold()
        timer.reset(now: 10, delay: 15)

        // While the popover is open past the deadline, collapse is deferred without resetting deadline.
        let deferredWhileOpen = timer.isDue(
            now: 26,
            delay: 15,
            busy: false,
            menuOpen: MenuTracking.hasOpenMenu(displays: [display], windows: [popover], owners: [owner])
        )
        #expect(!deferredWhileOpen)
        #expect(timer.deadline == 25)

        // refreshIfPending must not extend an already-expired deadline when clicking inside an open popover.
        timer.refreshIfPending(now: 27, delay: 15)
        #expect(timer.deadline == 25)

        // Once the popover closes, the very next check collapses promptly without waiting another 15s.
        let deferredByMouse = timer.isDue(
            now: 26.5,
            delay: 15,
            busy: false,
            deferred: true,
            menuOpen: false
        )
        #expect(!deferredByMouse)
        #expect(timer.deadline == 25)

        let collapsesAfterClose = timer.isDue(
            now: 27.45,
            delay: 15,
            busy: false,
            deferred: false,
            menuOpen: MenuTracking.hasOpenMenu(displays: [display], windows: [], owners: [owner])
        )
        #expect(collapsesAfterClose)

        // Before deadline, refreshIfPending extends the countdown normally.
        timer.reset(now: 40, delay: 15)
        timer.refreshIfPending(now: 50, delay: 15)
        #expect(timer.deadline == 65)
    }

    @Test func topEntryMovesIntoFreeSpaceOnNarrowDisplays() throws {
        // 取自实际的 1128 点宽外接屏：应用菜单到 1811，箭头位于 2123，中央入口为 2000 到 2152。
        let narrow = Display(id: "narrow", name: "", builtIn: false, frame: CGRect(x: 1512, y: 230, width: 1128, height: 752),
                             visibleFrame: CGRect(x: 1512, y: 230, width: 1128, height: 722), topInset: 0, rightArea: nil, leftArea: nil)
        let center = narrow.notchRegion
        #expect(HoverSettings().style == .handle)
        #expect(narrow.freeTopRegion(center, menuEnd: 1811, arrowX: 2300) == center)
        let moved = try #require(narrow.freeTopRegion(center, menuEnd: 1811, arrowX: 2123))
        #expect(moved.maxX == 2109 && moved.width == center.width && moved.height == center.height)
        let squeezed = try #require(narrow.freeTopRegion(center, menuEnd: 2020, arrowX: 2123))
        #expect(squeezed.minX == 2024 && squeezed.maxX == 2109)
        #expect(narrow.freeTopRegion(center, menuEnd: 2060, arrowX: 2123) == nil)
        #expect(narrow.freeTopRegion(narrow.splitRegion, menuEnd: nil, arrowX: 2123) == nil)
        let anchor = CGRect(x: 2107, y: 952, width: 32, height: 30)
        let hit = narrow.hoverTarget(at: CGPoint(x: 1970, y: 980), anchor: anchor, displays: [narrow],
                                     settings: HoverSettings(), otherApp: false, menuEnd: 1811)
        #expect(hit?.zone == .top && hit?.region == moved)
        // 实测坐标：屏幕共享胶囊从 2057 开始，横条曾压在胶囊上。应用菜单到 2090 时没有空位，不显示。
        let beside = try #require(narrow.freeTopRegion(center, menuEnd: 1819, arrowX: 2161, transientX: 2057))
        #expect(beside.maxX == 2053 && beside.width == center.width)
        #expect(narrow.freeTopRegion(center, menuEnd: 2090, arrowX: 2161, transientX: 2129) == nil)
    }

    @Test @MainActor func hidingAStatusItemKeepsItsPosition() {
        let key = "NSStatusItem Preferred Position modaBar.test"
        let item = NSStatusBar.system.statusItem(withLength: 2)
        defer { NSStatusBar.system.removeStatusItem(item); UserDefaults.standard.removeObject(forKey: key) }
        item.autosaveName = "modaBar.test"
        // 没有位置记录时隐藏会丢掉次序，保持显示。
        UserDefaults.standard.removeObject(forKey: key)
        StatusStrip.show(item, false)
        #expect(item.isVisible)
        UserDefaults.standard.set(405.2, forKey: key)
        StatusStrip.show(item, false)
        #expect(!item.isVisible && UserDefaults.standard.double(forKey: key) == 405.2)
        // 收起时退出，下次按同名创建仍在原位。
        #expect(UserDefaults.standard.object(forKey: "NSStatusItem VisibleCC modaBar.test") == nil)
        StatusStrip.show(item, true)
        #expect(item.isVisible && UserDefaults.standard.double(forKey: key) == 405.2)
    }

    @Test @MainActor func stackedStatusItemsDoNotChangeTheEntryOrder() {
        func item(_ x: CGFloat, _ width: CGFloat) -> CGRect { CGRect(x: x, y: 0, width: width, height: 30) }
        #expect(StatusStrip.rightToLeft([item(2107, 32), item(2068, 18), item(2086, 21)]) == [0, 2, 1])
        // 实测坐标：刘海屏溢出时三项互相重叠。
        #expect(StatusStrip.rightToLeft([item(1020, 21), item(1009, 32), item(1023, 18)]) == nil)
        #expect(StatusStrip.rightToLeft([item(10, 5)]) == [0])
        // 实测坐标：外接屏唤醒后第三项还停在旧位置，看起来比入口更靠右。
        let woken = [item(1402, 18), item(662, 21), item(1469, 32), item(1180, 18)]
        #expect(StatusStrip.rightToLeft(woken)?.first == 2)
        #expect(StatusStrip.rightToLeft(woken, shown: [true, true, false, false]) == nil)
        #expect(StatusStrip.rightToLeft([item(1508, 32), item(1490, 18), item(1472, 18), item(1451, 21)],
                                        shown: [true, true, true, true]) == [0, 1, 2, 3])
    }
}
