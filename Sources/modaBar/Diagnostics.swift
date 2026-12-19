import AppKit
import Foundation
import UniformTypeIdentifiers
import os

enum DiagnosticRedaction {
    private static let sensitiveTokens: Set<String> = [
        "query", "input", "title", "description", "name",
        "clipboard", "pasteboard", "path", "username", "user",
        "uuid", "serial", "ip", "mac", "ssid",
        "token", "secret", "password", "credential", "cookie",
        "email", "phone", "host", "hostname",
    ]

    static func isSensitiveKey(_ key: String) -> Bool {
        let tokens = keyTokens(key)
        guard !tokens.isEmpty else { return true }
        for token in tokens {
            if sensitiveTokens.contains(token) { return true }
        }
        let collapsed = tokens.joined()
        for suffix in sensitiveTokens where suffix.count >= 4 {
            if collapsed.hasSuffix(suffix) { return true }
        }
        return false
    }

    private static func keyTokens(_ key: String) -> [String] {
        var tokens: [String] = []
        var current = ""
        let scalars = Array(key.unicodeScalars)
        for index in scalars.indices {
            let scalar = scalars[index]
            if !CharacterSet.alphanumerics.contains(scalar) {
                if !current.isEmpty {
                    tokens.append(current.lowercased())
                    current = ""
                }
                continue
            }
            let isUpper = CharacterSet.uppercaseLetters.contains(scalar)
            let prevIsLower = index > 0 && CharacterSet.lowercaseLetters.contains(scalars[index - 1])
            let nextIsLower = index + 1 < scalars.count && CharacterSet.lowercaseLetters.contains(scalars[index + 1])
            if isUpper && !current.isEmpty && (prevIsLower || (nextIsLower && current.count > 1)) {
                tokens.append(current.lowercased())
                current = ""
            }
            current.unicodeScalars.append(scalar)
        }
        if !current.isEmpty { tokens.append(current.lowercased()) }
        return tokens
    }

    static func sanitizePath(_ text: String, home: String = NSHomeDirectory()) -> String {
        var result = text
        if !home.isEmpty {
            result = result.replacingOccurrences(of: home, with: "~")
        }
        // Match /Users/<name>/... including spaces in username before the next slash.
        result = result.replacingOccurrences(
            of: #"/Users/[^/\r\n"':,)]+(?=/)"#,
            with: "~",
            options: .regularExpression
        )
        // Match bare /Users/<name> without a trailing slash.
        result = result.replacingOccurrences(
            of: #"/Users/[^/\s"':,)]+"#,
            with: "~",
            options: .regularExpression
        )
        return result
    }

