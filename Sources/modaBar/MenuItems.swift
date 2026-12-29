import AppKit
import CryptoKit

struct MenuEntry: Identifiable {
    var id = UUID()
    let pid: pid_t
    let name: String
    let systemSymbol: String?
    let frame: CGRect
    let element: AXUIElement
    let isOverflow: Bool
    var inDrawer: Bool
    var key = ""
    var alwaysHidden = false
    var isSystem = false
    var canMove = false
    var detail = ""
    var reading: LiveReadingIdentity?
    var metric: String?
    var obscured = false
    var overflowExpanded = false
    var recovered = false
    // 系统空间不足时略掉的图标。只有保存的身份，没有可点击的菜单栏对象。
    var omitted = false
    var ephemeral = false
    var ambiguous = false
    // 补回的图标每次重新生成，用固定标识避免界面把它当成新图标而丢失悬停状态。
    static func stableID(_ key: String) -> UUID {
        Insecure.MD5.hash(data: Data(key.utf8)).withUnsafeBytes { UUID(uuid: $0.loadUnaligned(as: uuid_t.self)) }
    }
    var canLink: Bool {
        !key.isEmpty && !ambiguous && !isOverflow && (canMove || (isSystem && !key.hasSuffix("/")))
    }
    var section: MenuSection { alwaysHidden ? .hidden : (inDrawer ? .drawer : .visible) }
    var showsInDrawer: Bool { !alwaysHidden && (inDrawer || obscured) }

    // 缓存中只保留原始名称。应用自己的标题和系统项目在显示时按当前语言生成。
    var displayName: String {
        if let reading { return LiveReadingRegistry.shared.displayName(for: reading) }
        if isOverflow { return tr("更多图标") }
        if let systemSymbol, let title = MenuReader.systemTitle(systemSymbol) { return title }
        return isSystem && name.isEmpty ? tr("系统菜单") : name
    }

    var shortName: String {
        if let reading { return LiveReadingRegistry.shared.shortName(for: reading) }
        let title = displayName
        return title.components(separatedBy: " · ").first ?? title
    }

    var icon: NSImage? {
        AppIconCache.shared.icon(forPID: pid)
    }

    // MenuBarAgent 的外层分组对应实际绘制区域，内层按钮的命中区域可能越过边界。
    var artworkGroup: AXUIElement?
    var currentFrame: CGRect? { AX.frame(artworkGroup ?? element, timeout: AX.defaultTimeout) }

    fileprivate func matchesElementOrGroup(_ node: AXUIElement) -> Bool {
        CFEqual(node, element) || artworkGroup.map { CFEqual(node, $0) } == true
    }

    // 收起后，系统会移除外层分组，但应用自己的菜单项仍能返回实时读数。
    func liveTitle() -> String? {
        guard let title = AX.read(element, kAXTitleAttribute, timeout: AX.defaultTimeout) as? String, !title.isEmpty else { return nil }
        return title
    }

    enum TargetHitCheck: Equatable {
        case matched
        case obscured
        case staleFrame
        case processTerminated
        case readingMismatch
        case hitTestFailed(Int32)
        case ownerMismatch
        case roleMismatch
        case boundsMismatch
        case ambiguousOrIdentifierMismatch

        var isTransientForOverflow: Bool {
            switch self {
            case .staleFrame, .hitTestFailed, .ownerMismatch, .roleMismatch, .boundsMismatch: true
            default: false
            }
        }

        var diagnosticReason: String {
            switch self {
            case .matched: "matched"
            case .obscured: "obscured"
            case .staleFrame: "containsTargetStaleFrame"
            case .processTerminated: "containsTargetTerminated"
            case .readingMismatch: "containsTargetReadingMismatch"
            case .hitTestFailed: "containsTargetHitTestFailed"
            case .ownerMismatch: "containsTargetOwnerMismatch"
            case .roleMismatch: "containsTargetRoleMismatch"
            case .boundsMismatch: "containsTargetBoundsMismatch"
            case .ambiguousOrIdentifierMismatch: "containsTargetAmbiguousOrIdMismatch"
            }
        }
    }

