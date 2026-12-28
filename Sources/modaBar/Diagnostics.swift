import AppKit
import Foundation
import ModaDiagnostics
import os

extension DiagnosticRedactor {
    static func axErrorName(_ error: AXError) -> String {
        switch error {
        case .success: "success"
        case .failure: "failure"
        case .illegalArgument: "illegalArgument"
        case .invalidUIElement: "invalidUIElement"
        case .invalidUIElementObserver: "invalidUIElementObserver"
        case .cannotComplete: "cannotCompleteOrTimeout"
        case .attributeUnsupported: "attributeUnsupported"
        case .actionUnsupported: "actionUnsupported"
        case .notificationUnsupported: "notificationUnsupported"
        case .notImplemented: "notImplemented"
        case .notificationAlreadyRegistered: "notificationAlreadyRegistered"
        case .notificationNotRegistered: "notificationNotRegistered"
        case .apiDisabled: "apiDisabled"
        case .noValue: "noValue"
        case .parameterizedAttributeUnsupported: "parameterizedAttributeUnsupported"
        case .notEnoughPrecision: "notEnoughPrecision"
        @unknown default: "other(\(error.rawValue))"
        }
    }
}

enum MenuScanChannel: String, Codable, Equatable, Sendable {
    case menuBarAgent
    case applicationFallback
    case windowList
    case denied
}

struct MenuScanStats: Codable, Equatable, Sendable {
    let timestamp: String
    let channel: MenuScanChannel
    let durationMs: Int
    let candidateWindows: Int
    let candidateApps: Int
    let candidateItems: Int
    let successCount: Int
    let supportsPressDropped: Int
    let regionDropped: Int
    let axErrors: [String: Int]
    let axTimeoutCount: Int
    let overflowDetected: Bool
    let obscuredCount: Int
    let recoveredCount: Int
    let accessDenied: Bool
    var unresolvedOwnerCount: Int?

    func canConfirmLayout(isModern: Bool) -> Bool {
        !accessDenied && channel != .denied && (unresolvedOwnerCount ?? 0) == 0
            && (!isModern || channel == .menuBarAgent)
    }
}

final class MenuScanCollector: @unchecked Sendable {
    private let startTime = CFAbsoluteTimeGetCurrent()
    private let lock = OSAllocatedUnfairLock()
    private var channel: MenuScanChannel = .windowList
    private var candidateWindows = 0
    private var candidateApps = 0
    private var candidateItems = 0
    private var supportsPressDropped = 0
    private var regionDropped = 0
    private var axErrors: [String: Int] = [:]
    private var axTimeoutCount = 0
    private var accessDenied = false
    // 只在本轮扫描中使用，进程和应用标识不写入诊断。
    private var unresolved: [pid_t: String] = [:]

    var unresolvedOwners: [pid_t: String] { lock.withLock { unresolved } }

    func recordUnresolvedOwner(_ pid: pid_t, bundle: String) {
        lock.withLock { unresolved[pid] = bundle }
    }

    func setChannel(_ value: MenuScanChannel) {
        lock.withLock { channel = value }
    }

    func resetForFallback(channel next: MenuScanChannel = .applicationFallback) {
        lock.withLock {
            channel = next
            candidateWindows = 0
            candidateApps = 0
            candidateItems = 0
            supportsPressDropped = 0
            regionDropped = 0
            axErrors = [:]
            axTimeoutCount = 0
            unresolved.removeAll()
        }
    }

    func addCandidateWindows(_ count: Int) {
        lock.withLock { candidateWindows += count }
    }

    func addCandidateApps(_ count: Int) {
        lock.withLock { candidateApps += count }
    }

    func addCandidateItems(_ count: Int) {
        lock.withLock { candidateItems += count }
    }

    func addSupportsPressDropped(_ count: Int = 1) {
        lock.withLock { supportsPressDropped += count }
    }

    func addRegionDropped(_ count: Int = 1) {
        lock.withLock { regionDropped += count }
    }

