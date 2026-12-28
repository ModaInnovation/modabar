import AppKit
import Combine
import ModaPermissions

@MainActor
final class MenuOrganizer: ObservableObject {
    enum SyncState: Equatable {
        case idle
        case pending(count: Int)
        case syncing(completed: Int, total: Int)
        case failed(message: String, remaining: Int)
    }

    let strip = StatusStrip()
    let preferences: PreferencesStore
    let repository: MenuBarRepository
    private let defaults: UserDefaults
    private let diagnostics: DiagnosticsCenter

    var items: [MenuEntry] { repository.entries }
    // 第二菜单栏、搜索和整理页共用。去掉系统的「更多图标」，并补上系统略掉的图标。
    var displayItems: [MenuEntry] {
        let running = runningBundlePIDs
        let unseen = (layout.newItems != .hidden && items.contains(where: { $0.isOverflow || $0.obscured }))
            ? cachedUnseenOmitted
            : []
        var shown = layout.completed(items, running: running, unseenOmitted: unseen)
        for (key, before) in omittedTargets {
            guard let from = shown.firstIndex(where: { $0.key == key && $0.section == .drawer }),
                  shown.contains(where: { $0.key == before && $0.section == .drawer }) else { continue }
            let item = shown.remove(at: from)
            shown.insert(item, at: shown.firstIndex { $0.key == before } ?? from)
        }
        return shown
    }
    var images: [UUID: MenuArtwork] { usesOriginals ? repository.images : [:] }
    var iconStyle: MenuIconStyle {
        get { preferences.iconStyle }
        set { preferences.iconStyle = newValue }
    }
    var usesOriginals: Bool { preferences.iconStyle.usesOriginals(canCapture: canCapture) }

    @Published private(set) var busy = false
    @Published private(set) var message = ""
    @Published private(set) var canCapture = ScreenCaptureAccess.preflight()
    @Published private(set) var syncState: SyncState = .idle
    @Published private(set) var batchQueue = LayoutBatchQueue()
    private(set) var lastSnapshotFailureReason: String?

    var diagnosticSyncState: String {
        switch syncState {
        case .idle: "idle"
        case .pending(let count): "pending(\(count))"
        case .syncing(let completed, let total): "syncing(\(completed)/\(total))"
        case .failed(_, let remaining): "failed(\(remaining))"
        }
    }
    @Published private(set) var cachedUnseenOmitted: [MenuEntry] = []

    var didChangeArtwork: (() -> Void)?
    var didChangeUnseenOmitted: (() -> Void)?
    var onAccessRevoked: (() -> Void)?
    @Published private(set) var activeTopology: DisplayTopology
    @Published private(set) var layout: IconLayout {
        didSet {
            updateHiddenDivider()
            refreshUnseenOmitted()
        }
    }
    private static let manualHiddenKey = "manualHidden.v1"
    @Published private(set) var previous: IconLayout?
    @Published private(set) var original: IconLayout?
    @Published private(set) var checkpoint: IconLayout?
    var didAddItems: (([MenuEntry], [UUID: MenuArtwork]) -> Void)?
    var didRestore: (([MenuEntry], [UUID: MenuArtwork]) -> Void)?

    private let overflow = SystemOverflow()
    private let accessProvider: () -> MenuAccess
    private var work: Task<Void, Never>?
    private var batchSyncTask: Task<Void, Never>?
    private var batchSyncDelay: Duration
    private var generation = 0
    private var restoreGeneration = 0
    private var expandedSnapshotReady = false
    private var lastCollapsedSignature: String?
    private var lastScanDisplayID: String?
    private var stripRestoreTarget: (folded: Bool, showingAll: Bool)?
    private var repositoryCancellable: AnyCancellable?
    private var snapshotVersionCancellable: AnyCancellable?
    private var artworkTask: Task<Void, Never>?
    private var unseenDiscoveryTask: Task<Void, Never>?
    private var unseenDiscoveryGeneration = 0
    private var lastArtworkRequest: (region: CGRect, time: TimeInterval)?
    private let unseenOmittedProvider: @Sendable ([MenuEntry], IconLayout, [RunningAppInfo]) -> [MenuEntry]
    private let runningBundlePIDsProvider: @MainActor () -> [String: pid_t]
    private var cachedRunningBundlePIDs: [String: pid_t]?
    private(set) var runningApplicationsLookupCount = 0

    init(
        preferences: PreferencesStore? = nil,
        repository: MenuBarRepository? = nil,
        defaults: UserDefaults = .standard,
        batchSyncDelay: Duration = .milliseconds(600),
        diagnostics: DiagnosticsCenter = .shared,
        initialTopology: DisplayTopology? = nil,
        unseenOmittedProvider: @escaping @Sendable ([MenuEntry], IconLayout, [RunningAppInfo]) -> [MenuEntry] = {
            OverflowAppDiscovery.unseenOmitted(entries: $0, layout: $1, runningApps: $2)
        },
        accessProvider: @escaping () -> MenuAccess = { MenuAccess.current() },
        runningBundlePIDsProvider: @escaping @MainActor () -> [String: pid_t] = { MenuOrganizer.liveRunningBundlePIDs() }
    ) {
        self.unseenOmittedProvider = unseenOmittedProvider
        self.runningBundlePIDsProvider = runningBundlePIDsProvider
        let resolvedPreferences = preferences ?? PreferencesStore(defaults: defaults)
        let resolvedRepository = repository ?? MenuBarRepository()
        let topology = initialTopology ?? DisplayTopology.current(for: Display.current())
        self.preferences = resolvedPreferences
        self.repository = resolvedRepository
        self.defaults = defaults
        self.diagnostics = diagnostics
        self.batchSyncDelay = batchSyncDelay
        self.accessProvider = accessProvider
        self.activeTopology = topology

        resolvedPreferences.migrateLegacyLayoutsIfNeeded()
        let last = resolvedPreferences.iconLayout(for: topology, slot: .previous)
        let first = resolvedPreferences.iconLayout(for: topology, slot: .original)
        previous = last
        original = first
        checkpoint = resolvedPreferences.iconLayout(for: topology, slot: .checkpoint)
        layout = resolvedPreferences.iconLayout(for: topology, slot: .current) ?? last ?? first ?? IconLayout()

        repositoryCancellable = resolvedRepository.objectWillChange.sink { [weak self] _ in
            self?.objectWillChange.send()
        }
        snapshotVersionCancellable = resolvedRepository.$snapshotVersion.dropFirst().sink { [weak self] _ in
            self?.refreshUnseenOmitted()
        }
        resolvedPreferences.onIconStyleChanged = { [weak self] _ in
            self?.handleIconStyleChanged()
        }
        updateHiddenDivider()
    }

    // 手动按住 ⌘ 拖进始终隐藏区的图标可能还没写进布局，单独记下，避免分隔项移除后把它露出来。
    func noteManualHidden(_ present: Bool) {
        defaults.set(present, forKey: Self.manualHiddenKey)
        updateHiddenDivider()
    }

    private func updateHiddenDivider() {
        strip.hiddenSectionEmpty = configured && layout.keys(in: .hidden).isEmpty && !defaults.bool(forKey: Self.manualHiddenKey)
    }

    var configured: Bool { !layout.order.isEmpty }
    var canUndo: Bool { canUndoOrder || batchQueue.canUndoLocally || previous != nil }
    // 拖到被系统略掉的图标前面时，同步队列里没有那个图标，先记下位置，拖动成功后再存进布局。
    private(set) var omittedTargets: [String: String] = [:]
    private var omittedTargetsUndo: [[String: String]] = []
    private(set) var pendingTopologyRestoreKeys: Set<String> = []
    var needsTopologyRestore: Bool { !pendingTopologyRestoreKeys.isEmpty }
    private var orderUndo: [(before: IconLayout, after: IconLayout)] = []
    var canUndoOrder: Bool { orderUndo.last.map { $0.after.order == layout.order } ?? false }
    var isSyncing: Bool {
        if case .syncing = syncState { return true }
        return false
    }
    var newItems: MenuSection? {
        get { layout.newItems }
        set { layout.newItems = newValue; save() }
    }

    private func save(before: IconLayout? = nil) {
        if let before, before != layout {
            previous = before
            preferences.saveIconLayout(before, for: activeTopology, slot: .previous, mirrorLegacy: true)
        }
        if original == nil, configured {
            original = layout
            preferences.saveIconLayout(layout, for: activeTopology, slot: .original, mirrorLegacy: true)
        }
        preferences.saveIconLayout(layout, for: activeTopology, slot: .current, mirrorLegacy: true)
    }

    nonisolated static func topologyDiffKeys(from prior: IconLayout, to next: IconLayout) -> Set<String> {
        guard prior != next else { return [] }
        var keys = prior.arranged.union(next.arranged)
        let allKeys = Set(prior.order.values.joined()).union(next.order.values.joined())
        for key in allKeys where prior.section(of: key) != next.section(of: key) {
            keys.insert(key)
        }
        for section in MenuSection.allCases where prior.keys(in: section) != next.keys(in: section) {
            let shared = Set(prior.keys(in: section)).intersection(next.keys(in: section))
            keys.formUnion(shared)
        }
        return keys
    }

