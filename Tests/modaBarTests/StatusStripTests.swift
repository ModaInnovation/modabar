import AppKit
import Testing
@testable import modaBar

struct StatusStripTests {
    @Test
    func preparingAPlanKeepsFoldedVisibility() {
        let visibility = StatusStripVisibility(folded: true, showingAll: false)
        #expect(visibility.folded)
        #expect(!visibility.showingAll)
    }

    @Test
    func preparingAPlanKeepsExplicitAllVisibility() {
        let visibility = StatusStripVisibility(folded: false, showingAll: true)
        #expect(!visibility.folded)
        #expect(visibility.showingAll)
    }

    @Test
    func foldedStateCannotRetainAllVisibility() {
        let visibility = StatusStripVisibility(folded: true, showingAll: true)
        #expect(visibility.folded)
        #expect(!visibility.showingAll)
    }

    @Test
    func shrinkingRemovesNonAnchorAndNonMarkerIndicesFirst() {
        // Default order: anchor=0, marker=3 -> drop 2, 1.
        #expect(StatusStrip.indicesToRemove(count: 4, targetCount: 2, anchorIndex: 0, markerIndex: 3) == [2, 1])
        // Command-dragged order: anchor=3, marker=2 -> drop 1, 0 so anchor & marker survive.
        #expect(StatusStrip.indicesToRemove(count: 4, targetCount: 2, anchorIndex: 3, markerIndex: 2) == [1, 0])
        // Middle indices: anchor=2, marker=1 -> drop 3, 0.
        #expect(StatusStrip.indicesToRemove(count: 4, targetCount: 2, anchorIndex: 2, markerIndex: 1) == [3, 0])
        // Shrinking to 1 drops marker before anchor.
        #expect(StatusStrip.indicesToRemove(count: 2, targetCount: 1, anchorIndex: 1, markerIndex: 0) == [0])
        #expect(StatusStrip.indicesToRemove(count: 2, targetCount: 2, anchorIndex: 1, markerIndex: 0).isEmpty)
    }

    @Test
    func growingFillsLowestAvailableNamesWithoutDuplicates() {
        let existing: Set<String> = ["modaBar.2", "modaBar.3"]
        #expect(StatusStrip.nextAvailableNames(existingNames: existing, targetCount: 4) == ["modaBar.0", "modaBar.1"])
        #expect(StatusStrip.nextAvailableNames(existingNames: ["modaBar.0", "modaBar.2"], targetCount: 4) == ["modaBar.1", "modaBar.3"])
        #expect(StatusStrip.nextAvailableNames(existingNames: ["modaBar.0", "modaBar.1"], targetCount: 2).isEmpty)
        let retired: Set<String> = ["modaBar.0", "modaBar.1", "modaBar.2"]
        let occupied = Set(["modaBar.3", "modaBar.4"]).union(retired)
        #expect(StatusStrip.nextAvailableNames(existingNames: occupied, targetCount: occupied.count + 2) == ["modaBar.5", "modaBar.6"])
    }

    @Test
    func selectAnchorAndMarkerPreservesCurrentOrUsesPreferredPositions() {
        let names = ["modaBar.0", "modaBar.1", "modaBar.2", "modaBar.3"]
        let positions: [String: Double] = [
            "modaBar.0": 405,
            "modaBar.1": 406,
            "modaBar.2": 200,
            "modaBar.3": 150,
        ]
        // Preserves valid current anchor and marker regardless of preferred positions.
        let kept = StatusStrip.selectAnchorAndMarker(
            names: names, currentAnchorIndex: 2, currentMarkerIndex: 1, preferredPositions: positions
        )
        #expect(kept.anchorIndex == 2)
        #expect(kept.markerIndex == 1)

        // Fresh launch falls back to smallest preferred position (rightmost) for anchor and largest for marker.
        let fresh = StatusStrip.selectAnchorAndMarker(
            names: names, currentAnchorIndex: nil, currentMarkerIndex: nil, preferredPositions: positions
        )
        #expect(fresh.anchorIndex == 3)
        #expect(fresh.markerIndex == 1)

        // Tie-break prefers lower index for anchor and higher index for marker.
        let tied = StatusStrip.selectAnchorAndMarker(
            names: ["modaBar.0", "modaBar.1", "modaBar.2"],
            currentAnchorIndex: nil, currentMarkerIndex: nil,
            preferredPositions: ["modaBar.0": 300, "modaBar.1": 300, "modaBar.2": 300]
        )
        #expect(tied.anchorIndex == 0)
        #expect(tied.markerIndex == 2)
    }

    @Test
    func foldedDividerOrderSurvivesReplugAndRejectsAmbiguousSlots() {
        // 缩减到入口和分隔线后重新接屏，新增的两项在数组末尾，实际排在分隔线右边。
        let names = ["modaBar.2", "modaBar.0", "modaBar.1", "modaBar.3"]
        func order(_ offsets: [Double], anchor: Int = 0, marker: Int = 1) -> [Int] {
            StatusStrip.preferredDividerOrder(names: names, positions: Dictionary(uniqueKeysWithValues: zip(names, offsets)),
                anchorIndex: anchor, markerIndex: marker)
        }
        #expect(order([405, 408, 406, 407]) == [2, 3, 1])
        #expect(order([405, 408, 407, 406]) == [3, 2, 1])
        #expect(order([405, 408, 407, 407]).isEmpty)
        #expect(order([405, .infinity, 406, 407]).isEmpty)
        #expect(order([405, 408, 406]).isEmpty)
        #expect(order([405, 408, 406, 407], anchor: 2).isEmpty)
        #expect(order([405, 408, 406, 407], marker: 3).isEmpty)
    }