    func recordAXError(_ error: AXError) {
        guard error != .success else { return }
        let key = DiagnosticRedactor.axErrorName(error)
        lock.withLock {
            axErrors[key, default: 0] += 1
            if error == .cannotComplete { axTimeoutCount += 1 }
        }
    }

    func markAccessDenied() {
        lock.withLock { accessDenied = true }
    }

    func finish(entries: [MenuEntry], now: Date = Date()) -> MenuScanStats {
        let elapsedMs = max(0, Int(((CFAbsoluteTimeGetCurrent() - startTime) * 1000).rounded()))
        return lock.withLock {
            MenuScanStats(
                timestamp: DiagnosticCenter.isoString(now),
                channel: channel,
                durationMs: elapsedMs,
                candidateWindows: candidateWindows,
                candidateApps: candidateApps,
                candidateItems: candidateItems,
                successCount: entries.count,
                supportsPressDropped: supportsPressDropped,
                regionDropped: regionDropped,
                axErrors: axErrors,
                axTimeoutCount: axTimeoutCount,
                overflowDetected: entries.contains(where: \.isOverflow),
                obscuredCount: entries.filter(\.obscured).count,
                recoveredCount: entries.filter(\.recovered).count,
                accessDenied: accessDenied,
                unresolvedOwnerCount: unresolved.count
            )
        }
    }
}

struct ScanDiagnosticsSnapshot: Codable, Equatable, Sendable {
    let generatedAt: String
    let folded: Bool
    let showingAll: Bool
    let presentation: String
    let cacheCount: Int
    let cacheHasCurrentPositions: Bool
    let cacheSections: [String: Int]
    let lastScan: MenuScanStats?
    let recentScans: [MenuScanStats]
}

struct DisplaySummary: Codable, Equatable, Sendable {
    let label: String
    let builtIn: Bool
    let width: Int
    let height: Int
    let visibleWidth: Int
    let visibleHeight: Int
    let originX: Int
    let originY: Int
    let topInset: Int
    let hasCutout: Bool
    let barHeight: Int
    let statusWidth: Int
    let revealMode: String
    let drawerMultiline: Bool
    let drawerCount: Int
    let drawerCompact: Bool
}

struct SettingsSummary: Codable, Equatable, Sendable {
    let foldAtLaunch: Bool
    let autoFoldDelay: Int
    let hover: Bool
    let hoverDelay: Int
    let leaveDelay: Int
    let pauseFullScreen: Bool
    let iconStyle: String
    let usesOriginals: Bool
    let showRecent: Bool
    let previewNew: Bool
    let shortcutFailedActions: [String]
}

struct MenuBarDiagnosticsSnapshot: Codable, Equatable, Sendable {
    let generatedAt: String
    let menuAccess: String
    let screenCaptureAccess: Bool
    let loginItemStatus: String
    let conflictManager: String?
    let hasNotchApp: Bool
    let organizerConfigured: Bool
    let organizerBusy: Bool
    let organizerItemCount: Int
    let organizerSyncState: String
    let organizerPendingCount: Int
    let organizerLastFailureReason: String?
    let stripAnchorDisplay: String?
    let stripMarkerDisplay: String?
    let stripMarkerWidth: Int?
    let stripAnchorX: Int?
    let stripMarkerX: Int?
    let stripTrappedCount: Int
    let stripSplit: Bool
    let liveReadingCount: Int
    let displays: [DisplaySummary]
    let settings: SettingsSummary

