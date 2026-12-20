import AppKit
import Foundation
import ModaUpdate
import Testing
@testable import modaBar

struct DiagnosticsTests {
    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("modaBar-diag-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func sampleSummary() -> EnvironmentSummary {
        EnvironmentSummary(
            generatedAt: "2026-12-19T07:00:00Z",
            appVersion: "0.6.3",
            appBuild: "11",
            architecture: "arm64",
            inApplications: true,
            osVersion: "Version 15.4",
            appLanguagePreference: "system",
            resolvedLanguage: "zh-Hans",
            menuAccess: "full",
            screenCaptureAccess: false,
            loginItemStatus: "enabled",
            conflictManager: nil,
            hasNotchApp: false,
            displays: [
                DisplaySummary(
                    label: DiagnosticRedaction.displayLabel(builtIn: true, externalIndex: 0),
                    builtIn: true,
                    width: 1512,
                    height: 982,
                    visibleWidth: 1512,
                    visibleHeight: 945,
                    topInset: 37,
                    hasCutout: true,
                    barHeight: 37,
                    statusWidth: 660,
                    revealMode: "automatic",
                    drawerMultiline: false,
                    drawerCount: 5,
                    drawerCompact: false
                ),
            ],
            settings: SettingsSummary(
                foldAtLaunch: true,
                autoFoldDelay: 15,
                hover: false,
                hoverDelay: 250,
                leaveDelay: 400,
                pauseFullScreen: true,
                iconStyle: "application",
                usesOriginals: false,
                showRecent: false,
                previewNew: false,
                shortcutFailedActions: []
            )
        )
    }

    private func sampleScan(durationMs: Int = 28) -> ScanDiagnosticsSnapshot {
        ScanDiagnosticsSnapshot(
            generatedAt: "2026-12-19T07:00:00Z",
            folded: true,
            showingAll: false,
            presentation: "folded",
            cacheCount: 5,
            cacheHasCurrentPositions: true,
            cacheSections: ["visible": 2, "drawer": 3, "hidden": 0, "obscured": 0, "overflow": 0],
            lastScan: MenuScanStats(
                timestamp: "2026-12-19T07:00:00Z",
                channel: .windowList,
                durationMs: durationMs,
                candidateWindows: 12,
                candidateApps: 6,
                candidateItems: 8,
                successCount: 5,
                supportsPressDropped: 1,
                regionDropped: 2,
                axErrors: ["cannotCompleteOrTimeout": 1],
                axTimeoutCount: 1,
                overflowDetected: false,
                obscuredCount: 0,
                recoveredCount: 0,
                accessDenied: false
            ),
            recentScans: []
        )
    }

    @Test func redactionStripsSpacedUserPathsAndStemSuffixKeys() {
        let home = "/Users/Jane Doe"
        #expect(DiagnosticRedaction.sanitizePath("/Users/Jane Doe/Library/Logs/modaBar", home: home) == "~/Library/Logs/modaBar")
        #expect(DiagnosticRedaction.sanitizePath("failed at /Users/John Smith/Desktop/secret.txt", home: home) == "failed at ~/Desktop/secret.txt")
        #expect(
            DiagnosticRedaction.sanitizePath("a=/Users/Jane Doe/a.txt b=/Users/Bob Ross/b.txt c=/Users/charlie", home: home)
                == "a=~/a.txt b=~/b.txt c=~"
        )

        let allowedKeys = [
            "channel", "durationMs", "candidateWindows", "candidateApps", "candidateItems",
            "successCount", "supportsPressDropped", "regionDropped", "axTimeoutCount",
            "axErrors", "overflow", "accessDenied", "errorDomain", "errorCode",
            "source", "mode", "access", "displays", "hasConflict", "inApplications",
            "manager", "from", "to", "wasFolded", "guideOnly", "showingGuide",
            "cacheCount", "usedCache", "folded", "action", "reservedBySystem", "status",
        ]
        for key in allowedKeys {
            #expect(!DiagnosticRedaction.isSensitiveKey(key), "Expected allowed key: \(key)")
        }