    static func sanitizeValue(_ value: String, maxLength: Int = 160, home: String = NSHomeDirectory()) -> String {
        let collapsed = sanitizePath(value, home: home)
            .replacingOccurrences(of: #"[\r\n\t]+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard collapsed.count > maxLength else { return collapsed }
        return String(collapsed.prefix(maxLength)) + "…"
    }

    static func sanitizeFields(_ fields: [String: String], home: String = NSHomeDirectory()) -> [String: String] {
        var clean: [String: String] = [:]
        for (key, value) in fields {
            guard !isSensitiveKey(key) else { continue }
            clean[key] = sanitizeValue(value, home: home)
        }
        return clean
    }

    static func sanitizeLogText(_ text: String, home: String = NSHomeDirectory()) -> String {
        guard !text.isEmpty else { return "" }
        let decoder = JSONDecoder()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        let sanitized: [String] = lines.compactMap { rawLine in
            let line = String(rawLine)
            if line.isEmpty { return "" }
            if let data = line.data(using: .utf8),
               let entry = try? decoder.decode(DiagnosticLogEntry.self, from: data) {
                let clean = DiagnosticLogEntry(
                    timestamp: entry.timestamp,
                    level: entry.level,
                    category: sanitizeValue(entry.category, maxLength: 40, home: home),
                    event: sanitizeValue(entry.event, maxLength: 64, home: home),
                    fields: sanitizeFields(entry.fields, home: home)
                )
                if let reencoded = try? encoder.encode(clean),
                   let str = String(data: reencoded, encoding: .utf8) {
                    return str
                }
            }
            if let data = line.data(using: .utf8),
               let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                var cleanObject: [String: Any] = [:]
                for (key, value) in object {
                    guard !isSensitiveKey(key) else { continue }
                    if key == "fields", let dict = value as? [String: Any] {
                        var cleanFields: [String: String] = [:]
                        for (fk, fv) in dict where !isSensitiveKey(fk) {
                            cleanFields[fk] = sanitizeValue(String(describing: fv), home: home)
                        }
                        cleanObject[key] = cleanFields
                    } else if let str = value as? String {
                        cleanObject[key] = sanitizeValue(str, home: home)
                    } else if value is NSNumber || value is Bool {
                        cleanObject[key] = value
                    }
                }
                if let reencoded = try? JSONSerialization.data(withJSONObject: cleanObject, options: [.sortedKeys, .withoutEscapingSlashes]),
                   let str = String(data: reencoded, encoding: .utf8) {
                    return str
                }
            }
            return sanitizeValue(line, maxLength: 512, home: home)
        }
        return sanitized.joined(separator: "\n")
    }

    static func errorFields(_ error: Error, home: String = NSHomeDirectory()) -> [String: String] {
        let nsError = error as NSError
        return [
            "errorDomain": sanitizeValue(nsError.domain, maxLength: 64, home: home),
            "errorCode": String(nsError.code),
        ]
    }

    static func displayLabel(builtIn: Bool, externalIndex: Int) -> String {
        builtIn ? "builtin" : "external-\(externalIndex)"
    }

    static func isInApplications(_ bundleURL: URL = Bundle.main.bundleURL) -> Bool {
        let path = bundleURL.standardizedFileURL.path
        let userApps = NSHomeDirectory() + "/Applications/"
        return path.hasPrefix("/Applications/") || path.hasPrefix(userApps)
    }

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

enum DiagnosticLevel: String, Codable {
    case info, warning, error
}

struct DiagnosticLogEntry: Codable, Equatable {
    let timestamp: String
    let level: DiagnosticLevel
    let category: String
    let event: String
    let fields: [String: String]
}

final class DiagnosticLog: @unchecked Sendable {
    static let defaultMaxFileBytes = 512 * 1024
    static let defaultMaxBackups = 2
    static let defaultLogFileName = "modabar.log"

    private let directoryURL: URL
    private let fileName: String
    private let maxFileBytes: Int
    private let maxBackups: Int
    private let homeDirectory: String
    private let lock = OSAllocatedUnfairLock()
    private let osLogger: Logger

    var activeFileURL: URL { directoryURL.appendingPathComponent(fileName) }

    init(
        directoryURL: URL = DiagnosticLog.defaultDirectory(),
        fileName: String = DiagnosticLog.defaultLogFileName,
        maxFileBytes: Int = DiagnosticLog.defaultMaxFileBytes,
        maxBackups: Int = DiagnosticLog.defaultMaxBackups,
        homeDirectory: String = NSHomeDirectory(),
        subsystem: String = "com.modainnovation.modabar"
    ) {
        self.directoryURL = directoryURL
        self.fileName = fileName
        self.maxFileBytes = max(1024, maxFileBytes)
        self.maxBackups = max(0, maxBackups)
        self.homeDirectory = homeDirectory
        self.osLogger = Logger(subsystem: subsystem, category: "diagnostics")
    }

    static func defaultDirectory() -> URL {
        let library = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library", isDirectory: true)
        return library.appendingPathComponent("Logs/modaBar", isDirectory: true)
    }