    init(
        generatedAt: String,
        menuAccess: String,
        screenCaptureAccess: Bool,
        loginItemStatus: String,
        conflictManager: String?,
        hasNotchApp: Bool,
        organizerConfigured: Bool,
        organizerBusy: Bool,
        organizerItemCount: Int,
        organizerSyncState: String,
        organizerPendingCount: Int,
        organizerLastFailureReason: String?,
        stripAnchorDisplay: String?,
        stripMarkerDisplay: String?,
        stripMarkerWidth: Int?,
        stripAnchorX: Int? = nil,
        stripMarkerX: Int? = nil,
        stripTrappedCount: Int = 0,
        stripSplit: Bool = false,
        liveReadingCount: Int,
        displays: [DisplaySummary],
        settings: SettingsSummary
    ) {
        self.generatedAt = generatedAt
        self.menuAccess = menuAccess
        self.screenCaptureAccess = screenCaptureAccess
        self.loginItemStatus = loginItemStatus
        self.conflictManager = conflictManager
        self.hasNotchApp = hasNotchApp
        self.organizerConfigured = organizerConfigured
        self.organizerBusy = organizerBusy
        self.organizerItemCount = organizerItemCount
        self.organizerSyncState = organizerSyncState
        self.organizerPendingCount = organizerPendingCount
        self.organizerLastFailureReason = organizerLastFailureReason
        self.stripAnchorDisplay = stripAnchorDisplay
        self.stripMarkerDisplay = stripMarkerDisplay
        self.stripMarkerWidth = stripMarkerWidth
        self.stripAnchorX = stripAnchorX
        self.stripMarkerX = stripMarkerX
        self.stripTrappedCount = stripTrappedCount
        self.stripSplit = stripSplit
        self.liveReadingCount = liveReadingCount
        self.displays = displays
        self.settings = settings
    }
}

struct MenuBarDiagnosticContributor: DiagnosticContributor, Sendable {
    typealias SnapshotPair = (state: MenuBarDiagnosticsSnapshot?, scan: ScanDiagnosticsSnapshot?)
    private let provider: @Sendable () -> SnapshotPair

    init(provider: @escaping @Sendable () -> SnapshotPair) {
        self.provider = provider
    }

    init(state: MenuBarDiagnosticsSnapshot, scan: ScanDiagnosticsSnapshot) {
        self.init(provider: { (state, scan) })
    }

    static func mainActor(
        _ provider: @escaping @Sendable @MainActor () -> SnapshotPair
    ) -> MenuBarDiagnosticContributor {
        let box = DiagnosticSnapshotBox()
        if Thread.isMainThread {
            box.publish(MainActor.assumeIsolated(provider))
        } else {
            Task { @MainActor in
                box.publish(provider())
            }
        }
        return MenuBarDiagnosticContributor {
            if Thread.isMainThread {
                let pair = MainActor.assumeIsolated(provider)
                box.publish(pair)
                return pair
            }
            if box.markRefreshScheduled() {
                Task { @MainActor in
                    box.publish(provider())
                }
            }
            return box.read()
        }
    }