    var bundlePrefix: String {
        key.split(separator: "/", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? ""
    }

    func drawerTarget(
        in entries: [MenuEntry],
        section expected: MenuSection = .drawer,
        knownLayout: IconLayout? = nil,
        appStatusItemCount: Int? = nil
    ) -> MenuEntry? {
        let matches = entries.filter { $0.pid == pid && $0.key == key && $0.isOverflow == isOverflow && $0.reading == reading }
        if let exact = matches.first(where: { CFEqual($0.element, element) }) {
            if exact.ambiguous && key.hasSuffix("/") { return nil }
            return exact.section == expected ? exact : nil
        }
        // 应用可以在进程不退出时重建状态项。只有当前仍唯一的同一模块可以重新绑定。
        guard !ambiguous, !key.isEmpty, matches.count == 1, let target = matches.first, !target.ambiguous,
              target.section == expected, target.isSystem == isSystem else { return nil }
        // 有些菜单项有稳定的 AX 标识，但不支持拖动或保存全局快捷键。
        if key.hasSuffix("/") {
            guard canLink && target.canLink else { return nil }
            if target.name != name {
                guard !isSystem, reading == nil, !bundlePrefix.isEmpty else { return nil }
                // 溢出未展开时禁止跨名重绑定，必须先触发展开避免误绑多图标应用。
                guard !entries.contains(where: { $0.isOverflow && !$0.overflowExpanded }) else { return nil }
                let sameSection = entries.filter {
                    !$0.isOverflow && $0.section == expected && ($0.pid == pid || $0.bundlePrefix == bundlePrefix)
                }
                let unnamedInBar = entries.filter {
                    !$0.isOverflow && $0.key.hasSuffix("/") && ($0.pid == pid || $0.bundlePrefix == bundlePrefix)
                }
                guard sameSection.count == 1, unnamedInBar.count == 1 else { return nil }
                if let knownLayout {
                    let layoutKeys = Set(knownLayout.order.values.joined().filter { $0.hasPrefix(bundlePrefix + "/") })
                    guard layoutKeys.count <= 1 else { return nil }
                }
                if entries.contains(where: { $0.isOverflow || $0.obscured }) {
                    guard appStatusItemCount == 1 else { return nil }
                }
            }
        }
        return target
    }

    func resolveOmittedTarget(in entries: [MenuEntry]) -> MenuEntry? {
        let exact = entries.filter { !$0.isOverflow && $0.key == key }
        if exact.count == 1 { return exact[0].ambiguous ? nil : exact[0] }
        guard exact.isEmpty, ephemeral, key.hasSuffix("/") else { return nil }
        guard !entries.contains(where: { $0.isOverflow && !$0.overflowExpanded }) else { return nil }
        let byPID = entries.filter { !$0.isOverflow && !$0.isSystem && $0.pid == pid && $0.key.hasPrefix(key) }
        return byPID.count == 1 && !byPID[0].ambiguous ? byPID[0] : nil
    }

    static func framesMatchTarget(hitBounds: CGRect, targetFrame: CGRect, point: CGPoint) -> Bool {
        guard hitBounds.contains(point), targetFrame.contains(point), hitBounds.intersects(targetFrame) else {
            return false
        }
        if hitBounds == targetFrame { return true }
        return abs(hitBounds.midX - targetFrame.midX) <= 4
            && abs(hitBounds.width - targetFrame.width) <= 8
            && abs(hitBounds.midY - targetFrame.midY) <= 4
            && abs(hitBounds.height - targetFrame.height) <= 12
            && hitBounds.minX >= targetFrame.minX - 6
            && hitBounds.maxX <= targetFrame.maxX + 6
    }

    static func unwrapSingleChildGroup<Node>(
        from root: Node,
        maxDepth: Int = 2,
        matchesRoot: (Node) -> Bool,
        matchesElement: (Node) -> Bool,
        roleOf: (Node) -> String?,
        childrenOf: (Node) -> [Node]
    ) -> (matched: Bool, leaf: Node) {
        if matchesRoot(root) { return (true, root) }
        var current = root
        for _ in 0..<maxDepth {
            guard roleOf(current) == kAXGroupRole else { break }
            let children = childrenOf(current)
            guard children.count == 1, let onlyChild = children.first else { break }
            if matchesElement(onlyChild) { return (true, onlyChild) }
            current = onlyChild
        }
        return (false, current)
    }

    static func evaluateHitProxy(
        expectedPID: pid_t,
        hitOwnerPID: pid_t?,
        hitRole: String?,
        hitBounds: CGRect?,
        targetFrame: CGRect,
        point: CGPoint,
        ambiguous: Bool,
        expectedReading: LiveReadingIdentity?,
        hitReading: LiveReadingIdentity?,
        expectedIdentifier: String,
        hitIdentifier: String,
        itemFrame: @autoclosure () -> CGRect? = nil
    ) -> TargetHitCheck {
        guard hitOwnerPID == expectedPID else { return .ownerMismatch }
        guard hitRole == kAXMenuBarItemRole else { return .roleMismatch }
        guard let hitBounds else { return .boundsMismatch }
        if !framesMatchTarget(hitBounds: hitBounds, targetFrame: targetFrame, point: point) {
            // macOS 27.3 的 38×30 分组内，按钮可能是 24×24，也可能是上下各伸出 2 点的 24×34。
            // 只允许原按钮的实时边界完全匹配，水平方向仍须落在同一分组内。
            guard hitBounds.contains(point), targetFrame.contains(point),
                  targetFrame.insetBy(dx: 0, dy: -2).contains(hitBounds),
                  abs(hitBounds.midX - targetFrame.midX) <= 1,
                  abs(hitBounds.midY - targetFrame.midY) <= 1,
                  itemFrame() == hitBounds else { return .boundsMismatch }
        }
        if expectedReading != nil {
            return hitReading == expectedReading ? .matched : .readingMismatch
        }
        return !ambiguous && hitIdentifier == expectedIdentifier ? .matched : .ambiguousOrIdentifierMismatch
    }

    // 收放菜单栏时，系统可以把同一个 AX 代理重新绑定到同进程的另一个按钮。
    // 标识必须和扫描时保存的身份一致，不能只比较两个实时代理。
    func matchesIdentity(identifier: String, title: @autoclosure () -> String) -> Bool {
        if isOverflow { return identifier.hasPrefix("menu-bar-overflow-indicator") }
        if let reading {
            return LiveReadingRegistry.shared.identify(bundleIdentifier: bundlePrefix, identifier: identifier, title: title()) == reading
        }
        return key == bundlePrefix + "/" + identifier
    }

    private func matchesCurrentIdentity(_ identifier: String, timeout: Float) -> Bool {
        matchesIdentity(identifier: identifier, title: liveTitle() ?? AX.read(element, kAXDescriptionAttribute, timeout: timeout) as? String ?? "")
    }

    func verifyTarget(at point: CGPoint) -> TargetHitCheck {
        guard !obscured else { return .obscured }
        AX.setTimeout(element, seconds: AX.defaultTimeout)
        if let artworkGroup { AX.setTimeout(artworkGroup, seconds: AX.defaultTimeout) }
        guard frame.contains(point), let current = currentFrame, current.contains(point) else { return .staleFrame }
        guard NSRunningApplication(processIdentifier: pid)?.isTerminated == false else { return .processTerminated }
        guard let expectedIdentifier = AX.identifier(element),
              matchesCurrentIdentity(expectedIdentifier, timeout: AX.defaultTimeout) else {
            return reading == nil ? .ambiguousOrIdentifierMismatch : .readingMismatch
        }
        let (result, rawHit) = AX.elementAtPosition(point, timeout: AX.systemWideTimeout)
        guard result == .success, let hit = rawHit else { return .hitTestFailed(result.rawValue) }
        // 27 上命中测试与 MenuBarAgent 枚举可能返回外层分组或不同的辅助功能代理；严禁穿透 AXWindow 或多子项容器。
        let unwrapped = Self.unwrapSingleChildGroup(
            from: hit,
            maxDepth: 2,
            matchesRoot: { CFEqual($0, element) },
            matchesElement: { CFEqual($0, element) },
            roleOf: { AX.read($0, kAXRoleAttribute, timeout: AX.defaultTimeout) as? String },
            childrenOf: { AX.children($0, timeout: AX.defaultTimeout) }
        )
        if unwrapped.matched { return .matched }
        let hitElement = unwrapped.leaf
        AX.setTimeout(hitElement, seconds: AX.defaultTimeout)
        var owner: pid_t = 0
        let ownerStatus = AXUIElementGetPid(hitElement, &owner)
        let hitRole = AX.read(hitElement, kAXRoleAttribute, timeout: AX.defaultTimeout) as? String
        let hitBounds = AX.frame(hit, timeout: AX.defaultTimeout) ?? AX.frame(hitElement, timeout: AX.defaultTimeout)
        guard let hitIdentifier = AX.identifier(hitElement) else { return .ambiguousOrIdentifierMismatch }
        let hitReading: LiveReadingIdentity?
        if reading != nil {
            let bundle = NSRunningApplication(processIdentifier: owner)?.bundleIdentifier ?? ""
            let title = AX.read(hitElement, kAXTitleAttribute) as? String ?? ""
            let label = title.isEmpty ? AX.read(hitElement, kAXDescriptionAttribute) as? String ?? "" : title
            hitReading = LiveReadingRegistry.shared.identify(bundleIdentifier: bundle, identifier: hitIdentifier, title: label)
        } else {
            hitReading = nil
        }
        return Self.evaluateHitProxy(
            expectedPID: pid,
            hitOwnerPID: ownerStatus == .success ? owner : nil,
            hitRole: hitRole,
            hitBounds: hitBounds,
            targetFrame: current,
            point: point,
            ambiguous: ambiguous,
            expectedReading: reading,
            hitReading: hitReading,
            expectedIdentifier: expectedIdentifier,
            hitIdentifier: hitIdentifier,
            itemFrame: artworkGroup == nil ? nil : AX.frame(element, timeout: AX.defaultTimeout)
        )
    }

    func verifyTargetOffMain(at point: CGPoint, timeout: Duration = .milliseconds(300)) async -> TargetHitCheck? {
        let entry = self
        return await AX.runOffMain(timeout: timeout) { entry.verifyTarget(at: point) }
    }

    func containsTarget(at point: CGPoint) -> Bool {
        verifyTarget(at: point) == .matched
    }

    func containsTargetOffMain(at point: CGPoint, timeout: Duration = .milliseconds(300)) async -> Bool {
        await verifyTargetOffMain(at: point, timeout: timeout) == .matched
    }

    func isAXTargetValid(timeout: Float = AX.defaultTimeout) -> Bool {
        guard MenuAccess.current().permits(NSRunningApplication(processIdentifier: pid)?.bundleIdentifier),
              NSRunningApplication(processIdentifier: pid)?.isTerminated == false else {
            return false
        }
        AX.setTimeout(element, seconds: timeout)
        var currentPID: pid_t = 0
        guard AXUIElementGetPid(element, &currentPID) == .success, currentPID == pid,
              AX.read(element, kAXRoleAttribute, timeout: timeout) != nil,
              let identifier = AX.identifier(element, timeout: timeout) else { return false }
        return matchesCurrentIdentity(identifier, timeout: timeout)
    }

    enum AXPressOutcome: Equatable {
        case succeeded
        case cannotComplete
        case failed
    }

    func performAXPress(timeout: CFTimeInterval = 0.45, checkValid: Bool = true) -> AXPressOutcome {
        let clamped = AX.clampedTimeout(Float(timeout))
        if checkValid && !isAXTargetValid(timeout: clamped) { return .failed }
        AX.setTimeout(element, seconds: clamped)
        let result = AXUIElementPerformAction(element, kAXPressAction as CFString)
        switch result {
        case .success: return .succeeded
        case .cannotComplete: return .cannotComplete
        default: return .failed
        }
    }

    func activate(timeout: CFTimeInterval = 1.5) -> Bool {
        // 有些应用会等菜单跟踪结束才响应，超时后重复点击会立即合上菜单。
        performAXPress(timeout: timeout, checkValid: true) != .failed
    }
}

/// 后台辅助进程（例如 Lark Helper）归到包含它的 App，向用户显示主 App 的名称和图标。
enum AppOwner {
    static func enclosingApp(of url: URL) -> URL? {
        let parts = url.pathComponents
        guard let index = parts.firstIndex(where: { $0.lowercased().hasSuffix(".app") }), index < parts.count - 1 else { return nil }
        return URL(fileURLWithPath: NSString.path(withComponents: Array(parts[...index])), isDirectory: true)
    }