    @Test
    func resolvePositionsForAddedNamesHandlesColdStartAndActualAnchorBase() {
        // Cold start keeps existing saved positions and fills missing slots contiguously from modaBar.0 base.
        let cold = StatusStrip.resolvePositionsForAddedNames(
            ["modaBar.0", "modaBar.1", "modaBar.2", "modaBar.3"],
            isColdStart: true,
            anchorName: nil,
            markerName: nil,
            existingPositions: ["modaBar.0": 310, "modaBar.2": 399],
            defaultBase: 278
        )
        #expect(cold == ["modaBar.1": 311, "modaBar.3": 313])

        // Cold start with high slot indices after repeated retiredNames rotations stays contiguous with base.
        let coldHighSlots = StatusStrip.resolvePositionsForAddedNames(
            ["modaBar.10", "modaBar.11", "modaBar.12"],
            isColdStart: true,
            anchorName: nil,
            markerName: nil,
            existingPositions: ["modaBar.0": 310],
            defaultBase: 278
        )
        #expect(coldHighSlots == ["modaBar.10": 310, "modaBar.11": 311, "modaBar.12": 312])

        // Warm grow uses actual anchor (modaBar.3), not hardcoded modaBar.0, and tightens even previously mid-gap slots next to anchorPos.
        let warm = StatusStrip.resolvePositionsForAddedNames(
            ["modaBar.0", "modaBar.1", "modaBar.2"],
            isColdStart: false,
            anchorName: "modaBar.3",
            markerName: "modaBar.4",
            existingPositions: ["modaBar.0": 90, "modaBar.1": 150, "modaBar.2": 500, "modaBar.3": 120, "modaBar.4": 240],
            defaultBase: 278
        )
        #expect(warm == ["modaBar.0": 121, "modaBar.1": 122, "modaBar.2": 123])

        // Wide gap never interpolates fillers across the whole (anchorPos, markerPos) span.
        let wideGap = StatusStrip.resolvePositionsForAddedNames(
            ["modaBar.1", "modaBar.2"],
            isColdStart: false,
            anchorName: "modaBar.0",
            markerName: "modaBar.3",
            existingPositions: ["modaBar.0": 120, "modaBar.1": 420, "modaBar.2": 650, "modaBar.3": 900],
            defaultBase: 278
        )
        #expect(wideGap == ["modaBar.1": 121, "modaBar.2": 122])

        // Tiny gap subdivides strictly inside (anchorPos, markerPos).
        let tightGap = StatusStrip.resolvePositionsForAddedNames(
            ["modaBar.1", "modaBar.2"],
            isColdStart: false,
            anchorName: "modaBar.0",
            markerName: "modaBar.3",
            existingPositions: ["modaBar.0": 120, "modaBar.3": 121.5],
            defaultBase: 278
        )
        #expect(tightGap == ["modaBar.1": 120.5, "modaBar.2": 121.0])

        // When no valid markerPos > anchorPos exists, fall back to anchorPos + offset.
        let noMarker = StatusStrip.resolvePositionsForAddedNames(
            ["modaBar.0", "modaBar.1"],
            isColdStart: false,
            anchorName: "modaBar.3",
            markerName: nil,
            existingPositions: ["modaBar.0": 40, "modaBar.3": 180],
            defaultBase: 278
        )
        #expect(noMarker == ["modaBar.0": 181, "modaBar.1": 182])
    }

    @Test @MainActor
    func multiRoundShrinkGrowPreventsSyncOrderHijackingOnLeftAndRightDrags() {
        func simulateCycle(
            names: inout [String],
            positions: inout [String: Double],
            anchorName: inout String?,
            markerName: inout String?,
            dragAnchorTo: Double,
            dragMarkerTo: Double
        ) {
            // Shrink 4 -> 2
            let toRemove = StatusStrip.indicesToRemove(
                count: names.count,
                targetCount: 2,
                anchorIndex: anchorName.flatMap { names.firstIndex(of: $0) },
                markerIndex: markerName.flatMap { names.firstIndex(of: $0) }
            )
            for index in toRemove { names.remove(at: index) }
            #expect(names.count == 2)
            if let anchorName { positions[anchorName] = dragAnchorTo }
            if let markerName { positions[markerName] = dragMarkerTo }

            // Grow back 2 -> 4
            let added = StatusStrip.nextAvailableNames(existingNames: Set(names), targetCount: 4)
            let updates = StatusStrip.resolvePositionsForAddedNames(
                added,
                isColdStart: false,
                anchorName: anchorName,
                markerName: markerName,
                existingPositions: positions,
                defaultBase: 278
            )
            for (name, pos) in updates { positions[name] = pos }
            names.append(contentsOf: added)
            #expect(Set(names).count == 4)

            let selection = StatusStrip.selectAnchorAndMarker(
                names: names,
                currentAnchorIndex: anchorName.flatMap { names.firstIndex(of: $0) },
                currentMarkerIndex: markerName.flatMap { names.firstIndex(of: $0) },
                preferredPositions: positions
            )
            anchorName = selection.anchorIndex.map { names[$0] }
            markerName = selection.markerIndex.map { names[$0] }

            // Verify every filler sits strictly between anchor and marker so syncOrder cannot hijack either.
            let anchorPos = anchorName.flatMap { positions[$0] }!
            let markerPos = markerName.flatMap { positions[$0] }!
            for name in added {
                let p = positions[name]!
                #expect(p > anchorPos && p < markerPos)
            }
            // Spaced positions verify ordering without overlap.
            let spaced = names.map { name -> CGRect in
                let x = 1920 - ((positions[name] ?? 0) * 10)
                return CGRect(x: x, y: 0, width: 4, height: 30)
            }
            let order = StatusStrip.rightToLeft(spaced, shown: Array(repeating: true, count: names.count))
            #expect(order.map { names[$0.first!] } == anchorName)
            #expect(order.map { names[$0.last!] } == markerName)
        }

        // Case 1: default order (anchor=modaBar.0, marker=modaBar.3), dragged LEFT (360/365) then RIGHT (100/120).
        var leftNames = ["modaBar.0", "modaBar.1", "modaBar.2", "modaBar.3"]
        var leftPos: [String: Double] = ["modaBar.0": 278, "modaBar.1": 279, "modaBar.2": 280, "modaBar.3": 281]
        var leftAnchor: String? = "modaBar.0"
        var leftMarker: String? = "modaBar.3"
        simulateCycle(names: &leftNames, positions: &leftPos, anchorName: &leftAnchor, markerName: &leftMarker, dragAnchorTo: 360, dragMarkerTo: 365)
        #expect(leftAnchor == "modaBar.0" && leftMarker == "modaBar.3")
        simulateCycle(names: &leftNames, positions: &leftPos, anchorName: &leftAnchor, markerName: &leftMarker, dragAnchorTo: 100, dragMarkerTo: 120)
        #expect(leftAnchor == "modaBar.0" && leftMarker == "modaBar.3")

        // Case 2: dragged anchor=modaBar.3, marker=modaBar.2, dragged RIGHT (100/120) then LEFT (360/365).
        var rightNames = ["modaBar.0", "modaBar.1", "modaBar.2", "modaBar.3"]
        var rightPos: [String: Double] = ["modaBar.0": 405, "modaBar.1": 406, "modaBar.2": 407, "modaBar.3": 408]
        var rightAnchor: String? = "modaBar.3"
        var rightMarker: String? = "modaBar.2"
        simulateCycle(names: &rightNames, positions: &rightPos, anchorName: &rightAnchor, markerName: &rightMarker, dragAnchorTo: 100, dragMarkerTo: 120)
        #expect(rightAnchor == "modaBar.3" && rightMarker == "modaBar.2")
        simulateCycle(names: &rightNames, positions: &rightPos, anchorName: &rightAnchor, markerName: &rightMarker, dragAnchorTo: 360, dragMarkerTo: 365)
        #expect(rightAnchor == "modaBar.3" && rightMarker == "modaBar.2")
    }