    func diagnosticSections() -> [DiagnosticSection] {
        var sections: [DiagnosticSection] = []
        let (state, scan) = provider()

        if let state {
            sections.append(DiagnosticSection(
                id: "modabar-permissions",
                title: "Permissions & Environment",
                pairs: [
                    ("menuAccess", state.menuAccess),
                    ("screenCapture", String(state.screenCaptureAccess)),
                    ("loginItem", state.loginItemStatus),
                    ("conflictManager", state.conflictManager ?? "none"),
                    ("hasNotchApp", String(state.hasNotchApp)),
                ]
            ))

            let displayPairs: [(String, String)] = state.displays.isEmpty
                ? [("displays", "none")]
                : state.displays.map { display in
                    let drawerMode = display.drawerMultiline ? "grid(\(display.drawerCount))" : "single"
                    let drawerDensity = display.drawerCompact ? "compact" : "full"
                    return (
                        "display.\(display.label)",
                        "\(display.width)x\(display.height) (visible \(display.visibleWidth)x\(display.visibleHeight)), origin=(\(display.originX),\(display.originY)), cutout=\(display.hasCutout), barHeight=\(display.barHeight), statusWidth=\(display.statusWidth), mode=\(display.revealMode), drawer=\(drawerMode)/\(drawerDensity)"
                    )
                }
            sections.append(DiagnosticSection(
                id: "modabar-displays",
                title: "Menu Bar Displays",
                pairs: displayPairs
            ))

            let failedShortcuts = state.settings.shortcutFailedActions.isEmpty
                ? "none"
                : state.settings.shortcutFailedActions.joined(separator: ",")
            sections.append(DiagnosticSection(
                id: "modabar-settings",
                title: "Menu Bar Settings",
                pairs: [
                    ("foldAtLaunch", String(state.settings.foldAtLaunch)),
                    ("autoFoldDelay", "\(state.settings.autoFoldDelay)s"),
                    ("hover", String(state.settings.hover)),
                    ("hoverDelay", "\(state.settings.hoverDelay)ms"),
                    ("leaveDelay", "\(state.settings.leaveDelay)ms"),
                    ("pauseFullScreen", String(state.settings.pauseFullScreen)),
                    ("iconStyle", state.settings.iconStyle),
                    ("usesOriginals", String(state.settings.usesOriginals)),
                    ("showRecent", String(state.settings.showRecent)),
                    ("previewNew", String(state.settings.previewNew)),
                    ("organizerConfigured", String(state.organizerConfigured)),
                    ("organizerBusy", String(state.organizerBusy)),
                    ("organizerItemCount", String(state.organizerItemCount)),
                    ("organizerSyncState", state.organizerSyncState),
                    ("organizerPendingCount", String(state.organizerPendingCount)),
                    ("organizerLastFailure", state.organizerLastFailureReason ?? "none"),
                    ("stripAnchorDisplay", state.stripAnchorDisplay ?? "none"),
                    ("stripMarkerDisplay", state.stripMarkerDisplay ?? "none"),
                    ("stripMarkerWidth", state.stripMarkerWidth.map(String.init) ?? "none"),
                    ("stripAnchorX", state.stripAnchorX.map(String.init) ?? "none"),
                    ("stripMarkerX", state.stripMarkerX.map(String.init) ?? "none"),
                    ("stripTrappedCount", String(state.stripTrappedCount)),
                    ("stripSplit", String(state.stripSplit)),
                    ("liveReadingCount", String(state.liveReadingCount)),
                    ("failedShortcuts", failedShortcuts),
                ]
            ))
        }

        if let scan {
            let sectionCounts = scan.cacheSections
                .sorted { $0.key < $1.key }
                .map { "\($0.key)=\($0.value)" }
                .joined(separator: ", ")
            var scanPairs: [(String, String)] = [
                ("presentation", scan.presentation),
                ("folded", String(scan.folded)),
                ("showingAll", String(scan.showingAll)),
                ("cacheCount", String(scan.cacheCount)),
                ("cacheHasCurrentPositions", String(scan.cacheHasCurrentPositions)),
                ("cacheSections", sectionCounts),
            ]
            if let last = scan.lastScan {
                scanPairs.append((
                    "lastScan",
                    "channel=\(last.channel.rawValue), duration=\(last.durationMs)ms, candidates=\(last.candidateItems), success=\(last.successCount), regionDropped=\(last.regionDropped), supportsPressDropped=\(last.supportsPressDropped), axTimeouts=\(last.axTimeoutCount), accessDenied=\(last.accessDenied)"
                ))
            }
            sections.append(DiagnosticSection(
                id: "modabar-scan",
                title: "Menu Scan & Cache",
                pairs: scanPairs
            ))
        }

        return sections
    }

    func diagnosticAttachments() -> [DiagnosticAttachment] {
        var attachments: [DiagnosticAttachment] = []
        let (state, scan) = provider()
        if let state,
           let attachment = try? DiagnosticAttachment.json(fileName: "menubar-state.json", value: state) {
            attachments.append(attachment)
        }
        if let scan,
           let attachment = try? DiagnosticAttachment.json(fileName: "scan-diagnostics.json", value: scan) {
            attachments.append(attachment)
        }
        return attachments
    }
}

/// 诊断快照盒：主线程写入，任意线程无阻塞读取，避免 `DispatchQueue.main.sync`。
final class DiagnosticSnapshotBox: @unchecked Sendable {
    private let lock = NSLock()
    private var pair: MenuBarDiagnosticContributor.SnapshotPair = (nil, nil)
    private var refreshScheduled = false

    func publish(_ pair: MenuBarDiagnosticContributor.SnapshotPair) {
        lock.lock()
        self.pair = pair
        refreshScheduled = false
        lock.unlock()
    }

