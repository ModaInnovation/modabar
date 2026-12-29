import AppKit
import Testing
@testable import modaBar

struct DrawerTests {
    @Test func expandedScanUsesCoherentLocalDividerFrames() throws {
        func rect(_ x: CGFloat, _ width: CGFloat) -> CGRect {
            CGRect(x: x, y: 0, width: width, height: 30)
        }
        let main = [rect(1386, 18), rect(1404, 32), rect(1347, 21), rect(1368, 18)]
        let hidden = [rect(1150, 25), rect(1114, 18), rect(1132, 18)]
        let measured = try #require(MenuReader.expandedBoundaries(main: main, hidden: hidden))
        let sections = [905, 1095, 1204, 1328, 1455].map {
            MenuSection.location(x: CGFloat($0), divider: measured.divider, hidden: measured.hidden)
        }
        #expect(sections == [.hidden, .hidden, .drawer, .drawer, .visible])
        #expect(MenuReader.expandedBoundaries(main: main, hidden: [])?.divider == 1357.5)
        #expect(MenuReader.expandedBoundaries(main: main, hidden: Array(hidden.dropFirst())) == nil)
        #expect(MenuReader.expandedBoundaries(main: [rect(201, 959), rect(1404, 32)], hidden: []) == nil)
        #expect(MenuReader.expandedBoundaries(main: [rect(1386, 24), rect(1404, 32)], hidden: []) == nil)
        #expect(MenuReader.expandedBoundaries(main: main, hidden: hidden.map { $0.offsetBy(dx: 0, dy: -124) }) == nil)
    }

    @Test func snapshotRetainsOnlyMatchingArtworkAndLiveProcesses() throws {
        func item(_ pid: pid_t, _ key: String) -> MenuEntry {
            MenuEntry(pid: pid, name: key, systemSymbol: nil, frame: .zero,
                      element: AXUIElementCreateApplication(pid), isOverflow: false,
                      inDrawer: true, key: key, canMove: true)
        }
        let context = try #require(CGContext(data: nil, width: 36, height: 30, bitsPerComponent: 8,
                                           bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                           bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.fill(CGRect(x: 12, y: 6, width: 8, height: 18))
        let pixels = try #require(context.makeImage())
        let art = try #require(MenuArtwork(pixels: pixels, size: CGSize(width: 36, height: 30)))
        let first = item(100, "app/first")
        let refreshed = item(100, "app/first")
        let second = item(100, "app/second")
        let other = item(101, "other/item")
        var snapshot = DrawerSnapshot()
        snapshot.update([first, second], images: [first.id: art])
        snapshot.update([second, refreshed, other])
        #expect(snapshot.images.count == 1)
        #expect(snapshot.images[refreshed.id] != nil)
        let changed = snapshot.removeExitedProcesses([100, 101])
        #expect(!changed)
        #expect(snapshot.hasCurrentPositions)
        let removed = snapshot.removeExitedProcesses([101])
        #expect(removed)
        #expect(!snapshot.hasCurrentPositions)
        #expect(snapshot.entries.map(\.id) == [other.id])
        #expect(snapshot.images.isEmpty)
        snapshot.update([first], images: [first.id: art])
        snapshot.update([item(102, first.key)])
        #expect(snapshot.images.isEmpty)
    }

    @Test func partialReadsKeepHiddenItemsSearchableWithoutExposingThem() {
        var snapshot = DrawerSnapshot()
        let item = MenuEntry(pid: 50, name: "工具", systemSymbol: nil, frame: .zero,
                             element: AXUIElementCreateApplication(50), isOverflow: false, inDrawer: true, key: "app/tool")
        var hidden = item
        hidden.key = "app/secret"
        hidden.alwaysHidden = true
        snapshot.update([hidden, item])
        snapshot.update([item], includesHidden: false)
        #expect(snapshot.entries.map(\.key) == ["app/tool", "app/secret"])
        #expect(snapshot.entries.filter(\.showsInDrawer).map(\.key) == ["app/tool"])
        snapshot.update([])
        #expect(snapshot.entries.count == 2)
        snapshot.update([item])
        #expect(snapshot.entries.count == 1)
    }

    @Test func recreatedItemsRequireUniqueStableIdentityAndSection() {
        func entry(_ key: String, pid: pid_t, proxy: pid_t) -> MenuEntry {
            MenuEntry(pid: pid, name: key, systemSymbol: nil, frame: .zero, element: AXUIElementCreateApplication(proxy),
                      isOverflow: false, inDrawer: true, key: key)
        }
        let original = entry("/first", pid: 50, proxy: 50)
        let rebuilt = entry("/first", pid: 50, proxy: 51)
        let sibling = entry("/second", pid: 50, proxy: 52)
        let restarted = entry("/first", pid: 53, proxy: 53)
        #expect(original.drawerTarget(in: [restarted, sibling, rebuilt])?.id == rebuilt.id)
        #expect(original.drawerTarget(in: [restarted, sibling]) == nil)
        #expect(original.drawerTarget(in: [rebuilt, rebuilt]) == nil)
        var ambiguous = rebuilt
        ambiguous.ambiguous = true
        #expect(original.drawerTarget(in: [ambiguous]) == nil)
        var hidden = rebuilt
        hidden.alwaysHidden = true
        #expect(original.drawerTarget(in: [hidden]) == nil)
    }

    @Test func layoutRemembersTheLastGridWidth() {
        var layout = DrawerLayout(stored: nil)
        #expect(layout.columns == nil)
        layout.multiline = true
        #expect(layout.columns == 5)
        layout.count = 10
        #expect(DrawerLayout(stored: layout.stored).columns == 10)
        layout.multiline = false
        let saved = DrawerLayout(stored: layout.stored)
        #expect(saved.columns == nil && saved.count == 10)
        #expect(DrawerLayout(stored: Int.min).count == 5)
    }