    @Test @MainActor
    func nonAnchorButtonInteractionDisabledAndClickFiltersSender() {
        let target = NSObject()
        let action = #selector(NSObject.description)
        let anchorButton = NSButton(frame: CGRect(x: 0, y: 0, width: 16, height: 24))
        let spacerButton = NSButton(frame: CGRect(x: 0, y: 0, width: 608, height: 24))
        let defaultMask = (anchorButton.cell as? NSButtonCell)?.highlightsBy

        StatusStrip.configureButtonInteraction(
            anchorButton,
            clickable: true,
            target: target,
            action: action,
            defaultHighlightsBy: defaultMask
        )
        StatusStrip.configureButtonInteraction(
            spacerButton,
            clickable: false,
            target: nil,
            action: nil,
            defaultHighlightsBy: defaultMask
        )

        #expect(anchorButton.isEnabled)
        #expect(anchorButton.target === target)
        #expect(anchorButton.action == action)
        #expect((anchorButton.cell as? NSButtonCell)?.highlightsBy.isEmpty == false)

        #expect(spacerButton.isEnabled)
        #expect(spacerButton.target == nil)
        #expect(spacerButton.action == nil)
        #expect((spacerButton.cell as? NSButtonCell)?.highlightsBy == [])

        #expect(StatusStrip.shouldHandleClick(sender: anchorButton, anchorButton: anchorButton))
        #expect(!StatusStrip.shouldHandleClick(sender: spacerButton, anchorButton: anchorButton))
        #expect(!StatusStrip.shouldHandleClick(sender: nil, anchorButton: anchorButton))

        // Dynamic anchor swap clears old target/action/highlightsBy and restores defaultHighlightsBy on the new anchor.
        let expectedMask: NSCell.StyleMask = defaultMask ?? [.contentsCellMask, .changeBackgroundCellMask]
        StatusStrip.configureButtonInteraction(
            anchorButton,
            clickable: false,
            target: nil,
            action: nil,
            defaultHighlightsBy: expectedMask
        )
        StatusStrip.configureButtonInteraction(
            spacerButton,
            clickable: true,
            target: target,
            action: action,
            defaultHighlightsBy: expectedMask
        )
        #expect(anchorButton.isEnabled)
        #expect(anchorButton.target == nil)
        #expect(anchorButton.action == nil)
        #expect((anchorButton.cell as? NSButtonCell)?.highlightsBy == [])
        #expect(spacerButton.isEnabled)
        #expect(spacerButton.target === target)
        #expect(spacerButton.action == action)
        #expect((spacerButton.cell as? NSButtonCell)?.highlightsBy == expectedMask)
        #expect(!StatusStrip.shouldHandleClick(sender: anchorButton, anchorButton: spacerButton))
        #expect(StatusStrip.shouldHandleClick(sender: spacerButton, anchorButton: spacerButton))
    }

