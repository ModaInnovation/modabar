import AppKit
import Foundation
import Testing
@testable import modaBar

private final class TestCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0

    func increment() {
        lock.lock()
        value += 1
        lock.unlock()
    }

    var current: Int {
        lock.lock()
        defer { lock.unlock() }
        return value
    }
}

private func waitUntil(_ condition: @escaping @Sendable () -> Bool) async -> Bool {
    await InteractionEngine.waitUntil(
        timeout: .seconds(2),
        pollInterval: .milliseconds(5),
        condition: condition
    )
}

@Suite(.serialized)
struct CaptureAndAXQueueTests {
    private func makeEntry(
        _ key: String,
        x: CGFloat = 100,
        pid: pid_t = 42
    ) -> MenuEntry {
        MenuEntry(
            pid: pid,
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

    private func makeArtwork() throws -> MenuArtwork {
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

    @Test func shareableContentAndArtworkCachePoliciesHonorTTLAndInvalidation() {
        #expect(MenuArtwork.shouldRefreshShareableContent(cachedAt: nil, now: 10, ttl: 1.5))
        #expect(!MenuArtwork.shouldRefreshShareableContent(cachedAt: 9.2, now: 10, ttl: 1.5))
        #expect(MenuArtwork.shouldRefreshShareableContent(cachedAt: 8.0, now: 10, ttl: 1.5))

        #expect(!MenuArtwork.shouldReuseCachedArtwork(
            cachedFingerprint: nil, cachedAt: nil, currentFingerprint: "a", now: 10
        ))
        #expect(MenuArtwork.shouldReuseCachedArtwork(
            cachedFingerprint: "layout", cachedAt: 4, currentFingerprint: "layout", now: 10, ttl: 8
        ))
        #expect(!MenuArtwork.shouldReuseCachedArtwork(
            cachedFingerprint: "layout", cachedAt: 1, currentFingerprint: "layout", now: 10, ttl: 8
        ))
        #expect(!MenuArtwork.shouldReuseCachedArtwork(
            cachedFingerprint: "old", cachedAt: 9, currentFingerprint: "new", now: 10, ttl: 8
        ))
    }

    @Test @MainActor func unchangedFramesReuseCachedArtworkWithoutFullCapture() async throws {
        MenuArtwork.resetCaptureCacheForTesting()
        defer { MenuArtwork.resetCaptureCacheForTesting() }

        let region = CGRect(x: 0, y: 0, width: 1440, height: 32)
        let entries = [makeEntry("app/one", x: 120), makeEntry("app/two", x: 160)]
        let artwork = try makeArtwork()
        MenuArtwork.storeCachedArtworkForTesting(
            entries,
            region: region,
            images: [entries[0].id: artwork, entries[1].id: artwork]
        )

        let reused = await MenuArtwork.capture(entries, in: region)
        #expect(reused.count == 2)
        #expect(reused[entries[0].id] != nil)
        #expect(MenuArtwork.skippedFullCaptureCountForTesting == 1)
        #expect(MenuArtwork.fullCaptureAttemptCountForTesting == 0)
        #expect(MenuArtwork.shareableFetchCountForTesting == 0)

        var moved = entries
        moved[1] = makeEntry("app/two", x: 220)
        MenuArtwork.screenCapturePreflightForTesting = { false }
        let missed = await MenuArtwork.capture(moved, in: region)
        #expect(missed.isEmpty)
        #expect(MenuArtwork.fullCaptureAttemptCountForTesting == 1)
        #expect(MenuArtwork.skippedFullCaptureCountForTesting == 1)
    }

    @Test func recaptureSkipsFullEnumerationWhenCallerAlreadyHasLiveEntries() {
        let live = [makeEntry("app/one"), makeEntry("app/two", x: 140)]
        #expect(!MenuArtwork.shouldReenumerateForRecapture(revealOverflow: false, entries: live))
        #expect(!MenuArtwork.shouldReenumerateForRecapture(revealOverflow: true, entries: live))

        var obscured = live
        obscured[0].obscured = true
        #expect(MenuArtwork.shouldReenumerateForRecapture(revealOverflow: true, entries: obscured))
        #expect(!MenuArtwork.shouldReenumerateForRecapture(revealOverflow: false, entries: obscured))
    }

    @Test @MainActor func recaptureWithoutOverflowRevealDoesNotEnumerateAgain() async throws {
        MenuArtwork.resetCaptureCacheForTesting()
        defer { MenuArtwork.resetCaptureCacheForTesting() }
        MenuArtwork.screenCapturePreflightForTesting = { true }

        let region = CGRect(x: 0, y: 0, width: 1440, height: 32)
        let entries = [makeEntry("app/one")]
        let artwork = try makeArtwork()
        MenuArtwork.storeCachedArtworkForTesting(entries, region: region, images: [entries[0].id: artwork])

        if MenuAccess.current() == .full {
            let images = await MenuArtwork.recapture(entries, in: region)
            #expect(images[entries[0].id] != nil)
            #expect(MenuArtwork.recaptureEnumerationCountForTesting == 0)
            #expect(MenuArtwork.skippedFullCaptureCountForTesting == 1)
        } else {
            #expect(!MenuArtwork.shouldReenumerateForRecapture(revealOverflow: false, entries: entries))
        }
    }

    @Test func axTimeoutDoesNotBlockLaterScansAndDiscardsLateResults() async {
        AX.resetOffMainStateForTesting()
        defer { AX.resetOffMainStateForTesting() }

        let queue = OperationQueue()
        queue.name = "modabar.tests.ax.zombies"
        queue.maxConcurrentOperationCount = 2

        let hang = DispatchSemaphore(value: 0)
        let started = TestCounter()
        let finished = TestCounter()
        defer {
            hang.signal()
            hang.signal()
        }

        async let first: Int? = AX.runOffMain(timeout: .milliseconds(800), operationQueue: queue) {
            started.increment()
            _ = hang.wait(timeout: .now() + 10)
            finished.increment()
            return 1
        }
        async let second: Int? = AX.runOffMain(timeout: .milliseconds(800), operationQueue: queue) {
            started.increment()
            _ = hang.wait(timeout: .now() + 10)
            finished.increment()
            return 2
        }

        #expect(await waitUntil { started.current == 2 })

        let clock = ContinuousClock()
        let began = clock.now
        #expect(await first == nil)
        #expect(await second == nil)
        #expect(began.duration(to: clock.now) < .seconds(2))

        let followUpStart = clock.now
        let followUp = await AX.runOffMain(timeout: .seconds(2), operationQueue: queue) {
            42
        }
        #expect(followUp == 42)
        #expect(followUpStart.duration(to: clock.now) < .seconds(1))
        #expect(finished.current == 0)

        hang.signal()
        hang.signal()
        #expect(await waitUntil { finished.current == 2 })
        #expect(started.current == 2)
    }

    @Test func axSingleFlightCoalescesConcurrentRequestsForTheSameScanSource() async {
        AX.resetOffMainStateForTesting()
        defer { AX.resetOffMainStateForTesting() }

        let queue = OperationQueue()
        queue.name = "modabar.tests.ax.flight"
        queue.maxConcurrentOperationCount = 2
        let executions = TestCounter()
        let holdLeader = DispatchSemaphore(value: 0)
        defer { holdLeader.signal() }
        let flightKey = "menu-scan:test"

        async let leader: Int? = AX.runOffMain(
            timeout: .seconds(2),
            operationQueue: queue,
            flightKey: flightKey
        ) {
            executions.increment()
            _ = holdLeader.wait(timeout: .now() + 5)
            return 7
        }
        #expect(await waitUntil { executions.current == 1 })

        async let waiter: Int? = AX.runOffMain(
            timeout: .seconds(2),
            operationQueue: queue,
            flightKey: flightKey
        ) {
            executions.increment()
            return 9
        }
        #expect(await waitUntil { AX.flightWaiterCountForTesting(flightKey) == 1 })
        holdLeader.signal()

        #expect(await leader == 7)
        #expect(await waiter == 7)
        #expect(executions.current == 1)
    }

    @Test func axQueueSaturationFailsFast() async {
        AX.resetOffMainStateForTesting()
        defer { AX.resetOffMainStateForTesting() }

        let queue = OperationQueue()
        queue.name = "modabar.tests.ax.saturation"
        queue.maxConcurrentOperationCount = 1
        let hang = DispatchSemaphore(value: 0)
        defer {
            for _ in 0..<(1 + AX.maxQueuedOperationCount) { hang.signal() }
        }

        var blockers: [Task<Int?, Never>] = []
        for _ in 0..<(1 + AX.maxQueuedOperationCount) {
            blockers.append(Task {
                await AX.runOffMain(timeout: .seconds(3), operationQueue: queue) {
                    _ = hang.wait(timeout: .now() + 5)
                    return 1
                }
            })
        }

        let queued = await InteractionEngine.waitUntilOnMain(timeout: .seconds(1), pollInterval: .milliseconds(10)) {
            queue.operationCount >= 1 + AX.maxQueuedOperationCount
        }
        #expect(queued)

        let clock = ContinuousClock()
        let began = clock.now
        let rejected: Int? = await AX.runOffMain(timeout: .seconds(1), operationQueue: queue) {
            99
        }
        #expect(rejected == nil)
        #expect(began.duration(to: clock.now) < .milliseconds(500))

        for _ in blockers { hang.signal() }
        for task in blockers { _ = await task.value }
    }
}