    // 内嵌但独立运行的普通 App 保留自己的身份。
    static func url(of app: NSRunningApplication) -> URL? {
        app.activationPolicy == .regular ? nil : app.bundleURL.flatMap(enclosingApp)
    }

    static func enclosingBundle(of bundle: String) -> String? {
        NSRunningApplication.runningApplications(withBundleIdentifier: bundle).first?.bundleURL
            .flatMap(enclosingApp).flatMap { Bundle(url: $0)?.bundleIdentifier }
    }

    /// 图标所属的主应用。装在个人资源库里的辅助程序，按标识逐级找到安装的主应用。
    static func host(of pid: pid_t) -> (url: URL, name: String)? {
        guard let app = NSRunningApplication(processIdentifier: pid), let bundle = app.bundleURL else { return nil }
        if let url = enclosingApp(of: bundle) { return (url, name(of: url)) }
        if !MenuBarRoom.honors(bundle), let id = app.bundleIdentifier {
            let parts = id.split(separator: ".")
            for count in stride(from: parts.count - 1, to: 2, by: -1) {
                if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: parts.prefix(count).joined(separator: ".")) {
                    return (url, name(of: url))
                }
            }
        }
        return (bundle, app.localizedName ?? name(of: bundle))
    }

    static func name(of app: NSRunningApplication) -> String? {
        url(of: app).map(name) ?? app.localizedName
    }

    static func name(of url: URL) -> String {
        let url = enclosingApp(of: url) ?? url
        if let id = Bundle(url: url)?.bundleIdentifier,
           let name = NSRunningApplication.runningApplications(withBundleIdentifier: id).first?.localizedName { return name }
        let name = FileManager.default.displayName(atPath: url.path)
        return name.hasSuffix(".app") ? String(name.dropLast(4)) : name
    }
}

enum AX {
    static let defaultTimeout: Float = 0.2
    static let systemWideTimeout: Float = 0.25
    static let minTimeout: Float = 0.05
    static let maxTimeout: Float = 2.0

    static let defaultMaxConcurrentOperationCount = 4
    static let maxQueuedOperationCount = 4
    static let maxZombieOperationCount = 4

    static let defaultOperationQueue: OperationQueue = {
        let queue = OperationQueue()
        queue.name = "com.modainnovation.modabar.ax"
        queue.qualityOfService = .userInitiated
        queue.maxConcurrentOperationCount = defaultMaxConcurrentOperationCount
        return queue
    }()

    private static let timeoutQueue = DispatchQueue(label: "com.modainnovation.modabar.ax.timeout", qos: .userInitiated)
    private static let offMainQueueFlag = "com.modainnovation.modabar.ax.offMain"
    private static let queueStateLock = NSLock()
    private static let queueStates = NSMapTable<OperationQueue, OffMainQueueState>.weakToStrongObjects()
    private static let flightLock = NSLock()
    private static var flights: [String: OffMainFlight] = [:]

    static var isOnOffMainQueue: Bool {
        Thread.current.threadDictionary[offMainQueueFlag] as? Bool == true
    }

    static func flightWaiterCountForTesting(_ key: String) -> Int {
        let flight = flightLock.withLock { flights[key] }
        return flight?.waiterCount ?? 0
    }

    static func resetOffMainStateForTesting() {
        flightLock.withLock { flights.removeAll() }
        queueStateLock.withLock {
            if let enumerator = queueStates.objectEnumerator() {
                for case let state as OffMainQueueState in enumerator {
                    state.reset()
                }
            }
        }
        defaultOperationQueue.maxConcurrentOperationCount = defaultMaxConcurrentOperationCount
    }

    static func clampedTimeout(_ seconds: Float) -> Float {
        guard seconds.isFinite && seconds > 0 else { return defaultTimeout }
        return min(max(seconds, minTimeout), maxTimeout)
    }

    @discardableResult
    static func setTimeout(_ element: AXUIElement, seconds: Float = defaultTimeout) -> AXError {
        AXUIElementSetMessagingTimeout(element, clampedTimeout(seconds))
    }

    static func systemWide(timeout: Float = systemWideTimeout) -> AXUIElement {
        let element = AXUIElementCreateSystemWide()
        setTimeout(element, seconds: timeout)
        return element
    }

    static func elementAtPosition(_ point: CGPoint, timeout: Float = systemWideTimeout) -> (AXError, AXUIElement?) {
        var hit: AXUIElement?
        let result = AXUIElementCopyElementAtPosition(systemWide(timeout: timeout), Float(point.x), Float(point.y), &hit)
        if result == .success, let hit {
            setTimeout(hit, seconds: timeout)
        }
        return (result, hit)
    }

    private static func timeoutNanoseconds(_ duration: Duration) -> UInt64 {
        let (seconds, attoseconds) = duration.components
        if seconds < 0 { return 1_000_000 }
        if seconds >= 60 { return 60_000_000_000 }
        let total = UInt64(seconds) * 1_000_000_000 + UInt64(max(0, attoseconds) / 1_000_000_000)
        return min(max(total, 1_000_000), 60_000_000_000)
    }

    private final class OnceResume<T>: @unchecked Sendable {
        private let lock = NSLock()
        private var continuation: CheckedContinuation<T?, Never>?
        private var timeoutWorkItem: DispatchWorkItem?
        private var operation: Operation?
        private var abandonHandler: ((Operation?) -> Void)?
        private var completed = false

        var isCompleted: Bool { lock.withLock { completed } }

        func install(
            _ continuation: CheckedContinuation<T?, Never>,
            timeout: Duration,
            on queue: DispatchQueue,
            onAbandoned: ((Operation?) -> Void)? = nil
        ) -> Bool {
            let work = DispatchWorkItem { [weak self] in self?.resume(nil, abandoned: true) }
            let installed = lock.withLock { () -> Bool in
                guard !completed else { return false }
                self.continuation = continuation
                self.timeoutWorkItem = work
                self.abandonHandler = onAbandoned
                return true
            }
            guard installed else { return false }
            let nanos = Int(min(AX.timeoutNanoseconds(timeout), UInt64(Int.max)))
            queue.asyncAfter(deadline: .now() + .nanoseconds(nanos), execute: work)
            return true
        }

        func setOperation(_ op: Operation) {
            let alreadyDone = lock.withLock { () -> Bool in
                if completed { return true }
                operation = op
                return false
            }
            if alreadyDone { op.cancel() }
        }

        func cancel() {
            resume(nil, abandoned: true)
        }

        func resume(_ value: T?, abandoned: Bool = false) {
            let (cont, work, op, handler) = lock.withLock { () -> (CheckedContinuation<T?, Never>?, DispatchWorkItem?, Operation?, ((Operation?) -> Void)?) in
                guard !completed else { return (nil, nil, nil, nil) }
                completed = true
                defer {
                    continuation = nil
                    timeoutWorkItem = nil
                    operation = nil
                    abandonHandler = nil
                }
                return (continuation, timeoutWorkItem, operation, abandonHandler)
            }
            work?.cancel()
            if abandoned || value == nil { op?.cancel() }
            if abandoned { handler?(op) }
            cont?.resume(returning: value)
        }
    }

    private final class OffMainQueueState: @unchecked Sendable {
        private let lock = NSLock()
        let baseConcurrency: Int
        private var zombieOps: Set<ObjectIdentifier> = []

