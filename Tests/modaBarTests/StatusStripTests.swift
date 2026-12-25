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
    func simulatedTwoToOneToTwoShrinkGrowPreservesDraggedAnchorAndMarker() {
        var names = ["modaBar.0", "modaBar.1", "modaBar.2", "modaBar.3"]
        var anchorName: String? = "modaBar.3"
        var markerName: String? = "modaBar.2"

        // Shrink 4 -> 2
        let toRemove = StatusStrip.indicesToRemove(
            count: names.count,
            targetCount: 2,
            anchorIndex: anchorName.flatMap { names.firstIndex(of: $0) },
            markerIndex: markerName.flatMap { names.firstIndex(of: $0) }
        )
        for index in toRemove { names.remove(at: index) }
        #expect(names == ["modaBar.2", "modaBar.3"])

        // Grow back 2 -> 4
        let added = StatusStrip.nextAvailableNames(existingNames: Set(names), targetCount: 4)
        names.append(contentsOf: added)
        #expect(Set(names).count == 4)
        let selection = StatusStrip.selectAnchorAndMarker(
            names: names,
            currentAnchorIndex: anchorName.flatMap { names.firstIndex(of: $0) },
            currentMarkerIndex: markerName.flatMap { names.firstIndex(of: $0) },
            preferredPositions: ["modaBar.0": 405, "modaBar.1": 406, "modaBar.2": 120, "modaBar.3": 100]
        )
        anchorName = selection.anchorIndex.map { names[$0] }
        markerName = selection.markerIndex.map { names[$0] }
        #expect(anchorName == "modaBar.3")
        #expect(markerName == "modaBar.2")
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