    @discardableResult
    func switchTopology(to next: DisplayTopology) -> Bool {
        guard next != activeTopology else { return false }
        discardAndCancel()
        omittedTargets.removeAll()
        omittedTargetsUndo.removeAll()
        orderUndo.removeAll()
        lastCollapsedSignature = nil
        expandedSnapshotReady = false
        let priorLayout = layout
        activeTopology = next
        previous = preferences.iconLayout(for: next, slot: .previous)
        original = preferences.iconLayout(for: next, slot: .original)
        checkpoint = preferences.iconLayout(for: next, slot: .checkpoint)
        if let saved = preferences.iconLayout(for: next, slot: .current) {
            layout = saved
            preferences.saveIconLayout(saved, for: next, slot: .current, mirrorLegacy: true)
        } else if !priorLayout.order.isEmpty {
            layout = priorLayout
            original = priorLayout
            preferences.saveIconLayout(priorLayout, for: next, slot: .original, mirrorLegacy: true)
            preferences.saveIconLayout(priorLayout, for: next, slot: .current, mirrorLegacy: true)
        } else {
            layout = IconLayout()
        }
        pendingTopologyRestoreKeys.formUnion(Self.topologyDiffKeys(from: priorLayout, to: layout))
        updateHiddenDivider()
        refreshUnseenOmitted()
        return true
    }

    func cancel() {
        restoreGeneration += 1
        lastCollapsedSignature = nil
        batchSyncTask?.cancel()
        batchSyncTask = nil
        work?.cancel()
        artworkTask?.cancel()
        overflow.restore()
        generation += 1
        work = nil
        busy = false
        message = ""
        syncState = .idle
        omittedTargets.removeAll()
        omittedTargetsUndo.removeAll()
        restoreStripIfNeeded()
        batchQueue.syncBaseline(repository.entries)
    }

    /// Cancels any pending 600ms debounce or in-flight sync, restores the menu bar strip,
    /// and discards uncommitted optimistic drags so UI stays aligned with the real menu bar.
    func discardAndCancel() {
        let hadPending = batchQueue.isDirty || batchQueue.canUndoLocally
        let baseline = batchQueue.baselineEntries
        cancel()
        if hadPending && !baseline.isEmpty {
            repository.applyOptimisticEntries(baseline)
            batchQueue.syncBaseline(baseline)
        }
    }

    func clearForStop() {
        cancel()
        unseenDiscoveryTask?.cancel()
        unseenDiscoveryTask = nil
        unseenDiscoveryGeneration += 1
        cachedUnseenOmitted = []
        expandedSnapshotReady = false
        omittedTargets.removeAll()
        omittedTargetsUndo.removeAll()
        pendingTopologyRestoreKeys.removeAll()
        orderUndo.removeAll()
        repository.clear()
        batchQueue.syncBaseline([])
    }

    func clearOnAccessRevoked() {
        discardAndCancel()
        unseenDiscoveryTask?.cancel()
        unseenDiscoveryTask = nil
        unseenDiscoveryGeneration += 1
        cachedUnseenOmitted = []
        expandedSnapshotReady = false
        omittedTargets.removeAll()
        omittedTargetsUndo.removeAll()
        pendingTopologyRestoreKeys.removeAll()
        orderUndo.removeAll()
        repository.clear()
        batchQueue.syncBaseline([])
    }

    var activeUnseenDiscoveryTask: Task<Void, Never>? { unseenDiscoveryTask }

    @discardableResult
    func refreshUnseenOmitted(runningApps: [RunningAppInfo]? = nil) -> Task<Void, Never>? {
        unseenDiscoveryTask?.cancel()
        unseenDiscoveryTask = nil
        unseenDiscoveryGeneration += 1
        guard layout.newItems != .hidden, items.contains(where: { $0.isOverflow || $0.obscured }) else {
            if !cachedUnseenOmitted.isEmpty {
                cachedUnseenOmitted = []
                didChangeUnseenOmitted?()
            }
            return nil
        }
        let entries = items
        let currentLayout = layout
        let usesLiveApps = runningApps == nil
        let apps = runningApps ?? NSWorkspace.shared.runningApplications.compactMap(RunningAppInfo.init)
        let provider = unseenOmittedProvider
        let gen = unseenDiscoveryGeneration
        let task = Task { [weak self] in
            let discovered = await Task.detached(priority: .utility) {
                provider(entries, currentLayout, apps)
            }.value
            guard let self, !Task.isCancelled, self.unseenDiscoveryGeneration == gen else { return }
            self.unseenDiscoveryTask = nil
            let finalDiscovered = usesLiveApps
                ? discovered.filter { NSRunningApplication(processIdentifier: $0.pid)?.isTerminated == false }
                : discovered
            let previousKeys = self.cachedUnseenOmitted.map { ($0.pid, $0.key) }
            let nextKeys = finalDiscovered.map { ($0.pid, $0.key) }
            if previousKeys.count != nextKeys.count || !zip(previousKeys, nextKeys).allSatisfy(==) {
                self.cachedUnseenOmitted = finalDiscovered
                self.didChangeUnseenOmitted?()
            }
        }
        unseenDiscoveryTask = task
        return task
    }

    func invalidateRunningApplicationsCache() {
        let wasWarm = cachedRunningBundlePIDs != nil
        cachedRunningBundlePIDs = nil
        if wasWarm { objectWillChange.send() }
    }

    static func liveRunningBundlePIDs() -> [String: pid_t] {
        Dictionary(NSWorkspace.shared.runningApplications.compactMap { app in
            app.bundleIdentifier.map { ($0, app.processIdentifier) }
        }, uniquingKeysWith: { first, _ in first })
    }

    private var runningBundlePIDs: [String: pid_t] {
        if let cachedRunningBundlePIDs { return cachedRunningBundlePIDs }
        runningApplicationsLookupCount += 1
        let running = runningBundlePIDsProvider()
        cachedRunningBundlePIDs = running
        return running
    }

    func handleRunningApplicationsChanged(livePIDs: Set<pid_t>, hasAdded: Bool, runningApps: [RunningAppInfo]? = nil) -> Bool {
        invalidateRunningApplicationsCache()
        let filtered = cachedUnseenOmitted.filter { livePIDs.contains($0.pid) }
        let pruned = filtered.count != cachedUnseenOmitted.count
        if pruned {
            cachedUnseenOmitted = filtered
        }
        let shouldRescan = layout.newItems != .hidden && items.contains(where: { $0.isOverflow || $0.obscured })
        if hasAdded || unseenDiscoveryTask != nil || pruned {
            unseenDiscoveryTask?.cancel()
            unseenDiscoveryTask = nil
            unseenDiscoveryGeneration += 1
            if shouldRescan {
                refreshUnseenOmitted(runningApps: runningApps)
            }
        }
        return pruned
    }

    private func beginTemporaryReveal() {
        if stripRestoreTarget == nil {
            stripRestoreTarget = (folded: strip.folded, showingAll: strip.showingAll)
        }
        if strip.folded || !strip.showingAll {
            strip.setFolded(false, revealHidden: true)
            strip.prepareHidden()
        }
    }

    private func restoreStripIfNeeded() {
        guard let target = stripRestoreTarget else { return }
        stripRestoreTarget = nil
        strip.setFolded(target.folded, revealHidden: target.showingAll)
    }

    struct ExpandedSnapshotResult {
        let entries: [MenuEntry]
        let display: Display
        var isDegraded = false
    }

    struct StabilizationSnapshot {
        let anchor: CGRect?
        let marker: CGRect?
        let hidden: CGRect?
        let displays: [Display]
        var markerVisible = true
        var hiddenVisible = true
    }

    private struct SnapshotOutcome {
        let entries: [MenuEntry]
        let isDegraded: Bool
    }

    nonisolated static func candidateDisplays(screens: [Display], anchorFrame: CGRect?) -> [Display] {
        var result: [Display] = []
        var seen = Set<String>()
        func append(_ display: Display?) {
            guard let display, seen.insert(display.id).inserted else { return }
            result.append(display)
        }
        append(anchorFrame.flatMap { frame in screens.first { $0.menuRegion.intersects(frame) } })
        append(screens.first)
        for screen in screens { append(screen) }
        return result
    }

    nonisolated static func preferredDisplay(
        screens: [Display],
        lastScanDisplayID: String?,
        entries: [MenuEntry],
        anchorFrame: CGRect?
    ) -> Display? {
        guard let primary = screens.first else { return nil }
        let primaryTop = primary.frame.maxY
        let measurable = entries.filter { !$0.omitted && !$0.frame.isEmpty }
        if let lastScanDisplayID, let cached = screens.first(where: { $0.id == lastScanDisplayID }) {
            let cachedBar = cached.quartzBar(primaryTop: primaryTop)
            if measurable.isEmpty || measurable.contains(where: { cachedBar.intersects($0.frame) }) {
                return cached
            }
        }
        if !measurable.isEmpty {
            let best = screens.map { screen -> (display: Display, count: Int) in
                let bar = screen.quartzBar(primaryTop: primaryTop)
                return (screen, measurable.filter { bar.intersects($0.frame) }.count)
            }.max { $0.count < $1.count }
            if let best, best.count > 0 { return best.display }
        }
        if let lastScanDisplayID, let cached = screens.first(where: { $0.id == lastScanDisplayID }) {
            return cached
        }
        return anchorFrame.flatMap { frame in screens.first { $0.menuRegion.intersects(frame) } } ?? primary
    }

