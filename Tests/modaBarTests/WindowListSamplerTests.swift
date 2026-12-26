import AppKit
import Foundation
import Testing
@testable import modaBar

private final class SampleClock: @unchecked Sendable {
    private let lock = NSLock()
    private var value: TimeInterval

    init(_ value: TimeInterval = 1_000) {
        self.value = value
    }

    func now() -> TimeInterval {
        lock.lock()
        defer { lock.unlock() }
        return value
    }

    func advance(_ delta: TimeInterval) {
        lock.lock()
        value += delta
        lock.unlock()
    }
}

private final class WindowCopyProbe: @unchecked Sendable {
    private let lock = NSLock()
    private var copies = 0
    private var mainThreadCopies = 0
    var windows: [[String: Any]] = []
    var delay: TimeInterval = 0

    var copyCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return copies
    }

    var mainThreadCopyCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return mainThreadCopies
    }

    func copy() -> [[String: Any]] {
        if delay > 0 {
            Thread.sleep(forTimeInterval: delay)
        }
        lock.lock()
        copies += 1
        if Thread.isMainThread { mainThreadCopies += 1 }
        let snapshot = windows
        lock.unlock()
        return snapshot
    }
}

struct WindowListSamplerTests {
    @Test @MainActor func snapshotCopiesOffMainThreadAndDoesNotBlockCaller() async {
        let probe = WindowCopyProbe()
        probe.delay = 0.12
        let sampler = WindowListSampler(copyOnScreenWindows: { probe.copy() })

        let started = ContinuousClock.now
        async let sample = sampler.snapshot()
        var mainTurns = 0
        while ContinuousClock.now - started < .milliseconds(80) {
            mainTurns += 1
            await Task.yield()
        }
        let snapshot = await sample

        #expect(snapshot.windows.isEmpty)
        #expect(probe.copyCount == 1)
        #expect(probe.mainThreadCopyCount == 0)
        #expect(!sampler.lastSampleOnMainThreadForTesting)
        #expect(mainTurns > 0)
    }

    @Test func hoverFoldReuseIntervalCachesAndThrottlesRepeatedSamples() async {
        let clock = SampleClock()
        let probe = WindowCopyProbe()
        let sampler = WindowListSampler(
            copyOnScreenWindows: { probe.copy() },
            now: { clock.now() }
        )

        _ = await sampler.snapshot(maxAge: WindowListSampler.hoverFoldReuseInterval)
        _ = await sampler.snapshot(maxAge: WindowListSampler.hoverFoldReuseInterval)
        _ = sampler.cachedSnapshot(maxAge: WindowListSampler.hoverFoldReuseInterval)
        sampler.prefetch(maxAge: WindowListSampler.hoverFoldReuseInterval)
        #expect(probe.copyCount == 1)
        #expect(WindowListSampler.hoverFoldReuseInterval >= 0.2)

        clock.advance(0.19)
        _ = await sampler.snapshot(maxAge: WindowListSampler.hoverFoldReuseInterval)
        #expect(probe.copyCount == 1)

        clock.advance(0.02)
        #expect(sampler.cachedSnapshot(maxAge: WindowListSampler.hoverFoldReuseInterval) == nil)
        _ = await sampler.snapshot(maxAge: WindowListSampler.hoverFoldReuseInterval)
        #expect(probe.copyCount == 2)
    }

    @Test func concurrentSnapshotsCoalesceIntoOneBackgroundCopy() async {
        let probe = WindowCopyProbe()
        probe.delay = 0.05
        let sampler = WindowListSampler(copyOnScreenWindows: { probe.copy() })

        async let first = sampler.snapshot()
        async let second = sampler.snapshot()
        async let third = sampler.snapshot(maxAge: 0.2)
        _ = await (first, second, third)

        #expect(probe.copyCount == 1)
        #expect(probe.mainThreadCopyCount == 0)
    }

    @Test func freshSnapshotIgnoresCacheWhileHoverFoldPathReusesIt() async {
        let probe = WindowCopyProbe()
        let sampler = WindowListSampler(copyOnScreenWindows: { probe.copy() })

        _ = await sampler.snapshot(maxAge: 0.2)
        _ = await sampler.snapshot(maxAge: 0.2)
        #expect(probe.copyCount == 1)

        _ = await sampler.snapshot()
        #expect(probe.copyCount == 2)
    }

    @Test func menuTrackingReadsSamplerOffMainAndDetectsNewMenu() async {
        let region = CGRect(x: 0, y: 0, width: 1440, height: 24)
        let owner = getpid() + 11
        let probe = WindowCopyProbe()
        let sampler = WindowListSampler(copyOnScreenWindows: { probe.copy() })

        let tracking = await MenuTracking.begin(pid: owner, region: region, sampler: sampler)
        #expect(probe.mainThreadCopyCount == 0)
        #expect(await tracking.hasNewMenu() == false)

        probe.windows = [[
            kCGWindowNumber as String: CGWindowID(42),
            kCGWindowOwnerPID as String: owner,
            kCGWindowLayer as String: 101,
            kCGWindowBounds as String: CGRect(x: 200, y: 24, width: 180, height: 220).dictionaryRepresentation,
        ]]
        #expect(await tracking.hasNewMenu())
        #expect(probe.mainThreadCopyCount == 0)
        #expect(probe.copyCount >= 3)
    }

    @Test func pointerMovementIsIgnoredOutsideHoverHotPath() {
        #expect(!BarController.shouldHandlePointerMovement(
            hoverEnabled: false, hasConflict: false, hoverTimerRunning: false,
            activeHover: false, pinned: false, leaveDelay: 400, folded: true
        ))
        #expect(!BarController.shouldHandlePointerMovement(
            hoverEnabled: true, hasConflict: true, hoverTimerRunning: false,
            activeHover: false, pinned: false, leaveDelay: 400, folded: true
        ))
        #expect(!BarController.shouldHandlePointerMovement(
            hoverEnabled: true, hasConflict: false, hoverTimerRunning: true,
            activeHover: false, pinned: false, leaveDelay: 400, folded: true
        ))
        #expect(!BarController.shouldHandlePointerMovement(
            hoverEnabled: true, hasConflict: false, hoverTimerRunning: false,
            activeHover: false, pinned: false, leaveDelay: 400, folded: false
        ))
        #expect(BarController.shouldHandlePointerMovement(
            hoverEnabled: true, hasConflict: false, hoverTimerRunning: false,
            activeHover: false, pinned: false, leaveDelay: 400, folded: true
        ))
        #expect(!BarController.shouldHandlePointerMovement(
            hoverEnabled: true, hasConflict: false, hoverTimerRunning: false,
            activeHover: true, pinned: true, leaveDelay: 400, folded: false
        ))
        #expect(!BarController.shouldHandlePointerMovement(
            hoverEnabled: true, hasConflict: false, hoverTimerRunning: false,
            activeHover: true, pinned: false, leaveDelay: 0, folded: false
        ))
        #expect(BarController.shouldHandlePointerMovement(
            hoverEnabled: true, hasConflict: false, hoverTimerRunning: false,
            activeHover: true, pinned: false, leaveDelay: 400, folded: false
        ))
    }
}