    @Test func trappedGapDetectionAndCount() {
        func rect(_ x: CGFloat, _ w: CGFloat) -> CGRect { CGRect(x: x, y: 0, width: w, height: 30) }
        // Contiguous 4-item macOS 27 strip: marker(5) + filler(2) + filler(2) + anchor(16) with small system padding.
        #expect(!StatusStrip.hasTrappedGap(
            frames: [rect(1000, 13), rect(1015, 10), rect(1027, 10), rect(1039, 24)],
            anchorIndex: 3, markerIndex: 0, shown: [true, true, true, true]
        ))
        // Single trapped 24pt third-party icon between marker and anchor.
        #expect(StatusStrip.hasTrappedGap(
            frames: [rect(970, 13), rect(1015, 10), rect(1027, 10), rect(1039, 24)],
            anchorIndex: 3, markerIndex: 0, shown: [true, true, true, true]
        ))
        // Large 800pt split matching diagnostics recording.
        #expect(StatusStrip.hasTrappedGap(
            frames: [rect(420, 13), rect(1120, 10), rect(1190, 10), rect(1220, 24)],
            anchorIndex: 3, markerIndex: 0, shown: [true, true, true, true]
        ))
        // Folded 608pt spacer is ignored.
        #expect(!StatusStrip.hasTrappedGap(
            frames: [rect(200, 624), rect(1220, 24)],
            anchorIndex: 1, markerIndex: 0, shown: [true, true]
        ))
        // Unshown item coordinates are untrusted and ignored.
        #expect(!StatusStrip.hasTrappedGap(
            frames: [rect(420, 13), rect(1120, 10), rect(1190, 10), rect(1220, 24)],
            anchorIndex: 3, markerIndex: 0, shown: [false, true, true, true]
        ))
        // Items spanning two top-aligned side-by-side displays must not false-positive.
        #expect(!StatusStrip.hasTrappedGap(
            frames: [rect(1500, 13), rect(2200, 24)],
            anchorIndex: 1, markerIndex: 0, shown: [true, true], screenIDs: ["display-1", "display-2"]
        ))
        #expect(StatusStrip.hasTrappedGap(
            frames: [rect(1500, 13), rect(2200, 24)],
            anchorIndex: 1, markerIndex: 0, shown: [true, true], screenIDs: ["display-1", "display-1"]
        ))

        let el = AXUIElementCreateApplication(getpid())
        let entries = [
            MenuEntry(pid: getpid(), name: "drawer", systemSymbol: nil, frame: rect(300, 24), element: el, isOverflow: false, inDrawer: true),
            MenuEntry(pid: getpid(), name: "trapped1", systemSymbol: nil, frame: rect(500, 24), element: el, isOverflow: false, inDrawer: false),
            MenuEntry(pid: getpid(), name: "trapped2", systemSymbol: nil, frame: rect(900, 24), element: el, isOverflow: false, inDrawer: false),
            MenuEntry(pid: getpid(), name: "overflow", systemSymbol: nil, frame: rect(600, 20), element: el, isOverflow: true, inDrawer: true),
            MenuEntry(pid: getpid(), name: "visible", systemSymbol: nil, frame: rect(1300, 24), element: el, isOverflow: false, inDrawer: false),
        ]
        #expect(StatusStrip.trappedItemCount(entries: entries, markerX: 420, anchorX: 1220) == 2)
    }

    @Test func legacyProjectionDoesNotTrapAnIconNextToTheSecondaryScreenAnchor() throws {
        func screen(_ id: String, width: CGFloat, y: CGFloat) -> Display {
            let frame = CGRect(x: 0, y: y, width: width, height: 1080)
            return Display(id: id, name: id, builtIn: false, frame: frame, visibleFrame: frame,
                           topInset: 0, rightArea: nil, leftArea: nil)
        }
        let main = screen("main", width: 1920, y: 0)
        let second = screen("second", width: 1880, y: -1080)
        let marker = CGRect(x: 1460, y: 1058, width: 21, height: 22)
        let anchor = CGRect(x: 1481, y: 1058, width: 32, height: 22)
        let icon = MenuEntry(pid: getpid(), name: "M", systemSymbol: nil,
                             frame: CGRect(x: 1473, y: 1080, width: 32, height: 22),
                             element: AXUIElementCreateApplication(getpid()), isOverflow: false, inDrawer: false)
        let bounds = try #require(StatusStrip.validatedSplitBoundaries(
            entries: [icon], channel: .windowList, isModern: false, stripFolded: false,
            display: second, displays: [main, second], markerFrame: marker, anchorFrame: anchor, markerVisible: true))
        #expect(bounds == StripSplitMeasurement(markerX: 1430.5, anchorX: 1457))
        #expect(bounds.legacyPlacement(in: [icon], hasGap: false) == .aligned)
        #expect(bounds.legacyPlacement(in: [icon], hasGap: true) == .split(.drawer, 1457))
    }

    @Test func dividerMovesKeepIconsOnTheirSavedSide() {
        func rect(_ x: CGFloat, _ width: CGFloat) -> CGRect { CGRect(x: x, y: 0, width: width, height: 30) }
        let marker = rect(1122, 21)
        let frames = [rect(1336, 32), rect(1318, 18), rect(1242, 18), marker]
        let entries = [("D", 1143), ("V", 1260)].map { key, x in
            MenuEntry(pid: getpid(), name: key, systemSymbol: nil, frame: rect(CGFloat(x), 58),
                      element: AXUIElementCreateApplication(getpid()), isOverflow: false, inDrawer: false, key: key)
        }
        func edge(_ drawer: [String]) -> CGFloat? {
            DividerMove.boundary(for: .drawer, frames: frames, entries: entries,
                                 layout: IconLayout(order: [.drawer: drawer]), marker: marker)
        }
        #expect(edge([]) == 1143)
        #expect(edge(["D", "V"]) == 1336)
        #expect(edge(["D"]) == 1260)
        #expect(DividerMove.plan(frames: frames, boundary: 1260, region: rect(0, 1920)) == [
            DividerMove(index: 3, destinationX: 1240, expectedMinX: 1221),
            DividerMove(index: 1, destinationX: 1262, expectedMinX: 1260),
            DividerMove(index: 0, destinationX: 1280, expectedMinX: 1278),
        ])
        func hiddenEdge(_ hidden: [CGRect]) -> CGFloat? {
            DividerMove.boundary(for: .hidden, frames: hidden, entries: entries,
                                 layout: IconLayout(order: [.drawer: ["D"]]), marker: rect(1221, 21))
        }
        #expect(hiddenEdge([rect(1100, 25)]) == nil)
        #expect(hiddenEdge([rect(1100, 18), rect(1118, 25)]) == nil)
        #expect(hiddenEdge([rect(1100, 18), rect(1343, 25)]) == 1118)
        #expect(hiddenEdge([rect(1343, 25)]) == 1143)
    }

    @Test func restoreMovesACompactHiddenGroupOnlyAcrossAKnownContiguousRun() {
        func rect(_ x: CGFloat, _ width: CGFloat) -> CGRect { CGRect(x: x, y: 0, width: width, height: 30) }
        let frames = [rect(1008, 18), rect(1026, 18), rect(1044, 25)]
        let entries = ["H2", "H3", "H4", "D"].enumerated().map { i, key in
            MenuEntry(pid: getpid(), name: key, systemSymbol: nil, frame: rect(1069 + CGFloat(i * 38), 38),
                      element: AXUIElementCreateApplication(getpid()), isOverflow: false, inDrawer: true, key: key)
        }
        func edge(_ hidden: [String], drawer: [String] = ["D"], markerX: CGFloat = 1279, restoring: Bool = true) -> CGFloat? {
            DividerMove.boundary(for: .hidden, frames: frames, entries: entries,
                                 layout: IconLayout(order: [.hidden: hidden, .drawer: drawer]),
                                 marker: rect(markerX, 21), restoring: restoring)
        }
        #expect(edge(["H2", "H3", "H4"]) == 1183)
        #expect(edge(["H2", "H3", "H4"], markerX: 1183) == 1183)
        #expect(edge(["H2", "H3", "H4"], markerX: 1182.5) == 1182.5)
        #expect(edge(["H2", "H3", "H4"], restoring: false) == nil)
        #expect(edge(["H2", "H4"]) == nil)
        #expect(edge(["H2", "H4"], drawer: ["H3", "D"]) == nil)
        #expect(DividerMove.plan(frames: frames, boundary: 1183, region: rect(0, 1920), group: .hidden) == [
            DividerMove(index: 2, destinationX: 1181, expectedMinX: 1158),
            DividerMove(index: 1, destinationX: 1156, expectedMinX: 1140),
            DividerMove(index: 0, destinationX: 1138, expectedMinX: 1122),
        ])
    }

    @Test @MainActor func onlyOneLeftButtonGestureCanOwnAMenuReorder() throws {
        let clock = ContinuousClock.now
        let source = try #require(CGEventSource(stateID: .privateState))
        var session = MenuDragSession()
        enum Input: Equatable { case app(CGEventType), user(CGEventType) }
        var received = [Input]()
        func record(_ event: CGEvent) {
            let own = event.getIntegerValueField(.eventSourceUserData) == session.tag
            received.append(own ? .app(event.type) : .user(event.type))
        }
        func send(_ type: CGEventType, own: Bool, after ms: Int = 0, at point: CGPoint = .zero) {
            guard let event = CGEvent(mouseEventSource: source, mouseType: type,
                                      mouseCursorPosition: point, mouseButton: .left) else {
                Issue.record("无法创建鼠标事件")
                return
            }
            event.setIntegerValueField(.eventSourceUserData, value: own ? session.tag : 0)
            if session.forward(event, at: clock.advanced(by: .milliseconds(ms)), post: record) { record(event) }
        }
        send(.leftMouseDown, own: false)
        send(.leftMouseDown, own: true)
        send(.leftMouseDragged, own: true)
        send(.leftMouseUp, own: true)
        send(.leftMouseUp, own: false)
        #expect(session.phase == .interrupted)
        #expect(received == [.user(.leftMouseDown), .user(.leftMouseUp)])

        for delay in [20, 305] {
            session = MenuDragSession()
            received.removeAll()
            send(.leftMouseDown, own: true)
            send(.leftMouseDragged, own: true)
            send(.leftMouseDown, own: false, after: delay)
            send(.leftMouseUp, own: true, after: delay + 15)
            #expect(session.restorePoint(original: .zero, release: .zero, cursor: .zero) == nil)
            send(.leftMouseDragged, own: false, after: delay + 30)
            send(.leftMouseUp, own: false, after: delay + 60)
            #expect(session.phase == .released)
            #expect(received == [.app(.leftMouseDown), .app(.leftMouseDragged), .app(.leftMouseUp),
                                 .user(.leftMouseDown), .user(.leftMouseDragged), .user(.leftMouseUp)])
        }

        session = MenuDragSession()
        received.removeAll()
        send(.leftMouseDown, own: true)
        let click = CGPoint(x: 203, y: 708), end = CGPoint(x: 1277, y: 15)
        send(.leftMouseDown, own: false, at: click)
        send(.leftMouseUp, own: false, at: click)
        send(.leftMouseDragged, own: true, after: 301)
        send(.leftMouseUp, own: true, after: 302)
        send(.leftMouseUp, own: true, after: 303)
        #expect(received == [.app(.leftMouseDown), .app(.leftMouseUp), .user(.leftMouseDown), .user(.leftMouseUp)])
        #expect(session.restorePoint(original: .zero, release: end, cursor: end) == click)
        let latest = CGPoint(x: 210, y: 720)
        send(.mouseMoved, own: false, at: latest)
        #expect(received.last == .user(.mouseMoved))
        #expect(session.restorePoint(original: .zero, release: end, cursor: latest) == nil)

        // 硬件点击可跨过程序的松开，按住不动时必须保留原点击坐标。
        session = MenuDragSession()
        send(.leftMouseDown, own: true)
        send(.leftMouseDown, own: false, at: click)
        send(.leftMouseUp, own: true, after: 40, at: end)
        var canReturn = false
        session.whenReleased { _ in canReturn = true }
        #expect(!canReturn)
        send(.leftMouseUp, own: false, after: 720, at: click)
        session.whenReleased { _ in canReturn = true }
        #expect(canReturn)
        #expect(session.restorePoint(original: .zero, release: end, cursor: end) == click)
    }

    @Test @MainActor func dividerMovesStayInsideTheActiveDisplaysStatusRegion() {
        let builtIn = Display(id: "builtin", name: "Mac", builtIn: true,
                              frame: CGRect(x: 1920, y: -124, width: 1470, height: 956),
                              visibleFrame: CGRect(x: 1920, y: -124, width: 1470, height: 923),
                              topInset: 33, rightArea: CGRect(x: 2744, y: 799, width: 646, height: 33), leftArea: nil)
        let region = builtIn.statusRegion(primaryTop: 1080)
        #expect(region == CGRect(x: 2744, y: 248, width: 646, height: 33))
        let anchor = CGRect(x: 3140, y: 248, width: 32, height: 33)
        func plan(_ x: CGFloat, width: CGFloat = 21, edge: CGFloat = 3140) -> [DividerMove] {
            DividerMove.plan(frames: [anchor, CGRect(x: x, y: 248, width: width, height: 33)],
                             boundary: edge, region: region)
        }
        #expect(plan(2930) == [DividerMove(index: 1, destinationX: 3138, expectedMinX: 3119)])
        #expect(plan(2930, edge: 2730).isEmpty)
        #expect(plan(2735).isEmpty)
        #expect(plan(1400).isEmpty)
        #expect(plan(3135).isEmpty)
        #expect(plan(2745, width: 719).isEmpty)
        let removed = CGPoint(x: 3180, y: 264)
        let original = Display(id: "external", name: "External", builtIn: false,
                               frame: CGRect(x: 0, y: 0, width: 1920, height: 1080),
                               visibleFrame: CGRect(x: 0, y: 0, width: 1920, height: 978),
                               topInset: 0, rightArea: nil, leftArea: nil)
        let point = MenuDrag.cancelPoint(removed, from: [original, builtIn], to: [builtIn])
        #expect(point == CGPoint(x: 3180, y: 16.5))
        let old = CGPoint(x: 1425, y: 15)
        let shifted = MenuDrag.cancelPoint(old, from: [original, builtIn], to: [builtIn])
        #expect(shifted.x == builtIn.frame.maxX - (original.frame.maxX - old.x))
        #expect(builtIn.statusRegion(primaryTop: builtIn.frame.maxY).contains(point))
    }

    @Test func recompactedPositionsAndGuardAndDragReference() {
        let names = ["modaBar.0", "modaBar.1", "modaBar.2", "modaBar.3"]
        let aroundAnchor = StatusStrip.recompactedPositions(
            names: names,
            anchorName: "modaBar.0",
            markerName: "modaBar.3",
            reference: .anchor,
            existingPositions: ["modaBar.0": 260, "modaBar.3": 820],
            defaultBase: 278
        )
        #expect(aroundAnchor["modaBar.0"].map { abs($0 - 260.0) < 0.001 } == true)
        #expect(aroundAnchor["modaBar.1"].map { abs($0 - 260.1) < 0.001 } == true)
        #expect(aroundAnchor["modaBar.2"].map { abs($0 - 260.2) < 0.001 } == true)
        #expect(aroundAnchor["modaBar.3"].map { abs($0 - 260.3) < 0.001 } == true)

        let aroundMarker = StatusStrip.recompactedPositions(
            names: names,
            anchorName: "modaBar.0",
            markerName: "modaBar.3",
            reference: .marker,
            existingPositions: ["modaBar.0": 260, "modaBar.3": 820],
            defaultBase: 278
        )
        #expect(aroundMarker["modaBar.0"].map { abs($0 - 819.7) < 0.001 } == true)
        #expect(aroundMarker["modaBar.1"].map { abs($0 - 819.8) < 0.001 } == true)
        #expect(aroundMarker["modaBar.2"].map { abs($0 - 819.9) < 0.001 } == true)
        #expect(aroundMarker["modaBar.3"].map { abs($0 - 820.0) < 0.001 } == true)

        let nearZeroMarker = StatusStrip.recompactedPositions(
            names: names,
            anchorName: "modaBar.0",
            markerName: "modaBar.3",
            reference: .marker,
            existingPositions: ["modaBar.0": 0, "modaBar.3": 0.1],
            defaultBase: 278
        )
        #expect(nearZeroMarker["modaBar.0"].map { abs($0 - 0.0) < 0.001 } == true)
        #expect(nearZeroMarker["modaBar.1"].map { abs($0 - 0.1) < 0.001 } == true)
        #expect(nearZeroMarker["modaBar.2"].map { abs($0 - 0.2) < 0.001 } == true)
        #expect(nearZeroMarker["modaBar.3"].map { abs($0 - 0.3) < 0.001 } == true)

        var guardState = RecompactGuard(cooldown: 5, maxAttempts: 2)
        let a1 = guardState.canAttempt(now: 10)
        let a2 = guardState.canAttempt(now: 12)
        let a3 = guardState.canAttempt(now: 16)
        let a4 = guardState.canAttempt(now: 100)
        #expect(a1)
        #expect(!a2)
        #expect(a3)
        #expect(!a4)
        guardState.reset()
        let a5 = guardState.canAttempt(now: 101)
        #expect(a5)

        // Pre-drag right-edge offsets on a 1920pt display (anchor at midX=1200 -> offset=720, marker at midX=1150 -> offset=770).
        let preOffsets: [String: CGFloat] = ["modaBar.0": 720, "modaBar.3": 770]
        // Drag marker left (offset grows 770 -> 1120).
        #expect(StatusStrip.recompactReferenceAfterDrag(preOffsets: preOffsets, anchorName: "modaBar.0", anchorOffset: 720, markerName: "modaBar.3", markerOffset: 1120) == .marker)
        // Drag anchor right (offset shrinks 720 -> 520).
        #expect(StatusStrip.recompactReferenceAfterDrag(preOffsets: preOffsets, anchorName: "modaBar.0", anchorOffset: 520, markerName: "modaBar.3", markerOffset: 770) == .anchor)
        // Actual post-syncOrder swapped names: marker (modaBar.3) dragged right past anchor (modaBar.0), so syncOrder assigns anchorName="modaBar.3", markerName="modaBar.0".
        #expect(StatusStrip.recompactReferenceAfterDrag(preOffsets: preOffsets, anchorName: "modaBar.3", anchorOffset: 570, markerName: "modaBar.0", markerOffset: 720) == .anchor)
        // Actual post-syncOrder swapped names: anchor (modaBar.0) dragged left past marker (modaBar.3), so syncOrder assigns anchorName="modaBar.3", markerName="modaBar.0".
        #expect(StatusStrip.recompactReferenceAfterDrag(preOffsets: preOffsets, anchorName: "modaBar.3", anchorOffset: 770, markerName: "modaBar.0", markerOffset: 1020) == .marker)
        // Drag third-party icon into gap (neither moved > threshold): defaults to .anchor.
        #expect(StatusStrip.recompactReferenceAfterDrag(preOffsets: preOffsets, anchorName: "modaBar.0", anchorOffset: 719, markerName: "modaBar.3", markerOffset: 771) == .anchor)

        // Cross-display focus switch: display 1 (0..1920) -> display 2 (1920..3840).
        // Anchor stays at right-edge offset 420 (midX 1500 -> 3420); marker moves 120pt left (offset 470 -> 590, midX 1450 -> 3250).
        let display1 = Display(id: "d1", name: "D1", builtIn: false, frame: CGRect(x: 0, y: 0, width: 1920, height: 1080),
                               visibleFrame: CGRect(x: 0, y: 0, width: 1920, height: 1050), topInset: 0, rightArea: nil, leftArea: nil)
        let display2 = Display(id: "d2", name: "D2", builtIn: false, frame: CGRect(x: 1920, y: 0, width: 1920, height: 1080),
                               visibleFrame: CGRect(x: 1920, y: 0, width: 1920, height: 1050), topInset: 0, rightArea: nil, leftArea: nil)
        let displays = [display1, display2]
        let preAnchorOffset = StatusStrip.rightEdgeOffset(of: CGRect(x: 1484, y: 1050, width: 32, height: 30), displays: displays)
        let preMarkerOffset = StatusStrip.rightEdgeOffset(of: CGRect(x: 1440, y: 1050, width: 20, height: 30), displays: displays)
        let liveAnchorOffset = StatusStrip.rightEdgeOffset(of: CGRect(x: 3404, y: 1050, width: 32, height: 30), displays: displays)
        let liveMarkerOffset = StatusStrip.rightEdgeOffset(of: CGRect(x: 3240, y: 1050, width: 20, height: 30), displays: displays)
        #expect(preAnchorOffset == 420 && liveAnchorOffset == 420)
        #expect(preMarkerOffset == 470 && liveMarkerOffset == 590)
        #expect(StatusStrip.recompactReferenceAfterDrag(
            preOffsets: ["modaBar.0": 420, "modaBar.3": 470],
            anchorName: "modaBar.0",
            anchorOffset: liveAnchorOffset,
            markerName: "modaBar.3",
            markerOffset: liveMarkerOffset
        ) == .marker)
        let crossDisplayCalibrated = StatusStrip.calibratedPreferredPosition(
            currentPref: 260.4,
            preDragPref: 260.4,
            preDragOffset: preMarkerOffset,
            liveOffset: liveMarkerOffset,
            fallbackBase: 405
        )
        #expect(abs(crossDisplayCalibrated - 380.4) < 0.01)

        // macOS 27: UserDefaults did not flush after Cmd-drag (currentPref == preDragPref), so add live offset delta.
        let unflushed = StatusStrip.calibratedPreferredPosition(
            currentPref: 260.4,
            preDragPref: 260.4,
            preDragOffset: 406.5,
            liveOffset: 670.5,
            fallbackBase: 405
        )
        #expect(abs(unflushed - 524.4) < 0.01)
        // macOS 15: UserDefaults already flushed (currentPref changed), so trust currentPref without double-counting.
        let flushed = StatusStrip.calibratedPreferredPosition(
            currentPref: 520.0,
            preDragPref: 260.4,
            preDragOffset: 406.5,
            liveOffset: 670.5,
            fallbackBase: 405
        )
        #expect(abs(flushed - 520.0) < 0.01)
        #expect(StatusStrip.calibratedPreferredPosition(currentPref: 260.4, preDragPref: nil, preDragOffset: nil, liveOffset: nil, fallbackBase: 405) == 260.4)
        #expect(StatusStrip.calibratedPreferredPosition(currentPref: nil, preDragPref: nil, preDragOffset: nil, liveOffset: nil, fallbackBase: 405) == 405)
    }

    @Test func validatedSplitBoundariesGatesDegradedChannelsAndGeometry() {
        let d1 = Display(id: "d1", name: "D1", builtIn: false, frame: CGRect(x: 0, y: 0, width: 1920, height: 1080),
                         visibleFrame: CGRect(x: 0, y: 0, width: 1920, height: 1050), topInset: 0, rightArea: nil, leftArea: nil)
        let d2 = Display(id: "d2", name: "D2", builtIn: false, frame: CGRect(x: 1920, y: 0, width: 1920, height: 1080),
                         visibleFrame: CGRect(x: 1920, y: 0, width: 1920, height: 1050), topInset: 0, rightArea: nil, leftArea: nil)
        let el = AXUIElementCreateApplication(getpid())
        let clean = [MenuEntry(pid: getpid(), name: "item", systemSymbol: nil, frame: CGRect(x: 1000, y: 0, width: 24, height: 30), element: el, isOverflow: false, inDrawer: false)]
        let overflow = [MenuEntry(pid: getpid(), name: "", systemSymbol: nil, frame: CGRect(x: 800, y: 0, width: 20, height: 30), element: el, isOverflow: true, inDrawer: true)]
        let obscured = [MenuEntry(pid: getpid(), name: "obs", systemSymbol: nil, frame: CGRect(x: 800, y: 0, width: 20, height: 30), element: el, isOverflow: false, inDrawer: true, obscured: true)]
        let marker = CGRect(x: 1200, y: 1050, width: 21, height: 30)
        let anchor = CGRect(x: 1500, y: 1050, width: 32, height: 30)
        let wideMarker = CGRect(x: 800, y: 1050, width: 608, height: 30)
        let markerOnD2 = CGRect(x: 2400, y: 1050, width: 21, height: 30)

        // Valid clean macOS 27 scan passes.
        let valid = StatusStrip.validatedSplitBoundaries(
            entries: clean, channel: .menuBarAgent, isModern: true, stripFolded: false,
            display: d1, displays: [d1, d2], markerFrame: marker, anchorFrame: anchor, markerVisible: true
        )
        #expect(valid == StripSplitMeasurement(markerX: marker.midX, anchorX: anchor.midX))

        // Degraded or denied channels are rejected on macOS 27; denied rejected on macOS 15; windowList allowed on macOS 15.
        #expect(StatusStrip.validatedSplitBoundaries(entries: clean, channel: .applicationFallback, isModern: true, stripFolded: false, display: d1, displays: [d1], markerFrame: marker, anchorFrame: anchor, markerVisible: true) == nil)
        #expect(StatusStrip.validatedSplitBoundaries(entries: clean, channel: .denied, isModern: true, stripFolded: false, display: d1, displays: [d1], markerFrame: marker, anchorFrame: anchor, markerVisible: true) == nil)
        #expect(StatusStrip.validatedSplitBoundaries(entries: clean, channel: .denied, isModern: false, stripFolded: false, display: d1, displays: [d1], markerFrame: marker, anchorFrame: anchor, markerVisible: true) == nil)
        #expect(StatusStrip.validatedSplitBoundaries(entries: clean, channel: .windowList, isModern: false, stripFolded: false, display: d1, displays: [d1], markerFrame: marker, anchorFrame: anchor, markerVisible: true) != nil)

        // Overflow, obscured, folded strip, wide marker, occluded marker, and cross-display frames are rejected.
        #expect(StatusStrip.validatedSplitBoundaries(entries: overflow, channel: .menuBarAgent, isModern: true, stripFolded: false, display: d1, displays: [d1], markerFrame: marker, anchorFrame: anchor, markerVisible: true) == nil)
        #expect(StatusStrip.validatedSplitBoundaries(entries: obscured, channel: .menuBarAgent, isModern: true, stripFolded: false, display: d1, displays: [d1], markerFrame: marker, anchorFrame: anchor, markerVisible: true) == nil)
        #expect(StatusStrip.validatedSplitBoundaries(entries: clean, channel: .menuBarAgent, isModern: true, stripFolded: true, display: d1, displays: [d1], markerFrame: marker, anchorFrame: anchor, markerVisible: true) == nil)
        #expect(StatusStrip.validatedSplitBoundaries(entries: clean, channel: .menuBarAgent, isModern: true, stripFolded: false, display: d1, displays: [d1], markerFrame: wideMarker, anchorFrame: anchor, markerVisible: true) == nil)
        #expect(StatusStrip.validatedSplitBoundaries(entries: clean, channel: .menuBarAgent, isModern: true, stripFolded: false, display: d1, displays: [d1], markerFrame: marker, anchorFrame: anchor, markerVisible: false) == nil)
        #expect(StatusStrip.validatedSplitBoundaries(entries: clean, channel: .menuBarAgent, isModern: true, stripFolded: false, display: d1, displays: [d1, d2], markerFrame: markerOnD2, anchorFrame: anchor, markerVisible: true) == nil)
    }
}

