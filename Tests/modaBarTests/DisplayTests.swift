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

    @Test func testRoutingFollowsHardware() {
        #expect(desktop.resolve(.automatic) == .inline)
        #expect(notebook.resolve(.automatic) == .panel)
        #expect(notebook.resolve(.automatic, access: .basic) == .inline)
        #expect(notebook.resolve(.automatic, access: .limited) == .inline)
        #expect(notebook.resolve(.panel, access: .basic) == .panel)
        #expect(desktop.resolve(.panel) == .panel)
        #expect(notebook.resolve(.inline) == .inline)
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

    @Test func testSpacerLimitDuringDocking() {
        let mixed = DividerPlan(displays: [notebook, desktop], modern: true)
        #expect(mixed.length + 16 < notebook.frame.width / 2)
        #expect(CGFloat(mixed.count) * mixed.length >= desktop.frame.width - 128)
        #expect(DividerPlan(displays: [desktop], modern: true).count == 2)
        #expect(DividerPlan(displays: [notebook], modern: true).count == 1)
        #expect(DividerPlan(displays: [desktop], modern: false).length > desktop.frame.width)
    }

    @Test func hoverTracksRightEdgeOrCamera() {
        let screens = [desktop, notebook]
        let anchor = CGRect(x: 2244, y: 1410, width: 32, height: 30)
        #expect(desktop.isHoverTarget(CGPoint(x: 2260, y: 1425), anchor: anchor, displays: screens))
        #expect(notebook.isHoverTarget(CGPoint(x: -300, y: 1600), anchor: anchor, displays: screens))
        #expect(notebook.isHoverTarget(CGPoint(x: -756, y: 1583), anchor: nil, displays: screens))
        #expect(!desktop.isHoverTarget(CGPoint(x: 1280, y: 1408), anchor: anchor, displays: screens))
        #expect(!notebook.isHoverTarget(CGPoint(x: -300, y: 1400), anchor: anchor, displays: screens))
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
}
