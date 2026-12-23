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