        init(baseConcurrency: Int) {
            self.baseConcurrency = max(1, baseConcurrency)
        }

        var zombieCount: Int { lock.withLock { zombieOps.count } }

        func reset() {
            lock.withLock { zombieOps.removeAll() }
        }

        func markZombie(_ operation: Operation, on queue: OperationQueue) {
            lock.withLock {
                zombieOps.insert(ObjectIdentifier(operation))
                applyConcurrency(on: queue)
            }
        }

        func finish(_ operation: Operation, on queue: OperationQueue) {
            lock.withLock {
                zombieOps.remove(ObjectIdentifier(operation))
                applyConcurrency(on: queue)
            }
        }

        private func applyConcurrency(on queue: OperationQueue) {
            let cap = baseConcurrency + AX.maxZombieOperationCount
            queue.maxConcurrentOperationCount = min(baseConcurrency + zombieOps.count, cap)
        }
    }

    private final class OffMainFlight: @unchecked Sendable {
        private let lock = NSLock()
        private var completed = false
        private var result: Any?
        private var waiters: [CheckedContinuation<Any?, Never>] = []

        func wait() async -> Any? {
            await withCheckedContinuation { continuation in
                let snapshot: (Bool, Any?) = lock.withLock {
                    if completed { return (true, result) }
                    waiters.append(continuation)
                    return (false, nil)
                }
                if snapshot.0 {
                    continuation.resume(returning: snapshot.1)
                }
            }
        }

        func finish(_ value: Any?) {
            let pending: [CheckedContinuation<Any?, Never>] = lock.withLock {
                guard !completed else { return [] }
                completed = true
                result = value
                defer { waiters.removeAll() }
                return waiters
            }
            pending.forEach { $0.resume(returning: value) }
        }

        var waiterCount: Int { lock.withLock { waiters.count } }
    }

    private static func queueState(for queue: OperationQueue) -> OffMainQueueState {
        queueStateLock.lock()
        defer { queueStateLock.unlock() }
        if let existing = queueStates.object(forKey: queue) { return existing }
        let created = OffMainQueueState(baseConcurrency: queue.maxConcurrentOperationCount)
        queueStates.setObject(created, forKey: queue)
        return created
    }

    private static func isQueueSaturated(_ queue: OperationQueue) -> Bool {
        let state = queueState(for: queue)
        if state.zombieCount >= maxZombieOperationCount &&
            queue.operationCount >= queue.maxConcurrentOperationCount {
            return true
        }
        return queue.operationCount >= state.baseConcurrency + maxQueuedOperationCount
    }

    private static func beginFlight(_ key: String) -> (OffMainFlight, Bool) {
        flightLock.lock()
        defer { flightLock.unlock() }
        if let existing = flights[key] { return (existing, false) }
        let flight = OffMainFlight()
        flights[key] = flight
        return (flight, true)
    }

    private static func endFlight(_ key: String, flight: OffMainFlight, value: Any?) {
        flight.finish(value)
        flightLock.withLock {
            if flights[key] === flight { flights[key] = nil }
        }
    }

    private static func enterOffMainQueue() {
        Thread.current.threadDictionary[offMainQueueFlag] = true
    }

    private static func leaveOffMainQueue() {
        Thread.current.threadDictionary[offMainQueueFlag] = nil
    }

    static func runOffMain<T>(
        timeout: Duration = .milliseconds(600),
        operationQueue: OperationQueue = defaultOperationQueue,
        flightKey: String? = nil,
        _ work: @escaping () -> T
    ) async -> T? {
        guard !Task.isCancelled else { return nil }
        if let flightKey {
            let (flight, isLeader) = beginFlight(flightKey)
            if !isLeader {
                let waiter = OnceResume<T>()
                return await withTaskCancellationHandler {
                    await withCheckedContinuation { continuation in
                        guard waiter.install(continuation, timeout: timeout, on: timeoutQueue) else {
                            continuation.resume(returning: nil)
                            return
                        }
                        Task {
                            let value = await flight.wait() as? T
                            waiter.resume(value)
                        }
                    }
                } onCancel: {
                    waiter.cancel()
                }
            }
            let value: T? = await executeOffMain(timeout: timeout, operationQueue: operationQueue, work)
            endFlight(flightKey, flight: flight, value: value)
            return value
        }
        return await executeOffMain(timeout: timeout, operationQueue: operationQueue, work)
    }

    private static func executeOffMain<T>(
        timeout: Duration,
        operationQueue: OperationQueue,
        _ work: @escaping () -> T
    ) async -> T? {
        guard !Task.isCancelled else { return nil }
        if isQueueSaturated(operationQueue) {
            DiagnosticsCenter.shared.log(
                level: .warning,
                category: "ax",
                event: "queue_saturated",
                fields: [
                    "operationCount": String(operationQueue.operationCount),
                    "maxConcurrent": String(operationQueue.maxConcurrentOperationCount),
                    "queuedLimit": String(maxQueuedOperationCount),
                    "zombies": String(queueState(for: operationQueue).zombieCount),
                ]
            )
            return nil
        }
        let state = OnceResume<T>()
        let queueState = queueState(for: operationQueue)
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                let op = BlockOperation {
                    enterOffMainQueue()
                    defer { leaveOffMainQueue() }
                    guard !state.isCompleted else { return }
                    let value = work()
                    if state.isCompleted {
                        DiagnosticsCenter.shared.log(
                            level: .info,
                            category: "ax",
                            event: "late_result_discarded",
                            fields: ["reason": "completed"]
                        )
                        return
                    }
                    state.resume(value)
                }
                op.completionBlock = { [weak op] in
                    guard let op else { return }
                    queueState.finish(op, on: operationQueue)
                }
                guard state.install(continuation, timeout: timeout, on: timeoutQueue, onAbandoned: { abandoned in
                    guard let abandoned, abandoned.isExecuting else { return }
                    queueState.markZombie(abandoned, on: operationQueue)
                    DiagnosticsCenter.shared.log(
                        level: .warning,
                        category: "ax",
                        event: "offmain_timeout",
                        fields: [
                            "zombies": String(queueState.zombieCount),
                            "operationCount": String(operationQueue.operationCount),
                        ]
                    )
                }) else {
                    continuation.resume(returning: nil)
                    return
                }
                state.setOperation(op)
                operationQueue.addOperation(op)
            }
        } onCancel: {
            state.cancel()
        }
    }

    private static func copyAttribute(_ element: AXUIElement, _ attribute: String, timeout: Float,
                                      collector: MenuScanCollector?) -> (status: AXError, value: CFTypeRef?) {
        setTimeout(element, seconds: timeout)
        var result: CFTypeRef?
        let status = AXUIElementCopyAttributeValue(element, attribute as CFString, &result)
        if status != .success { collector?.recordAXError(status) }
        return (status, status == .success ? result : nil)
    }

    static func read(_ element: AXUIElement, _ attribute: String, timeout: Float = defaultTimeout, collector: MenuScanCollector? = nil) -> CFTypeRef? {
        copyAttribute(element, attribute, timeout: timeout, collector: collector).value
    }

    static func identifier(_ element: AXUIElement, timeout: Float = defaultTimeout, collector: MenuScanCollector? = nil) -> String? {
        let result = copyAttribute(element, kAXIdentifierAttribute, timeout: timeout, collector: collector)
        return identifier(status: result.status, value: result.value)
    }

    // 空标识是有效的单图标身份。超时、权限变化或代理失效时无法确认身份。
    static func identifier(status: AXError, value: CFTypeRef?) -> String? {
        switch status {
        case .success: value as? String
        case .attributeUnsupported, .noValue: ""
        default: nil
        }
    }

    static func children(_ element: AXUIElement, _ attribute: String = kAXChildrenAttribute, timeout: Float = defaultTimeout, collector: MenuScanCollector? = nil) -> [AXUIElement] {
        read(element, attribute, timeout: timeout, collector: collector) as? [AXUIElement] ?? []
    }

    static func frame(_ element: AXUIElement, timeout: Float = defaultTimeout, collector: MenuScanCollector? = nil) -> CGRect? {
        guard let value = read(element, "AXFrame", timeout: timeout, collector: collector), CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
        var frame = CGRect.zero
        guard AXValueGetValue(value as! AXValue, .cgRect, &frame), !frame.isEmpty else { return nil }
        return frame
    }

    static func supportsPress(_ element: AXUIElement, timeout: Float = defaultTimeout, collector: MenuScanCollector? = nil) -> Bool? {
        setTimeout(element, seconds: timeout)
        var actions: CFArray?
        let status = AXUIElementCopyActionNames(element, &actions)
        if status != .success { collector?.recordAXError(status) }
        return supportsPress(status: status, actions: actions as? [String])
    }

    static func supportsPress(status: AXError, actions: [String]?) -> Bool? {
        switch status {
        case .success: actions?.contains(kAXPressAction) == true
        case .actionUnsupported, .attributeUnsupported, .noValue, .notImplemented: false
        default: nil
        }
    }
}

