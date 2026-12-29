import AppKit
import Foundation

/// 短生命周期扫描会话：同一轮刷新/交互周期内复用 `MenuReader.entries` 结果，
/// 并合并并发的相同扫描，避免重复打 AX / WindowServer。
@MainActor
final class ScanSession {
    enum Invalidation: String, Equatable {
        case screenChange
        case itemsChanged
        case forceRefresh
        case geometryChanged
    }

    struct Request: Hashable {
        var region: CGRect
        var dividerX: CGFloat?
        var hiddenX: CGFloat?
        var access: MenuAccess
        var rememberedKeys: [String]
        var probeOwners: [pid_t]
        var probeUnrecordedInOverflow: Bool

        init(
            region: CGRect,
            dividerX: CGFloat?,
            hiddenX: CGFloat? = nil,
            access: MenuAccess,
            remembered: [MenuEntry] = [],
            probeOwners: Set<pid_t> = [],
            probeUnrecordedInOverflow: Bool = false
        ) {
            self.region = CGRect(
                x: region.minX.rounded(),
                y: region.minY.rounded(),
                width: region.width.rounded(),
                height: region.height.rounded()
            )
            self.dividerX = dividerX.map { $0.rounded() }
            self.hiddenX = hiddenX.map { $0.rounded() }
            self.access = access
            self.rememberedKeys = remembered.map(\.key).sorted()
            self.probeOwners = probeOwners.sorted()
            self.probeUnrecordedInOverflow = probeUnrecordedInOverflow
        }

        var cacheKey: String {
            [
                "entries",
                String(Int(region.minX)),
                String(Int(region.minY)),
                String(Int(region.width)),
                String(Int(region.height)),
                dividerX.map { String(Int($0)) } ?? "-",
                hiddenX.map { String(Int($0)) } ?? "-",
                String(describing: access),
                probeUnrecordedInOverflow ? "probe" : "noprobe",
                rememberedKeys.joined(separator: ","),
                probeOwners.map(String.init).joined(separator: ","),
            ].joined(separator: ":")
        }
    }

    struct Result {
        var entries: [MenuEntry]
        var stats: MenuScanStats?

        var layoutEntries: [MenuEntry]? {
            guard stats?.canConfirmLayout(isModern: StatusStrip.isModern) == true else { return nil }
            return entries
        }
    }

    typealias EntriesScanner = (
        _ request: Request,
        _ remembered: [MenuEntry],
        _ probeOwners: Set<pid_t>,
        _ onStats: ((MenuScanStats) -> Void)?
    ) async -> Result?

    static let shared = ScanSession()

    private(set) var generation: UInt64 = 0
    private(set) var cycleID: UInt64 = 0
    private(set) var cycleDepth = 0
    private(set) var scanCountForTesting = 0
    private(set) var reuseCountForTesting = 0
    private(set) var coalesceCountForTesting = 0
    private(set) var lastInvalidationForTesting: Invalidation?

    var scannerForTesting: EntriesScanner?

    private var cache: [String: Any] = [:]
    private var inflight: [String: Task<Any?, Never>] = [:]
    private var screenObserver: NSObjectProtocol?

    var isCycleActive: Bool { cycleDepth > 0 }

    init() {
        installScreenObserverIfNeeded()
    }

    func resetForTesting() {
        generation = 0
        cycleID = 0
        cycleDepth = 0
        scanCountForTesting = 0
        reuseCountForTesting = 0
        coalesceCountForTesting = 0
        lastInvalidationForTesting = nil
        scannerForTesting = nil
        cache.removeAll()
        inflight.values.forEach { $0.cancel() }
        inflight.removeAll()
    }

    @discardableResult
    func beginCycle() -> UInt64 {
        if cycleDepth == 0 {
            cycleID &+= 1
            cache.removeAll()
        }
        cycleDepth += 1
        return cycleID
    }

    func endCycle() {
        guard cycleDepth > 0 else { return }
        cycleDepth -= 1
        if cycleDepth == 0 {
            cache.removeAll()
        }
    }

    func invalidate(_ reason: Invalidation) {
        generation &+= 1
        lastInvalidationForTesting = reason
        cache.removeAll()
    }

    func withCycle<T>(_ body: () async throws -> T) async rethrows -> T {
        beginCycle()
        defer { endCycle() }
        return try await body()
    }

