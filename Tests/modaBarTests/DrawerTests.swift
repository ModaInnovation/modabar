import AppKit
import Testing
@testable import modaBar

struct DrawerTests {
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
}
