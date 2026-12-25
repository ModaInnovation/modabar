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
    func resolvePositionsForAddedNamesHandlesColdStartAndActualAnchorBase() {
        // Cold start keeps existing saved positions and fills missing slots from modaBar.0 base.
        let cold = StatusStrip.resolvePositionsForAddedNames(
            ["modaBar.0", "modaBar.1", "modaBar.2", "modaBar.3"],
            isColdStart: true,
            anchorName: nil,
            markerName: nil,
            existingPositions: ["modaBar.0": 310, "modaBar.2": 399],
            defaultBase: 278
        )
        #expect(cold == ["modaBar.1": 311, "modaBar.3": 313])

        // Warm grow uses actual anchor (modaBar.3), not hardcoded modaBar.0, and interpolates out-of-bounds slots.
        let warm = StatusStrip.resolvePositionsForAddedNames(
            ["modaBar.0", "modaBar.1", "modaBar.2"],
            isColdStart: false,
            anchorName: "modaBar.3",
            markerName: "modaBar.4",
            existingPositions: ["modaBar.0": 90, "modaBar.1": 150, "modaBar.2": 500, "modaBar.3": 120, "modaBar.4": 240],
            defaultBase: 278
        )
        // modaBar.1 (150) is already strictly inside (120, 240), so keep it; rewrite modaBar.0 (90) and modaBar.2 (500).
        #expect(warm["modaBar.1"] == nil)
        #expect(warm["modaBar.0"].map { $0 > 120 && $0 < 240 } == true)
        #expect(warm["modaBar.2"].map { $0 > 120 && $0 < 240 } == true)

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