    nonisolated static func geometryFailureReason(
        screens: [Display],
        anchorFrame: CGRect?,
        markerFrame: CGRect?,
        isModern: Bool = false,
        markerVisible: Bool = true
    ) -> String {
        guard !screens.isEmpty else { return "noDisplays" }
        guard let anchorFrame, !anchorFrame.isEmpty else { return "noAnchor" }
        guard let anchorIndex = screens.firstIndex(where: { $0.menuRegion.intersects(anchorFrame) }) else {
            return "anchorOffscreen"
        }
        guard let markerFrame, !markerFrame.isEmpty else { return "markerMissing" }
        guard markerFrame.width < 80 else { return "markerTooWide" }
        if isModern && !markerVisible { return "markerOffscreen" }
        guard let markerIndex = screens.firstIndex(where: { $0.menuRegion.intersects(markerFrame) }) else {
            return "markerOffscreen"
        }
        guard anchorIndex == markerIndex else { return "crossDisplay" }
        return markerFrame.midX < anchorFrame.midX ? "emptyEntries" : "invalidDividerOrder"
    }

    nonisolated static func stabilizationSample(
        anchor: CGRect?,
        marker: CGRect?,
        hidden: CGRect?,
        displays: [Display],
        isModern: Bool = false,
        markerVisible: Bool = true,
        hiddenVisible: Bool = true
    ) -> [CGFloat]? {
        guard let anchor, !anchor.isEmpty,
              let anchorDisplay = displays.first(where: { $0.menuRegion.intersects(anchor) }),
              let marker, !marker.isEmpty, marker.width < 80,
              let markerDisplay = displays.first(where: { $0.menuRegion.intersects(marker) }) else {
            return nil
        }
        if isModern && (!markerVisible || markerDisplay.id != anchorDisplay.id) {
            return nil
        }
        // When revealing the Always Hidden section, wait until a 10000pt divider finishes shrinking.
        if let hidden, !hidden.isEmpty, (!isModern || hiddenVisible), hidden.width >= 80 {
            return nil
        }
        let hiddenX = hidden.flatMap { frame -> CGFloat? in
            guard !frame.isEmpty, frame.width < 80, (!isModern || hiddenVisible),
                  displays.contains(where: { $0.menuRegion.intersects(frame) }) else { return nil }
            return frame.minX.rounded()
        } ?? -1
        return [anchor.minX.rounded(), anchor.minY.rounded(), marker.minX.rounded(), marker.minY.rounded(), hiddenX]
    }

    @MainActor
    static func waitForStabilization(
        timeout: Duration,
        pollInterval: Duration = .milliseconds(35),
        initialDelay: Duration = .milliseconds(40),
        isModern: Bool = StatusStrip.isModern,
        sample: () -> StabilizationSnapshot
    ) async -> [CGFloat]? {
        await InteractionEngine.waitUntilStable(
            timeout: timeout,
            pollInterval: pollInterval,
            initialDelay: initialDelay,
            requiredMatches: 2
        ) {
            let current = sample()
            return stabilizationSample(
                anchor: current.anchor,
                marker: current.marker,
                hidden: current.hidden,
                displays: current.displays,
                isModern: isModern,
                markerVisible: current.markerVisible,
                hiddenVisible: current.hiddenVisible
            )
        }
    }

    nonisolated static func scanExpandedDisplays(
        screens: [Display],
        anchorFrame: CGRect?,
        markerFrame: CGRect?,
        hiddenFrame: CGRect?,
        isModern: Bool,
        allowReadOnlyFallback: Bool,
        markerVisible: Bool = true,
        hiddenVisible: Bool = true,
        hasOverflow: (CGRect) -> Bool,
        readGeometry: (MenuGeometry) -> [MenuEntry]?,
        readFallback: (_ region: CGRect, _ dividerX: CGFloat?, _ hiddenX: CGFloat?) -> [MenuEntry]?
    ) -> (result: ExpandedSnapshotResult?, failureReason: String?) {
        guard let primary = screens.first else {
            return (nil, "noDisplays")
        }
        let primaryTop = primary.frame.maxY
        let candidates = candidateDisplays(screens: screens, anchorFrame: anchorFrame)
        if isModern {
            guard let target = candidates.first else { return (nil, "noDisplays") }
            if markerVisible, let geom = MenuGeometry(
                display: target,
                primaryTop: primaryTop,
                displays: screens,
                anchorFrame: anchorFrame,
                markerFrame: markerFrame,
                hiddenFrame: hiddenVisible ? hiddenFrame : nil,
                allowCrossDisplay: false
            ) {
                if let entries = readGeometry(geom), !entries.isEmpty {
                    return (ExpandedSnapshotResult(entries: entries, display: target, isDegraded: false), nil)
                }
                return (nil, "emptyEntries")
            }
            let region = target.quartzBar(primaryTop: primaryTop)
            if hasOverflow(region) {
                if let entries = readFallback(region, nil, nil), !entries.isEmpty {
                    return (ExpandedSnapshotResult(entries: entries, display: target, isDegraded: false), nil)
                }
                return (nil, "emptyEntries")
            }
            return (nil, geometryFailureReason(
                screens: screens,
                anchorFrame: anchorFrame,
                markerFrame: markerFrame,
                isModern: true,
                markerVisible: markerVisible
            ))
        }

        var triedGeometry = false
        var scannedDisplayIDs = Set<String>()
        for display in candidates {
            guard let geom = MenuGeometry(
                display: display,
                primaryTop: primaryTop,
                displays: screens,
                anchorFrame: anchorFrame,
                markerFrame: markerFrame,
                hiddenFrame: hiddenFrame,
                allowCrossDisplay: true
            ) else { continue }
            triedGeometry = true
            scannedDisplayIDs.insert(display.id)
            if let entries = readGeometry(geom), !entries.isEmpty {
                return (ExpandedSnapshotResult(entries: entries, display: display, isDegraded: false), nil)
            }
        }
        let markerTooWide = markerFrame.map { !$0.isEmpty && $0.width >= 80 } ?? false
        if allowReadOnlyFallback && !markerTooWide {
            let validMarker = markerFrame.flatMap { !$0.isEmpty && $0.width < 80 ? $0 : nil }
            let validHidden = hiddenFrame.flatMap { !$0.isEmpty && $0.width < 80 ? $0 : nil }
            for display in candidates where !scannedDisplayIDs.contains(display.id) {
                let region = display.quartzBar(primaryTop: primaryTop)
                guard let dividerX = display.anchorX(validMarker, displays: screens)
                    ?? display.anchorX(anchorFrame, displays: screens) else { continue }
                let hiddenX = display.anchorX(validHidden, displays: screens).flatMap { $0 < dividerX ? $0 : nil }
                if let entries = readFallback(region, dividerX, hiddenX), !entries.isEmpty {
                    return (ExpandedSnapshotResult(entries: entries, display: display, isDegraded: true), nil)
                }
            }
        }
        let reason = triedGeometry
            ? "emptyEntries"
            : geometryFailureReason(screens: screens, anchorFrame: anchorFrame, markerFrame: markerFrame)
        return (nil, reason)
    }

    nonisolated static func mergeDegradedEntries(_ fresh: [MenuEntry], preserving existing: [MenuEntry]) -> [MenuEntry] {
        let seen = Set(fresh.map(\.key))
        let kept = existing.filter { ($0.inDrawer || $0.alwaysHidden) && !seen.contains($0.key) }
        return MenuReader.coalescingSystemExtras(fresh + kept)
    }

    private func geometry(for entries: [MenuEntry] = []) -> MenuGeometry? {
        strip.syncOrder()
        let displays = Display.current()
        guard let top = displays.first?.frame.maxY,
              let target = Self.preferredDisplay(
                  screens: displays,
                  lastScanDisplayID: lastScanDisplayID,
                  entries: entries,
                  anchorFrame: strip.anchorFrame
              ) else { return nil }
        return MenuGeometry(
            display: target,
            primaryTop: top,
            displays: displays,
            strip: strip,
            allowCrossDisplay: !StatusStrip.isModern
        )
    }

    private func waitForBarStabilization(timeout: Duration, initialDelay: Duration = .milliseconds(40)) async {
        _ = await Self.waitForStabilization(timeout: timeout, initialDelay: initialDelay) { [weak self] in
            guard let self else {
                return StabilizationSnapshot(anchor: nil, marker: nil, hidden: nil, displays: [])
            }
            self.strip.syncOrder()
            return StabilizationSnapshot(
                anchor: self.strip.anchorFrame,
                marker: self.strip.markerFrame,
                hidden: self.strip.hiddenFrame,
                displays: Display.current(),
                markerVisible: self.strip.markerVisible,
                hiddenVisible: self.strip.hiddenVisible
            )
        }
    }

    private func recordSnapshotFailure(
        reason: String,
        source: String,
        screens: [Display],
        anchorFrame: CGRect?,
        markerFrame: CGRect?
    ) {
        lastSnapshotFailureReason = reason
        let anchorIndex = anchorFrame.flatMap { frame in screens.firstIndex { $0.menuRegion.intersects(frame) } } ?? -1
        let markerIndex = markerFrame.flatMap { frame in screens.firstIndex { $0.menuRegion.intersects(frame) } } ?? -1
        let anchorWidth = anchorFrame.map { Int($0.width.rounded()) } ?? -1
        let markerWidth = markerFrame.map { Int($0.width.rounded()) } ?? -1
        diagnostics.recordOrganizerSnapshotFailed(
            reason: reason,
            source: source,
            anchorScreenIdx: anchorIndex,
            markerScreenIdx: markerIndex,
            anchorWidth: anchorWidth,
            markerWidth: markerWidth,
            folded: strip.folded,
            showingAll: strip.showingAll,
            displayCount: screens.count
        )
    }

    private func dragSnapshotFailureMessage() -> String {
        switch lastSnapshotFailureReason {
        case "crossDisplay", "markerMissing", "markerTooWide", "markerOffscreen", "invalidDividerOrder":
            "无法定位当前屏幕的菜单栏分隔线，请稍候或将窗口移至主屏后重试。"
        default:
            "暂时无法读取图标，请展开系统菜单栏后重试。"
        }
    }