enum MenuReader {
    static func scanFlightKey(
        in region: CGRect,
        dividerX: CGFloat?,
        hiddenX: CGFloat? = nil,
        access: MenuAccess,
        remembered: [MenuEntry] = [],
        probeUnrecordedInOverflow: Bool = false
    ) -> String {
        let rememberedKeys = remembered.map(\.key).sorted().joined(separator: ",")
        return [
            "menu-scan",
            String(Int(region.minX.rounded())),
            String(Int(region.minY.rounded())),
            String(Int(region.width.rounded())),
            String(Int(region.height.rounded())),
            dividerX.map { String(Int($0.rounded())) } ?? "-",
            hiddenX.map { String(Int($0.rounded())) } ?? "-",
            String(describing: access),
            probeUnrecordedInOverflow ? "probe" : "noprobe",
            rememberedKeys,
        ].joined(separator: ":")
    }

    static func menuEnd(pid: pid_t, region: CGRect) -> CGFloat? {
        let app = AXUIElementCreateApplication(pid)
        AX.setTimeout(app, seconds: 0.12)
        guard let menu = AX.read(app, kAXMenuBarAttribute, timeout: 0.12), CFGetTypeID(menu) == AXUIElementGetTypeID() else { return nil }
        return AX.children(menu as! AXUIElement, timeout: 0.12).compactMap { AX.frame($0, timeout: 0.12) }
            .filter { !$0.isEmpty && $0.intersects(region) }.map(\.maxX).max()
    }

    /// 系统临时放在图标左侧的内容：更多图标、实时活动、屏幕共享等胶囊。
    nonisolated static let transientItems = ["menu-bar-overflow-indicator", "live-activity-pill-", "av-module-pill-"]

    static func transientStart(in region: CGRect) -> CGFloat? {
        guard let pid = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.MenuBarAgent").first?.processIdentifier else { return nil }
        let app = AXUIElementCreateApplication(pid)
        AX.setTimeout(app, seconds: 0.12)
        return AX.children(app, kAXWindowsAttribute, timeout: 0.12)
            .filter { AX.frame($0, timeout: 0.12).map { $0.intersects(region) && $0.height <= 72 } == true }
            .flatMap { AX.children($0, timeout: 0.12) }
            .compactMap { item in
                guard let name = AX.read(item, kAXIdentifierAttribute, timeout: 0.12) as? String,
                      transientItems.contains(where: name.hasPrefix), let frame = AX.frame(item, timeout: 0.12),
                      region.contains(CGPoint(x: frame.midX, y: frame.midY)) else { return nil }
                return frame.minX
            }.min()
    }

    static func overflow(in region: CGRect) -> MenuEntry? {
        guard let pid = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.MenuBarAgent").first?.processIdentifier else { return nil }
        let app = AXUIElementCreateApplication(pid)
        AX.setTimeout(app, seconds: 0.12)
        for window in AX.children(app, kAXWindowsAttribute, timeout: 0.12) {
            guard let frame = AX.frame(window, timeout: 0.12), frame.intersects(region), frame.height <= 72 else { continue }
            for group in AX.children(window, timeout: 0.12) {
                guard let name = AX.read(group, kAXIdentifierAttribute, timeout: 0.12) as? String,
                      name.hasPrefix("menu-bar-overflow-indicator"), let rect = AX.frame(group, timeout: 0.12),
                      region.contains(CGPoint(x: rect.midX, y: rect.midY)) else { continue }
                return overflowEntry(pid: pid, element: group, name: name, rect: rect)
            }
        }
        return nil
    }

    // 始终隐藏分隔线左侧有没有其他应用的图标。有溢出时坐标不可靠，返回 nil。
    static func hasItem(leftOf x: CGFloat, in region: CGRect) -> Bool? {
        guard overflow(in: region) == nil,
              let pid = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.MenuBarAgent").first?.processIdentifier else { return nil }
        let app = AXUIElementCreateApplication(pid)
        AX.setTimeout(app, seconds: 0.12)
        guard let window = AX.children(app, kAXWindowsAttribute, timeout: 0.12).first(where: {
            AX.frame($0, timeout: 0.12).map { $0.intersects(region) && $0.height <= 72 } == true
        }) else { return nil }
        return AX.children(window, timeout: 0.12).contains { group in
            // 系统胶囊不在分组里，不算图标。
            guard let rect = AX.frame(group, timeout: 0.12), rect.midX < x,
                  AX.read(group, kAXRoleAttribute, timeout: 0.12) as? String == kAXGroupRole,
                  let child = AX.children(group, timeout: 0.12).first else { return false }
            var owner: pid_t = 0
            return AXUIElementGetPid(child, &owner) == .success && owner != getpid()
        }
    }

    private static func overflowEntry(pid: pid_t, element: AXUIElement, name: String, rect: CGRect) -> MenuEntry {
        MenuEntry(pid: pid, name: "更多图标", systemSymbol: "chevron.left.2", frame: rect,
                  element: element, isOverflow: true, inDrawer: true, overflowExpanded: name.hasSuffix("-expanded"))
    }

    enum ReadError: Error { case accessDenied, incomplete }

    static func hasMenu(in pid: pid_t) -> Bool {
        let app = AXUIElementCreateApplication(pid)
        AX.setTimeout(app, seconds: 0.1)
        guard let menu = AX.read(app, kAXExtrasMenuBarAttribute, timeout: 0.1), CFGetTypeID(menu) == AXUIElementGetTypeID() else { return false }
        let extrasBar = menu as! AXUIElement
        return !AX.children(extrasBar, timeout: 0.1).isEmpty
    }

    static func extrasItemCount(of pid: pid_t) -> Int? {
        let app = AXUIElementCreateApplication(pid)
        AX.setTimeout(app, seconds: 0.07)
        guard let extras = AX.read(app, kAXExtrasMenuBarAttribute, timeout: 0.07), CFGetTypeID(extras) == AXUIElementGetTypeID() else {
            return nil
        }
        return AX.children(extras as! AXUIElement, timeout: 0.07).count
    }

