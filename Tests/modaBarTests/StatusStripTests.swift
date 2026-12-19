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