    func supplementFromWidestDisplay(_ entries: [MenuEntry], source: Display? = nil) async -> [MenuEntry] {
        guard !Task.isCancelled, entries.contains(where: { $0.isOverflow || $0.obscured }) else { return entries }
        let screens = Display.current()
        guard let primary = screens.first else { return entries }
        let base = source ?? Self.preferredDisplay(
            screens: screens,
            lastScanDisplayID: lastScanDisplayID,
            entries: entries,
            anchorFrame: strip.anchorFrame
        ) ?? primary
        guard let wider = Display.widestSupplementary(excluding: base, in: screens) else { return entries }
        let wideRegion = wider.quartzBar(primaryTop: primary.frame.maxY)
        let usesAgent = !NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.MenuBarAgent").isEmpty
        let wideDivider = usesAgent ? nil : wider.anchorX(strip.markerFrame ?? strip.anchorFrame, displays: screens)
        let wideHidden = usesAgent ? nil : MenuSection.validHidden(wider.anchorX(strip.hiddenFrame, displays: screens), leftOf: wideDivider)
        let wideEntries = await ScanSession.shared.scanEntries(
            in: wideRegion,
            dividerX: wideDivider,
            hiddenX: wideHidden,
            access: .full,
            source: "organizer.supplement",
            recordDiagnostics: false
        )
        guard !Task.isCancelled, let wideEntries, !wideEntries.isEmpty else { return entries }
        return MenuReader.mergeSupplementaryEntries(primary: entries, supplementary: wideEntries)
    }

    private func snapshot(
        expanded: Bool = true,
        owners: Set<pid_t> = [],
        source: String,
        allowReadOnlyFallback: Bool = false,
        probeUnrecorded: Bool = false,
        allowRecompact: Bool = true
    ) async -> SnapshotOutcome? {
        guard !Task.isCancelled else { return nil }
        ScanSession.shared.beginCycle()
        defer { ScanSession.shared.endCycle() }
        strip.syncOrder()
        let screens = Display.current()
        let anchorFrame = strip.anchorFrame
        let markerFrame = strip.markerFrame
        let hiddenFrame = strip.hiddenFrame
        let markerVisible = strip.markerVisible
        let hiddenVisible = strip.hiddenVisible
        guard accessProvider() == .full else {
            recordSnapshotFailure(reason: "accessDenied", source: source, screens: screens,
                                  anchorFrame: anchorFrame, markerFrame: markerFrame)
            onAccessRevoked?()
            return nil
        }
        guard expanded ? strip.showingAll : !strip.showingAll else {
            recordSnapshotFailure(reason: "notShowingAll", source: source, screens: screens,
                                  anchorFrame: anchorFrame, markerFrame: markerFrame)
            return nil
        }
        guard let primary = screens.first else {
            recordSnapshotFailure(reason: "noDisplays", source: source, screens: screens,
                                  anchorFrame: anchorFrame, markerFrame: markerFrame)
            return nil
        }
        let primaryTop = primary.frame.maxY
        let isModern = StatusStrip.isModern
        let diagnostics = self.diagnostics
        final class ScanStatsBox: @unchecked Sendable {
            private let lock = NSLock()
            private var _latest: MenuScanStats?
            func record(_ stats: MenuScanStats) {
                lock.lock()
                defer { lock.unlock() }
                _latest = stats
            }
            var latest: MenuScanStats? {
                lock.lock()
                defer { lock.unlock() }
                return _latest
            }
        }
        let statsBox = ScanStatsBox()
        let onStats: (MenuScanStats) -> Void = { stats in
            statsBox.record(stats)
            diagnostics.recordScan(stats, source: source)
        }
        if expanded {
            let remembered = probeUnrecorded ? repository.entries : []
            let scanKey = [
                "organizer-expanded",
                source,
                screens.map(\.id).joined(separator: ","),
                String(describing: anchorFrame),
                String(describing: markerFrame),
                String(describing: hiddenFrame),
                probeUnrecorded ? "probe" : "noprobe",
                owners.sorted().map(String.init).joined(separator: ","),
            ].joined(separator: ":")
            let outcome = await ScanSession.shared.run(key: scanKey, force: !allowRecompact) {
                await AX.runOffMain(timeout: .seconds(4), flightKey: "organizer-scan:\(source):expanded") {
                    Self.scanExpandedDisplays(
                        screens: screens,
                        anchorFrame: anchorFrame,
                        markerFrame: markerFrame,
                        hiddenFrame: hiddenFrame,
                        isModern: isModern,
                        allowReadOnlyFallback: allowReadOnlyFallback,
                        markerVisible: markerVisible,
                        hiddenVisible: hiddenVisible,
                        hasOverflow: { MenuReader.overflow(in: $0) != nil },
                        readGeometry: { geom in
                            if probeUnrecorded || !owners.isEmpty {
                                return try? MenuReader.entries(
                                    in: geom.region,
                                    dividerX: geom.divider.midX,
                                    hiddenX: geom.hidden?.midX,
                                    access: .full,
                                    remembered: remembered,
                                    probeOwners: owners,
                                    probeUnrecordedInOverflow: probeUnrecorded,
                                    onStats: onStats
                                )
                            }
                            return try? geom.read(onStats: onStats)
                        },
                        readFallback: { region, dividerX, hiddenX in
                            try? MenuReader.entries(
                                in: region,
                                dividerX: dividerX,
                                hiddenX: hiddenX,
                                access: .full,
                                remembered: remembered,
                                probeOwners: owners,
                                probeUnrecordedInOverflow: probeUnrecorded,
                                onStats: onStats
                            )
                        }
                    )
                }
            }
            guard !Task.isCancelled else { return nil }
            guard accessProvider() == .full else {
                recordSnapshotFailure(reason: "accessDenied", source: source, screens: screens,
                                      anchorFrame: anchorFrame, markerFrame: markerFrame)
                onAccessRevoked?()
                return nil
            }
            guard let outcome else {
                recordSnapshotFailure(reason: "axTimeout", source: source, screens: screens,
                                      anchorFrame: anchorFrame, markerFrame: markerFrame)
                return nil
            }
            guard let result = outcome.result else {
                recordSnapshotFailure(
                    reason: outcome.failureReason ?? "emptyEntries",
                    source: source,
                    screens: screens,
                    anchorFrame: anchorFrame,
                    markerFrame: markerFrame
                )
                return nil
            }
            lastSnapshotFailureReason = nil
            lastScanDisplayID = result.display.id
            if !result.isDegraded {
                strip.syncOrder()
                let liveScreens = Display.current()
                let liveDisplay = liveScreens.first { $0.id == result.display.id } ?? result.display
                if let bounds = StatusStrip.validatedSplitBoundaries(
                    entries: result.entries,
                    channel: statsBox.latest?.channel,
                    isModern: isModern,
                    stripFolded: strip.folded,
                    display: liveDisplay,
                    displays: liveScreens,
                    markerFrame: strip.markerFrame,
                    anchorFrame: strip.anchorFrame,
                    markerVisible: strip.markerVisible
                ) {
                    let trapped = StatusStrip.trappedItemCount(entries: result.entries, markerX: bounds.markerX, anchorX: bounds.anchorX)
                    let split = trapped > 0 || strip.hasTrappedGap()
                    strip.recordObservedSplit(trappedCount: trapped, split: split)
                    if split && allowRecompact {
                        if strip.recompactIfNeeded(
                            around: .anchor,
                            displays: liveScreens,
                            now: ProcessInfo.processInfo.systemUptime
                        ) {
                            diagnostics.log(
                                category: "strip",
                                event: "strip_recompacted",
                                fields: [
                                    "reference": RecompactReference.anchor.rawValue,
                                    "source": source,
                                    "trappedCount": String(trapped),
                                ]
                            )
                            await waitForBarStabilization(timeout: .milliseconds(500), initialDelay: .milliseconds(60))
                            ScanSession.shared.invalidate(.geometryChanged)
                            return await snapshot(
                                expanded: true,
                                owners: owners,
                                source: source,
                                allowReadOnlyFallback: allowReadOnlyFallback,
                                probeUnrecorded: probeUnrecorded,
                                allowRecompact: false
                            )
                        }
                    } else if !split {
                        strip.resetRecompactGuard()
                    }
                }
            }
            let merged = (!result.isDegraded && result.entries.contains(where: { $0.isOverflow || $0.obscured }))
                ? await supplementFromWidestDisplay(result.entries, source: result.display)
                : result.entries
            if !result.isDegraded {
                expandedSnapshotReady = true
            }
            return SnapshotOutcome(entries: merged, isDegraded: result.isDegraded)
        }

        let remembered = repository.entries
        let candidates = Self.candidateDisplays(screens: screens, anchorFrame: anchorFrame)
        let searchDisplays = isModern ? Array(candidates.prefix(1)) : candidates
        let collapsedKey = [
            "organizer-collapsed",
            source,
            searchDisplays.map(\.id).joined(separator: ","),
            probeUnrecorded ? "probe" : "noprobe",
        ].joined(separator: ":")
        let outcome = await ScanSession.shared.run(key: collapsedKey) {
            await AX.runOffMain(timeout: .seconds(4), flightKey: "organizer-scan:\(source):collapsed") { () -> ExpandedSnapshotResult? in
                for display in searchDisplays {
                    let region = display.quartzBar(primaryTop: primaryTop)
                    let divider = display.anchorX(anchorFrame, displays: screens)
                    let hidden = MenuSection.validHidden(display.anchorX(hiddenFrame, displays: screens), leftOf: divider)
                    if let entries = try? MenuReader.entries(
                        in: region,
                        dividerX: divider,
                        hiddenX: hidden,
                        access: .full,
                        remembered: remembered,
                        probeOwners: owners,
                        probeUnrecordedInOverflow: probeUnrecorded,
                        onStats: onStats
                    ), !entries.isEmpty {
                        return ExpandedSnapshotResult(entries: entries, display: display)
                    }
                }
                return nil
            } ?? nil
        }
        guard !Task.isCancelled else { return nil }
        guard accessProvider() == .full else {
            recordSnapshotFailure(reason: "accessDenied", source: source, screens: screens,
                                  anchorFrame: anchorFrame, markerFrame: markerFrame)
            onAccessRevoked?()
            return nil
        }
        guard let result = outcome else {
            recordSnapshotFailure(reason: "emptyEntries", source: source, screens: screens,
                                  anchorFrame: anchorFrame, markerFrame: markerFrame)
            return nil
        }
        lastSnapshotFailureReason = nil
        lastScanDisplayID = result.display.id
        return SnapshotOutcome(entries: result.entries, isDegraded: false)
    }