    static func entries(in region: CGRect, dividerX: CGFloat?, hiddenX: CGFloat? = nil, access: MenuAccess,
                        remembered: [MenuEntry] = [], probeOwners: Set<pid_t> = [],
                        probeUnrecordedInOverflow: Bool = false,
                        requireComplete: Bool = false,
                        onStats: ((MenuScanStats) -> Void)? = nil) throws -> [MenuEntry] {
        let collector = MenuScanCollector()
        do {
            var dividerX = dividerX
            var hiddenX = hiddenX
            var items = try read(in: region, dividerX: &dividerX, hiddenX: &hiddenX, access: access, collector: collector)
            if access == .full {
                // 代理折叠时可能省略外层分组。仅查询缓存中缺失的应用，避免用部分结果覆盖有效身份。
                let live = Set(items.map(\.key))
                let livePIDs = Set(items.map(\.pid))
                let missingBundles = Set(remembered.compactMap { item -> String? in
                    guard !live.contains(item.key) else { return nil }
                    return item.key.split(separator: "/").first.map(String.init)
                })
                var recoveredOwners = Set(NSWorkspace.shared.runningApplications.compactMap { app in
                    guard !app.isTerminated, let bundle = app.bundleIdentifier,
                          missingBundles.contains(bundle) else { return nil }
                    return app.processIdentifier
                }).union(probeOwners)
                if probeUnrecordedInOverflow && items.contains(where: { $0.isOverflow || $0.obscured }) {
                    let unrecorded = NSWorkspace.shared.runningApplications.compactMap { app -> pid_t? in
                        guard !app.isTerminated, app.activationPolicy != .prohibited,
                              app.processIdentifier != getpid(),
                              let bundle = app.bundleIdentifier,
                              !bundle.hasPrefix("com.apple."),
                              bundle != "com.modainnovation.modabar",
                              !livePIDs.contains(app.processIdentifier) else { return nil }
                        return app.processIdentifier
                    }
                    recoveredOwners.formUnion(unrecorded)
                }
                if !recoveredOwners.isEmpty {
                    var recovered = applicationEntries(Array(recoveredOwners), region: region,
                                                       dividerX: dividerX, hiddenX: hiddenX,
                                                       collector: collector)
                    applyOverflowState(&recovered, overflow: items.first(where: \.isOverflow), dividerX: dividerX)
                    let existing = Set(items.map { "\($0.pid)|\($0.key)|\($0.reading?.token ?? "")" })
                    items.append(contentsOf: recovered.filter {
                        !existing.contains("\($0.pid)|\($0.key)|\($0.reading?.token ?? "")")
                    })
                }
            }
            if access == .full, let overflow = items.first(where: \.isOverflow), !remembered.isEmpty {
                let live = Set(items.map(\.key))
                // 极窄屏会连溢出栈内的对象也省略。只复用同一进程内仍可查询的原生对象，不复用旧坐标。
                for old in remembered where old.canMove && !old.isSystem && !live.contains(old.key) {
                    guard !Task.isCancelled, let app = NSRunningApplication(processIdentifier: old.pid),
                          !app.isTerminated, let bundle = app.bundleIdentifier, old.key.hasPrefix(bundle + "/"),
                          var item = entry(for: old.element, frame: overflow.frame, boundary: nil, agent: nil, collector: collector),
                          item.pid == old.pid, item.key == old.key, item.reading == old.reading else { continue }
                    item.obscured = true
                    item.recovered = true
                    item.inDrawer = old.inDrawer
                    item.alwaysHidden = old.alwaysHidden
                    items.append(item)
                }
            }
            // 命中测试只用于挑选副本。系统无响应时，本次扫描余下的项目按可见性回退。
            var hitTestingAvailable = true
            let unresolved = collector.unresolvedOwners
            if requireComplete && !unresolved.isEmpty { throw ReadError.incomplete }
            items = resolvedEntries(items, unresolvedOwners: unresolved) { point in
                guard hitTestingAvailable, !Task.isCancelled else { return nil }
                let (status, hit) = AX.elementAtPosition(point, timeout: AX.minTimeout)
                guard status == .success else {
                    collector.recordAXError(status)
                    if status == .cannotComplete || status == .apiDisabled { hitTestingAvailable = false }
                    return nil
                }
                return hit
            }
            let safeHiddenX = MenuSection.validHidden(hiddenX, leftOf: dividerX)
            for index in items.indices {
                if items[index].inDrawer, let safeHiddenX, items[index].frame.midX < safeHiddenX {
                    items[index].alwaysHidden = true
                }
            }
            onStats?(collector.finish(entries: items))
            return items
        } catch ReadError.accessDenied {
            collector.markAccessDenied()
            onStats?(collector.finish(entries: []))
            throw ReadError.accessDenied
        } catch {
            onStats?(collector.finish(entries: []))
            throw error
        }
    }

    static func applyOverflowState(_ entries: inout [MenuEntry], overflow: MenuEntry?, dividerX: CGFloat?) {
        guard let overflow else { return }
        for index in entries.indices {
            entries[index].obscured = entries[index].frame.intersects(overflow.frame)
                || (!overflow.overflowExpanded && entries[index].frame.minX < overflow.frame.maxX)
            if entries[index].obscured || dividerX == nil {
                entries[index].inDrawer = true
            }
        }
    }

    static func mergeExpandedEntries(expanded: [MenuEntry], fallback: [MenuEntry]) -> [MenuEntry] {
        let existing = Set(expanded.map { "\($0.pid)|\($0.key)|\($0.reading?.token ?? "")" })
        let hasOverflow = expanded.contains(where: \.isOverflow)
        var merged = expanded
        for var item in fallback where !item.isOverflow {
            let identity = "\(item.pid)|\(item.key)|\(item.reading?.token ?? "")"
            guard !existing.contains(identity) else { continue }
            if hasOverflow { item.obscured = true }
            merged.append(item)
        }
        return resolvedEntries(merged)
    }

    static func mergeSupplementaryEntries(primary: [MenuEntry], supplementary: [MenuEntry]) -> [MenuEntry] {
        let existingIDs = Set(primary.map { "\($0.pid)|\($0.key)|\($0.reading?.token ?? "")" })
        let existingKeys = Set(primary.compactMap { $0.key.isEmpty ? nil : $0.key })
        var merged = primary
        for var item in supplementary where !item.isOverflow {
            let identity = "\(item.pid)|\(item.key)|\(item.reading?.token ?? "")"
            if existingIDs.contains(identity) { continue }
            if !item.key.isEmpty && !item.ambiguous && existingKeys.contains(item.key) { continue }
            item.obscured = true
            merged.append(item)
        }
        return resolvedEntries(merged)
    }

    private static func systemExtraID(_ item: MenuEntry) -> Substring? {
        guard item.isSystem, !item.isOverflow, item.reading == nil,
              let slash = item.key.firstIndex(of: "/") else { return nil }
        let identifier = item.key[item.key.index(after: slash)...]
        let prefix = "com.apple.menuextra."
        if identifier.hasPrefix(prefix) {
            let module = identifier.dropFirst(prefix.count)
            return module.isEmpty ? nil : module
        }
        // ControlCenter 也会用短标识。只接受已知系统模块，避免合并临时胶囊或匿名项目。
        guard let module = identifier.split(separator: ".").last,
              identifier == module || identifier == "com.apple.controlcenter.\(module)",
              systemSymbols[module] != nil || fixedSystemModules.contains(module) else { return nil }
        return module
    }

    // 同一屏的多个 MenuBarAgent 窗口可能各自返回同一系统项，且 AX 对象并不相等。
    // 实时扫描优先保留实际命中的对象。补扫和缓存合并时，排在前面的本屏新结果优先。
    static func coalescingSystemExtras(
        _ items: [MenuEntry], hitTest: ((CGPoint) -> AXUIElement?)? = nil
    ) -> [MenuEntry] {
        var copies: [Substring: [Int]] = [:]
        for index in items.indices {
            if let module = systemExtraID(items[index]) { copies[module, default: []].append(index) }
        }
        var removed = IndexSet()
        for indices in copies.values where indices.count > 1 {
            let keep = hitTest.map { liveSystemExtra(in: items, indices: indices, hitTest: $0) } ?? indices[0]
            for index in indices where index != keep { removed.insert(index) }
        }
        guard !removed.isEmpty else { return items }
        return items.indices.compactMap { removed.contains($0) ? nil : items[$0] }
    }

    private static func liveSystemExtra(
        in items: [MenuEntry], indices: [Int], hitTest: (CGPoint) -> AXUIElement?
    ) -> Int {
        let visible = indices.filter { !items[$0].obscured && !items[$0].frame.isEmpty }
        guard visible.count > 1 else { return visible.first ?? indices[0] }
        var checked = Set<CGPoint>()
        for index in visible {
            let frame = items[index].frame
            let point = CGPoint(x: frame.midX, y: frame.midY)
            guard checked.insert(point).inserted, let hit = hitTest(point) else { continue }
            if let match = visible.first(where: {
                items[$0].frame.contains(point) && items[$0].matchesElementOrGroup(hit)
            }) { return match }
        }
        return visible[0]
    }