    func record(
        level: DiagnosticLevel = .info,
        category: String,
        event: String,
        fields: [String: String] = [:],
        now: Date = Date()
    ) {
        let cleanCategory = DiagnosticRedaction.sanitizeValue(category, maxLength: 40, home: homeDirectory)
        let cleanEvent = DiagnosticRedaction.sanitizeValue(event, maxLength: 64, home: homeDirectory)
        let cleanFields = DiagnosticRedaction.sanitizeFields(fields, home: homeDirectory)
        let entry = DiagnosticLogEntry(
            timestamp: Self.isoString(now),
            level: level,
            category: cleanCategory,
            event: cleanEvent,
            fields: cleanFields
        )

        switch level {
        case .info:
            osLogger.info("[\(cleanCategory, privacy: .public)] \(cleanEvent, privacy: .public)")
        case .warning:
            osLogger.warning("[\(cleanCategory, privacy: .public)] \(cleanEvent, privacy: .public)")
        case .error:
            osLogger.error("[\(cleanCategory, privacy: .public)] \(cleanEvent, privacy: .public)")
        }

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        guard let encoded = try? encoder.encode(entry) else { return }
        let line = encoded + Data([0x0A])

        lock.withLock {
            appendLocked(line)
        }
    }

    func recentLogs(maxBytes: Int = 512 * 1024) -> String {
        lock.withLock {
            var chunks: [Data] = []
            for index in stride(from: maxBackups, through: 1, by: -1) {
                let url = backupURL(index)
                if let data = try? Data(contentsOf: url), !data.isEmpty {
                    chunks.append(data)
                }
            }
            if let current = try? Data(contentsOf: activeFileURL), !current.isEmpty {
                chunks.append(current)
            }
            let combined = chunks.reduce(into: Data()) { $0.append($1) }
            guard combined.count > maxBytes else {
                return String(decoding: combined, as: UTF8.self)
            }
            let tail = combined.suffix(maxBytes)
            // Align to next newline so the first line is valid JSONL.
            if let newline = tail.firstIndex(of: 0x0A) {
                let next = tail.index(after: newline)
                return String(decoding: tail[next...], as: UTF8.self)
            }
            return String(decoding: tail, as: UTF8.self)
        }
    }

    func totalDiskBytes() -> Int {
        lock.withLock {
            var total = fileSize(activeFileURL)
            for index in 1...max(1, maxBackups) where index <= maxBackups {
                total += fileSize(backupURL(index))
            }
            return total
        }
    }

    private func backupURL(_ index: Int) -> URL {
        directoryURL.appendingPathComponent("\(fileName).\(index)")
    }

    private func fileSize(_ url: URL) -> Int {
        (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0
    }

    private func appendLocked(_ data: Data) {
        let fm = FileManager.default
        try? fm.createDirectory(at: directoryURL, withIntermediateDirectories: true)
        let currentSize = fileSize(activeFileURL)
        if currentSize > 0 && currentSize + data.count > maxFileBytes {
            rotateLocked()
        }
        if !fm.fileExists(atPath: activeFileURL.path) {
            fm.createFile(atPath: activeFileURL.path, contents: nil, attributes: [.posixPermissions: 0o600])
        }
        guard let handle = try? FileHandle(forWritingTo: activeFileURL) else { return }
        defer { try? handle.close() }
        do {
            try handle.seekToEnd()
            try handle.write(contentsOf: data)
        } catch {
            // Best-effort local logging; never crash the app.
        }
    }

    private func rotateLocked() {
        let fm = FileManager.default
        if maxBackups == 0 {
            try? fm.removeItem(at: activeFileURL)
            return
        }
        let oldest = backupURL(maxBackups)
        if fm.fileExists(atPath: oldest.path) {
            try? fm.removeItem(at: oldest)
        }
        if maxBackups > 1 {
            for index in stride(from: maxBackups - 1, through: 1, by: -1) {
                let source = backupURL(index)
                let destination = backupURL(index + 1)
                if fm.fileExists(atPath: source.path) {
                    try? fm.moveItem(at: source, to: destination)
                }
            }
        }
        if fm.fileExists(atPath: activeFileURL.path) {
            try? fm.moveItem(at: activeFileURL, to: backupURL(1))
        }
    }

    static func isoString(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.string(from: date)
    }
}

enum MenuScanChannel: String, Codable, Equatable {
    case menuBarAgent
    case applicationFallback
    case windowList
    case denied
}

struct MenuScanStats: Codable, Equatable {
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
        let key = DiagnosticRedaction.axErrorName(error)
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
                timestamp: DiagnosticLog.isoString(now),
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
                accessDenied: accessDenied
            )
        }
    }
}