    @Test func gridKeepsButtonsAlignedAndHandlesIncompleteRows() {
        for columns in [5, 10] {
            let grid = DrawerGrid(count: 31, columns: columns, favorites: 2, bounds: CGSize(width: 1400, height: 900))
            #expect(grid.columns == columns)
            #expect(grid.rows == 30 / columns + 1)
            #expect(grid.cell(columns).minY == grid.cell(0).maxY)
            #expect(grid.cell(30).minX == 0)
            #expect(grid.neighbor(0, key: 126) == 30)
            #expect(grid.neighbor(30, key: 125) == 0)
            #expect(grid.neighbor(29, key: 125) == 30)
            #expect(grid.neighbor(30, key: 124) == 0)
            #expect(grid.neighbor(nil, key: 124) == 0)
        }
    }

    @Test func compactGridPreservesColumnsAndNavigation() {
        let bounds = CGSize(width: 1440, height: 900)
        for columns in [5, 10] {
            let saved = DrawerLayout(stored: columns)
            #expect(!saved.compact)
            let full = DrawerGrid(count: 31, columns: columns, favorites: 2, bounds: bounds)
            let compact = DrawerGrid(count: 31, columns: columns, favorites: 2, bounds: bounds, compact: true)
            #expect(compact.columns == full.columns && compact.rows == full.rows)
            #expect(compact.size.width < full.size.width && compact.size.height < full.size.height)
            #expect(compact.cell(columns).minY == compact.cell(0).maxY)
            #expect(compact.neighbor(0, key: 125) == columns)
            #expect(compact.cell(30).minX == 0)
        }
    }

    @Test func croppedNeighborIsRejectedBeforeCaching() throws {
        let size = CGSize(width: 36, height: 30)
        let ctx = try #require(CGContext(data: nil, width: 36, height: 30, bitsPerComponent: 8,
                                        bytesPerRow: 144, space: CGColorSpaceCreateDeviceRGB(),
                                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        ctx.setFillColor(CGColor.white)
        ctx.fill(CGRect(x: 0, y: 5, width: 9, height: 20))
        let clipped = try #require(ctx.makeImage())
        #expect(MenuArtwork(pixels: clipped, size: size) == nil)
    }

    @Test func gridFitsSmallDisplaysWithIndependentlyPinnedRows() {
        let bounds = CGSize(width: 404, height: 303)
        let grid = DrawerGrid(count: 53, columns: 10, favorites: 7, bounds: bounds)
        #expect(grid.columns == 5)
        #expect(grid.pinnedRows == 2)
        #expect(grid.size.width <= bounds.width && grid.size.height <= bounds.height)
        #expect(grid.cell(10).minY == 0)
        #expect(grid.visibleRows < grid.rows)
        for i in 0..<grid.count {
            for key: UInt16 in [123, 124, 125, 126] {
                #expect((0..<grid.count).contains(grid.neighbor(i, key: key) ?? -1))
            }
        }
    }

    @Test func onlyCaptureWhenOriginalsAreSelectedAndAuthorized() {
        #expect(MenuIconStyle.menuBar.usesOriginals(canCapture: true))
        #expect(MenuIconStyle.monochrome.usesOriginals(canCapture: true))
        #expect(!MenuIconStyle.menuBar.usesOriginals(canCapture: false))
        #expect(!MenuIconStyle.application.usesOriginals(canCapture: true))
        #expect(!MenuIconStyle.application.usesOriginals(canCapture: false))
    }