    private func start(_ action: @escaping @MainActor (Int) async -> Void) {
        work?.cancel()
        generation += 1
        let revision = generation
        busy = true
        message = ""
        work = Task { [weak self] in
            await action(revision)
            guard let self, self.generation == revision else { return }
            self.restoreStripIfNeeded()
            self.busy = false
            self.work = nil
        }
    }

    /// Ensures the organizer canvas has live items when first shown.
    /// If the repository already holds cached entries, displays them immediately at 0ms.
    func prepareCanvas() {
        guard accessProvider() == .full else { onAccessRevoked?(); return }
        if !repository.entries.isEmpty && !batchQueue.isDirty {
            batchQueue.syncBaseline(repository.entries)
        }
        if repository.entries.isEmpty && !busy {
            refresh()
        } else {
            refreshVisibleArtwork()
        }
    }

    func refresh(adopt: Bool = false, revealOverflow: Bool = false) {
        guard !busy else { return }
        batchSyncTask?.cancel()
        batchSyncTask = nil
        start { [weak self] revision in
            guard let self else { return }
            self.beginTemporaryReveal()
            defer {
                if self.generation == revision {
                    self.restoreStripIfNeeded()
                }
            }
            await self.waitForBarStabilization(timeout: .milliseconds(850), initialDelay: .milliseconds(60))
            guard let snapshot = await self.snapshot(source: "organizer.refresh", allowReadOnlyFallback: !adopt, probeUnrecorded: false) else {
                if !Task.isCancelled { self.message = "暂时无法读取图标，请展开系统菜单栏后刷新。" }
                return
            }
            var entries = snapshot.entries
            if snapshot.isDegraded {
                if !self.batchQueue.isDirty { self.syncState = .idle }
                await self.applyDegradedReadOnly(entries, revealOverflow: revealOverflow)
                return
            }
            var precaptured: [UUID: MenuArtwork]?
            if revealOverflow && entries.contains(where: { $0.isOverflow || $0.obscured }),
               let region = self.artworkRegion(for: entries) {
                let expanded = await MenuArtwork.recaptureExpanded(
                    entries,
                    in: region,
                    boundaries: { [weak self] in
                        guard let self, let g = self.geometry(for: entries) else { return (nil, nil) }
                        return (g.divider.midX, g.hidden?.midX)
                    },
                    probeUnrecorded: true,
                    captureArtwork: self.usesOriginals
                )
                guard !Task.isCancelled else { return }
                entries = expanded.entries
                precaptured = expanded.images
            }
            let before = self.layout
            if adopt && !entries.contains(where: \.isOverflow) {
                self.layout.adopt(entries)
                let keys = Set(entries.filter(\.canMove).map(\.key))
                for key in keys where self.layout.placement(of: key, available: keys) != before.placement(of: key, available: keys) {
                    self.layout.arranged.insert(key)
                }
            } else {
                self.layout.merge(entries, applyDefault: false)
            }
            self.save(before: adopt ? before : nil)
            self.omittedTargets.removeAll()
            self.omittedTargetsUndo.removeAll()
            if adopt && !entries.contains(where: \.isOverflow) {
                self.pendingTopologyRestoreKeys.removeAll()
            }
            if adopt || self.checkpoint == nil { self.confirm(entries) }
            self.syncState = .idle
            await self.show(entries, revealOverflow: revealOverflow, precaptured: precaptured)
        }
    }

    private func applyDegradedReadOnly(_ entries: [MenuEntry], revealOverflow: Bool = false) async {
        guard !Task.isCancelled else { return }
        let resolved = layout.resolved(entries)
        let merged = Self.mergeDegradedEntries(resolved, preserving: repository.entries)
        var captured: [UUID: MenuArtwork] = [:]
        canCapture = ScreenCaptureAccess.preflight()
        if usesOriginals, let region = artworkRegion(for: resolved) {
            if revealOverflow && entries.contains(where: \.obscured) {
                captured = await MenuArtwork.recapture(entries, in: region, revealOverflow: true)
            } else {
                captured = await MenuArtwork.capture(entries, in: region)
            }
        }
        guard !Task.isCancelled else { return }
        repository.update(
            entries: merged,
            images: usesOriginals ? captured : [:],
            includesHidden: false,
            replaceImages: !canCapture
        )
        if !batchQueue.isDirty {
            batchQueue.syncBaseline(merged)
        }
        didRestore?(merged, images)
    }

    private func show(_ entries: [MenuEntry], revealOverflow: Bool = false, precaptured: [UUID: MenuArtwork]? = nil) async {
        guard !Task.isCancelled else { return }
        let resolved = layout.resolved(entries)
        var captured: [UUID: MenuArtwork] = [:]
        canCapture = ScreenCaptureAccess.preflight()
        if let precaptured {
            captured = precaptured
        } else if usesOriginals, let region = artworkRegion(for: resolved) {
            if revealOverflow && entries.contains(where: \.obscured) {
                captured = await MenuArtwork.recapture(entries, in: region, revealOverflow: true)
            } else {
                captured = await MenuArtwork.capture(entries, in: region)
            }
        }
        guard !Task.isCancelled else { return }
        repository.update(entries: resolved, images: usesOriginals ? captured : [:], replaceImages: !canCapture)
        if batchQueue.isDirty {
            batchQueue.rebaseBaseline(resolved)
        } else {
            batchQueue.syncBaseline(resolved)
        }
        didRestore?(resolved, images)
    }

    private func confirm(_ entries: [MenuEntry]) {
        guard !entries.isEmpty, !entries.contains(where: { $0.obscured || $0.isOverflow }) else { return }
        var snapshot = layout
        snapshot.adopt(entries)
        snapshot.arranged.formUnion(entries.filter(\.canMove).map(\.key))
        checkpoint = snapshot
        preferences.saveIconLayout(snapshot, for: activeTopology, slot: .checkpoint, mirrorLegacy: true)
    }

    private func artworkRegion(for entries: [MenuEntry] = []) -> CGRect? {
        let screens = Display.current()
        guard let primary = screens.first,
              let source = Self.preferredDisplay(
                  screens: screens,
                  lastScanDisplayID: lastScanDisplayID,
                  entries: entries,
                  anchorFrame: strip.anchorFrame
              ) else { return nil }
        return source.quartzBar(primaryTop: primary.frame.maxY)
    }

    // 打开面板时只读取当前可见的状态项。短时间重复悬停共用快照，不展开原生栏或轮询屏幕。
    func refreshVisibleArtwork(in region: CGRect? = nil) {
        guard usesOriginals, !busy, !items.isEmpty else { return }
        guard accessProvider() == .full else { onAccessRevoked?(); return }
        guard let region = region ?? artworkRegion(for: items) else { return }
        let now = ProcessInfo.processInfo.systemUptime
        if let lastArtworkRequest, lastArtworkRequest.region == region, now - lastArtworkRequest.time < 5 { return }
        lastArtworkRequest = (region, now)
        artworkTask?.cancel()
        let entries = items
        let version = repository.snapshotVersion
        artworkTask = Task { [weak self] in
            let fresh = await MenuArtwork.recapture(entries, in: region)
            guard let self, !Task.isCancelled, self.usesOriginals, !self.busy,
                  self.repository.snapshotVersion == version else { return }
            guard self.accessProvider() == .full else { self.onAccessRevoked?(); return }
            guard ScreenCaptureAccess.preflight(), !fresh.isEmpty else { return }
            self.repository.mergeArtwork(fresh)
            self.didChangeArtwork?()
        }
    }

    private func handleIconStyleChanged() {
        if !usesOriginals {
            artworkTask?.cancel()
            lastArtworkRequest = nil
        }
        if !canCapture { repository.clearImages() }
        didChangeArtwork?()
        if usesOriginals && repository.images.isEmpty { refreshVisibleArtwork() }
    }

    func refreshCaptureAccess() {
        let granted = ScreenCaptureAccess.preflight()
        guard granted != canCapture else { return }
        canCapture = granted
        handleIconStyleChanged()
    }

    func requestArtwork() {
        _ = ScreenCaptureAccess.requestOrOpenSettings()
        refreshCaptureAccess()
    }

    // MARK: - Optimistic Batch Drag & Drop Queue

