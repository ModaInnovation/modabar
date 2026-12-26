import AppKit
import Foundation

/// 在后台队列采样屏幕窗口列表，供悬停/折叠检测与菜单跟踪共用。
/// 主线程只读取缓存或等待后台结果，避免周期性同步调用 `CGWindowListCopyWindowInfo`。
final class WindowListSampler: @unchecked Sendable {
    struct Snapshot {
        let windows: [[String: Any]]
        let sampledAt: TimeInterval
    }

    static let shared = WindowListSampler()
    /// 悬停展开、自动折叠复用同一份窗口快照的最长时间。
    static let hoverFoldReuseInterval: TimeInterval = 0.2

    private let queue: DispatchQueue
    private let lock = NSLock()
    private var latest: Snapshot?
    private var sampling = false
    private var waiters: [CheckedContinuation<Snapshot, Never>] = []
    private var sampleCount = 0
    private var lastSampleOnMainThread = false
    private let copyOnScreenWindows: () -> [[String: Any]]
    private let now: () -> TimeInterval

    init(
        queue: DispatchQueue = DispatchQueue(label: "modaBar.windowListSampler", qos: .userInitiated),
        copyOnScreenWindows: @escaping () -> [[String: Any]] = WindowListSampler.copyOnScreenWindows,
        now: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    ) {
        self.queue = queue
        self.copyOnScreenWindows = copyOnScreenWindows
        self.now = now
    }

    static func copyOnScreenWindows() -> [[String: Any]] {
        CGWindowListCopyWindowInfo(.optionOnScreenOnly, kCGNullWindowID) as? [[String: Any]] ?? []
    }

    var sampleCountForTesting: Int {
        lock.lock()
        defer { lock.unlock() }
        return sampleCount
    }

    var lastSampleOnMainThreadForTesting: Bool {
        lock.lock()
        defer { lock.unlock() }
        return lastSampleOnMainThread
    }

    var pendingWaiterCountForTesting: Int {
        lock.lock()
        defer { lock.unlock() }
        return waiters.count
    }

    func cachedSnapshot(maxAge: TimeInterval) -> Snapshot? {
        lock.lock()
        defer { lock.unlock() }
        return freshLocked(maxAge: maxAge)
    }

    /// 返回窗口快照。`maxAge > 0` 时复用未过期缓存；否则在后台重新采样。
    /// 并发请求会合并到同一次后台采样。
    func snapshot(maxAge: TimeInterval = 0) async -> Snapshot {
        if maxAge > 0, let cached = cachedSnapshot(maxAge: maxAge) {
            return cached
        }
        return await withCheckedContinuation { continuation in
            lock.lock()
            if maxAge > 0, let cached = freshLocked(maxAge: maxAge) {
                lock.unlock()
                continuation.resume(returning: cached)
                return
            }
            waiters.append(continuation)
            let shouldStart = !sampling
            if shouldStart { sampling = true }
            lock.unlock()
            if shouldStart {
                queue.async { [self] in self.runSample() }
            }
        }
    }

    /// 缓存缺失或过期时在后台补采样，调用方立即返回。
    func prefetch(maxAge: TimeInterval) {
        lock.lock()
        if freshLocked(maxAge: maxAge) != nil || sampling {
            lock.unlock()
            return
        }
        sampling = true
        lock.unlock()
        queue.async { [self] in self.runSample() }
    }

    private func freshLocked(maxAge: TimeInterval) -> Snapshot? {
        guard maxAge > 0, let latest, now() - latest.sampledAt <= maxAge else { return nil }
        return latest
    }

    private func runSample() {
        let onMain = Thread.isMainThread
        let windows = copyOnScreenWindows()
        let snapshot = Snapshot(windows: windows, sampledAt: now())

        lock.lock()
        latest = snapshot
        sampleCount += 1
        lastSampleOnMainThread = onMain
        let pending = waiters
        waiters.removeAll()
        sampling = false
        lock.unlock()

        for waiter in pending {
            waiter.resume(returning: snapshot)
        }
    }
}