    @Test func compositeMenuBarArtworkRemovesDesktopBackground() throws {
        let context = try #require(CGContext(data: nil, width: 40, height: 30, bitsPerComponent: 8,
                                            bytesPerRow: 160, space: CGColorSpaceCreateDeviceRGB(),
                                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(red: 0.18, green: 0.42, blue: 0.62, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 40, height: 30))
        context.setFillColor(CGColor.white)
        context.fill(CGRect(x: 14, y: 6, width: 12, height: 18))
        let source = try #require(context.makeImage())
        let artwork = try #require(MenuArtwork(pixels: source, size: CGSize(width: 20, height: 15), composite: true))
        let image = try #require(artwork.image.cgImage(forProposedRect: nil, context: nil, hints: nil))
        let rep = NSBitmapImageRep(cgImage: image)
        #expect(rep.colorAt(x: 0, y: 0)?.alphaComponent == 0)
        #expect(rep.colorAt(x: image.width / 2, y: image.height / 2)?.alphaComponent ?? 0 > 0.8)
    }

    @Test func artworkUsesVisiblePixelsAndRejectsEmptyCrops() throws {
        let size = CGSize(width: 36, height: 30)
        let context = try #require(CGContext(data: nil, width: 36, height: 30, bitsPerComponent: 8,
                                            bytesPerRow: 144, space: CGColorSpaceCreateDeviceRGB(),
                                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        func artwork() throws -> MenuArtwork? {
            let pixels = try #require(context.makeImage())
            return MenuArtwork(pixels: pixels, size: size)
        }
        #expect(try artwork() == nil)
        let stroke = CGRect(x: 12, y: 6, width: 4, height: 18)
        context.setFillColor(CGColor.white)
        context.fill(stroke)
        #expect(try artwork()?.lightGlyph == true)
        context.setFillColor(CGColor.black)
        context.fill(stroke)
        #expect(try artwork()?.lightGlyph == false)
    }

    @Test func clickCarriesOnlySupportedModifiers() {
        let left = MenuClickIntent(right: false, modifiers: [.option, .shift, .command])
        #expect(!left.right)
        #expect(left.flags == [.maskAlternate, .maskShift])
        #expect(left.matchesHeldKeys([.maskAlternate, .maskShift, .maskAlphaShift]))
        #expect(!left.matchesHeldKeys([.maskAlternate]))
        #expect(!left.matchesHeldKeys([]))
        #expect(!MenuClickIntent(right: false).matchesHeldKeys(.maskShift))
        #expect(MenuClickIntent(right: false, modifiers: .control).right)
        #expect(MenuClickIntent(right: true, modifiers: .option).flags == .maskAlternate)
    }

    @Test func picksCurrentReadingAndPreservesRateDirection() {
        #expect(StatModule.sensors.reading(from: "CPU 55°") == "55°")
        #expect(StatModule.cpu.reading(from: "CPU 38%") == "38%")
        #expect(StatModule.memory.reading(from: "内存压力 46％") == "46％")
        #expect(StatModule.battery.reading(from: "Battery: 80%, Not Charging. Magic Trackpad: 100%.") == "80%")
        #expect(StatModule.weather.reading(from: "Currently -5° and 小雪. High of 3°.") == "-5°")
        #expect(StatModule.disks.reading(from: "Macintosh HD. 230.5 GB available") == "230.5GB")
        #expect(StatModule.network.reading(from: "Upload 16.6 MB/s, Download 0 KB/s") == "↑ 16.6MB/s\n↓ 0KB/s")
        #expect(StatModule.network.reading(from: "下载 72 KB/s，上传 1.2 MB/s") == "↑ 1.2MB/s\n↓ 72KB/s")
        #expect(StatModule.cpu.reading(from: "CPU") == "")
    }

    @Test func otherAppsOnlyShowCompactMeasurements() {
        #expect(LiveReading.metric("03:06:15") == "03:06:15")
        #expect(LiveReading.metric("↓ 1.2 MB/s") == "↓ 1.2 MB/s")
        #expect(LiveReading.metric("83%") == "83%")
        #expect(LiveReading.metric("会议 03:06") == nil)
        #expect(LiveReading.metric("验证码 123456") == nil)
    }

    @Test func resolvesOnlyTheRequestedModuleOfTheSameProcess() {
        func item(_ pid: pid_t, _ module: StatModule, _ value: String, drawer: Bool = true) -> MenuEntry {
            MenuEntry(pid: pid, name: module.label, systemSymbol: module.symbol, frame: .zero,
                      element: AXUIElementCreateApplication(pid), isOverflow: false, inDrawer: drawer,
                      key: module.rawValue, canMove: true, detail: value, stat: module)
        }
        let original = item(42, .cpu, "CPU 80%")
        let cpu = item(42, .cpu, "CPU 10%")
        let sensors = item(42, .sensors, "CPU 60°")
        let restarted = item(43, .cpu, "CPU 17%")
        #expect(original.drawerTarget(in: [sensors, cpu, restarted])?.id == cpu.id)
        #expect(original.drawerTarget(in: [sensors, restarted]) == nil)
        #expect(original.drawerTarget(in: [item(42, .cpu, "CPU 45%", drawer: false)]) == nil)
        var hidden = cpu
        hidden.alwaysHidden = true
        #expect(original.drawerTarget(in: [hidden]) == nil)
    }

    @Test func tracksSystemMenusAndAttachedPanels() {
        let region = CGRect(x: 0, y: 0, width: 2560, height: 30)
        let panel = CGRect(x: 1802, y: 32, width: 301, height: 543)
        let owner = getpid() + 1
        #expect(MenuTracking.isMenu(layer: 24, owner: owner, target: owner, frame: panel, region: region))
        #expect(MenuTracking.isMenu(layer: 101, owner: owner + 1, target: owner, frame: panel, region: region))
        #expect(!MenuTracking.isMenu(layer: 24, owner: owner + 1, target: owner, frame: panel, region: region))
        #expect(!MenuTracking.isMenu(layer: 0, owner: owner, target: owner, frame: panel.offsetBy(dx: 0, dy: 300), region: region))
        #expect(!MenuTracking.isMenu(layer: 101, owner: getpid(), target: owner, frame: panel, region: region))
    }

    private func window(_ layer: Int, _ owner: pid_t, _ frame: CGRect) -> [String: Any] {
        [kCGWindowLayer as String: layer, kCGWindowOwnerPID as String: owner,
         kCGWindowBounds as String: frame.dictionaryRepresentation]
    }

    @Test func clickInsideItemMenuIsNotAnOutsideClick() {
        let region = CGRect(x: 0, y: 0, width: 1440, height: 24)
        let app = getpid() + 1, other = getpid() + 2
        let point = CGPoint(x: 300, y: 40)
        func hit(_ layer: Int, _ owner: pid_t, _ frame: CGRect, owners: Set<pid_t>? = nil) -> Bool {
            MenuTracking.menuContains(point, windows: [window(layer, owner, frame)], owners: owners ?? [app], region: region)
        }
        let menu = CGRect(x: 250, y: 24, width: 100, height: 50)
        let popover = CGRect(x: 250, y: 23, width: 146, height: 106)
        // 普通菜单可能由系统进程托管，不要求属于已知图标。弹窗的实测层级为 25，紧贴菜单栏下沿。
        #expect(hit(101, app, menu))
        #expect(hit(101, other, menu))
        #expect(hit(25, app, popover))
        #expect(!hit(25, other, popover))
        // 未读取到图标列表时仍能识别普通菜单，弹窗无法确认归属。
        #expect(hit(101, app, menu, owners: []))
        #expect(!hit(25, app, popover, owners: []))
        // 点在菜单外、同一应用的普通窗口、modaBar 自己的窗口，仍按菜单栏外点击处理。
        #expect(!hit(101, app, menu.offsetBy(dx: 200, dy: 0)))
        #expect(!hit(0, app, CGRect(x: 0, y: 24, width: 1440, height: 800)))
        #expect(!hit(101, getpid(), menu, owners: [getpid()]))
        // 盖住菜单栏的全屏浮层不是菜单，不论属于哪个应用。
        let overlay = CGRect(x: 0, y: 0, width: 1440, height: 900)
        #expect(!hit(101, other, overlay))
        #expect(!hit(25, app, overlay))
    }

    @Test func itemMenuDetectionSeparatesSubmenusFromDetachedPanels() {
        let region = CGRect(x: 0, y: 0, width: 1440, height: 24)
        let app = getpid() + 1
        let point = CGPoint(x: 500, y: 300)
        func hit(_ layer: Int, top: CGFloat) -> Bool {
            let frame = CGRect(x: 450, y: top, width: 200, height: 400)
            return MenuTracking.menuContains(point, windows: [window(layer, app, frame)], owners: [app], region: region)
        }
        // 子菜单可以离菜单栏很远，自绘面板必须靠近菜单栏。
        #expect(hit(101, top: 250))
        #expect(hit(25, top: 103))
        #expect(!hit(25, top: 104))
    }

    @Test func itemMenuDetectionScansAllWindowsAndSkipsIncompleteOnes() {
        let region = CGRect(x: 0, y: 0, width: 1440, height: 24)
        let app = getpid() + 1
        let point = CGPoint(x: 300, y: 40)
        let menu = window(101, app, CGRect(x: 250, y: 24, width: 100, height: 50))
        let desktop = window(0, app + 1, CGRect(x: 0, y: 0, width: 1440, height: 900))
        let incomplete = [kCGWindowLayer, kCGWindowOwnerPID, kCGWindowBounds].map { key in
            menu.filter { $0.key != key as String }
        }
        func hit(_ windows: [[String: Any]]) -> Bool {
            MenuTracking.menuContains(point, windows: windows, owners: [app], region: region)
        }
        #expect(!hit([]))
        #expect(!hit([desktop]))
        #expect(!hit(incomplete))
        #expect(hit(incomplete + [desktop, menu]))
    }

    @Test func itemMenuDetectionConvertsPointerOnEveryDisplay() {
        func display(_ id: String, _ frame: CGRect, inset: CGFloat = 0) -> Display {
            Display(id: id, name: id, builtIn: inset > 0, frame: frame,
                    visibleFrame: CGRect(x: frame.minX, y: frame.minY, width: frame.width, height: frame.height - max(24, inset)),
                    topInset: inset, rightArea: nil, leftArea: nil)
        }
        // 主屏带刘海，其余屏幕分别在左上方和下方。
        let displays = [display("primary", CGRect(x: 0, y: 0, width: 1512, height: 982), inset: 38),
                        display("left", CGRect(x: -1920, y: 400, width: 1920, height: 1080)),
                        display("below", CGRect(x: 0, y: -1080, width: 1920, height: 1080))]
        let app = getpid() + 1
        for display in displays {
            let bar = display.quartzBar(primaryTop: 982)
            let menu = CGRect(x: bar.minX + 300, y: bar.maxY, width: 100, height: 60)
            func hit(_ layer: Int, below distance: CGFloat) -> Bool {
                let pointer = CGPoint(x: menu.midX, y: display.frame.maxY - display.barHeight - distance)
                return MenuTracking.menuContains(pointer: pointer, displays: displays, windows: [window(layer, app, menu)], owners: [app])
            }
            #expect(hit(101, below: 30), "\(display.id)")
            #expect(hit(25, below: 30), "\(display.id)")
            #expect(!hit(101, below: 90), "\(display.id)")
        }
        let everywhere = [window(101, app, CGRect(x: -9000, y: 100, width: 18000, height: 9000))]
        #expect(!MenuTracking.menuContains(pointer: CGPoint(x: 5000, y: 100), displays: displays, windows: everywhere, owners: [app]))
        #expect(!MenuTracking.menuContains(pointer: CGPoint(x: 300, y: 100), displays: [], windows: everywhere, owners: [app]))
    }

    @Test func openMenuDetectionRecognizesAnchoredPopoversAcrossDisplaysAndRejectsOverlays() {
        func display(_ id: String, _ frame: CGRect, inset: CGFloat = 0) -> Display {
            Display(id: id, name: id, builtIn: inset > 0, frame: frame,
                    visibleFrame: CGRect(x: frame.minX, y: frame.minY, width: frame.width, height: frame.height - max(24, inset)),
                    topInset: inset, rightArea: nil, leftArea: nil)
        }
        let primaryTop: CGFloat = 982
        let displays = [
            display("primary", CGRect(x: 0, y: 0, width: 1512, height: 982), inset: 38),
            display("left", CGRect(x: -1920, y: 400, width: 1920, height: 1080)),
            display("above", CGRect(x: 0, y: 982, width: 1920, height: 1080)),
            display("below", CGRect(x: 0, y: -1080, width: 1920, height: 1080)),
        ]
        let owner = getpid() + 10
        let other = getpid() + 11

        for display in displays {
            let bar = display.quartzBar(primaryTop: primaryTop)
            let screen = display.quartzFrame(primaryTop: primaryTop)
            let popover = CGRect(x: bar.minX + 300, y: bar.maxY, width: 220, height: 260)
            let edgePopover = CGRect(x: bar.minX + 300, y: bar.maxY + 24, width: 220, height: 180)
            let detached = CGRect(x: bar.minX + 300, y: bar.maxY + 25, width: 220, height: 180)
            let farDetached = CGRect(x: bar.minX + 300, y: bar.maxY + 79, width: 220, height: 180)
            let statusItem = CGRect(x: bar.minX + 300, y: bar.minY, width: 28, height: bar.height)
            let nearFullWidth = CGRect(x: bar.minX + 40, y: bar.maxY, width: bar.width * 0.8, height: 120)
            let fullWidthBar = CGRect(x: bar.minX, y: bar.maxY, width: bar.width, height: 48)
            let oversizedHeight = CGRect(x: bar.minX + 300, y: bar.maxY, width: 220, height: screen.height * 0.9)
            let overlay = screen

            #expect(MenuTracking.hasOpenMenu(displays: displays, windows: [window(25, owner, popover)], owners: [owner]), "\(display.id) layer 25")
            #expect(MenuTracking.hasOpenMenu(displays: displays, windows: [window(24, owner, popover)], owners: [owner]), "\(display.id) layer 24")
            #expect(MenuTracking.hasOpenMenu(displays: displays, windows: [window(25, owner, edgePopover)], owners: [owner]), "\(display.id) edge")
            #expect(MenuTracking.hasOpenMenu(displays: displays, windows: [window(101, other, popover)], owners: []), "\(display.id) standard menu")

            #expect(!MenuTracking.hasOpenMenu(displays: displays, windows: [window(3, owner, popover)], owners: [owner]), "\(display.id) layer 3")
            #expect(!MenuTracking.hasOpenMenu(displays: displays, windows: [window(8, owner, popover)], owners: [owner]), "\(display.id) layer 8")
            #expect(!MenuTracking.hasOpenMenu(displays: displays, windows: [window(102, other, popover)], owners: [owner]), "\(display.id) layer 102")
            #expect(!MenuTracking.hasOpenMenu(displays: displays, windows: [window(25, other, popover)], owners: [owner]), "\(display.id) non-owner")
            #expect(!MenuTracking.hasOpenMenu(displays: displays, windows: [window(25, owner, detached)], owners: [owner]), "\(display.id) detached")
            #expect(!MenuTracking.hasOpenMenu(displays: displays, windows: [window(25, owner, farDetached)], owners: [owner]), "\(display.id) far detached")
            #expect(!MenuTracking.hasOpenMenu(displays: displays, windows: [window(25, owner, statusItem)], owners: [owner]), "\(display.id) status item")
            #expect(!MenuTracking.hasOpenMenu(displays: displays, windows: [window(25, owner, nearFullWidth)], owners: [owner]), "\(display.id) near full width")
            #expect(!MenuTracking.hasOpenMenu(displays: displays, windows: [window(25, owner, fullWidthBar)], owners: [owner]), "\(display.id) full width")
            #expect(!MenuTracking.hasOpenMenu(displays: displays, windows: [window(25, owner, oversizedHeight)], owners: [owner]), "\(display.id) oversized height")
            #expect(!MenuTracking.hasOpenMenu(displays: displays, windows: [window(0, owner, popover)], owners: [owner]), "\(display.id) ordinary window")
            #expect(!MenuTracking.hasOpenMenu(displays: displays, windows: [window(25, owner, overlay)], owners: [owner]), "\(display.id) overlay")
            #expect(!MenuTracking.hasOpenMenu(displays: displays, windows: [window(25, getpid(), popover)], owners: [getpid()]), "\(display.id) self")

            var invisible = window(25, owner, popover)
            invisible[kCGWindowAlpha as String] = 0.0
            #expect(!MenuTracking.hasOpenMenu(displays: displays, windows: [invisible], owners: [owner]), "\(display.id) zero alpha")
        }

        let primaryPopover = window(25, owner, CGRect(x: 300, y: 38, width: 220, height: 260))
        #expect(!MenuTracking.hasOpenMenu(displays: [], windows: [primaryPopover], owners: [owner]))
    }

    @Test func artworkFrameToleranceAllowsMinorMenuBarHeightDrift() {
        let bar = CGRect(x: 0, y: 0, width: 2560, height: 24)
        #expect(MenuArtwork.isFrameInBar(CGRect(x: 2000, y: 0, width: 24, height: 24), region: bar))
        #expect(MenuArtwork.isFrameInBar(CGRect(x: 2000, y: 0, width: 24, height: 25), region: bar))
        #expect(MenuArtwork.isFrameInBar(CGRect(x: 2000, y: -1, width: 24, height: 25), region: bar))
        #expect(!MenuArtwork.isFrameInBar(CGRect(x: 2000, y: -1, width: 24, height: 29), region: bar))
        #expect(!MenuArtwork.isFrameInBar(CGRect(x: 2000, y: 23, width: 24, height: 20), region: bar))
        #expect(!MenuArtwork.isFrameInBar(CGRect(x: 2000, y: 0, width: 4, height: 24), region: bar))

        let portraitBar = CGRect(x: 2560, y: -560, width: 1440, height: 25)
        #expect(MenuArtwork.isFrameInBar(CGRect(x: 3400, y: -561, width: 28, height: 27), region: portraitBar))
        #expect(!MenuArtwork.isFrameInBar(CGRect(x: 2000, y: -560, width: 28, height: 25), region: portraitBar))
    }

    @Test func unnamedSingleIconRebindsAcrossNameChangeWithoutMisbindingMultiIconApps() {
        func entry(_ key: String, name: String, pid: pid_t = 50, proxy: pid_t = 50,
                   section: MenuSection = .drawer, isSystem: Bool = false, canMove: Bool = true) -> MenuEntry {
            var item = MenuEntry(pid: pid, name: name, systemSymbol: nil, frame: .zero,
                                 element: AXUIElementCreateApplication(proxy), isOverflow: false,
                                 inDrawer: section != .visible, key: key, isSystem: isSystem, canMove: canMove)
            item.alwaysHidden = section == .hidden
            return item
        }

        let orca = entry("com.stablyai.orca.menu-bar/", name: "Orca", proxy: 50)
        let orcaRebound = entry("com.stablyai.orca.menu-bar/", name: "Orca · 2", proxy: 51)
        #expect(orca.drawerTarget(in: [orcaRebound])?.id == orcaRebound.id)

        // Two unnamed icons in drawer must never rebind across name change.
        let dupA = entry("com.stablyai.orca.menu-bar/", name: "Orca · A", proxy: 51)
        let dupB = entry("com.stablyai.orca.menu-bar/", name: "Orca · B", proxy: 52)
        #expect(orca.drawerTarget(in: [dupA, dupB]) == nil)

        // One unnamed + one named sibling in the same section must not rebind on name mismatch.
        let siblingNamed = entry("com.stablyai.orca.menu-bar/other", name: "Other", proxy: 52)
        #expect(orca.drawerTarget(in: [orcaRebound, siblingNamed]) == nil)

        // One unnamed in drawer + one unnamed in visible must not rebind on name mismatch.
        let otherVisible = entry("com.stablyai.orca.menu-bar/", name: "Orca · V", proxy: 53, section: .visible)
        #expect(orca.drawerTarget(in: [orcaRebound, otherVisible]) == nil)

        // Empty bundle prefix, system item, and different key suffix must all reject.
        let emptyBundle = entry("/", name: "Old", proxy: 50)
        let emptyBundleRebound = entry("/", name: "New", proxy: 51)
        #expect(emptyBundle.drawerTarget(in: [emptyBundleRebound]) == nil)

        let systemUnnamed = entry("com.apple.system/", name: "Old", proxy: 50, isSystem: true, canMove: false)
        let systemRebound = entry("com.apple.system/", name: "New", proxy: 51, isSystem: true, canMove: false)
        #expect(systemUnnamed.drawerTarget(in: [systemRebound]) == nil)

        #expect(orca.drawerTarget(in: [siblingNamed]) == nil)

        let collapsedOverflow = MenuEntry(pid: 1, name: "更多图标", systemSymbol: "chevron.left.2",
                                          frame: CGRect(x: 80, y: 0, width: 20, height: 24),
                                          element: AXUIElementCreateApplication(1), isOverflow: true,
                                          inDrawer: true, overflowExpanded: false)
        var expandedOverflow = collapsedOverflow
        expandedOverflow.overflowExpanded = true

        // Collapsed overflow must block unnamed cross-name rebinding so overflow.reveal runs first.
        #expect(orca.drawerTarget(in: [collapsedOverflow, orcaRebound], appStatusItemCount: 1) == nil)
        // Expanded/truncated overflow requires reliable single-item evidence (appStatusItemCount == 1).
        #expect(orca.drawerTarget(in: [expandedOverflow, orcaRebound], appStatusItemCount: nil) == nil)
        #expect(orca.drawerTarget(in: [expandedOverflow, orcaRebound], appStatusItemCount: 2) == nil)

        var singleKeyLayout = IconLayout()
        singleKeyLayout.order = [.drawer: ["com.stablyai.orca.menu-bar/"]]
        #expect(orca.drawerTarget(in: [expandedOverflow, orcaRebound], knownLayout: singleKeyLayout, appStatusItemCount: 1)?.id == orcaRebound.id)

        var multiKeyLayout = IconLayout()
        multiKeyLayout.order = [.drawer: ["com.stablyai.orca.menu-bar/", "com.stablyai.orca.menu-bar/secondary"]]
        #expect(orca.drawerTarget(in: [orcaRebound], knownLayout: multiKeyLayout, appStatusItemCount: 1) == nil)
        #expect(orca.drawerTarget(in: [expandedOverflow, orcaRebound], knownLayout: multiKeyLayout, appStatusItemCount: 1) == nil)
    }

    @Test func unwrapSingleChildGroupRejectsWindowsAndMultiChildContainers() {
        final class Node {
            let id: String
            let role: String
            let children: [Node]
            init(_ id: String, role: String, children: [Node] = []) {
                self.id = id
                self.role = role
                self.children = children
            }
        }

        let target = Node("target", role: kAXMenuBarItemRole)
        let other = Node("other", role: kAXMenuBarItemRole)
        let artwork = Node("artwork", role: kAXGroupRole, children: [target, other])
        let innerGroup = Node("inner", role: kAXGroupRole, children: [target])
        let outerGroup = Node("outer", role: kAXGroupRole, children: [innerGroup])
        let tooDeepRoot = Node("root", role: kAXGroupRole, children: [outerGroup])
        let multiChildGroup = Node("multi", role: kAXGroupRole, children: [target, other])
        let singleChildWindow = Node("window1", role: kAXWindowRole, children: [target])
        let multiChildWindow = Node("window2", role: kAXWindowRole, children: [outerGroup, other])
        let proxyItem = Node("proxy", role: kAXMenuBarItemRole)
        let proxyWrapper = Node("proxyWrapper", role: kAXGroupRole, children: [proxyItem])

        func run(_ root: Node, artworkNode: Node? = nil) -> (matched: Bool, leaf: Node) {
            MenuEntry.unwrapSingleChildGroup(
                from: root,
                maxDepth: 2,
                matchesRoot: { $0 === target || $0 === artworkNode },
                matchesElement: { $0 === target },
                roleOf: { $0.role },
                childrenOf: { $0.children }
            )
        }

        #expect(run(target).matched)
        #expect(run(artwork, artworkNode: artwork).matched)
        #expect(run(innerGroup).matched)
        #expect(run(outerGroup).matched)
        #expect(!run(tooDeepRoot).matched)
        #expect(!run(multiChildGroup).matched)
        #expect(run(multiChildGroup).leaf === multiChildGroup)
        #expect(!run(singleChildWindow).matched)
        #expect(run(singleChildWindow).leaf === singleChildWindow)
        #expect(!run(multiChildWindow).matched)
        #expect(run(multiChildWindow).leaf === multiChildWindow)
        let proxyResult = run(proxyWrapper)
        #expect(!proxyResult.matched)
        #expect(proxyResult.leaf === proxyItem)
    }

    @Test func failedIdentifierReadsNeverBecomeAnonymousItems() {
        #expect(AX.identifier(status: .success, value: "item" as CFString) == "item")
        #expect(AX.identifier(status: .success, value: "" as CFString) == "")
        #expect(AX.identifier(status: .noValue, value: nil) == "")
        #expect(AX.identifier(status: .attributeUnsupported, value: nil) == "")
        #expect(AX.identifier(status: .success, value: nil) == nil)
        #expect(AX.identifier(status: .success, value: NSNumber(value: 7)) == nil)
        for status in [AXError.cannotComplete, .invalidUIElement, .apiDisabled] {
            #expect(AX.identifier(status: status, value: nil) == nil)
            #expect(AX.supportsPress(status: status, actions: nil) == nil)
        }
        #expect(AX.supportsPress(status: .success, actions: [kAXPressAction]) == true)
        #expect(AX.supportsPress(status: .success, actions: []) == false)
        #expect(AX.supportsPress(status: .actionUnsupported, actions: nil) == false)
    }

    @Test func aFailedIdentifierReadDoesNotMakeItsAnonymousSiblingUnique() {
        func item(_ key: String, pid: pid_t, proxy: pid_t) -> MenuEntry {
            MenuEntry(pid: pid, name: key, systemSymbol: nil, frame: .zero,
                      element: AXUIElementCreateApplication(proxy), isOverflow: false,
                      inDrawer: true, key: key, canMove: true)
        }
        let original = item("app/", pid: 42, proxy: 100)
        let sibling = item("app/", pid: 42, proxy: 101)
        let identified = item("app/module", pid: 42, proxy: 102)
        let other = item("other/", pid: 43, proxy: 103)
        let scan = MenuScanCollector()
        scan.recordUnresolvedOwner(original.pid, bundle: original.bundlePrefix)
        let entries = MenuReader.resolvedEntries([sibling, identified, other], unresolvedOwners: scan.unresolvedOwners)
        #expect(entries.map(\.canMove) == [false, true, true])
        #expect(ItemLink.resolve(original.key, in: entries, running: ["app"]) == nil)
        #expect(original.drawerTarget(in: entries) == nil)
        #expect(original.resolveOmittedTarget(in: entries) == nil)
        let complete = MenuReader.resolvedEntries([sibling, identified, other])
        #expect(ItemLink.resolve(original.key, in: complete, running: ["app"])?.id == sibling.id)
    }

    @Test func aReusedAccessibilityProxyMustStillMatchTheScannedItem() {
        var item = MenuEntry(pid: getpid(), name: "App", systemSymbol: nil, frame: .zero,
                             element: AXUIElementCreateApplication(getpid()), isOverflow: false,
                             inDrawer: true, key: "app/first")
        #expect(item.matchesIdentity(identifier: "first", title: ""))
        #expect(!item.matchesIdentity(identifier: "second", title: ""))
        #expect(!item.matchesIdentity(identifier: "", title: ""))
        item.key = "app/"
        #expect(item.matchesIdentity(identifier: "", title: ""))
        #expect(!item.matchesIdentity(identifier: "first", title: ""))
        item.key = "com.bjango.istatmenus/cpu"
        item.reading = IStatMenusReadingProvider.identity(for: .cpu)
        #expect(item.matchesIdentity(identifier: "", title: "CPU 23%"))
        #expect(!item.matchesIdentity(identifier: "", title: "RAM 23%"))
        let overflow = MenuEntry(pid: getpid(), name: "More", systemSymbol: nil, frame: .zero,
                                 element: item.element, isOverflow: true, inDrawer: true)
        #expect(overflow.matchesIdentity(identifier: "menu-bar-overflow-indicator-expanded", title: ""))
        #expect(!overflow.matchesIdentity(identifier: "first", title: ""))
    }

    @Test func menuBarAgentProxyMustMatchTheLiveInnerButton() {
        let group = CGRect(x: 1323.5, y: 0, width: 38, height: 30)
        let button = CGRect(x: 1330, y: 3, width: 24, height: 24)
        func check(_ live: CGRect?, hit: CGRect = button, id: String = "item", ambiguous: Bool = false) -> MenuEntry.TargetHitCheck {
            MenuEntry.evaluateHitProxy(
                expectedPID: 42, hitOwnerPID: 42, hitRole: kAXMenuBarItemRole,
                hitBounds: hit, targetFrame: group, point: CGPoint(x: group.midX, y: group.midY),
                ambiguous: ambiguous, expectedReading: nil, hitReading: nil,
                expectedIdentifier: "item", hitIdentifier: id, itemFrame: live
            )
        }
        #expect(check(button) == .matched)
        #expect(check(nil) == .boundsMismatch)
        #expect(check(button.offsetBy(dx: 38, dy: 0)) == .boundsMismatch)
        let shifted = button.offsetBy(dx: 5, dy: 0)
        #expect(check(shifted, hit: shifted) == .boundsMismatch)
        #expect(check(button, id: "other") == .ambiguousOrIdentifierMismatch)
        #expect(check(button, ambiguous: true) == .ambiguousOrIdentifierMismatch)
        let tallButton = CGRect(x: 1330, y: -2, width: 24, height: 34)
        #expect(check(tallButton, hit: tallButton) == .matched)
        #expect(check(button, hit: tallButton) == .boundsMismatch)
        #expect(check(nil, hit: tallButton) == .boundsMismatch)
        #expect(check(tallButton, hit: tallButton, id: "other") == .ambiguousOrIdentifierMismatch)
        #expect(check(tallButton, hit: tallButton, ambiguous: true) == .ambiguousOrIdentifierMismatch)
        let adjacent = tallButton.offsetBy(dx: 38, dy: 0)
        #expect(check(adjacent, hit: tallButton) == .boundsMismatch)
        let tooTall = tallButton.insetBy(dx: 0, dy: -1)
        #expect(check(tooTall, hit: tooTall) == .boundsMismatch)
        let wide = CGRect(x: 1319, y: 0, width: 42, height: 30)
        let inner = wide.insetBy(dx: 7, dy: 3)
        func hit(_ pid: pid_t, _ ambiguous: Bool, _ frame: CGRect) -> MenuEntry.TargetHitCheck {
            MenuEntry.evaluateHitProxy(
                expectedPID: 42, hitOwnerPID: pid, hitRole: kAXMenuBarItemRole,
                hitBounds: inner, targetFrame: wide, point: CGPoint(x: wide.midX, y: wide.midY),
                ambiguous: ambiguous, expectedReading: nil, hitReading: nil,
                expectedIdentifier: "", hitIdentifier: "", itemFrame: frame
            )
        }
        #expect(hit(42, false, inner) == .matched)
        #expect(hit(42, false, inner.offsetBy(dx: 2, dy: 0)) == .boundsMismatch)
        #expect(hit(42, true, inner) == .ambiguousOrIdentifierMismatch)
        #expect(hit(43, false, inner) == .ownerMismatch)
    }

    @Test func hitProxyVerificationAcceptsArtworkGroupInsetAndRejectsAdjacentOrMismatchedItems() {
        let targetFrame = CGRect(x: 400, y: 0, width: 28, height: 32)
        let insetBounds = CGRect(x: 402, y: 4, width: 24, height: 24)
        let point = CGPoint(x: targetFrame.midX, y: targetFrame.midY)
        #expect(MenuEntry.framesMatchTarget(hitBounds: insetBounds, targetFrame: targetFrame, point: point))
        #expect(MenuEntry.evaluateHitProxy(
            expectedPID: 42,
            hitOwnerPID: 42,
            hitRole: kAXMenuBarItemRole,
            hitBounds: insetBounds,
            targetFrame: targetFrame,
            point: point,
            ambiguous: false,
            expectedReading: nil,
            hitReading: nil,
            expectedIdentifier: "",
            hitIdentifier: ""
        ) == .matched)

        // Adjacent sibling shifted by 24pt must fail bounds check.
        let adjacent = CGRect(x: 424, y: 0, width: 28, height: 32)
        #expect(!MenuEntry.framesMatchTarget(hitBounds: adjacent, targetFrame: targetFrame, point: point))
        // Vertical center drift (>4pt) and height drift (>12pt) must also fail.
        let driftedY = CGRect(x: 400, y: 5, width: 28, height: 32)
        #expect(!MenuEntry.framesMatchTarget(hitBounds: driftedY, targetFrame: targetFrame, point: point))
        let taller = CGRect(x: 400, y: -4, width: 28, height: 46)
        #expect(!MenuEntry.framesMatchTarget(hitBounds: taller, targetFrame: targetFrame, point: point))
        #expect(MenuEntry.evaluateHitProxy(
            expectedPID: 42, hitOwnerPID: 42, hitRole: kAXMenuBarItemRole,
            hitBounds: adjacent, targetFrame: targetFrame, point: point,
            ambiguous: false, expectedReading: nil, hitReading: nil,
            expectedIdentifier: "", hitIdentifier: ""
        ) == .boundsMismatch)

        #expect(MenuEntry.evaluateHitProxy(
            expectedPID: 42, hitOwnerPID: 99, hitRole: kAXMenuBarItemRole,
            hitBounds: insetBounds, targetFrame: targetFrame, point: point,
            ambiguous: false, expectedReading: nil, hitReading: nil,
            expectedIdentifier: "", hitIdentifier: ""
        ) == .ownerMismatch)

        #expect(MenuEntry.evaluateHitProxy(
            expectedPID: 42, hitOwnerPID: 42, hitRole: kAXGroupRole,
            hitBounds: insetBounds, targetFrame: targetFrame, point: point,
            ambiguous: false, expectedReading: nil, hitReading: nil,
            expectedIdentifier: "", hitIdentifier: ""
        ) == .roleMismatch)

        #expect(MenuEntry.evaluateHitProxy(
            expectedPID: 42, hitOwnerPID: 42, hitRole: kAXMenuBarItemRole,
            hitBounds: insetBounds, targetFrame: targetFrame, point: point,
            ambiguous: true, expectedReading: nil, hitReading: nil,
            expectedIdentifier: "", hitIdentifier: ""
        ) == .ambiguousOrIdentifierMismatch)

        #expect(MenuEntry.evaluateHitProxy(
            expectedPID: 42, hitOwnerPID: 42, hitRole: kAXMenuBarItemRole,
            hitBounds: insetBounds, targetFrame: targetFrame, point: point,
            ambiguous: false, expectedReading: nil, hitReading: nil,
            expectedIdentifier: "a", hitIdentifier: "b"
        ) == .ambiguousOrIdentifierMismatch)
    }
}
