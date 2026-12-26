import Foundation

/// 扫描调度：串行化面板读取任务，并驱动 `ScanSession` 周期与失效。
@MainActor
final class ScanScheduler {
    private(set) var pendingScan: Task<Void, Never>?
    private(set) var pendingScanID: UInt64 = 0
    private(set) var readGeneration = 0
    var checkingSpace: Task<Void, Never>?

    var hasPendingScan: Bool { pendingScan != nil }

    func cancelPendingScan() {
        pendingScanID &+= 1
        pendingScan?.cancel()
        pendingScan = nil
    }

    func startPendingScan(_ operation: @escaping @MainActor () async -> Void) {
        cancelPendingScan()
        let token = pendingScanID
        pendingScan = Task { @MainActor [weak self] in
            defer {
                if let self, self.pendingScanID == token {
                    self.pendingScan = nil
                }
            }
            await operation()
        }
    }

    @discardableResult
    func bumpReadGeneration() -> Int {
        readGeneration += 1
        return readGeneration
    }

    func cancelSpaceCheck() {
        checkingSpace?.cancel()
        checkingSpace = nil
    }

    func beginCycle() {
        ScanSession.shared.beginCycle()
    }

    func endCycle() {
        ScanSession.shared.endCycle()
    }

    func invalidate(_ reason: ScanSession.Invalidation) {
        ScanSession.shared.invalidate(reason)
    }
}
