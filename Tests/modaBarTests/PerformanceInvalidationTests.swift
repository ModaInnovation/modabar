import AppKit
import Combine
import CoreGraphics
import Foundation
import Testing
@testable import modaBar

@MainActor
struct PerformanceInvalidationTests {
    private func entry(_ name: String, metric: String? = nil, omitted: Bool = false) -> MenuEntry {
        var item = MenuEntry(
            pid: getpid(),
            name: name,
            systemSymbol: "app",
            frame: CGRect(x: 100, y: 0, width: 28, height: 24),
            element: AXUIElementCreateApplication(getpid()),
            isOverflow: false,
            inDrawer: true,
            key: "test/\(name)",
            canMove: true,
            metric: metric
        )
        item.omitted = omitted
        return item
    }

    @Test func displayItemsReuseCachedRunningApplicationsUntilInvalidated() throws {
        let suite = "modabar.running.cache." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        var lookups = 0
        var snapshot: [String: pid_t] = ["com.example.a": 11]
        let organizer = MenuOrganizer(
            preferences: PreferencesStore(defaults: defaults, screenCaptureAvailable: { false }),
            defaults: defaults,
            batchSyncDelay: .seconds(10),
            unseenOmittedProvider: { _, _, _ in [] },
            runningBundlePIDsProvider: {
                lookups += 1
                return snapshot
            }
        )

        _ = organizer.displayItems
        _ = organizer.displayItems
        #expect(lookups == 1)
        #expect(organizer.runningApplicationsLookupCount == 1)

        snapshot = ["com.example.a": 11, "com.example.b": 22]
        _ = organizer.displayItems
        #expect(lookups == 1)

        organizer.invalidateRunningApplicationsCache()
        _ = organizer.displayItems
        #expect(lookups == 2)
        #expect(organizer.runningApplicationsLookupCount == 2)
    }

    @Test func applicationsChangedInvalidatesRunningApplicationCache() throws {
        let suite = "modabar.running.invalidate." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        var lookups = 0
        let organizer = MenuOrganizer(
            preferences: PreferencesStore(defaults: defaults, screenCaptureAvailable: { false }),
            defaults: defaults,
            batchSyncDelay: .seconds(10),
            unseenOmittedProvider: { _, _, _ in [] },
            runningBundlePIDsProvider: {
                lookups += 1
                return ["com.example.a": pid_t(lookups)]
            }
        )
        _ = organizer.displayItems
        #expect(lookups == 1)
        _ = organizer.handleRunningApplicationsChanged(livePIDs: [11], hasAdded: false)
        _ = organizer.displayItems
        #expect(lookups == 2)
    }

    @Test func appIconCacheLoadsOncePerBundleOrPath() throws {
        let cache = AppIconCache(countLimit: 8, totalCostLimit: 1024 * 1024)
        let app = try #require(NSRunningApplication(processIdentifier: getpid()))
        var loads = 0
        cache.setLoaderForTesting { _ in
            loads += 1
            return NSImage(size: NSSize(width: 16, height: 16))
        }
        let first = cache.icon(for: app)
        let second = cache.icon(for: app)
        #expect(first != nil)
        #expect(second != nil)
        #expect(loads == 1)
        #expect(cache.loadCount == 1)

        cache.invalidateAll()
        _ = cache.icon(for: app)
        #expect(loads == 2)
        cache.resetForTesting()
    }

    @Test func presentIconsPublishesASingleSnapshot() {
        let model = FloatingBarModel()
        var changeCount = 0
        let cancellable = model.objectWillChange.sink { _ in changeCount += 1 }
        defer { cancellable.cancel() }

        model.presentIcons(
            entries: [entry("Paste"), entry("Shot")],
            images: [:],
            favorites: 1,
            recent: 0,
            favoriteKeys: ["test/Paste"],
            message: "",
            hovering: true,
            pinned: false,
            passive: false,
            layout: DrawerLayout(stored: -5),
            bounds: CGSize(width: 1200, height: 800)
        )
        #expect(changeCount == 1)
        #expect(model.entries.map(\.name) == ["Paste", "Shot"])
        #expect(model.favoritesCount == 1)
        #expect(model.hovering)
        #expect(model.mode == .icons)
    }