    static func resolvedEntries(
        _ entries: [MenuEntry], unresolvedOwners: [pid_t: String] = [:], hitTest: ((CGPoint) -> AXUIElement?)? = nil
    ) -> [MenuEntry] {
        var items = coalescingSystemExtras(entries, hitTest: hitTest)
        markAmbiguous(&items, unresolvedOwners: unresolvedOwners)
        return items
    }

    static func markAmbiguous(_ items: inout [MenuEntry], unresolvedOwners: [pid_t: String] = [:]) {
        let groups = Dictionary(grouping: items, by: \.key)
        for index in items.indices {
            let item = items[index]
            // 同一应用漏读了一个标识时，剩下的匿名项不能被认作唯一的快捷键或移动目标。
            let unresolved = item.key.hasSuffix("/") && (unresolvedOwners[item.pid] != nil
                || unresolvedOwners.values.contains(item.bundlePrefix))
            if item.key.isEmpty || groups[item.key]?.count != 1 || unresolved {
                items[index].ambiguous = true
                items[index].canMove = false
            }
        }
    }

    private static func read(in region: CGRect, dividerX: inout CGFloat?, hiddenX: inout CGFloat?, access: MenuAccess,
                             collector: MenuScanCollector? = nil) throws -> [MenuEntry] {
        guard access != .basic else {
            collector?.setChannel(.denied)
            throw ReadError.accessDenied
        }
        let agentID = "com.apple.MenuBarAgent"
        if let agent = NSRunningApplication.runningApplications(withBundleIdentifier: agentID).first {
            if access.permits(agentID) {
                collector?.setChannel(.menuBarAgent)
                let entries = try agentEntries(pid: agent.processIdentifier, region: region, dividerX: &dividerX,
                                               hiddenX: &hiddenX, access: access, collector: collector)
                if !entries.isEmpty { return entries }
            }
            // 切换空间、自动隐藏菜单栏时，系统菜单栏窗口可能暂时没有尺寸。
            collector?.resetForFallback(channel: .applicationFallback)
            let owners = NSWorkspace.shared.runningApplications.filter {
                $0.activationPolicy != .prohibited && $0.bundleIdentifier != agentID && access.permits($0.bundleIdentifier)
            }
            return applicationEntries(owners.map(\.processIdentifier), region: region, dividerX: dividerX,
                                      hiddenX: hiddenX, collector: collector)
        }
        collector?.setChannel(.windowList)
        let windows = CGWindowListCopyWindowInfo(.optionAll, kCGNullWindowID) as? [[String: Any]] ?? []
        collector?.addCandidateWindows(windows.count)
        let owners = Set(windows.compactMap { window -> pid_t? in
            guard window[kCGWindowLayer as String] as? Int == NSWindow.Level.statusBar.rawValue else { return nil }
            return window[kCGWindowOwnerPID as String] as? pid_t
        })
        let permitted = owners.filter { access.permits(NSRunningApplication(processIdentifier: $0)?.bundleIdentifier) }
        return applicationEntries(Array(permitted), region: region, dividerX: dividerX,
                                  hiddenX: hiddenX, collector: collector)
    }

    // 菜单栏收放时，AppKit 窗口仍可能停在上一帧。展开后的分区和图标应取自同一次系统读取。
    static func expandedBoundaries(main: [CGRect], hidden: [CGRect]) -> (divider: CGFloat, hidden: CGFloat?)? {
        guard main.count >= 2, let first = main.min(by: { $0.minX < $1.minX }),
              hidden.isEmpty || hidden.count == main.count - 1,
              hidden.allSatisfy({ $0.maxX <= first.minX + 1 }) else { return nil }
        let frames = main + hidden
        guard frames.allSatisfy({ !$0.isEmpty && $0.width < 80 && abs($0.midY - first.midY) < 3 }),
              StatusStrip.rightToLeft(frames) != nil else { return nil }
        return (first.midX, hidden.map(\.midX).min())
    }

    private static func agentEntries(pid: pid_t, region: CGRect, dividerX: inout CGFloat?, hiddenX: inout CGFloat?, access: MenuAccess,
                                     collector: MenuScanCollector? = nil) throws -> [MenuEntry] {
        let root = AXUIElementCreateApplication(pid)
        AX.setTimeout(root, seconds: 0.35)
        var value: CFTypeRef?
        let status = AXUIElementCopyAttributeValue(root, kAXWindowsAttribute as CFString, &value)
        if status != .success { collector?.recordAXError(status) }
        if status == .apiDisabled && access == .full { throw ReadError.accessDenied }
        let windows = value as? [AXUIElement] ?? []
        collector?.addCandidateWindows(windows.count)
        var candidates: [(element: AXUIElement, group: AXUIElement, rect: CGRect)] = []
        var overflow: MenuEntry?
        var mainFrames: [CGRect] = []
        var hiddenFrames: [CGRect] = []
        for window in windows {
            guard let frame = AX.frame(window, timeout: 0.18, collector: collector), frame.height <= 72, frame.intersects(region) else { continue }
            for group in AX.children(window, timeout: 0.18, collector: collector) {
                collector?.addCandidateItems(1)
                guard let rect = AX.frame(group, timeout: 0.18, collector: collector) else { continue }
                guard region.contains(CGPoint(x: rect.midX, y: rect.midY)) else {
                    collector?.addRegionDropped()
                    continue
                }
                let identifier = AX.read(group, kAXIdentifierAttribute, timeout: 0.18, collector: collector) as? String ?? ""
                if identifier.hasPrefix("menu-bar-overflow-indicator") {
                    overflow = overflowEntry(pid: pid, element: group, name: identifier, rect: rect)
                    continue
                }
                guard AX.read(group, kAXRoleAttribute, timeout: 0.18, collector: collector) as? String == kAXGroupRole,
                      let child = AX.children(group, timeout: 0.18, collector: collector).first else { continue }
                var owner: pid_t = 0
                let ownerStatus = AXUIElementGetPid(child, &owner)
                guard ownerStatus == .success else {
                    collector?.recordAXError(ownerStatus)
                    continue
                }
                if owner == getpid() {
                    let key = AX.read(child, kAXIdentifierAttribute, timeout: 0.18) as? String ?? ""
                    if key.hasPrefix("modaBar.hidden.") {
                        hiddenFrames.append(rect)
                    } else if key.hasPrefix("modaBar.") {
                        mainFrames.append(rect)
                    }
                    continue
                }
                if owner == pid {
                    guard let control = AX.children(child, timeout: 0.18).first,
                          AX.read(control, kAXRoleAttribute, timeout: 0.18) as? String == kAXMenuBarItemRole else { continue }
                    candidates.append((control, group, rect))
                } else if access == .full || access.permits(NSRunningApplication(processIdentifier: owner)?.bundleIdentifier) {
                    candidates.append((child, group, rect))
                }
            }
        }
        if StatusStrip.isModern, overflow == nil, hiddenX == nil || !hiddenFrames.isEmpty,
           let measured = expandedBoundaries(main: mainFrames, hidden: hiddenFrames) {
            dividerX = measured.divider
            hiddenX = measured.hidden
        }
        // 折叠时多个图标可能共用坐标。保留各自的辅助功能对象，展开核实后才能点击。
        let boundary = dividerX ?? mainFrames.map(\.midX).min()
        let hiddenBoundary = MenuSection.validHidden(hiddenX ?? hiddenFrames.map(\.midX).min(), leftOf: boundary)
        var result = candidates.compactMap { element, group, rect -> MenuEntry? in
            guard var item = entry(for: element, frame: rect, boundary: boundary, agent: pid, collector: collector) else { return nil }
            item.artworkGroup = group
            item.alwaysHidden = MenuSection.location(x: rect.midX, divider: boundary, hidden: hiddenBoundary) == .hidden
            if let overflow {
                item.obscured = rect.intersects(overflow.frame) || (!overflow.overflowExpanded && rect.minX < overflow.frame.maxX)
                if item.obscured || boundary == nil { item.inDrawer = true }
            }
            return item
        }
        result.sort { $0.frame.minX < $1.frame.minX }
        if let overflow { result.insert(overflow, at: 0) }
        return result
    }