        let sensitiveFields: [String: String] = [
            "channel": "menuBarAgent",
            "durationMs": "42",
            "query": "WeChat secret",
            "userQuery": "Slack",
            "search_query": "Mail",
            "axTitle": "Unread message from Boss",
            "axTitleText": "Meeting",
            "axDescription": "VPN: corp-internal",
            "menuItemName": "PrivateApp",
            "menu_item_name": "PrivateApp2",
            "window-title": "Confidential Doc",
            "clipboardText": "password123",
            "targetPath": "/Users/Jane Doe/Documents/a",
            "file_path": "/Users/Jane Doe/Documents/b",
            "deviceUUID": "1234-5678",
            "hardwareSerial": "C02XYZ",
            "clientIP": "10.0.0.1",
            "macAddress": "aa:bb:cc:dd:ee:ff",
            "wifiSSID": "CorpWiFi",
            "authToken": "tok_123",
            "userEmail": "jane@example.com",
            "note": "path /Users/Jane Doe/Documents/test",
        ]

        let fields = DiagnosticRedaction.sanitizeFields(sensitiveFields, home: home)
        #expect(fields["channel"] == "menuBarAgent")
        #expect(fields["durationMs"] == "42")
        #expect(fields["note"] == "path ~/Documents/test")
        #expect(fields.count == 3)
    }

    @Test func errorFieldsOnlyIncludeSanitizedDomainAndCode() {
        let error = NSError(
            domain: "/Users/Jane Doe/custom.domain",
            code: -25204,
            userInfo: [NSLocalizedDescriptionKey: "Sensitive clipboard secret at /Users/Jane Doe/file.txt"]
        )
        let fields = DiagnosticRedaction.errorFields(error, home: "/Users/Jane Doe")
        #expect(fields["errorDomain"] == "~/custom.domain")
        #expect(fields["errorCode"] == "-25204")
        #expect(fields.count == 2)
    }

    @Test func rollingLogRotatesCapsTotalSizeAndTruncatesOnNewline() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let log = DiagnosticLog(
            directoryURL: dir,
            maxFileBytes: 1024,
            maxBackups: 2,
            homeDirectory: "/Users/Jane Doe"
        )

        for i in 0..<40 {
            log.record(
                level: .info,
                category: "scan",
                event: "menu_scan",
                fields: [
                    "seq": String(i),
                    "userQuery": "SHOULD_NOT_APPEAR_\(i)",
                    "axTitle": "PRIVATE_TITLE_\(i)",
                    "detail": String(repeating: "x", count: 80),
                ]
            )
        }

        let fm = FileManager.default
        #expect(fm.fileExists(atPath: dir.appendingPathComponent("modabar.log").path))
        #expect(fm.fileExists(atPath: dir.appendingPathComponent("modabar.log.1").path))
        #expect(fm.fileExists(atPath: dir.appendingPathComponent("modabar.log.2").path))
        #expect(!fm.fileExists(atPath: dir.appendingPathComponent("modabar.log.3").path))
        #expect(log.totalDiskBytes() <= 1024 * 3 + 512)

        let truncated = log.recentLogs(maxBytes: 450)
        #expect(truncated.utf8.count <= 450)
        #expect(!truncated.contains("SHOULD_NOT_APPEAR"))
        #expect(!truncated.contains("PRIVATE_TITLE"))
        let lines = truncated.split(separator: "\n")
        #expect(!lines.isEmpty)
        var seqs: [Int] = []
        for line in lines {
            let entry = try JSONDecoder().decode(DiagnosticLogEntry.self, from: Data(line.utf8))
            #expect(entry.category == "scan")
            #expect(entry.fields["userQuery"] == nil)
            if let seq = entry.fields["seq"].flatMap(Int.init) { seqs.append(seq) }
        }
        #expect(seqs.last == 39)
    }

    @Test func diagnosticsCenterCapsRecentScanHistory() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let center = DiagnosticsCenter(log: DiagnosticLog(directoryURL: dir))
        for i in 0..<15 {
            let stats = MenuScanStats(
                timestamp: "2026-12-19T07:00:\(String(format: "%02d", i))Z",
                channel: .windowList,
                durationMs: i,
                candidateWindows: i,
                candidateApps: 1,
                candidateItems: 1,
                successCount: 1,
                supportsPressDropped: 0,
                regionDropped: 0,
                axErrors: [:],
                axTimeoutCount: 0,
                overflowDetected: false,
                obscuredCount: 0,
                recoveredCount: 0,
                accessDenied: false
            )
            center.recordScan(stats, source: "test")
        }
        let history = center.recentScanHistory()
        #expect(history.count == 10)
        #expect(history.first?.durationMs == 5)
        #expect(history.last?.durationMs == 14)
    }

    @Test func exportArchiveRedactsLegacyLogsOverwritesSafelyAndCleansTempFiles() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let rawLegacyLog = [
            #"{"category":"search","event":"panel_shown","fields":{"cacheCount":"5","futureUserName":"Alice","search_query":"SECRET_QUERY","note":"at /Users/Jane Doe/Desktop/a.txt"},"level":"info","timestamp":"2026-12-19T07:00:00Z"}"#,
            #"{"category":"future","event":"extra","secretToken":"tok_xyz","fields":{"targetPath":"/Users/Jane Doe/b.txt","ok":"1"}}"#,
            "plain legacy line at /Users/Jane Doe/Library/Logs/modaBar/old.log",
        ].joined(separator: "\n")

        let zipURL = dir.appendingPathComponent("export.zip")
        try Data("OLD_EXISTING_ARCHIVE".utf8).write(to: zipURL)

        // Overwrite existing file cleanly.
        try DiagnosticsExporter.exportArchive(
            summary: sampleSummary(),
            scan: sampleScan(),
            logText: rawLegacyLog,
            to: zipURL,
            homeDirectory: "/Users/Jane Doe"
        )
        #expect(FileManager.default.fileExists(atPath: zipURL.path))

        // No temporary hidden zip files should remain in destination directory.
        let siblings = try FileManager.default.contentsOfDirectory(atPath: dir.path)
        #expect(siblings.filter { $0.hasPrefix(".modaBar-diag-") }.isEmpty)

        let extracted = dir.appendingPathComponent("extracted", isDirectory: true)
        try FileManager.default.createDirectory(at: extracted, withIntermediateDirectories: true)
        let unzip = Process()
        unzip.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        unzip.arguments = ["-x", "-k", zipURL.path, extracted.path]
        try unzip.run()
        unzip.waitUntilExit()
        #expect(unzip.terminationStatus == 0)

        let summaryURL = extracted.appendingPathComponent("summary.json")
        let scanURL = extracted.appendingPathComponent("scan-diagnostics.json")
        let logURL = extracted.appendingPathComponent("runtime.log")
        #expect(FileManager.default.fileExists(atPath: summaryURL.path))
        #expect(FileManager.default.fileExists(atPath: scanURL.path))
        #expect(FileManager.default.fileExists(atPath: logURL.path))

        let decodedSummary = try JSONDecoder().decode(EnvironmentSummary.self, from: Data(contentsOf: summaryURL))
        let decodedScan = try JSONDecoder().decode(ScanDiagnosticsSnapshot.self, from: Data(contentsOf: scanURL))
        let exportedLog = try String(contentsOf: logURL, encoding: .utf8)

        #expect(decodedSummary == sampleSummary())
        #expect(decodedScan == sampleScan())
        #expect(exportedLog.contains("panel_shown"))
        #expect(exportedLog.contains("~/Desktop/a.txt"))
        #expect(exportedLog.contains("~/Library/Logs/modaBar/old.log"))
        #expect(!exportedLog.contains("SECRET_QUERY"))
        #expect(!exportedLog.contains("futureUserName"))
        #expect(!exportedLog.contains("tok_xyz"))
        #expect(!exportedLog.contains("targetPath"))
        #expect(!exportedLog.contains("/Users/Jane Doe"))

        let markdown = decodedSummary.markdownSummary(scan: decodedScan)
        #expect(markdown.contains("0.6.3"))
        #expect(markdown.contains("builtin: 1512x982"))
        #expect(markdown.contains("regionDropped=2"))
    }

    @Test func exportArchivePreservesExistingFileOnCompressionFailure() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let zipURL = dir.appendingPathComponent("important.zip")
        let original = Data("KEEP_ORIGINAL_DATA".utf8)
        try original.write(to: zipURL)

        #expect(throws: DiagnosticsExporterError.self) {
            try DiagnosticsExporter.exportArchive(
                summary: sampleSummary(),
                scan: sampleScan(),
                logText: "",
                to: zipURL,
                compressorPath: "/usr/bin/false"
            )
        }

        let remaining = try Data(contentsOf: zipURL)
        #expect(remaining == original)
        let siblings = try FileManager.default.contentsOfDirectory(atPath: dir.path)
        #expect(siblings.filter { $0.hasPrefix(".modaBar-diag-") }.isEmpty)
    }

    @Test func scanCollectorResetsFallbackCountsAndSupportsConcurrentUpdates() {
        let collector = MenuScanCollector()
        collector.setChannel(.menuBarAgent)
        collector.addCandidateWindows(3)
        collector.addCandidateItems(7)
        collector.addRegionDropped(4)
        collector.recordAXError(.cannotComplete)

        // Fallback must not carry over counts from the empty MenuBarAgent pass.
        collector.resetForFallback(channel: .applicationFallback)
        collector.addCandidateApps(4)
        DispatchQueue.concurrentPerform(iterations: 8) { _ in
            collector.addCandidateItems(1)
            collector.addSupportsPressDropped(1)
            collector.recordAXError(.attributeUnsupported)
        }

        let stats = collector.finish(entries: [])
        #expect(stats.channel == .applicationFallback)
        #expect(stats.candidateWindows == 0)
        #expect(stats.candidateApps == 4)
        #expect(stats.candidateItems == 8)
        #expect(stats.regionDropped == 0)
        #expect(stats.supportsPressDropped == 8)
        #expect(stats.axTimeoutCount == 0)
        #expect(stats.axErrors["cannotCompleteOrTimeout"] == nil)
        #expect(stats.axErrors["attributeUnsupported"] == 8)
        #expect(!stats.accessDenied)
    }

    @Test func menuReaderEmitsDeniedStatsWithoutChangingErrorBehavior() {
        var captured: MenuScanStats?
        #expect(throws: MenuReader.ReadError.accessDenied) {
            _ = try MenuReader.entries(
                in: CGRect(x: 0, y: 0, width: 1440, height: 32),
                dividerX: nil,
                access: .basic
            ) { stats in
                captured = stats
            }
        }
        #expect(captured?.channel == .denied)
        #expect(captured?.accessDenied == true)
        #expect(captured?.successCount == 0)
    }

    @Test func newDiagnosticLocalizationsLoadInEnglish() {
        #expect(AppLocale.englishString("诊断与反馈") == "Diagnostics & Feedback")
        #expect(AppLocale.englishString("导出诊断报告…") == "Export Diagnostic Report…")
        #expect(AppLocale.englishString("复制环境摘要") == "Copy Environment Summary")
        #expect(AppLocale.englishString("反馈问题") == "Report an Issue")
    }

    @Test func updaterEventsLogRedactedDiagnostics() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let center = DiagnosticsCenter(log: DiagnosticLog(directoryURL: dir, homeDirectory: "/Users/Jane Doe"))
        UpdaterDiagnostics.handle(.startFailed("Failed at /Users/Jane Doe/Applications/modaBar.app"), center: center)
        UpdaterDiagnostics.handle(.error("Appcast error at /Users/Jane Doe/Library/Caches"), center: center)
        UpdaterDiagnostics.handle(.blocked("Busy recording"), center: center)
        UpdaterDiagnostics.handle(.upToDate, center: center)

        let lines = center.log.recentLogs().split(separator: "\n")
        #expect(lines.count == 3)
        let entries = try lines.map { try JSONDecoder().decode(DiagnosticLogEntry.self, from: Data($0.utf8)) }
        #expect(entries[0].level == .error)
        #expect(entries[0].category == "updater")
        #expect(entries[0].event == "updater_start_failed")
        #expect(entries[0].fields["reason"] == "Failed at ~/Applications/modaBar.app")

        #expect(entries[1].level == .warning)
        #expect(entries[1].category == "updater")
        #expect(entries[1].event == "updater_error")
        #expect(entries[1].fields["reason"] == "Appcast error at ~/Library/Caches")

        #expect(entries[2].level == .warning)
        #expect(entries[2].category == "updater")
        #expect(entries[2].event == "updater_blocked")
        #expect(entries[2].fields["reason"] == "Busy recording")
    }
}