struct ScanDiagnosticsSnapshot: Codable, Equatable {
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

struct DisplaySummary: Codable, Equatable {
    let label: String
    let builtIn: Bool
    let width: Int
    let height: Int
    let visibleWidth: Int
    let visibleHeight: Int
    let topInset: Int
    let hasCutout: Bool
    let barHeight: Int
    let statusWidth: Int
    let revealMode: String
    let drawerMultiline: Bool
    let drawerCount: Int
    let drawerCompact: Bool
}

struct SettingsSummary: Codable, Equatable {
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

struct EnvironmentSummary: Codable, Equatable {
    let generatedAt: String
    let appVersion: String
    let appBuild: String
    let architecture: String
    let inApplications: Bool
    let osVersion: String
    let appLanguagePreference: String
    let resolvedLanguage: String
    let menuAccess: String
    let screenCaptureAccess: Bool
    let loginItemStatus: String
    let conflictManager: String?
    let hasNotchApp: Bool
    let displays: [DisplaySummary]
    let settings: SettingsSummary

    func markdownSummary(scan: ScanDiagnosticsSnapshot? = nil) -> String {
        var lines: [String] = [
            "### modaBar Environment Summary",
            "- App: \(appVersion) (build \(appBuild), \(architecture), inApplications=\(inApplications))",
            "- macOS: \(osVersion)",
            "- Language: preference=\(appLanguagePreference), resolved=\(resolvedLanguage)",
            "- Permissions: menuAccess=\(menuAccess), screenCapture=\(screenCaptureAccess), loginItem=\(loginItemStatus)",
            "- Environment: conflictManager=\(conflictManager ?? "none"), hasNotchApp=\(hasNotchApp)",
            "- Displays (\(displays.count)):",
        ]
        for display in displays {
            lines.append(
                "  - \(display.label): \(display.width)x\(display.height) (visible \(display.visibleWidth)x\(display.visibleHeight)), cutout=\(display.hasCutout), barHeight=\(display.barHeight), mode=\(display.revealMode)"
            )
        }
        lines.append(
            "- Settings: foldAtLaunch=\(settings.foldAtLaunch), autoFoldDelay=\(settings.autoFoldDelay)s, hover=\(settings.hover), iconStyle=\(settings.iconStyle), failedShortcuts=\(settings.shortcutFailedActions.isEmpty ? "none" : settings.shortcutFailedActions.joined(separator: ","))"
        )
        if let scan {
            lines.append(
                "- Menu Cache: presentation=\(scan.presentation), folded=\(scan.folded), showingAll=\(scan.showingAll), cacheCount=\(scan.cacheCount)"
            )
            if let last = scan.lastScan {
                lines.append(
                    "- Last Scan: channel=\(last.channel.rawValue), duration=\(last.durationMs)ms, candidates=\(last.candidateItems), success=\(last.successCount), regionDropped=\(last.regionDropped), supportsPressDropped=\(last.supportsPressDropped), axTimeouts=\(last.axTimeoutCount), accessDenied=\(last.accessDenied)"
                )
            }
        }
        return lines.joined(separator: "\n")
    }
}

final class DiagnosticsCenter: @unchecked Sendable {
    static let shared = DiagnosticsCenter()
    static let feedbackURL = URL(string: "https://github.com/ModaInnovation/modabar/issues/new")!