    /// Immediately updates the canvas order in 0ms without locking the UI or hijacking the mouse.
    /// Schedules a debounced batch sync after the user stops dragging.
    func enqueueMove(_ move: LayoutMove) {
        guard move.key != move.before else { return }
        if reorderWithinDrawer(move) { return }
        if displayItems.contains(where: { $0.key == move.key && $0.omitted }) {
            message = "屏幕空间不足，macOS 没有放出这个图标，暂时不能换区。"
            return
        }
        var move = move
        var nextOmittedTarget: String?
        if let before = move.before, let index = displayItems.firstIndex(where: { $0.key == before && $0.omitted }) {
            nextOmittedTarget = before
            let next = displayItems[index...].first { !$0.omitted && $0.canMove && $0.section == move.section }
            move = LayoutMove(key: move.key, section: move.section, before: next?.key)
        }
        if batchQueue.baselineEntries.isEmpty && !repository.entries.isEmpty {
            batchQueue.syncBaseline(repository.entries)
        }
        if !batchQueue.canUndoLocally && !batchQueue.isDirty {
            batchQueue.syncBaseline(repository.entries)
        }
        guard let updated = batchQueue.enqueue(move) else { return }
        omittedTargetsUndo.append(omittedTargets)
        omittedTargets[move.key] = nextOmittedTarget
        message = ""
        repository.applyOptimisticEntries(updated)
        let count = batchQueue.pendingCount
        if count > 0 {
            syncState = .pending(count: count)
            scheduleBatchSync()
        } else {
            batchSyncTask?.cancel()
            batchSyncTask = nil
            omittedTargets.removeAll()
            omittedTargetsUndo.removeAll()
            syncState = .idle
        }
    }

    // 空间不足时，第二菜单栏按保存的次序显示，系统栏也放不下这些图标。只保存次序，等空间足够时再由 restore 排列系统栏。
    private func reorderWithinDrawer(_ move: LayoutMove) -> Bool {
        guard move.section == .drawer, !busy, !batchQueue.isDirty,
              items.contains(where: { $0.isOverflow || $0.obscured }),
              displayItems.contains(where: { $0.key == move.key && $0.canMove && $0.section == .drawer }),
              layout.section(of: move.key) == .drawer,
              move.before.map({ layout.section(of: $0) == .drawer }) ?? true else { return false }
        let before = layout
        layout.remember(move)
        layout.arranged.insert(move.key)
        guard layout.order != before.order else { return true }
        orderUndo.append((before, layout))
        saveOrder()
        return true
    }

    private func saveOrder() {
        save()
        message = ""
        syncState = .idle
        repository.applyOptimisticEntries(layout.resolved(items))
        batchQueue.syncBaseline(items)
    }

    /// Alias kept for callers that invoke `move(_:)`.
    func move(_ move: LayoutMove) {
        enqueueMove(move)
    }