    @Test func updateReadingsMergesIntoOnePublishAndSkipsUnchangedValues() {
        let model = FloatingBarModel()
        let cpu = entry("CPU", metric: "12%")
        let memory = entry("Memory", metric: "40%")
        model.presentIcons(
            entries: [cpu, memory],
            images: [:],
            favorites: 0,
            recent: 0,
            favoriteKeys: [],
            message: "",
            hovering: false,
            pinned: false,
            passive: false,
            layout: DrawerLayout(stored: -5),
            bounds: CGSize(width: 1200, height: 800)
        )

        var changeCount = 0
        let cancellable = model.objectWillChange.sink { _ in changeCount += 1 }
        defer { cancellable.cancel() }

        let next = [
            cpu.id: LiveReading(entry: cpu, title: "18%"),
            memory.id: LiveReading(entry: memory, title: "44%"),
        ]
        model.updateReadings(next)
        #expect(changeCount == 1)
        #expect(model.readings[cpu.id]?.title == "18%")
        #expect(model.readings[memory.id]?.title == "44%")

        model.updateReadings(next)
        #expect(changeCount == 1)
    }

    @Test func liveReadingsStopWhenHiddenAndSlowDownWhenUnchanged() {
        #expect(LiveReadingsRefresh.shouldContinue(panelVisible: true, mode: .icons))
        #expect(!LiveReadingsRefresh.shouldContinue(panelVisible: false, mode: .icons))
        #expect(!LiveReadingsRefresh.shouldContinue(panelVisible: true, mode: .search))

        #expect(LiveReadingsRefresh.interval(unchangedStreak: 0) == .seconds(1))
        #expect(LiveReadingsRefresh.interval(unchangedStreak: 1) == .seconds(1))
        #expect(LiveReadingsRefresh.interval(unchangedStreak: 2) == .seconds(3))

        let visible = entry("CPU", metric: "12%")
        let omitted = entry("Hidden", metric: "9%", omitted: true)
        let plain = entry("Paste")
        #expect(LiveReadingsRefresh.visibleTargets([visible, omitted, plain]).map(\.name) == ["CPU"])

        let first = [visible.id: LiveReading(entry: visible, title: "12%")]
        #expect(LiveReadingsRefresh.unchangedStreak(previous: 0, before: [:], after: first) == 0)
        #expect(LiveReadingsRefresh.unchangedStreak(previous: 0, before: first, after: first) == 1)
        #expect(LiveReadingsRefresh.unchangedStreak(previous: 1, before: first, after: first) == 2)
        let changed = [visible.id: LiveReading(entry: visible, title: "18%")]
        #expect(LiveReadingsRefresh.unchangedStreak(previous: 2, before: first, after: changed) == 0)
    }