    func read() -> MenuBarDiagnosticContributor.SnapshotPair {
        lock.lock()
        defer { lock.unlock() }
        return pair
    }

    func markRefreshScheduled() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if refreshScheduled { return false }
        refreshScheduled = true
        return true
    }
}

final class DiagnosticsCenter: @unchecked Sendable {
    static let shared = DiagnosticsCenter()
    static let feedbackURL = URL(string: "https://github.com/ModaInnovation/modabar/issues/new")!
    static let feedbackConfig = FeedbackConfig(
        appName: "modaBar",
        issueURL: feedbackURL,
        supportEmail: FeedbackConfig.defaultSupportEmail
    )

    let center: DiagnosticCenter
    private let lock = OSAllocatedUnfairLock()
    private var recentScans: [MenuScanStats] = []
    private var contributor: (any DiagnosticContributor)?
    private let maxRecentScans = 10

    init(
        center: DiagnosticCenter = DiagnosticCenter(
            appName: "modaBar",
            subsystem: "com.modainnovation.modabar"
        )
    ) {
        self.center = center
    }

    func register(contributor: (any DiagnosticContributor)?) {
        lock.withLock { self.contributor = contributor }
    }

    func diagnosticSections() -> [DiagnosticSection] {
        let active = lock.withLock { contributor }
        return active?.diagnosticSections() ?? []
    }

    func diagnosticAttachments() -> [DiagnosticAttachment] {
        let active = lock.withLock { contributor }
        return active?.diagnosticAttachments() ?? []
    }

    func log(
        level: DiagnosticLevel = .info,
        category: String,
        event: String,
        fields: [String: String] = [:],
        now: Date = Date()
    ) {
        center.record(level: level, category: category, event: event, fields: fields, now: now)
    }

    func recordError(
        _ error: Error,
        category: String,
        event: String,
        level: DiagnosticLevel = .error,
        fields: [String: String] = [:],
        now: Date = Date()
    ) {
        center.recordError(error, category: category, event: event, level: level, fields: fields, now: now)
    }

    func recordScan(_ stats: MenuScanStats, source: String) {
        lock.withLock {
            recentScans.append(stats)
            if recentScans.count > maxRecentScans {
                recentScans.removeFirst(recentScans.count - maxRecentScans)
            }
        }
        var fields: [String: String] = [
            "source": source,
            "channel": stats.channel.rawValue,
            "durationMs": String(stats.durationMs),
            "candidateWindows": String(stats.candidateWindows),
            "candidateApps": String(stats.candidateApps),
            "candidateItems": String(stats.candidateItems),
            "successCount": String(stats.successCount),
            "supportsPressDropped": String(stats.supportsPressDropped),
            "regionDropped": String(stats.regionDropped),
            "axTimeoutCount": String(stats.axTimeoutCount),
            "overflow": String(stats.overflowDetected),
            "accessDenied": String(stats.accessDenied),
        ]
        if !stats.axErrors.isEmpty {
            let summary = stats.axErrors.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: ",")
            fields["axErrors"] = summary
        }
        let level: DiagnosticLevel = stats.accessDenied ? .warning : .info
        center.record(level: level, category: "scan", event: "menu_scan", fields: fields)
    }

    func recordOrganizerSnapshotFailed(
        reason: String,
        source: String,
        anchorScreenIdx: Int,
        markerScreenIdx: Int,
        anchorWidth: Int,
        markerWidth: Int,
        folded: Bool,
        showingAll: Bool,
        displayCount: Int,
        now: Date = Date()
    ) {
        log(
            level: .warning,
            category: "organizer",
            event: "snapshot_failed",
            fields: [
                "reason": reason,
                "source": source,
                "anchorScreenIdx": String(anchorScreenIdx),
                "markerScreenIdx": String(markerScreenIdx),
                "anchorWidth": String(anchorWidth),
                "markerWidth": String(markerWidth),
                "folded": String(folded),
                "showingAll": String(showingAll),
                "displayCount": String(displayCount),
            ],
            now: now
        )
    }

    func recentScanHistory() -> [MenuScanStats] {
        lock.withLock { recentScans }
    }
}
