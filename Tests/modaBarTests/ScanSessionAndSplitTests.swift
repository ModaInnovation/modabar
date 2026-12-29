import AppKit
import Foundation
import Testing
@testable import modaBar

@MainActor
struct ScanSessionAndSplitTests {
    private func entry(_ key: String, x: CGFloat = 100) -> MenuEntry {
        MenuEntry(
            pid: getpid(),
            name: key,
            systemSymbol: "app",
            frame: CGRect(x: x, y: 0, width: 24, height: 24),
            element: AXUIElementCreateApplication(getpid()),
            isOverflow: false,
            inDrawer: true,
            key: key,
            canMove: true
        )
    }

    private func artwork() throws -> MenuArtwork {
        let context = try #require(CGContext(
            data: nil,
            width: 36,
            height: 30,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: 8, y: 6, width: 16, height: 16))
        let pixels = try #require(context.makeImage())
        return try #require(MenuArtwork(pixels: pixels, size: CGSize(width: 24, height: 24)))
    }

    @Test func partialScansCanLocateAnIconButCannotReplaceTheLayout() {
        let collector = MenuScanCollector()
        collector.setChannel(.menuBarAgent)
        let icon = entry("app/visible")
        collector.recordUnresolvedOwner(42, bundle: "other")
        let partial = ScanSession.Result(entries: [icon], stats: collector.finish(entries: [icon]))
        #expect(partial.entries.map(\.id) == [icon.id])
        #expect(partial.layoutEntries == nil)
        #expect(partial.stats?.canConfirmLayout(isModern: false) == false)

        collector.resetForFallback(channel: .applicationFallback)
        let fallback = collector.finish(entries: [icon])
        #expect(fallback.canConfirmLayout(isModern: true) == false)
        #expect(fallback.canConfirmLayout(isModern: false))
        collector.setChannel(.menuBarAgent)
        let complete = ScanSession.Result(entries: [icon], stats: collector.finish(entries: [icon]))
        #expect(complete.layoutEntries?.map(\.id) == [icon.id])
    }

    @Test func scanSessionReusesResultsInsideCycleAndInvalidatesOnForceOrScreenChange() async {
        let session = ScanSession()
        session.resetForTesting()
        defer { session.resetForTesting() }

        var scans = 0
        session.scannerForTesting = { request, _, _, _ in
            scans += 1
            return ScanSession.Result(entries: [self.entry("app/\(scans)")], stats: nil)
        }

        let region = CGRect(x: 0, y: 0, width: 1440, height: 32)
        session.beginCycle()
        let first = await session.scanEntries(in: region, dividerX: 1200, access: .full, source: "test")
        let second = await session.scanEntries(in: region, dividerX: 1200, access: .full, source: "test")
        #expect(scans == 1)
        #expect(session.reuseCountForTesting == 1)
        #expect(first?.map(\.key) == second?.map(\.key))

        let forced = await session.scanEntries(
            in: region, dividerX: 1200, access: .full, source: "test", force: true
        )
        #expect(scans == 2)
        #expect(forced?.first?.key == "app/2")

        session.invalidate(.screenChange)
        #expect(session.lastInvalidationForTesting == .screenChange)
        _ = await session.scanEntries(in: region, dividerX: 1200, access: .full, source: "test")
        #expect(scans == 3)

        session.invalidate(.itemsChanged)
        _ = await session.scanEntries(in: region, dividerX: 1200, access: .full, source: "test")
        #expect(scans == 4)
        session.endCycle()

        _ = await session.scanEntries(in: region, dividerX: 1200, access: .full, source: "test")
        #expect(scans == 5)
    }

    @Test func scanSessionCoalescesConcurrentIdenticalScans() async {
        let session = ScanSession()
        session.resetForTesting()
        defer { session.resetForTesting() }

        var scans = 0
        session.scannerForTesting = { _, _, _, _ in
            scans += 1
            try? await Task.sleep(for: .milliseconds(40))
            return ScanSession.Result(entries: [self.entry("app/shared")], stats: nil)
        }

        let region = CGRect(x: 0, y: 0, width: 800, height: 24)
        session.beginCycle()
        async let first = session.scanEntries(in: region, dividerX: 700, access: .full, source: "test")
        async let second = session.scanEntries(in: region, dividerX: 700, access: .full, source: "test")
        let results = await (first, second)
        session.endCycle()

        #expect(scans == 1)
        #expect(session.coalesceCountForTesting >= 1)
        #expect(results.0?.first?.key == "app/shared")
        #expect(results.1?.first?.key == "app/shared")
    }

    @Test func scanSchedulerTracksPendingScanLifecycle() async {
        let scheduler = ScanScheduler()
        scheduler.startPendingScan {
            try? await Task.sleep(for: .milliseconds(30))
        }
        #expect(scheduler.hasPendingScan)
        let cleared = await InteractionEngine.waitUntilOnMain(timeout: .seconds(2), pollInterval: .milliseconds(10)) {
            !scheduler.hasPendingScan
        }
        #expect(cleared)

        scheduler.startPendingScan {
            try? await Task.sleep(for: .seconds(2))
        }
        #expect(scheduler.hasPendingScan)
        scheduler.cancelPendingScan()
        #expect(!scheduler.hasPendingScan)
        #expect(scheduler.bumpReadGeneration() == 1)
        #expect(scheduler.bumpReadGeneration() == 2)
    }

    @Test func displayRecoveryControllerCancelsInFlightTask() async {
        let recovery = DisplayRecoveryController()
        recovery.start {
            try? await Task.sleep(for: .seconds(2))
        }
        #expect(recovery.task != nil)
        recovery.cancel()
        #expect(recovery.task == nil)

        let primary = Display.current().first
        if let primary {
            #expect(
                DisplayRecoveryController.action(
                    trigger: .activeSpace,
                    previousDisplays: [primary],
                    updatedDisplays: [primary]
                ) == .refreshFullScreenOnly
            )
        }
        #expect(
            DisplayRecoveryController.recoveryAction(
                canRefreshInSettings: false,
                organizerConfigured: true,
                hasRestorableKeys: true,
                topologyChanged: true,
                menuOpen: false,
                pressedMouseButtons: 0
            ) == .restoreBar(forceExpand: true)
        )
    }

    @Test func hoverFoldControllerOwnsTimerState() throws {
        let suite = "modabar.hoverfold." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let prefs = PreferencesStore(defaults: defaults, screenCaptureAvailable: { false })
        prefs.hover = true
        prefs.leaveDelay = 400
        let bar = BarController(preferences: prefs, accessProvider: { .full })
        defer { bar.coordinator.setHover(nil); bar.syncHoverTimer() }

        #expect(bar.hoverFold.host === bar)
        let target = HoverTarget(displayID: "d1", zone: .arrow, region: CGRect(x: 100, y: 800, width: 32, height: 24))
        bar.coordinator.setHover(target)
        bar.coordinator.setPinned(false)
        bar.syncHoverTimer()
        #expect(bar.hoverFold.hasActiveHoverTimer)
        #expect(bar.hasActiveHoverTimerForTesting)

        bar.coordinator.setPinned(true)
        bar.syncHoverTimer()
        #expect(!bar.hoverFold.hasActiveHoverTimer)
    }

    @Test func clickPipelineKeepsHostReferenceWithoutCycle() throws {
        let suite = "modabar.clickpipeline." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let bar = BarController(
            preferences: PreferencesStore(defaults: defaults, screenCaptureAvailable: { false }),
            accessProvider: { .full }
        )
        #expect(bar.clickPipeline.host === bar)
        bar.clickPipeline.host = nil
        bar.clickPipeline.toggle()
        bar.clickPipeline.collapse()
        #expect(bar.clickPipeline.host == nil)
    }

    @Test func floatingBarHideReleasesPanelArtworkCache() throws {
        let panel = FloatingBarPanel()
        let item = entry("Paste")
        let image = try artwork()
        panel.model.presentIcons(
            entries: [item],
            images: [item.id: image],
            favorites: 0,
            recent: 0,
            favoriteKeys: [],
            message: "",
            hovering: false,
            pinned: false,
            passive: false,
            layout: DrawerLayout(stored: -5),
            bounds: CGSize(width: 800, height: 400)
        )
        #expect(panel.model.images[item.id] != nil)

        panel.hide()
        #expect(panel.model.images.isEmpty)
        #expect(panel.model.readings.isEmpty)
        #expect(!panel.model.isPanelVisible)

        panel.model.presentIcons(
            entries: [item],
            images: [item.id: image],
            favorites: 0,
            recent: 0,
            favoriteKeys: [],
            message: "",
            hovering: false,
            pinned: false,
            passive: false,
            layout: DrawerLayout(stored: -5),
            bounds: CGSize(width: 800, height: 400)
        )
        #expect(panel.model.images[item.id] != nil)
    }
}