    let log: DiagnosticLog
    private let lock = OSAllocatedUnfairLock()
    private var recentScans: [MenuScanStats] = []
    private let maxRecentScans = 10

    init(log: DiagnosticLog = DiagnosticLog()) {
        self.log = log
    }

    func log(
        level: DiagnosticLevel = .info,
        category: String,
        event: String,
        fields: [String: String] = [:]
    ) {
        log.record(level: level, category: category, event: event, fields: fields)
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
        log.record(level: level, category: "scan", event: "menu_scan", fields: fields)
    }

    func recentScanHistory() -> [MenuScanStats] {
        lock.withLock { recentScans }
    }
}

enum DiagnosticsExporterError: LocalizedError {
    case compressionFailed(Int32)

    var errorDescription: String? {
        switch self {
        case .compressionFailed(let status):
            return tr("诊断包压缩失败（错误码 %ld）。", Int(status))
        }
    }
}

enum DiagnosticsExporter {
    static func defaultArchiveName(now: Date = Date()) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone.current
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        return "modaBar-diagnostics-\(formatter.string(from: now)).zip"
    }

    static func exportArchive(
        summary: EnvironmentSummary,
        scan: ScanDiagnosticsSnapshot,
        logText: String,
        to destinationURL: URL,
        compressorPath: String = "/usr/bin/ditto",
        homeDirectory: String = NSHomeDirectory()
    ) throws {
        let fm = FileManager.default
        let staging = fm.temporaryDirectory.appendingPathComponent("modaBar-diag-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: staging, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: staging) }

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]

        let summaryData = try encoder.encode(summary)
        try summaryData.write(to: staging.appendingPathComponent("summary.json"), options: .atomic)

        let scanData = try encoder.encode(scan)
        try scanData.write(to: staging.appendingPathComponent("scan-diagnostics.json"), options: .atomic)

        let cleanLog = DiagnosticRedaction.sanitizeLogText(logText, home: homeDirectory)
        try Data(cleanLog.utf8).write(to: staging.appendingPathComponent("runtime.log"), options: .atomic)

        let parentDir = destinationURL.deletingLastPathComponent()
        let tempZipDir = fm.isWritableFile(atPath: parentDir.path) ? parentDir : fm.temporaryDirectory
        let tempZip = tempZipDir.appendingPathComponent(".modaBar-diag-\(UUID().uuidString).zip")
        defer { try? fm.removeItem(at: tempZip) }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: compressorPath)
        process.arguments = ["-c", "-k", "--norsrc", staging.path, tempZip.path]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw DiagnosticsExporterError.compressionFailed(process.terminationStatus)
        }

        if fm.fileExists(atPath: destinationURL.path) {
            _ = try fm.replaceItemAt(destinationURL, withItemAt: tempZip, backupItemName: nil, options: [])
        } else {
            do {
                try fm.moveItem(at: tempZip, to: destinationURL)
            } catch {
                try fm.copyItem(at: tempZip, to: destinationURL)
            }
        }
    }

    @MainActor
    static func presentSavePanel(
        summary: EnvironmentSummary,
        scan: ScanDiagnosticsSnapshot,
        logText: String,
        window: NSWindow? = nil
    ) -> Result<URL?, Error> {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.zip]
        panel.nameFieldStringValue = defaultArchiveName()
        panel.canCreateDirectories = true
        panel.isExtensionHidden = false
        panel.title = tr("导出诊断报告")
        let response = panel.runModal()
        guard response == .OK, let url = panel.url else { return .success(nil) }
        do {
            try exportArchive(summary: summary, scan: scan, logText: logText, to: url)
            NSWorkspace.shared.activateFileViewerSelecting([url])
            return .success(url)
        } catch {
            return .failure(error)
        }
    }
}