    @Test func singlePassScanMatchesSeparateOpacityAndInkWalks() throws {
        let width = 20
        let height = 16
        let context = try #require(CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8,
            bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: 6, y: 4, width: 5, height: 8))
        let image = try #require(context.makeImage())
        let bitmap = try #require(MenuIconBitmap(image, composite: false, tightEdges: false))
        #expect(bitmap.lightGlyph)

        let data = try #require(context.data?.assumingMemoryBound(to: UInt8.self))
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        let scan = MenuIconBitmap.scan(data, width: width, height: height)

        let opaque = stride(from: 3, to: width * height * 4, by: 4).allSatisfy { data[$0] >= 250 }
        var ink = 0
        var brightness = 0
        var left = width, top = height, right = -1, bottom = -1
        for y in 0..<height {
            for x in 0..<width {
                let index = (y * width + x) * 4
                let alpha = Int(data[index + 3])
                guard alpha > 24 else { continue }
                ink += alpha
                brightness += Int(data[index]) + 2 * Int(data[index + 1]) + Int(data[index + 2])
                left = min(left, x)
                right = max(right, x)
                top = min(top, y)
                bottom = max(bottom, y)
            }
        }
        #expect(scan.opaque == opaque)
        #expect(scan.ink == ink)
        #expect(scan.brightness == brightness)
        #expect(scan.left == left)
        #expect(scan.right == right)
        #expect(scan.top == top)
        #expect(scan.bottom == bottom)
        #expect(bitmap.lightGlyph == (brightness > 2 * ink))
    }

    @Test func recolorNeutralMatchesLegacyLightAndDarkRules() throws {
        let width = 12
        let height = 12
        func makeStroke(_ gray: CGFloat) throws -> CGImage {
            let context = try #require(CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8,
                bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ))
            context.setFillColor(CGColor(gray: gray, alpha: 1))
            context.fill(CGRect(x: 3, y: 3, width: 6, height: 6))
            return try #require(context.makeImage())
        }

        func pixels(of image: NSImage) throws -> [UInt8] {
            let cg = try #require(image.cgImage(forProposedRect: nil, context: nil, hints: nil))
            let context = try #require(CGContext(
                data: nil, width: cg.width, height: cg.height, bitsPerComponent: 8,
                bytesPerRow: cg.width * 4, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ))
            context.draw(cg, in: CGRect(x: 0, y: 0, width: cg.width, height: cg.height))
            let data = try #require(context.data?.assumingMemoryBound(to: UInt8.self))
            return Array(UnsafeBufferPointer(start: data, count: cg.width * cg.height * 4))
        }

        func legacy(_ source: CGImage, lightGlyph: Bool) throws -> [UInt8] {
            let context = try #require(CGContext(
                data: nil, width: source.width, height: source.height, bitsPerComponent: 8,
                bytesPerRow: source.width * 4, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ))
            context.draw(source, in: CGRect(x: 0, y: 0, width: source.width, height: source.height))
            let bytes = try #require(context.data?.assumingMemoryBound(to: UInt8.self))
            let target = lightGlyph ? (37, 41, 57) : (242, 244, 248)
            for offset in stride(from: 0, to: source.width * source.height * 4, by: 4) {
                let alpha = Int(bytes[offset + 3])
                guard alpha > 0 else { continue }
                let low = Int(min(bytes[offset], bytes[offset + 1], bytes[offset + 2]))
                let high = Int(max(bytes[offset], bytes[offset + 1], bytes[offset + 2]))
                guard (high - low) * 5 < alpha else { continue }
                let matches = lightGlyph ? low * 2 > alpha : high * 2 < alpha
                guard matches else { continue }
                bytes[offset] = UInt8(alpha * target.0 / 255)
                bytes[offset + 1] = UInt8(alpha * target.1 / 255)
                bytes[offset + 2] = UInt8(alpha * target.2 / 255)
            }
            let output = try #require(context.makeImage())
            return try pixels(of: NSImage(cgImage: output, size: CGSize(width: source.width, height: source.height)))
        }

        let light = try makeStroke(0.96)
        let dark = try makeStroke(0.08)
        let lightImage = NSImage(cgImage: light, size: CGSize(width: width, height: height))
        let darkImage = NSImage(cgImage: dark, size: CGSize(width: width, height: height))
        #expect(try pixels(of: MenuArtwork.recolorNeutral(light, original: lightImage, lightGlyph: true)) == legacy(light, lightGlyph: true))
        #expect(try pixels(of: MenuArtwork.recolorNeutral(dark, original: darkImage, lightGlyph: false)) == legacy(dark, lightGlyph: false))

        let artwork = try #require(MenuArtwork(pixels: light, size: CGSize(width: width, height: height)))
        #expect(artwork.lightGlyph)
        #expect(try pixels(of: artwork.image(isDark: false)) == legacy(light, lightGlyph: true))
    }
}