    private func scheduleBatchSync() {
        batchSyncTask?.cancel()
        let delay = batchSyncDelay
        batchSyncTask = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled, let self else { return }
            self.flushPendingMoves()
        }
    }

    /// Immediately flushes queued optimistic moves without waiting for the debounce timer.
    func applyPendingMoves() {
        batchSyncTask?.cancel()
        batchSyncTask = nil
        flushPendingMoves()
    }

    /// Reverts the last optimistic drag edit in 0ms, or restores the previous confirmed layout when idle.
    func undo() {
        guard !isSyncing else { return }
        if canUndoOrder, !busy, !batchQueue.isDirty, let last = orderUndo.popLast() {
            layout = last.before
            saveOrder()
            return
        }
        if batchQueue.canUndoLocally {
            batchSyncTask?.cancel()
            batchSyncTask = nil
            if let reverted = batchQueue.undoLast() {
                repository.applyOptimisticEntries(reverted)
            }
            let count = batchQueue.pendingCount
            if count > 0 {
                omittedTargets = omittedTargetsUndo.popLast() ?? [:]
                syncState = .pending(count: count)
                scheduleBatchSync()
            } else {
                omittedTargets.removeAll()
                omittedTargetsUndo.removeAll()
                syncState = .idle
                message = ""
            }
            return
        }
        if let previous {
            recover(previous)
        }
    }

    /// Discards all pending uncommitted drag edits and restores the baseline order in 0ms.
    func discardPendingMoves() {
        batchSyncTask?.cancel()
        batchSyncTask = nil
        let restored = batchQueue.discardAll()
        if !restored.isEmpty {
            repository.applyOptimisticEntries(restored)
        }
        omittedTargets.removeAll()
        omittedTargetsUndo.removeAll()
        syncState = .idle
        message = ""
    }

    /// Retries syncing the remaining uncommitted optimistic target moves after a partial failure.
    func retryPendingMoves() {
        guard !isSyncing, batchQueue.isDirty else {
            syncState = .idle
            return
        }
        repository.applyOptimisticEntries(batchQueue.optimisticEntries)
        applyPendingMoves()
    }

    // 溢出时只有「始终隐藏」分隔线会被挤出菜单栏，其他分区仍可换区。
    private static func failureMessage(_ move: LayoutMove, in entries: [MenuEntry], default text: String) -> String {
        move.section == .hidden && entries.contains(where: \.isOverflow)
            ? "菜单栏放不下「始终隐藏」区的分隔线，暂时不能移到那里。可先退出几个菜单栏 App 再试。" : text
    }

    // 溢出时系统栏不反映收纳区的次序，按整理页当前显示的位置保存，包括系统略掉的图标。
    private func savedMove(for move: LayoutMove, in entries: [MenuEntry]) -> LayoutMove {
        guard move.section == .drawer, entries.contains(where: \.isOverflow) else { return move }
        let next = displayItems.drop { $0.key != move.key }.dropFirst().first {
            $0.section == .drawer && layout.section(of: $0.key) == .drawer
        }
        return LayoutMove(key: move.key, section: .drawer, before: next?.key)
    }

    private func flushPendingMoves() {
        guard !busy else {
            // Re-schedule once current system operation finishes.
            scheduleBatchSync()
            return
        }
        let diff = batchQueue.pendingDiffMoves()
        guard !diff.isEmpty else {
            syncState = .idle
            return
        }
        let total = diff.count
        syncState = .syncing(completed: 0, total: total)

        start { [weak self] revision in
            guard let self else { return }
            self.beginTemporaryReveal()
            defer {
                if self.generation == revision {
                    self.restoreStripIfNeeded()
                }
            }
            await self.waitForBarStabilization(timeout: .milliseconds(600), initialDelay: .milliseconds(40))
            var initialSnapshot = await self.snapshot(source: "organizer.flush", allowReadOnlyFallback: false)
            if initialSnapshot == nil && !Task.isCancelled {
                await self.waitForBarStabilization(timeout: .milliseconds(250), initialDelay: .milliseconds(80))
                initialSnapshot = await self.snapshot(source: "organizer.flush", allowReadOnlyFallback: false)
            }
            guard let initial = initialSnapshot, !Task.isCancelled else {
                if !Task.isCancelled {
                    let msg = self.dragSnapshotFailureMessage()
                    self.message = msg
                    self.syncState = .failed(message: msg, remaining: total)
                }
                return
            }
            var entries = initial.entries

            // Rebase baseline onto the live snapshot while keeping all optimistic intents intact.
            self.batchQueue.rebaseBaseline(entries)
            let before = self.layout
            var completed = 0
            for move in diff {
                guard !Task.isCancelled else { return }
                if move.matches(entries) {
                    self.omittedTargets[move.key] = nil
                    completed += 1
                    self.syncState = .syncing(completed: completed, total: total)
                    continue
                }
                guard let updated = await self.apply(move, source: "organizer.flush"), !Task.isCancelled else {
                    if !Task.isCancelled {
                        // Refresh baseline and canvas to true physical state while keeping retry target in batchQueue.
                        if let live = await self.snapshot(source: "organizer.flush", allowReadOnlyFallback: false),
                           !live.isDegraded {
                            entries = live.entries
                        }
                        self.batchQueue.rebaseBaseline(entries)
                        let resolvedLive = self.layout.resolved(entries)
                        self.repository.update(entries: resolvedLive, includesHidden: true)
                        let remaining = max(1, self.batchQueue.pendingDiffMoves().count)
                        let msg = Self.failureMessage(move, in: entries, default: "无法确认位置，请重试或撤销。")
                        self.message = msg
                        self.syncState = .failed(message: msg, remaining: remaining)
                    }
                    return
                }
                entries = updated
                if move.matches(entries) {
                    self.layout.remember(self.savedMove(for: move, in: entries))
                    self.layout.arranged.insert(move.key)
                    self.omittedTargets[move.key] = nil
                    self.save(before: completed == 0 ? before : nil)
                    self.batchQueue.rebaseBaseline(entries)
                    completed += 1
                    self.syncState = .syncing(completed: completed, total: total)
                } else {
                    // System refused target placement: display real physical state, keep retry target in batchQueue.
                    self.batchQueue.rebaseBaseline(entries)
                    let resolvedLive = self.layout.resolved(entries)
                    self.repository.update(entries: resolvedLive, includesHidden: true)
                    let remaining = self.batchQueue.pendingDiffMoves().count
                    if remaining > 0 {
                        let msg = Self.failureMessage(move, in: entries, default: "系统未按目标位置排列。已重新读取，可按住 ⌘ 在菜单栏中拖动。")
                        self.message = msg
                        self.syncState = .failed(message: msg, remaining: remaining)
                    } else {
                        self.syncState = .idle
                    }
                    return
                }
            }
            self.confirm(entries)
            self.batchQueue.rebaseBaseline(entries)
            let remainingDiff = self.batchQueue.pendingDiffMoves()
            if remainingDiff.isEmpty {
                self.omittedTargets.removeAll()
                self.omittedTargetsUndo.removeAll()
                self.syncState = .idle
                await self.show(entries)
            } else {
                // User queued additional edits while syncing; keep optimistic state and schedule next batch.
                self.repository.applyOptimisticEntries(self.batchQueue.optimisticEntries)
                self.syncState = .pending(count: remainingDiff.count)
                self.scheduleBatchSync()
            }
        }
    }

    /// Moves a single icon from the floating bar's Option+Right-click quick menu:
    /// unfolds, reads live entries, performs the move, refreshes snapshot, and restores folded state.
    func moveFromFloatingBar(
        key: String,
        to section: MenuSection,
        finished: @escaping @MainActor (Bool, String?) -> Void
    ) {
        guard !busy else {
            finished(false, tr("当前正在整理或未授权，请稍后重试。"))
            return
        }
        guard accessProvider() == .full else {
            onAccessRevoked?()
            finished(false, tr("当前正在整理或未授权，请稍后重试。"))
            return
        }
        start { [weak self] revision in
            guard let self else { return }
            self.beginTemporaryReveal()
            defer {
                if self.generation == revision {
                    self.restoreStripIfNeeded()
                }
            }
            await self.waitForBarStabilization(timeout: .milliseconds(600), initialDelay: .milliseconds(40))
            guard !Task.isCancelled, let liveSnapshot = await self.snapshot(source: "organizer.flush", allowReadOnlyFallback: false) else {
                if !Task.isCancelled {
                    finished(false, tr("无法读取菜单栏，请展开系统菜单栏后重试。"))
                }
                return
            }
            let live = liveSnapshot.entries
            guard let current = live.first(where: { $0.key == key && $0.canMove }) else {
                finished(false, tr("这个图标位置固定或已移动，无法调整分区。"))
                return
            }
            if current.section == section {
                await self.cacheDrawer(live, editing: false)
                finished(true, nil)
                return
            }
            let move = LayoutMove(key: key, section: section, before: nil)
            let before = self.layout
            ScanSession.shared.invalidate(.itemsChanged)
            guard let updated = await self.apply(move, source: "organizer.flush"), !Task.isCancelled else {
                if !Task.isCancelled {
                    finished(false, tr("无法确认位置，请刷新后重试。"))
                }
                return
            }
            if move.matches(updated) {
                self.layout.remember(move)
                self.layout.arranged.insert(key)
                self.save(before: before)
                self.confirm(updated)
                await self.cacheDrawer(updated, editing: false)
                finished(true, nil)
            } else {
                await self.cacheDrawer(updated, editing: false)
                finished(false, tr(Self.failureMessage(move, in: updated, default: "系统未按目标位置排列。已重新读取，可按住 ⌘ 在菜单栏中拖动。")))
            }
        }
    }

    private func apply(_ move: LayoutMove, source: String = "organizer.flush") async -> [MenuEntry]? {
        ScanSession.shared.invalidate(.itemsChanged)
        guard let initial = await snapshot(source: source, allowReadOnlyFallback: false) else { return nil }
        var result = initial.entries
        defer { overflow.restore() }
        if result.contains(where: { $0.isOverflow && !$0.overflowExpanded }),
           let control = result.first(where: \.isOverflow), let primary = Display.current().first,
           let display = Display.current().first(where: { $0.quartzBar(primaryTop: primary.frame.maxY).intersects(control.frame) }) {
            guard await overflow.reveal(in: display.quartzBar(primaryTop: primary.frame.maxY)),
                  let expanded = await snapshot(source: source, allowReadOnlyFallback: false) else { return nil }
            result = expanded.entries
        }
        for _ in 0..<2 {
            if move.matches(result) { break }
            guard let geometry = geometry(for: result),
                  !result.contains(where: { $0.obscured && ($0.key == move.key || $0.key == move.before) }),
                  await MenuDrag.perform(move, entries: result, geometry: geometry) else { break }
            // Condition-poll off main until the move is reflected instead of blocking MainActor or sleeping 540ms.
            var latest: [MenuEntry]?
            var matched = false
            if !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(80))
                let clock = ContinuousClock()
                let deadline = clock.now.advanced(by: .milliseconds(560))
                while !Task.isCancelled {
                    // 图标跨过分隔线后，分隔线自己也会移动，必须用最新位置判断分区。
                    if let geom = self.geometry(for: result),
                       let current = await AX.runOffMain(timeout: .milliseconds(450), { try? geom.read() }) ?? nil {
                        latest = current
                        if move.matches(current) {
                            matched = true
                            break
                        }
                    }
                    let now = clock.now
                    guard now < deadline else { break }
                    let step = min(.milliseconds(60), now.duration(to: deadline))
                    guard step > .zero else { break }
                    try? await Task.sleep(for: step)
                }
            }
            if matched, let latest {
                result = latest
                break
            }
            let updated: [MenuEntry]?
            if let latest {
                updated = latest
            } else {
                updated = (await snapshot(source: source, allowReadOnlyFallback: false))?.entries
            }
            guard let updated else { return nil }
            result = updated
        }
        return result
    }

    func recover(_ saved: IconLayout) {
        guard !busy, !repository.entries.isEmpty else { return }
        batchSyncTask?.cancel()
        batchSyncTask = nil
        start { [weak self] revision in
            guard let self else { return }
            self.beginTemporaryReveal()
            defer {
                if self.generation == revision {
                    self.restoreStripIfNeeded()
                }
            }
            await self.waitForBarStabilization(timeout: .milliseconds(600), initialDelay: .milliseconds(40))
            guard let initial = await self.snapshot(source: "organizer.restore", allowReadOnlyFallback: false) else { return }
            var entries = initial.entries
            let before = self.layout
            var target = saved
            target.migrateModules(entries)
            let affected = before.arranged.union(target.arranged)
            let ordered = MenuSection.allCases.flatMap { target.keys(in: $0).reversed() }
            for key in ordered where affected.contains(key) {
                guard !Task.isCancelled else { return }
                let available = Set(entries.filter(\.canMove).map(\.key))
                guard available.contains(key), let move = target.placement(of: key, available: available) else { continue }
                if !move.matches(entries), let actual = await self.apply(move, source: "organizer.restore") { entries = actual }
                guard move.matches(entries) else {
                    self.message = "部分项目暂时无法归位，请展开菜单栏后重试。"
                    await self.show(entries)
                    return
                }
                if !Task.isCancelled && !move.matches(self.repository.entries) {
                    self.layout.remember(move)
                    self.layout.arranged.insert(key)
                    self.save()
                }
            }
            guard !Task.isCancelled else { return }
            target.merge(entries, applyDefault: false)
            target.newItems = before.newItems
            self.layout = target
            self.omittedTargets.removeAll()
            self.omittedTargetsUndo.removeAll()
            self.pendingTopologyRestoreKeys.removeAll()
            self.save(before: before)
            self.confirm(entries)
            self.syncState = .idle
            await self.show(entries)
        }
    }

    @discardableResult
    func persistDiscoveredInOverflow(_ entries: [MenuEntry], applyDefault: Bool = true) -> Bool {
        guard configured, entries.contains(where: { $0.isOverflow || $0.obscured }) else { return false }
        let before = layout
        layout.migrateModules(entries)
        let knownBefore = Set(layout.order.values.joined())
        layout.merge(entries, applyDefault: applyDefault)
        if applyDefault && layout.newItems != nil {
            for item in entries where item.canMove && !item.isSystem && !knownBefore.contains(item.key) {
                if layout.section(of: item.key) == layout.newItems {
                    layout.arranged.insert(item.key)
                }
            }
        }
        guard layout != before else { return false }
        save()
        return true
    }

    static func shouldAttemptSilentRestore(folded: Bool, editing: Bool, forceExpand: Bool) -> Bool {
        folded && !editing && !forceExpand
    }

    // 仅恢复用户明确移动的项目，以及已开启默认归类的新项目。
    func restore(owners: Set<pid_t>?, editing: Bool = false, forceExpand: Bool = false, finished: @escaping @MainActor () -> Void) {
        guard !busy else { finished(); return }
        guard accessProvider() == .full else { onAccessRevoked?(); finished(); return }
        restoreGeneration += 1
        let restoreRevision = restoreGeneration
        start { [weak self] revision in
            guard let self else { return }
            let forcedKeys = self.pendingTopologyRestoreKeys
            let shouldForceExpand = forceExpand || !forcedKeys.isEmpty
            if shouldForceExpand { self.lastCollapsedSignature = nil }
            let silently = Self.shouldAttemptSilentRestore(folded: self.strip.folded, editing: editing, forceExpand: shouldForceExpand)
            defer {
                if self.generation == revision {
                    self.restoreStripIfNeeded()
                }
                if !Task.isCancelled, self.restoreGeneration == restoreRevision {
                    finished()
                }
            }
            guard !Task.isCancelled, self.restoreGeneration == restoreRevision,
                  !silently || self.strip.folded else { return }
            if silently {
                self.strip.prepareHidden()
                let probeOwners = self.probeOwners(owners: owners)
                if let probe = await self.snapshot(expanded: false, owners: probeOwners, source: "organizer.collapsed") {
                    let entries = probe.entries
                    let signature = self.collapsedSignature(entries, probeOwners: probeOwners)
                    let stable = self.expandedSnapshotReady && !self.repository.entries.isEmpty && self.lastCollapsedSignature == signature
                    self.lastCollapsedSignature = signature
                    let runningBundles = self.runningBundles(probeOwners: probeOwners)
                    if !self.needsRestore(entries, owners: owners, runningBundles: runningBundles, stable: stable),
                       !self.needsCollapsedCapture(entries, owners: owners) {
                        _ = await self.handleCollapsedRead(entries, runningBundles: runningBundles)
                        return
                    }
                }
            }
            self.beginTemporaryReveal()
            await self.waitForBarStabilization(timeout: .milliseconds(600), initialDelay: .milliseconds(40))
            guard !Task.isCancelled, self.restoreGeneration == restoreRevision,
                  let revealed = await self.snapshot(owners: owners ?? [], source: "organizer.restore", allowReadOnlyFallback: true) else { return }
            if revealed.isDegraded {
                await self.applyDegradedReadOnly(revealed.entries)
                return
            }
            var entries = revealed.entries
            if entries.contains(where: \.isOverflow) || (!self.configured && owners == nil) {
                if entries.contains(where: \.isOverflow) && self.configured {
                    self.persistDiscoveredInOverflow(entries, applyDefault: true)
                }
                await self.cacheDrawer(entries, editing: editing)
                if editing { await self.show(entries) }
                return
            }
            self.layout.migrateModules(entries)
            if self.checkpoint == nil { self.confirm(entries) }
            let fresh = Set(entries.filter { item in
                owners?.contains(item.pid) == true && !item.isSystem && item.canLink && self.layout.section(of: item.key) == nil
            }.map(\.key))
            var desired = self.layout
            desired.merge(entries, applyDefault: true)
            let candidates = entries.filter { $0.canMove && (owners?.contains($0.pid) ?? true) }
            let keys = Set(candidates.map(\.key))
            let ordered = MenuSection.allCases.flatMap { desired.keys(in: $0).reversed() }
            for key in ordered where keys.contains(key) && !Task.isCancelled {
                let added = self.layout.section(of: key) == nil
                guard added || desired.arranged.contains(key) || forcedKeys.contains(key),
                      let current = entries.first(where: { $0.key == key && $0.canMove }),
                      let move = desired.placement(of: key, available: Set(entries.filter(\.canMove).map(\.key))) else { continue }
                let classify = added && self.newItems != nil && !current.isSystem
                if !added || (classify && current.section != move.section) {
                    if !move.matches(entries), let updated = await self.apply(move, source: "organizer.restore") { entries = updated }
                }
                if added, let actual = entries.first(where: { $0.key == key && $0.canMove }) {
                    let next = entries.first { $0.section == actual.section && $0.canMove && $0.frame.minX > actual.frame.minX }
                    self.layout.remember(LayoutMove(key: key, section: actual.section, before: next?.key))
                    if classify && actual.section == move.section { self.layout.arranged.insert(key) }
                }
            }
            guard !Task.isCancelled else { return }
            self.pendingTopologyRestoreKeys.subtract(forcedKeys)
            self.save()
            let images = await self.cacheDrawer(entries, editing: editing)
            guard !Task.isCancelled else { return }
            guard self.accessProvider() == .full else { self.onAccessRevoked?(); return }
            if !editing && !fresh.isEmpty {
                let added = entries.filter { fresh.contains($0.key) && $0.section == .drawer }
                let ids = Set(added.map(\.id))
                self.didAddItems?(added, images.filter { ids.contains($0.key) })
            }
            if editing { await self.show(entries) }
        }
    }

    nonisolated static func trackedBundles(layout: IconLayout, knownEntries: [MenuEntry]) -> Set<String> {
        var bundles = Set(layout.order.values.joined().compactMap { $0.split(separator: "/").first.map(String.init) })
        for entry in knownEntries where entry.canMove {
            let bundle = entry.bundlePrefix
            if !bundle.isEmpty { bundles.insert(bundle) }
        }
        return bundles
    }

    nonisolated static func runningTrackedBundles(
        layout: IconLayout,
        knownEntries: [MenuEntry],
        probeOwners: Set<pid_t>,
        runningApps: [RunningAppInfo]
    ) -> Set<String> {
        let tracked = trackedBundles(layout: layout, knownEntries: knownEntries)
        return Set(runningApps.compactMap { app in
            guard !app.isTerminated,
                  tracked.contains(app.bundleIdentifier) || probeOwners.contains(app.pid) else { return nil }
            return app.bundleIdentifier
        })
    }

    private func probeOwners(owners: Set<pid_t>?) -> Set<pid_t> {
        let bundles = Self.trackedBundles(layout: layout, knownEntries: repository.entries)
        return Set(NSWorkspace.shared.runningApplications.compactMap { app in
            let pid = app.processIdentifier
            guard !app.isTerminated, let bundle = app.bundleIdentifier,
                  bundles.contains(bundle) || owners?.contains(pid) == true else { return nil }
            return app.processIdentifier
        })
    }

    private func needsRestore(_ entries: [MenuEntry], owners: Set<pid_t>?, runningBundles: Set<String>, stable: Bool) -> Bool {
        RestoreDecision.needsRestore(entries, knownEntries: repository.entries, layout: layout, owners: owners,
                                     runningBundles: runningBundles, stableCollapsed: stable,
                                     forcedKeys: pendingTopologyRestoreKeys)
    }

    private func collapsedSignature(_ entries: [MenuEntry], probeOwners: Set<pid_t>) -> String {
        let displays = Display.current().map {
            "\($0.id):\(Int($0.frame.minX.rounded())):\(Int($0.frame.minY.rounded())):\(Int($0.frame.width.rounded())):\(Int($0.frame.height.rounded()))"
        }.joined(separator: ",")
        let tracked = Self.trackedBundles(layout: layout, knownEntries: repository.entries)
        let processes = NSWorkspace.shared.runningApplications.compactMap { app -> String? in
            guard !app.isTerminated, let bundle = app.bundleIdentifier,
                  tracked.contains(bundle) || probeOwners.contains(app.processIdentifier) else { return nil }
            return "\(bundle):\(app.processIdentifier)"
        }.sorted().joined(separator: ",")
        let savedLayout = MenuSection.allCases.map { section in
            "\(section.rawValue):\(layout.keys(in: section).joined(separator: ","))"
        }.joined(separator: ";") + ":new=\(layout.newItems?.rawValue ?? "none")"
        let items = entries.map {
            "\($0.pid):\($0.key):\($0.section.rawValue):\($0.alwaysHidden):\($0.obscured):\(Int($0.frame.minX.rounded()))"
        }.joined(separator: ",")
        return "\(activeTopology.rawValue)|\(displays)|\(processes)|\(savedLayout)|\(items)"
    }

    private func runningBundles(probeOwners: Set<pid_t>) -> Set<String> {
        Self.runningTrackedBundles(
            layout: layout,
            knownEntries: repository.entries,
            probeOwners: probeOwners,
            runningApps: NSWorkspace.shared.runningApplications.compactMap(RunningAppInfo.init)
        )
    }

    private func needsCollapsedCapture(_ entries: [MenuEntry], owners: Set<pid_t>?) -> Bool {
        guard usesOriginals else { return false }
        return entries.contains { item in
            owners?.contains(item.pid) == true && !item.isSystem && item.canLink && layout.section(of: item.key) == nil
        }
    }

    @discardableResult
    func handleCollapsedRead(_ entries: [MenuEntry], runningBundles: Set<String>, captureArtwork: Bool = true) async -> Bool {
        guard RestoreDecision.canUpdateCacheFromCollapsed(
            entries,
            knownEntries: repository.entries,
            layout: layout,
            runningBundles: runningBundles
        ) else {
            return false
        }
        await recordCollapsed(entries, captureArtwork: captureArtwork)
        return true
    }

    private func recordCollapsed(_ entries: [MenuEntry], captureArtwork: Bool = true) async {
        let before = layout
        layout.migrateModules(entries)
        if checkpoint == nil { confirm(entries) }
        let newKeys = Set(entries.filter { $0.canMove && layout.section(of: $0.key) == nil }.map(\.key))
        var desired = layout
        desired.merge(entries, applyDefault: true)
        let available = Set(entries.filter(\.canMove).map(\.key))
        for key in newKeys {
            guard let current = entries.first(where: { $0.key == key && $0.canMove }),
                  let move = desired.placement(of: key, available: available) else { continue }
            let classify = newItems != nil && !current.isSystem
            guard !classify || current.section == move.section else { continue }
            let next = entries.first { $0.section == current.section && $0.canMove && $0.frame.minX > current.frame.minX }
            layout.remember(LayoutMove(key: key, section: current.section, before: next?.key))
            if classify { layout.arranged.insert(key) }
        }
        if layout != before { save(before: before) }
        _ = await cacheDrawer(entries, editing: false, captureArtwork: captureArtwork)
    }

    @discardableResult
    private func cacheDrawer(_ entries: [MenuEntry], editing: Bool, captureArtwork: Bool = true) async -> [UUID: MenuArtwork] {
        var captured: [UUID: MenuArtwork] = [:]
        if captureArtwork, !editing, usesOriginals, let region = artworkRegion(for: entries) {
            captured = await MenuArtwork.capture(entries, in: region)
        }
        guard !Task.isCancelled, accessProvider() == .full else { return [:] }
        let resolved = layout.resolved(entries)
        repository.update(entries: resolved, images: usesOriginals ? captured : [:], replaceImages: !canCapture)
        if !batchQueue.isDirty {
            batchQueue.syncBaseline(resolved)
        }
        didRestore?(resolved, images)
        return images
    }
}