@MainActor
struct HiddenDividerTests {
    private let screen = Display(id: "wide", name: "外接屏", builtIn: false, frame: CGRect(x: 0, y: 0, width: 1920, height: 1080),
                                 visibleFrame: CGRect(x: 0, y: 0, width: 1920, height: 1050), topInset: 0, rightArea: nil, leftArea: nil)

    @Test func emptySectionDropsDividerOnlyOn27() {
        let modern = DividerPlan(displays: [screen], modern: true)
        #expect(!modern.needsHiddenDivider(showingAll: false, sectionEmpty: true))
        #expect(modern.needsHiddenDivider(showingAll: true, sectionEmpty: true))
        #expect(modern.needsHiddenDivider(showingAll: false, sectionEmpty: false))
        #expect(DividerPlan(displays: [screen], modern: false).needsHiddenDivider(showingAll: false, sectionEmpty: true))
    }

    @Test func sectionStateFollowsLayoutAndManualDrags() throws {
        let name = "modaBar.tests.hidden-divider"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        func organizer(_ order: [MenuSection: [String]]) throws -> MenuOrganizer {
            defaults.removePersistentDomain(forName: name)
            defaults.set(try JSONEncoder().encode(IconLayout(order: order)), forKey: "iconLayout.v1")
            return MenuOrganizer(defaults: defaults)
        }
        // 从未整理过时不知道区内有没有图标，保留分隔项。
        let fresh = try organizer([:])
        #expect(!fresh.strip.hiddenSectionEmpty)
        let used = try organizer([.drawer: ["a/"], .hidden: ["b/"]])
        #expect(!used.strip.hiddenSectionEmpty)
        let empty = try organizer([.drawer: ["a/"], .hidden: []])
        #expect(empty.strip.hiddenSectionEmpty)
        empty.noteManualHidden(true)
        #expect(!empty.strip.hiddenSectionEmpty)
        let relaunched = MenuOrganizer(defaults: defaults)
        #expect(!relaunched.strip.hiddenSectionEmpty)
        empty.noteManualHidden(false)
        #expect(empty.strip.hiddenSectionEmpty)
    }
}