    /// 复用当前周期内的同键结果；并发请求合并到同一次生产。
    func run<T>(
        key: String,
        force: Bool = false,
        produce: @escaping @MainActor () async -> T?
    ) async -> T? {
        if !force, isCycleActive, let cached = cache[key] as? T {
            reuseCountForTesting += 1
            return cached
        }
        if !force, let existing = inflight[key] {
            coalesceCountForTesting += 1
            return await existing.value as? T
        }
        let startedGeneration = generation
        let task = Task<Any?, Never> { @MainActor in
            await produce()
        }
        inflight[key] = task
        let value = await task.value
        if inflight[key] != nil { inflight[key] = nil }
        scanCountForTesting += 1
        if generation == startedGeneration, isCycleActive, let typed = value as? T {
            cache[key] = typed
        }
        return value as? T
    }

    func scanEntries(
        in region: CGRect,
        dividerX: CGFloat?,
        hiddenX: CGFloat? = nil,
        access: MenuAccess,
        remembered: [MenuEntry] = [],
        probeOwners: Set<pid_t> = [],
        probeUnrecordedInOverflow: Bool = false,
        source: String,
        force: Bool = false,
        timeout: Duration = .seconds(4),
        recordDiagnostics: Bool = true,
        onStats: ((MenuScanStats) -> Void)? = nil
    ) async -> [MenuEntry]? {
        let request = Request(
            region: region,
            dividerX: dividerX,
            hiddenX: hiddenX,
            access: access,
            remembered: remembered,
            probeOwners: probeOwners,
            probeUnrecordedInOverflow: probeUnrecordedInOverflow
        )
        let result = await run(key: request.cacheKey, force: force) { [weak self] () -> Result? in
            guard let self else { return nil }
            if let scanner = self.scannerForTesting {
                return await scanner(request, remembered, probeOwners, onStats)
            }
            return await Self.liveScan(
                request: request,
                remembered: remembered,
                probeOwners: probeOwners,
                source: source,
                timeout: timeout,
                recordDiagnostics: recordDiagnostics,
                onStats: onStats
            )
        }
        return result?.entries
    }

    func scanResult(
        in region: CGRect,
        dividerX: CGFloat?,
        hiddenX: CGFloat? = nil,
        access: MenuAccess,
        remembered: [MenuEntry] = [],
        probeOwners: Set<pid_t> = [],
        probeUnrecordedInOverflow: Bool = false,
        source: String,
        force: Bool = false,
        timeout: Duration = .seconds(4),
        recordDiagnostics: Bool = true,
        onStats: ((MenuScanStats) -> Void)? = nil
    ) async -> Result? {
        let request = Request(
            region: region,
            dividerX: dividerX,
            hiddenX: hiddenX,
            access: access,
            remembered: remembered,
            probeOwners: probeOwners,
            probeUnrecordedInOverflow: probeUnrecordedInOverflow
        )
        return await run(key: request.cacheKey, force: force) { [weak self] () -> Result? in
            guard let self else { return nil }
            if let scanner = self.scannerForTesting {
                return await scanner(request, remembered, probeOwners, onStats)
            }
            return await Self.liveScan(
                request: request,
                remembered: remembered,
                probeOwners: probeOwners,
                source: source,
                timeout: timeout,
                recordDiagnostics: recordDiagnostics,
                onStats: onStats
            )
        }
    }

    private static func liveScan(
        request: Request,
        remembered: [MenuEntry],
        probeOwners: Set<pid_t>,
        source: String,
        timeout: Duration,
        recordDiagnostics: Bool,
        onStats: ((MenuScanStats) -> Void)?
    ) async -> Result? {
        let flightKey = MenuReader.scanFlightKey(
            in: request.region,
            dividerX: request.dividerX,
            hiddenX: request.hiddenX,
            access: request.access,
            remembered: remembered,
            probeUnrecordedInOverflow: request.probeUnrecordedInOverflow
        )
        return await AX.runOffMain(timeout: timeout, flightKey: flightKey) {
            var captured: MenuScanStats?
            let items = try? MenuReader.entries(
                in: request.region,
                dividerX: request.dividerX,
                hiddenX: request.hiddenX,
                access: request.access,
                remembered: remembered,
                probeOwners: probeOwners,
                probeUnrecordedInOverflow: request.probeUnrecordedInOverflow
            ) { stats in
                captured = stats
                if recordDiagnostics {
                    DiagnosticsCenter.shared.recordScan(stats, source: source)
                }
                onStats?(stats)
            }
            guard let items else { return nil }
            return Result(entries: items, stats: captured)
        } ?? nil
    }

    private func installScreenObserverIfNeeded() {
        guard screenObserver == nil else { return }
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.invalidate(.screenChange)
            }
        }
    }
}
