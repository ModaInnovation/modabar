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
    }

    @Test func testSpacerLimitDuringDocking() {
        let mixed = DividerPlan(displays: [notebook, desktop], modern: true)
        #expect(mixed.length + 16 < notebook.frame.width / 2)
        #expect(CGFloat(mixed.count) * mixed.length >= desktop.frame.width - 128)
        #expect(DividerPlan(displays: [desktop], modern: true).count == 2)
        #expect(DividerPlan(displays: [notebook], modern: true).count == 1)
        #expect(DividerPlan(displays: [desktop], modern: false).length > desktop.frame.width)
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