    static func applicationEntries(_ candidates: [pid_t], region: CGRect, dividerX: CGFloat?, hiddenX: CGFloat?,
                                   collector: MenuScanCollector? = nil) -> [MenuEntry] {
        // 系统代理只能由 agentEntries 读取。按普通 App 枚举只会得到溢出按钮和临时胶囊，它们不能拖动。
        let agents = Set(NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.MenuBarAgent").map(\.processIdentifier))
        let owners = candidates.filter { !agents.contains($0) && $0 != getpid() }
        collector?.addCandidateApps(owners.count)
        guard !owners.isEmpty else { return [] }
        var result: [MenuEntry] = []
        // 已在 AX 离主线程队列上时改为串行，避免与外层并发上限叠成嵌套并发。
        if AX.isOnOffMainQueue || owners.count == 1 {
            for pid in owners {
                result += items(of: pid, in: region, dividerX: dividerX, hiddenX: hiddenX, collector: collector)
            }
            return result.sorted { $0.frame.minX < $1.frame.minX }
        }
        // 每组串行查询，限制并发，避免一个无响应的进程挡住后面的菜单项。
        let lock = NSLock()
        let groups = min(6, owners.count)
        DispatchQueue.concurrentPerform(iterations: groups) { group in
            var found: [MenuEntry] = []
            for index in stride(from: group, to: owners.count, by: groups) {
                let pid = owners[index]
                found += items(of: pid, in: region, dividerX: dividerX, hiddenX: hiddenX, collector: collector)
            }
            lock.withLock { result.append(contentsOf: found) }
        }
        return result.sorted { $0.frame.minX < $1.frame.minX }
    }

    private static func items(of pid: pid_t, in region: CGRect, dividerX: CGFloat?, hiddenX: CGFloat?,
                              collector: MenuScanCollector? = nil) -> [MenuEntry] {
        let app = AXUIElementCreateApplication(pid)
        AX.setTimeout(app, seconds: 0.07)
        guard let extras = AX.read(app, kAXExtrasMenuBarAttribute, timeout: 0.07, collector: collector), CFGetTypeID(extras) == AXUIElementGetTypeID()
        else { return [] }
        let extrasBar = extras as! AXUIElement
        let children = AX.children(extrasBar, timeout: 0.07, collector: collector)
        collector?.addCandidateItems(children.count)
        let safeHiddenX = MenuSection.validHidden(hiddenX, leftOf: dividerX)
        return children.compactMap { item in
            guard let frame = AX.frame(item, timeout: 0.07, collector: collector) else { return nil }
            guard frame.intersects(region) else {
                collector?.addRegionDropped()
                return nil
            }
            guard var result = entry(for: item, frame: frame, boundary: dividerX, agent: nil, collector: collector) else { return nil }
            result.alwaysHidden = MenuSection.location(x: frame.midX, divider: dividerX, hidden: safeHiddenX) == .hidden
            return result
        }
    }

    private static func entry(for element: AXUIElement, frame: CGRect, boundary: CGFloat?, agent: pid_t?,
                              collector: MenuScanCollector? = nil) -> MenuEntry? {
        var pid: pid_t = 0
        let pidStatus = AXUIElementGetPid(element, &pid)
        guard pidStatus == .success else {
            collector?.recordAXError(pidStatus)
            return nil
        }
        // 应用退出后，MenuBarAgent 还会短暂保留它的分组。先排除失效的进程，
        // 避免把这些残留对象的 AX 错误算成仍在运行的应用漏读。
        guard pid != getpid(), let app = NSRunningApplication(processIdentifier: pid),
              !app.isTerminated, app.bundleIdentifier != "com.modainnovation.modabar" else { return nil }
        let press = AX.supportsPress(element, timeout: 0.18, collector: collector)
        guard press == true else {
            if press == nil && !app.isTerminated {
                collector?.recordUnresolvedOwner(pid, bundle: app.bundleIdentifier ?? "")
            }
            collector?.addSupportsPressDropped()
            return nil
        }
        let system = pid == agent || app.bundleIdentifier == "com.apple.controlcenter"
        guard let identifier = AX.identifier(element, timeout: 0.18, collector: collector) else {
            if !app.isTerminated {
                collector?.recordUnresolvedOwner(pid, bundle: app.bundleIdentifier ?? "")
            }
            return nil
        }
        let label = AX.read(element, kAXDescriptionAttribute, timeout: 0.18) as? String
        let bundle = app.bundleIdentifier ?? ""
        let readingProvider = LiveReadingRegistry.shared.provider(forBundleIdentifier: bundle)
        let title = AX.read(element, kAXTitleAttribute, timeout: 0.18) as? String ?? ""
        let readingIdentity = readingProvider?.identify(
            bundleIdentifier: bundle,
            identifier: identifier,
            title: title.isEmpty ? label ?? "" : title
        )
        let appName = AppOwner.name(of: app) ?? app.bundleIdentifier ?? tr("菜单栏项目")
        let name: String
        if let readingIdentity {
            name = readingIdentity.providerName
        } else if system {
            name = label?.prefix { !"，,\n".contains($0) }.description ?? ""
        } else if let label, !label.isEmpty, label.count < 32, label != appName, label != app.localizedName, !label.contains("\n") {
            name = appName + " · " + label
        } else {
            name = appName
        }
        let symbol = system ? systemSymbol(identifier) : systemSymbol(bundle: bundle, identifier: identifier) ?? readingIdentity?.symbol
        let module = identifier.split(separator: ".").last ?? ""
        let movable = !bundle.isEmpty && (!system || (!identifier.isEmpty && !fixedSystemModules.contains(module)))
        let key = bundle + "/" + (readingIdentity?.token ?? identifier)
        return MenuEntry(pid: pid, name: name, systemSymbol: symbol, frame: frame, element: element,
                         isOverflow: false, inDrawer: boundary.map { frame.midX < $0 } ?? false,
                         key: key, isSystem: system, canMove: movable && (readingProvider == nil || readingIdentity != nil),
                         detail: readingIdentity != nil ? title : "", reading: readingIdentity,
                         metric: readingIdentity != nil || system ? nil : LiveReading.metric(title))
    }

    /// 系统代理进程没有可读的名称和图标，统一按标识映射。普通 App 返回 nil。
    static func systemSymbol(bundle: String, identifier: String) -> String? {
        switch bundle {
        case "com.apple.TextInputMenuAgent": "keyboard"
        case "com.apple.controlcenter", "com.apple.MenuBarAgent": systemSymbol(identifier)
        default: nil
        }
    }

    static func systemTitle(_ symbol: String) -> String? {
        switch symbol {
        case "battery.75percent": tr("电池")
        case "wifi": "Wi-Fi"
        case "switch.2": tr("控制中心")
        case "speaker.wave.2": tr("声音")
        case "moon": tr("专注模式")
        case "point.3.connected.trianglepath.dotted": tr("蓝牙")
        case "display": tr("显示器")
        case "clock": tr("时钟")
        case "keyboard": tr("输入法")
        default: nil
        }
    }

    private static let fixedSystemModules: Set<Substring> = ["clock", "controlcenter", "siri", "notificationcenter"]
    private static let systemSymbols: [Substring: String] = [
        "battery": "battery.75percent",
        "wifi": "wifi",
        "clock": "clock",
        "controlcenter": "switch.2",
        "sound": "speaker.wave.2",
        "focusmode": "moon",
        "bluetooth": "point.3.connected.trianglepath.dotted",
        "display": "display",
    ]

    private static func systemSymbol(_ identifier: String) -> String {
        systemSymbols[identifier.split(separator: ".").last ?? ""] ?? "menubar.rectangle"
    }
}
